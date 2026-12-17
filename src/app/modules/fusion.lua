-- Night City Menu :: iconic perk fusion
-- Mixes the special effects of iconic weapons into a copy of another weapon: the copy is a new weapon
-- record (a clone of the original's record) whose effect lists carry the extra packages. The original
-- item is left alone.
--
-- How it holds together:
--   * A "recipe" is saved in config.json (Config.data.fusions): the record it copies, the packages it adds.
--   * The game only knows the new record while the menu is installed: every recipe is built again in
--     onInit, before a save is loaded, so the copies in a save find their record. Without the menu (or
--     without its config) those copies cannot be loaded by the game.
--   * Building is idempotent: the effect lists are always worked out from the original record plus the
--     recipe, never from what the copy held before, so a hot reload or a second build changes nothing.
--
-- What an effect is: an entry in a record's OnAttach / OnEquip list (a gameplay logic package). An
-- iconic weapon's specials sit on its own record or on one of its built-in parts, so both are read.

local ImGui = require("modules/gui")   -- guarded ImGui: scopes left open by an error get closed
local Core = require("modules/core")
local Config = require("modules/config")
local Theme = require("modules/theme")
local W = require("modules/widgets")
local ItemData = require("modules/itemdata")
local Inventory = require("modules/pages/inventory")
local Loot = require("modules/pages/loot")

local Fusion = {}

Fusion.PREFIX = "Items.NCM_Fusion_"
Fusion.MAX_PERKS = 12           -- hard cap on added effects per weapon, whatever the setting says
Fusion.MAX_RECIPES = 200
local FIELDS = { OnAttach = true, OnEquip = true }

-- Recipes ----------------------------------------------------------------------------------------------

---A short, stable name for a recipe: the same weapon and the same perks always give the same record.
local function Hash(s)
    local h = 5381
    for i = 1, #s do h = (h * 33 + s:byte(i)) % 4294967296 end
    return string.format("%08x", h)
end

---The recipe ID for a base record and a list of perks (order does not matter).
function Fusion.RecipeID(base, perks)
    local ids = {}
    for i, p in ipairs(perks) do ids[i] = p.field .. ":" .. p.id end
    table.sort(ids)
    return Fusion.PREFIX .. Hash(base .. "|" .. table.concat(ids, ","))
end

---The game's text with written-out line breaks ("\n") turned into real ones (recipes saved by 2.3.0 builds
---before this was fixed still hold them).
function Fusion.CleanText(s)
    if type(s) ~= "string" then return nil end
    return (s:gsub("\\n", "\n"))
end

---Packages every weapon of a class or handling type carries, not an iconic's special: stamina and weight
---handling (EquipmentGLP.*), the weapon class's own effects (Items.Base_*) and the smart-gun targeting.
local GENERIC = { ["Items.SmartWeaponTargetsPriorityQueues"] = true }
function Fusion.IsGeneric(id)
    id = tostring(id or "")
    return GENERIC[id] == true or id:find("^EquipmentGLP%.") ~= nil or id:find("^Items%.Base_") ~= nil
end

---A saved tier, or nil: quality 0..4 and plus 0..2.
local function SavedTier(q, p)
    q, p = tonumber(q), tonumber(p)
    if not q or q ~= q then return nil end
    return Core.Clamp(math.floor(q + 0.5), 0, 4), Core.Clamp(math.floor((p or 0) + 0.5), 0, 2)
end

local function ValidPerk(p)
    return type(p) == "table" and type(p.id) == "string" and p.id ~= "" and FIELDS[p.field] == true
end

