-- Night City Menu :: entities
-- Everything that touches other entities in the world (spawned NPCs and vehicles, the NPC you are
-- looking at) goes through here. Rules that keep this stable:
--   * Entities are remembered by ID, never by handle. A handle is looked up again every time it is
--     needed, so a despawned / streamed-out entity is simply "not there" instead of a stale pointer.
--   * Spawns are queued and created one at a time, with caps, and the queue waits while the frame
--     rate is very low or no save is loaded.
--   * A spawn that never shows up is deleted again after a few seconds.
--   * Every game call is protected; a missing API on another game version turns into a message.
-- Spawning uses Codeware's DynamicEntitySystem (the same system Appearance Menu Mod uses).

local Core = require("modules/core")
local Config = require("modules/config")

local E = {
    list = {},        -- tracked spawns: { id, key, kind, record, label, state, born, opts }
    queue = {},       -- waiting spawn requests
    frozen = {},      -- [key] = EntityID of NPCs we froze
    godded = {},      -- [key] = EntityID of NPCs we made invulnerable
    stats = { spawned = 0, failed = 0, despawned = 0 },
    holding = nil,    -- why the queue is waiting right now (shown in the UI), or nil
}

local TAG, TAG_KIND, TAG_SQUAD = "NCM", { npc = "NCM_NPC", vehicle = "NCM_VEH" }, "NCM_SQUAD"
local REASON = "NightCityMenuNPC"      -- own reason: removing it must not touch "Invulnerable vehicles" (vehicles.lua)
E.HARD_LIMIT = { npc = 40, vehicle = 15 }
E.MAX_QUEUE = 40
local SPAWN_INTERVAL = 0.3      -- seconds between two spawns
local SPAWN_TIMEOUT = 8         -- seconds a spawn may take to appear
local MIN_FPS = 12              -- the queue waits below this

local smoothedDt = 1 / 60
local lastSpawn = -math.huge

-- Basics -----------------------------------------------------------------------------------------------

local function System()
    local ok, sys = pcall(function() return Game.GetDynamicEntitySystem() end)
    if ok and sys ~= nil then return sys end
    return nil
end

local availability = { at = -math.huge, ok = false }

---@return boolean available, string? reason
function E.Available()
    if Core.time - availability.at > 0.5 then
        availability.at, availability.ok = Core.time, System() ~= nil
    end
    if not availability.ok then return false, "Spawning needs the Codeware mod (not found)." end
    return true
end

function E.Key(id)
    local ok, h = pcall(function() return tostring(id.hash) end)
    return ok and h or tostring(id)
end

---Looks an entity up by ID. Returns nil when it is gone, not loaded, or not usable.
function E.Resolve(id)
    if id == nil then return nil end
    local ok, ent = pcall(function() return Game.FindEntityByID(id) end)
    if not ok or ent == nil then return nil end
    if IsDefined then
        local ok2, defined = pcall(IsDefined, ent)
        if ok2 and defined == false then return nil end
    end
    return ent
end

local function is(ent, method)
    local ok, r = pcall(function() return ent[method](ent) end)
    return ok and r == true
end

function E.IsNPC(ent) return ent ~= nil and is(ent, "IsNPC") end
function E.IsVehicle(ent) return ent ~= nil and is(ent, "IsVehicle") end
function E.IsPlayer(ent) return ent ~= nil and is(ent, "IsPlayer") end

function E.Limit(kind)
    local v = Config.data.values
    local n = kind == "npc" and v.spawnLimitNpc or v.spawnLimitVehicle
    return Core.Clamp(math.floor(tonumber(n) or 1), 1, E.HARD_LIMIT[kind])
end

---Tracked spawns of a kind (all kinds when nil), plus how many requests are still queued.
function E.Count(kind)
    local n, queued = 0, 0
    for _, e in ipairs(E.list) do
        if (kind == nil or e.kind == kind) and e.state ~= "dead" then n = n + 1 end
    end
    for _, q in ipairs(E.queue) do
        if kind == nil or q.kind == kind then queued = queued + 1 end
    end
    return n, queued
end

-- Positions --------------------------------------------------------------------------------------------

---A point `distance` metres in front of the player, `side` metres to their right.
local function InFront(player, distance, side, up)
    local p, f = player:GetWorldPosition(), player:GetWorldForward()
    local x = p.x + f.x * distance + f.y * (side or 0)
    local y = p.y + f.y * distance - f.x * (side or 0)
    return Vector4.new(x, y, p.z + (up or 0), 1)
