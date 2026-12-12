-- Night City Menu :: UI
-- Main window (header, sidebar, global search, pages), HUD and toasts.

local Core = require("modules/core")
local Config = require("modules/config")
local Features = require("modules/features")
local Theme = require("modules/theme")
local W = require("modules/widgets")

local Player = require("modules/pages/player")
local Combat = require("modules/pages/combat")
local Progression = require("modules/pages/progression")
local Inventory = require("modules/pages/inventory")
local Vehicles = require("modules/pages/vehicles")
local World = require("modules/pages/world")
local Teleport = require("modules/pages/teleport")
local Graphics = require("modules/pages/graphics")

local UI = { search = "" }

local PAGES = {
    { id = "player",      icon = "//", title = "Player",      blurb = "Survival, cyberware and police.",            actions = Player.DrawActions },
    { id = "combat",      icon = ">>", title = "Combat",      blurb = "Weapon behaviour and damage.",               actions = Combat.DrawActions },
    { id = "progression", icon = "++", title = "Progression", blurb = "Level, street cred, points, skills, eddies.", custom = Progression.Draw },
    { id = "inventory",   icon = "[]", title = "Inventory",   blurb = "Spawn any item in the game.",                custom = Inventory.Draw },
    { id = "vehicles",    icon = "=>", title = "Vehicles",    blurb = "Repair, protect and unlock vehicles.",       actions = Vehicles.Draw, actionsFirst = true },
    { id = "world",       icon = "**", title = "World",       blurb = "Time of day, slow motion and weather.",      actions = World.DrawActions, actionsFirst = true },
    { id = "teleport",    icon = "<>", title = "Teleport",    blurb = "Saved places, blink and coordinates.",       custom = Teleport.Draw },
    -- Never use "##" as an icon: ImGui hides everything after it in a label.
    { id = "graphics",    icon = "^^",title = "Graphics",    blurb = "FPS counter, live settings, presets, benchmark.", actions = Graphics.Draw },
    { id = "settings",    icon = "::", title = "Settings",    blurb = "Look & feel, HUD, hotkeys, diagnostics." },
}

local KIND_COLORS = {
    ok = function() return Theme.current.accent end,
    info = function() return Theme.current.accent2 end,
    warn = function() return { 1, 0.7, 0.2, 1 } end,
    error = function() return Theme.current.danger end,
}

-- Feature rows -------------------------------------------------------------------------------------------

local function DrawFeature(f, showPage)
    ImGui.PushID(f.id)
    local v, pressed = W.Switch(f.id, f.enabled)
    if pressed then Features.Set(f, v) end
    ImGui.SameLine()
    ImGui.BeginGroup()
    if f.enabled then Theme.Text(Theme.current.accent, f.name) else ImGui.Text(f.name) end
    if showPage then
        ImGui.SameLine()
        W.Dim("· " .. f.page)
    end
    W.Wrapped(f.desc or "")
    ImGui.EndGroup()
    if f.draw and f.enabled then
        ImGui.Indent(48)
        Core.TryQuiet(f.name .. " controls", f.draw)
        ImGui.Unindent(48)
    end
    ImGui.Spacing()
    ImGui.PopID()
end

local function DrawFeatureGroups(pageId)
    local page = Features.pages[pageId]
    if not page then return end
    for _, group in ipairs(page.groupOrder) do
        W.Section(group)
        for _, f in ipairs(page.groups[group]) do DrawFeature(f) end
    end
end

local function DrawSearchResults()
    local q = string.lower(UI.search)
    W.Section("Search", "\"" .. UI.search .. "\"")
    local n = 0
    for _, f in ipairs(Features.list) do
        if Core.Contains(f.name, q) or Core.Contains(f.desc, q) or Core.Contains(f.group, q) then
            DrawFeature(f, true)
            n = n + 1
        end
    end
    if n == 0 then W.Dim("No toggles match. Try another word, or browse the pages on the left.") end
end

-- Settings page --------------------------------------------------------------------------------------------

