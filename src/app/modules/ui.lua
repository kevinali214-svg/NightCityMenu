-- Night City Menu :: UI
-- Main window (sidebar, top bar with global search, card-based pages), HUD and toasts.

local ImGui = require("modules/gui")   -- guarded ImGui: scopes left open by an error get closed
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
local Spawner = require("modules/pages/spawner")
local Peds = require("modules/pages/peds")
local Console = require("modules/pages/console")
local E = require("modules/entities")

local UI = { search = "" }

local PAGES = {
    { id = "player",      title = "Player",      blurb = "Survival, cyberware and police.",            actions = Player.DrawActions },
    { id = "combat",      title = "Combat",      blurb = "Weapon behaviour and damage.",               actions = Combat.DrawActions },
    { id = "progression", title = "Progression", blurb = "Level, street cred, points, skills, eddies.", custom = Progression.Draw },
    { id = "inventory",   title = "Inventory",   blurb = "Spawn any item in the game.",                custom = Inventory.Draw },
    { id = "vehicles",    title = "Vehicles",    blurb = "Repair, protect and unlock vehicles.",       actions = Vehicles.Draw, actionsFirst = true },
    { id = "world",       title = "World",       blurb = "Time of day, slow motion and weather.",      actions = World.DrawActions, actionsFirst = true },
    { id = "teleport",    title = "Teleport",    blurb = "Saved places, blink and coordinates.",       custom = Teleport.Draw },
    { id = "spawner",     title = "Spawner",     blurb = "NPCs and vehicles, including ones added by mods.", custom = Spawner.Draw },
    { id = "peds",        title = "NPC Control", blurb = "Command, befriend, freeze or remove NPCs.",   custom = Peds.Draw },
    { id = "console",     title = "Lua Console", blurb = "Run your own Lua against the game.",          custom = Console.Draw },
    { id = "graphics",    title = "Graphics",    blurb = "FPS counter, live settings, presets, benchmark.", actions = Graphics.Draw },
    { id = "settings",    title = "Settings",    blurb = "Look & feel, HUD, hotkeys, diagnostics." },
}

local PAGE_BY_ID = {}
for _, page in ipairs(PAGES) do PAGE_BY_ID[page.id] = page end

-- Sidebar navigation, grouped.
local NAV = {
    { title = "Character", pages = { "player", "combat", "progression" } },
    { title = "World",     pages = { "inventory", "vehicles", "world", "teleport" } },
    { title = "Spawning",  pages = { "spawner", "peds" } },
    { title = "System",    pages = { "graphics", "console", "settings" } },
}

local KIND_COLORS = {
    ok = function() return Theme.current.accent end,
    info = function() return Theme.current.accent2 end,
    warn = function() return { 1, 0.7, 0.2, 1 } end,
    error = function() return Theme.current.danger end,
}

-- Feature rows -------------------------------------------------------------------------------------------

---Draws something that may fail. An error is logged once, anything the code left open in ImGui is
---closed, and the rest of the menu carries on. Returns true when it drew without an error.
function UI.Guard(label, fn, ...)
    local layoutBefore = W.LayoutState()
    local ok, err = ImGui.Protect(fn, ...)
    if not ok then
        W.RestoreLayout(layoutBefore)
        Core.LogOnce(label .. ": " .. tostring(err))
        UI.lastError = { label = label, text = tostring(err), time = Core.time }
    end
    return ok
end

---Pins a toggle to (or removes it from) the Favourites card on the Player page.
function UI.TogglePin(id)
    if not Features.byId[id] then return end
    local pinned = Config.data.pinned
    pinned[id] = (not pinned[id]) or nil
    Config.Touch()
    Core.Notify(Features.byId[id].name .. (pinned[id] and " pinned to Favourites" or " removed from Favourites"), "info")
end

