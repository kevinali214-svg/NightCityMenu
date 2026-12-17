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
local hitListeners = {}

---Calls fn(hitEvent, target) for every hit the player lands. It runs inside the game's damage code:
---only take notes there, and act on them in the next update.
function Player.AddHitListener(fn)
    table.insert(hitListeners, fn)
end

-- Runs for every hit in the world, NPCs on NPCs included: defined once, so a busy fight makes no new closures.
local function OnDamage(hitEvent)
    local target = hitEvent.target
    local targetIsPlayer = target and target:IsPlayer()

    if targetIsPlayer and Features.byId.godmode.enabled then
        hitEvent.attackComputed:SetAttackValues({ 0 })
        return
    end

    if targetIsPlayer then return end
    local instigator = hitEvent.attackData:GetInstigator()
    if not (instigator and instigator:IsPlayer()) then return end

    local dm, one = Features.byId.damagemult, Features.byId.onehit
    local mult = (dm and dm.enabled) and Config.data.values.damageMultiplier or 1
    if one and one.enabled then mult = mult * 1000 end
    if mult ~= 1 then
        local values = hitEvent.attackComputed:GetAttackValues()
        for i, v in ipairs(values) do values[i] = v * mult end
        hitEvent.attackComputed:SetAttackValues(values)
    end
    -- Bullet effects (Combat page). Only notes the hit; the effect itself runs on the next update.
    -- Protected on its own, so an error there cannot keep the hit from the listeners below.
    if Player.onPlayerHit then pcall(Player.onPlayerHit, hitEvent, target) end
    -- Others that want to know about the player's hits (hit markers, damage numbers, statistics).
    for _, listener in ipairs(hitListeners) do pcall(listener, hitEvent, target) end
end

function Player.InstallDamageHook()
    if damageHookInstalled then return end
    damageHookInstalled = true
    ObserveBefore("StatPoolsManager", "ApplyDamage;gameHitEventBoolarray<SDamageDealt>", function(hitEvent)
        pcall(OnDamage, hitEvent)
    end)
end

-- Helper: features built from player stat modifiers ----------------------------------------------

local function ModifierFeature(def)
    local mods = nil
    local function build()
        local list = {}
        for _, m in ipairs(def.modifiers()) do
            local mod = Core.StatModifier(m[1], m[2], m[3])
            if mod then table.insert(list, mod) end
        end
        if #list == 0 then error("stats not available in this game version") end
        mods = list     -- only kept when it is usable, so a failed build is tried again next time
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

Player.ModifierFeature = ModifierFeature

---A slider for a value a stat feature is built from. The feature is rebuilt when the slider is let go,
---on the next game update: rebuilding changes the player's stats, which is not done while drawing.
function Player.TuneSlider(feature, label, key, min, max, fmt, isInt)
    local values = Config.data.values
    ImGui.SetNextItemWidth(220)
    local v, used
    if isInt then
        v, used = ImGui.SliderInt(label, values[key], min, max, fmt)
    else
        v, used = ImGui.SliderFloat(label, values[key], min, max, fmt)
    end
    if used and type(v) == "number" then
        values[key] = v
        Config.Touch()
        feature._retune = true
    end
    local active = ImGui.IsItemActive and ImGui.IsItemActive()
    if feature._retune and not active then
        feature._retune = false
        Core.Defer(feature.name, feature.rebuild)
    end
end

---A whole-number slider for a value read straight from the config (nothing to rebuild). True when it moved.
local function ValueSlider(label, key, min, max, fmt)
    local values = Config.data.values
    ImGui.SetNextItemWidth(220)
    local v, used = ImGui.SliderInt(label, values[key], min, max, fmt)
    if used and type(v) == "number" then
        values[key] = v
        Config.Touch()
        return true
    end
    return false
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
    tick = 0.1,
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

local autoheal = Features.Define({
    id = "autoheal", page = "player", group = "Survival",
    name = "Auto heal",
    desc = "Fills your health back up whenever it drops below the level you set. Unlike invulnerability, hits still land.",
    tick = 0.2,
    update = function(player)
        local sps = Game.GetStatPoolsSystem()
        local id = player:GetEntityID()
        local pct = sps:GetStatPoolValue(id, gamedataStatPoolType.Health, true)
        -- At 0 you are already down: the game decides what happens then.
        if type(pct) == "number" and pct > 0 and pct < Config.data.values.autoHealAt then
            sps:RequestSettingStatPoolMaxValue(id, gamedataStatPoolType.Health, player)
        end
    end,
})

