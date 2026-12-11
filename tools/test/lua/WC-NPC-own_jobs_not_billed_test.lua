--!load: tools/test/lua/f282_environment_model.lua, src/settings/Settings.lua, src/WorkerRoster.lua, src/WorkerSystem.lua, src/WorkerWageDebt.lua, src/WorkerWagePremiums.lua, src/WorkerListenHost.lua
-- NPC Favor's own NPC jobs are not billed. NPC Favor runs a neighbour's field work as an
-- AI job on a real farm (it borrows the farm to own the field) and puts a price getter on
-- the job OBJECT that returns 0. That only zeroes the game's own fee, which this mod
-- replaces. Before this repair getActiveWorkers listed such a job, so the borrowed farm
-- paid wages at midnight for the neighbour's work.
--
-- THE ENTRY-POINT BAR: the REAL WorkerSystem driven through WorkerSystem:update(dt)
-- against the engine clock model, with the jobs the engine lists in
-- aiSystem:getActiveJobs(). Billing is read from the money the real hook path charges.
--
-- Groups:
--   A  the NPC Favor job shape (own getter, 0) is not billed; a normal job is
--   B  a job CLASS priced at 0 (Courseplay at 0%) is still billed
--   C  a failing getter, a getter with no number, a priced own getter: billed
--   D  a mix: only the player's own helper pays, the NPC job beside it does not
--   E  the lists the screens read (getActiveWorkers, estimate) agree with the bill
--   F  the job ends: nothing left owed; a nil or non-table job does not crash

local HOUR = F282Env.HOUR
local RATE = 2400

local charges, env
local vehicleSeq = 0
local jobs
local function newVehicle(name)
    vehicleSeq = vehicleSeq + 1
    return { getFullName = function() return name or ("Tractor" .. vehicleSeq) end }
end
local function newJob(farm, props)
    local v = newVehicle()
    local j = { isRunning = true, startedFarmId = farm, vehicleParameter = { getVehicle = function() return v end } }
    for k, val in pairs(props or {}) do j[k] = val end
    return j
end
local function world(list)
    env = F282Env.new({ day = 3, hour = 8 })
    env.daysPerPeriod, env.currentDayInPeriod = 28, 5
    charges = {}
    jobs = list
    g_currentMission = {
        time = 0,
        environment = env,
        isMissionStarted = true,
        missionInfo = { savegameDirectory = "/save/slot1" },
        getIsServer = function() return true end,
        getFarmId = function() return 1 end,
        addMoney = function(_, amount, farmId) charges[#charges + 1] = { amount = amount, farmId = farmId } end,
        aiSystem = { getActiveJobs = function() return jobs end },
        hud = { addSideNotification = function() end },
    }
    g_farmManager = { getFarmById = function(_, id) if id == 1 then return { farmId = id } end return nil end }
    Logging = { info = function() end, warning = function() end, error = function() end }
    g_i18n.formatMoney = g_i18n.formatMoney or function(_, v) return tostring(v) end
    FarmManager = FarmManager or { SPECTATOR_FARM_ID = 0, GUIDED_TOUR_FARM_ID = 14, INVALID_FARM_ID = 15 }
    MoneyType = MoneyType or { AI = "AI", OTHER = "OTHER" }
    FSBaseMission = FSBaseMission or {}
end
local function system()
    local settings = Settings.new(nil)
    settings.enabled, settings.debugMode, settings.showNotifications = true, false, false
    settings.monthlySalaryEnabled = false
    settings.customRate = RATE
    local sys = WorkerSystem.new(settings, nil)
    sys.showNotification = function() end
    sys:initialize()
    return sys
end
local function run(sys, n)
    for _ = 1, n do F282Env.tick(env, HOUR); sys:update(16) end
end
local function pay(n) return math.floor(RATE * n * WorkerSystem.BILLED_HOURS_PER_DAY / 24) end
local function total() local t = 0; for _, c in ipairs(charges) do t = t - c.amount end; return t end
--- Work from 08:00 to midnight (16 h) and cross it: the day's bill lands.
local function workDay(list)
    world(list)
    local sys = system()
    sys:update(16)
    run(sys, 17)
    return sys
end
local function npcJob(farm) return newJob(farm, { getPricePerMs = function() return 0 end }) end

-- A
do
    workDay({ newJob(1) })
    T.eq("A1 [reached] a normal helper job of farm 1 is billed", total(), pay(16))
    workDay({ npcJob(1) })
    T.eq("A2 NPC Favor's own job (own getter, 0) on farm 1 is not billed (before: it was)", #charges .. ":" .. total(), "0:0")
    workDay({ newJob(1, { getPricePerMs = function() return -1 end }) })
    T.eq("A3 an own getter below 0 is free as well", #charges, 0)
end
-- B
do
    local classZero = setmetatable(newJob(1), { __index = { getPricePerMs = function() return 0 end } })
    workDay({ classZero })
    T.eq("B1 a job whose CLASS is priced at 0 (Courseplay at 0%) is billed", total(), pay(16))
end
-- C
do
    workDay({ newJob(1, { getPricePerMs = function() error("no price") end }) })
    T.eq("C1 a getter that fails reads as priced", total(), pay(16))
    workDay({ newJob(1, { getPricePerMs = function() return nil end }) })
    T.eq("C2 a getter that returns no number reads as priced", total(), pay(16))
    workDay({ newJob(1, { getPricePerMs = function() return 0.0004 end }) })
    T.eq("C3 an own getter with a price above 0 is billed", total(), pay(16))
    workDay({ newJob(1, { getPricePerMs = function() return 0 / 0 end }) })
    T.eq("C4 an own getter that returns NaN reads as priced", total(), pay(16))
end
do
    -- the getter is called as a method: one that reads the job it is called on works
    workDay({ newJob(1, { npcPrice = 0, getPricePerMs = function(self) return self.npcPrice end }) })
    T.eq("C5 an own getter that reads self (a method call) is free at 0", #charges, 0)
end
-- D
do
    workDay({ newJob(1), npcJob(1), npcJob(1) })
    T.eq("D1 one helper and two NPC jobs on the same farm: one helper's bill", #charges .. ":" .. total(), "1:" .. pay(16))
end
-- E
do
    world({ npcJob(1), newJob(1) })
    local sys = system()
    sys:update(16)
    T.eq("E1 getActiveWorkers lists the player's helper only", #sys:getActiveWorkers(), 1)
    T.eq("E2 the estimate prices one helper", sys:getEstimatedIntervalCost(0), math.floor(sys:calculateLaborCost(sys:getActiveWorkers()[1], WorkerSystem.BILLED_HOURS_PER_DAY, 0, nil, 0)))
    world({ npcJob(1) })
    local sys2 = system()
    sys2:update(16)
    T.eq("E3 only NPC jobs: no worker and a zero estimate", #sys2:getActiveWorkers() .. ":" .. sys2:getEstimatedIntervalCost(0), "0:0")
end
-- F
do
    local j = npcJob(1)
    world({ j })
    local sys = system()
    sys:update(16)
    run(sys, 6)
    j.isRunning = false
    run(sys, 12)
    T.eq("F1 an NPC job that ends leaves nothing to bill", #charges, 0)
    world({ npcJob(1), false, newJob(1) })
    local ok, list = pcall(function() return system():getActiveWorkers() end)
    T.ok("F2 a stray non-table entry in the job list does not crash the list, and the exemption reads it as priced",
        ok and #list == 1 and WorkerSystem._isNpcFreeJob(nil) == false and WorkerSystem._isNpcFreeJob("x") == false, tostring(ok) .. " " .. tostring(list))
end
