-- Night City Menu :: Progression page (level, street cred, points, skills, money)

local ImGui = require("modules/gui")   -- guarded ImGui: scopes left open by an error get closed
local Core = require("modules/core")
local Config = require("modules/config")
local W = require("modules/widgets")

local Progression = {}

local function DevData(player)
    return PlayerDevelopmentSystem.GetInstance(player):GetDevelopmentData(player)
end

-- An editor row keeps a "draft" value the user edits; it is re-read from the game when it is not dirty.
local function Editor(def)
    def.draft = nil
    def.dirty = false
    return def
end

local rows = nil
local function Rows()
    if rows then return rows end
    local function prof(label, typeName, max)
        return Editor({
            label = label, min = 1, max = max,
            read = function(p) return DevData(p):GetProficiencyLevel(gamedataProficiencyType[typeName]) end,
            write = function(p, v)
                if typeName == "Level" or typeName == "StreetCred" then
                    Game.SetLevel(typeName, v, 1)
                else
                    DevData(p):SetLevel(gamedataProficiencyType[typeName], v, telemetryLevelGainReason.Ignore)
                end
            end,
        })
    end
    local function points(label, typeName)
        return Editor({
            label = label, min = 0, max = 999,
            read = function(p) return DevData(p):GetDevPoints(gamedataDevelopmentPointType[typeName]) end,
            -- The game can only add/remove points; setting directly would forget points already spent.
            write = function(p, v, cur) DevData(p):AddDevelopmentPoints(v - cur, gamedataDevelopmentPointType[typeName]) end,
        })
    end

    rows = {
        { title = "Character", items = {
            prof("Level", "Level", 60),
            prof("Street Cred", "StreetCred", 50),
        } },
        { title = "Unspent points", items = {
            points("Attribute points", "Attribute"),
            points("Perk points", "Primary"),
            points("Relic points", "Espionage"),
        } },
        { title = "Skills", items = {
            prof("Headhunter", "CoolSkill", 60),
            prof("Netrunner", "IntelligenceSkill", 60),
            prof("Shinobi", "ReflexesSkill", 60),
            prof("Solo", "StrengthSkill", 60),
            prof("Engineer", "TechnicalAbilitySkill", 60),
        } },
    }
    return rows
end

-- Reading a row asks the game's development system, so it is done twice a second rather than every frame.
local READ_EVERY = 0.5

local function Current(player, row)
    if row.readAt == nil or Core.time - row.readAt >= READ_EVERY or Core.time < row.readAt then
        local okRead, value = pcall(row.read, player)
        row.current = (okRead and type(value) == "number") and value or nil
        row.readAt = Core.time
    end
    return row.current
end

local function Forget(dropDrafts)
    if not rows then return end
    for _, group in ipairs(rows) do
        for _, row in ipairs(group.items) do
            row.readAt = nil
            if dropDrafts then row.dirty, row.draft = false, nil end
        end
    end
end

-- Another save has other numbers: drafts typed for the last one must not be applied to it.
Core.OnSessionStart(function() Forget(true) end)

