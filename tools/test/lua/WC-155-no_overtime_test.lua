--!load: tools/test/lua/f282_environment_model.lua, src/settings/Settings.lua, src/WorkerRoster.lua, src/WorkerSystem.lua, src/WorkerWageDebt.lua, src/WorkerWagePremiums.lua, src/WorkerListenHost.lua
-- WC-155 (R-155, decided on #165): overtime is removed. A helper bills the same rate for
-- every operating hour. Before, calculateLaborCost took a "daily hours" counter and billed
-- the part above 8 hours at x1.5 (a graduated premium: at 10 counted hours the cost rose
-- by (1 - 8/10) x 0.5 = 10 percent). The counter was fed by the GAME clock, half an hour
-- per game day (BILLED_HOURS_PER_DAY), and reset at each midnight, so a helper could pass
-- 8 counted hours only when the game clock jumped 16 or more days inside one frame
-- (a console set of the clock, a mod, a sleep that skips far), and then every hour that
-- the job had worked since the last settlement paid up to 50 percent more.
--
-- THE ENTRY-POINT BAR: the REAL Settings and the REAL WorkerSystem, initialized as the
-- manager does, driven through WorkerSystem:update(dt) against the engine's clock model
-- (f282_environment_model.lua). One running AI job; a money sink records every charge.
-- The game clock jumps N days in ONE frame (the engine's setEnvironmentTime, which a console
-- set, a mod or a far sleep skip reach) while the job has run one real hour (the mission
-- clock moves 3600000 ms): the counter of the old build counted the jump, the wage counts
-- the real hour.
--
--   J1  a jump of 16 game days (8 counted hours: the threshold itself): plain rate (control, same on development)
--   J2  a jump of 17 game days (8.5 counted hours): plain rate
--   J3  a jump of 20 game days (10 counted hours): plain rate
--   J4  a jump of 24 game days (12 counted hours; the runner's Lua has 32 bit integers, 24 days is the most one frame can hold): plain rate
--   J5  two jumps of 20 days in two frames: each settles at its own midnight, plain rate
--   L1  a tired Novice and a Legendary through the same jump: the level discount and the
--       fatigue surcharge still apply, overtime does not
--   P1  the premium factor (night) still applies on a long span
--   R1  8, 12 and 30 real operating hours in one settlement bill the plain rate (no step at 8)
--   S1  the ProStaffCoOp wage factor still applies
--   C1  edge: a zero-hour job bills nothing; a nil roster worker does not raise
--   K1  the constants of the old premium and the daily counter are gone

local DAY = F282Env.DAY
local RATE = 2400

local charges, jobs, env
local function world(opts)
    opts = opts or {}
    env = F282Env.new(opts)
    env.isSunOn = true
    env.timeScale = 48
    env.weather = { getIsRaining = function() return false end }
    charges = {}
    local vehicle = { getFullName = function() return "Tractor" end }
    jobs = { { isRunning = true, startedFarmId = 1, vehicleParameter = { getVehicle = function() return vehicle end } } }
    g_currentMission = {
        time = 0, environment = env, isMissionStarted = true,
        getIsServer = function() return true end,
        getFarmId = function() return 1 end,
        getEffectiveTimeScale = function() return 48 end,
        addMoney = function(_, amount, farmId) charges[#charges + 1] = { amount = amount, farmId = farmId } end,
        aiSystem = { getActiveJobs = function() return { jobs[1] } end },
    }
    Logging = { info = function() end, warning = function() end, error = function() end }
    g_i18n.formatMoney = g_i18n.formatMoney or function(_, v) return tostring(v) end
    FarmManager = FarmManager or { SPECTATOR_FARM_ID = 0, GUIDED_TOUR_FARM_ID = 14, INVALID_FARM_ID = 15 }
    MoneyType = MoneyType or { AI = "AI", OTHER = "OTHER" }
end

local function system(roster)
    local settings = Settings.new(nil)
    settings.enabled = true
    settings.debugMode = false
    settings.showNotifications = false
    settings.monthlySalaryEnabled = false
    settings.customRate = RATE
    local sys = WorkerSystem.new(settings, roster)
    sys:initialize()
    sys:update(16)
    return sys
end

local function total() local t = 0; for _, c in ipairs(charges) do t = t - c.amount end; return t end
local function close(got, want) if math.abs(got - want) <= 1 then return want end return got end

--- One frame in which the game clock moves `days` game days and the mission clock `realMs`.
local function jump(sys, days, realMs)
    F282Env.setEnvironmentTime(env, env.currentMonotonicDay, env.currentDay, env.dayTime + days * DAY, env.daysPerPeriod)
    g_currentMission.time = g_currentMission.time + (realMs or 3600000)
    sys:update(16)
end

-- J. a jump of N game days and one real hour: one operating hour at the plain rate
for _, c in ipairs({ { "J1", 16 }, { "J2", 17 }, { "J3", 20 }, { "J4", 24 } }) do
    world({ day = 3, hour = 8 })
    local sys = system()
    jump(sys, c[2])
    T.eq(c[1] .. " a job that runs through " .. c[2] .. " game days and one real hour bills one operating hour at the plain rate",
        close(total(), RATE), RATE)
end

do
    world({ day = 3, hour = 8 })
    local sys = system()
    jump(sys, 20, 1800000)
    jump(sys, 20, 1800000)
    T.eq("J5 two jumps of 20 days, half a real hour each, bill one operating hour at the plain rate", close(total(), RATE), RATE)
end

-- L. a roster worker: level discount and fatigue surcharge stay, overtime does not
do
    for _, c in ipairs({
        { "tired Novice (fatigue 0.6)", WorkerRoster.LEVEL_NOVICE, 0.6, 1 + 0.6 * WorkerSystem.FATIGUE_SURCHARGE },
        { "rested Experienced", WorkerRoster.LEVEL_EXPERIENCED, 0, WorkerSystem.LEVEL_WAGE_FACTOR[WorkerRoster.LEVEL_EXPERIENCED] },
    }) do
        world({ day = 3, hour = 8 })
        local sys = system()
        local rw = { uuid = 7, level = c[2], fatigue = c[3] }
        local vehicle = jobs[1].vehicleParameter:getVehicle()
        sys.roster = { getWorkerByVehicle = function() return rw end, getWorker = function() return rw end, getAll = function() return {} end }
        jump(sys, 20)
        T.eq("L1 " .. c[1] .. " through a 20 day jump: one hour x its factor, no overtime",
            close(total(), math.floor(RATE * c[4])), math.floor(RATE * c[4]))
    end
end

-- P. the night premium still applies
do
    world({ day = 3, hour = 8 })
    local sys = system()
    env.isSunOn = false
    jump(sys, 20)
    T.eq("P1 night: the premium factor applies to the hour, overtime does not", close(total(), math.floor(RATE * WorkerSystem.NIGHT_MULT)), math.floor(RATE * WorkerSystem.NIGHT_MULT))
end

-- R. a long real shift: no step at eight operating hours either
for _, h in ipairs({ 8, 12, 30 }) do
    world({ day = 3, hour = 8 })
    local sys = system()
    jump(sys, 1, h * 3600000)
    T.eq("R1 " .. h .. " operating hours in one settlement bill " .. h .. " hours at the plain rate", close(total(), RATE * h), RATE * h)
end

-- S. the ProStaffCoOp wage factor is untouched
do
    world({ day = 3, hour = 8 })
    g_currentMission.proStaffManager = { getWageModifier = function() return 0.8 end }
    local sys = system()
    jump(sys, 20)
    T.eq("S1 ProStaffCoOp's 0.8 wage factor applies to the hour through a 20 day jump", close(total(), RATE * 0.8), RATE * 0.8)
    g_currentMission.proStaffManager = nil
end

-- C. edges
do
    world({ day = 3, hour = 8 })
    local sys = system()
    T.eq("C1 zero hours bill zero", sys:calculateLaborCost({}, 0, 0, nil), 0)
    T.eq("C2 no roster worker, no skill: the plain rate", sys:calculateLaborCost({}, 12, 0, nil, 1), RATE * 12)
end

-- K. the old knobs are gone
T.eq("K1 no overtime constants and no daily counter table",
    tostring(WorkerSystem.OVERTIME_HOURS) .. " " .. tostring(WorkerSystem.OVERTIME_MULT) .. " " .. tostring(system().workerDailyHours), "nil nil nil")
