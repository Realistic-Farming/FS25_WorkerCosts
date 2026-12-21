-- =========================================================
-- FS25 Realistic Worker Costs Mod — Network Events
-- =========================================================
-- Pro-Staff Phase 5 multiplayer layer. The roster is server-authoritative; the
-- host owns it, persists it, and is the only peer that mutates it. Clients see a
-- mirror via WCRosterSyncEvent and request management actions via
-- WCWorkerCommandEvent. Flow mirrors SoilFertilizer's proven event design:
--   client requests/commands -> server validates & applies -> server broadcasts.
-- =========================================================
-- Author: TisonK
-- =========================================================
-- COPYRIGHT NOTICE:
-- All rights reserved. Unauthorized redistribution, copying,
-- or claiming this code as your own is strictly prohibited.
-- Original author: TisonK
-- =========================================================

-- Command action codes (kept tiny — sent as a UInt8 on the wire).
WCCommand = {
    HIRE         = 1,
    FIRE         = 2,
    ASSIGN       = 3,
    UNASSIGN     = 4,
    REFRESH_POOL = 5,
    SET_TRUSTED  = 6,   -- #67: toggle a worker's Trusted/favorite flag
}

-- ---------------------------------------------------------------------------
-- Shared snapshot serialization. The roster snapshot (built server-side by
-- WorkerManager:getServerSnapshot) IS the wire format: the server computes every
-- derived/financial value once and clients render exactly what they receive.
-- [MAINTENANCE row 271] The admin settings ride it too, field for field with the NetworkSync bridge's
-- aggregate, and a client applies them (WorkerManager:applyClientSnapshot).
-- ---------------------------------------------------------------------------
local function writeSnapshot(streamId, snap)
    snap = snap or {}
    local levels   = snap.levels   or { novice = 0, experienced = 0, master = 0, legendary = 0 }
    local finance  = snap.finance  or {}
    local workers  = snap.workers  or {}
    local recruits = snap.recruits or {}

    streamWriteInt32(streamId, snap.count   or 0)
    streamWriteInt32(streamId, snap.working or 0)
    streamWriteInt32(streamId, snap.pinned  or 0)
    streamWriteInt32(streamId, levels.novice or 0)
    streamWriteInt32(streamId, levels.experienced or 0)
    streamWriteInt32(streamId, levels.master or 0)
    streamWriteInt32(streamId, levels.legendary or 0)

    -- Finance block
    streamWriteFloat32(streamId, finance.baseRate or 0)
    streamWriteBool(streamId,    finance.isHourly == true)
    streamWriteString(streamId,  finance.costModeName or "")
    streamWriteString(streamId,  finance.wageLevelName or "")
    streamWriteInt32(streamId,   finance.monthAccrued or 0)
    streamWriteInt32(streamId,   finance.estIntervalCost or 0)
    streamWriteFloat32(streamId, finance.proStaffDelta or 0)

    -- Hiring quota block (#69)
    local hiring = snap.hiring or {}
    streamWriteInt32(streamId, hiring.limit or 0)
    streamWriteInt32(streamId, hiring.usedToday or 0)
    streamWriteInt32(streamId, hiring.remaining or 0)

    -- [MAINTENANCE row 271] Admin settings block
    local settings = snap.settings or {}
    streamWriteBool(streamId,    settings.enabled ~= false)
    streamWriteUInt8(streamId,   settings.costMode or 1)
    streamWriteUInt8(streamId,   settings.wageLevel or 2)
    streamWriteFloat32(streamId, settings.customRate or 0)
    streamWriteBool(streamId,    settings.monthlySalaryEnabled ~= false)

    -- Workers
    streamWriteInt32(streamId, #workers)
    for _, w in ipairs(workers) do
        streamWriteInt32(streamId,   w.uuid or 0)
        streamWriteString(streamId,  w.name or "Worker")
        streamWriteUInt8(streamId,   w.level or 1)
        streamWriteFloat32(streamId, w.totalHours or 0)
        streamWriteInt32(streamId,   w.totalJobs or 0)
        streamWriteFloat32(streamId, w.fatigue or 0)
        streamWriteBool(streamId,    w.working == true)
        streamWriteBool(streamId,    w.pinned == true)
        streamWriteBool(streamId,    w.trusted == true)   -- #67
        streamWriteFloat32(streamId, w.baseRate or 0)
        streamWriteFloat32(streamId, w.effRate or 0)
        streamWriteInt32(streamId,   w.severance or 0)
        -- #78 HireHallCore meta: lifecycle state + job-history resume.
        streamWriteString(streamId,  w.lifecycleState or "available")
        streamWriteInt32(streamId,   w.histJobs or 0)
        streamWriteInt32(streamId,   w.histDone or 0)
        streamWriteInt32(streamId,   w.histFailed or 0)
    end

    -- Recruit pool
    streamWriteInt32(streamId, #recruits)
    for _, r in ipairs(recruits) do
        streamWriteUInt8(streamId,  r.slot or 1)
        streamWriteString(streamId, r.name or "Recruit")
        streamWriteUInt8(streamId,  r.level or 1)
        streamWriteInt32(streamId,  r.hireCost or 0)
    end
end

local function readSnapshot(streamId)
    local snap = {
        authoritative = true,   -- a received snapshot is, by definition, server truth
        levels  = {},
        finance = {},
        workers = {},
        recruits = {},
    }

    snap.count   = streamReadInt32(streamId)
    snap.working = streamReadInt32(streamId)
    snap.pinned  = streamReadInt32(streamId)
    snap.levels.novice      = streamReadInt32(streamId)
    snap.levels.experienced = streamReadInt32(streamId)
    snap.levels.master      = streamReadInt32(streamId)
    snap.levels.legendary   = streamReadInt32(streamId)

    snap.finance.baseRate        = streamReadFloat32(streamId)
    snap.finance.isHourly        = streamReadBool(streamId)
    snap.finance.costModeName    = streamReadString(streamId)
    snap.finance.wageLevelName   = streamReadString(streamId)
    snap.finance.monthAccrued    = streamReadInt32(streamId)
    snap.finance.estIntervalCost = streamReadInt32(streamId)
    snap.finance.proStaffDelta   = streamReadFloat32(streamId)

    -- Hiring quota block (#69)
    snap.hiring = {
        limit     = streamReadInt32(streamId),
        usedToday = streamReadInt32(streamId),
        remaining = streamReadInt32(streamId),
    }

    -- [MAINTENANCE row 271] Admin settings block
    snap.settings = {
        enabled              = streamReadBool(streamId),
        costMode             = streamReadUInt8(streamId),
        wageLevel            = streamReadUInt8(streamId),
        customRate           = streamReadFloat32(streamId),
        monthlySalaryEnabled = streamReadBool(streamId),
    }

    local workerCount = streamReadInt32(streamId)
    for _ = 1, workerCount do
        local w = {}
        w.uuid       = streamReadInt32(streamId)
        w.name       = streamReadString(streamId)
        w.level      = streamReadUInt8(streamId)
        w.totalHours = streamReadFloat32(streamId)
        w.totalJobs  = streamReadInt32(streamId)
        w.fatigue    = streamReadFloat32(streamId)
        w.working    = streamReadBool(streamId)
        w.pinned     = streamReadBool(streamId)
        w.trusted    = streamReadBool(streamId)   -- #67
        w.baseRate   = streamReadFloat32(streamId)
        w.effRate    = streamReadFloat32(streamId)
        w.severance  = streamReadInt32(streamId)
        -- #78 HireHallCore meta: lifecycle state + job-history resume.
        w.lifecycleState = streamReadString(streamId)
        w.histJobs   = streamReadInt32(streamId)
        w.histDone   = streamReadInt32(streamId)
        w.histFailed = streamReadInt32(streamId)
        -- Derive the display-only fields the server didn't ship.
        w.levelName     = WorkerRoster.levelName(w.level)
        w.proStaffDelta = (w.effRate or 0) - (w.baseRate or 0)
        local status = w.working and "working" or "idle"
        if w.pinned then status = status .. ", pinned" end
        w.status = status
        snap.workers[#snap.workers + 1] = w
    end

    local recruitCount = streamReadInt32(streamId)
    for _ = 1, recruitCount do
        local r = {}
        r.slot     = streamReadUInt8(streamId)
        r.name     = streamReadString(streamId)
        r.level    = streamReadUInt8(streamId)
        r.hireCost = streamReadInt32(streamId)
        r.levelName = WorkerRoster.levelName(r.level)
        snap.recruits[#snap.recruits + 1] = r
    end

    return snap
end

-- ========================================
-- WORKER COMMAND EVENT (Client -> Server)
-- ========================================
-- A single command channel for every roster mutation. The server applies it and
-- then broadcasts a fresh WCRosterSyncEvent so all peers converge.
WCWorkerCommandEvent = WCWorkerCommandEvent or {}
WCWorkerCommandEvent_mt = Class(WCWorkerCommandEvent, Event)

InitEventClass(WCWorkerCommandEvent, "WCWorkerCommandEvent")

function WCWorkerCommandEvent.emptyNew()
    return Event.new(WCWorkerCommandEvent_mt)
end

function WCWorkerCommandEvent.new(action, uuid, slot, vehicleUniqueId, farmId)
    local self = WCWorkerCommandEvent.emptyNew()
    self.action          = action or 0
    self.uuid            = uuid or 0
    self.slot            = slot or 1
    self.vehicleUniqueId = vehicleUniqueId or ""
    self.farmId          = farmId or 0
    return self
end

function WCWorkerCommandEvent:readStream(streamId, connection)
    self.action          = streamReadUInt8(streamId)
    self.uuid            = streamReadInt32(streamId)
    self.slot            = streamReadUInt8(streamId)
    self.vehicleUniqueId = streamReadString(streamId)
    self.farmId          = streamReadInt32(streamId)
    self:run(connection)
end

function WCWorkerCommandEvent:writeStream(streamId, connection)
    streamWriteUInt8(streamId,  self.action)
    streamWriteInt32(streamId,  self.uuid)
    streamWriteUInt8(streamId,  self.slot)
    streamWriteString(streamId, self.vehicleUniqueId)
    streamWriteInt32(streamId,  self.farmId)
end

function WCWorkerCommandEvent:run(connection)
    -- SERVER ONLY: validate the originating farm, then apply + broadcast.
    if g_server == nil then return end

    local wm = g_currentMission and g_currentMission.workerCostsManager
    if not wm then return end

    -- THE CHARGED FARM IS THE SENDER'S OWN (MAINTENANCE row 117): the server's player
    -- record for this connection (FSBaseMission:getFarmId, FSBaseMission.lua:1067-1085,
    -- nil for a connection with no player), never the wire. The wire farm stays only as
    -- an equality check, so the event shape does not change; a client naming another
    -- farm, a sender with no record and a spectator (farm 0) are refused.
    local farmId = self.farmId
    -- Every roster command goes through this block, not only the two that spend money: assign, unassign,
    -- Trusted and the pool refresh change the one roster every farm draws from, so they need a sender with a
    -- farm and the farm's hire right too (WorkerManager.commandNeedsHireRight).
    if WorkerManager.commandNeedsHireRight(self.action) then
        local senderFarm = nil
        if g_currentMission.getFarmId ~= nil then
            local ok, id = pcall(g_currentMission.getFarmId, g_currentMission, connection)
            if ok then senderFarm = id end
        end
        if type(senderFarm) ~= "number" or senderFarm <= 0 then
            Logging.warning("[Worker Costs] Rejected command (action=%d) - the sender has no farm", self.action)
            return
        end
        if self.farmId ~= nil and self.farmId ~= 0 and self.farmId ~= senderFarm then
            Logging.warning("[Worker Costs] Rejected command (action=%d) - names farm %s but is farm %d", self.action, tostring(self.farmId), senderFarm)
            return
        end
        farmId = senderFarm
        -- THE FARM'S HIRE RIGHT: the farm check above says whose money it is, not that this member may
        -- spend it on helpers. A member the farm manager has not given the right is refused.
        if not WorkerManager.senderMayHire(connection, senderFarm) then
            Logging.warning("[Worker Costs] Rejected command (action=%d) - the sender may not %s for farm %d",
                self.action, WorkerManager.commandRefusalLabel(self.action), senderFarm)
            return
        end
    end

    wm:_applyCommandFromNetwork(self.action, self.uuid, self.slot, self.vehicleUniqueId, farmId)
end

-- ========================================
-- ROSTER SYNC EVENT (Server -> Client[s])
-- ========================================
-- Carries the full enriched snapshot. Sent to one connection on join request, and
-- broadcast to all after every mutation. Pure clients cache it; the host ignores
-- its own broadcast (it computes the snapshot live).
WCRosterSyncEvent = WCRosterSyncEvent or {}
WCRosterSyncEvent_mt = Class(WCRosterSyncEvent, Event)

InitEventClass(WCRosterSyncEvent, "WCRosterSyncEvent")

function WCRosterSyncEvent.emptyNew()
    return Event.new(WCRosterSyncEvent_mt)
end

function WCRosterSyncEvent.new(snapshot)
    local self = WCRosterSyncEvent.emptyNew()
    self.snapshot = snapshot or {}
    return self
end

function WCRosterSyncEvent:readStream(streamId, connection)
    self.snapshot = readSnapshot(streamId)
    self:run(connection)
end

function WCRosterSyncEvent:writeStream(streamId, connection)
    writeSnapshot(streamId, self.snapshot)
end

function WCRosterSyncEvent:run(connection)
    -- CLIENT ONLY. On a listen-server host g_server is set; it owns the live roster
    -- and must not overwrite it with a mirror, so bail when we are the server.
    if g_client == nil or g_server ~= nil then return end

    local wm = g_currentMission and g_currentMission.workerCostsManager
    if wm then
        wm:applyClientSnapshot(self.snapshot)
    end
end

-- ========================================
-- REQUEST ROSTER SYNC (Client -> Server)
-- ========================================
WCRequestRosterSyncEvent = WCRequestRosterSyncEvent or {}
WCRequestRosterSyncEvent_mt = Class(WCRequestRosterSyncEvent, Event)

InitEventClass(WCRequestRosterSyncEvent, "WCRequestRosterSyncEvent")

function WCRequestRosterSyncEvent.emptyNew()
    return Event.new(WCRequestRosterSyncEvent_mt)
end

function WCRequestRosterSyncEvent.new()
    return WCRequestRosterSyncEvent.emptyNew()
end

function WCRequestRosterSyncEvent:readStream(streamId, connection)
    self:run(connection)
end

function WCRequestRosterSyncEvent:writeStream(streamId, connection)
    -- No payload.
end

function WCRequestRosterSyncEvent:run(connection)
    -- SERVER ONLY: reply to the requesting connection with the current snapshot.
    if g_server == nil or not connection then return end
    local wm = g_currentMission and g_currentMission.workerCostsManager
    if wm then
        connection:sendEvent(WCRosterSyncEvent.new(wm:getServerSnapshot()))
    end
end

-- ========================================
-- SETTINGS CHANGE EVENT (Client -> Server)   [MAINTENANCE row 290]
-- ========================================
-- A client admin's edit of the admin settings when NetworkSync is absent. Each pair is the key's index in
-- WorkerManager.SYNCED_SETTINGS and its value in that key's snapshot wire type. The server applies it for a master
-- user only. A refused request (not master, a malformed pair, a refused value) is answered with the current
-- snapshot to the sender, so the edit reverts at once: without NetworkSync there is no periodic resync.
WCSettingsChangeEvent = WCSettingsChangeEvent or {}
WCSettingsChangeEvent_mt = Class(WCSettingsChangeEvent, Event)

InitEventClass(WCSettingsChangeEvent, "WCSettingsChangeEvent")

local SETTING_WIRE = { enabled = "bool", costMode = "uint8", wageLevel = "uint8", customRate = "float32",
                       monthlySalaryEnabled = "bool" }

function WCSettingsChangeEvent.emptyNew()
    return Event.new(WCSettingsChangeEvent_mt)
end

function WCSettingsChangeEvent.new(args)
    local self = WCSettingsChangeEvent.emptyNew()
    self.args = args or {}
    return self
end

function WCSettingsChangeEvent:writeStream(streamId, connection)
    local index = {}
    for i, key in ipairs(WorkerManager.SYNCED_SETTINGS) do index[key] = i end
    local out = {}
    for i = 1, #self.args, 2 do
        local key = self.args[i]
        if index[key] ~= nil then out[#out + 1] = { index[key], SETTING_WIRE[key], self.args[i + 1] } end
    end
    streamWriteUInt8(streamId, #out)
    for _, p in ipairs(out) do
        streamWriteUInt8(streamId, p[1])
        if p[2] == "bool" then
            streamWriteBool(streamId, p[3] == true)
        elseif p[2] == "uint8" then
            streamWriteUInt8(streamId, p[3])
        else
            streamWriteFloat32(streamId, p[3])
        end
    end
end

function WCSettingsChangeEvent:readStream(streamId, connection)
    self.args = {}
    local n = streamReadUInt8(streamId)
    for _ = 1, n do
        local key = WorkerManager.SYNCED_SETTINGS[streamReadUInt8(streamId)]
        local wire = key ~= nil and SETTING_WIRE[key] or nil
        if wire == nil then
            self.malformed = true   -- an unknown index: the rest of the stream cannot be read
            break
        end
        local value
        if wire == "bool" then
            value = streamReadBool(streamId)
        elseif wire == "uint8" then
            value = streamReadUInt8(streamId)
        else
            value = streamReadFloat32(streamId)
        end
        self.args[#self.args + 1] = key
        self.args[#self.args + 1] = value
    end
    self:run(connection)
end

function WCSettingsChangeEvent:run(connection)
    -- SERVER ONLY: a master user's request is applied; anything refused is answered with the snapshot.
    if g_server == nil or connection == nil then return end
    local wm = g_currentMission and g_currentMission.workerCostsManager
    if wm == nil then return end
    local um = g_currentMission.userManager
    local user = um ~= nil and um:getUserByConnection(connection) or nil
    local ok = false
    if user == nil or not user:getIsMasterUser() then
        Logging.warning("[Worker Costs] Refused a settings change from %s: not an admin",
            (user ~= nil and user.getNickname ~= nil) and tostring(user:getNickname()) or "a client")
    elseif self.malformed then
        Logging.warning("[Worker Costs] Refused a malformed settings change")
    else
        ok = wm:applySettingsFromNetwork(self.args)
    end
    if not ok then
        connection:sendEvent(WCRosterSyncEvent.new(wm:getServerSnapshot()))
    end
end

-- ========================================
-- HELPERS — the single entry points the rest of the mod calls
-- ========================================

--- Issue a roster command. Routes to the server on a client, applies directly on
--- the server/SP. Every caller (tablet, roster panel) goes through here so the
--- SP and MP paths can never drift.
function WCNetwork_SendCommand(action, uuid, slot, vehicleUniqueId, farmId)
    -- NetworkSync delegate-when-present: route through NS's validated client-to-server
    -- action channel (which applies directly on the host and sends to the server on a
    -- pure client). Returns true when handled; falls through to the own path otherwise.
    if WorkerNetworkSyncBridge
        and WorkerNetworkSyncBridge.sendCommand(action, uuid, slot, vehicleUniqueId, farmId) then
        return
    end

    if g_client ~= nil and g_server == nil then
        -- Pure client: ask the server.
        g_client:getServerConnection():sendEvent(
            WCWorkerCommandEvent.new(action, uuid, slot, vehicleUniqueId, farmId))
    else
        -- Server / single-player: apply immediately.
        local wm = g_currentMission and g_currentMission.workerCostsManager
        if wm then
            wm:_applyCommandFromNetwork(action, uuid, slot, vehicleUniqueId, farmId)
        end
    end
end

--- [MAINTENANCE row 290] A pure client's admin settings edit (positional key/value pairs): NetworkSync's action
--- channel when it is active, otherwise the own WCSettingsChangeEvent. The server's save sends nothing here.
function WCNetwork_SendSettings(args)
    if WorkerNetworkSyncBridge and WorkerNetworkSyncBridge.sendSettings(args) then
        return
    end
    if g_client ~= nil and g_server == nil then
        g_client:getServerConnection():sendEvent(WCSettingsChangeEvent.new(args))
    end
end

--- Pure clients call this to pull the roster from the host (on join + retries).
function WCNetwork_RequestRosterSync()
    if g_client ~= nil and g_server == nil then
        g_client:getServerConnection():sendEvent(WCRequestRosterSyncEvent.new())
    end
end

Logging.info("[Worker Costs] Network events loaded (Pro-Staff MP layer)")
