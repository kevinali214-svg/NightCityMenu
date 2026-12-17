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
local Spawner = require("modules/pages/spawner")
local Peds = require("modules/pages/peds")
local Console = require("modules/pages/console")
local Scenes = require("modules/pages/scenes")
local Picture = require("modules/picture")
local Profiles = require("modules/profiles")
local Entities = require("modules/entities")
local Catalog = require("modules/catalog")
local Gui = require("modules/gui")
local W = require("modules/widgets")
local Fusion = require("modules/fusion")

Core.config = Config.Load()
if Config.loadError then Core.After(3, "config warning", function() Core.Notify(Config.loadError, "warn") end) end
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
hotkey("blink", "Blink forward", function()
    local n = Config.data.values.blinkDistance
    Core.Defer("blink", function() Teleport.Blink(n) end)
end)
hotkey("tpback", "Teleport back", function() Core.Defer("teleport back", Teleport.Back) end)
hotkey("saveloc", "Save current location", function() Teleport.SaveHere(nil) end)
hotkey("repair", "Repair current vehicle", Vehicles.Repair)
hotkey("flip", "Flip vehicle upright", Vehicles.Flip)
hotkey("hud", "Show / hide active-features HUD", function()
    Config.data.settings.hud = not Config.data.settings.hud
    Config.Touch()
    Core.Notify("Active-features HUD " .. (Config.data.settings.hud and "shown" or "hidden"), "info")
end)
hotkey("hudinfo", "Show / hide the info readout (clock, coordinates, speed)", function()
    Config.data.settings.hudInfo = not Config.data.settings.hudInfo
    Config.Touch()
    Core.Notify("Info readout " .. (Config.data.settings.hudInfo and "shown" or "hidden"), "info")
end)
hotkey("panic", "PANIC: disable every feature", Features.DisableAll)
hotkey("restore", "Restore the toggles the last panic switched off", function() Core.Defer("restore toggles", Features.RestoreAll) end)
hotkey("locktarget", "NPC Control: lock the NPC / vehicle under the crosshair", Peds.LockLookedAt)
hotkey("freezetarget", "NPC Control: freeze / unfreeze locked target", Peds.ToggleFreezeTarget)
hotkey("bringspawns", "NPC Control: bring my spawned NPCs to me", Peds.BringSpawned)
hotkey("respawn", "Spawner: spawn the last thing again", Spawner.RespawnLast)
for _, p in ipairs(Combat.POWERS) do
    local id = p.id
    hotkey("power_" .. id, "Aim power: " .. p.label .. " what I am looking at", function() Combat.Power(id) end)
end
hotkey("quicksave", "Quick save", Player.QuickSave)
hotkey("clearfx", "Clear negative effects on me", Player.ClearNegative)
hotkey("explodeveh", "Blow up the vehicle I am looking at", Vehicles.ExplodeTarget)
hotkey("cleanscreen", "Clean screen: hide / show everything the menu draws over the game", function() Core.SetCleanScreen(not Core.cleanScreen) end)
for slot = 1, 3 do
    hotkey("tpslot" .. slot, "Teleport to saved location " .. slot, function() Core.Defer("teleport", function() Teleport.ToSlot(slot) end) end)
end
hotkey("beacon", "Beacon: drop or move it here", function() Core.Defer("beacon", Teleport.SetBeacon) end)
hotkey("beaconclear", "Beacon: remove it", Teleport.ClearBeacon)
hotkey("tpbeacon", "Teleport to the beacon", function() Core.Defer("teleport to beacon", Teleport.ToBeacon) end)
hotkey("tpnext", "Teleport to the next saved location", function() Core.Defer("teleport", function() Teleport.Cycle(1) end) end)
hotkey("tpprev", "Teleport to the previous saved location", function() Core.Defer("teleport", function() Teleport.Cycle(-1) end) end)
hotkey("scenea", "Scenes: pick actor A (NPC you look at)", function() Core.Defer("scene actor", function() Scenes.Pick(1) end) end)
hotkey("sceneb", "Scenes: pick actor B (NPC you look at)", function() Core.Defer("scene actor", function() Scenes.Pick(2) end) end)
hotkey("scenetoggle", "Scenes: start / stop", function() Core.Defer("scene toggle", Scenes.Toggle) end)
hotkey("scenenext", "Scenes: next scene", function() Core.Defer("scene step", function() Scenes.StepScene(1) end) end)
hotkey("tpquest", "Teleport to the tracked quest objective", function() Core.Defer("teleport to quest", Teleport.ToQuest) end)
hotkey("tppin", "Teleport to the map pin", function() Core.Defer("teleport to pin", Teleport.ToPin) end)
hotkey("tplook", "Teleport to where I am looking", function() Core.Defer("teleport to look", Teleport.ToLook) end)
hotkey("squadfollow", "Squad: follow me", function() Spawner.SquadDo("Following", Entities.FollowPlayer) end)
hotkey("squadattack", "Squad: attack the NPC I am looking at", Spawner.SquadAttack)
hotkey("despawnall", "Spawner: despawn everything spawned by the menu", function()
    Core.Defer("Despawn", function() Entities.DespawnAll() end)
end)
hotkey("horn", "Vehicle: sound the horn", Vehicles.Horn)
hotkey("nextstation", "Vehicle: next radio station", Vehicles.NextStation)
hotkey("runlua", "Run Lua console code", function() Console.Run() end)
for slot = 1, 3 do
    hotkey("profile" .. slot, "Profile: apply profile " .. slot, function()
        Core.Defer("apply profile", function() Profiles.Apply(slot) end)
    end)
