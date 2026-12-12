-- Night City Menu :: Teleport page
-- Saved locations (persisted), back-history, blink forward, vertical nudges and raw coordinates.

local ImGui = require("modules/gui")   -- guarded ImGui: scopes left open by an error get closed
local Core = require("modules/core")
local Config = require("modules/config")
local Theme = require("modules/theme")
local W = require("modules/widgets")

local Teleport = {}
local history = {}           -- positions before each teleport (for "Back")
local MAX_HISTORY = 25
local ui = { name = "", coords = { 0, 0, 0 }, renaming = nil, renameText = "", filter = "" }

local function Here(player)
    local p = player:GetWorldPosition()
    return { x = p.x, y = p.y, z = p.z, yaw = player:GetWorldYaw() }
end

---Teleports the player (or the vehicle they are driving) to pos.
function Teleport.To(pos, label, skipHistory)
    return Core.WithPlayer("Teleport", function(player)
        if not skipHistory then
            table.insert(history, Here(player))
            if #history > MAX_HISTORY then table.remove(history, 1) end
        end
        local target = player
        local vehicle = player:GetMountedVehicle()
        if vehicle then target = vehicle end
        Game.GetTeleportationFacility():Teleport(target, Vector4.new(pos.x, pos.y, pos.z, 1), EulerAngles.new(0, 0, pos.yaw or 0))
        if label then Core.Notify("Teleported: " .. label, "info") end
    end)
end

function Teleport.Back()
    local last = table.remove(history)
    if not last then Core.Notify("No teleport history yet.", "warn") return end
    Teleport.To(last, "previous position", true)
end

function Teleport.Blink(distance)
    Core.WithPlayer("Blink", function(player)
        local p = player:GetWorldPosition()
        local f = player:GetWorldForward()
        Teleport.To({ x = p.x + f.x * distance, y = p.y + f.y * distance, z = p.z + 0.5, yaw = player:GetWorldYaw() })
    end)
end

-- Travel: map pin and "where I look" ------------------------------------------------------------------

local TRAVEL_REASON = "NightCityMenuTravel"
local travel = { pin = nil }
Teleport.travel = travel

local function RememberPin(controller)
    pcall(function()
        local pos = controller.selectedMappin:GetMappin():GetWorldPosition()
        local x, y, z = pos.x, pos.y, pos.z
        if type(x) ~= "number" or type(y) ~= "number" or type(z) ~= "number" then return end
        if x == 0 and y == 0 then return end
        travel.pin = { x = x, y = y, z = z }
    end)
end

---Watches the world map: placing or tracking a pin there remembers where it is.
function Teleport.Init()
    for _, method in ipairs({ "TrackCustomPositionMappin", "TrackMappin" }) do
        ObserveAfter("gameuiWorldMapMenuGameController", method, function(self) RememberPin(self) end)
    end
end

---The player cannot die for `seconds` (a pin can sit above or below the real ground).
local function Protect(player, seconds)
    local id = player:GetEntityID()
    Game.GetGodModeSystem():AddGodMode(id, gameGodModeType.Immortal, TRAVEL_REASON)
    Core.After(seconds, "travel protection", function()
        local p = Core.Player()
        if p then Game.GetGodModeSystem():RemoveGodMode(p:GetEntityID(), gameGodModeType.Immortal, TRAVEL_REASON) end
    end)
end

function Teleport.ToPin()
    local pin = travel.pin
    if not pin then
        Core.Notify("No map pin yet: open the map and place or track a pin, then try again.", "warn")
        return false
    end
    return Core.WithPlayer("Teleport", function(player)
        Protect(player, 10)
        Teleport.To({ x = pin.x, y = pin.y, z = pin.z + 1.5, yaw = player:GetWorldYaw() }, "map pin")
    end)
end

