-- Night City Menu :: Inventory page
-- Quick-give presets plus a searchable browser over every item record in TweakDB.
-- The catalogue is built a slice per frame so opening it never freezes the game.

local ImGui = require("modules/gui")   -- guarded ImGui: scopes left open by an error get closed
local Core = require("modules/core")
local Config = require("modules/config")
local Theme = require("modules/theme")
local W = require("modules/widgets")

local Inventory = {}

local CATEGORIES = {
    { label = "All",          match = nil },
    { label = "Favourites",   match = "fav" },
    { label = "Weapons",      match = { "Wea_" } },
    { label = "Clothing",     match = { "Clo_" } },
    { label = "Cyberware",    match = { "Cyb_", "Cyberware" } },
    { label = "Consumables",  match = { "Con_" } },
    { label = "Mods & parts", match = { "Prt_" } },
    { label = "Grenades",     match = { "Gad_" } },
    { label = "Crafting",     match = { "Gen_CraftingMaterial", "Gen_Readable", "Gen_Misc" } },
    { label = "Other",        match = "other" },
}

local QUICK = {
    { label = "Crafting components", items = {
        { "Common", "Items.CommonMaterial1" }, { "Uncommon", "Items.UncommonMaterial1" },
        { "Rare", "Items.RareMaterial1" }, { "Epic", "Items.EpicMaterial1" },
        { "Legendary", "Items.LegendaryMaterial1" },
    } },
    { label = "Quickhack components", items = {
        { "Uncommon", "Items.QuickHackUncommonMaterial1" }, { "Rare", "Items.QuickHackRareMaterial1" },
        { "Epic", "Items.QuickHackEpicMaterial1" }, { "Legendary", "Items.QuickHackLegendaryMaterial1" },
    } },
}

local catalog = {
    state = "idle",   -- idle | building | ready | failed
    records = nil, index = 0, items = {},
}
local view = { query = "", category = 1, page = 0, results = {}, key = nil, quantity = 1 }
local PER_FRAME = 250
local PAGE_SIZE = 60

local function idString(tdbid)
    local ok, s = pcall(function() return tdbid.value end)
    if ok and s and s ~= "" then return tostring(s) end
    return nil
end

---Adds an item on the next game update (buttons are pressed while the overlay is being drawn).
function Inventory.Give(tdbid, qty, label)
    qty = math.max(1, math.floor(tonumber(qty) or 1))
    Core.Defer("give item", function()
        Core.WithPlayer("Give item", function(player)
            local id = type(tdbid) == "string" and TweakDBID.new(tdbid) or tdbid
            Game.GetTransactionSystem():GiveItem(player, ItemID.FromTDBID(id), qty)
            Core.Notify(string.format("Added %dx %s", qty, label or idString(id) or "item"))
            Inventory.Remember(type(tdbid) == "string" and tdbid or idString(id), label, qty)
        end)
    end)
end

Inventory.MAX_RECENT = 12

---Puts an item at the front of the "Recently given" list.
function Inventory.Remember(sid, label, qty)
    if type(sid) ~= "string" or sid == "" then return end
    if type(Config.data.recentItems) ~= "table" then Config.data.recentItems = {} end
    local recent = Config.data.recentItems
    for i = #recent, 1, -1 do
        if type(recent[i]) ~= "table" or recent[i].id == sid then table.remove(recent, i) end
    end
    table.insert(recent, 1, { id = sid, name = type(label) == "string" and label or sid, qty = qty })
    while #recent > Inventory.MAX_RECENT do table.remove(recent) end
    Config.Touch()
end

---A text key for a TweakDBID, the same for two IDs of the same record.
function Inventory.SlotKey(id)
    local ok, key = pcall(function()
        if id.hash ~= nil then return tostring(id.hash) .. ":" .. tostring(id.length) end
        return tostring(id.value)
    end)
    return ok and key or tostring(id)
end

---The item catalogue shared with the Loot page: { state, items }.
function Inventory.Catalogue() return catalog end

-- Catalogue building -----------------------------------------------------------------------------------

-- The game keeps each kind of item in its own record class, and asking for "item" records returns only
-- the plain ones (measured in game: no weapons, no clothing). So every class is asked for.
local RECORD_CLASSES = { "gamedataItem_Record", "gamedataWeaponItem_Record", "gamedataClothing_Record", "gamedataConsumableItem_Record",
                         "gamedataGadget_Record", "gamedataGrenade_Record", "gamedataItemRecipe_Record" }

