-- Night City Menu :: Vehicles page (current vehicle tools, invulnerable vehicles, garage)

local ImGui = require("modules/gui")   -- guarded ImGui: scopes left open by an error get closed
local Core = require("modules/core")
local Config = require("modules/config")
local Features = require("modules/features")
local Theme = require("modules/theme")
local W = require("modules/widgets")
local E = require("modules/entities")

local Vehicles = {}
local REASON = "NightCityMenuVehicle"  -- own reason: removing it must not touch NPC Control's (entities.lua)

---The vehicle the player sits in, or nil. Toggles pass the player they were given, to skip a second lookup.
local function Mounted(player)
    player = player or Core.Player()
    if not player then return nil end
    local ok, v = pcall(function() return player:GetMountedVehicle() end)
    if ok then return v end
    return nil
end

---Moves a vehicle straight up by `dz` metres, upright and facing the way it faced.
local function Raise(v, dz)
    local pos = v:GetWorldPosition()
    Game.GetTeleportationFacility():Teleport(v, Vector4.new(pos.x, pos.y, pos.z + dz, 1), EulerAngles.new(0, 0, v:GetWorldYaw()))
end

-- Invulnerable vehicles ------------------------------------------------------------------------------

local protected = {}   -- [E.Key] = EntityID of every vehicle we made invulnerable; keyed, so one vehicle is listed once

local function ProtectCurrent()
    local vehicle = Mounted()
    if not vehicle then return end
    local gms = Game.GetGodModeSystem()
    local id = vehicle:GetEntityID()
    local key = E.Key(id)
    -- Only our own entry counts: another one (NPC Control, a quest) can be removed while this is still on.
    if protected[key] then return end
    gms:AddGodMode(id, gameGodModeType.Invulnerable, REASON)
    protected[key] = id
end

Features.Define({
    id = "vehgod", page = "vehicles", group = "Driving",
    name = "Invulnerable vehicles",
    desc = "Every vehicle you get into becomes indestructible until this is turned off.",
    init = function()
        ObserveAfter("PlayerPuppet", "OnMountingEvent", function()
            if Features.byId.vehgod.enabled then pcall(ProtectCurrent) end
        end)
    end,
    session = function() protected = {} end,
    enable = function() ProtectCurrent() end,
    disable = function()
        local gms = Game.GetGodModeSystem()
        for _, id in pairs(protected) do
            pcall(function() gms:RemoveGodMode(id, gameGodModeType.Invulnerable, REASON) end)
        end
        protected = {}
    end,
})

Features.Define({
    id = "autorepair", page = "vehicles", group = "Driving",
    name = "Auto-repair",
    desc = "Keeps the vehicle you are driving repaired (checked every 2 seconds).",
    tick = 2,
    update = function(player)
        local v = Mounted(player)
        if v and v.vehicleComponent then v.vehicleComponent:RepairVehicle() end
    end,
})

-- Infinite vehicle missiles: the launcher's charges are a stat pool, refilled the way the player's own
-- charges are. Which entity holds the pool is not known for sure, so both the player and the vehicle are
-- looked at, and only one that has the pool is refilled. The mounted machine guns keep a separate counter
-- in the game's native code that scripts cannot reach, so they are not covered.

local function KeepPoolFull(sps, pool, id, player)
    local okAdded, added = pcall(function() return sps:IsStatPoolAdded(id, pool) end)
    if not (okAdded and added == true) then return end      -- only an entity known to have the pool
    local value = sps:GetStatPoolValue(id, pool, true)
    if type(value) == "number" and value < 100 then sps:RequestSettingStatPoolMaxValue(id, pool, player) end
end