---Writes the edited rows of one group. Runs on the next game update, not while the overlay is drawn.
local function ApplyGroup(group)
    local pending = {}
    for _, row in ipairs(group.items) do
        if row.dirty then pending[#pending + 1] = { row = row, value = row.draft }; row.dirty = false end
    end
    if #pending == 0 then return end
    Core.Defer("progression", function()
        local player = Core.Player()
        if not player then Core.Notify("Load a save first.", "warn") return end
        local changes = {}
        for _, p in ipairs(pending) do
            local okRead, current = pcall(p.row.read, player)
            local ok = Core.Try(p.row.label, p.row.write, player, p.value, (okRead and type(current) == "number") and current or 0)
            if ok then changes[#changes + 1] = p.row.label .. " " .. p.value end
            p.row.readAt = nil
        end
        if #changes > 0 then Core.Notify(table.concat(changes, ", ")) end
    end)
end

local function DrawGroup(player, group)
    W.Section(group.title)
    local anyDirty = false
    for _, row in ipairs(group.items) do
        local current = Current(player, row)

        if not row.dirty then row.draft = current or row.min end

        ImGui.PushID(row.label)
        ImGui.AlignTextToFramePadding()
        ImGui.Text(row.label)
        ImGui.SameLine(170)
        if current == nil then
            W.Dim("unavailable in this game version")
        else
            local v, changed = W.Stepper("st", row.draft, row.min, row.max, 1, 70)
            if changed then row.draft = v; row.dirty = (v ~= current) end
            ImGui.SameLine()
            ImGui.SetNextItemWidth(160)
            local s, used = ImGui.SliderInt("##sl", row.draft, row.min, row.max)
            if used then row.draft = s; row.dirty = (s ~= current) end
            ImGui.SameLine()
            if ImGui.SmallButton("Max") then row.draft = row.max; row.dirty = (row.max ~= current) end
            if row.dirty then
                ImGui.SameLine()
                W.Chip(string.format("%d -> %d", current, row.draft))
                anyDirty = true
            end
        end
        ImGui.PopID()
    end

    if anyDirty then
        if W.Primary("Apply##" .. group.title, 120) then ApplyGroup(group) end
        ImGui.SameLine()
        if W.Button("Revert##" .. group.title) then
            for _, row in ipairs(group.items) do row.dirty = false end
        end
    end
end

-- Money ------------------------------------------------------------------------------------------------

local function MoneyId() return ItemID.FromTDBID(TweakDBID.new("Items.money")) end

function Progression.AddMoney(amount)
    if type(amount) ~= "number" or amount == 0 then return end
    Core.Defer("money", function() Progression.AddMoneyNow(amount) end)
end

function Progression.AddMoneyNow(amount)
    Core.WithPlayer("Money", function(player)
        local ts = Game.GetTransactionSystem()
        if amount >= 0 then
            ts:GiveItem(player, MoneyId(), amount)
            Core.Notify("+" .. Core.FormatMoney(amount) .. " eddies")
        else
            local have = ts:GetItemQuantity(player, MoneyId())
            local take = math.min(type(have) == "number" and have or 0, -amount)
            if take <= 0 then Core.Notify("You have no eddies to take.", "info") return end
            ts:RemoveItem(player, MoneyId(), take)
            Core.Notify("-" .. Core.FormatMoney(take) .. " eddies", "info")
        end
    end)
end

local function DrawMoney()
    W.Section("Eddies", "balance: " .. Core.FormatMoney(Core.cache.money) .. " eddies")
    for _, amt in ipairs({ 10000, 100000, 1000000, 10000000 }) do
        if W.Button("+" .. Core.FormatMoney(amt), 110) then Progression.AddMoney(amt) end
        ImGui.SameLine()
    end
    ImGui.NewLine()

    local v = Config.data.values
    ImGui.SetNextItemWidth(160)
    local amt, used = ImGui.InputInt("##money", v.moneyAmount, 1000, 100000)
    if used then v.moneyAmount = math.max(0, amt); Config.Touch() end
    ImGui.SameLine()
    if W.Primary("Give##money") then Progression.AddMoney(v.moneyAmount) end
    ImGui.SameLine()
    if W.Button("Take##money") then Progression.AddMoney(-v.moneyAmount) end
end

-- Experience ---------------------------------------------------------------------------------------------

local Features = require("modules/features")
local PlayerPage = require("modules/pages/player")

local xp = PlayerPage.ModifierFeature({
    id = "xpmult", page = "progression", group = "Experience",
    name = "XP multiplier",
    desc = "Multiplies the experience and street cred you earn from now on.",
    modifiers = function()
        local m = Config.data.values.xpMultiplier
        return { { "XPbonusMultiplier", "Multiplier", m }, { "StreetCredXPBonusMultiplier", "Multiplier", m } }
    end,
})

-- The toggle itself is drawn with the page's other toggles; its slider appears under it while it is on.
xp.draw = function()
    PlayerPage.TuneSlider(xp, "Multiplier##xpmult", "xpMultiplier", 1.5, 20, "x%.1f")
    W.Help("Applies to character XP, skill XP and street cred earned while it is on. Nothing already earned changes.")
end
local function DrawExperience() end

-- Shops & crafting -------------------------------------------------------------------------------------------

local discount = PlayerPage.ModifierFeature({
    id = "discount", page = "progression", group = "Shops & crafting",
    name = "Shop discount",
    desc = "Everything vendors sell costs you less.",
    modifiers = function() return { { "VendorBuyPriceDiscount", "Additive", Config.data.values.shopDiscount / 100 } } end,
})
discount.draw = function()
    PlayerPage.TuneSlider(discount, "Discount##shop", "shopDiscount", 5, 100, "%.0f%%")
    W.Help("Open the shop again after changing this: prices are worked out when a shop opens.")
end

PlayerPage.ModifierFeature({
    id = "freecraft", page = "progression", group = "Shops & crafting",
    name = "Free crafting and upgrades",
    desc = "Crafting and upgrading items uses no components.",
    modifiers = function() return { { "CraftingCostReduction", "Additive", 1 }, { "UpgradingCostReduction", "Additive", 1 } } end,
})

-- Quest facts ----------------------------------------------------------------------------------------------
-- Facts are the named numbers the game's quests keep their state in.

local fact = { shown = nil }

---@return number? value  nil when the game gave no number back
function Progression.GetFact(name)
    if type(name) ~= "string" or name == "" then return nil end
    local ok, value = pcall(function() return Game.GetQuestsSystem():GetFactStr(name) end)
    if ok and type(value) == "number" then return value end
    return nil
end

function Progression.ReadFact(name)
    Core.Defer("read fact", function()
        local value = Progression.GetFact(name)
        if value == nil then
            fact.shown = nil
            Core.Notify("Could not read that fact.", "warn")
        else
            fact.shown = { name = name, value = value }
            Core.Notify(string.format("%s = %d", name, value), "info")
        end
    end)
end

function Progression.SetFact(name, value)
    if type(name) ~= "string" or name == "" or type(value) ~= "number" then return end
    value = math.floor(value)
    Core.Defer("set fact", function()
        if not Core.Player() then Core.Notify("Load a save first.", "warn") return end
        local before = Progression.GetFact(name)
        local ok, err = pcall(function() Game.GetQuestsSystem():SetFactStr(name, value) end)
        if not ok then
            Core.LogOnce("set fact: " .. tostring(err))
            Core.Notify("Setting facts does not work in this game version.", "error")
            return
        end
        fact.shown = { name = name, value = Progression.GetFact(name) or value }
        Core.Notify(string.format("%s: %s -> %d", name, before and tostring(before) or "?", value))
    end)
end

local function DrawFacts(now)
    W.Section("Quest facts", "the numbers quests keep their state in")
    local v = Config.data.values
    ImGui.SetNextItemWidth(280)
    local name, changed = ImGui.InputTextWithHint("##factname", "fact name, e.g. sq030_judy_lover", v.factName or "", 128)
    if changed and type(name) == "string" then v.factName = name; Config.Touch() end
    ImGui.SameLine()
    if W.Button("Read##fact", 70) then Progression.ReadFact(v.factName) end
    ImGui.SetNextItemWidth(160)
    local value, used = ImGui.InputInt("##factvalue", v.factValue or 1, 1, 10)
    if used and type(value) == "number" then v.factValue = value; Config.Touch() end
    ImGui.SameLine()
    W.BeginDisabled(type(v.factName) ~= "string" or v.factName == "")
    if W.Confirm("setfact", "Set fact", now, 110) then Progression.SetFact(v.factName, v.factValue) end
    W.EndDisabled()
    if fact.shown then W.Dim(string.format("%s = %d", fact.shown.name, fact.shown.value)) end
    W.Help("A fact that was never set reads 0. Changing one can skip or break a quest: quick save first, and only set facts you know.")
end

function Progression.Draw(now)
    local player = Core.Player()
    if not player then
        W.Wrapped("Load a save to edit progression.")
        return
    end
    DrawMoney()
    DrawExperience()
    for _, group in ipairs(Rows()) do DrawGroup(player, group) end
    DrawFacts(now or Core.time)
    ImGui.Spacing()
    W.Wrapped("Tip: lowering your level does not refund perks. Points you already spent stay where they are.")
end

return Progression
