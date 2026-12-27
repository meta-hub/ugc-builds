-- The half of Saved builds in the player's game: the menu (ui/), reading the
-- car the player drives when they save it, and making a copy when they spawn
-- one. The server keeps every build (server.lua).

local DRIVER = -1

local shown = false
local opened = false       -- the page exists
local filters = { query = "", types = {}, scope = "all", sort = "new", page = 1 }
local last = {}            -- the vehicles spawned here last: the build's first
local spawning = false

local function send(kind, data)
    if opened then
        data = data or {}
        data.type = kind
        UI.send(data)
    end
end

local function say(text, bad)
    send("said", { text = text, bad = bad == true })
end

local function me()
    return PLAYER.PlayerPedId()
end

-- The vehicle the player drives, or nil.
local function driven()
    local ped = me()
    if PED.IsPedInAnyVehicle(ped, false, false, false) then
        local car = PED.GetVehiclePedIsUsing(ped, false)
        if VEHICLE.GetPedInVehicleSeat(car, DRIVER) == ped then
            return car
        end
    end
end

local function keyText(key)
    return ("0x%016X"):format(key)
end

-- Model key -> label, from the Vehicles mod's names.lua (NAMES).
local labels, types = {}, {}
for _, row in ipairs(NAMES) do
    local key = Hash.modelKey(row[1])
    labels[key] = row[2] or row[1]
    types[key] = row[4]
end

-- Where things are ---------------------------------------------------------------
-- Orientations as unit quaternions { x, y, z, w }, world from entity. The game
-- gives and takes rotations as { x = pitch, y = roll, z = yaw } in radians,
-- order 2: roll first, then pitch, then yaw.

local ORDER = 2

local function qmul(a, b)
    return {
        a[4] * b[1] + a[1] * b[4] + a[2] * b[3] - a[3] * b[2],
        a[4] * b[2] - a[1] * b[3] + a[2] * b[4] + a[3] * b[1],
        a[4] * b[3] + a[1] * b[2] - a[2] * b[1] + a[3] * b[4],
        a[4] * b[4] - a[1] * b[1] - a[2] * b[2] - a[3] * b[3],
    }
end

local function qconj(q)
    return { -q[1], -q[2], -q[3], q[4] }
end

local function qnorm(q)
    local n = math.sqrt(q[1] ^ 2 + q[2] ^ 2 + q[3] ^ 2 + q[4] ^ 2)
    if n < 1e-6 or n ~= n then
        return { 0, 0, 0, 1 }
    end
    return { q[1] / n, q[2] / n, q[3] / n, q[4] / n }
end

local function fromEuler(e)
    local sp, cp = math.sin(e.x / 2), math.cos(e.x / 2)
    local sr, cr = math.sin(e.y / 2), math.cos(e.y / 2)
    local sy, cy = math.sin(e.z / 2), math.cos(e.z / 2)
    return qnorm(qmul({ 0, 0, sy, cy }, qmul({ sp, 0, 0, cp }, { 0, sr, 0, cr })))
end

local function toEuler(q)
    local x, y, z, w = table.unpack(qnorm(q))
    local r01 = 2 * (x * y - z * w)
    local r11 = 1 - 2 * (x * x + z * z)
    local r20 = 2 * (x * z - y * w)
    local r21 = 2 * (y * z + x * w)
    local r22 = 1 - 2 * (x * x + y * y)
    return { x = math.asin(math.max(-1, math.min(1, r21))), y = math.atan(-r20, r22), z = math.atan(-r01, r11) }
end

-- `v` turned by `q`.
local function turn(q, v)
    local p = qmul(qmul(q, { v[1], v[2], v[3], 0 }), qconj(q))
    return { p[1], p[2], p[3] }
end

local function poseOf(e)
    local at = ENTITY.GetEntityCoords(e, true)
    return { pos = { at.x, at.y, at.z }, rot = fromEuler(ENTITY.GetEntityRotation(e, ORDER)) }
