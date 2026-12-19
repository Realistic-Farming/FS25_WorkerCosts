--!load: tools/test/lua/f282_environment_model.lua, src/settings/Settings.lua, src/WorkerRoster.lua, src/WorkerSystem.lua, src/WorkerWagePremiums.lua, src/WorkerListenHost.lua
-- WC-AD (R-155, decided on #165): an AutoDrive driver bills the farm that owns the vehicle, at the
-- base rate, for every real hour that AutoDrive is active on it (hourly mode, the only mode left).
-- Before, an AutoDrive driver was free: AutoDrive charges its own fee (MoneyType.AI, to the vehicle's
-- owner farm) every update tick while its state is active, the Worker Costs addMoney hook drops that
-- fee as a helper wage, and getActiveWorkers listed only AI jobs, so nothing took its place.
-- A grain cart that waited 40 real minutes and drove 20 cost 0.
--
-- THE ENTRY-POINT BAR: the REAL Settings and the REAL WorkerSystem, initialized as the manager does,
-- driven frame by frame through WorkerSystem:update(dt) against the engine's clock model. The mission
-- carries the vehicle list (g_currentMission.vehicleSystem.vehicles) and a money sink that records every
-- charge. AutoDrive is read as the game gives it to another mod: vehicle.ad.stateModule:isActive(), the
-- state module's own `vehicle` field, and vehicle:getOwnerFarmId() (read from AutoDrive 3.0.1.4 and
-- probed in game, see the PR).
--
--   A  one real hour of AutoDrive bills one hour at the rate, to the owner farm
--   B  part of an hour; the driver that stops; the inactive state; a driver that restarts
--   C  one bill per vehicle: an AI job on the same vehicle, an NPC job, a trailed harvester
--   D  farms: another farm's vehicle on a machine with a farm, on a multiplayer server, no farm, spectator
--   E  the other mod misbehaves: no state module, isActive raises, a non-boolean answer
--   F  the rate: no level or fatigue (no roster worker), night premium, ProStaffCoOp factor
--   G  the estimate and the roster of active workers count the driver

local HOUR = F282Env.HOUR
local RATE = 2400
local MIN  = 60000

local charges, env, mission, vehicles, jobs
local scale = 5

local function mkVehicle(name, farmId, active)
    local v = { name = name }
    v.getFullName = function() return name end
    v.getOwnerFarmId = function() return farmId end
    v.adActive = active ~= false
    v.ad = {}
    v.ad.stateModule = { vehicle = v, isActive = function(self) return self ~= nil and v.adActive end }   -- a method, as AutoDrive's is
    return v
end

