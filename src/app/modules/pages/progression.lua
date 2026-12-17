-- Night City Menu :: Progression page (level, street cred, points, skills, money)

local ImGui = require("modules/gui")   -- guarded ImGui: scopes left open by an error get closed
local Core = require("modules/core")
local Config = require("modules/config")
local W = require("modules/widgets")
local PlayerPage = require("modules/pages/player")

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
            -- Without the current number the difference is unknown: adding the whole value would hand out extra points.
            write = function(p, v, cur)
                if type(cur) ~= "number" then error("the current points could not be read") end
                DevData(p):AddDevelopmentPoints(v - cur, gamedataDevelopmentPointType[typeName])
            end,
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

-- Another save has other numbers: drafts typed for the last one must not be applied to it.
Core.OnSessionStart(function()
    if not rows then return end
    for _, group in ipairs(rows) do
        for _, row in ipairs(group.items) do
            row.readAt, row.dirty, row.draft = nil, false, nil
        end
    end
end)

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
            local ok = Core.Try(p.row.label, p.row.write, player, p.value, (okRead and type(current) == "number") and current or nil)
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

local MONEY_STEPS = { 10000, 100000, 1000000, 10000000 }

local function MoneyId() return ItemID.FromTDBID(TweakDBID.new("Items.money")) end

local function AddMoneyNow(amount)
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

function Progression.AddMoney(amount)
    -- The amount can come from a hand-edited config: only whole, finite numbers reach the game.
    if type(amount) ~= "number" or amount ~= amount or amount == math.huge or amount == -math.huge then return end
    amount = amount < 0 and -math.floor(-amount) or math.floor(amount)
    if amount == 0 then return end
    Core.Defer("money", function() AddMoneyNow(amount) end)
end

local function DrawMoney()
    W.Section("Eddies", "balance: " .. Core.FormatMoney(Core.cache.money) .. " eddies")
    for _, amt in ipairs(MONEY_STEPS) do
        if W.Button("+" .. Core.FormatMoney(amt), 110) then Progression.AddMoney(amt) end
        ImGui.SameLine()
    end
    ImGui.NewLine()

    local v = Config.data.values
    ImGui.SetNextItemWidth(160)
    local amt, used = ImGui.InputInt("##money", v.moneyAmount, 1000, 100000)
    if used and type(amt) == "number" then v.moneyAmount = math.max(0, amt); Config.Touch() end
    ImGui.SameLine()
    if W.Primary("Give##money") then Progression.AddMoney(v.moneyAmount) end
    ImGui.SameLine()
    if W.Button("Take##money") then Progression.AddMoney(-v.moneyAmount) end
end

-- Experience ---------------------------------------------------------------------------------------------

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

-- Crafting specs -------------------------------------------------------------------------------------------
-- Every crafting spec in the game is an ItemRecipe record whose crafting result names the item it teaches.
-- The player's craft book learns that item through AddRecipe (the way reading a spec does). The work is
-- done a slice per game update so even the full list never holds up a frame. If the craft book cannot be
-- reached, the spec items themselves are given instead, through the transaction system.

local SLICE = 25
local craft = { job = nil, added = {} }
Progression.craft = craft

-- Another save has another craft book: a running job stops and the undo list is forgotten.
Core.OnSessionStart(function() craft.job = nil; craft.added = {} end)

local function CraftBook()
    local book
    pcall(function() book = Game.GetScriptableSystemsContainer():Get("CraftingSystem"):GetPlayerCraftBook() end)
    if book then return book end
    pcall(function() book = CraftingSystem.GetInstance(Game.GetPlayer():GetGame()):GetPlayerCraftBook() end)
    return book
end

local function IsTrue(fn)
    local ok, v = pcall(fn)
    return ok and v == true
end

---The item a crafting spec teaches, how many one craft makes, and what the spec hides once learned.
local function RecipeTarget(rec)
    local result = rec:CraftingResult()
    if result == nil then return nil end                -- some records teach nothing: skipped, not failed
    local item = result:Item()
    if item == nil then return nil end
    if IsTrue(function() return item:Deprecated() end) then return nil end
    local id = item:GetID()
    local amount = 1
    pcall(function()
        local n = result:Amount()
        if type(n) == "number" and n >= 1 then amount = math.floor(n) end
    end)
    local hide = {}
    pcall(function()
        local list = rec:HideOnItemsAdded()
        if type(list) == "table" then hide = list end
    end)
    return id, amount, hide
end

local function AddRecipe(book, id, amount, hide)
    if pcall(function() book:AddRecipe(id, hide, amount) end) then return true end
    if pcall(function() book:AddRecipe(id, {}, amount) end) then return true end
    return pcall(function() book:AddRecipe(id) end)
end

local function FinishCraftJob(job)
    craft.job = nil
    if job.mode == "give" then
        Core.Notify(string.format("Gave %d crafting spec%s (the craft book could not be reached directly).",
            job.given, job.given == 1 and "" or "s"), job.given > 0 and "ok" or "warn")
    elseif job.learned == 0 and job.failed > 0 then
        Core.Notify("Learning crafting specs does not work in this game version.", "error")
    else
        Core.Notify(string.format("Learned %d new crafting spec%s (%d already known%s).", job.learned,
            job.learned == 1 and "" or "s", job.known, job.failed > 0 and (", " .. job.failed .. " failed") or ""))
    end