Features.Define({
    id = "vehmissiles", page = "vehicles", group = "Driving",
    name = "Infinite vehicle missiles",
    desc = "The missile launcher of an armed vehicle you drive never runs out. Mounted machine guns are not covered.",
    enable = function()
        if gamedataStatPoolType.VehicleMissileLauncherCharges == nil then error("no vehicle missile charges in this game version") end
    end,
    tick = 0.25,
    update = function(player)
        local v = Mounted(player)
        if not v then return end
        local sps = Game.GetStatPoolsSystem()
        local pool = gamedataStatPoolType.VehicleMissileLauncherCharges
        Core.TryQuiet("vehicle missiles (player)", KeepPoolFull, sps, pool, player:GetEntityID(), player)
        Core.TryQuiet("vehicle missiles (vehicle)", KeepPoolFull, sps, pool, v:GetEntityID(), player)
    end,
})

-- Vehicle light colour -------------------------------------------------------------------------------
-- Every vehicle whose lights were recoloured is remembered by ID, so switching off puts the game's own
-- colour back on all of them, also on the ones the player has left.

-- touched: [E.Key] = EntityID of every vehicle recoloured. key/r/g/b: what was put on last, and when.
local lights = { touched = {}, key = nil, r = nil, g = nil, b = nil, appliedAt = -math.huge }
Vehicles.lights = lights

local function ForgetLights()
    lights.touched, lights.key, lights.appliedAt = {}, nil, -math.huge
end

local function LightController(v)
    -- The component's controller field reads as nil from Lua; the getters return it.
    local okComp, comp = pcall(function() return v:GetVehicleComponent() end)
    if not okComp or not comp then comp = v.vehicleComponent end
    local okCtl, controller = pcall(function() return comp:GetVehicleController() end)
    if not okCtl or not controller then controller = comp and comp.vehicleController end
    if not controller then error("vehicle has no light controller") end
    return controller
end

local function SetLightColor(v, r, g, b)
    local controller = LightController(v)
    local color = Color.new()
    color.Red, color.Green, color.Blue, color.Alpha = r, g, b, 255
    if not pcall(function() controller:SetLightColor(vehicleELightType.Default, color, 0) end) then
        controller:SetLightColor(vehicleELightType.Default, color)
    end
end

local function ResetLightColor(v)
    local controller = LightController(v)
    if not pcall(function() controller:ResetLightColor(vehicleELightType.Default, 0) end) then
        controller:ResetLightColor(vehicleELightType.Default)
    end
end

---Hue 0..1 to a fully saturated colour, 0..255 per channel.
function Vehicles.Hue(h)
    h = (h % 1) * 6
    local i = math.floor(h)
    local f = h - i
    local q, t = 1 - f, f
    local r, g, b
    if i == 0 then r, g, b = 1, t, 0
    elseif i == 1 then r, g, b = q, 1, 0
    elseif i == 2 then r, g, b = 0, 1, t
    elseif i == 3 then r, g, b = 0, q, 1
    elseif i == 4 then r, g, b = t, 0, 1
    else r, g, b = 1, 0, q end
    return math.floor(r * 255 + 0.5), math.floor(g * 255 + 0.5), math.floor(b * 255 + 0.5)
end

local function WantedColor()
    local v = Config.data.values
    if v.vehLightRainbow then
        return Vehicles.Hue(Core.time / math.max(1, v.vehLightCycle))
    end
    local function c(x) return math.floor(Core.Clamp(tonumber(x) or 0, 0, 1) * 255 + 0.5) end
    return c(v.vehLightR), c(v.vehLightG), c(v.vehLightB)
end

local function ResetAllLights()
    local done = {}
    -- The vehicle the player sits in is reset directly; the others only if the game still has them loaded.
    local current = Mounted()
    if current then
        local key = E.Key(current:GetEntityID())
        if lights.touched[key] then
            Core.TryQuiet("reset vehicle lights", ResetLightColor, current)
            done[key] = true
        end
    end
    for key, id in pairs(lights.touched) do
        if not done[key] then
            local v = E.Resolve(id)
            if v then Core.TryQuiet("reset vehicle lights", ResetLightColor, v) end
        end
    end
    ForgetLights()
end

