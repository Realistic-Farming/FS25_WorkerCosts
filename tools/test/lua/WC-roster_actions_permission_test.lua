-- WC-roster_actions_permission_test.lua
--
-- Assign, unassign, Trusted and the recruit pool refresh carried no farm and no right. On both routes only
-- hire and fire were checked (the sender's own farm and the farm's hire right, Farm.PERMISSION.HIRE_ASSISTANT,
-- "hireAssistant"); these four went straight to _applyCommandFromNetwork, so in multiplayer any member of any
-- farm, a spectator included, could pin a worker to a vehicle, take the pin off, flip the Trusted flag or run the
-- pool rotation. The roster stays one shared list that every farm draws from, so the right that decides is the
-- sender's own farm's. On the server both routes now ask the same questions for all six commands: the sender
-- belongs to a farm, and the engine's own rule (FSBaseMission:getHasPlayerPermission) says that farm's member
-- holds the hire right. A member without it is refused and the roster does not change.
--
-- THE ENTRY-POINT BAR DRIVES BOTH REAL TRANSPORTS end to end, as WC-173 does: on the NetworkSync route a pure
-- client's WCNetwork_SendCommand, the bridge's sendCommand, requestAction, the real RealisticFarmingActionEvent
-- writeStream into readStream on the server, run, _applyAction, the registered handler, then the real
-- _applyCommandFromNetwork and the roster; on the own-event route the same doors, the real WCWorkerCommandEvent
-- writeStream into readStream, run. The transport is FS25_NetworkSync's own code, verbatim
-- (tools/test/lua/networksync_fixture). The permission rule is the engine's, ported line for line
-- (tools/test/lua/engine_permission_model.lua), so a check that drops an argument or passes a nil connection
-- shows. What is read back is the roster itself: a worker's assignedVehicleUniqueId, its trusted flag, and the
-- roster's poolRotationDay.
--
-- Users: 1 a manager of farm 1, 2 a manager of farm 2, 3 a spectator, 4 a member of farm 1 without the right,
-- 5 a member of farm 1 with the right, 6 an admin in farm 1 without the right, 7 a member of farm 2 with the
-- right, 8 a member of farm 1 with the right whose connection does not resolve from the user.
--
-- Groups:
--   A  assign          U  unassign          T  Trusted          R  the pool refresh   (each on both routes)
--   L  the refusal log and what the server asks the engine
--   Q  commandNeedsHireRight and commandRefusalLabel
--
--!load: tools/test/lua/engine_permission_model.lua, tools/test/lua/networksync_fixture/engine_stubs.lua, tools/test/lua/networksync_fixture/Logger.lua, tools/test/lua/networksync_fixture/RealisticFarmingSyncEvent.lua, tools/test/lua/networksync_fixture/NetworkSync.lua, src/settings/Settings.lua, src/WorkerRoster.lua, src/WorkerSystem.lua, src/WorkerWageDebt.lua, src/WorkerWagePremiums.lua, src/WorkerListenHost.lua, src/WorkerManager.lua, src/WCNetworkEvents.lua, src/integrations/WorkerNetworkSyncBridge.lua

