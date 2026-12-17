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
local Visuals = require("modules/pages/visuals")
local Progression = require("modules/pages/progression")
local Loot = require("modules/pages/loot")
local Vehicles = require("modules/pages/vehicles")
local World = require("modules/pages/world")
local Teleport = require("modules/pages/teleport")
local Graphics = require("modules/pages/graphics")
local Spawner = require("modules/pages/spawner")
local Peds = require("modules/pages/peds")
local Console = require("modules/pages/console")
local Scenes = require("modules/pages/scenes")
local Armory = require("modules/pages/armory")
local Picture = require("modules/picture")
local Profiles = require("modules/profiles")
local E = require("modules/entities")

local UI = { search = "" }

local PAGES = {
    { id = "home",        title = "Home",        blurb = "Status, quick actions and your favourites.", custom = function(now) UI.DrawHome(now) end },
    { id = "player",      title = "Player",      blurb = "Survival, cyberware and police.",            actions = Player.DrawActions },
    { id = "combat",      title = "Combat",      blurb = "Weapon behaviour and damage.",               actions = Combat.DrawActions },
    { id = "visuals",     title = "Aim & ESP",   blurb = "Aimbot, ESP, radar and on-screen overlays.", actions = Visuals.DrawActions },
    { id = "progression", title = "Progression", blurb = "Level, street cred, points, skills, eddies.", custom = Progression.Draw },
    { id = "armory",      title = "Armory",      blurb = "Every weapon, item and vehicle with pictures and stats; kits, loot and the item editor.", custom = Armory.Draw },
    { id = "vehicles",    title = "Vehicles",    blurb = "Repair, protect and unlock vehicles.",       actions = Vehicles.Draw, actionsFirst = true },
    { id = "world",       title = "World",       blurb = "Time of day, slow motion and weather.",      actions = World.DrawActions, actionsFirst = true },
    { id = "teleport",    title = "Teleport",    blurb = "Saved places, blink and coordinates.",       custom = Teleport.Draw },
    { id = "spawner",     title = "Spawner",     blurb = "NPCs and vehicles, including ones added by mods.", custom = Spawner.Draw },
    { id = "peds",        title = "NPC Control", blurb = "Command, befriend, freeze or remove NPCs.",   custom = Peds.Draw },
    { id = "scenes",      title = "Scenes",      blurb = "Adult content: play the game's two-person scenes on NPCs.", custom = Scenes.Draw },
    { id = "console",     title = "Lua Console", blurb = "Run your own Lua against the game.",          custom = Console.Draw },
    { id = "graphics",    title = "Graphics",    blurb = "FPS counter, live settings, presets, benchmark.", actions = Graphics.Draw },
    { id = "settings",    title = "Settings",    blurb = "Look & feel, HUD, hotkeys, diagnostics." },
}

local PAGE_BY_ID = {}
for _, page in ipairs(PAGES) do PAGE_BY_ID[page.id] = page end

-- Sidebar navigation, grouped.
local NAV = {
    { title = "Overview",  pages = { "home" } },
    { title = "Character", pages = { "player", "combat", "visuals", "progression" } },
    { title = "Items",     pages = { "armory" } },
    { title = "World",     pages = { "vehicles", "world", "teleport" } },
    { title = "Spawning",  pages = { "spawner", "peds", "scenes" } },
    { title = "System",    pages = { "graphics", "console", "settings" } },
}

-- Icon (Material Design name) for each page; pages without one simply show no icon.
local ICONS = {
    home = "ViewDashboard", player = "Account", combat = "Pistol", visuals = "CrosshairsGps", progression = "TrendingUp",
    armory = "Warehouse", vehicles = "Car", world = "Earth", teleport = "MapMarker",
    spawner = "AccountMultiplePlus", peds = "AccountCog", scenes = "AccountHeart", console = "Console", graphics = "Monitor", settings = "Cog",
}
local GROUP_OF = {}
for _, group in ipairs(NAV) do
    for _, id in ipairs(group.pages) do GROUP_OF[id] = group.title end
end

local KIND_ICONS = { ok = "CheckCircle", info = "Information", warn = "Alert", error = "CloseCircle" }

