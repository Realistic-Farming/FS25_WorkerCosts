-- =========================================================
-- FS25 Worker Costs Mod
-- WCWorkerStatsFrame.lua  -  Tab 3: Per-worker cost breakdown
-- =========================================================
-- Author: TisonK
-- =========================================================
-- PRO-STAFF CHECKLIST (full plan: docs/PRO_STAFF_PLAN.md):
--   [x] Phase 4 — per-worker level + fatigue in the breakdown list; dashboard
--                 shows level; estimate folds the Phase 3 modifiers
--   note: the Wage Settings tab stays settings-only (rates/toggles); payroll
--         detail lives here and on the dashboard, not there.
-- =========================================================

---@class WCWorkerStatsFrame
WCWorkerStatsFrame = WCWorkerStatsFrame or {}
local WCWorkerStatsFrame_mt = Class(WCWorkerStatsFrame, TabbedMenuFrameElement)

function WCWorkerStatsFrame.new()
    local self = WCWorkerStatsFrame:superClass().new(nil, WCWorkerStatsFrame_mt)
    self.name      = "WCWorkerStatsFrame"
    self.className = "WCWorkerStatsFrame"
    return self
end

function WCWorkerStatsFrame:onGuiSetupFinished()
    WCWorkerStatsFrame:superClass().onGuiSetupFinished(self)
end

function WCWorkerStatsFrame:initialize()
    -- nothing extra needed at init time
end

function WCWorkerStatsFrame:onFrameOpen()
    WCWorkerStatsFrame:superClass().onFrameOpen(self)
    self:refresh()
end

function WCWorkerStatsFrame:onFrameClose()
    WCWorkerStatsFrame:superClass().onFrameClose(self)
end

function WCWorkerStatsFrame:refresh()
    if g_WorkerManager == nil then return end
    local settings = g_WorkerManager.settings
    if settings == nil then return end

    if self.txtCostMode then
        self.txtCostMode:setText(settings:getCostModeName())
    end

    if self.txtWageLevel then
        self.txtWageLevel:setText(settings:getWageLevelName())
    end

    if self.txtPayInterval and g_WorkerManager.workerSystem then
        -- Rule 10: one settlement per in-game day (24 in-game hours, at midnight).
        self.txtPayInterval:setText("24 h")
    end

    self:refreshLive()
end

function WCWorkerStatsFrame:refreshLive()
    if g_WorkerManager == nil then return end
    local ws       = g_WorkerManager.workerSystem
    local settings = g_WorkerManager.settings
    if ws == nil or settings == nil then return end

    local workers     = ws:getActiveWorkers()
    local workerCount = #workers
    local rate        = settings:getWageRate()
    -- One settlement period = one in-game day; a helper that works all of it works
    -- 24 / time scale operating hours (WC-165), the hours the bill counts.
    local intervalHrs = ws:getOperatingHoursPerGameDay()
    local isHourly    = (settings.costMode == Settings.COST_MODE_HOURLY)

    -- Active worker count (big)
    if self.txtWorkerCount then
        self.txtWorkerCount:setText(tostring(workerCount))
    end

    -- Cost per worker per interval
    if self.txtCostPerWorker then
        if isHourly and workerCount > 0 then
            local costPer = math.floor(rate * intervalHrs)
            self.txtCostPerWorker:setText(g_i18n:formatMoney(costPer, 0, true, false))
        elseif workerCount > 0 then
            -- Per-hectare: average of the accrued costs so far this interval
            local total = ws:getEstimatedIntervalCost(workerCount)
            self.txtCostPerWorker:setText(g_i18n:formatMoney(math.floor(total / workerCount), 0, true, false))
        else
            self.txtCostPerWorker:setText("-")
        end
    end

    -- Total cost per interval
    if self.txtTotalCost then
        if workerCount > 0 then
            local total = ws:getEstimatedIntervalCost(workerCount)
            self.txtTotalCost:setText(g_i18n:formatMoney(total, 0, true, false))
        else
            self.txtTotalCost:setText("-")
        end
    end

    -- Per-worker breakdown list
    if self.txtWorkerList then
        if workerCount > 0 then
            local lines = {}
            local roster = g_WorkerManager.workerRoster
            for _, w in ipairs(workers) do
                local cost
                if isHourly then
                    cost = math.floor(rate * intervalHrs)
                else
                    -- Per-hectare: cost accrued from area worked so far this interval (#46)
                    local hectares = ws.workerHectares[tostring(w.vehicle)] or 0
                    cost = math.floor(rate * hectares)
                end
                -- Phase 4: surface the roster worker's level + fatigue next to the cost.
                local tag = ""
                if roster then
                    local rw = roster:getWorkerByVehicle(tostring(w.vehicle))
                    if rw then
                        tag = string.format(" [%s, fatigue %d%%]",
                            WorkerRoster.levelName(rw.level), math.floor((rw.fatigue or 0) * 100))
                    end
                end
                table.insert(lines, w.name .. tag .. "   -" .. g_i18n:formatMoney(cost, 0, true, false))
            end
            self.txtWorkerList:setText(table.concat(lines, "\n"))
        else
            self.txtWorkerList:setText(g_i18n:getText("wc_no_workers"))
        end
    end
end
