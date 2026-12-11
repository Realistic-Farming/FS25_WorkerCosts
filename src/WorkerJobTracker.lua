-- =========================================================
-- FS25 Realistic Worker Costs Mod
-- =========================================================
-- WorkerJobTracker — event-driven AI job lifecycle (Pro-Staff Phase 1)
-- =========================================================
-- Author: TisonK
-- =========================================================
-- COPYRIGHT NOTICE:
-- All rights reserved. Unauthorized redistribution, copying,
-- or claiming this code as your own is strictly prohibited.
-- Original author: TisonK
-- =========================================================
--
-- WHAT THIS IS
--   The identity/lifecycle half of the worker system. It subscribes to the
--   engine's AI job messages and attributes each job to a persistent roster
--   worker, finalizing that worker's hours / jobs / XP when the job ends.
--   Billing stays in WorkerSystem's per-frame tick — this is the documented
--   "hybrid, not a rewrite" from docs/PRO_STAFF_PLAN.md §Phase 1.
--
-- VERIFIED ENGINE FACTS (game source: ai/AISystem.lua)
--   * MessageType.AI_JOB_STARTED is published as (job, startFarmId)
--   * MessageType.AI_JOB_STOPPED is published as (job, aiMessage)
--     (the proposal's "AI_JOB_FINISHED" does not exist — plan §2.1)
--   * g_messageCenter prepends the subscribe() target as the FIRST callback arg
--     (the receiver), THEN the published args. So a method reference is the
--     correct shape: subscribe(MessageType.X, self.handler, self) invokes
--     self:handler(publishedArgs...). Verified in game source — Dog,
--     FarmlandManager, FieldManager, etc. all use the `self.handler, self` form.
--     (A plain closure would receive the target as its first param — the arg
--      shift that left the roster empty in the first 2.0.0 test build.)
--   * Both publish inside *Internal() on the server, so handling is server-only.
--
-- PRO-STAFF BUILD CHECKLIST — work in THIS file, ticked per phase
-- (full plan: docs/PRO_STAFF_PLAN.md):
--   [x] Phase 1 — AI_JOB_STARTED/STOPPED subscription; attribute jobs to roster
--                 workers (auto-hire bridge); finalize hours/jobs/XP on stop;
--                 flushActiveJobs() credits in-progress time on save
--   [x] Phase 2 — recompute tier from totalXP on stop/flush; promotion notice
--   [x] Phase 3 — accrue fatigue per hour worked (recovery lives in WorkerSystem)
--   [ ] Phase 4 — surface the job-complete summary in the UI (currently log-only)
--   [~] Phase 5 — re-bind to a pinned vehicle by uniqueId DONE; still to do:
--                 broadcast roster mutations (hire/fire/assign/level) to MP clients
-- =========================================================

---@class WorkerJobTracker
WorkerJobTracker = WorkerJobTracker or {}
local WorkerJobTracker_mt = Class(WorkerJobTracker)

local MS_PER_HOUR = 3600000  -- real milliseconds in one hour (g_currentMission.time basis)

---@param roster WorkerRoster
---@param settings Settings
---@return WorkerJobTracker
function WorkerJobTracker.new(roster, settings)
    local self = setmetatable({}, WorkerJobTracker_mt)
    self.roster   = roster
    self.settings = settings
    -- [job] -> { workerUuid, vehicleId, startTime, name }
    -- Keyed by the job table reference: the same instance is passed to both the
    -- START and STOP handlers on the server, so this needs no job id lookup.
    self.activeJobs  = {}
    self.subscribed  = false
    -- Monotonic per-session job sequence ("Task ID" for the FR5 history resume).
    self.jobSeq      = 0
    return self
end

--- Subscribe to the AI job lifecycle. Server/SP only — the caller guards.
function WorkerJobTracker:initialize()
    if self.subscribed then
        return
    end
    if not g_messageCenter or not MessageType then
        Logging.warning("[Worker Costs] g_messageCenter/MessageType unavailable — job lifecycle not tracked")
        return
    end
    if MessageType.AI_JOB_STARTED == nil or MessageType.AI_JOB_STOPPED == nil then
        Logging.warning("[Worker Costs] MessageType.AI_JOB_STARTED/STOPPED not found — job lifecycle not tracked")
        return
    end

    -- g_messageCenter prepends the target as the callback receiver (see header),
    -- so the methods are passed directly: this calls self:_onJobStarted(job,
    -- startFarmId) and self:_onJobStopped(job, aiMessage). target=self also lets
    -- unsubscribeAll(self) drop both on unload.
    g_messageCenter:subscribe(MessageType.AI_JOB_STARTED, self._onJobStarted, self)
    g_messageCenter:subscribe(MessageType.AI_JOB_STOPPED, self._onJobStopped, self)

    self.subscribed = true
    Logging.info("[Worker Costs] Job lifecycle hooks installed (AI_JOB_STARTED / AI_JOB_STOPPED)")
end

--- Unsubscribe and drop any in-flight job records. Called on mission unload.
function WorkerJobTracker:delete()
    if g_messageCenter then
        g_messageCenter:unsubscribeAll(self)
    end
    self.activeJobs = {}
    self.subscribed = false
end

function WorkerJobTracker:log(msg, ...)
    if self.settings and self.settings.debugMode then
        print(string.format("[Worker Costs] " .. msg, ...))
    end
end

-- ---------------------------------------------------------------------------
-- Lifecycle handlers (server-authoritative)
-- ---------------------------------------------------------------------------

function WorkerJobTracker:_onJobStarted(job, startFarmId)
    if not self:_isActive() then
        return
    end
    if job == nil then
        return
    end

    -- Owning farm comes straight from the payload (plan §Phase 1: this replaces
    -- re-deriving the farm via the manual filter in getActiveWorkers).
    -- Only the local player's own jobs are tracked when this machine has a farm. Billing
    -- on a listen host covers every farm (WC-T1), so another farm's helper there bills
    -- with no roster level or fatigue (TODO.md, 2026-12-06).
    local playerFarmId = g_currentMission.getFarmId and g_currentMission:getFarmId()
    if playerFarmId and playerFarmId ~= 0 and startFarmId and startFarmId ~= playerFarmId then
        return
    end

    local vehicle = self:_resolveVehicle(job)
    if vehicle == nil then
        return
    end

    local helperName = self:_resolveHelperName(job, vehicle)
    local worker = self:_resolveWorker(vehicle, helperName)
    if worker == nil then
        return
    end

    local now = (g_currentMission and g_currentMission.time) or 0
    self.jobSeq = self.jobSeq + 1
    self.activeJobs[job] = {
        workerUuid = worker.uuid,
        vehicleId  = tostring(vehicle),
        -- #79 Stable vehicle id captured at start, so a save mid-job can record a
        -- resume marker that survives the reload (tostring(vehicle) cannot).
        vehicleUniqueId = self:_vehicleUniqueId(vehicle),
        startTime  = now,
        name       = worker.name,
        -- FR5 history: capture the rank at start so a mid-job promotion is visible
        -- (StartRank vs EndRank), plus a stable per-session task id.
        startLevel = worker.level or WorkerRoster.LEVEL_NOVICE,
        seq        = self.jobSeq,
    }
    self:log("Job started: '%s' (uuid=%d) on %s", worker.name, worker.uuid, tostring(vehicle))
end

function WorkerJobTracker:_onJobStopped(job, aiMessage)
    if job == nil then
        return
    end

    local rec = self.activeJobs[job]
    if rec == nil then
        return
    end
    self.activeJobs[job] = nil

    local worker = self.roster and self.roster:getWorker(rec.workerUuid)
    if worker == nil then
        -- Worker was fired mid-job: just release the binding and move on.
        if self.roster then
            self.roster:unassignVehicle(rec.vehicleId)
        end
        return
    end

    local now       = (g_currentMission and g_currentMission.time) or rec.startTime
    local elapsedMs = math.max(0, now - (rec.startTime or now))
    local hours     = elapsedMs / MS_PER_HOUR

    local newLevel = self:_creditWork(worker, hours)
    worker.totalJobs = (worker.totalJobs or 0) + 1

    -- Free the worker so it can take the next job (and be reused by the bridge).
    self.roster:unassignVehicle(rec.vehicleId)
    -- #79 Job ended normally: drop any stale resume marker so a later job on the same
    -- vehicle does not silently re-claim this worker.
    worker.resumeVehicleUniqueId = nil

    self:log("Job done: '%s' +%.2fh (totalHours=%.2f, jobs=%d, XP=%.1f, lvl=%s, fatigue=%.2f)",
        worker.name, hours, worker.totalHours, worker.totalJobs, worker.totalXP,
        WorkerRoster.levelName(worker.level), worker.fatigue or 0)

    if newLevel then
        self:_notifyLevelUp(worker, newLevel)
    end

    -- FR5 (#66): hand the resolved job-end facts to the Internal Job Termination
    -- Monitor via the core event bus. We do the resolving (worker, hours, ranks);
    -- the monitor classifies the outcome and writes the history buffer. Emitting
    -- here (the AI_JOB_STOPPED handler) keeps the monitor purely event-driven.
    if HireHallCore ~= nil and HireHallCore.Events ~= nil then
        HireHallCore.Events:onWorkerJobEnded({
            workerUuid = worker.uuid,
            seq        = rec.seq,
            hours      = hours,
            startLevel = rec.startLevel or worker.level,
            endLevel   = worker.level,
            fatigue    = worker.fatigue or 0,
            aiMessage  = aiMessage,   -- transient; the monitor stores only a token
        })
    end
end

-- Credit worked time to a roster worker: hours, XP, fatigue, and a level
-- recompute. Returns the new level if the worker leveled up, else nil.
-- Shared by job completion and the save-time flush so the math lives in one place.
function WorkerJobTracker:_creditWork(worker, hours)
    if not worker or hours <= 0 then
        return nil
    end
    worker.totalHours = (worker.totalHours or 0) + hours
    -- XP accrues at 1 per real hour worked; Phase 2 maps totalXP -> level tier.
    worker.totalXP = (worker.totalXP or 0) + hours
    WorkerRoster.addFatigue(worker, hours)
    return self.roster and self.roster:recomputeLevel(worker) or nil
end

-- Phase 1 refinement: credit every in-flight job's elapsed time WITHOUT ending
-- it, then advance each start time so the eventual stop only counts the
-- remainder. Called before a roster save so saving mid-job persists accrued time.
function WorkerJobTracker:flushActiveJobs()
    local now = (g_currentMission and g_currentMission.time) or 0
    for _, rec in pairs(self.activeJobs) do
        local worker = self.roster and self.roster:getWorker(rec.workerUuid)
        if worker then
            local hours = math.max(0, now - (rec.startTime or now)) / MS_PER_HOUR
            local newLevel = self:_creditWork(worker, hours)
            if newLevel then
                self:_notifyLevelUp(worker, newLevel)
            end
        end
        rec.startTime = now  -- avoid double-counting when the job later stops
    end
end

-- #79 Stamp every worker currently on an active job with their vehicle's stable
-- uniqueId, so the SAME worker re-binds when the job resumes after a reload (AI jobs
-- persist on the vehicle via AIJobVehicle.lastJob). Cleared-then-restamped on every
-- save, so the marker always means "active at the last save". Called from
-- WorkerManager:saveWorkerData (server/SP); the roster persists the field.
function WorkerJobTracker:persistResumeBindings()
    if self.roster == nil then
        return
    end
    -- Clear first: only jobs active at THIS save should carry a marker into the file.
    for _, w in ipairs(self.roster:getAll()) do
        w.resumeVehicleUniqueId = nil
    end
    for _, rec in pairs(self.activeJobs) do
        if rec.vehicleUniqueId then
            local worker = self.roster:getWorker(rec.workerUuid)
            if worker then
                worker.resumeVehicleUniqueId = rec.vehicleUniqueId
            end
        end
    end
end

-- Phase 2: player-facing promotion notice (milestone 2.1.0 is no longer invisible).
function WorkerJobTracker:_notifyLevelUp(worker, newLevel)
    self:log("Level up: '%s' -> %s", worker.name, WorkerRoster.levelName(newLevel))
    if not (self.settings and self.settings.showNotifications) then
        return
    end
    if g_currentMission and g_currentMission.hud and g_currentMission.hud.showBlinkingWarning then
        g_currentMission.hud:showBlinkingWarning(
            string.format("%s promoted to %s", worker.name, WorkerRoster.levelName(newLevel)), 4000)
    end
end

-- True when no live AI job is currently attributed to this worker. Authoritative
-- task-occupancy check consumed by HireHallCore's availability broker (FR3 cond.3).
-- O(active jobs) — the active set is tiny (one entry per in-flight helper).
function WorkerJobTracker:isWorkerIdle(workerId)
    for _, rec in pairs(self.activeJobs) do
        if rec.workerUuid == workerId then
            return false
        end
    end
    return true
end

-- ---------------------------------------------------------------------------
-- Resolution helpers
-- ---------------------------------------------------------------------------

function WorkerJobTracker:_isActive()
    if self.settings and self.settings.enabled == false then
        return false
    end
    -- Server-authoritative: the roster lives on the host. MP clients receive it
    -- via sync (Phase 5), so they must not mutate a local copy here.
    return g_currentMission ~= nil and g_currentMission.getIsServer ~= nil and g_currentMission:getIsServer()
end

-- Mirrors WorkerSystem:getActiveWorkers() resolution: prefer the official
-- vehicleParameter API, fall back to a directly-set job.vehicle.
function WorkerJobTracker:_resolveVehicle(job)
    local vehicle = nil
    if job.vehicleParameter and job.vehicleParameter.getVehicle then
        local ok, v = pcall(function() return job.vehicleParameter:getVehicle() end)
        if ok then
            vehicle = v
        end
    end
    if vehicle == nil and job.vehicle then
        vehicle = job.vehicle
    end
    return vehicle
end

function WorkerJobTracker:_resolveHelperName(job, vehicle)
    local name = nil
    if job.getHelperName then
        local ok, helperName = pcall(function() return job:getHelperName() end)
        if ok and helperName and helperName ~= "" then
            name = helperName
        end
    end
    if name == nil and vehicle then
        name = (vehicle.getFullName and vehicle:getFullName())
            or (vehicle.getName and vehicle:getName())
    end
    return name or "Worker"
end

-- Phase 1 AUTO-HIRE BRIDGE (scaffolding — removed/made opt-in once the Phase 5
-- hire UI exists). Identity always lives in the persistent uuid; the helper name
-- is only a display seed. Resolution order:
--   1. a worker already bound to this vehicle,
--   2. an idle worker with the same name (a returning named helper),
--   3. a freshly auto-hired worker seeded with the helper name.
function WorkerJobTracker:_resolveWorker(vehicle, helperName)
    if self.roster == nil then
        return nil
    end
    local vehicleId = tostring(vehicle)

    -- 1. Already driving this vehicle this session.
    local worker = self.roster:getWorkerByVehicle(vehicleId)
    if worker then
        return worker
    end

    -- 2. Phase 5: pinned to this vehicle by the player. Match the stable uniqueId
    -- (survives save/reload), then take the transient binding for the job.
    local uniqueId = self:_vehicleUniqueId(vehicle)
    if uniqueId then
        worker = self.roster:getByAssignedUniqueId(uniqueId)
        if worker then
            self.roster:assignVehicle(worker.uuid, vehicleId)
            return worker
        end
    end

    -- 2b. #79 Resume binding: this worker was on an active job for this exact vehicle
    -- (by uniqueId) when the game was saved. Re-claim them so identity survives the
    -- save/reload instead of auto-hiring a duplicate. One-shot — clear on claim.
    if uniqueId then
        worker = self.roster:getByResumeUniqueId(uniqueId)
        if worker then
            worker.resumeVehicleUniqueId = nil
            self.roster:assignVehicle(worker.uuid, vehicleId)
            self:log("Resumed '%s' (uuid=%d) on %s after reload [#79]",
                worker.name, worker.uuid, tostring(vehicle))
            return worker
        end
    end

    -- 3. A free worker of the same name (auto-hire bridge).
    worker = self.roster:findIdleByName(helperName)
    if worker then
        self.roster:assignVehicle(worker.uuid, vehicleId)
        return worker
    end

    -- 4. Auto-hire a new worker seeded with the helper's name.
    worker = self.roster:createWorker(helperName)
    self.roster:assignVehicle(worker.uuid, vehicleId)
    self:log("Auto-hired '%s' (uuid=%d) [Phase 1 bridge]", worker.name, worker.uuid)
    return worker
end

-- Stable, save-persistent vehicle id (Vehicle:getUniqueId, verified in source).
function WorkerJobTracker:_vehicleUniqueId(vehicle)
    if vehicle == nil or vehicle.getUniqueId == nil then
        return nil
    end
    local ok, id = pcall(function() return vehicle:getUniqueId() end)
    if ok and id ~= nil and id ~= "" then
        return id
    end
    return nil
end