local WARN_COLOR = { 1, 0.7, 0.2, 1 }   -- the same in every theme
local KIND_COLORS = {
    ok = function() return Theme.current.accent end,
    info = function() return Theme.current.accent2 end,
    warn = function() return WARN_COLOR end,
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

---One toggle row: name on the left, switch on the right. The description is a tooltip in compact mode.
---brief = the switch only, without the feature's own controls (used by the Home lists, where a feature
---with many settings would bury everything below it).
local function DrawFeature(f, showPage, brief)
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
        -- The page's title as the sidebar shows it ("Aim & ESP"), not its internal name ("visuals").
        local page = PAGE_BY_ID[f.page]
        W.Dim(page and page.title or tostring(f.page))
    end
    ImGui.SameLine()
    local sw = W.SwitchSize()
    local avail = ImGui.GetContentRegionAvail()
    if avail > sw then ImGui.SetCursorPosX(ImGui.GetCursorPosX() + avail - sw) end
    local v, pressed = W.Switch(f.id, f.enabled)
    -- Switched on the next game update, not while the overlay is being drawn (enable/disable hooks touch the world).
    if pressed then Core.Defer(f.name, function() Features.Set(f, v) end) end
    if not Config.data.settings.compactRows and f.desc and f.desc ~= "" then W.Wrapped(f.desc) end
    if f.draw and f.enabled and not brief then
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

---A settings checkbox bound to Config.data.settings[key], with an optional (?) help marker.
local function SettingCheck(label, key, help)
    local s = Config.data.settings
    local v, p = ImGui.Checkbox(label, s[key])
    if p then s[key] = v; Config.Touch() end
    if help then W.Help(help) end
end

