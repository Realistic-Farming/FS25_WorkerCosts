-- =========================================================
-- FS25 Worker Costs: the day's unsettled wages across save and load (WC-T9)
-- =========================================================
-- Wages accrue frame by frame and are billed once per in-game day, at midnight
-- (WorkerSystem:update). Until midnight they live only in WorkerSystem's runtime
-- tables. Without this file a save, quit and load in the middle of a day dropped
-- every hour worked since the last midnight.
--
-- On the real game save each unsettled row is written to workerUnsettledWages.xml in
-- the savegame. The file is written on EVERY game save, with zero rows when nothing
-- is owed, so an older file can never restore hours that were billed since.
-- On load (server only) each row comes back under a key "saved:<day>:<minute>:<n>". That key never
-- equals a live vehicle key (tostring(vehicle)), so the row is billed exactly once,
-- at the next midnight, through WorkerSystem's dismissed-worker path. A helper that
-- keeps working after the load accrues under its own vehicle key from then on.
--
-- Written only from the career-save hook (main.lua), never from the roster
-- commands that also call WorkerManager:saveWorkerData mid-session: a mid-session
-- write would put this session's hours next to an older game save.
-- =========================================================

WorkerUnsettledWages = WorkerUnsettledWages or {}

WorkerUnsettledWages.SAVE_FILE      = "workerUnsettledWages.xml"
WorkerUnsettledWages.SAVE_ROOT      = "workerUnsettledWages"
WorkerUnsettledWages.SCHEMA_VERSION = "1"
WorkerUnsettledWages.KEY_PREFIX     = "saved:"

--- Write the unsettled rows of `ws` (a WorkerSystem) into the savegame.
---@return number|nil  rows written, or nil when no file could be written
function WorkerUnsettledWages.save(ws, missionInfo)
    local dir = missionInfo and missionInfo.savegameDirectory
    if ws == nil or dir == nil then
        return nil
    end
    local path = dir .. "/" .. WorkerUnsettledWages.SAVE_FILE
    local root = WorkerUnsettledWages.SAVE_ROOT
    local xmlFile = XMLFile.create("wc_UnsettledXML", path, root)
    if xmlFile == nil then
        ws:log("Unsettled wages: could not create %s", path)
        return nil
    end
    xmlFile:setString(root .. "#version", WorkerUnsettledWages.SCHEMA_VERSION)

    local n = 0
    for key, hours in pairs(ws.workerHours or {}) do
        local hectares = (ws.workerHectares and ws.workerHectares[key]) or 0
        -- The farm the midnight bill would charge: the job's startedFarmId, or (single
        -- player and listen host only) the local farm when the job had none
        -- (_resolveBillingFarmId). A row no farm could pay is not saved.
        local farmId = ws:_resolveBillingFarmId(ws.workerFarmId and ws.workerFarmId[key])
        if ((hours or 0) > 0 or hectares > 0) and ws:_isRealFarmId(farmId) then
            local rkey = string.format("%s.row(%d)", root, n)
            local restored = ws.workerRestored and ws.workerRestored[key]
            local daily = (ws.workerDailyHours and ws.workerDailyHours[key]) or (restored and restored.dailyHours) or 0
            xmlFile:setString(rkey .. "#name", (ws.workerNames and ws.workerNames[key]) or "Worker")
            xmlFile:setInt(rkey .. "#farmId", farmId)
            local uuid = ws.workerRosterUuid and ws.workerRosterUuid[key]
            if type(uuid) == "number" then
                xmlFile:setInt(rkey .. "#rosterUuid", uuid)
            end
            xmlFile:setFloat(rkey .. "#hours", hours or 0)
            xmlFile:setFloat(rkey .. "#hectares", hectares)
            xmlFile:setFloat(rkey .. "#dailyHours", daily)
            -- The night/rain weighted values of the WC-T4 fix (tables workerPremiumHours and
            -- workerPremiumHectares), when the build has them; skipped otherwise.
            if ws.workerPremiumHours ~= nil and ws.workerPremiumHours[key] ~= nil then
                xmlFile:setFloat(rkey .. "#premiumHours", ws.workerPremiumHours[key])
            end
            if ws.workerPremiumHectares ~= nil and ws.workerPremiumHectares[key] ~= nil then
                xmlFile:setFloat(rkey .. "#premiumHectares", ws.workerPremiumHectares[key])
            end
            n = n + 1
        end
    end
    xmlFile:setInt(root .. "#rows", n)
    xmlFile:save()
    xmlFile:delete()
    ws:log("Unsettled wages: saved %d row(s)", n)
    return n