---One toggle: name on the left, switch on the right. The description is a tooltip in compact mode.
local function DrawFeature(f, showPage)
    local p = Theme.current
    ImGui.PushID(f.id)
    ImGui.AlignTextToFramePadding()
    Theme.Text(f.enabled and p.accent or p.text, f.name)
    if ImGui.IsItemClicked and ImGui.IsItemClicked(1) then
        local id = f.id
        Core.Defer("pin", function() UI.TogglePin(id) end)
    end
    if f.desc and f.desc ~= "" then W.Tooltip(f.desc .. "\n\nRight-click the name to pin it to Favourites.") end
    if showPage then
        ImGui.SameLine()
        W.Dim(f.page)
    end
    ImGui.SameLine()
    local sw = W.SwitchSize()
    local avail = ImGui.GetContentRegionAvail()
    if avail > sw then ImGui.SetCursorPosX(ImGui.GetCursorPosX() + avail - sw) end
    local v, pressed = W.Switch(f.id, f.enabled)
    if pressed then Features.Set(f, v) end
    if not Config.data.settings.compactRows and f.desc and f.desc ~= "" then W.Wrapped(f.desc) end
    if f.draw and f.enabled then
        ImGui.Indent(14)
        UI.Guard(f.name .. " controls", f.draw)
        ImGui.Unindent(14)
    end
    ImGui.PopID()
end

local function DrawGroupCard(page, group)
    W.BeginCard(group)
    for _, f in ipairs(page.groups[group]) do DrawFeature(f) end
end

