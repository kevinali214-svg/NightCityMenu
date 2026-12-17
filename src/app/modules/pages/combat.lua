-- Night City Menu :: Combat page
-- Weapon features work by putting stat modifiers on the stats object of the weapon in your hands.

local ImGui = require("modules/gui")   -- guarded ImGui: scopes left open by an error get closed
local Core = require("modules/core")
local Config = require("modules/config")
local Features = require("modules/features")
local Player = require("modules/pages/player")
local W = require("modules/widgets")
local E = require("modules/entities")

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
    local apply = on and f.enabled
    -- Nothing to put on or take off: skip the item lookup (every equip and unequip of any item asks
    -- each weapon feature, most of them switched off).
    if not f._mods and not apply then return end
    local statsId = WeaponStatsId(player, itemId)
    if not statsId then return end
    if not f._mods then
        -- Built only when they are about to go on, so they always carry the current slider values.
        local list = {}
        for _, m in ipairs(f.modifiers()) do
            local mod = Core.StatModifier(m[1], m[2], m[3])
            if mod then table.insert(list, mod) end
        end
        if #list == 0 then error("stats not available in this game version") end
        f._mods = list
    end
    Core.ApplyModifiers(statsId, f._mods, apply)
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
    -- After a slider changed: take the old modifiers off the weapon in hand and put new ones on.
    def.rebuild = function()
        local player = Core.Player()
        if player and def._mods then pcall(ApplyWeapon, def, player, ActiveWeaponId(player), false) end
        def._mods = nil
        if player and def.enabled then pcall(ApplyWeapon, def, player, ActiveWeaponId(player), true) end
    end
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

-- The ammo types the top-up toggle and the ammo buttons fill.
local AMMO = { "Ammo.HandgunAmmo", "Ammo.RifleAmmo", "Ammo.ShotgunAmmo", "Ammo.SniperRifleAmmo" }

Features.Define({
    id = "autoammo", page = "combat", group = "Weapons",
    name = "Auto ammo top-up",
    desc = "Whenever one of your ammo types drops below 150 rounds, 500 more are added.",
    tick = 5,
    update = function(player)
        local ts = Game.GetTransactionSystem()
        for _, name in ipairs(AMMO) do
            pcall(function()
                local item = ItemID.FromTDBID(TweakDBID.new(name))
                local have = ts:GetItemQuantity(player, item)
                if type(have) == "number" and have < 150 then ts:GiveItem(player, item, 500) end
            end)
        end
    end,
})

-- Weapon tuning: applies to the weapon in your hands, and to each weapon as you draw it ----------------

local firerate = WeaponFeature({
    id = "firerate", group = "Weapon tuning",
    name = "Fire rate",
    desc = "The weapon in your hands cycles faster. Turns a pistol into a machine pistol.",
    modifiers = function() return { { "CycleTime", "Multiplier", 1 / math.max(1, Config.data.values.fireRate) } } end,
})
firerate.draw = function() Player.TuneSlider(firerate, "Faster##firerate", "fireRate", 1.5, 10, "x%.1f") end

local multishot = WeaponFeature({
    id = "multishot", group = "Weapon tuning",
    name = "Extra projectiles",
    desc = "Every shot fires extra projectiles, shotgun style, for the cost of one round.",
    modifiers = function() return { { "ProjectilesPerShot", "Additive", Config.data.values.extraProjectiles } } end,
})
multishot.draw = function() Player.TuneSlider(multishot, "Extra per shot##multishot", "extraProjectiles", 1, 12, "+%d", true) end

local bigmag = WeaponFeature({
    id = "bigmag", group = "Weapon tuning",
    name = "Bigger magazine",
    desc = "Multiplies magazine size. Shows after the next reload.",
    modifiers = function() return { { "MagazineCapacity", "Multiplier", Config.data.values.magMultiplier } } end,
})
bigmag.draw = function() Player.TuneSlider(bigmag, "Magazine##bigmag", "magMultiplier", 2, 10, "x%d", true) end

WeaponFeature({
    id = "fastreload", group = "Weapon tuning",
    name = "Fast reload",
    desc = "Reloads take a tenth of the time.",
    modifiers = function() return { { "ReloadTime", "Multiplier", 0.1 }, { "EmptyReloadTime", "Multiplier", 0.1 } } end,
})

