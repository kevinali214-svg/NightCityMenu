-- Night City Menu :: World page (time of day, time scale, weather)

local ImGui = require("modules/gui")   -- guarded ImGui: scopes left open by an error get closed
local Core = require("modules/core")
local Config = require("modules/config")
local Features = require("modules/features")
local W = require("modules/widgets")

local World = {}
local DILATION = "NightCityMenu"

World.weathers = {
    { "Sunny", "24h_weather_sunny" }, { "Light clouds", "24h_weather_light_clouds" },
    { "Cloudy", "24h_weather_cloudy" }, { "Heavy clouds", "24h_weather_heavy_clouds" },
    { "Fog", "24h_weather_fog" }, { "Rain", "24h_weather_rain" },
    { "Toxic rain", "24h_weather_toxic_rain" }, { "Pollution", "24h_weather_pollution" },
    { "Sandstorm", "24h_weather_sandstorm" },
}

-- Time of day ----------------------------------------------------------------------------------------

---Moves the clock by the shortest signed difference (so going back an hour doesn't skip a whole day).
function World.SetTime(hour, minute)
    Core.WithPlayer("Time", function()
        local ts = Game.GetTimeSystem()
        local now = ts:GetGameTime()
        local current = now:Hours() * 60 + now:Minutes()
        local target = (hour * 60 + minute) % 1440
        local delta = target - current
        if delta > 720 then delta = delta - 1440 elseif delta < -720 then delta = delta + 1440 end
        if delta == 0 then return end
        local ok = pcall(function()
            ts:SetGameTimeBySeconds(math.floor(ts:GetGameTimeStamp()) + delta * 60)
        end)
        if not ok then ts:SetGameTimeByHMS(hour, minute, 0) end
        Core.cache.hour, Core.cache.minute = hour, minute
        if Features.byId.freezetime.enabled then World.frozenStamp = nil end
        Core.Notify(string.format("Time set to %02d:%02d", hour, minute), "info")
    end)
end

Features.Define({
    id = "freezetime", page = "world", group = "Time",
    name = "Freeze time of day",
    desc = "The clock stops: the sky, lighting and NPC schedules stay where they are.",
    enable = function()
        World.frozenStamp = nil
        local tl = Features.byId.timelapse
        if tl and tl.enabled then Features.Set(tl, false, true) end
    end,
    tick = 1,
    update = function()
        local ts = Game.GetTimeSystem()
        if not World.frozenStamp then
            World.frozenStamp = math.floor(ts:GetGameTimeStamp())
        else
            ts:SetGameTimeBySeconds(World.frozenStamp)
        end
    end,
})

local lapse
lapse = Features.Define({
    id = "timelapse", page = "world", group = "Time",
    name = "Time lapse",
    desc = "The clock runs fast: watch the sun, sky and street life roll through the day.",
    enable = function()
        lapse.last, lapse.carry = Core.time, 0
        if Features.byId.freezetime.enabled then Features.Set("freezetime", false, true) end
    end,
    tick = 0.1,
    update = function()
        local elapsed = math.min(Core.time - (lapse.last or Core.time), 1)
        lapse.last = Core.time
        if Features.byId.freezetime.enabled then return end
        local add = (lapse.carry or 0) + elapsed * Config.data.values.timeLapse * 60
        local whole = math.floor(add)
        lapse.carry = add - whole
        if whole > 0 then
            local ts = Game.GetTimeSystem()
            ts:SetGameTimeBySeconds(math.floor(ts:GetGameTimeStamp()) + whole)
        end
    end,
})
lapse.draw = function()
    ImGui.SetNextItemWidth(240)
    local v, used = ImGui.SliderInt("Speed##lapse", Config.data.values.timeLapse, 1, 60, "%d game min / s")
    if used and type(v) == "number" then Config.data.values.timeLapse = v; Config.Touch() end
end

local slowmo = Features.Define({
    id = "slowmo", page = "world", group = "Time",
    name = "Slow motion",
    desc = "Slows down the whole world (bullet-time). Use the slider to set the speed.",
    enable = function()
        Game.GetTimeSystem():SetTimeDilation(DILATION, Config.data.values.timeScale)
    end,
    disable = function()
        Game.GetTimeSystem():UnsetTimeDilation(DILATION)
    end,
})
slowmo.draw = function()
    ImGui.SetNextItemWidth(240)
    local v, used = ImGui.SliderFloat("World speed##slowmo", Config.data.values.timeScale, 0.05, 0.95, "%.2fx")
    if used then
        Config.data.values.timeScale = v
        Config.Touch()
        pcall(function() Game.GetTimeSystem():SetTimeDilation(DILATION, v) end)
    end
end

-- Weather ----------------------------------------------------------------------------------------------

function World.SetWeather(index)
    local w = World.weathers[index]
    if not w then return end
    Core.WithPlayer("Weather", function()
        Game.GetWeatherSystem():SetWeather(w[2], 10.0, 5)
        Config.data.values.weather = index
        Config.Touch()
        Core.Notify("Weather: " .. w[1], "info")
    end)
end

function World.ResetWeather()
    Core.WithPlayer("Weather", function()
        Game.GetWeatherSystem():ResetWeather(true)
        Core.Notify("Weather returned to the natural cycle.", "info")
    end)
end

Features.Define({
    id = "lockweather", page = "world", group = "Weather",
    name = "Lock weather",
    desc = "Re-applies the weather selected below every 30 s so the natural cycle cannot change it.",
    enable = function() World.SetWeather(Config.data.values.weather) end,
    tick = 30,
    update = function()
        local w = World.weathers[Config.data.values.weather]
        if w then Game.GetWeatherSystem():SetWeather(w[2], 10.0, 5) end
    end,
})

-- Drawing --------------------------------------------------------------------------------------------

local draft = { hour = nil, minute = nil }

function World.DrawActions()
    local c = Core.cache
    W.Section("Clock", string.format("%02d:%02d", c.hour or 0, c.minute or 0))

    local presets = { { "Dawn", 6, 0 }, { "Noon", 12, 0 }, { "Golden hour", 18, 30 }, { "Dusk", 20, 0 }, { "Midnight", 0, 0 } }
    for i, p in ipairs(presets) do
        if i > 1 then ImGui.SameLine() end
        if W.Button(p[1]) then World.SetTime(p[2], p[3]) end
    end

    draft.hour = draft.hour or c.hour or 12
    draft.minute = draft.minute or c.minute or 0
    ImGui.SetNextItemWidth(160)
    draft.hour = ImGui.SliderInt("##hour", draft.hour, 0, 23, "%02d h")
    ImGui.SameLine()
    ImGui.SetNextItemWidth(160)
    draft.minute = ImGui.SliderInt("##minute", draft.minute, 0, 59, "%02d min")
    ImGui.SameLine()
    if W.Primary("Set time") then World.SetTime(draft.hour, draft.minute) end
    ImGui.SameLine()
    if ImGui.SmallButton("-1h") then World.SetTime(((c.hour or 0) - 1) % 24, c.minute or 0) end
    ImGui.SameLine()
    if ImGui.SmallButton("+1h") then World.SetTime(((c.hour or 0) + 1) % 24, c.minute or 0) end

    W.Section("Weather")
    local v = Config.data.values
    for i, w in ipairs(World.weathers) do
        if (i - 1) % 5 ~= 0 then ImGui.SameLine() end
        local selected = v.weather == i
        local pressed
        if selected then pressed = W.Primary(w[1] .. "##w", 110) else pressed = W.Button(w[1] .. "##w", 110) end
        if pressed then World.SetWeather(i) end
    end
    if W.Button("Natural cycle", 228) then World.ResetWeather() end
end

return World