end

--- Restore the saved rows into `ws` (server only; call once, after initialize and
--- after the monthly book is loaded). mergedFarms is the engine's MP-to-SP farm map
--- ({ [oldFarmId] = survivingFarmId }) or nil.
---@return number  rows restored
function WorkerUnsettledWages.load(ws, missionInfo, mergedFarms)
    local dir = missionInfo and missionInfo.savegameDirectory
    if ws == nil or dir == nil or ws._unsettledLoaded then
        return 0
    end
    ws._unsettledLoaded = true
    local path = dir .. "/" .. WorkerUnsettledWages.SAVE_FILE
    local root = WorkerUnsettledWages.SAVE_ROOT
    local xmlFile = XMLFile.loadIfExists("wc_UnsettledXML", path, root)
    if xmlFile == nil then
        return 0  -- a save from before this file existed: nothing to restore
    end
    ws.workerRestored = ws.workerRestored or {}
    local n = 0
    xmlFile:iterate(root .. ".row", function(_, rkey)
        local hours    = xmlFile:getFloat(rkey .. "#hours", 0)
        local hectares = xmlFile:getFloat(rkey .. "#hectares", 0)
        local farmId   = xmlFile:getInt(rkey .. "#farmId", 0)
        local name     = xmlFile:getString(rkey .. "#name") or "Worker"
        if type(mergedFarms) == "table" and mergedFarms[farmId] ~= nil and ws:_isRealFarmId(mergedFarms[farmId]) then
            farmId = mergedFarms[farmId]
        end
        -- Only the id is checked here, not g_farmManager:getFarmById: in game (FS25
        -- 1.25.1.0, single player) it returned nil for farm 1 at this point of the
        -- load. A row of a farm that is gone is billed like any dismissed row.
        if (hours > 0 or hectares > 0) and not ws:_isRealFarmId(farmId) then
            Logging.info("[Worker Costs] Unsettled wages of '%s' (farm %d) not restored: not a farm that can pay", name, farmId)
        elseif hours > 0 or hectares > 0 then
            n = n + 1
            -- The key carries the load's game day and minute, so rows restored in
            -- different sessions that reach the monthly book (keyed by worker id) do
            -- not share one entry.
            local env = g_currentMission and g_currentMission.environment
            local day = (env and env.currentMonotonicDay) or 0
            local minute = math.floor(((env and env.dayTime) or 0) / 60000)
            local key = string.format("%s%d:%d:%d", WorkerUnsettledWages.KEY_PREFIX, day, minute, n)
            ws.workerHours[key]    = hours
            ws.workerHectares[key] = hectares
            ws.workerNames[key]    = name
            ws.workerFarmId[key]   = farmId
            ws.workerJobTotal[key] = 0
            local uuid = xmlFile:getInt(rkey .. "#rosterUuid", -1)
            if uuid >= 0 then
                ws.workerRosterUuid[key] = uuid
            end
            ws.workerRestored[key] = { dailyHours = xmlFile:getFloat(rkey .. "#dailyHours", 0) }
            local ph = xmlFile:getFloat(rkey .. "#premiumHours")
            if ph ~= nil and ws.workerPremiumHours ~= nil then
                ws.workerPremiumHours[key] = ph
            end
            local pa = xmlFile:getFloat(rkey .. "#premiumHectares")
            if pa ~= nil and ws.workerPremiumHectares ~= nil then
                ws.workerPremiumHectares[key] = pa
            end
        end
    end)
    xmlFile:delete()
    if n > 0 then
        Logging.info("[Worker Costs] Restored %d unsettled wage row(s) from the save; they are billed at the next midnight", n)
    end
    return n
end