WeaponFeature({
    id = "longrange", group = "Weapon tuning",
    name = "Long range",
    desc = "Five times the range before damage drops off.",
    modifiers = function() return { { "Range", "Multiplier", 5 }, { "EffectiveRange", "Multiplier", 5 } } end,
})

-- Bullet effects -------------------------------------------------------------------------------------
-- When one of your bullets damages somebody, something extra happens to them: a blast centred on the
-- target, or a status effect. The hit is only noted inside the game's damage code; the effect itself
-- runs on the next update, and at most a few times per second.

Combat.EFFECTS = {
    { "Frag explosion",   attack = "Attacks.FragGrenade",       radius = 4 },
    { "Rocket explosion", attack = "Attacks.RocketExplosion",   radius = 5 },
    { "EMP blast",        attack = "Attacks.EMPGrenadeCommon",  radius = 5 },
    { "Fire blast",       attack = "Attacks.IncendiaryGrenade", radius = 4 },
    { "Burning",          status = "BaseStatusEffect.Burning" },
    { "Shock",            status = "BaseStatusEffect.Electrocuted" },
    { "Poison",           status = "BaseStatusEffect.Poisoned" },
    { "Bleeding",         status = "BaseStatusEffect.Bleeding" },
    { "Stun",             status = "BaseStatusEffect.Stun" },
    { "Knockdown",        status = "BaseStatusEffect.Knockdown" },
    { "Blind",            status = "BaseStatusEffect.Blind" },
    { "EMP",              status = "BaseStatusEffect.EMP" },
}
local EFFECT_NAMES = {}
for i, e in ipairs(Combat.EFFECTS) do EFFECT_NAMES[i] = e[1] end

local fx = { last = -math.huge, interval = 0.15, count = 0, failed = 0, tooClose = 0, minDistance = 5 }
Combat.fx = fx

local function IsBullet(attackType)
    local ok, yes = pcall(function() return attackType == gamedataAttackType.Ranged end)
    if ok and yes == true then return true end
    ok, yes = pcall(function() return AttackData.IsRangedOnly(attackType) end)
    return ok and yes == true
end

function Combat.CurrentEffect()
    return Combat.EFFECTS[Config.data.values.bulletEffect] or Combat.EFFECTS[1]
end

---Runs on the game update after a bullet hit. `targetId` is looked up again: the target may be gone.
function Combat.ApplyEffect(targetId)
    local f = Features.byId.bulletfx
    local player = Core.Player()
    if not (f and f.enabled and player) then return end
    local ok, err = pcall(function()
        local target = E.Resolve(targetId)
        if target == nil then return end
        local effect = Combat.CurrentEffect()
        if effect.attack then
            if Core.Distance(player:GetWorldPosition(), target:GetWorldPosition()) < fx.minDistance then
                fx.tooClose = fx.tooClose + 1
                return
            end
            local record = TweakDB:GetRecord(effect.attack)
            if record == nil then error("attack record missing: " .. effect.attack) end
            CombatGadgetHelper.SpawnAttack(target, effect.radius, record, player)
            pcall(function() CombatGadgetHelper.SpawnPhysicalImpulse(target, effect.radius) end)
        else
            Game.GetStatusEffectSystem():ApplyStatusEffect(targetId, TweakDBID.new(effect.status),
                player:GetRecordID(), player:GetEntityID())
        end
        fx.count = fx.count + 1
        fx.failed = 0
    end)
    if not ok then
        fx.failed = fx.failed + 1
        Core.LogOnce("bullet effect: " .. tostring(err))
        if fx.failed >= 3 then
            fx.failed = 0
            Features.Set(f, false, true)
            Core.Notify("Bullet effects switched off: this effect does not work in this game version.", "error")
        end
    end
end

