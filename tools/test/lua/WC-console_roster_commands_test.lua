-- WC-console_roster_commands_test.lua
--
-- The console commands WorkerCostsAssign, WorkerCostsUnassign and WorkerCostsFire edited the roster directly: they
-- looked the worker up in this machine's own roster, changed it, saved and broadcast, and for a fire charged the
-- severance, without the command channel the buttons use. So they never asked for the sender's farm or the
-- farm's hire right, and on a client, whose own roster is empty, they only ever answered "No worker with id=N".
-- They now read the worker from the roster snapshot (the live roster on the host or in single player, the host's
-- mirror on a client) and send every change through the manager's command API. On the host or in single player
-- the change applies at once, as before. On a client a player without the farm's hire right is told so at the
-- console and nothing is sent, and a request that does go is checked again on the server on both routes, which
-- refuses a sender whose right is gone.
--
-- THE ENTRY-POINT BAR starts at the console: WorkerSettingsGUI's real consoleCommandAssign, consoleCommandUnassign
-- and consoleCommandFire on a pure client, then the manager's command API, the real WCNetwork_SendCommand, the
-- bridge's sendCommand and requestAction (NetworkSync's own code, verbatim, tools/test/lua/networksync_fixture) or
-- the real WCWorkerCommandEvent, written into a stream and read on the server with the sender's connection, then
-- the server's checks and the roster. The permission rule is the engine's, ported line for line
-- (tools/test/lua/engine_permission_model.lua). What is read back is the roster itself and the money book.
--
-- Users: 1 a manager of farm 1, 2 a manager of farm 2, 3 a spectator, 4 a member of farm 1 without the right,
-- 5 a member of farm 1 with the right, 6 an admin in farm 1 without the right, 7 a member of farm 2 with the
-- right, 8 a member of farm 1 with the right whose connection does not resolve from the user.
--
-- Groups:  H the host's console (applies at once)     C a pure client's console on each route (N and E)
--
--!load: tools/test/lua/engine_permission_model.lua, tools/test/lua/networksync_fixture/engine_stubs.lua, tools/test/lua/networksync_fixture/Logger.lua, tools/test/lua/networksync_fixture/RealisticFarmingSyncEvent.lua, tools/test/lua/networksync_fixture/NetworkSync.lua, src/settings/Settings.lua, src/WorkerRoster.lua, src/WorkerSystem.lua, src/WorkerWageDebt.lua, src/WorkerWagePremiums.lua, src/WorkerListenHost.lua, src/WorkerManager.lua, src/WCNetworkEvents.lua, src/integrations/WorkerNetworkSyncBridge.lua, src/settings/WorkerSettingsGUI.lua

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

-- ── the console, on the host and on a client ────────────────────────────────
local VEHICLE = { getUniqueId = function() return "veh-c" end, getFullName = function() return "Tractor" end }
local function quietly(fn)
    local realPrint = print
    print = function() end
    local ok, a = pcall(fn)
    print = realPrint
    if not ok then error(a, 0) end
    return a
end
local function gui() return setmetatable({}, { __index = WorkerSettingsGUI }) end