end

-- Events ------------------------------------------------------------------------------------------

-- Every stage of every event is protected on its own: one failing part (a game API that changed,
-- a bug) is logged once and the others keep running.
local function stage(label, fn, ...)
    return Core.TryQuiet(label, fn, ...)
end

registerForEvent("onInit", function()
    stage("features init", Features.Init)
    stage("travel init", Teleport.Init)
    -- Forged weapons need their records before a save is loaded, or the game cannot load them.
    stage("fusion records", Fusion.Init)
    Core.OnSessionStart(Features.OnSession)
    Core.OnSessionStart(Entities.OnSession)
    Core.OnSessionStart(Picture.OnSession)
    -- Development builds record which graphics options this game version offers (for tuning presets).
    if not (Loader and Loader.build and Loader.build.release) then Core.OnSessionStart(Graphics.DumpOptions) end
    Core.OnSessionStart(Graphics.LogState)
    -- The player's entity ID can be identical across loads, so a fresh attach forces a new session.
    stage("session observer", function()
        Observe("PlayerPuppet", "OnGameAttached", function() Core.sessionKey = nil end)
    end)
    Core.Log("info", "Night City Menu " .. Core.version .. " loaded (" .. #Features.list .. " toggles)")
end)

registerForEvent("onOverlayOpen", function() Core.overlayOpen = true end)
registerForEvent("onOverlayClose", function()
    Core.overlayOpen = false
    if Config.dirty then stage("save config", Config.Save) end
end)

registerForEvent("onUpdate", function(dt)
    dt = tonumber(dt) or 0
    Core.time = Core.time + dt
    stage("deferred actions", Core.RunDeferred)
    stage("graphics update", Graphics.Update, dt)
    stage("session", Core.UpdateSession)
    stage("features update", Features.Update, dt)
    stage("inventory update", Inventory.Update)
    stage("scenes", Scenes.Update)
    stage("catalogues", Catalog.UpdateAll)
    stage("entities", Entities.Update, dt)
    stage("npc control", Peds.Update)
    stage("picture", Picture.Update)
    stage("timers", function()
        Core.Every("cache", 0.25, Core.RefreshCache)
        Core.Every("autosave", 5, function()
            if Config.dirty then Config.Save() end
        end)
    end)
end)

local function DrawEverything()
    local s = Config.data.settings
    Theme.effects, Theme.opacity = s.effects ~= false, Core.Clamp(tonumber(s.opacity) or 0.97, 0.3, 1)
    Gui.fontScale = tonumber(s.fontScale) or 1
    if Core.overlayOpen then UI.Guard("main window", UI.DrawMain) end
    UI.Guard("picture", Picture.Draw)        -- the frame around the item picture a page asked for
    -- Clean screen: everything the menu draws over the game is hidden, for screenshots and cutscenes.
    if not Core.cleanScreen then
        UI.Guard("hud", UI.DrawHud)
        UI.Guard("esp overlay", require("modules/pages/visuals").DrawOverlay)
        UI.Guard("fps overlay", Graphics.DrawOverlay)
    end
    UI.Guard("toasts", UI.DrawToasts)
end

registerForEvent("onDraw", function()
    -- Whatever happens inside, the frame ends with every ImGui scope closed.
    local ok, err = Gui.Protect(DrawEverything)
    if not ok then
        W.AbortLayout()
        Core.LogOnce("draw: " .. tostring(err))
    end
end)

registerForEvent("onShutdown", function()
    -- Leave the world as we found it: time dilation would otherwise stick until the game restarts.
    pcall(function() Game.GetTimeSystem():UnsetTimeDilation("NightCityMenu") end)
    pcall(function() Features.Unload() end)      -- e.g. Stop time must not outlive the mod
    pcall(Core.RunDelayed, true)
    pcall(Scenes.Stop, true)                     -- actors must not stay locked in an animation
    pcall(Scenes.RemoveLeftovers)
    pcall(Entities.Unload)
    pcall(Picture.Unload)
    if Config.dirty then pcall(Config.Save) end
end)

-- Hot reload (sent by the loader) ---------------------------------------------------------------------

registerForEvent("onBeforeReload", function()
    if Config.dirty then stage("save config", Config.Save) end
end)

-- This build is being replaced: undo everything it applied to the game, but keep the saved toggles
-- so the next build turns the same ones back on.
registerForEvent("onUnload", function()
    stage("features unload", Features.Unload)
    stage("delayed actions", Core.RunDelayed, true)      -- e.g. the protection noclip leaves on for a few seconds
    stage("scenes stop", Scenes.Stop, true)              -- the next build starts without these actors: free them now
    stage("scenes leftovers", Scenes.RemoveLeftovers)    -- devices that appeared since: this build updates no more
    stage("entities unload", Entities.Unload)
    stage("picture unload", Picture.Unload)
    pcall(function() Game.GetTimeSystem():UnsetTimeDilation("NightCityMenu") end)
    stage("save config", Config.Save)
end)

registerForEvent("onHotReload", function(reason)
    stage("hot reload notice", function()
        local b = Loader and Loader.build or {}
        Core.Notify(string.format("Hot reloaded build %s (%s)", tostring(b.build or "?"), tostring(reason)), "info")
    end)
end)

registerForEvent("onReloadFailed", function()
    stage("reload failed notice", Core.Notify, "New build failed to load, still on the old one. See the loader window.", "error")
end)

return {}
