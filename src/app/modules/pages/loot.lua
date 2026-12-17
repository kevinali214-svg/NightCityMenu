-- Night City Menu :: loot
-- Loot spawner: rolls random items from the item catalogue and gives them to you or drops them at
-- your feet. Loot editor: changes the tier of a weapon or piece of clothing you own and installs or
-- removes the mods and attachments in its slots. Both are drawn by the Armory page (its Loot roll and
-- Editor tabs); this is no longer a page of its own.

local ImGui = require("modules/gui")   -- guarded ImGui: scopes left open by an error get closed
local Core = require("modules/core")
local Config = require("modules/config")
local Theme = require("modules/theme")
local W = require("modules/widgets")
local Inventory = require("modules/pages/inventory")

local Loot = {}

local function Values() return Config.data.values end

-- What can be rolled ---------------------------------------------------------------------------------------

Loot.KINDS = {
    { "Anything",           { "Wea_", "Clo_", "Cyb_", "Cyberware", "Prt_", "Con_", "Gad_", "Gen_CraftingMaterial" } },
    { "Weapons",            { "Wea_" } },
    { "Clothing",           { "Clo_" } },
    { "Cyberware",          { "Cyb_", "Cyberware" } },
    { "Mods & attachments", { "Prt_" } },
    { "Consumables",        { "Con_" } },
    { "Grenades",           { "Gad_" } },
    { "Crafting materials", { "Gen_CraftingMaterial" } },
}
Loot.RARITIES = { "Any rarity", "Common", "Uncommon", "Rare", "Epic", "Legendary", "Iconic" }

---Whether a catalogue item is of the wanted rarity (nil = any). Iconic is a tag on the weapon, not a quality.
function Loot.IsRarity(item, want)
    if want == nil then return true end
    if want == "Iconic" then return item.iconic == true or item.quality == "Iconic" end
    return item.quality == want
end
Loot.TIERS = { "As found", "Tier 1", "Tier 2", "Tier 3", "Tier 4", "Tier 5", "Tier 5+", "Tier 5++" }
local STACKS = { Con_ = true, Gad_ = true, Gen_ = true }     -- kinds that come several at a time