--- The console of the host (the server's own mission), the way a console command reaches it.
local function hostConsole(fn)
    g_currentMission.controlledVehicle = VEHICLE
    g_WorkerManager = W.ms
    return quietly(function() return fn(gui()) end)
end

--- The console of a pure client of `userId`: its own mission knows its own user (the client's permission
--- question), it holds the host's roster snapshot taken now, and a vehicle is under it. Returns the answer.
local function clientConsole(userId, fn)
    local snap = W.ms:getRosterSnapshot()
    local saved = { g_currentMission, g_networkSync, g_server, g_client, g_localPlayer, g_WorkerManager }
    local u = USERS[userId]
    local m = mission(false, u.farmId, userId)
    if W.nsServer ~= nil then m.networkSync = NetworkSync.new() end
    m.controlledVehicle = VEHICLE
    g_currentMission, g_networkSync, g_server = m, m.networkSync, nil
    g_client = { getServerConnection = function() return { sendEvent = function(_, ev) W.sent[#W.sent + 1] = ev end } end }
    local mc = newManager(m)
    m.workerCostsManager = mc
    mc:applyClientSnapshot(snap)
    g_WorkerManager = mc
    local ok, ans = pcall(function() return quietly(function() return fn(gui()) end) end)
    g_currentMission, g_networkSync, g_server, g_client, g_localPlayer, g_WorkerManager = saved[1], saved[2], saved[3], saved[4], saved[5], saved[6]
    if not ok then error(ans, 0) end
    return ans
end

local function worker(uuid) return W.ms.workerRoster:getWorker(uuid) end
local function pin(uuid) local w = worker(uuid) return w and tostring(w.assignedVehicleUniqueId) or "gone" end
local function size() return #(W.ms.workerRoster.workers or {}) end
local function charges()
    local out = {}
    for _, ch in ipairs(W.charges) do out[#out + 1] = ch.farmId .. (ch.amount < 0 and "-" or "+") end
    return table.concat(out, ",")
end
local function startsWith(s, p) return type(s) == "string" and s:sub(1, #p) == p end

--- A world with two workers hired through the host's own door, the charges reset after the hires.
local function world(withNS)
    for k in pairs(WARN) do WARN[k] = nil end
    serverWorld(withNS)
    W.ms:hireWorker(1)
    W.ms:hireWorker(1)
    local list = W.ms.workerRoster.workers
    W.a, W.b = list[1].uuid, list[2].uuid
    W.charges = {}
    W.sent = {}
end

--- Deliver the one event the client just sent, from `connection`.
local function arrives(connection)
    local ev = W.sent[#W.sent]
    if ev == nil then return false end
    deliver(ev, connection)
    return true
end

local NO_RIGHT = "You do not hold the farm's right to hire helpers"

-- ═══════════════════════════════════════════════════════════════════════════
-- H. THE HOST'S CONSOLE
-- ═══════════════════════════════════════════════════════════════════════════
local function hostRows(P, withNS)
    world(withNS)
    local ans = hostConsole(function(g) return g:consoleCommandAssign(tostring(W.a)) end)
    T.eq(P .. "H1 the host assigns: the pin is set at once, nothing is sent", pin(W.a) .. "/" .. #W.sent, "veh-c/0")
    T.ok(P .. "H1 and it answers that the worker is pinned", startsWith(ans, "Pinned"), tostring(ans))
    ans = hostConsole(function(g) return g:consoleCommandUnassign(tostring(W.a)) end)
    T.eq(P .. "H2 the host unassigns: the pin is gone at once", pin(W.a) .. "/" .. #W.sent, "nil/0")
    T.ok(P .. "H2 and it answers that the worker is unpinned", startsWith(ans, "Unpinned"), tostring(ans))
    ans = hostConsole(function(g) return g:consoleCommandFire(tostring(W.b)) end)
    T.eq(P .. "H3 the host fires: the worker leaves, the host's farm pays one severance, nothing is sent",
        size() .. "/" .. charges() .. "/" .. #W.sent, "1/1-/0")
    T.ok(P .. "H3 and it answers with the severance", startsWith(ans, "Fired"), tostring(ans))
    ans = hostConsole(function(g) return g:consoleCommandAssign("99") end)
    T.eq(P .. "H4 an unknown id: no change and nothing sent", tostring(ans) .. "/" .. pin(W.a) .. "/" .. #W.sent, "No worker with id=99/nil/0")
    g_currentMission.controlledVehicle = nil
    ans = hostConsole(function(g) g_currentMission.controlledVehicle = nil return g:consoleCommandAssign(tostring(W.a)) end)
    T.eq(P .. "H5 not seated in a vehicle: the pin is not set", pin(W.a), "nil")
end
group("H N", function() hostRows("N", true) end)
group("H E", function() hostRows("E", false) end)

-- ═══════════════════════════════════════════════════════════════════════════
-- C. A PURE CLIENT'S CONSOLE, ON EACH ROUTE
-- ═══════════════════════════════════════════════════════════════════════════
local function clientRows(P, withNS)
    world(withNS)
    local ans = clientConsole(5, function(g) return g:consoleCommandAssign(tostring(W.a)) end)
    T.ok(P .. "C1 a client with the right assigns: the console says it sent a request", startsWith(ans, "Pin request sent"), tostring(ans))
    T.eq(P .. "C1 a request is on its way and the roster has not changed yet", #W.sent .. "/" .. pin(W.a), "1/nil")
    arrives(C[5])
    T.eq(P .. "C1 on the server the pin is set", pin(W.a), "veh-c")

    -- the right is taken away between the console and the server
    local before = warned("may not manage workers")
    clientConsole(5, function(g) return g:consoleCommandAssign(tostring(W.b)) end)
    USERS[5].player.permissions.hireAssistant = false
    arrives(C[5])
    USERS[5].player.permissions.hireAssistant = true
    T.eq(P .. "C2 a request whose sender lost the right before it arrived is refused by the server, and logged",
        pin(W.b) .. "/" .. (warned("may not manage workers") - before), "nil/1")

    -- a client without the right is told at the console and sends nothing
    W.sent = {}
    ans = clientConsole(4, function(g) return g:consoleCommandAssign(tostring(W.b)) end)
    T.eq(P .. "C3 a member without the right assigns: told so, nothing sent, no pin", tostring(ans) .. "/" .. #W.sent .. "/" .. pin(W.b), NO_RIGHT .. "/0/nil")
    ans = clientConsole(4, function(g) return g:consoleCommandUnassign(tostring(W.a)) end)
    T.eq(P .. "C4 the same member unassigns: told so, nothing sent, the pin stays", tostring(ans) .. "/" .. #W.sent .. "/" .. pin(W.a), NO_RIGHT .. "/0/veh-c")
    ans = clientConsole(4, function(g) return g:consoleCommandFire(tostring(W.a)) end)
    T.eq(P .. "C5 the same member fires: told so, nothing sent, the worker stays and nobody is charged",
        tostring(ans) .. "/" .. #W.sent .. "/" .. size() .. "/" .. charges(), NO_RIGHT .. "/0/2/")
    ans = clientConsole(3, function(g) return g:consoleCommandAssign(tostring(W.b)) end)
    T.eq(P .. "C6 a spectator assigns: told so, nothing sent", tostring(ans) .. "/" .. #W.sent, NO_RIGHT .. "/0")

    -- a client with the right
    clientConsole(5, function(g) return g:consoleCommandUnassign(tostring(W.a)) end)
    arrives(C[5])
    T.eq(P .. "C7 a member with the right unassigns: the pin is gone on the server", pin(W.a), "nil")
    ans = clientConsole(5, function(g) return g:consoleCommandFire(tostring(W.b)) end)
    T.ok(P .. "C8 a member with the right fires: the console says it sent a request", startsWith(ans, "Fire request sent"), tostring(ans))
    T.eq(P .. "C8 and the worker is still there until the server answers", size() .. "/" .. charges(), "2/")
    arrives(C[5])
    T.eq(P .. "C8 on the server the worker leaves and the sender's farm pays one severance", size() .. "/" .. charges(), "1/1-")

    -- the right taken away before a fire arrives
    clientConsole(5, function(g) return g:consoleCommandFire(tostring(W.a)) end)
    USERS[5].player.permissions.hireAssistant = false
    arrives(C[5])
    USERS[5].player.permissions.hireAssistant = true
    T.eq(P .. "C9 a fire whose sender lost the right before it arrived is refused: the worker stays, no new charge",
        size() .. "/" .. charges(), "1/1-")

    ans = clientConsole(5, function(g) return g:consoleCommandAssign("99") end)
    T.eq(P .. "C10 an unknown id on a client: nothing sent", tostring(ans) .. "/" .. #W.sent, "No worker with id=99/" .. #W.sent)

    -- an admin without the right: the engine allows it
    clientConsole(6, function(g) return g:consoleCommandAssign(tostring(W.a)) end)
    arrives(C[6])
    T.eq(P .. "C11 an admin without the right assigns: allowed, as the engine allows it", pin(W.a), "veh-c")

    -- a member of another farm with that farm's right: the roster is shared, the right is the sender's own farm's
    clientConsole(7, function(g) return g:consoleCommandUnassign(tostring(W.a)) end)
    arrives(C[7])
    T.eq(P .. "C12 a member of farm 2 holding farm 2's right unassigns: allowed (one shared roster)", pin(W.a), "nil")
end
group("C N", function() clientRows("N", true) end)
group("C E", function() clientRows("E", false) end)

T.summary()
