-- The client half against a fake game: lua tests/client.lua .   (any Lua 5.4)
-- The game's vehicles are a table here; natives read and change it. Only
-- headings turn things, which is all a parked rig needs.
local dir = arg[1]

local function check(cond, msg) if not cond then error("FAIL: " .. msg, 2) end print("ok  " .. msg) end
local function near(a, b, eps) return math.abs(a - b) < (eps or 1e-3) end

local PED = 1
-- In this fake a heading is the rotation's yaw plus SHIFT, so code that mixes
-- the two turns things.
local SHIFT = math.pi / 2
local function boot()
    local w = { cars = {}, next = 100, trailers = {}, hookTries = 0, deleted = {}, seat = nil, toServer = {}, ui = {} }
    local handlers, commands = {}, {}
    local env = setmetatable({}, { __index = _G })

    local function car(id) return w.cars[id] or error("no car " .. tostring(id)) end
    local function at(id)
        if id == PED then return w.pedAt end
        local c = car(id)
        if c.on == PED then return w.pedAt end
        if c.on then
            local p = at(c.on)
            local h = w.cars[c.on].heading
            local x, y = c.offset[1], c.offset[2]
            return { p[1] + x * math.cos(h) - y * math.sin(h), p[2] + x * math.sin(h) + y * math.cos(h), p[3] + c.offset[3] }
        end
        return c.pos
    end
    function w.add(key, pos, heading, parts)
        w.next = w.next + 1
        w.cars[w.next] = { key = key, pos = pos, heading = heading or 0, parts = parts or {} }
        return w.next
    end
    w.at = at

    env.PLAYER = { PlayerPedId = function() return PED end }
    env.PED = {
        IsPedInAnyVehicle = function() return w.seat ~= nil end,
        GetVehiclePedIsUsing = function() return w.seat or 0 end,
        SetPedIntoVehicle = function(_, v) w.seat = v end,
    }
    env.VEHICLE = {
        GetPedInVehicleSeat = function(v) return v == w.seat and PED or (w.cars[v] and w.cars[v].driver) or 0 end,
        GetVehicleTrailerVehicle = function(v) local t = w.trailers[v]; return t ~= nil, t or 0 end,
        N_0x2CA2B25AA4F2F072 = function(trailer) w.legsUp = trailer end,
        AttachVehicleToTrailer = function(truck, trailer, radius)
            assert(radius == 0.0, "hooked as the game's scripts do")
            assert(near(w.cars[trailer].heading, w.cars[truck].heading), "turned as the truck first")
            w.hookTries = w.hookTries + 1
            if w.hookTries >= 2 then
                -- The second try holds, and leaves it at right angles, as the game does.
                w.trailers[truck] = trailer
                w.cars[trailer].heading = w.cars[trailer].heading + math.pi / 2
            end
        end,
    }
    env.ENTITY = {
        GetEntityModel = function(e) return car(e).key end,
        GetEntityCoords = function(e) local p = at(e); return { x = p[1], y = p[2], z = p[3] } end,
        GetEntityRotation = function(e, order)
            assert(order == 2)
            local c = car(e)
            return { x = 0, y = 0, z = c.on and (w.cars[c.on].heading + c.turn) or c.heading }
        end,
        GetEntityHeading = function(e) return e == PED and w.pedHeading or car(e).heading + SHIFT end,
        DoesEntityExist = function(e) return w.cars[e] ~= nil end,
        IsEntityDead = function() return false end,
        GetEntityAttachedTo = function(e) return (not car(e).hidden and car(e).on) or 0 end,
        IsEntityAttachedToEntity = function(e, p) return car(e).on == p end,
        IsEntityAttached = function(e) return car(e).on ~= nil end,
        DetachEntity = function(e) car(e).on = nil end,
        AttachEntityToEntity = function(e, p, bone, off, rot, p9, soft, collision, isPed, order)
            assert(bone == 0 and collision == false and order == 2)
            local c = car(e)
            c.on, c.offset, c.turn = p, { off.x, off.y, off.z }, rot.z
        end,
        SetEntityNoCollisionEntity = function(a, b) w.apart = (w.apart or 0) + 1 end,
        SetEntityAsMissionEntity = function() end,
        SetEntityVisible = function(e, on) car(e).visible = on end,
        SetEntityCoordsNoOffset = function(e, p) car(e).pos = { p.x, p.y, p.z } end,
        SetEntityRotation = function(e, r, order) assert(order == 2); car(e).heading = r.z end,
        DeleteEntity = function(e) w.cars[e] = nil; w.deleted[#w.deleted + 1] = e; return 0 end,
    }
    env.PHYSICS = { ActivatePhysics = function(e) w.woken = e end }
    env.Vehicles = {
        spawn = function(key, pos, heading) return w.add(key, { pos.x, pos.y, pos.z }, heading - SHIFT) end,
        nearby = function() local out = {}; for id in pairs(w.cars) do out[#out + 1] = id end; table.sort(out); return out end,
        parts = function(e) return table.move(car(e).parts, 1, #car(e).parts, 1, {}) end,
        addPart = function(e, p)
            -- What was there as each car got its first part.
            w.firstPart = w.firstPart or {}
            if not w.firstPart[e] then
                local hooked = false
                for _, t in pairs(w.trailers or {}) do hooked = true end
                w.firstPart[e] = { on = car(e).on, hooked = hooked }
            end
            -- A part can take another off as it goes on, as a panel brings its own paint.
            local gone = w.knocks and w.knocks[p]
            if gone then env.Vehicles.removePart(e, gone) end
            table.insert(car(e).parts, p); return true
        end,
        removePart = function(e, p)
            for i, x in ipairs(car(e).parts) do if x == p then table.remove(car(e).parts, i) return true end end
            return false
        end,
    }
    env.ENTITY.GetEntityCoords = (function(f) return function(e, alive)
        if e == PED then return { x = w.pedAt[1], y = w.pedAt[2], z = w.pedAt[3] } end
        return f(e, alive)
    end end)(env.ENTITY.GetEntityCoords)
    w.clock = 0
    env.Thread = {
        sleep = function(ms)
            w.clock = w.clock + math.max(ms, 25) -- a tick is about 25 ms
            -- Each tick, a trailer the player can see must be in line with its truck.
            for truck, trailer in pairs(w.trailers) do
                local t, c = w.cars[trailer], w.cars[truck]
                if t and c and t.visible ~= false and math.abs(t.heading - c.heading) > 0.01 then
                    w.seenBent = true
                end
            end
        end,
        spawn = function() end,
    }
    env.Timer = { now = function() return w.clock end }
    env.Log = { info = function() end, warn = function(...) print("WARN", ...) end, error = print, debug = function() end }
    env.Hash = { modelKey = function(name) return #name end }
    env.NAMES = {}
    env.CONFIG = { key = "F5", nameLength = 32, perPage = 8 }
    env.Json = { encode = function(v) return tostring(v) .. tostring(math.random()) end }
    env.UI = { open = function() end, focus = function() end, close = function() end, send = function(d) w.ui[#w.ui + 1] = d end }
    env.Net = { toServer = function(name, ...) w.toServer[#w.toServer + 1] = { name = name, args = { ... } } end }
    env.Events = { on = function(name, fn) handlers[name] = fn end }
    env.Commands = { register = function(def) commands[def.name] = def end }
    assert(loadfile(dir .. "/client.lua", "t", env))()
    commands.builds.run() -- open the menu, so asks are heard
    function w.ask(data) handlers["ui:message"](nil, data) end
    function w.reopen() commands.builds.run(); commands.builds.run() end
    function w.spawn(build) handlers["builds:spawn"](nil, build) end
    return w
end

local SLOT = { 0.51, -0.89, 0.645 }

-- A pickup facing east, towing a bike trailer a little crooked, two bikes on it.
local function rig(w)
    local truck = w.add(0xA1, { 100, 50, 10 }, math.pi / 2, { 1, 2, 3 })
    local trailer = w.add(0xB2, { 0, 0, 0 }, math.pi / 2 + 0.3, { 9 })
    -- 4.744 m behind the truck's middle (its frame's -y), 0.2 m lower
    local h = math.pi / 2
    w.cars[trailer].pos = { 100 + 4.744 * math.sin(h), 50 - 4.744 * math.cos(h), 9.8 }
    w.trailers[truck] = trailer
    local bikes = {}
    for i, x in ipairs({ -SLOT[1], SLOT[1] }) do
        local b = w.add(0xC3, nil, 0, { 40 + i })
        local c = w.cars[b]
        c.on, c.offset, c.turn = trailer, { x, SLOT[2], SLOT[3] }, 0
        c.hidden = i == 2 -- the game names nothing it is attached to; asking finds it
        bikes[i] = b
    end
    local loose = w.add(0xD4, { 300, 300, 0 }, 0, {}) -- not on anything
    -- A third bike resting on the deck, held by nothing.
    local tp = w.cars[trailer].pos
    local resting = w.add(0xC3, { tp[1], tp[2], tp[3] + 0.7 }, w.cars[trailer].heading, { 50 })
    -- And a car parked beside the trailer, which isn't on it.
    w.add(0xE5, { tp[1] + 3 * math.cos(w.cars[trailer].heading), tp[2] + 3 * math.sin(w.cars[trailer].heading), tp[3] + 0.5 }, 0, {})
    w.seat = truck
    return truck, trailer, bikes, loose
end

-- Saving --------------------------------------------------------------------

local w = boot()
local truck, trailer, bikes = rig(w)
w.ask({ ask = "save", name = "Dirt run" })
local sent = w.toServer[#w.toServer]
check(sent and sent.name == "builds:save", "save asks the server")
local name, model, parts, attached, towed = table.unpack(sent.args)
check(name == "Dirt run" and model == "0x00000000000000A1" and #parts == 3 and towed == false, "the truck is the build")
check(#attached == 4, "the trailer, both bikes and one resting on the deck go with it; not the loose one or the one beside")
check(attached[4].link == "fixed" and attached[4].on == 1 and near(attached[4].offset[3], 0.7) and attached[4].parts[1] == 50, "the resting bike is fixed where it stands")
local t = attached[1]
check(t.link == "tow" and t.on == 0 and t.rot == nil, "the trailer is towed by the truck")
check(near(math.sqrt(t.offset[1] ^ 2 + t.offset[2] ^ 2), 4.744) and near(t.offset[3], -0.2), "where it hangs, from the truck's frame")
for i = 2, 3 do
    local b = attached[i]
    check(b.link == "fixed" and b.on == 1 and #b.parts == 1, ("bike %d is fixed on the trailer"):format(i - 1))
    check(near(math.abs(b.offset[1]), SLOT[1]) and near(b.offset[2], SLOT[2]) and near(b.offset[3], SLOT[3]), ("bike %d at its slot"):format(i - 1))
    check(near(math.abs(b.rot[4]), 1), ("bike %d turned as the trailer"):format(i - 1))
end

-- The save bar's tick boxes: the trailer and one bike, without the truck.
w.ask({ ask = "save", name = "Trailer only", include = { trailer, bikes[2] } })
name, model, parts, attached, towed = table.unpack(w.toServer[#w.toServer].args)
check(model == "0x00000000000000B2" and towed == true and #parts == 1, "a trailer saved without its truck is the build")
check(#attached == 1 and attached[1].on == 0 and attached[1].link == "fixed", "with the one bike on it")

-- A bike without its trailer can't be saved alone.
local before = #w.toServer
w.ask({ ask = "save", name = "Bike", include = { bikes[1] } })
check(#w.toServer == before, "nothing to save without what it hangs on")

-- What the save bar is told.
w.reopen()
local hereMsg
for _, m in ipairs(w.ui) do if m.type == "here" then hereMsg = m.here end end
check(hereMsg and #hereMsg.rig == 5 and hereMsg.rig[2].role == "trailer" and hereMsg.rig[3].role == "cargo" and hereMsg.rig[3].on == 2, "the save bar lists the rig")

-- Spawning ------------------------------------------------------------------

w = boot()
w.pedAt, w.pedHeading = { 0, 0, 0 }, 0
local build = {
    name = "Dirt run", model = "0xA1", parts = { 1, 2 },
    attached = {
        { model = "0xB2", parts = { 9 }, on = 0, link = "tow", offset = { 0.3, -4.7, -0.2 } },
        { model = "0xC3", parts = { 41 }, on = 1, link = "fixed", offset = SLOT, rot = { 0, 0, 0, 1 } },
        { model = "0xC3", parts = { 42 }, on = 1, link = "fixed", offset = { -SLOT[1], SLOT[2], SLOT[3] }, rot = { 0, 0, 0, 1 } },
    },
}
w.spawn(build)
local made = {}
for id in pairs(w.cars) do made[#made + 1] = id end
table.sort(made)
check(#made == 4, "the truck, the trailer and both bikes spawn")
local tr, tl, b1, b2 = made[1], made[2], made[3], made[4]
check(w.seat == tr and w.cars[tr].key == 0xA1, "the player drives the truck")
check(w.trailers[tr] == tl and w.hookTries == 2, "the trailer is hooked on, tried again until it held")
local tp, tlp = w.at(tr), w.at(tl)
local yaw = w.cars[tr].heading
local fx, fy = -math.sin(yaw), math.cos(yaw)          -- the truck's forward
local dx, dy = tlp[1] - tp[1], tlp[2] - tp[2]
check(near(dx * fy - dy * fx, 0) and near(dx * fx + dy * fy, -math.sqrt(0.3 ^ 2 + 4.7 ^ 2)), "straight behind the truck")
check(near(w.cars[tl].heading, yaw), "facing the truck's way, by its heading")
check(not w.seenBent and w.cars[tl].visible == true, "never seen bent: hidden until straight, then shown")
check(w.legsUp == tl and w.woken == tl, "legs raised and physics woken, as the game's scripts do")
check(tlp[2] > 0, "and in front of the player")
check(w.cars[b1].on == tl and near(w.cars[b1].offset[1], SLOT[1]) and near(w.cars[b1].offset[3], SLOT[3]), "a bike fixed at its slot")
check(w.cars[b2].on == tl and near(w.cars[b2].offset[1], -SLOT[1]), "the other at the other")
check(w.apart == nil, "no lasting no-collision pair, so a bike let go stands on the deck")
check(#w.cars[b1].parts == 1 and w.cars[b1].parts[1] == 41 and w.cars[tl].parts[1] == 9, "each gets its parts")
check(w.firstPart[tr].hooked == false and w.firstPart[tl].hooked == false, "car and trailer dressed before the hook (the towbar is a part)")
check(w.firstPart[b1].on == tl and w.firstPart[b2].on == tl, "a bike gets its parts once strapped on, not hanging in the air")

-- Parts that knock each other off still all end up on: 2 takes 1 off as
-- it goes on, so fitting goes round again.
w.knocks = { [2] = 1 }
w.spawn({ name = "Paint", model = "0xAA", parts = { 1, 2, 3 }, attached = {} })
local painted
for id, c in pairs(w.cars) do if c.key == 0xAA then painted = c end end
local on = {}
for _, p in ipairs(painted.parts) do on[p] = true end
check(on[1] and on[2] and on[3] and #painted.parts == 3, "parts one takes off another are put back")
w.knocks = nil

-- The next spawn takes the whole rig away first.
w.spawn({ name = "Car", model = "0xAA", parts = {}, attached = {} })
check(#w.deleted == 5 and w.cars[tl] == nil and w.cars[b1] == nil, "the last rig goes, bikes and all (and the painted car)")

-- But a bike someone else rides away on stays.
w = boot()
w.pedAt, w.pedHeading = { 0, 0, 0 }, 0
w.spawn(build)
made = {}
for id in pairs(w.cars) do made[#made + 1] = id end
table.sort(made)
w.cars[made[3]].on, w.cars[made[3]].driver = nil, 77
w.spawn({ name = "Car", model = "0xAA", parts = {}, attached = {} })
check(w.cars[made[3]] ~= nil and #w.deleted == 3, "a bike somebody rides stays")

-- And one somebody has taken away: carried on a shoulder, or strapped on
-- another car.
w = boot()
w.pedAt, w.pedHeading = { 0, 0, 0 }, 0
w.spawn(build)
made = {}
for id in pairs(w.cars) do made[#made + 1] = id end
table.sort(made)
local other = w.add(0xE5, { 50, 50, 0 }, 0, {})
w.cars[made[3]].on = PED
w.cars[made[4]].on = other
w.spawn({ name = "Car", model = "0xAA", parts = {}, attached = {} })
check(w.cars[made[3]] ~= nil and w.cars[made[4]] ~= nil and #w.deleted == 2, "what is fixed to something outside the rig stays")

-- A kayak on the car's own roof rack goes with it and comes back on the roof.
w = boot()
w.pedAt, w.pedHeading = { 0, 0, 0 }, 0
local roofCar = w.add(0xA1, { 10, 20, 1 }, 0, { 1 })
local ROOF = { 0.4, -0.3, 1.1 }
local kayak = w.add(0xF6, nil, 0, { 7 })
w.cars[kayak].on, w.cars[kayak].offset, w.cars[kayak].turn = roofCar, ROOF, math.pi / 2
w.seat = roofCar
w.ask({ ask = "save", name = "Paddle" })
local sent = w.toServer[#w.toServer]
check(sent and sent.name == "builds:save", "a car with a kayak on its roof saves")
local roofAttached = sent and sent.args[4]
check(roofAttached and #roofAttached == 1 and roofAttached[1].on == 0 and roofAttached[1].link == "fixed", "the kayak is fixed on the car")
check(roofAttached and near(roofAttached[1].offset[3], ROOF[3]) and roofAttached[1].parts[1] == 7, "where it sits on the roof, with its parts")
w.seat = nil
w.spawn({ name = "Paddle", model = "0xA1", parts = { 1 }, attached = roofAttached })
local newKayak
for id, c in pairs(w.cars) do
    if c.key == 0xF6 and id ~= kayak then newKayak = id end
end
check(newKayak and w.cars[newKayak].on == w.seat and near(w.cars[newKayak].offset[1], ROOF[1])
    and near(w.cars[newKayak].offset[3], ROOF[3]), "spawning fixes it back on the new car's roof")

-- A trailer set on its own isn't sat in.
w = boot()
w.pedAt, w.pedHeading = { 0, 0, 0 }, 0
w.spawn({ name = "Set", model = "0xB2", parts = {}, towed = true, attached = {
    { model = "0xC3", parts = {}, on = 0, link = "fixed", offset = SLOT, rot = { 0, 0, 0, 1 } } } })
check(w.seat == nil, "nobody sits in a trailer")
print("all passed")
