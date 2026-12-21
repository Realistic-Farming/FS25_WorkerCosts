-- =========================================================
-- FS25 Worker Costs Mod (version 1.0.4.0)
-- =========================================================
-- Hourly wages for workers
-- =========================================================
-- Author: TisonK
-- =========================================================
-- COPYRIGHT NOTICE:
-- All rights reserved. Unauthorized redistribution, copying,
-- or claiming this code as your own is strictly prohibited.
-- Original author: TisonK
-- =========================================================
--
-- PRO-STAFF BUILD CHECKLIST — coordinator wiring in THIS file, ticked per phase
-- (full plan: docs/PRO_STAFF_PLAN.md):
--   [x] Phase 0 — own WorkerRoster; load on mission start; expose save entry
--   [x] Phase 1 — own WorkerJobTracker; subscribe on load, unsubscribe on delete;
--                 flush in-progress jobs before each roster save
--   [x] Phase 2 — XP/level handled by tracker+roster (no extra wiring needed)
--   [x] Phase 3 — pass the roster to WorkerSystem for the labor-cost pipeline
--   [x] Phase 4 — roster reachable via g_WorkerManager.workerRoster; WCWorkerStatsFrame
--                 shows level/fatigue (dashboard/wage-settings columns still pending)
--   [~] Phase 5 — getRosterSnapshot() read API DONE (cross-repo contract for the
--                 Farm Tablet Pro-Staff app); MP roster-sync events still pending
-- =========================================================
---@class WorkerManager
WorkerManager = WorkerManager or {}
local WorkerManager_mt = Class(WorkerManager)

-- RSF-F201 input record and expected sets. The record lives on this class table
-- (latched `WorkerManager = WorkerManager or {}` above) so it survives mission
-- teardown and a script reload; the per-mission instance only binds as owner.
local function wcInputRecord()
    return WorkerContextInput.record(WorkerManager, "_f201Input")
end

local function wcHasRosterPanel(owner) return owner.rosterPanel ~= nil end
local function wcHideRow(binding, eventId) binding:setActionEventTextVisibility(eventId, false) end

local WC_PLAYER_SPECS = {
    { action = "WC_OPEN_ROSTER", handler = "onOpenRosterInput", idField = "rosterPlayerEventId",
      present = wcHasRosterPanel, after = wcHideRow, up = false, down = true, always = false, startActive = true },
}
local WC_VEHICLE_SPECS = {
    { action = "WC_OPEN_ROSTER", handler = "onOpenRosterInput", idField = "rosterVehicleEventId",
      present = wcHasRosterPanel, after = wcHideRow, up = false, down = true, always = false, startActive = true },
}

-- Pro-Staff Phase 5: recruitment pool. The host keeps a small rotating set of
-- candidates the player can hire from the Farm Tablet Personnel app. Candidate
-- names come from this pool (no text-input field on a controller-friendly tablet).
WorkerManager.RECRUIT_POOL_SIZE = 4

-- #69 Daily hiring limit: at most this many new hires from the Hiring Hall per
-- in-game day. Server-authoritative; the counter resets on the day rollover.
WorkerManager.DAILY_HIRE_LIMIT = 5

-- #68 Progression-gated hiring: total accrued roster XP required before the recruit
-- roller will offer Experienced candidates. "Master" is NEVER offered in the pool —
-- it is earned exclusively through XP on the job (WorkerRoster.XP_MASTER).
WorkerManager.EXPERIENCED_UNLOCK_XP = 80
local RECRUIT_NAME_POOL = {
    "Alex", "Sam", "Jordan", "Casey", "Riley", "Morgan", "Taylor", "Jamie",
    "Drew", "Quinn", "Avery", "Parker", "Reese", "Skyler", "Hayden", "Rowan",
    "Emerson", "Finley", "Sawyer", "Blake", "Charlie", "Dakota", "Elliot", "Frankie",
}

---@param mission table  The FS25 Mission00 object
---@param modDirectory string
---@param modName string
---@return WorkerManager
function WorkerManager.new(mission, modDirectory, modName)
    local self = setmetatable({}, WorkerManager_mt)
    
    self.mission = mission
    self.modDirectory = modDirectory
    self.modName = modName
    
    self.settingsManager = SettingsManager.new()
    self.settings = Settings.new(self.settingsManager)

    -- Pro-Staff Phase 0: the mod-owned employee roster. Empty until first hire;
    -- populated from workerData.xml on mission load (server/SP only).
    self.workerRoster = WorkerRoster.new()

    -- Pro-Staff Phase 1: event-driven AI job lifecycle. Attributes jobs to roster
    -- workers and finalizes their hours/XP. Subscribed in onMissionLoaded.
    self.jobTracker = WorkerJobTracker.new(self.workerRoster, self.settings)

    -- Phase 3: WorkerSystem reads the roster (level/fatigue) for the labor-cost
    -- pipeline and recovers idle workers' fatigue daily.
    self.workerSystem = WorkerSystem.new(self.settings, self.workerRoster)

    -- HireHallCore framework (FR0-FR4): server-authoritative personnel lifecycle
    -- layered on top of the existing roster. Read-only consumer of Pro-Staff data;
    -- isolates its own state in worker.hireHallMeta and its own hireHallCore.xml.
    -- The global IS the singleton; self.hireHall just aliases it for the coordinator.
    if HireHallCore then
        self.hireHall = HireHallCore:setup(self.workerRoster, self.settings,
            self.workerSystem, self.jobTracker)
    end

    -- Phase 5: clickable roster panel (custom-drawn overlay). Client-only — it
    -- renders. Opened via the WorkerCostsRoster console command.
    if mission:getIsClient() and WCRosterPanel then
        self.rosterPanel = WCRosterPanel.new(self.workerRoster, self.workerSystem)
        self:installRosterInput(mission)
    end

    if mission:getIsClient() and g_gui then
        self.WorkerSettingsUI = WorkerSettingsUI.new(self.settings)
        
        -- FS25 does not pcall-wrap appendedFunction hooks on onFrameOpen.
        -- A throw here aborts InGameMenu.open() entirely, breaking ESC.
        -- Wrap inject() so any error is contained and logged.
        InGameMenuSettingsFrame.onFrameOpen = Utils.appendedFunction(InGameMenuSettingsFrame.onFrameOpen, function()
            local ok, err = pcall(function() self.WorkerSettingsUI:inject() end)
            if not ok then
                Logging.error("Worker Costs Mod: Settings injection failed: " .. tostring(err))
            end
        end)
        
        InGameMenuSettingsFrame.updateButtons = Utils.appendedFunction(InGameMenuSettingsFrame.updateButtons, function(frame)
            if self.WorkerSettingsUI then
                self.WorkerSettingsUI:ensureResetButton(frame)
            end
        end)
    end
    
    self.WorkerSettingsGUI = WorkerSettingsGUI.new()
    self.WorkerSettingsGUI:registerConsoleCommands()
    
    self.settings:load()
    
    return self
