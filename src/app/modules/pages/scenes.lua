-- Night City Menu :: Scenes page (adult content)
-- Plays one of the game's own two-person intimate scenes on two NPCs you pick. The animations and
-- the device that plays them come from Appearance Menu Mod's archive, so that mod is required.
-- Actors are remembered by ID and looked up again for every action; child NPCs are always refused.

local ImGui = require("modules/gui")
local Core = require("modules/core")
local Config = require("modules/config")
local W = require("modules/widgets")
local E = require("modules/entities")

local Scenes = {
    scene = 1,
    part = { 1, 2 },            -- index into the scene's part list, per actor
    actor = { nil, nil },       -- entity IDs
    name = { "-", "-" },
    device = { nil, nil },      -- entity IDs of the two animation devices
    playing = false,
    pending = nil,              -- { at, tries } while the devices are appearing
    note = "Pick two NPCs to begin.",
}

local DEVICE = "base\\amm_workspots\\entity\\workspot_anim.ent"
local COMPONENT = "amm_workspot_custom_base"

-- Scene animations as Appearance Menu Mod names them: "<scene>_anim_sn<part>". Which two parts
-- belong together differs per scene, so both can be stepped while the scene plays.
Scenes.LIST = {
    { "sex_01_5s_f", { 1, 5, 11 } },  { "sex_02_5s_f", { 5, 10 } },     { "sex_02_5s_m", { 1, 5 } },
    { "sex_03_5s_f", { 1, 5, 11 } },  { "sex_03_5s_m", { 1, 5 } },      { "sex_04_5s_m", { 1, 5, 11 } },
    { "sex_05_5s_f", { 5, 9 } },      { "sex_05_5s_m", { 1, 5 } },      { "sex_06_5s_m", { 1, 5 } },
    { "sex_07_5s_m", { 1, 5 } },      { "sex_08_5s_f", { 5, 11 } },     { "sex_08_5s_m", { 1, 5 } },
    { "sex_09_2s_m", { 1, 5 } },      { "sex_10_2s_m", { 1, 5 } },      { "sex_11_2s_f", { 1, 5, 11 } },
    { "sex_11_2s_m", { 1, 5 } },      { "sex_12_2s_f", { 1, 5, 11 } },  { "sex_12_2s_m", { 1, 5 } },
    { "sex_13_2s_f", { 1, 5, 11 } },  { "sex_13_2s_m", { 1, 5 } },      { "sex_14_2s_f", { 1, 5 } },
    { "sex_14_2s_m", { 1, 5 } },      { "sex_15_2s_f", { 5, 10 } },     { "sex_15_2s_m", { 1, 5 } },
    { "sex_16_2s_f", { 1, 5, 11 } },
    { "rid__cinema_sex__03_and_04__v02", { 1, 3 } }, { "rid__cinema_sex__05__v02", { 1, 3 } },
    { "rid__cinema_sex__06__v02", { 1, 3 } },
}
local LIST = Scenes.LIST
local MAX_COMBOS = 30
local CHILD_WORDS = { "child", "kid", "boy", "girl", "teen", "baby" }

-- Devices that were asked for but had not appeared yet when the scene ended. The spawner can only
-- remove a device it can see, so each is removed as soon as it shows up, or forgotten after a while.
local LEFTOVER_WAIT = 10
local leftover = {}             -- { id, till }

local function Say(text, kind)
    Scenes.note = text
    Core.Log(kind == "warn" and "warn" or "info", "Scenes: " .. text)
end

---The spawner Appearance Menu Mod's requirements provide, or nil.
local function Spawner()
    -- Read as a plain global: the sandbox has no _G, and a missing class must simply give nil.
    local ok, s = pcall(function() return exEntitySpawner end)
    local t = type(s)
    if ok and (t == "table" or t == "userdata") then return s end
    return nil
end

function Scenes.Available() return Spawner() ~= nil end

