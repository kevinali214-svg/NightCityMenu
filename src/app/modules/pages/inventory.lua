-- Night City Menu :: inventory
-- The item catalogue (every item record in TweakDB, read a slice per frame so it never freezes the game)
-- and the Armory's Quick give tab: recently given, kits, component presets and give by ID. The Armory's
-- own lists replaced the item browser that used to be here; this is no longer a page of its own.

local ImGui = require("modules/gui")   -- guarded ImGui: scopes left open by an error get closed
local Core = require("modules/core")
local Config = require("modules/config")
local Theme = require("modules/theme")
local W = require("modules/widgets")

local Inventory = {}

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
local view = { quantity = 1, customId = "" }     -- the "By TweakDB ID" row
local PER_FRAME = 250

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
        -- Forged copies (modules/fusion.lua) are the player's own records, not game items: given from the Editor only.
        if sid:sub(1, 17) == "Items.NCM_Fusion_" then return end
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

Inventory.QUALITY_COLORS = {
    Common = { 0.75, 0.75, 0.75, 1 }, Uncommon = { 0.45, 0.85, 0.45, 1 }, Rare = { 0.35, 0.65, 1, 1 },
    Epic = { 0.75, 0.45, 1, 1 }, Legendary = { 1, 0.65, 0.15, 1 }, Iconic = { 1, 0.85, 0.2, 1 },
}

-- Drawing ----------------------------------------------------------------------------------------------

-- What a record ID is, remembered: asking the game ten times a frame is wasteful.
-- false = no such record, "item" = an item, "other" = a record that is not an item (a vehicle or
-- character, which cannot be given).
local known, knownCount = {}, 0
local function Lookup(id)
    local v = known[id]
    if v == nil then
        local ok, rec = pcall(function() return TweakDB:GetRecord(id) end)
        v = false
        if ok and rec ~= nil then
            local okA, is = pcall(function() return rec:IsA("gamedataItem_Record") end)
            v = (okA and is == false) and "other" or "item"
        end
        if knownCount > 200 then known, knownCount = {}, 0 end
        known[id], knownCount = v, knownCount + 1
    end
    return v
end

local function Known(id) return Lookup(id) ~= false end

local function DrawQuick()
    for _, group in ipairs(QUICK) do
        W.Section(group.label)
        for i, entry in ipairs(group.items) do
            if i > 1 then ImGui.SameLine() end
            local exists = Known(entry[2])
            W.BeginDisabled(not exists)
            -- "and exists": without ImGui.BeginDisabled (older CET) a greyed button still clicks.
            if W.Button(entry[1] .. " x100##" .. entry[2]) and exists then Inventory.Give(entry[2], 100, entry[1] .. " component") end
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
    local what = id ~= "" and Lookup(id) or false
    local exists, valid = what ~= false, what == "item"
    W.BeginDisabled(not valid)
    if W.Primary("Give##custom") and valid then Inventory.Give(id, view.quantity) end
    W.EndDisabled()
    if id ~= "" then
        ImGui.SameLine()
        if valid then W.Chip("valid") elseif exists then W.Chip("not an item", Theme.current.danger)
        else W.Chip("unknown ID", Theme.current.danger) end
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

return Inventory
