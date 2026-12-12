-- Night City Menu :: Combat page
-- Weapon features work by putting stat modifiers on the stats object of the weapon in your hands.

local ImGui = require("modules/gui")   -- guarded ImGui: scopes left open by an error get closed
local Core = require("modules/core")
local Config = require("modules/config")
local Features = require("modules/features")
local Player = require("modules/pages/player")
local W = require("modules/widgets")

local Combat = {}

local weaponFeatures = {}  -- features that carry weapon modifiers

local function WeaponStatsId(player, itemId)
    if not itemId then return nil end
    local data = Game.GetTransactionSystem():GetItemData(player, itemId)
    if not data then return nil end
    return data:GetStatsObjectID()
end

local function ActiveWeaponId(player)
    local weapon = player:GetActiveWeapon()
    return weapon and weapon:GetItemID() or nil
end

local function ApplyWeapon(f, player, itemId, on)
    local statsId = WeaponStatsId(player, itemId)
    if not statsId then return end
    if not f._mods then
        f._mods = {}
        for _, m in ipairs(f.modifiers()) do
            local mod = Core.StatModifier(m[1], m[2], m[3])
            if mod then table.insert(f._mods, mod) end
        end
    end
    Core.ApplyModifiers(statsId, f._mods, on and f.enabled)
end

local equipHooked = false
local function HookEquip()
    if equipHooked then return end
    equipHooked = true
    Observe("PlayerPuppet", "OnItemEquipped", function(_, _, itemId)
        local player = Core.Player()
        if not player then return end
        for _, f in ipairs(weaponFeatures) do
            pcall(ApplyWeapon, f, player, itemId, true)
        end
    end)
    Observe("PlayerPuppet", "OnItemUnequipped", function(_, _, itemId)
        local player = Core.Player()
        if not player then return end
        for _, f in ipairs(weaponFeatures) do
            pcall(ApplyWeapon, f, player, itemId, false)
        end
    end)
end

local function WeaponFeature(def)
    def.page = "combat"
    def.init = HookEquip
    def.enable = function(player) ApplyWeapon(def, player, ActiveWeaponId(player), true) end
    def.disable = function(player) ApplyWeapon(def, player, ActiveWeaponId(player), false) end
    table.insert(weaponFeatures, def)
    return Features.Define(def)
end

WeaponFeature({
    id = "infammo", group = "Weapons",
    name = "Infinite ammo / no reload",
    desc = "The weapon in your hands never consumes ammo. Applies to each weapon as you draw it.",
    modifiers = function() return { { "NumShotsToFire", "Multiplier", 0 } } end,
})

WeaponFeature({
    id = "norecoil", group = "Weapons",
    name = "No spread / recoil",
    desc = "Laser-accurate hip fire and ADS with zero kick.",
    modifiers = function()
        local m = {}
        for _, s in ipairs({ "SpreadMinX", "SpreadMinY", "SpreadMaxX", "SpreadMaxY", "SpreadAdsMinX", "SpreadAdsMinY",
                             "SpreadAdsMaxX", "SpreadAdsMaxY", "RecoilKickMin", "RecoilKickMax" }) do
            table.insert(m, { s, "Multiplier", 0 })
        end
        return m
    end,
})

local dmg = Features.Define({
    id = "damagemult", page = "combat", group = "Damage",
    name = "Damage multiplier",
    desc = "Multiplies the damage of every hit you land on enemies.",
    init = function() Player.InstallDamageHook() end,
})
dmg.draw = function()
    ImGui.SetNextItemWidth(260)
    local v, used = ImGui.SliderInt("Multiplier##dmg", Config.data.values.damageMultiplier, 2, 100, "x%d")
    if used then Config.data.values.damageMultiplier = v; Config.Touch() end
end

-- Ammo top-up action ---------------------------------------------------------------------------------

local AMMO = { "Ammo.HandgunAmmo", "Ammo.RifleAmmo", "Ammo.ShotgunAmmo", "Ammo.SniperRifleAmmo" }

function Combat.GiveAmmo(amount)
    Core.WithPlayer("Ammo", function(player)
        local ts = Game.GetTransactionSystem()
        for _, id in ipairs(AMMO) do
            pcall(function() ts:GiveItem(player, ItemID.FromTDBID(TweakDBID.new(id)), amount) end)
        end
        Core.Notify("Added " .. amount .. " of every ammo type.")
    end)
end

function Combat.DrawActions()
    W.Section("Ammo")
    if W.Button("+250 all ammo") then Combat.GiveAmmo(250) end
    ImGui.SameLine()
    if W.Button("+1000 all ammo") then Combat.GiveAmmo(1000) end
    W.Dim("Handgun, rifle, shotgun and sniper ammo.")
end

return Combat
