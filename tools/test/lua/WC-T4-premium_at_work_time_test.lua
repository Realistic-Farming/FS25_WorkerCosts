--!load: tools/test/lua/f282_environment_model.lua, src/settings/Settings.lua, src/WorkerRoster.lua, src/WorkerSystem.lua, src/WorkerWageDebt.lua, src/WorkerWagePremiums.lua, src/WorkerListenHost.lua
-- WC-T4: the night and rain premiums apply to the hours a helper works at night or in
-- the rain, not to the moment the bill is made. Before this repair calculateLaborCost
-- asked the sun and the rain when it ran, and the bill runs at the day change
-- (midnight), so every day's bill carried the night premium and the rain premium was
-- the rain at 00:00.
--
-- THE ENTRY-POINT BAR: the REAL Settings and the REAL WorkerSystem, initialized as the
-- manager does, driven through WorkerSystem:update(dt) frame by frame against the
-- engine's clock model (f282_environment_model.lua). The mission mock carries one AI
-- job, a money sink that records every charge, the sun flag (environment.isSunOn) and
-- the rain getter (environment.weather:getIsRaining()), which the test sets for each
-- hour the way the engine would show them during that hour.
--
-- Groups:
--   D  day work in the dry, settled at a dark (and rainy) midnight
--   N  night work and mixed day and night work
--   R  rain during the work
--   K  a dismissed helper keeps the factor of the hours it worked
--   M  the monthly flush in the middle of a day, then midnight
--   H  per-hectare mode
--   E  the estimate shown in the UI keeps reading the present moment
--   S  sleep (many fast frames across midnight)

local HOUR = F282Env.HOUR
local RATE = 2400

local function num(x)
    if type(x) ~= "number" then return tostring(x) end
    local r = math.floor(x * 1000 + 0.5) / 1000
    if r == math.floor(r) then return string.format("%d", math.floor(r)) end
    return tostring(r)
end

-- Dollars for n game hours of helper work at RATE with a factor f, as the pipeline
-- floors it (one settlement, one floor). Reads the live constant, so this file does
-- not fix the number of billed hours per game day.
local function pay(n, f)
    return math.floor(RATE * n * WorkerSystem.BILLED_HOURS_PER_DAY / 24 * (f or 1))
end

local charges, job, vehicle, env
local raining = false