end

function WorkerManager:onMissionLoaded()
    -- Reload settings here, not in new().  WorkerManager.new() runs during
    -- Mission00.load (prepended), before missionInfo.savegameDirectory is set, so
    -- the load() in the constructor reads nothing and falls back to defaults.
    -- loadMission00Finished is the first guaranteed-safe window: the savegame has
    -- been read and savegameDirectory is populated for loaded careers, so the saved
    -- FS25_WorkerCosts.xml is actually applied (fixes settings reverting on reload).
    if self.settings then
        self.settings:load()
    end

    -- Register with SettingsHub (if installed) so FarmTablet's System Settings
    -- app can list Worker Costs' settings. No-ops safely if SettingsHub is absent.
    WorkerSettingsHubBridge.register(self)

    -- StateLedger (bedrock, delegate-when-present): when installed, the shared master
    -- save file becomes the load source of truth for the roster + hire-hall lifecycle;
    -- workerData.xml / hireHallCore.xml stay the standalone safety copies. No-ops when
    -- StateLedger is absent. Registered BEFORE loadWorkerData / hireHall:initialize
    -- below so the ledger's deserialize has already delivered when we read (register()
    -- forces the parse, since WorkerCosts loads in the same phase StateLedger parses).
    if WorkerStateLedgerBridge then
        WorkerStateLedgerBridge.register(self)
    end

    -- MasterHUD (bedrock, delegate-when-present): when installed, the roster panel's
    -- draw folds into MasterHUD's single suspend-aware loop and our own FSBaseMission
    -- .draw hook stands down. No-ops when MasterHUD is absent (own hook draws it).
    if WorkerMasterHUDBridge then
        WorkerMasterHUDBridge.register(self)
    end

    -- NetworkSync v2 (bedrock, delegate-when-present): when installed, the roster
    -- snapshot syncs through NS's 1Hz delta batch and the six worker commands route
    -- through NS's client-to-server action channel; WorkerCosts' own event classes
    -- stand down. No-ops when NetworkSync is absent. Registered on both server and
    -- client (server writes, client reads).
    if WorkerNetworkSyncBridge then
        WorkerNetworkSyncBridge.register(self)
    end

    -- Pro-Staff Phase 0: load the roster now that savegameDirectory is populated.
    -- The roster lives server-side; in multiplayer, clients receive it via sync
    -- (Phase 5), so only the server/SP host reads it from disk.
    if g_currentMission and g_currentMission:getIsServer() then
        self:loadWorkerData()

        -- Pro-Staff Phase 1: subscribe to the AI job lifecycle on the host only.
        -- The roster is server-authoritative; clients sync it in Phase 5.
        if self.jobTracker then
            self.jobTracker:initialize()
        end

        -- HireHallCore: give each loaded worker a lifecycle meta block and apply
        -- any persisted states. Host-only (the broker reads the real roster).
        if self.hireHall then
            self.hireHall:initialize(g_currentMission.missionInfo)
        end
    end

    if self.workerSystem then
        self.workerSystem:initialize()
        -- Restore the persisted monthly-salary accrual (server-side; its own file).
        -- After initialize() so nothing clobbers the loaded values.
        if g_currentMission and g_currentMission:getIsServer() then
            self.workerSystem:loadMonthlyState(g_currentMission.missionInfo)
            -- F223: apply the native MP-to-SP farm conversion map ONCE, after the
            -- snapshot is loaded and native farm loading has completed (mergedFarms is
            -- populated during FarmManager load, before loadMission00Finished). A repeat
            -- load/map cannot double-pool: remap retargets ids without re-adding money.
            local fm = g_farmManager
            if fm ~= nil and type(fm.mergedFarms) == "table" and next(fm.mergedFarms) ~= nil then
                self.workerSystem:remapMergedFarms(fm.mergedFarms)
            end
            -- WC-T9: the day's unsettled wages from the save, billed at the next midnight.
            WorkerUnsettledWages.load(self.workerSystem, g_currentMission.missionInfo, fm and fm.mergedFarms)
            -- WC-166: the unpaid-wage debt and its due day.
            self.workerSystem:loadWageDebt(g_currentMission.missionInfo, fm and fm.mergedFarms)
        end
    end

    -- Single startup banner — WorkerSystem no longer shows its own.
    if self.settings.enabled and self.settings.showNotifications then
        if g_currentMission and g_currentMission.hud then
            g_currentMission.hud:showBlinkingWarning(
                "Worker Costs Mod Active - Type 'workerCosts' for commands",
                4000
            )
        end
    end
end

function WorkerManager:update(dt)
    -- RSF-F201: admission reset is the first input act of every update interval,
    -- before the server/client gates below.
    WorkerContextInput.resetAdmission(wcInputRecord())
    -- Wage billing is server-authoritative. workerSystem:update runs the payment
    -- tick that calls g_currentMission:addMoney, so a pure MP client must never
    -- enter it. (Clients being spared today only because aiSystem:getActiveJobs()
    -- returns empty is incidental cover, not a gate.) SP is a server, so this is
    -- a no-op there. The client roster-sync pull below stays OUTSIDE this gate.
    local isServer = g_currentMission ~= nil
        and g_currentMission.getIsServer ~= nil
        and g_currentMission:getIsServer()

    if isServer and self.workerSystem then
        self.workerSystem:update(dt)
    end
    if self.hireHall then
        self.hireHall:update(dt)   -- host-only; drives the time-sliced evolution engine
    end
    if self.rosterPanel then
        self.rosterPanel:update()
    end

    -- Pro-Staff Phase 5: a pure MP client pulls the roster mirror from the host.
    -- Retry a handful of times in case our first request beats the host's mod init
    -- on join; stop as soon as the first snapshot lands. Stands down when NetworkSync
    -- is active: NS auto-requests a full snapshot on join and delivers it through the
    -- bridge's onReadState, so this own-event pull would be redundant.
    local nsActive = WorkerNetworkSyncBridge and WorkerNetworkSyncBridge.active
    if not nsActive and g_currentMission and not g_currentMission:getIsServer() then
        if self.clientRosterSnapshot == nil and (self._syncRetries or 0) < 6 then
            self._syncRetryTimer = (self._syncRetryTimer or 2500) + dt
            if self._syncRetryTimer >= 2500 then
                self._syncRetryTimer = 0
                self._syncRetries = (self._syncRetries or 0) + 1
                WCNetwork_RequestRosterSync()
            end
        end
    end
