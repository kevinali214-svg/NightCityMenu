-- Night City Menu :: NPC Control page
-- Pick an NPC (the one under your crosshair, or one you spawned) and tell it what to do, or act on
-- everyone around you. The target is remembered by ID and looked up again for every action, and the
-- actions themselves run on the game's update step, not while the overlay is being drawn.

local ImGui = require("modules/gui")
local Core = require("modules/core")
local Config = require("modules/config")
local Theme = require("modules/theme")
local W = require("modules/widgets")
local E = require("modules/entities")

local Peds = {
    target = nil,     -- { id, label }
    info = nil,       -- details of the locked target, refreshed a few times per second
    looking = nil,    -- { id, label } of whatever is under the crosshair
}

-- Target -----------------------------------------------------------------------------------------------

---The name shown for an entity, and its record (the record's short name stands in for a missing name).
local function NameOf(ent)
    local record = ""
    pcall(function() record = tostring(ent:GetRecordID().value or "") end)
    local name = Core.DisplayName(ent)
    if not name then name = record ~= "" and (record:gsub("^[%w_]+%.", "")) or "?" end
    return name, record
end

local function Describe(ent)
    local d = { npc = E.IsNPC(ent), vehicle = E.IsVehicle(ent), name = "?", record = "", health = nil, distance = nil, attitude = "" }
    d.name, d.record = NameOf(ent)
    pcall(function()
        d.health = Game.GetStatPoolsSystem():GetStatPoolValue(ent:GetEntityID(), gamedataStatPoolType.Health, true)
    end)
    local player = Core.Player()
    if player then
        pcall(function() d.distance = Core.Distance(ent:GetWorldPosition(), player:GetWorldPosition()) end)
        if d.npc then
            pcall(function()
                local a = string.lower(tostring(ent:GetAttitudeAgent():GetAttitudeTowards(player:GetAttitudeAgent()).value))
                d.attitude = a:find("friendly", 1, true) and "friendly" or (a:find("hostile", 1, true) and "hostile" or (a:find("neutral", 1, true) and "neutral" or ""))
            end)
        end
    end
    d.ours = E.EntryFor(ent) ~= nil
    d.frozen = E.IsFrozen(ent)
    d.invulnerable = E.IsInvulnerable(ent)
    return d
end

function Peds.Lock(id, label)
    Peds.target = { id = id, label = label or "target" }
    Peds.info = nil
    Core.timers.peds = nil      -- read the new target straight away instead of showing "not in the world"
end

function Peds.Unlock()
    Peds.target, Peds.info = nil, nil
end

-- A target from the last save is stale: the game hands its ID out again, and an action would hit
-- whatever has it now. The entities module forgets frozen / invulnerable marks at the same moment.
Core.OnSessionStart(function()
    Peds.Unlock()
    Peds.looking = nil
end)

---Locks whatever is under the crosshair (hotkey and button).
function Peds.LockLookedAt()
    local ent = E.LookedAt()
    if not ent then Core.Notify("Nothing targetable under the crosshair.", "info") return false end
    local ok, id = pcall(function() return ent:GetEntityID() end)
    if not ok or not id then return false end
    local name = NameOf(ent)
    Peds.Lock(id, name)
    Core.Notify("Target: " .. name, "info")
    return true
end

---Refreshes what is under the crosshair and the locked target's details. A few times per second.
---Only the locked target is read in full; the one under the crosshair needs just its name.
function Peds.Update()
    -- Only needed while the page can be seen.
    if not Core.overlayOpen or Config.data.settings.lastPage ~= "peds" then return end
    Core.Every("peds", 0.25, function()
        Peds.looking = nil
        local ent = E.LookedAt()
        if ent then
            local ok, id = pcall(function() return ent:GetEntityID() end)
            if ok and id then
                Peds.looking = { id = id, label = (NameOf(ent)) }
            end
        end
        if Peds.target then
            local locked = E.Resolve(Peds.target.id)
            Peds.info = locked and Describe(locked) or nil
        end
    end)
end

-- Actions ----------------------------------------------------------------------------------------------

---Runs fn(entity) on the locked target on the next update. `kind` limits it to "npc" or "vehicle".
function Peds.Do(label, fn, kind)
    local target = Peds.target
    if not target then Core.Notify("Lock a target first.", "warn") return end
    Core.Defer(label, function()
        local ent = E.Resolve(target.id)
        if not ent then
            Core.Notify(target.label .. " is gone or too far away.", "warn")
            return
        end
        if kind == "npc" and not E.IsNPC(ent) then Core.Notify("That only works on NPCs.", "warn") return end
        if kind == "vehicle" and not E.IsVehicle(ent) then Core.Notify("That only works on vehicles.", "warn") return end
        if fn(ent) ~= false then Core.Notify(label .. ": " .. target.label) end
    end)
end

---Runs fn(npc) on every NPC within the chosen radius, on the next update.
function Peds.DoNearby(label, fn, filter)
    Core.Defer(label, function()
        local radius = Core.Clamp(math.floor(tonumber(Config.data.values.pedRadius) or 15), 3, 60)
        local n = 0
        for _, npc in ipairs(E.NPCsAround(radius, 40)) do
            if not filter or filter(npc) then
                -- Counted like Peds.Do: an action that answers false did not happen.
                local ok, done = pcall(fn, npc)
                if ok and done ~= false then n = n + 1 end
            end
        end
        Core.Notify(string.format("%s: %d NPC(s) within %d m", label, n, radius), n > 0 and "ok" or "info")
    end)
end

function Peds.KillTarget() Peds.Do("Killed", E.Kill, "npc") end

function Peds.ToggleFreezeTarget()
    Peds.Do("Freeze toggled", function(npc) return E.SetFrozen(npc, not E.IsFrozen(npc)) end, "npc")
end

---Brings every companion / NPC spawned by the menu to the player.
function Peds.BringSpawned()
    Core.Defer("Bring", function()
        local n = 0
        for _, e in ipairs(E.list) do
            if e.kind == "npc" then
                local npc = E.Resolve(e.id)
                if npc then
                    local ok, done = pcall(E.BringToPlayer, npc)
                    if ok and done ~= false then n = n + 1 end
                end
            end
        end
        Core.Notify(string.format("Brought %d spawned NPC(s) to you.", n), n > 0 and "ok" or "info")
    end)
end

---Despawns the locked target on the next update, if it is one the menu spawned.
local function DespawnTarget()
    local target = Peds.target
    if not target then return end
    Core.Defer("Despawn", function()
        local ent = E.Resolve(target.id)
        local entry = ent and E.EntryFor(ent)
        if not entry then Core.Notify(target.label .. " is gone or too far away.", "warn") return end
        if E.Despawn(entry) then
            Core.Notify("Despawned " .. tostring(entry.label), "info")
            if Peds.target == target then Peds.Unlock() end
        end
    end)
end

-- Drawing ----------------------------------------------------------------------------------------------

local function Row(buttons, width)
    for i, b in ipairs(buttons) do
        if i > 1 then ImGui.SameLine() end
        local pressed
        if b.primary then pressed = W.Primary(b[1], width) else pressed = W.Button(b[1], width) end
        if pressed then b[2]() end
        if b.tip then W.Tooltip(b.tip) end
    end
end

local function DrawTarget()
    local p = Theme.current
    W.Section("Target")
    local look = Peds.looking
    if look then
        Theme.Text(p.text, "Looking at: " .. look.label)
        ImGui.SameLine()
        if W.Primary("Lock##look") then Peds.Lock(look.id, look.label) end
    else
        W.Dim("Looking at: nothing. Close the overlay, aim at an NPC or vehicle, and use the \"Lock target\" hotkey - or lock one from the Spawner's list.")
    end

    local t, d = Peds.target, Peds.info
    if not t then
        W.Dim("No target locked.")
        return nil
    end
    ImGui.Dummy(0, 2)
    Theme.Text(p.accent, "Locked: " .. t.label)
    ImGui.SameLine()
    if ImGui.SmallButton("Unlock") then Peds.Unlock() return nil end
    if not d then
        Theme.Text(p.danger, "Not in the world right now (dead and removed, despawned, or too far away).")
        return nil
    end
    local bits = {}
    if d.distance then bits[#bits + 1] = string.format("%.0f m", d.distance) end
    if d.health then bits[#bits + 1] = string.format("health %.0f%%", d.health) end
    if d.attitude ~= "" then bits[#bits + 1] = d.attitude end
    if d.ours then bits[#bits + 1] = "spawned by menu" end
    if d.frozen then bits[#bits + 1] = "frozen" end
    if d.invulnerable then bits[#bits + 1] = "invulnerable" end
    W.Dim(table.concat(bits, "  |  "))
    if d.record ~= "" then W.Dim(d.record) end
    return d
end

local function DrawNpcActions(d, now)
    W.Section("Relationship")
    Row({
        { "Companion", function() Peds.Do("Now a companion", E.MakeCompanion, "npc") end, primary = true, tip = "Follows you and fights on your side." },
        { "Friendly", function() Peds.Do("Friendly", function(n) return E.SetAttitude(n, "friendly") end, "npc") end },
        { "Neutral", function() Peds.Do("Neutral", function(n) return E.SetAttitude(n, "neutral") end, "npc") end },
        { "Hostile", function() Peds.Do("Hostile", function(n) return E.SetAttitude(n, "hostile") end, "npc") end, tip = "Turns on you." },
    }, 104)

    W.Section("Orders")
    Row({
        { "Bring here", function() Peds.Do("Brought here", E.BringToPlayer, "npc") end, primary = true, tip = "Teleports them next to you." },
        { "Walk to me", function() Peds.Do("Walking to you", function(n) return E.MoveToPlayer(n, "Walk") end, "npc") end },
        { "Run to me", function() Peds.Do("Running to you", function(n) return E.MoveToPlayer(n, "Sprint") end, "npc") end },
    }, 104)
    Row({
        { "Follow me", function() Peds.Do("Following you", E.FollowPlayer, "npc") end },
        { "Hold 30 s", function() Peds.Do("Holding position", function(n) return E.HoldPosition(n, 30) end, "npc") end },
        { "Go to them", function()
            Peds.Do("Teleported to", function(n)
                local pos = n:GetWorldPosition()
                -- Required here: the teleport page is not needed until this is pressed. No label, so the
                -- toast is the one naming the target, not a second "Teleported: target".
                local Teleport = require("modules/pages/teleport")
                return Teleport.To({ x = pos.x + 1, y = pos.y + 1, z = pos.z + 0.3, yaw = Core.cache.yaw })
            end)
        end, tip = "Teleports you next to them." },
    }, 104)

    W.Section("State")
    Row({
        { d.frozen and "Unfreeze" or "Freeze", Peds.ToggleFreezeTarget, tip = "Stops them in place until unfrozen." },
        { d.invulnerable and "Make mortal" or "Invulnerable", function()
            Peds.Do("Invulnerability toggled", function(n) return E.SetInvulnerable(n, not E.IsInvulnerable(n)) end, "npc")
        end },
    }, 104)
    ImGui.SameLine()
    if W.Confirm("killtarget", "Kill", now, 104) then Peds.KillTarget() end
    if d.ours then
        ImGui.SameLine()
        if W.Confirm("despawntarget", "Despawn", now, 104) then DespawnTarget() end
    end
end

local function DrawVehicleActions(d, now)
    W.Section("Vehicle")
    Row({
        { "Get in", function() Peds.Do("Getting in", E.EnterVehicle, "vehicle") end, primary = true },
        { "Unlock doors", function() Peds.Do("Unlocked", E.UnlockVehicle, "vehicle") end },
        { "Repair", function() Peds.Do("Repaired", function(v) v.vehicleComponent:RepairVehicle() end, "vehicle") end },
        { d.invulnerable and "Make fragile" or "Invulnerable", function()
            Peds.Do("Invulnerability toggled", function(v) return E.SetInvulnerable(v, not E.IsInvulnerable(v)) end, "vehicle")
        end },
    }, 120)
    if d.ours then
        ImGui.SameLine()
        if W.Confirm("despawnveh", "Despawn", now, 104) then DespawnTarget() end
    end
end

local function DrawNearby(now)
    local v = Config.data.values
    W.Section("Everyone nearby", "up to 40 NPCs around you")
    ImGui.SetNextItemWidth(220)
    local r, used = ImGui.SliderInt("Radius (m)##pedradius", Core.Clamp(math.floor(tonumber(v.pedRadius) or 15), 3, 60), 3, 60)
    if used then v.pedRadius = r; Config.Touch() end
    Row({
        { "Freeze", function() Peds.DoNearby("Frozen", function(n) E.SetFrozen(n, true) end) end },
        { "Unfreeze", function() Peds.DoNearby("Unfrozen", function(n) E.SetFrozen(n, false) end) end },
        { "Make friendly", function() Peds.DoNearby("Made friendly", function(n) E.SetAttitude(n, "friendly") end) end },
        { "Calm hostiles", function() Peds.DoNearby("Calmed", function(n) E.SetAttitude(n, "neutral") end, E.IsHostile) end,
          tip = "Only NPCs that are hostile to you become neutral." },
    }, 112)
    if W.Confirm("killhostiles", "Kill hostiles", now, 112) then Peds.DoNearby("Killed", E.Kill, E.IsHostile) end
    ImGui.SameLine()
    if W.Button("Bring my spawns", 130) then Peds.BringSpawned() end
    W.Tooltip("Teleports every NPC spawned by this menu to you.")
    W.Wrapped("Careful with quest characters: freezing or turning story NPCs hostile can stall a mission until you undo it or reload.")
end

function Peds.Draw(now)
    if not Core.InGame() then
        W.Section("NPC Control")
        W.Dim("Load a save to control NPCs.")
        return
    end
    local d = DrawTarget()
    if d then
        if d.npc then DrawNpcActions(d, now)
        elseif d.vehicle then DrawVehicleActions(d, now) end
    end
    DrawNearby(now)
end

return Peds