---Drops anything in the saved recipes that could not be built (a hand-edited or damaged config.json).
function Fusion.Sanitize()
    local list = Config.data.fusions
    if type(list) ~= "table" then list = {} end
    local kept, seen = {}, {}
    for _, r in ipairs(list) do
        if #kept >= Fusion.MAX_RECIPES then break end
        if type(r) == "table" and type(r.id) == "string" and r.id:sub(1, #Fusion.PREFIX) == Fusion.PREFIX
            and type(r.base) == "string" and r.base ~= "" and r.base:sub(1, #Fusion.PREFIX) ~= Fusion.PREFIX
            and type(r.perks) == "table" and not seen[r.id] then
            local perks = {}
            for _, p in ipairs(r.perks) do
                if ValidPerk(p) and #perks < Fusion.MAX_PERKS then
                    perks[#perks + 1] = { id = p.id, field = p.field, text = Fusion.CleanText(p.text),
                                          from = type(p.from) == "string" and p.from or nil }
                end
            end
            if #perks > 0 then
                seen[r.id] = true
                local quality, plus = SavedTier(r.quality, r.plus)
                kept[#kept + 1] = { id = r.id, base = r.base, name = type(r.name) == "string" and r.name or r.base, perks = perks,
                                    quality = quality, plus = quality and plus or nil }
            end
        end
    end
    Config.data.fusions = kept
    return kept
end

---The saved recipe whose record is `id`, or nil.
function Fusion.Find(id)
    if type(id) ~= "string" then return nil end
    for _, r in ipairs(Config.data.fusions or {}) do
        if r.id == id then return r end
    end
    return nil
end

-- Building records -------------------------------------------------------------------------------------

---A TweakDBID's text name, or nil.
local function IdText(id)
    if type(id) == "string" then return id end
    local ok, s = pcall(function() return id.value end)
    if ok and type(s) == "string" and s ~= "" then return s end
    ok, s = pcall(function() return TDBID.ToStringDEBUG(id) end)
    if ok and type(s) == "string" and s ~= "" and not s:find("^<") then return s end
    return nil
end

---Makes the game know a recipe's record. Returns whether the record exists afterwards.
function Fusion.Build(recipe)
    if not (TweakDB and recipe and recipe.id and recipe.base) then return false end
    local exists = false
    pcall(function() exists = TweakDB:GetRecord(recipe.id) ~= nil end)
    if not exists then
        local made = false
        pcall(function() made = TweakDB:CloneRecord(recipe.id, recipe.base) == true end)
        pcall(function() exists = TweakDB:GetRecord(recipe.id) ~= nil end)
        if not (made or exists) then return false end
    end
    -- Each list: the original's, then the added packages it does not already have.
    for field in pairs(FIELDS) do
        local wanted = {}
        for _, p in ipairs(recipe.perks) do
            if p.field == field then wanted[#wanted + 1] = p.id end
        end
        local list, have = {}, {}
        pcall(function()
            local base = TweakDB:GetFlat(recipe.base .. "." .. field)
            if type(base) ~= "table" then return end
            for i = 1, #base do
                list[#list + 1] = base[i]
                have[Inventory.SlotKey(base[i])] = true
                local name = IdText(base[i])
                if name then have[name] = true end
            end
        end)
        for _, id in ipairs(wanted) do
            local ok, tdb = pcall(TweakDBID.new, id)
            if ok and tdb ~= nil and not (have[id] or have[Inventory.SlotKey(tdb)]) then
                list[#list + 1] = tdb
                have[id] = true
            end
        end
        -- The copy's list is set even when nothing was added: a rebuilt recipe must not keep an old list.
        local ok, err = pcall(function() TweakDB:SetFlat(recipe.id .. "." .. field, list) end)
        if not ok then Core.LogOnce("fusion " .. recipe.id .. " " .. field .. ": " .. tostring(err)) end
    end
    pcall(function() TweakDB:Update(recipe.id) end)
    return exists
end

---Builds every saved recipe. Runs in onInit, before a save is loaded; again on hot reload (harmless).
function Fusion.Init()
    local built, failed = 0, 0
    for _, r in ipairs(Fusion.Sanitize()) do
        -- Each on its own: a recipe that throws must not leave the ones after it unbuilt (their copies
        -- would then be missing from the save).
        local ok, made = pcall(Fusion.Build, r)
        if ok and made then built = built + 1 else failed = failed + 1 end
    end
    if built + failed > 0 then
        Core.Log(failed == 0 and "info" or "warn", string.format("Iconic perk fusions: %d weapon record(s) built%s", built,
            failed > 0 and (", " .. failed .. " could not be built (their original weapon may come from a mod that is no longer installed)") or ""))
    end
end

-- Reading perks ----------------------------------------------------------------------------------------

---"Items.Preset_Erebus_Blackwall_Effect" -> "Preset Erebus Blackwall Effect"
function Fusion.Pretty(id)
    local s = tostring(id or ""):gsub("^[%w_]+%.", ""):gsub("_", " "):gsub("(%l)(%u)", "%1 %2")
    return s
end

---Effect packages of a weapon record and of the parts built into it: { id, field, text, from, part }.
function Fusion.RecordPerks(sid, label)
    local out, seen = {}, {}
    local function addAll(record, part)
        for _, p in ipairs(ItemData.Packages(record)) do
            if not seen[p.field .. ":" .. p.id] then
                seen[p.field .. ":" .. p.id] = true
                p.from, p.part = label, part
                out[#out + 1] = p
            end
        end
    end
    local record
    pcall(function() record = TweakDB:GetRecord(sid) end)
    if record == nil then return out end
    addAll(record, nil)
    -- Built-in parts: an iconic weapon's own mod usually carries its special effect.
    pcall(function()
        local presets = record:SlotPartListPreset()
        if type(presets) ~= "table" then return end
        for i = 1, math.min(#presets, 24) do
            pcall(function()
                local part = presets[i]:ItemPartPreset()
                if part ~= nil then addAll(part, Fusion.Pretty(IdText(part:GetID()) or "built-in part")) end
            end)
        end
    end)
    return out
end

-- Editor state -----------------------------------------------------------------------------------------

local st = {
    forId = nil,          -- the ItemID the state below belongs to
    sid = nil,            -- record of the item being edited (read on the next update)
    recipe = nil,         -- its recipe when it is itself a fused copy
    own = nil,            -- keys of the packages it already has
    donor = nil,          -- catalogue entry of the iconic weapon being looked at
    donorPerks = nil,     -- its perks, minus the ones the edited weapon already has
    picked = {},          -- perks chosen for the next copy
    query = "",           -- search text of the iconic weapon list
    forging = false,      -- a forge is queued (stops a second click making a second copy)
    showForged = false,   -- the list of saved recipes is open
}
Fusion.state = st

local function Reset(id)
    st.forId, st.sid, st.recipe, st.own, st.donor, st.donorPerks, st.picked, st.forging = id, nil, nil, nil, nil, nil, {}, false
end

Core.OnSessionStart(function() Reset(nil) end)

local function Limit()
    return Core.Clamp(math.floor(tonumber(Config.data.values.fusionLimit) or 4), 1, Fusion.MAX_PERKS)
end

local function PerkKey(p) return p.field .. ":" .. p.id end

---Perks the next copy would carry: those of the edited weapon's own recipe, then the picked ones.
function Fusion.Planned()
    local out, seen = {}, {}
    for _, list in ipairs({ st.recipe and st.recipe.perks or {}, st.picked }) do
        for _, p in ipairs(list) do
            if not seen[PerkKey(p)] then seen[PerkKey(p)] = true; out[#out + 1] = p end
        end
    end
    return out
end

---Reads what the edited weapon is (deferred: talks to the game).
local function ReadTarget(id)
    local tdb
    pcall(function() tdb = ItemID.GetTDBID(id) end)
    local sid = tdb ~= nil and IdText(tdb) or nil
    if st.forId ~= id then return end
    st.sid = sid
    st.recipe = Fusion.Find(sid)
    st.own = {}
    -- What the original already applies is not offered again.
    local base = st.recipe and st.recipe.base or sid
    if base then
        for _, p in ipairs(Fusion.RecordPerks(base, "")) do st.own[PerkKey(p)] = true end
    end
end

---Looks at an iconic weapon's perks (catalogue entry).
function Fusion.ShowDonor(item)
    if type(item) ~= "table" then return end
    st.donor, st.donorPerks = item, nil
    Core.Defer("fusion donor", function()
        if st.donor ~= item then return end
        local sid = IdText(item.tdbid) or item.sid
        local all = Fusion.RecordPerks(sid, item.name)
        local own = st.own or {}
        local out = {}
        for _, p in ipairs(all) do
            if not own[PerkKey(p)] and not Fusion.IsGeneric(p.id) then out[#out + 1] = p end
        end
        -- Effects the game describes first: they are the ones a player recognises.
        table.sort(out, function(a, b)
            if (a.text ~= nil) ~= (b.text ~= nil) then return a.text ~= nil end
            return PerkKey(a) < PerkKey(b)
        end)
        st.donorPerks = out
        local described = 0
        for _, p in ipairs(out) do if p.text then described = described + 1 end end
        Core.Log("info", string.format("Fusion: %s offers %d effect(s), %d described by the game: %s", tostring(sid), #out, described,
            (function() local ids = {} for i, p in ipairs(out) do ids[i] = p.field .. ":" .. p.id end return table.concat(ids, ", ") end)()))
    end)
end

---Adds a perk to the next copy. Returns false when it is already there or the limit is reached.
function Fusion.Pick(p)
    if not ValidPerk(p) then return false end
    local planned = Fusion.Planned()
    for _, q in ipairs(planned) do if PerkKey(q) == PerkKey(p) then return false end end
    if #planned >= Limit() then
        Core.Notify(string.format("That is the limit of %d perks per weapon. Raise it in the Iconic perks section if you want more.", Limit()), "warn")
        return false
    end
    st.picked[#st.picked + 1] = { id = p.id, field = p.field, text = p.text, from = p.from }
    return true
end

function Fusion.Unpick(index)
    if st.picked[index] then table.remove(st.picked, index) end
end

-- Forging ----------------------------------------------------------------------------------------------

---Reads the tier of an owned item: quality 0..4 and plus 0..2, or nil.
local function TierOfOwned(player, id)
    local quality, plus
    pcall(function()
        local data = Game.GetTransactionSystem():GetItemData(player, id)
        local stats = data:GetStatsObjectID()
        local ss = Game.GetStatsSystem()
        quality = ss:GetStatValue(stats, gamedataStatType.Quality)
        plus = ss:GetStatValue(stats, gamedataStatType.IsItemPlus)
    end)
    if type(quality) ~= "number" then return nil end
    return Core.Clamp(math.floor(quality + 0.5), 0, 4), Core.Clamp(math.floor((tonumber(plus) or 0) + 0.5), 0, 2)
end

---Saves a recipe (replacing one with the same record) and builds it. Returns the recipe, or nil and why.
function Fusion.Save(base, name, perks, quality, plus)
    -- A copy is always made from an original: Sanitize drops a recipe whose base is itself a copy, and
    -- its weapons would then be lost at the next game start.
    if type(base) ~= "string" or base == "" or base:sub(1, #Fusion.PREFIX) == Fusion.PREFIX or #perks == 0 then
        return nil, "The game would not make a copy of this weapon with those perks."
    end
    local recipe = { base = base, name = name or base, perks = {} }
    recipe.quality, recipe.plus = SavedTier(quality, plus)
    for i = 1, math.min(#perks, Fusion.MAX_PERKS) do
        local p = perks[i]
        recipe.perks[i] = { id = p.id, field = p.field, text = p.text, from = p.from }
    end
    -- The ID is made from what is saved, so the record name always matches the perks it carries.
    recipe.id = Fusion.RecipeID(base, recipe.perks)
    local list = Config.data.fusions
    local index = #list + 1
    for i, r in ipairs(list) do
        if r.id == recipe.id then index = i break end
    end
    -- Checked before building: a record built but not saved would vanish from the save at the next start.
    if index > Fusion.MAX_RECIPES then
        return nil, string.format("You have %d forged weapons, the most the menu keeps. Forget one first.", Fusion.MAX_RECIPES)
    end
    if not Fusion.Build(recipe) then return nil, "The game would not make a copy of this weapon with those perks." end
    list[index] = recipe
    Config.Touch()
    return recipe
end

---Gives one copy of a recipe's weapon, at the tier the recipe was forged at (none saved: as the game makes it).
local function GiveCopy(player, recipe)
    local id = ItemID.FromTDBID(TweakDBID.new(recipe.id))
    Game.GetTransactionSystem():GiveItem(player, id, 1)
    local quality, plus = recipe.quality, recipe.plus or 0
    if quality then
        pcall(Loot.ApplyTier, player, id, quality, plus)
        -- Set again once the new item has settled, and logged: the first forged copies came out at the
        -- lowest tier although the tier was set right after the item was given.
        Core.After(1, "fusion tier", function()
            local p = Core.Player()
            if not p then return end
            local q0, p0 = TierOfOwned(p, id)
            if q0 ~= quality or p0 ~= plus then pcall(Loot.ApplyTier, p, id, quality, plus) end
            local q1, p1 = TierOfOwned(p, id)
            Core.Log(q1 == quality and p1 == plus and "info" or "warn", string.format(
                "Fusion tier: wanted %d+%d, after a second %s+%s, now %s+%s", quality, plus,
                tostring(q0), tostring(p0), tostring(q1), tostring(p1)))
        end)
    end
    return id
end

---Makes a copy of the weapon being edited with the planned perks, gives it and opens it in the editor.
function Fusion.Forge()
    local edit = Loot.edit
    if not edit.id or st.forging then return end
    local id = edit.id
    st.forging = true
    Core.Defer("fusion forge", function()
        st.forging = false
        local player = Core.Player()
        if not player then Core.Notify("Load a save first.", "warn") return end
        if Loot.edit.id ~= id or st.forId ~= id then return end
        if not st.sid then Core.Notify("This weapon's record could not be read, so it cannot be copied.", "warn") return end
        local perks = Fusion.Planned()
        if #st.picked == 0 or #perks == 0 then Core.Notify("Pick at least one perk to add first.", "warn") return end
        -- The limit may have been lowered after the perks were picked.
        if #perks > Limit() then
            Core.Notify(string.format("That is %d perks, over the limit of %d. Remove some or raise the limit.", #perks, Limit()), "warn")
            return
        end
        -- A forged copy whose recipe was forgotten no longer knows its original.
        if not st.recipe and st.sid:sub(1, #Fusion.PREFIX) == Fusion.PREFIX then
            Core.Notify("This forged weapon's recipe was forgotten, so it cannot be copied again. Forge from the original.", "warn")
            return
        end
        local base = st.recipe and st.recipe.base or st.sid
        local name = st.recipe and st.recipe.name or tostring(edit.name)
        local quality, plus = TierOfOwned(player, id)
        local recipe, why = Fusion.Save(base, name, perks, quality, plus)
        if not recipe then
            Core.Notify(why, "error")
            return
        end
        local ok, newId = pcall(GiveCopy, player, recipe)
        if not ok then
            Core.LogOnce("fusion give: " .. tostring(newId))
            Core.Notify("The perks are saved, but the game would not give the new copy. Use Give in the list of forged weapons.", "warn")
            return
        end
        Core.Notify(string.format("Forged %s with %d iconic perk(s). Your original is untouched.", name, #recipe.perks))
        Loot.Select(newId, name, edit.kind)
        Reset(newId)
        ReadTarget(newId)
    end)
end

---Puts every forged weapon the player carries back at its recipe's tier. Forged copies have been seen at
---the lowest tier after a game restart, so this runs a few seconds after each save is loaded.
function Fusion.RepairTiers(player)
    local list
    pcall(function()
        local a, b = Game.GetTransactionSystem():GetItemList(player)
        list = type(b) == "table" and b or a
    end)
    if type(list) ~= "table" then return 0, 0 end
    local checked, fixed = 0, 0
    for i = 1, math.min(#list, 4000) do
        pcall(function()
            local id = list[i]:GetID()
            local sid = IdText(ItemID.GetTDBID(id))
            if not sid or sid:sub(1, #Fusion.PREFIX) ~= Fusion.PREFIX then return end
            local recipe = Fusion.Find(sid)
            if not (recipe and recipe.quality) then return end
            checked = checked + 1
            local q, p = TierOfOwned(player, id)
            if q ~= recipe.quality or p ~= (recipe.plus or 0) then
                Loot.ApplyTier(player, id, recipe.quality, recipe.plus or 0)
                fixed = fixed + 1
            end
        end)
    end
    if fixed > 0 then
        Core.Log("info", string.format("Fusion tier: %d of %d forged weapon(s) were put back at their tier", fixed, checked))
    end
    return checked, fixed
end

Core.OnSessionStart(function()
    if #(Config.data.fusions or {}) == 0 then return end
    Core.After(5, "fusion tiers", function()
        local player = Core.Player()
        if player then Fusion.RepairTiers(player) end
    end)
end)

---Gives another copy of a saved recipe.
function Fusion.GiveAgain(recipe)
    if type(recipe) ~= "table" then return end
    Core.Defer("fusion give", function()
        Core.WithPlayer("Give forged weapon", function(player)
            if not Fusion.Build(recipe) then Core.Notify("The game no longer knows this weapon's original.", "warn") return end
            GiveCopy(player, recipe)
            Core.Notify("Added " .. tostring(recipe.name) .. " (forged).")
        end)
    end)
end

---Forgets a recipe. Copies of it that are in a save cannot be loaded after the next game start.
function Fusion.Forget(index)
    local list = Config.data.fusions
    if not list[index] then return end
    local name = tostring(list[index].name)
    table.remove(list, index)
    Config.Touch()
    Core.Notify(name .. " forgotten. Copies you own disappear the next time the game starts.", "info")
end

-- Drawing ----------------------------------------------------------------------------------------------

local function PerkLine(p)
    if p.text then ImGui.TextWrapped(Fusion.CleanText(p.text)) else W.Dim("Effect: " .. Fusion.Pretty(p.id)) end
end

-- The iconic weapons of the item list, and the ones matching the search: worked out again only when the
-- list or the search changes (the list holds ~20,000 items; scanning it every frame was the cost of this tab).
local donors = { items = nil, count = -1, all = nil, key = nil, shown = nil }

local function DonorList(catalogue, filter)
    if donors.items ~= catalogue.items or donors.count ~= #catalogue.items then
        local out = {}
        for _, item in ipairs(catalogue.items) do
            if item.iconic and tostring(item.type):sub(1, 4) == "Wea_" then out[#out + 1] = item end
        end
        donors.items, donors.count, donors.all, donors.key = catalogue.items, #catalogue.items, out, nil
    end
    if donors.key ~= filter then
        local out = {}
        for _, item in ipairs(donors.all) do
            if filter == "" or item.search:find(filter, 1, true) then
                out[#out + 1] = item
                if #out >= 60 then break end
            end
        end
        donors.key, donors.shown = filter, out
    end
    return donors.shown
end

local function DrawDonors()
    local catalogue = Inventory.Catalogue()
    if catalogue.state ~= "ready" then
        if catalogue.state == "building" then
            W.Dim("reading the game's item list...")
        elseif W.Button("Read the game's item list##fusion") then
            Core.Defer("item list", Inventory.StartBuild)
        end
        return
    end
    ImGui.SetNextItemWidth(240)
    local q, typed = ImGui.InputTextWithHint("##fusionsearch", "Search iconic weapons...", st.query, 64)
    if typed and type(q) == "string" then st.query = q end
    local filter = string.lower(st.query)
    local list = DonorList(catalogue, filter)
    local iconic = Inventory.QUALITY_COLORS.Iconic
    ImGui.BeginChild("##fusiondonors", 0, 150, true)
    for i, item in ipairs(list) do
        ImGui.PushID(i)
        local looking = st.donor == item
        if ImGui.SmallButton(looking and "Showing" or "Perks") and not looking then Fusion.ShowDonor(item) end
        ImGui.SameLine()
        local qc = Inventory.QUALITY_COLORS[item.quality] or iconic
        ImGui.TextColored(qc[1], qc[2], qc[3], 1, item.name)
        ImGui.SameLine()
        W.Dim("· " .. ItemData.Pretty(item.type))
        W.Tooltip(item.sid)
        ImGui.PopID()
    end
    if #list == 0 then W.Dim(filter == "" and "The game's list holds no iconic weapons." or "No iconic weapon matches that search.") end
    ImGui.EndChild()
end

local function DrawDonorPerks(planned, limit)
    if not st.donor then return end
    Theme.Text(Theme.current.accent, "From " .. tostring(st.donor.name))
    if not st.donorPerks then W.Dim("reading its effects...") return end
    if #st.donorPerks == 0 then
        W.Dim("It has no effects this weapon does not already have.")
        return
    end
    local inPlan = {}
    for _, p in ipairs(planned) do inPlan[PerkKey(p)] = true end
    local full = #planned >= limit
    for i, p in ipairs(st.donorPerks) do
        ImGui.PushID("dp" .. i)
        local have = inPlan[PerkKey(p)] == true
        W.BeginDisabled(have or full)
        if ImGui.SmallButton(have and "Added" or "Add") then Fusion.Pick(p) end
        W.EndDisabled()
        ImGui.SameLine()
        PerkLine(p)
        W.Tooltip(p.id .. (p.part and ("\non its built-in part: " .. p.part) or ""))
        ImGui.PopID()
        if i >= 40 then W.Dim(string.format("and %d more", #st.donorPerks - i)) break end
    end
end

-- Tooltip text of a saved recipe, made once (recipes are not changed in place: a new forge saves a new table).
local tips = setmetatable({}, { __mode = "k" })
local function RecipeTip(r)
    local tip = tips[r]
    if not tip then
        local lines = {}
        for j, p in ipairs(r.perks) do lines[j] = "- " .. (p.text or Fusion.Pretty(p.id)) .. (p.from and (" (" .. p.from .. ")") or "") end
        tip = table.concat(lines, "\n")
        tips[r] = tip
    end
    return tip
end

local function DrawForged(now)
    local list = Config.data.fusions or {}
    if #list == 0 then return end
    -- A plain show / hide button: older CET builds have no collapsing headers.
    if ImGui.SmallButton(string.format("%s forged weapons (%d)##fusionforged", st.showForged and "Hide" or "Show", #list)) then
        st.showForged = not st.showForged
    end
    if not st.showForged then return end
    local forget
    for i, r in ipairs(list) do
        ImGui.PushID("fr" .. i)
        if ImGui.SmallButton("Give") then Fusion.GiveAgain(r) end
        ImGui.SameLine()
        ImGui.Text(tostring(r.name))
        ImGui.SameLine()
        W.Dim(string.format("· %d perk(s)", #r.perks))
        if ImGui.IsItemHovered() then W.Tooltip(RecipeTip(r)) end
        ImGui.SameLine()
        -- Keyed by the record, not the row: a half-confirmed Forget must not move to the next recipe.
        if W.Confirm("fusionforget" .. tostring(r.id), "Forget", now, 70) then forget = i end
        W.Tooltip("Copies of it that you own disappear the next time the game starts.")
        ImGui.PopID()
    end
    -- After the loop: removing a row while the list is being drawn would skip the next one.
    if forget then Fusion.Forget(forget) end
end

---The Iconic perks section of the Armory's Editor tab, for the weapon being edited.
function Fusion.DrawSection(now)
    local edit = Loot.edit
    if not edit.id or tostring(edit.kind or ""):sub(1, 4) ~= "Wea_" then
        DrawForged(now)
        return
    end
    if st.forId ~= edit.id then
        Reset(edit.id)
        local id = edit.id
        Core.Defer("fusion target", function() ReadTarget(id) end)
    end

    W.Section("Iconic perks", "mix iconic effects into a copy of " .. tostring(edit.name))
    local planned = Fusion.Planned()          -- worked out once per frame, shared with the donor's list
    local limit = Limit()
    if st.recipe then
        W.Dim("This is a forged weapon. Its perks:")
        for _, p in ipairs(st.recipe.perks) do PerkLine(p) end
    end

    local v = Config.data.values
    local n, changed = W.Stepper("fusionlimit", limit, 1, Fusion.MAX_PERKS, 1, 50)
    if changed then v.fusionLimit = n; Config.Touch() end
    ImGui.SameLine()
    W.Dim(string.format("%d of %d perks", #planned, limit))
    W.Help("The most perks one weapon may carry. Every perk keeps running its own effect, so a long list can make "
        .. "fights behave oddly. Up to " .. Fusion.MAX_PERKS .. ".")

    if #st.picked > 0 then
        Theme.Text(Theme.current.accent2, "Adding to the copy")
        local drop
        for i, p in ipairs(st.picked) do
            ImGui.PushID("pk" .. i)
            if ImGui.SmallButton("Remove") then drop = i end
            ImGui.SameLine()
            PerkLine(p)
            W.Tooltip((p.from and ("from " .. p.from .. "\n") or "") .. p.id)
            ImGui.PopID()
        end
        if drop then Fusion.Unpick(drop) end
    end

    DrawDonors()
    DrawDonorPerks(planned, limit)

    local can = #st.picked > 0 and st.sid ~= nil and not st.forging
    W.BeginDisabled(not can)
    if W.Primary("Forge a copy with these perks", 240) and can then Fusion.Forge() end
    W.EndDisabled()
    W.Help("Makes a new copy of this weapon that also carries the picked perks, at the same tier, and opens it here. "
        .. "Your original is kept. Mods and attachments are not copied: install them on the new one. "
        .. "The copy only exists while Night City Menu is installed: without it, the game cannot load it from a save. "
        .. "Some perks are tied to their own weapon's mechanics and may not fire on another gun.")
    DrawForged(now)
end

return Fusion
