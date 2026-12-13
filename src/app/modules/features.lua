-- Night City Menu :: feature registry
-- A "feature" is a toggle that can have init / enable / disable / update / session hooks and extra controls.
--
-- Features.Define{
--     id = "godmode", page = "player", group = "Survival",
--     name = "Invulnerability", desc = "...",
--     init    = function() end,          -- once, in onInit (Observe/Override go here)
--     enable  = function(player) end,    -- when switched on, and again after every save load
--     disable = function(player) end,    -- when switched off
--     update  = function(player, dt) end,-- every `tick` seconds while on (default every frame)
--     tick    = 0.25,
--     draw    = function() end,          -- extra controls shown under the toggle while on
-- }

local Core = require("modules/core")
local Config = require("modules/config")

local Features = {
    list = {},
    byId = {},
    pages = {},          -- [page] = { groupOrder = {...}, groups = { [group] = {features} } }
}

function Features.Define(f)
    -- Two toggles with one id would share a hotkey and a saved state; the test run stops on this.
    if Features.byId[f.id] then error("duplicate feature id: " .. tostring(f.id)) end
    f.enabled = false
    f.page = f.page or "misc"
    f.group = f.group or "General"
    table.insert(Features.list, f)
    Features.byId[f.id] = f

    local page = Features.pages[f.page]
    if not page then
        page = { groupOrder = {}, groups = {} }
        Features.pages[f.page] = page
    end
    if not page.groups[f.group] then
        page.groups[f.group] = {}
        table.insert(page.groupOrder, f.group)
    end
    table.insert(page.groups[f.group], f)
    return f
end

local function callHook(f, hook, ...)
    if f[hook] then
        return Core.TryQuiet(f.name .. " (" .. hook .. ")", f[hook], ...)
    end
    return true
end

function Features.Set(f, on, silent)
    if type(f) == "string" then f = Features.byId[f] end
    if not f or f.enabled == on then return end

    local player = Core.Player()
    if on then
        if f.needsPlayer ~= false and not player then
            Core.Notify("Load a save before enabling " .. f.name .. ".", "warn")
            return
        end
        f.enabled = true
        local ok = callHook(f, "enable", player)
        if not ok then
            f.enabled = false
            Core.Notify(f.name .. " is not supported by this game version.", "error")
            return
        end
    else
        f.enabled = false
        if player or f.needsPlayer == false then callHook(f, "disable", player) end
    end

    Config.data.features[f.id] = on or nil
    Config.Touch()
    if not silent then
        Core.Notify(f.name .. (on and "  ON" or "  OFF"), on and "ok" or "info")
    end
end

function Features.Toggle(f)
    if type(f) == "string" then f = Features.byId[f] end
    if f then Features.Set(f, not f.enabled) end
end

function Features.ActiveList()
    local out = {}
    for _, f in ipairs(Features.list) do
        if f.enabled then table.insert(out, f) end
    end
    return out
end

function Features.CountActive(page)
    local n = 0
    for _, f in ipairs(Features.list) do
        if f.enabled and (page == nil or f.page == page) then n = n + 1 end
    end
    return n
end

---A held key: switches the toggle on while it is down. One that was already on is left alone, and
---stays on when the key is let go.
function Features.Hold(f, down)
    if type(f) == "string" then f = Features.byId[f] end
    if not f then return end
    if down then
        if not f.enabled then
            Features.Set(f, true, true)
            f.heldOn = f.enabled
        end
    elseif f.heldOn then
        f.heldOn = false
        if f.enabled then Features.Set(f, false, true) end
    end
end

---Switches everything off and remembers what was on, so Restore can bring it back.
function Features.DisableAll()
    local were = {}
    for _, f in ipairs(Features.list) do
        if f.enabled then
            were[#were + 1] = f.id
            Features.Set(f, false, true)
        end
    end
    -- Pressing panic twice must not forget what the first press switched off.
    if #were > 0 then Features.lastPanic = were end
    Core.Notify(#were > 0 and string.format("All features disabled (%d). Restore brings them back.", #were) or "All features disabled.", "warn")
end

---How many toggles the last panic switched off and Restore would bring back.
function Features.CanRestore()
    return Features.lastPanic and #Features.lastPanic or 0
end

---Switches the toggles from the last panic back on.
function Features.RestoreAll()
    local were = Features.lastPanic
    if not were or #were == 0 then Core.Notify("Nothing to restore.", "info") return 0 end
    if not Core.Player() then Core.Notify("Load a save before restoring your toggles.", "warn") return 0 end
    local on = 0
    for _, id in ipairs(were) do
        local f = Features.byId[id]
        if f then
            if not f.enabled then Features.Set(f, true, true) end
            if f.enabled then on = on + 1 end
        end
    end
    Features.lastPanic = nil
    Core.Notify(string.format("%d toggle%s restored.", on, on == 1 and "" or "s"))
    return on
end

---Turns every feature off in the game without forgetting it in the config (used when a build is unloaded).
function Features.Unload()
    local player = Core.Player()
    for _, f in ipairs(Features.list) do
        if f.enabled then
            f.enabled = false
            if player or f.needsPlayer == false then callHook(f, "disable", player) end
        end
    end
end

-- Lifecycle ----------------------------------------------------------------------------------------

function Features.Init()
    for _, f in ipairs(Features.list) do
        callHook(f, "init")
    end
end

---Called after every save load: player-bound state (modifiers, god mode) is gone and must be re-applied.
function Features.OnSession()
    local player = Core.Player()
    for _, f in ipairs(Features.list) do
        callHook(f, "session", player)
    end

    -- After a hot reload, always restore what the previous build had on.
    local restore = Config.data.settings.rememberFeatures or (Loader and Loader.isReload)
    local wanted = restore and Config.data.features or {}
    for _, f in ipairs(Features.list) do
        if f.enabled then
            -- Still on from before the load: put it back on the new player. If that fails, say so and show it off.
            if not callHook(f, "enable", player) then
                f.enabled = false
                Core.Notify(f.name .. " could not be switched back on after loading.", "warn")
            end
        elseif wanted[f.id] then
            Features.Set(f, true, true)
        end
    end
end

function Features.Update(dt)
    local player = Core.Player()
    if not player then return end
    for _, f in ipairs(Features.list) do
        if f.enabled and f.update then
            if f.tick then
                Core.Every("feat_" .. f.id, f.tick, function() callHook(f, "update", player, dt) end)
            else
                callHook(f, "update", player, dt)
            end
        end
    end
end

---Registers a CET hotkey for every feature (must run while the mod is loading).
function Features.RegisterHotkeys()
    for _, f in ipairs(Features.list) do
        if f.hotkey ~= false then
            registerHotkey("ncm_toggle_" .. f.id, "Toggle: " .. f.name, function()
                Core.TryQuiet("hotkey " .. f.id, Features.Toggle, f)
            end)
        end
        -- Some toggles are also worth holding: on while the key is down, off when it is let go.
        if f.hold and registerInput then
            registerInput("ncm_hold_" .. f.id, "Hold: " .. f.name, function(down)
                Core.TryQuiet("hold " .. f.id, Features.Hold, f, down == true)
            end)
        end
    end
end

return Features
