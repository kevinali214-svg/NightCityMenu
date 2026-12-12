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

local function DrawGroup(player, group)
    W.Section(group.title)
    local anyDirty = false
    for _, row in ipairs(group.items) do
        local okRead, current = pcall(row.read, player)
        if not okRead then current = nil end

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
        if W.Primary("Apply##" .. group.title, 120) then
            local changes = {}
            for _, row in ipairs(group.items) do
                if row.dirty then
                    local okRead, current = pcall(row.read, player)
                    local ok = Core.Try(row.label, row.write, player, row.draft, okRead and current or 0)
                    if ok then table.insert(changes, row.label .. " " .. row.draft) end
                    row.dirty = false
                end
            end
            if #changes > 0 then Core.Notify(table.concat(changes, ", ")) end
        end
        ImGui.SameLine()
        if W.Button("Revert##" .. group.title) then
            for _, row in ipairs(group.items) do row.dirty = false end
        end
    end
end

-- Money ------------------------------------------------------------------------------------------------

local function MoneyId() return ItemID.FromTDBID(TweakDBID.new("Items.money")) end

function Progression.AddMoney(amount)
    Core.WithPlayer("Money", function(player)
        local ts = Game.GetTransactionSystem()
        if amount >= 0 then
            ts:GiveItem(player, MoneyId(), amount)
            Core.Notify("+" .. Core.FormatMoney(amount) .. " eddies")
        else
            local have = ts:GetItemQuantity(player, MoneyId())
            local take = math.min(have, -amount)
            ts:RemoveItem(player, MoneyId(), take)
            Core.Notify("-" .. Core.FormatMoney(take) .. " eddies", "info")
        end
    end)
end

local function DrawMoney()
    W.Section("Eddies", "balance: " .. Core.FormatMoney(Core.cache.money) .. " €$")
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

function Progression.Draw()
    local player = Core.Player()
    if not player then
        W.Wrapped("Load a save to edit progression.")
        return
    end
    DrawMoney()
    for _, group in ipairs(Rows()) do DrawGroup(player, group) end
    ImGui.Spacing()
    W.Wrapped("Tip: lowering your level does not refund perks. Points you already spent stay where they are.")
end

return Progression