function Teleport.ToLook()
    return Core.WithPlayer("Teleport", function(player)
        local ts = Game.GetTargetingSystem()
        local ok, pos = pcall(function() return ts:GetLookAtPosition(player, true, false) end)
        if not ok then ok, pos = pcall(function() return ts:GetLookAtPosition(player) end) end
        local x, y, z
        if ok and pos ~= nil then
            pcall(function() x, y, z = pos.x, pos.y, pos.z end)
        end
        if type(x) ~= "number" or type(y) ~= "number" or type(z) ~= "number" or (x == 0 and y == 0 and z == 0) then
            Core.Notify("Nothing to land on where you are looking.", "warn")
            return
        end
        local here = player:GetWorldPosition()
        local d = Core.Distance(here, { x = x, y = y, z = z })
        if d < 1.5 then return end
        if d > 1000 then Core.Notify("That is too far away.", "warn") return end
        local k = (d - 1) / d                      -- stop a metre short of the surface
        Teleport.To({ x = here.x + (x - here.x) * k, y = here.y + (y - here.y) * k, z = here.z + (z - here.z) * k + 0.5,
                      yaw = player:GetWorldYaw() }, "where you were looking")
    end)
end

local function DrawTravel()
    W.Section("Travel", travel.pin and string.format("pin at %.0f, %.0f, %.0f", travel.pin.x, travel.pin.y, travel.pin.z) or "no map pin yet")
    if W.Primary("Teleport to map pin") then Core.Defer("teleport to pin", Teleport.ToPin) end
    ImGui.SameLine()
    if W.Button("Teleport to where I look") then Core.Defer("teleport to look", Teleport.ToLook) end
    W.Help("Open the map and place or track a pin; the menu remembers the last one. You cannot die for 10 seconds after a pin teleport, and Back returns you if you land somewhere bad.")
end

function Teleport.Nudge(dz)
    Core.WithPlayer("Nudge", function(player)
        local h = Here(player)
        h.z = h.z + dz
        Teleport.To(h)
    end)
end

