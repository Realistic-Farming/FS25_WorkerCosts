--!load: tools/test/lua/f282_environment_model.lua, src/settings/Settings.lua, src/WorkerRoster.lua, src/WorkerSystem.lua, src/WorkerWageDebt.lua, src/WorkerWagePremiums.lua, src/WorkerListenHost.lua, src/WorkerUnsettledWages.lua, src/WorkerManager.lua, src/settings/WorkerSettingsGUI.lua
-- WC-172: the test console command no longer breaks the wage book, and a wage book that
-- fails to save no longer stops the game save.
--
-- WorkerCostsTestMonthlySalary wrote two fake workers into the REAL wage book as
-- monthlyCosts["test_a"] and ["test_b"], while the book is monthlyCosts[farmId][workerKey].
-- Every reader then raised "attempt to index a number value", the career save included, and
-- the command also ran the real month-end billing. The command is removed. The two wage
-- books are saved from the career save hook, which the engine calls without a pcall
-- (SavegameController.lua:397), so a raise there ended the rest of the game save; each book
-- is now saved on its own and a failure is logged, not rethrown.
--
-- THE ENTRY-POINT BAR: the production registration (WorkerSettingsGUI:registerConsoleCommands)
-- and the production career save step (WorkerManager.saveWageBooks, the method the hook in
-- src/main.lua calls) on a REAL WorkerSystem. The raise is the real one: the old command's
-- rows are put into the real book and the real saveMonthlyState is run on them. The hook in
-- src/main.lua itself cannot be loaded offline; it calls wm:saveWageBooks(missionInfo).
--
-- Groups:
--   R  the command is not registered, and every registered command has its handler
--   B  the real failure: the real monthly save raises on the old rows, the career save step does not
--   S  one book failing does not stop the other, the log carries the cause, a client saves nothing
--   N  a normal save writes both books and logs nothing

local SAVE_DIR = "/save/slot17"

-- ── in-memory savegame folder and the XMLFile call shapes ───────────────────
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
    function x:iterate() end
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
local MONTHLY_PATH = SAVE_DIR .. "/" .. WorkerSystem.MONTHLY_SAVE_FILE
local UNSETTLED_PATH = SAVE_DIR .. "/" .. WorkerUnsettledWages.SAVE_FILE