end

-- Pro-Staff Phase 0: roster persistence entry points.
-- saveWorkerData is invoked from the FSCareerMissionInfo.saveToXMLFile hook in
-- main.lua (the real game-save event) — deliberately NOT from delete(), so a
-- quit-without-saving never overwrites the savegame's roster.

function WorkerManager:saveWorkerData(missionInfo)
    if not self.workerRoster then
        return
    end
    -- Phase 1 refinement: credit in-progress jobs so a save mid-job persists the
    -- time worked so far (stats otherwise only finalize on job stop).
    if self.jobTracker then
        self.jobTracker:flushActiveJobs()
        -- #79 Record resume markers for in-progress jobs so the same worker re-binds
        -- after a reload (AI jobs persist on the vehicle) instead of auto-hiring anew.
        self.jobTracker:persistResumeBindings()
    end
    missionInfo = missionInfo or (g_currentMission and g_currentMission.missionInfo)
    self.workerRoster:save(missionInfo)

    -- HireHallCore lifecycle state persists alongside the roster, into its own
    -- isolated hireHallCore.xml (a bad write here can never corrupt the roster file).
    if self.hireHall then
        self.hireHall:save(missionInfo)
    end
end

--- The wage books: the monthly-salary accrual and bills (workerMonthlySalary.xml) and
--- the day's unsettled wages (WC-T9, workerUnsettledWages.xml). Written only from the
--- career-save hook (main.lua), never from saveWorkerData, which roster commands also
--- call mid-session. A mid-session write would put this session's money next to an
--- older game save: after a quit without saving, the load would then bill hours that
--- the older save also restores (twice), or carry accrual from a later time.
function WorkerManager:saveWageBooks(missionInfo)
    if self.workerSystem and g_currentMission and g_currentMission:getIsServer() then
        -- Each book is saved on its own and a raise is logged, not rethrown. This runs inside
        -- FSCareerMissionInfo.saveToXMLFile (main.lua), which the engine's SavegameController
        -- calls without a pcall (SavegameController.lua:397): an error here would end the rest
        -- of the game save. A book that failed is not written this save; the other one is.
        local ws = self.workerSystem
        -- Monthly-salary accrual persists into its own isolated file so a mid-month
        -- reload cannot drop wages owed (monthly mode settles once at month end).
        local ok, err = pcall(ws.saveMonthlyState, ws, missionInfo)
        if not ok then
            Logging.error("[Worker Costs] The monthly wage book was not saved: %s", tostring(err))
        end
        ok, err = pcall(WorkerUnsettledWages.save, ws, missionInfo)
        if not ok then
            Logging.error("[Worker Costs] The unsettled wages were not saved: %s", tostring(err))
        end
        ok, err = pcall(ws.saveWageDebt, ws, missionInfo)
        if not ok then
            Logging.error("[Worker Costs] The wages owed were not saved: %s", tostring(err))
        end
    end
end

function WorkerManager:loadWorkerData()
    if not self.workerRoster then
        return
    end
    -- StateLedger is the load source of truth when present and it delivered a roster
    -- block; otherwise import the standalone workerData.xml (also the first-load path
    -- right after installing the ledger onto an existing save, where the ledger has
    -- no block yet). workerData.xml is written every save regardless, as a safety copy.
    if WorkerStateLedgerBridge and WorkerStateLedgerBridge.hasRosterState() then
        WorkerStateLedgerBridge.applyRosterState(self.workerRoster)
        return
    end
    local missionInfo = g_currentMission and g_currentMission.missionInfo
    self.workerRoster:loadIfExists(missionInfo)
end

-- =========================================================
-- Pro-Staff Phase 5: recruitment pool (server-authoritative)
-- =========================================================

-- #68 Total XP across the whole roster — the "farm progression" signal that gates
-- which tiers the Hiring Hall will offer. Rises as the player's staff put in hours.
function WorkerManager:_totalRosterXP()
    local sum = 0
    if self.workerRoster then
        for _, w in ipairs(self.workerRoster:getAll()) do
            sum = sum + (w.totalXP or 0)
        end
    end
    return sum
end

-- #68 The highest tier the recruit roller may currently offer. Master is never
-- recruitable (earned via XP only); Experienced unlocks once the farm has invested
-- enough total staff XP. Novice is always available.
function WorkerManager:_maxRecruitTier()
    if self:_totalRosterXP() >= WorkerManager.EXPERIENCED_UNLOCK_XP then
        return WorkerRoster.LEVEL_EXPERIENCED
    end
    return WorkerRoster.LEVEL_NOVICE
end

