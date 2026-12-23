-- The half of Saved builds in the player's game: the menu (ui/), reading the
-- car the player drives when they save it, and making a copy when they spawn
-- one. The server keeps every build (server.lua).

local DRIVER = -1

local shown = false
local opened = false       -- the page exists
local filters = { query = "", types = {}, scope = "all", sort = "new", page = 1 }
local last                 -- the car spawned here last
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
local labels = {}
for _, row in ipairs(NAMES) do
    labels[Hash.modelKey(row[1])] = row[2] or row[1]
end

-- Trailers and what rides on them ---------------------------------------------
-- Left empty until attachment sync is done: a build then carries the trailer
-- the car tows and the vehicles strapped to it, and spawns them hitched.

-- What `car` tows, and what rides on that: a list to save with the build.
local function readAttached(car)
    return {}
end

-- Makes `attached` (as readAttached gave it) behind `car`.
local function spawnAttached(car, attached)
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
        return { inCar = true, model = keyText(key), label = labels[key], parts = #parts, attached = #readAttached(car) }
    end)
    if not ok then
        Log.warn("reading the car: " .. tostring(info))
        return { inCar = false }
    end
    return info
end

local function refreshHere()
    send("here", { here = here() })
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

-- Removes the car spawned here before, unless somebody else drives it.
local function removeLast(keep)
    local old = last
    if not old or old == keep then
        return
    end
    local ok, err = pcall(function()
        if not ENTITY.DoesEntityExist(old) then
            return
        end
        local driver = VEHICLE.GetPedInVehicleSeat(old, DRIVER)
        if driver ~= 0 and driver ~= me() then
            return
        end
        if not remove(old) then
            Log.warn("the game wouldn't delete the last car")
        end
    end)
    if not ok then
        Log.warn("removing the last car: " .. tostring(err))
    end
end

-- Makes the car's parts the build's: off with what it has that the build
-- doesn't, then on with the rest, a few a tick (the game is slow at it).
-- Returns how many of the build's parts the car has at the end.
local function fit(car, wanted)
    local want = {}
    for _, part in ipairs(wanted) do
        want[part] = true
    end
    local has = {}
    for _, part in ipairs(Vehicles.parts(car)) do
        has[part] = true
        if not want[part] then
            Vehicles.removePart(car, part)
            Thread.sleep(0)
        end
    end
    for _, part in ipairs(wanted) do
        if not has[part] then
            Vehicles.addPart(car, part)
            Thread.sleep(0)
        end
    end
    -- Some parts bring others along: count what is on now.
    local now, fitted = {}, 0
    for _, part in ipairs(Vehicles.parts(car)) do
        now[part] = true
    end
    for _, part in ipairs(wanted) do
        if now[part] then
            fitted = fitted + 1
        end
    end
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
    say(("Spawning %s."):format(build.name))
    local ok, car = pcall(function()
        local at = ENTITY.GetEntityCoords(ped, true)
        local heading = ENTITY.GetEntityHeading(ped)
        local ahead = driven() and 8.0 or 4.0
        local pos = { x = at.x - ahead * math.sin(heading), y = at.y + ahead * math.cos(heading), z = at.z }
        local key = math.tointeger(tonumber(build.model)) or error("not a model key")
        return Vehicles.spawn(key, pos, heading)
    end)
    if not ok then
        spawning = false
        Log.warn(("spawning %s (%s): %s"):format(build.name, build.model, tostring(car)))
        return say(("Couldn't spawn %s."):format(build.name), true)
    end
    -- The player's own car stays where it was; only a build spawned here goes.
    PED.SetPedIntoVehicle(me(), car, DRIVER)
    removeLast(car)
    last = car

    local fitted, err = 0, nil
    ok, err = pcall(function()
        fitted = fit(car, build.parts)
    end)
    if not ok then
        Log.warn(("fitting %s: %s"):format(build.name, tostring(err)))
    end
    pcall(spawnAttached, car, build.attached)
    spawning = false
    if not ok then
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
        local parts = Vehicles.parts(car)
        readAttached(car) -- nothing yet: see "Trailers" above
        Net.toServer("builds:save", name, keyText(ENTITY.GetEntityModel(car)), parts)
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

-- The save bar follows the player in and out of cars while the menu is open.
Thread.spawn(function()
    local was
    while true do
        Thread.sleep(500)
        if shown then
            local car = driven() or false
            if car ~= was then
                was = car
                refreshHere()
            end
        end
    end
end)

Events.on("resource:stopping", function()
    UI.close()
end)