-- ── the world ───────────────────────────────────────────────────────────────
local ERRORS
local function world(opts)
    opts = opts or {}
    ERRORS = {}
    local env = F282Env.new({ day = 3, hour = 8 })
    env.daysPerPeriod, env.currentDayInPeriod = 28, 5
    g_currentMission = {
        time = 0,
        environment = env,
        isMissionStarted = true,
        missionInfo = { savegameDirectory = SAVE_DIR },
        getIsServer = function() return opts.server ~= false end,
        getFarmId = function() return 1 end,
        addMoney = function() end,
        aiSystem = { getActiveJobs = function() return {} end },
        hud = { addSideNotification = function() end },
    }
    g_farmManager = { getFarmById = function(_, id) if id == 1 or id == 2 then return { farmId = id } end return nil end }
    Logging = {
        info = function() end,
        warning = function() end,
        error = function(fmt, ...)
            local ok, line = pcall(string.format, fmt, ...)
            ERRORS[#ERRORS + 1] = ok and line or tostring(fmt)
        end,
    }
    g_i18n.formatMoney = g_i18n.formatMoney or function(_, v) return tostring(v) end
    FarmManager = FarmManager or { SPECTATOR_FARM_ID = 0, GUIDED_TOUR_FARM_ID = 14, INVALID_FARM_ID = 15 }
    MoneyType = MoneyType or { AI = "AI", OTHER = "OTHER" }
    FSBaseMission = FSBaseMission or {}
end

local function system()
    local settings = Settings.new(nil)
    settings.enabled = true
    settings.debugMode = false
    settings.showNotifications = true
    settings.monthlySalaryEnabled = true
    settings.customRate = 2400
    local sys = WorkerSystem.new(settings, nil)
    sys:initialize()
    return sys
end

local function missionInfo() return g_currentMission.missionInfo end

local function has(s, needle) return type(s) == "string" and s:find(needle, 1, true) ~= nil end

-- ═══════════════════════════════════════════════════════════════
-- R. THE COMMAND IS GONE
-- ═══════════════════════════════════════════════════════════════
do
    world()
    local registered = {}
    addConsoleCommand = function(name, desc, fn, target)
        registered[#registered + 1] = { name = name, fn = fn, target = target }
    end
    local gui = WorkerSettingsGUI.new()
    gui:registerConsoleCommands()
    addConsoleCommand = nil

    local byName = {}
    for _, r in ipairs(registered) do byName[r.name] = r end
    T.ok("R0 [reached] the production registration ran and registered the commands", #registered >= 10, tostring(#registered))
    T.ok("R1 the test monthly salary command is not registered", byName.WorkerCostsTestMonthlySalary == nil)
    T.ok("R2 its neighbours are (the recorder sees what is registered)",
        byName.WorkerCostsTestPayment ~= nil and byName.WorkerCostsMonthlySalary ~= nil and byName.WorkerCostsShowSettings ~= nil)
    local missing = {}
    for _, r in ipairs(registered) do
        if type(r.target[r.fn]) ~= "function" then missing[#missing + 1] = r.name end
    end
    T.eq("R3 every registered command has its handler", table.concat(missing, ","), "")
    T.eq("R4 the removed handler is gone from the GUI", type(WorkerSettingsGUI.consoleCommandTestMonthlySalary), "nil")
end

-- ═══════════════════════════════════════════════════════════════
-- B. THE REAL FAILURE, CONTAINED
-- ═══════════════════════════════════════════════════════════════
do
    DISK = {}
    world()
    local sys = system()
    -- what the removed command left in the book
    sys.monthlyCosts["test_a"] = { name = "Test Worker A", amount = 1200 }
    sys.monthlyCosts["test_b"] = { name = "Test Worker B", amount = 850 }

    local rawOk, rawErr = pcall(sys.saveMonthlyState, sys, missionInfo())
    T.ok("B1 the real monthly save raises on the rows the old command wrote",
        (not rawOk) and has(tostring(rawErr), "index a number value"), tostring(rawErr))
    T.eq("B1b and writes no monthly file", DISK[MONTHLY_PATH], nil)

    local wm = { workerSystem = sys }
    local ok, err = pcall(WorkerManager.saveWageBooks, wm, missionInfo())
    T.ok("B2 the career save step does not raise", ok, tostring(err))
    T.eq("B3 it logs one error", #ERRORS, 1)
    T.ok("B4 the error names the monthly wage book and keeps the cause",
        has(ERRORS[1], "monthly wage book") and has(ERRORS[1], "index a number value"), tostring(ERRORS[1]))
    T.ok("B5 the unsettled wages are still written", DISK[UNSETTLED_PATH] ~= nil)
    T.eq("B6 the failed book is not written this save", DISK[MONTHLY_PATH], nil)
end

-- ═══════════════════════════════════════════════════════════════
-- S. ONE BOOK FAILING, THE OTHER STILL SAVES
-- ═══════════════════════════════════════════════════════════════
do
    local realSave = WorkerUnsettledWages.save
    local function run(monthlyRaises, unsettledRaises, opts)
        world(opts)
        local calls = {}
        local sys = {
            saveMonthlyState = function()
                calls[#calls + 1] = "monthly"
                if monthlyRaises ~= nil then error(monthlyRaises, 0) end
            end,
            -- the wage debt book (WC-166) is saved in the same hook; not under test in these rows
            saveWageDebt = function() end,
        }
        WorkerUnsettledWages.save = function()
            calls[#calls + 1] = "unsettled"
            if unsettledRaises ~= nil then error(unsettledRaises, 0) end
        end
        local ok, err = pcall(WorkerManager.saveWageBooks, { workerSystem = sys }, missionInfo())
        WorkerUnsettledWages.save = realSave
        return ok, err, table.concat(calls, ","), ERRORS
    end

    local ok, err, calls, errors = run("boom1", nil)
    T.ok("S1 the monthly book raising does not raise out of the save step", ok, tostring(err))
    T.eq("S1 the unsettled wages are still saved after it", calls, "monthly,unsettled")
    T.eq("S1 one error is logged", #errors, 1)
    T.ok("S1 it names the monthly book and carries the cause", has(errors[1], "monthly wage book") and has(errors[1], "boom1"), tostring(errors[1]))

    ok, err, calls, errors = run(nil, "boom2")
    T.ok("S2 the unsettled wages raising does not raise out of the save step", ok, tostring(err))
    T.eq("S2 the monthly book was saved first", calls, "monthly,unsettled")
    T.eq("S2 one error is logged", #errors, 1)
    T.ok("S2 it names the unsettled wages and carries the cause", has(errors[1], "unsettled wages") and has(errors[1], "boom2"), tostring(errors[1]))

    ok, err, calls, errors = run("boom1", "boom2")
    T.ok("S3 both raising does not raise out of the save step", ok, tostring(err))
    T.eq("S3 both were tried", calls, "monthly,unsettled")
    T.eq("S3 two errors are logged", #errors, 2)

    ok, err, calls, errors = run(nil, nil)
    T.ok("S4 neither raising: no raise", ok, tostring(err))
    T.eq("S4 both books are saved, monthly first", calls, "monthly,unsettled")
    T.eq("S4 nothing is logged", #errors, 0)

    ok, err, calls, errors = run(nil, nil, { server = false })
    T.ok("S5 a client: no raise", ok, tostring(err))
    T.eq("S5 a client saves neither book", calls, "")
    T.eq("S5 and logs nothing", #errors, 0)

    ok, err, calls, errors = run({ code = 7 }, nil)
    T.ok("S6 a raise that is a table does not raise out of the save step", ok, tostring(err))
    T.eq("S6 the other book is still saved", calls, "monthly,unsettled")
    T.eq("S6 and one error is logged", #errors, 1)

    world()
    ok, err = pcall(WorkerManager.saveWageBooks, {}, missionInfo())
    T.ok("S7 no wage system: no raise", ok, tostring(err))
    T.eq("S7 and nothing logged", #ERRORS, 0)
end

-- ═══════════════════════════════════════════════════════════════
-- N. A NORMAL SAVE
-- ═══════════════════════════════════════════════════════════════
do
    DISK = {}
    world()
    local sys = system()
    sys.monthlyCosts[1] = { w1 = { name = "Anna", amount = 300 } }
    local ok, err = pcall(WorkerManager.saveWageBooks, { workerSystem = sys }, missionInfo())
    T.ok("N1 a normal career save does not raise", ok, tostring(err))
    T.eq("N2 it logs nothing", #ERRORS, 0)
    T.ok("N3 the monthly book is written", DISK[MONTHLY_PATH] ~= nil)
    T.ok("N4 the unsettled wages are written", DISK[UNSETTLED_PATH] ~= nil)
    T.eq("N5 the monthly book holds the farm's accrual",
        DISK[MONTHLY_PATH] and DISK[MONTHLY_PATH]["workerMonthlySalary.accrual.farm(0).worker(0)#amount"], 300)
end