local vehLights = Features.Define({
    id = "vehlights", page = "vehicles", group = "Lights",
    name = "Vehicle light colour",
    desc = "Recolours the lights of the vehicle you are in, with a fixed colour or a rainbow. Switching off puts the normal colour back.",
    session = ForgetLights,
    disable = ResetAllLights,
    tick = 0.05,
    update = function(player)
        local v = Mounted(player)
        if not v then return end
        local id = v:GetEntityID()
        local key = E.Key(id)
        local r, g, b = WantedColor()
        local same = lights.key == key and lights.r == r and lights.g == g and lights.b == b
        -- A fixed colour is put on again now and then, in case the game reset it (headlights switched, damage).
        if same and Core.time - lights.appliedAt < 1 then return end
        lights.touched[key] = id
        SetLightColor(v, r, g, b)
        lights.key, lights.r, lights.g, lights.b, lights.appliedAt = key, r, g, b, Core.time
    end,
})

vehLights.draw = function()
    local v = Config.data.values
    local on, clicked = ImGui.Checkbox("Rainbow##vehlights", v.vehLightRainbow == true)
    if clicked and type(on) == "boolean" then v.vehLightRainbow = on; Config.Touch() end
    if v.vehLightRainbow then
        ImGui.SetNextItemWidth(220)
        local s, used = ImGui.SliderFloat("Cycle##vehlights", v.vehLightCycle, 1, 30, "%.0f s")
        if used and type(s) == "number" then v.vehLightCycle = s; Config.Touch() end
    elseif ImGui.ColorEdit3 then
        ImGui.SetNextItemWidth(220)
        local col, used = ImGui.ColorEdit3("Colour##vehlights", { v.vehLightR, v.vehLightG, v.vehLightB })
        if used and type(col) == "table" and type(col[1]) == "number" and type(col[2]) == "number" and type(col[3]) == "number" then
            v.vehLightR, v.vehLightG, v.vehLightB = col[1], col[2], col[3]
            Config.Touch()
        end
    else
        for _, ch in ipairs({ { "Red", "vehLightR" }, { "Green", "vehLightG" }, { "Blue", "vehLightB" } }) do
            ImGui.SetNextItemWidth(220)
            local x, used = ImGui.SliderFloat(ch[1] .. "##vehlights", v[ch[2]], 0, 1, "%.2f")
            if used and type(x) == "number" then v[ch[2]] = x; Config.Touch() end
        end
    end
    W.Help("Applies to the vehicle you are in. Vehicles you leave keep the colour until this is switched off.")
end

-- Actions --------------------------------------------------------------------------------------------

-- These are reached from buttons, home tiles and hotkeys; all of them act on the next game update.
function Vehicles.Repair()
    Core.Defer("Repair", function()
        local v = Mounted()
        if not v then Core.Notify("You are not in a vehicle.", "warn") return end
        v.vehicleComponent:RepairVehicle()
        pcall(function() v:DestructionResetGrid() end)
        pcall(function() v:DestructionResetGlass() end)
        Core.Notify("Vehicle repaired.")
    end)
end

function Vehicles.Flip()
    Core.Defer("Flip", function()
        local v = Mounted()
        if not v then Core.Notify("You are not in a vehicle.", "warn") return end
        Raise(v, 1.5)
        Core.Notify("Vehicle set upright.")
    end)
end

function Vehicles.Boost(height)
    Core.Defer("Lift", function()
        local v = Mounted()
        if not v then Core.Notify("You are not in a vehicle.", "warn") return end
        Raise(v, height)
    end)
end

-- The tools below pick their vehicle on the next game update, run fn(vehicle) there and report the result.
-- fn returning false means it already told the player why nothing happened.

local function LookedAtVehicle()
    local target = E.LookedAt()
    if target and E.IsVehicle(target) then return target end
    return nil
end

local function MountedOrLookedAt()
    return Mounted() or LookedAtVehicle()
end

local function Act(label, find, missing, unsupported, fn)
    Core.Defer(label, function()
        local v = find()
        if not v then Core.Notify(missing, "warn") return end
        local ok, result = pcall(fn, v)
        if ok then
            if result ~= false then Core.Notify(label .. ".") end
        else
            Core.LogOnce(label .. ": " .. tostring(result))
            Core.Notify(label .. unsupported, "error")
        end
    end)