end

---The walkable ground under (or just below) a point, or nil when the game cannot find any there.
---NPCs only stand and move on walkable ground; put anywhere else (past the edge of a stairway or
---catwalk, for example) they hang in the air and do nothing.
-- The lookup lives on the navigation system; older game versions had it on a separate navigation system.
local NAV_GETTERS = { "GetNavigationSystem", "GetAINavigationSystem" }

local function GroundAt(pos, reference)
    local ok, point = false, "no navigation system"
    for _, getter in ipairs(NAV_GETTERS) do
        ok, point = pcall(function()
            local probe = Vector4.new(pos.x, pos.y, pos.z + 1.0, 1)
            return Game[getter]():GetNearestNavmeshPointBelowOnlyHumanNavmesh(probe, 1.0, 5)
        end)
        if ok then break end
    end
    if not ok then return nil, "lookup failed: " .. tostring(point) end
    if point == nil then return nil, "lookup returned nothing" end
    local okXyz, x, y, z = pcall(function() return point.x, point.y, point.z end)
    if not okXyz or type(x) ~= "number" or type(y) ~= "number" or type(z) ~= "number" then
        return nil, "lookup returned an unexpected value (" .. tostring(point) .. ")"
    end
    if x == 0 and y == 0 and z == 0 then return nil, "no walkable ground at that point" end
    if math.abs(z - reference.z) > 6 then return nil, string.format("nearest ground is %.0f m above/below", z - reference.z) end
    return Vector4.new(x, y, z, 1)
end

---Where to put an NPC: on walkable ground in front of the player, trying closer spots when the
---first choice has none. Returns the position and whether ground was found.
local function NpcSpot(player, distance, side)
    local here = player:GetWorldPosition()
    local why
    for _, d in ipairs({ distance, distance * 0.6, 1.2, 0.6, 0 }) do
        local spot, reason = GroundAt(InFront(player, d, d == distance and side or 0, 0), here)
        if spot then return spot, true end
        why = reason
    end
    -- No ground information at all: right next to the player, who is standing on something.
    return InFront(player, 0.8, 0, 0), false, why
end

local function Facing(yaw)
    return EulerAngles.ToQuat(EulerAngles.new(0, 0, yaw))
end

-- Spawning ---------------------------------------------------------------------------------------------

