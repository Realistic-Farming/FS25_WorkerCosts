-- =========================================================
-- FS25 Worker Costs: a listen server bills every farm's helpers (WC-T1)
-- =========================================================
-- The addMoney hook (WorkerSystem:installGameHook) drops the game's own helper fee
-- for every farm. On a multiplayer server every farm's helpers are therefore billed
-- by this mod, to the farm that started the job (job.startedFarmId). A dedicated
-- server always did this. A listen host (a server with a local player) billed only
-- its own player's farm, so the helpers of the other farms worked for free.
--
-- On a listen host the billing now covers every farm, while what the host's player
-- sees keeps to the host's farm: the worker list, the Month figure, the HUD notices
-- and the monthly salary dialog. The other farms' players see no salary dialog, so
-- their part of a monthly bill is paid when the bill is made, as a dedicated server
-- pays every part. A Decline of the host's farm is a debt, as for any farm (WC-166:
-- the bill plus one 20% late charge, no next-bill 20%). Only a Decline that no farm
-- can owe (the host's player changed farm while the dialog waited) returns rows to
-- accrual; its next-bill 20% goes only to the farm that declined (declinedFarmId, saved
-- with the monthly book).
--
-- Single player keeps the local-farm filter: it also keeps the NPC helpers of a
-- neighbour mod (a job of another farm id) off the player's bill (issue #32).
-- Sourced after WorkerSystem.lua (main.lua); adds methods to WorkerSystem.
-- =========================================================

--- True on a multiplayer server: the billing covers every farm's helpers.
-- missionDynamicInfo.isMultiplayer is the engine's own session flag (false in single
-- player); a client is not a server. Billing runs on the server only (WorkerManager:update).
function WorkerSystem:_billsEveryFarm()
    local mission = g_currentMission
    return mission ~= nil and mission.missionDynamicInfo ~= nil
        and mission.missionDynamicInfo.isMultiplayer == true
        and mission.getIsServer ~= nil and mission:getIsServer() == true
end

--- True on a listen host: a multiplayer server with a local player (g_client is set).
function WorkerSystem:_isListenHost()
    return self:_billsEveryFarm() and g_client ~= nil
end

--- The local player's farm when it is a real farm, else nil (dedicated server, or a
-- player with no farm).
function WorkerSystem:_localRealFarmId()
    local localId = nil
    pcall(function() localId = g_currentMission:getFarmId() end)
    if self:_isRealFarmId(localId) then
        return localId
    end
    return nil
end

--- On a listen host, bill a job of another farm only when that farm exists
-- (g_farmManager:getFarmById ~= nil, the engine's own test for a farm): there, a job
-- under the id of a farm that does not exist (for example an NPC mod's helpers) is not
-- billed. Elsewhere (single player, dedicated server: unchanged), and for the host
-- player's own farm: true.
function WorkerSystem:_listenHostBillsFarm(farmId)
    if not self:_isListenHost() or not self:_isRealFarmId(farmId) or farmId == self:_localRealFarmId() then
        return true
    end
    local fm = g_farmManager
    if fm == nil or fm.getFarmById == nil then
        return true
    end
    return fm:getFarmById(farmId) ~= nil
end

--- Is this a part of a monthly bill that a listen host pays when the bill is made? A
-- part of a real farm other than the host player's farm: that farm's players see no
-- salary dialog. A host player with no farm has no part of its own: every real farm's
-- part is paid. Elsewhere (single player, dedicated server): false.
function WorkerSystem:_isPaidWithoutDialog(farmId)
    if not self:_isListenHost() or not self:_isRealFarmId(farmId) then
        return false
    end
    return farmId ~= self:_localRealFarmId()
end

--- Does the host's player see a charge to this farm? False only on a listen host for
-- another real farm than the host player's farm. A charge with no farm bills the
-- local farm (chargeWage), so it is shown.
function WorkerSystem:_isShownFarm(farmId)
    if not self:_isListenHost() or not self:_isRealFarmId(farmId) then
        return true
    end
    local mine = self:_localRealFarmId()
    return mine == nil or farmId == mine
end

--- Does the 20% of a Decline (declinedLastMonth) go to this farm's part of the next bill?
-- Single player: yes (one farm, as before). Multiplayer server: only the farm that
-- declined (declinedFarmId, saved: a listen host's player can change farm before the
-- next bill). A flag with no farm (an older save, or a Decline with no real farm):
-- every part, as before, except a part that no dialog decides.
function WorkerSystem:_declinePenaltyApplies(farmId)
    if not self:_billsEveryFarm() then
        return true
    end
    if self.declinedFarmId ~= nil then
        return farmId == self.declinedFarmId
    end
    return not self:_isPaidWithoutDialog(farmId)
end

--- On a listen host, pay the parts of a new monthly bill that no dialog decides
-- (_isPaidWithoutDialog), at once and without a funds check, as a dedicated server
-- pays every part (executeMonthlySalaryPayment) and as the game charges its own helper
-- fee. A part whose addMoney raises is left INDETERMINATE (as paySalaryBill does):
-- retained, never retried or marked paid.
---@param bill table  the bill _freezeMonthlyBill just made
---@return boolean  true when no part is left for the host's dialog
function WorkerSystem:_payPartsWithoutDialog(bill)
    local left = false
    for _, part in ipairs(bill.parts or {}) do
        if part.status == WorkerSystem.PART_UNPAID and (part.remaining or 0) > 0 then
            if self:_isPaidWithoutDialog(part.farmId) then
                self._isProcessingPayment = true
                local ok, err = pcall(function()
                    g_currentMission:addMoney(-part.remaining, part.farmId, MoneyType.OTHER, false)
                end)
                self._isProcessingPayment = false
                if ok then
                    self:log("Monthly wages of farm %d paid when the bill was made: %d", part.farmId, part.remaining)
                    part.remaining = 0
                    part.status = WorkerSystem.PART_PAID
                else
                    part.status = WorkerSystem.PART_INDETERMINATE
                    self:log("_payPartsWithoutDialog: addMoney error farm %s: %s", tostring(part.farmId), tostring(err))
                end
            else
                left = true
            end
        end
    end
    if self:_billFullyResolved(bill) then
        self.salaryBills[bill.id] = nil
    end
    return not left
end
