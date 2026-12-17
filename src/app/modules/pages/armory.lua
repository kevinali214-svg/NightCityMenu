-- Night City Menu :: Armory page
-- A layered browser over everything that can be spawned: pick a tab (weapons, gear, items & mods,
-- vehicles), then a class, then filter and search, then an entry. The details panel shows the game's
-- own picture of it, its description and its numbers, and spawns it the way you choose. The Editor
-- tab works on an item you own: live numbers, tier, mods and attachments, and iconic perks mixed
-- into a copy of a weapon (modules/fusion.lua).

local ImGui = require("modules/gui")   -- guarded ImGui: scopes left open by an error get closed
local Core = require("modules/core")
local Config = require("modules/config")
local Theme = require("modules/theme")
local W = require("modules/widgets")
local E = require("modules/entities")
local ItemData = require("modules/itemdata")
local Picture = require("modules/picture")
local Inventory = require("modules/pages/inventory")
local Loot = require("modules/pages/loot")
local Spawner = require("modules/pages/spawner")
local Fusion = require("modules/fusion")

local Armory = {}

-- Layers: tab -> class ---------------------------------------------------------------------------------------
-- A class lists the item types it holds (matched from the start of the type name).

Armory.TABS = {
    { id = "weapons", label = "Weapons", icon = "Pistol", include = { "Wea_" }, classes = {
        { "All" },
        { "Handguns",           { "Wea_Handgun" } },
        { "Revolvers",          { "Wea_Revolver" } },
        { "SMGs",               { "Wea_SubmachineGun" } },
        { "Assault rifles",     { "Wea_AssaultRifle", "Wea_Rifle" } },
        { "Precision & sniper", { "Wea_PrecisionRifle", "Wea_SniperRifle" } },
        { "Shotguns",           { "Wea_Shotgun" } },
        { "Machine guns",       { "Wea_LightMachineGun", "Wea_HeavyMachineGun" } },
        { "Blades",             { "Wea_Katana", "Wea_Knife", "Wea_LongBlade", "Wea_ShortBlade", "Wea_Machete", "Wea_Chainsword", "Wea_Sword", "Wea_Axe" } },
        { "Blunt",              { "Wea_Hammer", "Wea_OneHandedClub", "Wea_TwoHandedClub", "Wea_Melee", "Wea_Fists" } },
    } },
    { id = "gear", label = "Gear", icon = "TshirtCrew", include = { "Clo_", "Cyb_", "Cyberware" }, classes = {
        { "All" },
        { "Head",        { "Clo_Head" } },
        { "Face",        { "Clo_Face" } },
        { "Outer chest", { "Clo_OuterChest" } },
        { "Inner chest", { "Clo_InnerChest" } },
        { "Legs",        { "Clo_Legs" } },
        { "Feet",        { "Clo_Feet" } },
        { "Outfits",     { "Clo_Outfit" } },
        { "Cyberware",   { "Cyberware" } },
        { "Arm cyberware", { "Cyb_" } },
    } },
    { id = "items", label = "Items & mods", icon = "PackageVariant", exclude = { "Wea_", "Clo_", "Cyb_", "Cyberware" }, classes = {
        { "All" },
        { "Attachments",   { "Prt_Scope", "Prt_LongScope", "Prt_ShortScope", "Prt_PowerSniperScope", "Prt_TechSniperScope", "Prt_Muzzle",
                             "Prt_HandgunMuzzle", "Prt_RifleMuzzle", "Prt_Magazine", "Prt_Stock", "Prt_Receiver", "Prt_TargetingSystem", "Prt_Capacitor" } },
        { "Weapon mods",   { "Prt_Mod", "Prt_HandgunMod", "Prt_RangedMod", "Prt_PowerMod", "Prt_TechMod", "Prt_SmartMod", "Prt_ShotgunMod",
                             "Prt_MeleeMod", "Prt_BladeMod", "Prt_BluntMod", "Prt_ThrowableMod" } },
        { "Quickhacks",    { "Prt_Program" } },
        { "Cyberware mods", { "Prt_Fragment" } },
        { "Clothing mods", { "Prt_FabricEnhancer", "Prt_HeadFabricEnhancer", "Prt_FaceFabricEnhancer", "Prt_OuterTorsoFabricEnhancer",
                             "Prt_TorsoFabricEnhancer", "Prt_PantsFabricEnhancer", "Prt_BootsFabricEnhancer" } },
        { "Consumables",   { "Con_" } },
        { "Grenades",      { "Gad_" } },
        { "Crafting",      { "Gen_CraftingMaterial" } },
        { "Recipes",       { "Gen_Recipe" } },
        { "Shards & misc", { "Gen_Readable", "Gen_Misc", "Gen_Junk", "Gen_Jewellery", "Gen_Keycard", "Gen_MoneyShard", "Gen_DataBank", "Gen_Tarot" } },
    } },
    { id = "vehicles", label = "Vehicles", icon = "Car", vehicles = true, classes = {
        { "All" }, { "Cars", "car" }, { "Bikes", "bike" }, { "Other", "other" }, { "From mods", "unusual" },
    } },
    { id = "give", label = "Quick give", icon = "BagPersonal", custom = function()
        if not Core.Player() then W.Section("Quick give") W.Wrapped("Load a save to give items.") return end
        Inventory.DrawQuickGive()
    end },
    { id = "loot", label = "Loot roll", icon = "TreasureChest", custom = function()
        if not Core.Player() then W.Section("Loot roll") W.Wrapped("Load a save to roll loot.") return end
        Loot.DrawSpawner()
    end },
    { id = "editor", label = "Editor", icon = "Wrench", editor = true },
}
local EDITOR_TAB = #Armory.TABS