-- Roll a single recruit. Level is weighted toward Novice; an Experienced recruit
-- costs more to sign (computeHireCost scales by level). Master is intentionally
-- excluded from the pool entirely (#68 — it is an earned milestone, not a hire).
function WorkerManager:_generateRecruit()
    local level = WorkerRoster.LEVEL_NOVICE
    if self:_maxRecruitTier() >= WorkerRoster.LEVEL_EXPERIENCED then
        -- ~20% Experienced once unlocked; the rest stay Novice.
        if math.random() < 0.20 then
            level = WorkerRoster.LEVEL_EXPERIENCED
        end
    end

    local name = RECRUIT_NAME_POOL[math.random(1, #RECRUIT_NAME_POOL)]
    local hireCost = self.workerSystem and self.workerSystem:computeHireCost(level) or 0
    return { name = name, level = level, hireCost = hireCost }
end

-- The current pool, generated lazily and refilled after each hire. Server/SP only;
-- clients read the pool through the synced snapshot.
-- #72 The hiring hall rotates once per in-game day. The pool lives on the roster
-- (persisted across save/reload), and a fresh roll happens only when the game-day
-- advances — never on demand — so candidates are stable within a day. Lazy: the
-- rotation is applied the first time the pool is read on a new day.
function WorkerManager:_rolloverRecruitPool()
    local roster = self.workerRoster
    if not roster then
        return
    end
    local today = self:_currentDay()
    if roster.recruitPool == nil or roster.poolRotationDay ~= today then
        self:refreshRecruitPool()
        roster.poolRotationDay = today
    end
end

function WorkerManager:getRecruitPool()
    if not self.workerRoster then
        return {}
    end
    self:_rolloverRecruitPool()
    return self.workerRoster.recruitPool
end

-- Roll a brand-new full pool. Internal: callers go through _rolloverRecruitPool so
-- the day gate is always honoured. Hired slots still backfill in _doHire so the
-- hall stays full between daily rotations.
function WorkerManager:refreshRecruitPool()
    if not self.workerRoster then
        return
    end
    local pool = {}
    for i = 1, WorkerManager.RECRUIT_POOL_SIZE do
        pool[i] = self:_generateRecruit()
    end
    self.workerRoster.recruitPool = pool
end

-- =========================================================
-- Pro-Staff Phase 5: roster snapshot — the cross-repo read contract
-- =========================================================

-- #78 Read a worker's HireHallCore-owned meta for the snapshot: the lifecycle
-- state (available / onLeave / injured / ...) plus a compact job-history summary.
-- Guarded and host-only (HireHallCore lives on the host); returns safe defaults
-- when HireHallCore is absent or disabled. Shipping these in the snapshot is what
-- lets MP clients and the dossier render lifecycle + resume without a local roster.
function WorkerManager:_workerHallMeta(worker)
    local state = "available"
    local jobs, done, failed = 0, 0, 0
    local core = HireHallCore
    if core and core.core then
        if core.core.Lifecycle and core.core.Lifecycle.getState then
            local ok, s = pcall(function() return core.core.Lifecycle:getState(worker) end)
            if ok and s then state = s end
        end
        if core.core.History and core.core.History.summarize then
            local ok, sum = pcall(function() return core.core.History:summarize(worker) end)
            if ok and sum then
                jobs   = sum.jobs or 0
                done   = sum.completed or 0
                failed = (sum.failed or 0) + (sum.dismissed or 0)
            end
        end
    end
    return state, jobs, done, failed
end

-- Build the live, enriched snapshot. Server/SP only — it reads roster, settings,
-- and the wage pipeline. The snapshot doubles as the multiplayer wire format
-- (WCRosterSyncEvent), so every derived value clients need is computed here once.
function WorkerManager:getServerSnapshot()
    local settings   = self.settings
    local workerSys  = self.workerSystem
    local baseRate   = (settings and settings.getWageRate and settings:getWageRate()) or 0

    -- Aggregate "this month" accrued wages from the worker system. F223: monthlyCosts
    -- is now nested per farm, and frozen unpaid bills also carry owed base wages, so the
    -- display aggregate is assembled by the owner helper (unbilled base + unpaid frozen
    -- base portions). Keeps the existing "base accrual" meaning; no penalised final here.
    local monthAccrued = 0
    if workerSys and workerSys._baseAccrualAggregate then
        monthAccrued = workerSys:_baseAccrualAggregate()
    end

    local snapshot = {
        authoritative = true,
        count   = 0,
        working = 0,   -- workers currently driving a vehicle on a live AI job
        pinned  = 0,   -- workers with a persistent vehicle assignment
        levels  = { novice = 0, experienced = 0, master = 0, legendary = 0 },
        workers = {},
        recruits = {},
        finance = {
            baseRate        = baseRate,
            -- WC-T2: Hourly is the only cost mode. Both stay on the wire: FarmTablet's
            -- Personnel app reads them, and shows "/ha" when isHourly is missing.
            isHourly        = true,
            costModeName    = "Hourly",
            wageLevelName   = (settings and settings.getWageLevelName and settings:getWageLevelName()) or "",
            monthAccrued    = math.floor(monthAccrued),
            estIntervalCost = (workerSys and workerSys.getEstimatedIntervalCost and workerSys:getEstimatedIntervalCost()) or 0,
            proStaffDelta   = 0,   -- summed below
        },
        -- #69 Daily hiring quota, so the FarmTablet/clients can show "x of 5 today".
        hiring = {
            limit     = WorkerManager.DAILY_HIRE_LIMIT,
            usedToday = self:getHiresUsedToday(),
            remaining = math.max(0, WorkerManager.DAILY_HIRE_LIMIT - self:getHiresUsedToday()),
        },
        -- [MAINTENANCE row 271] The server's admin settings, raw, so a client shows the server's values, not its
        -- own file's (applyClientSnapshot applies them on a pure client).
        settings = {
            enabled              = settings ~= nil and settings.enabled ~= false,
            costMode             = Settings.COST_MODE_HOURLY,   -- WC-T2: the only cost mode
            wageLevel            = settings and settings.wageLevel or Settings.WAGE_LEVEL_MEDIUM,
            customRate           = settings and settings.customRate or 0,
            monthlySalaryEnabled = settings ~= nil and settings.monthlySalaryEnabled ~= false,
        },
    }

    if self.workerRoster then
        -- #67 Trusted workers sort to the top here too, so every consumer (panel,
        -- tablet, MP client) shows the same favorite-first ordering.
        for _, w in ipairs(self.workerRoster:getDisplayOrder()) do
            local isWorking = w.assignedVehicleId ~= nil
            local isPinned  = w.assignedVehicleUniqueId ~= nil
            local status    = isWorking and "working" or "idle"
            if isPinned then status = status .. ", pinned" end

            snapshot.count = snapshot.count + 1
            if isWorking then snapshot.working = snapshot.working + 1 end
            if isPinned  then snapshot.pinned  = snapshot.pinned  + 1 end

            local level = w.level or WorkerRoster.LEVEL_NOVICE
            if level == WorkerRoster.LEVEL_LEGENDARY then
                snapshot.levels.legendary = snapshot.levels.legendary + 1
            elseif level == WorkerRoster.LEVEL_MASTER then
                snapshot.levels.master = snapshot.levels.master + 1
            elseif level == WorkerRoster.LEVEL_EXPERIENCED then
                snapshot.levels.experienced = snapshot.levels.experienced + 1
            else
                snapshot.levels.novice = snapshot.levels.novice + 1
            end

            -- Indicative per-worker rate: base * level-efficiency, then fatigue
            -- surcharge (Master and above are immune; a Legendary worker is never
            -- treated worse than a Master, matching the authoritative charge in
            -- WorkerSystem:calculateLaborCost). Situational night/weather
            -- multipliers are deliberately excluded, this is the steady-state rate.
            local fatigue     = w.fatigue or 0
            local levelFactor = WorkerSystem.LEVEL_WAGE_FACTOR[level] or 1.0
            local effRate     = baseRate * levelFactor
            if level < WorkerRoster.LEVEL_MASTER and fatigue > 0 then
                effRate = effRate * (1 + fatigue * WorkerSystem.FATIGUE_SURCHARGE)
            end
            snapshot.finance.proStaffDelta = snapshot.finance.proStaffDelta + (effRate - baseRate)

            -- #78 HireHallCore-owned meta, shipped in the snapshot so clients + the
            -- dossier render lifecycle + resume without a local roster read.
            local lifeState, histJobs, histDone, histFailed = self:_workerHallMeta(w)

            table.insert(snapshot.workers, {
                uuid       = w.uuid,
                name       = w.name or "Worker",
                level      = level,
                levelName  = WorkerRoster.levelName(level),
                totalHours = w.totalHours or 0,
                totalJobs  = w.totalJobs or 0,
                fatigue    = fatigue,   -- 0..1
                working    = isWorking,
                pinned     = isPinned,
                trusted    = w.trusted == true,
                status     = status,
                baseRate   = baseRate,
                effRate    = effRate,
                proStaffDelta = effRate - baseRate,
                severance  = (workerSys and workerSys:computeSeverance(level)) or 0,
                -- #78 lifecycle + history resume (synced to clients)
                lifecycleState = lifeState,
                histJobs   = histJobs,
                histDone   = histDone,
                histFailed = histFailed,
            })
        end
    end

    -- Recruit pool (slot-indexed so the client can name the exact slot to hire).
    for i, cand in ipairs(self:getRecruitPool()) do
        table.insert(snapshot.recruits, {
            slot      = i,
            name      = cand.name,
            level     = cand.level,
            levelName = WorkerRoster.levelName(cand.level),
            hireCost  = cand.hireCost,
        })
    end

    return snapshot
end

-- The public read contract. Server/SP computes live; a pure MP client returns the
-- last snapshot synced from the host (or an empty, non-authoritative placeholder
-- until the first sync arrives, so consumers can show a "host-managed" note).
function WorkerManager:getRosterSnapshot()
    local isServer = (g_currentMission ~= nil
        and g_currentMission.getIsServer ~= nil
        and g_currentMission:getIsServer()) and true or false

    if isServer then
        return self:getServerSnapshot()
    end

    return self.clientRosterSnapshot or {
        authoritative = false,
        count   = 0,
        working = 0,
        pinned  = 0,
        levels  = { novice = 0, experienced = 0, master = 0, legendary = 0 },
        workers = {},
        recruits = {},
        finance = {},
        hiring  = { limit = WorkerManager.DAILY_HIRE_LIMIT, usedToday = 0, remaining = WorkerManager.DAILY_HIRE_LIMIT },
    }
end

-- [MAINTENANCE row 271] The admin settings the roster snapshot carries to clients (SettingsHubBridge's adminOnly keys).
WorkerManager.SYNCED_SETTINGS = { "enabled", "costMode", "wageLevel", "customRate", "monthlySalaryEnabled" }

-- Client stores the host's snapshot mirror (called from WCRosterSyncEvent and the NetworkSync bridge's reads).
function WorkerManager:applyClientSnapshot(snapshot)
    self.clientRosterSnapshot = snapshot
    -- [MAINTENANCE row 271] On a pure client the server's admin settings become this machine's, so every reader
    -- (the dashboard, menu page, About, Stats, the PDA page, the editing UIs' option states) shows the server's
    -- values. Raw assignment, not setCostMode/setWageLevel (each logs, and NetworkSync's delta lands every second),
    -- and no save; the player-local keys (showNotifications, debugMode) are untouched.
    local isServer = g_currentMission ~= nil and g_currentMission.getIsServer ~= nil and g_currentMission:getIsServer()
    local st = type(snapshot) == "table" and snapshot.settings or nil
    if not isServer and type(st) == "table" and self.settings ~= nil then
        for _, key in ipairs(WorkerManager.SYNCED_SETTINGS) do
            if st[key] ~= nil then self.settings[key] = st[key] end
        end
    end
end

-- [MAINTENANCE row 271] Every settings writer ends in Settings:save (the hub's applyChange, the wage settings
-- frame, WorkerSettingsUI, the PDA page, the console setters), which calls this: on the server, once the mission
-- has started and not while shutting down, the roster sync carries the new settings to clients.
-- [MAINTENANCE row 290] On a pure client the same choke point sends the server the admin keys this machine
-- changed, so an admin's edit reaches the server and every client.
function WorkerManager:onSettingsSaved()
    if self._shuttingDown then return end
    if g_currentMission == nil or g_currentMission.isMissionStarted ~= true then return end
    if g_server ~= nil then
        self:_broadcastRosterSync()
    elseif g_client ~= nil then
        self:_sendAdminEditsToServer()
    end
end

-- [MAINTENANCE row 290] The admin keys this client changed since the last snapshot it applied, as positional
-- key/value pairs. With no snapshot yet there is no baseline and nothing is sent: a save before the first
-- snapshot must not push this machine's file values at the server. The player-local keys are never in the list.
function WorkerManager:_adminEditsSinceSnapshot()
    local snap = self.clientRosterSnapshot
    local base = type(snap) == "table" and snap.settings or nil
    if type(base) ~= "table" or self.settings == nil then return nil end
    local args = {}
    for _, key in ipairs(WorkerManager.SYNCED_SETTINGS) do
        local value = self.settings[key]
        if value ~= nil and value ~= base[key] then
            args[#args + 1] = key
            args[#args + 1] = value
        end
    end
    return args
end

function WorkerManager:_sendAdminEditsToServer()
    local args = self:_adminEditsSinceSnapshot()
    if args == nil or #args == 0 then return end
    WCNetwork_SendSettings(args)
end

-- [MAINTENANCE row 290] What the server accepts for each admin key: the values the setters, the hub's defs
-- (SettingsHubBridge.lua:47-50) and the snapshot carry. NaN fails both customRate comparisons. costMode is not a
-- hub row any more (WC-T2): the setter, the snapshot and the file load all hold it at 1 (Hourly).
WorkerManager.SETTING_CHECKS = {
    enabled              = function(v) return type(v) == "boolean" end,
    costMode             = function(v) return v == Settings.COST_MODE_HOURLY end,   -- WC-T2: Per Hectare (2) was removed
    wageLevel            = function(v) return v == Settings.WAGE_LEVEL_LOW or v == Settings.WAGE_LEVEL_MEDIUM or v == Settings.WAGE_LEVEL_HIGH end,
    customRate           = function(v) return type(v) == "number" and v >= 0 and v <= 1000 end,
    monthlySalaryEnabled = function(v) return type(v) == "boolean" end,
}

-- [MAINTENANCE row 290] SERVER: a client admin's settings edit (the NetworkSync action or WCSettingsChangeEvent,
-- each after its own master-user gate). Each valid key is applied through the setters, then one save, whose
-- onSettingsSaved sends the roster sync so every client converges, the sender included. An invalid key is refused
-- and the request logs once. Returns true when nothing was refused.
function WorkerManager:applySettingsFromNetwork(args)
    local s = self.settings
    if s == nil or type(args) ~= "table" then return false end
    local applied, refused = 0, {}
    for i = 1, #args, 2 do
        local key, value = args[i], args[i + 1]
        local check = type(key) == "string" and WorkerManager.SETTING_CHECKS[key] or nil
        if check ~= nil and check(value) then
            if key == "costMode" then
                s:setCostMode(value)
            elseif key == "wageLevel" then
                s:setWageLevel(value)
            else
                s[key] = value
            end
            applied = applied + 1
        else
            refused[#refused + 1] = tostring(key) .. "=" .. tostring(value)
        end
    end
    if #refused > 0 then
        Logging.warning("[Worker Costs] Refused a client's settings change: %s", table.concat(refused, ", "))
    end
    if applied > 0 then
        s:save()
    end
    return #refused == 0
end

-- Farm-scoped roster read (companion maturity ask, e.g. DairyCore staffing context).
-- IMPORTANT: WorkerCosts keeps a SINGLE SHARED roster. Workers are not owned per
-- farm; a farmId only governs which account is charged at hire/fire time
-- (WCWorkerCommandEvent), never worker ownership. So there is no per-worker farm
-- attribution to filter on: this returns the whole roster the farm draws from. The
-- farmId is validated for the requested API shape (and to reject the spectator farm 0)
-- but does not sub-filter. If true per-farm segmentation is ever needed, workers must
-- first carry a farmId (a roster model change + save migration) -- flag to design, do
-- not fake it here. Reads through getRosterSnapshot, so it honors the MP client mirror.
-- @return array of worker entries (same shape as snapshot.workers); {} for an invalid farm.
function WorkerManager:getWorkersForFarm(farmId)
    if type(farmId) ~= "number" or farmId <= 0 then return {} end
    local snap = self:getRosterSnapshot()
    return (snap and snap.workers) or {}
end

-- =========================================================
-- F223 / C3: payroll obligations read contract (for the emergency-loan forecast)
-- =========================================================
-- IncomeMod's emergency loan calls this COLON method on mission.workerCostsManager to
-- learn a farm's dated payroll cash bills for its one-period cash forecast. Server-only
-- and PURE: it never issues, pays, flushes open work or migrates (the owner keeps its
-- money and formulas; C3 only reads). Delegates to the WorkerSystem collector, which
-- returns a copied version-1 snapshot that never aliases live payroll state. `horizon`
-- carries the shared date contract { asOf, horizonEnd, daysPerPeriod, dayInPeriod }.
---@param farmId number
---@param horizon table
---@return table  version-1 payroll obligations snapshot
function WorkerManager:getPayrollObligations(farmId, horizon)
    if self.workerSystem and self.workerSystem.getPayrollObligations then
        return self.workerSystem:getPayrollObligations(farmId, horizon)
    end
    return {
        version         = (WorkerSystem and WorkerSystem.PAYROLL_CONTRACT_VERSION) or 1,
        status          = "UNAVAILABLE",
        farmId          = farmId,
        enabled         = false,
        settlementMode  = "IMMEDIATE",
        coverageReasons = { "NO_WORKER_SYSTEM" },
        events          = {},
    }
end

-- =========================================================
-- Pro-Staff Phase 5: worker management command API
-- =========================================================
-- Public methods every UI calls. They route through WCNetwork_SendCommand so the
-- SP path (apply now) and MP path (ask the host) share one code path. farmId
-- defaults to the caller's own farm so the right account is charged in MP.

local function localFarmId()
    return (g_currentMission and g_currentMission:getFarmId()) or 0
end

function WorkerManager:hireWorker(slot, farmId)
    WCNetwork_SendCommand(WCCommand.HIRE, 0, slot or 1, "", farmId or localFarmId())
end

function WorkerManager:fireWorker(uuid, farmId)
    WCNetwork_SendCommand(WCCommand.FIRE, uuid or 0, 0, "", farmId or localFarmId())
end

-- The farm's hire right (Farm.PERMISSION.HIRE_ASSISTANT). The engine gates its own helper hiring
-- on it (the AI job classes, PlaceableHusbandryAnimalWorker.lua:218). FSBaseMission:getHasPlayerPermission
-- (FSBaseMission.lua:2072) answers TRUE at once for a nil connection (the host's own call), a local
-- connection and a master user, so the server side never hands it nil: a remote sender always has
-- a connection, and one that does not resolve is refused.
local function hirePermission()
    return (Farm ~= nil and Farm.PERMISSION ~= nil and Farm.PERMISSION.HIRE_ASSISTANT) or "hireAssistant"
end

--- SERVER. May the sender behind this connection hire and fire for farm `farmId`? Fails closed: no
--- connection, no engine call, a failing call or any answer other than true is a no.
---@param connection table|nil the sender's connection
---@param farmId number the sender's own farm, already resolved from the connection or the user
---@return boolean
function WorkerManager.senderMayHire(connection, farmId)
    if connection == nil then return false end
    local m = g_currentMission
    if m == nil or type(m.getHasPlayerPermission) ~= "function" then return false end
    local ok, allowed = pcall(m.getHasPlayerPermission, m, hirePermission(), connection, farmId)
    return ok and allowed == true
end

--- SERVER, NetworkSync route: the connection of the user NetworkSync resolved, or nil when the user
--- or its connection does not resolve.
---@param userId number|nil
---@return table|nil
function WorkerManager.connectionOfUser(userId)
    local m = g_currentMission
    local um = m ~= nil and m.userManager or nil
    if userId == nil or um == nil or type(um.getUserByUserId) ~= "function" then return nil end
    local ok, user = pcall(um.getUserByUserId, um, userId)
    if not ok or user == nil or type(user.getConnection) ~= "function" then return nil end
    local ok2, connection = pcall(user.getConnection, user)
    if not ok2 then return nil end
    return connection
end

--- SERVER. Does this roster command need the sender's farm hire right? Hire and fire spend the farm's money;
--- assign, unassign, Trusted and the pool refresh change the one roster every farm draws from, so a member the
--- farm manager has not given the right is refused all six. An unknown action is not asked about: it applies
--- nothing.
---@param action number a WCCommand
---@return boolean
function WorkerManager.commandNeedsHireRight(action)
    return action == WCCommand.HIRE or action == WCCommand.FIRE or action == WCCommand.ASSIGN
        or action == WCCommand.UNASSIGN or action == WCCommand.SET_TRUSTED or action == WCCommand.REFRESH_POOL
end

--- The words a refusal line uses for a command: hire and fire name the money, the others name the roster.
---@param action number a WCCommand
---@return string
function WorkerManager.commandRefusalLabel(action)
    if action == WCCommand.HIRE or action == WCCommand.FIRE then return "hire or fire" end
    return "manage workers"
end

--- CLIENT UI. Does the local player hold the hire right? A player without it sees no Hire or Fire
--- button; the server refuses their requests either way. True when the engine call is not there or
--- fails (the server decides). Also callable on a manager (mgr:localPlayerMayHire()) by another mod.
---@return boolean
function WorkerManager.localPlayerMayHire()
    local m = g_currentMission
    if m == nil or type(m.getHasPlayerPermission) ~= "function" then return true end
    local ok, allowed = pcall(m.getHasPlayerPermission, m, hirePermission())
    if not ok then return true end
    return allowed ~= false
end

function WorkerManager:assignWorker(uuid, vehicleUniqueId)
    WCNetwork_SendCommand(WCCommand.ASSIGN, uuid or 0, 0, vehicleUniqueId or "", 0)
end

function WorkerManager:unassignWorker(uuid)
    WCNetwork_SendCommand(WCCommand.UNASSIGN, uuid or 0, 0, "", 0)
end

-- #67 Mark/unmark a worker as a Trusted ("favorite") employee. The desired state
-- rides in the slot field (1 = trusted, 0 = not) — no new wire field needed.
function WorkerManager:setTrusted(uuid, trusted)
    WCNetwork_SendCommand(WCCommand.SET_TRUSTED, uuid or 0, trusted and 1 or 0, "", 0)
end

function WorkerManager:refreshRecruits()
    WCNetwork_SendCommand(WCCommand.REFRESH_POOL, 0, 0, "", 0)
end

-- Server-side executor. Invoked directly in SP, or from WCWorkerCommandEvent on the
-- host. Applies one mutation, persists, then broadcasts the new snapshot to clients.
function WorkerManager:_applyCommandFromNetwork(action, uuid, slot, vehicleUniqueId, farmId)
    if not self.workerRoster then return end

    -- Each _doX returns false when nothing actually changed (e.g. a hire blocked by
    -- the daily cap, or a missing worker), so we skip the save + client broadcast for
    -- a no-op. nil/true both count as "changed" to keep the existing actions simple.
    local changed
    if action == WCCommand.HIRE then
        changed = self:_doHire(slot, farmId)
    elseif action == WCCommand.FIRE then
        changed = self:_doFire(uuid, farmId)
    elseif action == WCCommand.ASSIGN then
        changed = self:_doAssign(uuid, vehicleUniqueId)
    elseif action == WCCommand.UNASSIGN then
        changed = self:_doUnassign(uuid)
    elseif action == WCCommand.SET_TRUSTED then
        changed = self:_doSetTrusted(uuid, slot)
    elseif action == WCCommand.REFRESH_POOL then
        -- #72 The hall no longer force-rerolls on demand. This now only applies a
        -- pending daily rotation if a new game-day has begun (no-op otherwise).
        self:_rolloverRecruitPool()
    else
        return
    end

    if changed == false then
        return
    end

    self:saveWorkerData()
    self:_broadcastRosterSync()
end

-- Current in-game day (FS25 sandbox: no os.time). -1 default forces a rollover.
function WorkerManager:_currentDay()
    return (g_currentMission and g_currentMission.environment
        and g_currentMission.environment.currentDay) or 0
end

-- #69 Roll the daily-hire counter over to today if a new in-game day has started.
function WorkerManager:_rolloverHireDay()
    local roster = self.workerRoster
    local today = self:_currentDay()
    if roster.lastHireDay ~= today then
        roster.hiredToday  = 0
        roster.lastHireDay = today
    end
end

-- #69 Hires already used today (0 if the stored day is stale / a new day began).
function WorkerManager:getHiresUsedToday()
    local roster = self.workerRoster
    if not roster then return 0 end
    if roster.lastHireDay ~= self:_currentDay() then
        return 0
    end
    return roster.hiredToday or 0
end

function WorkerManager:_doHire(slot, farmId)
    -- WC-166: nobody is hired while the farm's unpaid wages block new helpers.
    local ws = self.workerSystem
    if ws ~= nil then
        local hireFarm = ws:_resolveBillingFarmId(farmId)
        if hireFarm ~= nil and ws:isWageBlocked(hireFarm) then
            ws:noticeWageBlock(hireFarm)
            return false
        end
    end
    local pool = self:getRecruitPool()
    slot = slot or 1
    local cand = pool[slot]
    if not cand then
        return false
    end

    -- #69 Daily hiring cap (server-authoritative). Reset on the day rollover, then
    -- reject once the limit is reached so the save can't be bypassed by reloading.
    self:_rolloverHireDay()
    if (self.workerRoster.hiredToday or 0) >= WorkerManager.DAILY_HIRE_LIMIT then
        self:_notifyHireLimit()
        Logging.info("[Worker Costs] Hire blocked — daily limit (%d) reached",
            WorkerManager.DAILY_HIRE_LIMIT)
        return false
    end

    if self.workerSystem then
        self.workerSystem:chargeHireCost(cand.name, cand.level, farmId)
    end

    local w = self.workerRoster:createWorker(cand.name)
    -- Seed XP so the recruit's advertised level holds after recomputeLevel().
    -- (Master is never offered by the roller — #68 — so that branch is defensive.)
    if cand.level == WorkerRoster.LEVEL_EXPERIENCED then
        w.totalXP = WorkerRoster.XP_EXPERIENCED
    elseif cand.level == WorkerRoster.LEVEL_MASTER then
        w.totalXP = WorkerRoster.XP_MASTER
    end
    self.workerRoster:recomputeLevel(w)

    -- Count this hire against today's quota (#69).
    self.workerRoster.hiredToday = (self.workerRoster.hiredToday or 0) + 1

    -- Consume the slot and refill so the pool always offers a full set.
    table.remove(pool, slot)
    table.insert(pool, self:_generateRecruit())

    Logging.info("[Worker Costs] Hired %s (level %d, id=%d) — %d/%d today",
        cand.name, cand.level, w.uuid, self.workerRoster.hiredToday, WorkerManager.DAILY_HIRE_LIMIT)
    return true
end

-- #69 Player feedback when the daily hire limit is hit (host/SP HUD toast; MP
-- clients see the remaining count in the synced snapshot).
function WorkerManager:_notifyHireLimit()
    if g_currentMission and g_currentMission.hud and g_currentMission.hud.showBlinkingWarning then
        g_currentMission.hud:showBlinkingWarning(
            "Daily hiring limit reached. Please wait for the next day.", 4000)
    end
end

function WorkerManager:_doFire(uuid, farmId)
    local w = self.workerRoster:getWorker(uuid)
    if not w then
        return false
    end
    if self.workerSystem then
        self.workerSystem:chargeSeverance(w.name or "Worker", w.level, farmId)
    end
    self.workerRoster:removeWorker(uuid)
    Logging.info("[Worker Costs] Fired worker id=%d", uuid)
    return true
end

function WorkerManager:_doAssign(uuid, vehicleUniqueId)
    if not vehicleUniqueId or vehicleUniqueId == "" then
        return false
    end
    return self.workerRoster:assignVehiclePersistent(uuid, vehicleUniqueId)
end

function WorkerManager:_doUnassign(uuid)
    return self.workerRoster:unassignPersistent(uuid)
end

-- #67 Toggle a worker's Trusted/favorite flag. slot carries the desired state (1/0)
-- so the existing command channel needs no new wire field.
function WorkerManager:_doSetTrusted(uuid, slot)
    local w = self.workerRoster:getWorker(uuid)
    if not w then
        return false
    end
    local wantTrusted = (slot == 1)
    if w.trusted == wantTrusted then
        return false   -- no change, no broadcast
    end
    w.trusted = wantTrusted
    Logging.info("[Worker Costs] Worker id=%d trusted=%s", uuid, tostring(wantTrusted))
    return true
end

-- Push the fresh snapshot to all clients after a mutation (no-op in SP).
function WorkerManager:_broadcastRosterSync()
    -- NetworkSync delegate-when-present: flag the roster module dirty so NS carries
    -- the change on its next 1Hz (delta) batch, and stand our own broadcast down.
    if WorkerNetworkSyncBridge and WorkerNetworkSyncBridge.markRosterDirty() then
        return
    end
    if g_server ~= nil then
        g_server:broadcastEvent(WCRosterSyncEvent.new(self:getServerSnapshot()))
    end
end

-- Phase 5: register the rebindable WC_OPEN_ROSTER action (default ALT+H, shown in
-- the Controls menu) in BOTH the on-foot (PLAYER) and in-vehicle (VEHICLE) input
-- contexts, so the hotkey works whether the player is walking or driving. The
-- console command is the fallback.
--
-- RSF-F201: each context registers through its own private forwarding target,
-- so the two registrations never share an engine identifier (the old shared
-- `mgr` target made them one global slot, which is why the vehicle hook used
-- to clear both ids on every seat change and never restored PLAYER). Membership
-- is asked of the wrap's own context; a complete set costs no transaction. The
-- wrappers install once per loaded script environment and the record lives on
-- the WorkerManager class table; each mission only binds a new owner.
function WorkerManager:installRosterInput(mission)
    if not (InputAction and InputAction.WC_OPEN_ROSTER and g_inputBinding) then
        Logging.warning("[Worker Costs] WC_OPEN_ROSTER action unavailable - roster hotkey not bound")
        return
    end
    -- Install once per loaded script environment; the helper latches on its
    -- captured predecessors, so a second call is a no-op.
    local record = wcInputRecord()
    WorkerContextInput.installPlayerWrapper(record, WC_PLAYER_SPECS)
    if Vehicle then
        WorkerContextInput.installVehicleWrapper(record, WC_VEHICLE_SPECS)
    end
    if PlayerInputComponent == nil or Vehicle == nil then return end
    WorkerContextInput.activate(record, self, mission or self.mission or g_currentMission, {
        [PlayerInputComponent.INPUT_CONTEXT_NAME] = WC_PLAYER_SPECS,
        [Vehicle.INPUT_CONTEXT_NAME]              = WC_VEHICLE_SPECS,
    })
end

--- RSF-F201 deterministic post-load recovery: one complete PLAYER reconciliation
--- from main.lua's loadedMission door, if the local owning player and the native
--- PLAYER context already exist. Creates no context and no timer; when the
--- context is not there yet the installed PLAYER wrapper is the later door.
function WorkerManager:catchUpRosterInput()
    WorkerContextInput.catchUpPlayer(wcInputRecord(), WC_PLAYER_SPECS)
end

-- Input callback for the WC_OPEN_ROSTER action.
function WorkerManager:onOpenRosterInput()
    if self.rosterPanel then
        self.rosterPanel:toggle()
    end
end

function WorkerManager:delete()
    -- RSF-F201: retire this owner's registration activity. Old forwarding
    -- targets go inert and the owner reference is released. The captured
    -- input predecessors are NOT restored: restoring per mission can remove a
    -- later mod's wrapper. They stay installed for the whole session.
    WorkerContextInput.retire(wcInputRecord())

    -- Restore the original mission.addMoney before the mission object is torn down
    if self.workerSystem then
        self.workerSystem:delete()
    end

    -- Pro-Staff Phase 1: drop g_messageCenter subscriptions so hooks don't
    -- accumulate across mission reloads.
    if self.jobTracker then
        self.jobTracker:delete()
    end

    -- HireHallCore is a sourced-once global singleton: reset its per-mission state
    -- (corruption flag, event listeners, evolution cursor) so the next career
    -- starts clean.
    if self.hireHall and self.hireHall.shutdown then
        self.hireHall:shutdown()
    end

    if self.rosterPanel then
        self.rosterPanel:delete()
    end

    if self.settings then
        self._shuttingDown = true   -- [MAINTENANCE row 271] the shutdown save sends nothing
        self.settings:save()
    end

    Logging.info("Worker Costs Mod: Shut down")
end