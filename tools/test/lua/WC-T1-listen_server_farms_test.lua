--!load: tools/test/lua/f282_environment_model.lua, src/settings/Settings.lua, src/WorkerRoster.lua, src/WorkerSystem.lua, src/WorkerWageDebt.lua, src/WorkerWagePremiums.lua, src/WorkerListenHost.lua
-- WC-T1: a listen server bills every farm's helpers. The addMoney hook drops the game's
-- own helper fee (MoneyType.AI) for every farm, but getActiveWorkers skipped every job
-- of a farm other than the local player's farm whenever this machine had a farm. On a
-- listen host that is the host's farm, so the helpers of farms 2..n worked for free.
--
-- THE ENTRY-POINT BAR: the REAL Settings and the REAL WorkerSystem, driven through
-- WorkerSystem:update(dt) frame by frame against the engine's clock model
-- (f282_environment_model.lua). The mission mock carries the jobs of two farms, a money
-- sink that records every charge with its farm, the local player's farm (getFarmId),
-- missionDynamicInfo.isMultiplayer, and a HUD that records every notice. The monthly
-- bill goes through the real triggerMonthlySalaryDialog with a recording dialog.
--
-- Machines:
--   listen host    multiplayer, g_client set, getFarmId() = 1 (the host's farm)
--   spectator host multiplayer, g_client set, getFarmId() = 0 (the host player has no farm)
--   dedicated      multiplayer, no g_client, getFarmId() = nil
--   single player  not multiplayer, g_client set, getFarmId() = 1
--
-- Groups:
--   A  daily mode on a listen host: farm 2 is billed to farm 2
--   B  the host's screens and notices keep to the host's farm
--   C  monthly mode on a listen host: farm 2's part is paid when the bill is made
--   D  the host's Decline is a debt of the host's farm (one 20% late charge), as for any farm
--   E  a spectator host pays every farm's part when the bill is made
--   F  single player and dedicated server are unchanged
--   G  jobs of the spectator farm or an invalid farm stay unbilled
--   H  only farm 2 worked: its part is paid, and the host gets no dialog
--   I  the host declines as farm 1, then joins farm 2: the debt stays with farm 1
--   J  a Decline is not a flag any more (no declining farm is saved); an older save keeps today's rule
--   K  a Decline that no farm can owe (the host changed farm): the next-bill 20% stays with farm 1

local HOUR = F282Env.HOUR
local RATE = 2400

local function pay(n)
    return math.floor(RATE * n * WorkerSystem.BILLED_HOURS_PER_DAY / 24)
end

local env, charges, notices, jobs, dialogCalls, showCalls
local localFarm   -- what getFarmId() returns; a test may change it (the host joins another farm)

local function newJob(farmId, name)
    local vehicle = { getFullName = function() return name .. "'s tractor" end }
    return {
        isRunning = true,
        startedFarmId = farmId,
        getHelperName = function() return name end,
        vehicleParameter = { getVehicle = function() return vehicle end },
    }
end

--- machine: "listen", "spectator", "dedicated" or "single".
local function world(machine)
    env = F282Env.new({ day = 3, hour = 8 })
    env.isSunOn = true
    charges, notices, dialogCalls, showCalls = {}, {}, {}, {}
    jobs = { newJob(1, "Hank"), newJob(2, "Fay") }
    localFarm = ({ listen = 1, spectator = 0, single = 1 })[machine]
    g_currentMission = {
        time = 0,
        environment = env,
        getIsServer = function() return true end,
        getFarmId = function() return localFarm end,
        missionDynamicInfo = { isMultiplayer = machine ~= "single" },
        addMoney = function(_, amount, farmId) charges[#charges + 1] = { amount = amount, farmId = farmId } end,
        aiSystem = { getActiveJobs = function() return jobs end },
        hud = { showBlinkingWarning = function(_, msg) notices[#notices + 1] = msg end },
    }
    if machine == "dedicated" then
        g_client, g_gui = nil, nil
    else
        g_client = true
        g_gui = { showDialog = function(_, name) showCalls[#showCalls + 1] = name end }
    end
    g_wcSalaryDialog = { setData = function(_, entries, total, month, isPenalty, payCb, declineCb)
        dialogCalls[#dialogCalls + 1] = { entries = entries, total = total, pay = payCb, decline = declineCb }
    end }
    WCSalaryDialog = { CLASS_NAME = "WCSalaryDialog" }
    g_sleepManager = nil
    -- Farms 1 and 2 exist (FarmManager:getFarmById gives nil for a farm that does not).
    g_farmManager = { getFarmById = function(_, id) if id == 1 or id == 2 then return {} end return nil end }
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
    settings.showNotifications = true
    settings.monthlySalaryEnabled = opts.monthly == true
    settings.customRate = RATE
    local sys = WorkerSystem.new(settings, nil)
    sys:initialize()
    sys:update(16)  -- baseline frame
    return sys
end

local function hours(sys, n)
    for _ = 1, n do
        F282Env.tick(env, HOUR)
        sys:update(16)
    end
end

--- Total charged to one farm (positive dollars).
local function paid(farmId)
    local t = 0
    for _, c in ipairs(charges) do
        if c.farmId == farmId then t = t - c.amount end
    end
    return t
end

--- What a farm owes now (0 when nothing): the unpaid-wage debt of WC-166.
local function owed(sys, farmId)
    return (sys:getWageDebt(farmId)) or 0
end

local function noticeAbout(name)
    for _, n in ipairs(notices) do
        if string.find(n, name, 1, true) then return true end
    end
    return false
end

-- ══════════════════════════════════════════════════════════════════════════
-- A. DAILY MODE, LISTEN HOST
-- ══════════════════════════════════════════════════════════════════════════
do
    world("listen")
    local sys = system()
    hours(sys, 8)                          -- 08:00-16:00, both farms' helpers work
    T.eq("A1 [reached] nothing is billed before midnight", #charges, 0)
    hours(sys, 8)                          -- 16:00-24:00, midnight settles the day
    T.eq("A2 farm 2's helper (16 hours) is billed to farm 2 at midnight (before: farm 2 paid 0)", paid(2), pay(16))
    T.eq("A3 the host's helper (16 hours) is billed to the host's farm, as before", paid(1), pay(16))
    T.eq("A4 no charge goes to any other farm", #charges, 2)
end
do
    world("listen")
    local sys = system()
    hours(sys, 6)                          -- 08:00-14:00
    jobs[2].isRunning = false              -- farm 2's helper is dismissed at 14:00
    hours(sys, 10)                         -- to midnight
    T.eq("A5 a farm-2 helper dismissed mid-day is billed to farm 2 at midnight", paid(2), pay(6))
    T.eq("A6 the host's helper that works on is billed for the whole day", paid(1), pay(16))
    hours(sys, 24)                         -- the next day, farm 2 does not work
    T.eq("A7 a dismissed farm-2 helper is billed once, not again on the next day", paid(2), pay(6))
end

do
    world("listen")
    jobs[2].getSkillLevel = function() return 1.0 end   -- a skilled helper: x1.2
    local sys = system()
    hours(sys, 16)
    T.eq("A8 a farm-2 helper that works on is settled as active, with its job's skill factor",
        paid(2), math.floor(RATE * 16 * WorkerSystem.BILLED_HOURS_PER_DAY / 24 * 1.2))
end

-- ══════════════════════════════════════════════════════════════════════════
-- B. THE HOST'S SCREENS AND NOTICES
-- ══════════════════════════════════════════════════════════════════════════
do
    world("listen")
    local sys = system()
    local listed = sys:getActiveWorkers()
    T.eq("B1 the host's worker list (no argument) has only the host's helper", #listed, 1)
    T.eq("B2 the listed helper is the host's", listed[1] and listed[1].farmId, 1)
    local billing = sys:getActiveWorkers(true)
    T.eq("B3 the billing list has both farms' helpers", #billing, 2)
    hours(sys, 6)
    jobs[2].isRunning = false
    hours(sys, 10)                         -- midnight: both farms billed
    T.ok("B4 [reached] farm 2 was billed", paid(2) > 0)
    T.ok("B5 the host sees its own Worker Payment notice", noticeAbout("Hank"))
    T.ok("B6 the host sees no notice for farm 2's charge or job end", not noticeAbout("Fay"))
end
do
    world("listen")
    local sys = system()
    hours(sys, 16)                         -- both helpers work on through midnight
    T.ok("B6b [reached] farm 2's working helper was billed", paid(2) > 0)
    T.ok("B6c no Worker Payment notice for farm 2's working helper", not noticeAbout("Fay"))
end
do
    world("listen")
    local sys = system({ monthly = true })
    hours(sys, 16)                         -- midnight accrues both farms
    T.eq("B7 [reached] farm 2's wages accrue in the monthly book",
        sys.monthlyCosts[2] ~= nil and next(sys.monthlyCosts[2]) ~= nil, true)
    T.eq("B8 the host's Month figure counts only the host's accrual", sys:_baseAccrualAggregate(), pay(16))
    notices = {}
    sys.settings.monthlySalaryEnabled = false
    sys:update(16)                         -- mode switched off: pending wages settled at once
    T.eq("B9 [reached] the mode switch charges farm 2 its accrual", paid(2), pay(16))
    T.eq("B10 the mode-switch notice gives the host's amount only",
        notices[#notices], string.format("Pending monthly wages settled: -%s", tostring(pay(16))))
end

-- ══════════════════════════════════════════════════════════════════════════
-- C. MONTHLY MODE, LISTEN HOST
-- ══════════════════════════════════════════════════════════════════════════
do
    world("listen")
    local sys = system({ monthly = true })
    hours(sys, 16)                         -- day 1 settled into the monthly book
    hours(sys, 4)                          -- 00:00-04:00 of the next day, still unsettled
    T.eq("C1 [reached] no money moves before the bill", #charges, 0)
    sys:triggerMonthlySalaryDialog(3)
    T.eq("C2 farm 2's part (20 hours) is paid to farm 2 when the bill is made", paid(2), pay(16) + pay(4))
    T.eq("C3 the host is not charged before the host's Pay", paid(1), 0)
    T.eq("C4 the dialog opens once", #showCalls, 1)
    local d = dialogCalls[1]
    T.eq("C5 the dialog lists only the host's helper", d and #d.entries, 1)
    T.eq("C6 the listed row is the host's", d and d.entries[1] and d.entries[1].farmId, 1)
    T.eq("C7 the dialog total is the host's part only", d and d.total, pay(16) + pay(4))
    T.eq("C7b no host notice for farm 2's automatic payment", #notices, 0)
    if d then d.pay() end
    T.eq("C8 the host's Pay charges the host's part", paid(1), pay(16) + pay(4))
    T.eq("C9 the host's Pay charges farm 2 nothing more", paid(2), pay(16) + pay(4))
    T.eq("C10 the bill is resolved and dropped", next(sys.salaryBills), nil)
end
do
    world("listen")
    local sys = system({ monthly = true })
    hours(sys, 16)
    sys:triggerMonthlySalaryDialog(3)      -- the host's part waits in the dialog
    T.eq("C11 the Month figure counts the host's unpaid part", sys:_baseAccrualAggregate(), pay(16))
    localFarm = 2                          -- the host's player joins farm 2
    T.eq("C12 the Month figure leaves out a part that is not the host player's farm", sys:_baseAccrualAggregate(), 0)
end

-- ══════════════════════════════════════════════════════════════════════════
-- D. THE HOST'S DECLINE
-- ══════════════════════════════════════════════════════════════════════════
do
    world("listen")
    local sys = system({ monthly = true })
    hours(sys, 16)
    sys:triggerMonthlySalaryDialog(3)
    local d = dialogCalls[1]
    if d then d.decline() end
    T.eq("D1 the host's Decline leaves farm 2's paid part paid", paid(2), pay(16))
    T.eq("D2 the host's Decline charges the host nothing now", paid(1), 0)
    T.eq("D3 the host's Decline is a debt of the host's farm: the bill plus one 20% late charge",
        owed(sys, 1), math.floor(pay(16) * 1.20))
    T.eq("D3b the host's rows do not go back to the book (the debt holds them)", sys:_baseAccrualAggregate(), 0)
    T.eq("D3c farm 2 owes nothing (its part was paid when the bill was made)", owed(sys, 2), 0)
    T.eq("D4 no farm-2 rows come back", sys.monthlyCosts[2], nil)
    hours(sys, 24)                         -- the next day: both farms work and are accrued
    sys:triggerMonthlySalaryDialog(4)
    T.eq("D5 farm 2's next part is paid without the 20% (the host declined, not farm 2)",
        paid(2), pay(16) + pay(24))
    local d2 = dialogCalls[2]
    T.eq("D6 the host's next part is the new day's rows only: no second 20% (the debt has it)",
        d2 and d2.total, pay(24))
    if d2 then d2.pay() end
    T.eq("D7 the host pays its new part without the 20%", paid(1), pay(24))
    T.eq("D8 the debt is still the one late charge", owed(sys, 1), math.floor(pay(16) * 1.20))
    T.eq("D9 no next-bill flag is left", sys.declinedLastMonth, false)
end

-- ══════════════════════════════════════════════════════════════════════════
-- E. SPECTATOR HOST (the host's player has no farm)
-- ══════════════════════════════════════════════════════════════════════════
do
    world("spectator")
    local sys = system({ monthly = true })
    hours(sys, 16)
    sys:triggerMonthlySalaryDialog(3)
    T.eq("E1 farm 1's part is paid when the bill is made", paid(1), pay(16))
    T.eq("E2 farm 2's part is paid when the bill is made", paid(2), pay(16))
    T.eq("E3 no dialog opens: no part is left for a player who has no farm", #showCalls, 0)
    T.eq("E4 the bill is resolved and dropped", next(sys.salaryBills), nil)
end

-- ══════════════════════════════════════════════════════════════════════════
-- F. SINGLE PLAYER AND DEDICATED SERVER, UNCHANGED
-- ══════════════════════════════════════════════════════════════════════════
do
    world("single")
    local sys = system()
    hours(sys, 16)
    T.eq("F1 single player: the player's helper is billed", paid(1), pay(16))
    T.eq("F2 single player: a job of another farm id (an NPC neighbour, issue #32) is not billed", paid(2), 0)
    T.eq("F3 single player: the billing list keeps the local-farm filter", #sys:getActiveWorkers(true), 1)
end
do
    world("single")
    local sys = system({ monthly = true })
    hours(sys, 16)
    sys:triggerMonthlySalaryDialog(3)
    if dialogCalls[1] then dialogCalls[1].decline() end
    hours(sys, 24)
    sys:triggerMonthlySalaryDialog(4)
    T.eq("F3b single player: a Decline is a debt (the bill plus the 20%), the same rule as on a listen host",
        owed(sys, 1), math.floor(pay(16) * 1.20))
    T.eq("F3c single player: the next bill is the new day's rows only, with no second 20%",
        dialogCalls[2] and dialogCalls[2].total, pay(24))
end
do
    world("dedicated")
    local sys = system()
    hours(sys, 16)
    T.eq("F4 dedicated: farm 1 is billed", paid(1), pay(16))
    T.eq("F5 dedicated: farm 2 is billed", paid(2), pay(16))
    T.eq("F6 dedicated: the screen list has every farm (no local farm)", #sys:getActiveWorkers(), 2)
end
do
    world("dedicated")
    local sys = system({ monthly = true })
    hours(sys, 16)
    sys.declinedLastMonth = true           -- a flag carried in a save from a machine with a dialog
    sys:triggerMonthlySalaryDialog(3)
    T.eq("F7 dedicated: every part is paid at once, farm 1 with the carried 20%", paid(1), math.floor(pay(16) * 1.20))
    T.eq("F8 dedicated: farm 2 with the carried 20%, as before", paid(2), math.floor(pay(16) * 1.20))
end

-- ══════════════════════════════════════════════════════════════════════════
-- G. JOBS WITH NO REAL FARM
-- ══════════════════════════════════════════════════════════════════════════
do
    world("listen")
    jobs = { newJob(0, "Npc"), newJob(15, "Invalid") }
    local sys = system()
    hours(sys, 16)
    T.eq("G1 spectator-farm and invalid-farm jobs are not billed on a listen host", #charges, 0)
end
do
    world("listen")
    jobs[3] = newJob(3, "Ghost")           -- farm 3 does not exist (an NPC mod's id, for example)
    local sys = system()
    hours(sys, 16)
    T.eq("G2 a listen host does not bill a job of a farm that does not exist", paid(3), 0)
    T.eq("G3 [reached] farm 2, which exists, is billed", paid(2), pay(16))
end
do
    world("listen")
    g_currentMission.getIsServer = function() return false end   -- a client of a multiplayer game
    local sys = system()
    T.eq("G4 a client is not a billing server: its billing list keeps the local-farm filter", #sys:getActiveWorkers(true), 1)
end

-- ══════════════════════════════════════════════════════════════════════════
-- H. ONLY FARM 2 WORKED THIS MONTH
-- ══════════════════════════════════════════════════════════════════════════
do
    world("listen")
    jobs[1].isRunning = false              -- the host has no helper this month
    local sys = system({ monthly = true })
    hours(sys, 16)
    sys:triggerMonthlySalaryDialog(3)
    T.eq("H1 farm 2's part is paid when the bill is made", paid(2), pay(16))
    T.eq("H2 the host is charged nothing", paid(1), 0)
    T.eq("H3 no dialog opens (no part for the host to decide)", #showCalls + #dialogCalls, 0)
    T.eq("H4 no salary waits for a Pay or a Decline", sys.pendingSalary, nil)
    T.eq("H5 the bill is resolved and dropped", next(sys.salaryBills), nil)
    T.eq("H6 no notice on the host for farm 2's money", #notices, 0)
end

-- ══════════════════════════════════════════════════════════════════════════
-- I. THE HOST DECLINES AS FARM 1, THEN JOINS FARM 2
-- ══════════════════════════════════════════════════════════════════════════
do
    world("listen")
    local sys = system({ monthly = true })
    hours(sys, 16)
    sys:triggerMonthlySalaryDialog(3)
    if dialogCalls[1] then dialogCalls[1].decline() end
    T.eq("I1 [reached] the decline is farm 1's debt", owed(sys, 1), math.floor(pay(16) * 1.20))
    T.eq("I1b no declining farm is kept (the debt is the record)", sys.declinedFarmId, nil)
    localFarm = 2                          -- the host's player joins farm 2
    hours(sys, 24)                         -- both farms work another day
    sys:triggerMonthlySalaryDialog(4)
    T.eq("I2 farm 1, which declined, is paid without a second 20% when the bill is made (it is now another farm)",
        paid(1), pay(24))
    T.eq("I2b farm 1's debt stays on farm 1's book", owed(sys, 1), math.floor(pay(16) * 1.20))
    local d = dialogCalls[2]
    T.eq("I3 the host's dialog now lists farm 2's part", d and d.entries[1] and d.entries[1].farmId, 2)
    T.eq("I4 farm 2's part (this day's work; its first month was paid at bill 3), with no 20% in the dialog",
        d and d.total, pay(24))
    if d then d.pay() end
    T.eq("I5 farm 2 pays its part without the 20%, on top of its first month", paid(2), pay(16) + pay(24))
    T.eq("I6 the declining farm is cleared once its 20% is in a bill", sys.declinedFarmId, nil)
end
do
    -- The host's farm changes while the dialog waits (for example held during sleep).
    world("listen")
    local sys = system({ monthly = true })
    hours(sys, 16)
    sys:triggerMonthlySalaryDialog(3)
    localFarm = 2
    if dialogCalls[1] then dialogCalls[1].decline() end
    T.eq("I7 the decline belongs to the farm whose rows it returned (farm 1), not to the host's new farm",
        sys.declinedFarmId, 1)
end
do
    world("single")
    local sys = system({ monthly = true })
    sys.declinedLastMonth, sys.declinedFarmId = true, 3
    sys:remapMergedFarms({ [3] = 1 })      -- a multiplayer save opened in single player: farm 3 merged into farm 1
    T.eq("I8 a farm merge moves the declining farm with its rows", sys.declinedFarmId, 1)
end

-- ══════════════════════════════════════════════════════════════════════════
-- J. THE DECLINING FARM ACROSS A SAVE AND LOAD
-- ══════════════════════════════════════════════════════════════════════════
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
    function x:save() local copy = {}; for k, v in pairs(self.data) do copy[k] = v end; DISK[self.path] = copy end
    function x:delete() end
    return x
end
XMLFile = {
    create = function(_, path) return newXml(path) end,
    loadIfExists = function(_, path)
        if DISK[path] == nil then return nil end
        local copy = {}; for k, v in pairs(DISK[path]) do copy[k] = v end
        return newXml(path, copy)
    end,
}
local INFO = { savegameDirectory = "/save/slot17" }
local FILE = INFO.savegameDirectory .. "/" .. WorkerSystem.MONTHLY_SAVE_FILE
do
    world("listen")
    local sys = system({ monthly = true })
    hours(sys, 16)
    sys:triggerMonthlySalaryDialog(3)
    if dialogCalls[1] then dialogCalls[1].decline() end
    T.eq("J1 [reached] the save is written", sys:saveMonthlyState(INFO), true)
    T.eq("J2 the save holds no declining farm (the Decline is a debt, saved in the debt file)",
        DISK[FILE] and DISK[FILE][WorkerSystem.MONTHLY_SAVE_ROOT .. "#declinedFarmId"], -1)
    world("listen")                        -- a new session loads the save
    local sys2 = system({ monthly = true })
    sys2:loadMonthlyState(INFO)
    T.eq("J3 the load restores no decline flag", sys2.declinedLastMonth, false)
    T.eq("J4 the load restores no declining farm", sys2.declinedFarmId, nil)
    localFarm = 2                          -- the host loads as farm 2
    hours(sys2, 16)
    sys2:triggerMonthlySalaryDialog(4)
    T.eq("J5 after the load farm 1's new part is paid with no 20% when the bill is made",
        paid(1), pay(16))
    T.eq("J6 after the load farm 2's part has no 20%", dialogCalls[1] and dialogCalls[1].total, pay(16))
    T.eq("J6b [reached] farm 2's part waits for the host", sys2.pendingSalary ~= nil, true)
    sys2:saveMonthlyState(INFO)            -- saved with the dialog open
    world("listen")
    localFarm = 2
    local sys3 = system({ monthly = true })
    sys3:loadMonthlyState(INFO)
    local _, billAfterLoad = next(sys3.salaryBills)
    local _, total = sys3:_billEntries(billAfterLoad or {})
    T.eq("J6c after a second load farm 2's unpaid part is still quoted without the 20% (part flag saved)", total, pay(16))
end
do
    -- An older save: the flag without a farm. A dedicated server keeps today's rule.
    DISK[FILE] = {}
    DISK[FILE][WorkerSystem.MONTHLY_SAVE_ROOT .. "#version"] = WorkerSystem.MONTHLY_SCHEMA_VERSION
    DISK[FILE][WorkerSystem.MONTHLY_SAVE_ROOT .. "#declinedLastMonth"] = true
    world("dedicated")
    local sys = system({ monthly = true })
    sys:loadMonthlyState(INFO)
    T.eq("J7 [reached] an older save: the flag, no farm", tostring(sys.declinedLastMonth) .. ":" .. tostring(sys.declinedFarmId), "true:nil")
    hours(sys, 16)
    sys:triggerMonthlySalaryDialog(3)
    T.eq("J8 dedicated, older save: farm 1 takes the 20%, as before", paid(1), math.floor(pay(16) * 1.20))
    T.eq("J9 dedicated, older save: farm 2 takes the 20%, as before", paid(2), math.floor(pay(16) * 1.20))
end
do
    -- The same older save on a listen host: never on a part that no dialog decides.
    DISK[FILE] = {}
    DISK[FILE][WorkerSystem.MONTHLY_SAVE_ROOT .. "#version"] = WorkerSystem.MONTHLY_SCHEMA_VERSION
    DISK[FILE][WorkerSystem.MONTHLY_SAVE_ROOT .. "#declinedLastMonth"] = true
    world("listen")
    local sys = system({ monthly = true })
    sys:loadMonthlyState(INFO)
    hours(sys, 16)
    sys:triggerMonthlySalaryDialog(3)
    T.eq("J10 listen host, older save: farm 2's part is paid without the 20%", paid(2), pay(16))
    T.eq("J11 listen host, older save: the host's part has the 20%", dialogCalls[1] and dialogCalls[1].total, math.floor(pay(16) * 1.20))
end

-- ══════════════════════════════════════════════════════════════════════════
-- K. A DECLINE THAT NO FARM CAN OWE (the host's player changed farm while the dialog waited)
--    The part of farm 1 is not a debt then (only the farm of the host's player can owe),
--    so its rows go back to accrual and the old next-bill 20% stays with farm 1.
-- ══════════════════════════════════════════════════════════════════════════
do
    world("listen")
    local sys = system({ monthly = true })
    hours(sys, 16)
    sys:triggerMonthlySalaryDialog(3)
    localFarm = 2                          -- the host's player joins farm 2 while the dialog waits
    if dialogCalls[1] then dialogCalls[1].decline() end
    T.eq("K1 [reached] farm 1's rows go back to the book, not into a debt", owed(sys, 1), 0)
    T.eq("K2 the 20% stays with farm 1", sys.declinedFarmId, 1)
    T.eq("K3 the flag is set", sys.declinedLastMonth, true)
    hours(sys, 24)
    sys:triggerMonthlySalaryDialog(4)
    T.eq("K4 farm 1 is paid with the 20% when the bill is made",
        paid(1), math.floor(pay(16) * 1.20) + math.floor(pay(24) * 1.20))
    local d = dialogCalls[2]
    T.eq("K5 the host's dialog (farm 2) has no 20%", d and d.total, pay(24))
    T.eq("K6 the flag and the farm are cleared once the bill is made",
        tostring(sys.declinedLastMonth) .. ":" .. tostring(sys.declinedFarmId), "false:nil")
end
do
    world("listen")
    local sys = system({ monthly = true })
    hours(sys, 16)
    sys:triggerMonthlySalaryDialog(3)
    localFarm = 2
    if dialogCalls[1] then dialogCalls[1].decline() end
    T.eq("K7 [reached] the save is written", sys:saveMonthlyState(INFO), true)
    T.eq("K8 the save holds the declining farm", DISK[FILE] and DISK[FILE][WorkerSystem.MONTHLY_SAVE_ROOT .. "#declinedFarmId"], 1)
    world("listen")
    localFarm = 2
    local sys2 = system({ monthly = true })
    sys2:loadMonthlyState(INFO)
    T.eq("K9 the load restores the decline flag and the farm",
        tostring(sys2.declinedLastMonth) .. ":" .. tostring(sys2.declinedFarmId), "true:1")
    hours(sys2, 16)
    sys2:triggerMonthlySalaryDialog(4)
    T.eq("K10 after the load farm 1 takes the 20% (paid when the bill is made)",
        paid(1), math.floor(pay(16) * 1.20) + math.floor(pay(16) * 1.20))
    T.eq("K11 after the load farm 2's part has no 20%", dialogCalls[1] and dialogCalls[1].total, pay(16))
    sys2:saveMonthlyState(INFO)            -- saved with the dialog open
    world("listen")
    localFarm = 2
    local sys3 = system({ monthly = true })
    sys3:loadMonthlyState(INFO)
    local _, billAfterLoad = next(sys3.salaryBills)
    local _, total = sys3:_billEntries(billAfterLoad or {})
    T.eq("K12 after a second load farm 2's unpaid part is still quoted without the 20% (part flag saved)", total, pay(16))
end

T.summary()