local PAGE_SIZE = 40
local SORTS = { "Name", "Rarity", "Type" }
local RANK = { Common = 1, Uncommon = 2, Rare = 3, Epic = 4, Legendary = 5, Iconic = 6 }

-- What each tab is showing. Not saved: it is where you are, not a setting.
local views = {}
local function View(def)
    local st = views[def.id]
    if not st then
        st = { class = 1, rarity = 1, sort = 1, iconic = false, fav = false, query = "", page = 0, results = {}, key = nil,
               item = nil, data = nil }
        views[def.id] = st
    end
    return st
end
Armory.View = function(id) for _, def in ipairs(Armory.TABS) do if def.id == id then return View(def) end end end

local favRev = 0

local function Values() return Config.data.values end

local HasPrefix = Loot.HasPrefix

---Whether an item type comes one at a time (weapons, clothing, cyberware) rather than in stacks.
local function IsGear(itype)
    local kind = tostring(itype):sub(1, 4)
    return kind == "Wea_" or kind == "Clo_"
end

-- Filtering ------------------------------------------------------------------------------------------------

---Catalogue items for a tab with the view's class, rarity, iconic, favourite and search filters.
function Armory.Results(def, st)
    local catalogue = Inventory.Catalogue()
    local key = table.concat({ st.class, st.rarity, st.sort, tostring(st.iconic), tostring(st.fav), st.query, #catalogue.items,
                               st.fav and favRev or 0 }, "|")
    if st.key == key then return st.results end
    st.key = key
    local shown = st.class .. "|" .. st.query .. "|" .. st.rarity
    if shown ~= st.shown then st.shown, st.page = shown, 0 end
    local class = def.classes[st.class] or def.classes[1]
    local want = st.rarity > 1 and Loot.RARITIES[st.rarity] or nil
    local q = string.lower(st.query)
    local out = {}
    for _, item in ipairs(catalogue.items) do
        local t = item.type
        if (not def.include or HasPrefix(t, def.include)) and not (def.exclude and HasPrefix(t, def.exclude))
            and (not class[2] or HasPrefix(t, class[2]))
            and Loot.IsRarity(item, want)
            and (not st.iconic or item.iconic == true)
            and (not st.fav or Config.data.favourites[item.sid] == true)
            and (q == "" or item.search:find(q, 1, true)) then
            out[#out + 1] = item
        end
    end
    if st.sort == 2 then
        table.sort(out, function(a, b)
            local ra, rb = RANK[a.quality] or 0, RANK[b.quality] or 0
            if ra ~= rb then return ra > rb end
            if a.name ~= b.name then return a.name < b.name end
            return a.sid < b.sid
        end)
    elseif st.sort == 3 then
        table.sort(out, function(a, b)
            if a.type ~= b.type then return a.type < b.type end
            if a.name ~= b.name then return a.name < b.name end
            return a.sid < b.sid
        end)
    end
    st.results = out
    return out
end

---Vehicles for the Vehicles tab.
function Armory.VehicleResults(def, st)
    local catalogue = Spawner.VehicleCatalogue()
    local class = (def.classes[st.class] or def.classes[1])[2]
    local shown = st.class .. "|" .. st.query
    if shown ~= st.shown then st.shown, st.page = shown, 0 end
    return catalogue:Filter(st.query, "armory" .. st.class, function(item)
        if class == nil then return true end
        if class == "unusual" then return item.unusual == true end
        return item.class == class
    end)
end

-- Picking an entry -----------------------------------------------------------------------------------------

---Makes `item` the entry shown in the details panel of a tab. Its data is read on the next game update.
function Armory.Select(def, item)
    local st = View(def)
    st.item, st.data = item, nil
    Core.Defer("armory details", function()
        if st.item ~= item then return end
        local ok, data = pcall(def.vehicles and ItemData.Vehicle or ItemData.Item, item)
        st.data = ok and data or { sid = item.sid, name = item.name, rows = {}, tags = {} }
        if not ok then Core.LogOnce("armory details: " .. tostring(data)) end
    end)
end

-- Spawning -------------------------------------------------------------------------------------------------

---Equips an item the player owns. Returns whether the game took the request.
function Armory.Equip(player, itemID)
    return pcall(function()
        local data = Game.GetScriptableSystemsContainer():Get("EquipmentSystem"):GetPlayerData(player)
        data["EquipItem;ItemIDBoolBool"](data, itemID, false, false)
    end)
end

---Gives a catalogue item. opts: qty, tier (index into Loot.TIERS), equip, drop, edit.
function Armory.Give(item, opts)
    if type(item) ~= "table" or item.tdbid == nil then return end
    opts = opts or {}
    local gear = IsGear(item.type)
    local qty = gear and 1 or Core.Clamp(math.floor(tonumber(opts.qty) or 1), 1, 9999)
    Core.Defer("armory give", function()
        Core.WithPlayer("Give item", function(player)
            local id = ItemID.FromTDBID(item.tdbid)
            Game.GetTransactionSystem():GiveItem(player, id, qty)
            local tier = math.floor(tonumber(opts.tier) or 1)
            if gear and tier > 1 and tier <= #Loot.TIERS then
                local quality, plus = Loot.TierOf(tier)
                if not pcall(Loot.ApplyTier, player, id, quality, plus) then Core.LogOnce("armory: the tier could not be set") end
            end
            Inventory.Remember(item.sid, item.name, qty)
            local what = (qty > 1 and (qty .. "x ") or "") .. item.name
            if opts.drop then
                local ok, sent = pcall(Loot.DropOwned, player, id)
                if ok and sent then Core.Notify(what .. " dropped in front of you.")
                else Core.Notify(what .. " is in your inventory: the game would not drop it.", "warn") end
            elseif opts.equip and gear then
                if Armory.Equip(player, id) then Core.Notify("Added and equipped " .. what .. ".")
                else Core.Notify("Added " .. what .. ". Equip it from your inventory.", "info") end
            else
                Core.Notify("Added " .. what .. ".")
            end
            if opts.edit and gear then
                Loot.Select(id, item.name, item.type)
                Values().armoryTab = EDITOR_TAB
                Config.Touch()
            end
        end)
    end)
end

---Puts a vehicle on the player's call list (the same as the Vehicles page's garage does).
function Armory.Unlock(item)
    Core.Defer("armory garage", function()
        local ok = pcall(function() Game.GetVehicleSystem():EnablePlayerVehicle(item.sid, true, false) end)
        if ok then Core.Notify(item.name .. " added to your garage: call it like any vehicle you own.")
        else Core.Notify("The game did not accept that vehicle for your garage.", "warn") end
    end)