end

local function GiveSpec(job, player, rec)
    if pcall(function() Game.GetTransactionSystem():GiveItem(player, ItemID.FromTDBID(rec:GetID()), 1) end) then
        job.given = job.given + 1
    else
        job.failed = job.failed + 1
    end
end

local StepCraftJob

local function StepCraftJobBody(job)
    if craft.job ~= job then return end                 -- stopped (another save was loaded)
    local player = Core.Player()
    if not player then craft.job = nil return end
    local book = job.mode == "book" and CraftBook() or nil
    if job.mode == "book" and not book then job.mode = "give" end
    local stop = math.min(job.index + SLICE - 1, #job.records)
    for i = job.index, stop do
        local rec = job.records[i]
        if job.mode == "give" then
            GiveSpec(job, player, rec)
        else
            local okTarget, id, amount, hide = pcall(RecipeTarget, rec)
            if not okTarget then
                job.failed = job.failed + 1
                Core.LogOnce("crafting spec target: " .. tostring(id))
            elseif id == nil then
                job.skipped = job.skipped + 1
            elseif IsTrue(function() return book:KnowsRecipe(id) end) then
                job.known = job.known + 1
            elseif AddRecipe(book, id, amount, hide) then
                job.learned = job.learned + 1
                craft.added[#craft.added + 1] = id
            else
                job.failed = job.failed + 1
            end
            -- Nothing at all worked on the first slice: the craft book is not usable from here.
            if i == stop and job.index == 1 and job.learned == 0 and job.known == 0 and job.failed > 0 then
                job.mode = "give"
                job.failed = 0
                for j = 1, stop do GiveSpec(job, player, job.records[j]) end
            end
        end
    end
    job.index = stop + 1
    if job.index > #job.records then
        FinishCraftJob(job)
    else
        Core.Defer("crafting specs", function() StepCraftJob(job) end)
    end
end

-- A failure part-way ends the run, so the button does not stay on "Learning..." until another save is loaded.
StepCraftJob = function(job)
    local ok, err = pcall(StepCraftJobBody, job)
    if not ok then
        if craft.job == job then craft.job = nil end
        Core.Log("error", "crafting specs stopped: " .. tostring(err))
        Core.Notify("Learning crafting specs stopped part-way: " .. tostring(err), "error")
    end
end

---Starts learning every crafting spec. Runs on the next game update and then a slice per update.
function Progression.LearnAllRecipes()
    Core.Defer("crafting specs", function()
        if craft.job then Core.Notify("Already learning crafting specs.", "info") return end
        if not Core.Player() then Core.Notify("Load a save first.", "warn") return end
        local records = TweakDB:GetRecords("gamedataItemRecipe_Record")
        if type(records) ~= "table" or #records == 0 then
            Core.Notify("No crafting specs found in this game version.", "error")
            return
        end
        local job = { records = records, index = 1, mode = CraftBook() and "book" or "give",
                      learned = 0, known = 0, failed = 0, skipped = 0, given = 0 }
        craft.job = job
        StepCraftJob(job)
    end)
end

---Hides again what the last runs learned in this session. The game has no way to forget a recipe, so they
---stay known in the craft book but no longer show in the crafting list.
function Progression.HideLearnedRecipes()
    Core.Defer("hide crafting specs", function()
        if craft.job then Core.Notify("Wait until learning has finished.", "info") return end
        if #craft.added == 0 then Core.Notify("Nothing to hide.", "info") return end
        local book = CraftBook()
        if not book then Core.Notify("The craft book cannot be reached in this game version.", "error") return end
        local hidden = 0
        for _, id in ipairs(craft.added) do
            if pcall(function() book:HideRecipe(id, true) end) then hidden = hidden + 1 end
        end
        craft.added = {}
        Core.Notify(string.format("%d crafting spec%s hidden again.", hidden, hidden == 1 and "" or "s"), hidden > 0 and "info" or "error")
    end)
end

local function DrawCrafting(now)
    W.Section("Crafting specs", "teach your craft book every recipe")
    local job = craft.job
    if job then
        W.Dim(string.format("Learning... %d / %d", math.min(job.index - 1, #job.records), #job.records))
    else
        if W.Confirm("learnrecipes", "Learn every crafting spec", now, 220) then Progression.LearnAllRecipes() end
        if #craft.added > 0 then
            W.SameLine(8)
            if W.Confirm("hiderecipes", "Hide them again", now, 150) then Progression.HideLearnedRecipes() end
        end
    end
    W.Help("Quick save first: learned specs are kept in your save. Hide them again works until you load another save; "
        .. "the specs stay known but leave the crafting list.")
end

-- Quest facts ----------------------------------------------------------------------------------------------
-- Facts are the named numbers the game's quests keep their state in.

local fact = { shown = nil }

-- The value shown was read from the last save.
Core.OnSessionStart(function() fact.shown = nil end)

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
    for _, group in ipairs(Rows()) do DrawGroup(player, group) end
    DrawCrafting(now or Core.time)
    DrawFacts(now or Core.time)
    ImGui.Spacing()
    W.Wrapped("Tip: lowering your level does not refund perks. Points you already spent stay where they are.")
end

return Progression
