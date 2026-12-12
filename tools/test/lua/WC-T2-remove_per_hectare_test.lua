--!load: tools/test/lua/f282_environment_model.lua, src/settings/Settings.lua, src/settings/SettingsManager.lua, src/WorkerRoster.lua, src/WorkerSystem.lua, src/WorkerWageDebt.lua, src/WorkerWagePremiums.lua, src/WorkerListenHost.lua, src/WorkerUnsettledWages.lua, src/WorkerManager.lua, src/WCNetworkEvents.lua, src/settings/WorkerSettingsUI.lua, src/settings/WorkerSettingsGUI.lua, src/settings/SettingsHubBridge.lua, src/gui/WCWageSettingsFrame.lua, src/gui/WcRfPdaGuest.lua
-- WC-T2: the Per Hectare cost mode is removed. It billed nothing: the accrual read
-- job:getLastHa(), which no FS25 job has, so the area stayed 0, calculateLaborCost
-- returned 0, and the addMoney hook still dropped the game's own helper fee. The
-- mode was read only at the midnight bill, so a switch to it just before midnight
-- also made the day's hourly rows free.
--
-- After the change there is one wage unit (Hourly). A settings file, an admin edit or
-- a stray value that carries costMode = 2 becomes Hourly. A save that had 2 logs one
-- line and shows one notice on a machine with a player.
--
-- THE ENTRY-POINT BAR: the REAL Settings and SettingsManager (the file read through an
-- in-memory XMLFile with the engine's call shapes), the REAL WorkerSystem driven through
-- update(dt) against the engine clock model, the REAL WorkerUnsettledWages load, and the
-- REAL writers: the settings screen rows, the wage settings tab, the PDA page, the
-- console command, the SettingsHub registration and the server's admin edit apply.
--
-- Groups:
--   S  the Settings model holds one value
--   F  a settings file with costMode = 2 (criterion 1)
--   B  the bill after a load with 2 is the bill after a load with 1 (criterion 2)
--   P  no writer can store 2 (criterion 3)
--   U  a saved unsettled row with a hectare value (criterion 5)
--   M  the one notice (criterion 6)

local HOUR = F282Env.HOUR
local RATE = 2400

local INFO, WARN = {}, {}
local function fmt(f, ...)
    local ok, s = pcall(string.format, f, ...)
    return ok and s or f
end
local function logs()
    Logging = { info = function(f, ...) INFO[#INFO + 1] = fmt(f, ...) end,
                warning = function(f, ...) WARN[#WARN + 1] = fmt(f, ...) end, error = function() end }
end
logs()
local function count(list, needle)
    local n = 0
    for _, l in ipairs(list) do if l:find(needle, 1, true) then n = n + 1 end end
    return n
end
local function group(name, fn)
    local ok, err = pcall(fn)
    if not ok then T.ok(name .. " [group raised: " .. tostring(err) .. "]", false) end
end

-- ── in-memory savegame folder and the XMLFile call shapes ──────────────────────
local DISK = {}
local function newXml(path, data)
    local x = { path = path, data = data or {} }
    function x:setString(k, v) self.data[k] = tostring(v) end
    function x:setInt(k, v) self.data[k] = math.floor(v) end
    function x:setFloat(k, v) self.data[k] = v end
    function x:setBool(k, v) self.data[k] = v == true end
    function x:getString(k, d) local v = self.data[k]; if v == nil then return d end; return tostring(v) end
    function x:getInt(k, d) local v = self.data[k]; if v == nil then return d end; return math.floor(tonumber(v)) end
    function x:getFloat(k, d) local v = self.data[k]; if v == nil then return d end; return tonumber(v) end
    function x:getBool(k, d) local v = self.data[k]; if v == nil then return d end; return v == true end
    function x:iterate(p, fn)
        local i = 0
        while true do
            local key = string.format("%s(%d)", p, i)
            local found = false
            for k in pairs(self.data) do
                if k:sub(1, #key + 1) == key .. "#" then found = true; break end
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
local function fromDisk(path)
    if DISK[path] == nil then return nil end
    local copy = {}; for k, v in pairs(DISK[path]) do copy[k] = v end
    return newXml(path, copy)
end
XMLFile = {
    create = function(_, path) return newXml(path) end,
    load = function(_, path) return fromDisk(path) end,
    loadIfExists = function(_, path) return fromDisk(path) end,
}
function fileExists(path) return DISK[path] ~= nil end

local SAVE_DIR = "/save/slot17"
local SETTINGS_FILE = SAVE_DIR .. "/" .. SettingsManager.MOD_NAME .. ".xml"
local TAG = SettingsManager.XMLTAG

--- The settings file of a save made by an older version.
local function oldSettingsFile(costMode)
    DISK[SETTINGS_FILE] = { [TAG .. ".wageLevel"] = 2, [TAG .. ".enabled"] = true, [TAG .. ".debugMode"] = false,
        [TAG .. ".costMode"] = costMode, [TAG .. ".showNotifications"] = true, [TAG .. ".customRate"] = RATE,
        [TAG .. ".monthlySalaryEnabled"] = false }
end

-- ── the world ──────────────────────────────────────────────────────────────────
local charges, env, job, vehicle, notices
local function world(opts)
    opts = opts or {}
    env = F282Env.new({ day = 3, hour = opts.hour or 8 })
    env.isSunOn = true
    env.weather = { getIsRaining = function() return false end }
    env.daysPerPeriod, env.currentDayInPeriod = 28, 5
    charges, notices = {}, {}
    vehicle = { getFullName = function() return "Tractor" end }
    job = { isRunning = true, startedFarmId = 1, vehicleParameter = { getVehicle = function() return vehicle end } }
    g_currentMission = {
        environment = env,
        isMissionStarted = opts.started ~= false,
        isRunning = true,
        missionInfo = { savegameDirectory = SAVE_DIR },
        getIsServer = function() return true end,
        getFarmId = function() return 1 end,
        addMoney = function(_, amount, farmId) charges[#charges + 1] = { amount = amount, farmId = farmId } end,
        aiSystem = { getActiveJobs = function() return { job } end },
        hud = { showBlinkingWarning = function(_, text) notices[#notices + 1] = text end },
    }
    g_server = { broadcastEvent = function() end }
    g_client = {}
    if opts.dedicated then g_client = nil end
    g_farmManager = { getFarmById = function(_, id) if id == 1 then return { farmId = 1 } end return nil end }
    g_i18n.formatMoney = function(_, v) return tostring(v) end
    FarmManager = FarmManager or { SPECTATOR_FARM_ID = 0, GUIDED_TOUR_FARM_ID = 14, INVALID_FARM_ID = 15 }
    MoneyType = MoneyType or { AI = "AI", OTHER = "OTHER" }
    InputAction = InputAction or { MENU_EXTRA_1 = "MENU_EXTRA_1" }
end

--- Load the settings as WorkerManager:onMissionLoaded does (Settings:load through the real SettingsManager).
local function loadedSettings()
    local settings = Settings.new(SettingsManager.new())
    settings:load()
    return settings
end

local function system(settings)
    local sys = WorkerSystem.new(settings, nil)
    sys:initialize()
    sys:update(16)  -- baseline frame
    return sys
end

--- n frames of one hour each: the game clock moves one hour and the frame's dt is one real hour.
--- Today the bill reads the game clock; after the time-on-job change (#165) it reads dt while the
--- mission runs. Both give a bill for this work, so the comparisons below hold under either rule.
local function hours(sys, n)
    for _ = 1, n do F282Env.tick(env, HOUR); sys:update(HOUR) end
end
local function total()
    local t = 0
    for _, c in ipairs(charges) do t = t - c.amount end
    return t
end
-- The tests compare a load of 2 with a load of 1 and do not fix the wage unit, so they hold
-- before and after the time-on-job change (#165), which bills real hours instead of game hours.
local RESTORED_HOURS = 0.125

-- ══════════════════════════════════════════════════════════════════════════
-- S. THE SETTINGS MODEL HOLDS ONE VALUE
-- ══════════════════════════════════════════════════════════════════════════
group("S", function()
    world()
    local s = Settings.new(SettingsManager.new())
    local w0 = #WARN
    s:setCostMode(Settings.COST_MODE_PER_HECTARE)
    T.eq("S1 setCostMode(2) leaves Hourly and logs the refusal", s.costMode .. " " .. (#WARN - w0), "1 1")
    s:setCostMode(Settings.COST_MODE_HOURLY)
    T.eq("S2 setCostMode(1) keeps Hourly with no warning", s.costMode .. " " .. (#WARN - w0), "1 1")
    s.costMode = 2   -- a stray value from a writer this change does not know
    T.eq("S3 the mode name is Hourly even for a stray 2 (nothing on a screen can say Per Hectare)", s:getCostModeName(), "Hourly")
    s.costMode = 7
    s:validateSettings()
    T.eq("S4 another invalid value still resets to Hourly, with no migration flag", s.costMode .. " " .. tostring(s.migratedFromPerHectare), "1 nil")
end)

-- ══════════════════════════════════════════════════════════════════════════
-- F. A SETTINGS FILE WITH costMode = 2 (criterion 1)
-- ══════════════════════════════════════════════════════════════════════════
group("F", function()
    DISK = {}
    oldSettingsFile(2)
    world()
    local i0 = #INFO
    local s = loadedSettings()
    T.eq("F1 [entry point] a settings file with costMode 2 loads as Hourly, with the migration flag",
        s.costMode .. " " .. tostring(s.migratedFromPerHectare), "1 true")
    T.eq("F2 one log line says the mode was removed", count({ table.unpack(INFO, i0 + 1) }, "Per Hectare cost mode was removed"), 1)
    T.eq("F3 the other values of the file are kept", s.wageLevel .. "/" .. s.customRate .. "/" .. tostring(s.monthlySalaryEnabled), "2/" .. RATE .. "/false")
    s:save()
    T.eq("F4 the next save (the shutdown save or any settings edit) writes 1", DISK[SETTINGS_FILE][TAG .. ".costMode"], 1)
    local i1 = #INFO
    local again = loadedSettings()
    T.eq("F5 the load after that finds 1: no flag and no second line",
        again.costMode .. " " .. tostring(again.migratedFromPerHectare) .. " " .. count({ table.unpack(INFO, i1 + 1) }, "Per Hectare cost mode was removed"),
        "1 nil 0")
    DISK = {}
    local fresh = loadedSettings()
    T.eq("F6 a new save (no file) has no flag", fresh.costMode .. " " .. tostring(fresh.migratedFromPerHectare), "1 nil")
end)

-- ══════════════════════════════════════════════════════════════════════════
-- B. THE BILL AFTER A LOAD WITH 2 IS THE BILL AFTER A LOAD WITH 1 (criterion 2)
-- ══════════════════════════════════════════════════════════════════════════
local function dayBill(costMode, opts)
    opts = opts or {}
    DISK = {}
    oldSettingsFile(costMode)
    world()
    local settings = loadedSettings()
    settings.showNotifications = false
    local sys = system(settings)
    if opts.strayTwo then settings.costMode = 2 end   -- a stray 2 after the load
    hours(sys, 8)
    job.isRunning = false
    if opts.switchBeforeMidnight then
        hours(sys, 15)
        settings:setCostMode(Settings.COST_MODE_PER_HECTARE)   -- the old exploit: switch at 23:00
        hours(sys, 1)
    else
        hours(sys, 16)
    end
    return #charges, total()
end
group("B", function()
    local n1, t1 = dayBill(1)
    T.ok("B0 control: 8 hours of helper work with a file of 1 bills once at midnight, more than 0", n1 == 1 and t1 > 0, n1 .. ":" .. t1)
    local n2, t2 = dayBill(2)
    T.eq("B1 [entry point] NAMED: the same work after a load with a file of 2 bills the same amount (before: 0)", n2 .. ":" .. t2, n1 .. ":" .. t1)
    local n3, t3 = dayBill(1, { strayTwo = true })
    T.eq("B2 a stray 2 in the settings after the load still bills by the hour", n3 .. ":" .. t3, n1 .. ":" .. t1)
    local n4, t4 = dayBill(1, { switchBeforeMidnight = true })
    T.eq("B3 a switch to Per Hectare just before midnight no longer makes the day free", n4 .. ":" .. t4, n1 .. ":" .. t1)
    -- B4: the estimate the screens show reads the hourly rule for a stray 2.
    DISK = {}
    world()
    local s = Settings.new(SettingsManager.new())
    s.customRate = RATE
    local sys = system(s)
    local hourly = sys:getEstimatedIntervalCost()
    s.costMode = 2
    T.ok("B4 the estimate for a running helper is the hourly estimate, also for a stray 2",
        hourly > 0 and sys:getEstimatedIntervalCost() == hourly, sys:getEstimatedIntervalCost() .. " " .. hourly)
    T.eq("B5 the hectare tables are gone from the system", tostring(sys.workerHectares) .. " " .. tostring(sys.workerPremiumHectares), "nil nil")
end)

-- ══════════════════════════════════════════════════════════════════════════
-- P. NO WRITER CAN STORE 2 (criterion 3)
-- ══════════════════════════════════════════════════════════════════════════
--- A GUI element that records its text, state, visibility and position; any other method is inert.
local function el(state, y)
    return setmetatable({ text = "", state = state or 0, visible = true, position = { 0.1, y or 0 } }, { __index = function(_, k)
        if k == "setText" then return function(self, s) self.text = tostring(s) end end
        if k == "getState" then return function(self) return self.state end end
        if k == "setState" then return function(self, s) self.state = s end end
        if k == "setTexts" then return function(self, t) rawset(self, "texts", t) end end
        if k == "setVisible" then return function(self, v) rawset(self, "visible", v) end end
        if k == "getIsVisible" then return function(self) return self.visible end end
        if k == "setPosition" then return function(self, x, yy) self.position = { x or self.position[1], yy or self.position[2] } end end
        if k == "setIsChecked" then return function(self, c) self.state = c and 2 or 1 end end
        if k == "setDisabled" then return function(self, d) rawset(self, "disabled", d) end end
        return function() end
    end })
end
local function manager(settings)
    local wm = setmetatable({ settings = settings, workerSystem = WorkerSystem.new(settings, nil) }, { __index = WorkerManager })
    g_WorkerManager = wm
    return wm
end

group("P", function()
    DISK = {}
    world()
    local s = Settings.new(SettingsManager.new())
    local wm = manager(s)

    -- P1: the game's settings screen rows (UIHelper builds each row; record the ids).
    local ids = {}
    local savedUIHelper = UIHelper
    UIHelper = {
        createSection = function() return {} end,
        createBinaryOption = function(_, id) ids[#ids + 1] = id; return el(1) end,
        createMultiOption = function(_, id, _, _, _, cb) ids[#ids + 1] = id; local e = el(1); e.cb = cb; return e end,
    }
    InGameMenu = InGameMenu or "InGameMenu"
    g_gui = { screenControllers = { [InGameMenu] = { pageSettings = { generalSettingsLayout = { invalidateLayout = function() end } } } } }
    local ui = WorkerSettingsUI.new(s)
    ui:inject()
    UIHelper = savedUIHelper
    T.eq("P1 the game's settings screen has no cost mode row", table.concat(ids, ","), "wc_enabled,wc_debug,wc_wage,wc_notifications,wc_monthly_salary")
    T.eq("P1 (and holds no cost mode option)", tostring(ui.costModeOption), "nil")

    -- P2: the wage settings tab: an old cost mode widget, if any copy of the layout still had one, has no handler.
    local f = setmetatable({ optEnabled = el(2), optCostMode = el(2), optWageLevel = el(2), optNotifications = el(2),
        optDebugMode = el(1), optMonthlySalary = el(2), txtBigRate = el(), txtRateLabel = el(), txtHelpBody = el() }, { __index = WCWageSettingsFrame })
    f:bindCallbacks()
    f:refresh()
    T.eq("P2 the wage settings tab binds no cost mode handler and the mode stays Hourly",
        tostring(rawget(f.optCostMode, "onClickCallback")) .. " " .. s.costMode, "nil 1")
    T.eq("P2 its rate shows per hour", f.txtBigRate.text, "25 / h")

    -- P3: the PDA page (the shared page of any suite mod): the cost mode row is hidden and the rows below move up.
    local E = {}
    local rows = { { "wcWageLblEnabled", -10 }, { "wcOptEnabled", -18 }, { "wcWageLblMode", -62 }, { "wcOptCostMode", -70 },
        { "wcWageLblLevel", -114 }, { "wcOptWageLevel", -122 }, { "wcWageLblNotify", -166 }, { "wcOptNotifications", -174 },
        { "wcWageLblDebug", -218 }, { "wcOptDebugMode", -226 }, { "wcWageLblSalary", -270 }, { "wcOptMonthlySalary", -278 } }
    for _, r in ipairs(rows) do E[r[1]] = el(1, r[2]) end
    E.wcWageBigRate = el()
    E.wcOptCostMode.state = 2
    local container = { getDescendantById = function(_, id) return E[id] end }
    WcRfPdaGuest.onShow(container, false)
    T.eq("P3 [entry point] the PDA page hides the cost mode label and option",
        tostring(E.wcWageLblMode.visible) .. "/" .. tostring(E.wcOptCostMode.visible), "false/false")
    T.eq("P3 the four rows below move up one row, so no gap is left",
        table.concat({ E.wcWageLblLevel.position[2], E.wcOptWageLevel.position[2], E.wcWageLblSalary.position[2], E.wcOptMonthlySalary.position[2] }, "/"),
        "-62/-70/-218/-226")
    WcRfPdaGuest.onShow(container, false)
    T.eq("P3 a second open does not move them again",
        table.concat({ E.wcWageLblLevel.position[2], E.wcOptMonthlySalary.position[2] }, "/"), "-62/-226")
    WcRfPdaGuest.onWageOptionChanged(container)
    T.eq("P4 the PDA page's apply with a cost mode widget at 2 stores Hourly", s.costMode, 1)
    T.ok("P4 its rate shows per hour", E.wcWageBigRate.text:find("/ h", 1, true) ~= nil, E.wcWageBigRate.text)

    -- P5: the console command.
    local gui = WorkerSettingsGUI.new()
    local out = gui:consoleCommandSetCostMode("2")
    T.eq("P5 the console command stores Hourly", s.costMode, 1)
    T.ok("P5 and says the mode was removed", type(out) == "string" and out:find("removed", 1, true) ~= nil, tostring(out))

    -- P6: SettingsHub: no cost mode row; the bridge's onChange cannot store 2 either.
    local spec
    g_currentMission.settingsHub = { registerModule = function(_, _, sp) spec = sp; return true end }
    WorkerSettingsHubBridge.register(wm)
    local hubIds = {}
    for _, d in ipairs(spec.adminSettings) do hubIds[#hubIds + 1] = d.id end
    T.eq("P6 the SettingsHub rows have no cost mode", table.concat(hubIds, ","), "enabled,wageLevel,customRate,monthlySalaryEnabled,showNotifications,debugMode")
    spec.onChange("costMode", 2, nil)
    T.eq("P6 an onChange for costMode 2 stores Hourly", s.costMode, 1)

    -- P7: a client admin's edit on the server.
    local w0 = #WARN
    local ok = wm:applySettingsFromNetwork({ "costMode", 2 })
    T.eq("P7 the server refuses a client's costMode 2 and logs it", tostring(ok) .. " " .. s.costMode .. " " .. count({ table.unpack(WARN, w0 + 1) }, "costMode=2"), "false 1 1")

    -- P8 (criterion 4): the snapshot both wires carry says Hourly, also for a stray 2. FarmTablet's Personnel app
    -- shows "/ha" when finance.isHourly is false. The wire round trips are in MAINT-271 (T2).
    s.costMode = 2
    local snap = wm:getServerSnapshot()
    T.eq("P8 the snapshot says Hourly for a stray 2: isHourly, the mode name and costMode",
        tostring(snap.finance.isHourly) .. " " .. tostring(snap.finance.costModeName) .. " " .. tostring(snap.settings.costMode), "true Hourly 1")
    s.costMode = 1
    g_WorkerManager = nil
end)

-- ══════════════════════════════════════════════════════════════════════════
-- U. A SAVED UNSETTLED ROW WITH A HECTARE VALUE (criterion 5)
-- ══════════════════════════════════════════════════════════════════════════
group("U", function()
    DISK = {}
    world({ hour = 20 })
    job.isRunning = false
    local path = SAVE_DIR .. "/" .. WorkerUnsettledWages.SAVE_FILE
    DISK[path] = {
        ["workerUnsettledWages#version"] = "1", ["workerUnsettledWages#rows"] = 2,
        ["workerUnsettledWages.row(0)#name"] = "Hours", ["workerUnsettledWages.row(0)#farmId"] = 1,
        ["workerUnsettledWages.row(0)#hours"] = RESTORED_HOURS,
        ["workerUnsettledWages.row(0)#hectares"] = 3.5, ["workerUnsettledWages.row(0)#dailyHours"] = 0,
        ["workerUnsettledWages.row(1)#name"] = "AreaOnly", ["workerUnsettledWages.row(1)#farmId"] = 1,
        ["workerUnsettledWages.row(1)#hours"] = 0, ["workerUnsettledWages.row(1)#hectares"] = 2,
        ["workerUnsettledWages.row(1)#dailyHours"] = 0,
    }
    local s = Settings.new(SettingsManager.new())
    s.customRate = RATE
    s.showNotifications = false
    s.monthlySalaryEnabled = false
    local sys = WorkerSystem.new(s, nil)
    sys:initialize()
    local i0 = #INFO
    local n = WorkerUnsettledWages.load(sys, g_currentMission.missionInfo, nil)
    T.eq("U1 a row with hours and a hectare value restores its hours; a row with only a hectare value is dropped", n, 1)
    T.eq("U1 (with a log line for the dropped row)", count({ table.unpack(INFO, i0 + 1) }, "AreaOnly"), 1)
    sys:update(16)
    hours(sys, 4)
    T.eq("U2 the restored hours bill at midnight by the hour", #charges .. ":" .. total(), "1:" .. math.floor(RATE * RESTORED_HOURS))
    sys.workerHours["saved:x"] = 1
    sys.workerNames["saved:x"] = "Next"
    sys.workerFarmId["saved:x"] = 1
    WorkerUnsettledWages.save(sys, g_currentMission.missionInfo)
    local written = DISK[path]
    T.eq("U3 the save writes no hectare values", tostring(written["workerUnsettledWages.row(0)#hectares"]) .. " "
        .. tostring(written["workerUnsettledWages.row(0)#premiumHectares"]) .. " " .. tostring(written["workerUnsettledWages.row(0)#hours"]), "nil nil 1")
end)

-- ══════════════════════════════════════════════════════════════════════════
-- M. THE ONE NOTICE (criterion 6)
-- ══════════════════════════════════════════════════════════════════════════
local function noticeRun(opts)
    DISK = {}
    oldSettingsFile(2)
    world(opts)
    local s = loadedSettings()
    s.showNotifications = true
    local sys = system(s)
    hours(sys, 1)
    local first = #notices
    g_currentMission.isMissionStarted = true
    hours(sys, 3)
    return first, #notices, notices[1]
end
group("M", function()
    local before, after, text = noticeRun({ started = false })
    T.eq("M1 a player who had Per Hectare sees one notice once the mission has started, not during the load",
        before .. " " .. after, "0 1")
    T.ok("M1 the notice says the mode was removed and helpers bill by the hour",
        type(text) == "string" and text:find("Per Hectare", 1, true) ~= nil and text:find("hour", 1, true) ~= nil, tostring(text))
    -- M1b: the text comes from the mod's l10n key (with the English line as a fallback), and the notice
    -- shows also when the player turned the payment popups off.
    local savedHas, savedGet = g_i18n.hasText, g_i18n.getText
    g_i18n.hasText = function(_, key) return key == "wc_notice_per_hectare_removed" end
    g_i18n.getText = function(_, key) return "L10N:" .. key end
    DISK = {}
    oldSettingsFile(2)
    world()
    local quiet = loadedSettings()
    quiet.showNotifications = false
    local sysQ = system(quiet)
    hours(sysQ, 2)
    g_i18n.hasText, g_i18n.getText = savedHas, savedGet
    T.eq("M1b the notice uses the l10n key and shows with payment popups off", #notices .. " " .. tostring(notices[1]),
        "1 L10N:wc_notice_per_hectare_removed")
    local i0 = #INFO
    local twice = Settings.new({ saveSettings = function() end, loadSettings = function(_, st) st.costMode = 2 end })
    twice:load(); twice:load()
    T.eq("M1c a file read twice in one load logs the removal line once", count({ table.unpack(INFO, i0 + 1) }, "Per Hectare cost mode was removed"), 1)
    local _, dedicated = noticeRun({ dedicated = true })
    T.eq("M2 a dedicated server shows no notice (it logs the line at load)", dedicated, 0)
    DISK = {}
    oldSettingsFile(1)
    world()
    local s = loadedSettings()
    s.showNotifications = true
    local sys = system(s)
    hours(sys, 3)
    T.eq("M3 a save that had Hourly shows no notice", #notices, 0)
    -- M4: the mod is switched off in the save: no notice until it is on (with it off the game charges its own fee).
    DISK = {}
    oldSettingsFile(2)
    world()
    local off = loadedSettings()
    off.showNotifications = true
    off.enabled = false
    local sysOff = system(off)
    hours(sysOff, 2)
    local whileOff = #notices
    off.enabled = true
    hours(sysOff, 2)
    T.eq("M4 with the mod off there is no notice; when the player switches it on, one notice", whileOff .. " " .. #notices, "0 1")
end)

g_server, g_client, g_WorkerManager = nil, nil, nil