autoheal.draw = function() ValueSlider("Heal below##autoheal", "autoHealAt", 5, 95, "%d%% health") end

ModifierFeature({
    id = "immunity", page = "player", group = "Survival",
    name = "Status immunity",
    desc = "Burning, poison, shock, bleeding, blinding, EMP, stun, knockdown and exhaustion no longer affect you.",
    modifiers = function()
        local list = {}
        for _, stat in ipairs({ "BurningImmunity", "PoisonImmunity", "ElectrocuteImmunity", "BleedingImmunity", "BlindImmunity",
                                "EMPImmunity", "StunImmunity", "KnockdownImmunity", "ExhaustionImmunity" }) do
            list[#list + 1] = { stat, "Additive", 1 }
        end
        return list
    end,
})

local regen = ModifierFeature({
    id = "regen", page = "player", group = "Survival",
    name = "Fast health regeneration",
    desc = "Your health grows back on its own, in and out of combat, several times faster than normal.",
    modifiers = function()
        local m = Config.data.values.regenMultiplier
        return { { "HealthInCombatRegenEnabled", "Additive", 1 }, { "HealthOutOfCombatRegenEnabled", "Additive", 1 },
                 { "HealthGeneralRegenRateMult", "Additive", m } }
    end,
})
regen.draw = function() Player.TuneSlider(regen, "Speed##regen", "regenMultiplier", 1, 50, "+%.0fx") end

-- Camera --------------------------------------------------------------------------------------------
-- Field of view and zoom share one camera: zoom wins while it is on, and the game's own value comes
-- back when both are off.

local camera = { original = nil }
Player.camera = camera
local fovFeature, zoomFeature

local function ApplyFov(player)
    if not player then return end
    local values = Config.data.values
    local want = nil
    if zoomFeature.enabled then want = values.zoomFov elseif fovFeature.enabled then want = values.fovValue end
    local comp = player:GetFPPCameraComponent()
    if want then
        if not camera.original then
            local now = comp:GetFOV()
            camera.original = (type(now) == "number" and now > 1 and now < 179) and now or 68
        end
        comp:SetFOV(want)
    elseif camera.original then
        comp:SetFOV(camera.original)
        camera.original = nil
    end
end

fovFeature = Features.Define({
    id = "fov", page = "player", group = "Camera",
    name = "Custom field of view",
    desc = "Sets your first-person field of view beyond what the game's settings allow.",
    enable = ApplyFov, disable = ApplyFov,
    session = function() camera.original = nil end,
    tick = 0.25,
    update = ApplyFov,          -- the game puts its own value back now and then
})

zoomFeature = Features.Define({
    id = "zoom", page = "player", group = "Camera",
    hold = true,            -- also bindable as a key to hold
    name = "Zoom",
    desc = "Zooms your view in like binoculars. Bind it to a key to flick it on and off.",
    enable = ApplyFov, disable = ApplyFov,
    tick = 0.25,
    update = ApplyFov,
})

local function FovSlider(label, key, min, max)
    if ValueSlider(label, key, min, max, "%d degrees") then
        Core.Defer("field of view", function() ApplyFov(Core.Player()) end)
    end
end

fovFeature.draw = function()
    FovSlider("Field of view##fov", "fovValue", 30, 130)
    W.Help("Very wide views stretch the edges of the screen and can show the inside of your own body.")
end
zoomFeature.draw = function() FovSlider("Zoomed view##zoom", "zoomFov", 5, 60) end

-- Movement ------------------------------------------------------------------------------------------

local jump = ModifierFeature({
    id = "superjump", page = "player", group = "Movement",
    name = "Super jump",
    desc = "Multiplies how high you jump. Pair it with No fall damage.",
    modifiers = function() return { { "JumpHeight", "Multiplier", Config.data.values.jumpMultiplier } } end,
})
jump.draw = function() Player.TuneSlider(jump, "Jump height##jump", "jumpMultiplier", 1.5, 10, "x%.1f") end

local run = ModifierFeature({
    id = "runspeed", page = "player", group = "Movement",
    name = "Run speed",
    desc = "Multiplies how fast you walk and sprint.",
    modifiers = function() return { { "MaxSpeed", "Multiplier", Config.data.values.speedMultiplier } } end,
})
run.draw = function() Player.TuneSlider(run, "Speed##run", "speedMultiplier", 1.2, 5, "x%.1f") end

ModifierFeature({
    id = "nofall", page = "player", group = "Movement",
    name = "No fall damage",
    desc = "Falls deal no damage. A drop from extreme height can still be fatal: use Invulnerability for those.",
    modifiers = function() return { { "FallDamageReduction", "Additive", 100 } } end,
})

-- The leg-cyberware jumps, without the cyberware. The game uses one or the other, so they exclude each other.
local function JumpStyle(id, other, name, stat, desc)
    ModifierFeature({
        id = id, page = "player", group = "Movement", name = name, desc = desc,
        modifiers = function() return { { stat, "Additive", 1 } } end,
        afterApply = function(_, on)
            local o = Features.byId[other]
            if on and o and o.enabled then Features.Set(o, false, true) end
        end,
    })
end
JumpStyle("doublejump", "chargejump", "Double jump", "HasDoubleJump",
    "Jump again in mid-air, as with Reinforced Tendons. Switches Charged jump off.")
JumpStyle("chargejump", "doublejump", "Charged jump", "HasChargeJump",
    "Hold Jump to charge a much higher leap, as with Fortified Ankles. Switches Double jump off.")

ModifierFeature({
    id = "airdash", page = "player", group = "Movement",
    name = "Air dash",
    desc = "Dash while in the air, as with the Air Dash perk.",
    modifiers = function() return { { "HasDodgeAir", "Additive", 1 } } end,
})

-- Noclip: the player is moved by teleporting a little every frame, in the direction the camera
-- looks. Movement input is read from the game's own actions, so it follows your key bindings.
local FLY_REASON = "NightCityMenuFly"
-- god: the fly protection is on the player. landing: counts switch-offs, so only the latest one's timer takes it away.
local fly = { x = 0, y = 0, up = 0, down = 0, keys = {}, pos = nil, god = false, landing = 0 }

local function ResetFlyInput()
    fly.x, fly.y, fly.up, fly.down = 0, 0, 0, 0
    for k in pairs(fly.keys) do fly.keys[k] = nil end     -- runs every frame while the overlay is open: no new table
end

local function ActionInfo(action)
    local ok, name, kind, value = pcall(function()
        return Game.NameToString(action:GetName(action)), action:GetType(action).value, action:GetValue(action)
    end)
    if ok then return name, kind, value end
    ok, name, kind, value = pcall(function()
        return Game.NameToString(ListenerAction.GetName(action)), ListenerAction.GetType(action).value,
            ListenerAction.GetValue(action)
    end)
    if ok then return name, kind, value end
    return nil
end

local FLY_KEYS = { Forward = true, Back = true, Left = true, Right = true }

local function FlyAction(action)
    local name, kind, value = ActionInfo(action)
    if type(name) ~= "string" or type(kind) ~= "string" then return end
    local pressed, released = kind == "BUTTON_PRESSED", kind == "BUTTON_RELEASED"
    if name == "MoveX" or name == "MoveY" then
        if kind == "AXIS_CHANGE" and type(value) == "number" then
            if name == "MoveX" then fly.x = value else fly.y = value end
        end
    elseif FLY_KEYS[name] then
        if pressed then fly.keys[name] = true elseif released then fly.keys[name] = nil end
    elseif name == "Jump" then
        if pressed then fly.up, fly.down = 1, 0 elseif released then fly.up = 0 end
    elseif name == "ToggleCrouch" or name == "Crouch" then
        if pressed then fly.down = 1 elseif released then fly.down = 0 end
    end
end

local function Axis(value, plus, minus)
    return Core.Clamp(value + (plus and 1 or 0) - (minus and 1 or 0), -1, 1)
end

local noclip = Features.Define({
    id = "noclip", page = "player", group = "Movement",
    hold = true,            -- also bindable as a key to hold
    name = "Noclip (fly)",
    desc = "Fly through anything: move keys fly where the camera looks, Jump rises, Crouch sinks. "
        .. "You cannot be killed while flying, or for a few seconds after you switch it off.",
    init = function()
        Observe("PlayerPuppet", "OnAction", function(_, action)
            local f = Features.byId.noclip
            if f and f.enabled then pcall(FlyAction, action) end
        end)
    end,
    enable = function(player)
        ResetFlyInput()
        fly.pos = nil
        -- Switched on again before the last landing protection ran out (a held key does that): that one is
        -- taken off first, so there is only ever one to remove and none is left behind for good.
        local gms, id = Game.GetGodModeSystem(), player:GetEntityID()
        if fly.god then gms:RemoveGodMode(id, gameGodModeType.Immortal, FLY_REASON) end
        gms:AddGodMode(id, gameGodModeType.Immortal, FLY_REASON)
        fly.god = true
    end,
    disable = function()
        ResetFlyInput()
        fly.pos = nil
        -- Stay protected while dropping back to the ground. Only the latest switch-off's timer counts.
        fly.landing = fly.landing + 1
        local mine = fly.landing
        Core.After(6, "noclip landing", function()
            local f, player = Features.byId.noclip, Core.Player()
            if (f and f.enabled) or fly.landing ~= mine or not fly.god or not player then return end
            fly.god = false
            Game.GetGodModeSystem():RemoveGodMode(player:GetEntityID(), gameGodModeType.Immortal, FLY_REASON)
        end)
    end,
    -- A loaded save has a new player without the protection.
    session = function() fly.pos = nil; fly.god = false; ResetFlyInput() end,
    update = function(player, dt)
        if Core.cache.inVehicle then fly.pos = nil return end
        if Core.overlayOpen then ResetFlyInput() end     -- keys released while the overlay has the keyboard are never seen

        local here = player:GetWorldPosition()
        local pos = fly.pos
        -- Something else moved the player (a teleport, a cutscene): carry on from there.
        if not pos or Core.Distance(pos, here) > 4 then
            pos = { x = here.x, y = here.y, z = here.z }
            fly.pos = pos
        end

        local mx = Axis(fly.x, fly.keys.Right, fly.keys.Left)
        local my = Axis(fly.y, fly.keys.Forward, fly.keys.Back)
        local mz = fly.up - fly.down
        if mx ~= 0 or my ~= 0 or mz ~= 0 then
            local cam = Game.GetCameraSystem()
            local f, r = cam:GetActiveCameraForward(), cam:GetActiveCameraRight()
            local step = Config.data.values.flySpeed * math.min(tonumber(dt) or 0, 0.1)
            pos.x = pos.x + (f.x * my + r.x * mx) * step
            pos.y = pos.y + (f.y * my + r.y * mx) * step
            pos.z = pos.z + (f.z * my + r.z * mx + mz) * step
        end
        Game.GetTeleportationFacility():Teleport(player, Vector4.new(pos.x, pos.y, pos.z, 1),
            EulerAngles.new(0, 0, player:GetWorldYaw()))
    end,
})
noclip.draw = function() ValueSlider("Fly speed##fly", "flySpeed", 3, 80, "%d m/s") end

-- Cyberware & items ---------------------------------------------------------------------------------

Features.Define({
    id = "ram", page = "player", group = "Cyberware & items",
    name = "Infinite RAM",
    desc = "RAM refills instantly, so quickhacks can be chained back to back.",
    tick = 0.1,
    update = function(player) Core.RefillPools(player, { "Memory" }) end,
})

local CAMO_TAGS = { "CamoActiveOnPlayer", "OpticalCamoSlideCoolPerk", "OpticalCamoGrapple" }
Features.Define({
    id = "charges", page = "player", group = "Cyberware & items",
    name = "Infinite charges",
    desc = "Healing items, grenades, Projectile Launch System, optical camo and Face-plate always recharge.",
    tick = 0.25,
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
    Player.TuneSlider(carry, "Bonus weight##carry", "carryCapacity", 50, 5000, "%d", true)
    ImGui.SameLine()
    if ImGui.SmallButton("Apply##carry") then Core.Defer(carry.name, carry.rebuild) end
end

ModifierFeature({
    id = "hackcooldown", page = "player", group = "Cyberware & items",
    name = "No quickhack cooldowns",
    desc = "Quickhacks are ready again as soon as they are used.",
    modifiers = function() return { { "QuickhacksCooldownReduction", "Additive", 1 } } end,
})

ModifierFeature({
    id = "cwcooldown", page = "player", group = "Cyberware & items",
    name = "No cyberware cooldowns",
    desc = "Sandevistan, Berserk and other cyberware with a cooldown are ready again straight away.",
    modifiers = function()
        return {
            { "CyberwareCooldownReduction", "Additive", 1 },
            { "TimeDilationSandevistanCooldownReduction", "Additive", 1 },
            { "BerserkCooldownReduction", "Additive", 1 },
        }
    end,
})

-- Body: flat bonuses to the player's own stats --------------------------------------------------------

local function BonusFeature(id, name, desc, stat, key, min, max, fmt, pool)
    local f
    f = ModifierFeature({
        id = id, page = "player", group = "Body", name = name, desc = desc,
        modifiers = function() return { { stat, "Additive", Config.data.values[key] } } end,
        afterApply = function(player, on)
            if on and pool then pcall(Core.RefillPools, player, { pool }) end
        end,
    })
    f.draw = function() Player.TuneSlider(f, "##" .. id, key, min, max, fmt, true) end
    return f
end

BonusFeature("bonushealth", "Bonus health", "Adds to your maximum health.", "Health", "bonusHealth", 50, 5000, "+%d health", "Health")
BonusFeature("bonusarmor", "Bonus armor", "Adds armor, so every hit does less damage.", "Armor", "bonusArmor", 50, 5000, "+%d armor")
BonusFeature("bonusram", "Bonus RAM", "Adds to your maximum RAM (needs a cyberdeck to be of use).", "Memory", "bonusRam", 1, 60, "+%d RAM", "Memory")

-- Stealth & senses ----------------------------------------------------------------------------------

ModifierFeature({
    id = "invisible", page = "player", group = "Stealth & senses",
    name = "Invisible to enemies",
    desc = "Enemies, cameras and turrets should not notice you.",
    modifiers = function() return { { "Visibility", "Multiplier", 0 } } end,
    afterApply = function(player, on) pcall(function() player:SetInvisible(on) end) end,
})

ModifierFeature({
    id = "silent", page = "player", group = "Stealth & senses",
    name = "Silent running",
    desc = "Running makes no noise (the game's own silent-running perk).",
    modifiers = function() return { { "CanRunSilently", "Additive", 1 } } end,
})

local tagged, tagFailures = {}, 0
local function ClearTags()
    local E = require("modules/entities")
    for key, id in pairs(tagged) do
        local ent = E.Resolve(id)
        if ent then pcall(function() GameObject.UntagObject(ent) end) end
        tagged[key] = nil
    end
end

Features.Define({
    id = "tagnpcs", page = "player", group = "Stealth & senses",
    name = "Outline nearby NPCs",
    desc = "Marks every NPC within 50 m, like tagging them with the scanner, so they stay outlined through walls.",
    enable = function() tagFailures = 0 end,
    disable = ClearTags,
    session = function() tagged = {} end,
    tick = 1,
    update = function()
        local E = require("modules/entities")
        -- Forget NPCs that are gone, so the list stays small and one that comes back is outlined again.
        for key, id in pairs(tagged) do
            if not E.Resolve(id) then tagged[key] = nil end
        end
        for _, npc in ipairs(E.NPCsAround(50, 40)) do
            local id = npc:GetEntityID()
            local key = E.Key(id)
            if not tagged[key] then
                if pcall(function() GameObject.TagObject(npc) end) then
                    tagged[key] = id
                    tagFailures = 0
                else
                    tagFailures = tagFailures + 1
                end
            end
        end
        if tagFailures >= 3 then
            tagFailures = 0
            Features.Set("tagnpcs", false, true)
            Core.Notify("Outline nearby NPCs switched off: tagging does not work in this game version.", "error")
        end
    end,
})

-- No netrunner trace: two hooks, both registered once at start and passing straight through while the toggle is off.
-- The game asks NPCPuppet.RevealPlayerPositionIfNeeded (a static function) whether a noticed quickhack starts a
-- trace, and every trace that does start reaches the player as a HackTargetEvent flagged isRevealPositionAction.

---Calls the game's own function with the arguments it was given. CET hands the original as the last argument,
---so the argument count is read instead of assumed (the third parameter of the reveal check is optional).
local function PassThrough(...)
    local n = select("#", ...)
    local args = { ... }
    local wrapped = args[n]
    if type(wrapped) ~= "function" then return nil end
    return wrapped(unpack(args, 1, n - 1))
end

local function TraceBlocked()
    local f = Features.byId.notrace
    return f ~= nil and f.enabled
end

local function IsRevealEvent(evt)
    local ok, reveal = pcall(function() return evt.settings.isRevealPositionAction end)
    return ok and reveal == true
end

-- Every stop is counted, and written to the log at most once every few seconds with the running count,
-- so a bug report shows whether the hooks ever fired without a quickhack fight flooding the log.
local traceLog = { checks = 0, events = 0, lastCheck = -math.huge, lastEvent = -math.huge }

local function NoteTraceStop(kind)
    local now = Core.time or 0
    if kind == "event" then
        traceLog.events = traceLog.events + 1
        if now - traceLog.lastEvent >= 2 then
            traceLog.lastEvent = now
            Core.Log("info", string.format("No netrunner trace: blocked a netrunner trace on you (%d so far)", traceLog.events))
        end
    else
        traceLog.checks = traceLog.checks + 1
        if now - traceLog.lastCheck >= 5 then
            traceLog.lastCheck = now
            Core.Log("info", string.format("No netrunner trace: told the game not to start a trace after a quickhack (%d so far)", traceLog.checks))
        end
    end
end

Features.Define({
    id = "notrace", page = "player", group = "Stealth & senses",
    name = "No netrunner trace",
    desc = "Enemy netrunners, NCPD and MaxTac cannot trace your position after a quickhack. Being seen or heard still counts.",
    init = function()
        Override("NPCPuppet", "RevealPlayerPositionIfNeeded;ScriptedPuppetEntityIDBool", function(...)
            if not TraceBlocked() then return PassThrough(...) end
            pcall(NoteTraceStop, "check")
            return false
        end)
        Override("PlayerPuppet", "OnHackTargetEvent", function(this, evt, wrapped)
            if TraceBlocked() and IsRevealEvent(evt) then
                pcall(NoteTraceStop, "event")
                return false
            end
            if type(wrapped) == "function" then return wrapped(evt) end
        end)
    end,
})

-- Police --------------------------------------------------------------------------------------------

local function Prevention()
    return Game.GetScriptableSystemsContainer():Get("PreventionSystem")
end

-- Heal, Refill and the wanted level are asked for from buttons on several pages and from hotkeys: they put
-- themselves on the next game update, so no caller changes the game while the overlay is drawn.
function Player.SetWanted(stars)
    Core.Defer("wanted level", function()
        Core.WithPlayer("Wanted level", function()
            Prevention():ChangeHeatStage(stars, "")
            Core.Notify(stars == 0 and "Wanted level cleared." or ("Wanted level set to " .. stars .. "."))
        end)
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
    Core.Defer("heal", function()
        Core.WithPlayer("Heal", function(player)
            local sps = Game.GetStatPoolsSystem()
            sps:RequestSettingStatPoolMaxValue(player:GetEntityID(), gamedataStatPoolType.Health, player)
            Core.Notify("Health restored.")
        end)
    end)
end

local REFILL_POOLS = { "Health", "Stamina", "Memory", "Oxygen", "HealingItemsCharges", "GrenadesCharges",
                       "ProjectileLauncherCharges", "CWMaskCharges" }

function Player.RefillAll()
    Core.Defer("refill", function()
        Core.WithPlayer("Refill", function(player)
            local sps = Game.GetStatPoolsSystem()
            local id = player:GetEntityID()
            for _, name in ipairs(REFILL_POOLS) do
                local pool = gamedataStatPoolType[name]
                if pool ~= nil then pcall(function() sps:RequestSettingStatPoolMaxValue(id, pool, player) end) end
            end
            Core.Notify("Health, stamina, RAM and charges refilled.")
        end)
    end)
end

-- Self effects: the game's own buffs, put on the player ------------------------------------------------

local SELF_EFFECTS = {
    { "Berserk",         "BaseStatusEffect.BerserkPlayerBuff" },
    { "Sandevistan",     "BaseStatusEffect.SandevistanPlayerBuff" },
    { "Kerenzikov",      "BaseStatusEffect.KerenzikovPlayerBuff" },
    { "Optical camo",    "BaseStatusEffect.OpticalCamoPlayerBuffLegendary" },
    { "Combat stim",     "BaseStatusEffect.CombatStim" },
    { "Health booster",  "BaseStatusEffect.HealthBooster" },
    { "Stamina booster", "BaseStatusEffect.StaminaBooster" },
    { "RAM booster",     "BaseStatusEffect.MemoryBooster" },
    { "Carry booster",   "BaseStatusEffect.CarryCapacityBooster" },
    { "Drunk",           "BaseStatusEffect.Drunk" },
}
local NEGATIVE_EFFECTS = {
    "PlayerBleeding", "PlayerBurning", "PlayerPoisoned", "PlayerElectrocuted", "PlayerExhausted",
    "Bleeding", "Burning", "Poisoned", "Electrocuted", "Blind", "Stun", "Drunk", "AlcoholDebuff", "Exhausted",
    "CyberwareMalfunction", "Wounded", "CrippledArmLeft", "CrippledArmRight", "CrippledLegLeft", "CrippledLegRight",
}

function Player.SelfEffect(index)
    local effect = SELF_EFFECTS[index]
    if not effect then return end
    Core.Defer("self effect", function()
        Core.WithPlayer(effect[1], function(player)
            local id = player:GetEntityID()
            Game.GetStatusEffectSystem():ApplyStatusEffect(id, TweakDBID.new(effect[2]), player:GetRecordID(), id)
            Core.Notify(effect[1] .. " applied.")
        end)
    end)
end

local function RemoveEffect(player, name)
    local id = TweakDBID.new("BaseStatusEffect." .. name)
    if pcall(function() StatusEffectHelper.RemoveStatusEffect(player, id) end) then return true end
    return pcall(function() Game.GetStatusEffectSystem():RemoveStatusEffect(player:GetEntityID(), id) end)
end

function Player.ClearNegative()
    Core.Defer("clear effects", function()
        local player = Core.Player()
        if not player then Core.Notify("Load a save first.", "warn") return end
        local n = 0
        for _, name in ipairs(NEGATIVE_EFFECTS) do
            if RemoveEffect(player, name) then n = n + 1 end
        end
        if n == 0 then
            Core.Notify("Clearing effects does not work in this game version.", "error")
        else
            Core.Notify("Negative effects cleared.")
        end
    end)
end

---Asks the game for a quick save right now.
---@return "ok"|"locked"|"error"
function Player.TrySave()
    local ok, err = pcall(function()
        local handler = GetSingleton("inkMenuScenario"):GetSystemRequestsHandler()
        local locked = false
        pcall(function() locked = handler:IsSavingLocked() == true end)
        if locked then error("locked", 0) end
        handler:QuickSave()
    end)
    if ok then return "ok" end
    if tostring(err) == "locked" then return "locked" end
    Core.LogOnce("quick save: " .. tostring(err))
    return "error"
end

function Player.QuickSave()
    Core.Defer("quick save", function()
        if not Core.Player() then Core.Notify("Load a save first.", "warn") return end
        local result = Player.TrySave()
        if result == "ok" then
            Core.Notify("Quick save requested.")
        elseif result == "locked" then
            Core.Notify("The game does not allow saving right now.", "warn")
        else
            Core.Notify("Quick save does not work in this game version.", "error")
        end
    end)
end

local function DrawSelfEffects()
    W.Section("Self effects", "the game's own buffs, on you")
    for i, effect in ipairs(SELF_EFFECTS) do
        if (i - 1) % 5 ~= 0 then ImGui.SameLine() end
        if W.Button(effect[1] .. "##self", 124) then Player.SelfEffect(i) end
    end
    if W.Primary("Clear negative effects") then Player.ClearNegative() end
    W.Help("Each buff runs for the game's normal duration. Clear removes burning, bleeding, poison, shock, blindness, drunkenness and crippled limbs.")
end

function Player.DrawActions()
    W.Section("Quick actions")
    if W.Primary("Heal", 120) then Player.Heal() end
    ImGui.SameLine()
    if W.Button("Refill everything", 160) then Player.RefillAll() end
    ImGui.SameLine()
    if W.Button("Quick save", 120) then Player.QuickSave() end
    DrawSelfEffects()

    W.Section("Wanted level")
    ValueSlider("Stars##wanted", "wantedStars", 1, 5, "%d")
    ImGui.SameLine()
    if W.Button("Set##wanted") then Player.SetWanted(Config.data.values.wantedStars) end
    ImGui.SameLine()
    if W.Primary("Clear##wanted") then Player.SetWanted(0) end
    W.Dim(string.format("Current heat: %d star(s)", Core.cache.heat or 0))
end

return Player