local function world(opts)
    opts = opts or {}
    env = F282Env.new(opts)
    env.isSunOn = opts.night ~= true
    env.timeScale = scale
    env.weather = { getIsRaining = function() return false end }
    charges, vehicles, jobs = {}, {}, {}
    mission = {
        time = 0, environment = env, isMissionStarted = true,
        getIsServer = function() return true end,
        getFarmId = function() return opts.playerFarm or 1 end,
        getEffectiveTimeScale = function() return scale end,
        addMoney = function(_, amount, farmId) charges[#charges + 1] = { amount = amount, farmId = farmId } end,
        aiSystem = { getActiveJobs = function() return jobs end },
        vehicleSystem = { vehicles = vehicles },
        missionDynamicInfo = { isMultiplayer = opts.multiplayer == true },
    }
    g_currentMission = mission
    Logging = { info = function() end, warning = function() end, error = function() end }
    g_i18n.formatMoney = g_i18n.formatMoney or function(_, v) return tostring(v) end
    FarmManager = FarmManager or { SPECTATOR_FARM_ID = 0, GUIDED_TOUR_FARM_ID = 14, INVALID_FARM_ID = 15 }
    MoneyType = MoneyType or { AI = "AI", OTHER = "OTHER" }
end

local function system()
    local settings = Settings.new(nil)
    settings.enabled = true
    settings.debugMode = false
    settings.showNotifications = false
    settings.monthlySalaryEnabled = false
    settings.customRate = RATE
    local sys = WorkerSystem.new(settings, nil)
    sys:initialize()
    sys:update(16)
    return sys
end

local function run(sys, minutes)
    for _ = 1, minutes do
        F282Env.tick(env, MIN * env.timeScale)
        sys:update(16)
    end
end

local function toMidnight(sys)
    for _, j in ipairs(jobs) do j.isRunning = false end             -- nobody works until the next midnight settles the day
    for _, v in ipairs(vehicles) do if v.adActive ~= nil then v.adActive = false end end
    local day = env.currentDay
    local guard = 0
    while env.currentDay == day and guard < 40 do
        F282Env.tick(env, HOUR)
        sys:update(16)
        guard = guard + 1
    end
end

local function close(got, want) if math.abs(got - want) <= 1 then return want end return got end
local function total(farm)
    local t = 0
    for _, c in ipairs(charges) do if farm == nil or c.farmId == farm then t = t + (-c.amount) end end
    return t
end
local function onFarms()
    local by = {}
    for _, c in ipairs(charges) do by[c.farmId] = (by[c.farmId] or 0) - c.amount end
    local keys = {}
    for k in pairs(by) do keys[#keys + 1] = k end
    table.sort(keys)
    local out = {}
    for _, k in ipairs(keys) do out[#out + 1] = k .. "=" .. math.floor(by[k] + 0.5) end
    return table.concat(out, ",")
end
local function aiJob(vehicle, farmId, running)
    local j = { isRunning = running ~= false, startedFarmId = farmId, vehicleParameter = { getVehicle = function() return vehicle end } }
    jobs[#jobs + 1] = j
    return j
end

-- ══════════════════════════════════════════════════════════════════════════
-- A. ONE REAL HOUR
-- ══════════════════════════════════════════════════════════════════════════
for _, sc in ipairs({ 1, 5, 60 }) do
    scale = sc
    world({ day = 3, hour = 8 })
    vehicles[1] = mkVehicle("Grain cart", 1)
    local sys = system()
    run(sys, 60)
    toMidnight(sys)
    T.eq("A1 one real hour of AutoDrive at scale " .. sc .. " bills one hour to farm 1 (before: 0)", close(total(1), RATE) .. ":" .. close(total(), RATE), RATE .. ":" .. RATE)
end
scale = 5

-- ══════════════════════════════════════════════════════════════════════════
-- B. PART OF AN HOUR
-- ══════════════════════════════════════════════════════════════════════════
do
    world({ day = 3, hour = 8 })
    vehicles[1] = mkVehicle("Grain cart", 1)
    local sys = system()
    run(sys, 20)
    toMidnight(sys)
    T.eq("B1 20 real minutes bill a third of an hour", close(total(), RATE / 3), RATE / 3)
end
do
    world({ day = 3, hour = 8 })
    vehicles[1] = mkVehicle("Grain cart", 1)
    local sys = system()
    run(sys, 30)
    vehicles[1].adActive = false
    run(sys, 30)                                  -- stopped: the waiting after is not billed
    toMidnight(sys)
    T.eq("B2 a driver that stops after 30 real minutes bills 30 minutes", close(total(), RATE / 2), RATE / 2)
end
do
    world({ day = 3, hour = 8 })
    vehicles[1] = mkVehicle("Grain cart", 1, false)
    local sys = system()
    run(sys, 40)
    toMidnight(sys)
    T.eq("B3 AutoDrive switched off all day bills nothing", total(), 0)
end
do
    world({ day = 3, hour = 8 })
    vehicles[1] = mkVehicle("Grain cart", 1, false)
    local sys = system()
    run(sys, 30)
    vehicles[1].adActive = true
    run(sys, 30)
    toMidnight(sys)
    T.eq("B4 a driver that starts after 30 idle minutes bills from its start", close(total(), RATE / 2), RATE / 2)
end
do
    world({ day = 3, hour = 8 })
    vehicles[1] = mkVehicle("Grain cart", 1)
    local sys = system()
    run(sys, 30)
    for _ = 1, 600 do sys:update(16) end          -- paused: the mission clock stands still
    run(sys, 30)
    toMidnight(sys)
    T.eq("B5 the game paused while AutoDrive is active adds no hours", close(total(), RATE), RATE)
end

-- ══════════════════════════════════════════════════════════════════════════
-- C. ONE BILL PER VEHICLE
-- ══════════════════════════════════════════════════════════════════════════
do
    world({ day = 3, hour = 8 })
    vehicles[1] = mkVehicle("Tractor", 1)
    aiJob(vehicles[1], 1)
    local sys = system()
    run(sys, 60)
    toMidnight(sys)
    T.eq("C1 a vehicle with a running AI job and an active AutoDrive state bills once (the job)", close(total(), RATE), RATE)
end
do
    world({ day = 3, hour = 8 })
    vehicles[1] = mkVehicle("Tractor", 1)
    local j = aiJob(vehicles[1], 1)
    j.getPricePerMs = function() return 0 end     -- NPCFavor's own zero-price shape: free
    local sys = system()
    run(sys, 60)
    toMidnight(sys)
    T.eq("C2 a vehicle with an NPCFavor job is the job's: no AutoDrive row beside the free job", total(), 0)
end
do
    world({ day = 3, hour = 8 })
    vehicles[1] = mkVehicle("Tractor", 1)
    aiJob(vehicles[1], 1, false)                  -- a job that is not running does not own the vehicle
    local sys = system()
    run(sys, 60)
    toMidnight(sys)
    T.eq("C3 a stopped AI job leaves the vehicle to AutoDrive", close(total(), RATE), RATE)
end
do
    world({ day = 3, hour = 8 })
    local tractor = mkVehicle("Tractor", 1)
    local harvester = { getFullName = function() return "Trailed harvester" end, getOwnerFarmId = function() return 1 end, ad = tractor.ad }
    vehicles[1], vehicles[2] = tractor, harvester     -- AutoDrive shares the tractor's ad table with the attached harvester
    local sys = system()
    run(sys, 60)
    toMidnight(sys)
    T.eq("C4 a trailed harvester that shares the tractor's state is not a second driver", close(total(), RATE), RATE)
end
do
    world({ day = 3, hour = 8 })
    vehicles[1] = mkVehicle("Cart A", 1)
    vehicles[2] = mkVehicle("Cart B", 1)
    local sys = system()
    run(sys, 60)
    toMidnight(sys)
    T.eq("C5 two drivers bill two hours", close(total(), 2 * RATE), 2 * RATE)
end

-- ══════════════════════════════════════════════════════════════════════════
-- D. FARMS
-- ══════════════════════════════════════════════════════════════════════════
do
    world({ day = 3, hour = 8, playerFarm = 1 })
    vehicles[1] = mkVehicle("Contractor cart", 2)
    local sys = system()
    run(sys, 60)
    toMidnight(sys)
    T.eq("D1 single player on farm 1: a driver on farm 2's vehicle is not billed (as for another farm's AI job)", total(), 0)
end
do
    world({ day = 3, hour = 8, playerFarm = 1, multiplayer = true })
    vehicles[1] = mkVehicle("Cart of farm 1", 1)
    vehicles[2] = mkVehicle("Cart of farm 2", 2)
    local sys = system()
    run(sys, 60)
    toMidnight(sys)
    T.eq("D2 a multiplayer server bills each driver to the farm that owns the vehicle", close(total(1), RATE) .. ":" .. close(total(2), RATE), RATE .. ":" .. RATE)
end
do
    world({ day = 3, hour = 8, multiplayer = true })
    mission.getFarmId = function() return nil end     -- dedicated server: no local farm
    vehicles[1] = mkVehicle("Cart of farm 2", 2)
    local sys = system()
    run(sys, 60)
    toMidnight(sys)
    T.eq("D3 a dedicated server bills the owner farm, not the (absent) local farm", close(total(2), RATE) .. ":" .. close(total(), RATE), RATE .. ":" .. RATE)
end
for _, c in ipairs({ { "no farm (nil)", nil }, { "farm 0 (spectator)", 0 }, { "farm 15 (invalid)", 15 }, { "farm 14 (guided tour)", 14 } }) do
    world({ day = 3, hour = 8, multiplayer = true })
    vehicles[1] = mkVehicle("Cart", c[2])
    local sys = system()
    run(sys, 60)
    toMidnight(sys)
    T.eq("D4 a vehicle of " .. c[1] .. " is never billed", total(), 0)
end
do
    world({ day = 3, hour = 8 })
    local v = mkVehicle("Cart", 1)
    v.getOwnerFarmId = nil
    vehicles[1] = v
    local sys = system()
    run(sys, 60)
    toMidnight(sys)
    T.eq("D5 a vehicle with no getOwnerFarmId is skipped, no error", total(), 0)
end

do
    -- a listen host (multiplayer server with a local player): another farm's driver bills only when that farm exists
    world({ day = 3, hour = 8, multiplayer = true, playerFarm = 1 })
    local savedClient, savedFm = g_client, g_farmManager
    g_client = {}
    g_farmManager = { getFarmById = function(_, id) if id == 1 or id == 2 then return {} end return nil end }
    vehicles[1] = mkVehicle("Cart of farm 2", 2)
    vehicles[2] = mkVehicle("Cart of a farm that does not exist", 3)
    local sys = system()
    run(sys, 60)
    toMidnight(sys)
    T.eq("D6 a listen host bills the driver of an existing farm and not the driver of a farm that does not exist", close(total(2), RATE) .. ":" .. total(3), RATE .. ":0")
    g_client, g_farmManager = savedClient, savedFm
end

-- ══════════════════════════════════════════════════════════════════════════
-- E. THE OTHER MOD MISBEHAVES
-- ══════════════════════════════════════════════════════════════════════════
do
    world({ day = 3, hour = 8 })
    vehicles[1] = { getFullName = function() return "No state" end, getOwnerFarmId = function() return 1 end, ad = {} }
    vehicles[2] = { getFullName = function() return "No ad" end, getOwnerFarmId = function() return 1 end }
    local sys = system()
    run(sys, 60)
    toMidnight(sys)
    T.eq("E1 a vehicle with no state module, and one with no ad table, bill nothing", total(), 0)
end
do
    world({ day = 3, hour = 8 })
    local v = mkVehicle("Broken", 1)
    v.ad.stateModule.isActive = function() error("AutoDrive changed") end
    vehicles[1] = v
    local sys = system()
    run(sys, 60)
    toMidnight(sys)
    T.eq("E2 an isActive that raises reads as not driving, the bill of the others goes on", total(), 0)
    vehicles[2] = mkVehicle("Fine", 1)
    run(sys, 60)
    toMidnight(sys)
    T.eq("E2b the next hour, a second healthy driver still bills", close(total(), RATE), RATE)
end
do
    world({ day = 3, hour = 8 })
    local v = mkVehicle("Odd", 1)
    v.ad.stateModule.isActive = function() return 1 end   -- not the boolean true
    vehicles[1] = v
    local sys = system()
    run(sys, 60)
    toMidnight(sys)
    T.eq("E3 only a true answer counts as active", total(), 0)
end
do
    world({ day = 3, hour = 8 })
    g_currentMission.vehicleSystem = nil
    local sys = system()
    run(sys, 5)
    T.eq("E4 no vehicle system (a test or a menu mission): no row, no error", #sys:getActiveWorkers(), 0)
end

do
    world({ day = 3, hour = 8 })
    local v = mkVehicle("Grain cart", 1)
    v.ad.stateModule.vehicle = nil              -- an AutoDrive version that does not name the vehicle: never guess
    local harvester = { getFullName = function() return "Trailed harvester" end, getOwnerFarmId = function() return 1 end, ad = v.ad }
    vehicles[1], vehicles[2] = v, harvester
    local sys = system()
    run(sys, 60)
    toMidnight(sys)
    T.eq("E5 a state module that does not name its vehicle makes no driver (a shared state would bill each implement)", total(), 0)
end
do
    world({ day = 3, hour = 8 })
    mission.aiSystem = nil
    vehicles[1] = mkVehicle("Grain cart", 1)
    local sys = system()
    run(sys, 60)
    toMidnight(sys)
    T.eq("E6 no AI system at all: the driver still bills", close(total(), RATE), RATE)
end
do
    world({ day = 3, hour = 8 })
    mission.aiSystem = { getActiveJobs = function() return nil end }
    vehicles[1] = mkVehicle("Grain cart", 1)
    local sys = system()
    run(sys, 60)
    toMidnight(sys)
    T.eq("E7 a job list of nil is no jobs: the driver still bills", close(total(), RATE), RATE)
end

-- ══════════════════════════════════════════════════════════════════════════
-- F. THE RATE
-- ══════════════════════════════════════════════════════════════════════════
do
    world({ day = 3, hour = 22, night = true })
    vehicles[1] = mkVehicle("Cart", 1)
    local sys = system()
    run(sys, 30)
    toMidnight(sys)
    T.eq("F1 the night premium applies to the driver's hours", close(total(), math.floor(RATE / 2 * WorkerSystem.NIGHT_MULT)), math.floor(RATE / 2 * WorkerSystem.NIGHT_MULT))
end
do
    world({ day = 3, hour = 8 })
    mission.proStaffManager = { getWageModifier = function() return 0.8 end }
    vehicles[1] = mkVehicle("Cart", 1)
    local sys = system()
    run(sys, 60)
    toMidnight(sys)
    T.eq("F2 the ProStaffCoOp wage factor applies to the owner farm's driver", close(total(), RATE * 0.8), RATE * 0.8)
end

do
    -- a roster worker (Master, rested, 10 percent cheaper) is bound to this vehicle by the persistent assignment: the driver is
    -- priced as a driver, at the base rate, and keeps the vehicle's name
    world({ day = 3, hour = 8 })
    vehicles[1] = mkVehicle("Grain cart", 1)
    local sys = system()
    local rw = { uuid = 7, name = "Anna", level = WorkerRoster.LEVEL_MASTER, fatigue = 0 }
    sys.roster = { getWorkerByVehicle = function() return rw end, getWorker = function(_, id) if id == 7 then return rw end return nil end, getAll = function() return {} end }
    local w = sys:getActiveWorkers()
    run(sys, 60)
    local est = sys:getEstimatedIntervalCost(1)
    toMidnight(sys)
    T.eq("F3 a driver on a vehicle with a roster binding bills the base rate, not the roster worker's level, and keeps the vehicle's name",
        close(total(), RATE) .. ":" .. tostring(w[1] and w[1].name) .. ":" .. est, RATE .. ":Grain cart:" .. math.floor(RATE * 24 / scale))
end

do
    -- the same vehicle after an AI job that left its roster uuid in the tables: the estimate still prices the driver as a driver
    world({ day = 3, hour = 8 })
    vehicles[1] = mkVehicle("Grain cart", 1)
    local sys = system()
    local rw = { uuid = 7, name = "Anna", level = WorkerRoster.LEVEL_MASTER, fatigue = 0 }
    sys.roster = { getWorkerByVehicle = function() return rw end, getWorker = function(_, id) if id == 7 then return rw end return nil end, getAll = function() return {} end }
    sys.workerRosterUuid[tostring(vehicles[1])] = 7
    T.eq("F4 the estimate prices a driver at the base rate even when an earlier job left a roster uuid on the vehicle",
        sys:getEstimatedIntervalCost(1), math.floor(RATE * 24 / scale))
end

-- ══════════════════════════════════════════════════════════════════════════
-- G. THE LIST OF ACTIVE WORKERS AND THE ESTIMATE
-- ══════════════════════════════════════════════════════════════════════════
do
    world({ day = 3, hour = 8 })
    vehicles[1] = mkVehicle("Grain cart", 1)
    local sys = system()
    local w = sys:getActiveWorkers()
    T.eq("G1 getActiveWorkers lists the driver with its vehicle, name and farm and no job",
        #w .. ":" .. tostring(w[1] and w[1].vehicle == vehicles[1]) .. ":" .. tostring(w[1] and w[1].name) .. ":" .. tostring(w[1] and w[1].farmId) .. ":" .. tostring(w[1] and w[1].job),
        "1:true:Grain cart:1:nil")
    run(sys, 10)
    local key = tostring(vehicles[1])
    T.eq("G3 the driver's hours and farm are kept for the day's unsettled-wages save (the same tables as an AI row)",
        tostring((sys.workerHours[key] or 0) > 0) .. ":" .. tostring(sys.workerFarmId[key]), "true:1")
    T.eq("G2 the estimate of a day prices the driver: 24 / scale hours", sys:getEstimatedIntervalCost(1), math.floor(RATE * 24 / scale))
end
