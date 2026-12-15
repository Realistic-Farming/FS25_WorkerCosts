--!load: tools/test/lua/f282_environment_model.lua, src/settings/Settings.lua, src/WorkerRoster.lua, src/WorkerSystem.lua, src/WorkerWageDebt.lua, src/WorkerWagePremiums.lua, src/WorkerListenHost.lua, src/WorkerUnsettledWages.lua, src/WorkerManager.lua
-- WC-T9: the day's unsettled wages survive a save and load. Before this repair the
-- hours a helper worked since the last midnight lived only in WorkerSystem's runtime
-- tables, so save, quit and load before midnight dropped them: the work was never
-- billed.
--
-- THE ENTRY-POINT BAR: the REAL WorkerSystem driven through WorkerSystem:update(dt)
-- against the engine clock model, the REAL WorkerUnsettledWages save and load, and an
-- in-memory XMLFile with the engine's call shapes (create / loadIfExists / set* /
-- get* with a default / iterate(path, fn(index, key)) / save / delete). A "game" is
-- one mission; a reload is a new WorkerSystem on a new mission with the same
-- savegame folder, as the engine gives a mod after quitting and loading.
--
-- Groups (letters follow the fix brief's acceptance criteria):
--   A  save, reload, midnight: billed once, to the saved farm
--   B  a later save with nothing owed leaves nothing to restore
--   C  dedicated server: the row bills its own farm, not the local farm
--   D  monthly mode: the row goes to the monthly book, no money moves
--   E  the overtime counter survives the first frame after the load
--   F  no "Job Complete" notice for a restored row
--   G  a save without a reload: billed once, rows in memory unchanged
--   H  merged farm and missing farm
--   I  premium values are restored when present
--   J  an old save with no file

local HOUR = F282Env.HOUR
local RATE = 2400

-- ── in-memory savegame folders and the XMLFile call shapes ────────────────────
local DISK = {}
local function newXml(path, root, data)
    local x = { path = path, data = data or {} }
    function x:setString(k, v) self.data[k] = tostring(v) end
    function x:setInt(k, v) self.data[k] = math.floor(v) end
    function x:setFloat(k, v) self.data[k] = v end
    function x:setBool(k, v) self.data[k] = v == true end
    function x:getString(k, d) local v = self.data[k]; if v == nil then return d end; return tostring(v) end
    function x:getInt(k, d) local v = self.data[k]; if v == nil then return d end; return math.floor(tonumber(v)) end
    function x:getFloat(k, d) local v = self.data[k]; if v == nil then return d end; return tonumber(v) end
    function x:getBool(k, d) local v = self.data[k]; if v == nil then return d end; return v == true end
    function x:iterate(path, fn)
        local i = 0
        while true do
            local key = string.format("%s(%d)", path, i)
            local found = false
            for k in pairs(self.data) do
                if k:sub(1, #key + 1) == key .. "#" or k:sub(1, #key + 1) == key .. "." then found = true; break end
            end
            if not found then return end
            if fn(i + 1, key) == false then return end
            i = i + 1
        end
    end
    function x:save() local copy = {}; for k, v in pairs(self.data) do copy[k] = v end; DISK[self.path] = copy end
    function x:delete() end
    return x
end
XMLFile = {
    create = function(_, path, root) return newXml(path, root) end,
    loadIfExists = function(_, path, root)
        if DISK[path] == nil then return nil end
        local copy = {}; for k, v in pairs(DISK[path]) do copy[k] = v end
        return newXml(path, root, copy)
    end,
}
local SAVE_DIR = "/save/slot17"
local FILE = SAVE_DIR .. "/" .. WorkerUnsettledWages.SAVE_FILE

-- ── the world ─────────────────────────────────────────────────────────────────
local charges, notices, env, job, vehicle, infoLines
local function world(opts)
    opts = opts or {}
    env = F282Env.new({ day = opts.day or 3, hour = opts.hour or 8 })
    env.daysPerPeriod, env.currentDayInPeriod = 28, 5   -- not a month end
    charges, notices, infoLines = {}, {}, {}
    vehicle = { getFullName = function() return "Tractor" end }
    job = { isRunning = opts.running ~= false, startedFarmId = opts.farm or 1, vehicleParameter = { getVehicle = function() return vehicle end } }
    g_currentMission = {
        time = 0,
        environment = env,
        isMissionStarted = true,
        missionInfo = { savegameDirectory = SAVE_DIR },
        getIsServer = function() return true end,
        getFarmId = function() if opts.dedicated then return nil end return 1 end,
        addMoney = function(_, amount, farmId) charges[#charges + 1] = { amount = amount, farmId = farmId } end,
        aiSystem = { getActiveJobs = function() return { job } end },
        hud = { addSideNotification = function(_, _, text) notices[#notices + 1] = text end },
    }
    g_farmManager = { getFarmById = function(_, id) if id == 1 or id == 2 or id == 3 then return { farmId = id } end return nil end }
    Logging = { info = function(msg, ...) local ok, l = pcall(string.format, msg, ...); infoLines[#infoLines + 1] = ok and l or msg end,
                warning = function() end, error = function() end }
    g_i18n.formatMoney = g_i18n.formatMoney or function(_, v) return tostring(v) end
    FarmManager = FarmManager or { SPECTATOR_FARM_ID = 0, GUIDED_TOUR_FARM_ID = 14, INVALID_FARM_ID = 15 }
    MoneyType = MoneyType or { AI = "AI", OTHER = "OTHER" }
    FSBaseMission = FSBaseMission or {}
end

local function system(opts)
    opts = opts or {}
    local settings = Settings.new(nil)
    settings.enabled = true
    settings.debugMode = false
    settings.showNotifications = true
    settings.monthlySalaryEnabled = opts.monthly == true
    settings.customRate = RATE
    local sys = WorkerSystem.new(settings, nil)
    sys.showNotification = function(_, title, msg) notices[#notices + 1] = title .. ": " .. msg end
    sys:initialize()
    return sys
end

local function hours(sys, n)
    for _ = 1, n do F282Env.tick(env, HOUR); sys:update(16) end
end

local function pay(n) return math.floor(RATE * n * WorkerSystem.BILLED_HOURS_PER_DAY / 24) end
local function total() local t = 0; for _, c in ipairs(charges) do t = t - c.amount end; return t end

--- Quit and load the same save: a new mission at the saved clock, a new system.
local function reload(opts, savedEnv)
    opts = opts or {}
    opts.day = savedEnv.currentDay
    opts.hour = savedEnv.currentHour
    local keepDisk = DISK
    world(opts)
    DISK = keepDisk
    env.dayTime = savedEnv.dayTime
    env.currentMonotonicDay = savedEnv.currentMonotonicDay
    local sys = system(opts)
    local restored = WorkerUnsettledWages.load(sys, g_currentMission.missionInfo, opts.mergedFarms)
    sys:update(16)  -- first frame after the load: baselines, clears the daily table
    return sys, restored
end

local function snapshotEnv() return { currentDay = env.currentDay, currentHour = env.currentHour, dayTime = env.dayTime, currentMonotonicDay = env.currentMonotonicDay } end

-- ══════════════════════════════════════════════════════════════════════════
-- A. SAVE, RELOAD, MIDNIGHT
-- ══════════════════════════════════════════════════════════════════════════
do
    DISK = {}
    world({ hour = 8 })
    local sys = system()
    sys:update(16)
    hours(sys, 12)                                       -- 08:00-20:00
    T.eq("A1 [reached] twelve hours accrued, nothing billed yet", #charges, 0)
    local n = WorkerUnsettledWages.save(sys, g_currentMission.missionInfo)
    T.eq("A2 the game save writes one row", n, 1)
    local saved = snapshotEnv()
    -- quit, load: the helper does not resume (worst case for the old code)
    local sys2, restored = reload({ running = false }, saved)
    T.eq("A3 the load restores one row", restored, 1)
    hours(sys2, 4)                                       -- 20:00-24:00, nobody works
    T.eq("A4 midnight bills the twelve saved hours once, to farm 1 (before: nothing)",
        #charges .. ":" .. total() .. ":" .. tostring(charges[1] and charges[1].farmId), "1:" .. pay(12) .. ":1")
    hours(sys2, 24)
    T.eq("A5 the next midnight bills nothing more", #charges, 1)
end
do
    -- The helper resumes after the load (AI jobs may resume on the vehicle): the saved
    -- row and the new hours bill once each.
    DISK = {}
    world({ hour = 8 })
    local sys = system()
    sys:update(16)
    hours(sys, 6)                                        -- 08:00-14:00
    WorkerUnsettledWages.save(sys, g_currentMission.missionInfo)
    local sys2 = reload({ running = true }, snapshotEnv())
    hours(sys2, 10)                                      -- 14:00-24:00 the job runs on
    T.eq("A6 a helper that resumes: 6 saved hours + 10 new hours, billed once each", total(), pay(6) + pay(10))
end

-- ══════════════════════════════════════════════════════════════════════════
-- B. A LATER SAVE WITH NOTHING OWED
-- ══════════════════════════════════════════════════════════════════════════
do
    DISK = {}
    world({ hour = 20 })
    local sys = system()
    sys:update(16)
    hours(sys, 2)                                        -- 20:00-22:00
    WorkerUnsettledWages.save(sys, g_currentMission.missionInfo)
    job.isRunning = false
    hours(sys, 3)                                        -- 22:00-01:00: midnight bills the 2 h
    local billed = total()
    local n = WorkerUnsettledWages.save(sys, g_currentMission.missionInfo)
    T.eq("B1 a save after the bill writes the file with zero rows", tostring(n) .. ":" .. tostring(DISK[FILE] ~= nil), "0:true")
    local sys2, restored = reload({ running = false }, snapshotEnv())
    hours(sys2, 30)
    T.eq("B2 loading that save restores nothing and bills nothing again", restored .. ":" .. billed .. ":" .. (total() - 0), "0:" .. pay(2) .. ":0")
end

-- ══════════════════════════════════════════════════════════════════════════
-- C. DEDICATED SERVER, FARM 2
-- ══════════════════════════════════════════════════════════════════════════
do
    DISK = {}
    world({ hour = 8, farm = 2, dedicated = true })
    local sys = system()
    sys:update(16)
    hours(sys, 5)
    WorkerUnsettledWages.save(sys, g_currentMission.missionInfo)
    local sys2 = reload({ running = false, farm = 2, dedicated = true }, snapshotEnv())
    hours(sys2, 16)
    T.eq("C1 dedicated server (no local farm): the restored row bills farm 2", #charges .. ":" .. tostring(charges[1] and charges[1].farmId) .. ":" .. total(), "1:2:" .. pay(5))
end

-- ══════════════════════════════════════════════════════════════════════════
-- D. MONTHLY MODE
-- ══════════════════════════════════════════════════════════════════════════
do
    DISK = {}
    world({ hour = 8 })
    local sys = system({ monthly = true })
    sys:update(16)
    hours(sys, 4)
    WorkerUnsettledWages.save(sys, g_currentMission.missionInfo)
    local sys2 = reload({ running = false, monthly = true }, snapshotEnv())
    hours(sys2, 13)                                      -- past midnight, not a month end
    local booked = 0
    for _, book in pairs(sys2.monthlyCosts) do for _, e in pairs(book) do booked = booked + (e.amount or 0) end end
    T.eq("D1 monthly mode: the restored hours go to the monthly book and no money moves", #charges .. ":" .. booked, "0:" .. pay(4))
end

-- ══════════════════════════════════════════════════════════════════════════
-- E. THE OVERTIME COUNTER
-- ══════════════════════════════════════════════════════════════════════════
do
    DISK = {}
    world({ hour = 8 })
    local sys = system()
    sys:update(16)
    hours(sys, 3)
    local key = tostring(vehicle)
    sys.workerDailyHours[key] = 10                       -- a counter past the threshold
    WorkerUnsettledWages.save(sys, g_currentMission.missionInfo)
    local seen
    local sys2 = reload({ running = false }, snapshotEnv())
    local real = sys2.calculateLaborCost
    sys2.calculateLaborCost = function(self, w, h, ha, r, daily, ...) seen = daily; return real(self, w, h, ha, r, daily, ...) end
    hours(sys2, 14)
    T.eq("E1 the restored overtime counter survives the first frame and reaches the bill", tostring(seen), "10")
end

-- ══════════════════════════════════════════════════════════════════════════
-- F. NO "JOB COMPLETE" NOTICE
-- ══════════════════════════════════════════════════════════════════════════
do
    DISK = {}
    world({ hour = 8 })
    local sys = system()
    sys:update(16)
    hours(sys, 3)
    WorkerUnsettledWages.save(sys, g_currentMission.missionInfo)
    local sys2 = reload({ running = false }, snapshotEnv())
    hours(sys2, 14)
    local jobDone = 0
    for _, n in ipairs(notices) do if n:find("Job Complete", 1, true) then jobDone = jobDone + 1 end end
    T.eq("F1 the restored row is billed without a 'Job Complete' notice", #charges .. ":" .. jobDone, "1:0")
end

-- ══════════════════════════════════════════════════════════════════════════
-- G. A SAVE WITHOUT A RELOAD
-- ══════════════════════════════════════════════════════════════════════════
do
    DISK = {}
    world({ hour = 8 })
    local sys = system()
    sys:update(16)
    hours(sys, 6)
    local before = sys.workerHours[tostring(vehicle)]
    WorkerUnsettledWages.save(sys, g_currentMission.missionInfo)
    T.eq("G1 the save does not change the rows in memory", tostring(sys.workerHours[tostring(vehicle)] == before), "true")
    job.isRunning = false
    hours(sys, 18)
    T.eq("G2 playing on after the save: midnight bills the day once", #charges .. ":" .. total(), "1:" .. pay(6))
end

-- ══════════════════════════════════════════════════════════════════════════
-- H. MERGED AND MISSING FARMS
-- ══════════════════════════════════════════════════════════════════════════
do
    DISK = {}
    world({ hour = 8, farm = 3, dedicated = true })
    local sys = system()
    sys:update(16)
    hours(sys, 4)
    WorkerUnsettledWages.save(sys, g_currentMission.missionInfo)
    local sys2 = reload({ running = false, dedicated = true, mergedFarms = { [3] = 1 } }, snapshotEnv())
    hours(sys2, 14)
    T.eq("H1 a row of a merged farm (3 -> 1) bills the surviving farm", tostring(charges[1] and charges[1].farmId) .. ":" .. total(), "1:" .. pay(4))
end
do
    -- In game, g_farmManager:getFarmById returned nil for farm 1 while the save loads,
    -- so the load must not ask it: the engine double here answers nil for every farm,
    -- and the row must still come back and bill farm 1.
    DISK = {}
    world({ hour = 8 })
    local sys = system()
    sys:update(16)
    hours(sys, 4)
    WorkerUnsettledWages.save(sys, g_currentMission.missionInfo)
    local saved = snapshotEnv()
    local keep = DISK
    world({ running = false, day = saved.currentDay, hour = saved.currentHour })
    DISK = keep
    g_farmManager = { getFarmById = function() return nil end }
    env.dayTime, env.currentMonotonicDay = saved.dayTime, saved.currentMonotonicDay
    local sys2 = system()
    local restored = WorkerUnsettledWages.load(sys2, g_currentMission.missionInfo, nil)
    sys2:update(16)
    hours(sys2, 14)
    T.eq("H2 the load does not depend on getFarmById (nil while loading in game): the row comes back and bills farm 1", restored .. ":" .. #charges .. ":" .. tostring(charges[1] and charges[1].farmId), "1:1:1")
end

-- ══════════════════════════════════════════════════════════════════════════
-- I. PREMIUM VALUES
-- ══════════════════════════════════════════════════════════════════════════
do
    DISK = {}
    world({ hour = 8 })
    local sys = system()
    sys.workerPremiumHours = {}                          -- a build that accrues WC-T4's weighted hours
    sys:update(16)
    hours(sys, 2)
    sys.workerPremiumHours[tostring(vehicle)] = 0.123
    WorkerUnsettledWages.save(sys, g_currentMission.missionInfo)
    local saved = snapshotEnv()
    local keep = DISK
    world({ running = false, day = saved.currentDay, hour = saved.currentHour })
    DISK = keep
    env.dayTime, env.currentMonotonicDay = saved.dayTime, saved.currentMonotonicDay
    local sys2 = system()
    sys2.workerPremiumHours = {}
    WorkerUnsettledWages.load(sys2, g_currentMission.missionInfo, nil)
    local got
    for k, v in pairs(sys2.workerPremiumHours) do if k:find("^saved:") then got = v end end
    T.ok("I1 a saved premium value comes back on the restored row", got ~= nil and math.abs(got - 0.123) < 1e-5, "got " .. tostring(got))
end

-- ══════════════════════════════════════════════════════════════════════════
-- J. AN OLD SAVE
-- ══════════════════════════════════════════════════════════════════════════
do
    DISK = {}
    world({ hour = 8, running = false })
    local sys = system()
    local restored = WorkerUnsettledWages.load(sys, g_currentMission.missionInfo, nil)
    sys:update(16)
    hours(sys, 20)
    T.eq("J1 a save with no unsettled-wages file loads with nothing restored and nothing billed", restored .. ":" .. #charges, "0:0")
end
do
    DISK = {}
    world({ hour = 8 })
    local sys = system()
    sys:update(16)
    hours(sys, 3)
    WorkerUnsettledWages.save(sys, g_currentMission.missionInfo)
    local sys2, first = reload({ running = false }, snapshotEnv())
    local second = WorkerUnsettledWages.load(sys2, g_currentMission.missionInfo, nil)
    hours(sys2, 16)
    T.eq("J2 a second load call in the same session restores nothing (load once): billed once", first .. ":" .. second .. ":" .. total(), "1:0:" .. pay(3))
end

-- ══════════════════════════════════════════════════════════════════════════
-- K. THE WAGE BOOKS ARE WRITTEN ONLY BY THE CAREER SAVE
-- ══════════════════════════════════════════════════════════════════════════
do
    -- A roster command calls saveWorkerData mid-session. If that also wrote the
    -- monthly book, a quit without saving followed by a load of the older save would
    -- carry hours into the book that the older save restores again (billed twice).
    DISK = {}
    world({ hour = 8 })
    local calls = {}
    local fakeSystem = { saveMonthlyState = function() calls[#calls + 1] = "monthly" end,
                         saveWageDebt = function() calls[#calls + 1] = "debt" end }
    local fake = { workerRoster = { save = function() calls[#calls + 1] = "roster" end }, workerSystem = fakeSystem }
    WorkerManager.saveWorkerData(fake)
    T.eq("K1 a mid-session saveWorkerData (roster command) writes the roster only, not the wage books", table.concat(calls, ","), "roster")
    calls = {}
    local orig = WorkerUnsettledWages.save
    WorkerUnsettledWages.save = function() calls[#calls + 1] = "unsettled" end
    WorkerManager.saveWageBooks(fake, g_currentMission.missionInfo)
    WorkerUnsettledWages.save = orig
    T.eq("K2 the career save writes the wage books and the debt", table.concat(calls, ","), "monthly,unsettled,debt")
end

-- ══════════════════════════════════════════════════════════════════════════
-- L. A JOB WITH NO startedFarmId (single player)
-- ══════════════════════════════════════════════════════════════════════════
do
    DISK = {}
    world({ hour = 8 })
    job.startedFarmId = nil                              -- a job type that sets no farm
    local sys = system()
    sys:update(16)
    hours(sys, 4)
    local n = WorkerUnsettledWages.save(sys, g_currentMission.missionInfo)
    local sys2 = reload({ running = false }, snapshotEnv())
    hours(sys2, 14)
    T.eq("L1 single player: a row with no job farm is saved for the farm its bill would charge (the local farm)", n .. ":" .. tostring(charges[1] and charges[1].farmId) .. ":" .. total(), "1:1:" .. pay(4))
end
