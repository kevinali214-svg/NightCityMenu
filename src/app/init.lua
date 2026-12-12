-- ============================================================================================
--  NIGHT CITY MENU  ·  a trainer / mod menu for Cyberpunk 2077 (Cyber Engine Tweaks)
--  Opens together with the CET overlay. Every toggle and quick action can be bound to a key
--  in CET -> Bindings.
-- ============================================================================================

local Core = require("modules/core")
local Config = require("modules/config")
local Theme = require("modules/theme")
local Features = require("modules/features")
local UI = require("modules/ui")          -- also loads every page, which defines the features

local Player = require("modules/pages/player")
local Combat = require("modules/pages/combat")
local Inventory = require("modules/pages/inventory")
local Vehicles = require("modules/pages/vehicles")
local Teleport = require("modules/pages/teleport")
local Graphics = require("modules/pages/graphics")

Core.config = Config.Load()
Theme.Select(Config.data.settings.theme)

-- Hotkeys must be registered while the mod loads ------------------------------------------------

Features.RegisterHotkeys()

local function hotkey(id, label, fn)
    registerHotkey("ncm_" .. id, label, function() Core.TryQuiet(label, fn) end)
end

hotkey("heal", "Heal", Player.Heal)
hotkey("refill", "Refill health, stamina, RAM & charges", Player.RefillAll)
hotkey("clearwanted", "Clear wanted level", function() Player.SetWanted(0) end)
hotkey("ammo", "Give 250 of every ammo", function() Combat.GiveAmmo(250) end)
hotkey("blink", "Blink forward", function() Teleport.Blink(Config.data.values.blinkDistance) end)
hotkey("tpback", "Teleport back", Teleport.Back)
hotkey("saveloc", "Save current location", function() Teleport.SaveHere(nil) end)
hotkey("repair", "Repair current vehicle", Vehicles.Repair)
hotkey("flip", "Flip vehicle upright", Vehicles.Flip)
hotkey("hud", "Show / hide active-features HUD", function()
    Config.data.settings.hud = not Config.data.settings.hud
    Config.Touch()
end)
hotkey("panic", "PANIC: disable every feature", Features.DisableAll)

-- Events ------------------------------------------------------------------------------------------

registerForEvent("onInit", function()
    Features.Init()
    Core.OnSessionStart(Features.OnSession)
    -- Record which graphics options this game version offers (lets presets be tuned to it).
    Core.OnSessionStart(Graphics.DumpOptions)
    Core.OnSessionStart(Graphics.LogState)
    -- The player's entity ID can be identical across loads, so a fresh attach forces a new session.
    Observe("PlayerPuppet", "OnGameAttached", function() Core.sessionKey = nil end)
    Core.Log("info", "Night City Menu " .. Core.version .. " loaded (" .. #Features.list .. " toggles)")
end)

registerForEvent("onOverlayOpen", function() Core.overlayOpen = true end)
registerForEvent("onOverlayClose", function()
    Core.overlayOpen = false
    if Config.dirty then Config.Save() end
end)

registerForEvent("onUpdate", function(dt)
    Core.time = Core.time + dt
    Core.RunDeferred()
    Graphics.Update(dt)
    Core.UpdateSession()
    Features.Update(dt)
    Inventory.Update()
    Core.Every("cache", 0.25, Core.RefreshCache)
    Core.Every("autosave", 5, function()
        if Config.dirty then Config.Save() end
    end)
end)

registerForEvent("onDraw", function()
    if Core.overlayOpen then UI.DrawMain() end
    UI.DrawHud()
    Core.TryQuiet("fps overlay", Graphics.DrawOverlay)
    UI.DrawToasts()
end)

registerForEvent("onShutdown", function()
    -- Leave the world as we found it: time dilation would otherwise stick until the game restarts.
    pcall(function() Game.GetTimeSystem():UnsetTimeDilation("NightCityMenu") end)
    if Config.dirty then Config.Save() end
end)

-- Hot reload (sent by the loader) ---------------------------------------------------------------------

registerForEvent("onBeforeReload", function()
    if Config.dirty then Config.Save() end
end)

-- This build is being replaced: undo everything it applied to the game, but keep the saved toggles
-- so the next build turns the same ones back on.
registerForEvent("onUnload", function()
    Features.Unload()
    pcall(function() Game.GetTimeSystem():UnsetTimeDilation("NightCityMenu") end)
    Config.Save()
end)

registerForEvent("onHotReload", function(reason)
    local b = Loader and Loader.build or {}
    Core.Notify(string.format("Hot reloaded build %s (%s)", tostring(b.build or "?"), reason), "info")
end)

registerForEvent("onReloadFailed", function()
    Core.Notify("New build failed to load, still on the old one. See the loader window.", "error")
end)

return {}
