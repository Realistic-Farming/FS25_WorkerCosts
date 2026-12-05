-- =========================================================
-- FS25 Worker Costs: night and rain wage premiums (WC-T4)
-- =========================================================
-- The premiums apply to the hours a helper works at night or in the rain.
-- WorkerSystem:update samples the factor of each frame while a helper works and
-- accrues the hours weighted by it; the midnight settlement bills the average
-- factor of the work (calculateLaborCost's workTimeFactor). Reading the sun and
-- the rain at the bill itself would price every day as night work, because the
-- bill runs at midnight.
-- Sourced after WorkerSystem.lua (main.lua); adds methods to WorkerSystem.
-- =========================================================

--- The night and rain premium factor of the present moment (1.0 in daylight and dry).
function WorkerSystem:_presentWorkTimeFactor()
    local factor = 1.0
    if self:_isNight() then
        factor = factor * WorkerSystem.NIGHT_MULT
    end
    if self:_isBadWeather() then
        factor = factor * WorkerSystem.WEATHER_MULT
    end
    return factor
end

--- WC-T4: the night/rain factor averaged over the work a vehicle accrued since its
--- last settlement, weighted by what the bill counts (hours, or hectares in
--- per-hectare mode). 1.0 when nothing accrued, or when a row has no weighted value
--- (a defensive guard: no path on this build creates such a row). Clamped to the
--- factor range [1, NIGHT_MULT x WEATHER_MULT].
function WorkerSystem:_accruedWorkTimeFactor(vehicleId, hoursWorked, hectaresWorked)
    local weighted, base = self.workerPremiumHours[vehicleId], hoursWorked
    if self.settings.costMode ~= Settings.COST_MODE_HOURLY then
        weighted, base = self.workerPremiumHectares[vehicleId], hectaresWorked
    end
    if weighted == nil or base == nil or base <= 0 then
        return 1.0
    end
    local maxFactor = WorkerSystem.NIGHT_MULT * WorkerSystem.WEATHER_MULT
    return math.max(1.0, math.min(maxFactor, weighted / base))
end

-- Night = the engine's own sun flag is off. environment.isSunOn is what the base
-- game keys vehicle lights / solar panels / crop sensors off (verified in source).
function WorkerSystem:_isNight()
    local env = g_currentMission and g_currentMission.environment
    return env ~= nil and env.isSunOn == false
end

-- Bad weather = currently raining. environment.weather:getIsRaining() is the
-- boolean the base game uses (NightlightFlicker, SunAdmirer, BeehiveSystem).
function WorkerSystem:_isBadWeather()
    local env = g_currentMission and g_currentMission.environment
    if not env or not env.weather or not env.weather.getIsRaining then
        return false
    end
    -- Called every frame while a helper works: pcall the method directly (no closure).
    local ok, raining = pcall(env.weather.getIsRaining, env.weather)
    return ok and raining == true
end