end

-- `child` in `parent`'s frame.
local function relative(parent, child)
    local back = qconj(parent.rot)
    local d = { child.pos[1] - parent.pos[1], child.pos[2] - parent.pos[2], child.pos[3] - parent.pos[3] }
    return { pos = turn(back, d), rot = qnorm(qmul(back, child.rot)) }
end

-- What is at `rel` in `parent`'s frame, in the world.
local function compose(parent, rel)
    local d = turn(parent.rot, rel.pos)
    return {
        pos = { parent.pos[1] + d[1], parent.pos[2] + d[2], parent.pos[3] + d[3] },
        rot = qnorm(qmul(parent.rot, rel.rot)),
    }
end

-- Trailers and what rides on them ---------------------------------------------
-- A rig is the car and everything that hangs on it, the car first and each
-- after what it hangs on: { handle, key, on = index in the rig, link = "tow"
-- or "fixed", rel = its pose in the frame of what it hangs on }. Core shares
-- a rig the player drives whoever made it, and lets go of what a resource
-- fixed when someone sits on it (N290, N297).

local MOST_IN_RIG = 8     -- core's limit for one tree
local DEEPEST = 3         -- trailers behind trailers
local HOOK_EVERY = 700    -- ms between tries to hook a trailer on
local REACH = 30          -- metres from the car that a rig can reach
local STRAIGHT = 2        -- degrees of bend a hooked trailer is left with
local STEADY_TICKS = 5    -- ticks it must hold straight before it is shown
local HOOK_TICKS = 600    -- ticks before giving up (about 15 s)

local function trailerOf(car)
    local towing, trailer = VEHICLE.GetVehicleTrailerVehicle(car)
    if towing and trailer ~= 0 and trailer ~= car then
        return trailer
    end
end

-- `e` stands on `trailer`'s deck, held by nothing: a bike that stopped short
-- of its slot, or one let go with E. Nobody is on it.
local DECK = { side = 1.8, length = 5.0, low = 0.2, high = 3.0 }

local function resting(e, trailer)
    if VEHICLE.GetPedInVehicleSeat(e, DRIVER) ~= 0 then
        return false
    end
    local p = relative(poseOf(trailer), poseOf(e)).pos
    return math.abs(p[1]) < DECK.side and math.abs(p[2]) < DECK.length and p[3] > DECK.low and p[3] < DECK.high
end