function Inventory.StartBuild()
    local records, read = {}, {}
    for _, class in ipairs(RECORD_CLASSES) do
        local ok, list = pcall(function() return TweakDB:GetRecords(class) end)
        if ok and type(list) == "table" then
            for i = 1, #list do records[#records + 1] = list[i] end
            read[#read + 1] = string.format("%s %d", class:gsub("^gamedata", ""):gsub("_Record$", ""), #list)
        end
    end
    if #read == 0 then
        catalog.state = "failed"
        Core.Notify("Could not read the item database.", "error")
        return
    end
    catalog.records, catalog.index, catalog.items, catalog.state, catalog.seen = records, 0, {}, "building", {}
    Core.Log("info", "Indexing " .. #records .. " item records (" .. table.concat(read, ", ") .. ")")
end

local function IndexRecord(record)
    local id = record:GetID()
    local sid = idString(id)
    if sid then
        if catalog.seen[sid] then return end          -- the same record listed under two classes
        catalog.seen[sid] = true
    end
    local name = ""
    pcall(function() name = Game.GetLocalizedTextByKey(record:DisplayName()) or "" end)
    if name == "" then return end                 -- unnamed records are mostly internal junk
    if name:sub(1, 1) == "!" then return end       -- the game's own marker for removed items ("!OBSOLETE")
    local itype = "?"
    pcall(function() itype = record:ItemType():Type().value end)
    -- A crafting recipe carries the name of what it makes; its own kind keeps it apart from the real thing.
    if sid and sid:sub(-6) == "Recipe" then itype = "Gen_Recipe" end
    local quality = ""
    pcall(function() quality = record:Quality():Type().value end)
    -- Quest items are kept out of random loot; parts remember which slots they fit (for the loot editor).
    local quest = false
    pcall(function() quest = record:TagsContains(CName.new("Quest")) == true end)
    local iconic = false
    if type(itype) == "string" and itype:sub(1, 4) == "Wea_" then
        pcall(function() iconic = record:TagsContains(CName.new("IconicWeapon")) == true end)
    end
    local slots = nil
    if type(itype) == "string" and itype:sub(1, 4) == "Prt_" then
        pcall(function()
            local list = record:PlacementSlots()
            for i = 1, math.min(#list, 16) do
                slots = slots or {}
                slots[Inventory.SlotKey(list[i]:GetID())] = true
            end
        end)
    end
    table.insert(catalog.items, {
        tdbid = id, sid = sid or "<unnamed record>", name = name, type = itype or "?", quality = quality or "",
        quest = quest, slots = slots, iconic = iconic,
        search = string.lower(name .. " " .. (sid or "") .. " " .. (itype or "")),
    })
end

function Inventory.Update()
    if catalog.state ~= "building" then return end
    local records = catalog.records
    local stop = math.min(#records, catalog.index + PER_FRAME)
    for i = catalog.index + 1, stop do
        pcall(IndexRecord, records[i])
    end
    catalog.index = stop
    if stop >= #records then
        table.sort(catalog.items, function(a, b) return a.name < b.name end)
        catalog.state, catalog.records, catalog.seen = "ready", nil, nil
        view.key = nil
        Core.Notify("Item catalogue ready: " .. #catalog.items .. " items.", "info")
        -- How many of each kind, for the log: tells at once when a game update renames the item types.
        local counts, order = {}, {}
        for _, item in ipairs(catalog.items) do
            local kind = tostring(item.type):match("^(%a+_)") or tostring(item.type)
            if not counts[kind] then counts[kind] = 0; order[#order + 1] = kind end
            counts[kind] = counts[kind] + 1
        end
        table.sort(order)
        local parts = {}
        for i = 1, math.min(#order, 30) do parts[i] = order[i] .. " " .. counts[order[i]] end
        Core.Log("info", "Item kinds: " .. table.concat(parts, ", "))
    end
end

-- Filtering ----------------------------------------------------------------------------------------------

local function matchesCategory(item, cat)
    local m = cat.match
    if m == nil then return true end
    if m == "fav" then return Config.data.favourites[item.sid] == true end
    if m == "other" then
        for _, c in ipairs(CATEGORIES) do
            if type(c.match) == "table" then
                for _, prefix in ipairs(c.match) do
                    if item.type:sub(1, #prefix) == prefix then return false end
                end
            end
        end
        return true
    end
    for _, prefix in ipairs(m) do
        if item.type:sub(1, #prefix) == prefix then return true end
    end
    return false
end

local QUALITY_COLORS

local function Refilter()
    -- Starring an item only changes the list when the list is the favourites.
    local favs = CATEGORIES[view.category] and CATEGORIES[view.category].match == "fav"
    local key = view.query .. "|" .. view.category .. "|" .. #catalog.items .. "|" .. (favs and tostring(view.favRev) or "")
    if key == view.key then return end
    view.key = key
    local shown = view.query .. "|" .. view.category
    if shown ~= view.shown then view.shown, view.page = shown, 0 end      -- a new search starts on page 1
    local q = string.lower(view.query)
    local cat = CATEGORIES[view.category]
    local out = {}
    for _, item in ipairs(catalog.items) do
        if (q == "" or item.search:find(q, 1, true)) and matchesCategory(item, cat) then
            table.insert(out, item)
        end
    end
    view.results = out
end

Inventory.QUALITY_COLORS = {
    Common = { 0.75, 0.75, 0.75, 1 }, Uncommon = { 0.45, 0.85, 0.45, 1 }, Rare = { 0.35, 0.65, 1, 1 },
    Epic = { 0.75, 0.45, 1, 1 }, Legendary = { 1, 0.65, 0.15, 1 }, Iconic = { 1, 0.85, 0.2, 1 },
}
QUALITY_COLORS = Inventory.QUALITY_COLORS

-- Drawing ----------------------------------------------------------------------------------------------

-- Whether a record exists, remembered: asking the game ten times a frame is wasteful.
local known, knownCount = {}, 0
local function Known(id)
    local v = known[id]
    if v == nil then
        local ok, rec = pcall(function() return TweakDB:GetRecord(id) end)
        v = ok and rec ~= nil
        if knownCount > 200 then known, knownCount = {}, 0 end
        known[id], knownCount = v, knownCount + 1
    end
    return v
end

---Whether an existing record is an item (and not a vehicle or character, which cannot be given).
local function IsItem(id)
    local ok, is = pcall(function() return TweakDB:GetRecord(id):IsA("gamedataItem_Record") end)
    return not (ok and is == false)
end

local function DrawQuick()
    for _, group in ipairs(QUICK) do
        W.Section(group.label)
        for i, entry in ipairs(group.items) do
            if i > 1 then ImGui.SameLine() end
            local exists = Known(entry[2])
            W.BeginDisabled(not exists)
            if W.Button(entry[1] .. " x100##" .. entry[2]) then Inventory.Give(entry[2], 100, entry[1] .. " component") end
            W.EndDisabled()
            W.Tooltip(entry[2] .. (exists and "" or "  (not in this game version)"))
        end
    end
end

local function DrawCustomId()
    W.Section("By TweakDB ID")
    ImGui.SetNextItemWidth(320)
    local typed = ImGui.InputTextWithHint("##customid", "e.g. Items.Preset_Lexington_Default", view.customId or "", 256)
    if type(typed) == "string" then view.customId = typed end
    local id = ((view.customId or ""):gsub("^%s+", ""):gsub("%s+$", ""))      -- pasted IDs often carry spaces
    ImGui.SameLine()
    ImGui.SetNextItemWidth(110)
    local qty, used = ImGui.InputInt("Qty##custom", view.quantity, 1, 10)
    if used and type(qty) == "number" then view.quantity = Core.Clamp(qty, 1, 9999) end
    ImGui.SameLine()
    local exists = id ~= "" and Known(id)
    local valid = exists and IsItem(id)
    W.BeginDisabled(not valid)
    if W.Primary("Give##custom") then Inventory.Give(id, view.quantity) end
    W.EndDisabled()
    if id ~= "" then
        ImGui.SameLine()
        if valid then W.Chip("valid") elseif exists then W.Chip("not an item", Theme.current.danger)
        else W.Chip("unknown ID", Theme.current.danger) end
    end
end

local function DrawBrowser()
    W.Section("Item browser")

    if catalog.state == "idle" or catalog.state == "failed" then
        W.Wrapped("Indexes every item in the game (weapons, iconics, clothing, cyberware, mods...). Takes a few seconds the first time.")
        if W.Primary("Build item catalogue") then Inventory.StartBuild() end
        return
    end
    if catalog.state == "building" then
        local total = catalog.records and #catalog.records or 1
        ImGui.ProgressBar(catalog.index / total, -1, 0, string.format("Indexing %d / %d", catalog.index, total))
        return
    end

    -- filters
    ImGui.SetNextItemWidth(260)
    local q, changed = ImGui.InputTextWithHint("##itemsearch", "Search name, ID or type...", view.query, 128)
    if changed then view.query = q end
    ImGui.SameLine()
    ImGui.SetNextItemWidth(150)
    local labels = {}
    for i, c in ipairs(CATEGORIES) do labels[i] = c.label end
    local idx, picked = ImGui.Combo("##cat", view.category - 1, labels, #labels)
    if picked then view.category = idx + 1 end
    ImGui.SameLine()
    ImGui.SetNextItemWidth(100)
    local qty, used = ImGui.InputInt("Qty##browser", view.quantity, 1, 10)
    if used and type(qty) == "number" then view.quantity = Core.Clamp(qty, 1, 9999) end

    Refilter()
    local results = view.results
    local pages = math.max(1, math.ceil(#results / PAGE_SIZE))
    view.page = Core.Clamp(view.page, 0, pages - 1)

    W.Dim(string.format("%d results", #results))
    ImGui.SameLine()
    if ImGui.SmallButton("<##pg") then view.page = math.max(0, view.page - 1) end
    ImGui.SameLine()
    ImGui.Text(string.format("page %d / %d", view.page + 1, pages))
    ImGui.SameLine()
    if ImGui.SmallButton(">##pg") then view.page = math.min(pages - 1, view.page + 1) end

    local flags = ImGuiTableFlags.RowBg + ImGuiTableFlags.BordersInnerH + ImGuiTableFlags.ScrollY + ImGuiTableFlags.SizingStretchProp
    if ImGui.BeginTable("##items", 4, flags, 0, 340) then
        ImGui.TableSetupScrollFreeze(0, 1)
        ImGui.TableSetupColumn("", ImGuiTableColumnFlags.WidthFixed, 24)
        ImGui.TableSetupColumn("Name", ImGuiTableColumnFlags.WidthStretch, 3)
        ImGui.TableSetupColumn("Type", ImGuiTableColumnFlags.WidthStretch, 2)
        ImGui.TableSetupColumn("", ImGuiTableColumnFlags.WidthFixed, 60)
        ImGui.TableHeadersRow()

        local first = view.page * PAGE_SIZE + 1
        local last = math.min(#results, first + PAGE_SIZE - 1)
        for i = first, last do
            local item = results[i]
            ImGui.PushID(i)
            ImGui.TableNextRow()

            ImGui.TableNextColumn()
            local fav = Config.data.favourites[item.sid] == true
            if fav then ImGui.PushStyleColor(ImGuiCol.Text, Theme.current.accent[1], Theme.current.accent[2], Theme.current.accent[3], 1) end
            if ImGui.SmallButton(fav and "*" or ".") then
                Config.data.favourites[item.sid] = (not fav) or nil
                view.favRev = (view.favRev or 0) + 1
                Config.Touch()
            end
            if fav then ImGui.PopStyleColor(1) end
            W.Tooltip(fav and "Remove from favourites" or "Add to favourites")

            ImGui.TableNextColumn()
            local qc = QUALITY_COLORS[item.quality]
            if qc then ImGui.TextColored(qc[1], qc[2], qc[3], qc[4], item.name) else ImGui.Text(item.name) end
            W.Tooltip(item.sid .. (item.quality ~= "" and ("\nQuality: " .. item.quality) or ""))

            ImGui.TableNextColumn()
            W.Dim(item.type)

            ImGui.TableNextColumn()
            if ImGui.SmallButton("Give") then Inventory.Give(item.tdbid, view.quantity, item.name) end

            ImGui.PopID()
        end
        ImGui.EndTable()
    end
end

-- Kits: a named set of items, given in one go ---------------------------------------------------------------

Inventory.MAX_KITS = 10
local kitName = ""

local function Kits()
    if type(Config.data.kits) ~= "table" then Config.data.kits = {} end
    return Config.data.kits
end

---Saves the "Recently given" list as a kit under `name`; a kit with that name is replaced.
function Inventory.SaveKit(name)
    name = tostring(name or ""):gsub("^%s+", ""):gsub("%s+$", "")
    if name == "" then Core.Notify("Give the kit a name first.", "warn") return false end
    local items = {}
    for _, r in ipairs(type(Config.data.recentItems) == "table" and Config.data.recentItems or {}) do
        if type(r) == "table" and type(r.id) == "string" then
            items[#items + 1] = { id = r.id, name = r.name, qty = math.max(1, math.floor(tonumber(r.qty) or 1)) }
        end
    end
    if #items == 0 then Core.Notify("Give yourself the items first: a kit is made from the Recently given list.", "warn") return false end
    local kits = Kits()
    for i, k in ipairs(kits) do
        if type(k) == "table" and k.name == name then
            kits[i] = { name = name, items = items }
            Config.Touch()
            Core.Notify(string.format("Kit updated: %s (%d items)", name, #items))
            return true
        end
    end
    if #kits >= Inventory.MAX_KITS then Core.Notify("Kit list is full (" .. Inventory.MAX_KITS .. "). Delete one first.", "warn") return false end
    kits[#kits + 1] = { name = name, items = items }
    Config.Touch()
    Core.Notify(string.format("Kit saved: %s (%d items)", name, #items))
    return true
end

---Gives every item of a kit.
---@return integer|false given
function Inventory.GiveKit(index)
    local kit = Kits()[index]
    if type(kit) ~= "table" or type(kit.items) ~= "table" then return false end
    local player = Core.Player()
    if not player then Core.Notify("Load a save first.", "warn") return false end
    local ts = Game.GetTransactionSystem()
    local given = 0
    for _, item in ipairs(kit.items) do
        if type(item) == "table" and type(item.id) == "string" then
            local qty = math.max(1, math.floor(tonumber(item.qty) or 1))
            if pcall(function() ts:GiveItem(player, ItemID.FromTDBID(TweakDBID.new(item.id)), qty) end) then given = given + 1 end
        end
    end
    Core.Notify(string.format("Kit %s: %d of %d items added.", tostring(kit.name), given, #kit.items), given > 0 and "ok" or "warn")
    return given
end

function Inventory.DeleteKit(index)
    local kits = Kits()
    if kits[index] then
        local name = type(kits[index]) == "table" and kits[index].name or "?"
        table.remove(kits, index)
        Config.Touch()
        Core.Notify("Kit deleted: " .. tostring(name), "info")
    end
end

local function DrawKits()
    local kits = Kits()
    local recent = type(Config.data.recentItems) == "table" and #Config.data.recentItems or 0
    if #kits == 0 and recent == 0 then return end
    W.Section("Kits", "a set of items in one click")
    ImGui.SetNextItemWidth(220)
    local text, changed = ImGui.InputTextWithHint("##kitname", "Name, e.g. Netrunner start", kitName, 40)
    if changed and type(text) == "string" then kitName = text end
    ImGui.SameLine()
    W.BeginDisabled(recent == 0)
    if W.Primary(string.format("Save recent as kit (%d)##kit", recent)) then
        local name = kitName
        Core.Defer("save kit", function() if Inventory.SaveKit(name) then kitName = "" end end)
    end
    W.EndDisabled()
    for i, k in ipairs(kits) do
        if type(k) == "table" then
            ImGui.PushID("kit" .. i)
            if W.Button("Give all") then Core.Defer("give kit", function() Inventory.GiveKit(i) end) end
            ImGui.SameLine()
            if W.Confirm("delkit" .. i .. tostring(k.name), "Delete", Core.time, 80) then Core.Defer("delete kit", function() Inventory.DeleteKit(i) end) end
            ImGui.SameLine()
            ImGui.AlignTextToFramePadding()
            ImGui.Text(tostring(k.name))
            ImGui.SameLine()
            local n = type(k.items) == "table" and #k.items or 0
            W.Dim(string.format("· %d item%s", n, n == 1 and "" or "s"))
            if n > 0 then
                local names = {}
                for j = 1, math.min(n, 12) do names[j] = string.format("%s x%s", tostring(k.items[j].name), tostring(k.items[j].qty)) end
                W.Tooltip(table.concat(names, "\n"))
            end
            ImGui.PopID()
        end
    end
    W.Help("A kit is made from the Recently given list: give yourself the items you want, name the kit and save it.")
end

local function DrawRecent()
    local recent = Config.data.recentItems
    if type(recent) ~= "table" or #recent == 0 then return end
    W.Section("Recently given", "one click to get it again")
    local width = ImGui.GetContentRegionAvail() or 400
    local used = 0
    for i, r in ipairs(recent) do
        if type(r) == "table" and type(r.id) == "string" then
            local qty = math.max(1, math.floor(tonumber(r.qty) or 1))
            local label = string.format("%s x%d", tostring(r.name), qty)
            local w = W.TextWidth(label) + 24
            if used > 0 and used + w < width then ImGui.SameLine() else used = 0 end
            used = used + w + 8
            if W.Button(label .. "##recent" .. i) then Inventory.Give(r.id, qty, r.name) end
            W.Tooltip(r.id)
        end
    end
end

---The quick ways to give items, without the browser (the Armory's own lists replace it).
function Inventory.DrawQuickGive()
    DrawRecent()
    DrawKits()
    DrawQuick()
    DrawCustomId()
end

function Inventory.Draw()
    DrawRecent()
    DrawKits()
    DrawQuick()
    DrawCustomId()
    DrawBrowser()
end

return Inventory
