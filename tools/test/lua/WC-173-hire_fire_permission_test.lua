-- WC-173-hire_fire_permission_test.lua
--
-- Hiring and firing did not check the farm's hire right. Both routes (the NetworkSync bridge and
-- WCWorkerCommandEvent) checked that the sender belongs to the farm and charged the sender's own farm
-- (MAINTENANCE row 117), but not that the farm manager had given that member the right to hire helpers
-- (Farm.PERMISSION.HIRE_ASSISTANT, "hireAssistant"), so any member could spend the farm's money on signing
-- costs and severance. On the server both routes now ask the engine's own rule
-- (FSBaseMission:getHasPlayerPermission) after the farm check; a request from a member without the right is
-- refused. The engine answers TRUE for a nil connection, so the server side never passes nil: a connection
-- that does not resolve is refused. The Esc page hides its Hire and Fire buttons from a player without the
-- right and does nothing on a click from one.
--
-- THE ENTRY-POINT BAR DRIVES BOTH REAL TRANSPORTS end to end, as MAINT-117 does: on the NetworkSync route a
-- pure client's WCNetwork_SendCommand, the bridge's sendCommand, requestAction, the real
-- RealisticFarmingActionEvent writeStream into readStream on the server, run, _applyAction, the registered
-- handler, then the real _applyCommandFromNetwork, _doHire and chargeHireCost into the money book; on the
-- own-event route the same doors, the real WCWorkerCommandEvent writeStream into readStream, run. The transport
-- is FS25_NetworkSync's own code, verbatim (tools/test/lua/networksync_fixture). The permission rule is the
-- engine's, ported line for line (tools/test/lua/engine_permission_model.lua), so a check that drops an
-- argument or passes a nil connection shows. The Esc page is driven through WcRfPdaGuest.onShow, onHire and
-- onFire on a pure client holding the host's roster snapshot.
--
-- Users: 1 a manager of farm 1, 2 a manager of farm 2, 3 a spectator, 4 a member of farm 1 without the right,
-- 5 a member of farm 1 with the right, 6 an admin in farm 1 without the right, 7 a member of farm 2 with the
-- right, 8 a member of farm 1 with the right whose connection does not resolve from the user.
--
-- Groups:
--   N  the NetworkSync route        E  the own-event route         (the same rows on both)
--   C  the connection of a user      S  senderMayHire (the server's question)
--   H  localPlayerMayHire (the client's question)                   U  the Esc page
--
--!load: tools/test/lua/engine_permission_model.lua, tools/test/lua/networksync_fixture/engine_stubs.lua, tools/test/lua/networksync_fixture/Logger.lua, tools/test/lua/networksync_fixture/RealisticFarmingSyncEvent.lua, tools/test/lua/networksync_fixture/NetworkSync.lua, src/settings/Settings.lua, src/WorkerRoster.lua, src/WorkerSystem.lua, src/WorkerWageDebt.lua, src/WorkerWagePremiums.lua, src/WorkerListenHost.lua, src/WorkerManager.lua, src/WCNetworkEvents.lua, src/integrations/WorkerNetworkSyncBridge.lua, src/gui/WcRfPdaGuest.lua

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
local function charges()
    local out = {}
    for _, ch in ipairs(W.charges) do out[#out + 1] = ch.farmId .. (ch.amount < 0 and "-" or "+") end
    return table.concat(out, ",")
end
local function rosterSize() return #(W.ms.workerRoster.workers or {}) end
local function firstUuid() local w = (W.ms.workerRoster.workers or {})[1] return w and w.uuid or nil end

--- n charges to farm 1 (every charge in this bar is a debit of farm 1: a hire's signing cost or a fire's severance)
local function ones(n)
    local out = {}
    for _ = 1, n do out[#out + 1] = "1-" end
    return table.concat(out, ",")
end

--- A hire (or a fire) sent by a client of `clientFarm`, delivered from `connection`.
local function hire(clientFarm, connection)
    asClient(clientFarm, function(mc) mc:hireWorker(1) end)
    return deliver(W.sent[#W.sent], connection)
end
local function fire(clientFarm, connection, uuid)
    asClient(clientFarm, function(mc) mc:fireWorker(uuid) end)
    return deliver(W.sent[#W.sent], connection)
end

-- ═══════════════════════════════════════════════════════════════════════════
-- N and E. THE SAME ROWS ON BOTH ROUTES
-- ═══════════════════════════════════════════════════════════════════════════
local function route(P, withNS)
    for k in pairs(WARN) do WARN[k] = nil end
    serverWorld(withNS)
    T.eq(P .. "0 [world] the bridge " .. (withNS and "registered with the real core" or "stands down"),
        tostring(WorkerNetworkSyncBridge.active), tostring(withNS))

    -- the right is recorded: the server asks for the hire right, with the sender's own connection and farm
    local asked = {}
    local realAsk = g_currentMission.getHasPlayerPermission
    g_currentMission.getHasPlayerPermission = function(self, permission, connection, farmId, checkClient)
        asked[#asked + 1] = { permission = permission, connection = connection, farmId = farmId }
        return realAsk(self, permission, connection, farmId, checkClient)
    end

    hire(1, C[1])
    T.eq(P .. "1 a manager of the farm hires: the worker joins and farm 1 is charged once (control, the same as before)",
        rosterSize() .. "/" .. charges(), "1/" .. ones(1))
    local first = asked[#asked]
    T.ok(P .. "1 the question asked the hire right, with the sender's own connection and farm",
        first ~= nil and first.permission == "hireAssistant" and first.connection == C[1] and first.farmId == 1,
        first and (tostring(first.permission) .. "/" .. tostring(first.farmId)) or "never asked")

    hire(1, C[4])
    T.eq(P .. "2 a member of farm 1 without the right hires: refused, no worker, no charge",
        rosterSize() .. "/" .. charges(), "1/" .. ones(1))
    T.eq(P .. "2 and the refusal is logged once, by the permission check", warned("may not hire or fire"), 1)
    local refused = asked[#asked]
    T.ok(P .. "2 the question for the refused member names that member's connection and farm",
        refused ~= nil and refused.connection == C[4] and refused.farmId == 1,
        refused and tostring(refused.farmId) or "never asked")

    local uuid = firstUuid()
    fire(1, C[4], uuid)
    T.eq(P .. "3 the same member fires the worker: refused, the worker stays and no severance is charged",
        rosterSize() .. "/" .. charges(), "1/" .. ones(1))
    T.eq(P .. "3 and the refusal is logged", warned("may not hire or fire"), 2)

    hire(1, C[5])
    T.eq(P .. "4 a member with the right hires: the worker joins, farm 1 is charged", rosterSize() .. "/" .. charges(), "2/" .. ones(2))
    fire(1, C[5], firstUuid())
    T.eq(P .. "5 a member with the right fires: the worker leaves and the severance is charged to farm 1",
        rosterSize() .. "/" .. charges(), "1/" .. ones(3))

    hire(1, C[6])
    T.eq(P .. "6 an admin without the right hires: allowed, as the engine allows it", rosterSize() .. "/" .. charges(), "2/" .. ones(4))

    -- a wire farm of 0 is "not named": the sender's own record decides, so the right is asked for the sender's farm
    asClient(1, function() WCNetwork_SendCommand(WCCommand.HIRE, 0, 1, "", 0) end)
    deliver(W.sent[#W.sent], C[5])
    T.eq(P .. "7 a member with the right whose request carries farm 0 hires (the right is asked for the sender's own farm, not the wire's)",
        rosterSize() .. "/" .. charges(), "3/" .. ones(5))

    local before = warned("may not hire or fire")
    asClient(2, function() WCNetwork_SendCommand(WCCommand.HIRE, 0, 1, "", 1) end)
    deliver(W.sent[#W.sent], C[7])
    T.eq(P .. "8 a member of farm 2 who holds the right but names farm 1 is refused by the farm check, not the permission check",
        rosterSize() .. "/" .. charges() .. "/" .. warned("names farm 1 but is farm 2") .. "/" .. (warned("may not hire or fire") - before),
        "3/" .. ones(5) .. "/1/0")

    asClient(1, function(mc) mc:hireWorker(1) end)
    deliver(W.sent[#W.sent], UNPLAYERED)
    T.eq(P .. "9 a connection with no user is still refused", rosterSize() .. "/" .. charges(), "3/" .. ones(5))

    if withNS then
        local n = warned("may not hire or fire")
        hire(1, C[8])
        T.eq(P .. "10 a user whose connection does not resolve is refused even with the right (the engine answers TRUE for nil)",
            rosterSize() .. "/" .. charges() .. "/" .. (warned("may not hire or fire") - n), "3/" .. ones(5) .. "/1")
    else
        hire(1, C[8])
        T.eq(P .. "10 the same user, whose connection is the sender's here, hires on its right", rosterSize() .. "/" .. charges(), "4/" .. ones(6))
    end

    local sentBefore = #W.sent
    local sizeBefore = rosterSize()
    local chargedBefore = #W.charges
    W.ms:fireWorker(firstUuid())
    T.eq(P .. "11 the host's own door is unchanged: its fire applies locally, charges the host's farm, sends nothing and asks nobody",
        (sizeBefore - rosterSize()) .. "/" .. (#W.charges - chargedBefore) .. "/" .. (#W.sent - sentBefore), "1/1/0")
end
group("N", function() route("N", true) end)
group("E", function() route("E", false) end)

-- ═══════════════════════════════════════════════════════════════════════════
-- C. THE CONNECTION OF A USER
-- ═══════════════════════════════════════════════════════════════════════════
group("C", function()
    local saved = g_currentMission
    g_currentMission = { userManager = UM }
    T.ok("C1 a user resolves to its connection", WorkerManager.connectionOfUser(4) == C[4])
    T.eq("C2 a user whose connection does not resolve gives nil", tostring(WorkerManager.connectionOfUser(8)), "nil")
    T.eq("C3 an unknown user gives nil", tostring(WorkerManager.connectionOfUser(99)), "nil")
    T.eq("C4 no user id gives nil", tostring(WorkerManager.connectionOfUser(nil)), "nil")
    g_currentMission = { userManager = { getUserByUserId = function() return { id = 4 } end } }
    T.eq("C5 a user that cannot give a connection gives nil", tostring(WorkerManager.connectionOfUser(4)), "nil")
    g_currentMission = { userManager = { getUserByUserId = function() error("boom") end } }
    T.eq("C6 a user manager that raises gives nil, not a raise", tostring(WorkerManager.connectionOfUser(4)), "nil")
    g_currentMission = {}
    T.eq("C7 no user manager gives nil", tostring(WorkerManager.connectionOfUser(4)), "nil")
    g_currentMission = saved
end)

-- ═══════════════════════════════════════════════════════════════════════════
-- S. THE SERVER'S QUESTION
-- ═══════════════════════════════════════════════════════════════════════════
group("S", function()
    local saved = g_currentMission
    local got
    g_currentMission = { getHasPlayerPermission = function(self, permission, connection, farmId)
        got = { permission = permission, connection = connection, farmId = farmId }
        return true
    end }
    local conn1 = {}
    T.eq("S1 an answer of true with a connection is a yes", tostring(WorkerManager.senderMayHire(conn1, 3)), "true")
    T.ok("S1 it asked for the hire right, passed the connection and the farm on",
        got ~= nil and got.permission == "hireAssistant" and got.connection == conn1 and got.farmId == 3, got and tostring(got.permission) or "never asked")
    got = nil
    T.eq("S2 no connection is a no even when the engine would say true", tostring(WorkerManager.senderMayHire(nil, 3)), "false")
    T.eq("S2 and the engine is not asked", tostring(got), "nil")
    g_currentMission = { getHasPlayerPermission = function() return false end }
    T.eq("S3 an answer of false is a no", tostring(WorkerManager.senderMayHire(conn1, 3)), "false")
    g_currentMission = { getHasPlayerPermission = function() error("boom") end }
    T.eq("S4 an engine call that raises is a no, not a raise", tostring(WorkerManager.senderMayHire(conn1, 3)), "false")
    g_currentMission = {}
    T.eq("S5 no engine call is a no", tostring(WorkerManager.senderMayHire(conn1, 3)), "false")
    g_currentMission = nil
    T.eq("S6 no mission is a no", tostring(WorkerManager.senderMayHire(conn1, 3)), "false")
    g_currentMission = { getHasPlayerPermission = function() return 1 end }
    T.eq("S7 an answer that is not the boolean true is a no", tostring(WorkerManager.senderMayHire(conn1, 3)), "false")
    g_currentMission = saved
end)

-- ═══════════════════════════════════════════════════════════════════════════
-- H. THE CLIENT'S QUESTION
-- ═══════════════════════════════════════════════════════════════════════════
group("H", function()
    local saved = g_currentMission
    local got
    g_currentMission = { getHasPlayerPermission = function(self, permission, connection) got = { permission = permission, connection = connection }; return false end }
    T.eq("H1 an answer of false hides the buttons", tostring(WorkerManager.localPlayerMayHire()), "false")
    T.ok("H1 it asked for the hire right, with no connection", got ~= nil and got.permission == "hireAssistant" and got.connection == nil,
        got and tostring(got.permission) or "never asked")
    g_currentMission = { getHasPlayerPermission = function() return true end }
    T.eq("H2 an answer of true shows them", tostring(WorkerManager.localPlayerMayHire()), "true")
    g_currentMission = { getHasPlayerPermission = function() error("boom") end }
    T.eq("H3 an engine call that raises shows them (the server decides)", tostring(WorkerManager.localPlayerMayHire()), "true")
    g_currentMission = {}
    T.eq("H4 no engine call shows them", tostring(WorkerManager.localPlayerMayHire()), "true")
    g_currentMission = nil
    T.eq("H5 no mission shows them", tostring(WorkerManager.localPlayerMayHire()), "true")
    g_currentMission = { getHasPlayerPermission = function() return false end }
    local mgr = setmetatable({}, { __index = WorkerManager })
    T.eq("H6 another mod can ask the manager: mgr:localPlayerMayHire()", tostring(mgr:localPlayerMayHire()), "false")
    g_currentMission = saved
end)

-- ═══════════════════════════════════════════════════════════════════════════
-- U. THE ESC PAGE
-- ═══════════════════════════════════════════════════════════════════════════
--- A GUI element that records its visibility; any other method is inert.
local function el()
    return setmetatable({ text = "", visible = true }, { __index = function(_, k)
        if k == "setText" then return function(self, s) self.text = tostring(s) end end
        if k == "setVisible" then return function(self, v) rawset(self, "visible", v) end end
        if k == "getIsVisible" then return function(self) return self.visible end end
        if k == "setDisabled" then return function(self, d) rawset(self, "disabled", d) end end
        return function() end
    end })
end
local BTN = { "wcBtnHire1", "wcBtnHire2", "wcBtnHire3", "wcBtnHire4",
    "wcBtnFire1", "wcBtnFire2", "wcBtnFire3", "wcBtnFire4", "wcBtnFire5", "wcBtnFire6", "wcBtnFire7", "wcBtnFire8" }
local function shown(E)
    local out = {}
    for _, id in ipairs(BTN) do if E[id].visible == true then out[#out + 1] = id:gsub("wcBtn", "") end end
    return table.concat(out, ",")
end

group("U", function()
    for k in pairs(WARN) do WARN[k] = nil end
    serverWorld(false)
    W.ms:hireWorker(1)                       -- the host's own door: one worker in the crew
    local snap = W.ms:getRosterSnapshot()
    local nW, nR = #(snap.workers or {}), #(snap.recruits or {})
    T.ok("U0 [world] the host's snapshot is authoritative with one worker and recruits", snap.authoritative == true and nW == 1 and nR >= 1,
        tostring(snap.authoritative) .. "/" .. nW .. "/" .. nR)
    local want = {}
    for s = 1, math.min(nR, 4) do want[#want + 1] = "Hire" .. s end
    want[#want + 1] = "Fire1"
    local wantAll = table.concat(want, ",")

    --- the page on a pure client of user `userId`, which holds the host's snapshot; fn gets the container
    local function onClient(userId, fn)
        local saved = { g_currentMission, g_networkSync, g_server, g_client, g_localPlayer, g_WorkerManager }
        local u = USERS[userId]
        local m = mission(false, u.farmId, userId)
        g_currentMission, g_networkSync, g_server = m, nil, nil
        g_client = { getServerConnection = function() return { sendEvent = function(_, ev) W.sent[#W.sent + 1] = ev end } end }
        local mc = newManager(m)
        mc:applyClientSnapshot(snap)
        m.workerCostsManager = mc
        g_WorkerManager = mc
        local E = {}
        for _, id in ipairs(BTN) do E[id] = el() end
        local container = { getDescendantById = function(_, id) return E[id] end }
        local ok, err = pcall(fn, container, E)
        g_currentMission, g_networkSync, g_server, g_client, g_localPlayer, g_WorkerManager = saved[1], saved[2], saved[3], saved[4], saved[5], saved[6]
        if not ok then error(err, 0) end
    end

    local function order(csv)   -- the ids in the page's own order (Hire1..4 then Fire1..8)
        local set = {}
        for id in csv:gmatch("[^,]+") do set[id] = true end
        local out = {}
        for _, id in ipairs(BTN) do local s = id:gsub("wcBtn", "") if set[s] then out[#out + 1] = s end end
        return table.concat(out, ",")
    end

    onClient(1, function(container, E)
        WcRfPdaGuest.onShow(container, false)
        T.eq("U1 a farm manager sees one Fire (one worker) and a Hire per recruit (control)", shown(E), order(wantAll))
    end)
    onClient(5, function(container, E)
        WcRfPdaGuest.onShow(container, false)
        T.eq("U2 a member with the right sees the same", shown(E), order(wantAll))
    end)
    onClient(4, function(container, E)
        WcRfPdaGuest.onShow(container, false)
        T.eq("U3 a member without the right sees no Hire and no Fire", shown(E), "")
    end)
    onClient(3, function(container, E)
        WcRfPdaGuest.onShow(container, false)
        T.eq("U4 a spectator sees none", shown(E), "")
    end)
    onClient(6, function(container, E)
        WcRfPdaGuest.onShow(container, false)
        T.eq("U5 an admin without the right sees them (the engine's admin rule)", shown(E), order(wantAll))
    end)
    -- the repaint follows the right: the same page, opened again after the farm manager grants it
    onClient(4, function(container, E)
        WcRfPdaGuest.onShow(container, false)
        USERS[4].player.permissions.hireAssistant = true
        WcRfPdaGuest.onShow(container, true)
        T.eq("U6 the page shows them on the next paint once the right is granted", shown(E), order(wantAll))
        USERS[4].player.permissions.hireAssistant = false
        WcRfPdaGuest.onShow(container, true)
        T.eq("U6 and hides them again when it is taken back", shown(E), "")
    end)

    local before = #W.sent
    onClient(4, function(container)
        WcRfPdaGuest.onShow(container, false)
        WcRfPdaGuest.onHire(container, 1)
        WcRfPdaGuest.onFire(container, 1)
    end)
    T.eq("U7 a click on Hire or Fire from a player without the right sends nothing", #W.sent - before, 0)
    before = #W.sent
    onClient(1, function(container)
        WcRfPdaGuest.onShow(container, false)
        WcRfPdaGuest.onHire(container, 1)
        WcRfPdaGuest.onFire(container, 1)
    end)
    T.eq("U8 the same clicks from a manager send a hire and a fire (control)", #W.sent - before, 2)
end)

T.summary()
