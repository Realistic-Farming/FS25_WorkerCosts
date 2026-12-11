-- =========================================================
-- FS25 Realistic Worker Costs Mod (version 1.0.9.5)
-- =========================================================
-- Hourly or per-hectare wages for workers
-- =========================================================
-- Author: TisonK
-- =========================================================
-- COPYRIGHT NOTICE:
-- All rights reserved. Unauthorized redistribution, copying,
-- or claiming this code as your own is strictly prohibited.
-- Original author: TisonK
-- =========================================================
-- Hot-reload latch (FuelCosts reference): g_currentModDirectory and
-- g_currentModName are nil on a live re-source, so they are latched into
-- module globals on first load, with a g_modsDirectory loose-folder fallback.
WorkerCostsModDirectory = WorkerCostsModDirectory
    or g_currentModDirectory
    or (g_modsDirectory ~= nil and (g_modsDirectory .. "FS25_WorkerCosts/") or nil)
WorkerCostsModName = WorkerCostsModName or g_currentModName or "FS25_WorkerCosts"
local modDirectory = WorkerCostsModDirectory
local modName = WorkerCostsModName

-- =========================================================
-- PRO-STAFF BUILD CHECKLIST — load order & lifecycle hooks in THIS file,
-- ticked per phase (full plan: docs/PRO_STAFF_PLAN.md):
--   [x] Phase 0 — source WorkerRoster; install roster save hook (FSCareerMissionInfo)
--   [x] Phase 1 — source WorkerJobTracker (subscribes to AI_JOB_STARTED/STOPPED
--                 in WorkerManager:onMissionLoaded)
--   [x] Phase 5 — source WCNetworkEvents (MP roster sync + worker command events)
-- =========================================================

-- Load all source files in correct order
-- Live Controls chord for an InputAction, so hints show the real
-- binding rather than a factory default (KEYBINDS-R220-20261006).
source(modDirectory .. "src/utils/WcLiveKeyLabel.lua")
source(modDirectory .. "src/integrations/OptionScalingResolver.lua")
source(modDirectory .. "src/settings/SettingsManager.lua")
source(modDirectory .. "src/settings/Settings.lua")
source(modDirectory .. "src/settings/WorkerSettingsGUI.lua")
source(modDirectory .. "src/utils/UIHelper.lua")
source(modDirectory .. "src/settings/WorkerSettingsUI.lua")
source(modDirectory .. "src/settings/SettingsHubBridge.lua")
source(modDirectory .. "src/integrations/WorkerStateLedgerBridge.lua")  -- bedrock: optional StateLedger persistence bridge
source(modDirectory .. "src/integrations/WorkerMasterHUDBridge.lua")    -- bedrock: optional MasterHUD draw bridge
source(modDirectory .. "src/integrations/WorkerNetworkSyncBridge.lua")  -- bedrock: optional NetworkSync v2 MP bridge (references WCCommand/WCNetworkEvents only at runtime)
source(modDirectory .. "src/WorkerRoster.lua")
source(modDirectory .. "src/WorkerSystem.lua")
source(modDirectory .. "src/WorkerWageDebt.lua")  -- WC-166: unpaid wages become a debt that blocks new helpers
source(modDirectory .. "src/WorkerWagePremiums.lua")  -- WC-T4: night and rain premiums of the hours worked

source(modDirectory .. "src/WorkerUnsettledWages.lua")  -- WC-T9: the day's unsettled wages across save and load
source(modDirectory .. "src/WorkerListenHost.lua")  -- WC-T1: a listen server bills every farm's helpers
source(modDirectory .. "src/WorkerJobTracker.lua")