local function world(opts)
    env = F282Env.new(opts)
    env.isSunOn = true
    raining = false
    env.weather = { getIsRaining = function() return raining end }
    charges = {}
    vehicle = { getFullName = function() return "Tractor" end }
    job = { isRunning = true, startedFarmId = 1, vehicleParameter = { getVehicle = function() return vehicle end } }
    g_currentMission = {
        time = 0,
        environment = env,
        isMissionStarted = true,
        getIsServer = function() return true end,
        getFarmId = function() return 1 end,
        addMoney = function(_, amount, farmId) charges[#charges + 1] = { amount = amount, farmId = farmId } end,
        aiSystem = { getActiveJobs = function() return { job } end },
    }
    Logging = { info = function() end, warning = function() end, error = function() end }
    g_i18n.formatMoney = g_i18n.formatMoney or function(_, v) return tostring(v) end
    FarmManager = FarmManager or { SPECTATOR_FARM_ID = 0, GUIDED_TOUR_FARM_ID = 14, INVALID_FARM_ID = 15 }
    MoneyType = MoneyType or { AI = "AI", OTHER = "OTHER" }
end

local function system(opts)
    opts = opts or {}
    local settings = Settings.new(nil)
    settings.enabled = true
    settings.debugMode = false
    settings.showNotifications = false
    settings.monthlySalaryEnabled = opts.monthly == true
    settings.customRate = RATE
    if opts.perHectare then settings.costMode = Settings.COST_MODE_PER_HECTARE end
    local sys = WorkerSystem.new(settings, nil)
    sys:initialize()
    sys:update(16)  -- baseline frame
    return sys
end

--- Work n hours, one frame per hour, with the sun and rain as given for those hours.
local function hours(sys, n, sun, rain)
    for _ = 1, n do
        env.isSunOn = sun
        raining = rain == true
        F282Env.tick(env, HOUR)
        sys:update(16)
    end
end

local function total()
    local t = 0
    for _, c in ipairs(charges) do t = t + (-c.amount) end
    return t
end

-- ══════════════════════════════════════════════════════════════════════════
-- D. DAY WORK, DRY, SETTLED AT A DARK AND RAINY MIDNIGHT
-- ══════════════════════════════════════════════════════════════════════════
do
    world({ day = 3, hour = 8 })
    local sys = system()
    hours(sys, 8, true, false)                  -- 08:00-16:00, sun up, dry
    job.isRunning = false                       -- the helper is dismissed at 16:00
    hours(sys, 7, false, false)                 -- 16:00-23:00, nobody works
    T.eq("D1 [reached] nothing is billed before midnight", #charges, 0)
    hours(sys, 1, false, true)                  -- 23:00-00:00: dark and raining at the bill
    T.eq("D2 an 08:00-16:00 dry day shift bills the base rate at a dark, rainy midnight (before: x1.25 x1.15)",
        #charges .. ":" .. total(), "1:" .. pay(8))
end
do
    world({ day = 3, hour = 8 })
    local sys = system()
    hours(sys, 15, true, false)                 -- 08:00-23:00 light, the job runs on
    hours(sys, 1, false, false)                 -- 23:00-24:00 dark: the bill frame is dark
    T.eq("D3 a running helper: 15 light hours at the base rate and only the last, dark hour with the premium", total(),
        math.floor(RATE * WorkerSystem.BILLED_HOURS_PER_DAY / 24 * (15 + WorkerSystem.NIGHT_MULT)))
end

-- ══════════════════════════════════════════════════════════════════════════
-- N. NIGHT WORK
-- ══════════════════════════════════════════════════════════════════════════
do
    world({ day = 3, hour = 20 })
    local sys = system()
    hours(sys, 4, false, false)                 -- 20:00-24:00 dark
    T.eq("N1 four night hours carry the night premium", total(), pay(4, WorkerSystem.NIGHT_MULT))
end
do
    world({ day = 3, hour = 12 })
    local sys = system()
    hours(sys, 8, true, false)                  -- 12:00-20:00 day
    hours(sys, 4, false, false)                 -- 20:00-24:00 night
    local want = math.floor(RATE * WorkerSystem.BILLED_HOURS_PER_DAY / 24 * (8 + 4 * WorkerSystem.NIGHT_MULT))
    T.eq("N2 eight day hours and four night hours: only the night hours carry the premium", total(), want)
end
do
    world({ day = 3, hour = 0 })
    env.dayTime = 1  -- just after midnight
    local sys = system()
    hours(sys, 6, false, false)                 -- 00:00-06:00 night
    hours(sys, 18, true, false)                 -- 06:00-24:00 day
    local want = math.floor(RATE * WorkerSystem.BILLED_HOURS_PER_DAY / 24 * (6 * WorkerSystem.NIGHT_MULT + 18))
    T.eq("N3 a full day (6 dark, 18 light) bills each hour by its own light", total(), want)
    hours(sys, 24, true, false)                 -- the next day: 24 light hours
    T.eq("N4 the factor starts clean on the next day: 24 light hours bill the base rate", #charges .. ":" .. charges[2].amount, "2:" .. (-pay(24)))
end

-- ══════════════════════════════════════════════════════════════════════════
-- R. RAIN DURING THE WORK
-- ══════════════════════════════════════════════════════════════════════════
do
    world({ day = 3, hour = 8 })
    local sys = system()
    hours(sys, 4, true, true)                   -- 08:00-12:00 rain
    hours(sys, 4, true, false)                  -- 12:00-16:00 dry
    job.isRunning = false
    hours(sys, 8, false, false)                 -- dry, dark midnight
    local want = math.floor(RATE * WorkerSystem.BILLED_HOURS_PER_DAY / 24 * (4 * WorkerSystem.WEATHER_MULT + 4))
    T.eq("R1 rain from 08:00 to 12:00 is billed with the rain premium even though midnight is dry (before: no rain premium, x1.25 night)", total(), want)
end
do
    world({ day = 3, hour = 20 })
    local sys = system()
    hours(sys, 2, false, true)                  -- 20:00-22:00 dark and raining
    hours(sys, 2, false, false)                 -- 22:00-24:00 dark and dry
    local f = WorkerSystem.NIGHT_MULT
    local want = math.floor(RATE * WorkerSystem.BILLED_HOURS_PER_DAY / 24 * (2 * f * WorkerSystem.WEATHER_MULT + 2 * f))
    T.eq("R2 night and rain together multiply on the hours where both hold", total(), want)
end

do
    -- The mean of products is not the product of means: 2 h of rain in daylight plus
    -- 2 h of dry night. Per-frame weighting gives (2 x 1.15 + 2 x 1.25) / 4 = 1.2;
    -- separate night and rain shares would give 1.125 x 1.075 = 1.209375.
    world({ day = 3, hour = 18 })
    local sys = system()
    hours(sys, 2, true, true)                   -- 18:00-20:00 light, raining
    hours(sys, 2, false, false)                 -- 20:00-22:00 dark, dry
    job.isRunning = false
    hours(sys, 2, false, false)
    local want = math.floor(RATE * WorkerSystem.BILLED_HOURS_PER_DAY / 24 * (2 * WorkerSystem.WEATHER_MULT + 2 * WorkerSystem.NIGHT_MULT))
    T.eq("R3 rain in daylight and a dry night: each hour carries its own factor (not the product of the two shares)", total(), want)
end

-- ══════════════════════════════════════════════════════════════════════════
-- K. A DISMISSED HELPER KEEPS ITS FACTOR
-- ══════════════════════════════════════════════════════════════════════════
do
    world({ day = 3, hour = 18 })
    local sys = system()
    hours(sys, 2, true, false)                  -- 18:00-20:00 light
    hours(sys, 2, false, false)                 -- 20:00-22:00 dark
    job.isRunning = false
    hours(sys, 2, true, true)                   -- nobody works; the bill frame is "light and raining"
    local want = math.floor(RATE * WorkerSystem.BILLED_HOURS_PER_DAY / 24 * (2 + 2 * WorkerSystem.NIGHT_MULT))
    T.eq("K1 a helper dismissed at 22:00 is billed at midnight by the hours it worked, not by the bill frame", total(), want)
    T.eq("K2 the dismissed row is removed with its factor", tostring(next(sys.workerHours) == nil) .. " " .. tostring(next(sys.workerPremiumHours or {}) == nil), "true true")
end

-- ══════════════════════════════════════════════════════════════════════════
-- M. MONTHLY FLUSH MID-DAY
-- ══════════════════════════════════════════════════════════════════════════
do
    world({ day = 3, hour = 16 })
    local sys = system()
    hours(sys, 4, false, false)                 -- 16:00-20:00 dark
    sys:processWorkerPayments(true)             -- the month-end flush runs this, silent
    local first = total()
    hours(sys, 4, true, false)                  -- 20:00-24:00 light (as the test sets it)
    T.eq("M1 a mid-day flush bills the dark hours with the premium and the later light hours without it",
        first .. " " .. (total() - first), pay(4, WorkerSystem.NIGHT_MULT) .. " " .. pay(4))
end

-- ══════════════════════════════════════════════════════════════════════════
-- H. PER-HECTARE MODE
-- ══════════════════════════════════════════════════════════════════════════
do
    world({ day = 3, hour = 8 })
    local sys = system({ perHectare = true })
    job.getLastHa = function() return 0.5 end  -- 0.5 ha a frame, from after the baseline frame
    hours(sys, 4, true, false)                  -- 4 frames, 2 ha, light
    job.isRunning = false
    hours(sys, 12, false, true)
    T.eq("H1 per-hectare: 2 ha worked in daylight bill at the base rate at a dark, rainy midnight", total(), math.floor(RATE * 2))
end

do
    world({ day = 3, hour = 8 })
    local sys = system({ perHectare = true })
    local ha = 0.5
    job.getLastHa = function() return ha end
    hours(sys, 2, true, false)                  -- 1 ha in daylight
    ha = 1.5
    hours(sys, 2, false, false)                 -- 3 ha in the dark (the clock is not real; the light is)
    job.isRunning = false
    hours(sys, 14, false, false)
    T.eq("H2 per-hectare: the factor is weighted by area (1 ha light, 3 ha dark), not by hours", total(), math.floor(RATE * (1 + 3 * WorkerSystem.NIGHT_MULT)))
end
do
    -- A row with hours but no premium value (a defensive case: the test injects the
    -- row directly) bills at factor 1.0, never at 0.
    world({ day = 3, hour = 20 })
    job.isRunning = false
    local sys = system()
    sys.workerHours["saved:1"] = 6 * WorkerSystem.BILLED_HOURS_PER_DAY / 24
    sys.workerNames["saved:1"] = "Restored"
    sys.workerFarmId["saved:1"] = 1
    hours(sys, 4, false, false)
    T.eq("H3 hours with no premium value bill at factor 1.0 (not 0, not the dark bill frame)", total(), pay(6))
end

-- ══════════════════════════════════════════════════════════════════════════
-- E. THE ESTIMATE
-- ══════════════════════════════════════════════════════════════════════════
do
    world({ day = 3, hour = 8 })
    local sys = system()
    env.isSunOn = false
    local dark = sys:getEstimatedIntervalCost()
    env.isSunOn = true
    local light = sys:getEstimatedIntervalCost()
    T.eq("E1 the UI estimate still prices the present moment (dark x1.25, light x1.0), as before",
        dark .. " " .. light, pay(24, WorkerSystem.NIGHT_MULT) .. " " .. pay(24))
    env.isSunOn = false
    T.eq("E2 calculateLaborCost with no work-time factor keeps reading the present moment (dark: x1.25)", sys:calculateLaborCost({}, 1, 0, nil, nil), math.floor(RATE * WorkerSystem.NIGHT_MULT))
    T.eq("E3 calculateLaborCost with a work-time factor of 1 ignores a dark present moment", sys:calculateLaborCost({}, 1, 0, nil, nil, 1), RATE)
end

do
    world({ day = 3, hour = 8 })
    local sys = system({ perHectare = true })
    job.getLastHa = function() return 0.5 end
    hours(sys, 4, true, false)                  -- 2 ha in daylight
    env.isSunOn = false                         -- the player looks at the dashboard after dark
    T.eq("E4 per-hectare: the estimate prices area already worked at the factor it was worked at, as the bill does",
        sys:getEstimatedIntervalCost(), math.floor(RATE * 2))
end

-- ══════════════════════════════════════════════════════════════════════════
-- S. SLEEP ACROSS MIDNIGHT (many fast frames)
-- ══════════════════════════════════════════════════════════════════════════
do
    world({ day = 3, hour = 14 })
    local sys = system()
    hours(sys, 6, true, false)                  -- 14:00-20:00 light
    -- sleep 20:00 -> 06:00: 600 frames of one game minute, dark until 06:00
    for _ = 1, 600 do
        env.isSunOn = false
        F282Env.tick(env, 60000)
        sys:update(16)
    end
    local want = math.floor(RATE * WorkerSystem.BILLED_HOURS_PER_DAY / 24 * (6 + 4 * WorkerSystem.NIGHT_MULT))
    T.eq("S1 sleeping through midnight bills the day's 6 light and 4 dark hours once", #charges .. ":" .. total(), "1:" .. want)
end