local function DrawSettings()
    local s = Config.data.settings

    W.Section("Appearance")
    ImGui.SetNextItemWidth(200)
    local names = Theme.Names()
    local idx, changed = ImGui.Combo("Theme", s.theme - 1, names, #names)
    if changed then s.theme = idx + 1; Theme.Select(s.theme); Config.Touch() end
    ImGui.SetNextItemWidth(200)
    local scale, used = ImGui.SliderFloat("Text size", s.fontScale, 0.8, 1.5, "%.2f")
    if used then s.fontScale = scale; Config.Touch() end

    W.Section("Notifications & HUD")
    local function check(label, key, help)
        local v, p = ImGui.Checkbox(label, s[key])
        if p then s[key] = v; Config.Touch() end
        if help then W.Help(help) end
    end
    check("Toasts", "toasts", "Small pop-ups in the corner when something happens.")
    check("Game HUD messages", "hudWarnings", "Also show messages with the game's own on-screen warning text.")
    check("Active-features HUD", "hud", "Lists active toggles on screen while the CET overlay is closed.")
    if s.hud then
        ImGui.SameLine()
        ImGui.SetNextItemWidth(140)
        local c, ch = ImGui.Combo("##corner", s.hudCorner, { "Top left", "Top right", "Bottom left", "Bottom right" }, 4)
        if ch then s.hudCorner = c; Config.Touch() end
    end
    check("Remember toggles", "rememberFeatures", "Re-enable your toggles automatically after loading a save or restarting the game.")

    W.Section("Hotkeys")
    W.Wrapped("Every toggle and quick action can be bound in the CET overlay -> Bindings tab, under Night City Menu.")

    W.Section("Safety")
    if W.Danger("Disable all features", 200) then Features.DisableAll() end
    ImGui.SameLine()
    if W.Confirm("resetcfg", "Reset settings", Core.time, 160) then
        Features.DisableAll()
        Config.Reset()
        Theme.Select(1)
        Core.Notify("Settings reset to defaults.", "warn")
    end

    W.Section("Diagnostics", string.format("v%s", Core.version))
    W.KeyValue("Save loaded", Core.InGame() and "yes" or "no")
    W.KeyValue("Active toggles", Features.CountActive())
    W.KeyValue("Saved locations", #Config.data.locations)
    ImGui.BeginChild("##log", 0, 180, true)
    for i = #Core.log, 1, -1 do
        local e = Core.log[i]
        local col = (KIND_COLORS[e.kind] or KIND_COLORS.info)()
        W.Dim(e.t)
        ImGui.SameLine()
        Theme.Text(col, e.text)
    end
    ImGui.EndChild()
    if ImGui.SmallButton("Clear log") then Core.log = {} end

    if Loader then
        local b = Loader.build or {}
        W.Section("Developer", "loader " .. tostring(Loader.version))
        W.KeyValue("Build", tostring(b.build or "dev"))
        W.KeyValue("Deployed", tostring(b.time or "?"))
        W.KeyValue("Commit", tostring(b.commit or "-"))
        W.KeyValue("Hot reloads", Loader.reloads)
        local v, pressed = ImGui.Checkbox("Auto-reload new builds", Loader.autoReload)
        if pressed then Loader.autoReload = v end
        W.Help("When on, the loader swaps in a new build within a second of tools/deploy.ps1 finishing.")
        ImGui.SameLine()
        if W.Button("Reload now") then Loader.RequestReload("manual") end
        if b.notes and b.notes ~= "" then W.Wrapped("Notes: " .. tostring(b.notes)) end
    end
end

-- Main window ---------------------------------------------------------------------------------------------

local function CurrentPage()
    local id = Config.data.settings.lastPage
    for _, p in ipairs(PAGES) do if p.id == id then return p end end
    return PAGES[1]
end

local function DrawHeader()
    local p = Theme.current
    local c = Core.cache
    Theme.Text(p.accent, "NIGHT CITY MENU")
    ImGui.SameLine()
    W.Dim("v" .. Core.version)

    ImGui.SameLine()
    local avail = ImGui.GetContentRegionAvail()
    ImGui.SetCursorPosX(ImGui.GetCursorPosX() + math.max(0, avail - 300))
    ImGui.SetNextItemWidth(300)
    local q, changed = ImGui.InputTextWithHint("##globalsearch", "Search all toggles...", UI.search, 64)
    if changed then UI.search = q end

    if Core.InGame() and c.valid then
        W.Chip("LVL " .. (c.level or 0))
        ImGui.SameLine()
        W.Chip("SC " .. (c.streetCred or 0), p.accent2)
        ImGui.SameLine()
        W.Chip(Core.FormatMoney(c.money) .. " €$")
        ImGui.SameLine()
        W.Chip(string.format("%02d:%02d", c.hour or 0, c.minute or 0), p.accent2)
        if (c.heat or 0) > 0 then
            ImGui.SameLine()
            W.Chip(string.rep("*", c.heat) .. " WANTED", p.danger)
        end
        ImGui.SameLine()
        local n = Features.CountActive()
        W.Chip(n .. " active", n > 0 and p.accent or p.dim)
    else
        W.Chip("NO SAVE LOADED", p.danger)
        ImGui.SameLine()
        W.Dim("Load a save to use most features.")
    end
end

local function DrawSidebar()
    local p = Theme.current
    local current = CurrentPage()
    for _, page in ipairs(PAGES) do
        local active = Features.CountActive(page.id)
        local label = string.format(" %s  %s", page.icon, page.title)
        local selected = page == current and UI.search == ""
        if selected then ImGui.PushStyleColor(ImGuiCol.Text, p.accent[1], p.accent[2], p.accent[3], 1) end
        -- CET's Selectable returns the new *selected* state, not "was clicked": the current page
        -- returns true every frame. A click is the frame where the state flips.
        local state = ImGui.Selectable(label .. "##nav" .. page.id, selected, 0, 0, 26)
        if state ~= selected and (page ~= current or UI.search ~= "") then
            Config.data.settings.lastPage = page.id
            UI.search = ""
            Config.Touch()
        end
        if selected then ImGui.PopStyleColor(1) end
        if active > 0 then
            ImGui.SameLine(130)
            Theme.Text(p.accent, tostring(active))
        end
    end

    ImGui.Spacing()
    ImGui.Separator()
    ImGui.Spacing()
    W.Dim("Quick")
    local bw = ImGui.GetContentRegionAvail()
    if W.Button("Heal", bw) then Player.Heal() end
    if W.Button("Clear wanted", bw) then Player.SetWanted(0) end
    if W.Button("Teleport back", bw) then Teleport.Back() end
    if W.Danger("Panic: all off", bw) then Features.DisableAll() end
end

local function DrawContent()
    if UI.search ~= "" then DrawSearchResults() return end
    local page = CurrentPage()
    Theme.Text(Theme.current.text, string.upper(page.title))
    ImGui.SameLine()
    W.Dim("— " .. page.blurb)

    if page.id == "settings" then DrawSettings() return end
    if page.custom then page.custom(Core.time) end
    if page.actions and page.actionsFirst then page.actions(Core.time) end
    DrawFeatureGroups(page.id)
    if page.actions and not page.actionsFirst then page.actions(Core.time) end
end

function UI.DrawMain()
    ImGui.SetNextWindowSize(900, 620, ImGuiCond.FirstUseEver)
    if ImGui.SetNextWindowSizeConstraints then ImGui.SetNextWindowSizeConstraints(700, 420, 2400, 1600) end
    Theme.Push()
    local visible = ImGui.Begin("Night City Menu##ncm", ImGuiWindowFlags.NoCollapse)
    if visible then
        ImGui.SetWindowFontScale(Config.data.settings.fontScale)
        Core.TryQuiet("header", DrawHeader)
        ImGui.Spacing()

        local _, h = ImGui.GetContentRegionAvail()
        if ImGui.BeginChild("##sidebar", 160, h, true) then
            Core.TryQuiet("sidebar", DrawSidebar)
        end
        ImGui.EndChild()
        ImGui.SameLine()
        if ImGui.BeginChild("##content", 0, h, true) then
            Core.TryQuiet("page", DrawContent)
        end
        ImGui.EndChild()
    end
    ImGui.End()
    Theme.Pop()
end

-- HUD & toasts ----------------------------------------------------------------------------------------------

local OVERLAY_FLAGS = nil
local function OverlayFlags()
    if not OVERLAY_FLAGS then
        local f = ImGuiWindowFlags
        OVERLAY_FLAGS = f.NoDecoration + f.NoInputs + f.AlwaysAutoResize + f.NoSavedSettings + f.NoFocusOnAppearing + f.NoNav
    end
    return OVERLAY_FLAGS
end

local function Corner(corner, pad)
    local sw, sh = GetDisplayResolution()
    local x = (corner == 1 or corner == 3) and (sw - pad) or pad
    local y = (corner >= 2) and (sh - pad) or pad
    local px = (corner == 1 or corner == 3) and 1 or 0
    local py = (corner >= 2) and 1 or 0
    ImGui.SetNextWindowPos(x, y, ImGuiCond.Always, px, py)
end

function UI.DrawHud()
    local s = Config.data.settings
    if not s.hud or Core.overlayOpen or not Core.InGame() then return end
    local active = Features.ActiveList()
    if #active == 0 then return end

    Theme.Push()
    Corner(s.hudCorner, 18)
    ImGui.SetNextWindowBgAlpha(0.55)
    if ImGui.Begin("##ncm_hud", OverlayFlags()) then
        ImGui.SetWindowFontScale(0.9 * s.fontScale)
        Theme.Text(Theme.current.accent, "NCM")
        for _, f in ipairs(active) do W.Dim("· " .. f.name) end
    end
    ImGui.End()
    Theme.Pop()
end

local TOAST_LIFE = 3.5
function UI.DrawToasts()
    local toasts = Core.toasts
    for i = #toasts, 1, -1 do
        if Core.time - toasts[i].born > TOAST_LIFE then table.remove(toasts, i) end
    end
    if #toasts == 0 then return end

    Theme.Push()
    local corner = Config.data.settings.hudCorner == 3 and 2 or 3   -- avoid the HUD corner
    Corner(corner, 24)
    ImGui.SetNextWindowBgAlpha(0.85)
    if ImGui.Begin("##ncm_toasts", OverlayFlags()) then
        ImGui.SetWindowFontScale(Config.data.settings.fontScale)
        for _, t in ipairs(toasts) do
            local age = Core.time - t.born
            local alpha = math.min(1, (TOAST_LIFE - age) / 0.6)
            local c = (KIND_COLORS[t.kind] or KIND_COLORS.ok)()
            ImGui.TextColored(c[1], c[2], c[3], alpha, "| ")
            ImGui.SameLine(0, 0)
            ImGui.TextColored(Theme.current.text[1], Theme.current.text[2], Theme.current.text[3], alpha, t.text)
        end
    end
    ImGui.End()
    Theme.Pop()
end

return UI