end

-- Tools for the vehicle you are in ------------------------------------------------------------------

local function OnMounted(label, fn)
    Act(label, Mounted, "You are not in a vehicle.", " does not work on this vehicle or game version.", fn)
end

function Vehicles.Engine(on)
    OnMounted(on and "Engine on" or "Engine off", function(v) v:TurnEngineOn(on) end)
end

function Vehicles.Brake()
    OnMounted("Brakes held for 3 s", function(v) v:ForceBrakesFor(3.0) end)
end

function Vehicles.Sirens(on)
    OnMounted(on and "Sirens on" or "Sirens off", function(v) v.vehicleComponent:ToggleSiren(on, on) end)
end

-- Doors, windows, lights, horn and radio: the vehicle you are in, or else the one you look at --------

local function OnVehicle(label, fn)
    Act(label, MountedOrLookedAt, "Get in a vehicle or look at one first.", " does not work on this vehicle or game version.", fn)
end

function Vehicles.Doors(open)
    OnVehicle(open and "Doors opened" or "Doors closed", function(v)
        local ps = v:GetVehiclePS()
        if open then ps:OpenAllVehDoors(false) else ps:CloseAllVehDoors(false) end
    end)
end

function Vehicles.Windows(open)
    OnVehicle(open and "Windows opened" or "Windows closed", function(v)
        local ps = v:GetVehiclePS()
        if open then ps:OpenAllVehWindows() else ps:CloseAllVehWindows() end
    end)
end

function Vehicles.Lights(on)
    OnVehicle(on and "Lights on" or "Lights off", function(v) v:GetAccessoryController():ToggleLights(on) end)
end

local function SetHorn(v, on)
    if pcall(function() v:ToggleHorn(on) end) then return true end
    return pcall(function() v.vehicleComponent:ToggleVehicleHorn(on, false) end)
end

function Vehicles.Horn()
    OnVehicle("Horn", function(v)
        if not SetHorn(v, true) then error("no horn function") end
        local id = v:GetEntityID()
        Core.After(1.5, "horn off", function()
            local again = E.Resolve(id)
            if again then SetHorn(again, false) end
        end)
    end)
end

-- The game's radio stations, in the order of its own station list (index 0 first).
Vehicles.STATIONS = {
    "Aggro industrial", "Electro industrial", "Hip-hop", "Aggro techno", "Downtempo", "Attitude rock", "Pop",
    "Latino", "Metal", "Minimal techno", "Jazz", "Growl FM", "Dark Star", "Impulse FM", "Edgerunners",
}

function Vehicles.Radio(on)
    OnVehicle(on and "Radio on" or "Radio off", function(v) v:ToggleRadioReceiver(on) end)
end

function Vehicles.NextStation()
    OnVehicle("Next station", function(v)
        v:ToggleRadioReceiver(true)
        v:NextRadioReceiverStation()
    end)
end

function Vehicles.Station(index)
    local name = Vehicles.STATIONS[index]
    if not name then return end
    OnVehicle("Radio: " .. name, function(v)
        v:ToggleRadioReceiver(true)
        v:SetRadioReceiverStation(index - 1)
    end)
end

-- Tools for the vehicle you are looking at ------------------------------------------------------------

local function OnLookedAt(label, fn)
    Act(label, LookedAtVehicle, "Look at a vehicle first.", " does not work in this game version.", fn)
end

function Vehicles.ExplodeTarget()
    OnLookedAt("Vehicle blown up", E.ExplodeVehicle)
end

function Vehicles.LaunchTarget()
    OnLookedAt("Vehicle launched", function(v) Raise(v, 20) end)
end

function Vehicles.EnterTarget(seat)
    OnLookedAt("Getting in", function(v) return E.EnterVehicle(v, seat) end)
end

-- Garage ---------------------------------------------------------------------------------------------

