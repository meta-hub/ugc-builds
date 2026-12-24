-- The half of Saved builds that keeps them. Every build lives here, in the
-- server's storage; players' games ask for pages of the list, save the car
-- they drive, spawn a copy of a build, and delete their own.
--
-- Records (Storage, one string each, at most 4096 bytes):
--   build_<id>      one build, JSON (below), without `attached`
--   build_<id>_<n>  the build's nth attached vehicle, JSON, n from 1
--   index_<n>       the ids, oldest first, PER_INDEX to a record, n from 1
--   index_pages     how many index records there are
--
-- A build: { id, name, author = identity, by = name shown, at = os.time(),
--   model = "0x...", label, brand, type, parts = { catalogue numbers },
--   attached = { ... }, towed = true for a trailer saved without its car,
--   spawns }
-- `attached` is what hangs on the build's vehicle, each after what it hangs
-- on: { model, label, type, parts, on = 0 for the build's vehicle or the
--   index of another, link = "tow" or "fixed", offset = { x, y, z } in the
--   frame of what it hangs on, rot = { x, y, z, w } for "fixed" }.
-- On disk the build's record says how many there are (`more`).
--
-- Permissions: "builds.admin" lets staff delete anybody's build.

local PER_INDEX = 300     -- ids in one index record: 300 * 11 bytes fits
local MOST_PARTS = 400    -- a car has about 150
local MOST_ATTACHED = 7   -- core shares at most 8 vehicles hanging together
local DEEPEST = 3         -- and 3 deep
local FARTHEST = 15       -- metres from what it hangs on, as core allows
local RECORD_BYTES = 4096

local builds = {}         -- id -> build
local order = {}          -- ids, oldest first

-- Text and numbers ------------------------------------------------------------

-- FNV-1a, 32-bit, as 8 hex digits.
local function hash(text)
    local h = 0x811C9DC5
    for i = 1, #text do
        h = ((h ~ text:byte(i)) * 0x01000193) & 0xFFFFFFFF
    end
    return ("%08X"):format(h)
end

local function trim(text)
    return (text:gsub("^%s+", ""):gsub("%s+$", ""))
end

local function nameOf(player)
    return Players.name(player) or ("Player %d"):format(player)
end

local function tell(player, text, bad)
    Net.toClient(player, "builds:told", text, bad == true)
end

local function isAdmin(player)
    return Permissions.has(player, "builds.admin")
end

-- Storage ---------------------------------------------------------------------

local function read(key)
    local text = Storage.get(key)
    if text and text ~= "" then
        return Json.decode(text)
    end
end

