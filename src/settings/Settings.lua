-- =========================================================
-- FS25 Worker Costs Mod (version 1.0.4.0)
-- =========================================================
-- Hourly wages for workers
-- =========================================================
-- Author: TisonK
-- =========================================================
-- COPYRIGHT NOTICE:
-- All rights reserved. Unauthorized redistribution, copying,
-- or claiming this code as your own is strictly prohibited.
-- Original author: TisonK
-- =========================================================
---@class Settings

Settings = Settings or {}
local Settings_mt = Class(Settings)

Settings.WAGE_LEVEL_LOW = 1
Settings.WAGE_LEVEL_MEDIUM = 2
Settings.WAGE_LEVEL_HIGH = 3

Settings.COST_MODE_HOURLY = 1
-- WC-T2: Per Hectare (2) was removed. It billed nothing: no FS25 job reports an area.
-- Hourly is the only cost mode. Only validateSettings reads this value, to move a saved 2
-- to Hourly. costMode stays in the settings file and on the wire; a server of this version
-- always sends 1 (multiplayer peers run the same mod version).
Settings.COST_MODE_PER_HECTARE = 2

---@param manager SettingsManager
---@return Settings
function Settings.new(manager)
    local self = setmetatable({}, Settings_mt)
    self.manager = manager
    
    self:resetToDefaults(false) 
    
    Logging.info("Worker Costs Mod: Settings initialized")
    
    return self
end

---@param wageLevel number 
function Settings:setWageLevel(wageLevel)
    if wageLevel >= Settings.WAGE_LEVEL_LOW and wageLevel <= Settings.WAGE_LEVEL_HIGH then
        self.wageLevel = wageLevel
        
        local levelName = "Medium"
        if wageLevel == Settings.WAGE_LEVEL_LOW then
            levelName = "Low"
        elseif wageLevel == Settings.WAGE_LEVEL_HIGH then
            levelName = "High"
        end
        
        Logging.info("Worker Costs Mod: Wage level changed to: %s", levelName)
    end
end

---@return string 
function Settings:getWageLevelName()
    if self.wageLevel == Settings.WAGE_LEVEL_LOW then
        return "Low"
    elseif self.wageLevel == Settings.WAGE_LEVEL_HIGH then
        return "High"
    else
        return "Medium"
    end
end

---@return number
function Settings:getWageRate()
    if self.customRate > 0 then
        return self.customRate
    end
    
    if self.wageLevel == Settings.WAGE_LEVEL_LOW then
        return 15
    elseif self.wageLevel == Settings.WAGE_LEVEL_HIGH then
        return 40
    else
        return 25
    end
end

--- WC-T2: Hourly is the only cost mode. Any other value is refused with a warning, and
--- the mode stays Hourly.
---@param mode number
function Settings:setCostMode(mode)
    if mode ~= Settings.COST_MODE_HOURLY then
        Logging.warning("Worker Costs Mod: Cost mode %s refused: Hourly is the only cost mode (Per Hectare was removed)", tostring(mode))
    end
    self.costMode = Settings.COST_MODE_HOURLY
end

---@return string
function Settings:getCostModeName()
    return "Hourly"   -- WC-T2: the only cost mode
end

--- WC-T2: true once after a load that moved a saved Per Hectare setting to Hourly
--- (validateSettings sets the flag, which is not saved). Clears the flag.
function Settings:takePerHectareMigration()
    if not self.migratedFromPerHectare then
        return false
    end
    self.migratedFromPerHectare = nil
    return true
end

--- WC-T2: the one notice for that load.
function Settings.perHectareRemovedText()
    local key = "wc_notice_per_hectare_removed"
    if g_i18n ~= nil and g_i18n.hasText ~= nil and g_i18n:hasText(key) then
        return g_i18n:getText(key)
    end
    return "Per Hectare pay was removed: it never charged anything. Your helpers now bill by the hour."
end