-- needle: the search text in lower case, kept with the query so it is not lowered again on every frame.
-- owned: how many entries are unlocked, counted again whenever the list or an entry changes (not on every frame).
local garage = { list = nil, query = "", needle = "", filter = 0, owned = 0 }
-- Another save owns different vehicles.
Core.OnSessionStart(function() garage.list = nil end)

local function CountOwned()
    local owned = 0
    for _, e in ipairs(garage.list or {}) do if e.unlocked then owned = owned + 1 end end
    garage.owned = owned
end

local function LoadGarage()
    local vs = Game.GetVehicleSystem()
    local out = {}
    for _, entry in ipairs(vs:GetPlayerVehicles()) do
        local name, maker, kind = "?", "", ""
        pcall(function()
            local rec = TweakDB:GetRecord(entry.recordID)
            name = Game.GetLocalizedTextByKey(rec:DisplayName())
            maker = rec:Manufacturer():EnumName()
            kind = rec:Type():EnumName()
        end)
        local label = (maker ~= "" and (maker .. " ") or "") .. (name ~= "" and name or tostring(entry.recordID.value))
        table.insert(out, {
            sid = entry.recordID.value, label = label, kind = kind,
            unlocked = entry.isUnlocked, search = string.lower(label .. " " .. tostring(entry.recordID.value) .. " " .. kind),
        })
    end
    table.sort(out, function(a, b) return a.label < b.label end)
    garage.list = out
    CountOwned()
end

local function SetUnlocked(entry, on)
    Core.Defer("Garage", function()
        Game.GetVehicleSystem():EnablePlayerVehicle(entry.sid, on, false)
        entry.unlocked = on
        CountOwned()
        Core.Notify((on and "Unlocked " or "Removed ") .. entry.label, on and "ok" or "info")
    end)
end

local FILTERS = { "All", "Owned", "Not owned" }