---A page's toggle groups as cards: two balanced columns when there is room, one otherwise.
local function DrawFeatureGroups(pageId)
    local page = Features.pages[pageId]
    if not page then return end
    if pageId == "player" then
        local favourites = {}
        for _, f in ipairs(Features.list) do
            if Config.data.pinned[f.id] then favourites[#favourites + 1] = f end
        end
        if #favourites > 0 then
            W.BeginCard("Favourites", "right-click a toggle's name to pin or unpin it")
            ImGui.PushID("favourites")
            for _, f in ipairs(favourites) do DrawFeature(f, true) end
            ImGui.PopID()
        end
    end
    local avail = ImGui.GetContentRegionAvail()
    if avail < 560 or #page.groupOrder < 2 then
        -- The last card stays open: a page's own controls that follow (before its first section)
        -- belong with these toggles.
        for _, group in ipairs(page.groupOrder) do DrawGroupCard(page, group) end
        return
    end

    local left, right, lh, rh = {}, {}, 0, 0
    for _, group in ipairs(page.groupOrder) do
        local rows = #page.groups[group] + 1.5
        if lh <= rh then table.insert(left, group); lh = lh + rows
        else table.insert(right, group); rh = rh + rows end
    end
    W.BeginGrid(pageId)
    for _, group in ipairs(left) do DrawGroupCard(page, group) end
    W.GridNext()
    for _, group in ipairs(right) do DrawGroupCard(page, group) end
    W.EndGrid()
end

local function DrawSearchResults()
    local q = string.lower(UI.search)
    W.BeginCard("Results", "\"" .. UI.search .. "\"")
    local n = 0
    for _, f in ipairs(Features.list) do
        if Core.Contains(f.name, q) or Core.Contains(f.desc, q) or Core.Contains(f.group, q) then
            DrawFeature(f, true)
            n = n + 1
        end
    end
    if n == 0 then W.Dim("No toggles match. Try another word, or browse the pages on the left.") end
    W.EndCard()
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
    local function check(label, key, help)
        local v, p = ImGui.Checkbox(label, s[key])
        if p then s[key] = v; Config.Touch() end
        if help then W.Help(help) end
    end
    check("Compact rows", "compactRows", "One line per toggle; hover a name for its description. Turn off to show descriptions under each toggle.")

    W.Section("Notifications & HUD")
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
    W.KeyValue("Spawned entities", #E.list)
    W.KeyValue("Errors caught", string.format("%d (%d drawing scopes repaired)", Core.errorCount or 0, ImGui.UnwoundTotal()))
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
-- Layout: a floating sidebar (brand, grouped navigation, quick actions, status) and a content area
-- with a top bar (page title, search) above the page's cards.

local SIDEBAR_WIDTH = 212

local function CurrentPage()
    return PAGE_BY_ID[Config.data.settings.lastPage] or PAGES[1]
end

---One sidebar entry. Returns true when clicked.
local function NavItem(page, selected)
    local p = Theme.current
    local x, y = ImGui.GetCursorScreenPos()
    local w = ImGui.GetContentRegionAvail()
    local h = ImGui.GetFrameHeight() + 2
    local pressed = ImGui.InvisibleButton("##nav" .. page.id, w, h)
    local hovered = ImGui.IsItemHovered()
    local lh = W.LineHeight()
    local dl = W.hasDrawList and ImGui.GetWindowDrawList() or nil

    if dl then
        if selected then
            W.RectFilled(dl, x, y, x + w, y + h, Theme.U32(p.accent, 0.16), 6)
            W.RectFilled(dl, x, y + 6, x + 3, y + h - 6, Theme.U32(p.accent), 1.5)
        elseif hovered then
            W.RectFilled(dl, x, y, x + w, y + h, Theme.U32(p.raised), 6)
        end
    end
    W.TextAt(x + 16, y + (h - lh) / 2, (selected or hovered) and p.text or p.dim, page.title)

    local active = Features.CountActive(page.id)
    if page.id == "spawner" then active = active + #E.list end     -- spawned NPCs and vehicles
    if active > 0 then
        local label = tostring(active)
        local tw = W.TextWidth(label)
        local x2 = x + w - 8
        local x1 = x2 - tw - 12
        if dl then
            W.RectFilled(dl, x1, y + (h - lh) / 2 - 2, x2, y + (h + lh) / 2 + 2, Theme.U32(p.accent, 0.20), (lh + 4) / 2)
        end
        W.TextAt(x1 + 6, y + (h - lh) / 2, p.accent, label)
    end
    return pressed
end

local function DrawSidebar()
    local p = Theme.current
    local c = Core.cache

    -- Brand (font scale here is relative to the main window's)
    ImGui.SetWindowFontScale(1.3)
    Theme.Text(p.accent, "NIGHT CITY")
    ImGui.SetWindowFontScale(1)
    W.Dim("menu  v" .. Core.version)
    ImGui.Dummy(0, 4)

    -- Navigation
    local current = CurrentPage()
    ImGui.PushStyleVar(ImGuiStyleVar.ItemSpacing, 8, 2)
    for _, group in ipairs(NAV) do
        ImGui.Dummy(0, 3)
        W.Dim(string.upper(group.title))
        for _, id in ipairs(group.pages) do
            local page = PAGE_BY_ID[id]
            local selected = page == current and UI.search == ""
            if NavItem(page, selected) and not selected then
                Config.data.settings.lastPage = id
                UI.search = ""
                Config.Touch()
            end
        end
    end
    ImGui.PopStyleVar(1)

    -- Quick actions and status sit at the bottom of the sidebar.
    -- In a short window the quick buttons go first, then the status lines, so the navigation never scrolls
    -- because of them.
    local fh, lh, sp = ImGui.GetFrameHeight(), W.LineHeight(), Theme.spacingY
    local statusH = (lh + sp) * 3
    local quickH = (lh + sp) + (fh + sp) * 2 + 6
    local _, availH = ImGui.GetContentRegionAvail()
    local showQuick = availH >= quickH + statusH + sp
    if not showQuick and availH < statusH + sp then return end
    local blockH = statusH + (showQuick and quickH or 0)
    if availH > blockH + sp then ImGui.Dummy(0, availH - blockH - sp) end

    if showQuick then
    W.Dim("QUICK")
    local bw = (ImGui.GetContentRegionAvail() - 8) / 2
    if W.Button("Heal", bw) then Player.Heal() end
    ImGui.SameLine()
    if W.Button("No heat", bw) then Player.SetWanted(0) end
    W.Tooltip("Clear the wanted level.")
    if W.Button("TP back", bw) then Teleport.Back() end
    W.Tooltip("Teleport back to where you were before the last teleport.")
    ImGui.SameLine()
    if W.Danger("Panic", bw) then Features.DisableAll() end
    W.Tooltip("Turn every feature off.")
    ImGui.Dummy(0, 2)
    end

    if Core.InGame() and c.valid then
        Theme.Text(p.text, string.format("LVL %d   SC %d", c.level or 0, c.streetCred or 0))
        Theme.Text(p.accent, Core.FormatMoney(c.money) .. " eddies")
        local n = Features.CountActive()
        local status = string.format("%02d:%02d   %d active", c.hour or 0, c.minute or 0, n)
        if (c.heat or 0) > 0 then
            Theme.Text(p.danger, status .. "   " .. string.rep("*", c.heat))
        else
            W.Dim(status)
        end
    else
        Theme.Text(p.danger, "No save loaded")
        W.Wrapped("Load a save to use most features.")
    end
end

---Page title and blurb on the left, global search on the right.
local function DrawTopBar()
    local p = Theme.current
    local page = CurrentPage()
    local searching = UI.search ~= ""
    local searchW = 260

    ImGui.SetWindowFontScale(1.35)
    Theme.Text(p.text, searching and "Search" or page.title)
    ImGui.SetWindowFontScale(1)

    local blurb = searching and "across every page" or page.blurb
    ImGui.SameLine()
    local avail = ImGui.GetContentRegionAvail()
    if avail > W.TextWidth(blurb) + searchW + 24 then
        ImGui.AlignTextToFramePadding()
        W.Dim(blurb)
        ImGui.SameLine()
        avail = ImGui.GetContentRegionAvail()
    end
    if avail > searchW then ImGui.SetCursorPosX(ImGui.GetCursorPosX() + avail - searchW) end
    ImGui.SetNextItemWidth(math.max(120, math.min(searchW, avail)))
    local q, changed = ImGui.InputTextWithHint("##globalsearch", "Search all toggles...", UI.search, 64)
    if changed then UI.search = q end
    ImGui.Dummy(0, 2)
end

local function DrawContent()
    if UI.search ~= "" then DrawSearchResults() return end
    local page = CurrentPage()
    if page.id == "settings" then DrawSettings() return end
    if page.custom then page.custom(Core.time) end
    if page.actions and page.actionsFirst then page.actions(Core.time) end
    W.EndCard()
    DrawFeatureGroups(page.id)
    if page.actions and not page.actionsFirst then page.actions(Core.time) end
end

---The page area. If a page fails, the reader is told instead of being left with half a page.
local function DrawPage()
    W.BeginFrame(UI.search ~= "" and "search" or CurrentPage().id)
    UI.Guard("top bar", DrawTopBar)
    local ok = UI.Guard("page " .. CurrentPage().id, function()
        DrawContent()
        W.ResetLayout()
    end)
    if not ok and UI.lastError then
        local p = Theme.current
        Theme.Text(p.danger, "This page hit an error and was stopped. The rest of the menu still works.")
        W.Wrapped(UI.lastError.text)
        W.Dim("It is in the log under Settings > Diagnostics.")
    end
end

local MAIN_FLAGS = nil

function UI.DrawMain()
    if not MAIN_FLAGS then
        local f = ImGuiWindowFlags
        MAIN_FLAGS = f.NoCollapse + f.NoTitleBar + f.NoScrollbar + f.NoScrollWithMouse
    end
    local s = Config.data.settings
    ImGui.SetNextWindowSize(1040, 680, ImGuiCond.FirstUseEver)
    if ImGui.SetNextWindowSizeConstraints then ImGui.SetNextWindowSizeConstraints(780, 460, 2400, 1600) end
    Theme.Push()
    local p = Theme.current
    local visible = ImGui.Begin("Night City Menu##ncm", MAIN_FLAGS)
    if visible then
        ImGui.SetWindowFontScale(s.fontScale)   -- child windows inherit this
        local _, h = ImGui.GetContentRegionAvail()

        -- Bordered children keep their inner padding; the border itself is made invisible.
        ImGui.PushStyleColor(ImGuiCol.Border, 0, 0, 0, 0)
        ImGui.PushStyleColor(ImGuiCol.ChildBg, p.panel[1], p.panel[2], p.panel[3], 1)
        local sidebar = ImGui.BeginChild("##sidebar", SIDEBAR_WIDTH * s.fontScale, h, true, ImGuiWindowFlags.NoScrollbar)
        ImGui.PopStyleColor(2)
        if sidebar then UI.Guard("sidebar", DrawSidebar) end
        ImGui.EndChild()

        ImGui.SameLine()
        ImGui.PushStyleColor(ImGuiCol.Border, 0, 0, 0, 0)
        local content = ImGui.BeginChild("##content", 0, h, true)
        ImGui.PopStyleColor(1)
        if content then DrawPage() end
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
