--!load: tools/test/lua/f282_environment_model.lua, src/settings/Settings.lua, src/WorkerRoster.lua, src/WorkerSystem.lua, src/WorkerWageDebt.lua, src/WorkerWagePremiums.lua, src/WorkerListenHost.lua
-- WC-165: the unit of "hour worked" for AI helper usage is the OPERATING HOUR, one real
-- hour of a running AI job, settled on the game calendar (Time Guard #11, the one written
-- exception next to rule 10; Worker Costs #165). Before, a helper was billed
-- BILLED_HOURS_PER_DAY (0.5) hours for every GAME day it worked, so the same job cost more
-- at every higher time scale although the vehicle works the same real time.
--
-- THE ENTRY-POINT BAR: the REAL Settings and the REAL WorkerSystem, initialized as the
-- manager does, driven frame by frame through WorkerSystem:update(dt) against the engine's
-- clock model (f282_environment_model.lua). A tick moves the game clock by real ms times the
-- time scale (Environment:update, dt * getEffectiveTimeScale) and the mission clock
-- (BaseMission:update, self.time + dt, only while running) by real ms. The mission mock
-- carries one AI job and a money sink that records every charge.
--
-- Groups:
--   S  one real hour of a running job at time scale 1, 5, 48 and 60: one bill, any scale
--   P  part of an hour, two jobs, a job that stops: the bill follows the real minutes
--   Z  nothing is real work: a paused game, a console set of the clock, a disabled mod
--   M  the mission clock restarts (a reload): nothing billed, nothing negative
--   E  the estimate shown in the UI uses the same unit
--   O  the daily overtime counter is not touched by this change (overtime is not decided)

local HOUR = F282Env.HOUR
local RATE = 2400          -- base wage per operating hour of the Custom rate
local MIN  = 60000         -- one real minute in ms

local function num(x)
    if type(x) ~= "number" then return tostring(x) end
    local r = math.floor(x * 1000 + 0.5) / 1000
    if r == math.floor(r) then return string.format("%d", math.floor(r)) end
    return tostring(r)
end

local charges, jobs, env
local effectiveScale = 1

local function world(opts)
    opts = opts or {}
    env = F282Env.new(opts)
    env.isSunOn = true
    env.timeScale = opts.scale or 1
    effectiveScale = env.timeScale
    env.weather = { getIsRaining = function() return false end }
    charges = {}
    jobs = {}
    for i = 1, (opts.jobs or 1) do
        local vehicle = { getFullName = function() return "Tractor " .. i end }
        jobs[i] = { isRunning = true, startedFarmId = 1, vehicleParameter = { getVehicle = function() return vehicle end } }
    end
    g_currentMission = {
        time = 0,
        environment = env,
        isMissionStarted = true,
        getIsServer = function() return true end,
        getFarmId = function() return 1 end,
        getEffectiveTimeScale = function() return effectiveScale end,
        addMoney = function(_, amount, farmId) charges[#charges + 1] = { amount = amount, farmId = farmId } end,
        aiSystem = { getActiveJobs = function()
            local list = {}
            for _, j in ipairs(jobs) do list[#list + 1] = j end
            return list
        end },
    }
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
    sys:update(16)  -- baseline frame
    return sys
end

--- The job runs for `minutes` real minutes, one frame per real minute.
local function run(sys, minutes)
    for _ = 1, minutes do
        F282Env.tick(env, MIN * env.timeScale)
        sys:update(16)
    end
end

--- Nobody works until the next midnight settles the day (one game hour per frame).
local function toMidnight(sys)
    for _, j in ipairs(jobs) do j.isRunning = false end
    local day = env.currentDay
    local guard = 0
    while env.currentDay == day and guard < 40 do
        F282Env.tick(env, HOUR)
        sys:update(16)
        guard = guard + 1
    end
end

-- Fractions of an hour add up in floating point; the bill floors once, so it may land one
-- unit below the exact value. Compared with a tolerance of one unit, never more.
local function close(got, want) if math.abs(got - want) <= 1 then return want end return got end

local function total()
    local t = 0
    for _, c in ipairs(charges) do t = t + (-c.amount) end
    return t
end

-- ══════════════════════════════════════════════════════════════════════════
-- S. ONE REAL HOUR OF A RUNNING JOB: THE SAME BILL AT EVERY TIME SCALE
-- ══════════════════════════════════════════════════════════════════════════
for _, scale in ipairs({ 1, 5, 48, 60 }) do
    world({ day = 3, hour = 8, scale = scale })
    local sys = system()
    run(sys, 60)
    toMidnight(sys)
    T.eq("S" .. scale .. " one real hour of a running job at time scale " .. scale .. " bills one hour of wage, " ..
        "RATE (before: 0.5 hours per game day, " .. num(RATE * scale / 48) .. ")", close(total(), RATE), RATE)
end

-- ══════════════════════════════════════════════════════════════════════════
-- P. PART OF AN HOUR, TWO JOBS
-- ══════════════════════════════════════════════════════════════════════════
do
    world({ day = 3, hour = 8, scale = 5 })
    local sys = system()
    run(sys, 30)
    toMidnight(sys)
    T.eq("P1 30 real minutes at scale 5 bills half an hour", close(total(), RATE / 2), RATE / 2)
end
do
    world({ day = 3, hour = 8, scale = 5, jobs = 2 })
    local sys = system()
    run(sys, 60)
    toMidnight(sys)
    T.eq("P2 two helpers for one real hour bill two hours of wage", close(total(), 2 * RATE), 2 * RATE)
end
do
    world({ day = 3, hour = 8, scale = 5 })
    local sys = system()
    run(sys, 30)
    jobs[1].isRunning = false
    run(sys, 30)                      -- 30 more real minutes with nobody working
    toMidnight(sys)
    T.eq("P3 the helper that stopped after 30 real minutes is billed 30 minutes, not the idle time after", close(total(), RATE / 2), RATE / 2)
end

do
    world({ day = 3, hour = 8, scale = 5 })
    local sys = system()
    jobs[1].isRunning = false
    run(sys, 30)                      -- 30 real minutes with no job at all
    jobs[1].isRunning = true
    run(sys, 30)
    toMidnight(sys)
    T.eq("P4 a job that starts after 30 idle real minutes is billed from its start only", close(total(), RATE / 2), RATE / 2)
end

-- ══════════════════════════════════════════════════════════════════════════
-- Z. NOTHING IS REAL WORK
-- ══════════════════════════════════════════════════════════════════════════
do
    world({ day = 3, hour = 8, scale = 1 })
    local sys = system()
    run(sys, 30)
    for _ = 1, 600 do sys:update(16) end          -- paused: the mission clock stands still
    run(sys, 30)
    toMidnight(sys)
    T.eq("Z1 frames while the game is paused (mission clock frozen) add no hours", close(total(), RATE), RATE)
end
do
    world({ day = 3, hour = 8, scale = 1 })
    local sys = system()
    run(sys, 30)
    F282Env.consoleCommandSetDayTime(env, 20)       -- the console moves the game clock 11 hours
    sys:update(16)
    toMidnight(sys)
    T.eq("Z2 a console set of the game clock is no work (before: 11 game hours of wage)", close(total(), RATE / 2), RATE / 2)
end
do
    world({ day = 3, hour = 8, scale = 1 })
    local sys = system()
    run(sys, 20)
    sys.settings.enabled = false
    run(sys, 20)                                    -- the mod is off: this span is not billed later
    sys.settings.enabled = true
    run(sys, 20)
    toMidnight(sys)
    T.eq("Z3 a span with the mod disabled is not billed when it is switched on again (the first frame back only baselines: 39 of 60 minutes)", close(total(), RATE * 39 / 60), RATE * 39 / 60)
end

-- ══════════════════════════════════════════════════════════════════════════
-- M. THE MISSION CLOCK RESTARTS
-- ══════════════════════════════════════════════════════════════════════════
do
    world({ day = 3, hour = 8, scale = 1 })
    local sys = system()
    run(sys, 30)
    g_currentMission.time = 0                       -- a value below the last one: a new mission clock
    sys:update(16)
    local before = sys.workerHours[tostring(jobs[1].vehicleParameter:getVehicle())]
    run(sys, 30)
    toMidnight(sys)
    T.eq("M1 a mission clock that moved backwards bills nothing for the jump, never a negative", close(total(), RATE), RATE)
    T.eq("M2 [reached] the hours before the jump were counted", num(before), "0.5")
end
do
    world({ day = 3, hour = 8, scale = 1 })
    local sys = system()
    for _ = 1, 30 do
        F282Env.tick(env, MIN)
        g_currentMission.time = nil                 -- a mission with no clock value
        sys:update(16)
    end
    toMidnight(sys)
    T.eq("M3 no mission clock value at all: nothing billed, no error", total(), 0)
end

-- ══════════════════════════════════════════════════════════════════════════
-- E. THE ESTIMATE
-- ══════════════════════════════════════════════════════════════════════════
do
    world({ day = 3, hour = 8, scale = 60 })
    local sys = system()
    run(sys, 1)
    T.eq("E1 the estimate for a helper that works a whole game day at scale 60 is 24/60 hours of wage", sys:getEstimatedIntervalCost(1), math.floor(RATE * 24 / 60))
    effectiveScale = 0
    T.eq("E2 with the game paused (scale 0) the estimate falls back to the old half hour, no divide by zero", sys:getEstimatedIntervalCost(1), math.floor(RATE * WorkerSystem.BILLED_HOURS_PER_DAY))
    effectiveScale = -1
    T.eq("E4 a negative time scale is no scale: the same fallback, never a negative estimate", sys:getEstimatedIntervalCost(1), math.floor(RATE * WorkerSystem.BILLED_HOURS_PER_DAY))
    effectiveScale = 1
    T.eq("E3 at scale 1 a whole game day is 24 operating hours", sys:getEstimatedIntervalCost(1), math.floor(RATE * 24))
end

-- ══════════════════════════════════════════════════════════════════════════
-- O. OVERTIME IS NOT DECIDED: ITS COUNTER KEEPS THE OLD SCALE
-- ══════════════════════════════════════════════════════════════════════════
do
    world({ day = 3, hour = 8, scale = 1 })
    local sys = system()
    run(sys, 60)
    local id = tostring(jobs[1].vehicleParameter:getVehicle())
    T.eq("O1 one real hour at scale 1 counts 1/24 of a game day = 0.5/24 on the daily counter, as before; the wage hours are 1",
        num(sys.workerDailyHours[id]) .. " " .. num(sys.workerHours[id]), num(0.5 / 24) .. " 1")
end