local function DrawGarage(now)
    W.Section("Garage", "call any vehicle from your phone")
    if not garage.list then
        if W.Primary("Load vehicle list") then Core.Defer("Garage", LoadGarage) end
        return
    end

    ImGui.SetNextItemWidth(240)
    local q, ch = ImGui.InputTextWithHint("##vsearch", "Search vehicles...", garage.query, 64)
    if ch and type(q) == "string" then garage.query, garage.needle = q, string.lower(q) end
    ImGui.SameLine()
    ImGui.SetNextItemWidth(130)
    local f, fch = ImGui.Combo("##vfilter", garage.filter, FILTERS, #FILTERS)
    if fch and type(f) == "number" then garage.filter = f end
    ImGui.SameLine()
    if ImGui.SmallButton("Refresh") then Core.Defer("Garage", LoadGarage) end
    ImGui.SameLine()
    if W.Confirm("unlockall", "Unlock all", now) then
        Core.Defer("Garage", function()
            Game.GetVehicleSystem():EnableAllPlayerVehicles()
            LoadGarage()
            Core.Notify("Every player vehicle unlocked.")
        end)
    end

    W.Dim(string.format("%d / %d owned", garage.owned, #garage.list))

    ImGui.BeginChild("##garage", 0, 300, true)
    local query = garage.needle
    for i, e in ipairs(garage.list) do
        local show = (query == "" or e.search:find(query, 1, true))
            and (garage.filter == 0 or (garage.filter == 1 and e.unlocked) or (garage.filter == 2 and not e.unlocked))
        if show then
            ImGui.PushID(i)
            local v, pressed = W.Switch("veh" .. i, e.unlocked)
            if pressed then SetUnlocked(e, v) end
            ImGui.SameLine()
            ImGui.AlignTextToFramePadding()
            if e.unlocked then Theme.Text(Theme.current.text, e.label) else W.Dim(e.label) end
            if e.kind ~= "" then
                ImGui.SameLine()
                W.Dim("· " .. e.kind)
            end
            W.Tooltip(tostring(e.sid))
            ImGui.PopID()
        end
    end
    ImGui.EndChild()
end

function Vehicles.Draw(now)
    W.Section("Current vehicle", Core.cache.inVehicle and "in vehicle" or "on foot")
    W.BeginDisabled(not Core.cache.inVehicle)
    if W.Primary("Repair", 110) then Vehicles.Repair() end
    ImGui.SameLine()
    if W.Button("Flip upright", 120) then Vehicles.Flip() end
    ImGui.SameLine()
    if W.Button("Lift +5 m", 100) then Vehicles.Boost(5) end
    if W.Button("Engine on", 110) then Vehicles.Engine(true) end
    ImGui.SameLine()
    if W.Button("Engine off", 110) then Vehicles.Engine(false) end
    ImGui.SameLine()
    if W.Button("Brake", 80) then Vehicles.Brake() end
    ImGui.SameLine()
    if W.Button("Sirens on", 100) then Vehicles.Sirens(true) end
    ImGui.SameLine()
    if W.Button("Sirens off", 100) then Vehicles.Sirens(false) end
    W.EndDisabled()

    W.Section("Doors, lights & radio", "the vehicle you are in, or the one you look at")
    if W.Button("Open doors", 110) then Vehicles.Doors(true) end
    ImGui.SameLine()
    if W.Button("Close doors", 110) then Vehicles.Doors(false) end
    ImGui.SameLine()
    if W.Button("Windows down", 120) then Vehicles.Windows(true) end
    ImGui.SameLine()
    if W.Button("Windows up", 110) then Vehicles.Windows(false) end
    if W.Button("Lights on", 110) then Vehicles.Lights(true) end
    ImGui.SameLine()
    if W.Button("Lights off", 110) then Vehicles.Lights(false) end
    ImGui.SameLine()
    if W.Button("Horn", 80) then Vehicles.Horn() end
    if W.Button("Radio on", 110) then Vehicles.Radio(true) end
    ImGui.SameLine()
    if W.Button("Radio off", 110) then Vehicles.Radio(false) end
    ImGui.SameLine()
    if W.Button("Next station", 120) then Vehicles.NextStation() end
    ImGui.SameLine()
    ImGui.SetNextItemWidth(240)
    local values = Config.data.values
    local station, picked = ImGui.Combo("##station", (values.radioStation or 1) - 1, Vehicles.STATIONS, #Vehicles.STATIONS)
    if picked and type(station) == "number" then
        values.radioStation = station + 1
        Config.Touch()
        Vehicles.Station(station + 1)
    end
    W.Help("Picking a station switches the radio on and tunes it. Motorbikes have no doors or windows to open.")

    W.Section("Any vehicle", "take the one in front of you")
    if W.Primary("Drive it", 110) then Vehicles.EnterTarget(nil) end
    ImGui.SameLine()
    if W.Button("Ride as passenger", 150) then Vehicles.EnterTarget("seat_front_right") end
    ImGui.SameLine()
    if W.Button("Launch it", 100) then Vehicles.LaunchTarget() end
    ImGui.SameLine()
    if W.Confirm("explodeveh", "Blow it up", now, 110) then Vehicles.ExplodeTarget() end
    W.Help("These act on the vehicle under your crosshair, locked or not. Sirens only exist on police vehicles.")

    W.Section("Spawn a vehicle", "any vehicle in the game, including modded ones")
    if W.Primary("Browse vehicles in the Armory") then
        -- Found by its id, so a reordered Armory still opens on vehicles. Required here: the Armory loads
        -- most of the item pages, which this page does not otherwise need.
        local tab = 4
        for i, def in ipairs(require("modules/pages/armory").TABS) do
            if def.id == "vehicles" then tab = i break end
        end
        Config.data.values.armoryTab = tab
        Config.data.settings.lastPage = "armory"
        Config.Touch()
    end
    W.Help("The Armory lists every vehicle with its picture and numbers and puts one in front of you right now. "
        .. "The garage below adds vehicles to the list you call from your phone.")
    DrawGarage(now)
end

return Vehicles
