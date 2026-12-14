-- Night City Menu :: Aim & ESP page (aimbot, ESP overlay, chams)
--
-- One tracker serves all three: a few times per second it lists the living NPCs around the player
-- (remembered by ID, never by handle). The overlay and the aimbot then ask the game where each of
-- them is on every frame, so what is drawn does not lag behind.

local ImGui = require("modules/gui")   -- guarded ImGui: scopes left open by an error get closed
local Core = require("modules/core")
local Config = require("modules/config")
local Features = require("modules/features")
local Theme = require("modules/theme")
local W = require("modules/widgets")
local E = require("modules/entities")

local Visuals = {}

local MAX_TRACKED = 40      -- NPCs remembered
local MAX_DRAWN = 25        -- NPCs drawn per frame
local MAX_SKELETONS = 12    -- of those, how many get a skeleton (13 lookups each)

local function Values() return Config.data.values end

-- Cost ---------------------------------------------------------------------------------------------------
-- What the tracker, the aimbot and the overlay really cost, measured while they run. The page shows it,
-- and the log gets one line per switch-on, so a slow setup can be told from a guess.

local clock = (type(os) == "table" and os.clock) or function() return 0 end
local function Meter(label, window) return { label = label, window = window, sum = 0, n = 0, peak = 0, avg = nil, max = nil, logged = false } end
local perf = { track = Meter("NPC scan", 8), aim = Meter("Aimbot", 120), esp = Meter("ESP", 120) }
Visuals.perf = perf

local function Sample(m, seconds)
    m.sum, m.n = m.sum + seconds, m.n + 1
    if seconds > m.peak then m.peak = seconds end
    if m.n < m.window then return end
    m.avg, m.max = m.sum / m.n * 1000, m.peak * 1000
    m.sum, m.n, m.peak = 0, 0, 0
    if not m.logged then
        m.logged = true
        Core.Log("info", string.format("%s cost: %.2f ms average, %.2f ms worst", m.label, m.avg, m.max))
    end
end

local function ResetMeter(m) m.sum, m.n, m.peak, m.avg, m.max, m.logged = 0, 0, 0, nil, nil, false end

-- Tracker ----------------------------------------------------------------------------------------------

local tracked = {}          -- nearest first: { id, key, hostile, visible, name, health, dist }
local names = {}            -- [key] = display name, looked up once
local nameCount = 0
Visuals.tracked = tracked

local function Wanted()
    local v, range = Values(), 0
    local f = Features.byId
    if f.aimbot.enabled then range = math.max(range, v.aimRange) end
    if f.esp.enabled then range = math.max(range, v.espRange) end
    if f.chams.enabled then range = math.max(range, v.chamsRange) end
    if f.radar and f.radar.enabled then range = math.max(range, v.radarRange) end
    if f.threat and f.threat.enabled then range = math.max(range, v.threatRange) end
    return range
end

local function Alive(npc)
    local dead = false
    pcall(function() dead = npc:IsDead() == true end)
    if not dead then pcall(function() dead = npc:IsDefeated() == true end) end
    if not dead then pcall(function() dead = npc:IsIncapacitated() == true end) end
    return not dead
end

local function NameOf(npc, key)
    local name = names[key]
    if name then return name end
    name = "NPC"
    name = Core.DisplayName(npc) or name
    if nameCount > 400 then names, nameCount = {}, 0 end
    names[key], nameCount = name, nameCount + 1
    return name
end

local function Nearby(player, range)
    local list
    pcall(function() list = player:GetNPCsAroundObject(range) end)
    if type(list) == "table" and #list > 0 then return list end
    return E.NPCsAround(range, MAX_TRACKED * 2)
end

