-- WC-wage-surcharge_label_entry_test.lua
--
-- The roster dossier's wage line said "(+X skill)" for effRate - baseRate. The snapshot builds effRate as
-- baseRate x LEVEL_WAGE_FACTOR[level] (1.00 / 0.95 / 0.90 / 0.85, a discount: the skill perk), then x
-- (1 + fatigue x FATIGUE_SURCHARGE) below Master (WorkerManager:getServerSnapshot). So skill only ever lowers
-- the rate, and a positive difference is the fatigue surcharge. A rested Experienced worker below the base
-- rate got no reason at all. The line now names both parts, each with its sign.
--
-- THE ENTRY-POINT BAR: the dossier the player reads. A manager on the real Settings, WorkerRoster and
-- WorkerSystem builds the snapshot through the real WorkerManager:getRosterSnapshot (server) or receives it
-- through the real WCRosterSyncEvent stream into applyClientSnapshot (client); the real
-- WCRosterPanel:_getSnapshot and drawDetailPane draw it, and a renderText spy reads the wage line.
-- Base rate: the Medium wage level, 25 per hour (Settings:getWageRate). g_i18n:formatMoney follows the
-- engine at 0 decimals: it truncates toward zero (I18N.lua formatNumber) and puts the symbol and a no-break
-- space in front.
--
-- The rates are cut to whole money as formatMoney prints them, and the parts are taken from the cut rates,
-- so they add up to the two rates shown.
--
--   N1 a tired Novice (fatigue 0.6): 25 -> 32.5, all of it fatigue
--   E1 a rested Experienced: 25 -> 23.75, a skill cut and no surcharge
--   E2 a tired Experienced (0.6): 25 -> 30.875, a skill cut and a fatigue surcharge, never "skill" plus
--   M1 a tired Master: immune to fatigue, 25 -> 22.5, a skill cut only
--   L1 a tired Legendary: 25 -> 21.25, a skill cut only
--   R1 a rested Novice: no parts (control, same on development)
--   F1 a Novice at full fatigue: 25 -> 37.5
--   C1 a client draws the same line from the snapshot the host sends
--   X1 edge: no effRate, base 0, no level
--
--!load: src/settings/Settings.lua, src/WorkerRoster.lua, src/WorkerSystem.lua, src/WorkerWagePremiums.lua, src/WorkerListenHost.lua, src/WorkerUnsettledWages.lua, src/WorkerManager.lua, src/WCNetworkEvents.lua, src/gui/WCRosterPanel.lua

Logging = { info = function() end, warning = function() end, error = function() end, devInfo = function() end }
MoneyType = MoneyType or { OTHER = 3 }

local NBSP = "\194\160"
g_i18n.formatMoney = function(_, v, precision, addCurrency, prefix)
    local n = v
    if (precision or 0) == 0 then n = (n < 0) and math.ceil(n) or math.floor(n) end
    local s = string.format("%d", n)
    if addCurrency == false then return s end
    if prefix then return "$" .. NBSP .. s end
    return s .. NBSP .. "$"
end

