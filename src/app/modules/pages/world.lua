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
    hold = true,            -- also bindable as a key to hold
    name = "Slow motion",
    desc = "Slows down the whole world (bullet-time). Use the slider to set the speed.",
    enable = function()
        local stop = Features.byId.stoptime
        if stop and stop.enabled then Features.Set(stop, false, true) end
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

local AIM_DILATION = "NightCityMenuAim"
local aimSlow = { on = false }
World.aimSlow = aimSlow

local function AimSlowOff()
    if not aimSlow.on then return end
    aimSlow.on = false
    pcall(function() Game.GetTimeSystem():UnsetTimeDilation(AIM_DILATION) end)
end

local aimSlowFeature = Features.Define({
    id = "aimslow", page = "world", group = "Time",
    name = "Bullet time while aiming",
    desc = "The world slows down for as long as you aim down sights, and runs normally again when you stop.",
    disable = AimSlowOff,
    session = function() aimSlow.on = false end,
    update = function(player)
        local aiming = Core.IsAiming(player) and not Core.cache.inVehicle
        if aiming and not aimSlow.on then
            aimSlow.on = true
            Game.GetTimeSystem():SetTimeDilation(AIM_DILATION, Config.data.values.aimTimeScale)
        elseif not aiming then
            AimSlowOff()
        end
    end,
})
aimSlowFeature.draw = function()
    ImGui.SetNextItemWidth(240)
    local v, used = ImGui.SliderFloat("World speed##aimslow", Config.data.values.aimTimeScale, 0.05, 0.95, "%.2fx")
    if used and type(v) == "number" then Config.data.values.aimTimeScale = v; Config.Touch() end
    W.Help("You slow down with the world, as with Slow motion. The speed is picked up the next time you start aiming.")
end

local LAST_DILATION = "NightCityMenuLastStand"
local lastStand = { on = false }
World.lastStand = lastStand

local function LastStandOff()
    if not lastStand.on then return end
    lastStand.on = false
    pcall(function() Game.GetTimeSystem():UnsetTimeDilation(LAST_DILATION) end)
end

local lastStandFeature = Features.Define({
    id = "laststand", page = "player", group = "Survival",
    name = "Last stand",
    desc = "When your health runs low the world drops into slow motion, giving you time to get out or fight back.",
    disable = LastStandOff,
    session = function() lastStand.on = false end,
    tick = 0.1,
    update = function(player)
        local pct = Game.GetStatPoolsSystem():GetStatPoolValue(player:GetEntityID(), gamedataStatPoolType.Health, true)
        if type(pct) ~= "number" then return end
        local at = Config.data.values.lastStandAt
        if pct > 0 and pct < at then
            if not lastStand.on then
                lastStand.on = true
                Game.GetTimeSystem():SetTimeDilation(LAST_DILATION, Config.data.values.lastStandScale)
            end
        elseif pct <= 0 or pct >= at + 5 then      -- a little above the line, so it does not flicker around it
            LastStandOff()
        end
    end,
})
lastStandFeature.draw = function()
    local values = Config.data.values
    ImGui.SetNextItemWidth(220)
    local v, used = ImGui.SliderInt("Below##laststand", values.lastStandAt, 5, 90, "%d%% health")
    if used and type(v) == "number" then values.lastStandAt = v; Config.Touch() end
    ImGui.SetNextItemWidth(220)
    local s, moved = ImGui.SliderFloat("World speed##laststand", values.lastStandScale, 0.05, 0.95, "%.2fx")
    if moved and type(s) == "number" then values.lastStandScale = s; Config.Touch() end
end

local STOP = "NightCityMenuStop"
Features.Define({
    id = "stoptime", page = "world", group = "Time",
    hold = true,            -- also bindable as a key to hold
    name = "Stop time",
    desc = "Everyone and everything freezes in place while you keep moving. Bullets hang in the air until time runs again.",
    enable = function()
        if slowmo.enabled then Features.Set(slowmo, false, true) end
        local ts = Game.GetTimeSystem()
        ts:SetIgnoreTimeDilationOnLocalPlayerZero(true)
        ts:SetTimeDilation(STOP, 0.0000000000001)
    end,
    disable = function()
        local ts = Game.GetTimeSystem()
        pcall(function() ts:UnsetTimeDilation(STOP) end)
        pcall(function() ts:SetIgnoreTimeDilationOnLocalPlayerZero(false) end)
    end,
})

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
        -- Lock weather would put the old weather straight back.
        if Features.byId.lockweather and Features.byId.lockweather.enabled then Features.Set("lockweather", false, true) end
        Game.GetWeatherSystem():ResetWeather(true)
        World.natural = true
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

-- Saving ---------------------------------------------------------------------------------------------

local autosave = { nextAt = nil }
World.autosave = autosave

