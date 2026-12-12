-- Night City Menu :: Player page features & actions

local ImGui = require("modules/gui")   -- guarded ImGui: scopes left open by an error get closed
local Core = require("modules/core")
local Config = require("modules/config")
local Features = require("modules/features")
local W = require("modules/widgets")

local Player = {}
local REASON = "NightCityMenu"

-- Shared damage hook: one observer serves invulnerability and the damage multiplier.
local damageHookInstalled = false
function Player.InstallDamageHook()
    if damageHookInstalled then return end
    damageHookInstalled = true

    ObserveBefore("StatPoolsManager", "ApplyDamage;gameHitEventBoolarray<SDamageDealt>", function(hitEvent, _)
        pcall(function()
            local target = hitEvent.target
            local targetIsPlayer = target and target:IsPlayer()

            if targetIsPlayer and Features.byId.godmode.enabled then
                hitEvent.attackComputed:SetAttackValues({ 0 })
                return
            end

            local dm = Features.byId.damagemult
            if dm and dm.enabled and not targetIsPlayer then
                local instigator = hitEvent.attackData:GetInstigator()
                if instigator and instigator:IsPlayer() then
                    local mult = Config.data.values.damageMultiplier
                    local values = hitEvent.attackComputed:GetAttackValues()
                    for i, v in ipairs(values) do values[i] = v * mult end
                    hitEvent.attackComputed:SetAttackValues(values)
                end
            end
        end)
    end)
end

-- Helper: features built from player stat modifiers ----------------------------------------------

local function ModifierFeature(def)
    local mods = nil
    local function build()
        mods = {}
        for _, m in ipairs(def.modifiers()) do
            local mod = Core.StatModifier(m[1], m[2], m[3])
            if mod then table.insert(mods, mod) end
        end
        if #mods == 0 then error("stats not available in this game version") end
    end

    def.enable = function(player)
        if not mods then build() end
        Core.ApplyModifiers(player:GetEntityID(), mods, true)
        if def.afterApply then def.afterApply(player, true) end
    end
    def.disable = function(player)
        if mods then Core.ApplyModifiers(player:GetEntityID(), mods, false) end
        if def.afterApply then def.afterApply(player, false) end
    end
    def.rebuild = function()
        local player = Core.Player()
        if player and mods then Core.ApplyModifiers(player:GetEntityID(), mods, false) end
        mods = nil
        if player and def.enabled then def.enable(player) end
    end
    return Features.Define(def)
end

-- Survival ------------------------------------------------------------------------------------------

Features.Define({
    id = "godmode", page = "player", group = "Survival",
    name = "Invulnerability",
    desc = "Incoming hits, falls and explosions deal no damage. You also cannot die from scripted damage.",
    init = function() Player.InstallDamageHook() end,
    enable = function(player)
        Game.GetGodModeSystem():AddGodMode(player:GetEntityID(), gameGodModeType.Immortal, REASON)
    end,
    disable = function(player)
        Game.GetGodModeSystem():RemoveGodMode(player:GetEntityID(), gameGodModeType.Immortal, REASON)
    end,
    tick = 0.5,
    update = function(player) Core.RefillPools(player, { "Health" }) end,
})

ModifierFeature({
    id = "stamina", page = "player", group = "Survival",
    name = "Infinite stamina",
    desc = "Sprint, dodge, slide and swing melee without ever running dry.",
    modifiers = function() return { { "CanIgnoreStamina", "Additive", 1 } } end,
    update = function(player) Core.RefillPools(player, { "Stamina" }) end,
})

ModifierFeature({
    id = "oxygen", page = "player", group = "Survival",
    name = "Infinite oxygen",
    desc = "Stay underwater as long as you like.",
    modifiers = function() return { { "CanBreatheUnderwater", "Additive", 1 } } end,
    afterApply = function(player) pcall(function() ScriptedPuppet.ReevaluateOxygenConsumption(player) end) end,
    tick = 0.5,
    update = function(player) Core.RefillPools(player, { "Oxygen" }) end,
})

-- Cyberware & items ---------------------------------------------------------------------------------

Features.Define({
    id = "ram", page = "player", group = "Cyberware & items",
    name = "Infinite RAM",
    desc = "RAM refills instantly, so quickhacks can be chained back to back.",
    update = function(player) Core.RefillPools(player, { "Memory" }) end,
})

