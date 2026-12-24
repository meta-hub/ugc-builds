-- The server half against a fake host: lua tests/server.lua .   (any Lua 5.4)
local dir = arg[1]
local store = {}
local function ser(v)
    if type(v) == "table" then
        local out = {}
        for k, x in pairs(v) do
            out[#out + 1] = "[" .. ser(k) .. "]=" .. ser(x)
        end
        return "{" .. table.concat(out, ",") .. "}"
    end
    return type(v) == "string" and ("%q"):format(v) or tostring(v)
end

local function boot()
    local handlers, sent = {}, {}
    local env = setmetatable({}, { __index = _G })
    env.Storage = { get = function(k) return store[k] end, set = function(k, v) assert(#v <= 4096, "too big"); store[k] = v end }
    env.Json = { encode = ser, decode = function(s) return load("return " .. s)() end }
    env.Net = {
        expose = function() end,
        toClient = function(p, name, ...) sent[#sent + 1] = { p = p, name = name, args = { ... } } end,
        broadcast = function(name) sent[#sent + 1] = { p = "all", name = name, args = {} } end,
    }
    env.Events = { on = function(name, fn) handlers[name] = fn end }
    local ids = { [1] = "AAAA", [2] = "BBBB", [3] = "CCCC" }
    env.Players = { identity = function(p) return ids[p] end, name = function(p) return "P" .. p end }
    env.Permissions = { has = function(p, what) return p == 3 and what == "builds.admin" end }
    env.Exports = { vehicles = { info = function(_, key)
        if key == "0x00000000000000AB" then return { label = "Banshee", brand = "Bravado", type = "sports" } end
        if key == "0x00000000000000CD" then return { label = "Sanchez", brand = "Maibatsu", type = "motorcycle" } end
        if key == "0x00000000000000EE" then return { label = "Bike Trailer", type = "trailer" } end
        return false
    end } }
    -- Exports.x.f(args) in the real host passes ctx first; this fake mirrors the call as written
    env.Exports.vehicles.info = (function(f) return function(key) return f(nil, key) end end)(env.Exports.vehicles.info)
    env.Log = { info = function() end, warn = function(...) print("WARN", ...) end, error = function(...) print("ERROR", ...) end, debug = function() end }
    assert(loadfile(dir .. "/config.lua", "t", env))()
    assert(loadfile(dir .. "/server.lua", "t", env))()
    local function fire(name, p, ...)
        sent = {}
        handlers[name]({ source = p }, ...)
        return sent
    end
    return fire
end

local function told(out)
    for _, m in ipairs(out) do
        if m.name == "builds:told" then return m.args[1], m.args[2] end
    end
end
local function pageOf(out)
    for _, m in ipairs(out) do
        if m.name == "builds:page" then return m.args[1] end
    end
end
local function check(cond, msg) if not cond then error("FAIL: " .. msg, 2) end print("ok  " .. msg) end

local fire = boot()
local parts = {}
for i = 1, 150 do parts[i] = 3000000000 + i * 7 end

local t, bad = told(fire("builds:save", 1, "  Night Banshee ", "0xab", parts))
check(not bad and t:find("Saved as Night Banshee"), "save works, name trimmed, model padded")
t, bad = told(fire("builds:save", 1, "night banshee", "0xab", { 1, 2 }))
check(bad and t:find("already have a build called"), "same name refused")
local shuffled = {}
for i = 150, 1, -1 do shuffled[#shuffled + 1] = parts[i] end
t, bad = told(fire("builds:save", 1, "Other", "0xAB", shuffled))
check(bad and t:find("saved this one already"), "same look in another order refused")
t, bad = told(fire("builds:save", 2, "Mud", "0xCD", { 5, 6 }))
check(not bad, "second player saves")
t, bad = told(fire("builds:save", 2, "Mystery", "0x99", {}))
check(not bad, "unknown model saves")
t, bad = told(fire("builds:save", 2, "", "0xCD", {}))
check(bad, "empty name refused")
t, bad = told(fire("builds:save", 2, "x", "banana", {}))
check(bad, "bad model refused")
t, bad = told(fire("builds:save", 2, "x", "0xCD", { 1.5 }))
check(bad, "non-integer part refused")

local pg = pageOf(fire("builds:list", 1, { query = "", types = {}, scope = "all", sort = "az", page = 1 }))
check(pg.total == 3 and #pg.items == 3 and pg.items[1].name == "Mud", "list all, A to Z")
check(pg.mineCount == 1 and pg.items[3].mine == true and pg.items[3].canDelete, "mine and canDelete")
check(pg.items[1].canDelete == false, "can't delete others'")
local mystery = pg.items[2]
check(mystery.label == "0x0000000000000099" and mystery.type == "other", "unknown model labelled by key")
pg = pageOf(fire("builds:list", 1, { query = "#" .. pg.items[3].id:lower(), types = {}, scope = "all" }))
check(#pg.items == 1 and pg.items[1].name == "Night Banshee", "search by code")
pg = pageOf(fire("builds:list", 1, { query = "", types = { "motorcycle" }, scope = "all" }))
check(#pg.items == 1 and pg.items[1].name == "Mud", "filter by kind")
pg = pageOf(fire("builds:list", 2, { query = "", types = {}, scope = "mine" }))
check(#pg.items == 2, "mine only")
pg = pageOf(fire("builds:list", 2, { query = "p1", types = {}, scope = "all" }))
check(#pg.items == 1, "search by author")

local id = pageOf(fire("builds:list", 1, { query = "night", types = {}, scope = "all" })).items[1].id
local out = fire("builds:spawn", 2, id)
check(out[1].name == "builds:spawn" and #out[1].args[1].parts == 150 and out[1].args[1].model == "0x00000000000000AB", "spawn sends model and parts")
pg = pageOf(fire("builds:list", 1, { query = "", types = {}, scope = "all", sort = "spawns" }))
check(pg.items[1].id == id and pg.items[1].spawns == 1, "spawn counted, most spawned first")

t, bad = told(fire("builds:delete", 2, id))
check(bad and t:find("Only P1 or an admin"), "non-author can't delete")
t, bad = told(fire("builds:delete", 3, id))
check(not bad, "admin deletes")
check(store["build_" .. id] == "", "record cleared")

-- Paging: 20 builds, 8 a page
for i = 1, 20 do fire("builds:save", 1, "Car " .. i, "0xab", { i }) end
pg = pageOf(fire("builds:list", 1, { query = "", types = {}, scope = "all", page = 3 }))
check(pg.pages == 3 and #pg.items == 6 and pg.page == 3 and pg.found == 22, "paging")
pg = pageOf(fire("builds:list", 1, { query = "", types = {}, scope = "all", page = 99 }))
check(pg.page == 3, "page clamped")

-- A restart reads everything back
fire = boot()
pg = pageOf(fire("builds:list", 1, { query = "", types = {}, scope = "all" }))
check(pg.total == 22, "builds survive a restart")

-- Limit
for i = 21, 60 do fire("builds:save", 1, "Car " .. i, "0xab", { i }) end
t, bad = told(fire("builds:save", 1, "One more", "0xab", { 999 }))
check(bad and t:find("the most there can be"), "per-player limit")

-- Trailer sets
local SLOT = { 0.51, -0.89, 0.645 }
local function bike(on) return { model = "0xcd", parts = { 7, 8 }, on = on, link = "fixed", offset = SLOT, rot = { 0, 0, 0, 1 } } end
local trailer = { model = "0xEE", parts = { 1 }, on = 0, link = "tow", offset = { 0.1, -4.7, -0.2 } }
local set = { trailer, bike(1), bike(1) }
t, bad = told(fire("builds:save", 2, "Dirt run", "0xab", { 5 }, set, false))
check(not bad, "a set saves")
t, bad = told(fire("builds:save", 2, "Banshee alone", "0xab", { 5 }, {}, false))
check(not bad, "the same car without its trailer is another build")
t, bad = told(fire("builds:save", 2, "Again", "0xab", { 5 }, set, false))
check(bad and t:find("saved this one already"), "the same set twice refused")
local setId = pageOf(fire("builds:list", 2, { query = "dirt", types = {}, scope = "all" })).items[1].id
check(store["build_" .. setId .. "_3"] and not store["build_" .. setId]:find("Sanchez"), "each attached vehicle in its own record")

local function refused(attached, what)
    local text, isBad = told(fire("builds:save", 2, "Bad " .. what, "0xab", { 6 }, attached, false))
    check(isBad, what .. " refused")
end
refused({ trailer, bike(1), bike(1), bike(1), bike(1), bike(1), bike(1), bike(1) }, "eight on one")
refused({ bike(1) }, "hanging on one that comes later")
refused({ { model = "0xEE", parts = {}, on = 0, link = "tow", offset = { 0, -40, 0 } } }, "too far")
refused({ { model = "0xEE", parts = {}, on = 0, link = "rope", offset = { 0, -4, 0 } } }, "an unknown link")
refused({ { model = "0xcd", parts = {}, on = 0, link = "fixed", offset = SLOT } }, "fixed without a turn")
refused({ { model = "0xEE", parts = {}, on = 0, link = "tow", offset = { 0, 0 / 0, 0 } } }, "not a number")
local deep = {}
for i = 1, 4 do deep[i] = { model = "0xEE", parts = { i }, on = i - 1, link = "tow", offset = { 0, -5, 0 } } end
refused(deep, "four deep")

pg = pageOf(fire("builds:list", 2, { query = "", types = { "set" }, scope = "all" }))
check(#pg.items == 1 and pg.items[1].attached == 3 and pg.items[1].set[2].label == "Sanchez", "trailer sets filter, with what hangs on them")
pg = pageOf(fire("builds:list", 2, { query = "sanchez", types = {}, scope = "mine" }))
check(#pg.items == 2, "search finds what a set carries")
out = fire("builds:spawn", 1, setId)
local sent = out[1].args[1]
check(#sent.attached == 3 and sent.attached[2].link == "fixed" and sent.attached[1].on == 0, "spawn sends the set")

t, bad = told(fire("builds:save", 2, "Trailer only", "0xEE", { 1 }, { bike(0) }, true))
check(not bad, "a trailer saves without its car")

fire = boot()
pg = pageOf(fire("builds:list", 2, { query = "dirt", types = {}, scope = "all" }))
check(#pg.items == 1 and pg.items[1].attached == 3, "a set survives a restart")
out = fire("builds:spawn", 2, pg.items[1].id)
check(#out[1].args[1].attached[3].parts == 2, "with its vehicles' parts")
pg = pageOf(fire("builds:list", 2, { query = "trailer only", types = {}, scope = "all" }))
check(pg.items[1].towed == true, "towed kept")
t, bad = told(fire("builds:delete", 2, setId))
check(not bad and store["build_" .. setId] == "" and store["build_" .. setId .. "_2"] == "", "delete clears every record")
print("all passed")