function Teleport.SaveHere(name)
    Core.WithPlayer("Save location", function(player)
        local h = Here(player)
        if not name or name == "" then name = string.format("Location %d", #Config.data.locations + 1) end
        h.name = name
        table.insert(Config.data.locations, h)
        Config.Touch()
        Core.Notify("Saved location: " .. name)
    end)
end

-- Drawing ----------------------------------------------------------------------------------------------

local function DrawPosition()
    local pos = Core.cache.pos
    W.Section("Position")
    if pos then
        ImGui.Text(string.format("X %.2f   Y %.2f   Z %.2f   Yaw %.0f°", pos.x, pos.y, pos.z, Core.cache.yaw or 0))
        ImGui.SameLine()
        if ImGui.SmallButton("Copy") and ImGui.SetClipboardText then
            ImGui.SetClipboardText(string.format("%.3f, %.3f, %.3f", pos.x, pos.y, pos.z))
            Core.Notify("Coordinates copied.", "info")
        end
    else
        W.Dim("Unknown (no save loaded)")
    end

    local v = Config.data.values
    if W.Primary("Blink forward", 130) then Teleport.Blink(v.blinkDistance) end
    ImGui.SameLine()
    ImGui.SetNextItemWidth(160)
    local d, used = ImGui.SliderInt("##blink", v.blinkDistance, 2, 200, "%d m")
    if used then v.blinkDistance = d; Config.Touch() end
    ImGui.SameLine()
    if W.Button("Up 10 m") then Teleport.Nudge(10) end
    ImGui.SameLine()
    if W.Button("Down 2 m") then Teleport.Nudge(-2) end

    W.BeginDisabled(#history == 0)   -- the Back button below changes #history; the region remembers its own state
    if W.Button(string.format("Back (%d)", #history), 130) then Teleport.Back() end
    W.EndDisabled()
    W.Tooltip("Return to where you were before the last teleport.")
end

local function DrawCoords()
    W.Section("Go to coordinates")
    local c = ui.coords
    for i, axis in ipairs({ "X", "Y", "Z" }) do
        if i > 1 then ImGui.SameLine() end
        ImGui.SetNextItemWidth(110)
        c[i] = ImGui.InputFloat(axis .. "##coord", c[i], 0, 0, "%.2f")
    end
    ImGui.SameLine()
    if W.Primary("Go##coords") then
        Teleport.To({ x = ui.coords[1], y = ui.coords[2], z = ui.coords[3], yaw = Core.cache.yaw }, "coordinates")
    end
    ImGui.SameLine()
    if ImGui.SmallButton("Use current") and Core.cache.pos then
        ui.coords = { Core.cache.pos.x, Core.cache.pos.y, Core.cache.pos.z }
    end
end

local function DrawSaved(now)
    local locs = Config.data.locations
    W.Section("Saved locations", tostring(#locs))

    ImGui.SetNextItemWidth(240)
    ui.name = ImGui.InputTextWithHint("##locname", "Name (optional)", ui.name, 64)
    ImGui.SameLine()
    if W.Primary("Save current position") then
        Teleport.SaveHere(ui.name)
        ui.name = ""
    end

    if #locs == 0 then
        W.Wrapped("Nothing saved yet. Stand somewhere you like and press \"Save current position\" (or use the hotkey).")
        return
    end

    ImGui.SetNextItemWidth(240)
    ui.filter = ImGui.InputTextWithHint("##locfilter", "Filter...", ui.filter, 64)

    ImGui.BeginChild("##locs", 0, 260, true)
    local filter = string.lower(ui.filter)
    local removeIndex, moveFrom, moveTo = nil, nil, nil
    for i, loc in ipairs(locs) do
        if filter == "" or string.lower(loc.name):find(filter, 1, true) then
            ImGui.PushID(i)
            if W.Primary("Go", 44) then Teleport.To(loc, loc.name) end
            ImGui.SameLine()
            if ui.renaming == i then
                ImGui.SetNextItemWidth(200)
                local text, enter = ImGui.InputText("##rn", ui.renameText, 64, ImGuiInputTextFlags.EnterReturnsTrue)
                ui.renameText = text
                ImGui.SameLine()
                if enter or ImGui.SmallButton("OK") then
                    loc.name = ui.renameText ~= "" and ui.renameText or loc.name
                    ui.renaming = nil
                    Config.Touch()
                end
            else
                ImGui.AlignTextToFramePadding()
                ImGui.Text(loc.name)
                W.Tooltip(string.format("%.1f, %.1f, %.1f", loc.x, loc.y, loc.z))
                if Core.cache.pos then
                    local dx, dy = loc.x - Core.cache.pos.x, loc.y - Core.cache.pos.y
                    ImGui.SameLine()
                    W.Dim(string.format("%.0f m", math.sqrt(dx * dx + dy * dy)))
                end
                ImGui.SameLine()
                if ImGui.SmallButton("Rename") then ui.renaming = i; ui.renameText = loc.name end
            end
            ImGui.SameLine()
            if ImGui.SmallButton("^") and i > 1 then moveFrom, moveTo = i, i - 1 end
            ImGui.SameLine()
            if ImGui.SmallButton("v") and i < #locs then moveFrom, moveTo = i, i + 1 end
            ImGui.SameLine()
            if W.Confirm("del" .. i, "Delete", now) then removeIndex = i end
            ImGui.PopID()
        end
    end
    ImGui.EndChild()

    if moveFrom then
        locs[moveFrom], locs[moveTo] = locs[moveTo], locs[moveFrom]
        Config.Touch()
    end
    if removeIndex then
        local removed = table.remove(locs, removeIndex)
        Config.Touch()
        Core.Notify("Deleted " .. removed.name, "info")
    end
end

function Teleport.Draw(now)
    DrawTravel()
    DrawPosition()
    DrawSaved(now)
    DrawCoords()
    ImGui.Spacing()
    Theme.Text(Theme.current.dim, "Teleporting while driving moves the vehicle with you.")
end

return Teleport