---Adults only. Three independent checks; any one of them refuses the NPC.
function Scenes.IsAdult(ent)
    if ent == nil then return false end
    local child = false
    pcall(function() if ent:IsCharacterChildren() == true then child = true end end)
    -- Each name is read on its own, so one failed lookup cannot hide the other.
    local texts = {}
    pcall(function()
        local rid = ent:GetRecordID()
        if type(rid) == "string" then texts[#texts + 1] = rid end
        texts[#texts + 1] = tostring(TDBID.ToStringDEBUG(rid) or "")
    end)
    pcall(function() texts[#texts + 1] = tostring(ent:GetCurrentAppearanceName().value or "") end)
    for _, text in ipairs(texts) do
        local lower = text:lower()
        for _, word in ipairs(CHILD_WORDS) do
            if lower:find(word, 1, true) then child = true end
        end
    end
    if child then return false end
    -- The scene animations exist for the average adult bodies only; other bodies are refused too.
    local adultBody = false
    pcall(function()
        if ent:FindComponentByName("fx_woman_base") or ent:FindComponentByName("fx_man_base") then adultBody = true end
    end)
    return adultBody
end

---Makes an NPC actor A (slot 1) or B (slot 2).
function Scenes.SetActor(slot, ent)
    if not ent or not E.IsNPC(ent) then Say("Look at an NPC first.", "warn") return false end
    if not Scenes.IsAdult(ent) then Say("That NPC cannot be used (adult average bodies only).", "warn") return false end
    local id = ent:GetEntityID()
    local other = Scenes.actor[3 - slot]
    if other and E.Key(other) == E.Key(id) then Say("Pick two different NPCs.", "warn") return false end
    if Scenes.playing or Scenes.pending then Scenes.Stop(true) end
    Scenes.actor[slot] = id
    local name = Core.DisplayName(ent) or "NPC"
    Scenes.name[slot] = name
    Say(string.format("Actor %s: %s", slot == 1 and "A" or "B", name))
    return true
end

function Scenes.Pick(slot) return Scenes.SetActor(slot, E.LookedAt()) end

local function Current() return LIST[Scenes.scene] or LIST[1] end

---The part number (as in the animation name) an actor plays in the current scene.
local function PartNumber(slot)
    local parts = Current()[2]
    return parts[((Scenes.part[slot] - 1) % #parts) + 1]
end

---The animation an actor plays in the current scene.
function Scenes.AnimName(slot)
    return string.format("%s_anim_sn%d", Current()[1], PartNumber(slot))
end

local function Despawn(slot)
    local id = Scenes.device[slot]
    Scenes.device[slot] = nil
    local spawner = Spawner()
    if id == nil or not spawner then return end
    local dev = E.Resolve(id)
    if dev then
        pcall(function() spawner.Despawn(dev) end)
    else
        -- Stopped while the device was still appearing: without this it would stay in the world.
        leftover[#leftover + 1] = { id = id, till = Core.time + LEFTOVER_WAIT }
    end
end

local function RemoveLeftovers()
    local spawner = Spawner()
    for i = #leftover, 1, -1 do
        local l = leftover[i]
        local dev = spawner and E.Resolve(l.id)
        if dev then pcall(function() spawner.Despawn(dev) end) end
        if dev or not spawner or Core.time > l.till then table.remove(leftover, i) end
    end
end
Scenes.RemoveLeftovers = RemoveLeftovers     -- also run once when this build unloads (init.lua)

---Ends the scene: both actors leave their animation and the two devices are removed.
function Scenes.Stop(quiet)
    for slot = 1, 2 do
        local npc = E.Resolve(Scenes.actor[slot])
        if npc then pcall(function() Game.GetWorkspotSystem():StopInDevice(npc) end) end
        Despawn(slot)
    end
    local was = Scenes.playing or Scenes.pending ~= nil
    Scenes.playing, Scenes.pending = false, nil
    if not quiet and was then Say("Stopped.") end
end

local function SendActors()
    local workspots = Game.GetWorkspotSystem()
    for slot = 1, 2 do
        local npc, dev = E.Resolve(Scenes.actor[slot]), E.Resolve(Scenes.device[slot])
        if not npc or not dev then
            Scenes.Stop(true)
            Say("An actor or its device is gone; stopped.", "warn")
            return false
        end
        workspots:PlayInDeviceSimple(dev, npc, false, COMPONENT, nil, nil, 0, 1, nil)
        workspots:SendJumpToAnimEnt(npc, Scenes.AnimName(slot), true)
    end
    return true
end

-- Sends each actor to their part of the current scene. Used at the start and after every change.
-- A refused call ends the scene, so no actor is left half way into it.
local function Play()
    local ok, sent = pcall(SendActors)
    if not ok then
        Scenes.Stop(true)
        Say("The game refused the animation: " .. tostring(sent), "warn")
        return false
    end
    if not sent then return false end
    Scenes.playing = true
    Say(string.format("Playing  A: %s   B: %s", Scenes.AnimName(1), Scenes.AnimName(2)))
    return true
end

function Scenes.Start()
    local spawner = Spawner()
    if not spawner then Say("Needs Appearance Menu Mod (not found).", "warn") return false end
    local a, b = E.Resolve(Scenes.actor[1]), E.Resolve(Scenes.actor[2])
    if not a or not b then Say("Pick actor A and actor B first (one of them may have despawned).", "warn") return false end
    if not Scenes.IsAdult(a) or not Scenes.IsAdult(b) then Say("One of the actors cannot be used.", "warn") return false end
    Scenes.Stop(true)

    -- Both devices share one spot and facing: the parts of a scene are made around one origin.
    local ok, err = pcall(function()
        local pos = a:GetWorldPosition()
        local yaw = a:GetWorldOrientation():ToEulerAngles().yaw
        for slot = 1, 2 do
            local transform = a:GetWorldTransform()
            transform:SetPosition(pos)
            transform:SetOrientationEuler(EulerAngles.new(0, 0, yaw))
            Scenes.device[slot] = spawner.Spawn(DEVICE, transform, "")
        end
        pcall(function() Game.GetTeleportationFacility():Teleport(b, pos, EulerAngles.new(0, 0, yaw)) end)
    end)
    if not ok then
        -- A device that was already asked for is removed again.
        Scenes.Stop(true)
        Say("Could not place the animation devices: " .. tostring(err), "warn")
        return false
    end
    Scenes.pending = { at = Core.time + 0.1, tries = 0 }
    Say("Starting...")
    return true
end

function Scenes.Toggle()
    if Scenes.playing or Scenes.pending then Scenes.Stop() return false end
    return Scenes.Start()
end

function Scenes.StepScene(by)
    Scenes.scene = ((Scenes.scene - 1 + by) % #LIST) + 1
    Scenes.part = { 1, 2 }
    if Scenes.playing then Play() else Say("Scene: " .. Current()[1]) end
end

function Scenes.StepPart(slot)
    Scenes.part[slot] = (Scenes.part[slot] % #Current()[2]) + 1
    if Scenes.playing then Play() else Say(string.format("Actor %s part: %s", slot == 1 and "A" or "B", Scenes.AnimName(slot))) end
end

---A scene picked at random, never the one already showing.
function Scenes.Random(roll)
    if #LIST < 2 then return end
    local step = 1 + math.floor((roll or math.random()) * (#LIST - 1)) % (#LIST - 1)
    Scenes.StepScene(step)
end

-- Saved combinations: a scene and the two parts that turned out to belong together ----------------------------

---Remembers the scene and parts showing now. Saving the same combination twice keeps one.
function Scenes.SaveCombo()
    local list = Config.data.sceneCombos
    local scene, a, b = Current()[1], PartNumber(1), PartNumber(2)
    for _, c in ipairs(list) do
        -- Entries are not checked when the config loads; a hand-edited one must not break saving.
        if type(c) == "table" and c.scene == scene and c.a == a and c.b == b then Say("That combination is already saved.") return false end
    end
    if #list >= MAX_COMBOS then Say("The list is full: delete a combination first.", "warn") return false end
    list[#list + 1] = { name = string.format("%s  (A %d, B %d)", scene, a, b), scene = scene, a = a, b = b }
    Config.Touch()
    Say("Combination saved.")
    return true
end

---Shows a saved combination, and plays it straight away when a scene is running.
function Scenes.ApplyCombo(index)
    local c = Config.data.sceneCombos[index]
    if type(c) ~= "table" then return false end
    for i, scene in ipairs(LIST) do
        if scene[1] == c.scene then
            local ia, ib
            for j, part in ipairs(scene[2]) do
                if part == c.a then ia = j end
                if part == c.b then ib = j end
            end
            if ia and ib then
                Scenes.scene, Scenes.part = i, { ia, ib }
                if Scenes.playing then Play() else Say("Combination: " .. tostring(c.name)) end
                return true
            end
        end
    end
    Say("That combination no longer matches the scene list.", "warn")
    return false
end

function Scenes.DeleteCombo(index)
    if Config.data.sceneCombos[index] == nil then return false end
    table.remove(Config.data.sceneCombos, index)
    Config.Touch()
    return true
end

-- The list is drawn on every frame; looking every NPC up again that often is not needed.
local spawnedCache = { at = -math.huge, list = {} }

---Entries (`E.list`) of NPCs the Spawner made that are in the world right now, at most 12.
---Entries only: handles are looked up again when one is used.
function Scenes.SpawnedActors()
    if Core.time - spawnedCache.at < 0.5 then return spawnedCache.list end
    local list = {}
    for _, e in ipairs(E.list) do
        if #list >= 12 then break end
        if e.kind == "npc" and E.Resolve(e.id) then list[#list + 1] = e end
    end
    spawnedCache.at, spawnedCache.list = Core.time, list
    return list
end

function Scenes.Swap()
    local again = Scenes.playing or Scenes.pending ~= nil
    Scenes.Stop(true)
    Scenes.actor[1], Scenes.actor[2] = Scenes.actor[2], Scenes.actor[1]
    Scenes.name[1], Scenes.name[2] = Scenes.name[2], Scenes.name[1]
    if again then Scenes.Start() else Say("Actors swapped.") end
end

---Called on every game update: waits for the devices, and ends the scene when an actor is gone.
function Scenes.Update()
    if #leftover > 0 then RemoveLeftovers() end
    local p = Scenes.pending
    if p and Core.time >= p.at then
        p.at, p.tries = Core.time + 0.1, p.tries + 1
        if E.Resolve(Scenes.device[1]) and E.Resolve(Scenes.device[2]) then
            Scenes.pending = nil
            Play()
        elseif p.tries > 30 then
            Scenes.Stop(true)
            Say("The animation device never appeared. Is Appearance Menu Mod's archive installed?", "warn")
        end
    end
    if Scenes.playing and (not E.Resolve(Scenes.actor[1]) or not E.Resolve(Scenes.actor[2])) then
        Scenes.Stop(true)
        Say("An actor despawned; stopped.", "warn")
    end
end

-- Another save is another world: nothing carries over.
Core.OnSessionStart(function()
    Scenes.Stop(true)
    leftover = {}               -- IDs from the old world mean nothing in this one
    spawnedCache.at = -math.huge
    Scenes.actor, Scenes.name = { nil, nil }, { "-", "-" }
    Scenes.note = "Pick two NPCs to begin."
end)

function Scenes.Draw()
    W.Section("Actors", "adult content")
    if not Scenes.Available() then
        W.Wrapped("This page needs Appearance Menu Mod: its archive holds the scene animations and the device that plays them.")
    end
    for slot = 1, 2 do
        local letter = slot == 1 and "A" or "B"
        W.KeyValue("Actor " .. letter, Scenes.name[slot])
        if W.Button("Pick " .. letter .. " (NPC under the crosshair)##pick" .. slot) then
            Core.Defer("scene actor", function() Scenes.Pick(slot) end)
        end
    end
    W.Help("Only NPCs with the average adult male or female body can be picked. Child NPCs are always refused.")
    local spawned = Scenes.SpawnedActors()
    if #spawned > 0 then
        W.Dim("Or use an NPC you spawned:")
        for i, e in ipairs(spawned) do
            ImGui.PushID("spawned" .. i)
            if ImGui.SmallButton("A") then local id = e.id; Core.Defer("scene actor", function() Scenes.SetActor(1, E.Resolve(id)) end) end
            ImGui.SameLine()
            if ImGui.SmallButton("B") then local id = e.id; Core.Defer("scene actor", function() Scenes.SetActor(2, E.Resolve(id)) end) end
            ImGui.SameLine()
            ImGui.Text(tostring(e.label or "NPC"))
            ImGui.PopID()
        end
    end

    W.Section("Scene", string.format("%d of %d", Scenes.scene, #LIST))
    W.KeyValue("Scene", Current()[1])
    if W.Button("< Previous##scene") then Core.Defer("scene step", function() Scenes.StepScene(-1) end) end
    ImGui.SameLine()
    if W.Button("Next >##scene") then Core.Defer("scene step", function() Scenes.StepScene(1) end) end
    ImGui.SameLine()
    if W.Button("Random##scene") then Core.Defer("scene step", function() Scenes.Random() end) end
    for slot = 1, 2 do
        W.KeyValue(slot == 1 and "A plays" or "B plays", Scenes.AnimName(slot))
        if W.Button("Next part##part" .. slot) then Core.Defer("scene part", function() Scenes.StepPart(slot) end) end
    end
    W.Help("Which two parts belong together differs per scene. If the actors do not line up, step each actor's part until they do.")

    W.Section("Saved combinations", string.format("%d of %d", #Config.data.sceneCombos, MAX_COMBOS))
    if W.Button("Save this combination") then Scenes.SaveCombo() end
    W.Help("When the two actors line up, save the scene and parts here so you can get back to them with one click.")
    local remove
    for i, c in ipairs(Config.data.sceneCombos) do
        ImGui.PushID("combo" .. i)
        if ImGui.SmallButton("Use") then local index = i; Core.Defer("scene combo", function() Scenes.ApplyCombo(index) end) end
        ImGui.SameLine()
        if ImGui.SmallButton("Delete") then remove = i end
        ImGui.SameLine()
        ImGui.Text(tostring(type(c) == "table" and c.name or "?"))
        ImGui.PopID()
    end
    if remove then Scenes.DeleteCombo(remove) end

    W.Section("Play")
    local active = Scenes.playing or Scenes.pending ~= nil
    if W.Primary(active and "Stop" or "Start", 120) then Core.Defer("scene toggle", Scenes.Toggle) end
    ImGui.SameLine()
    if W.Button("Swap actors") then Core.Defer("scene swap", Scenes.Swap) end
    W.Wrapped(Scenes.note)
    W.Help("Actor B is moved to actor A's spot. The scene only plays animations; it does not change clothing.")
end

return Scenes