-- HireHallCore framework (FR0-FR4, Phase 1). Foundation first (defines the global
-- namespace + constants), then the modules that attach to it. Loaded before
-- WorkerManager, which wires it via HireHallCore:setup().
source(modDirectory .. "src/hireHallCore/HireHallCore.lua")
source(modDirectory .. "src/hireHallCore/core/HireHallEvents.lua")
source(modDirectory .. "src/hireHallCore/integration/HireHallProStaff.lua")
source(modDirectory .. "src/hireHallCore/core/HireHallLifecycle.lua")
source(modDirectory .. "src/hireHallCore/core/HireHallHistory.lua")     -- FR5 (#66): job-history circular buffer (uses Lifecycle:ensureMeta)
source(modDirectory .. "src/hireHallCore/core/HireHallEvolution.lua")
source(modDirectory .. "src/hireHallCore/core/HireHallAPI.lua")
source(modDirectory .. "src/hireHallCore/integration/HireHallJobMonitor.lua") -- FR5 (#66): Internal Job Termination Monitor (subscribes to workerJobEnded)
source(modDirectory .. "src/hireHallCore/xml/HireHallSchema.lua")

source(modDirectory .. "src/gui/WCRosterPanel.lua") -- created in WorkerManager.new, so load before it
source(modDirectory .. "src/WorkerContextInput.lua")
source(modDirectory .. "src/WorkerManager.lua")
source(modDirectory .. "src/WCNetworkEvents.lua")   -- Pro-Staff Phase 5: MP roster sync + command events

-- GUI: pause-menu tab + inner tabbed manager
source(modDirectory .. "src/gui/WCDashboardFrame.lua")
source(modDirectory .. "src/gui/WCWageSettingsFrame.lua")
source(modDirectory .. "src/gui/WCWorkerStatsFrame.lua")
source(modDirectory .. "src/gui/WCAboutFrame.lua")
source(modDirectory .. "src/gui/WCSalaryDialog.lua")
source(modDirectory .. "src/gui/WCGui.lua")
source(modDirectory .. "src/gui/WCMenuPage.lua")
-- RF Esc greenfield (NO-HOST Option B): shared door + Worker Costs module.
source(modDirectory .. "src/gui/RfEscModules.lua")
source(modDirectory .. "src/gui/RfPdaMenuPage.lua")
source(modDirectory .. "src/gui/RfEscBootstrap.lua")
-- DEV: Esc UIDebugger (F6). Install no-ops if Soil (or another mod) already registered.
source(modDirectory .. "src/gui/RfEscUiDebugger.lua")
source(modDirectory .. "src/gui/WcGuideDialog.lua")
source(modDirectory .. "src/gui/WcRfPdaGuest.lua")
source(modDirectory .. "src/gui/WCModGui.lua")

local wm

local function isEnabled()
    return wm ~= nil
end

local function loadedMission(mission, node)
    if not isEnabled() then
        return
    end
    
    if mission.cancelLoading then
        return
    end
    
    wm:onMissionLoaded()

    -- RSF-F201: deterministic PLAYER input recovery once the mission is loaded.
    -- No-op when the expected set is already complete or the context is absent.
    wm:catchUpRosterInput()

    -- Trigger GUI tab registration after map load
    if g_wcModGui ~= nil then
        g_wcModGui:onMapLoaded()
    end
end

local function load(mission)
    if wm == nil then
        Logging.info("[Worker Costs] Initializing...")
        wm = WorkerManager.new(mission, modDirectory, modName)
        getfenv(0)["g_WorkerManager"] = wm
        -- Cross-mod bridge: g_currentMission is a shared C++ object visible to all mods.
        mission.workerCostsManager = wm
        Logging.info("[Worker Costs] Initialized successfully")
    end
end

local function unload()
    if wm ~= nil then
        wm:delete()
        wm = nil
        getfenv(0)["g_WorkerManager"] = nil
        if g_currentMission then g_currentMission.workerCostsManager = nil end
    end
end

-- Hook into Mission lifecycle
Mission00.load = Utils.prependedFunction(Mission00.load, load)
Mission00.loadMission00Finished = Utils.appendedFunction(Mission00.loadMission00Finished, loadedMission)

-- ---------------------------------------------------------
-- Realistic Farming Control Center: publish a runnable delegate.
-- Both the registry and the manager are read off g_currentMission at call time,
-- which is the only channel that carries live between mod environments and also
-- avoids capturing a manager that a reload has since replaced.
-- ---------------------------------------------------------
local function registerControlCenterActions()
    local registry = g_currentMission ~= nil and g_currentMission.rfActionRegistry or nil
    if registry == nil then return end

    registry.registerAction({
        action = "WC_OPEN_ROSTER",
        button = "Open",
        -- The roster panel draws on the HUD, so the dialog has to be out of the way.
        closeFirst = true,
        run = function()
            local mgr = g_currentMission ~= nil and g_currentMission.workerCostsManager or nil
            if mgr ~= nil and mgr.onOpenRosterInput ~= nil then
                mgr:onOpenRosterInput()
            end
        end,
    })
end

Mission00.loadMission00Finished = Utils.appendedFunction(
    Mission00.loadMission00Finished, registerControlCenterActions)
FSBaseMission.delete = Utils.appendedFunction(FSBaseMission.delete, unload)

-- Update hook
FSBaseMission.update = Utils.appendedFunction(FSBaseMission.update, function(mission, dt)
    if wm then
        wm:update(dt)
    end
    if g_wcModGui ~= nil and type(g_wcModGui.update) == "function" then
        g_wcModGui:update(dt)
    end
end)

-- Phase 5: draw the custom roster panel (overlay) each frame, like SoilFertilizer.
-- When FS25_MasterHUD is installed it owns our draw (its single suspend-aware loop
-- calls WorkerMasterHUDBridge.drawStack), so this hook stands down to avoid double
-- drawing. When MasterHUD is absent this hook runs the exact same body. The draw
-- body lives in WorkerMasterHUDBridge.drawStack so the two paths can never diverge.
FSBaseMission.draw = Utils.appendedFunction(FSBaseMission.draw, function(mission)
    if WorkerMasterHUDBridge and WorkerMasterHUDBridge.active then return end
    if WorkerMasterHUDBridge then
        WorkerMasterHUDBridge.drawStack()
    end
end)

-- Phase 5: route mouse events to the roster panel while open. addModEventListener
-- delivers mouseEvent to mods in every context; the panel consumes clicks only when
-- visible. The OPEN hotkey is the rebindable WC_OPEN_ROSTER input action (default
-- ALT+H), registered per-context in WorkerManager — not a hardcoded key here.
local wcMouseHandler = {}
function wcMouseHandler:mouseEvent(posX, posY, isDown, isUp, button, eventUsed)
    if wm and wm.rosterPanel and wm.rosterPanel:isOpen() then
        local consumed = wm.rosterPanel:onMouseEvent(posX, posY, isDown, isUp, button, eventUsed)
        eventUsed = consumed or eventUsed
    end
    return eventUsed
end
addModEventListener(wcMouseHandler)

-- Pro-Staff Phase 0: persist the worker roster on the real game-save event.
-- FSCareerMissionInfo.saveToXMLFile fires after missionInfo.savegameDirectory is
-- set to the tempsavegame staging dir, which FS25 then copies into the savegame
-- folder. Server/SP only — in multiplayer only the host holds the authoritative
-- roster (clients sync it in Phase 5).
if FSCareerMissionInfo and FSCareerMissionInfo.saveToXMLFile then
    FSCareerMissionInfo.saveToXMLFile = Utils.appendedFunction(
        FSCareerMissionInfo.saveToXMLFile,
        function(missionInfo)
            if g_currentMission and g_currentMission.missionDynamicInfo
               and g_currentMission.missionDynamicInfo.isMultiplayer then
                if g_server == nil then
                    return
                end
            end
            if wm then
                wm:saveWorkerData(missionInfo)
                wm:saveWageBooks(missionInfo)
            end
        end
    )
    Logging.info("[Worker Costs] Roster save hook installed on FSCareerMissionInfo:saveToXMLFile")
else
    Logging.warning("[Worker Costs] FSCareerMissionInfo.saveToXMLFile not found — roster will NOT be saved")
end

-- Pre-initialization safety shims for `workerCosts` / `workerCostsStatus`.
-- Once WorkerSettingsGUI:registerConsoleCommands() runs, the real implementations
-- (which call into g_WorkerManager) are registered via addConsoleCommand() and take
-- precedence in the console.  These plain-global fallbacks exist so that typing either
-- command *before* the mod is fully initialized prints something useful instead of a
-- Lua error.

function workerCosts()
    -- If the mod initialized normally, WorkerSettingsGUI has already registered a
    -- proper addConsoleCommand handler.  This function is only reached if someone
    -- calls it as a plain Lua global before WorkerManager.new() ran.
    if g_WorkerManager and g_WorkerManager.WorkerSettingsGUI then
        return g_WorkerManager.WorkerSettingsGUI:consoleCommandHelp()
    end
    print("=== Worker Costs Mod Commands ===")
    print("Type these commands in console (~):")
    print("WorkerCostsShowSettings - Show current settings")
    print("WorkerCostsEnable/Disable - Enable/disable mod")
    print("WorkerCostsSetWageLevel 1|2|3 - Set wage level")
    print("WorkerCostsSetCostMode 1|2 - Set cost mode")
    print("WorkerCostsSetNotifications true|false - Toggle notifications")
    print("WorkerCostsTestPayment - Test wage payment")
    print("WorkerCostsResetSettings - Reset to defaults")
    print("==================================")
    return "Worker Costs Mod commands listed above"
end

function workerCostsStatus()
    if g_WorkerManager and g_WorkerManager.settings then
        local settings = g_WorkerManager.settings
        local status = string.format(
            "=== Worker Costs Mod Status ===\n" ..
            "Enabled: %s\n" ..
            "Mode: %s\n" ..
            "Wage Level: %s\n" ..
            "Base Rate: %s%s\n" ..
            "Notifications: %s\n" ..
            "================================",
            tostring(settings.enabled),
            settings:getCostModeName(),
            settings:getWageLevelName(),
            g_i18n and g_i18n:formatMoney(settings:getWageRate(), 0, true, false) or tostring(settings:getWageRate()),
            settings.costMode == Settings.COST_MODE_HOURLY and "/h" or "/ha",
            tostring(settings.showNotifications)
        )
        print(status)
        return status
    end
    print("Worker Costs Mod not initialized")
    return "Worker Costs Mod not initialized"
end

-- Expose as globals so other mods can call them directly if needed.
-- The console uses addConsoleCommand-registered handlers (registered inside
-- WorkerSettingsGUI), so these globals are supplementary, not the primary path.
getfenv(0)["workerCosts"]       = workerCosts
getfenv(0)["workerCostsStatus"] = workerCostsStatus

Logging.info("[Worker Costs] v2.2.2.0 loaded — type 'workerCosts' in console for help")
