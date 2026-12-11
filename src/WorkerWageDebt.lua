-- =========================================================
-- FS25 Worker Costs: unpaid wages become a debt, and a debt blocks new helpers (WC-166)
-- =========================================================
-- Before this file a farm could press Decline on every monthly bill for ever: the
-- wages were never paid and every helper kept working. Now:
--
--   * Decline turns the bill into a debt: the bill plus one late charge of 20 percent
--     (the floor of each worker row times 1.20, as the bill already priced a penalty).
--     The debt does not grow after that. Money does not move.
--   * Pay (or Escape) with too little money also makes a debt, at the bill amount, with
--     no late charge. Nothing is charged, so the balance never goes below zero.
--   * Grace: 2 game days on the game calendar (environment.currentMonotonicDay). The block
--     starts on the due day of the farm's earliest debt plus the grace. A later Decline
--     adds to the amount and never moves the day.
--   * The block, until the farm pays: no new helper starts on the paths below and nobody can be
--     hired. A refused start uses the engine's own refusal ("No permission!") plus our
--     notice. Work already running goes on. A looping job ends at the end of its loop
--     (getIsLooping reads false for it). Paths: the request event (H key, job menu,
--     Courseplay), getIsStartable of the five game job classes, AISystem:startJob (a direct
--     call raises an error), AutoDrive's Start button, and hires. Not guarded: AutoDrive's
--     Call Driver, its external StartDriving and its autostart after a load. Work that never ends (an AutoDrive loop with no
--     limit, an AutoDrive combine unloader, the base game conveyor job) is left running
--     until the player stops it: Worker Costs does not write another mod's state.
--   * Pay the debt with the Pay button of the roster panel or the console command
--     WorkerCostsPayDebt. All or nothing. Monthly Salary off keeps the debt.
--   * Multiplayer: only the farm of the machine that runs the game (single player, or the
--     farm of a listen host's own player) can owe. A dedicated server pays every bill when
--     it is made, as before.
--
-- Sourced after WorkerSystem.lua (main.lua); adds methods to WorkerSystem. The state is
-- WorkerSystem.wageDebt[farmId] = { owed, dueDay }, saved in workerWageDebt.xml.
-- =========================================================

WorkerWageDebt = WorkerWageDebt or {}

WorkerWageDebt.GRACE_DAYS  = 2          -- game days from the due day to the block (decided on issue 166)
WorkerWageDebt.SAVE_FILE   = "workerWageDebt.xml"
WorkerWageDebt.SAVE_ROOT   = "workerWageDebt"
WorkerWageDebt.SCHEMA      = "1"

-- ── the books ─────────────────────────────────────────────────────────────────

--- The debt book: { [farmId] = { owed = integer, dueDay = monotonic day } }.
function WorkerSystem:_wageDebtBook()
    if self.wageDebt == nil then self.wageDebt = {} end
    return self.wageDebt
end

--- Today on the game calendar: the monotonic day (never wraps at a year or a month).
function WorkerSystem:_calendarDay()
    local env = g_currentMission and g_currentMission.environment
    local day = env and (env.currentMonotonicDay or env.currentDay)
    if type(day) == "number" then return day end
    return nil
end

--- The one farm that can owe on this machine: the local player's real farm on a machine
--- that runs the game (single player, listen host). A dedicated server has no local
--- player and a client does not run the game: nil.
function WorkerSystem:_debtFarmId()
    local m = g_currentMission
    if m == nil or m.getIsServer == nil or not m:getIsServer() or g_client == nil then
        return nil
    end
    local id = nil
    pcall(function() id = m:getFarmId() end)
    if self:_isRealFarmId(id) then return id end
    return nil
end

--- What this farm owes: owed, the first day that is blocked, the due day. nil when nothing.
---@return number|nil owed
---@return number|nil blockDay
---@return number|nil dueDay
function WorkerSystem:getWageDebt(farmId)
    local e = farmId ~= nil and self:_wageDebtBook()[farmId] or nil
    if e == nil or (e.owed or 0) <= 0 then return nil end
    return e.owed, e.dueDay + WorkerWageDebt.GRACE_DAYS, e.dueDay
end

--- Add to a farm's debt. The due day only moves earlier, never later.
function WorkerSystem:addWageDebt(farmId, amount, dueDay)
    amount = math.floor(tonumber(amount) or 0)
    if not self:_isRealFarmId(farmId) or amount <= 0 then return false end
    dueDay = dueDay or self:_calendarDay()
    if dueDay == nil then return false end
    local book = self:_wageDebtBook()
    local e = book[farmId]
    if e == nil or (e.owed or 0) <= 0 then
        book[farmId] = { owed = amount, dueDay = dueDay }
    else
        e.owed = e.owed + amount
        if dueDay < e.dueDay then e.dueDay = dueDay end
    end
    return true
end

--- Does the debt of this farm block new helpers and hires now? The mod switched off
--- blocks nothing (it bills nothing either).
function WorkerSystem:isWageBlocked(farmId)
    if self.settings == nil or self.settings.enabled ~= true then return false end
    -- Only the farm of the machine that runs the game can owe (decision 6 of issue 166). A debt
    -- that this machine cannot pay (a save moved to a dedicated server, a host that changed
    -- farm) blocks nothing: nobody could ever clear it.
    if farmId == nil or farmId ~= self:_debtFarmId() then return false end
    local owed, blockDay = self:getWageDebt(farmId)
    if owed == nil then return false end
    local today = self:_calendarDay()
    return today ~= nil and today >= blockDay
end

-- ── notices ───────────────────────────────────────────────────────────────────

local function money(amount)
    return (g_i18n and g_i18n.formatMoney and g_i18n:formatMoney(amount, 0, true, true)) or tostring(amount)
end

local function text(key)
    return (g_i18n and g_i18n.getText and g_i18n:getText(key)) or key
end

--- Show one notice to the player of this machine. Not gated by the notifications
--- setting: a refused start must always say why. Dedicated servers have no HUD.
function WorkerSystem:_wageDebtNotice(key, ...)
    local msg = string.format(text(key), ...)
    if g_currentMission and g_currentMission.hud and g_currentMission.hud.showBlinkingWarning then
        g_currentMission.hud:showBlinkingWarning(msg, 4000)
    end
    self:log("%s", msg)
    return msg
end

--- The notice of a refused start or hire.
function WorkerSystem:noticeWageBlock(farmId)
    local owed = self:getWageDebt(farmId)
    if owed ~= nil then
        self:_wageDebtNotice("wc_debt_blocked", money(owed))
    end
end

--- The notice after a debt is made: what is owed and how long the grace is.
function WorkerSystem:noticeWageDebtStarted(farmId)
    local owed = self:getWageDebt(farmId)
    if owed ~= nil then
        self:_wageDebtNotice("wc_debt_started", money(owed), WorkerWageDebt.GRACE_DAYS)
    end
end

--- The line the salary dialog and the PDA page show: what is owed and from which day no
--- helper starts. nil when the debt farm owes nothing.
function WorkerSystem:getWageDebtLine(farmId)
    farmId = farmId or self:_debtFarmId()
    local owed, blockDay = self:getWageDebt(farmId)
    if owed == nil then return nil end
    return string.format(text("wc_debt_line"), money(owed), blockDay)
end

-- ── making a debt (Decline, Pay with too little money, an old unpaid part) ────

--- The debt of one UNPAID part on Decline: the floor of each worker row times 1.20, the
--- way the bill priced the old late charge. A bill that already carries that charge (an
--- older save declined last month) prices its rows at the base too, so the late charge
--- is one only: the debt of such a part equals what the bill showed.
local function partDebtAmount(part)
    local sum = 0
    for _, row in ipairs(part.baseRows or {}) do
        sum = sum + math.floor(row.amount * 1.20)
    end
    if sum <= 0 then return part.remaining or 0 end  -- a part with no rows: its own amount
    return sum
end

--- Can this farm's bill part become a debt? Only the debt farm of this machine.
function WorkerSystem:_canOwe(farmId)
    return farmId ~= nil and farmId == self:_debtFarmId()
end

--- Decline: move every UNPAID part of this bill that this machine can owe into the
--- debt. The other parts return to accrual, as Decline always did.
---@return number owedNow   the amount added to the debt
---@return boolean returned  true when some part went back to accrual
---@return number|nil declinedFarm  the real farm of the last returned part (WC-T1: it takes the 20%)
function WorkerSystem:_declineIntoDebt(bill, dueDay)
    local added, returned, declinedFarm = 0, false, nil
    for _, part in ipairs(bill.parts or {}) do
        if part.status == WorkerSystem.PART_UNPAID then
            if self:_canOwe(part.farmId) then
                local amount = partDebtAmount(part)
                if self:addWageDebt(part.farmId, amount, dueDay) then
                    added = added + amount
                    part.remaining = 0
                    part.status = WorkerSystem.PART_PAID  -- resolved off the bill, into the debt
                end
            else
                for _, row in ipairs(part.baseRows or {}) do
                    self:_accrueRow(part.farmId, row.key, row.name, row.amount)
                end
                part.remaining = 0
                part.status = WorkerSystem.PART_PAID
                returned = true
                if self:_isRealFarmId(part.farmId) then declinedFarm = part.farmId end
            end
        end
    end
    return added, returned, declinedFarm
end

--- Pay with too little money: the part becomes a debt at its amount, with no late
--- charge, and nothing is charged. True when the part was turned into a debt.
function WorkerSystem:_shortPayIntoDebt(part, dueDay)
    if not self:_canOwe(part.farmId) then return false end
    local farm = g_farmManager and g_farmManager:getFarmById(part.farmId)
    local balance = farm and farm.getBalance and farm:getBalance()
    if type(balance) ~= "number" or balance >= part.remaining then return false end
    if not self:addWageDebt(part.farmId, part.remaining, dueDay) then return false end
    part.remaining = 0
    part.status = WorkerSystem.PART_PAID  -- resolved off the bill, into the debt
    return true
end

--- An UNPAID part with no dialog to settle it (a save made while the dialog was open, or
--- loaded from an older version) becomes a debt of the same amount, due on the day of the
--- load. Monthly Salary off settles such parts by charging them instead.
function WorkerSystem:_adoptUnpaidParts()
    if not self.settings.monthlySalaryEnabled then return end
    local today = self:_calendarDay()
    if today == nil then return end
    local pendingId = self.pendingSalary and self.pendingSalary.billId
    for billId, bill in pairs(self.salaryBills or {}) do
        if billId ~= pendingId then
            for _, part in ipairs(bill.parts or {}) do
                if part.status == WorkerSystem.PART_UNPAID and (part.remaining or 0) > 0
                    and self:_canOwe(part.farmId) then
                    if self:addWageDebt(part.farmId, part.remaining, today) then
                        self:log("Unpaid part of bill %s (%d) is now a debt, due day %d", tostring(billId), part.remaining, today)
                        part.remaining = 0
                        part.status = WorkerSystem.PART_PAID
                    end
                end
            end
            if self:_billFullyResolved(bill) then
                self.salaryBills[billId] = nil
            end
        end
    end
end

-- ── paying the debt ───────────────────────────────────────────────────────────

--- Pay the whole debt of a farm, or nothing. The farm must hold the full amount.
---@return boolean paid
---@return string reason  "paid", "none", "funds" or "error"
function WorkerSystem:payWageDebt(farmId)
    local owed = self:getWageDebt(farmId)
    if owed == nil then return false, "none" end
    local farm = g_farmManager and g_farmManager:getFarmById(farmId)
    local balance = farm and farm.getBalance and farm:getBalance()
    if type(balance) ~= "number" or balance < owed then
        self:_wageDebtNotice("wc_debt_no_funds", money(owed))
        return false, "funds"
    end
    self._isProcessingPayment = true
    local ok, err = pcall(function()
        g_currentMission:addMoney(-owed, farmId, MoneyType.OTHER, false)
    end)
    self._isProcessingPayment = false
    if not ok then
        self:log("payWageDebt: addMoney error farm %s: %s", tostring(farmId), tostring(err))
        return false, "error"
    end
    self:_wageDebtBook()[farmId] = nil
    self:_wageDebtNotice("wc_debt_paid", money(owed))
    return true, "paid"
end

-- ── the daily check: warnings and adoption ────────────────────────────────────

--- Called from WorkerSystem:update. Warns on the day before the block and on the block
--- day (once per day each), and adopts old unpaid bill parts.
function WorkerSystem:tickWageDebt()
    self:_adoptUnpaidParts()
    self:_installAutoDriveGuard()
    local today = self:_calendarDay()
    if today == nil then return end
    local debtFarm = self:_debtFarmId()
    for farmId, e in pairs(self:_wageDebtBook()) do
        local owed, blockDay = self:getWageDebt(farmId)
        if owed ~= nil and farmId == debtFarm and self.settings.enabled == true then
            if today == blockDay - 1 and e.warnedDay ~= today then
                e.warnedDay = today
                self:_wageDebtNotice("wc_debt_warn_tomorrow", money(owed))
            elseif today >= blockDay and e.blockedDay == nil then
                -- On the block day, or the first tick after it when days were skipped
                -- (sleep, a load on a later day). Once for each session.
                e.blockedDay = today
                self:_wageDebtNotice("wc_debt_blocked", money(owed))
            end
        end
    end
end

-- ── save and load ─────────────────────────────────────────────────────────────

--- Write the debts. Written on every game save, with zero rows when nothing is owed, so
--- an older file can never bring back a debt that was paid since.
function WorkerSystem:saveWageDebt(missionInfo)
    local dir = missionInfo and missionInfo.savegameDirectory
    if dir == nil then return false end
    local path = dir .. "/" .. WorkerWageDebt.SAVE_FILE
    local root = WorkerWageDebt.SAVE_ROOT
    local xmlFile = XMLFile.create("wc_WageDebtXML", path, root)
    if xmlFile == nil then
        self:log("Wage debt save failed to create file: %s", path)
        return false
    end
    xmlFile:setString(root .. "#version", WorkerWageDebt.SCHEMA)
    local i = 0
    for farmId, e in pairs(self:_wageDebtBook()) do
        if (e.owed or 0) > 0 and self:_isRealFarmId(farmId) then
            local key = string.format("%s.debt(%d)", root, i)
            xmlFile:setInt(key .. "#farmId", farmId)
            xmlFile:setInt(key .. "#owed", math.floor(e.owed))
            xmlFile:setInt(key .. "#dueDay", math.floor(e.dueDay))
            i = i + 1
        end
    end
    xmlFile:save()
    xmlFile:delete()
    return true
end

--- Read the debts. A save with no file has none (a new career, or an older version).
--- A debt of a farm that no longer exists is dropped. Merged farms (an MP to SP
--- conversion) move their debt onto the surviving farm.
function WorkerSystem:loadWageDebt(missionInfo, mergedFarms)
    local dir = missionInfo and missionInfo.savegameDirectory
    if dir == nil then return false end
    local root = WorkerWageDebt.SAVE_ROOT
    local xmlFile = XMLFile.loadIfExists("wc_WageDebtXML", dir .. "/" .. WorkerWageDebt.SAVE_FILE, root)
    if xmlFile == nil then return false end
    local book = {}
    xmlFile:iterate(root .. ".debt", function(_, key)
        local farmId = xmlFile:getInt(key .. "#farmId", 0)
        local owed   = xmlFile:getInt(key .. "#owed", 0)
        local dueDay = xmlFile:getInt(key .. "#dueDay", 0)
        if dueDay <= 0 then dueDay = self:_calendarDay() or 1 end  -- a damaged row gets its full grace
        if type(mergedFarms) == "table" and mergedFarms[farmId] ~= nil then farmId = mergedFarms[farmId] end
        if self:_isRealFarmId(farmId) and owed > 0 then
            local e = book[farmId]
            if e == nil then
                book[farmId] = { owed = owed, dueDay = dueDay }
            else
                e.owed = e.owed + owed
                if dueDay < e.dueDay then e.dueDay = dueDay end
            end
        end
    end)
    xmlFile:delete()
    self.wageDebt = book
    return true
end

-- ── the block on every start path ─────────────────────────────────────────────
-- The wrappers read the live system through g_WorkerManager on every call, so a wrapper
-- left on an engine class by an earlier mission does nothing once its mod is gone.

local function liveSystem()
    local mgr = g_WorkerManager
    return mgr ~= nil and mgr.workerSystem or nil
end

local function vehicleFarm(job)
    local p = job.vehicleParameter
    local vehicle = p ~= nil and p.getVehicle ~= nil and p:getVehicle() or nil
    if vehicle ~= nil and vehicle.getOwnerFarmId ~= nil then return vehicle:getOwnerFarmId() end
    return nil
end

--- The engine's own start check of one job class: after the engine's checks pass, a
--- blocked farm gets the engine refusal START_ERROR_NO_PERMISSION and our notice.
local function wrapStartable(class)
    if class == nil or class.getIsStartable == nil or class.wcWageDebtStartable then return end
    class.wcWageDebtStartable = true
    class.getIsStartable = Utils.overwrittenFunction(class.getIsStartable, function(self, superFunc, connection)
        local startable, state = superFunc(self, connection)
        if startable ~= true then return startable, state end
        local ws = liveSystem()
        local farmId = vehicleFarm(self)
        if ws ~= nil and ws:isWageBlocked(farmId) then
            ws:noticeWageBlock(farmId)
            return false, class.START_ERROR_NO_PERMISSION
        end
        return startable, state
    end)
end

--- A looping job ends at the end of its loop while its farm is blocked.
local function wrapLooping(class)
    if class == nil or class.getIsLooping == nil or class.wcWageDebtLooping then return end
    class.wcWageDebtLooping = true
    class.getIsLooping = Utils.overwrittenFunction(class.getIsLooping, function(self, superFunc)
        local looping = superFunc(self)
        if looping then
            local ws = liveSystem()
            if ws ~= nil and ws:isWageBlocked(self.startedFarmId) then return false end
        end
        return looping
    end)
end

--- Install the block. Idempotent: an engine class is patched once per session.
function WorkerSystem:installWageDebtHooks()
    wrapStartable(AIJobFieldWork)
    wrapStartable(AIJobDeliver)
    wrapStartable(AIJobGoTo)
    wrapStartable(AIJobLoadAndDeliver)
    wrapStartable(AIJobConveyor)
    wrapLooping(AIJobDeliver)
    wrapLooping(AIJobLoadAndDeliver)

    -- The request event (H key, job menu, Courseplay's own job class, any mod that sends it) is
    -- refused here with the engine's own state before the job's start check or startJob run.
    -- Courseplay's job class has its own getIsStartable that no wrapper can reach (another mod's
    -- environment), and an error from startJob would unwind into Courseplay's start code after
    -- the client was told "started".
    if AIJobStartRequestEvent ~= nil and AIJobStartRequestEvent.run ~= nil and not AIJobStartRequestEvent.wcWageDebtRun then
        AIJobStartRequestEvent.wcWageDebtRun = true
        AIJobStartRequestEvent.run = Utils.overwrittenFunction(AIJobStartRequestEvent.run, function(self, superFunc, connection)
            local ws = liveSystem()
            if ws ~= nil and connection ~= nil and not connection:getIsServer() and self.job ~= nil then
                local farmId = vehicleFarm(self.job) or self.startFarmId
                if ws:isWageBlocked(farmId) then
                    ws:noticeWageBlock(farmId)
                    local jobTypeIndex = g_currentMission.aiJobTypeManager:getJobTypeIndex(self.job)
                    connection:sendEvent(AIJobStartRequestEvent.newServerToClient(AIJobFieldWork.START_ERROR_NO_PERMISSION, jobTypeIndex))
                    return
                end
            end
            return superFunc(self, connection)
        end)
    end

    -- Every start of a job that reaches the server (the H key, the job menu, Courseplay,
    -- AutoDrive's handover to a helper, any other mod) ends in AISystem:startJob. A
    -- direct call from a mod gets an error, as NPCFavor needs one to give back borrowed
    -- land. The request path is refused earlier: in the request event, and in getIsStartable.
    if AISystem ~= nil and AISystem.startJob ~= nil and not AISystem.wcWageDebtStart then
        AISystem.wcWageDebtStart = true
        AISystem.startJob = Utils.overwrittenFunction(AISystem.startJob, function(self, superFunc, job, startFarmId)
            local ws = liveSystem()
            if ws ~= nil and ws:isWageBlocked(startFarmId) then
                ws:noticeWageBlock(startFarmId)
                error("Worker Costs: unpaid wages, a helper cannot start (farm " .. tostring(startFarmId) .. ")")
            end
            return superFunc(self, job, startFarmId)
        end)
    end
end

--- AutoDrive's own start (the Start button and key): a new drive of a blocked farm does
--- not start. A drive that is running is not touched, and no AutoDrive state is written.
--- AutoDrive loads before or after this mod, so the guard installs when the class shows.
function WorkerSystem:_installAutoDriveGuard()
    -- Every mod runs in its own environment: AutoDrive's class is a global of ITS environment,
    -- reached as FS25_AutoDrive.ADInputManager (the engine sets _G[modName] = modEnv).
    -- Our own _G is our environment table, so the engine's real global table is getfenv(0)
    -- (as main.lua does for g_WorkerManager).
    -- The engine's table may answer through a metatable, so it is indexed, not rawget.
    local realG = (getfenv ~= nil and getfenv(0)) or _G
    local adEnv = realG["FS25_AutoDrive"]
    local im = (type(adEnv) == "table" and adEnv.ADInputManager) or ADInputManager
    if im == nil or im.input_start_stop == nil or im.wcWageDebtStart then return end
    im.wcWageDebtStart = true
    Logging.info("[Worker Costs] AutoDrive start guard installed (ADInputManager.input_start_stop)")
    im.input_start_stop = Utils.overwrittenFunction(im.input_start_stop, function(self, superFunc, vehicle, farmId)
        local ws = liveSystem()
        local sm = vehicle ~= nil and vehicle.ad ~= nil and vehicle.ad.stateModule or nil
        if ws ~= nil and sm ~= nil and sm.isActive ~= nil and not sm:isActive()
            and vehicle.getOwnerFarmId ~= nil then
            local ownerFarm = vehicle:getOwnerFarmId()
            if ws:isWageBlocked(ownerFarm) then
                ws:noticeWageBlock(ownerFarm)
                return
            end
        end
        return superFunc(self, vehicle, farmId)
    end)
end