local bulletfx = Features.Define({
    id = "bulletfx", page = "combat", group = "Bullet effects",
    name = "Bullet effects",
    desc = "Bullets that hit somebody also blow up or set a status on them. Blasts are skipped when the target is within 5 m of you.",
    init = function()
        Player.InstallDamageHook()
        Player.onPlayerHit = function(hitEvent, target)
            local f = Features.byId.bulletfx
            if not (f and f.enabled) or target == nil then return end
            if Core.time - fx.last < fx.interval then return end
            -- Protected here: the damage hook calls this unprotected, and an error would also skip the
            -- hit listeners that come after it (hit markers, damage numbers).
            pcall(function()
                if not IsBullet(hitEvent.attackData:GetAttackType()) then return end
                local id = target:GetEntityID()
                fx.last = Core.time
                Core.Defer("bullet effect", function() Combat.ApplyEffect(id) end)
            end)
        end
    end,
    enable = function() fx.failed, fx.last = 0, -math.huge end,
})
bulletfx.draw = function()
    local values = Config.data.values
    ImGui.SetNextItemWidth(220)
    local index, changed = ImGui.Combo("Effect##bulletfx", (values.bulletEffect or 1) - 1, EFFECT_NAMES, #EFFECT_NAMES)
    if changed and type(index) == "number" and Combat.EFFECTS[index + 1] then
        values.bulletEffect = index + 1
        Config.Touch()
    end
    W.Dim(string.format("Triggered %d time(s)%s", fx.count,
        fx.tooClose > 0 and string.format(", skipped %d too close", fx.tooClose) or ""))
end

-- Damage ---------------------------------------------------------------------------------------------

Player.ModifierFeature({
    id = "alwayscrit", page = "combat", group = "Damage",
    name = "Always critical",
    desc = "Every hit you land is a critical hit.",
    modifiers = function() return { { "CritChance", "Additive", 100 } } end,
})

local headshot = Player.ModifierFeature({
    id = "headshot", page = "combat", group = "Damage",
    name = "Headshot damage",
    desc = "Adds to the damage multiplier of your headshots.",
    modifiers = function() return { { "HeadshotDamageMultiplier", "Additive", Config.data.values.headshotBonus } } end,
})
headshot.draw = function() Player.TuneSlider(headshot, "Bonus##headshot", "headshotBonus", 0.5, 20, "+%.1fx") end

Features.Define({
    id = "onehit", page = "combat", group = "Damage",
    name = "One-hit kills",
    desc = "Anything you damage dies from that hit (your damage is multiplied by 1000).",
    init = function() Player.InstallDamageHook() end,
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
    if used and type(v) == "number" then Config.data.values.damageMultiplier = v; Config.Touch() end
end

-- Ammo top-up action ---------------------------------------------------------------------------------

function Combat.GiveAmmo(amount)
    Core.WithPlayer("Ammo", function(player)
        local ts = Game.GetTransactionSystem()
        for _, id in ipairs(AMMO) do
            pcall(function() ts:GiveItem(player, ItemID.FromTDBID(TweakDBID.new(id)), amount) end)
        end
        Core.Notify("Added " .. amount .. " of every ammo type.")
    end)
end

-- Auras: something happens to NPCs that come near you ------------------------------------------------

local function AuraRadius()
    return Core.Clamp(tonumber(Config.data.values.auraRadius) or 10, 3, 40)
end

local function AuraSlider(id)
    return function()
        local values = Config.data.values
        ImGui.SetNextItemWidth(220)
        local v, used = ImGui.SliderInt("Radius##" .. id, AuraRadius(), 3, 40, "%d m")
        if used and type(v) == "number" then values.auraRadius = v; Config.Touch() end
    end
end

local killaura = Features.Define({
    id = "killaura", page = "combat", group = "Auras",
    name = "Kill aura",
    desc = "Hostile NPCs that come within the radius drop dead. Friendly and neutral NPCs are left alone.",
    tick = 0.5,
    update = function()
        for _, npc in ipairs(E.NPCsAround(AuraRadius(), 20)) do
            -- Bodies keep their hostile attitude: without the check they were killed again every tick.
            local ok, dead = pcall(function() return npc:IsDead() == true end)
            if not (ok and dead) and E.IsHostile(npc) then pcall(E.Kill, npc) end
        end
    end,
})
killaura.draw = AuraSlider("killaura")

local auraFrozen = {}      -- [key] = EntityID of NPCs this aura froze
local function ThawAll()
    for key, id in pairs(auraFrozen) do
        local ent = E.Resolve(id)
        if ent then pcall(E.SetFrozen, ent, false) end
        auraFrozen[key] = nil
    end
end

local freezeaura = Features.Define({
    id = "freezeaura", page = "combat", group = "Auras",
    name = "Freeze aura",
    desc = "NPCs within the radius freeze in place and thaw when you move away. NPCs you spawned are left alone.",
    tick = 0.5,
    disable = ThawAll,
    session = function() auraFrozen = {} end,
    update = function(player)
        local radius = AuraRadius()
        local inside = {}
        for _, npc in ipairs(E.NPCsAround(radius, 30)) do
            local id = npc:GetEntityID()
            local key = E.Key(id)
            inside[key] = true
            if not auraFrozen[key] and not E.IsFrozen(npc) and not E.EntryFor(npc) then
                if pcall(E.SetFrozen, npc, true) then auraFrozen[key] = id end
            end
        end
        -- Thaw the ones that are gone or really out of range (the search can miss NPCs behind you).
        local here = player:GetWorldPosition()
        for key, id in pairs(auraFrozen) do
            if not inside[key] then
                local ent = E.Resolve(id)
                local near = false
                if ent then
                    local ok, d = pcall(function() return Core.Distance(here, ent:GetWorldPosition()) end)
                    near = ok and d <= radius + 2
                end
                if not near then
                    if ent then pcall(E.SetFrozen, ent, false) end
                    auraFrozen[key] = nil
                end
            end
        end
    end,
})
freezeaura.draw = AuraSlider("freezeaura")

-- Aim powers: act on whatever is under the crosshair ---------------------------------------------------

local function StatusPower(effect)
    return function(target, player)
        Game.GetStatusEffectSystem():ApplyStatusEffect(target:GetEntityID(), TweakDBID.new(effect),
            player:GetRecordID(), player:GetEntityID())
    end
end

Combat.POWERS = {
    { id = "blast", label = "Blast", any = true, fn = function(target, player)
        if Core.Distance(player:GetWorldPosition(), target:GetWorldPosition()) < fx.minDistance then return "too close" end
        local record = TweakDB:GetRecord("Attacks.FragGrenade")
        if record == nil then error("attack record missing") end
        CombatGadgetHelper.SpawnAttack(target, 4, record, player)
        pcall(function() CombatGadgetHelper.SpawnPhysicalImpulse(target, 4) end)
    end },
    { id = "push", label = "Knock down", fn = function(target, player)
        StatusPower("BaseStatusEffect.Knockdown")(target, player)
        pcall(function() CombatGadgetHelper.SpawnPhysicalImpulse(target, 3) end)
    end },
    { id = "shock", label = "Shock", fn = StatusPower("BaseStatusEffect.Electrocuted") },
    { id = "burn", label = "Burn", fn = StatusPower("BaseStatusEffect.Burning") },
    { id = "kill", label = "Kill", fn = function(target) E.Kill(target) end },
}

---Uses a power on the NPC (or, for Blast, vehicle) under the crosshair. Runs on the next game update.
function Combat.Power(id)
    local power
    for _, p in ipairs(Combat.POWERS) do if p.id == id then power = p end end
    if not power then return end
    Core.Defer("power " .. id, function()
        local player = Core.Player()
        if not player then Core.Notify("Load a save first.", "warn") return end
        local target = E.LookedAt()
        if not target or E.IsPlayer(target) then
            Core.Notify("Look at an NPC" .. (power.any and " or vehicle" or "") .. " first.", "warn")
            return
        end
        if not power.any and not E.IsNPC(target) then
            Core.Notify(power.label .. " only works on NPCs.", "warn")
            return
        end
        local ok, result = pcall(power.fn, target, player)
        if not ok then
            Core.LogOnce("power " .. id .. ": " .. tostring(result))
            Core.Notify(power.label .. " does not work in this game version.", "error")
        elseif result == "too close" then
            Core.Notify("Too close for a blast: step back at least 5 m.", "warn")
        end
    end)
end

local function DrawPowers()
    W.Section("Aim powers", "used on whatever is under your crosshair")
    for i, p in ipairs(Combat.POWERS) do
        if i > 1 then ImGui.SameLine() end
        if W.Button(p.label .. "##power", 104) then Combat.Power(p.id) end
    end
    W.Help("Best on hotkeys: bind \"Aim power: ...\" in the overlay's Bindings tab, look at a target and press the key. Blast also works on vehicles.")
end

-- Weapon builds: a named set of the switches and sliders above ----------------------------------------

local BUILD_FEATURES = { "infammo", "norecoil", "firerate", "multishot", "bigmag", "fastreload", "longrange",
                         "bulletfx", "alwayscrit", "onehit", "damagemult" }
local BUILD_VALUES = { "fireRate", "extraProjectiles", "magMultiplier", "bulletEffect", "damageMultiplier" }
local MAX_BUILDS = 20
local buildName = ""

function Combat.SaveBuild(name)
    name = tostring(name or ""):gsub("^%s+", ""):gsub("%s+$", "")
    if name == "" then Core.Notify("Give the build a name first.", "warn") return false end
    local builds = Config.data.weaponBuilds
    local build = { name = name, features = {}, values = {} }
    for _, id in ipairs(BUILD_FEATURES) do
        local f = Features.byId[id]
        if f and f.enabled then build.features[id] = true end
    end
    for _, key in ipairs(BUILD_VALUES) do build.values[key] = Config.data.values[key] end
    for i, b in ipairs(builds) do
        if b.name == name then
            builds[i] = build
            Config.Touch()
            Core.Notify("Build updated: " .. name)
            return true
        end
    end
    if #builds >= MAX_BUILDS then Core.Notify("Build list is full (" .. MAX_BUILDS .. "). Delete one first.", "warn") return false end
    table.insert(builds, build)
    Config.Touch()
    Core.Notify("Build saved: " .. name)
    return true
end

function Combat.ApplyBuild(index)
    local build = Config.data.weaponBuilds[index]
    if type(build) ~= "table" then return false end
    if not Core.Player() then Core.Notify("Load a save before applying a build.", "warn") return false end
    for _, key in ipairs(BUILD_VALUES) do
        local v = type(build.values) == "table" and build.values[key] or nil
        if type(v) == "number" then Config.data.values[key] = v end
    end
    for _, id in ipairs(BUILD_FEATURES) do
        local f = Features.byId[id]
        if f then
            local want = type(build.features) == "table" and build.features[id] == true
            if f.rebuild then f.rebuild() end      -- pick up the new slider values, also for toggles that are off
            if f.enabled ~= want then Features.Set(f, want, true) end
        end
    end
    Config.Touch()
    Core.Notify("Weapon build applied: " .. tostring(build.name))
    return true
end

function Combat.DeleteBuild(index)
    local builds = Config.data.weaponBuilds
    if builds[index] then
        local name = builds[index].name
        table.remove(builds, index)
        Config.Touch()
        Core.Notify("Build deleted: " .. tostring(name), "info")
    end
end

local function DrawBuilds()
    W.Section("Weapon builds", "save the switches and sliders on this page under a name")
    ImGui.SetNextItemWidth(220)
    local text, changed = ImGui.InputTextWithHint("##buildname", "Name, e.g. Grenade rifle", buildName, 40)
    if changed and type(text) == "string" then buildName = text end
    ImGui.SameLine()
    if W.Primary("Save current##build") then
        local name = buildName
        Core.Defer("save build", function() if Combat.SaveBuild(name) then buildName = "" end end)
    end
    local builds = Config.data.weaponBuilds
    if #builds == 0 then
        W.Dim("No builds yet. Set the page up the way you like, name it, and press Save current.")
    end
    for i, b in ipairs(builds) do
        ImGui.PushID("build" .. i)
        if W.Button("Apply") then Core.Defer("apply build", function() Combat.ApplyBuild(i) end) end
        ImGui.SameLine()
        if ImGui.SmallButton("Delete") then Core.Defer("delete build", function() Combat.DeleteBuild(i) end) end
        ImGui.SameLine()
        ImGui.AlignTextToFramePadding()
        ImGui.Text(tostring(b.name))
        ImGui.PopID()
    end
    W.Help("A build applies to whatever weapon is in your hands. To get a weapon, including ones added by mods, use the item browser on the Inventory page.")
end

function Combat.DrawActions()
    DrawPowers()
    DrawBuilds()
    W.Section("Ammo")
    if W.Button("+250 all ammo") then Core.Defer("ammo", function() Combat.GiveAmmo(250) end) end
    ImGui.SameLine()
    if W.Button("+1000 all ammo") then Core.Defer("ammo", function() Combat.GiveAmmo(1000) end) end
    W.Dim("Handgun, rifle, shotgun and sniper ammo.")
end

return Combat
