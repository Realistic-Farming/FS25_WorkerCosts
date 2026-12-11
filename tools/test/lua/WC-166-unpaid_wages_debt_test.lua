--!load: tools/test/lua/f282_environment_model.lua, src/settings/Settings.lua, src/WorkerRoster.lua, src/WorkerSystem.lua, src/WorkerWageDebt.lua, src/WorkerWagePremiums.lua, src/WorkerListenHost.lua, src/WorkerUnsettledWages.lua, src/WorkerManager.lua, src/gui/WCRosterPanel.lua, src/settings/WorkerSettingsGUI.lua
-- WC-166: unpaid wages become a debt, and a farm with overdue wages cannot start new helpers.
--
-- Before this change Decline put the bill back into the accrual and the next bill took 20%
-- more. A player could press Decline every month: the wages were never paid and every helper
-- kept working. Pay or Escape with too little money charged the full amount and pushed the
-- balance below zero.
--
-- THE ENTRY-POINT BAR. The REAL WorkerSystem is driven the way the game drives it:
--   * the monthly bill: triggerMonthlySalaryDialog, then the dialog's own Pay and Decline
--     callbacks (g_wcSalaryDialog.setData receives them) and executeMonthlySalaryPayment
--     (the Escape path);
--   * the clock: WorkerSystem:update(dt) across game days (F282Env, the engine clock model);
--   * a helper start: the engine's own start request (AIJobStartRequestEvent.run, written
--     below as the engine has it), AISystem:startJob, AIJob:getIsStartable of the five game
--     job classes (the bodies as the engine has them), and the loop test of AIJob:update;
--   * a hire: WorkerManager._doHire;
--   * AutoDrive's Start button: ADInputManager:input_start_stop, as AutoDrive 3.0.1.4 has it;
--   * the save: WorkerSystem:saveWageDebt and loadWageDebt over an in-memory XMLFile.
-- The engine surface is modelled: farms with a balance, addMoney that moves it, a HUD that
-- records its warnings. Nothing of the debt is stubbed.
--
-- Groups (the numbers follow the decisions on issue 166):
--   A  Decline makes a debt; money does not move; the late charge is 20% once
--   B  a later Decline adds, and never moves the due day
--   C  the grace of 2 game days, the warnings, the block (every start path)
--   D  work that runs on, and a looping job that ends at the end of its loop
--   E  hires
--   F  Pay and Escape with too little money
--   G  paying the debt, all or nothing
--   H  save and load, an old save with an unpaid part
--   I  Monthly Salary off, mod off, dedicated server, another farm
--   J  AutoDrive's Start
--   K  the lines on the dialog, the payroll reader
--   L  the roster panel's Pay button and the console command
--   (Courseplay's job class has its own start check: row C20 to C22)

local HOUR = F282Env.HOUR or 3600000
local DAY  = 24 * HOUR

-- ── engine surface ────────────────────────────────────────────────────────────
local DISK = {}
local function newXml(path, data)
    local x = { path = path, data = data or {} }
    function x:setString(k, v) self.data[k] = tostring(v) end
    function x:setInt(k, v) self.data[k] = math.floor(v) end
    function x:setBool(k, v) self.data[k] = v == true end
    function x:getString(k, d) local v = self.data[k]; if v == nil then return d end; return tostring(v) end
    function x:getInt(k, d) local v = self.data[k]; if v == nil then return d end; return math.floor(tonumber(v)) end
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
    function x:save() local c = {}; for k, v in pairs(self.data) do c[k] = v end; DISK[self.path] = c end
    function x:delete() end
    return x
end
XMLFile = {
    create = function(_, path) return newXml(path) end,
    loadIfExists = function(_, path)
        if DISK[path] == nil then return nil end
        local c = {}; for k, v in pairs(DISK[path]) do c[k] = v end
        return newXml(path, c)
    end,
}
local SAVE_DIR = "/save/slot3"

Utils = Utils or {}
-- The engine's Utils.overwrittenFunction: newFunc(self, oldFunc, ...).
Utils.overwrittenFunction = function(oldFunc, newFunc)
    return function(self, ...) return newFunc(self, oldFunc, ...) end
end
FarmManager = { SPECTATOR_FARM_ID = 0, GUIDED_TOUR_FARM_ID = 14, INVALID_FARM_ID = 15 }
MoneyType = { AI = "AI", OTHER = "OTHER" }

local TEXT = {
    wc_debt_started        = "Unpaid wages: %s owed. Pay within %d days, or no new helper can start.",
    wc_debt_warn_tomorrow  = "Unpaid wages: helpers will not start from tomorrow. Pay the %s owed.",
    wc_debt_blocked        = "Unpaid wages: helpers will not start. Pay the %s owed.",
    wc_debt_paid           = "Unpaid wages paid: %s.",
    wc_debt_no_funds       = "Not enough money to pay the %s owed.",
    wc_debt_line           = "Wages owed: %s. No new helpers from day %d.",
    wc_debt_decline_button = "Decline (owed +20%, then no new helpers)",
}
g_i18n.getText = function(_, key) return TEXT[key] or key end
g_i18n.formatMoney = function(_, v) return tostring(v) end

-- The engine's start path (dataS/scripts/ai/events/AIJobStartRequestEvent.lua run, server side,
-- and AISystem:startJob, ai/AISystem.lua:344-352) and the job classes' start checks
-- (ai/jobs/AIJob*.lua getIsStartable; the 5 classes share this body, the permission test
-- first reading the vehicle's owner farm).
local mission, env, farms, notices, charges, started, replies
local function engineClasses()
    local function jobClass()
        local c = { START_ERROR_LIMIT_REACHED = 1, START_ERROR_VEHICLE_DELETED = 2, START_ERROR_NO_PERMISSION = 3, START_ERROR_VEHICLE_IN_USE = 4 }
        c.getIsStartable = function(self, connection)
            local vehicle = self.vehicleParameter:getVehicle()
            if vehicle == nil then
                return false, c.START_ERROR_VEHICLE_DELETED
            elseif not g_currentMission:getHasPlayerPermission("hireAssistant", connection, vehicle:getOwnerFarmId()) then
                return false, c.START_ERROR_NO_PERMISSION
            elseif vehicle:getIsInUse(connection) then
                return false, c.START_ERROR_VEHICLE_IN_USE
            else
                return true, 0
            end
        end
        return c
    end
    AIJobFieldWork, AIJobDeliver, AIJobGoTo, AIJobLoadAndDeliver, AIJobConveyor =
        jobClass(), jobClass(), jobClass(), jobClass(), jobClass()
    -- the two looping classes (AIJobDeliver:350, AIJobLoadAndDeliver:452)
    local function looping(c) c.getIsLooping = function(self) return self.loopingParameter.isLooping end end
    looping(AIJobDeliver); looping(AIJobLoadAndDeliver)
    AISystem = {}
    AISystem.startJob = function(self, job, startFarmId)
        started[#started + 1] = { job = job, farmId = startFarmId }
    end
    -- AIJobStartRequestEvent:run (ai/events/AIJobStartRequestEvent.lua:43-56), server side: the
    -- reply "state 0" goes to the client BEFORE startJob runs, so an error in startJob leaves
    -- the client told "started". The test door below builds the event and the connection.
    replies = {}
    AIJobStartRequestEvent = {}
    AIJobStartRequestEvent.newServerToClient = function(state, jobTypeIndex) return { state = state, jobTypeIndex = jobTypeIndex } end
    AIJobStartRequestEvent.run = function(self, connection)
        if not connection:getIsServer() then
            local startable, state = self.job:getIsStartable(connection)
            if not startable then
                connection:sendEvent(AIJobStartRequestEvent.newServerToClient(state, 1))
                return
            else
                connection:sendEvent(AIJobStartRequestEvent.newServerToClient(0, 1))
                g_currentMission.aiSystem:startJob(self.job, self.startFarmId)
                return
            end
        end
    end
    -- the door: one request from a client, the engine's connection, the reply the client gets
    AIJobStartRunner = function(job, startFarmId)
        local before = #replies
        local conn = { getIsServer = function() return false end,
                       sendEvent = function(_, ev) replies[#replies + 1] = ev end }
        local ev = setmetatable({ job = job, startFarmId = startFarmId }, { __index = AIJobStartRequestEvent })
        ev:run(conn)
        local reply = replies[#replies]
        if #replies == before then return nil, nil end
        return reply.state == 0, reply.state
    end
    -- the loop test of AIJob:update (ai/jobs/AIJob.lua:96-101): a finished last task
    -- starts over only when the job reports it loops.
    AIJobLoopEnd = function(job) return job:getIsLooping() and "next loop" or "job ends" end
end

local function newJob(class, farmId, opts)
    opts = opts or {}
    local vehicle = {
        getOwnerFarmId = function() return farmId end,
        getIsInUse = function() return opts.inUse == true end,
    }
    return setmetatable({ vehicleParameter = { getVehicle = function() return vehicle end },
        loopingParameter = { isLooping = true }, startedFarmId = farmId }, { __index = class })
end

local function world(opts)
    opts = opts or {}
    DISK = {}
    env = F282Env.new({ day = opts.day or 10, hour = 8 })
    env.daysPerPeriod, env.currentDayInPeriod = 28, 5
    if opts.monotonic then env.currentMonotonicDay = opts.monotonic end
    farms = { [1] = { money = opts.money or 100000 }, [2] = { money = 100000 } }
    for _, f in pairs(farms) do f.getBalance = function(self) return self.money end end
    notices, charges, started = {}, {}, {}
    engineClasses()
    mission = {
        environment = env,
        missionInfo = { savegameDirectory = SAVE_DIR },
        getIsServer = function() return true end,
        getFarmId = function() if opts.dedicated then return nil end return opts.localFarm or 1 end,
        getHasPlayerPermission = function() return true end,
        addMoney = function(_, amount, farmId, moneyType)
            charges[#charges + 1] = { amount = amount, farmId = farmId }
            if farms[farmId] then farms[farmId].money = farms[farmId].money + amount end
        end,
        hud = { showBlinkingWarning = function(_, msg) notices[#notices + 1] = msg end },
    }
    mission.aiSystem = setmetatable({}, { __index = AISystem })
    mission.aiJobTypeManager = { getJobTypeIndex = function() return 1 end }
    g_currentMission = mission
    g_farmManager = { getFarmById = function(_, id) return farms[id] end }
    g_client = (not opts.dedicated) and {} or nil
    g_sleepManager = nil
    g_gui = { showDialog = function() end }
    WCSalaryDialog = { CLASS_NAME = "WCSalaryDialog" }
    Logging = { info = function() end, warning = function() end, error = function() end }
    ADInputManager = nil
    FS25_AutoDrive = nil
    getfenv = nil
end

local dialogCalls
local function system(opts)
    opts = opts or {}
    local settings = Settings.new(nil)
    settings.enabled = opts.enabled ~= false
    settings.debugMode = false
    settings.showNotifications = opts.showNotifications == true
    settings.monthlySalaryEnabled = opts.monthly ~= false
    local ws = WorkerSystem.new(settings, nil)
    ws:initialize()
    g_WorkerManager = { workerSystem = ws }
    dialogCalls = {}
    g_wcSalaryDialog = { setData = function(_, entries, total, month, isPenalty, pay, decline)
        dialogCalls[#dialogCalls + 1] = { entries = entries, total = total, pay = pay, decline = decline }
    end, setDebtLine = function(_, line) dialogCalls.debtLine = line; dialogCalls.debtLineSet = true end }
    return ws
end

--- One whole game day passes (the engine clock) and the system ticks.
local function nextDay(ws, n)
    for _ = 1, n or 1 do F282Env.tick(env, DAY); ws:update(16) end
end

--- Issue the monthly bill of the given worker rows to farm 1 and return the dialog's callbacks.
local function issueBill(ws, rows)
    for i, amount in ipairs(rows) do ws:chargeWage("w" .. i, "Worker" .. i, amount, "fixture", true, 1) end
    ws:triggerMonthlySalaryDialog(3)
    return dialogCalls[#dialogCalls]
end

local function money() local t = 0; for _, c in ipairs(charges) do t = t - c.amount end; return t end
local function noticeCount(needle)
    local n = 0
    for _, m in ipairs(notices) do if m:find(needle, 1, true) then n = n + 1 end end
    return n
end
local function group(name, fn)
    local ok, err = pcall(fn)
    if not ok then T.ok(name .. " [group raised: " .. tostring(err) .. "]", false) end
end

-- ══════════════════════════════════════════════════════════════════════════
-- A. DECLINE MAKES A DEBT
-- ══════════════════════════════════════════════════════════════════════════
group("A", function()
    world(); local ws = system()
    local d = issueBill(ws, { 1000 })
    T.eq("A1 the dialog got the bill of 1000", d and d.total, 1000)
    d.decline()
    T.eq("A2 Decline: money does not move", #charges, 0)
    T.eq("A3 Decline: the farm owes the bill plus 20% (1200)", (ws:getWageDebt(1)), 1200)
    T.eq("A4 Decline: the next bill is not marked for another 20%", ws.declinedLastMonth, false)
    T.eq("A5 Decline: nothing returns to the accrual", ws:_accrualTotal(), 0)
    T.eq("A6 Decline: the bill is closed", next(ws.salaryBills), nil)
    T.eq("A7 Decline: a notice says the amount and the grace", noticeCount("1200 owed. Pay within 2 days"), 1)

    -- the 20% is the floor of each worker row, as the bill already priced it
    world(); ws = system()
    d = issueBill(ws, { 333, 667 })
    d.decline()
    T.eq("A8 the late charge is the floor of each row: 399 + 800", (ws:getWageDebt(1)), 1199)

    -- a bill that already carries the old penalty (an older save declined last month) gets no second 20%
    world(); ws = system()
    ws.declinedLastMonth = true
    d = issueBill(ws, { 1000 })
    T.eq("A9 the bill carrying the old penalty is 1200", d.total, 1200)
    d.decline()
    T.eq("A10 one late charge only: the debt is 1200, not 1440", (ws:getWageDebt(1)), 1200)

    -- notices do not depend on the notifications setting
    world(); ws = system({ showNotifications = false })
    issueBill(ws, { 1000 }).decline()
    T.eq("A11 the debt notice shows with notifications off", noticeCount("owed"), 1)
end)

-- ══════════════════════════════════════════════════════════════════════════
-- B. A LATER DECLINE ADDS AND NEVER MOVES THE DUE DAY
-- ══════════════════════════════════════════════════════════════════════════
group("B", function()
    world({ monotonic = 100, day = 10 }); local ws = system()
    ws:update(16)
    issueBill(ws, { 1000 }).decline()
    local _, block1, due1 = ws:getWageDebt(1)
    T.eq("B1 due day is the day of the bill (monotonic 100)", due1, 100)
    T.eq("B2 block day is due day + 2", block1, 102)
    nextDay(ws, 1)
    issueBill(ws, { 500 }).decline()
    local owed, block2, due2 = ws:getWageDebt(1)
    T.eq("B3 a second Decline adds: 1200 + 600", owed, 1800)
    T.eq("B4 a second Decline does not move the due day", due2, 100)
    T.eq("B5 a second Decline does not move the block day", block2, 102)
    -- the clock is the monotonic day, never the calendar day that wraps at a year
    env.currentDay = 2
    T.eq("B6 the day counted is the monotonic day, not currentDay", ws:_calendarDay(), 101)
    -- the due day is the day the bill was issued, even when Decline comes later
    world({ monotonic = 200 }); ws = system(); ws:update(16)
    local d = issueBill(ws, { 1000 })
    nextDay(ws, 1)
    d.decline()
    local _, block3, due3 = ws:getWageDebt(1)
    T.eq("B7 a Decline a day after the bill is due on the bill's day", due3, 200)
    T.eq("B8 and the block is 2 days after the bill's day", block3, 202)
end)

-- ══════════════════════════════════════════════════════════════════════════
-- C. GRACE, WARNINGS, THE BLOCK ON EVERY START PATH
-- ══════════════════════════════════════════════════════════════════════════
group("C", function()
    world({ monotonic = 10 }); local ws = system(); ws:update(16)
    issueBill(ws, { 1000 }).decline()      -- day 10: owed 1200
    notices = {}
    local classes = { "AIJobFieldWork", "AIJobDeliver", "AIJobGoTo", "AIJobLoadAndDeliver", "AIJobConveyor" }
    local function startAll(tag, expectStart)
        for _, name in ipairs(classes) do
            local job = newJob(_G[name], 1)
            local ok, state = AIJobStartRunner(job, 1)
            T.eq(string.format("%s %s start request %s", tag, name, expectStart and "starts" or "is refused"), ok, expectStart)
            if not expectStart then
                T.eq(tag .. " " .. name .. " refusal is the engine's NO_PERMISSION (3)", state, 3)
            end
            -- the job class's own start check (a mod that asks the job before it sends the request)
            local before = #notices
            local startable, why = newJob(_G[name], 1):getIsStartable({})
            T.eq(string.format("%s %s getIsStartable %s", tag, name, expectStart and "passes" or "refuses"), startable, expectStart)
            if not expectStart then
                T.eq(tag .. " " .. name .. " getIsStartable gives NO_PERMISSION (3)", why, 3)
                T.eq(tag .. " " .. name .. " getIsStartable shows our notice", #notices - before, 1)
            end
        end
    end
    T.eq("C1 day 10: not blocked", ws:isWageBlocked(1), false)
    startAll("C2 day 10 (grace)", true)
    started = {}
    nextDay(ws, 1)
    T.eq("C3 day 11: not blocked", ws:isWageBlocked(1), false)
    T.eq("C4 day 11: warning that the block starts tomorrow", noticeCount("from tomorrow"), 1)
    nextDay(ws, 0); ws:update(16); ws:update(16)
    T.eq("C5 day 11: the warning shows once", noticeCount("from tomorrow"), 1)
    startAll("C6 day 11 (grace)", true)
    started = {}
    nextDay(ws, 1)
    T.eq("C7 day 12: blocked", ws:isWageBlocked(1), true)
    ws:update(16); ws:update(16)
    T.eq("C8 day 12: the block-day notice shows once, however often the system ticks", noticeCount("helpers will not start. Pay"), 1)
    notices = {}
    startAll("C9 day 12 (block)", false)
    T.eq("C10 each refusal shows our notice (5 requests + 5 direct checks)", noticeCount("Pay the 1200 owed"), 10)
    T.eq("C11 a refused request never reached startJob", #started, 0)

    -- a direct startJob call (a mod): an error, and no start
    notices = {}
    local ok, err = pcall(function() g_currentMission.aiSystem:startJob(newJob(AIJobFieldWork, 1), 1) end)
    T.eq("C12 a direct startJob of a blocked farm raises an error", ok, false)
    T.ok("C13 the error says why", tostring(err):find("unpaid wages", 1, true) ~= nil, tostring(err))
    T.eq("C14 and nothing started", #started, 0)
    T.eq("C15 and our notice shows", noticeCount("Pay the 1200 owed"), 1)

    -- other farms and non-farm helpers are not affected
    local ok2 = AIJobStartRunner(newJob(AIJobFieldWork, 2), 2)
    T.eq("C16 another farm's helper starts", ok2, true)
    ok2 = pcall(function() g_currentMission.aiSystem:startJob(newJob(AIJobFieldWork, FarmManager.SPECTATOR_FARM_ID), FarmManager.SPECTATOR_FARM_ID) end)
    T.eq("C17 a helper on the spectator farm (an NPC mod's own job) starts", ok2, true)

    -- the engine's own refusals still come first
    local busy = AIJobStartRunner(newJob(AIJobFieldWork, 1, { inUse = true }), 1)
    T.eq("C18 a vehicle in use is refused by the engine as before", busy, false)

    -- Courseplay's job class (CpAIJob) extends AIJob and has its OWN getIsStartable that the
    -- wrappers on the five game classes never see: only the startJob guard stops it.
    local CpJob = { getIsStartable = function(self)
        return true, 0   -- permission, vehicle and use checks as the mod has them: all pass
    end }
    local cpJob = setmetatable({ vehicleParameter = newJob(AIJobFieldWork, 1).vehicleParameter }, { __index = CpJob })
    notices = {}; started = {}; replies = {}
    local cpRan, cpOk, cpState = pcall(AIJobStartRunner, cpJob, 1)
    T.eq("C20 a Courseplay-style job (own start check) is refused without a Lua error", cpRan, true)
    T.eq("C20b and the client is told no, with the engine's NO_PERMISSION (3)", cpState, 3)
    T.eq("C21 and nothing started", #started, 0)
    T.eq("C22 and our notice shows once", noticeCount("Pay the 1200 owed"), 1)
    T.eq("C23 and the client was never told 'started' first", #replies, 1)

    -- installing twice does not stack the wrapper (one notice per refusal)
    ws:installWageDebtHooks(); ws:installWageDebtHooks()
    notices = {}
    AIJobStartRunner(newJob(AIJobFieldWork, 1), 1)
    T.eq("C19 hooks installed again still give one notice per refusal", #notices, 1)
end)

group("C2", function()
    -- days skipped (sleep, a load on a later day): the block notice shows on the first tick after the block day
    world({ monotonic = 10 }); local ws = system(); ws:update(16)
    issueBill(ws, { 1000 }).decline()
    notices = {}
    env.currentMonotonicDay = 14; env.currentDay = 14
    ws:update(16); ws:update(16)
    T.eq("C24 days skipped past the block day: the block notice shows once", noticeCount("helpers will not start. Pay"), 1)
    T.eq("C25 days skipped: blocked", ws:isWageBlocked(1), true)
    -- a damaged due day (a hand-edited save) gets its full grace, not a block at once
    world({ monotonic = 40 }); ws = system()
    DISK[SAVE_DIR .. "/" .. WorkerWageDebt.SAVE_FILE] = { ["workerWageDebt#version"] = "1",
        ["workerWageDebt.debt(0)#farmId"] = 1, ["workerWageDebt.debt(0)#owed"] = 500 }
    ws:loadWageDebt(mission.missionInfo)
    local owed, block, due = ws:getWageDebt(1)
    T.eq("C26 a debt row with no due day is due today", due, 40)
    T.eq("C27 and is not blocked at once", ws:isWageBlocked(1), false)
end)

-- ══════════════════════════════════════════════════════════════════════════
-- D. WORK THAT RUNS ON, AND A LOOPING JOB
-- ══════════════════════════════════════════════════════════════════════════
group("D", function()
    world({ monotonic = 10 }); local ws = system(); ws:update(16)
    -- a helper that started before the block
    local running = newJob(AIJobFieldWork, 1)
    local ok = AIJobStartRunner(running, 1)
    T.eq("D1 a helper starts before any debt", ok, true)
    local deliver = newJob(AIJobDeliver, 1)
    local loadDeliver = newJob(AIJobLoadAndDeliver, 1)
    T.eq("D2 a looping job loops while nothing is owed", AIJobLoopEnd(deliver), "next loop")
    issueBill(ws, { 1000 }).decline()
    T.eq("D3 in the grace a looping job still loops", AIJobLoopEnd(deliver), "next loop")
    nextDay(ws, 2)
    T.eq("D4 blocked: Deliver ends at the end of its loop", AIJobLoopEnd(deliver), "job ends")
    T.eq("D5 blocked: Load and Deliver ends at the end of its loop", AIJobLoopEnd(loadDeliver), "job ends")
    T.eq("D6 blocked: another farm's looping job still loops", AIJobLoopEnd(newJob(AIJobDeliver, 2)), "next loop")
    -- a job that does not loop is not changed
    deliver.loopingParameter.isLooping = false
    T.eq("D7 a job that never looped still ends", AIJobLoopEnd(deliver), "job ends")
    -- the running field job is not stopped by the block: no job is touched, no stop call exists
    T.eq("D8 the helper at work is not touched: still the one start from before the debt", #started, 1)
    -- paying the debt gives the loop back
    deliver.loopingParameter.isLooping = true
    ws:payWageDebt(1)
    T.eq("D9 after Pay a looping job loops again", AIJobLoopEnd(deliver), "next loop")
end)

-- ══════════════════════════════════════════════════════════════════════════
-- E. HIRES
-- ══════════════════════════════════════════════════════════════════════════
group("E", function()
    world({ monotonic = 10 }); local ws = system(); ws:update(16)
    local hires = 0
    local mgr = {
        workerSystem = ws,
        getRecruitPool = function() return { { name = "Ann", level = 1 } } end,
        _rolloverHireDay = function() end,
        _generateRecruit = function() return { name = "Mira", level = 1 } end,
        workerRoster = { hiredToday = 0, createWorker = function() hires = hires + 1; return { uuid = hires } end, recomputeLevel = function() end },
    }
    T.eq("E1 a hire works with no debt", WorkerManager._doHire(mgr, 1, 1), true)
    issueBill(ws, { 1000 }).decline()
    T.eq("E2 a hire works in the grace", WorkerManager._doHire(mgr, 1, 1), true)
    nextDay(ws, 2)
    notices = {}
    local before = hires
    T.eq("E3 a hire is refused while blocked", WorkerManager._doHire(mgr, 1, 1), false)
    T.eq("E4 and nobody is hired", hires, before)
    T.eq("E5 and our notice shows", noticeCount("Pay the 1200 owed"), 1)
    T.eq("E6 a hire for another farm works", WorkerManager._doHire(mgr, 1, 2), true)
    ws:payWageDebt(1)
    T.eq("E7 after Pay a hire works", WorkerManager._doHire(mgr, 1, 1), true)
end)

-- ══════════════════════════════════════════════════════════════════════════
-- F. PAY AND ESCAPE WITH TOO LITTLE MONEY
-- ══════════════════════════════════════════════════════════════════════════
group("F", function()
    world({ money = 100 }); local ws = system()
    local d = issueBill(ws, { 5000 })
    d.pay()
    T.eq("F1 Pay with 100 against 5000: nothing is charged", #charges, 0)
    T.eq("F2 the balance does not go below zero", farms[1].money, 100)
    T.eq("F3 the bill is a debt at 5000, with no late charge", (ws:getWageDebt(1)), 5000)
    T.eq("F4 the notice says what is owed", noticeCount("5000 owed"), 1)

    -- Escape pays (the dialog's back button calls executeMonthlySalaryPayment)
    world({ money = 100 }); ws = system()
    issueBill(ws, { 5000 })
    ws:executeMonthlySalaryPayment()
    T.eq("F5 Escape with too little money: nothing charged", #charges, 0)
    T.eq("F6 Escape with too little money: a debt of 5000", (ws:getWageDebt(1)), 5000)

    -- enough money: the normal charge, no debt
    world({ money = 5000 }); ws = system()
    issueBill(ws, { 5000 }).pay()
    T.eq("F7 exactly enough money: the bill is charged", money(), 5000)
    T.eq("F8 and no debt", ws:getWageDebt(1), nil)
    world({ money = 10000 }); ws = system()
    issueBill(ws, { 5000 }).pay()
    T.eq("F9 more than enough: charged, balance 5000 left", farms[1].money, 5000)

    -- the debt of a short Pay blocks like any debt
    world({ money = 100, monotonic = 50 }); ws = system(); ws:update(16)
    issueBill(ws, { 5000 }).pay()
    nextDay(ws, 2)
    T.eq("F10 a short-pay debt blocks after the grace", AIJobStartRunner(newJob(AIJobFieldWork, 1), 1), false)
end)

-- ══════════════════════════════════════════════════════════════════════════
-- G. PAYING THE DEBT
-- ══════════════════════════════════════════════════════════════════════════
group("G", function()
    world({ monotonic = 10 }); local ws = system(); ws:update(16)
    issueBill(ws, { 1000 }).decline()
    nextDay(ws, 2)
    T.eq("G1 blocked", ws:isWageBlocked(1), true)
    local paid, why = ws:payWageDebt(1)
    T.eq("G2 pay succeeds", paid, true)
    T.eq("G3 the debt of 1200 is charged", money(), 1200)
    T.eq("G4 the debt is gone", ws:getWageDebt(1), nil)
    T.eq("G5 the block stops at once", ws:isWageBlocked(1), false)
    T.eq("G6 a helper starts at once", AIJobStartRunner(newJob(AIJobFieldWork, 1), 1), true)
    T.eq("G7 paying again with nothing owed is a no-op", select(2, ws:payWageDebt(1)), "none")
    T.eq("G8 and charges nothing more", money(), 1200)

    -- all or nothing
    world({ monotonic = 10, money = 100 }); ws = system(); ws:update(16)
    issueBill(ws, { 1000 }).decline()
    nextDay(ws, 2)
    notices = {}
    paid, why = ws:payWageDebt(1)
    T.eq("G9 too little money: nothing is paid", paid, false)
    T.eq("G10 reason is funds", why, "funds")
    T.eq("G11 no money moved", #charges, 0)
    T.eq("G12 the debt stays whole", (ws:getWageDebt(1)), 1200)
    T.eq("G13 the player is told", noticeCount("Not enough money"), 1)
    farms[1].money = 1200
    T.eq("G14 exactly the debt is enough", (ws:payWageDebt(1)), true)
    T.eq("G15 the balance is zero, not negative", farms[1].money, 0)
end)

-- ══════════════════════════════════════════════════════════════════════════
-- H. SAVE AND LOAD
-- ══════════════════════════════════════════════════════════════════════════
group("H", function()
    world({ monotonic = 10 }); local ws = system(); ws:update(16)
    issueBill(ws, { 1000 }).decline()
    ws:saveWageDebt(mission.missionInfo)
    local keep = DISK
    nextDay(ws, 1)
    local envDay = env.currentMonotonicDay
    world({ monotonic = envDay }); DISK = keep
    local ws2 = system()
    T.eq("H2 load: the file restores the debt", ws2:loadWageDebt(mission.missionInfo), true)
    local owed, block, due = ws2:getWageDebt(1)
    T.eq("H3 the amount is kept", owed, 1200)
    T.eq("H4 the due day is kept (10, not the day of the load)", due, 10)
    T.eq("H5 the block day is kept", block, 12)
    nextDay(ws2, 1)
    T.eq("H6 the block starts on the saved day after the load", ws2:isWageBlocked(1), true)

    -- paid since: the next save writes zero rows, so an older file cannot bring it back
    DISK = keep
    ws2:payWageDebt(1)
    ws2:saveWageDebt(mission.missionInfo)
    local ws3 = system()
    ws3:loadWageDebt(mission.missionInfo)
    T.eq("H7 a debt paid before the save does not come back", ws3:getWageDebt(1), nil)

    -- a save with no file (an older version): no debt, no error
    DISK = {}
    local ws4 = system()
    T.eq("H8 no file: loadWageDebt reports nothing to restore", ws4:loadWageDebt(mission.missionInfo), false)
    T.eq("H9 no file: no debt", ws4:getWageDebt(1), nil)

    -- merged farms (MP to SP): the debt follows the surviving farm
    world({ monotonic = 10 }); ws = system(); ws:update(16)
    ws:addWageDebt(2, 700, 10)
    ws:saveWageDebt(mission.missionInfo)
    local keep2 = DISK
    world({ monotonic = 10 }); DISK = keep2
    local ws5 = system()
    ws5:loadWageDebt(mission.missionInfo, { [2] = 1 })
    T.eq("H10 a merged farm's debt moves to the surviving farm", (ws5:getWageDebt(1)), 700)
end)
group("H3", function()
    -- an older save with a part still UNPAID (the bill's dialog was open at the save)
    world({ monotonic = 300 }); local ws = system()
    ws.salaryBills[4] = { id = 4, issuedYear = 1, issuedPeriod = 2, penaltyApplied = false, parts = {
        { farmId = 1, baseRows = { { key = "w1", name = "Ann", amount = 800 } }, base = 800, final = 800, remaining = 800, status = WorkerSystem.PART_UNPAID } } }
    ws:update(16)
    local owed, block, due = ws:getWageDebt(1)
    T.eq("H12 an old unpaid part becomes a debt of its amount", owed, 800)
    T.eq("H13 due on the day of the load", due, 300)
    T.eq("H14 blocking 2 days after the load", block, 302)
    T.eq("H15 the part is closed, the bill dropped", next(ws.salaryBills), nil)
    T.eq("H16 no money moved", #charges, 0)
    -- the bill that is open in the dialog now is not adopted
    world({ monotonic = 300 }); ws = system()
    issueBill(ws, { 1000 })
    ws:update(16); ws:update(16)
    T.eq("H17 a bill open in the dialog is not a debt", ws:getWageDebt(1), nil)
end)

-- ══════════════════════════════════════════════════════════════════════════
-- I. MONTHLY SALARY OFF, MOD OFF, DEDICATED, ANOTHER FARM
-- ══════════════════════════════════════════════════════════════════════════
group("I", function()
    world({ monotonic = 10 }); local ws = system(); ws:update(16)
    issueBill(ws, { 1000 }).decline()
    ws.settings.monthlySalaryEnabled = false
    nextDay(ws, 2)
    T.eq("I1 Monthly Salary off keeps the debt", (ws:getWageDebt(1)), 1200)
    T.eq("I2 and it still blocks", AIJobStartRunner(newJob(AIJobFieldWork, 1), 1), false)
    T.eq("I3 and no money moved", #charges, 0)

    -- the mod switched off blocks nothing
    ws.settings.enabled = false
    T.eq("I4 the mod off: no block", ws:isWageBlocked(1), false)
    ws.settings.enabled = true
    T.eq("I5 the mod on again: blocked", ws:isWageBlocked(1), true)

    -- a dedicated server has no local player: nobody can owe, the part is paid at once
    world({ dedicated = true, monotonic = 10 }); ws = system()
    T.eq("I6 dedicated: no farm can owe", ws:_debtFarmId(), nil)
    ws:chargeWage("w1", "Ann", 1000, "fixture", true, 1)
    ws:triggerMonthlySalaryDialog(3)
    T.eq("I7 dedicated: the bill is paid when it is made", money(), 1000)
    T.eq("I8 dedicated: no debt", ws:getWageDebt(1), nil)

    -- a farm that is not the machine's farm: Decline returns its part to the accrual, as before
    world({ monotonic = 10 }); ws = system()
    ws:chargeWage("w9", "Zed", 400, "fixture", true, 2)
    ws:chargeWage("w1", "Ann", 1000, "fixture", true, 1)
    ws:triggerMonthlySalaryDialog(3)
    dialogCalls[#dialogCalls].decline()
    T.eq("I9 the local farm's part is a debt (1200)", (ws:getWageDebt(1)), 1200)
    T.eq("I10 another farm cannot owe", ws:getWageDebt(2), nil)
    T.eq("I11 another farm's part is back in the accrual", ws:_accrualByFarm()[2], 400)
    T.eq("I12 the old next-bill 20% stays for that part", ws.declinedLastMonth, true)
    T.eq("I13 another farm's helpers start", AIJobStartRunner(newJob(AIJobFieldWork, 2), 2), true)

    -- a client does not run the game: nobody owes there
    world({ monotonic = 10 }); mission.getIsServer = function() return false end
    ws = system()
    T.eq("I14 a client has no farm that can owe", ws:_debtFarmId(), nil)
end)

-- ══════════════════════════════════════════════════════════════════════════
-- J. AUTODRIVE'S START
-- ══════════════════════════════════════════════════════════════════════════
-- a debt this machine cannot pay blocks nothing (a save moved to a dedicated server, a host that changed farm)
group("I2", function()
    world({ monotonic = 10 }); local ws = system(); ws:update(16)
    issueBill(ws, { 1000 }).decline()
    ws:saveWageDebt(mission.missionInfo)
    local keep = DISK
    nextDay(ws, 3)
    T.eq("I15 the debt blocks on the machine that owns the farm", ws:isWageBlocked(1), true)
    world({ dedicated = true, monotonic = 20 }); DISK = keep
    local ded = system(); ded:loadWageDebt(mission.missionInfo)
    T.eq("I16 dedicated: the loaded debt is there", (ded:getWageDebt(1)), 1200)
    T.eq("I17 dedicated: nobody can pay it, so it blocks nothing", ded:isWageBlocked(1), false)
    T.eq("I18 dedicated: the helpers start", AIJobStartRunner(newJob(AIJobFieldWork, 1), 1), true)
    world({ monotonic = 20, localFarm = 2 }); DISK = keep
    local host = system(); host:loadWageDebt(mission.missionInfo)
    T.eq("I19 a host that changed to farm 2: the old farm's debt blocks nothing", host:isWageBlocked(1), false)
    T.eq("I20 and the new farm is not blocked", host:isWageBlocked(2), false)
end)

group("J", function()
    world({ monotonic = 10 })
    local startedAD = 0
    -- AutoDrive 3.0.1.4 Manager/InputManager.lua:263: toggles on the vehicle's state module.
    -- Every mod has its own environment: AutoDrive's class is FS25_AutoDrive.ADInputManager, and
    -- the plain global ADInputManager does not exist in this mod's environment.
    local AD = {}
    -- In the game our _G is our own environment table; the engine's table (where AutoDrive's env is
    -- registered as FS25_AutoDrive) is only reached through getfenv(0). Model exactly that.
    local engineG = { FS25_AutoDrive = { ADInputManager = AD } }
    getfenv = function() return engineG end
    FS25_AutoDrive = nil
    ADInputManager = nil
    AD.input_start_stop = function(self, vehicle, farmId)
        if vehicle.ad.stateModule:isActive() then vehicle.ad.stateModule.active = false
        else vehicle.ad.stateModule.active = true; startedAD = startedAD + 1 end
    end
    local function adVehicle(farm, active)
        return { getOwnerFarmId = function() return farm end,
                 ad = { stateModule = { active = active, isActive = function(self) return self.active end } } }
    end
    local ws = system(); ws:update(16)      -- the guard installs on the first tick
    local v = adVehicle(1, false)
    AD:input_start_stop(v, 1)
    T.eq("J1 no debt: a drive starts", startedAD, 1)
    issueBill(ws, { 1000 }).decline()
    nextDay(ws, 1)
    local v2 = adVehicle(1, false)
    AD:input_start_stop(v2, 1)
    T.eq("J2 in the grace: a drive starts", startedAD, 2)
    nextDay(ws, 1)
    notices = {}
    local v3 = adVehicle(1, false)
    AD:input_start_stop(v3, 1)
    T.eq("J3 blocked: a new drive does not start", startedAD, 2)
    T.eq("J4 blocked: our notice shows", noticeCount("Pay the 1200 owed"), 1)
    T.eq("J5 blocked: AutoDrive's own state is not written", v3.ad.stateModule.active, false)
    AD:input_start_stop(v2, 1)
    T.eq("J6 blocked: a drive that is running can still be stopped", v2.ad.stateModule.active, false)
    local v4 = adVehicle(2, false)
    AD:input_start_stop(v4, 2)
    T.eq("J7 another farm's drive starts", startedAD, 3)
    -- the running drive that was not stopped keeps running: no call is made on it
    local running = adVehicle(1, true)
    T.eq("J8 a drive running before the block is left alone", running.ad.stateModule.active, true)
    ws:payWageDebt(1)
    AD:input_start_stop(v3, 1)
    T.eq("J9 after Pay a drive starts", startedAD, 4)
end)

-- ══════════════════════════════════════════════════════════════════════════
-- K. THE LINES AND THE PAYROLL READER
-- ══════════════════════════════════════════════════════════════════════════
group("K", function()
    world({ monotonic = 10 }); local ws = system(); ws:update(16)
    issueBill(ws, { 1000 }).decline()
    T.eq("K1 the debt line names the amount and the block day", ws:getWageDebtLine(), "Wages owed: 1200. No new helpers from day 12.")
    -- the next bill's dialog carries the old debt and its block day
    ws:chargeWage("w1", "Ann", 300, "fixture", true, 1)
    ws:triggerMonthlySalaryDialog(4)
    T.eq("K2 the dialog is told the old debt line", dialogCalls.debtLine, "Wages owed: 1200. No new helpers from day 12.")
    -- with no debt the dialog is told nil
    world({ monotonic = 10 }); ws = system()
    ws:chargeWage("w1", "Ann", 300, "fixture", true, 1)
    ws:triggerMonthlySalaryDialog(4)
    T.eq("K3 no debt: the dialog is told there is no line", dialogCalls.debtLine, nil)
    T.eq("K4 no debt: the dialog was told (the call is made)", dialogCalls.debtLineSet, true)
    T.eq("K5 no debt: no line", ws:getWageDebtLine(), nil)

    -- IncomeMod's emergency-loan forecast sees the debt as due now
    world({ monotonic = 10 }); ws = system(); ws:update(16)
    issueBill(ws, { 1000 }).decline()
    local r = ws:getPayrollObligations(1, { asOf = { monotonicDay = 10, timeOfDayMs = 8 * HOUR },
        horizonEnd = { monotonicDay = 12, timeOfDayMs = 0 }, daysPerPeriod = 28, dayInPeriod = 5 })
    local found = nil
    for _, e in ipairs(r.events) do if e.sourceKey == "payroll:debt:1" then found = e end end
    T.ok("K6 the payroll reader lists the debt", found ~= nil)
    T.eq("K7 the debt is a fixed amount of 1200", found and found.fixedAmount, 1200)
    T.eq("K8 the debt is due now (as of day 10)", found and found.dueDay, 10)
end)

-- ══════════════════════════════════════════════════════════════════════════
-- L. THE ROSTER PANEL'S PAY BUTTON AND THE CONSOLE COMMAND
-- ══════════════════════════════════════════════════════════════════════════
group("L", function()
    world({ monotonic = 10 }); local ws = system(); ws:update(16)
    issueBill(ws, { 1000 }).decline()
    nextDay(ws, 2)
    local panel = WCRosterPanel.new(nil, ws)
    panel:handleClick("pay_debt", { farmId = 1 })
    T.eq("L1 the Pay button pays the whole debt", money(), 1200)
    T.eq("L2 and the debt is gone", ws:getWageDebt(1), nil)
    T.eq("L3 and the panel says so", panel.infoMsg, "Wages owed paid: 1200")
    panel:handleClick("pay_debt", { farmId = 1 })
    T.eq("L4 a second click with nothing owed charges nothing", money(), 1200)
    T.eq("L5 and says nothing is owed", panel.infoMsg, "No wages are owed")

    world({ monotonic = 10, money = 50 }); ws = system(); ws:update(16)
    issueBill(ws, { 1000 }).decline()
    panel = WCRosterPanel.new(nil, ws)
    panel:handleClick("pay_debt", { farmId = 1 })
    T.eq("L6 the Pay button with too little money charges nothing", #charges, 0)
    T.eq("L7 and says why", panel.infoMsg, "Not enough money to pay the wages owed")

    -- a client (not the server) cannot pay
    world({ monotonic = 10 }); ws = system(); ws:update(16)
    issueBill(ws, { 1000 }).decline()
    mission.getIsServer = function() return false end
    panel = WCRosterPanel.new(nil, ws)
    panel:handleClick("pay_debt", { farmId = 1 })
    T.eq("L8 a client cannot pay a debt", #charges, 0)

    -- the console command
    world({ monotonic = 10 }); ws = system(); ws:update(16)
    T.eq("L9 the console command with nothing owed", WorkerSettingsGUI.consoleCommandPayDebt({}), "No wages are owed")
    issueBill(ws, { 1000 }).decline()
    T.eq("L10 the console command pays", WorkerSettingsGUI.consoleCommandPayDebt({}), "Paid the wages owed: 1200")
    T.eq("L11 and moved 1200", money(), 1200)
    world({ monotonic = 10, money = 5 }); ws = system(); ws:update(16)
    issueBill(ws, { 1000 }).decline()
    T.eq("L12 the console command with too little money", WorkerSettingsGUI.consoleCommandPayDebt({}), "Not enough money to pay the wages owed (1200)")
end)

T.summary()
