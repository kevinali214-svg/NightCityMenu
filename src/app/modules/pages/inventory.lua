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
    { label = "Cyberware",    match = { "Cyb_" } },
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

function Inventory.Give(tdbid, qty, label)
    Core.WithPlayer("Give item", function(player)
        local id = type(tdbid) == "string" and TweakDBID.new(tdbid) or tdbid
        Game.GetTransactionSystem():GiveItem(player, ItemID.FromTDBID(id), qty)
        Core.Notify(string.format("Added %dx %s", qty, label or idString(id) or "item"))
    end)
end

-- Catalogue building -----------------------------------------------------------------------------------

function Inventory.StartBuild()
    local ok, records = pcall(function() return TweakDB:GetRecords("gamedataItem_Record") end)
    if not ok or not records then
        catalog.state = "failed"
        Core.Notify("Could not read the item database.", "error")
        return
    end
    catalog.records, catalog.index, catalog.items, catalog.state = records, 0, {}, "building"
    Core.Log("info", "Indexing " .. #records .. " item records")
end

local function IndexRecord(record)
    local id = record:GetID()
    local sid = idString(id)
    local name = ""
    pcall(function() name = Game.GetLocalizedTextByKey(record:DisplayName()) or "" end)
    if name == "" then return end                 -- unnamed records are mostly internal junk
    local itype = "?"
    pcall(function() itype = record:ItemType():Type().value end)
    local quality = ""
    pcall(function() quality = record:Quality():Type().value end)
    table.insert(catalog.items, {
        tdbid = id, sid = sid or "<unnamed record>", name = name, type = itype or "?", quality = quality or "",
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
        catalog.state, catalog.records = "ready", nil
        view.key = nil
        Core.Notify("Item catalogue ready: " .. #catalog.items .. " items.", "info")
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

local function Refilter()
    local key = view.query .. "|" .. view.category .. "|" .. #catalog.items .. "|" .. tostring(view.favRev)
    if key == view.key then return end
    view.key = key
    view.page = 0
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

local QUALITY_COLORS = {
    Common = { 0.75, 0.75, 0.75, 1 }, Uncommon = { 0.45, 0.85, 0.45, 1 }, Rare = { 0.35, 0.65, 1, 1 },
    Epic = { 0.75, 0.45, 1, 1 }, Legendary = { 1, 0.65, 0.15, 1 }, Iconic = { 1, 0.85, 0.2, 1 },
}

-- Drawing ----------------------------------------------------------------------------------------------

local function DrawQuick()
    for _, group in ipairs(QUICK) do
        W.Section(group.label)
        for i, entry in ipairs(group.items) do
            if i > 1 then ImGui.SameLine() end
            local exists = TweakDB:GetRecord(entry[2]) ~= nil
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
    view.customId = ImGui.InputTextWithHint("##customid", "e.g. Items.Preset_Lexington_Default", view.customId or "", 256)
    ImGui.SameLine()
    local valid = view.customId ~= "" and TweakDB:GetRecord(view.customId) ~= nil
    W.BeginDisabled(not valid)
    if W.Primary("Give##custom") then Inventory.Give(view.customId, view.quantity) end
    W.EndDisabled()
    if view.customId ~= "" then
        ImGui.SameLine()
        if valid then W.Chip("valid") else W.Chip("unknown ID", Theme.current.danger) end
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
    if used then view.quantity = Core.Clamp(qty, 1, 9999) end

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

function Inventory.Draw()
    DrawQuick()
    DrawCustomId()
    DrawBrowser()
end

return Inventory