local function AutosaveSeconds() return Config.data.values.autosaveMinutes * 60 end

local autosaveFeature = Features.Define({
    id = "autosave", page = "world", group = "Saving",
    name = "Autosave timer",
    desc = "Makes a quick save every few minutes, on top of the game's own autosaves.",
    enable = function() autosave.nextAt = Core.time + AutosaveSeconds() end,
    session = function() autosave.nextAt = Core.time + AutosaveSeconds() end,
    tick = 1,
    update = function()
        if Core.cache.paused then return end
        if not autosave.nextAt then autosave.nextAt = Core.time + AutosaveSeconds() end
        -- A shorter interval chosen on the slider counts from now, not from the old, later time.
        autosave.nextAt = math.min(autosave.nextAt, Core.time + AutosaveSeconds())
        if Core.time < autosave.nextAt then return end
        local result = require("modules/pages/player").TrySave()
        if result == "ok" then
            autosave.nextAt = Core.time + AutosaveSeconds()
            Core.Notify("Autosaved.", "info")
        elseif result == "locked" then
            autosave.nextAt = Core.time + 30          -- in combat, a cutscene or a menu: try again shortly
        else
            Core.Defer("autosave off", function() Features.Set("autosave", false, true) end)
            Core.Notify("Autosave switched off: quick saving does not work in this game version.", "error")
        end
    end,
})

autosaveFeature.draw = function()
    local values = Config.data.values
    ImGui.SetNextItemWidth(220)
    local v, used = ImGui.SliderInt("Every##autosave", values.autosaveMinutes, 2, 60, "%d min")
    if used and type(v) == "number" then values.autosaveMinutes = v; Config.Touch() end
    if autosave.nextAt then
        local left = math.max(0, autosave.nextAt - Core.time)
        W.Dim(string.format("Next save in %d:%02d", math.floor(left / 60), math.floor(left % 60)))
    end
    W.Help("Uses the game's quick save slot. When the game does not allow saving (combat, cutscenes) it waits and tries again every 30 seconds.")
end

local randomWeather = { nextAt = nil }
World.randomWeather = randomWeather

---A weather other than the current one.
function World.PickWeather(current, roll)
    local n = #World.weathers
    if n < 2 then return 1 end
    local pick = 1 + math.floor((roll or math.random()) * (n - 1)) % (n - 1)
    if type(current) == "number" and pick >= current then pick = pick + 1 end
    return pick
end

local randomWeatherFeature = Features.Define({
    id = "randomweather", page = "world", group = "Weather",
    name = "Random weather",
    desc = "Changes to a different weather every few minutes.",
    enable = function() randomWeather.nextAt = Core.time end,       -- the first change comes straight away
    session = function() randomWeather.nextAt = Core.time + Config.data.values.weatherMinutes * 60 end,
    tick = 1,
    update = function()
        if Core.cache.paused then return end
        local every = Config.data.values.weatherMinutes * 60
        randomWeather.nextAt = math.min(randomWeather.nextAt or Core.time, Core.time + every)
        if Core.time < randomWeather.nextAt then return end
        randomWeather.nextAt = Core.time + every
        World.natural = false
        World.SetWeather(World.PickWeather(Config.data.values.weather))
    end,
})
randomWeatherFeature.draw = function()
    local values = Config.data.values
    ImGui.SetNextItemWidth(220)
    local v, used = ImGui.SliderInt("Every##randomweather", values.weatherMinutes, 1, 60, "%d min")
    if used and type(v) == "number" then values.weatherMinutes = v; Config.Touch() end
end

-- Chaos ----------------------------------------------------------------------------------------------

local CHAOS_RADIUS = 30