end

-- Drawing: shared pieces -----------------------------------------------------------------------------------

---A row of buttons that wraps; the selected one is highlighted. Returns the index and whether it changed.
local function Chips(id, labels, selected)
    local p = Theme.current
    local avail = ImGui.GetContentRegionAvail()
    if type(avail) ~= "number" then avail = 400 end
    local used, changed = 0, false
    for i, label in ipairs(labels) do
        local w = W.TextWidth(label) + 22
        if i > 1 and used + w <= avail then W.SameLine(4) else used = 0 end
        used = used + w + 4
        local on = i == selected
        local pressed
        if on then
            pressed = W.Primary(label .. "##" .. id .. i)
        else
            ImGui.PushStyleColor(ImGuiCol.Text, p.dim[1], p.dim[2], p.dim[3], 1)
            pressed = ImGui.Button(label .. "##" .. id .. i, 0, 0)
            ImGui.PopStyleColor(1)
        end
        if pressed and not on then selected, changed = i, true end
    end
    return selected, changed
end

local function ClassLabels(def)
    local out = {}
    for i, c in ipairs(def.classes) do out[i] = c[1] end
    return out
end

local function StatTiles(rows)
    local gap = 8
    local cols, w = W.Columns(math.min(#rows, 3), 128, gap)
    local h = W.LineHeight() * 2 + 16
    for i, r in ipairs(rows) do
        if (i - 1) % cols ~= 0 then W.SameLine(gap) end
        W.Stat(r.icon, r.label, r.text, w, h, (i % 2 == 0) and Theme.current.accent2 or nil)
    end
end

---The picture line of a details panel: asks for the picture, or says why there is none.
local function PictureLine(data, title, caption)
    local s = Config.data.settings
    local on, pressed = ImGui.Checkbox("Picture", s.pictures ~= false)
    if pressed then s.pictures = on == true; Config.Touch() end
    ImGui.SameLine()
    if s.pictures == false then
        W.Dim("off")
    elseif not data or not data.icon then
        W.Dim(data and "the game has no picture for this one" or "reading...")
    elseif not Picture.Available() then
        W.Dim(Picture.reason or "not available")
    else
        Picture.Request(data.icon, title, caption)
        W.Dim(Picture.reason or "shown beside the menu")
    end
    W.Help("Pictures are the game's own, drawn on its HUD next to this window. They need the Codeware mod and show during play, "
        .. "not in the pause menu or photo mode.")
end

-- Drawing: the list ------------------------------------------------------------------------------------------

local function DrawRows(def, st, results, first, last)
    local colors = Inventory.QUALITY_COLORS
    local flags = ImGuiTableFlags.RowBg + ImGuiTableFlags.BordersInnerH + ImGuiTableFlags.ScrollY + ImGuiTableFlags.SizingStretchProp
    -- The list takes the height the window has to spare.
    local height = 330
    local anchor = Picture.anchor
    if type(anchor) == "table" and type(anchor.h) == "number" then height = Core.Clamp(anchor.h - 470, 220, 1100) end
    if not ImGui.BeginTable("##armory" .. def.id, 3, flags, 0, height) then return end
    ImGui.TableSetupScrollFreeze(0, 1)
    ImGui.TableSetupColumn("Name", ImGuiTableColumnFlags.WidthStretch, 5)
    ImGui.TableSetupColumn(def.vehicles and "Kind" or "Type", ImGuiTableColumnFlags.WidthStretch, 3)
    ImGui.TableSetupColumn("Variant", ImGuiTableColumnFlags.WidthStretch, 4)
    ImGui.TableHeadersRow()
    for i = first, last do
        local item = results[i]
        ImGui.PushID(i)
        ImGui.TableNextRow()
        ImGui.TableNextColumn()
        local selected = st.item == item
        local qc = colors[item.quality]
        if qc then ImGui.PushStyleColor(ImGuiCol.Text, qc[1], qc[2], qc[3], 1) end
        local now = ImGui.Selectable((item.iconic and "* " or "") .. item.name .. "##row", selected)
        if qc then ImGui.PopStyleColor(1) end
        if now ~= selected and not selected then Armory.Select(def, item) end
        ImGui.TableNextColumn()
        W.Dim(def.vehicles and tostring(item.kind or "") or (ItemData.Pretty(item.type) .. (item.quest and " · quest item" or "")))
        ImGui.TableNextColumn()
        -- Many entries share a name (tiers, crafted and quest versions): the record name tells them apart.
        W.Dim((tostring(item.sid):gsub("^[%w_]+%.", ""):gsub("_", " ")))
        ImGui.PopID()
    end
    ImGui.EndTable()
end

---Whether the list a tab needs has been read from the game; draws the progress or the start button if not.
local function Ready(def)
    if def.vehicles then
        local catalogue = Spawner.VehicleCatalogue()
        if catalogue.state == "ready" then return true end
        if catalogue.state == "building" then
            local done, total = catalogue:Progress()
            ImGui.ProgressBar(total > 0 and done / total or 0, -1, 0, string.format("Reading vehicles %d / %d", done, total))
        elseif catalogue.state == "idle" and Core.Player() then
            W.Dim("Reading the game's vehicle list...")
            Core.Defer("vehicle list", function() if catalogue.state == "idle" then catalogue:Start() end end)
        elseif W.Primary("Read the game's vehicle list") then
            Core.Defer("vehicle list", function() catalogue:Start() end)
        end
        return false
    end
    local catalogue = Inventory.Catalogue()
    if catalogue.state == "ready" then return true end
    if catalogue.state == "building" then
        local total = catalogue.records and #catalogue.records or 1
        ImGui.ProgressBar(catalogue.index / math.max(1, total), -1, 0, string.format("Reading items %d / %d", catalogue.index, total))
    elseif catalogue.state == "idle" and Core.Player() then
        W.Dim("Reading the game's item list...")
        Core.Defer("item list", function() if Inventory.Catalogue().state == "idle" then Inventory.StartBuild() end end)
    else
        W.Wrapped("The game's item list is read once per session. It takes a few seconds.")
        if W.Primary("Read the game's item list") then Core.Defer("item list", Inventory.StartBuild) end
    end
    return false
end

local function DrawBrowse(def, st)
    W.Section(def.label, "class, filters, then pick an entry")
    if not Ready(def) then return end

    local class, changed = Chips("class" .. def.id, ClassLabels(def), st.class)
    if changed then st.class = class end

    ImGui.SetNextItemWidth(220)
    local q, typed = ImGui.InputTextWithHint("##armorysearch" .. def.id, "Search name or ID...", st.query, 96)
    if typed and type(q) == "string" then st.query = q end
    if not def.vehicles then
        ImGui.SameLine()
        ImGui.SetNextItemWidth(130)
        local r, picked = ImGui.Combo("##rarity" .. def.id, st.rarity - 1, Loot.RARITIES, #Loot.RARITIES)
        if picked and type(r) == "number" then st.rarity = r + 1 end
        ImGui.SameLine()
        ImGui.SetNextItemWidth(100)
        local s, sorted = ImGui.Combo("##sort" .. def.id, st.sort - 1, SORTS, #SORTS)
        if sorted and type(s) == "number" then st.sort = s + 1 end
        W.Tooltip("Sort by")
        if def.id == "weapons" then
            local on, pressed = ImGui.Checkbox("Iconic only", st.iconic)
            if pressed then st.iconic = on == true end
            ImGui.SameLine()
        end
        local fav, pressed = ImGui.Checkbox("Favourites only##" .. def.id, st.fav)
        if pressed then st.fav = fav == true end
    end

    local results = def.vehicles and Armory.VehicleResults(def, st) or Armory.Results(def, st)
    local first, last = W.Pager("armory" .. def.id, st, #results, PAGE_SIZE)
    if #results == 0 then
        local active = {}
        if st.query ~= "" then active[#active + 1] = "search \"" .. st.query .. "\"" end
        if st.class > 1 then active[#active + 1] = "class " .. tostring((def.classes[st.class] or {})[1]) end
        if not def.vehicles then
            if st.rarity > 1 then active[#active + 1] = "rarity " .. tostring(Loot.RARITIES[st.rarity]) end
            if st.iconic then active[#active + 1] = "iconic only" end
            if st.fav then active[#active + 1] = "favourites only" end
        end
        if #active == 0 then
            W.Dim("The game's list holds nothing of this kind.")
        else
            W.Wrapped("Nothing matches these filters: " .. table.concat(active, ", ") .. ".")
            if W.Primary("Clear filters##" .. def.id) then
                st.query, st.class, st.rarity, st.iconic, st.fav = "", 1, 1, false, false
            end
        end
        return
    end
    DrawRows(def, st, results, first, last)
end

-- Drawing: the details ---------------------------------------------------------------------------------------

local function Header(name, color)
    ImGui.SetWindowFontScale(1.25)
    Theme.Text(color or Theme.current.text, name)
    ImGui.SetWindowFontScale(1)
end

local function DrawItemActions(item)
    local v = Values()
    local gear = IsGear(item.type)
    if gear then
        ImGui.SetNextItemWidth(130)
        local index, changed = ImGui.Combo("Tier##armory", Core.Clamp(v.armoryTier or 1, 1, #Loot.TIERS) - 1, Loot.TIERS, #Loot.TIERS)
        if changed and type(index) == "number" then v.armoryTier = index + 1; Config.Touch() end
    else
        local qty, changed = W.Stepper("armoryqty", v.armoryQty or 1, 1, 9999, 1, 80)
        if changed then v.armoryQty = qty; Config.Touch() end
        ImGui.SameLine()
        W.Dim("quantity")
    end
    local opts = { qty = v.armoryQty, tier = v.armoryTier }
    if item.quest then
        ImGui.TextColored(1, 0.72, 0.2, 1, "Quest item")
        W.Help("The game hands this out during a quest. Giving it to yourself early can leave that quest confused about where you are in it.")
    end
    if W.Primary("Give", 90) then Armory.Give(item, opts) end
    if gear then
        ImGui.SameLine()
        if W.Button("Give & equip", 120) then Armory.Give(item, { tier = opts.tier, equip = true }) end
        ImGui.SameLine()
        if W.Button("Give & edit", 110) then Armory.Give(item, { tier = opts.tier, edit = true }) end
        W.Tooltip("Adds it and opens it in the Editor tab: tier, mods and attachments.")
    end
    ImGui.SameLine()
    if W.Button("Drop", 70) then Armory.Give(item, { qty = opts.qty, tier = opts.tier, drop = true }) end
    W.Tooltip("Puts it on the ground in front of you instead of in your bags.")

    local fav = Config.data.favourites[item.sid] == true
    if ImGui.SmallButton(fav and "Remove from favourites" or "Add to favourites") then
        Config.data.favourites[item.sid] = (not fav) or nil
        favRev = favRev + 1
        Config.Touch()
    end
end

local function DrawVehicleActions(item)
    local can = E.Available()
    W.BeginDisabled(not can)
    if W.Primary("Spawn", 90) and can then Spawner.Spawn("vehicle", item.sid, item.name, 1) end
    W.EndDisabled()
    if not can then W.Tooltip("Spawning needs the Codeware mod.") end
    ImGui.SameLine()
    if W.Button("Add to my garage", 150) then Armory.Unlock(item) end
    W.Tooltip("Only vehicles the game lets you own can be called from the phone.")
end

local function DrawDetails(def, st)
    local item, data = st.item, st.data
    W.Section("Details", item and (def.vehicles and "vehicle" or ItemData.Pretty(item.type)) or "nothing picked")
    if not item then
        W.Wrapped("Pick an entry on the list to see its picture, description and numbers, and to spawn it.")
        return
    end
    local colors = Inventory.QUALITY_COLORS
    Header(item.name, colors[item.quality])

    local chips = 0
    local function chip(text, color)
        if chips > 0 then W.SameLine(4) end
        chips = chips + 1
        W.Chip(text .. "##chip" .. chips, color)
    end
    -- Only a real rarity gets a tag: clothing is mostly "Random", which the game rolls when the item is made.
    if colors[item.quality] then chip(item.quality, colors[item.quality]) end
    if def.vehicles then
        if item.kind and item.kind ~= "" then chip(tostring(item.kind)) end
    else
        chip(ItemData.Pretty(item.type), Theme.current.accent2)
    end
    if item.iconic or (data and data.iconic) then chip("Iconic", colors.Iconic) end
    for _, tag in ipairs(data and data.tags or {}) do chip(tostring(tag)) end

    if data and data.desc then W.Wrapped(data.desc) end
    PictureLine(data, item.name, def.vehicles and tostring(item.kind or "") or ItemData.Pretty(item.type))

    if data then
        if #data.rows > 0 then
            StatTiles(data.rows)
            if not def.vehicles then W.Dim("Base values from the game's data, before level, tier and mods.") end
        elseif not (data.effects and #data.effects > 0) then
            W.Dim("The game's data holds no fixed numbers for this one.")
        end
        for _, line in ipairs(data.effects or {}) do W.Wrapped("- " .. line) end
    end
    W.Dim(tostring(item.sid))

    if not Core.Player() then
        W.Wrapped("Load a save to spawn it.")
    elseif def.vehicles then
        DrawVehicleActions(item)
    else
        DrawItemActions(item)
    end
end

-- Drawing: the editor ----------------------------------------------------------------------------------------

-- Live numbers and picture of the item being edited. id/at: which item was last asked for, and when;
-- iconFor: which item `icon` belongs to.
local live = { id = nil, at = 0, rows = {}, icon = nil, iconFor = nil }

local function ForgetLive()
    live.id, live.rows, live.icon, live.iconFor = nil, {}, nil, nil
end

local function ReadLive()
    local player = Core.Player()
    local id = Loot.edit.id
    if not (player and id) then return end
    live.rows = ItemData.Live(player, id)
    if live.iconFor ~= id then live.iconFor, live.icon = id, ItemData.OwnedIcon(id) end
end

local function ClearEdit()
    local e = Loot.edit
    e.id, e.name, e.kind, e.slots, e.picking, e.row = nil, nil, nil, nil, nil, nil
    ForgetLive()
end

-- Duplicate and Remove take the item that was open when the button was pressed: another action queued in
-- the same update (a forge opens its new copy) must not make them work on a different item.

---Gives another copy of the item being edited.
function Armory.Duplicate()
    local id, name = Loot.edit.id, tostring(Loot.edit.name)
    if not id then return end
    Core.Defer("armory duplicate", function()
        local player = Core.Player()
        if not player then return end
        local ok = pcall(function()
            Game.GetTransactionSystem():GiveItem(player, ItemID.FromTDBID(ItemID.GetTDBID(id)), 1)
        end)
        Core.Notify(ok and ("Another " .. name .. " added.") or "The game would not copy that item.", ok and "ok" or "warn")
    end)
end

---Takes the item being edited out of the inventory.
function Armory.Remove()
    local id, name = Loot.edit.id, tostring(Loot.edit.name)
    if not id then return end
    Core.Defer("armory remove", function()
        local player = Core.Player()
        if not player then return end
        local ok = pcall(function() Game.GetTransactionSystem():RemoveItem(player, id, 1) end)
        if ok then
            if Loot.edit.id == id then ClearEdit() end
            -- Gone from the "my gear" list too, or it could be opened again.
            local mine = Loot.edit.mine
            if mine then
                for i = #mine, 1, -1 do
                    if mine[i].id == id then table.remove(mine, i) end
                end
            end
            Core.Notify(name .. " removed from your inventory.", "info")
        else
            Core.Notify("The game would not remove that item.", "warn")
        end
    end)
end

local function DrawEditorTab(now)
    if not Core.Player() then
        W.Section("Editor")
        W.Wrapped("Load a save to edit an item you own.")
        return
    end
    local edit = Loot.edit
    if edit.id then
        local t = W.Now()
        if live.id ~= edit.id or t - live.at > 1.5 then
            live.id, live.at = edit.id, t
            Core.Defer("armory live", ReadLive)
        end
        W.Section("Selected", ItemData.Pretty(edit.kind))
        Header(tostring(edit.name))
        PictureLine(live.iconFor == edit.id and { icon = live.icon } or nil, tostring(edit.name), "yours")
        if #live.rows > 0 then
            StatTiles(live.rows)
            W.Dim("Live values from the item itself. Holster and draw a weapon to refresh it after a change.")
        else
            W.Dim("The game gives no live numbers for this item right now.")
        end
        if W.Button("Equip", 90) then
            local id, name = edit.id, tostring(edit.name)
            Core.Defer("armory equip", function()
                local player = Core.Player()
                if not player then return end
                if Armory.Equip(player, id) then Core.Notify("Equipped " .. name .. ".")
                else Core.Notify("The game would not equip it: use your inventory.", "warn") end
            end)
        end
        ImGui.SameLine()
        if W.Button("Duplicate", 100) then Armory.Duplicate() end
        ImGui.SameLine()
        if W.Confirm("armoryremove", "Remove", now, 90) then Armory.Remove() end
        W.Tooltip("Takes this item out of your inventory for good.")
    end
    Loot.DrawEditor(now)
    Fusion.DrawSection(now)
end

-- Page -----------------------------------------------------------------------------------------------------

function Armory.Draw(now)
    now = now or Core.time
    local v = Values()
    local labels = {}
    for i, def in ipairs(Armory.TABS) do labels[i] = W.Label(def.icon, def.label) end
    v.armoryTab = Core.Clamp(math.floor(tonumber(v.armoryTab) or 1), 1, #Armory.TABS)

    W.Section("Armory", "pick a kind, then a class, then an entry")
    local tab, changed = W.Segmented("armorytab", labels, v.armoryTab)
    if changed then v.armoryTab = tab; Config.Touch() end
    local def = Armory.TABS[v.armoryTab]

    if def.editor then DrawEditorTab(now) return end
    if def.custom then def.custom(now) return end
    local st = View(def)
    local avail = ImGui.GetContentRegionAvail()
    local wide = type(avail) == "number" and avail >= 700
    if wide then W.BeginGrid("armory") end
    DrawBrowse(def, st)
    if wide then W.GridNext() end
    DrawDetails(def, st)
    if wide then W.EndGrid() end
end

-- A different save: another character (pictures differ by body) and another inventory.
Core.OnSessionStart(function()
    ItemData.Forget()
    ForgetLive()
    for _, st in pairs(views) do st.item, st.data = nil, nil end
end)

return Armory