local CAMO_TAGS = { "CamoActiveOnPlayer", "OpticalCamoSlideCoolPerk", "OpticalCamoGrapple" }
Features.Define({
    id = "charges", page = "player", group = "Cyberware & items",
    name = "Infinite charges",
    desc = "Healing items, grenades, Projectile Launch System, optical camo and Face-plate always recharge.",
    update = function(player)
        Core.RefillPools(player,
            { "HealingItemsCharges", "GrenadesCharges", "ProjectileLauncherCharges", "CWMaskCharges", "OpticalCamoCharges" },
            function(pool)
                -- Camo counts its own duration down with its charges: leave it alone while it is active.
                if pool ~= "OpticalCamoCharges" then return false end
                for _, tag in ipairs(CAMO_TAGS) do
                    if StatusEffectSystem.ObjectHasStatusEffectWithTag(player, tag) then return true end
                end
                return false
            end)
    end,
})

ModifierFeature({
    id = "cyberware", page = "player", group = "Cyberware & items",
    name = "Max cyberware capacity",
    desc = "Raises cyberware capacity to the game's hard cap.",
    modifiers = function() return { { "Humanity", "Multiplier", 1000 } } end,
})

local carry = ModifierFeature({
    id = "carry", page = "player", group = "Cyberware & items",
    name = "Extra carry capacity",
    desc = "Adds carry weight so you are never over-encumbered.",
    modifiers = function() return { { "CarryCapacity", "Additive", Config.data.values.carryCapacity } } end,
})
carry.draw = function()
    ImGui.SetNextItemWidth(220)
    local v, used = ImGui.SliderInt("Bonus weight##carry", Config.data.values.carryCapacity, 50, 5000)
    if used then
        Config.data.values.carryCapacity = v
        Config.Touch()
    end
    if ImGui.IsItemDeactivatedAfterEdit and ImGui.IsItemDeactivatedAfterEdit() then carry.rebuild() end
    ImGui.SameLine()
    if ImGui.SmallButton("Apply##carry") then carry.rebuild() end
end

-- Police --------------------------------------------------------------------------------------------

local function Prevention()
    return Game.GetScriptableSystemsContainer():Get("PreventionSystem")
end

function Player.SetWanted(stars)
    Core.WithPlayer("Wanted level", function()
        Prevention():ChangeHeatStage(stars, "")
        Core.Notify(stars == 0 and "Wanted level cleared." or ("Wanted level set to " .. stars .. "."))
    end)
end

Features.Define({
    id = "neverwanted", page = "player", group = "Police",
    name = "Never wanted",
    desc = "NCPD ignores your crimes. If you are being chased when this is turned on, the chase is called off.",
    init = function()
        Override("PreventionSystem", "CanPreventionReactToInput", function(this, wrapped)
            if Features.byId.neverwanted.enabled then return false end
            return wrapped()
        end)
        Override("PreventionSystem", "HeatPipeline", function(this, reason, wrapped)
            if not Features.byId.neverwanted.enabled then wrapped(reason) end
        end)
    end,
    enable = function()
        local ps = Prevention()
        if ps and ps:GetHeatStageAsInt() > 0 then ps:ChangeHeatStage(0, "") end
    end,
})

-- Actions (drawn by the UI) -------------------------------------------------------------------------

function Player.Heal()
    Core.WithPlayer("Heal", function(player)
        local sps = Game.GetStatPoolsSystem()
        sps:RequestSettingStatPoolMaxValue(player:GetEntityID(), gamedataStatPoolType.Health, player)
        Core.Notify("Health restored.")
    end)
end

function Player.RefillAll()
    Core.WithPlayer("Refill", function(player)
        local sps = Game.GetStatPoolsSystem()
        local id = player:GetEntityID()
        for _, name in ipairs({ "Health", "Stamina", "Memory", "Oxygen", "HealingItemsCharges", "GrenadesCharges",
                                "ProjectileLauncherCharges", "CWMaskCharges" }) do
            local pool = gamedataStatPoolType[name]
            if pool ~= nil then pcall(function() sps:RequestSettingStatPoolMaxValue(id, pool, player) end) end
        end
        Core.Notify("Health, stamina, RAM and charges refilled.")
    end)
end

function Player.DrawActions()
    W.Section("Quick actions")
    if W.Primary("Heal", 120) then Player.Heal() end
    ImGui.SameLine()
    if W.Button("Refill everything", 160) then Player.RefillAll() end

    W.Section("Wanted level")
    local v = Config.data.values
    ImGui.SetNextItemWidth(220)
    local stars, used = ImGui.SliderInt("Stars##wanted", v.wantedStars, 1, 5)
    if used then v.wantedStars = stars; Config.Touch() end
    ImGui.SameLine()
    if W.Button("Set##wanted") then Player.SetWanted(v.wantedStars) end
    ImGui.SameLine()
    if W.Primary("Clear##wanted") then Player.SetWanted(0) end
    W.Dim(string.format("Current heat: %d star(s)", Core.cache.heat or 0))
end

return Player