local function DrawSettings()
    local s = Config.data.settings

    W.Section("Appearance")
    local names = Theme.Names()
    -- A theme number from a newer version (or a hand edit) shows the theme actually in use.
    local shown = Theme.palettes[s.theme] and s.theme or Theme.DEFAULT
    ImGui.SetNextItemWidth(200)
    local idx, changed = ImGui.Combo("Theme", shown - 1, names, #names)
    if changed and type(idx) == "number" then s.theme = idx + 1; Theme.Select(s.theme); Config.Touch() end
    ImGui.SetNextItemWidth(200)
    local scale, used = ImGui.SliderFloat("Text size", s.fontScale, 0.8, 1.5, "%.2f")
    if used and type(scale) == "number" then s.fontScale = scale; Config.Touch() end
    ImGui.SetNextItemWidth(200)
    local opacity, moved = ImGui.SliderFloat("Window opacity", s.opacity or 0.97, 0.55, 1.0, "%.2f")
    if moved and type(opacity) == "number" then s.opacity = opacity; Config.Touch() end
    SettingCheck("Effects", "effects", "Gradients, glow, corner marks and animation. Turn off for a flat, quieter look.")
    SettingCheck("Compact rows", "compactRows", "One line per toggle; hover a name for its description. Turn off to show descriptions under each toggle.")

    W.Section("Notifications & HUD")
    do
        local hidden, pressed = ImGui.Checkbox("Clean screen", Core.cleanScreen == true)
        if pressed then Core.SetCleanScreen(hidden == true) end
        W.Help("Hides everything the menu draws over the game (HUD, ESP, radar, FPS counter) without switching anything off. Also a hotkey; not remembered after a restart.")
    end
    SettingCheck("Toasts", "toasts", "Small pop-ups in the corner when something happens.")
    if s.toasts then
        ImGui.SetNextItemWidth(200)
        local secs, held = ImGui.SliderFloat("Toast time", s.toastSeconds or 3.5, 1.5, 12, "%.1f s")
        if held and type(secs) == "number" then s.toastSeconds = secs; Config.Touch() end
    end
    SettingCheck("Game HUD messages", "hudWarnings", "Also show messages with the game's own on-screen warning text.")
    SettingCheck("Active-features HUD", "hud", "Lists active toggles on screen while the CET overlay is closed.")
    SettingCheck("Info readout", "hudInfo", "Adds the clock, the direction you face, your coordinates, your vehicle's speed and the distance to the tracked quest objective to the HUD.")
    if s.hud or s.hudInfo then
        ImGui.SameLine()
        ImGui.SetNextItemWidth(140)
        local c, ch = ImGui.Combo("##corner", s.hudCorner, { "Top left", "Top right", "Bottom left", "Bottom right" }, 4)
        if ch then s.hudCorner = c; Config.Touch() end
    end
    SettingCheck("Remember toggles", "rememberFeatures", "Switch your toggles back on automatically the next time you start the game. Within one play session they always stay on across save loads.")

    Profiles.Draw(Core.time)

    W.Section("Hotkeys")
    W.Wrapped("Every toggle and quick action can be bound in the CET overlay -> Bindings tab, under Night City Menu.")

    W.Section("Safety")
    if W.Danger("Disable all features", 200) then Core.Defer("panic", Features.DisableAll) end
    local restorable = Features.CanRestore()
    if restorable > 0 then
        ImGui.SameLine()
        if W.Button(string.format("Restore (%d)", restorable), 120) then Core.Defer("restore toggles", Features.RestoreAll) end
        W.Tooltip("Switches the toggles from the last panic back on.")
    end
    ImGui.SameLine()
    if W.Confirm("resetcfg", "Reset settings", Core.time, 160) then
        Core.Defer("reset settings", function()
            Features.DisableAll()
            Config.Reset()
            Theme.Select(Config.data.settings.theme)
            Core.Notify("Settings reset to defaults. Saved locations, favourites, snippets, builds and profiles were kept.", "warn")
        end)
    end

    W.Section("About", "Night City Menu " .. tostring(Core.version))
    W.KeyValue("Cyber Engine Tweaks", W.hasDrawList and "drawing supported" or "old version: overlays unavailable")
    W.KeyValue("Codeware", (E.Available()) and "found" or "not found: the Spawner page and item pictures need it")
    W.KeyValue("Toggles", tostring(#Features.list))
    W.Wrapped("New in 2.2: no netrunner trace, vehicle light colours with a rainbow mode, infinite vehicle missiles, and learning every "
        .. "crafting spec at once (with a way to hide them again).")
    W.Wrapped("Version 2.1 brought the Armory. Every weapon, piece of clothing, cyberware, mod and vehicle in one layered browser with the game's own "
        .. "pictures and numbers, plus quick give, kits, loot rolls and the item editor. Weapons and clothing were missing from the item lists before.")
    W.Wrapped("Version 2 brought the Home page and the new look, Aim & ESP (aimbot, ESP, radar, compass, overlays), profiles, hold keys and a long "
        .. "list of toggles on every page.")
    W.Wrapped("A single-player menu. It changes nothing outside your own game, and nothing of it is kept in your save files except what you "
        .. "change yourself (items, levels, quest facts).")
    if Config.data.settings.welcomeDone == true then
        if ImGui.SmallButton("Show the Getting started card again") then Config.data.settings.welcomeDone = false; Config.Touch() end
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
        -- Plain text for ordinary lines, so warnings and errors are what stands out in the list.
        local col = (e.kind == "info" or not KIND_COLORS[e.kind]) and Theme.current.text or KIND_COLORS[e.kind]()
        W.Dim(e.t)
        ImGui.SameLine()
        Theme.Text(col, e.text)
    end
    ImGui.EndChild()
    if ImGui.SmallButton("Clear log") then Core.log = {} end

    -- Only in development builds: a packaged release has no build pipeline behind it.
    if Loader and not (Loader.build and Loader.build.release) then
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

-- Home page ---------------------------------------------------------------------------------------------------

-- Tiles are clicked while the overlay is being drawn, so each action reaches the world on the next game
-- update: through Core.Defer here, or inside the page's own function (quick save, repair, loot drop).
local QUICK_ACTIONS = {
    { "heal",   "MedicalBag",    "Heal",            function() Player.Heal() end },   -- these three wait for the next update by themselves
    { "refill", "Battery",       "Refill all",      function() Player.RefillAll() end },
    { "heat",   "PoliceBadge",   "Clear heat",      function() Player.SetWanted(0) end },
    { "save",   "ContentSave",   "Quick save",      function() Player.QuickSave() end },
    { "pin",    "MapMarker",     "To map pin",      function() Core.Defer("teleport to pin", Teleport.ToPin) end },
    { "back",   "ArrowULeftTop", "Teleport back",   function() Core.Defer("teleport back", Teleport.Back) end },
    { "repair", "Wrench",        "Repair vehicle",  function() Vehicles.Repair() end },
    { "loot",   "TreasureChest", "Drop loot",       function() Loot.Drop(Config.data.values.lootCount) end },
}

-- The page tiles: every page but Home itself. PAGES never changes, so the list is built once.
local HOME_TILES = {}
for _, page in ipairs(PAGES) do
    if page.id ~= "home" then HOME_TILES[#HOME_TILES + 1] = page end
end

function UI.DrawHome(now)
    local p = Theme.current
    local c = Core.cache
    local inGame = Core.InGame() and c.valid
    local gap = 8

    -- One pass over the toggles for everything below: favourites, the active list and its count.
    local pinned = Config.data.pinned
    local favourites, active = {}, {}
    for _, f in ipairs(Features.list) do
        if pinned[f.id] then favourites[#favourites + 1] = f end
        if f.enabled then active[#active + 1] = f end
    end

    if Config.data.settings.welcomeDone ~= true then
        W.Section("Getting started", "four things worth knowing")
        W.Wrapped("1. This window opens and closes with the Cyber Engine Tweaks overlay key. Toggles keep working while it is closed.")
        W.Wrapped("2. Every toggle and most actions can be bound to a key: CET overlay -> Bindings -> Night City Menu.")
        W.Wrapped("3. Search at the top right finds any toggle. Right-click a toggle's name to pin it to your favourites.")
        W.Wrapped("4. If anything goes wrong, Panic switches everything off at once, and Settings -> Diagnostics shows what happened.")
        if W.Primary("Got it", 100) then Config.data.settings.welcomeDone = true; Config.Touch() end
    end

    W.Section("Status", inGame and "save loaded" or "no save loaded")
    if inGame then
        local heat = c.heat or 0
        local stats = {
            { "Account",      "Level",       tostring(c.level or 0) },
            { "Star",         "Street cred", tostring(c.streetCred or 0) },
            { "CashMultiple", "Eddies",      Core.FormatMoney(c.money) },
            { "ClockOutline", "Clock",       string.format("%02d:%02d", c.hour or 0, c.minute or 0) },
            { "PoliceBadge",  "Heat",        heat > 0 and (heat .. " star" .. (heat > 1 and "s" or "")) or "none", heat > 0 and p.danger or nil },
            { "LightningBolt", "Active",     #active .. " toggles", p.accent2 },
        }
        local cols, w = W.Columns(#stats, 132, gap)
        local h = W.LineHeight() * 2 + 16
        for i, st in ipairs(stats) do
            if (i - 1) % cols ~= 0 then W.SameLine(gap) end
            W.Stat(st[1], st[2], st[3], w, h, st[4])
        end
    else
        W.Wrapped("Load a save to use most features. Settings, themes and the Lua console work from the main menu.")
    end

    W.Section("Quick actions")
    do
        local cols, w = W.Columns(4, 150, gap)
        local h = ImGui.GetFrameHeight() + 8
        for i, a in ipairs(QUICK_ACTIONS) do
            if (i - 1) % cols ~= 0 then W.SameLine(gap) end
            if W.Tile("qa" .. a[1], a[2], a[3], nil, w, h) then a[4]() end
        end
        if W.Confirm("homepanic", W.Label("Power", "Panic: everything off"), now or Core.time, 220) then Core.Defer("panic", Features.DisableAll) end
    end

    W.Section("Favourites", "right-click a toggle's name on any page to pin it here")
    ImGui.PushID("homefav")
    if #favourites == 0 then
        W.Dim("Nothing pinned yet.")
    else
        for _, f in ipairs(favourites) do DrawFeature(f, true) end
    end
    ImGui.PopID()

    if #active > 0 then
        W.Section("Active now", #active .. " on; each one's settings are on its own page")
        ImGui.PushID("homeactive")
        local shown = 0
        for _, f in ipairs(active) do
            if not pinned[f.id] then DrawFeature(f, true, true); shown = shown + 1 end
        end
        -- Pinned toggles are listed under Favourites only; without this line the card would be empty.
        if shown == 0 then W.Dim("All of them are pinned to Favourites above.") end
        ImGui.PopID()
    end

    W.Section("Pages")
    do
        local cols, w = W.Columns(3, 210, gap)
        local h = W.LineHeight() * 2 + 18
        for i, page in ipairs(HOME_TILES) do
            if (i - 1) % cols ~= 0 then W.SameLine(gap) end
            if W.Tile("pg" .. page.id, ICONS[page.id], page.title, page.blurb, w, h, (i % 2 == 0) and p.accent2 or p.accent) then
                Config.data.settings.lastPage = page.id
                Config.Touch()
            end
        end
    end
end

-- Main window ---------------------------------------------------------------------------------------------
-- Layout: a floating sidebar (brand, grouped navigation, quick actions, status) and a content area
-- with a top bar (page title, search) above the page's cards.

local SIDEBAR_WIDTH = 226
local navAnim = {}       -- [page id] = 0..1, how far the hover highlight has faded in
local navCounts = {}     -- [page id] = active toggles, counted once per frame for every sidebar badge

-- Pages that were folded into another one: an old config or bookmark still lands in the right place.
local MOVED = { inventory = "armory", loot = "armory" }

local function CurrentPage()
    local id = Config.data.settings.lastPage
    return PAGE_BY_ID[MOVED[id] or id] or PAGES[1]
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

    local glow = navAnim[page.id] or 0
    glow = glow + ((hovered and 1 or 0) - glow) * 0.25
    if glow < 0.02 then glow = 0 end
    navAnim[page.id] = glow

    if dl then
        if selected then
            if Theme.effects then
                W.GradientH(dl, x, y, x + w, y + h, Theme.U32(p.accent, 0.30), Theme.U32(p.accent, 0.02))
                W.RectFilled(dl, x - 2, y + 3, x + 5, y + h - 3, Theme.U32(p.accent, 0.25), 3)
            else
                W.RectFilled(dl, x, y, x + w, y + h, Theme.U32(p.accent, 0.16), 4)
            end
            W.RectFilled(dl, x, y + 5, x + 3, y + h - 5, Theme.U32(p.accent), 1.5)
        elseif glow > 0 then
            W.RectFilled(dl, x, y, x + w, y + h, Theme.U32(p.raised, glow), 4)
            W.RectFilled(dl, x, y + 8, x + 2, y + h - 8, Theme.U32(p.accent2, glow), 1)
        end
    end
    local tx = x + 14
    local glyph = W.Icon(ICONS[page.id])
    if glyph then
        W.TextAt(tx, y + (h - lh) / 2, selected and p.accent or (hovered and p.text or p.dim), glyph)
        tx = tx + W.TextWidth(glyph) + 10
    end
    W.TextAt(tx + glow * 2, y + (h - lh) / 2, (selected or hovered) and p.text or p.dim, page.title)

    local active = navCounts[page.id] or 0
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
    ImGui.SetWindowFontScale(1.4)
    Theme.Text(p.accent, "NIGHT CITY")
    ImGui.SetWindowFontScale(1)
    Theme.Text(p.text, "MENU")
    ImGui.SameLine()
    Theme.Text(p.accent2, "//")
    ImGui.SameLine()
    W.Dim("v" .. Core.version)
    if W.hasDrawList then
        -- A two-colour rule under the brand with a light running along it.
        local bx, by = ImGui.GetCursorScreenPos()
        local bw = ImGui.GetContentRegionAvail()
        local dl = ImGui.GetWindowDrawList()
        ImGui.ImDrawListAddRectFilled(dl, bx, by, bx + bw, by + 2, Theme.U32(p.text, 0.08))
        W.GradientH(dl, bx, by, bx + bw * 0.7, by + 2, Theme.U32(p.accent), Theme.U32(p.accent2, 0.15))
        if Theme.effects then
            local sx = bx + ((W.Now() * 0.3) % 1) * (bw - 16)
            ImGui.ImDrawListAddRectFilled(dl, sx, by - 1, sx + 16, by + 3, Theme.U32(p.text, 0.85))
        end
    end
    ImGui.Dummy(0, 7)

    -- Navigation. One pass over the toggles gives every page's badge and the total for the status line.
    for id in pairs(navCounts) do navCounts[id] = 0 end
    local totalActive = 0
    for _, f in ipairs(Features.list) do
        if f.enabled then
            totalActive = totalActive + 1
            if f.page then navCounts[f.page] = (navCounts[f.page] or 0) + 1 end
        end
    end
    local current = CurrentPage()
    ImGui.PushStyleVar(ImGuiStyleVar.ItemSpacing, 8, 2)
    for _, group in ipairs(NAV) do
        ImGui.Dummy(0, 3)
        local gx, gy = ImGui.GetCursorScreenPos()
        W.Dim(string.upper(group.title))
        if W.hasDrawList then
            local gw = ImGui.GetContentRegionAvail()
            local from = gx + W.TextWidth(string.upper(group.title)) + 8
            if type(gw) == "number" and gx + gw > from then
                ImGui.ImDrawListAddRectFilled(ImGui.GetWindowDrawList(), from, gy + W.LineHeight() / 2, gx + gw, gy + W.LineHeight() / 2 + 1,
                    Theme.U32(p.text, 0.07))
            end
        end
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
        -- These call into the game, so they run on the next game update rather than while drawing (Heal and
        -- SetWanted queue themselves; Teleport.Back is queued here).
        if W.Button("Heal", bw) then Player.Heal() end
        ImGui.SameLine()
        if W.Button("No heat", bw) then Player.SetWanted(0) end
        W.Tooltip("Clear the wanted level.")
        if W.Button("TP back", bw) then Core.Defer("teleport back", Teleport.Back) end
        W.Tooltip("Teleport back to where you were before the last teleport.")
        ImGui.SameLine()
        if W.Danger("Panic", bw) then Core.Defer("panic", Features.DisableAll) end
        W.Tooltip("Turn every feature off.")
        ImGui.Dummy(0, 2)
    end

    if Core.InGame() and c.valid then
        Theme.Text(p.text, W.Label("Account", string.format("LVL %d   SC %d", c.level or 0, c.streetCred or 0)))
        Theme.Text(p.accent, W.Label("CashMultiple", Core.FormatMoney(c.money) .. " eddies"))
        local status = W.Label("ClockOutline", string.format("%02d:%02d   %d active", c.hour or 0, c.minute or 0, totalActive))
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

    ImGui.SetWindowFontScale(1.45)
    local glyph = W.Icon(searching and "Magnify" or ICONS[page.id])
    if glyph then
        Theme.Text(p.accent, glyph)
        ImGui.SameLine()
    end
    Theme.Text(p.text, searching and "Search" or page.title)
    ImGui.SetWindowFontScale(1)

    local blurb = searching and "across every page" or page.blurb
    if not searching and GROUP_OF[page.id] then blurb = string.upper(GROUP_OF[page.id]) .. "  /  " .. blurb end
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
    if W.hasDrawList then
        -- Rule under the top bar: accent fading into the second accent, with a slow shimmer.
        local lx, ly = ImGui.GetCursorScreenPos()
        local lw = ImGui.GetContentRegionAvail()
        if type(lw) == "number" and lw > 40 then
            local dl = ImGui.GetWindowDrawList()
            ImGui.ImDrawListAddRectFilled(dl, lx, ly, lx + lw, ly + 1, Theme.U32(p.text, 0.07))
            W.GradientH(dl, lx, ly, lx + lw * 0.55, ly + 2, Theme.U32(p.accent, 0.95), Theme.U32(p.accent2, 0.0))
            if Theme.effects then
                local t = (W.Now() * 0.18) % 1
                local sx = lx + t * lw * 0.55
                W.GradientH(dl, sx, ly, math.min(lx + lw, sx + 60), ly + 2, Theme.U32(p.text, 0.7), Theme.U32(p.text, 0))
            end
        end
    end
    ImGui.Dummy(0, 6)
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
    local key = UI.search ~= "" and "search" or CurrentPage().id
    W.BeginFrame(key)
    UI.Guard("top bar", DrawTopBar)

    -- A page fades in when you switch to it.
    local now = W.Now()
    if key ~= UI.fadeKey then UI.fadeKey, UI.fadeAt = key, now end
    local fade = Theme.effects and Core.Clamp((now - (UI.fadeAt or 0)) / 0.2, 0, 1) or 1
    local faded = fade < 1 and ImGuiStyleVar.Alpha ~= nil
    if faded then ImGui.PushStyleVar(ImGuiStyleVar.Alpha, 0.2 + 0.8 * fade) end
    local ok = UI.Guard("page " .. CurrentPage().id, function()
        DrawContent()
        W.ResetLayout()
    end)
    if faded then ImGui.PopStyleVar(1) end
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

        -- Where the window is, for the picture frame that sits beside it.
        Picture.anchor = nil
        if ImGui.GetWindowPos and ImGui.GetWindowSize then
            local wx, wy = ImGui.GetWindowPos()
            local ww, wh = ImGui.GetWindowSize()
            if type(wx) == "number" and type(wy) == "number" and type(ww) == "number" and type(wh) == "number" then
                Picture.anchor = { x = wx, y = wy, w = ww, h = wh }

                -- Window chrome: an accent line along the top edge and HUD-style marks in the corners.
                if W.hasDrawList and Theme.effects then
                    local dl = ImGui.GetWindowDrawList()
                    W.GradientH(dl, wx + 10, wy + 1, wx + ww * 0.6, wy + 3, Theme.U32(p.accent), Theme.U32(p.accent2, 0))
                    W.Brackets(dl, wx + 4, wy + 4, wx + ww - 5, wy + wh - 5, Theme.U32(p.accent, 0.75), 14)
                end
            end
        end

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

-- The game's yaw is 0 facing north and grows anticlockwise.
local COMPASS_POINTS = { "N", "NW", "W", "SW", "S", "SE", "E", "NE" }

function UI.DrawHud()
    local s = Config.data.settings
    if Core.overlayOpen or not Core.InGame() or Core.cache.paused or Core.Paused() then return end
    -- Drawn on every game frame: count instead of building a list, and walk Features.list below.
    local listed = s.hud and Features.CountActive() > 0
    local c = Core.cache
    local info = s.hudInfo and c.valid and c.pos
    if not listed and not info then return end

    Theme.Push()
    Corner(s.hudCorner, 18)
    ImGui.SetNextWindowBgAlpha(0.55)
    if ImGui.Begin("##ncm_hud", OverlayFlags()) then
        ImGui.SetWindowFontScale(0.9 * s.fontScale)
        Theme.Text(Theme.current.accent, W.Label("ViewDashboard", "NCM"))
        if info then
            local yaw = (tonumber(c.yaw) or 0) % 360
            ImGui.Text(string.format("%02d:%02d   %s", c.hour or 0, c.minute or 0, COMPASS_POINTS[math.floor(yaw / 45 + 0.5) % 8 + 1]))
            ImGui.Text(string.format("%.0f, %.0f, %.0f", c.pos.x, c.pos.y, c.pos.z))
            if c.speed then ImGui.Text(string.format("%.0f km/h", c.speed * 3.6)) end
            -- Distance to the tracked quest objective, when it has a marker.
            local ok, q = pcall(Teleport.QuestTarget)
            if ok and type(q) == "table" and type(q.x) == "number" then
                local d = math.sqrt((q.x - c.pos.x) ^ 2 + (q.y - c.pos.y) ^ 2)
                ImGui.Text(d >= 1000 and string.format("Quest %.1f km", d / 1000) or string.format("Quest %.0f m", d))
            end
        end
        if listed then
            for _, f in ipairs(Features.list) do
                if f.enabled then W.Dim("· " .. f.name) end
            end
        end
    end
    ImGui.End()
    Theme.Pop()
end

function UI.DrawToasts()
    local toasts = Core.toasts
    local TOAST_LIFE = Config.data.settings.toastSeconds or 3.5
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
            ImGui.TextColored(c[1], c[2], c[3], alpha, W.Icon(KIND_ICONS[t.kind]) or "|")
            W.SameLine(8)
            ImGui.TextColored(Theme.current.text[1], Theme.current.text[2], Theme.current.text[3], alpha, t.text)
        end
    end
    ImGui.End()
    Theme.Pop()
end

return UI