function Settings:load()
    -- Apply file values, then clamp/validate whatever was read
    self.manager:loadSettings(self)
    self:validateSettings()

    Logging.info("Worker Costs Mod: Settings loaded. Enabled: %s, Wage Level: %s, Cost Mode: %s",
        tostring(self.enabled), self:getWageLevelName(), self:getCostModeName())
end

function Settings:validateSettings()
    if self.wageLevel < Settings.WAGE_LEVEL_LOW or self.wageLevel > Settings.WAGE_LEVEL_HIGH then
        Logging.warning("Worker Costs Mod: Invalid wageLevel value %d, resetting to Medium", self.wageLevel)
        self.wageLevel = Settings.WAGE_LEVEL_MEDIUM
    end
    
    -- WC-T2: a file from a version with Per Hectare. The flag (not saved) lets
    -- WorkerSystem show one notice when the mission has started; the next settings save
    -- (any edit, or the shutdown save) writes 1.
    if self.costMode == Settings.COST_MODE_PER_HECTARE then
        if not self.migratedFromPerHectare then   -- one line, also if the file is read twice in a load
            Logging.info("Worker Costs Mod: The Per Hectare cost mode was removed (it charged nothing). This save now bills helpers by the hour")
        end
        self.costMode = Settings.COST_MODE_HOURLY
        self.migratedFromPerHectare = true
    elseif self.costMode ~= Settings.COST_MODE_HOURLY then
        Logging.warning("Worker Costs Mod: Invalid costMode value %s, resetting to Hourly", tostring(self.costMode))
        self.costMode = Settings.COST_MODE_HOURLY
    end
    
    self.enabled = not not self.enabled
    self.debugMode = not not self.debugMode
    self.showNotifications = not not self.showNotifications
    self.monthlySalaryEnabled = not not self.monthlySalaryEnabled
    
    self.customRate = tonumber(self.customRate) or 0
    if self.customRate < 0 then
        self.customRate = 0
    end
end

function Settings:save()
    self.manager:saveSettings(self)
    Logging.info("Worker Costs Mod: Settings saved. Wage Level: %s, Cost Mode: %s",
        self:getWageLevelName(), self:getCostModeName())
    -- [MAINTENANCE row 271] The one choke point every settings writer passes through: tell the manager, which sends
    -- the roster sync (and with it the admin settings) to clients on the server.
    local wm = g_WorkerManager
    if wm ~= nil and wm.settings == self and type(wm.onSettingsSaved) == "function" then wm:onSettingsSaved() end
end

-- [MAINTENANCE row 290] Whether this machine may change the admin settings (enabled, costMode, wageLevel,
-- customRate, monthlySalaryEnabled): the server (a host or single player) or a client whose user is master
-- (FSBaseMission.isMasterUser, false at FSBaseMission.lua:118, set in onMasterUserAdded at :2974-2977). The
-- editing UIs lock the admin options and the user-facing resets leave them alone everywhere else.
function Settings.canEditAdminSettings()
    return g_server ~= nil or (g_currentMission ~= nil and g_currentMission.isMasterUser == true)
end

-- [MAINTENANCE row 290] The reset every user-facing button and the console call. On a machine that may change
-- the admin settings it is resetToDefaults; elsewhere it resets only the player's own keys (showNotifications,
-- debugMode), so the save finds no admin key to send and nothing reverts. Settings.new keeps resetToDefaults(false),
-- which sets all seven on every machine.
function Settings:resetForUser()
    if Settings.canEditAdminSettings() then
        self:resetToDefaults()
        return
    end
    self.showNotifications = true
    self.debugMode = false
    self:save()
end

---@param saveImmediately boolean
function Settings:resetToDefaults(saveImmediately)
    saveImmediately = saveImmediately ~= false
    
    self.wageLevel = Settings.WAGE_LEVEL_MEDIUM
    self.enabled = true
    self.debugMode = false
    self.costMode = Settings.COST_MODE_HOURLY
    self.showNotifications = true
    self.customRate = 0
    self.monthlySalaryEnabled = true  -- end-of-month salary summary dialog
    
    if saveImmediately then
        self:save()
        print("Worker Costs Mod: Settings reset to defaults")
    end
end