local function readRig(car)
    local rig = { { handle = car, key = ENTITY.GetEntityModel(car), depth = 0 } }
    local inRig = { [car] = true }
    local function add(e, on, link)
        if #rig >= MOST_IN_RIG or inRig[e] then
            return false
        end
        local parent = rig[on]
        rig[#rig + 1] = {
            handle = e, key = ENTITY.GetEntityModel(e), on = on, link = link,
            rel = relative(poseOf(parent.handle), poseOf(e)),
            depth = parent.depth + 1,
        }
        inRig[e] = true
        return true
    end
    -- The trailers, one behind another.
    local front = 1
    while rig[front].depth < DEEPEST do
        local trailer = trailerOf(rig[front].handle)
        if not trailer or not add(trailer, front, "tow") then
            break
        end
        front = #rig
    end
    -- What is fixed on any of them: a bike on its slot, a car on a car trailer.
    -- The game names what holds it; failing that, each is asked in turn.
    local here = ENTITY.GetEntityCoords(car, true)
    local close = {}
    for _, e in ipairs(Vehicles.nearby()) do
        if not inRig[e] and ENTITY.DoesEntityExist(e) then
            local at = ENTITY.GetEntityCoords(e, true)
            if (at.x - here.x) ^ 2 + (at.y - here.y) ^ 2 + (at.z - here.z) ^ 2 < REACH ^ 2 then
                close[#close + 1] = e
            end
        end
    end
    -- The game may give one vehicle to scripts as two handles: a close one of
    -- the same model standing where a rig vehicle stands is that vehicle.
    local function alias(e)
        local key, at = ENTITY.GetEntityModel(e), ENTITY.GetEntityCoords(e, true)
        for _, r in ipairs(rig) do
            if r.key == key then
                local p = ENTITY.GetEntityCoords(r.handle, true)
                if (at.x - p.x) ^ 2 + (at.y - p.y) ^ 2 + (at.z - p.z) ^ 2 < 0.05 then
                    return r.handle
                end
            end
        end
    end
    local same = {}       -- handle -> the rig's handle for it
    for _, e in ipairs(close) do
        local of = alias(e)
        if of then
            same[e], inRig[e] = of, true
        end
    end
    local i = 1
    while i <= #rig do
        local node = rig[i]
        if node.depth < DEEPEST then
            for _, e in ipairs(close) do
                if not inRig[e] then
                    local to = ENTITY.GetEntityAttachedTo(e)
                    if to == node.handle or same[to] == node.handle
                        or ENTITY.IsEntityAttachedToEntity(e, node.handle)
                        or (node.link == "tow" and to == 0 and resting(e, node.handle))
                    then
                        add(e, i, "fixed")
                    end
                end
            end
        end
        i = i + 1
    end
    return rig, close, same
end

-- What to save of `rig`: the entries whose handles are in `keep`, each with
-- what it hangs on, from the first kept one. Gives the first (the build's own
-- model and parts) and the rest as the build's `attached`, or nil.
local function chosen(rig, keep)
    local first
    for i, entry in ipairs(rig) do
        if keep[entry.handle] and (i == 1 or entry.link == "tow") then
            first = i
            break
        end
    end
    if not first then
        return nil
    end
    local index = { [first] = 0 }   -- rig index -> index in attached, 0 the first
    local attached = {}
    for i = first + 1, #rig do
        local e = rig[i]
        if keep[e.handle] and index[e.on] then
            local parts = {}
            pcall(function() parts = Vehicles.parts(e.handle) end)
            attached[#attached + 1] = {
                model = keyText(e.key), parts = parts, on = index[e.on], link = e.link,
                offset = e.rel.pos, rot = e.link == "fixed" and e.rel.rot or nil,
            }
            index[i] = #attached
        end
    end
    return rig[first], attached
end

-- For ugc.log: the vehicles near the car and what holds each, so a bike that
-- isn't saved with its trailer can be told apart from one that isn't held.
local function describe(rig, close, same)
    local names = {}
    for i, e in ipairs(rig) do
        names[e.handle] = ("#%d"):format(i)
    end
    local car = ENTITY.GetEntityCoords(rig[1].handle, true)
    local function where(e)
        local at = ENTITY.GetEntityCoords(e, true)
        return ("%.1f m"):format(math.sqrt((at.x - car.x) ^ 2 + (at.y - car.y) ^ 2 + (at.z - car.z) ^ 2))
    end
    local lines = {}
    for i, e in ipairs(rig) do
        lines[#lines + 1] = ("#%d h%d %s %s on #%s at %s"):format(i, e.handle, keyText(e.key), e.link or "car", tostring(e.on), where(e.handle))
    end
    for _, e in ipairs(close) do
        if not names[e] then
            local to = ENTITY.GetEntityAttachedTo(e)
            local toName = names[to] or (same[to] and names[same[to]] .. "'") or ("h" .. tostring(to))
            lines[#lines + 1] = ("near h%d %s at %s attached=%s to=%s%s"):format(e, keyText(ENTITY.GetEntityModel(e)),
                where(e), tostring(ENTITY.IsEntityAttached(e)), toName, same[e] and (" (is " .. names[same[e]] .. ")") or "")
        end
    end
    Log.info("saving a rig: " .. table.concat(lines, "; "))
end

-- Makes `attached` (as the server keeps it) on `root`, spawned at `rootPose`.
-- Returns the vehicles made, in order.
local function spawnAttached(root, attached, fit)
    local made = { [0] = root }

    local function spawnOne(i, a)
        local parent = made[a.on]
        if not parent then
            return nil
        end
        local key = math.tointeger(tonumber(a.model)) or error("not a model key")
        local o = a.offset
        local rel
        if a.link == "tow" then
            -- Straight behind, however crooked it was when saved.
            rel = { pos = { 0, -math.sqrt(o[1] ^ 2 + o[2] ^ 2), o[3] }, rot = { 0, 0, 0, 1 } }
        else
            rel = { pos = { o[1], o[2], o[3] + 0.5 }, rot = a.rot }
        end
        local at = compose(poseOf(parent), rel)
        -- Turned as what it hangs on, by that one's own heading.
        local heading = ENTITY.GetEntityHeading(parent) + toEuler(rel.rot).z
        local e = Vehicles.spawn(key, { x = at.pos[1], y = at.pos[2], z = at.pos[3] }, heading)
        made[i] = e
        return e, parent
    end

    local function bend(truck, trailer)
        return math.deg(toEuler(relative(poseOf(truck), poseOf(trailer)).rot).z)
    end

    -- Hooks a trailer on as the game's own scripts do (robbergetvehicle):
    -- legs up, turned as the truck, ATTACH_VEHICLE_TO_TRAILER with 0, then its
    -- physics woken. A 10 m search left it at right angles. In case the hook
    -- still bends it, it is hidden meanwhile and put back where it stood every
    -- tick until it holds there straight, then shown.
    local function ask(truck, trailer)
        pcall(VEHICLE.N_0x2CA2B25AA4F2F072, trailer) -- SET_TRAILER_LEGS_RAISED (unnamed in our NativeDB)
        ENTITY.SetEntityRotation(trailer, ENTITY.GetEntityRotation(truck, ORDER), ORDER, false)
        VEHICLE.AttachVehicleToTrailer(truck, trailer, 0.0)
        PHYSICS.ActivatePhysics(trailer)
    end
    local function hook(truck, trailer, model)
        local stood = poseOf(trailer)
        ENTITY.SetEntityVisible(trailer, false)
        local ticks, asked, steady, since, firstBend = 0, 0, 0, HOOK_EVERY, nil
        local last = Timer.now()
        while steady < STEADY_TICKS and ticks < HOOK_TICKS do
            local now = Timer.now()
            since = since + (now - last)
            last = now
            if trailerOf(truck) ~= trailer then
                steady = 0
                if since >= HOOK_EVERY then
                    ask(truck, trailer)
                    asked, since = asked + 1, 0
                end
            elseif firstBend == nil then
                -- How the hook left it, before any straightening.
                firstBend = bend(truck, trailer)
            elseif math.abs(bend(truck, trailer)) > STRAIGHT then
                steady = 0
                ENTITY.SetEntityCoordsNoOffset(trailer, { x = stood.pos[1], y = stood.pos[2], z = stood.pos[3] }, false, false, false, -1.0)
                ENTITY.SetEntityRotation(trailer, toEuler(stood.rot), ORDER, true)
            else
                steady = steady + 1
            end
            ticks = ticks + 1
            Thread.sleep(0)
        end
        ENTITY.SetEntityVisible(trailer, true)
        local hooked = trailerOf(truck) == trailer
        Log.info(("hooking %s: bend %.1f deg as hooked, %.1f in the end; %d ticks, asked %d times, hooked %s"):format(
            model, firstBend or 0 / 0, bend(truck, trailer), ticks, asked, tostring(hooked)))
        if not hooked then
            Log.warn("a trailer wouldn't hook on")
        end
    end

    local function dress(i, a)
        local fitted, err = pcall(fit, made[i], a.parts, a.model)
        if not fitted then
            Log.warn(("fitting %s: %s"):format(a.model, tostring(err)))
        end
    end

    -- Trailers first, each dressed and then hooked (its hitch may be a part,
    -- as the car's towbar is) before what rides on it is made.
    for i, a in ipairs(attached) do
        if a.link == "tow" then
            local trailer, truck = spawnOne(i, a)
            if trailer then
                dress(i, a)
                hook(truck, trailer, a.model)
            end
        end
    end
    -- Then what is fixed, each after what it hangs on.
    for i, a in ipairs(attached) do
        if a.link == "fixed" then
            local e, parent = spawnOne(i, a)
            if e then
                local o = a.offset
                ENTITY.AttachEntityToEntity(e, parent, 0, { x = o[1], y = o[2], z = o[3] }, toEuler(a.rot),
                    false, false, false, false, ORDER)
                -- No SET_ENTITY_NO_COLLISION_ENTITY: the attachment has no
                -- collision of its own, and DETACH_ENTITY gives it back, but a
                -- lasting no-collision pair outlives it and the bike falls
                -- through the deck once it is let go.
            end
        end
    end
    -- What is fixed gets its parts once strapped on: the game takes a tick
    -- or so a part, and it shouldn't hang in the air meanwhile.
    for i, a in ipairs(attached) do
        if a.link == "fixed" and made[i] then
            dress(i, a)
        end
    end
    local list = {}
    for i = 0, #attached do
        list[#list + 1] = made[i]
    end
    return list
end

-- What the player drives, for the save bar ------------------------------------

local function here()
    local ok, info = pcall(function()
        local car = driven()
        if not car then
            return { inCar = false }
        end
        local key = ENTITY.GetEntityModel(car)
        local parts = Vehicles.parts(car)
        local rig = {}
        for i, e in ipairs(readRig(car)) do
            rig[i] = {
                handle = e.handle, label = labels[e.key] or "A vehicle", type = types[e.key],
                on = e.on, role = i == 1 and "drive" or e.link == "tow" and "trailer" or "cargo",
            }
        end
        return { inCar = true, model = keyText(key), label = labels[key], parts = #parts, rig = rig }
    end)
    if not ok then
        Log.warn("reading the car: " .. tostring(info))
        return { inCar = false }
    end
    return info
end

-- What the save bar shows, and what it showed last as text, to send only
-- when it changes.
local shownHere

local function refreshHere()
    local now = here()
    local text = Json.encode(now)
    if text ~= shownHere then
        shownHere = text
        send("here", { here = now })
    end
end

-- The menu ----------------------------------------------------------------------

local function ask()
    Net.toServer("builds:list", filters)
end

local function open()
    if not opened then
        opened = true
        UI.open("ui/builds.html")
        send("setup", { config = CONFIG })
    end
    shown = true
    send("shown", { shown = true })
    shownHere = nil
    refreshHere()
    ask()
    UI.focus(true)
end

local function close()
    if shown then
        shown = false
        send("shown", { shown = false })
        UI.focus(false)
    end
end

Commands.register {
    name = "builds",
    help = "Open or close the saved builds menu",
    key = CONFIG.key,
    run = function()
        if shown then
            close()
        else
            open()
        end
    end,
}

-- From the server ---------------------------------------------------------------

Events.on("builds:page", function(_, page)
    send("page", { page = page })
end)

Events.on("builds:told", function(_, text, bad)
    say(text, bad)
end)

Events.on("builds:saved", function(_, id)
    filters = { query = "", types = {}, scope = "all", sort = "new", page = 1 }
    send("filters", { filters = filters, pick = id })
    ask()
end)

Events.on("builds:changed", function()
    if shown then
        ask()
    end
end)

-- Spawning ----------------------------------------------------------------------

-- Deletes a car; true once it is gone. The game can keep a car for a few
-- frames after the player left it, and then gives the handle back.
local function remove(car)
    for _ = 1, 20 do
        ENTITY.SetEntityAsMissionEntity(car, true, true)
        if ENTITY.DeleteEntity(car) == 0 or not ENTITY.DoesEntityExist(car) then
            return true
        end
        Thread.sleep(50)
    end
    return false
end

-- Someone other than the local player drives `car`.
local function theirs(car)
    local driver = VEHICLE.GetPedInVehicleSeat(car, DRIVER)
    return driver ~= 0 and driver ~= me()
end

-- Removes what was spawned here before: the whole rig, unless somebody else
-- drives its first vehicle (then it is theirs to keep), and of the rest
-- whatever nobody else rides or has taken away: a kayak on somebody's
-- shoulder or strapped on another car is fixed to something not in the rig.
local function removeLast(keep)
    local old = last
    last = {}
    local ok, err = pcall(function()
        local root = old[1]
        if not root or root == keep then
            return
        end
        if ENTITY.DoesEntityExist(root) and theirs(root) then
            return
        end
        local inOld = {}
        for _, e in ipairs(old) do
            inOld[e] = true
        end
        local function takenAway(e)
            local to = ENTITY.GetEntityAttachedTo(e)
            return to ~= 0 and not inOld[to]
        end
        for i = #old, 1, -1 do
            local e = old[i]
            if ENTITY.DoesEntityExist(e) and not theirs(e) and not takenAway(e) then
                if ENTITY.IsEntityAttached(e) then
                    ENTITY.DetachEntity(e, true, true)
                end
                if not remove(e) then
                    Log.warn("the game wouldn't delete a vehicle spawned before")
                end
            end
        end
    end)
    if not ok then
        Log.warn("removing the last build: " .. tostring(err))
    end
end

-- Makes the car's parts the build's: off with what it has that the build
-- doesn't, then on with the rest, a few a tick (the game is slow at it).
-- Saved parts are in number order, not the order they went on, and a part
-- going on can take another off (a panel brings its own paint), so it goes
-- round again until nothing changes. Returns how many of the build's parts
-- the car has at the end.
local ROUNDS = 4
local function fit(car, wanted, what)
    local want = {}
    for _, part in ipairs(wanted) do
        want[part] = true
    end
    local refused, rounds = {}, 0
    for _ = 1, ROUNDS do
        rounds = rounds + 1
        local has, changed, wrong = {}, false, 0
        for _, part in ipairs(Vehicles.parts(car)) do
            has[part] = true
            if not want[part] then
                wrong = wrong + 1
                changed = Vehicles.removePart(car, part) or changed
                Thread.sleep(0)
            end
        end
        for _, part in ipairs(wanted) do
            if not has[part] then
                wrong = wrong + 1
                if Vehicles.addPart(car, part) then
                    changed = true
                else
                    refused[part] = true
                end
                Thread.sleep(0)
            end
        end
        if wrong == 0 or not changed then
            break
        end
    end
    local now, fitted, extra = {}, 0, 0
    for _, part in ipairs(Vehicles.parts(car)) do
        now[part] = true
        if not want[part] then
            extra = extra + 1
        end
    end
    local missing = {}
    for _, part in ipairs(wanted) do
        if now[part] then
            fitted = fitted + 1
        else
            missing[#missing + 1] = ("%d%s"):format(part, refused[part] and " (refused)" or "")
        end
    end
    Log.info(("fitting %s: %d of %d parts on after %d rounds, %d it shouldn't have%s"):format(
        tostring(what), fitted, #wanted, rounds, extra,
        #missing > 0 and "; missing " .. table.concat(missing, ", ", 1, math.min(#missing, 12)) or ""))
    return fitted
end

Events.on("builds:spawn", function(_, build)
    if spawning then
        return
    end
    local ped = me()
    if ENTITY.IsEntityDead(ped) then
        return say("You are dead.", true)
    end
    spawning = true
    local attached = build.attached or {}
    say(("Spawning %s."):format(build.name))
    local ok, car = pcall(function()
        local at = ENTITY.GetEntityCoords(ped, true)
        local heading = ENTITY.GetEntityHeading(ped)
        -- Far enough ahead that what it tows ends up in front of the player.
        local ahead = driven() and 8.0 or 4.0
        for _, a in ipairs(attached) do
            if a.link == "tow" then
                ahead = ahead + math.sqrt(a.offset[1] ^ 2 + a.offset[2] ^ 2)
            end
        end
        local pos = { x = at.x - ahead * math.sin(heading), y = at.y + ahead * math.cos(heading), z = at.z }
        local key = math.tointeger(tonumber(build.model)) or error("not a model key")
        return Vehicles.spawn(key, pos, heading)
    end)
    if not ok then
        spawning = false
        Log.warn(("spawning %s (%s): %s"):format(build.name, build.model, tostring(car)))
        return say(("Couldn't spawn %s."):format(build.name), true)
    end
    -- A trailer set without its car stands there for someone to hook on.
    if not build.towed then
        PED.SetPedIntoVehicle(me(), car, DRIVER)
    end
    removeLast(car)
    last = { car }

    -- The car's parts before anything is hooked on: its towbar is one.
    local fitted, err = 0, nil
    ok, err = pcall(function()
        fitted = fit(car, build.parts, build.model)
    end)
    if not ok then
        Log.warn(("fitting %s: %s"):format(build.name, tostring(err)))
    end
    local setOk, made = true, nil
    if #attached > 0 then
        setOk, made = pcall(spawnAttached, car, attached, fit)
        if setOk then
            last = made
        else
            Log.warn(("spawning what %s tows: %s"):format(build.name, tostring(made)))
        end
    end
    spawning = false
    if not setOk then
        say(("Spawned %s, but not all it tows."):format(build.name), true)
    elseif not ok then
        say(("Spawned %s, but its parts couldn't be fitted in this game."):format(build.name), true)
    elseif fitted < #build.parts then
        say(("Spawned %s. %d of its %d parts fitted."):format(build.name, fitted, #build.parts), true)
    else
        say(("Spawned %s."):format(build.name))
    end
    refreshHere()
end)

-- What the page asks for --------------------------------------------------------

local asks = {}

asks.list = function(data)
    if type(data.filters) == "table" then
        filters = data.filters
    end
    ask()
end

asks.save = function(data)
    local name = type(data.name) == "string" and data.name or ""
    local car = driven()
    if not car then
        return say("Get in the driver's seat of the car to save.", true)
    end
    local ok, err = pcall(function()
        local rig, close, same = readRig(car)
        local shown, why = pcall(describe, rig, close, same)
        if not shown then
            Log.warn("describing the rig: " .. tostring(why))
        end
        local keep = {}
        if type(data.include) == "table" then
            for _, h in ipairs(data.include) do
                keep[math.tointeger(h) or 0] = true
            end
        else
            for _, e in ipairs(rig) do
                keep[e.handle] = true
            end
        end
        local first, attached = chosen(rig, keep)
        if not first then
            return say("Pick at least one to save.", true)
        end
        Net.toServer("builds:save", name, keyText(first.key), Vehicles.parts(first.handle), attached, first.handle ~= car)
    end)
    if not ok then
        Log.warn("saving: " .. tostring(err))
        say("This car's parts can't be read in this game.", true)
    end
end

asks.spawn = function(data)
    if type(data.id) == "string" and not spawning then
        Net.toServer("builds:spawn", data.id)
    end
end

asks.delete = function(data)
    if type(data.id) == "string" then
        Net.toServer("builds:delete", data.id)
    end
end

asks.close = close

Events.on("ui:message", function(_, data)
    local act = shown and type(data) == "table" and asks[data.ask]
    if act then
        act(data)
    end
end)

-- The save bar follows the player in and out of cars, and trailers and bikes
-- on and off, while the menu is open.
Thread.spawn(function()
    while true do
        Thread.sleep(500)
        if shown then
            refreshHere()
        end
    end
end)

Events.on("resource:stopping", function()
    UI.close()
end)