local function writeIndex()
    local pages = math.max(1, math.ceil(#order / PER_INDEX))
    local was = tonumber(Storage.get("index_pages")) or 0
    for page = 1, pages do
        local ids = table.move(order, (page - 1) * PER_INDEX + 1, math.min(page * PER_INDEX, #order), 1, {})
        Storage.set("index_" .. page, Json.encode(ids))
    end
    for page = pages + 1, was do
        Storage.set("index_" .. page, "")
    end
    Storage.set("index_pages", tostring(pages))
end

local function writeBuild(build)
    local head = {}
    for k, v in pairs(build) do
        head[k] = v
    end
    head.attached, head.more = nil, #build.attached
    local texts = { Json.encode(head) }
    for i, a in ipairs(build.attached) do
        texts[i + 1] = Json.encode(a)
    end
    for _, text in ipairs(texts) do
        if #text > RECORD_BYTES then
            return false
        end
    end
    for i = 2, #texts do
        Storage.set(("build_%s_%d"):format(build.id, i - 1), texts[i])
    end
    Storage.set("build_" .. build.id, texts[1])
    return true
end

local function eraseBuild(build)
    for i = 1, #build.attached do
        Storage.set(("build_%s_%d"):format(build.id, i), "")
    end
    Storage.set("build_" .. build.id, "")
end

local function integers(list)
    local out = {}
    for i, n in ipairs(list or {}) do
        out[i] = math.tointeger(n)
    end
    return out
end

local function load()
    local pages = tonumber(Storage.get("index_pages")) or 0
    for page = 1, pages do
        for _, id in ipairs(read("index_" .. page) or {}) do
            local ok, build = pcall(function()
                local build = read("build_" .. id)
                if type(build) ~= "table" or build.id ~= id then
                    error("its record is missing")
                end
                build.parts = integers(build.parts)
                build.attached = {}
                for n = 1, math.tointeger(build.more) or 0 do
                    local a = read(("build_%s_%d"):format(id, n))
                    if type(a) ~= "table" then
                        error(("its vehicle %d is missing"):format(n))
                    end
                    a.parts = integers(a.parts)
                    a.on = math.tointeger(a.on) or 0
                    build.attached[n] = a
                end
                build.more = nil
                build.spawns = math.tointeger(build.spawns) or 0
                return build
            end)
            if ok then
                builds[id] = build
                order[#order + 1] = id
            else
                Log.warn(("build %s can't be read: %s"):format(id, tostring(build)))
            end
        end
    end
    Log.info(("%d saved builds"):format(#order))
end

do
    local loaded, why = pcall(load)
    if not loaded then
        Log.error("the saved builds can't be read: " .. tostring(why))
    end
end

-- Listing ---------------------------------------------------------------------

-- What hangs on a build, for the menu: { label, type, link, on, parts }.
local function setOf(build)
    local set = {}
    for i, a in ipairs(build.attached) do
        set[i] = { label = a.label, type = a.type, link = a.link, on = a.on, parts = #a.parts }
    end
    return set
end

local function summary(build, identity, admin)
    local mine = build.author == identity
    return {
        id = build.id, name = build.name, by = build.by, mine = mine, canDelete = mine or admin,
        at = build.at, model = build.model, label = build.label, brand = build.brand, type = build.type,
        parts = #build.parts, attached = #build.attached, spawns = build.spawns, towed = build.towed == true,
        set = setOf(build),
    }
end

local SORTS = {
    new = function(a, b) return a.at > b.at end,
    spawns = function(a, b) return a.spawns > b.spawns end,
    az = function(a, b) return a.name:lower() < b.name:lower() end,
}

-- filters: { query, types = { "super", ... } or nil for all, scope, sort, page }
local function list(player, filters)
    local identity = Players.identity(player)
    local admin = isAdmin(player)
    local query = type(filters.query) == "string" and trim(filters.query):lower():gsub("^#", "") or ""
    local types
    if type(filters.types) == "table" and #filters.types > 0 then
        types = {}
        for _, t in ipairs(filters.types) do
            if type(t) == "string" then
                types[t] = true
            end
        end
    end
    local mineOnly = filters.scope == "mine"
    local found, mineCount = {}, 0
    for _, id in ipairs(order) do
        local b = builds[id]
        if b.author == identity then
            mineCount = mineCount + 1
        end
        local fits = (not mineOnly or b.author == identity)
            and (not types or types[b.type or "other"] or (types.set and #b.attached > 0))
        if fits and query ~= "" then
            fits = false
            local texts = { b.name, b.label or "", b.model, b.by or "", b.id }
            for _, a in ipairs(b.attached) do
                texts[#texts + 1] = a.label or ""
            end
            for _, text in ipairs(texts) do
                if text:lower():find(query, 1, true) then
                    fits = true
                    break
                end
            end
        end
        if fits then
            found[#found + 1] = b
        end
    end
    table.sort(found, SORTS[filters.sort] or SORTS.new)
    local per = CONFIG.perPage
    local pages = math.max(1, math.ceil(#found / per))
    local page = math.max(1, math.min(math.tointeger(filters.page) or 1, pages))
    local items = {}
    for i = (page - 1) * per + 1, math.min(page * per, #found) do
        items[#items + 1] = summary(found[i], identity, admin)
    end
    return {
        items = items, found = #found, total = #order, page = page, pages = pages,
        mineCount = mineCount, admin = admin, now = os.time(),
    }
end

Net.expose("builds:list", { args = { "table" }, rate = "10/s" })
Events.on("builds:list", function(ctx, filters)
    Net.toClient(ctx.source, "builds:page", list(ctx.source, filters))
end)

-- Saving ----------------------------------------------------------------------

local function validParts(parts)
    if #parts > MOST_PARTS then
        return nil
    end
    local clean = {}
    for i = 1, #parts do
        local n = math.tointeger(parts[i])
        if not n or n < -0x80000000 or n > 0xFFFFFFFF then
            return nil
        end
        clean[i] = n
    end
    return clean
end

-- A model key as the Vehicles mod writes it, or nil.
local function modelKey(text)
    local hex = type(text) == "string" and text:match("^0[xX](%x+)$")
    if not hex or #hex > 16 then
        return nil
    end
    return "0x" .. ("0"):rep(16 - #hex) .. hex:upper()
end

-- The look, the same whatever order the game listed the parts in.
local function lookOf(model, parts, attached)
    local function one(m, p)
        local sorted = table.move(p, 1, #p, 1, {})
        table.sort(sorted)
        return m .. "|" .. table.concat(sorted, ",")
    end
    local look = { one(model, parts) }
    for _, a in ipairs(attached or {}) do
        look[#look + 1] = a.link .. a.on .. ":" .. one(a.model, a.parts)
    end
    return table.concat(look, ";")
end

local function finite(n, most)
    return type(n) == "number" and n == n and math.abs(n) <= most
end

-- `attached` as the client sent it, checked and cleaned, or nil and why.
local function validAttached(attached)
    if type(attached) ~= "table" then
        return {}
    end
    if #attached > MOST_ATTACHED then
        return nil, ("At most %d vehicles can hang on one."):format(MOST_ATTACHED)
    end
    local clean, depth = {}, { [0] = 0 }
    for i = 1, #attached do
        local a = attached[i]
        if type(a) ~= "table" then
            return nil, "That set can't be saved."
        end
        local model = modelKey(a.model)
        local parts = type(a.parts) == "table" and validParts(a.parts)
        local on = math.tointeger(a.on)
        local o = a.offset
        if not model or not parts or not on or on < 0 or on >= i
            or (a.link ~= "tow" and a.link ~= "fixed")
            or type(o) ~= "table" or not (finite(o[1], FARTHEST) and finite(o[2], FARTHEST) and finite(o[3], FARTHEST))
        then
            return nil, "That set can't be saved."
        end
        depth[i] = depth[on] + 1
        if depth[i] > DEEPEST then
            return nil, ("Vehicles can hang at most %d deep."):format(DEEPEST)
        end
        local rot
        if a.link == "fixed" then
            local r = a.rot
            if type(r) ~= "table" or not (finite(r[1], 1.01) and finite(r[2], 1.01) and finite(r[3], 1.01) and finite(r[4], 1.01)) then
                return nil, "That set can't be saved."
            end
            rot = { r[1], r[2], r[3], r[4] }
        end
        local info = Exports.vehicles.info(model)
        clean[i] = {
            model = model, label = info and info.label or info and info.name or nil,
            type = info and info.type or "other", parts = parts, on = on, link = a.link,
            offset = { o[1], o[2], o[3] }, rot = rot,
        }
    end
    return clean
end

Net.expose("builds:save", { args = { "string", "string", "table", "table", "boolean" }, rate = "6/m" })
Events.on("builds:save", function(ctx, name, model, parts, attached, towed)
    local p = ctx.source
    local identity = Players.identity(p)
    if not identity then
        return
    end
    name = trim(name:gsub("%c", ""))
    if name == "" or utf8.len(name) == nil or utf8.len(name) > CONFIG.nameLength then
        return tell(p, ("Give the build a name of 1 to %d characters."):format(CONFIG.nameLength), true)
    end
    model = modelKey(model)
    if not model then
        return tell(p, "That vehicle can't be saved.", true)
    end
    parts = validParts(parts)
    if not parts then
        return tell(p, "That car's parts can't be saved.", true)
    end
    local why
    attached, why = validAttached(attached)
    if not attached then
        return tell(p, why, true)
    end

    local count, look = 0, lookOf(model, parts, attached)
    for _, id in ipairs(order) do
        local b = builds[id]
        if b.author == identity then
            count = count + 1
            if b.name:lower() == name:lower() then
                return tell(p, ("You already have a build called %s."):format(b.name), true)
            end
            if lookOf(b.model, b.parts, b.attached) == look then
                return tell(p, ("You saved this one already, as %s."):format(b.name), true)
            end
        end
    end
    if count >= CONFIG.mostPerPlayer then
        return tell(p, ("You have %d builds, the most there can be. Delete one to make room."):format(count), true)
    end

    local id = hash(identity .. "|" .. look)
    for salt = 1, 9 do
        if not builds[id] then
            break
        end
        id = hash(identity .. "|" .. look .. "|" .. salt)
    end
    if builds[id] then
        return tell(p, "That build couldn't be saved. Try again.", true)
    end

    local info = Exports.vehicles.info(model)
    local build = {
        id = id, name = name, author = identity, by = nameOf(p), at = os.time(), model = model,
        label = info and info.label or info and info.name or model,
        brand = info and info.brand or nil, type = info and info.type or "other",
        parts = parts, attached = attached, towed = towed == true or nil, spawns = 0,
    }
    local saved, err = pcall(function()
        if not writeBuild(build) then
            error("too big")
        end
        builds[id] = build
        order[#order + 1] = id
        writeIndex()
    end)
    if not saved then
        builds[id] = nil
        if order[#order] == id then
            order[#order] = nil
        end
        Log.warn(("saving %s: %s"):format(name, tostring(err)))
        return tell(p, "That build couldn't be saved.", true)
    end
    Log.info(("%s saved %s (%s, #%s)"):format(build.by, name, build.label, id))
    Net.toClient(p, "builds:saved", id)
    tell(p, ("Saved as %s · #%s"):format(name, id))
    Net.broadcast("builds:changed")
end)

-- Spawning and deleting -------------------------------------------------------

Net.expose("builds:spawn", { args = { "string" }, rate = "1/s" })
Events.on("builds:spawn", function(ctx, id)
    local b = builds[id]
    if not b then
        return tell(ctx.source, "That build has been deleted.", true)
    end
    b.spawns = b.spawns + 1
    local ok, err = pcall(writeBuild, b)
    if not ok then
        Log.warn(("counting a spawn of %s: %s"):format(id, tostring(err)))
    end
    Net.toClient(ctx.source, "builds:spawn", {
        id = b.id, name = b.name, model = b.model, label = b.label, parts = b.parts, attached = b.attached,
        towed = b.towed == true,
    })
end)

Net.expose("builds:delete", { args = { "string" }, rate = "10/m" })
Events.on("builds:delete", function(ctx, id)
    local p = ctx.source
    local b = builds[id]
    if not b then
        return tell(p, "That build has been deleted already.", true)
    end
    if b.author ~= Players.identity(p) and not isAdmin(p) then
        return tell(p, ("Only %s or an admin can delete %s."):format(b.by, b.name), true)
    end
    builds[id] = nil
    for i, other in ipairs(order) do
        if other == id then
            table.remove(order, i)
            break
        end
    end
    local ok, err = pcall(function()
        eraseBuild(b)
        writeIndex()
    end)
    if not ok then
        Log.warn(("deleting %s: %s"):format(id, tostring(err)))
    end
    Log.info(("%s deleted %s by %s (#%s)"):format(nameOf(p), b.name, b.by, id))
    tell(p, ("%s deleted for everyone."):format(b.name))
    Net.broadcast("builds:changed")
end)