-- Drawing surface: renderText is the spy; the rest are the engine's no-return calls.
local TEXTS = {}
RenderText = RenderText or { ALIGN_LEFT = 0, ALIGN_CENTER = 1, ALIGN_RIGHT = 2 }
function setTextColor() end
function setTextBold() end
function setTextAlignment() end
function setOverlayColor() end
function renderOverlay() end
function renderText(_x, _y, _size, text) TEXTS[#TEXTS + 1] = text end

local function group(name, fn)
    local ok, err = pcall(fn)
    if not ok then T.ok(name .. " [group raised: " .. tostring(err) .. "]", false) end
end

local function newMission(isServer)
    return { _isServer = isServer, isMissionStarted = true, time = 1000,
        getIsServer = function(self) return self._isServer end,
        getIsClient = function(self) return not self._isServer end,
        getFarmId = function() return 1 end,
        environment = { currentDay = 5, daysPerPeriod = 1 }, missionInfo = {},
        missionDynamicInfo = { isMultiplayer = false } }
end

local function newManager(m)
    local settings = Settings.new({ saveSettings = function() end, loadSettings = function() end })
    local roster = WorkerRoster.new()
    local wm = setmetatable({ mission = m, settings = settings, workerRoster = roster,
                              workerSystem = WorkerSystem.new(settings, roster) }, { __index = WorkerManager })
    m.workerCostsManager = wm
    return wm
end

local server = newMission(true)
g_currentMission = server
local wm = newManager(server)

local function hire(name, level, fatigue)
    local w = wm.workerRoster:createWorker(name)
    w.level, w.fatigue = level, fatigue
    return w
end
local W = {
    N1 = hire("Novice tired", WorkerRoster.LEVEL_NOVICE, 0.6),
    E1 = hire("Exp rested", WorkerRoster.LEVEL_EXPERIENCED, 0),
    E2 = hire("Exp tired", WorkerRoster.LEVEL_EXPERIENCED, 0.6),
    M1 = hire("Master tired", WorkerRoster.LEVEL_MASTER, 0.6),
    L1 = hire("Legend tired", WorkerRoster.LEVEL_LEGENDARY, 0.6),
    R1 = hire("Novice rested", WorkerRoster.LEVEL_NOVICE, 0),
    F1 = hire("Novice spent", WorkerRoster.LEVEL_NOVICE, 1.0),
}

local function plain(s) return (string.gsub(s or "", NBSP, "")) end

-- The wage line the dossier draws for one worker, through the panel's own snapshot read.
local function wageLine(panel, uuid)
    panel._snapshot, panel._snapshotAt = nil, -100000
    panel.selectedUuid = uuid
    TEXTS = {}
    panel:drawDetailPane(panel:_getSnapshot())
    local found
    for _, t in ipairs(TEXTS) do
        if type(t) == "string" and string.find(t, "^Wage") then found = plain(t) end
    end
    return found
end

local panel = WCRosterPanel.new(wm.workerRoster, wm.workerSystem)

group("N1 tired Novice", function()
    local line = wageLine(panel, W.N1.uuid)
    T.eq("N1 a tired Novice: 25 -> 32.5, the surcharge is fatigue", line, "Wage   $25 -> $32 /h  (fatigue +$7)")
    T.ok("N1b the surcharge is not called skill", line ~= nil and not string.find(line, "skill", 1, true))
end)

group("E1 rested Experienced", function()
    T.eq("E1 a rested Experienced worker below base says why: the skill cut",
        wageLine(panel, W.E1.uuid), "Wage   $25 -> $23 /h  (skill -$2)")
end)

group("E2 tired Experienced", function()
    local line = wageLine(panel, W.E2.uuid)
    T.eq("E2 a tired Experienced worker: a skill cut and a fatigue surcharge that add up to the rates shown",
        line, "Wage   $25 -> $30 /h  (skill -$2, fatigue +$7)")
    T.ok("E2b never 'skill' with a plus", line ~= nil and not string.find(line, "skill +", 1, true)
        and not string.find(line, "+$%d+ skill"))
end)

group("M1 tired Master", function()
    T.eq("M1 a tired Master is immune: skill cut only, no fatigue part",
        wageLine(panel, W.M1.uuid), "Wage   $25 -> $22 /h  (skill -$3)")
end)

group("L1 tired Legendary", function()
    T.eq("L1 a tired Legendary: skill cut only", wageLine(panel, W.L1.uuid), "Wage   $25 -> $21 /h  (skill -$4)")
end)

group("R1 rested Novice", function()
    T.eq("R1 a rested Novice: no parts", wageLine(panel, W.R1.uuid), "Wage   $25 -> $25 /h")
end)

group("F1 spent Novice", function()
    T.eq("F1 a Novice at full fatigue: +50 percent, all fatigue",
        wageLine(panel, W.F1.uuid), "Wage   $25 -> $37 /h  (fatigue +$12)")
end)

group("C1 client", function()
    local snap = wm:getRosterSnapshot()
    local s = _sfMockStream()
    WCRosterSyncEvent.new(snap):writeStream(s, nil)
    local client = newMission(false)
    g_currentMission = client
    local cwm = newManager(client)
    g_client, g_server = {}, nil
    local rx = WCRosterSyncEvent.emptyNew()
    rx:readStream(s, nil)
    T.ok("C1a the client holds the host snapshot", cwm.clientRosterSnapshot ~= nil
        and #(cwm.clientRosterSnapshot.workers or {}) == 7)
    local cpanel = WCRosterPanel.new(cwm.workerRoster, cwm.workerSystem)
    T.eq("C1 the client's dossier shows the tired Experienced worker's two parts",
        wageLine(cpanel, W.E2.uuid), "Wage   $25 -> $30 /h  (skill -$2, fatigue +$7)")
    T.eq("C1b and the tired Novice's surcharge as fatigue", wageLine(cpanel, W.N1.uuid),
        "Wage   $25 -> $32 /h  (fatigue +$7)")
    g_client, g_server = nil, nil
    g_currentMission = server
end)

group("X1 edges", function()
    -- A hand-built snapshot row: the dossier draws whatever row the snapshot holds.
    local function lineFor(row)
        row.uuid = 999
        local p = WCRosterPanel.new(wm.workerRoster, wm.workerSystem)
        p.selectedUuid = 999
        TEXTS = {}
        p:drawDetailPane({ count = 1, workers = { row } })
        for _, t in ipairs(TEXTS) do
            if type(t) == "string" and string.find(t, "^Wage") then return plain(t) end
        end
    end
    T.eq("X1a no effRate: the base rate and no parts", lineFor({ level = 2, baseRate = 25 }), "Wage   $25 -> $25 /h")
    T.eq("X1b base 0: no parts", lineFor({ level = 2, baseRate = 0, effRate = 0 }), "Wage   $0 -> $0 /h")
    T.eq("X1c no level reads as Novice: all of it fatigue",
        lineFor({ baseRate = 25, effRate = 32.5 }), "Wage   $25 -> $32 /h  (fatigue +$7)")
    T.eq("X1d no baseRate and no effRate", lineFor({ level = 1 }), "Wage   $0 -> $0 /h")
    -- A custom rate of 12.5: the base prints as 12, as the menu page and the dashboard print it
    -- (formatMoney at 0 decimals), and the parts add up to the rates shown.
    T.eq("X1e a 12.5 custom rate, tired Experienced: 12 -> 15, parts from the cut rates",
        lineFor({ level = 2, baseRate = 12.5, effRate = 12.5 * 0.95 * 1.3 }), "Wage   $12 -> $15 /h  (skill -$1, fatigue +$4)")
    -- A client reads both rates as float32 (WCNetworkEvents streamReadFloat32). For a custom rate of 22.222222 a
    -- Master's rate is 20 on the host; on the client float32(base) x 0.9 is 19.9999992 while float32(effRate) is
    -- 20.0. The values below are those float32 numbers (this harness's stream does not model float32).
    T.eq("X1f client float32: an immune Master shows no fatigue part from a float32 rounding",
        lineFor({ level = 3, baseRate = 22.222221374511719, effRate = 20.0 }), "Wage   $22 -> $20 /h  (skill -$2)")
end)