local function HasPrefix(itype, prefixes)
    for _, p in ipairs(prefixes) do
        if itype:sub(1, #p) == p then return true end
    end
    return false
end
Loot.HasPrefix = HasPrefix                                  -- the Armory filters with it too

local pool = { key = nil, items = {} }

---Catalogue items that match the chosen kind and rarity. Quest items are never rolled.
function Loot.Pool(kind, rarity)
    local catalogue = Inventory.Catalogue()
    local key = tostring(kind) .. "|" .. tostring(rarity) .. "|" .. #catalogue.items
    if pool.key == key then return pool.items end
    local prefixes = (Loot.KINDS[kind] or Loot.KINDS[1])[2]
    local want = rarity and rarity > 1 and Loot.RARITIES[rarity] or nil
    local out = {}
    for _, item in ipairs(catalogue.items) do
        if not item.quest and HasPrefix(item.type, prefixes) and Loot.IsRarity(item, want) then
            out[#out + 1] = item
        end
    end
    pool.key, pool.items = key, out
    return out
end

---Whether the item list is read. When it is not, reading starts and `again` is run once it is done,
---so the first press of a loot button is not thrown away. (Seen in game: the list was ready within
---the same second, and the press had to be repeated.) Gives up after about 15 seconds of frames.
local function CatalogueReady(again, tries)
    local catalogue = Inventory.Catalogue()
    if catalogue.state == "ready" then return true end
    if catalogue.state ~= "building" then Inventory.StartBuild() end
    -- The game's database could not be read (StartBuild said so): waiting would only try again every
    -- update for 15 seconds, with an error toast each time.
    if catalogue.state == "failed" then return false end
    tries = tries or 0
    if tries == 0 then Core.Notify("Reading the game's item list first: your loot follows in a moment.", "info") end
    if again and tries < 900 then
        Core.Defer("loot wait", function() again(tries + 1) end)
    elseif again then
        Core.Notify("The game's item list did not finish reading. Try the loot button again.", "warn")
    end
    return false
end

-- Tier ---------------------------------------------------------------------------------------------------

---Sets the tier of an item the player owns. quality 0..4 = tier 1..5; plus 0, 1 or 2.
local function ApplyTier(player, itemID, quality, plus)
    local data = Game.GetTransactionSystem():GetItemData(player, itemID)
    if data == nil then error("item not found in your inventory") end
    local stats = data:GetStatsObjectID()
    local ss = Game.GetStatsSystem()
    ss:RemoveAllModifiers(stats, gamedataStatType.Quality, true)
    ss:AddSavedModifier(stats, RPGManager.CreateStatModifier(gamedataStatType.Quality, gameStatModifierType.Additive, quality))
    pcall(function()
        ss:RemoveAllModifiers(stats, gamedataStatType.IsItemPlus, true)
        if plus > 0 then
            ss:AddSavedModifier(stats, RPGManager.CreateStatModifier(gamedataStatType.IsItemPlus, gameStatModifierType.Additive, plus))
        end
    end)
end

---Index into Loot.TIERS (2..8) -> quality, plus.
local function TierOf(index)
    if index <= 6 then return index - 2, 0 end
    return 4, index - 6
end

-- Spawner ------------------------------------------------------------------------------------------------

Loot.last = {}      -- names of what the last roll produced

local function Roll(count)
    local v = Values()
    local items = Loot.Pool(v.lootKind, v.lootRarity)
    if #items == 0 then return nil end
    local rolled = {}
    for i = 1, count do
        local item = items[math.random(#items)]
        local qty = STACKS[item.type:sub(1, 4)] and math.random(2, 8) or 1
        rolled[i] = { item = item, qty = qty }
    end
    return rolled
end

local function GiveRolled(player, rolled)
    local v = Values()
    local ts = Game.GetTransactionSystem()
    local given = {}
    Loot.last = {}
    for _, r in ipairs(rolled) do
        local ok, itemID = pcall(function()
            local id = ItemID.FromTDBID(r.item.tdbid)
            ts:GiveItem(player, id, r.qty)
            return id
        end)
        if ok and itemID ~= nil then
            given[#given + 1] = { id = itemID, qty = r.qty, item = r.item }
            Loot.last[#Loot.last + 1] = (r.qty > 1 and (r.qty .. "x ") or "") .. r.item.name
            local kind = r.item.type:sub(1, 4)
            -- The tier is checked against the list: config.json does not limit it (a hand-edited 99 is not a tier).
            if v.lootTier > 1 and v.lootTier <= #Loot.TIERS and (kind == "Wea_" or kind == "Clo_") then
                local quality, plus = TierOf(v.lootTier)
                pcall(ApplyTier, player, itemID, quality, plus)
            end
        end
    end
    return given
end

Loot.ApplyTier, Loot.TierOf = ApplyTier, TierOf

---Rolls loot straight into the inventory.
function Loot.Give(count, tries)
    Core.Defer("loot", function()
        local player = Core.Player()
        if not player then Core.Notify("Load a save first.", "warn") return end
        if not CatalogueReady(function(n) Loot.Give(count, n) end, tries) then return end
        local rolled = Roll(count)
        if not rolled then Core.Notify("Nothing in the game matches that kind and rarity.", "warn") return end
        local given = GiveRolled(player, rolled)
        Core.Notify(string.format("Loot: %d item(s) added to your inventory.", #given))
    end)
end

local function DropOne(lm, player, itemID, pos)
    if pcall(function() lm:SpawnItemDrop(player, itemID, pos) end) then return true end
    return pcall(function() lm:SpawnItemDrop(player, itemID, pos, Quaternion.new(0, 0, 0, 1)) end)
end

---Drops one item the player owns on the ground in front of them. Returns whether the game took the request.
function Loot.DropOwned(player, itemID)
    local here, f = player:GetWorldPosition(), player:GetWorldForward()
    return DropOne(Game.GetLootManager(), player, itemID, Vector4.new(here.x + f.x * 2, here.y + f.y * 2, here.z + 0.4, 1))
end

---Rolls loot and drops it on the ground in front of the player.
function Loot.Drop(count, tries)
    Core.Defer("loot drop", function()
        local player = Core.Player()
        if not player then Core.Notify("Load a save first.", "warn") return end
        if not CatalogueReady(function(n) Loot.Drop(count, n) end, tries) then return end
        local rolled = Roll(count)
        if not rolled then Core.Notify("Nothing in the game matches that kind and rarity.", "warn") return end

        -- The game drops items out of somebody's inventory, so they are given to you first.
        local given = GiveRolled(player, rolled)
        local here, f = player:GetWorldPosition(), player:GetWorldForward()
        local lm = Game.GetLootManager()
        local ts = Game.GetTransactionSystem()
        local function Have(id)
            local ok, n = pcall(function() return ts:GetItemQuantity(player, id) end)
            return ok and type(n) == "number" and n or nil
        end
        local dropped = 0
        for i, g in ipairs(given) do
            g.before = Have(g.id)
            local angle = i * 2.4                               -- spread around a spot 2 m ahead
            local radius = 0.25 + 0.12 * math.sqrt(i)
            local pos = Vector4.new(here.x + f.x * 2 + math.cos(angle) * radius, here.y + f.y * 2 + math.sin(angle) * radius,
                here.z + 0.4, 1)
            g.sent = DropOne(lm, player, g.id, pos)
            if g.sent then dropped = dropped + 1 end
        end
        if dropped == 0 and #given > 0 then
            Core.LogOnce("loot drop: the game refused SpawnItemDrop")
            Core.Notify("Dropping loot does not work in this game version: the items are in your inventory instead.", "error")
            return
        end
        -- The drop takes a moment. Then count what really left the inventory, so nothing is called dropped that was not.
        Core.After(0.6, "loot drop check", function()
            local out, kept = 0, 0
            for _, g in ipairs(given) do
                local now = Have(g.id)
                local left
                if g.before and now then left = now < g.before else left = g.sent end
                if left then out = out + 1 else kept = kept + 1 end
            end
            if kept == 0 then
                Core.Notify(string.format("Loot: %d item(s) dropped in front of you.", out))
            elseif out == 0 then
                Core.Notify(string.format("Loot: the game did not drop them, so all %d item(s) are in your inventory.", kept), "warn")
            else
                Core.Notify(string.format("Loot: %d dropped in front of you, %d stayed in your inventory.", out, kept), "warn")
            end
        end)
    end)
end

-- Editor: which item ------------------------------------------------------------------------------------

-- row: the entry of the "my gear" list that is open (marked there), rowShown: it was scrolled into view.
local edit = { id = nil, name = nil, kind = nil, slots = nil, mine = nil, picking = nil, query = "", filter = "", row = nil, rowShown = false }
Loot.edit = edit

-- A different save is a different inventory: nothing picked before means anything now.
Core.OnSessionStart(function()
    edit.id, edit.name, edit.kind, edit.slots, edit.mine, edit.picking, edit.row = nil, nil, nil, nil, nil, nil, nil
    Loot.last = {}
end)

local function Owned(player, itemID)
    local ok, data = pcall(function() return Game.GetTransactionSystem():GetItemData(player, itemID) end)
    return not ok or data ~= nil      -- only a definite "not there" counts
end

---The item being edited is gone (sold, dropped, dismantled): say so and clear the editor.
local function Gone()
    Core.Notify(tostring(edit.name) .. " is no longer in your inventory. Pick an item again.", "warn")
    edit.id, edit.name, edit.kind, edit.slots, edit.picking, edit.row = nil, nil, nil, nil, nil, nil
end

local function TdbOf(itemID)
    local ok, tdb = pcall(function() return ItemID.GetTDBID(itemID) end)
    if ok and tdb ~= nil then return tdb end
    return itemID.id
end

local function Describe(itemID)
    local name, kind = "item", ""
    pcall(function()
        local record = TweakDB:GetRecord(TdbOf(itemID))
        local n = Game.GetLocalizedTextByKey(record:DisplayName())
        if type(n) == "string" and n ~= "" then name = n end
        local t = record:ItemType():Type().value
        if type(t) == "string" then kind = t end
    end)
    return name, kind
end

local function Modification()
    return Game.GetScriptableSystemsContainer():Get("ItemModificationSystem")
end

local function SlotLabel(slotID, index)
    local label
    pcall(function()
        local s = slotID.value
        if type(s) == "string" and s ~= "" then
            -- "AttachmentSlots.Smart_Handgun_WeaponMod1" reads as "Smart Handgun Weapon Mod 1"
            label = (s:gsub("^AttachmentSlots%.", ""):gsub("_", " "):gsub("(%l)(%u)", "%1 %2"):gsub("(%a)(%d)", "%1 %2"))
        end
    end)
    return label or ("Slot " .. index)
end

---Reads the slots of the item being edited: { id, key, label, part (ItemID or nil), partName }.
function Loot.ReadSlots()
    edit.slots = {}
    local player = Core.Player()
    if not (player and edit.id) then return end
    local ok, err = pcall(function()
        local list = ItemModificationSystem.GetAllSlots(player, edit.id)
        for i = 1, math.min(#list, 24) do
            local s = list[i]
            local slot = { id = s.slotID, key = Inventory.SlotKey(s.slotID), label = SlotLabel(s.slotID, i) }
            pcall(function()
                if ItemID.IsValid(s.installedPart) == true then
                    slot.part = s.installedPart
                    slot.partName = Describe(s.installedPart)
                end
            end)
            -- A weapon's own built-in parts (receiver, barrel, magazine) sit in slots too. They have no
            -- name in the game and taking them out breaks the weapon, so they are not offered.
            if not (slot.part and slot.partName == "item") then edit.slots[#edit.slots + 1] = slot end
        end
    end)
    if not ok then Core.LogOnce("loot editor slots: " .. tostring(err)) end
end

function Loot.Select(itemID, name, kind)
    if itemID == nil then return end
    -- Anything else opened (the weapon in hand, a forged copy, Give & edit) unmarks the list row, or that
    -- row would still read "Editing" and could not be picked again.
    if not (edit.row and edit.row.id == itemID) then edit.row = nil end
    edit.id, edit.picking = itemID, nil
    if name then edit.name, edit.kind = name, kind or "" else edit.name, edit.kind = Describe(itemID) end
    Loot.ReadSlots()
end

function Loot.SelectInHand()
    Core.Defer("loot editor", function()
        local player = Core.Player()
        if not player then Core.Notify("Load a save first.", "warn") return end
        local id
        pcall(function()
            local weapon = player:GetActiveWeapon()
            if weapon ~= nil then id = weapon:GetItemID() end
        end)
        if id == nil then Core.Notify("Draw a weapon first.", "warn") return end
        Loot.Select(id)
        Core.Notify("Editing " .. tostring(edit.name) .. ".", "info")
    end)
end

---Lists the weapons and clothing the player carries.
function Loot.LoadMine()
    Core.Defer("loot editor list", function()
        local player = Core.Player()
        if not player then Core.Notify("Load a save first.", "warn") return end
        local out = {}
        local ok, err = pcall(function()
            local a, b = Game.GetTransactionSystem():GetItemList(player)
            local list = type(b) == "table" and b or a
            for i = 1, math.min(#list, 4000) do
                pcall(function()
                    local id = list[i]:GetID()
                    local name, kind = Describe(id)
                    local prefix = kind:sub(1, 4)
                    if prefix == "Wea_" or prefix == "Clo_" then
                        local quality = ""
                        pcall(function() quality = tostring(RPGManager.GetItemDataQuality(list[i]).value) end)
                        -- "Wea_AssaultRifle" -> "Assault rifle", made once here instead of on every frame.
                        local shown = kind:gsub("^%a+_", ""):gsub("(%l)(%u)", function(a, b) return a .. " " .. b:lower() end)
                        out[#out + 1] = { id = id, name = name, kind = kind, quality = quality,
                                          about = "· " .. shown .. (quality ~= "" and (" · " .. quality) or ""),
                                          search = string.lower(name .. " " .. kind) }
                    end
                end)
            end
        end)
        if not ok then
            Core.LogOnce("loot editor list: " .. tostring(err))
            Core.Notify("Reading your inventory does not work in this game version.", "error")
            return
        end
        table.sort(out, function(x, y) return x.name < y.name end)
        edit.mine = out
        Core.Notify(string.format("%d weapons and clothes found.", #out), "info")
    end)
end

-- Editor: changes ----------------------------------------------------------------------------------------

function Loot.SetTier(index)
    if not edit.id or index < 2 or index > #Loot.TIERS then return end
    Core.Defer("set tier", function()
        local player = Core.Player()
        if not player then Core.Notify("Load a save first.", "warn") return end
        if not edit.id then return end
        if not Owned(player, edit.id) then Gone() return end
        local quality, plus = TierOf(index)
        local ok, err = pcall(ApplyTier, player, edit.id, quality, plus)
        if ok then
            Core.Notify(string.format("%s is now %s. Holster and draw it again to refresh its stats.", tostring(edit.name), Loot.TIERS[index]))
        else
            Core.LogOnce("set tier: " .. tostring(err))
            Core.Notify("Changing the tier does not work on this item or game version.", "error")
        end
    end)
end

local function FindSlot(key)
    for _, s in ipairs(edit.slots or {}) do
        if s.key == key then return s end
    end
    return nil
end

local function Reread()
    Core.After(0.4, "loot editor refresh", function() Core.TryQuiet("loot editor refresh", Loot.ReadSlots) end)
end

---Installs a catalogue part into slot `index` of the item being edited (replacing what is there).
function Loot.Install(index, item)
    local picked = edit.slots and edit.slots[index]
    if not (picked and item and edit.id) then return end
    Core.Defer("install part", function()
        local player = Core.Player()
        if not player then Core.Notify("Load a save first.", "warn") return end
        if not edit.id then return end
        if not Owned(player, edit.id) then Gone() return end
        -- Read the slots again first: the item may have been changed in the game's own screens meanwhile.
        Loot.ReadSlots()
        local slot = FindSlot(picked.key)
        if not slot then Core.Notify("That slot is no longer on this item.", "warn") return end
        local want = Inventory.SlotKey(item.tdbid)
        local ok, err = pcall(function()
            local part = ItemID.FromTDBID(item.tdbid)
            Game.GetTransactionSystem():GiveItem(player, part, 1)
            local request = slot.part and SwapItemPart.new() or InstallItemPart.new()
            request:Set(player, edit.id, part, slot.id)
            Modification():QueueRequest(request)
        end)
        if ok then
            edit.picking = nil
            -- The game handles the request a moment later and may turn it down: report what really happened.
            Core.After(0.5, "install check", function()
                Core.TryQuiet("loot editor refresh", Loot.ReadSlots)
                local after = FindSlot(slot.key)
                local got = after and after.part and Inventory.SlotKey(TdbOf(after.part)) or nil
                if got == want then
                    Core.Notify(string.format("%s installed in %s.", item.name, slot.label))
                else
                    Core.Notify(string.format("The game did not accept %s for %s. The part was left in your inventory.", item.name, slot.label), "warn")
                end
            end)
        else
            Core.LogOnce("install part: " .. tostring(err))
            Core.Notify("Installing parts does not work in this game version.", "error")
        end
    end)
end

function Loot.RemovePart(index)
    local slot = edit.slots and edit.slots[index]
    if not (slot and slot.part and edit.id) then return end
    Core.Defer("remove part", function()
        local player = Core.Player()
        if not player then Core.Notify("Load a save first.", "warn") return end
        if not edit.id then return end
        if not Owned(player, edit.id) then Gone() return end
        local ok, err = pcall(function()
            local request = RemoveItemPart.new()
            request:Set(player, edit.id, slot.id)
            Modification():QueueRequest(request)
        end)
        if ok then
            Core.Notify(string.format("%s emptied.", slot.label), "info")
            Reread()
        else
            Core.LogOnce("remove part: " .. tostring(err))
            Core.Notify("Removing parts does not work in this game version.", "error")
        end
    end)
end

---Catalogue parts that fit a slot, filtered by the search text.
local partsCache = { key = nil, list = nil }
function Loot.PartsFor(slot, query)
    local q = string.lower(query or "")
    local items = Inventory.Catalogue().items
    local key = slot.key .. "|" .. q .. "|" .. #items
    if partsCache.key == key then return partsCache.list end
    local out = {}
    partsCache.key, partsCache.list = key, out
    for _, item in ipairs(items) do
        if item.slots and item.slots[slot.key] and (q == "" or item.search:find(q, 1, true)) then
            out[#out + 1] = item
            if #out >= 200 then break end
        end
    end
    return out
end

-- Drawing ------------------------------------------------------------------------------------------------

local function Labels(list)
    local out = {}
    for i, e in ipairs(list) do out[i] = type(e) == "table" and e[1] or e end
    return out
end

local function ComboValue(label, key, items, width)
    local v = Values()
    ImGui.SetNextItemWidth(width or 180)
    local index, changed = ImGui.Combo(label, (v[key] or 1) - 1, items, #items)
    if changed and type(index) == "number" then v[key] = index + 1; Config.Touch() end
end

local function DrawSpawner()
    W.Section("Loot spawner", "random gear, on the ground or straight into your bags")
    local v = Values()
    ComboValue("##lootkind", "lootKind", Labels(Loot.KINDS))
    ImGui.SameLine()
    ComboValue("##lootrarity", "lootRarity", Loot.RARITIES, 150)
    ImGui.SameLine()
    ComboValue("##loottier", "lootTier", Loot.TIERS, 130)
    W.Tooltip("Tier forced onto rolled weapons and clothing.")
    ImGui.SetNextItemWidth(220)
    local count, used = ImGui.SliderInt("##lootcount", v.lootCount, 1, 30, "%d item(s)")
    if used and type(count) == "number" then v.lootCount = count; Config.Touch() end
    ImGui.SameLine()
    if W.Primary("Drop loot", 120) then Loot.Drop(v.lootCount) end
    ImGui.SameLine()
    if W.Button("Give to me", 120) then Loot.Give(v.lootCount) end

    local catalogue = Inventory.Catalogue()
    if catalogue.state == "ready" then
        W.Dim(string.format("%d items match", #Loot.Pool(v.lootKind, v.lootRarity)))
    elseif catalogue.state == "building" then
        W.Dim("reading the game's item list...")
    else
        W.Dim("the game's item list is read the first time you roll")
    end
    if #Loot.last > 0 then W.Wrapped("Last roll: " .. table.concat(Loot.last, ", ")) end
    W.Help("Quest items are never rolled. Dropped loot lands about 2 m in front of you.")
end

local function DrawPicker(index, slot)
    local catalogue = Inventory.Catalogue()
    if catalogue.state ~= "ready" then
        if catalogue.state == "building" then
            W.Dim("reading the game's item list...")
        elseif W.Button("Read the game's item list##parts") then
            Core.Defer("item list", Inventory.StartBuild)
        end
        return
    end
    ImGui.SetNextItemWidth(240)
    local q, changed = ImGui.InputTextWithHint("##partsearch", "Search parts for " .. slot.label .. "...", edit.query, 64)
    if changed and type(q) == "string" then edit.query = q end
    local parts = Loot.PartsFor(slot, edit.query)
    if #parts == 0 then
        W.Dim(edit.query ~= "" and "No part for this slot matches your search." or "No part in the game is made for this slot.")
        return
    end
    if #parts >= 200 then W.Dim("Showing the first 200. Search to narrow it down.") end
    ImGui.BeginChild("##parts", 0, 180, true)
    for i, item in ipairs(parts) do
        ImGui.PushID(i)
        if ImGui.SmallButton("Install") then Loot.Install(index, item) end
        ImGui.SameLine()
        ImGui.Text(item.name)
        if item.quality ~= "" then
            ImGui.SameLine()
            W.Dim("· " .. item.quality)
        end
        W.Tooltip(item.sid)
        ImGui.PopID()
    end
    ImGui.EndChild()
end

local function DrawEditor(now)
    W.Section("Loot editor", edit.id and tostring(edit.name) or "pick something you own")
    if W.Primary("Weapon in my hands", 170) then Loot.SelectInHand() end
    ImGui.SameLine()
    if W.Button(edit.mine and "Refresh my gear" or "List my gear", 150) then Loot.LoadMine() end

    if edit.mine then
        ImGui.SameLine()
        ImGui.SetNextItemWidth(200)
        local q, changed = ImGui.InputTextWithHint("##gearsearch", "Search my gear...", edit.filter, 64)
        if changed and type(q) == "string" then edit.filter = q end
        local filter = string.lower(edit.filter)
        -- Room for a real list while choosing; a short one once an item is open below it.
        local colors = Inventory.QUALITY_COLORS or {}
        local shown = 0
        -- While choosing, the list takes the room the window has (seen in game: eleven rows above an
        -- empty page).
        local listH = 380
        if not edit.id then
            local _, room = ImGui.GetContentRegionAvail()
            if type(room) == "number" and room == room then listH = Core.Clamp(room - 14, 380, 1400) end
        end
        ImGui.BeginChild("##gear", 0, edit.id and 150 or listH, true)
        for i, g in ipairs(edit.mine) do
            if filter == "" or g.search:find(filter, 1, true) then
                ImGui.PushID(i)
                -- The row being edited is marked, and brought into view once when the list shrinks.
                local editing = edit.id ~= nil and edit.row == g
                if ImGui.SmallButton(editing and "Editing" or "Edit") and not editing then
                    local pick = g
                    edit.row, edit.rowShown = pick, false
                    Core.Defer("loot editor", function() Loot.Select(pick.id, pick.name, pick.kind) end)
                end
                if editing and not edit.rowShown then
                    edit.rowShown = true
                    pcall(ImGui.SetScrollHereY, 0.5)
                end
                ImGui.SameLine()
                local col = colors[g.quality]
                local label = (editing and "> " or "") .. g.name
                if col then ImGui.TextColored(col[1], col[2], col[3], col[4], label) else ImGui.Text(label) end
                ImGui.SameLine()
                W.Dim(g.about)
                ImGui.PopID()
                shown = shown + 1
            end
        end
        if shown == 0 then
            W.Dim(#edit.mine == 0 and "You carry no weapons or clothing." or "Nothing you carry matches that search.")
        end
        ImGui.EndChild()
    end

    if not edit.id then
        W.Help("Pick the weapon you are holding, or list your weapons and clothing and choose one.")
        return
    end

    W.Section("Tier", tostring(edit.name))
    for i = 2, #Loot.TIERS do
        if i > 2 then ImGui.SameLine() end
        if W.Button(Loot.TIERS[i] .. "##tier", 82) then Loot.SetTier(i) end
    end

    W.Section("Mods & attachments", edit.slots and (#edit.slots .. " slot(s)") or "")
    if not edit.slots or #edit.slots == 0 then
        W.Dim("This item has no slots, or the game did not list them.")
        if ImGui.SmallButton("Look again##slots") then Core.Defer("slots", Loot.ReadSlots) end
        return
    end
    -- The label column is as wide as the longest slot name (seen in game: "Smart Handgun Weapon M.").
    local labelW = 160
    for _, slot in ipairs(edit.slots) do labelW = math.max(labelW, W.TextWidth(tostring(slot.label)) + 18) end
    labelW = math.min(labelW, 420)
    for i, slot in ipairs(edit.slots) do
        ImGui.PushID(i)
        ImGui.AlignTextToFramePadding()
        Theme.Text(Theme.current.accent, W.Fit(slot.label, labelW - 12))
        W.Tooltip(slot.label)
        ImGui.SameLine(labelW)
        if slot.part then ImGui.Text(slot.partName or "installed") else W.Dim("empty") end
        ImGui.SameLine()
        if ImGui.SmallButton(edit.picking == i and "Close" or (slot.part and "Replace" or "Install")) then
            edit.picking = edit.picking ~= i and i or nil
            edit.query = ""
        end
        if slot.part then
            ImGui.SameLine()
            if W.Confirm("rmpart" .. i, "Remove", now, 80) then Loot.RemovePart(i) end
        end
        if edit.picking == i then DrawPicker(i, slot) end
        ImGui.PopID()
    end
    if ImGui.SmallButton("Read slots again##slots") then Core.Defer("slots", Loot.ReadSlots) end
    W.Tooltip("Use this after changing the item in the game's own inventory screen.")
    W.Help("Parts are created for you, so nothing has to be in your inventory. A removed part may be destroyed, as when you swap mods in the game.")
end

Loot.DrawEditor = DrawEditor
Loot.DrawSpawner = DrawSpawner

return Loot