---Queues a spawn. kind = "npc" | "vehicle", record = TweakDB record name ("Character.Judy").
---opts.mode for NPCs: "default" | "friendly" | "companion" | "hostile".
---@return boolean queued
function E.Request(kind, record, label, opts, count)
    local ok, why = E.Available()
    if not ok then Core.Notify(why, "warn") return false end
    if not Core.Player() then Core.Notify("Load a save first.", "warn") return false end
    if type(record) ~= "string" or record == "" then return false end
    if kind ~= "npc" and kind ~= "vehicle" then return false end
    if type(opts) ~= "table" then opts = {} end

    count = Core.Clamp(math.floor(tonumber(count) or 1), 1, 10)
    local live, queued = E.Count(kind)
    local room = math.min(E.Limit(kind) - live - queued, E.MAX_QUEUE - #E.queue)
    if room <= 0 then
        Core.Notify(string.format("%s limit reached (%d). Despawn some first, or raise the limit.",
            kind == "npc" and "NPC" or "Vehicle", E.Limit(kind)), "warn")
        return false
    end
    if count > room then
        Core.Notify(string.format("Spawning %d of %d: the %s limit is %d.", room, count, kind == "npc" and "NPC" or "vehicle", E.Limit(kind)), "info")
        count = room
    end
    for i = 1, count do
        -- Slots carry on from what is already out and waiting, so one-at-a-time spawns do not land on the same spot.
        table.insert(E.queue, { kind = kind, record = record, label = tostring(label or record), opts = opts, slot = live + queued + i - 1 })
    end
    return true
end

local function CreateNow(req)
    local sys = System()
    local player = Core.Player()
    if not player then return false, "no save is loaded" end
    if not sys then return false, "Codeware is not available" end

    local spec = DynamicEntitySpec.new()
    spec.recordID = TweakDBID.new(req.record)
    -- Squad members carry their own tag, so a reloaded menu still knows who is in the squad.
    if req.kind == "npc" and req.opts.mode == "companion" then
        spec.tags = { TAG, TAG_KIND[req.kind], TAG_SQUAD }
    else
        spec.tags = { TAG, TAG_KIND[req.kind] }
    end
    spec.persistState = false       -- gone after a save load: nothing of ours ends up in save files
    spec.persistSpawn = false
    spec.alwaysSpawned = false      -- streams out with distance like any other entity
    spec.spawnInView = true

    local yaw = player:GetWorldYaw()
    if req.kind == "vehicle" then
        -- In front and side-on, far enough that it cannot land on the player.
        spec.position = InFront(player, 7 + req.slot * 4, 0, 0.5)
        spec.orientation = Facing(yaw + 90)
    else
        -- A loose row in front of the player, facing them.
        local side = ((req.slot % 5) - 2) * 1.2
        local spot, grounded, why = NpcSpot(player, 3 + math.floor(req.slot / 5) * 1.5, side)
        spec.position = spot
        spec.orientation = Facing(yaw + 180)
        if not grounded then
            Core.Log("warn", "No walkable ground found near you for " .. req.label .. " (" .. tostring(why) .. "); spawned next to you instead")
        end
    end

    local id = sys:CreateEntity(spec)
    if id == nil then return false, "the game refused this record" end
    -- Where it was asked for, kept as plain numbers for the spawn report in the log.
    local asked
    pcall(function() asked = { x = spec.position.x, y = spec.position.y, z = spec.position.z } end)
    table.insert(E.list, {
        id = id, key = E.Key(id), kind = req.kind, record = req.record, label = req.label,
        state = "spawning", born = Core.time, opts = req.opts, asked = asked,
    })
    return true
end

-- NPC behaviour ----------------------------------------------------------------------------------------

---Makes an NPC follow and fight for the player.
function E.MakeCompanion(npc)
    local player = Core.Player()
    if not player then return false end
    local controller = npc:GetAIControllerComponent()
    local role = controller:GetAIRole()
    if role then
        -- Crowd NPCs cannot change role twice.
        if is(npc, "IsCrowd") and role:IsA("AIFollowerRole") then return true end
        role:OnRoleCleared(npc)
    end
    local follower = AIFollowerRole.new()
    follower.followerRef = Game.CreateEntityReference("#player", {})
    controller:SetAIRole(follower)
    controller:OnAttach()

    local mine = player:GetAttitudeAgent()
    npc:GetAttitudeAgent():SetAttitudeGroup(mine:GetAttitudeGroup())
    npc:GetAttitudeAgent():SetAttitudeTowards(mine, EAIAttitude.AIA_Friendly)
    pcall(function()
        npc.isPlayerCompanionCached = true
        npc.isPlayerCompanionCachedTimeStamp = 0
    end)
    pcall(function() npc.NPCManager:ScaleToPlayer() end)
    return true
end

---attitude = "friendly" | "neutral" | "hostile"
function E.SetAttitude(npc, attitude)
    local player = Core.Player()
    if not player then return false end
    local mine, theirs = player:GetAttitudeAgent(), npc:GetAttitudeAgent()
    if attitude == "friendly" then
        theirs:SetAttitudeGroup(mine:GetAttitudeGroup())
        theirs:SetAttitudeTowards(mine, EAIAttitude.AIA_Friendly)
    elseif attitude == "neutral" then
        theirs:SetAttitudeTowards(mine, EAIAttitude.AIA_Neutral)
    else
        theirs:SetAttitudeTowards(mine, EAIAttitude.AIA_Hostile)
        -- Point them at the player so they actually attack (not available on every version).
        pcall(function() TargetTrackingExtension.InjectThreat(npc, player) end)
    end
    return true
end

function E.Kill(npc)
    if E.IsPlayer(npc) then return false end
    -- One the menu made invulnerable would shrug the kill off.
    if E.godded[E.Key(npc:GetEntityID())] then pcall(E.SetInvulnerable, npc, false) end
    npc:Kill(Core.Player(), false, false)
    return true
end

---Freezes / unfreezes an NPC in place.
function E.SetFrozen(npc, on)
    local id = npc:GetEntityID()
    local key = E.Key(id)
    if on then
        TimeDilationHelper.SetIndividualTimeDilation(npc, CName.new("radialMenu"), 0.0)
        E.frozen[key] = id
    else
        TimeDilationHelper.UnsetIndividualTimeDilation(npc)
        E.frozen[key] = nil
    end
    return true
end

function E.IsFrozen(npc)
    local ok, key = pcall(function() return E.Key(npc:GetEntityID()) end)
    return ok and E.frozen[key] ~= nil
end

function E.SetInvulnerable(ent, on)
    local id = ent:GetEntityID()
    local key = E.Key(id)
    local gms = Game.GetGodModeSystem()
    if on then
        if not E.godded[key] then
            gms:AddGodMode(id, gameGodModeType.Invulnerable, REASON)
            E.godded[key] = id
        end
    elseif E.godded[key] then
        gms:RemoveGodMode(id, gameGodModeType.Invulnerable, REASON)
        E.godded[key] = nil
    end
    return true
end

function E.IsInvulnerable(ent)
    local ok, key = pcall(function() return E.Key(ent:GetEntityID()) end)
    return ok and E.godded[key] ~= nil
end

local function Send(npc, cmd)
    npc:GetAIControllerComponent():SendCommand(cmd)
    return true
end

---Teleports an NPC next to the player.
local bring = { at = -math.huge, n = 0 }
function E.BringToPlayer(npc)
    local player = Core.Player()
    if not player then return false end
    -- Several brought in one go stand in a row instead of inside each other.
    if Core.time - bring.at > 0.5 then bring.n = 0 end
    bring.at = Core.time
    local side = ((bring.n % 5) - 2) * 1.0
    local back = math.floor(bring.n / 5) * 1.2
    bring.n = bring.n + 1
    local cmd = NewObject("handle:AITeleportCommand")
    cmd.position = (NpcSpot(player, 1.8 + back, bring.n == 1 and 0 or side))
    cmd.rotation = player:GetWorldYaw() + 180
    cmd.doNavTest = false
    return Send(npc, cmd)
end

---Makes an NPC walk ("Walk") or run ("Sprint") to the player's position.
function E.MoveToPlayer(npc, movement)
    local player = Core.Player()
    if not player then return false end
    local dest = NewObject("WorldPosition")
    dest:SetVector4(dest, player:GetWorldPosition())
    local spec = NewObject("AIPositionSpec")
    spec:SetWorldPosition(spec, dest)
    local cmd = NewObject("handle:AIMoveToCommand")
    cmd.movementTarget = spec
    cmd.rotateEntityTowardsFacingTarget = false
    cmd.ignoreNavigation = false
    cmd.desiredDistanceFromTarget = 2
    cmd.movementType = movement or "Walk"
    cmd.finishWhenDestinationReached = true
    return Send(npc, cmd)
end

function E.FollowPlayer(npc)
    local player = Core.Player()
    if not player then return false end
    local cmd = NewObject("handle:AIFollowTargetCommand")
    cmd.desiredDistance = 2
    cmd.matchSpeed = true
    cmd.stopWhenDestinationReached = false
    cmd.target = player
    cmd.movementType = "Walk"
    cmd.teleport = false
    cmd.tolerance = 2
    cmd.lookAtTarget = player
    return Send(npc, cmd)
end

function E.HoldPosition(npc, seconds)
    local cmd = NewObject("handle:AIHoldPositionCommand")
    cmd.duration = seconds or 30
    cmd.ignoreInCombat = false
    cmd.removeAfterCombat = false
    return Send(npc, cmd)
end

function E.UnlockVehicle(vehicle)
    vehicle:GetVehiclePS():UnlockAllVehDoors()
    return true
end

---Vehicles around the player (not the one the player is in).
function E.VehiclesAround(radius, max)
    local player = Core.Player()
    local out = {}
    if not player then return out end
    local ok, err = pcall(function()
        local query = Game["TSQ_ALL;"]()
        query.maxDistance = radius
        local success, parts = Game.GetTargetingSystem():GetTargetParts(player, query)
        if not success or not parts then return end
        local mine = player:GetMountedVehicle()
        local mineKey = mine and E.Key(mine:GetEntityID()) or nil
        local seen = {}
        for _, part in ipairs(parts) do
            if #out >= (max or 15) then break end
            local ent = part:GetComponent(part):GetEntity()
            if ent and E.IsVehicle(ent) then
                local key = E.Key(ent:GetEntityID())
                if not seen[key] and key ~= mineKey then
                    seen[key] = true
                    table.insert(out, ent)
                end
            end
        end
    end)
    if not ok then Core.Log("warn", "Nearby vehicle search unavailable: " .. tostring(err)) end
    return out
end

---Blows a vehicle up: the game's own vehicle explosion, or a grenade blast on it when that is unavailable.
function E.ExplodeVehicle(vehicle)
    local player = Core.Player()
    if not player then return false end
    if pcall(function() vehicle.vehicleComponent:ExplodeVehicle(player) end) then return true end
    local record = TweakDB:GetRecord("Attacks.FragGrenade")
    if record == nil then error("attack record missing") end
    CombatGadgetHelper.SpawnAttack(vehicle, 5, record, player)
    return true
end

---True when the NPC currently treats the player as an enemy.
function E.IsHostile(npc)
    local ok, hostile = pcall(function()
        local a = npc:GetAttitudeAgent():GetAttitudeTowards(Core.Player():GetAttitudeAgent())
        return string.find(string.lower(tostring(a.value)), "hostile", 1, true) ~= nil
    end)
    return ok and hostile == true
end

---Puts the player into a seat of `vehicle` (the driver's seat by default).
function E.EnterVehicle(vehicle, seat)
    local player = Core.Player()
    if not player then error("no player") end
    if player:GetMountedVehicle() ~= nil then
        Core.Notify("Get out of your current vehicle first.", "warn")
        return false
    end
    seat = seat or "seat_front_left"
    local vehicleId = vehicle:GetEntityID()

    local data = NewObject("handle:gameMountEventData")
    data.isInstant = false
    data.slotName = seat
    data.mountParentEntityId = vehicleId
    data.entryAnimName = "forcedTransition"

    local slot = NewObject("gamemountingMountingSlotId")
    slot.id = seat

    local info = NewObject("gamemountingMountingInfo")
    info.childId = player:GetEntityID()
    info.parentId = vehicleId
    info.slotId = slot

    local request = NewObject("handle:gamemountingMountingRequest")
    request.lowLevelMountingInfo = info
    request.mountData = data
    pcall(function() vehicle:GetVehiclePS():UnlockAllVehDoors() end)
    Game.GetMountingFacility():Mount(request)
    return true
end

-- Looking at / around ------------------------------------------------------------------------------

---The NPC or vehicle under the crosshair, or nil.
function E.LookedAt()
    local player = Core.Player()
    if not player then return nil end
    local ok, target = pcall(function()
        local ts = Game.GetTargetingSystem()
        return ts:GetLookAtObject(player, true, false) or ts:GetLookAtObject(player, false, false)
    end)
    if not ok or target == nil then return nil end
    if E.IsPlayer(target) then return nil end
    if E.IsNPC(target) or E.IsVehicle(target) then return target end
    return nil
end

---NPCs within `radius` metres of the player (at most `max`).
function E.NPCsAround(radius, max)
    local player = Core.Player()
    local out = {}
    if not player then return out end
    local ok, err = pcall(function()
        local query = Game["TSQ_NPC;"]()
        query.maxDistance = radius
        local success, parts = Game.GetTargetingSystem():GetTargetParts(player, query)
        if not success or not parts then return end
        local seen = {}
        for _, part in ipairs(parts) do
            if #out >= (max or 40) then break end
            local ent = part:GetComponent(part):GetEntity()
            if ent and E.IsNPC(ent) then
                local key = E.Key(ent:GetEntityID())
                if not seen[key] then
                    seen[key] = true
                    table.insert(out, ent)
                end
            end
        end
    end)
    if not ok then Core.Log("warn", "Nearby NPC search unavailable: " .. tostring(err)) end
    return out
end

-- Despawning -------------------------------------------------------------------------------------------

local function PlayerVehicleKey()
    local ok, key = pcall(function()
        local v = Core.Player():GetMountedVehicle()
        return v and E.Key(v:GetEntityID()) or nil
    end)
    return ok and key or nil
end

local function Tracked(entry)
    for i, e in ipairs(E.list) do
        if e == entry then return i end
    end
    return nil
end

local function Forget(entry)
    local i = Tracked(entry)
    if i then table.remove(E.list, i) end
    E.frozen[entry.key], E.godded[entry.key] = nil, nil
end

---Removes one of our spawns from the world. An entry that is no longer tracked (despawned twice from
---a double click, timed out or removed by the game meanwhile) is left alone and gives false.
function E.Despawn(entry, quiet)
    if not Tracked(entry) then return false end
    if entry.kind == "vehicle" and entry.key == PlayerVehicleKey() then
        if not quiet then Core.Notify("Get out of the vehicle before despawning it.", "warn") end
        return false
    end
    local sys = System()
    if sys then pcall(function() sys:DeleteEntity(entry.id) end) end
    Forget(entry)
    E.stats.despawned = E.stats.despawned + 1
    return true
end

function E.DespawnAll(kind)
    local n, kept = 0, 0
    for i = #E.list, 1, -1 do
        local e = E.list[i]
        if kind == nil or e.kind == kind then
            if E.Despawn(e, true) then n = n + 1 else kept = kept + 1 end
        end
    end
    for i = #E.queue, 1, -1 do
        if kind == nil or E.queue[i].kind == kind then table.remove(E.queue, i) end
    end
    if kept > 0 then
        Core.Notify(string.format("Despawned %d. Kept the vehicle you are in.", n), "info")
    else
        Core.Notify(string.format("Despawned %d.", n), "info")
    end
    return n
end

---The tracked entry for an entity, if it is one of ours.
function E.EntryFor(ent)
    local ok, key = pcall(function() return E.Key(ent:GetEntityID()) end)
    if not ok then return nil end
    for _, e in ipairs(E.list) do
        if e.key == key then return e end
    end
    return nil
end

-- Lifecycle --------------------------------------------------------------------------------------------

local REPORT_DELAY = 3      -- seconds after appearing for the second spawn report (appearance loaded by then)

local function Fmt(v)
    if v == nil then return "?" end
    if type(v) == "number" then return string.format("%.1f", v) end
    return tostring(v)
end

local function Ask(fn)
    local ok, v = pcall(fn)
    if ok then return v end
    return nil
end

local function NameText(n)
    if n == nil then return nil end
    local ok, s = pcall(function() return n.value end)
    if ok and type(s) == "string" then return s ~= "" and s or "(none)" end
    return tostring(n)
end

---One log line saying where a spawn really is and what state the game reports for it, so a spawn that
---"appeared" but cannot be seen in the world can be told apart: wrong place, not attached, streamed out
---by the spawn system, or no appearance.
local function SpawnReport(entry, ent, when)
    local pos = Ask(function()
        local p = ent:GetWorldPosition()
        return { x = p.x, y = p.y, z = p.z }
    end)
    local player = Core.Player()
    local me = player and Ask(function()
        local p = player:GetWorldPosition()
        return { x = p.x, y = p.y, z = p.z }
    end)
    local function Dist(a, b)
        if not a or not b or type(a.x) ~= "number" or type(b.x) ~= "number" then return nil end
        return math.sqrt((a.x - b.x) ^ 2 + (a.y - b.y) ^ 2 + (a.z - b.z) ^ 2)
    end
    local sys = System()
    local spawned = sys and Ask(function() return sys:IsSpawned(entry.id) end)
    local spawning = sys and Ask(function() return sys:IsSpawning(entry.id) end)
    local attached = Ask(function() return ent:IsAttached() end)
    local look = NameText(Ask(function() return ent:GetCurrentAppearanceName() end))
    local recordLook = NameText(Ask(function() return TweakDB:GetFlat(entry.record .. ".appearanceName") end))
    local dead
    if entry.kind == "npc" then dead = Ask(function() return ent:IsDead() end) end
    Core.Log("info", string.format(
        "Spawn report (%s): %s [%s] at (%s, %s, %s), %s m from you, %s m from the asked spot (%s, %s, %s); "
        .. "attached=%s, spawned=%s, spawning=%s, dead=%s, appearance=%s (record default %s)",
        when, tostring(entry.label), tostring(entry.record),
        Fmt(pos and pos.x), Fmt(pos and pos.y), Fmt(pos and pos.z), Fmt(Dist(pos, me)), Fmt(Dist(pos, entry.asked)),
        Fmt(entry.asked and entry.asked.x), Fmt(entry.asked and entry.asked.y), Fmt(entry.asked and entry.asked.z),
        Fmt(attached), Fmt(spawned), Fmt(spawning), Fmt(dead), Fmt(look), Fmt(recordLook)))
end

local function OnAppeared(entry, ent)
    entry.state = "live"
    E.stats.spawned = E.stats.spawned + 1
    Core.Log("info", string.format("Spawned: %s (%s)", tostring(entry.label), tostring(entry.kind)))
    pcall(SpawnReport, entry, ent, "appeared")
    entry.reportAt = Core.time + REPORT_DELAY
    if entry.kind == "vehicle" then
        Core.TryQuiet("unlock spawned vehicle", E.UnlockVehicle, ent)
        return
    end
    local mode = entry.opts.mode
    local applied = true
    if mode == "companion" then
        applied = Core.TryQuiet("companion", E.MakeCompanion, ent)
    elseif mode == "friendly" or mode == "hostile" then
        applied = Core.TryQuiet("attitude", E.SetAttitude, ent, mode)
    end
    if not applied then
        Core.Notify(entry.label .. " cannot be made " .. mode .. ": spawned with its default behaviour.", "warn")
        entry.opts = { invulnerable = entry.opts.invulnerable, mode = "default" }
    end
    if entry.opts.invulnerable then Core.TryQuiet("invulnerable NPC", E.SetInvulnerable, ent, true) end
end

local function Paused()
    local ok, paused = pcall(function() return Game.GetTimeSystem():IsPausedState() end)
    return ok and paused == true
end

local CORPSE_TIME = 30      -- seconds a dead spawn is left lying before it is cleaned up

-- Failed spawns are reported together: a squad of ten that fails says so once, not ten times.
local failures = { count = 0, first = nil, why = nil, kind = "error", at = 0 }

local function SpawnFailed(label, why, kind)
    E.stats.failed = E.stats.failed + 1
    if failures.count == 0 then failures.first, failures.why, failures.kind, failures.at = label, why, kind or "error", Core.time end
    failures.count = failures.count + 1
end

local function ReportFailures()
    if failures.count == 0 then return end
    if #E.queue > 0 and Core.time - failures.at < 2 then return end      -- more of the batch may still fail
    local who = failures.first
    if failures.count > 1 then who = string.format("%s and %d more", who, failures.count - 1) end
    Core.Notify(string.format("Could not spawn %s: %s.", who, failures.why), failures.kind)
    failures.count = 0
end

local lastCheck = nil

local function CheckTracked()
    -- The time since the last check, to hold back a pending spawn's clock while the game is paused.
    local step = lastCheck and (Core.time - lastCheck) or 0
    lastCheck = Core.time
    if #E.list == 0 then return end
    local sys = System()
    local paused = Paused()
    for i = #E.list, 1, -1 do
        local e = E.list[i]
        local ent = E.Resolve(e.id)
        if e.state == "spawning" then
            if ent then
                OnAppeared(e, ent)
            elseif paused then
                e.born = e.born + step      -- nothing appears while the game is paused: do not count that time
            elseif Core.time - e.born > SPAWN_TIMEOUT then
                if sys then pcall(function() sys:DeleteEntity(e.id) end) end
                table.remove(E.list, i)
                SpawnFailed(e.label, "it never appeared, so this record is probably not spawnable", "warn")
            end
        else
            local managed = true
            if sys then
                local ok, m = pcall(function() return sys:IsManaged(e.id) end)
                if ok then managed = m == true end
            end
            local dead = false
            if managed and ent and e.kind == "npc" then
                local ok, d = pcall(function() return ent:IsDead() end)
                dead = ok and d == true
            end
            if not managed then
                Forget(e)                              -- deleted by the game or another mod
            elseif dead then
                -- A corpse no longer counts towards the limit or the squad, and is tidied away after a while.
                if e.state ~= "dead" then e.state, e.diedAt = "dead", Core.time end
                if Core.time - e.diedAt > CORPSE_TIME then E.Despawn(e, true) end
            else
                local state = ent and "live" or "away"     -- away = streamed out, comes back when you return
                if state ~= e.state and (e.state == "live" or e.state == "away") then
                    Core.Log("info", string.format("Spawn %s: %s", state == "live" and "back in the world" or "streamed out (away)", tostring(e.label)))
                end
                e.state = state
                if ent and e.reportAt and Core.time >= e.reportAt then
                    e.reportAt = nil
                    pcall(SpawnReport, e, ent, string.format("%d s later", REPORT_DELAY))
                end
            end
        end
    end
end

---NPCs frozen or made invulnerable that the game has since removed are forgotten, so the lists do not
---grow for a whole session. Our own spawns are left alone: they come back when you return to them.
local function PruneMarked()
    if next(E.frozen) == nil and next(E.godded) == nil then return end
    local ours = {}
    for _, e in ipairs(E.list) do ours[e.key] = true end
    for key, id in pairs(E.frozen) do
        if not ours[key] and not E.Resolve(id) then E.frozen[key] = nil end
    end
    for key, id in pairs(E.godded) do
        if not ours[key] and not E.Resolve(id) then
            pcall(function() Game.GetGodModeSystem():RemoveGodMode(id, gameGodModeType.Invulnerable, REASON) end)
            E.godded[key] = nil
        end
    end
end

---Called every frame from onUpdate.
function E.Update(dt)
    smoothedDt = smoothedDt + ((dt or 0) - smoothedDt) * 0.1

    if #E.queue > 0 then
        if not Core.Player() then
            E.queue = {}
            E.holding = nil
        elseif Paused() then
            E.holding = "waiting for the game to be unpaused"
        elseif smoothedDt > 1 / MIN_FPS then
            E.holding = "waiting for the frame rate to recover"
        elseif Core.time - lastSpawn >= SPAWN_INTERVAL then
            E.holding = nil
            lastSpawn = Core.time
            local req = table.remove(E.queue, 1)
            local ok, created, why = pcall(CreateNow, req)
            if not ok then
                -- A Lua error text helps nobody in a toast; the log keeps it.
                Core.LogOnce("spawn " .. tostring(req.record) .. ": " .. tostring(created))
                SpawnFailed(req.label, "the spawn call failed in this game version (details in the log)")
            elseif not created then
                SpawnFailed(req.label, tostring(why))
            end
        end
    else
        E.holding = nil
    end

    ReportFailures()
    Core.Every("entities", 0.25, CheckTracked)
    Core.Every("entities.prune", 5, PruneMarked)
end

---A save was loaded: our spawns do not persist, so start clean and pick up anything still tagged as
---ours (that happens after a hot reload of the menu, when the world itself was not reloaded).
function E.OnSession()
    E.Unload()      -- whatever is still frozen or invulnerable from before is released, not just forgotten (empties the queue too)
    E.list = {}
    E.stats.spawned, E.stats.failed, E.stats.despawned = 0, 0, 0
    local sys = System()
    if not sys then return end
    local squad = {}
    pcall(function()
        for _, id in ipairs(sys:GetTaggedIDs(TAG_SQUAD)) do squad[E.Key(id)] = true end
    end)
    for kind, tag in pairs(TAG_KIND) do
        pcall(function()
            for _, id in ipairs(sys:GetTaggedIDs(tag)) do
                local label = "restored " .. kind
                local record = label
                local ent = E.Resolve(id)
                if ent then
                    pcall(function()
                        local name = ent:GetRecordID().value
                        if name and name ~= "" then
                            record = tostring(name)
                            label = (record:gsub("^[%w_]+%.", ""):gsub("_", " "))
                        end
                    end)
                    -- The name the game shows for it, when the record has one ("Judy" for Character.Judy).
                    pcall(function()
                        local shown = Game.GetLocalizedTextByKey(TweakDB:GetRecord(record):DisplayName())
                        if type(shown) == "string" and shown ~= "" then label = shown end
                    end)
                end
                local key = E.Key(id)
                table.insert(E.list, { id = id, key = key, kind = kind, record = record, label = label,
                    state = ent and "live" or "away", born = Core.time, opts = squad[key] and { mode = "companion" } or {} })
            end
        end)
    end
end

---The menu is being unloaded (hot reload / shutdown): undo what cannot be re-adopted by the next
---build. Spawned entities stay in the world and are picked up again by OnSession.
function E.Unload()
    for _, id in pairs(E.frozen) do
        local ent = E.Resolve(id)
        if ent then pcall(function() TimeDilationHelper.UnsetIndividualTimeDilation(ent) end) end
    end
    for _, id in pairs(E.godded) do
        pcall(function() Game.GetGodModeSystem():RemoveGodMode(id, gameGodModeType.Invulnerable, REASON) end)
    end
    E.frozen, E.godded, E.queue = {}, {}, {}
end

E.GroundAt = GroundAt
return E