local function Gather()
    for i = #tracked, 1, -1 do tracked[i] = nil end
    local player = Core.Player()
    local range = Wanted()
    if not player or range <= 0 then return end

    local here = player:GetWorldPosition()
    local v = Values()
    local checkSight = (Features.byId.aimbot.enabled and v.aimVisible) or (Features.byId.esp.enabled and v.espSight)
    local sps, ts = Game.GetStatPoolsSystem(), Game.GetTargetingSystem()
    local list = Nearby(player, range)

    -- Pass 1, cheap: everyone in range with their distance, nearest first. The whole list is looked at,
    -- so enemies at the far end of it in a crowd are not missed.
    local near = {}
    for i = 1, math.min(#list, 400) do
        local npc = list[i]
        pcall(function()
            local p = npc:GetWorldPosition()
            local dist = Core.Distance(here, p)
            if type(dist) == "number" and dist <= range then near[#near + 1] = { npc = npc, dist = dist, x = p.x, y = p.y, z = p.z } end
        end)
    end
    table.sort(near, function(a, b) return a.dist < b.dist end)

    -- Pass 2: the details, nearest first, until the list is full. When nothing that is switched on
    -- shows bystanders, they do not take up places that enemies need.
    local f = Features.byId
    local everyone = (f.esp.enabled and v.espWho == 2) or (f.chams.enabled and v.chamsWho == 2)
        or (f.radar and f.radar.enabled and v.radarWho == 2)
    for i = 1, math.min(#near, 160) do
        if #tracked >= MAX_TRACKED then break end
        local npc, dist = near[i].npc, near[i].dist
        pcall(function()
            if not E.IsNPC(npc) or not Alive(npc) then return end
            local hostile = E.IsHostile(npc)
            if not hostile and not everyone then return end
            local id = npc:GetEntityID()
            local key = E.Key(id)
            -- x, y, z: where they stood at this scan (the radar uses it; the overlay asks again each frame)
            local entry = { id = id, key = key, dist = dist, hostile = hostile, visible = true, health = nil,
                            name = NameOf(npc, key), x = near[i].x, y = near[i].y, z = near[i].z }
            pcall(function()
                local hp = sps:GetStatPoolValue(id, gamedataStatPoolType.Health, true)
                if type(hp) == "number" then entry.health = Core.Clamp(hp / 100, 0, 1) end
            end)
            if checkSight and entry.hostile then
                pcall(function()
                    local seen = ts:IsVisibleTarget(player, npc)
                    if type(seen) == "boolean" then entry.visible = seen end
                end)
            end
            tracked[#tracked + 1] = entry
        end)
    end
end

local function Track()
    Core.Every("visuals_track", 0.25, function()
        local t0 = clock()
        Core.TryQuiet("npc tracker", Gather)
        Sample(perf.track, clock() - t0)
    end)
end

-- Where things are ---------------------------------------------------------------------------------------

local cnames = {}
local function CN(name)
    local c = cnames[name]
    if c == nil then c = CName.new(name); cnames[name] = c end
    return c
end

local function Num(n) return type(n) == "number" and n == n and n > -math.huge and n < math.huge end

---World position of one of an NPC's body slots ("Head", "Chest", ...), or nil.
local function SlotPos(slots, name)
    local found, out = slots:GetSlotTransform(CN(name))
    if found == false then return nil end
    if out == nil then
        local wt = WorldTransform.new()
        found, out = slots:GetSlotTransform(CN(name), wt)
        if not found then return nil end
        out = out or wt
    end
    local p = out:GetWorldPosition():ToVector4()
    local x, y, z = p.x, p.y, p.z
    if not (Num(x) and Num(y) and Num(z)) or (x == 0 and y == 0 and z == 0) then return nil end
    return x, y, z
end

-- The camera, read once per frame. Screen positions are worked out from it here, so they do not
-- depend on how the game's own projection function counts.
local cam = { ok = false }

---Where the camera is. Everything aimed or drawn is worked out from this point, so a guess here
---(eye height above the feet) puts the aimbot and the overlays a little off; the real position is
---tried three ways before guessing. `cam.source` says which one answered.
local function CameraPosition(cs, player)
    local x, y, z
    local function good() return Num(x) and Num(y) and Num(z) and not (x == 0 and y == 0 and z == 0) end
    local function take(p)
        if p == nil then return end
        local okv, v = pcall(function() return p:ToVector4() end)      -- a world position stores fixed-point numbers
        if okv and v ~= nil then p = v end
        x, y, z = p.x, p.y, p.z
    end
    pcall(function()
        local a, b = cs:GetActiveCameraWorldTransform()
        local t = b or a
        take(t:GetWorldPosition())
    end)
    if good() then cam.source = "camera transform" return x, y, z end
    pcall(function()
        local a, b = cs:GetActiveCameraWorldTransform()
        local t = b or a
        take(t.position)
    end)
    if good() then cam.source = "camera transform (field)" return x, y, z end
    pcall(function()
        take(Matrix.GetTranslation(player:GetFPPCameraComponent():GetLocalToWorld()))
    end)
    if good() then cam.source = "camera component" return x, y, z end
    cam.source = "guess"
    local p = player:GetWorldPosition()
    return p.x, p.y, p.z + 1.65
end

local function ReadCamera(player)
    cam.ok = false
    local cs = Game.GetCameraSystem()
    local f, r = cs:GetActiveCameraForward(), cs:GetActiveCameraRight()
    local fx, fy, fz, rx, ry, rz = f.x, f.y, f.z, r.x, r.y, r.z
    if not (Num(fx) and Num(fy) and Num(fz) and Num(rx) and Num(ry) and Num(rz)) then return false end
    cam.fx, cam.fy, cam.fz, cam.rx, cam.ry, cam.rz = fx, fy, fz, rx, ry, rz
    cam.ux, cam.uy, cam.uz = ry * fz - rz * fy, rz * fx - rx * fz, rx * fy - ry * fx     -- up = right x forward
    cam.x, cam.y, cam.z = CameraPosition(cs, player)
    local fov = 51
    pcall(function()
        local v = cs:GetActiveCameraFOV()
        if Num(v) and v > 1 and v < 179 then fov = v end
    end)
    local sw, sh = GetDisplayResolution()
    if not (Num(sw) and Num(sh)) or sh < 1 then return false end
    cam.sw, cam.sh = sw, sh
    cam.scale = sh / 2 / math.tan(math.rad(fov) / 2)      -- the game's field of view is top to bottom
    -- Aiming down sights zooms the picture, and the field of view reported above does not always
    -- say so: overlays then sit beside what they mark. So the zoom is measured from the game's own
    -- projection of two points a known distance ahead, and used when it is believable.
    cam.zoom = nil
    pcall(function()
        local function ndc(px, py, pz)
            local v = cs:ProjectPoint(Vector4.new(px, py, pz, 1))
            return v.x, v.y
        end
        local ax, ay, az = cam.x + cam.fx * 20, cam.y + cam.fy * 20, cam.z + cam.fz * 20
        local x0, y0 = ndc(ax, ay, az)
        local x1, y1 = ndc(ax + cam.ux * 2, ay + cam.uy * 2, az + cam.uz * 2)
        if not (Num(x0) and Num(y0) and Num(y1)) then return end
        local measured = math.abs(y1 - y0) * 10 * sh / 2          -- 2 m up at 20 m is a slope of 0.1
        if measured > cam.scale * 0.7 and measured < cam.scale * 12 and math.abs(x0) < 0.05 and math.abs(y0) < 0.05 then
            cam.zoom = measured / cam.scale
            cam.scale = measured
        end
    end)
    cam.ok = true
    return true
end

---Screen position of a place in the world, or nil when it is behind the camera.
local function Project(x, y, z)
    local dx, dy, dz = x - cam.x, y - cam.y, z - cam.z
    local depth = dx * cam.fx + dy * cam.fy + dz * cam.fz
    if depth < 0.3 then return nil end
    local sx = cam.sw / 2 + (dx * cam.rx + dy * cam.ry + dz * cam.rz) / depth * cam.scale
    local sy = cam.sh / 2 - (dx * cam.ux + dy * cam.uy + dz * cam.uz) / depth * cam.scale
    return sx, sy, depth
end

Visuals.Project, Visuals.camera = Project, cam

-- Aimbot -------------------------------------------------------------------------------------------------

local aim = { held = false, lockKey = nil, frame = 0, failures = 0, teleportTurn = false, aimState = nil, screen = nil }
Visuals.aim = aim
local AIM_PARTS = { "Head", "Chest" }

local function IsAiming(player)
    if aim.aimState == nil then
        aim.aimState = 6
        pcall(function()
            local n = EnumInt(gamePSMUpperBodyStates.Aim)
            if type(n) == "number" then aim.aimState = n end
        end)
    end
    local ok, state = pcall(function()
        return player:GetPlayerStateMachineBlackboard():GetInt(GetAllBlackboardDefs().PlayerStateMachine.UpperBody)
    end)
    return ok and state == aim.aimState
end

local function HasWeapon(player)
    local ok, weapon = pcall(function() return player:GetActiveWeapon() end)
    return ok and weapon ~= nil
end

---Where the gun itself points. The weapon sways and settles while you aim, so its line of fire is
---not always the middle of the screen: the aimbot and its circle follow the gun, not the screen.
---Fills aim.offYaw / aim.offPitch (degrees the gun is off the view) and aim.gx / aim.gy (screen point).
local function ReadGun(player, aiming, dt)
    aim.gunAt = nil
    local fx, fy, fz
    if aiming then
        -- Measured in game: while aiming the weapon points about half a degree above the middle of
        -- the view and wanders around it. (The targeting system's crosshair call is not usable from here.)
        pcall(function()
            local f = player:GetActiveWeapon():GetWorldForward()
            fx, fy, fz = f.x, f.y, f.z
        end)
    end
    local offYaw, offPitch
    if Num(fx) and Num(fy) and Num(fz) and math.abs(fx * fx + fy * fy + fz * fz - 1) < 0.01 then
        offYaw = (math.deg(math.atan2(-fx, fy)) - math.deg(math.atan2(-cam.fx, cam.fy)) + 180) % 360 - 180
        offPitch = math.deg(math.asin(Core.Clamp(fz, -1, 1))) - math.deg(math.asin(Core.Clamp(cam.fz, -1, 1)))
    end
    -- Measured in game: the weapon stays with the body. While the aimbot has the camera turned on the
    -- shoulders, the weapon is off the view by that whole turn (up to 38 degrees seen), which is not
    -- sway. Taken for sway it was steered by, which turned the camera further, which grew the reading:
    -- the gun drifted away from the target the longer the lock was held.
    if offYaw then
        offYaw = (offYaw + (aim.camYaw or 0) + 180) % 360 - 180
        if aim.pendingBack or (Core.time - (aim.handAt or -1)) < 0.05 then offYaw = nil end   -- mid hand-over
    end
    -- More than a few degrees is not sway: the gun is being raised, reloaded or kicked by a shot.
    -- Those moments are skipped and the last steady reading fades out instead of being chased.
    if not offYaw or math.abs(offYaw) > 3 or math.abs(offPitch) > 3 then
        aim.offYaw, aim.offPitch = (aim.offYaw or 0) * 0.9, (aim.offPitch or 0) * 0.9
        if not aiming then aim.offYaw, aim.offPitch = 0, 0 end
    else
        local a = Core.Clamp((tonumber(dt) or 0.016) * 12, 0.1, 1)
        aim.offYaw = (aim.offYaw or 0) + (offYaw - (aim.offYaw or 0)) * a
        aim.offPitch = (aim.offPitch or 0) + (offPitch - (aim.offPitch or 0)) * a
    end
    -- Measured in game: steering by that reading as it comes made the view swing a degree left and
    -- right, because the weapon trails behind every turn of the view. The aim is steered by a much
    -- slower copy that only learns while the view is nearly still; the circle keeps the quick one.
    local yawNow = math.deg(math.atan2(-cam.fx, cam.fy))
    local turned = math.abs(((yawNow - (aim.lastYaw or yawNow)) + 180) % 360 - 180)
    aim.lastYaw = yawNow
    if not aiming then
        aim.steerYaw, aim.steerPitch = 0, 0
    elseif turned < 0.15 then
        local b = Core.Clamp((tonumber(dt) or 0.016) * 1.5, 0.005, 0.2)
        aim.steerYaw = (aim.steerYaw or 0) + (aim.offYaw - (aim.steerYaw or 0)) * b
        aim.steerPitch = (aim.steerPitch or 0) + (aim.offPitch - (aim.steerPitch or 0)) * b
    end
    if aim.offYaw == 0 and aim.offPitch == 0 then return false end
    -- The screen point of the gun's line: the view direction tilted by the offset.
    local t = math.tan(math.rad(aim.offYaw))
    local u = math.tan(math.rad(aim.offPitch))
    aim.gx, aim.gy, aim.gunAt = cam.sw / 2 - t * cam.scale, cam.sh / 2 - u * cam.scale, Core.time
    return true
end

---Gives the camera back: the up/down limits the aimbot narrowed are restored.
local function Release(player)
    aim.lockKey, aim.screen, aim.px = nil, nil, nil
    if not aim.held then return end
    aim.held = false
    if not player then return end
    if aim.nativeOn then
        aim.nativeOn = nil
        pcall(function() NCMAim.Stop(player) end)
        return
    end
    -- The camera goes back to straight ahead, and the body is turned to where the view was, so the
    -- view does not jump back.
    if aim.camYaw and aim.camYaw ~= 0 then
        aim.camYaw, aim.pendingBack = 0, nil
        local viewYaw
        pcall(function()
            local f = Game.GetCameraSystem():GetActiveCameraForward()
            viewYaw = math.deg(math.atan2(-f.x, f.y))
            aim.handOver(player, viewYaw)
        end)
        Core.Defer("aimbot camera straight", function()
            local p = Core.Player()
            if not p or aim.held then return end
            p:GetFPPCameraComponent():SetLocalOrientation(EulerAngles.new(0, 0, 0):ToQuat())
        end)
    end
    pcall(function()
        local camera = player:GetFPPCameraComponent()
        camera.pitchMin, camera.pitchMax = aim.pitchMin or -80, aim.pitchMax or 80
    end)
end

---Asks the game to turn the player's body (and with it the first-person view) to `yaw` degrees.
---Traced frame by frame in game: a turn request that takes any time at all (even 0.01 s) pulls the
---view back towards level while it runs. Aiming at anyone lower than you (in a car, down a slope) then
---sat above them, and the view shook up and down on every sideways correction. Putting the up/down
---angle into the request does not help (tried three ways). A request with no duration does: in two
---traces of 58 frames the view never left the angle set.
local function QueueTurn(player, yaw)
    local quat
    if not pcall(function() quat = EulerAngles.new(0, 0, yaw):ToQuat() end) or quat == nil then
        local rad = math.rad(yaw)
        quat = Quaternion.BuildFromDirectionVector(Vector4.new(-math.sin(rad), math.cos(rad), 0, 0), Vector4.new(0, 0, 1, 0))
    end
    local request = AdjustTransformWithDurations.new()
    request:SetPosition(player:GetWorldPosition())
    request:SetSlideDuration(-1)                 -- turn only, no sliding
    request:SetRotation(quat)
    request:SetRotationDuration(0.01)
    local event = PSMPostponedParameterScriptable.new()
    event.id = CN("adjustTransform")
    event.value = request
    pcall(function() event.aspect = gamestateMachineParameterAspect.Temporary end)
    player:QueueEvent(event)
end

aim.handOver = QueueTurn

-- The ways of asking for the game's look-at that are tried, in order (see TurnTo).
local LOOK_WAYS = {
    -- Seen in game: without a longest duration the request ends as soon as it is made (four ways of
    -- asking left the view 1.2 to 1.5 degrees off). With one, asking on every frame holds a still
    -- target exactly and a strafed one within 0.15 degrees; the gun stays on the sights.
    { name = "every frame, as input", every = 0, input = true, duration = 0.2, max = 1 },
    { name = "five times a second, as input", every = 0.2, input = true, duration = 0.2, max = 1 },
    { name = "every frame, not as input", every = 0, input = false, duration = 0.2, max = 1 },
    { name = "five times a second, not as input", every = 0.2, input = false, duration = 0.2, max = 1 },
    { name = "five times a second, as input, eased", every = 0.2, input = true, duration = 0.2, ease = true, max = 0.4 },
    { name = "twenty times a second, as input, short", every = 0.05, input = true, duration = 0.05, max = 0.5 },
}

local function TurnTo(player, x, y, z, dt, aiming, fresh)
    local dx, dy, dz = x - cam.x, y - cam.y, z - cam.z
    local flat = math.sqrt(dx * dx + dy * dy)
    if flat < 0.05 then return end
    local wantYaw, wantPitch = math.deg(math.atan2(-dx, dy)), math.deg(math.atan2(dz, flat))
    local rawYaw, rawPitch = wantYaw, wantPitch
    local curYaw = math.deg(math.atan2(-cam.fx, cam.fy))
    local curPitch = math.deg(math.asin(Core.Clamp(cam.fz, -1, 1)))

    -- The game's own look-at request (TargetingSystem:LookAt) turns the player the way mouse input
    -- does: body, arms and weapon together, walking left alone. Its request is an out-parameter and
    -- cannot be handed over from Lua (tried in game: "Function 'LookAt' requires 1 parameter(s)"), so
    -- the mod's script file (r6\scripts\NightCityMenu) does that part. Without the file, or before
    -- the game has been restarted with it, the camera is turned instead (below).

    -- Smoothing 0 snaps; more of it closes only part of the gap on each frame.
    local smooth = Core.Clamp((Values().aimSmooth or 0) / 100, 0, 0.95)
    dt = Core.Clamp(tonumber(dt) or 0.016, 0.002, 0.1)
    local k = smooth <= 0 and 1 or Core.Clamp(dt * (2 + 28 * (1 - smooth)), 0.02, 1)

    -- Closing part of the gap each frame trails behind anything that keeps moving (measured in game:
    -- 0.65 degrees behind a target crossing the view, a head's width at 20 m). How fast the target's
    -- direction changes is tracked, and the aim is put ahead by exactly what the smoothing would lose,
    -- plus the one frame the game takes to show a new angle.
    if fresh or not aim.wYaw then
        aim.rateYaw, aim.ratePitch = 0, 0
    else
        local ry = ((rawYaw - aim.wYaw + 180) % 360 - 180) / dt
        local rp = (rawPitch - aim.wPitch) / dt
        if math.abs(ry) < 400 and math.abs(rp) < 400 then      -- a jump is a new position, not a speed
            aim.rateYaw = aim.rateYaw + (ry - aim.rateYaw) * 0.2
            aim.ratePitch = aim.ratePitch + (rp - aim.ratePitch) * 0.2
        end
    end
    aim.wYaw, aim.wPitch = rawYaw, rawPitch
    if aim.native ~= false and Values().aimNative ~= false then
        -- Seen in game: asked for on every frame with "process as input", the look-at left the view
        -- about a degree off and never closed in. Which way of asking works is found out in play: each
        -- way gets a second on a locked target and is kept if the view ends up on it; if none does,
        -- the camera is turned as before.
        local pick = aim.nativePick or aim.nativeTry or 1
        -- Smoothing is how long the game takes over each turn. Measured in game: the view then trails
        -- a target that keeps moving across it (1.8 degrees behind while strafing at 0.2 s), so the
        -- point asked for is put ahead by how far the target's direction moves in that time.
        local lookTime = 0.03 + 0.25 * smooth
        local leadYaw = Core.Clamp((aim.rateYaw or 0) * lookTime * (aim.lookLead or 1), -6, 6)
        local leadPitch = Core.Clamp((aim.ratePitch or 0) * lookTime * (aim.lookLead or 1), -4, 4)
        local dist = math.sqrt(flat * flat + dz * dz)
        local ly_, lp_ = math.rad(rawYaw + leadYaw), math.rad(rawPitch + leadPitch)
        local lx, ly, lz = cam.x - math.sin(ly_) * math.cos(lp_) * dist, cam.y + math.cos(ly_) * math.cos(lp_) * dist, cam.z + math.sin(lp_) * dist
        local way = LOOK_WAYS[pick]
        aim.lookClock = (fresh and 1e9 or (aim.lookClock or 1e9)) + dt
        local asked = true
        if aim.lookClock >= way.every then
            aim.lookClock = 0
            asked = pcall(function()
                local req = AimRequest.new()
                req.duration = lookTime
                req.adjustPitch, req.adjustYaw = true, true
                req.endOnTargetReached, req.endOnCameraInputApplied = false, false
                req.endOnTimeExceeded, req.endOnAimingStopped = true, false
                req.precision = 0.01
                req.easeIn, req.easeOut = way.ease == true, way.ease == true
                req.checkRange = false
                req.processAsInput = way.input
                req.bodyPartsTracking = false
                if way.max then req.maxDuration = way.max end
                req.lookAtTarget = Vector4.new(lx, ly, lz, 1)
                NCMAim.Request(player, req)
            end)
        end
        if asked then
            aim.native, aim.held, aim.nativeOn = true, true, true
            aim.frame = aim.frame + 1
            if not aim.nativePick then
                local t = aim.trial
                if not t or t.way ~= pick or fresh then t = { way = pick, n = 0, sum = 0, first = nil }; aim.trial = t end
                local off = math.sqrt(((rawYaw - curYaw + 180) % 360 - 180) ^ 2 + (rawPitch - curPitch) ^ 2)
                t.n, t.first = t.n + 1, t.first or off
                if t.n > 20 then t.sum = t.sum + off end
                if t.n >= 60 then
                    local mean = t.sum / (t.n - 20)
                    Core.Log("info", string.format("Aimbot look-at, way %d (%s): view %.2f deg off at the start, %.2f on average after a third of a second",
                        pick, way.name, t.first, mean))
                    aim.trial = nil
                    if mean < 0.35 then
                        aim.nativePick = pick
                        Core.Log("info", "Aimbot: turning with the game's own look-at (" .. way.name .. ")")
                    elseif LOOK_WAYS[pick + 1] then
                        aim.nativeTry, aim.lookClock = pick + 1, 1e9
                        pcall(function() NCMAim.Stop(player) end)
                    else
                        aim.native, aim.held, aim.nativeOn = false, false, nil
                        pcall(function() NCMAim.Stop(player) end)
                        Core.Log("warn", "Aimbot: the game's own look-at did not bring the view onto the target in any of the ways tried; turning the camera instead")
                    end
                end
            end
            return
        end
        if aim.nativeOn then aim.held, aim.nativeOn = false, nil end
        aim.native = false
        Core.Log("info", "Aimbot: the game's own look-at is not available (it needs the mod's script file and a game restart); turning the camera instead")
    elseif aim.nativeOn then
        aim.nativeOn = nil
        pcall(function() NCMAim.Stop(player) end)
        aim.held = false
    end
    local kYaw = aim.noCamTurn and k or math.min(k, 0.6)
    -- What is still left over (measured: 0.2 to 0.4 degrees behind at 20 degrees a second; with this
    -- within 0.15 degrees over six strafing passes) is the
    -- weapon trailing the view and the game's own delay. It is learned as a time: while the target
    -- crosses, the gun being behind adds to it, being ahead takes from it. It only scales how far
    -- ahead of a moving target the aim goes and is capped, so it cannot run away with the view.
    local gunYaw = ((rawYaw - (curYaw + (aim.offYaw or 0))) + 180) % 360 - 180
    if not fresh and math.abs(aim.rateYaw) > 4 and math.abs(gunYaw) < 3 then
        local behind = gunYaw * (aim.rateYaw > 0 and 1 or -1)
        aim.extra = Core.Clamp((aim.extra or 0) + behind * dt * 0.06, 0, 0.09)
    end
    wantYaw = wantYaw + Core.Clamp(aim.rateYaw * (dt * ((1 - kYaw) / kYaw + 1) + (aim.extra or 0)), -3, 3)
    wantPitch = wantPitch + Core.Clamp(aim.ratePitch * dt * ((1 - k) / k + 1), -3, 3)

    -- The view is turned so that the gun, not the middle of the screen, ends up on the target.
    wantYaw, wantPitch = wantYaw - (aim.steerYaw or 0), wantPitch - (aim.steerPitch or 0)
    local dyaw = (wantYaw - curYaw + 180) % 360 - 180
    local yaw = curYaw + dyaw * k
    -- Up and down. The angle is worked out from the angle last asked for, not from the angle seen:
    -- a shot kicks the view up, and closing "part of the gap from where the view is" on every frame
    -- left the view sitting above the target by the kick times three for as long as you fired.
    -- The kick itself is what the view shows beyond the angle set a frame earlier; it is taken off.
    if fresh or not aim.held or not aim.cmdPitch then
        aim.cmdPitch, aim.kick, aim.kickStuck = curPitch, 0, 0
    else
        local kick = curPitch - (aim.setPitch or curPitch) * (aim.setCos or 1)
        -- Not around a body turn: that pulls the view level for a frame or two, which is not a kick.
        local turning = aim.pendingBack or aim.frame - (aim.handFrame or -10) <= 4
        if math.abs(kick) < 12 and not turning then aim.kick = aim.kick + (kick - aim.kick) * 0.4 end
        aim.kick = Core.Clamp(aim.kick, -6, 6)
        -- Pinned at the limit for a second means the reading is not a kick: stop using it.
        aim.kickStuck = math.abs(aim.kick) >= 5.9 and aim.kickStuck + 1 or 0
        if aim.kickStuck > 60 and not aim.noKick then
            aim.noKick = true
            Core.Log("warn", "Aimbot: recoil reading did not settle, recoil is no longer taken off")
        end
    end
    aim.cmdPitch = aim.cmdPitch + (wantPitch - aim.cmdPitch) * k
    local pitch = aim.cmdPitch - (aim.noKick and 0 or aim.kick)

    local camera = player:GetFPPCameraComponent()
    if not aim.held then
        local lo, hi = camera.pitchMin, camera.pitchMax
        if not (Num(lo) and Num(hi)) or hi - lo < 1 then lo, hi = -80, 80 end
        aim.pitchMin, aim.pitchMax, aim.held = lo, hi, true
        pcall(function() Game.GetTargetingSystem():BreakAimSnap(player) end)
    end
    -- Up and down: the view can only be at the one angle allowed. Traced in game, the view is exactly
    -- there one frame later. With the camera turned sideways on the shoulders (below), the angle seen
    -- is the angle set times the cosine of that turn (set -3.81, seen -3.46 at 24.7 degrees).
    local turnCos = math.max(math.cos(math.rad(aim.camYaw or 0)), 0.5)
    pitch = Core.Clamp(pitch / turnCos, aim.pitchMin, aim.pitchMax)
    aim.setPitch, aim.setCos = pitch, turnCos
    camera.pitchMin, camera.pitchMax = pitch, pitch
    aim.frame = aim.frame + 1

    -- Sideways: the camera itself is turned on the player's shoulders. Asking the game to turn the
    -- whole body instead (the fallback further down) was traced doing two things on every request:
    -- it pulls the view back towards level for a frame, which shook the aim and left it above anyone
    -- lower than you, and it takes over walking while it runs.
    if not aim.noCamTurn then
        local okCam = pcall(function()
            aim.camYaw = Core.Clamp((aim.camYaw or 0) + dyaw * math.min(k, 0.6), -60, 60)
            -- Far round to one side the picture starts to lean, so the body is turned to catch up in
            -- one step. That turn lands a frame after it is asked for, so the camera is straightened
            -- on the next frame: doing both at once flicked the view by the whole angle.
            -- The weapon and arms stay with the body, so the body is brought round as soon as the
            -- camera is a few degrees off it: otherwise the gun slides off to the side of the screen
            -- while the shots still go to the middle. Not more often than a few times a second: every
            -- such turn takes over walking for a moment.
            local bf = player:GetWorldForward()
            local bodyYaw = math.deg(math.atan2(-bf.x, bf.y))
            local turn = aim.pendingBack
            -- Traced in game: on the picture after a body turn is asked for the game holds the view
            -- level whatever up/down angle is set (seen +0.01 with -1.61 set), and often partly on the
            -- one after. Aimed at someone lower or higher, that was a jolt on every turn. For those
            -- pictures the camera itself is tilted by the missing angle.
            local tilt = 0
            if turn then
                if turn.n == 0 then tilt = pitch elseif turn.n == 1 then tilt = pitch * 0.6 end
                -- Traced in game over ten turns: the body has made 0.92 of the turn by the first
                -- picture after it was asked for and 0.98 by the second. The camera is straightened
                -- by the same share each time (straightening it all at once flicked the view by the
                -- missing part, a third of a degree), and then by what the body really did.
                turn.n = turn.n + 1
                local done
                if turn.n == 1 then done = turn.by * 0.92
                elseif turn.n == 2 then done = turn.by * 0.98
                else
                    done = (bodyYaw - turn.from + 180) % 360 - 180
                    if math.abs(done - turn.by) > math.abs(turn.by) * 0.5 + 0.5 then done = turn.by end   -- the player turned too
                    aim.pendingBack = nil
                end
                aim.camYaw, turn.applied = aim.camYaw - (done - turn.applied), done
            elseif math.abs(aim.camYaw) > 1.2 and Core.time - (aim.handAt or -1) > 0.09 then
                -- Seen in play: at 3 degrees the gun visibly slid to one side of the sights and then
                -- popped back on each turn. The body is now brought round at just over a degree.
                -- A little ahead of a crossing target, so the camera swings through straight.
                local ahead = Core.Clamp((aim.rateYaw or 0) * 0.05, -1, 1)
                QueueTurn(player, curYaw + ahead)
                aim.pendingBack = { from = bodyYaw, by = aim.camYaw + ahead, applied = 0, n = 0 }
                aim.handAt, aim.handFrame = Core.time, aim.frame
            end
            camera:SetLocalOrientation(EulerAngles.new(0, tilt, aim.camYaw):ToQuat())
        end)
        if okCam then return end
        aim.noCamTurn, aim.camYaw, aim.pendingBack = true, 0, nil
        Core.Log("warn", "Aimbot: the camera could not be turned, turning the body instead")
    end

    -- The game will not let you start aiming on a frame that carries a turn request, so when the
    -- aimbot also runs from the hip every third frame goes without one. Tiny turns are skipped.
    if not aiming and aim.frame % 3 == 0 then return end
    if math.abs(dyaw) < 0.06 then return end
    if aim.teleportTurn then
        Game.GetTeleportationFacility():Teleport(player, player:GetWorldPosition(), EulerAngles.new(0, 0, yaw))
    elseif pcall(QueueTurn, player, yaw) then
        aim.failures = 0
    else
        aim.failures = aim.failures + 1
        if aim.failures >= 3 then
            aim.teleportTurn = true
            Core.Log("warn", "Aimbot: the game refused the turn request, turning by teleport instead")
        end
    end
end

aim.turnTo, aim.release = TurnTo, Release      -- for the tests

---The point to aim at on one NPC, or nil.
-- Where each enemy's head or chest was last found, as an offset from where they stand. The game does
-- not answer the body-part lookup on every frame; guessing a standing height on those frames threw
-- the aim up (and a full metre over anyone sitting in a car), so the last real answer is used instead.
local aimSeen, aimSeenCount = {}, 0

local function AimPoint(npc, part, key)
    local x, y, z
    pcall(function() x, y, z = SlotPos(npc:GetSlotComponent(), part) end)
    local p = npc:GetWorldPosition()
    local id = tostring(key) .. part
    local seen = aimSeen[id]
    if x then
        if not seen then
            if aimSeenCount > 300 then aimSeen, aimSeenCount = {}, 0 end
            seen = {}
            aimSeen[id], aimSeenCount = seen, aimSeenCount + 1
        end
        seen.dx, seen.dy, seen.dz, seen.at, seen.missed = x - p.x, y - p.y, z - p.z, Core.time, 0
        return x, y, z
    end
    if seen and seen.dz and Core.time - seen.at < 5 then
        return p.x + seen.dx, p.y + seen.dy, p.z + seen.dz
    end
    -- Never found on this enemy: wait a moment for a real answer before guessing at all.
    if not seen then
        if aimSeenCount > 300 then aimSeen, aimSeenCount = {}, 0 end
        seen = { missed = 0 }
        aimSeen[id], aimSeenCount = seen, aimSeenCount + 1
    end
    seen.missed = (seen.missed or 0) + 1
    if seen.missed < 20 then return nil end
    return p.x, p.y, p.z + (part == "Head" and 1.5 or 1.2)
end

local function PickTarget(part, radius)
    local v = Values()
    local cx, cy = cam.sw / 2, cam.sh / 2
    if aim.gunAt then cx, cy = aim.gx, aim.gy end       -- the circle sits where the gun points
    local best, bestScore
    for _, entry in ipairs(tracked) do
        if entry.hostile and entry.dist <= v.aimRange and (entry.visible or not v.aimVisible) then
            local npc = E.Resolve(entry.id)
            -- Cheap test first: is their body anywhere near the circle? Only then the costly lookups.
            local close = false
            if npc then
                pcall(function()
                    local p = npc:GetWorldPosition()
                    local bx, by = Project(p.x, p.y, p.z + 1.3)
                    if bx then
                        local reach = radius * 1.5 + cam.sh * 0.12
                        close = math.abs(bx - cx) <= reach and math.abs(by - cy) <= reach
                    end
                end)
            end
            if close and Alive(npc) then
                local ok, x, y, z = pcall(AimPoint, npc, part, entry.key)
                if ok and x then
                    local sx, sy = Project(x, y, z)
                    if sx then
                        local off = math.sqrt((sx - cx) ^ 2 + (sy - cy) ^ 2)
                        local locked = entry.key == aim.lockKey
                        -- The target already locked keeps the lock a little outside the circle.
                        if off <= (locked and radius * 1.5 or radius) then
                            -- What "best" means is the player's choice; the crosshair breaks ties.
                            local score = off
                            if v.aimPriority == 2 then
                                score = entry.dist * 1000 + off
                            elseif v.aimPriority == 3 then
                                score = (entry.health or 1) * 1e6 + off
                            end
                            if locked then score = score * 0.5 end
                            if not bestScore or score < bestScore then
                                local root = npc:GetWorldPosition()
                                best, bestScore = { key = entry.key, x = x, y = y, z = z, sx = sx, sy = sy,
                                                    rx = root.x, ry = root.y, rz = root.z }, score
                            end
                        end
                    end
                end
            end
        end
    end
    return best
end

local aimbot = Features.Define({
    id = "aimbot", page = "visuals", group = "Aimbot",
    hold = true,            -- also bindable as a key to hold
    name = "Aimbot",
    desc = "Turns your view onto the nearest enemy inside the circle around your crosshair. On foot only.",
    enable = function() aim.frame, aim.failures = 0, 0; ResetMeter(perf.aim); ResetMeter(perf.track) end,
    disable = function(player) Release(player) end,
    session = function() aim.held, aim.lockKey, aim.screen, aim.camYaw, aim.pendingBack = false, nil, nil, 0, nil end,
    update = function(player, dt)
        Track()
        local v = Values()
        if Core.overlayOpen or Core.cache.inVehicle then Release(player) return end
        local aiming = IsAiming(player)
        if not (aiming or (v.aimMode == 2 and HasWeapon(player))) then Release(player) return end
        -- Whatever goes wrong from here on, the view is handed back: it must never stay pinned.
        local t0 = clock()
        local okCam, read = pcall(ReadCamera, player)
        if not (okCam and read) then Release(player) return end

        pcall(ReadGun, player, aiming, dt)
        local okPick, target = pcall(PickTarget, AIM_PARTS[v.aimPart] or "Head", cam.sh * v.aimArea / 100)
        if not (okPick and target) then
            Release(player)
            Sample(perf.aim, clock() - t0)
            return
        end
        -- A head bobs with every step and breath. Following it exactly shakes the view, so the point
        -- aimed at glides after it while the lock stays on the same enemy.
        -- Only the bobbing is smoothed: the head's place relative to where the enemy stands. Where they
        -- stand is followed as it is, so a running enemy is not trailed by the smoothing.
        local ox, oy, oz = target.x - target.rx, target.y - target.ry, target.z - target.rz
        local fresh = not (aim.lockKey == target.key and aim.px)
        if fresh then
            aim.ox, aim.oy, aim.oz = ox, oy, oz
        else
            local a = Core.Clamp((tonumber(dt) or 0.016) * 22, 0.25, 1)
            aim.ox, aim.oy, aim.oz = aim.ox + (ox - aim.ox) * a, aim.oy + (oy - aim.oy) * a, aim.oz + (oz - aim.oz) * a
        end
        aim.px, aim.py, aim.pz = target.rx + aim.ox, target.ry + aim.oy, target.rz + aim.oz
        aim.lockKey, aim.screen = target.key, target
        local okTurn, err = pcall(TurnTo, player, aim.px, aim.py, aim.pz, dt, aiming, fresh)
        if not okTurn then
            Release(player)
            Core.LogOnce("aimbot turn: " .. tostring(err))
        end
        Sample(perf.aim, clock() - t0)
    end,
})

-- ESP overlay ----------------------------------------------------------------------------------------------

local RED, BLUE, BLACK, WHITE = { 1, 0.27, 0.27 }, { 0.35, 0.85, 1 }, { 0, 0, 0 }, { 1, 1, 1 }
local HIDDEN = { 1, 0.62, 0.2 }       -- an enemy you have no line of sight to

-- Body slots the game gives every humanoid, and the lines between them.
local JOINTS = { "Head", "Chest", "Hips", "LeftArm", "LeftForeArm", "LeftHand", "RightArm", "RightForeArm", "RightHand",
                 "LegLeft", "LeftFoot", "LegRight", "RightFoot" }
local BONES = {
    { "Head", "Chest" }, { "Chest", "Hips" },
    { "Chest", "LeftArm" }, { "LeftArm", "LeftForeArm" }, { "LeftForeArm", "LeftHand" },
    { "Chest", "RightArm" }, { "RightArm", "RightForeArm" }, { "RightForeArm", "RightHand" },
    { "Hips", "LegLeft" }, { "LegLeft", "LeftFoot" }, { "Hips", "LegRight" }, { "LegRight", "RightFoot" },
}
Visuals.JOINTS, Visuals.BONES = JOINTS, BONES

local function Line(dl, x1, y1, x2, y2, col, thickness)
    ImGui.ImDrawListAddLine(dl, x1, y1, x2, y2, col, thickness or 1)
end

local function Text(dl, x, y, col, shadow, text)
    ImGui.ImDrawListAddText(dl, x + 1, y + 1, shadow, text)
    ImGui.ImDrawListAddText(dl, x, y, col, text)
end

-- Filled shapes are tried once; a CET build without them gets outlines instead.
local triFill, discFill = nil, nil

local function Tri(dl, x1, y1, x2, y2, x3, y3, col)
    if triFill ~= false and ImGui.ImDrawListAddTriangleFilled then
        if pcall(ImGui.ImDrawListAddTriangleFilled, dl, x1, y1, x2, y2, x3, y3, col) then triFill = true return end
        triFill = false
    end
    if not ImGui.ImDrawListAddLine then return end
    Line(dl, x1, y1, x2, y2, col, 1.5); Line(dl, x2, y2, x3, y3, col, 1.5); Line(dl, x3, y3, x1, y1, col, 1.5)
end

local function Disc(dl, x, y, r, col, segments)
    if discFill ~= false and ImGui.ImDrawListAddCircleFilled then
        if pcall(ImGui.ImDrawListAddCircleFilled, dl, x, y, r, col, segments or 12) then discFill = true return end
        discFill = false
    end
    W.RectFilled(dl, x - r, y - r, x + r, y + r, col)
end

local function Ring(dl, x, y, r, col, segments, thickness)
    if not ImGui.ImDrawListAddCircle then return end
    if not pcall(ImGui.ImDrawListAddCircle, dl, x, y, r, col, segments or 32, thickness or 1) then
        pcall(ImGui.ImDrawListAddCircle, dl, x, y, r, col, segments or 32)
    end
end

---An arrow near the edge of the screen pointing towards a place that is not on it.
local function Arrow(dl, x, y, z, color)
    local dx, dy, dz = x - cam.x, y - cam.y, z - cam.z
    local nx = dx * cam.rx + dy * cam.ry + dz * cam.rz
    local ny = -(dx * cam.ux + dy * cam.uy + dz * cam.uz)
    local len = math.sqrt(nx * nx + ny * ny)
    if len < 1e-4 then nx, ny = 0, 1 else nx, ny = nx / len, ny / len end      -- straight behind: point down
    local reach = cam.sh * 0.42
    local cx, cy = cam.sw / 2 + nx * reach, cam.sh / 2 + ny * reach
    local px, py = -ny, nx
    Tri(dl, cx + nx * 11, cy + ny * 11, cx - nx * 6 + px * 8, cy - ny * 6 + py * 8, cx - nx * 6 - px * 8, cy - ny * 6 - py * 8,
        Theme.U32(color, 0.85))
end

local jointX, jointY = {}, {}

---`headX, headY` is where the head already is on screen (looked up for the box), so it is not asked for again.
local function DrawSkeleton(dl, slots, col, headX, headY)
    for _, name in ipairs(JOINTS) do
        jointX[name] = nil
        if name == "Head" and headX then
            jointX[name], jointY[name] = headX, headY
        else
            local ok, x, y, z = pcall(SlotPos, slots, name)
            if ok and x then
                local sx, sy = Project(x, y, z)
                if sx then jointX[name], jointY[name] = sx, sy end
            end
        end
    end
    for _, bone in ipairs(BONES) do
        local a, b = bone[1], bone[2]
        if jointX[a] and jointX[b] then Line(dl, jointX[a], jointY[a], jointX[b], jointY[b], col, 1.5) end
    end
end

---Draws one NPC. Returns true when they were on screen, and whether a skeleton was drawn for them.
local function DrawNpc(dl, npc, entry, v, skeleton)
    local feet = npc:GetWorldPosition()
    local fx, fy, fz = feet.x, feet.y, feet.z
    local color = entry.hostile and ((v.espSight and entry.visible == false) and HIDDEN or RED) or BLUE

    -- Cheap test first: someone behind the camera or well off the screen costs no body lookups at all.
    local bx, by, depth = Project(fx, fy, fz)
    if not bx then
        if v.espArrows then Arrow(dl, fx, fy, fz + 1, color) end
        return false
    end
    local tall = cam.scale * 2 / depth                     -- about two metres, in pixels
    if bx < -tall or bx > cam.sw + tall or by < -tall or by > cam.sh + tall * 1.2 then
        if v.espLines then Line(dl, cam.sw / 2, cam.sh, bx, by, Theme.U32(color, 0.6), 1) end
        if v.espArrows then Arrow(dl, fx, fy, fz + 1, color) end
        return false
    end

    local slots, hx, hy, hz
    pcall(function()
        slots = npc:GetSlotComponent()
        hx, hy, hz = SlotPos(slots, "Head")
    end)
    if not hx then hx, hy, hz = fx, fy, fz + 1.7 end

    local tx, ty = Project(hx, hy, hz + 0.2)
    if not tx then return false end
    local h = by - ty
    if h < 3 then return false end
    local w = h * 0.45
    local cx = (bx + tx) / 2
    local x1, x2 = cx - w / 2, cx + w / 2

    -- Fading with distance keeps a crowded screen readable: what is close stands out.
    local fade = v.espFade and Core.Clamp(1.15 - entry.dist / math.max(1, v.espRange), 0.3, 1) or 1
    local col, shadow = Theme.U32(color, fade), Theme.U32(BLACK, 0.8 * fade)
    local headX, headY = Project(hx, hy, hz)
    -- Far away a skeleton is a few pixels of noise: the box says as much for a fraction of the cost.
    local bones = skeleton and slots and h >= 24 and ImGui.ImDrawListAddLine ~= nil

    if v.espLines then Line(dl, cam.sw / 2, cam.sh, bx, by, Theme.U32(color, 0.6), 1) end
    if v.espBoxes then
        if v.espBoxStyle == 2 then
            -- Corners only: the same box with the middle of each side left out.
            local lx, ly = w * 0.28, h * 0.2
            for pass = 1, 2 do
                local c, t = pass == 1 and shadow or col, pass == 1 and 3 or 1.5
                Line(dl, x1, ty, x1 + lx, ty, c, t); Line(dl, x1, ty, x1, ty + ly, c, t)
                Line(dl, x2, ty, x2 - lx, ty, c, t); Line(dl, x2, ty, x2, ty + ly, c, t)
                Line(dl, x1, by, x1 + lx, by, c, t); Line(dl, x1, by, x1, by - ly, c, t)
                Line(dl, x2, by, x2 - lx, by, c, t); Line(dl, x2, by, x2, by - ly, c, t)
            end
        else
            W.Rect(dl, x1 - 1, ty - 1, x2 + 1, by + 1, shadow)
            W.Rect(dl, x1, ty, x2, by, col)
        end
    end
    if v.espHealth and entry.health then
        local barX = x1 - 6
        W.RectFilled(dl, barX - 1, ty - 1, barX + 3, by + 1, shadow)
        local hp = entry.health
        W.RectFilled(dl, barX, by - h * hp, barX + 2, by, Theme.U32({ 1 - hp, hp, 0.15 }))
    end
    if bones then DrawSkeleton(dl, slots, Theme.U32(WHITE, 0.9), headX, headY) end
    if v.espHead and headX and ImGui.ImDrawListAddCircle then
        ImGui.ImDrawListAddCircle(dl, headX, headY, math.max(2, h * 0.06), col, 12)
    end
    if v.espNames or v.espDistance then
        local label = v.espNames and entry.name or ""
        if v.espDistance then label = (label ~= "" and (label .. "  ") or "") .. string.format("%.0f m", entry.dist) end
        local tw = 0
        pcall(function() tw = ImGui.CalcTextSize(label) end)
        if type(tw) ~= "number" then tw = 0 end
        Text(dl, cx - tw / 2, ty - 18, col, shadow, label)
    end
    return true, bones
end

local OVERLAY_FLAGS
local function OverlayFlags()
    if not OVERLAY_FLAGS then
        local f = ImGuiWindowFlags
        OVERLAY_FLAGS = f.NoDecoration + f.NoInputs + f.NoBackground + f.NoSavedSettings + f.NoFocusOnAppearing + f.NoNav
            + f.NoBringToFrontOnFocus + f.NoMove
    end
    return OVERLAY_FLAGS
end

local esp = Features.Define({
    id = "esp", page = "visuals", group = "ESP",
    name = "ESP",
    desc = "Draws NPCs on your screen through walls: boxes, skeletons, names, distance, health and lines to them.",
    enable = function()
        ResetMeter(perf.esp); ResetMeter(perf.track)
        if not (W.hasDrawList and ImGui.ImDrawListAddText) then
            Core.Notify("ESP needs a newer Cyber Engine Tweaks: this one cannot draw on the screen.", "warn")
            Core.Defer("esp off", function() Features.Set("esp", false, true) end)
        end
    end,
    update = function() Track() end,
})

-- Radar -----------------------------------------------------------------------------------------------------

local function NeedsDrawing(id, what)
    if W.hasDrawList and ImGui.ImDrawListAddLine then return end
    Core.Notify(what .. " needs a newer Cyber Engine Tweaks: this one cannot draw on the screen.", "warn")
    Core.Defer(id .. " off", function() Features.Set(id, false, true) end)
end

local radar = Features.Define({
    id = "radar", page = "visuals", group = "Radar",
    name = "Radar",
    desc = "A round map of the NPCs around you, turned so that up is the way you are looking.",
    enable = function() NeedsDrawing("radar", "The radar") end,
    update = function() Track() end,
})

Visuals.RADAR_CORNERS = { "Top left", "Top right", "Bottom left", "Bottom right" }
local heading = { x = 0, y = 1 }       -- the last level direction looked in (kept while looking straight up or down)

---Where a place in the world lands on a radar of radius `r` showing `range` metres: offsets from its centre.
function Visuals.RadarPoint(dx, dy, fx, fy, r, range)
    local right = dx * fy - dy * fx            -- to the right of the way you look
    local ahead = dx * fx + dy * fy
    local px, py = right / range * r, -ahead / range * r
    local d = math.sqrt(px * px + py * py)
    if d > r - 4 and d > 0 then px, py = px / d * (r - 4), py / d * (r - 4) end
    return px, py
end

local function DrawRadar(dl, v)
    local r = v.radarSize / 2
    local margin = 28
    local left = v.radarCorner == 1 or v.radarCorner == 3
    local top = v.radarCorner == 1 or v.radarCorner == 2
    local cx = left and (margin + r) or (cam.sw - margin - r)
    local cy = top and (margin + r) or (cam.sh - margin - r - 18)

    local flat = math.sqrt(cam.fx * cam.fx + cam.fy * cam.fy)
    if flat > 0.05 then heading.x, heading.y = cam.fx / flat, cam.fy / flat end
    -- What "up" is on the radar: the way you look, or north.
    local look = heading
    local heading = v.radarNorthUp and { x = 0, y = 1 } or look

    Disc(dl, cx, cy, r, Theme.U32(BLACK, 0.5), 48)
    Ring(dl, cx, cy, r, Theme.U32(WHITE, 0.45), 48, 1.5)
    Ring(dl, cx, cy, r / 2, Theme.U32(WHITE, 0.15), 32)
    Line(dl, cx - r, cy, cx + r, cy, Theme.U32(WHITE, 0.12), 1)
    Line(dl, cx, cy - r, cx, cy + r, Theme.U32(WHITE, 0.12), 1)

    for i = #tracked, 1, -1 do                 -- nearest last, so they are drawn on top
        local e = tracked[i]
        if e.x and e.dist <= v.radarRange and (v.radarWho == 2 or e.hostile) then
            local px, py = Visuals.RadarPoint(e.x - cam.x, e.y - cam.y, heading.x, heading.y, r, v.radarRange)
            local col = Theme.U32(e.hostile and RED or BLUE)
            local x, y = cx + px, cy + py
            Disc(dl, x, y, e.hostile and 3.5 or 2.5, col, 8)
            -- A tick above or below the dot: they are on another floor.
            local dz = e.z - cam.z + 1.6
            if dz > 3 then Line(dl, x - 3, y - 6, x + 3, y - 6, col, 1.5) elseif dz < -3 then Line(dl, x - 3, y + 6, x + 3, y + 6, col, 1.5) end
        end
    end

    -- What World ESP has found, as small squares.
    local world = Features.byId.worldesp
    if v.radarLoot and world and world.enabled and Visuals.things then
        for _, t in ipairs(Visuals.things) do
            local kind = Visuals.WORLD_KINDS[t.kind]
            if kind and v[kind.key] == true and t.dist <= v.radarRange then
                local px, py = Visuals.RadarPoint(t.x - cam.x, t.y - cam.y, heading.x, heading.y, r, v.radarRange)
                W.RectFilled(dl, cx + px - 2, cy + py - 2, cx + px + 2, cy + py + 2, Theme.U32(kind.color, 0.9))
            end
        end
    end

    -- Quest objective, map pin and beacon as diamonds; beyond the range they sit on the rim.
    if v.radarWaypoints then
        for _, p in ipairs(Visuals.Waypoints()) do
            local px, py = Visuals.RadarPoint(p.x - cam.x, p.y - cam.y, heading.x, heading.y, r, v.radarRange)
            local x, y, col = cx + px, cy + py, Theme.U32(p.color)
            Line(dl, x, y - 5, x + 4, y, col, 1.5); Line(dl, x + 4, y, x, y + 5, col, 1.5)
            Line(dl, x, y + 5, x - 4, y, col, 1.5); Line(dl, x - 4, y, x, y - 5, col, 1.5)
        end
    end

    -- You, pointing the way you look (always up unless north is up).
    local ax, ay = look.x * heading.y - look.y * heading.x, -(look.x * heading.x + look.y * heading.y)
    Tri(dl, cx + ax * 7, cy + ay * 7, cx - ax * 5 - ay * 5, cy - ay * 5 + ax * 5, cx - ax * 5 + ay * 5, cy - ay * 5 - ax * 5,
        Theme.U32(Theme.current.accent or WHITE))
    if v.radarNorthUp and ImGui.ImDrawListAddText then Text(dl, cx - 4, cy - r + 3, Theme.U32(RED), Theme.U32(BLACK, 0.8), "N") end
    if ImGui.ImDrawListAddText then
        Text(dl, cx - r, cy + r + 3, Theme.U32(WHITE, 0.8), Theme.U32(BLACK, 0.8), string.format("%d m", v.radarRange))
    end
end

-- World ESP: loot containers, dropped items and vehicles ----------------------------------------------------

local YELLOW, GREEN, VIOLET, ORANGE = { 1, 0.85, 0.25 }, { 0.4, 1, 0.45 }, { 0.8, 0.6, 1 }, { 1, 0.55, 0.15 }
local WORLD_KINDS = {
    container = { label = "Container", color = YELLOW, key = "worldContainers" },
    item = { label = "Item", color = GREEN, key = "worldItems" },
    vehicle = { label = "Vehicle", color = VIOLET, key = "worldVehicles" },
}
Visuals.WORLD_KINDS = WORLD_KINDS
local MAX_WORLD = 40
local things = {}           -- nearest first: { id, kind, x, y, z, dist, quest, name }
Visuals.things = things

local function Is(ent, method)
    local ok, r = pcall(function() return ent[method](ent) end)
    return ok and r == true
end

---What a nearby object is to the world ESP, or nil when it is not shown.
local function Classify(ent, v)
    if E.IsNPC(ent) or E.IsPlayer(ent) then return nil end
    if E.IsVehicle(ent) then return "vehicle" end
    if Is(ent, "IsContainer") then
        if not v.worldEmpty and Is(ent, "IsEmpty") then return nil end
        return "container"
    end
    local dropped = false
    pcall(function() dropped = ent:IsA("gameItemDropObject") == true end)
    if dropped or Is(ent, "IsItem") then return "item" end
    return nil
end
Visuals.Classify = Classify

local function GatherWorld()
    for i = #things, 1, -1 do things[i] = nil end
    local player = Core.Player()
    if not player then return end
    local v = Values()
    local here = player:GetWorldPosition()
    local query = Game["TSQ_ALL;"]()
    query.maxDistance = v.worldRange
    local success, parts = Game.GetTargetingSystem():GetTargetParts(player, query)
    if success == false or type(parts) ~= "table" then return end
    local mine
    pcall(function() mine = E.Key(player:GetMountedVehicle():GetEntityID()) end)

    local seen, found = {}, {}
    for i = 1, math.min(#parts, 600) do
        pcall(function()
            local part = parts[i]
            local ent = part:GetComponent(part):GetEntity()
            if not ent then return end
            local id = ent:GetEntityID()
            local key = E.Key(id)
            if seen[key] or key == mine then return end
            seen[key] = true
            local kind = Classify(ent, v)
            if not kind or v[WORLD_KINDS[kind].key] ~= true then return end
            local p = ent:GetWorldPosition()
            local dist = Core.Distance(here, p)
            if type(dist) ~= "number" or dist > v.worldRange then return end
            local thing = { id = id, kind = kind, x = p.x, y = p.y, z = p.z, dist = dist, quest = Is(ent, "IsQuest") }
            if kind == "vehicle" then
                thing.name = Core.DisplayName(ent) or thing.name
            end
            found[#found + 1] = thing
        end)
    end
    table.sort(found, function(a, b) return a.dist < b.dist end)
    for i = 1, math.min(#found, MAX_WORLD) do things[i] = found[i] end
end

local worldEsp = Features.Define({
    id = "worldesp", page = "visuals", group = "World ESP",
    name = "World ESP",
    desc = "Marks loot containers, items lying on the ground and vehicles on your screen, through walls.",
    enable = function() NeedsDrawing("worldesp", "World ESP") end,
    disable = function() for i = #things, 1, -1 do things[i] = nil end end,
    session = function() for i = #things, 1, -1 do things[i] = nil end end,
    tick = 0.5,
    update = function() Core.TryQuiet("world scan", GatherWorld) end,
})

local function DrawWorld(dl, v)
    local shadow = Theme.U32(BLACK, 0.8)
    for _, t in ipairs(things) do
        local kind = WORLD_KINDS[t.kind]
        if v[kind.key] == true then
            local x, y, z = t.x, t.y, t.z
            if t.kind == "vehicle" then
                -- Vehicles move: ask where it is now. Loot stays where the scan saw it.
                local ent = E.Resolve(t.id)
                if ent then
                    pcall(function() local p = ent:GetWorldPosition(); x, y, z = p.x, p.y, p.z + 0.8 end)
                end
            end
            local sx, sy = Project(x, y, z)
            if sx and sx > -50 and sx < cam.sw + 50 and sy > -50 and sy < cam.sh + 50 then
                local color = t.quest and ORANGE or kind.color
                local col = Theme.U32(color)
                -- A diamond, so it is never mistaken for an NPC's box.
                Line(dl, sx, sy - 6, sx + 6, sy, col, 1.5); Line(dl, sx + 6, sy, sx, sy + 6, col, 1.5)
                Line(dl, sx, sy + 6, sx - 6, sy, col, 1.5); Line(dl, sx - 6, sy, sx, sy - 6, col, 1.5)
                if ImGui.ImDrawListAddText then
                    local dist = math.sqrt((x - cam.x) ^ 2 + (y - cam.y) ^ 2 + (z - cam.z) ^ 2)
                    local label = string.format("%s%s  %.0f m", t.quest and "Quest " or "", t.name or kind.label, dist)
                    Text(dl, sx + 10, sy - 7, col, shadow, label)
                end
            end
        end
    end
end

-- Target info: who or what is under the crosshair --------------------------------------------------------------

local looked = { at = -math.huge, info = nil }
Visuals.looked = looked

local function ReadLooked(player)
    looked.info = nil
    local ent = E.LookedAt()
    if not ent then return end
    local info = { name = "?", npc = E.IsNPC(ent), hostile = false }
    info.name = Core.DisplayName(ent) or info.name
    if info.name == "?" then
        pcall(function() info.name = (tostring(ent:GetRecordID().value or "?"):gsub("^[%w_]+%.", "")) end)
    end
    pcall(function()
        local hp = Game.GetStatPoolsSystem():GetStatPoolValue(ent:GetEntityID(), gamedataStatPoolType.Health, true)
        if type(hp) == "number" then info.health = Core.Clamp(hp, 0, 100) end
    end)
    pcall(function() info.dist = Core.Distance(ent:GetWorldPosition(), player:GetWorldPosition()) end)
    if type(info.dist) ~= "number" then info.dist = nil end
    if info.npc then
        info.hostile = E.IsHostile(ent)
        pcall(function()
            local lvl = Game.GetStatsSystem():GetStatValue(ent:GetEntityID(), gamedataStatType.Level)
            if type(lvl) == "number" and lvl >= 1 then info.level = math.floor(lvl) end
        end)
    end
    looked.info = info
    looked.at = Core.time
end

local targetInfo = Features.Define({
    id = "targetinfo", page = "visuals", group = "Target info",
    name = "Target info",
    desc = "Shows the name, health, level and distance of the NPC or vehicle under your crosshair.",
    enable = function() NeedsDrawing("targetinfo", "Target info") end,
    disable = function() looked.info = nil end,
    session = function() looked.info = nil end,
    tick = 0.1,
    update = function(player) Core.TryQuiet("target info", ReadLooked, player) end,
})

local function DrawTargetInfo(dl)
    local info = looked.info
    if not info or not ImGui.ImDrawListAddText then return end
    local x, y = cam.sw / 2 + 28, cam.sh / 2 + 22
    local color = info.npc and (info.hostile and RED or BLUE) or VIOLET
    local col, shadow = Theme.U32(color), Theme.U32(BLACK, 0.8)
    local title = info.name .. (info.level and ("  ·  level " .. info.level) or "")
    Text(dl, x, y, col, shadow, title)
    local line = y + 18
    if info.health then
        local w, hp = 120, info.health / 100
        W.RectFilled(dl, x - 1, line - 1, x + w + 1, line + 7, shadow)
        W.RectFilled(dl, x, line, x + w * hp, line + 6, Theme.U32({ 1 - hp, hp, 0.15 }))
        Text(dl, x + w + 8, line - 5, Theme.U32(WHITE, 0.9), shadow, string.format("%.0f%%", info.health))
        line = line + 12
    end
    if info.dist then Text(dl, x, line, Theme.U32(WHITE, 0.8), shadow, string.format("%.0f m", info.dist)) end
end

-- Threat counter: how many enemies are near, and how near ---------------------------------------------------

local threat = Features.Define({
    id = "threat", page = "visuals", group = "Threat counter",
    name = "Threat counter",
    desc = "Shows how many enemies are around you and how far the nearest one is, at the top of the screen.",
    enable = function() NeedsDrawing("threat", "The threat counter") end,
    update = function() Track() end,
})

---@return integer count, number? nearest  hostile NPCs within `range` metres
function Visuals.Threats(range)
    local count, nearest = 0, nil
    for _, e in ipairs(tracked) do
        if e.hostile and e.dist <= range then
            count = count + 1
            if not nearest or e.dist < nearest then nearest = e.dist end
        end
    end
    return count, nearest
end

local function DrawThreat(dl, v)
    if not ImGui.ImDrawListAddText then return end
    local count, nearest = Visuals.Threats(v.threatRange)
    if count == 0 then return end
    local label = string.format("%d %s  ·  nearest %.0f m", count, count == 1 and "enemy" or "enemies", nearest)
    local tw = 0
    pcall(function() tw = ImGui.CalcTextSize(label) end)
    if type(tw) ~= "number" then tw = 0 end
    local x, y = cam.sw * v.posThreatX / 100 - tw / 2, cam.sh * v.posThreatY / 100 + ((Features.byId.compass and Features.byId.compass.enabled) and 28 or 0)
    W.RectFilled(dl, x - 10, y - 4, x + tw + 10, y + 20, Theme.U32(BLACK, 0.45), 4)
    Text(dl, x, y, Theme.U32(RED), Theme.U32(BLACK, 0.8), label)
end

-- Compass and location markers ---------------------------------------------------------------------------------

local function Pin()
    local ok, pin = pcall(function() return require("modules/pages/teleport").Pin() end)
    if ok and type(pin) == "table" and type(pin.x) == "number" and type(pin.y) == "number" then return pin end
    return nil
end

---The tracked quest objective's position, or nil.
local function QuestTarget()
    local ok, q = pcall(function() return require("modules/pages/teleport").QuestTarget() end)
    if ok and type(q) == "table" and type(q.x) == "number" and type(q.y) == "number" then return q end
    return nil
end

---The beacon dropped from the Teleport page or its hotkey, or nil.
local function Beacon()
    local ok, b = pcall(function() return require("modules/pages/teleport").beacon end)
    if ok and type(b) == "table" and type(b.x) == "number" and type(b.y) == "number" and type(b.z) == "number" then return b end
    return nil
end

---The places worth heading for right now: { x, y, z, color, label }.
function Visuals.Waypoints()
    local list = {}
    local q, pin, beacon = QuestTarget(), Pin(), Beacon()
    if q then list[#list + 1] = { x = q.x, y = q.y, z = q.z, color = YELLOW, label = "Quest" } end
    if pin then list[#list + 1] = { x = pin.x, y = pin.y, z = pin.z, color = ORANGE, label = "Map pin" } end
    if beacon then list[#list + 1] = { x = beacon.x, y = beacon.y, z = beacon.z, color = VIOLET, label = "Beacon" } end
    return list
end

---Compass bearing of a direction on the map, in degrees: 0 north, 90 east.
function Visuals.Bearing(dx, dy)
    return math.deg(math.atan2(dx, dy)) % 360
end

---How far left (negative) or right of where you look a bearing is, from -180 to 180 degrees.
function Visuals.Turn(bearing, heading)
    return (bearing - heading + 180) % 360 - 180
end

local compass = Features.Define({
    id = "compass", page = "visuals", group = "Compass",
    name = "Compass",
    desc = "A compass strip at the top of the screen, with your tracked quest objective, map pin and saved locations marked on it.",
    enable = function() NeedsDrawing("compass", "The compass") end,
})

local markers = Features.Define({
    id = "locmarkers", page = "visuals", group = "Location markers",
    name = "Location markers",
    desc = "Shows your saved locations and your map pin on screen, with their distance, through walls.",
    enable = function() NeedsDrawing("locmarkers", "Location markers") end,
})

local POINTS = { [0] = "N", [45] = "NE", [90] = "E", [135] = "SE", [180] = "S", [225] = "SW", [270] = "W", [315] = "NW" }
local SPAN = 90             -- degrees shown to each side of where you look

local function DrawCompass(dl, v)
    local flat = math.sqrt(cam.fx * cam.fx + cam.fy * cam.fy)
    if flat > 0.05 then heading.x, heading.y = cam.fx / flat, cam.fy / flat end
    local facing = Visuals.Bearing(heading.x, heading.y)
    local half = math.min(cam.sw * 0.22, 420)
    local cx, y = cam.sw * v.posCompassX / 100, cam.sh * v.posCompassY / 100
    local white, shadow = Theme.U32(WHITE, 0.9), Theme.U32(BLACK, 0.8)

    W.RectFilled(dl, cx - half - 8, y - 4, cx + half + 8, y + 30, Theme.U32(BLACK, 0.35), 4)
    for mark = 0, 345, 15 do
        local turn = Visuals.Turn(mark, facing)
        if math.abs(turn) <= SPAN then
            local x = cx + turn / SPAN * half
            local name = POINTS[mark]
            Line(dl, x, y, x, y + (name and 9 or 5), Theme.U32(WHITE, name and 0.9 or 0.45), 1)
            if name and ImGui.ImDrawListAddText then
                local tw = 0
                pcall(function() tw = ImGui.CalcTextSize(name) end)
                if type(tw) ~= "number" then tw = 0 end
                Text(dl, x - tw / 2, y + 11, (mark == 0) and Theme.U32(RED) or white, shadow, name)
            end
        end
    end
    Tri(dl, cx, y - 1, cx - 5, y - 8, cx + 5, y - 8, Theme.U32(Theme.current.accent or WHITE))

    local function mark(x, y2, color, label)
        local turn = Visuals.Turn(Visuals.Bearing(x - cam.x, y2 - cam.y), facing)
        local clamped = Core.Clamp(turn, -SPAN, SPAN)
        local px = cx + clamped / SPAN * half
        local col = Theme.U32(color, math.abs(turn) > SPAN and 0.5 or 1)
        Line(dl, px, y - 2, px + 5, y + 4, col, 1.5); Line(dl, px + 5, y + 4, px, y + 10, col, 1.5)
        Line(dl, px, y + 10, px - 5, y + 4, col, 1.5); Line(dl, px - 5, y + 4, px, y - 2, col, 1.5)
        if label and math.abs(turn) < 8 and ImGui.ImDrawListAddText then
            local tw = 0
            pcall(function() tw = ImGui.CalcTextSize(label) end)
            if type(tw) ~= "number" then tw = 0 end
            Text(dl, px - tw / 2, y + 32, col, shadow, label)
        end
    end

    local beacon = Beacon()
    if beacon then
        local d = math.sqrt((beacon.x - cam.x) ^ 2 + (beacon.y - cam.y) ^ 2)
        mark(beacon.x, beacon.y, VIOLET, string.format("Beacon  %.0f m", d))
    end
    if v.compassQuest then
        local q = QuestTarget()
        if q then
            local d = math.sqrt((q.x - cam.x) ^ 2 + (q.y - cam.y) ^ 2)
            mark(q.x, q.y, YELLOW, string.format("Quest  %.0f m", d))
        end
    end
    if v.compassPin then
        local pin = Pin()
        if pin then
            local d = math.sqrt((pin.x - cam.x) ^ 2 + (pin.y - cam.y) ^ 2)
            mark(pin.x, pin.y, ORANGE, string.format("Map pin  %.0f m", d))
        end
    end
    if v.compassLocations then
        local shown = 0
        for _, loc in ipairs(Config.data.locations) do
            if shown >= 30 then break end
            local d = math.sqrt((loc.x - cam.x) ^ 2 + (loc.y - cam.y) ^ 2)
            if d <= v.markerRange then
                shown = shown + 1
                mark(loc.x, loc.y, GREEN, string.format("%s  %.0f m", tostring(loc.name), d))
            end
        end
    end
end

local function DrawMarkers(dl, v)
    local shadow = Theme.U32(BLACK, 0.8)
    local function mark(x, y, z, color, name)
        local d = math.sqrt((x - cam.x) ^ 2 + (y - cam.y) ^ 2 + (z - cam.z) ^ 2)
        local sx, sy = Project(x, y, z)
        if not sx or sx < -50 or sx > cam.sw + 50 or sy < -50 or sy > cam.sh + 50 then return end
        local col = Theme.U32(color)
        Line(dl, sx, sy - 8, sx + 6, sy, col, 2); Line(dl, sx + 6, sy, sx, sy + 8, col, 2)
        Line(dl, sx, sy + 8, sx - 6, sy, col, 2); Line(dl, sx - 6, sy, sx, sy - 8, col, 2)
        if ImGui.ImDrawListAddText then
            local label = d >= 1000 and string.format("%s  %.1f km", name, d / 1000) or string.format("%s  %.0f m", name, d)
            Text(dl, sx + 10, sy - 8, col, shadow, label)
        end
    end
    local shown = 0
    for _, loc in ipairs(Config.data.locations) do
        if shown >= 30 then break end
        local dx, dy = loc.x - cam.x, loc.y - cam.y
        if dx * dx + dy * dy <= v.markerRange * v.markerRange then
            shown = shown + 1
            mark(loc.x, loc.y, loc.z + 1, GREEN, tostring(loc.name))
        end
    end
    if v.markerQuest then
        local q = QuestTarget()
        if q then mark(q.x, q.y, (type(q.z) == "number" and q.z or cam.z) + 1, YELLOW, "Quest") end
    end
    if v.markerPin then
        local pin = Pin()
        if pin then mark(pin.x, pin.y, (type(pin.z) == "number" and pin.z or cam.z) + 1, ORANGE, "Map pin") end
    end
    local beacon = Beacon()
    if beacon then mark(beacon.x, beacon.y, beacon.z + 1, VIOLET, "Beacon") end
end

-- Hits: markers, damage numbers and statistics ------------------------------------------------------------------
-- The game's damage code only leaves a note here (Player.AddHitListener). Everything else happens later.

local hits = {
    queue = {}, numbers = {}, watch = {}, counted = {}, countedN = 0, recent = {},
    markAt = -math.huge, killAt = -math.huge, stamp = nil,
    stats = { hits = 0, damage = 0, kills = 0, best = 0, since = 0 },
}
Visuals.hits = hits
local hitMarker, damageNumbers, combatStats

local killFeed
local function WantsHits()
    return (hitMarker and hitMarker.enabled) or (damageNumbers and damageNumbers.enabled) or (combatStats and combatStats.enabled)
        or (killFeed and killFeed.enabled)
end

---Notes one hit. `id`/`key` may be nil for something that is not an entity.
function Visuals.OnHit(damage, id, key, x, y, z)
    if not WantsHits() then return end
    if type(damage) ~= "number" or damage ~= damage or damage < 0 then damage = 0 end
    if #hits.queue >= 64 then table.remove(hits.queue, 1) end
    hits.queue[#hits.queue + 1] = { damage = damage, id = id, key = key, x = x, y = y, z = z }
end

function Visuals.ResetStats()
    local s = hits.stats
    s.hits, s.damage, s.kills, s.best, s.since = 0, 0, 0, 0, Core.time
    hits.recent = {}
end

---Big numbers the way a HUD shows them: 950, 12.3k, 1.2M.
function Visuals.Short(n)
    if n >= 1e9 then return string.format("%.1fB", n / 1e9) end
    if n >= 1e6 then return string.format("%.1fM", n / 1e6) end
    if n >= 1e4 then return string.format("%.1fk", n / 1e3) end
    return string.format("%.0f", n)
end

---Damage per second over the last five seconds.
function Visuals.Dps()
    local sum = 0
    for _, r in ipairs(hits.recent) do
        if Core.time - r.at <= 5 then sum = sum + r.damage end
    end
    return sum / 5
end

-- Kill feed: who went down, and how many in a row.
local STREAKS = { [2] = "Double kill", [3] = "Triple kill", [5] = "Killing spree", [10] = "Rampage" }
local STREAK_GAP = 4        -- seconds between kills that still count as one streak
hits.feed, hits.streak, hits.lastKill = {}, 0, -math.huge

---Adds a kill to the feed and keeps the streak count.
function Visuals.NoteKill(name)
    hits.streak = (Core.time - hits.lastKill <= STREAK_GAP) and hits.streak + 1 or 1
    hits.lastKill = Core.time
    local feed = hits.feed
    feed[#feed + 1] = { text = "Killed " .. tostring(name or "NPC"), at = Core.time }
    local title = STREAKS[hits.streak]
    if title then feed[#feed + 1] = { text = string.format("%s  (%d)", title, hits.streak), at = Core.time, streak = true } end
    while #feed > 6 do table.remove(feed, 1) end
end

local function ProcessHits()
    if hits.stamp == Core.time then return end        -- three toggles share this; once per update is enough
    hits.stamp = Core.time
    local s = hits.stats
    for _, h in ipairs(hits.queue) do
        s.hits, s.damage = s.hits + 1, s.damage + h.damage
        if h.damage > s.best then s.best = h.damage end
        hits.markAt = Core.time
        hits.recent[#hits.recent + 1] = { at = Core.time, damage = h.damage }
        if h.x and h.damage > 0 then
            if #hits.numbers >= 24 then table.remove(hits.numbers, 1) end
            hits.numbers[#hits.numbers + 1] = { x = h.x, y = h.y, z = h.z, text = Visuals.Short(h.damage), born = Core.time,
                                                drift = (#hits.numbers % 5 - 2) * 9 }
        end
        if h.key and not hits.counted[h.key] then hits.watch[h.key] = { id = h.id, till = Core.time + 2 } end
    end
    hits.queue = {}
    while hits.recent[1] and Core.time - hits.recent[1].at > 5 do table.remove(hits.recent, 1) end
    for i = #hits.numbers, 1, -1 do
        if Core.time - hits.numbers[i].born > 1 then table.remove(hits.numbers, i) end
    end
    -- Did something we hit die? Each one counts once.
    for key, w in pairs(hits.watch) do
        local ent = E.Resolve(w.id)
        if ent and E.IsNPC(ent) and not Alive(ent) then
            if hits.countedN > 500 then hits.counted, hits.countedN = {}, 0 end
            hits.counted[key], hits.countedN = true, hits.countedN + 1
            s.kills = s.kills + 1
            hits.killAt = Core.time
            Visuals.NoteKill(NameOf(ent, key))
            hits.watch[key] = nil
        elseif not ent or Core.time > w.till then
            hits.watch[key] = nil
        end
    end
end

local function HitFeature(def)
    def.page = "visuals"
    def.init = function() require("modules/pages/player").InstallDamageHook() end
    def.update = function() Core.TryQuiet("hits", ProcessHits) end
    local needs, id = def.needs, def.id
    def.enable = function() NeedsDrawing(id, needs) end
    return Features.Define(def)
end

hitMarker = HitFeature({
    id = "hitmarker", group = "Hits", needs = "The hit marker",
    name = "Hit marker",
    desc = "Flashes a cross around your crosshair when one of your hits lands, in red when it kills.",
})
damageNumbers = HitFeature({
    id = "dmgnumbers", group = "Hits", needs = "Damage numbers",
    name = "Damage numbers",
    desc = "Shows the damage of each of your hits floating up from what you hit.",
})
combatStats = HitFeature({
    id = "combatstats", group = "Hits", needs = "Combat statistics",
    name = "Combat statistics",
    desc = "Counts your hits, damage and kills, and shows your damage per second at the bottom of the screen.",
})

killFeed = HitFeature({
    id = "killfeed", group = "Hits", needs = "The kill feed",
    name = "Kill feed",
    desc = "Lists who you killed at the side of the screen, and calls out kills in quick succession.",
})

require("modules/pages/player").AddHitListener(function(hitEvent, target)
    if not WantsHits() then return end
    local damage = 0
    for _, value in ipairs(hitEvent.attackComputed:GetAttackValues()) do
        if type(value) == "number" then damage = damage + value end
    end
    local id, key, x, y, z
    pcall(function()
        id = target:GetEntityID()
        key = E.Key(id)
        local p = target:GetWorldPosition()
        x, y, z = p.x, p.y, p.z + 1.5
    end)
    Visuals.OnHit(damage, id, key, x, y, z)
end)

local function DrawHits(dl, v)
    local shadow = Theme.U32(BLACK, 0.8)
    if hitMarker.enabled then
        local age, killAge = Core.time - hits.markAt, Core.time - hits.killAt
        local kill = killAge >= 0 and killAge < 0.45
        local life = kill and 0.45 or 0.25
        local shown = kill and killAge or age
        if shown >= 0 and shown < life then
            local alpha = 1 - shown / life
            local cx, cy = cam.sw / 2, cam.sh / 2
            local near, far = kill and 9 or 7, kill and 20 or 15
            local col = Theme.U32(kill and RED or WHITE, alpha)
            for _, d in ipairs({ { 1, 1 }, { 1, -1 }, { -1, 1 }, { -1, -1 } }) do
                Line(dl, cx + d[1] * near, cy + d[2] * near, cx + d[1] * far, cy + d[2] * far, Theme.U32(BLACK, alpha * 0.7), 4)
                Line(dl, cx + d[1] * near, cy + d[2] * near, cx + d[1] * far, cy + d[2] * far, col, 2)
            end
        end
    end
    if damageNumbers.enabled and ImGui.ImDrawListAddText then
        for _, n in ipairs(hits.numbers) do
            local age = Core.time - n.born
            local sx, sy = Project(n.x, n.y, n.z)
            if sx and age >= 0 and age <= 1 then
                local alpha = age < 0.6 and 1 or (1 - (age - 0.6) / 0.4)
                Text(dl, sx + n.drift, sy - age * 46, Theme.U32(YELLOW, alpha), Theme.U32(BLACK, alpha * 0.8), n.text)
            end
        end
    end
    if killFeed.enabled and ImGui.ImDrawListAddText then
        local row = 0
        for _, k in ipairs(hits.feed) do
            local age = Core.time - k.at
            if age >= 0 and age < 6 then
                local alpha = age < 5 and 1 or (6 - age)
                local tw = 0
                pcall(function() tw = ImGui.CalcTextSize(k.text) end)
                if type(tw) ~= "number" then tw = 0 end
                Text(dl, cam.sw * v.posFeedX / 100 - tw, cam.sh * v.posFeedY / 100 + row * 20, Theme.U32(k.streak and YELLOW or WHITE, alpha), Theme.U32(BLACK, 0.8 * alpha), k.text)
                row = row + 1
            end
        end
    end
    if combatStats.enabled and ImGui.ImDrawListAddText then
        local s = hits.stats
        local label = string.format("Hits %d  ·  Damage %s  ·  Kills %d  ·  Best %s  ·  %s / s", s.hits, Visuals.Short(s.damage), s.kills,
            Visuals.Short(s.best), Visuals.Short(Visuals.Dps()))
        local tw = 0
        pcall(function() tw = ImGui.CalcTextSize(label) end)
        if type(tw) ~= "number" then tw = 0 end
        local x, y = cam.sw * v.posStatsX / 100 - tw / 2, cam.sh * v.posStatsY / 100
        W.RectFilled(dl, x - 10, y - 4, x + tw + 10, y + 20, Theme.U32(BLACK, 0.45), 4)
        Text(dl, x, y, Theme.U32(WHITE, 0.95), shadow, label)
    end
end

-- Speedometer and break reminder -------------------------------------------------------------------------------

local speedo = { speed = nil, top = 0 }
Visuals.speedo = speedo
Visuals.SPEED_UNITS = { { "km/h", 3.6 }, { "mph", 2.23694 } }

local speedometer = Features.Define({
    id = "speedo", page = "vehicles", group = "Driving",
    name = "Speedometer",
    desc = "Shows your speed at the bottom of the screen while you drive, with the top speed of the trip.",
    enable = function() NeedsDrawing("speedo", "The speedometer") end,
    disable = function() speedo.speed, speedo.top = nil, 0 end,
    session = function() speedo.speed, speedo.top = nil, 0 end,
    update = function(player)
        local vehicle = player:GetMountedVehicle()
        if not vehicle then speedo.speed, speedo.top = nil, 0 return end      -- a new trip starts at zero
        local speed = vehicle:GetCurrentSpeed()
        if type(speed) ~= "number" or speed ~= speed then speedo.speed = nil return end
        speedo.speed = math.abs(speed)
        if speedo.speed > speedo.top then speedo.top = speedo.speed end
    end,
})

local function DrawSpeedo(dl, v)
    if not speedo.speed or not ImGui.ImDrawListAddText then return end
    local unit = Visuals.SPEED_UNITS[v.speedoUnit] or Visuals.SPEED_UNITS[1]
    local now, top = speedo.speed * unit[2], speedo.top * unit[2]
    local label = string.format("%3.0f %s", now, unit[1])
    local best = string.format("top %.0f", top)
    local w = 220
    local x, y = cam.sw * v.posSpeedoX / 100 - w / 2, cam.sh * v.posSpeedoY / 100
    local shadow = Theme.U32(BLACK, 0.8)
    W.RectFilled(dl, x - 10, y - 6, x + w + 10, y + 34, Theme.U32(BLACK, 0.45), 4)
    Text(dl, x, y, Theme.U32(WHITE), shadow, label)
    local tw = 0
    pcall(function() tw = ImGui.CalcTextSize(best) end)
    if type(tw) ~= "number" then tw = 0 end
    Text(dl, x + w - tw, y, Theme.U32(WHITE, 0.7), shadow, best)
    -- The bar fills towards 300 km/h; past two thirds it turns from the accent colour to red.
    local frac = Core.Clamp(speedo.speed * 3.6 / 300, 0, 1)
    W.RectFilled(dl, x, y + 22, x + w, y + 28, Theme.U32(WHITE, 0.15), 2)
    W.RectFilled(dl, x, y + 22, x + w * frac, y + 28, Theme.U32(frac > 0.66 and RED or (Theme.current.accent or WHITE)), 2)
end

local breaks = { since = nil, nextAt = nil }
Visuals.breaks = breaks

---"1 h 30 min", "45 min".
function Visuals.Duration(seconds)
    local minutes = math.floor(seconds / 60 + 0.5)
    local h, m = math.floor(minutes / 60), minutes % 60
    if h == 0 then return m .. " min" end
    if m == 0 then return h .. " h" end
    return string.format("%d h %d min", h, m)
end

local breakReminder = Features.Define({
    id = "breaks", page = "world", group = "Saving",
    name = "Break reminder",
    desc = "Tells you how long you have been playing, every so often.",
    enable = function()
        breaks.since = breaks.since or Core.time
        breaks.nextAt = Core.time + Values().breakMinutes * 60
    end,
    disable = function() breaks.since, breaks.nextAt = nil, nil end,
    tick = 5,
    update = function()
        local every = Values().breakMinutes * 60
        breaks.since = breaks.since or Core.time
        breaks.nextAt = math.min(breaks.nextAt or (Core.time + every), Core.time + every)
        if Core.time < breaks.nextAt then return end
        breaks.nextAt = Core.time + every
        Core.Notify("You have been playing for " .. Visuals.Duration(Core.time - breaks.since) .. ". Time for a break?", "info")
    end,
})
-- Vitals: your own health, stamina and RAM as bars ------------------------------------------------------------

local vitals = { pools = {} }
Visuals.vitals = vitals
local VITALS = { { "Health", "HP", RED }, { "Stamina", "STA", YELLOW }, { "Memory", "RAM", BLUE } }

local vitalsFeature = Features.Define({
    id = "vitals", page = "visuals", group = "Vitals",
    name = "Vitals",
    desc = "Shows your health, stamina and RAM as bars at the side of the screen, and warns you when health is low.",
    enable = function() NeedsDrawing("vitals", "Vitals") end,
    disable = function() vitals.pools = {} end,
    session = function() vitals.pools = {} end,
    tick = 0.1,
    update = function(player)
        local sps, id = Game.GetStatPoolsSystem(), player:GetEntityID()
        for _, def in ipairs(VITALS) do
            local value = nil
            pcall(function()
                local pool = gamedataStatPoolType[def[1]]
                if pool ~= nil then value = sps:GetStatPoolValue(id, pool, true) end
            end)
            vitals.pools[def[1]] = (type(value) == "number" and value == value) and Core.Clamp(value, 0, 100) or nil
        end
    end,
})

local function DrawVitals(dl, v)
    local shadow = Theme.U32(BLACK, 0.8)
    local x, y, w = cam.sw * v.posVitalsX / 100, cam.sh * v.posVitalsY / 100, 150
    local row = 0
    for _, def in ipairs(VITALS) do
        local pct = vitals.pools[def[1]]
        if pct then
            local top = y + row * 22
            W.RectFilled(dl, x - 1, top - 1, x + w + 1, top + 9, shadow)
            W.RectFilled(dl, x, top, x + w * pct / 100, top + 8, Theme.U32(def[3]))
            if ImGui.ImDrawListAddText then
                Text(dl, x + w + 8, top - 5, Theme.U32(WHITE, 0.9), shadow, string.format("%s %.0f%%", def[2], pct))
            end
            row = row + 1
        end
    end
    -- Low health: the edges of the screen pulse red.
    local hp = vitals.pools.Health
    if v.vitalsWarn and hp and hp > 0 and hp < v.vitalsWarnAt then
        local pulse = 0.25 + 0.2 * math.sin(Core.time * 6)
        local col = Theme.U32(RED, pulse)
        local t = math.max(6, cam.sh * 0.012)
        W.RectFilled(dl, 0, 0, cam.sw, t, col); W.RectFilled(dl, 0, cam.sh - t, cam.sw, cam.sh, col)
        W.RectFilled(dl, 0, t, t, cam.sh - t, col); W.RectFilled(dl, cam.sw - t, t, cam.sw, cam.sh - t, col)
    end
end

-- Custom crosshair -------------------------------------------------------------------------------------------

Visuals.CROSS_STYLES = { "Dot", "Cross", "Circle", "Cross and dot" }
Visuals.CROSS_COLORS = { { "White", { 1, 1, 1 } }, { "Red", { 1, 0.2, 0.2 } }, { "Green", { 0.3, 1, 0.35 } },
                         { "Cyan", { 0.3, 0.95, 1 } }, { "Yellow", { 1, 0.9, 0.25 } } }

local crosshair = Features.Define({
    id = "crosshair", page = "visuals", group = "Crosshair",
    name = "Custom crosshair",
    desc = "Draws your own crosshair in the middle of the screen, also where the game shows none.",
    enable = function() NeedsDrawing("crosshair", "The crosshair") end,
    tick = 0.1,
    update = function(player)
        -- Only looks at what is under the crosshair when the crosshair is meant to react to it.
        if Values().crossReact then Core.TryQuiet("crosshair target", ReadLooked, player) end
    end,
})

local function DrawCrosshair(dl, v)
    local cx, cy = math.floor(cam.sw / 2) + 0.5, math.floor(cam.sh / 2) + 0.5
    local size, t = v.crossSize, v.crossThickness
    local color = (Visuals.CROSS_COLORS[v.crossColor] or Visuals.CROSS_COLORS[1])[2]
    local info = looked.info
    if v.crossReact and info and info.hostile and Core.time - (looked.at or -math.huge) < 0.5 then color = RED end
    local col, shadow = Theme.U32(color), Theme.U32(BLACK, 0.7)
    local style = v.crossStyle
    if style == 2 or style == 4 then
        local gap = style == 4 and math.max(3, size * 0.4) or math.max(2, size * 0.25)
        local far = gap + size
        for pass = 1, 2 do
            local c, w = pass == 1 and shadow or col, pass == 1 and t + 2 or t
            Line(dl, cx - far, cy, cx - gap, cy, c, w); Line(dl, cx + gap, cy, cx + far, cy, c, w)
            Line(dl, cx, cy - far, cx, cy - gap, c, w); Line(dl, cx, cy + gap, cx, cy + far, c, w)
        end
    end
    if style == 3 then
        Ring(dl, cx, cy, size, shadow, 32, t + 2)
        Ring(dl, cx, cy, size, col, 32, t)
    end
    if style == 1 or style == 4 then
        local dot = style == 1 and math.max(1, size / 2) or math.max(1, t)
        Disc(dl, cx, cy, dot + 1, shadow, 12)
        Disc(dl, cx, cy, dot, col, 12)
    end
end

---Called on every frame from onDraw.
function Visuals.DrawOverlay()
    local v = Values()
    local circle = aimbot.enabled and v.aimCircle
    if not (esp.enabled or circle or radar.enabled or crosshair.enabled or worldEsp.enabled or targetInfo.enabled or threat.enabled
            or compass.enabled or markers.enabled or WantsHits() or speedometer.enabled or vitalsFeature.enabled)
        or not Core.InGame() or not W.hasDrawList then return end
    if Core.cache.paused or Core.Paused() then return end      -- not over the pause menu, map or inventory
    local player = Core.Player()
    if not player then return end
    local ok, read = pcall(ReadCamera, player)
    if not (ok and read) then return end

    ImGui.SetNextWindowPos(0, 0)
    ImGui.SetNextWindowSize(cam.sw, cam.sh)
    ImGui.SetNextWindowBgAlpha(0)
    if ImGui.Begin("##ncm_esp", OverlayFlags()) then
        local dl = ImGui.GetWindowDrawList()
        local espNow = esp.enabled
        if espNow and v.espWhen == 2 then espNow = HasWeapon(player) elseif espNow and v.espWhen == 3 then espNow = Core.IsAiming(player) end
        if espNow then
            local t0 = clock()
            -- Only NPCs really on screen use up the limits, so the ones behind you cost nobody a box.
            local drawn, skeletons = 0, 0
            for _, entry in ipairs(tracked) do
                if drawn >= MAX_DRAWN then break end
                if entry.dist <= v.espRange and (v.espWho == 2 or entry.hostile) then
                    local npc = E.Resolve(entry.id)
                    if npc then
                        local fine, shown, bones = pcall(DrawNpc, dl, npc, entry, v, v.espSkeleton and skeletons < MAX_SKELETONS)
                        if not fine then
                            Core.LogOnce("esp: " .. tostring(shown))
                        elseif shown then
                            drawn = drawn + 1
                            if bones then skeletons = skeletons + 1 end
                        end
                    end
                end
            end
            Sample(perf.esp, clock() - t0)
        end
        if worldEsp.enabled and ImGui.ImDrawListAddLine then
            local fine, err = pcall(DrawWorld, dl, v)
            if not fine then Core.LogOnce("world esp: " .. tostring(err)) end
        end
        if targetInfo.enabled and not Core.overlayOpen then
            local fine, err = pcall(DrawTargetInfo, dl)
            if not fine then Core.LogOnce("target info: " .. tostring(err)) end
        end
        if markers.enabled and ImGui.ImDrawListAddLine then
            local fine, err = pcall(DrawMarkers, dl, v)
            if not fine then Core.LogOnce("location markers: " .. tostring(err)) end
        end
        if compass.enabled and ImGui.ImDrawListAddLine then
            local fine, err = pcall(DrawCompass, dl, v)
            if not fine then Core.LogOnce("compass: " .. tostring(err)) end
        end
        if threat.enabled then
            local fine, err = pcall(DrawThreat, dl, v)
            if not fine then Core.LogOnce("threat counter: " .. tostring(err)) end
        end
        if radar.enabled and ImGui.ImDrawListAddLine then
            local fine, err = pcall(DrawRadar, dl, v)
            if not fine then Core.LogOnce("radar: " .. tostring(err)) end
        end
        if vitalsFeature.enabled then
            local fine, err = pcall(DrawVitals, dl, v)
            if not fine then Core.LogOnce("vitals: " .. tostring(err)) end
        end
        if speedometer.enabled then
            local fine, err = pcall(DrawSpeedo, dl, v)
            if not fine then Core.LogOnce("speedometer: " .. tostring(err)) end
        end
        if WantsHits() and ImGui.ImDrawListAddLine then
            local fine, err = pcall(DrawHits, dl, v)
            if not fine then Core.LogOnce("hits: " .. tostring(err)) end
        end
        if crosshair.enabled and ImGui.ImDrawListAddLine and not (v.crossHideAds and Core.IsAiming(player)) then
            local fine, err = pcall(DrawCrosshair, dl, v)
            if not fine then Core.LogOnce("crosshair: " .. tostring(err)) end
        end
        if circle and not Core.cache.inVehicle and ImGui.ImDrawListAddCircle then
            local locked = aim.screen ~= nil
            local gx, gy = cam.sw / 2, cam.sh / 2
            if aim.gunAt and Core.time - aim.gunAt < 0.25 then gx, gy = aim.gx, aim.gy end
            ImGui.ImDrawListAddCircle(dl, gx, gy, cam.sh * v.aimArea / 100,
                Theme.U32(locked and RED or WHITE, locked and 0.8 or 0.35), 64)
        end
    end
    ImGui.End()
end

-- Chams: the game's own highlight, forced on and shown through walls ----------------------------------------

local CHAMS_SOURCE = "NightCityMenuChams"
Visuals.CHAM_STYLES = {
    { "By attitude" }, { "Hostile", "HOSTILE" }, { "Friendly", "FRIENDLY" }, { "Neutral", "NEUTRAL" }, { "Quest", "QUEST" },
    { "Item", "ITEM" }, { "Hackable", "HACKABLE" }, { "Weak spot", "WEAKSPOT" }, { "Distraction", "DISTRACTION" },
}
local chammed, chamFailures = {}, 0     -- [key] = { id, kind }

local function Highlight(npc, kind, on)
    local data = FocusForcedHighlightData.new()
    data.sourceID = Core.Player():GetEntityID()
    data.sourceName = CN(CHAMS_SOURCE)
    data.highlightType = EFocusForcedHighlightType[kind]
    pcall(function() data.outlineType = EFocusOutlineType[kind] end)
    pcall(function() data.priority = EPriority.Absolute end)
    pcall(function() data.isRevealed = true end)
    local event = ForceVisionApperanceEvent.new()
    event.forcedHighlight = data
    event.apply = on
    npc:QueueEvent(event)
end

local function ClearChams()
    for key, c in pairs(chammed) do
        local npc = E.Resolve(c.id)
        if npc then pcall(Highlight, npc, c.kind, false) end
        chammed[key] = nil
    end
end

Features.Define({
    id = "chams", page = "visuals", group = "Chams",
    name = "Chams",
    desc = "Fills nearby NPCs with the game's own highlight colour and keeps it visible through walls.",
    enable = function() chamFailures = 0 end,
    disable = ClearChams,
    session = function() chammed = {} end,
    tick = 0.5,
    update = function()
        Track()
        local v = Values()
        local style = Visuals.CHAM_STYLES[v.chamsStyle] or Visuals.CHAM_STYLES[1]
        local keep = {}
        for _, entry in ipairs(tracked) do
            if entry.dist <= v.chamsRange and (v.chamsWho == 2 or entry.hostile) then
                local kind = style[2] or (entry.hostile and "HOSTILE" or "NEUTRAL")
                keep[entry.key] = true
                local had = chammed[entry.key]
                if not had or had.kind ~= kind then
                    local npc = E.Resolve(entry.id)
                    if npc then
                        if had then pcall(Highlight, npc, had.kind, false) end
                        local ok, err = pcall(Highlight, npc, kind, true)
                        if ok then
                            chammed[entry.key], chamFailures = { id = entry.id, kind = kind }, 0
                        else
                            chamFailures = chamFailures + 1
                            Core.LogOnce("chams: " .. tostring(err))
                        end
                    end
                end
            end
        end
        for key, c in pairs(chammed) do
            if not keep[key] then
                local npc = E.Resolve(c.id)
                if npc then pcall(Highlight, npc, c.kind, false) end
                chammed[key] = nil
            end
        end
        if chamFailures >= 3 then
            chamFailures = 0
            Features.Set("chams", false, true)
            Core.Notify("Chams switched off: forcing a highlight does not work in this game version.", "error")
        end
    end,
})

-- Controls shown under each toggle ---------------------------------------------------------------------------

local function Check(label, key)
    local v = Values()
    local value, pressed = ImGui.Checkbox(label, v[key] == true)
    if pressed then v[key] = value == true; Config.Touch() end
end

local function Slider(label, key, min, max, fmt)
    local v = Values()
    ImGui.SetNextItemWidth(220)
    local value, used = ImGui.SliderInt(label, v[key], min, max, fmt)
    if used and type(value) == "number" then v[key] = value; Config.Touch() end
end

local function Combo(label, key, items)
    local v = Values()
    ImGui.SetNextItemWidth(220)
    local index, changed = ImGui.Combo(label, (v[key] or 1) - 1, items, #items)
    if changed and type(index) == "number" then v[key] = index + 1; Config.Touch() end
end

local function Cost(...)
    local parts = {}
    for _, m in ipairs({ ... }) do
        if m.avg then parts[#parts + 1] = string.format("%s %.2f ms (worst %.2f)", m.label, m.avg, m.max) end
    end
    if #parts > 0 then W.Dim("Cost: " .. table.concat(parts, "  ·  ")) end
end

aimbot.draw = function()
    Combo("When##aim", "aimMode", { "While aiming down sights", "Whenever a weapon is out" })
    Combo("Aim at##aim", "aimPart", AIM_PARTS)
    Combo("Prefer##aim", "aimPriority", { "Nearest the crosshair", "Nearest to you", "Lowest health" })
    Slider("Circle##aim", "aimArea", 3, 50, "%d%% of screen height")
    Slider("Range##aim", "aimRange", 10, 150, "%d m")
    Slider("Smoothing##aim", "aimSmooth", 0, 95, "%d%%")
    Check("Only enemies in sight##aim", "aimVisible")
    Check("Show the circle##aim", "aimCircle")
    Check("Turn the way the game does##aim", "aimNative")
    if aim.native == false and Values().aimNative ~= false then
        W.Dim("Not active: this needs the mod's script file (r6\\scripts\\NightCityMenu) and a game restart. Until then the camera is turned, and the gun can sit a little off the sights.")
    end
    W.Help("Only NPCs hostile to you are targeted. Smoothing 0 snaps straight onto the target; higher values glide. Pair it with No spread / recoil on the Combat page.")
    Cost(perf.aim, perf.track)
end

esp.draw = function()
    Combo("Show##esp", "espWho", { "Enemies only", "Everyone" })
    Slider("Range##esp", "espRange", 10, 150, "%d m")
    -- Two to a row, so nothing is cut off in a narrow card or at a large text size.
    local half = math.max(120, (ImGui.GetContentRegionAvail() or 240) * 0.5)
    for i, c in ipairs({ { "Boxes##esp", "espBoxes" }, { "Skeletons##esp", "espSkeleton" }, { "Head dot##esp", "espHead" },
                         { "Names##esp", "espNames" }, { "Distance##esp", "espDistance" }, { "Health bars##esp", "espHealth" },
                         { "Snaplines##esp", "espLines" }, { "Off-screen arrows##esp", "espArrows" } }) do
        if i % 2 == 0 then ImGui.SameLine(half) end
        Check(c[1], c[2])
    end
    Combo("When##esp", "espWhen", { "Always", "With a weapon out", "While aiming down sights" })
    Combo("Box style##esp", "espBoxStyle", { "Full box", "Corners only" })
    Check("Colour by line of sight##esp", "espSight")
    Check("Fade with distance##esp", "espFade")
    W.Help("With colour by line of sight, enemies you cannot see from where you stand are orange instead of red.")
    W.Help(string.format("Enemies are red, everyone else blue. The nearest %d NPCs on screen are drawn, and the nearest %d of them get a skeleton.", MAX_DRAWN, MAX_SKELETONS))
    Cost(perf.esp, perf.track)
    W.Help("Cost is per frame for ESP and the aimbot, and per scan (four a second) for the NPC scan. A frame at 60 FPS has 16.7 ms. Skeletons cost the most: switch them off first if this is high.")
end

worldEsp.draw = function()
    Check("Loot containers##world", "worldContainers")
    Check("Items on the ground##world", "worldItems")
    Check("Vehicles##world", "worldVehicles")
    Check("Also empty containers##world", "worldEmpty")
    Slider("Range##world", "worldRange", 10, 100, "%d m")
    W.Help(string.format("Containers are yellow, items green, vehicles violet and anything a quest needs orange. The nearest %d are marked.", MAX_WORLD))
end

breakReminder.draw = function()
    Slider("Every##breaks", "breakMinutes", 10, 240, "%d min")
    if breaks.since then W.Dim("Playing for " .. Visuals.Duration(Core.time - breaks.since)) end
end

vitalsFeature.draw = function()
    Check("Red screen edge at low health##vitals", "vitalsWarn")
    if Values().vitalsWarn then Slider("Below##vitals", "vitalsWarnAt", 5, 90, "%d%% health") end
end

speedometer.draw = function()
    local labels = {}
    for i, u in ipairs(Visuals.SPEED_UNITS) do labels[i] = u[1] end
    Combo("Unit##speedo", "speedoUnit", labels)
end

combatStats.draw = function()
    local s = hits.stats
    W.KeyValue("Hits", tostring(s.hits))
    W.KeyValue("Damage", Visuals.Short(s.damage))
    W.KeyValue("Kills", tostring(s.kills))
    W.KeyValue("Best hit", Visuals.Short(s.best))
    if W.Button("Reset##combatstats") then Visuals.ResetStats() end
    W.Help("Damage is what your hits were worth before the target's armour, and includes the menu's own damage multipliers. Counting starts when one of the three Hits toggles is on.")
end

compass.draw = function()
    Check("Show the tracked quest objective##compass", "compassQuest")
    Check("Show the map pin##compass", "compassPin")
    Check("Show saved locations##compass", "compassLocations")
    W.Help("The quest marker is yellow, the map pin orange, saved locations green. North is red. A marker at the end of the strip is behind you on that side; turn towards it and its name and distance appear. Saved locations use the range set under Location markers.")
end

markers.draw = function()
    Slider("Range##markers", "markerRange", 50, 5000, "%d m")
    Check("Also mark the tracked quest objective##markers", "markerQuest")
    Check("Also mark the map pin##markers", "markerPin")
    W.Help("Save locations on the Teleport page. The nearest 30 within range are marked.")
end

threat.draw = function()
    Slider("Range##threat", "threatRange", 10, 150, "%d m")
    W.Help("Counts NPCs that are hostile to you right now. Nothing is shown while there are none.")
end

radar.draw = function()
    Combo("Show##radar", "radarWho", { "Enemies only", "Everyone" })
    Slider("Range##radar", "radarRange", 10, 200, "%d m")
    Slider("Size##radar", "radarSize", 100, 400, "%d px")
    Combo("Corner##radar", "radarCorner", Visuals.RADAR_CORNERS)
    Check("Show World ESP finds##radar", "radarLoot")
    Check("Show quest objective, map pin and beacon##radar", "radarWaypoints")
    Check("North at the top##radar", "radarNorthUp")
    W.Help("You are the arrow in the middle and up is the way you look. Enemies are red, everyone else blue; a tick above or below a dot means they are on another floor.")
end

crosshair.draw = function()
    Combo("Shape##cross", "crossStyle", Visuals.CROSS_STYLES)
    local labels = {}
    for i, c in ipairs(Visuals.CROSS_COLORS) do labels[i] = c[1] end
    Combo("Colour##cross", "crossColor", labels)
    Slider("Size##cross", "crossSize", 1, 60, "%d px")
    Slider("Thickness##cross", "crossThickness", 1, 6, "%d px")
    Check("Hide while aiming down sights##cross", "crossHideAds")
    Check("Turn red over an enemy##cross", "crossReact")
    W.Help("Hidden with the rest of the overlay while the game is paused or in a menu.")
end

-- Overlay layout: where each overlay sits ------------------------------------------------------------------------

Visuals.LAYOUT = {
    { "Compass", "Compass", 50, 3 }, { "Threat", "Threat counter", 50, 8.5 }, { "Vitals", "Vitals", 1.5, 46 },
    { "Feed", "Kill feed", 98, 32 }, { "Speedo", "Speedometer", 50, 86 }, { "Stats", "Combat statistics", 50, 93 },
}

function Visuals.ResetLayout()
    local v = Values()
    for _, row in ipairs(Visuals.LAYOUT) do
        v["pos" .. row[1] .. "X"], v["pos" .. row[1] .. "Y"] = row[3], row[4]
    end
    Config.Touch()
end

---Drawn under the page's toggles.
function Visuals.DrawActions()
    W.Section("Overlay layout", "where each overlay sits, in % of the screen")
    local v = Values()
    for _, row in ipairs(Visuals.LAYOUT) do
        ImGui.PushID("layout" .. row[1])
        ImGui.AlignTextToFramePadding()
        ImGui.Text(row[2])
        ImGui.SameLine(170)
        for _, axis in ipairs({ "X", "Y" }) do
            local key = "pos" .. row[1] .. axis
            ImGui.SetNextItemWidth(150)
            local value, used = ImGui.SliderFloat("##" .. axis, v[key], 0, 100, (axis == "X" and "across %.1f%%" or "down %.1f%%"))
            if used and type(value) == "number" then v[key] = value; Config.Touch() end
            if axis == "X" then ImGui.SameLine() end
        end
        ImGui.PopID()
    end
    if W.Button("Reset layout") then Visuals.ResetLayout() end
    W.Help("Move an overlay that covers part of the game's own HUD. The radar has its own corner setting; target info stays by the crosshair.")
end

Features.byId.chams.draw = function()
    local labels = {}
    for i, s in ipairs(Visuals.CHAM_STYLES) do labels[i] = s[1] end
    Combo("Colour##chams", "chamsStyle", labels)
    Combo("Show##chams", "chamsWho", { "Enemies only", "Everyone" })
    Slider("Range##chams", "chamsRange", 10, 100, "%d m")
    W.Help("The colours are the game's own highlight kinds. By attitude uses the hostile colour for enemies and the neutral one for everyone else.")
end

return Visuals