local CHAOS = {
    riot = { "Riot", function(E, player)
        local npcs = {}
        for _, npc in ipairs(E.NPCsAround(CHAOS_RADIUS, 30)) do
            if not E.EntryFor(npc) then npcs[#npcs + 1] = npc end
        end
        local links = 0
        for i, a in ipairs(npcs) do
            for j, b in ipairs(npcs) do
                if i ~= j and pcall(function()
                    a:GetAttitudeAgent():SetAttitudeTowards(b:GetAttitudeAgent(), EAIAttitude.AIA_Hostile)
                end) then links = links + 1 end
            end
        end
        return #npcs, links > 0
    end },
    knockdown = { "Mass knockdown", function(E, player)
        local n = 0
        for _, npc in ipairs(E.NPCsAround(CHAOS_RADIUS, 40)) do
            if not E.EntryFor(npc) and pcall(function()
                Game.GetStatusEffectSystem():ApplyStatusEffect(npc:GetEntityID(), TweakDBID.new("BaseStatusEffect.Knockdown"),
                    player:GetRecordID(), player:GetEntityID())
            end) then n = n + 1 end
        end
        return n, n > 0
    end },
    purge = { "Purge", function(E)
        local n = 0
        for _, npc in ipairs(E.NPCsAround(CHAOS_RADIUS, 40)) do
            if not E.EntryFor(npc) and pcall(E.SetAttitude, npc, "hostile") then n = n + 1 end
        end
        return n, n > 0
    end },
    vehicles = { "Blow up vehicles", function(E)
        local n = 0
        for _, vehicle in ipairs(E.VehiclesAround(CHAOS_RADIUS + 10, 15)) do
            if pcall(E.ExplodeVehicle, vehicle) then n = n + 1 end
        end
        return n, n > 0
    end },
}
local CHAOS_ORDER = { "riot", "knockdown", "purge", "vehicles" }

---Runs a chaos action on the next game update. NPCs and vehicles you spawned are left out.
function World.Chaos(id)
    local action = CHAOS[id]
    if not action then return end
    Core.Defer("chaos " .. id, function()
        local player = Core.Player()
        if not player then Core.Notify("Load a save first.", "warn") return end
        local E = require("modules/entities")
        local ok, count, worked = pcall(action[2], E, player)
        if not ok then
            Core.LogOnce("chaos " .. id .. ": " .. tostring(count))
            Core.Notify(action[1] .. " does not work in this game version.", "error")
        elseif not worked then
            Core.Notify(action[1] .. ": nobody and nothing in range.", "info")
        else
            Core.Notify(string.format("%s: %d affected", action[1], count))
        end
    end)
end

local function DrawChaos(now)
    W.Section("Chaos", "everyone and everything within " .. CHAOS_RADIUS .. " m")
    for i, id in ipairs(CHAOS_ORDER) do
        if i > 1 then ImGui.SameLine() end
        if W.Confirm("chaos" .. id, CHAOS[id][1], now, 150) then World.Chaos(id) end
    end
    W.Help("Riot turns nearby NPCs against each other; armed NPCs fight, ordinary passers-by mostly run. Purge turns them all against you. NPCs and vehicles you spawned are left out.")
end

-- Drawing --------------------------------------------------------------------------------------------

local draft = { hour = nil, minute = nil }

-- Buttons are pressed while the overlay is being drawn; the game is changed on its next update instead.
local function SetTimeLater(hour, minute)
    Core.Defer("time", function() World.SetTime(hour, minute) end)
end

function World.DrawActions(now)
    local c = Core.cache
    W.Section("Clock", string.format("%02d:%02d", c.hour or 0, c.minute or 0))

    local presets = { { "Dawn", 6, 0 }, { "Noon", 12, 0 }, { "Golden hour", 18, 30 }, { "Dusk", 20, 0 }, { "Midnight", 0, 0 } }
    for i, p in ipairs(presets) do
        if i > 1 then ImGui.SameLine() end
        if W.Button(p[1]) then SetTimeLater(p[2], p[3]) end
    end

    draft.hour = draft.hour or (c.valid and c.hour) or 12
    draft.minute = draft.minute or (c.valid and c.minute) or 0
    ImGui.SetNextItemWidth(160)
    draft.hour = ImGui.SliderInt("##hour", draft.hour, 0, 23, "%02d h")
    ImGui.SameLine()
    ImGui.SetNextItemWidth(160)
    draft.minute = ImGui.SliderInt("##minute", draft.minute, 0, 59, "%02d min")
    ImGui.SameLine()
    if W.Primary("Set time") then SetTimeLater(draft.hour, draft.minute) end
    ImGui.SameLine()
    if ImGui.SmallButton("-1h") then SetTimeLater(((c.hour or 0) - 1) % 24, c.minute or 0) end
    ImGui.SameLine()
    if ImGui.SmallButton("+1h") then SetTimeLater(((c.hour or 0) + 1) % 24, c.minute or 0) end
    ImGui.SameLine()
    if ImGui.SmallButton("+6h") then SetTimeLater(((c.hour or 0) + 6) % 24, c.minute or 0) end
    ImGui.SameLine()
    if ImGui.SmallButton("+12h") then SetTimeLater(((c.hour or 0) + 12) % 24, c.minute or 0) end

    W.Section("Set the weather")
    local v = Config.data.values
    for i, w in ipairs(World.weathers) do
        if (i - 1) % 5 ~= 0 then ImGui.SameLine() end
        local selected = v.weather == i and not World.natural
        local pressed
        if selected then pressed = W.Primary(w[1] .. "##w", 110) else pressed = W.Button(w[1] .. "##w", 110) end
        if pressed then World.natural = false; Core.Defer("weather", function() World.SetWeather(i) end) end
    end
    if W.Button("Natural cycle", 228) then Core.Defer("weather", World.ResetWeather) end
    DrawChaos(now or Core.time)
end

return World
