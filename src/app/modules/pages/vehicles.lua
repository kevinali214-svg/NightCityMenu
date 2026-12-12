-- Night City Menu :: Vehicles page (current vehicle tools, invulnerable vehicles, garage)

local ImGui = require("modules/gui")   -- guarded ImGui: scopes left open by an error get closed
local Core = require("modules/core")
local Features = require("modules/features")
local Theme = require("modules/theme")
local W = require("modules/widgets")

local Vehicles = {}
local REASON = "NightCityMenu"

local function Mounted()
    local player = Core.Player()
    if not player then return nil end
    return player:GetMountedVehicle()
end

-- Invulnerable vehicles ------------------------------------------------------------------------------

local protected = {}   -- EntityIDs we made invulnerable

local function ProtectCurrent()
    local vehicle = Mounted()
    if not vehicle then return end
    local gms = Game.GetGodModeSystem()
    local id = vehicle:GetEntityID()
    if gms:GetGodModeCount(id, gameGodModeType.Invulnerable) > 0 then return end
    gms:AddGodMode(id, gameGodModeType.Invulnerable, REASON)
    table.insert(protected, id)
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
        for _, id in ipairs(protected) do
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
    update = function()
        local v = Mounted()
        if v and v.vehicleComponent then v.vehicleComponent:RepairVehicle() end
    end,
})

-- Actions --------------------------------------------------------------------------------------------

function Vehicles.Repair()
    local v = Mounted()
    if not v then Core.Notify("You are not in a vehicle.", "warn") return end
    Core.Try("Repair", function()
        v.vehicleComponent:RepairVehicle()
        pcall(function() v:DestructionResetGrid() end)
        pcall(function() v:DestructionResetGlass() end)
        Core.Notify("Vehicle repaired.")
    end)
end

function Vehicles.Flip()
    local v = Mounted()
    if not v then Core.Notify("You are not in a vehicle.", "warn") return end
    Core.Try("Flip", function()
        local pos = v:GetWorldPosition()
        local yaw = v:GetWorldYaw()
        Game.GetTeleportationFacility():Teleport(v, Vector4.new(pos.x, pos.y, pos.z + 1.5, 1), EulerAngles.new(0, 0, yaw))
        Core.Notify("Vehicle set upright.")
    end)
end

function Vehicles.Boost(height)
    local v = Mounted()
    if not v then Core.Notify("You are not in a vehicle.", "warn") return end
    Core.Try("Lift", function()
        local pos = v:GetWorldPosition()
        Game.GetTeleportationFacility():Teleport(v, Vector4.new(pos.x, pos.y, pos.z + height, 1), EulerAngles.new(0, 0, v:GetWorldYaw()))
    end)
end

-- Tools for the vehicle you are in ------------------------------------------------------------------

local function OnMounted(label, fn)
    Core.Defer(label, function()
        local v = Mounted()
        if not v then Core.Notify("You are not in a vehicle.", "warn") return end
        local ok, err = pcall(fn, v)
        if ok then
            Core.Notify(label .. ".")
        else
            Core.LogOnce(label .. ": " .. tostring(err))
            Core.Notify(label .. " does not work on this vehicle or game version.", "error")
        end
    end)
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

-- Tools for the vehicle you are looking at ------------------------------------------------------------

local function OnLookedAt(label, fn)
    Core.Defer(label, function()
        local E = require("modules/entities")
        local target = E.LookedAt()
        if not (target and E.IsVehicle(target)) then Core.Notify("Look at a vehicle first.", "warn") return end
        local ok, err = pcall(fn, target, E)
        if ok then
            if err ~= false then Core.Notify(label .. ".") end
        else
            Core.LogOnce(label .. ": " .. tostring(err))
            Core.Notify(label .. " does not work in this game version.", "error")
        end
    end)
end

function Vehicles.ExplodeTarget()
    OnLookedAt("Vehicle blown up", function(v, E) return E.ExplodeVehicle(v) end)
end

function Vehicles.LaunchTarget()
    OnLookedAt("Vehicle launched", function(v)
        local pos = v:GetWorldPosition()
        Game.GetTeleportationFacility():Teleport(v, Vector4.new(pos.x, pos.y, pos.z + 20, 1), EulerAngles.new(0, 0, v:GetWorldYaw()))
    end)
end

function Vehicles.EnterTarget(seat)
    OnLookedAt("Getting in", function(v, E) return E.EnterVehicle(v, seat) end)
end

-- Garage ---------------------------------------------------------------------------------------------

local garage = { list = nil, query = "", filter = 0 }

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
            id = entry.recordID, sid = entry.recordID.value, label = label, kind = kind,
            unlocked = entry.isUnlocked, search = string.lower(label .. " " .. tostring(entry.recordID.value) .. " " .. kind),
        })
    end
    table.sort(out, function(a, b) return a.label < b.label end)
    garage.list = out
end

local function SetUnlocked(entry, on)
    Core.Try("Garage", function()
        Game.GetVehicleSystem():EnablePlayerVehicle(entry.sid, on, false)
        entry.unlocked = on
        Core.Notify((on and "Unlocked " or "Removed ") .. entry.label, on and "ok" or "info")
    end)
end

local function DrawGarage(now)
    W.Section("Garage", "call any vehicle from your phone")
    if not garage.list then
        if W.Primary("Load vehicle list") then Core.Try("Garage", LoadGarage) end
        return
    end

    ImGui.SetNextItemWidth(240)
    local q, ch = ImGui.InputTextWithHint("##vsearch", "Search vehicles...", garage.query, 64)
    if ch then garage.query = q end
    ImGui.SameLine()
    ImGui.SetNextItemWidth(130)
    garage.filter = ImGui.Combo("##vfilter", garage.filter, { "All", "Owned", "Not owned" }, 3)
    ImGui.SameLine()
    if ImGui.SmallButton("Refresh") then Core.Try("Garage", LoadGarage) end
    ImGui.SameLine()
    if W.Confirm("unlockall", "Unlock all", now) then
        Core.Try("Garage", function()
            Game.GetVehicleSystem():EnableAllPlayerVehicles()
            LoadGarage()
            Core.Notify("Every player vehicle unlocked.")
        end)
    end

    local owned = 0
    for _, e in ipairs(garage.list) do if e.unlocked then owned = owned + 1 end end
    W.Dim(string.format("%d / %d owned", owned, #garage.list))

    ImGui.BeginChild("##garage", 0, 300, true)
    local query = string.lower(garage.query)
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
    if W.Primary("Open the vehicle spawner") then
        local Config = require("modules/config")
        Config.data.values.spawnerTab = 2
        Config.data.settings.lastPage = "spawner"
        Config.Touch()
    end
    W.Help("The garage below adds vehicles to the list you call from your phone. The spawner puts one in front of you right now.")
    DrawGarage(now)
end

return Vehicles