local WARN = {}
Logging = { info = function() end, warning = function(fmt, ...) WARN[#WARN + 1] = string.format(fmt, ...) end, error = function() end }
NSLogger.warning = function() end
NSLogger.debug = function() end
NSLogger.error = function() end
MoneyType = MoneyType or { OTHER = 3 }
g_i18n.formatMoney = function(_, v) return tostring(v) end

local function group(name, fn)
    local ok, err = pcall(fn)
    if not ok then T.ok(name .. " [group raised: " .. tostring(err) .. "]", false) end
end
local function warned(needle)
    local n = 0
    for _, l in ipairs(WARN) do if l:find(needle, 1, true) then n = n + 1 end end
    return n
end

-- ── engine state ────────────────────────────────────────────────────────────
local function user(id, farmId, opts)
    opts = opts or {}
    return { id = id, farmId = farmId, master = opts.master == true, connectionless = opts.connectionless == true,
        player = { isFarmManager = opts.manager == true, permissions = { hireAssistant = opts.right == true } },
        getId = function(self) return self.id end,
        getConnection = function(self) if self.connectionless then return nil end return self.connection end,
        getIsMasterUser = function(self) return self.master end,
        getNickname = function(self) return "user" .. self.id end }
end
local USERS = {
    [1] = user(1, 1, { manager = true }),
    [2] = user(2, 2, { manager = true }),
    [3] = user(3, 0),
    [4] = user(4, 1),
    [5] = user(5, 1, { right = true }),
    [6] = user(6, 1, { master = true }),
    [7] = user(7, 2, { right = true }),
    [8] = user(8, 1, { right = true, connectionless = true }),
}
local function conn(u)
    local c = { user = u, getIsLocal = function() return false end, getIsServer = function() return false end }
    if u ~= nil then u.connection = c end
    return c
end
local C = {}
for id = 1, 8 do C[id] = conn(USERS[id]) end
local UNPLAYERED = conn(nil)
local UM = {
    getUserByConnection = function(_, c) return c and c.user or nil end,
    getUserByUserId = function(_, id) return USERS[id] end,
    getIsConnectionMasterUser = function(_, c) local u = c and c.user or nil return u ~= nil and u:getIsMasterUser() end,
}

local W = {}
local function farmWorld()
    g_farmManager = {
        getFarmById = function(_, id) return { farmId = id, getBalance = function() return 1000000 end } end,
        getFarmByUserId = function(_, userId)
            local u = USERS[userId]
            if u == nil then return nil end
            return { farmId = u.farmId, userIdToPlayer = { [userId] = u.player } }
        end,
    }
end
local function mission(isServer, localFarm, localUserId)
    local m = {
        _isServer = isServer, getIsServer = function(self) return self._isServer end,
        getIsClient = function(self) return not self._isServer end,
        environment = { currentDay = 5, daysPerPeriod = 1 }, missionInfo = {},
        missionDynamicInfo = { isMultiplayer = true },
        connectionsToPlayer = {},
        addMoney = function(_, amount, farmId) W.charges[#W.charges + 1] = { amount = amount, farmId = farmId } end,
        getPlayerByConnection = function(self, c) return self.connectionsToPlayer[c] end,
        userManager = UM,
        getHasPlayerPermission = EnginePermissionModel.getHasPlayerPermission,
        playerUserId = localUserId,
        isMasterUser = localUserId ~= nil and USERS[localUserId] ~= nil and USERS[localUserId].master or false,
    }
    for id = 1, 8 do m.connectionsToPlayer[C[id]] = { farmId = USERS[id].farmId } end
    m.getFarmId = function(self, connection)   -- FSBaseMission.lua:1067-1085
        if self:getIsServer() then
            if g_localPlayer == nil or connection ~= nil then
                if connection == nil then return nil end
                local player = self:getPlayerByConnection(connection)
                if player == nil then return nil end
                return player.farmId
            else
                return g_localPlayer.farmId
            end
        else
            return g_localPlayer == nil and 0 or g_localPlayer.farmId
        end
    end
    g_localPlayer = { farmId = localFarm }
    return m
end
local function newManager(m)
    local settings = Settings.new(nil)
    local roster = WorkerRoster.new()
    local ms = setmetatable({ mission = m, settings = settings, workerRoster = roster,
                              workerSystem = WorkerSystem.new(settings, roster) }, { __index = WorkerManager })
    ms.saveWorkerData = function() end
    return ms
end
local function serverWorld(withNS)
    W.charges, W.sent = {}, {}
    farmWorld()
    g_currentMission = mission(true, 1, nil)
    g_server = { broadcastEvent = function() end }
    g_client = nil
    if withNS then
        W.nsServer = NetworkSync.new()
        g_currentMission.networkSync = W.nsServer
        g_networkSync = W.nsServer
    else
        W.nsServer = nil
        g_networkSync = nil
    end
    local ms = newManager(g_currentMission)
    g_currentMission.workerCostsManager = ms
    WorkerNetworkSyncBridge.register(ms)
    W.ms = ms
    return ms
end
local function asClient(farmId, fn)
    local saved = { g_currentMission, g_networkSync, g_server, g_client, g_localPlayer }
    local m = mission(false, farmId, nil)
    if W.nsServer ~= nil then m.networkSync = NetworkSync.new() end
    g_currentMission, g_networkSync, g_server = m, m.networkSync, nil
    g_client = { getServerConnection = function() return { sendEvent = function(_, ev) W.sent[#W.sent + 1] = ev end } end }
    local mc = newManager(m)
    m.workerCostsManager = mc
    local ok, err = pcall(fn, mc)
    g_currentMission, g_networkSync, g_server, g_client, g_localPlayer = saved[1], saved[2], saved[3], saved[4], saved[5]
    if not ok then error(err, 0) end
end
local function deliver(ev, connection)
    local class = ev.actionId ~= nil and RealisticFarmingActionEvent or WCWorkerCommandEvent
    local s = _sfMockStream()
    ev:writeStream(s, nil)
    g_currentMission._isServer = true
    g_networkSync = W.nsServer
    local rx = class.emptyNew()
    rx:readStream(s, connection)
    return rx, s.typeErrors + s.underflows
end

-- ── what a client sends, and what the roster shows ──────────────────────────
local function send(clientFarm, connection, fn)
    asClient(clientFarm, fn)
    return deliver(W.sent[#W.sent], connection)
end
local function assign(clientFarm, connection, uuid, vehicle)
    return send(clientFarm, connection, function(mc) mc:assignWorker(uuid, vehicle) end)
end
local function unassign(clientFarm, connection, uuid)
    return send(clientFarm, connection, function(mc) mc:unassignWorker(uuid) end)
end
local function trust(clientFarm, connection, uuid, on)
    return send(clientFarm, connection, function(mc) mc:setTrusted(uuid, on) end)
end
local function refresh(clientFarm, connection)
    return send(clientFarm, connection, function(mc) mc:refreshRecruits() end)
end
local function worker(uuid) return W.ms.workerRoster:getWorker(uuid) end
local function pin(uuid) return tostring(worker(uuid).assignedVehicleUniqueId) end
local function trusted(uuid) return tostring(worker(uuid).trusted == true) end
local function poolDay() return tostring(W.ms.workerRoster.poolRotationDay) end

--- Two workers hired through the host's own door (SP path, nobody asked), on day 5.
local function world(withNS)
    for k in pairs(WARN) do WARN[k] = nil end
    serverWorld(withNS)
    W.ms:hireWorker(1)
    W.ms:hireWorker(1)
    local list = W.ms.workerRoster.workers
    W.a, W.b = list[1].uuid, list[2].uuid
end

-- ═══════════════════════════════════════════════════════════════════════════
-- A, U, T, R. THE SAME ROWS ON BOTH ROUTES
-- ═══════════════════════════════════════════════════════════════════════════
local function route(P, withNS)
    world(withNS)
    T.eq(P .. "0 [world] the bridge " .. (withNS and "registered with the real core" or "stands down"),
        tostring(WorkerNetworkSyncBridge.active), tostring(withNS))
    T.eq(P .. "0 [world] two workers, no pin, not trusted, the pool rotated on day 5",
        pin(W.a) .. "/" .. pin(W.b) .. "/" .. trusted(W.a) .. "/" .. trusted(W.b) .. "/" .. poolDay(), "nil/nil/false/false/5")

    -- A. assign
    assign(1, C[1], W.a, "veh-1")
    T.eq(P .. "A1 a manager of the farm assigns: the pin is set (control, the same as before)", pin(W.a), "veh-1")
    assign(1, C[4], W.b, "veh-2")
    T.eq(P .. "A2 a member of farm 1 without the right assigns: refused, no pin", pin(W.b), "nil")
    assign(1, C[5], W.b, "veh-2")
    T.eq(P .. "A3 a member with the right assigns: the pin is set", pin(W.b), "veh-2")
    assign(1, C[6], W.a, "veh-3")
    T.eq(P .. "A4 an admin without the right assigns: allowed, as the engine allows it", pin(W.a), "veh-3")
    assign(0, C[3], W.b, "veh-4")
    T.eq(P .. "A5 a spectator assigns: refused, the pin stays", pin(W.b), "veh-2")
    assign(1, UNPLAYERED, W.b, "veh-5")
    T.eq(P .. "A6 a connection with no user assigns: refused, the pin stays", pin(W.b), "veh-2")
    assign(2, C[7], W.b, "veh-6")
    T.eq(P .. "A7 a member of farm 2 who holds farm 2's right assigns: allowed (the roster is shared, the right is the sender's own farm's)",
        pin(W.b), "veh-6")
    assign(2, C[2], W.a, "veh-7")
    T.eq(P .. "A8 a manager of farm 2 assigns: allowed", pin(W.a), "veh-7")

    -- U. unassign
    unassign(1, C[4], W.a)
    T.eq(P .. "U1 a member without the right unassigns: refused, the pin stays", pin(W.a), "veh-7")
    unassign(0, C[3], W.a)
    T.eq(P .. "U2 a spectator unassigns: refused, the pin stays", pin(W.a), "veh-7")
    unassign(1, UNPLAYERED, W.a)
    T.eq(P .. "U3 a connection with no user unassigns: refused, the pin stays", pin(W.a), "veh-7")
    unassign(1, C[5], W.a)
    T.eq(P .. "U4 a member with the right unassigns: the pin is gone", pin(W.a), "nil")
    unassign(1, C[1], W.b)
    T.eq(P .. "U5 a manager unassigns: the pin is gone (control)", pin(W.b), "nil")

    -- T. Trusted
    trust(1, C[4], W.a, true)
    T.eq(P .. "T1 a member without the right marks a worker Trusted: refused, the flag stays off", trusted(W.a), "false")
    trust(0, C[3], W.a, true)
    T.eq(P .. "T2 a spectator marks a worker Trusted: refused", trusted(W.a), "false")
    trust(1, C[5], W.a, true)
    T.eq(P .. "T3 a member with the right marks a worker Trusted: the flag is on", trusted(W.a), "true")
    trust(1, C[4], W.a, false)
    T.eq(P .. "T4 a member without the right clears the flag: refused, it stays on", trusted(W.a), "true")
    trust(1, C[1], W.a, false)
    T.eq(P .. "T5 a manager clears the flag: it is off (control)", trusted(W.a), "false")

    -- R. the pool refresh: the pool rotates on the first read of a new game day, and the command is what reads it
    g_currentMission.environment.currentDay = 6
    refresh(1, C[4])
    T.eq(P .. "R1 a member without the right asks for the pool on a new day: refused, the rotation day stays 5", poolDay(), "5")
    refresh(0, C[3])
    T.eq(P .. "R2 a spectator asks for the pool: refused, the day stays 5", poolDay(), "5")
    refresh(1, UNPLAYERED)
    T.eq(P .. "R3 a connection with no user asks for the pool: refused, the day stays 5", poolDay(), "5")
    refresh(1, C[5])
    T.eq(P .. "R4 a member with the right asks for the pool: the pool rotates to day 6", poolDay(), "6")
    g_currentMission.environment.currentDay = 7
    refresh(1, C[1])
    T.eq(P .. "R5 a manager asks for the pool on the next day: it rotates to day 7 (control)", poolDay(), "7")
    g_currentMission.environment.currentDay = 5

    -- the connection that does not resolve
    if withNS then
        assign(1, C[8], W.a, "veh-8")
        T.eq(P .. "A9 a user whose connection does not resolve is refused even with the right (the engine answers TRUE for nil)",
            pin(W.a), "nil")
    else
        assign(1, C[8], W.a, "veh-8")
        T.eq(P .. "A9 the same user, whose connection is the sender's here, assigns on its right", pin(W.a), "veh-8")
    end

    -- the host's own door
    local sentBefore = #W.sent
    W.ms:assignWorker(W.b, "veh-host")
    W.ms:setTrusted(W.b, true)
    T.eq(P .. "H1 the host's own door is unchanged: assign and Trusted apply locally and send nothing",
        pin(W.b) .. "/" .. trusted(W.b) .. "/" .. (#W.sent - sentBefore), "veh-host/true/0")
end
group("route N (NetworkSync)", function() route("N", true) end)
group("route E (own events)", function() route("E", false) end)

-- ═══════════════════════════════════════════════════════════════════════════
-- L. THE REFUSAL LOG AND WHAT THE SERVER ASKS THE ENGINE
-- ═══════════════════════════════════════════════════════════════════════════
local function logRows(P, withNS)
    world(withNS)
    local asked = {}
    local realAsk = g_currentMission.getHasPlayerPermission
    g_currentMission.getHasPlayerPermission = function(self, permission, connection, farmId, checkClient)
        asked[#asked + 1] = { permission = permission, connection = connection, farmId = farmId }
        return realAsk(self, permission, connection, farmId, checkClient)
    end

    assign(1, C[4], W.a, "veh-1")
    local q = asked[#asked]
    T.ok(P .. "L1 a refused assign asked for the hire right, with the sender's own connection and farm",
        q ~= nil and q.permission == "hireAssistant" and q.connection == C[4] and q.farmId == 1,
        q and (tostring(q.permission) .. "/" .. tostring(q.farmId)) or "never asked")
    T.eq(P .. "L1 and the refusal is logged once, in the roster's words", warned("may not manage workers for farm 1"), 1)

    unassign(1, C[4], W.a)
    trust(1, C[4], W.a, true)
    refresh(1, C[4])
    T.eq(P .. "L2 an unassign, a Trusted and a refresh from the same member are each refused and logged",
        warned("may not manage workers for farm 1"), 4)
    T.eq(P .. "L2 and none of them is logged as a hire or fire refusal", warned("may not hire or fire"), 0)

    -- a wire farm of 0 is "not named": the sender's own record decides, so the right is asked for the sender's farm
    asked = {}
    assign(1, C[5], W.a, "veh-1")
    q = asked[#asked]
    T.ok(P .. "L3 a member with the right is asked for under the sender's own connection and farm, and is allowed",
        q ~= nil and q.connection == C[5] and q.farmId == 1 and pin(W.a) == "veh-1",
        q and tostring(q.farmId) or "never asked")

    -- the host's own door asks nobody
    asked = {}
    W.ms:unassignWorker(W.a)
    T.eq(P .. "L4 the host's own door asks the engine nothing and applies", #asked .. "/" .. pin(W.a), "0/nil")

    if not withNS then
        -- the own-event route carries a farm on the wire for every command; a crafted one that names another farm is refused
        local before = warned("names farm 1 but is farm 2")
        asClient(2, function() WCNetwork_SendCommand(WCCommand.ASSIGN, W.a, 0, "veh-9", 1) end)
        deliver(W.sent[#W.sent], C[7])
        T.eq(P .. "L5 a member of farm 2 who holds the right but names farm 1 on an assign is refused by the farm check",
            pin(W.a) .. "/" .. (warned("names farm 1 but is farm 2") - before), "nil/1")
    end
end
group("L N", function() logRows("N", true) end)
group("L E", function() logRows("E", false) end)

-- ═══════════════════════════════════════════════════════════════════════════
-- Q. WHICH COMMANDS NEED THE RIGHT, AND WHAT A REFUSAL SAYS
-- ═══════════════════════════════════════════════════════════════════════════
group("Q", function()
    local names = { "HIRE", "FIRE", "ASSIGN", "UNASSIGN", "SET_TRUSTED", "REFRESH_POOL" }
    for _, n in ipairs(names) do
        T.eq("Q1 " .. n .. " needs the hire right", tostring(WorkerManager.commandNeedsHireRight(WCCommand[n])), "true")
    end
    T.eq("Q2 an unknown action is not asked about", tostring(WorkerManager.commandNeedsHireRight(99)), "false")
    T.eq("Q2 and neither is no action", tostring(WorkerManager.commandNeedsHireRight(nil)), "false")
    T.eq("Q3 a hire refusal says hire or fire", WorkerManager.commandRefusalLabel(WCCommand.HIRE), "hire or fire")
    T.eq("Q3 and so does a fire refusal", WorkerManager.commandRefusalLabel(WCCommand.FIRE), "hire or fire")
    for _, n in ipairs({ "ASSIGN", "UNASSIGN", "SET_TRUSTED", "REFRESH_POOL" }) do
        T.eq("Q4 a " .. n .. " refusal says manage workers", WorkerManager.commandRefusalLabel(WCCommand[n]), "manage workers")
    end
end)

T.summary()
