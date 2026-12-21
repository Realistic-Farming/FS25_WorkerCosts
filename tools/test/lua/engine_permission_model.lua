-- engine_permission_model.lua: not a test; loaded by the bars that need the engine's permission rule.
--
-- FSBaseMission:getHasPlayerPermission, ported line for line from the decompiled scripts
-- (FSBaseMission.lua:2072-2108), so a bar's mission answers the way the game's does and a check that
-- drops an argument or passes a nil connection shows. The decompiled file names two different locals
-- `farm`; they are the user and the user's farm here, which is what the engine's calls need:
-- userManager:getUserByConnection(connection) is a user, g_farmManager:getFarmByUserId(user:getId()) is
-- its farm, and the farm's userIdToPlayer is keyed by the user id.
--
-- A world that uses it needs: mission.userManager (getUserByConnection, getUserByUserId,
-- getIsConnectionMasterUser), g_farmManager:getFarmByUserId(userId) answering { farmId, userIdToPlayer =
-- { [userId] = { isFarmManager, permissions = { [name] = bool } } } }, connections that answer
-- getIsLocal() and getIsServer(), and on a client mission the isMasterUser flag and the playerUserId.

EnginePermissionModel = EnginePermissionModel or {}

local function getNoNil(value, default)
    if value == nil then return default end
    return value
end

---@param permission string a Farm.PERMISSION value ("hireAssistant")
---@param connection table|nil
---@param farmId number|nil
---@param checkClient boolean|nil
---@return boolean
function EnginePermissionModel.getHasPlayerPermission(self, permission, connection, farmId, checkClient)
    if checkClient == nil or not checkClient then
        if self:getIsServer() then
            if connection == nil or (connection:getIsLocal() or (connection:getIsServer() or self.userManager:getIsConnectionMasterUser(connection))) then
                return true
            end
        elseif self.isMasterUser then
            return true
        end
        if connection ~= nil and connection:getIsServer() then
            return true
        end
    end
    local user
    if connection == nil then
        user = self.userManager:getUserByUserId(self.playerUserId)
    else
        user = self.userManager:getUserByConnection(connection)
    end
    if user == nil then
        return false
    end
    local farm = g_farmManager:getFarmByUserId(user:getId())
    if farm == nil then
        return false
    end
    local player = farm.userIdToPlayer[user:getId()]
    if farmId == nil or farm.farmId == farmId then
        if player == nil then
            return false
        end
        return player.isFarmManager or getNoNil(player.permissions[permission], false)
    end
    return false
end
