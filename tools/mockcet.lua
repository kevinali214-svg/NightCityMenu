local GLOBALS = _G    -- kept for the mock itself; app code gets no _G, as in the game
-- Mock Cyber Engine Tweaks environment for running Night City Menu outside the game.
-- Usage (from a copy of the mod folder):  luajit mockcet.lua <modDir>
local modDir = arg[1] or "."
package.path = modDir .. "/?.lua;" .. package.path

-- Profiles (environment variable NCM_PROFILE):
--   full    everything, including hot reload of good and broken builds (default)
--   bare    an older / stripped setup: no Codeware, no draw-list or newer ImGui functions, no debug library
--   narrow  a tiny window and a small screen
--   chaos   game API calls fail at random (NCM_SEED picks the sequence): nothing may escape an event
--           and ImGui must end every frame balanced
--   stress  huge databases, thousands of frames of clicking everything, spawn spam; reports timing
local PROFILE = os.getenv("NCM_PROFILE") or "full"
local SEED = tonumber(os.getenv("NCM_SEED")) or 1
local CHAOS, BARE, NARROW, STRESS = PROFILE == "chaos", PROFILE == "bare", PROFILE == "narrow", PROFILE == "stress"
-- NCM_RELEASE=1: the build is stamped as a packaged release, as the zip is. A release does not watch
-- for new builds, so the hot-reload scenarios below first check that nothing reloads by itself and
-- then ask for the reload, which is all a release user can do (CET's "Reload Mods").
local RELEASE = os.getenv("NCM_RELEASE") == "1"
math.randomseed(SEED)
local chaosOn = false          -- switched on once the mod has loaded
local CHAOS_RATE = 0.12

local errors, infos = {}, {}
EXPECT_ERRORS, EXPECTED = false, {}
local function fail(msg) table.insert(errors, msg) end
local function chaos(name)
    if chaosOn and math.random() < CHAOS_RATE then error("chaos: " .. tostring(name), 0) end
end

-- "magic" value: any field / call returns another magic, so unknown game APIs never crash -----------
local function magic(name)
    return setmetatable({}, {
        __index = function(_, k)
            if k == "value" then return name end
            if k == "hash" then return 42 end
            return magic(name .. "." .. tostring(k))
        end,
        __call = function() chaos(name) return magic(name .. "()") end,
        __tostring = function() return "<" .. name .. ">" end,
        __concat = function(a, b) return tostring(a) .. tostring(b) end,
    })
end

local function obj(fields, name)
    if CHAOS then
        for k, f in pairs(fields) do
            if type(f) == "function" then
                fields[k] = function(...) chaos((name or "obj") .. "." .. tostring(k)) return f(...) end
            end
        end
    end
    return setmetatable(fields, { __index = function(_, k) return magic((name or "obj") .. "." .. k) end })
end

-- Fake game settings system (mirrors the shape of UserSettings.json) -----------------------------------
local settingsState = { pending = false, confirms = 0, rejects = 0, restart = false, restartDialogs = 0, saves = 0 }
local function listVar(values, index) return { t = "StringList", values = values, index = index } end
local settingsVars = {
    ["/graphics/presets"] = {
        ResolutionScaling = listVar({ "Off", "DLSS", "FSR3", "XeSS" }, 0),
        DLSS = listVar({ "Auto", "Quality", "Balanced", "Performance", "Ultra Performance", "DLAA" }, 0),
        DLSS_BackendPreset = listVar({ "Legacy", "Transformer" }, 0),
        DLSS_NewSharpness = { t = "Float", value = 0.0, min = 0, max = 1 },
        DLSSFrameGen = { t = "Bool", value = false },
        FrameGeneration = (function() local v = listVar({ "Off", "DLSS", "FSR3" }, 0); v.restart = true; return v end)(),   -- as on 2.51 with GPU scheduling on
        DynamicResolutionScaling = { t = "Bool", value = false },
        TextureQuality = listVar({ "Low", "Medium", "High" }, 2),
    },
    ["/graphics/advanced"] = {
        ScreenSpaceReflectionsQuality = listVar({ "Off", "Low", "Medium", "High", "Ultra", "Psycho" }, 4),
        VolumetricFogResolution = listVar({ "Low", "Medium", "High", "Ultra" }, 3),
        Anisotropy = { t = "IntList", values = { 1, 4, 8, 16 }, index = 3 },
        ContactShadows = { t = "Bool", value = true },
        CascadedShadowsRange = listVar({ "Low", "Medium", "High" }, 2),
    },
    ["/graphics/raytracing"] = { RayTracing = { t = "Bool", value = false }, RayTracedLighting = listVar({ "Off", "Medium", "Ultra", "Psycho" }, 1) },
    ["/graphics/basic"] = { FieldOfView = { t = "Float", value = 100, min = 70, max = 120 } },
    ["/video/display"] = {
        VSync = listVar({ "UI-Settings-Video-QualitySetting-Off", "UI-Settings-Video-QualitySetting-On" }, 0),
        MaximumFPS_OnOff = { t = "Bool", value = false },
        MaximumFPS_Value = { t = "Int", value = 30, min = 30, max = 300 },
        Resolution = listVar({ "1920x1080", "3440x1440" }, 1),
        ReflexMode = listVar({ "Disabled", "Enabled", "Enabled + Boost" }, 1),
    },
    ["/gameplay/performance"] = { CrowdDensity = { t = "NameList", values = { "Low", "Medium", "High" }, index = 2 } },
}
local function fakeVar(v)
    return {
        GetType = function() return { value = v.t } end,
        GetValue = function() return v.value end,
        SetValue = function(_, x)
            if v.t == "Bool" then assert(type(x) == "boolean", "SetValue bool needs boolean") end
            if v.t == "Int" or v.t == "Float" then assert(type(x) == "number", "SetValue number needs number") end
            v.value = x; settingsState.pending = true
        end,
        GetIndex = function() return v.index end,
        SetIndex = function(_, i)
            assert(type(i) == "number" and i >= 0 and i < #v.values, "SetIndex out of range: " .. tostring(i))
            if v.restart and v.index ~= i then settingsState.restart = true end   -- like frame generation in the game
            v.index = i; settingsState.pending = true
        end,
        GetValues = function() local c = {} for i, x in ipairs(v.values) do c[i] = x end return c end,
        GetMinValue = function() return v.min end,
        GetMaxValue = function() return v.max end,
    }
end
local fakeSettings = {
    HasVar = function(_, g, n) return settingsVars[g] ~= nil and settingsVars[g][n] ~= nil end,
    GetVar = function(_, g, n) local v = settingsVars[g] and settingsVars[g][n]; assert(v, "GetVar on missing var " .. g .. "/" .. n); return fakeVar(v) end,
    NeedsConfirmation = function() return settingsState.pending end,
    ConfirmChanges = function() settingsState.pending = false; settingsState.confirms = settingsState.confirms + 1 end,
    RejectChanges = function() settingsState.pending = false; settingsState.rejects = settingsState.rejects + 1 end,
    NeedsRestartToApply = function() return settingsState.restart end,
    RequestNeedsRestartDialog = function() settingsState.restart = false; settingsState.restartDialogs = settingsState.restartDialogs + 1 end,
    NeedsLoadLastCheckpoint = function() return false end,
}

-- Game state the mock exposes ---------------------------------------------------------------------
local state = { mounted = true, playerPresent = true, lightSets = 0, lightResets = 0, lightColor = nil }

-- The light controller: colour changes are counted, and the last colour kept. In the game its field on
-- the component reads as nil from Lua; only GetVehicleController() returns it, so the mock does the same.
local vehController
local vehComponent = obj({
    RepairVehicle = function() end,
    GetVehicleController = function() return vehController end,
}, "vc")
local vehicle = obj({
    GetWorldPosition = function() return { x = 1, y = 2, z = 3 } end,
    GetWorldYaw = function() return 45 end,
    GetEntityID = function() return obj({ hash = 7 }, "vehId") end,
    GetVehicleComponent = function() return vehComponent end,
    vehicleComponent = vehComponent,
}, "vehicle")
vehController = obj({
            SetLightColor = function(_, kind, color, blend)
                assert(kind ~= nil and type(color) == "table", "SetLightColor args")
                for _, ch in ipairs({ "Red", "Green", "Blue", "Alpha" }) do
                    local x = color[ch]
                    assert(type(x) == "number" and x >= 0 and x <= 255 and x == math.floor(x), "SetLightColor: " .. ch .. " must be a whole 0..255")
                end
                state.lightSets = state.lightSets + 1
                state.lightColor = { color.Red, color.Green, color.Blue }
            end,
            ResetLightColor = function(_, kind) assert(kind ~= nil, "ResetLightColor args") state.lightResets = state.lightResets + 1 end,
}, "vehController")
rawset(vehComponent, "vehicleController", false)   -- the field is unusable, as in the game

local player = obj({
    GetEntityID = function() return obj({ hash = 1 }, "playerId") end,
    GetWorldPosition = function()
        local p = state.playerPos
        if p then return { x = p.x, y = p.y, z = p.z } end
        return { x = 10, y = 20, z = 30 }
    end,
    GetRecordID = function() return { value = "Character.Player_Puppet_Base" } end,
    GetWorldForward = function() return { x = 1, y = 0, z = 0 } end,
    GetWorldYaw = function() return 90 end,
    GetMountedVehicle = function() return state.mounted and vehicle or nil end,
    GetActiveWeapon = function() return obj({ GetItemID = function() return magic("itemId") end }, "weapon") end,
    IsPlayer = function() return true end,
    SetWarningMessage = function() end,
    SetInvisible = function(_, on) state.invisible = on end,
}, "player")

-- Fake world: spawned entities (Codeware's DynamicEntitySystem) and a few NPCs on the street ---------
local world = { nextId = 1000, ents = {}, street = {}, commands = 0, freezes = 0, unfreezes = 0, kills = 0, created = 0, deleted = 0,
                gods = {}, teleports = 0, statuses = 0, mounts = 0, attacks = 0, impulses = 0, tags = 0,
                removed = 0, cars = {}, exploded = 0, engine = 0, brakes = 0, sirens = 0, quicksaves = 0, riot = 0,
                refills = {}, recipes = {}, hiddenRecipes = 0, given = 0 }
EAIAttitude = { AIA_Friendly = "AIA_Friendly", AIA_Neutral = "AIA_Neutral", AIA_Hostile = "AIA_Hostile" }

local function fakeEntity(id, kind, record)
    local e = { att = "AIA_Neutral" }
    e.handle = obj({
        GetEntityID = function() return id end,
        IsNPC = function() return kind == "npc" end,
        IsVehicle = function() return kind == "vehicle" end,
        IsPlayer = function() return false end,
        GetWorldPosition = function() return { x = 12, y = 22, z = 30 } end,
        GetRecordID = function() return { value = record } end,
        GetDisplayName = function() return record end,
        Kill = function() e.dead = true; world.kills = world.kills + 1 end,
        GetAIControllerComponent = function() return obj({
            SendCommand = function(_, cmd) assert(cmd ~= nil, "SendCommand needs a command") world.commands = world.commands + 1 end,
            GetAIRole = function() return nil end, SetAIRole = function() e.companion = true end, OnAttach = function() end,
        }, "controller") end,
        GetAttitudeAgent = function() return obj({
            SetAttitudeGroup = function() end, GetAttitudeGroup = function() return "player" end,
            SetAttitudeTowards = function(_, other, a)
                if type(other) == "table" and rawget(other, "npcAgent") then world.riot = world.riot + 1 else e.att = a end
            end,
            npcAgent = true,
            GetAttitudeTowards = function() return { value = e.att } end,
        }, "attitude") end,
        GetVehiclePS = function() return obj({ UnlockAllVehDoors = function() e.unlocked = true end }, "vehPS") end,
        vehicleComponent = obj({
            RepairVehicle = function() e.repaired = true end,
            ExplodeVehicle = function(_, who) assert(who ~= nil, "ExplodeVehicle instigator") world.exploded = world.exploded + 1 end,
            ToggleSiren = function(_, a, b) assert(type(a) == "boolean" and type(b) == "boolean", "ToggleSiren args") world.sirens = world.sirens + 1 end,
        }, "vc"),
        TurnEngineOn = function(_, on) assert(type(on) == "boolean", "TurnEngineOn arg") world.engine = world.engine + 1 end,
        ForceBrakesFor = function(_, s) assert(type(s) == "number", "ForceBrakesFor arg") world.brakes = world.brakes + 1 end,
    }, "entity")
    return e
end
for i = 1, 5 do
    local id = { hash = 900 + i }
    world.street[id.hash] = fakeEntity(id, "npc", "Character.street_npc_" .. i)
    if i <= 2 then world.street[id.hash].att = "AIA_Hostile" end
end

local des = obj({
    CreateEntity = function(_, spec)
        assert(type(spec) == "table" and type(spec.recordID) == "table" and type(spec.recordID.value) == "string", "CreateEntity: bad spec")
        assert(spec.position ~= nil and spec.orientation ~= nil and type(spec.tags) == "table", "CreateEntity: spec needs position, orientation, tags")
        world.nextId = world.nextId + 1
        world.created = world.created + 1
        world.lastSpec = spec
        local id = { hash = world.nextId }
        local kind = spec.tags[2] == "NCM_VEH" and "vehicle" or "npc"
        local e = fakeEntity(id, kind, spec.recordID.value)
        e.id, e.tags, e.age, e.never = id, spec.tags, 0, spec.recordID.value:find("NeverSpawns", 1, true) ~= nil
        world.ents[id.hash] = e
        return id
    end,
    DeleteEntity = function(_, id) if world.ents[id.hash] then world.deleted = world.deleted + 1 end world.ents[id.hash] = nil return true end,
    IsManaged = function(_, id) return world.ents[id.hash] ~= nil end,
    GetTaggedIDs = function(_, tag)
        local out = {}
        for _, e in pairs(world.ents) do
            for _, t in ipairs(e.tags) do if t == tag then out[#out + 1] = e.id end end
        end
        return out
    end,
}, "des")
local function worldCount() local n = 0 for _ in pairs(world.ents) do n = n + 1 end return n end

local N_ITEMS, N_CHARS, N_VEHICLES = 600, 300, 120
if STRESS then N_ITEMS, N_CHARS, N_VEHICLES = 20000, 6000, 1500 end

local function fakeCharacter(i)
    local id = "Character.fake_npc_" .. i
    if i % 9 == 0 then id = "Character.maelstrom_grunt_" .. i end
    if i % 50 == 0 then id = "Character.Player_Puppet_" .. i end     -- must be filtered out
    if i % 37 == 0 then id = "" end                                  -- unnamed record
    return obj({
        GetID = function() return { value = id } end,
        DisplayName = function() return i % 4 == 0 and ("npc" .. i) or "" end,
    }, "charRecord")
end
local function fakeVehicle(i)
    local id = (i % 10 == 0) and ("Vehicle.modded_supercar_" .. i) or ("Vehicle.v_fake_" .. i)
    return obj({
        GetID = function() return { value = id } end,
        DisplayName = function() return "veh" .. i end,
        Manufacturer = function() return obj({ EnumName = function() return "Quadra" end }) end,
        Type = function() return obj({ EnumName = function() return ({ "Car", "Bike", "Av" })[(i % 3) + 1] end }) end,
    }, "vehRecord")
end

local function fakeRecord(i)
    local types = { "Wea_Rifle", "Clo_Head", "Cyb_Ability", "Con_Edible", "Prt_Scope", "Gen_CraftingMaterial", "Gad_Grenade", "Misc" }
    return obj({
        GetID = function() return { value = "Items.Fake" .. i } end,
        DisplayName = function() return "key" .. i end,
        IconPath = function() return "fake_icon_" .. i end,
        ItemType = function() return obj({ Type = function() return { value = types[(i % #types) + 1] } end }) end,
        Quality = function() return obj({ Type = function() return { value = ({ "Common", "Rare", "Legendary" })[(i % 3) + 1] } end }) end,
        Manufacturer = function() return obj({ EnumName = function() return "Quadra" end }) end,
        Type = function() return obj({ EnumName = function() return "Car" end }) end,
        OnAttach = function()
            local function pkg(textKey) return obj({
                Stats = function() return { obj({
                    Value = function() return 12 end,
                    StatType = function() return obj({ StatType = function() return { value = "BerserkDuration" } end }) end,
                    ModifierType = function() return { value = "Additive" } end,
                }, "modifier") } end,
                UIData = function() return obj({
                Stats = function() return { obj({ StatType = function() return { value = "BerserkDuration" } end }, "stat") } end,
                LocalizedDescription = function() return textKey end,
                IntValues = function() return { 15 } end,
                FloatValues = function() return { 0.5 } end,
            }, "uidata") end }, "package") end
            return { pkg('<Rich color="x" style="Semi-Bold">Bleed chance +{int_0}%</> for {float_0} s'), pkg("Bleed chance +{int_0}% for {float_0} s"), pkg("Needs {int_3}"), pkg("Lasts {stat_0} sec longer.") }
        end,
    }, "record")
end

local gameTime = obj({ Hours = function() return 13 end, Minutes = function() return 37 end }, "gameTime")

GetSingleton = function(name)
    return { GetSystemRequestsHandler = function() return {
        RequestSaveUserSettings = function() settingsState.saves = settingsState.saves + 1 end,
        IsSavingLocked = function() return state.savingLocked == true end,
        QuickSave = function() state.quicksaves = (state.quicksaves or 0) + 1 end,
    } end }
end

-- The player's craft book: learned recipes by item name.
local craftBook = obj({
    KnowsRecipe = function(_, id) assert(type(id) == "table" and id.value ~= nil, "KnowsRecipe id") return world.recipes[id.value] == true end,
    AddRecipe = function(_, id, hide, amount)
        if world.noAddRecipe then error("AddRecipe unavailable") end
        assert(type(id) == "table" and type(id.value) == "string" and type(hide) == "table" and type(amount) == "number", "AddRecipe args")
        world.recipes[id.value] = true
    end,
    HideRecipe = function(_, id, hide) assert(type(id) == "table" and hide == true, "HideRecipe args") world.hiddenRecipes = world.hiddenRecipes + 1 end,
}, "craftBook")
local craftingSystem = obj({ GetPlayerCraftBook = function() return craftBook end }, "craftingSystem")
local N_RECIPES = 60
local function fakeRecipe(i)
    local target = { value = "Items.Crafted_" .. i }
    return obj({
        GetID = function() return { value = "Items.Recipe_" .. i } end,
        CraftingResult = function() return obj({
            Item = function() return obj({ GetID = function() return target end, Deprecated = function() return i % 20 == 0 end }, "craftedItem") end,
            Amount = function() return 1 end,
        }, "craftingResult") end,
        HideOnItemsAdded = function() return {} end,
    }, "recipeRecord")
end

Game = obj({
    GetPlayer = function() return state.playerPresent and player or nil end,
    GetStatPoolsSystem = function() return obj({
        GetStatPoolValue = function() return 50 end,
        IsStatPoolAdded = function(_, id) return not (world.vehicleHasNoPools and rawget(id, "hash") == 7) end,
        RequestSettingStatPoolMaxValue = function(_, id, pool, who)
            assert(id ~= nil and pool ~= nil and who ~= nil, "RequestSettingStatPoolMaxValue args")
            local key = tostring(pool.value) .. "@" .. tostring(rawget(id, "hash"))
            world.refills[key] = (world.refills[key] or 0) + 1
        end,
    }, "sps") end,
    GetQuestsSystem = function() return obj({
        GetFactStr = function(_, name) assert(type(name) == "string", "GetFactStr name") world.facts = world.facts or {} return world.facts[name] or 0 end,
        SetFactStr = function(_, name, v) assert(type(name) == "string" and type(v) == "number", "SetFactStr args") world.facts = world.facts or {} world.facts[name] = v end,
    }, "quests") end,
    GetTransactionSystem = function() return obj({
        GetItemQuantity = function() return 123456 end,
        GiveItem = function(_, who, id) assert(who ~= nil and id ~= nil, "GiveItem args") world.given = world.given + 1 end,
    }, "ts") end,
    GetTimeSystem = function() return obj({
        GetGameTime = function() return gameTime end,
        GetGameTimeStamp = function() return 100000.5 end,
    }, "time") end,
    GetScriptableSystemsContainer = function() return obj({
        Get = function(_, name)
            if name == "CraftingSystem" then return craftingSystem end
            return obj({ GetHeatStageAsInt = function() return 2 end }, "prevention")
        end,
    }, "ssc") end,
    GetGodModeSystem = function() return obj({
        GetGodModeCount = function() return 0 end,
        AddGodMode = function(_, id, kind, reason)
            assert(id ~= nil and reason ~= nil, "AddGodMode args")
            world.gods[tostring(reason)] = (world.gods[tostring(reason)] or 0) + 1
        end,
        RemoveGodMode = function(_, id, kind, reason)
            assert(id ~= nil and reason ~= nil, "RemoveGodMode args")
            world.gods[tostring(reason)] = math.max(0, (world.gods[tostring(reason)] or 0) - 1)
        end,
    }, "gms") end,
    GetCameraSystem = function() return obj({
        GetActiveCameraForward = function() return { x = 0, y = 1, z = 0 } end,
        GetActiveCameraRight = function() return { x = 1, y = 0, z = 0 } end,
    }, "camera") end,
    GetJournalManager = function() return obj({
        GetTrackedEntry = function() return world.trackedObjective end,
        GetEntryHash = function(_, entry) return entry and entry.hash or 0 end,
    }, "journal") end,
    GetMappinSystem = function() return obj({
        GetManuallyTrackedMappinID = function() return world.trackedPin and "pin" or nil end,
        GetMappin = function(_, id)
            if id ~= "pin" or not world.trackedPin then return nil end
            return { GetWorldPosition = function() return world.trackedPin end }
        end,
        -- Like CET: the result first, then the "out" array.
        GetQuestMappinPositionsByObjective = function(_, hash)
            local list = world.objectivePositions and world.objectivePositions[hash]
            return list ~= nil, list or {}
        end,
    }, "mappins") end,
    GetTeleportationFacility = function() return obj({
        Teleport = function(_, who, pos, angles)
            assert(who ~= nil and type(pos) == "table" and type(pos.x) == "number", "Teleport args")
            if who == player then
                world.teleports = world.teleports + 1
                if state.trackTeleports then state.playerPos = { x = pos.x, y = pos.y, z = pos.z } end
            end
        end,
    }, "teleport") end,
    GetStatusEffectSystem = function() return obj({
        ApplyStatusEffect = function(_, id, effect, record, instigator)
            assert(id ~= nil and type(effect) == "table" and record ~= nil and instigator ~= nil, "ApplyStatusEffect args")
            world.statuses = world.statuses + 1
            world.lastStatus = effect.value
        end,
    }, "statusEffects") end,
    GetMountingFacility = function() return obj({
        Mount = function(_, request)
            assert(request ~= nil and request.lowLevelMountingInfo ~= nil and request.mountData ~= nil, "Mount request")
            assert(request.mountData.slotName == "seat_front_left", "driver seat")
            world.mounts = world.mounts + 1
        end,
    }, "mounting") end,
    GetVehicleSystem = function() return obj({
        GetPlayerVehicles = function()
            local out = {}
            for i = 1, 5 do out[i] = { recordID = { value = "Vehicle.v_fake_" .. i .. "_player" }, isUnlocked = i % 2 == 0 } end
            return out
        end,
    }, "vs") end,
    GetLocalizedTextByKey = function(k) return "Item " .. tostring(k) end,
    GetSettingsSystem = function() return fakeSettings end,
    NameToString = function(n) return tostring(n) end,
    -- As in the game: the older navigation system exists but does not have the ground lookup.
    GetAINavigationSystem = function()
        if BARE then error("no such function: GetAINavigationSystem") end
        return { NotTheLookup = function() end }
    end,
    GetNavigationSystem = function()
        if BARE then error("no such function: GetNavigationSystem") end
        return obj({
            GetNearestNavmeshPointBelowOnlyHumanNavmesh = function(_, probe, radius, spheres)
                assert(probe ~= nil and type(radius) == "number" and type(spheres) == "number", "navmesh query args")
                world.groundQueries = (world.groundQueries or 0) + 1
                if world.noGround then return { x = 0, y = 0, z = 0 } end
                return { x = 13, y = 21, z = 29.5 }
            end,
        }, "nav")
    end,
    GetDynamicEntitySystem = function() if BARE then error("no such function: GetDynamicEntitySystem") end return des end,
    FindEntityByID = function(id)
        local h = type(id) == "table" and rawget(id, "hash") or nil
        if not h then return nil end
        if world.street[h] then return world.street[h].handle end
        local e = world.ents[h]
        if not e or e.never then return nil end
        e.age = e.age + 1
        if e.age < 2 then return nil end        -- takes a moment to appear, like in the game
        return e.handle
    end,
    GetTargetingSystem = function() return obj({
        GetLookAtObject = function() return world.street[901].handle end,
        GetLookAtPosition = function() return state.lookAt end,
        GetTargetParts = function(_, _, query)
            local parts = {}
            for _, e in pairs(world.street) do
                parts[#parts + 1] = { GetComponent = function() return { GetEntity = function() return e.handle end } end }
            end
            if type(query) == "table" and query.all then
                for _, e in pairs(world.cars) do
                    parts[#parts + 1] = { GetComponent = function() return { GetEntity = function() return e.handle end } end }
                end
            end
            return true, parts
        end,
    }, "targeting") end,
}, "Game")
rawset(Game, "TSQ_NPC;", function() return {} end)
rawset(Game, "TSQ_ALL;", function() return { all = true } end)
StatusEffectHelper = {
    RemoveStatusEffect = function(target, id)
        assert(target ~= nil and type(id) == "table", "RemoveStatusEffect args")
        world.removed = world.removed + 1
    end,
}
DynamicEntitySpec = { new = function() return {} end }
AIFollowerRole = { new = function() return {} end }
CName = { new = function(s) return s end }
IsDefined = function(x) return x ~= nil end
NewObject = function(name) return obj({ SetVector4 = function() end, SetWorldPosition = function() end }, name) end
gamedataAttackType = { Ranged = "Ranged", Explosion = "Explosion", Melee = "Melee" }
GameObject = {
    TagObject = function(o)
        assert(o ~= nil, "TagObject arg")
        if state.noTagging then error("TagObject unavailable") end
        world.tags = world.tags + 1
    end,
    UntagObject = function(o) assert(o ~= nil, "UntagObject arg") world.tags = world.tags - 1 end,
}
if not BARE then
    CombatGadgetHelper = {
        SpawnAttack = function(source, radius, record, instigator)
            assert(source ~= nil and type(radius) == "number" and record ~= nil and instigator ~= nil, "SpawnAttack args")
            world.attacks = world.attacks + 1
        end,
        SpawnPhysicalImpulse = function(source, radius)
            assert(source ~= nil and type(radius) == "number", "SpawnPhysicalImpulse args")
            world.impulses = world.impulses + 1
        end,
    }
end
TimeDilationHelper = obj({
    SetIndividualTimeDilation = function() world.freezes = world.freezes + 1 end,
    UnsetIndividualTimeDilation = function() world.unfreezes = world.unfreezes + 1 end,
}, "TimeDilationHelper")

PlayerDevelopmentSystem = obj({ GetInstance = function() return obj({
    GetDevelopmentData = function() return obj({
        GetProficiencyLevel = function() return 20 end,
        GetDevPoints = function() return 3 end,
    }, "devdata") end,
}, "pds") end }, "PDS")

TweakDB = obj({
    GetRecords = function(_, kind)
        local t = {}
        if kind == "gamedataCharacter_Record" then for i = 1, N_CHARS do t[i] = fakeCharacter(i) end
        elseif kind == "gamedataVehicle_Record" then for i = 1, N_VEHICLES do t[i] = fakeVehicle(i) end
        elseif kind == "gamedataItem_Record" then for i = 1, N_ITEMS do t[i] = fakeRecord(i) end
        elseif kind == "gamedataWeaponItem_Record" then for i = 1, 20 do t[i] = fakeRecord(i * 8) end      -- also listed as items: no doubles
        elseif kind == "gamedataClothing_Record" then for i = 1, 20 do t[i] = fakeRecord(N_ITEMS + i) end
        elseif kind == "gamedataItemRecipe_Record" then for i = 1, N_RECIPES do t[i] = fakeRecipe(i) end end
        return t
    end,
    GetRecord = function(_, id)
        if type(id) == "string" and id:find("Missing", 1, true) then return nil end
        return id and fakeRecord(1) or nil
    end,
}, "TweakDB")

for _, n in ipairs({ "gamedataStatType", "gamedataStatPoolType", "gameStatModifierType", "gamedataProficiencyType",
                     "gamedataDevelopmentPointType", "telemetryLevelGainReason", "gameGodModeType", "RPGManager",
                     "ItemID", "EulerAngles", "StatusEffectSystem", "ScriptedPuppet", "TargetTrackingExtension",
                     "FocusForcedHighlightData", "ForceVisionApperanceEvent", "EFocusForcedHighlightType", "EFocusOutlineType",
                     "EPriority", "AdjustTransformWithDurations", "PSMPostponedParameterScriptable", "Quaternion",
                     "WorldTransform", "gamePSMUpperBodyStates", "gamestateMachineParameterAspect",
                     "ItemModificationSystem", "InstallItemPart", "SwapItemPart", "RemoveItemPart" }) do
    GLOBALS[n] = magic(n)
end
TweakDBID = { new = function(s) return { value = tostring(s) } end }
-- The game's HUD widgets (Codeware): enough of them to follow what the picture module does.
ink = { created = 0, attached = 0, removed = 0, visible = false, part = nil, margin = nil, scale = nil, size = nil, natural = { X = 512, Y = 256 } }
if not BARE then
    local function widget(kind)
        local name = ""
        -- What the tests look at is the shown picture, not the copy kept for measuring.
        local function shown() return kind == "image" and not name:find("probe", 1, true) end
        return obj({
            SetVisible = function(_, v) assert(type(v) == "boolean", "SetVisible needs a boolean") if shown() then ink.visible = v end end,
            SetAtlasResource = function(_, a) assert(a ~= nil, "SetAtlasResource needs an atlas") end,
            SetTexturePart = function(_, part) assert(part ~= nil, "SetTexturePart needs a part") ink.part = part end,
            GetDesiredSize = function() return ink.natural end,
            SetFitToContent = function(_, v) assert(type(v) == "boolean", "SetFitToContent needs a boolean") end,
            SetName = function(_, n) name = tostring(type(n) == "table" and (n.value or n.name or n[1]) or n) end,
            Reparent = function(_, root) assert(root ~= nil, "Reparent needs a parent") ink.attached = ink.attached + 1 end,
            SetMargin = function(_, l, t, r, b)
                assert(type(l) == "number" and type(t) == "number" and type(r) == "number" and type(b) == "number", "SetMargin needs four numbers")
                if shown() then ink.margin = { l, t } end
            end,
            SetSize = function(self, w, h)
                assert(type(w) == "number" and type(h) == "number", "SetSize needs two numbers")
                if shown() then ink.size = { w, h } end
            end,
            SetOpacity = function(_, a) assert(type(a) == "number", "SetOpacity needs a number") end,
            SetScale = function(_, v) assert(type(v) == "table" and type(v.X) == "number", "SetScale needs a Vector2") if kind == "image" then ink.scale = v.X end end,
        }, "ink" .. kind)
    end
    inkImage = { new = function() ink.created = ink.created + 1 return widget("image") end }
    inkRectangle = { new = function() return widget("panel") end }
    Vector2 = { new = function(t) assert(type(t) == "table", "Vector2.new needs a table") return t end }
    HDRColor = { new = function(t) return t end }
end
Vector4 = { new = function(x, y, z, w)
    assert(type(x) == "number" and type(y) == "number" and type(z) == "number", "Vector4.new needs numbers")
    return { x = x, y = y, z = z, w = w or 0 }
end }
Color = { new = function() return {} end }
vehicleELightType = { Default = "Default", Brake = "Brake" }
if BARE then setfenv, debug = nil, nil end       -- like a sandbox that strips them
_G = nil                                         -- the game's sandbox has no _G either
StatusEffectSystem = obj({ ObjectHasStatusEffectWithTag = function() return false end }, "SES")

-- CET globals ------------------------------------------------------------------------------------------
local events, hotkeys, observers = {}, {}, {}
function registerForEvent(name, fn) events[name] = fn end
function registerHotkey(id, label, fn) hotkeys[id] = { label = label, fn = fn } end
local inputs = {}
-- A held key: pressing it in a test is key down followed by key up.
function registerInput(id, label, fn) inputs[id] = fn; hotkeys[id] = { label = label, fn = function() fn(true); fn(false) end } end
function Observe(c, m, fn) table.insert(observers, { c, m, fn }) end
ObserveBefore, ObserveAfter, Override = Observe, Observe, Observe
function GetDisplayResolution() if NARROW then return 1280, 720 end return 1920, 1080 end
spdlog = {
    info = function(m) table.insert(infos, m) end,
    error = function(m)
        if CHAOS then
            -- The menu logging an error it caught is the point; the loader reporting one means it escaped.
            if not tostring(m):find("[NightCityMenu] ", 1, true) then fail("escaped to the loader: " .. tostring(m)) end
        elseif EXPECT_ERRORS then table.insert(EXPECTED, m)
        else fail("spdlog.error: " .. m) end
    end,
}

-- tiny JSON --------------------------------------------------------------------------------------------
json = {}
function json.encode(v)
    local t = type(v)
    if t == "table" then
        if #v > 0 or next(v) == nil then
            local parts = {}
            for _, x in ipairs(v) do parts[#parts + 1] = json.encode(x) end
            return "[" .. table.concat(parts, ",") .. "]"
        end
        local parts = {}
        for k, x in pairs(v) do parts[#parts + 1] = string.format("%q", tostring(k)) .. ":" .. json.encode(x) end
        return "{" .. table.concat(parts, ",") .. "}"
    elseif t == "string" then return string.format("%q", v)
    elseif t == "number" or t == "boolean" then return tostring(v)
    elseif v == nil then return "null" end
    error("cannot encode " .. t)
end
function json.decode(s)
    local lua = s:gsub("%[", "{"):gsub("%]", "}"):gsub('("[^"]-")%s*:', "[%1]="):gsub("null", "nil")
    return assert(loadstring("return " .. lua))()
end

-- ImGui mock with stack checking ---------------------------------------------------------------------
local stacks = { window = 0, child = 0, color = 0, var = 0, id = 0, table = 0, group = 0, disabled = 0, indent = 0 }
local clickAll = false
local clickLabel = nil   -- click exactly one Selectable
local function push(k) stacks[k] = stacks[k] + 1 end
local function pop(k, n)
    stacks[k] = stacks[k] - (n or 1)
    if stacks[k] < 0 then fail("ImGui stack underflow: " .. k); stacks[k] = 0 end
end
local labelsSeen = {}

local function checkArgs(fname, ...)
    local args = { ... }
    for i = 1, select("#", ...) do
        local a = args[i]
        if type(a) == "table" and getmetatable(a) and fname ~= "Combo" then
            fail("ImGui." .. fname .. " got a non-plain value as arg " .. i .. ": " .. tostring(a))
        end
    end
end

ImGui = setmetatable({
    Begin = function() push("window") return true end,
    End = function() pop("window") end,
    BeginChild = function() push("child") return true end,
    EndChild = function() pop("child") end,
    PushStyleColor = function(idx, ...) if idx == nil then fail("PushStyleColor nil idx") end push("color") end,
    PopStyleColor = function(n) pop("color", n) end,
    PushStyleVar = function(idx) if idx == nil then fail("PushStyleVar nil idx") end push("var") end,
    PopStyleVar = function(n) pop("var", n) end,
    PushID = function() push("id") end, PopID = function() pop("id") end,
    BeginTable = function() push("table") return true end, EndTable = function() pop("table") end,
    BeginGroup = function() push("group") end, EndGroup = function() pop("group") end,
    BeginDisabled = function() push("disabled") end, EndDisabled = function() pop("disabled") end,
    Indent = function() push("indent") end, Unindent = function() pop("indent") end,
    Button = function(l, ...)
        checkArgs("Button", l, ...) labelsSeen[tostring(l)] = true
        if tostring(l):find("##armorytab", 1, true) then return false end    -- "click everything" stays on the tab under test
        if (STRESS or CHAOS) and l == "Reload now" then return false end     -- these runs follow one app instance
        return clickAll
    end,
    SmallButton = function(l) labelsSeen[tostring(l)] = true return clickAll end,
    -- Sidebar entries are InvisibleButtons named ##nav<page>: "click everything" skips them so each
    -- page's own controls really get clicked; clickLabel clicks exactly one.
    InvisibleButton = function(l)
        l = tostring(l); labelsSeen[l] = true
        if clickLabel == l then return true end
        return clickAll and not l:find("##nav", 1, true)
    end,
    -- Like CET: returns the selected state after the call (flipped by a click), not "pressed".
    -- "Click everything" skips the sidebar (##nav) so each page's own controls really get clicked.
    Selectable = function(l, sel)
        l = tostring(l); labelsSeen[l] = true; sel = sel and true or false
        if clickLabel == l or (clickAll and not l:find("##nav", 1, true)) then return not sel end
        return sel
    end,
    Checkbox = function(l, v) assert(type(v) == "boolean", "Checkbox value must be boolean: " .. l) return (clickAll and not v) or v, clickAll end,
    SliderInt = function(l, v, a, b) assert(type(v) == "number", "SliderInt value " .. l) return v, false end,
    SliderFloat = function(l, v) assert(type(v) == "number", "SliderFloat value " .. l) return v, false end,
    InputInt = function(l, v) assert(type(v) == "number", "InputInt value " .. l) return v, false end,
    InputFloat = function(l, v) assert(type(v) == "number", "InputFloat value " .. l) return v, false end,
    InputText = function(l, t) assert(type(t) == "string", "InputText text " .. l) return t, clickAll end,
    InputTextWithHint = function(l, h, t) assert(type(t) == "string", "InputTextWithHint text " .. l) return t, false end,
    InputTextMultiline = function(l, t, n, w, h) assert(type(t) == "string" and type(n) == "number" and type(w) == "number", "InputTextMultiline args") return t, false end,
    Combo = function(l, i, items, n) assert(type(i) == "number" and type(items) == "table" and n == #items, "Combo " .. l) return i, false end,
    Text = function(t) assert(type(t) == "string", "Text needs a string") end,
    TextColored = function(r, g, b, a, t) assert(type(a) == "number" and type(t) == "string", "TextColored args") end,
    TextWrapped = function(t) assert(type(t) == "string", "TextWrapped needs a string") end,
    SetTooltip = function(t) assert(type(t) == "string", "SetTooltip needs a string") end,
    IsItemHovered = function() return true end,
    GetContentRegionAvail = function() if NARROW then return 150, 80 end return 700, 300 end,
    CalcTextSize = function(t) assert(type(t) == "string", "CalcTextSize needs a string") return #t * 7, 14 end,
    GetTextLineHeight = function() return 14 end,
    ImDrawListAddText = function(dl, x, y, col, t) assert(type(x) == "number" and type(y) == "number" and type(t) == "string", "ImDrawListAddText args") end,
    ImDrawListAddRectFilled = function(dl, x1, y1, x2, y2) assert(type(x1) == "number" and type(y2) == "number", "ImDrawListAddRectFilled args") end,
    ImDrawListAddRect = function(dl, x1, y1, x2, y2) assert(type(x1) == "number" and type(y2) == "number", "ImDrawListAddRect args") end,
    GetCursorScreenPos = function() return 100, 100 end,
    GetWindowPos = function() return 200, 100 end,
    GetWindowSize = function() return 1040, 680 end,
    GetCursorPosX = function() return 10 end,
    GetFrameHeight = function() return 22 end,
    GetWindowDrawList = function() return {} end,
    GetColorU32 = function(r, g, b, a) assert(type(a) == "number", "GetColorU32 alpha") return 0 end,
    PlotLines = function(l, values, n) assert(type(values) == "table" and n == #values, "PlotLines values") end,
    CollapsingHeader = function() return true end,
    ColorEdit3 = function(l, col)
        assert(type(col) == "table" and #col == 3 and type(col[1]) == "number", "ColorEdit3 colour " .. tostring(l))
        return { col[1], col[2], col[3] }, clickAll
    end,
    ProgressBar = function(f) assert(type(f) == "number", "ProgressBar fraction") end,
}, { __index = function(_, k) return function() return false end end })
if BARE then
    local missing = { GetWindowDrawList = 1, ImDrawListAddRectFilled = 1, ImDrawListAddRect = 1, ImDrawListAddText = 1, BeginDisabled = 1,
        EndDisabled = 1, InputTextMultiline = 1, ColorEdit3 = 1, SetNextWindowSizeConstraints = 1, GetTextLineHeight = 1, CalcTextSize = 1, SetScrollHereY = 1 }
    for k in pairs(missing) do rawset(ImGui, k, nil) end
    setmetatable(ImGui, { __index = function(_, k) if missing[k] then return nil end return function() return false end end })
end

ImGuiCol = setmetatable({}, { __index = function(_, k) return k end })
ImGuiStyleVar = setmetatable({}, { __index = function(_, k) return k end })
ImGuiCond = setmetatable({}, { __index = function() return 1 end })
local bit = 1
local function flags() return setmetatable({}, { __index = function(t, k) bit = bit * 2; rawset(t, k, bit); return bit end }) end
ImGuiWindowFlags, ImGuiTableFlags, ImGuiTableColumnFlags, ImGuiInputTextFlags, ImGuiTreeNodeFlags = flags(), flags(), flags(), flags(), flags()

-- Run (through the loader, from a folder laid out like the game's mod folder) ------------------------
local function guarded(label, fn, ...)
    local ok, e = pcall(fn, ...)
    if not ok then fail(label .. ": " .. tostring(e)) end
end
local function checkStacks(when)
    for k, v in pairs(stacks) do
        if v ~= 0 then fail(when .. ": ImGui " .. k .. " stack left at " .. v); stacks[k] = 0 end
    end
end
local function check(cond, msg) if not cond and not CHAOS then fail("CHECK: " .. msg) end end
-- Calls made directly by this script (not through a CET event). Under chaos they may fail freely.
local function direct(fn, ...) if CHAOS then pcall(fn, ...) else fn(...) end end
local function writeFile(path, text) local f = assert(io.open(path, "w")); f:write(text); f:close() end
local function readAll(path) local f = assert(io.open(path, "r")); local t = f:read("*a"); f:close(); return t end

local Loader
guarded("load loader", function() Loader = dofile("init.lua") end)
if not Loader or not Loader.app then
    print("ERROR  loader did not load the app: " .. tostring(Loader and Loader.error))
    os.exit(1)
end
local function M(name) return Loader.app.modules[name] end

guarded("onInit", events.onInit)
local hotkeyCount = 0 for _ in pairs(hotkeys) do hotkeyCount = hotkeyCount + 1 end
local observerCount = #observers
print(string.format("hooks registered with CET: observers/overrides=%d hotkeys=%d features=%d",
    observerCount, hotkeyCount, #M("modules/features").list))

local function frame(dt)
    guarded("onUpdate", events.onUpdate, dt or 0.016)
    guarded("onDraw", events.onDraw)
    checkStacks("after frame")
end

guarded("onOverlayOpen", events.onOverlayOpen)
for i = 1, 10 do frame() end

local pages = { "home", "player", "combat", "visuals", "progression", "armory", "vehicles", "world", "teleport", "spawner", "peds", "scenes", "console", "graphics", "settings" }
local function visitAll(click)
    for _, p in ipairs(pages) do
        M("modules/config").data.settings.lastPage = p
        for tab = 1, (p == "spawner" and 4 or (p == "armory" and 7 or 1)) do
            M("modules/config").data.values.spawnerTab = tab
            M("modules/config").data.values.armoryTab = tab
            clickAll = click
            frame()
            clickAll = false
            frame()
        end
    end
end

local function finish()
    print(string.format("profile=%s  hot reloads=%d  expected loader errors=%d", PROFILE, Loader.reloads, #EXPECTED))
    local seen, shown = {}, 0
    for _, e in ipairs(errors) do
        if not seen[e] then
            seen[e] = true; shown = shown + 1
            if shown <= 25 then print("ERROR  " .. e) end
        end
    end
    print(#errors == 0 and "RESULT: PASS" or ("RESULT: " .. #errors .. " problem(s)"))
    os.exit(#errors == 0 and 0 or 1)
end

visitAll(false)

-- Chaos: from here on game calls fail at random. Click through everything for a long time; the
-- menu has to contain every failure (nothing reaches the loader) and leave ImGui balanced.
if CHAOS then
    chaosOn = true
    local caught, repaired = 0, 0
    for round = 1, 12 do
        visitAll(true)
        if round == 3 then
            local Features = M("modules/features")
            for _, f in ipairs(Features.list) do direct(Features.Set, f, true) end
        end
        if round == 5 then
            -- a hot reload in the middle of it
            caught, repaired = caught + (M("modules/core").errorCount or 0), repaired + M("modules/gui").UnwoundTotal()
            local before = Loader.app
            Loader.RequestReload("chaos")
            for i = 1, 5 do frame() end
            if Loader.app == before then fail("hot reload did not happen under chaos") end
        end
        if round == 6 then for _, h in pairs(hotkeys) do pcall(h.fn) end end
        if round == 8 then state.playerPresent = false end
        if round == 9 then state.playerPresent = true end
        for i = 1, 20 do frame(i % 7 == 0 and 0.3 or 0.016) end
    end
    guarded("onOverlayClose", events.onOverlayClose)
    for i = 1, 20 do frame() end
    chaosOn = false
    for i = 1, 20 do frame() end           -- and it recovers once the game behaves again
    guarded("onOverlayOpen", events.onOverlayOpen)
    visitAll(false)
    caught, repaired = caught + (M("modules/core").errorCount or 0), repaired + M("modules/gui").UnwoundTotal()
    print(string.format("chaos seed %d: %d errors caught by the menu, %d drawing scopes repaired", SEED, caught, repaired))
    if caught == 0 then fail("chaos produced no errors at all: the test is not doing anything") end
    finish()
end

-- Sidebar navigation: clicking a page that is listed BEFORE the current one must switch to it.
do
    local cfg = M("modules/config").data.settings
    cfg.lastPage = "settings"
    frame()
    clickLabel = "##navplayer"; frame(); clickLabel = nil
    check(cfg.lastPage == "player", "clicking Player in the sidebar switches page (got " .. tostring(cfg.lastPage) .. ")")
    frame(); frame()
    check(cfg.lastPage == "player", "page stays on Player on the following frames")
    for _, pg in ipairs(pages) do
        check(labelsSeen["##nav" .. pg], "sidebar has an entry for '" .. pg .. "'")
    end
end

visitAll(true)
for i = 1, 5 do frame() end   -- let any reload requested by a clicked "Reload now" happen
M("modules/config").data.settings.lastPage = "inventory"
for i = 1, 10 do frame() end

local UI = M("modules/ui")
UI.search = "inf"; frame(); UI.search = ""

-- Spawner, NPC control, Lua console ------------------------------------------------------------------
do
    local E = M("modules/entities")
    local Peds = M("modules/pages/peds")
    local Console = M("modules/pages/console")
    local Spawner = M("modules/pages/spawner")
    local cfg = M("modules/config").data
    local function run(seconds) for i = 1, math.floor(seconds / 0.05) do frame(0.05) end end

    if BARE then
        check(E.Available() == false, "without Codeware the spawner reports itself unavailable")
        check(E.Request("npc", "Character.Judy", "Judy") == false, "spawn request refused without Codeware")
    else
        -- start clean (the click-everything pass above spawned things)
        E.DespawnAll(); run(1)
        check(#E.list == 0 and worldCount() == 0, "despawn all leaves nothing behind (list " .. #E.list .. ", world " .. worldCount() .. ")")

        cfg.values.spawnLimitNpc, cfg.values.spawnLimitVehicle = 5, 2
        cfg.values.spawnMode, cfg.values.spawnInvulnerable = 2, false
        Spawner.Spawn("npc", "Character.Judy", "Judy", 3)
        check(#E.queue == 3, "three spawns queued")
        run(3)
        check(#E.list == 3 and #E.queue == 0, "three NPCs spawned (got " .. #E.list .. ")")
        local allLive, companions = true, 0
        for _, e in ipairs(E.list) do
            if e.state ~= "live" then allLive = false end
            if world.ents[e.id.hash] and world.ents[e.id.hash].companion then companions = companions + 1 end
        end
        check(allLive, "spawned NPCs reach the 'live' state")
        check(companions == 3, "companion mode applied to every spawn (got " .. companions .. ")")
        check((world.groundQueries or 0) >= 3, "NPC spawns ask the game for walkable ground")
        world.noGround = true
        local g0 = world.groundQueries
        E.Request("npc", "Character.Judy", "Judy"); run(2)
        check(world.groundQueries >= g0 + 5, "with no ground at the first spot, closer spots are tried")
        check(E.Count("npc") == 4, "...and the NPC still spawns (next to the player)")
        world.noGround = false
        E.Despawn(E.list[#E.list], true); run(0.5)
        check(cfg.recentSpawns[1] and cfg.recentSpawns[1].record == "Character.Judy", "recent spawns remembered")

        -- limits: far more requests than allowed
        for i = 1, 400 do E.Request("npc", "Character.fake_" .. i, "spam") end
        for i = 1, 400 do E.Request("vehicle", "Vehicle.fake_" .. i, "spam") end
        check(#E.queue <= E.MAX_QUEUE, "queue stays capped (" .. #E.queue .. ")")
        run(8)
        local npcsLive, vehsLive = E.Count("npc"), E.Count("vehicle")
        check(npcsLive == 5, "NPC limit holds under spam (got " .. npcsLive .. ")")
        check(vehsLive == 2, "vehicle limit holds under spam (got " .. vehsLive .. ")")
        check(worldCount() == 7, "world holds exactly the tracked entities (got " .. worldCount() .. ")")
        local unlocked = 0
        for _, e in pairs(world.ents) do if e.unlocked then unlocked = unlocked + 1 end end
        check(unlocked == 2, "spawned vehicles are unlocked")

        -- a record that never appears is cleaned up again
        E.DespawnAll("npc"); run(0.5)
        local failedBefore = E.stats.failed
        E.Request("npc", "Character.NeverSpawns", "ghost")
        run(1)
        check(E.Count("npc") == 1, "pending spawn is tracked while it loads")
        run(9)
        check(E.Count("npc") == 0 and E.stats.failed == failedBefore + 1, "spawn that never appears is removed after the timeout")
        check(worldCount() == 2, "...and deleted from the world (got " .. worldCount() .. ")")

        -- low frame rate holds the queue
        for i = 1, 40 do frame(0.2) end
        E.Request("npc", "Character.Judy", "Judy")
        for i = 1, 10 do frame(0.2) end
        check(#E.queue == 1 and E.holding ~= nil, "queue waits while the frame rate is very low")
        run(3)
        check(#E.queue == 0 and E.Count("npc") == 1, "...and continues when it recovers")

        -- an entity deleted behind our back is forgotten
        local victim = E.list[#E.list]
        world.ents[victim.id.hash] = nil
        run(1)
        check(E.EntryFor({ GetEntityID = function() return victim.id end }) == nil, "entity removed by the game is dropped from the list")

        -- NPC control (the auras would freeze or kill the target on their own: the click-everything pass can leave them on)
        M("modules/features").Set("freezeaura", false, true); M("modules/features").Set("killaura", false, true)
        check(Peds.LockLookedAt() == true and Peds.target ~= nil, "lock the NPC under the crosshair")
        local street = world.street[901]
        Peds.KillTarget(); run(0.2)
        check(street.dead == true, "kill reaches the locked NPC")
        local c0 = world.commands
        Peds.Do("test", E.BringToPlayer, "npc"); Peds.Do("test", E.FollowPlayer, "npc")
        Peds.Do("test", function(n) return E.MoveToPlayer(n, "Sprint") end, "npc"); Peds.Do("test", function(n) return E.HoldPosition(n, 5) end, "npc")
        run(0.2)
        check(world.commands == c0 + 4, "four NPC commands were sent (got " .. (world.commands - c0) .. ")")
        Peds.ToggleFreezeTarget(); run(0.2)
        check(world.freezes >= 1 and E.IsFrozen(street.handle), "freeze applied and remembered")
        Peds.ToggleFreezeTarget(); run(0.2)
        check(not E.IsFrozen(street.handle), "second toggle unfreezes")
        Peds.Do("test", function(n) return E.SetAttitude(n, "friendly") end, "npc"); run(0.2)
        check(street.att == "AIA_Friendly", "attitude set to friendly")
        cfg.values.pedRadius = 20
        for h, e in pairs(world.street) do e.att = (h == 902) and "AIA_Hostile" or "AIA_Friendly" end
        local k0 = world.kills
        Peds.DoNearby("Killed", E.Kill, function(n) return n:GetAttitudeAgent():GetAttitudeTowards().value == "AIA_Hostile" end); run(0.2)
        check(world.kills == k0 + 1, "'kill hostiles' only touches hostile NPCs (killed " .. (world.kills - k0) .. ")")
        Peds.Lock({ hash = 123456 }, "nobody"); Peds.KillTarget(); run(0.2)
        check(world.kills == k0 + 1, "acting on a target that no longer exists does nothing")
        Peds.Unlock()

        -- vehicle you are sitting in cannot be despawned
        local veh
        for _, e in ipairs(E.list) do if e.kind == "vehicle" then veh = e break end end
        check(veh ~= nil, "a spawned vehicle exists for the mounted-vehicle test")
        if veh then
            local real = rawget(player, "GetMountedVehicle")
            rawset(player, "GetMountedVehicle", function() return obj({ GetEntityID = function() return veh.id end }, "myveh") end)
            check(E.Despawn(veh, true) == false, "the vehicle the player sits in is not despawned")
            rawset(player, "GetMountedVehicle", real)
        end
    end

    -- Lua console
    Console.output = {}
    check(Console.Execute("1 + 1") == true, "console: expression runs")
    check(Console.output[#Console.output].text == "2", "console: result shown (got " .. tostring(Console.output[#Console.output].text) .. ")")
    check(Console.Execute("local x = 5\nreturn x * 2, 'ok'") == true and Console.output[#Console.output].text == "10, ok", "console: statements and several results")
    check(Console.Execute("this is not lua") == false and Console.output[#Console.output].kind == "error", "console: syntax error is reported, not thrown")
    check(Console.Execute("error('boom')") == false and Console.output[#Console.output].text:find("boom", 1, true) ~= nil, "console: runtime error is reported")
    local printed = print
    check(Console.Execute("print('hello', 42)") == true, "console: print works")
    check(print == printed, "console: the real print is put back")
    local found = false
    for _, l in ipairs(Console.output) do if l.kind == "print" and l.text:find("hello", 1, true) then found = true end end
    check(found, "console: print output is captured")
    check(Console.Execute("return player() ~= nil") == true and Console.output[#Console.output].text == "true", "console: player() shortcut")
    check(Console.Execute("return someUndefinedGlobal") == true, "console: unknown globals are nil, not an error")
    check(Console.Execute("   ") == false, "console: empty code is ignored")
    if not BARE then
        local E2 = M("modules/entities")
        cfg.values.spawnLimitNpc, cfg.values.spawnLimitVehicle = 12, 6     -- room for one more of each
        local q0 = #E2.queue
        check(Console.Execute("Character.Judy") == true and #E2.queue == q0 + 1, "console: a bare record name spawns it")
        check(Console.Execute(" Vehicle.v_fake_1 ") == true and E2.queue[#E2.queue].kind == "vehicle", "console: a bare vehicle record spawns a vehicle")
        E2.queue = {}
    end
    check(Console.Execute("Character.Missing_Record") == false, "console: an unknown bare name is still an ordinary Lua error")
    check(Console.Execute("math.pi") == true, "console: a real Lua value with a dot is not mistaken for a record")
    if Console.HasGuard() then
        local t0 = os.clock()
        check(Console.Execute("while true do end") == false, "console: endless loop is stopped")
        check(Console.output[#Console.output].text:find("too long", 1, true) ~= nil, "console: says why it stopped")
        print(string.format("endless-loop guard stopped the script after %.2f s", os.clock() - t0))
        check(Console.Execute("return 7") == true and Console.output[#Console.output].text == "7", "console: works again after the guard fired")
        -- A script that catches the guard's error and loops on must still be stopped.
        check(Console.Execute("while true do pcall(function() while true do end end) end") == false, "console: a loop that swallows errors is stopped too")
        check(Console.Execute("return 8") == true and Console.output[#Console.output].text == "8", "console: works again after a swallowing loop")
    else
        check(BARE, "the runaway-script guard is only missing in the bare profile")
    end
    for i = 1, 500 do Console.Execute("print(" .. i .. ")") end
    check(#Console.output <= 300, "console output is capped (" .. #Console.output .. " lines)")
    Console.code = "return 3"; Console.Run(); run(0.2)
    check(Console.history[1] == "return 3", "console: history kept")

    -- A page that throws half way through drawing must not leave ImGui open.
    local UI, Gui = M("modules/ui"), M("modules/gui")
    local before = Gui.UnwoundTotal()
    EXPECT_ERRORS = true
    local ok = UI.Guard("test page", function()
        Gui.BeginChild("##x", 0, 0, true); Gui.PushID(1); Gui.PushStyleColor(ImGuiCol.Text, 1, 1, 1, 1)
        if Gui.BeginTable("##t", 2) then error("page exploded") end
    end)
    EXPECT_ERRORS = false
    check(ok == false, "guard reports the failure")
    check(Gui.UnwoundTotal() == before + 4, "guard closed the four scopes the failing page left open (closed " .. (Gui.UnwoundTotal() - before) .. ")")
    checkStacks("after a failing page")
    cfg.settings.lastPage = "player"
    frame(); frame()
end

-- Stress: big databases, lots of frames, everything clicked, memory and time measured ------------------
if STRESS then
    local E = M("modules/entities")
    local cfg = M("modules/config").data
    local Catalog = M("modules/catalog")
    cfg.values.spawnLimitNpc, cfg.values.spawnLimitVehicle = 40, 15
    for _, c in ipairs(Catalog.all) do c:Start() end
    M("modules/pages/inventory").StartBuild()
    local worst, total, n = 0, 0, 0
    local function timed(dt)
        local t0 = os.clock()
        frame(dt)
        local ms = (os.clock() - t0) * 1000
        total, n = total + ms, n + 1
        if ms > worst then worst = ms end
    end
    local building = 0
    local busy
    repeat
        timed(0.016); building = building + 1
        busy = false
        for _, c in ipairs(Catalog.all) do if c.state == "building" then busy = true end end
    until not busy or building > 20000
    for _, c in ipairs(Catalog.all) do
        check(c.state == "ready", c.def.name .. " catalogue finished")
        print(string.format("catalogue %-10s %6d entries (%d skipped)", c.def.name, #c.items, c.skipped))
    end
    print(string.format("catalogues built over %d frames, worst frame %.1f ms", building, worst))
    check(worst < 60, "building big catalogues never stalls a frame (worst " .. string.format("%.1f", worst) .. " ms)")

    worst, total, n = 0, 0, 0
    for round = 1, 60 do
        for _, p in ipairs(pages) do
            cfg.settings.lastPage = p
            cfg.values.spawnerTab = (round % 4) + 1
            clickAll = (round % 2 == 0); timed(0.016); clickAll = false; timed(0.016)
        end
        for i = 1, 30 do E.Request("npc", "Character.fake_npc_" .. i, "spam"); E.Request("vehicle", "Vehicle.v_fake_" .. i, "spam") end
    end
    print(string.format("%d frames clicking everything: average %.2f ms, worst %.1f ms", n, total / n, worst))
    check(E.Count("npc") <= 40 and E.Count("vehicle") <= 15, "hard spawn caps hold under stress")
    check(worldCount() == #E.list, "no untracked entities left in the world (" .. worldCount() .. " vs " .. #E.list .. ")")
    check(total / n < 8, "average frame cost of the menu stays small (" .. string.format("%.2f", total / n) .. " ms)")

    -- memory: a long idle stretch on the heaviest page must not grow
    cfg.settings.lastPage = "spawner"; cfg.values.spawnerTab = 1
    for i = 1, 300 do frame(0.016) end
    collectgarbage(); collectgarbage()
    local m0 = collectgarbage("count")
    for i = 1, 3000 do frame(0.016) end
    collectgarbage(); collectgarbage()
    local m1 = collectgarbage("count")
    print(string.format("memory after 3000 idle frames: %.0f KB -> %.0f KB", m0, m1))
    check(m1 - m0 < 512, "no memory growth while idle (" .. string.format("%.0f", m1 - m0) .. " KB)")
    E.DespawnAll(); for i = 1, 30 do frame(0.016) end
    check(worldCount() == 0, "everything despawned at the end")
    finish()
end

local Features = M("modules/features")
for _, f in ipairs(Features.list) do Features.Set(f, true) end
for i = 1, 30 do frame(0.2) end
visitAll(false)
print("active after enable-all: " .. Features.CountActive())
for _, f in ipairs(Features.list) do Features.Set(f, false) end

for id, h in pairs(hotkeys) do guarded("hotkey " .. id, h.fn) end
for i = 1, 3 do frame() end
for _, o in ipairs(observers) do
    guarded("observer " .. o[1] .. "." .. o[2], o[3], magic("this"), magic("arg2"), function() return true end)
end

-- Graphics: presets, undo, FPS counter, benchmark ------------------------------------------------------
do
    local G = M("modules/pages/graphics")
    local F = M("modules/features")
    F.Set("fps", true)
    for i = 1, 120 do frame(1 / 72) end           -- ~1.7 s of 72 fps
    -- The click-everything pass above applied presets from the page itself: go back to the originals.
    if M("modules/config").data.values.graphicsUndo then G.Undo() end
    -- That pass also ticked the live "frame generation" checkbox before the (deferred) presets ran, so
    -- the snapshot it undid may have had it on. Start the checks below from the game's real default.
    settingsVars["/graphics/presets"].DLSSFrameGen.value = false
    settingsVars["/graphics/presets"].FrameGeneration.index = 0
    settingsState.restart = false
    local before = settingsVars["/graphics/presets"].DLSS.index
    G.ApplyPreset("balanced")
    check(settingsVars["/graphics/presets"].ResolutionScaling.values[settingsVars["/graphics/presets"].ResolutionScaling.index + 1] == "DLSS", "preset: upscaler set to DLSS")
    check(settingsVars["/graphics/presets"].DLSS.values[settingsVars["/graphics/presets"].DLSS.index + 1] == "Performance", "Balanced quality preset: DLSS Performance")
    check(settingsVars["/graphics/presets"].DLSS_BackendPreset.index == 1, "preset: Transformer model")
    check(settingsVars["/graphics/presets"].DLSSFrameGen.value == false, "Balanced preset: frame generation off")
    check(settingsVars["/graphics/presets"].FrameGeneration.index == 0, "Balanced preset: frame generation type Off")
    check(settingsVars["/graphics/advanced"].ScreenSpaceReflectionsQuality.index == 3, "preset: SSR High")
    check(settingsVars["/graphics/advanced"].Anisotropy.index == 3, "preset: 16x anisotropy (int list)")
    check(settingsState.confirms >= 1 and not settingsState.pending, "preset confirmed changes")
    check(settingsState.saves >= 1, "settings file save was requested")
    M("modules/pages/graphics").ApplyPreset("performance")
    check(settingsVars["/graphics/presets"].DLSSFrameGen.value == true, "Max FPS preset: frame generation on")
    check(settingsVars["/graphics/presets"].FrameGeneration.index == 1, "Max FPS preset: frame generation type set to DLSS (Off would switch it back off)")
    check(settingsState.restartDialogs >= 1 and not settingsState.restart, "restart-required change (frame generation) went through the game's restart prompt")
    check(settingsVars["/graphics/presets"].DLSS.values[settingsVars["/graphics/presets"].DLSS.index + 1] == "Performance", "second preset applied")
    G.Undo()
    check(settingsVars["/graphics/presets"].DLSS.index == before, "undo restored the ORIGINAL DLSS mode (from before the first preset)")
    check(settingsVars["/graphics/presets"].ResolutionScaling.index == 0, "undo restored upscaler Off")
    check(settingsVars["/graphics/advanced"].ScreenSpaceReflectionsQuality.index == 4, "undo restored SSR Ultra")
    check(settingsVars["/graphics/presets"].DLSSFrameGen.value == false, "undo restored frame gen off")
    check(settingsVars["/graphics/presets"].FrameGeneration.index == 0, "undo restored frame generation type Off")
    -- The page visits before this may have pressed the benchmark button: let that run end and start clean.
    for i = 1, 25 * 60 do guarded("onUpdate", events.onUpdate, 1 / 60) end
    M("modules/config").data.values.benchmarks = {}
    G.StartBenchmark()
    for i = 1, 25 * 60 do guarded("onUpdate", events.onUpdate, 1 / 60) end
    local res = M("modules/config").data.values.benchmarks
    check(res and #res == 1, "benchmark recorded one result")
    if res and res[1] then
        check(math.abs(res[1].avg - 60) < 1, "benchmark avg ~60 fps (got " .. string.format("%.1f", res[1].avg) .. ")")
    end
    -- Numbering carries on from results kept from an earlier session.
    if res and res[1] then
        res[1].label = "Run 7"
        res[2] = "junk"                                 -- a damaged entry must not break the count
        G.StartBenchmark()
        for i = 1, 25 * 60 do guarded("onUpdate", events.onUpdate, 1 / 60) end
        local newest = res[#res]
        check(type(newest) == "table" and newest.label == "Run 8", "benchmark numbering continues after kept results (got " .. tostring(type(newest) == "table" and newest.label) .. ")")
        for i = #res, 1, -1 do if type(res[i]) ~= "table" then table.remove(res, i) end end
    end
    M("modules/config").data.settings.lastPage = "graphics"
    clickAll = true; frame(); clickAll = false; frame()
    frame()
    G.DumpOptions()
    local f = io.open("graphics_options.json", "r")
    check(f ~= nil, "graphics options dump written")
    if f then f:close() end
end

local function deployed(stamp)
    if RELEASE then stamp = stamp:gsub("}%s*$", ',"release":true}') end
    local before = Loader.reloads
    writeFile("app/build.json", stamp)
    for i = 1, 8 do frame(0.2) end
    if RELEASE then
        check(Loader.reloads == before, "a release build does not reload by itself when files change")
        Loader.RequestReload("test")
        for i = 1, 3 do frame(0.2) end
    end
end
if RELEASE then
    check(Loader.autoReload == false and Loader.build and Loader.build.release == true, "the release stamp switches off watching for new builds")
end

-- Hot reload: good build ------------------------------------------------------------------------------
Features = M("modules/features")
Features.Set("godmode", true); Features.Set("slowmo", true)
for i = 1, 3 do frame() end
local adopt = 0
if not BARE then
    local E = M("modules/entities")
    E.DespawnAll(); for i = 1, 10 do frame(0.05) end
    E.Request("npc", "Character.Judy", "Judy", {}, 2); E.Request("vehicle", "Vehicle.v_fake_1", "car")
    check(E.Request("npc", "Character.Judy", "Judy", 5) == true, "a wrong options argument is tolerated")
    E.queue[#E.queue] = nil
    for i = 1, 60 do frame(0.05) end
    adopt = #E.list
    check(adopt == 3, "three entities alive before the hot reload (got " .. adopt .. ")")
end
local reloadsBefore = Loader.reloads
local oldApp = Loader.app
deployed('{"build":2,"time":"test","notes":"hot reload test"}')
check(Loader.reloads == reloadsBefore + 1, "good build was hot reloaded")
check(Loader.app ~= oldApp, "app instance was swapped")
check(#observers == observerCount, "no duplicate CET hooks after reload (" .. #observers .. " vs " .. observerCount .. ")")
check(not oldApp.modules["modules/features"].byId.godmode.enabled, "old build's features were unloaded")
check(M("modules/features").byId.godmode.enabled, "godmode restored in new build")
check(M("modules/features").byId.slowmo.enabled, "slowmo restored in new build")
if not BARE then
    check(#M("modules/entities").list == adopt, "new build picked the spawned entities up again (" .. #M("modules/entities").list .. " of " .. adopt .. ")")
    check(worldCount() == adopt, "hot reload neither lost nor duplicated entities")
    for _, e in ipairs(M("modules/entities").list) do
        check(type(e.record) == "string" and e.record:find("%.") ~= nil, "a picked-up spawn keeps its record ID (" .. tostring(e.record) .. ")")
        check(type(e.label) == "string" and e.label:sub(1, 5) == "Item ", "a picked-up spawn shows the game's name for it (" .. tostring(e.label) .. ")")
    end
    do
        local CoreM = M("modules/core")
        check(CoreM.DisplayName({ GetDisplayName = function() return "Judy" end }) == "Judy", "display name: a plain name is kept")
        check(CoreM.DisplayName({ GetDisplayName = function() return "" end }) == nil, "display name: empty gives nil")
        check(CoreM.DisplayName({ GetDisplayName = function() error("gone") end }) == nil, "display name: a failing entity gives nil")
        check(CoreM.DisplayName({ GetDisplayName = function() return "LocKey#47008" end }) ~= "LocKey#47008", "display name: a bare text reference is never shown")
    end
end
visitAll(false)

-- Hot reload: broken build must keep the old one running ------------------------------------------------
local worldPath = "app/modules/pages/world.lua"
local worldSrc = readAll(worldPath)
local goodApp = Loader.app
writeFile(worldPath, worldSrc .. "\nthis is not lua (\n")
EXPECT_ERRORS = true
deployed('{"build":3}')
EXPECT_ERRORS = false
check(Loader.app == goodApp, "broken build did not replace the running one")
check(Loader.error ~= nil, "loader reports the broken build")
check(M("modules/features").byId.godmode.enabled, "features still on after failed reload")
visitAll(false)

-- ...and recovers on the next good build
writeFile(worldPath, worldSrc)
deployed('{"build":4}')
check(Loader.error == nil, "loader error cleared after fixed build")
check(Loader.app ~= goodApp, "fixed build was loaded")
check(#observers == observerCount, "still no duplicate hooks")

-- Overlay closed, save unloaded/reloaded, shutdown ------------------------------------------------------
guarded("onOverlayClose", events.onOverlayClose)
for i = 1, 5 do frame() end

-- Movement, weapon tuning, bullet effects, builds, time lapse, entering vehicles -----------------------
if not CHAOS then
    local Core, F, cfg = M("modules/core"), M("modules/features"), M("modules/config").data
    local C, E = M("modules/pages/combat"), M("modules/entities")
    local function observer(class, method)
        for _, o in ipairs(observers) do if o[1] == class and o[2] == method then return o[3] end end
    end
    for _, f in ipairs(F.list) do if f.enabled then F.Set(f, false, true) end end

    -- Delayed actions
    local fired = 0
    Core.After(0.5, "test", function() fired = fired + 1 end)
    frame(0.2); check(fired == 0, "a delayed action waits for its time")
    frame(0.4); check(fired == 1, "a delayed action runs once its time has come")
    frame(0.4); check(fired == 1, "a delayed action runs only once")

    -- Noclip
    local onAction = observer("PlayerPuppet", "OnAction")
    check(onAction ~= nil, "noclip listens to the game's input actions")
    local function action(name, kind, value)
        return { GetName = function() return name end, GetType = function() return { value = kind } end,
                 GetValue = function() return value or 0 end }
    end
    local wasMounted = state.mounted
    state.mounted = false
    for i = 1, 20 do frame(0.02) end                       -- the cached "in vehicle" flag catches up
    state.trackTeleports, state.playerPos = true, nil
    world.gods = {}
    onAction(magic("this"), action("Forward", "BUTTON_PRESSED"))   -- input while noclip is off is ignored
    F.Set("noclip", true, true)
    check(world.gods.NightCityMenuFly == 1, "noclip protects the player while flying")
    local t0 = world.teleports
    frame(0.05)
    check(world.teleports == t0 + 1 and state.playerPos and math.abs(state.playerPos.y - 20) < 1e-6,
        "noclip hovers in place without input")
    onAction(magic("this"), action("Forward", "BUTTON_PRESSED"))
    for i = 1, 10 do frame(0.05) end
    local want = 20 + cfg.values.flySpeed * 0.5
    check(math.abs(state.playerPos.y - want) < 0.01, "noclip flies along the camera direction (y=" .. state.playerPos.y .. ", want " .. want .. ")")
    onAction(magic("this"), action("Forward", "BUTTON_RELEASED"))
    frame(0.05)
    check(math.abs(state.playerPos.y - want) < 0.01, "noclip stops when the key is released")
    onAction(magic("this"), action("Jump", "BUTTON_PRESSED"))
    frame(0.1)
    check(math.abs(state.playerPos.z - (30 + cfg.values.flySpeed * 0.1)) < 0.01, "Jump rises")
    onAction(magic("this"), action("Jump", "BUTTON_RELEASED"))
    onAction(magic("this"), action("MoveX", "AXIS_CHANGE", -1))
    local x0 = state.playerPos.x
    frame(0.1)
    check(math.abs(state.playerPos.x - (x0 - cfg.values.flySpeed * 0.1)) < 0.01, "a stick axis moves sideways")
    onAction(magic("this"), action("MoveX", "AXIS_CHANGE", 0))
    onAction(magic("this"), magic("garbage action"))                -- must be shrugged off
    state.playerPos = { x = 500, y = 500, z = 50 }                  -- something else teleports the player
    frame(0.05)
    check(math.abs(state.playerPos.x - 500) < 1e-6, "noclip follows a teleport made by something else")
    F.Set("noclip", false, true)
    local t1 = world.teleports
    frame(0.05)
    check(world.teleports == t1, "noclip stops moving the player when switched off")
    check(world.gods.NightCityMenuFly == 1, "still protected right after noclip is switched off")
    for i = 1, 35 do frame(0.2) end
    check(world.gods.NightCityMenuFly == 0, "landing protection is removed a few seconds later")
    state.trackTeleports, state.playerPos = false, nil

    -- Invulnerable vehicles and NPC Control each keep their own god mode on the same vehicle
    do
        local Ent = M("modules/entities")
        state.mounted = true
        world.gods = {}
        Ent.SetInvulnerable(vehicle, true)
        F.Set("vehgod", true, true)
        check(world.gods.NightCityMenuVehicle == 1, "vehgod protects a vehicle NPC Control already protects")
        F.Set("vehgod", false, true)
        check(world.gods.NightCityMenuNPC == 1, "switching vehgod off keeps NPC Control's protection")
        F.Set("vehgod", true, true)
        Ent.SetInvulnerable(vehicle, false)
        check(world.gods.NightCityMenuVehicle == 1, "NPC Control's switch-off keeps vehgod's protection")
        F.Set("vehgod", false, true)
        check(world.gods.NightCityMenuVehicle == 0 and world.gods.NightCityMenuNPC == 0, "both protections removed")
        state.mounted = false                          -- the noclip block left it off; restored at the end
    end

    -- Damage hook: one-hit kills and bullet effects
    local hook = observer("StatPoolsManager", "ApplyDamage;gameHitEventBoolarray<SDamageDealt>")
    check(hook ~= nil, "damage hook installed")
    local function hit(kind, target)
        local vals = { 10 }
        return {
            target = target,
            attackData = { GetInstigator = function() return player end, GetAttackType = function() return kind end },
            attackComputed = { GetAttackValues = function() return vals end, SetAttackValues = function(_, v) vals = v end },
        }, function() return vals[1] end
    end
    local npc = world.street[903].handle
    local ev, value = hit("Ranged", npc)
    hook(ev); check(value() == 10, "damage untouched with everything off")
    F.Set("onehit", true, true)
    ev, value = hit("Ranged", npc); hook(ev)
    check(value() == 10000, "one-hit kills multiplies damage by 1000 (got " .. tostring(value()) .. ")")
    F.Set("onehit", false, true)

    cfg.values.bulletEffect = 6                                     -- Shock (status effect)
    F.Set("bulletfx", true, true)
    local s0, a0 = world.statuses, world.attacks
    hook((hit("Ranged", npc)))
    check(world.statuses == s0, "the effect is not applied inside the damage code")
    frame(0.02)
    check(world.statuses == s0 + 1 and world.lastStatus == "BaseStatusEffect.Electrocuted", "status bullet effect applied on the next update")
    hook((hit("Ranged", npc))); frame(0.02)
    check(world.statuses == s0 + 1, "bullet effects are rate limited")

    -- Hits: nothing is noted while the toggles are off; then hits, damage and the best hit are counted
    do
        local VH = M("modules/pages/visuals")
        VH.ResetStats()
        hook((hit("Ranged", npc))); frame(0.02)
        check(VH.hits.stats.hits == 0, "hits: nothing is counted while the hit toggles are off")
        if not BARE then
            for _, id in ipairs({ "hitmarker", "dmgnumbers", "combatstats" }) do F.Set(id, true, true) end
            hook((hit("Ranged", npc))); hook((hit("Ranged", npc)))
            check(VH.hits.stats.hits == 0 and #VH.hits.queue == 2, "hits: the damage code only leaves a note")
            frame(0.02)
            check(VH.hits.stats.hits == 2 and VH.hits.stats.damage == 20 and VH.hits.stats.best == 10, "hits: hits, damage and the best hit are counted on the next update")
            check(#VH.hits.numbers == 2 and VH.hits.numbers[1].text == "10", "hits: each hit gets a damage number")
            check(VH.Dps() == 4, "hits: damage per second covers the last five seconds")
            VH.OnHit(0 / 0, nil, nil); VH.OnHit(-5, nil, nil); VH.OnHit("x", nil, nil); frame(0.02)
            check(VH.hits.stats.hits == 5 and VH.hits.stats.damage == 20, "hits: a damage value that is not a usable number counts as 0")
            for i = 1, 30 do frame(0.1) end
            check(#VH.hits.numbers == 0, "hits: damage numbers fade away")
            VH.ResetStats()
            check(VH.hits.stats.hits == 0 and VH.Dps() == 0, "hits: Reset clears the statistics")
            for _, id in ipairs({ "hitmarker", "dmgnumbers", "combatstats" }) do F.Set(id, false, true) end
        end
        check(VH.Short(950) == "950" and VH.Short(12345) == "12.3k" and VH.Short(1200000) == "1.2M", "hits: big numbers are shortened")
    end
    frame(0.3)
    hook((hit("Explosion", npc))); frame(0.02)
    check(world.statuses == s0 + 1, "explosion damage does not trigger another effect")
    hook((hit("Ranged", player))); frame(0.02)
    check(world.statuses == s0 + 1, "hits on the player trigger nothing")

    cfg.values.bulletEffect = 1                                     -- Frag explosion
    frame(0.3)
    hook((hit("Ranged", npc))); frame(0.02)
    check(world.attacks == a0 and C.fx.tooClose >= 1, "no blast on a target right next to the player")
    state.playerPos = { x = 100, y = 100, z = 30 }
    frame(0.3)
    local expectBefore, n0 = EXPECT_ERRORS, #EXPECTED
    if BARE then EXPECT_ERRORS = true end                           -- the menu reports this failure, as it should
    hook((hit("Ranged", npc))); frame(0.02)
    if BARE then
        check(world.attacks == a0, "bare: no blast function")
        for i = 1, 4 do frame(0.3); hook((hit("Ranged", npc))); frame(0.02) end
        EXPECT_ERRORS = expectBefore
        check(#EXPECTED - n0 == 2, "bare: the failure is logged once, then the switch-off is announced (" .. (#EXPECTED - n0) .. ")")
        for i = #EXPECTED, n0 + 1, -1 do table.remove(EXPECTED, i) end
        check(not F.byId.bulletfx.enabled, "bare: bullet effects switch themselves off when the effect cannot work")
    else
        check(world.attacks == a0 + 1 and world.impulses >= 1, "blast bullet effect spawns an attack on the target")
    end
    state.playerPos = nil
    F.Set("bulletfx", false, true)

    -- Weapon builds
    cfg.weaponBuilds = {}
    cfg.values.fireRate = 7.5
    F.Set("firerate", true, true); F.Set("multishot", true, true)
    check(C.SaveBuild("  Test build ") == true and #cfg.weaponBuilds == 1 and cfg.weaponBuilds[1].name == "Test build", "weapon build saved")
    check(C.SaveBuild("") == false, "a build needs a name")
    F.Set("firerate", false, true); F.Set("multishot", false, true); F.Set("fastreload", true, true)
    cfg.values.fireRate = 2
    check(C.ApplyBuild(1) == true, "weapon build applied")
    check(F.byId.firerate.enabled and F.byId.multishot.enabled and not F.byId.fastreload.enabled and cfg.values.fireRate == 7.5,
        "applying a build restores its switches and sliders")
    C.SaveBuild("Test build"); check(#cfg.weaponBuilds == 1, "saving under the same name replaces the build")
    check(C.ApplyBuild(99) == false, "applying a missing build does nothing")
    C.DeleteBuild(1); check(#cfg.weaponBuilds == 0, "weapon build deleted")
    cfg.weaponBuilds = { "garbage", { name = "broken" } }
    C.ApplyBuild(1); C.ApplyBuild(2)                                 -- must not throw on a damaged config
    cfg.weaponBuilds = {}
    for _, f in ipairs(F.list) do if f.enabled then F.Set(f, false, true) end end

    -- Time lapse and freeze exclude each other
    F.Set("freezetime", true, true); F.Set("timelapse", true, true)
    check(not F.byId.freezetime.enabled and F.byId.timelapse.enabled, "time lapse switches the freeze off")
    for i = 1, 5 do frame(0.1) end
    F.Set("freezetime", true, true)
    check(not F.byId.timelapse.enabled, "freezing time switches the time lapse off")
    F.Set("freezetime", false, true)

    -- Aim powers
    local s1, a1 = world.statuses, world.attacks
    C.Power("shock"); frame(0.02)
    check(world.statuses == s1 + 1 and world.lastStatus == "BaseStatusEffect.Electrocuted", "Shock power hits the NPC under the crosshair")
    C.Power("blast"); frame(0.02)
    check(world.attacks == a1, "Blast power refuses a target right next to the player")
    state.playerPos = { x = 100, y = 100, z = 30 }
    if not BARE then
        C.Power("blast"); frame(0.02)
        check(world.attacks == a1 + 1, "Blast power spawns an attack on a distant target")
    end
    state.playerPos = nil
    local k0 = world.kills
    C.Power("kill"); frame(0.02)
    check(world.kills == k0 + 1, "Kill power kills the NPC under the crosshair")
    C.Power("nonsense"); frame(0.02)                               -- unknown power: ignored

    -- Auras
    for _, e in pairs(world.street) do e.att = "AIA_Neutral" end
    world.street[904].att = "AIA_Hostile"
    local k1 = world.kills
    F.Set("killaura", true, true)
    for i = 1, 4 do frame(0.2) end
    check(world.street[904].dead == true and not world.street[905].dead, "kill aura kills hostile NPCs and nobody else")
    F.Set("killaura", false, true)
    local f0, u0 = world.freezes, world.unfreezes
    F.Set("freezeaura", true, true)
    for i = 1, 4 do frame(0.2) end
    check(world.freezes >= f0 + 5, "freeze aura freezes the NPCs around the player (" .. (world.freezes - f0) .. ")")
    local f1 = world.freezes
    for i = 1, 6 do frame(0.2) end
    check(world.freezes == f1, "freeze aura freezes each NPC only once")
    F.Set("freezeaura", false, true)
    check(world.unfreezes >= u0 + 5, "switching the freeze aura off thaws them")

    -- Stealth and senses
    F.Set("invisible", true, true)
    check(state.invisible == true, "invisibility is switched on for the player")
    F.Set("invisible", false, true)
    check(state.invisible == false, "invisibility is switched off again")
    local g0 = world.tags
    F.Set("tagnpcs", true, true)
    for i = 1, 5 do frame(0.5) end
    check(world.tags == g0 + 5, "nearby NPCs are outlined once each (" .. (world.tags - g0) .. ")")
    F.Set("tagnpcs", false, true)
    check(world.tags == g0, "outlines are removed when the option is switched off")
    -- A game where tagging fails: the option announces that and switches itself off.
    state.noTagging = true
    local expectTag, nTag = EXPECT_ERRORS, #EXPECTED
    EXPECT_ERRORS = true
    F.Set("tagnpcs", true, true)
    for i = 1, 5 do frame(0.5) end
    EXPECT_ERRORS = expectTag
    check(#EXPECTED - nTag == 1, "the tagging failure is announced once (" .. (#EXPECTED - nTag) .. ")")
    for i = #EXPECTED, nTag + 1, -1 do table.remove(EXPECTED, i) end
    check(not F.byId.tagnpcs.enabled, "the outline option switches itself off when tagging does not work")
    state.noTagging = false

    -- No netrunner trace: both hooks pass straight through while off, and only the trace is stopped while on
    do
        local reveal = observer("NPCPuppet", "RevealPlayerPositionIfNeeded;ScriptedPuppetEntityIDBool")
        local onHack = observer("PlayerPuppet", "OnHackTargetEvent")
        check(reveal ~= nil and onHack ~= nil, "trace: both game functions are hooked at start")
        if reveal and onHack then
            local calls, got = 0, 0
            local function original(...) calls = calls + 1; got = select("#", ...); return true end
            local traceEvt = { settings = { isRevealPositionAction = true } }
            local otherEvt = { settings = { isRevealPositionAction = false } }
            check(reveal(magic("npc"), magic("playerId"), false, original) == true and calls == 1 and got == 3,
                "trace off: the reveal check runs the game's own code with all its arguments")
            check(reveal(magic("npc"), magic("playerId"), original) == true and calls == 2 and got == 2,
                "trace off: the reveal check also passes through without the optional argument")
            check(onHack(player, traceEvt, original) == true and calls == 3, "trace off: a trace event reaches the player")
            F.Set("notrace", true, true)
            check(reveal(magic("npc"), magic("playerId"), false, original) == false and calls == 3, "trace on: a quickhack starts no trace")
            check(onHack(player, traceEvt, original) == false and calls == 3, "trace on: a trace event is dropped")
            do
                local seenEvent, seenCheck = false, false
                for _, l in ipairs(Core.log) do
                    if l.text:find("blocked a netrunner trace on you (1 so far)", 1, true) then seenEvent = true end
                    if l.text:find("not to start a trace after a quickhack (1 so far)", 1, true) then seenCheck = true end
                end
                check(seenEvent and seenCheck, "trace on: each kind of stop is written to the log with its count")
                local before = #Core.log
                onHack(player, traceEvt, original)
                check(#Core.log == before, "trace on: a second trace right after does not add another log line")
            end
            check(onHack(player, otherEvt, original) == true and calls == 4, "trace on: other hack events still reach the player")
            check(onHack(player, magic("odd event"), original) == true and calls == 5, "trace on: an event that cannot be read is passed on")
            F.Set("notrace", false, true)
            check(reveal(magic("npc"), magic("playerId"), true, original) == true and calls == 6, "trace switched off: the game's code runs again")
            check(onHack(player, traceEvt, original) == true and calls == 7, "trace switched off: trace events reach the player again")
        end
    end

    -- Vehicles: missile refill and light colour
    do
        local V = M("modules/pages/vehicles")
        local mountedBefore = state.mounted
        local MISSILES = "gamedataStatPoolType.VehicleMissileLauncherCharges"
        local function refills(hash) return world.refills[MISSILES .. "@" .. hash] or 0 end
        state.mounted = true
        for i = 1, 3 do frame(0.05) end
        world.refills = {}
        F.Set("vehmissiles", true, true)
        for i = 1, 4 do frame(0.3) end
        check(refills(1) >= 3 and refills(7) >= 3, "missiles: charges refilled while driving (player " .. refills(1) .. ", vehicle " .. refills(7) .. ")")
        world.vehicleHasNoPools, world.refills = true, {}
        for i = 1, 4 do frame(0.3) end
        check(refills(7) == 0 and refills(1) >= 3, "missiles: a holder without the pool is left alone")
        world.vehicleHasNoPools = nil
        state.mounted, world.refills = false, {}
        for i = 1, 4 do frame(0.3) end
        check(refills(1) == 0 and refills(7) == 0, "missiles: nothing is refilled on foot")
        F.Set("vehmissiles", false, true)
        state.mounted, world.refills = true, {}
        for i = 1, 4 do frame(0.3) end
        check(refills(1) == 0 and refills(7) == 0, "missiles: nothing is refilled once switched off")

        local r1, g1, b1 = V.Hue(0); local r2, g2, b2 = V.Hue(0.5); local r3, g3, b3 = V.Hue(0.25)
        check(r1 == 255 and g1 == 0 and b1 == 0 and r2 == 0 and g2 == 255 and b2 == 255 and r3 == 128 and g3 == 255 and b3 == 0,
            "lights: the rainbow goes red, yellow-green, cyan")
        state.lightSets, state.lightResets = 0, 0
        cfg.values.vehLightRainbow = false
        cfg.values.vehLightR, cfg.values.vehLightG, cfg.values.vehLightB = 1, 0, 0.5
        F.Set("vehlights", true, true)
        frame(0.06)
        check(state.lightSets == 1 and state.lightColor and state.lightColor[1] == 255 and state.lightColor[2] == 0 and state.lightColor[3] == 128,
            "lights: the chosen colour is put on the vehicle")
        for i = 1, 5 do frame(0.06) end
        check(state.lightSets == 1, "lights: a fixed colour is not sent again on every update (" .. state.lightSets .. ")")
        for i = 1, 15 do frame(0.06) end
        check(state.lightSets == 2, "lights: a fixed colour is put on again after a second (" .. state.lightSets .. ")")
        cfg.values.vehLightG = 1
        frame(0.06)
        check(state.lightSets == 3 and state.lightColor[2] == 255, "lights: a new colour shows on the next update")
        cfg.values.vehLightRainbow, cfg.values.vehLightCycle = true, 6
        local seen, n = {}, 0
        local before = state.lightSets
        for i = 1, 10 do
            frame(0.06)
            local k = table.concat(state.lightColor, ",")
            if not seen[k] then seen[k] = true; n = n + 1 end
        end
        check(state.lightSets == before + 10 and n == 10, "lights: the rainbow changes colour on every update (" .. n .. " colours)")
        -- Left behind: switching off still puts the normal colour back
        state.mounted = false
        frame(0.06)
        world.street[7] = { handle = vehicle }
        F.Set("vehlights", false, true)
        world.street[7] = nil
        check(state.lightResets == 1, "lights: switching off resets a vehicle the player has left (" .. state.lightResets .. ")")
        check(next(V.lights.touched) == nil, "lights: the vehicles are forgotten once reset")
        state.mounted = true
        F.Set("vehlights", true, true)
        frame(0.06)
        F.Set("vehlights", false, true)
        check(state.lightResets == 2, "lights: switching off resets the vehicle the player is in")
        local sets = state.lightSets
        for i = 1, 5 do frame(0.06) end
        check(state.lightSets == sets, "lights: nothing is recoloured once switched off")
        F.Set("vehlights", true, true); frame(0.06)
        F.DisableAll()
        check(state.lightResets == 3, "lights: Disable all resets them too")
        F.lastPanic = nil
        cfg.values.vehLightRainbow = false
        state.mounted = mountedBefore
    end

    -- Crafting specs: learned a slice per update, already known ones skipped, undo hides them again
    do
        local P = M("modules/pages/progression")
        local CoreM = M("modules/core")
        local function lastLog() local l = CoreM.log[#CoreM.log]; return l and l.text or "" end
        local function learnedCount() local n = 0 for _ in pairs(world.recipes) do n = n + 1 end return n end
        for i = 1, 100 do if not P.craft.job then break end frame(0.02) end
        world.recipes, world.hiddenRecipes, world.given = { ["Items.Crafted_1"] = true }, 0, 0
        P.craft.added = {}
        P.LearnAllRecipes()
        frame(0.02)
        check(P.craft.job ~= nil and learnedCount() < 30, "crafting: specs are learned over several updates, not in one (" .. learnedCount() .. " after one)")
        for i = 1, 10 do frame(0.02) end
        check(P.craft.job == nil, "crafting: the job finishes")
        check(learnedCount() == 57 and #P.craft.added == 56, "crafting: every spec but the outdated ones learned (" .. learnedCount() .. ", " .. #P.craft.added .. " new)")
        check(lastLog():find("Learned 56", 1, true) ~= nil and lastLog():find("1 already known", 1, true) ~= nil, "crafting: the toast gives the count (" .. lastLog() .. ")")
        P.LearnAllRecipes()
        for i = 1, 10 do frame(0.02) end
        check(lastLog():find("Learned 0", 1, true) ~= nil and lastLog():find("57 already known", 1, true) ~= nil, "crafting: a second run skips what is known (" .. lastLog() .. ")")
        check(#P.craft.added == 56, "crafting: the undo list keeps the first run's specs")
        P.HideLearnedRecipes(); frame(0.02)
        check(world.hiddenRecipes == 56 and #P.craft.added == 0, "crafting: Hide them again hides exactly the specs that were added (" .. world.hiddenRecipes .. ")")
        -- Craft book that refuses: the spec items are given instead
        world.recipes, world.noAddRecipe = {}, true
        P.LearnAllRecipes()
        for i = 1, 10 do frame(0.02) end
        check(P.craft.job == nil and world.given == N_RECIPES, "crafting: without a usable craft book every spec item is given (" .. world.given .. ")")
        check(lastLog():find("Gave 60", 1, true) ~= nil, "crafting: the toast says the items were given (" .. lastLog() .. ")")
        world.noAddRecipe = nil
        -- A load stops a running job
        P.LearnAllRecipes(); frame(0.02)
        check(P.craft.job ~= nil, "crafting: a job is running")
        CoreM.sessionKey = "another save"; frame(0.02)
        check(P.craft.job == nil and #P.craft.added == 0, "crafting: loading another save stops the job and forgets the undo list")
    end

    -- Travel
    local T = M("modules/pages/teleport")
    check(T.ToPin() == false, "no map pin remembered yet")
    local onPin = observer("gameuiWorldMapMenuGameController", "TrackCustomPositionMappin")
    check(onPin ~= nil, "the world map is observed for pins")
    onPin({ selectedMappin = { GetMappin = function() return { GetWorldPosition = function() return { x = 300, y = -200, z = 12 } end } end } })
    onPin(magic("map controller"))                                 -- a pin that cannot be read changes nothing
    check(T.travel.pin and T.travel.pin.x == 300, "the pin's position is remembered")
    state.trackTeleports = true
    world.gods = {}
    T.ToPin()
    check(state.playerPos and state.playerPos.x == 300 and state.playerPos.y == -200 and state.playerPos.z > 12, "teleported to the map pin, slightly above it")
    check(world.gods.NightCityMenuTravel == 1, "protected right after a pin teleport")
    -- A waypoint tracked on the map is read from the game itself, whatever the map screen reported.
    world.trackedPin = { x = 50, y = 60, z = 7 }
    T.ToPin()
    check(state.playerPos and state.playerPos.x == 50 and state.playerPos.y == 60, "teleported to the waypoint tracked on the map")
    check(T.Pin().x == 50, "the tracked waypoint is the pin shown")
    world.trackedPin = { x = 0, y = 0, z = 0 }
    check(T.Pin().x == 300, "an empty tracked pin falls back to the last one placed")
    world.trackedPin = nil
    for i = 1, 60 do frame(0.2) end
    check(world.gods.NightCityMenuTravel == 0, "pin teleport protection ends")
    state.playerPos = { x = 0, y = 0, z = 0 }
    state.lookAt = { x = 0, y = 50, z = 0 }
    T.ToLook()
    check(math.abs(state.playerPos.y - 49) < 0.01, "teleport to where I look stops one metre short (y=" .. state.playerPos.y .. ")")
    state.lookAt = { x = 0, y = 0, z = 0 }
    local before = state.playerPos.y
    T.ToLook()
    check(state.playerPos.y == before, "looking at nothing teleports nowhere")
    state.lookAt = nil
    T.ToLook()
    state.trackTeleports, state.playerPos = false, nil

    -- Squads
    if not BARE then
        local S = M("modules/pages/spawner")
        E.DespawnAll(); for i = 1, 5 do frame(0.1) end
        cfg.values.spawnLimitNpc = 12
        local queued = S.SpawnSquad(1)
        check(queued >= 2, "a squad preset queues its members (" .. queued .. ")")
        for i = 1, 160 do frame(0.05) end                       -- (the spawn queue pauses at very low frame rates)
        check(E.Count("npc") == queued, "squad members spawned (" .. E.Count("npc") .. " of " .. queued .. ")")
        local c0 = world.commands
        S.SquadDo("Following", E.FollowPlayer); frame(0.02)
        check(world.commands == c0 + queued, "a squad order reaches every member")
        world.street[905].att = "AIA_Neutral"
        S.SquadAttack(); frame(0.02)
        check(world.street[901].att == "AIA_Hostile", "squad attack marks the looked-at NPC hostile")
        S.DismissSquad(); for i = 1, 5 do frame(0.1) end
        check(E.Count("npc") == 0, "squad dismissed")
        check(S.SpawnSquad(99) == 0, "unknown squad preset does nothing")
    end

    -- Chaos
    local W2 = M("modules/pages/world")
    for _, e in pairs(world.street) do e.att = "AIA_Neutral"; e.dead = nil end
    world.riot = 0
    W2.Chaos("riot"); frame(0.02)
    check(world.riot == 20, "riot turns every nearby NPC against every other (5 NPCs = 20 links, got " .. world.riot .. ")")
    local s2 = world.statuses
    W2.Chaos("knockdown"); frame(0.02)
    check(world.statuses == s2 + 5, "mass knockdown reaches every nearby NPC")
    W2.Chaos("purge"); frame(0.02)
    check(world.street[902].att == "AIA_Hostile" and world.street[905].att == "AIA_Hostile", "purge turns the street hostile to the player")
    for _, e in pairs(world.street) do e.att = "AIA_Neutral" end
    world.cars[1] = fakeEntity({ hash = 5001 }, "vehicle", "Vehicle.v_fake_2")
    world.cars[2] = fakeEntity({ hash = 5002 }, "vehicle", "Vehicle.v_fake_3")
    local x0 = world.exploded
    W2.Chaos("vehicles"); frame(0.02)
    check(world.exploded == x0 + 2, "every nearby vehicle is blown up (" .. (world.exploded - x0) .. ")")
    W2.Chaos("nonsense"); frame(0.02)

    -- Vehicle tools
    local V = M("modules/pages/vehicles")
    check(E.ExplodeVehicle(world.cars[1].handle) == true and world.exploded == x0 + 3, "a single vehicle can be blown up")
    world.cars = {}
    local e0, b0, r0 = world.engine, world.brakes, world.sirens
    -- (the mock's own vehicle has no engine functions: these must fail politely, not throw)
    V.Engine(true); V.Brake(); V.Sirens(true); frame(0.02)
    local mp = world.mounts
    local okSeat = pcall(E.EnterVehicle, fakeEntity({ hash = 5003 }, "vehicle", "Vehicle.v_fake_4").handle, "seat_front_right")
    check(okSeat == false and world.mounts == mp, "the mock rejects a seat it does not know (passenger seat is passed through)")

    -- Doors, lights, horn, radio: with no vehicle around these warn, with the mock's vehicle they must not throw
    V.Doors(true); V.Windows(false); V.Lights(true); V.Horn(); V.Radio(true); V.NextStation(); V.Station(3); V.Station(99)
    for i = 1, 4 do frame(0.6) end
    check(#V.STATIONS == 15, "the radio station list has the game's 15 stations")

    -- Jump styles exclude each other
    F.Set("doublejump", true, true); F.Set("chargejump", true, true)
    check(F.byId.chargejump.enabled and not F.byId.doublejump.enabled, "charged jump switches double jump off")
    F.Set("doublejump", true, true)
    check(F.byId.doublejump.enabled and not F.byId.chargejump.enabled, "double jump switches charged jump off")
    F.Set("doublejump", false, true); F.Set("airdash", true, true); F.Set("airdash", false, true)
    F.Set("xpmult", true, true); F.Set("xpmult", false, true)

    -- Config: a hand-edited file is made safe, an unreadable one is kept aside, Reset keeps the player's own data
    do
        local Cfg, CoreM = M("modules/config"), M("modules/core")
        local live = Cfg.data
        local had = io.open("config.json", "r")
        local original = had and had:read("*a") or nil
        if had then had:close() end

        writeFile("config.json", '{"schema":3,"settings":{"theme":"x","fontScale":9,"hudCorner":7},"values":{"flySpeed":"20","damageMultiplier":0,"lootCount":500},'
            .. '"locations":[{"name":"ok","x":1,"y":2,"z":3},{"name":"broken","x":"a"},{"x":4,"y":5,"z":6}],"snippets":5}')
        local d = Cfg.Load()
        check(d.settings.theme == 8 and d.settings.fontScale == 1.5 and d.settings.hudCorner == 3, "config: bad settings are replaced or clamped")
        check(d.values.flySpeed == 15 and d.values.damageMultiplier == 1 and d.values.lootCount == 30, "config: bad values are replaced or clamped")
        check(#d.locations == 2 and d.locations[2].name == "Location 2", "config: unusable locations are dropped, missing names filled in")
        check(type(d.snippets) == "table", "config: a section of the wrong type is replaced")
        check(Cfg.loadError == nil, "config: a readable file is not reported as broken")

        writeFile("config.json", '{"settings": {"theme": 3,')
        Cfg.Load()
        check(type(Cfg.loadError) == "string", "config: an unreadable file is reported")
        local bad = io.open("config.bad.json", "r")
        check(bad ~= nil and bad:read("*a") == '{"settings": {"theme": 3,', "config: an unreadable file is kept as config.bad.json")
        if bad then bad:close() end
        os.remove("config.bad.json")

        -- A save goes through a temporary file and leaves the previous file as a backup to fall back on
        Cfg.data = Cfg.Load()
        Cfg.data.values.flySpeed = 31; check(Cfg.Save(), "config: saving works")
        Cfg.data.values.flySpeed = 32; check(Cfg.Save(), "config: saving twice works")
        check(readAll("config.json"):find('"flySpeed":32', 1, true) ~= nil, "config: the newest save is the config file")
        check(readAll("config.bak.json"):find('"flySpeed":31', 1, true) ~= nil, "config: the save before it is kept as the backup")
        check(io.open("config.tmp.json", "r") == nil, "config: no temporary file is left behind")
        writeFile("config.json", '{"values": {"flySp')
        local restored = Cfg.Load()
        check(restored.values.flySpeed == 31, "config: an unreadable file falls back to the backup")
        check(type(Cfg.loadError) == "string" and Cfg.loadError:find("copy from before", 1, true) ~= nil, "config: falling back to the backup is reported")
        os.remove("config.json")
        check(Cfg.Load().values.flySpeed == 31 and Cfg.loadError == nil, "config: a missing file with a backup (interrupted save) uses the backup quietly")
        os.remove("config.bad.json"); os.remove("config.bak.json")

        Cfg.data = live
        CoreM.config = live
        Cfg.loadError = nil
        if original then writeFile("config.json", original) else os.remove("config.json") end

        local locs, same = #live.locations, live
        table.insert(live.locations, { name = "keep me", x = 1, y = 2, z = 3, yaw = 0 })
        live.values.flySpeed = 99
        Cfg.Reset()
        check(Cfg.data == same and CoreM.config == same, "config: Reset keeps the same table, so nothing holds a stale copy")
        check(Cfg.data.values.flySpeed == 15 and Cfg.data.schema == 3, "config: Reset restores defaults and the current schema")
        check(#Cfg.data.locations == locs + 1, "config: Reset keeps saved locations")
        table.remove(Cfg.data.locations)
    end

    -- Spawner: separate requests do not share a spot
    if not BARE then
        local E3 = M("modules/entities")
        local before = #E3.queue
        if E3.Request("npc", "Character.Judy", "a", {}, 1) and E3.Request("npc", "Character.Judy", "b", {}, 1) then
            check(E3.queue[#E3.queue].slot ~= E3.queue[#E3.queue - 1].slot, "spawner: two requests get different slots")
        end
        for i = #E3.queue, before + 1, -1 do table.remove(E3.queue, i) end
    end

    -- Stop time and slow motion exclude each other; body bonuses and cooldown toggles switch cleanly
    F.Set("slowmo", true, true); F.Set("stoptime", true, true)
    check(F.byId.stoptime.enabled and not F.byId.slowmo.enabled, "stop time switches slow motion off")
    F.Set("slowmo", true, true)
    check(F.byId.slowmo.enabled and not F.byId.stoptime.enabled, "slow motion switches stop time off")
    F.Set("slowmo", false, true)
    for _, id in ipairs({ "bonushealth", "bonusarmor", "bonusram", "hackcooldown", "cwcooldown" }) do
        F.Set(id, true, true); frame(0.02)
        check(F.byId[id].enabled, id .. " switches on")
        F.Set(id, false, true)
    end
    cfg.settings.hudInfo = true
    for i = 1, 20 do frame(0.02) end
    cfg.settings.hudInfo = false

    -- Aim & ESP: the projection maths, and the three toggles running over the street without an error
    local VZ = M("modules/pages/visuals")
    local c = VZ.camera
    c.x, c.y, c.z, c.fx, c.fy, c.fz, c.rx, c.ry, c.rz, c.ux, c.uy, c.uz = 0, 0, 0, 0, 1, 0, 1, 0, 0, 0, 0, 1
    c.sw, c.sh, c.scale = 1920, 1080, 1000
    local px, py = VZ.Project(0, 10, 0)
    check(px == 960 and py == 540, "a point straight ahead lands in the middle of the screen")
    px, py = VZ.Project(1, 10, 1)
    check(px == 1060 and py == 440, "right of the camera is right on screen, above it is up")
    check(VZ.Project(0, -5, 0) == nil, "a point behind the camera is not drawn")
    for _, bone in ipairs(VZ.BONES) do
        local a, b = false, false
        for _, j in ipairs(VZ.JOINTS) do a = a or j == bone[1]; b = b or j == bone[2] end
        check(a and b, "skeleton line " .. bone[1] .. "-" .. bone[2] .. " joins two known joints")
    end
    for _, id in ipairs(BARE and { "aimbot", "chams" } or { "aimbot", "esp", "chams" }) do F.Set(id, true, true) end
    cfg.values.aimMode, cfg.values.espWho, cfg.values.chamsWho = 2, 2, 2
    for i = 1, 40 do frame(0.05) end
    if not BARE then check(F.byId.esp.enabled, "ESP stays on while it draws") end
    check(F.byId.aimbot.enabled, "the aimbot stays on while it runs")
    for _, id in ipairs({ "aimbot", "esp", "chams" }) do F.Set(id, false, true) end
    check(VZ.aim.held == false, "the aimbot gives the camera back when it is switched off")

    -- The aimbot's turning, run against the game as it was measured: a body turn is 0.92 done on the
    -- next picture and 0.98 on the one after, the view is held level on the picture after a turn is
    -- asked for, and the camera's own turn and tilt show at once.
    do
        local CoreA = M("modules/core")
        local realEuler, realAdjust, realEvent = EulerAngles, AdjustTransformWithDurations, PSMPostponedParameterScriptable
        local function simulate(rate, height, seconds)
            local aimS = VZ.aim
            for _, key in ipairs({ "camYaw", "pendingBack", "wYaw", "wPitch", "cmdPitch", "extra", "steerYaw", "steerPitch",
                "offYaw", "offPitch", "handAt", "handFrame", "noCamTurn", "noKick", "kick", "setPitch", "setCos", "native", "nativeOn" }) do aimS[key] = nil end
            aimS.held, aimS.frame = false, 0
            local body, camYaw, tilt, setPitch = 0, 0, 0, 0
            local turns, asked = {}, 0
            EulerAngles = { new = function(_, pitch, yaw) local e = { pitch = pitch, yaw = yaw }; e.ToQuat = function() return e end; return e end }
            AdjustTransformWithDurations = { new = function()
                return { SetPosition = function() end, SetSlideDuration = function() end, SetRotationDuration = function() end,
                    SetRotation = function(self, q) self.yaw = q.yaw end }
            end }
            PSMPostponedParameterScriptable = { new = function() return {} end }
            local camera = { pitchMin = -80, pitchMax = 80, SetLocalOrientation = function(_, q) camYaw, tilt = q.yaw, q.pitch end }
            local player
            player = {
                GetFPPCameraComponent = function() return camera end,
                GetWorldForward = function() return { x = -math.sin(math.rad(body)), y = math.cos(math.rad(body)), z = 0 } end,
                GetWorldPosition = function() return { x = 0, y = 0, z = 0 } end,
                GetActiveWeapon = function() return nil end,
                QueueEvent = function(_, event)
                    asked = asked + 1
                    turns[#turns + 1] = { from = body, by = (event.value.yaw - body + 180) % 360 - 180, age = 0 }
                end,
            }
            local dt, t, stats = 1 / 60, 0, { n = 0, yaw = 0, pitch = 0, maxPitch = 0, maxCam = 0, maxYaw = 0 }
            local viewYaw, viewPitch = 0, 0
            for i = 1, math.floor(seconds / dt) do
                t = t + dt
                CoreA.time = (CoreA.time or 0) + dt
                local angle = rate * t
                local x, y, z = -math.sin(math.rad(angle)) * 10, math.cos(math.rad(angle)) * 10, height
                c.x, c.y, c.z = 0, 0, 0
                c.fx = -math.sin(math.rad(viewYaw)) * math.cos(math.rad(viewPitch))
                c.fy = math.cos(math.rad(viewYaw)) * math.cos(math.rad(viewPitch))
                c.fz = math.sin(math.rad(viewPitch))
                VZ.aim.turnTo(player, x, y, z, dt, true, i == 1)
                -- the picture the game then shows
                local hold = 0
                for n = #turns, 1, -1 do
                    local turn = turns[n]
                    turn.age = turn.age + 1
                    local share = turn.age == 1 and 0 or turn.age == 2 and 0.92 or turn.age == 3 and 0.98 or 1
                    if turn.age == 2 then hold = 1 elseif turn.age == 3 then hold = math.max(hold, 0.6) end
                    body = turn.from + turn.by * share
                    if share == 1 then turn.from = nil; table.remove(turns, n) end
                end
                viewYaw = body + camYaw
                viewPitch = camera.pitchMin * math.cos(math.rad(camYaw)) * (1 - hold) + tilt
                if t > 0.6 then
                    local ey = (angle - viewYaw + 180) % 360 - 180
                    local ep = math.deg(math.atan2(height, 10)) - viewPitch
                    stats.n, stats.yaw, stats.pitch = stats.n + 1, stats.yaw + math.abs(ey), stats.pitch + math.abs(ep)
                    stats.maxYaw, stats.maxPitch = math.max(stats.maxYaw, math.abs(ey)), math.max(stats.maxPitch, math.abs(ep))
                    stats.maxCam = math.max(stats.maxCam, math.abs(camYaw))
                end
            end
            stats.asked = asked
            VZ.aim.held = false
            EulerAngles, AdjustTransformWithDurations, PSMPostponedParameterScriptable = realEuler, realAdjust, realEvent
            return stats
        end
        local smoothWas = cfg.values.aimSmooth
        cfg.values.aimSmooth = 4
        local okSim, s = pcall(simulate, 20, -1, 4)
        check(okSim, "aimbot turning runs against the measured game (" .. tostring(s) .. ")")
        if okSim then
            local line = string.format("sideways %.2f (max %.2f), up/down max %.2f, camera max %.2f off the body, %d body turns",
                s.yaw / s.n, s.maxYaw, s.maxPitch, s.maxCam, s.asked)
            check(s.yaw / s.n < 0.6 and s.maxYaw < 1.2, "aimbot stays on a target crossing at 20 degrees a second (" .. line .. ")")
            check(s.maxPitch < 0.3, "aimbot: body turns do not jolt the view up or down (" .. line .. ")")
            check(s.maxCam < 2.5 and s.asked >= 5, "aimbot: the body follows the camera, so the gun stays on the sights (" .. line .. ")")
        end
        local okStill, st = pcall(simulate, 0, -1, 2)
        check(okStill, "aimbot holds a still target (" .. tostring(st) .. ")")
        if okStill then
            check(st.maxYaw < 0.05 and st.maxPitch < 0.05 and st.asked == 0,
                string.format("aimbot rests on a still target without turning the body (off by %.3f / %.3f, %d turns)", st.maxYaw, st.maxPitch, st.asked))
        end
        cfg.values.aimSmooth = smoothWas

        -- With the mod's script file loaded, the game does the turning and the camera is left alone.
        local looks, stops, touched = 0, 0, 0
        local realAimRequest = AimRequest
        AimRequest = { new = function() return {} end }
        NCMAim = { Request = function(_, req) if req and req.lookAtTarget and req.duration then looks = looks + 1 end end,
            Stop = function() stops = stops + 1 end }
        local cameraN = { pitchMin = -80, pitchMax = 80, SetLocalOrientation = function() touched = touched + 1 end }
        local playerN = { GetFPPCameraComponent = function() return cameraN end,
            GetWorldForward = function() return { x = 0, y = 1, z = 0 } end,
            GetWorldPosition = function() return { x = 0, y = 0, z = 0 } end,
            GetActiveWeapon = function() return nil end, QueueEvent = function() touched = touched + 1 end }
        local function fresh() for _, key in ipairs({ "native", "nativeOn", "nativePick", "nativeTry", "trial", "lookClock" }) do VZ.aim[key] = nil end; VZ.aim.held = false end
        fresh()
        c.x, c.y, c.z, c.fx, c.fy, c.fz = 0, 0, 0, 0, 1, 0
        local okN, errN = pcall(function() for i = 1, 30 do VZ.aim.turnTo(playerN, 1, 10, -1, 1 / 60, true, i == 1) end end)
        check(okN and looks >= 2 and touched == 0 and cameraN.pitchMin == -80 and VZ.aim.held == true,
            "aimbot: with the script file the game does the turning and the camera is left alone (" .. tostring(errN or looks) .. ")")
        VZ.aim.release(playerN)
        check(stops == 1 and VZ.aim.held == false, "aimbot: letting go ends the game's look-at (" .. stops .. ")")
        -- The view never reaches the target here, so every way of asking fails in turn and the
        -- camera takes over again.
        fresh()
        local okF, errF = pcall(function() for i = 1, 400 do VZ.aim.turnTo(playerN, 1, 10, -1, 1 / 60, true, i == 1) end end)
        check(okF and VZ.aim.native == false and touched > 0, "aimbot: a look-at that does not bring the view round gives way to the camera turn (" .. tostring(errF or touched) .. ")")
        VZ.aim.release(playerN)
        -- A view already on the target: the first way of asking is kept.
        fresh()
        c.fx, c.fy, c.fz = 1 / math.sqrt(102), 10 / math.sqrt(102), -1 / math.sqrt(102)
        pcall(function() for i = 1, 70 do VZ.aim.turnTo(playerN, 1, 10, -1, 1 / 60, true, i == 1) end end)
        check(VZ.aim.nativePick == 1, "aimbot: a look-at that holds the target is kept (" .. tostring(VZ.aim.nativePick) .. ")")
        VZ.aim.release(playerN)
        c.fx, c.fy, c.fz = 0, 1, 0
        cfg.values.aimNative = false
        fresh()
        local before = looks
        pcall(VZ.aim.turnTo, playerN, 1, 10, -1, 1 / 60, true, true)
        check(looks == before, "aimbot: the look-at can be switched off in the settings")
        VZ.aim.release(playerN)
        AimRequest = realAimRequest
        cfg.values.aimNative = true
        NCMAim = nil
        fresh()
        VZ.aim.camYaw, VZ.aim.pendingBack = nil, nil
    end
    cfg.values.aimMode, cfg.values.espWho, cfg.values.chamsWho = 1, 1, 1

    -- Radar, crosshair and off-screen arrows draw without errors in every shape and corner
    do
        local px, py = VZ.RadarPoint(0, 30, 0, 1, 90, 60)
        check(math.abs(px) < 1e-6 and math.abs(py + 45) < 1e-6, "radar: someone straight ahead is straight up, halfway out at half the range")
        px, py = VZ.RadarPoint(30, 0, 0, 1, 90, 60)
        check(math.abs(px - 45) < 1e-6 and math.abs(py) < 1e-6, "radar: someone to the right is on the right")
        px, py = VZ.RadarPoint(0, -500, 0, 1, 90, 60)
        check(math.abs(py - 86) < 1e-6, "radar: someone out of range sits on the rim")
        if not BARE then
            F.Set("radar", true, true); F.Set("crosshair", true, true); F.Set("esp", true, true)
            cfg.values.espArrows = true
            for corner = 1, 4 do
                cfg.values.radarCorner, cfg.values.crossStyle = corner, corner
                for i = 1, 6 do frame(0.1) end
            end
            check(F.byId.radar.enabled and F.byId.crosshair.enabled, "the radar and crosshair stay on while they draw")
            for _, id in ipairs({ "radar", "crosshair", "esp" }) do F.Set(id, false, true) end
            cfg.values.radarCorner, cfg.values.crossStyle = 3, 1
        end
    end

    -- World ESP sorts what it finds into kinds; target info, auto heal and autosave run cleanly
    do
        local function thing(methods, class)
            local t = { IsA = function(_, c) return c == class end }
            for name, value in pairs(methods) do t[name] = function() return value end end
            return t
        end
        local opts = { worldEmpty = false }
        check(VZ.Classify(thing({ IsNPC = true }), opts) == nil, "world ESP: NPCs are left to the NPC ESP")
        check(VZ.Classify(thing({ IsNPC = false, IsVehicle = true }), opts) == "vehicle", "world ESP: a vehicle is a vehicle")
        check(VZ.Classify(thing({ IsNPC = false, IsVehicle = false, IsContainer = true, IsEmpty = false }), opts) == "container", "world ESP: a container with loot is marked")
        check(VZ.Classify(thing({ IsNPC = false, IsVehicle = false, IsContainer = true, IsEmpty = true }), opts) == nil, "world ESP: an empty container is skipped")
        check(VZ.Classify(thing({ IsNPC = false, IsVehicle = false, IsContainer = true, IsEmpty = true }), { worldEmpty = true }) == "container", "world ESP: unless empty ones are asked for")
        check(VZ.Classify(thing({ IsNPC = false, IsVehicle = false, IsContainer = false }, "gameItemDropObject"), opts) == "item", "world ESP: a dropped item is an item")
        check(VZ.Classify(thing({ IsNPC = false, IsVehicle = false, IsContainer = false }, "other"), opts) == nil, "world ESP: anything else is ignored")

        local PL, WD = M("modules/pages/player"), M("modules/pages/world")
        local result = PL.TrySave()
        check(result == "ok" or result == "locked" or result == "error", "quick save reports one of three outcomes")
        if not BARE then F.Set("worldesp", true, true); F.Set("targetinfo", true, true) end
        F.Set("autoheal", true, true); F.Set("autosave", true, true)
        cfg.values.worldVehicles, cfg.values.autosaveMinutes = true, 2
        check(type(WD.autosave.nextAt) == "number", "autosave: the first save is scheduled when it is switched on")
        for i = 1, 30 do frame(0.1) end
        WD.autosave.nextAt = 0                      -- due now
        for i = 1, 15 do frame(0.1) end
        check(not F.byId.autosave.enabled or WD.autosave.nextAt > 0, "autosave: after a save (or a refusal) the next one is scheduled")
        check(F.byId.autoheal.enabled, "auto heal stays on while it runs")
        for _, id in ipairs({ "worldesp", "targetinfo", "autoheal", "autosave" }) do F.Set(id, false, true) end
        check(#VZ.things == 0 and VZ.looked.info == nil, "world ESP and target info forget what they saw when switched off")
        cfg.values.worldVehicles, cfg.values.autosaveMinutes = false, 10
    end

    -- Camera: zoom wins over the custom field of view, and the game's own value comes back after both
    do
        local PL2, WD2 = M("modules/pages/player"), M("modules/pages/world")
        F.Set("fov", true, true)
        check(F.byId.fov.enabled and type(PL2.camera.original) == "number", "field of view: the game's own value is remembered")
        F.Set("zoom", true, true)
        for i = 1, 6 do frame(0.1) end
        F.Set("zoom", false, true)
        check(PL2.camera.original ~= nil, "zoom off with a custom field of view on keeps the remembered value")
        F.Set("fov", false, true)
        check(PL2.camera.original == nil, "field of view: switching both off gives the camera back")

        F.Set("aimslow", true, true)
        for i = 1, 6 do frame(0.1) end
        F.Set("aimslow", false, true)
        check(WD2.aimSlow.on == false, "bullet time: switching it off always ends the slow motion")

        if not BARE then
            F.Set("threat", true, true)
            for i = 1, 10 do frame(0.1) end
            local count, nearest = VZ.Threats(cfg.values.threatRange)
            check(type(count) == "number" and (count == 0 or type(nearest) == "number"), "threat counter: counts enemies and the nearest distance")
            F.Set("threat", false, true)
        end
    end

    -- Stat toggles from this batch switch on and off cleanly
    for _, id in ipairs({ "immunity", "regen", "headshot", "discount", "freecraft" }) do
        F.Set(id, true, true)
        check(F.byId[id].enabled, id .. " switches on")
    end
    for i = 1, 4 do frame(0.1) end
    cfg.values.shopDiscount = 100
    F.byId.discount.rebuild()
    for _, id in ipairs({ "immunity", "regen", "headshot", "discount", "freecraft" }) do
        F.Set(id, false, true)
        check(not F.byId[id].enabled, id .. " switches off")
    end
    cfg.values.shopDiscount = 50

    -- Compass: bearings and turns; compass, markers and the threat counter draw together
    do
        check(math.abs(VZ.Bearing(0, 1)) < 1e-6 and math.abs(VZ.Bearing(1, 0) - 90) < 1e-6 and math.abs(VZ.Bearing(0, -1) - 180) < 1e-6
            and math.abs(VZ.Bearing(-1, 0) - 270) < 1e-6, "compass: north is 0, east 90, south 180, west 270")
        check(VZ.Turn(10, 350) == 20 and VZ.Turn(350, 10) == -20 and VZ.Turn(180, 0) == -180, "compass: the turn to a bearing takes the short way round")
        if not BARE then
            table.insert(cfg.locations, { name = "marker test", x = 30, y = 40, z = 5, yaw = 0 })
            cfg.values.compassLocations = true
            for _, id in ipairs({ "compass", "locmarkers", "threat" }) do F.Set(id, true, true) end
            for i = 1, 10 do frame(0.1) end
            check(F.byId.compass.enabled and F.byId.locmarkers.enabled, "the compass and location markers stay on while they draw")
            for _, id in ipairs({ "compass", "locmarkers", "threat" }) do F.Set(id, false, true) end
            cfg.values.compassLocations = false
            table.remove(cfg.locations)
        end
    end

    -- Saved locations travel as text; only usable, new ones come in
    do
        local TP = M("modules/pages/teleport")
        local before = #cfg.locations
        table.insert(cfg.locations, { name = "share me", x = 10, y = 20, z = 30, yaw = 90 })
        local shared = TP.ExportLocations()
        check(type(shared) == "string" and shared:sub(1, 14) == "NCM-LOCATIONS:", "locations: the list exports as marked text")
        check(TP.ImportLocations(shared) == false, "locations: importing what you already have adds nothing")
        table.remove(cfg.locations)
        check(TP.ImportLocations(shared) == 1 and #cfg.locations == before + 1, "locations: only the location that is missing comes back in")
        local last = cfg.locations[#cfg.locations]
        check(last.name == "share me" and last.x == 10 and last.z == 30 and last.yaw == 90, "locations: name, position and facing survive the round trip")
        for i = #cfg.locations, before + 1, -1 do table.remove(cfg.locations, i) end
        local n = TP.ImportLocations('NCM-LOCATIONS:[{"name":"good","x":1,"y":2,"z":3},{"name":"no coords"},{"x":"a","y":1,"z":1},{"name":"far","x":999999,"y":0,"z":0},{"x":4,"y":5,"z":6}]')
        check(n == 2 and #cfg.locations == before + 2, "locations: entries without usable coordinates are dropped")
        check(cfg.locations[#cfg.locations].name:find("Location", 1, true) == 1 and cfg.locations[#cfg.locations].yaw == 0, "locations: a missing name and facing are filled in")
        check(not TP.ImportLocations("hello") and not TP.ImportLocations("NCM-LOCATIONS:[{") and not TP.ImportLocations(nil), "locations: text that is not a list is refused")
        for i = #cfg.locations, before + 1, -1 do table.remove(cfg.locations, i) end
    end

    -- Panic remembers what it switched off, and Restore brings exactly that back
    do
        F.Set("godmode", true, true); F.Set("stamina", true, true)
        F.DisableAll()
        check(not F.byId.godmode.enabled and F.CanRestore() == 2, "panic: everything is off and remembered")
        F.DisableAll()
        check(F.CanRestore() == 2, "panic: a second press does not forget the first")
        check(F.RestoreAll() == 2 and F.byId.godmode.enabled and F.byId.stamina.enabled, "restore: the toggles come back on")
        check(F.CanRestore() == 0 and F.RestoreAll() == 0, "restore: nothing is left to restore afterwards")
        F.Set("godmode", false, true); F.Set("stamina", false, true)
    end

    -- Recently given items: newest first, no duplicates, capped
    do
        local INV2 = M("modules/pages/inventory")
        local saved = cfg.recentItems
        cfg.recentItems = {}
        INV2.Remember("Items.a", "A", 1); INV2.Remember("Items.b", "B", 5); INV2.Remember("Items.a", "A", 3)
        check(#cfg.recentItems == 2 and cfg.recentItems[1].id == "Items.a" and cfg.recentItems[1].qty == 3, "recent items: giving one again moves it to the front")
        INV2.Remember(nil, "x", 1); INV2.Remember("", "x", 1)
        check(#cfg.recentItems == 2, "recent items: an item without an id is not remembered")
        for i = 1, 20 do INV2.Remember("Items.n" .. i, "N" .. i, 1) end
        check(#cfg.recentItems == INV2.MAX_RECENT, "recent items: the list is capped")
        INV2.Give("Items.money", 5, "Eddies"); frame(0.02)
        check(cfg.recentItems[1].id == "Items.money", "recent items: a given item is remembered")
        cfg.recentItems = saved
    end

    -- Last stand, aim priorities, sight colouring and loot on the radar run cleanly
    do
        local WD3 = M("modules/pages/world")
        F.Set("laststand", true, true)
        for i = 1, 6 do frame(0.1) end
        F.Set("laststand", false, true)
        check(WD3.lastStand.on == false, "last stand: switching it off always ends the slow motion")
        if not BARE then
            cfg.values.espSight, cfg.values.aimMode = true, 2
            cfg.values.espBoxStyle, cfg.values.crossHideAds = 2, true
            for _, id in ipairs({ "aimbot", "esp", "radar", "worldesp" }) do F.Set(id, true, true) end
            for priority = 1, 3 do
                cfg.values.aimPriority = priority
                for i = 1, 8 do frame(0.1) end
            end
            check(F.byId.aimbot.enabled and F.byId.radar.enabled, "aimbot priorities and the radar's loot run without switching themselves off")
            for _, id in ipairs({ "aimbot", "esp", "radar", "worldesp" }) do F.Set(id, false, true) end
            cfg.values.espSight, cfg.values.aimMode, cfg.values.aimPriority = false, 1, 1
            cfg.values.espBoxStyle, cfg.values.crossHideAds = 1, false
        end
    end

    -- Hold keys: on while the key is down, and a toggle that was already on is left alone
    do
        check(type(inputs.ncm_hold_zoom) == "function" and type(inputs.ncm_hold_slowmo) == "function", "hold keys are registered for the toggles worth holding")
        inputs.ncm_hold_zoom(true)
        check(F.byId.zoom.enabled, "hold: the toggle is on while the key is down")
        inputs.ncm_hold_zoom(true)
        inputs.ncm_hold_zoom(false)
        check(not F.byId.zoom.enabled, "hold: it goes off when the key is let go")
        F.Set("zoom", true, true)
        inputs.ncm_hold_zoom(true); inputs.ncm_hold_zoom(false)
        check(F.byId.zoom.enabled, "hold: a toggle that was already on stays on")
        F.Set("zoom", false, true)
    end

    -- Random weather never picks the weather that is already there
    do
        local WD4 = M("modules/pages/world")
        local n = #WD4.weathers
        local ok = true
        for current = 1, n do
            for step = 0, 20 do
                local pick = WD4.PickWeather(current, step / 20.0001)
                if pick == current or pick < 1 or pick > n then ok = false end
            end
        end
        check(ok, "random weather: always a different, valid weather")
        local was = cfg.values.weather
        F.Set("randomweather", true, true)
        for i = 1, 25 do frame(0.1) end
        check(cfg.values.weather ~= was, "random weather: the first change comes straight away")
        F.Set("randomweather", false, true)
        cfg.values.weather = was
    end

    -- Kits are made from the recent items; touring and sorting the saved locations
    do
        local INV3, TP2 = M("modules/pages/inventory"), M("modules/pages/teleport")
        local savedRecent, savedKits = cfg.recentItems, cfg.kits
        cfg.recentItems, cfg.kits = {}, {}
        check(not INV3.SaveKit("empty"), "kits: a kit needs items")
        INV3.Remember("Items.a", "A", 2); INV3.Remember("Items.b", "B", 1)
        check(not INV3.SaveKit("  "), "kits: a kit needs a name")
        check(INV3.SaveKit("starter") and #cfg.kits == 1 and #cfg.kits[1].items == 2, "kits: the recent items are saved as a kit")
        INV3.Remember("Items.c", "C", 1)
        check(INV3.SaveKit("starter") and #cfg.kits == 1 and #cfg.kits[1].items == 3, "kits: saving under the same name replaces")
        check(INV3.GiveKit(1) == 3 and INV3.GiveKit(9) == false, "kits: every item of a kit is given; an empty slot is refused")
        INV3.DeleteKit(1)
        check(#cfg.kits == 0, "kits: a kit is deleted")
        cfg.recentItems, cfg.kits = savedRecent, savedKits

        local savedLocs = cfg.locations
        cfg.locations = { { name = "b", x = 100, y = 0, z = 0, yaw = 0 }, { name = "A", x = 10, y = 0, z = 0, yaw = 0 }, { name = "c", x = 50, y = 0, z = 0, yaw = 0 } }
        local byName, near = TP2.Order(2), TP2.Order(3, { x = 0, y = 0 })
        check(byName[1] == 2 and byName[2] == 1 and byName[3] == 3, "locations: sorting by name ignores capitals")
        check(near[1] == 2 and near[2] == 3 and near[3] == 1, "locations: nearest first")
        check(TP2.Order(1)[1] == 1 and #cfg.locations == 3 and cfg.locations[1].name == "b", "locations: sorting never changes your own order")
        TP2.tour.index = 0
        TP2.Cycle(1); check(TP2.tour.index == 1, "tour: next goes to the first location")
        TP2.Cycle(-1); check(TP2.tour.index == 3, "tour: previous wraps round to the last")
        TP2.Cycle(1); check(TP2.tour.index == 1, "tour: next wraps round to the first")
        cfg.locations = {}
        check(TP2.Cycle(1) == false, "tour: no saved locations is refused")
        cfg.locations = savedLocs
        frame(0.05)
    end

    -- Clean screen, teleport slots, speedometer, break reminder, radar north-up and ESP fade
    do
        local CoreC, TP3 = M("modules/core"), M("modules/pages/teleport")
        CoreC.SetCleanScreen(true)
        check(CoreC.cleanScreen == true, "clean screen: switched on")
        for i = 1, 3 do frame(0.05) end
        CoreC.SetCleanScreen(false)
        check(CoreC.cleanScreen == false, "clean screen: switched off again")

        local savedLocs = cfg.locations
        cfg.locations = { { name = "one", x = 1, y = 2, z = 3, yaw = 0 } }
        check(TP3.ToSlot(1) ~= false and TP3.ToSlot(2) == false, "teleport slots: a saved slot works, an empty one is refused")
        cfg.locations = savedLocs
        frame(0.05)

        check(VZ.Duration(45 * 60) == "45 min" and VZ.Duration(3600) == "1 h" and VZ.Duration(5400) == "1 h 30 min", "durations read naturally")
        F.Set("breaks", true, true)
        check(type(VZ.breaks.nextAt) == "number" and type(VZ.breaks.since) == "number", "break reminder: the first reminder is scheduled")
        VZ.breaks.nextAt = 0
        for i = 1, 70 do frame(0.1) end
        check(VZ.breaks.nextAt > 0, "break reminder: after a reminder the next one is scheduled")
        F.Set("breaks", false, true)
        check(VZ.breaks.since == nil, "break reminder: switching it off forgets the play time")

        if not BARE then
            cfg.values.radarNorthUp, cfg.values.espFade, cfg.values.espWho = true, true, 2
            for _, id in ipairs({ "speedo", "radar", "esp" }) do F.Set(id, true, true) end
            for unit = 1, 2 do
                cfg.values.speedoUnit = unit
                for i = 1, 8 do frame(0.1) end
            end
            check(F.byId.speedo.enabled and F.byId.radar.enabled, "the speedometer and a north-up radar stay on while they draw")
            for _, id in ipairs({ "speedo", "radar", "esp" }) do F.Set(id, false, true) end
            check(VZ.speedo.speed == nil and VZ.speedo.top == 0, "speedometer: switching it off clears the trip")
            cfg.values.radarNorthUp, cfg.values.espFade, cfg.values.espWho, cfg.values.speedoUnit = false, false, 1, 1
        end
    end

    -- Kill feed and streaks; vitals; a reacting crosshair; ESP only at chosen times
    do
        VZ.hits.feed, VZ.hits.streak, VZ.hits.lastKill = {}, 0, -math.huge
        VZ.NoteKill("Scav")
        check(#VZ.hits.feed == 1 and VZ.hits.feed[1].text == "Killed Scav" and VZ.hits.streak == 1, "kill feed: a kill is listed by name")
        VZ.NoteKill("Scav")
        check(VZ.hits.streak == 2 and VZ.hits.feed[#VZ.hits.feed].text:find("Double kill", 1, true) == 1, "kill feed: two quick kills are a double kill")
        for i = 1, 12 do VZ.NoteKill(nil) end
        check(#VZ.hits.feed <= 6 and VZ.hits.streak == 14, "kill feed: the list is capped and the streak keeps counting")
        for i = 1, 50 do frame(0.1) end
        VZ.NoteKill("Late")
        check(VZ.hits.streak == 1, "kill feed: a kill after a pause starts a new streak")
        VZ.hits.feed, VZ.hits.streak = {}, 0

        if not BARE then
            cfg.values.crossReact, cfg.values.vitalsWarn, cfg.values.vitalsWarnAt = true, true, 90
            for _, id in ipairs({ "killfeed", "vitals", "crosshair", "esp" }) do F.Set(id, true, true) end
            VZ.NoteKill("Shown")
            for when = 1, 3 do
                cfg.values.espWhen = when
                for i = 1, 6 do frame(0.1) end
            end
            check(F.byId.vitals.enabled and F.byId.killfeed.enabled and F.byId.crosshair.enabled, "vitals, the kill feed and a reacting crosshair stay on while they draw")
            local hp = VZ.vitals.pools.Health
            check(hp == nil or (hp >= 0 and hp <= 100), "vitals: health is a percentage")
            for _, id in ipairs({ "killfeed", "vitals", "crosshair", "esp" }) do F.Set(id, false, true) end
            check(next(VZ.vitals.pools) == nil, "vitals: switching it off forgets the readings")
            cfg.values.crossReact, cfg.values.vitalsWarnAt, cfg.values.espWhen = false, 30, 1
            VZ.hits.feed, VZ.hits.streak = {}, 0
        end
    end

    -- The tracked quest objective: nearest marker of the tracked objective, nil when nothing is tracked
    do
        local TP5 = M("modules/pages/teleport")
        local function settle() for i = 1, 12 do frame(0.1) end end
        world.trackedObjective, world.objectivePositions = nil, nil
        settle()
        if not CHAOS then check(TP5.QuestTarget() == nil, "quest marker: nothing tracked gives no marker") end
        local here = Game.GetPlayer():GetWorldPosition()
        world.trackedObjective = { hash = 4242 }
        world.objectivePositions = { [4242] = {
            { x = here.x + 900, y = here.y, z = here.z }, { x = here.x + 40, y = here.y + 30, z = here.z + 2 }, { x = 0, y = 0, z = 0 }, { x = "bad" },
        } }
        settle()
        local q = TP5.QuestTarget()
        if not CHAOS then
            check(type(q) == "table" and math.abs(q.x - (here.x + 40)) < 0.01 and math.abs(q.y - (here.y + 30)) < 0.01, "quest marker: the nearest usable marker of the tracked objective is used")
        end
        if not BARE then
            cfg.values.compassQuest = true
            F.Set("compass", true, true)
            settle()
            check(F.byId.compass.enabled, "quest marker: the compass draws it without errors")
            cfg.values.compassQuest = false
            settle()
            F.Set("compass", false, true)
            cfg.values.compassQuest = true
        end
        -- The same objective on the radar and the on-screen markers, and teleporting to it
        do
            local VZ5 = M("modules/pages/visuals")
            local found = false
            for _, p in ipairs(VZ5.Waypoints()) do if p.label == "Quest" then found = true end end
            if not CHAOS then check(found, "quest marker: listed among the waypoints") end
            if not BARE then
                for _, id in ipairs({ "radar", "locmarkers" }) do F.Set(id, true, true) end
                for _, up in ipairs({ false, true }) do cfg.values.radarNorthUp = up; settle() end
                check(F.byId.radar.enabled and F.byId.locmarkers.enabled, "quest marker: the radar and location markers draw it without errors")
                for _, id in ipairs({ "radar", "locmarkers" }) do F.Set(id, false, true) end
                cfg.values.radarNorthUp = false
            end
            local before = world.teleports
            local went = TP5.ToQuest()
            frame(0.1)
            if not CHAOS then check(went ~= false and world.teleports == before + 1, "quest marker: teleporting goes towards the objective") end
            local short = TP5.ShortOf({ x = 100, y = 0, z = 5 }, { x = 0, y = 0, z = 0 }, 25, 0)
            check(math.abs(short.x - 75) < 0.01 and math.abs(short.y) < 0.01, "quest marker: the arrival point is short of the marker, on the side you come from")
            local side = TP5.ShortOf({ x = 100, y = 0, z = 5 }, { x = 0, y = 0, z = 0 }, 25, 90)
            check(math.abs(math.sqrt((side.x - 100) ^ 2 + side.y ^ 2) - 25) < 0.01, "quest marker: other arrival points keep the same distance")
            if not BARE and not CHAOS then
                for _ = 1, 14 do frame(0.1) end
                check(world.teleports == before + 1, "quest marker: landing on walkable ground leaves you where you are (" .. (world.teleports - before) .. ")")
                local here2 = Game.GetPlayer():GetWorldPosition()
                local realGround = Game.GetNavigationSystem
                local asked = 0
                Game.GetNavigationSystem = function()
                    return obj({ GetNearestNavmeshPointBelowOnlyHumanNavmesh = function(_, probe)
                        asked = asked + 1
                        if asked == 1 then return { x = 0, y = 0, z = 0 } end            -- where you landed: not walkable
                        return { x = probe.x, y = probe.y, z = probe.z - 1 }
                    end }, "navigation")
                end
                local n1 = world.teleports
                TP5.ToQuest()
                for _ = 1, 14 do frame(0.1) end
                check(world.teleports == n1 + 2 and asked >= 2, "quest marker: landing somewhere unwalkable moves you onto walkable ground (" .. (world.teleports - n1) .. ")")
                Game.GetNavigationSystem = realGround
                cfg.values.questStandoff = 100
                check(TP5.ToQuest() == false, "quest marker: no teleport when you are already nearer than the stopping distance")
                cfg.values.questStandoff = 25
                local n = world.teleports
                TP5.ToQuest(true); frame(0.1)
                check(world.teleports == n + 1, "quest marker: landing on the marker is still possible when asked for")
            end
        end
        world.objectivePositions = { [4242] = {} }
        settle()
        do
            local before = world.teleports
            local went = TP5.ToQuest()
            if not CHAOS then check(went == false and world.teleports == before, "quest marker: no teleport when the objective has no marker") end
        end
        if not CHAOS then check(TP5.QuestTarget() == nil, "quest marker: an objective without a marker gives none") end
        world.trackedObjective, world.objectivePositions = nil, nil
        settle()
    end

    -- Scenes page: adults only, two different actors, devices spawned and removed, parts stepped
    do
        local SC = M("modules/pages/scenes")
        local workspotCalls, spawnedDevices, removedDevices = {}, 0, 0
        local function person(opts)
            opts = opts or {}
            local id = { hash = opts.hash }
            local ent
            ent = {
                IsNPC = function() return true end,
                GetEntityID = function() return id end,
                IsCharacterChildren = function() return opts.child == true end,
                GetRecordID = function() return opts.record or "Character.afterlife_merc" end,
                GetCurrentAppearanceName = function() return { value = opts.look or "merc_01" } end,
                FindComponentByName = function(_, name) return (opts.body or "fx_woman_base") == name and {} or nil end,
                GetDisplayName = function() return opts.name or "Merc" end,
                GetWorldPosition = function() return { x = 5, y = 6, z = 7 } end,
                GetWorldOrientation = function() return { ToEulerAngles = function() return { yaw = 90 } end } end,
                GetWorldTransform = function() return { SetPosition = function() end, SetOrientationEuler = function() end } end,
            }
            return ent, id
        end
        check(SC.IsAdult(nil) == false, "scenes: nothing is not an actor")
        check(SC.IsAdult((person({ child = true }))) == false, "scenes: a child NPC is refused")
        check(SC.IsAdult((person({ record = "Character.child_street_01" }))) == false, "scenes: a child record is refused")
        check(SC.IsAdult((person({ look = "kid_playing" }))) == false, "scenes: a child appearance is refused")
        check(SC.IsAdult((person({ body = "fx_man_big" }))) == false, "scenes: a body without the scene animations is refused")
        check(SC.IsAdult((person({ body = "fx_man_base" }))) == true, "scenes: an adult is accepted")

        local a, idA = person({ hash = 7001, name = "Ann" })
        local b, idB = person({ hash = 7002, name = "Bo", body = "fx_man_base" })
        check(SC.SetActor(1, (person({ child = true, hash = 7003 }))) == false and SC.actor[1] == nil, "scenes: a child cannot be picked")
        check(SC.SetActor(1, a) == true and SC.name[1] == "Ann", "scenes: actor A is picked")
        check(SC.SetActor(2, a) == false, "scenes: the same NPC cannot be both actors")
        check(SC.Start() == false, "scenes: no start with one actor")
        check(SC.SetActor(2, b) == true, "scenes: actor B is picked")

        local names = {}
        for _, scene in ipairs(SC.LIST) do
            check(type(scene[1]) == "string" and #scene[2] >= 2, "scenes: every scene has at least two parts")
            names[scene[1]] = true
        end
        check(SC.AnimName(1) ~= SC.AnimName(2), "scenes: the two actors start on different parts")

        -- With the spawner and the entities in place, the whole run: start, step, swap, stop.
        local realFind, realSpawner = Game.FindEntityByID, rawget(GLOBALS, "exEntitySpawner")
        local devices = {}
        Game.FindEntityByID = function(id)
            if id == idA then return a elseif id == idB then return b end
            if type(id) == "table" and devices[id] then return devices[id] end
            return realFind(id)
        end
        check(SC.Available() == (realSpawner ~= nil), "scenes: availability follows the spawner")
        rawset(GLOBALS, "exEntitySpawner", {
            Spawn = function(path)
                assert(type(path) == "string" and path:find("workspot_anim", 1, true), "device path")
                spawnedDevices = spawnedDevices + 1
                local id = { hash = 8000 + spawnedDevices }
                devices[id] = { device = true }
                return id
            end,
            Despawn = function(dev) assert(dev and dev.device, "despawn a device"); removedDevices = removedDevices + 1 end,
        })
        local realWorkspots = Game.GetWorkspotSystem
        Game.GetWorkspotSystem = function() return {
            PlayInDeviceSimple = function(_, dev, npc, _, comp) assert(dev.device and (npc == a or npc == b) and comp == "amm_workspot_custom_base", "play args") end,
            SendJumpToAnimEnt = function(_, npc, anim) workspotCalls[#workspotCalls + 1] = anim end,
            StopInDevice = function() workspotCalls[#workspotCalls + 1] = "stop" end,
        } end

        if not CHAOS then
            check(SC.Start() == true and SC.pending ~= nil and spawnedDevices == 2, "scenes: starting spawns one device per actor")
            for i = 1, 4 do frame(0.1) end
            check(SC.playing == true and SC.pending == nil, "scenes: the scene plays once the devices exist")
            check(workspotCalls[#workspotCalls - 1] == SC.AnimName(1) and workspotCalls[#workspotCalls] == SC.AnimName(2), "scenes: each actor is sent to their part")
            local before = SC.AnimName(2)
            SC.StepPart(2)
            check(SC.AnimName(2) ~= before and workspotCalls[#workspotCalls] == SC.AnimName(2), "scenes: stepping a part changes what that actor plays")
            SC.StepScene(1)
            check(SC.scene == 2 and SC.playing, "scenes: the next scene plays straight away")
            SC.Swap()
            for i = 1, 4 do frame(0.1) end
            check(SC.name[1] == "Bo" and SC.playing and spawnedDevices == 4 and removedDevices == 2, "scenes: swapping restarts with the roles exchanged")
            SC.Stop()
            check(not SC.playing and removedDevices == 4 and SC.device[1] == nil, "scenes: stopping removes both devices")
            -- An actor that disappears ends the scene.
            SC.Start()
            for i = 1, 4 do frame(0.1) end
            local gone = idB
            Game.FindEntityByID = function(id) if id == gone then return nil end if id == idA then return a end if devices[id] then return devices[id] end return realFind(id) end
            frame(0.1)
            check(not SC.playing, "scenes: a despawned actor ends the scene")
        end
        -- Saved combinations and the random scene
        if not CHAOS then
            cfg.sceneCombos = {}
            SC.scene, SC.part = 2, { 2, 1 }
            check(SC.SaveCombo() == true and #cfg.sceneCombos == 1 and cfg.sceneCombos[1].a == 10 and cfg.sceneCombos[1].b == 5, "scenes: a combination is saved with its part numbers")
            check(SC.SaveCombo() == false and #cfg.sceneCombos == 1, "scenes: the same combination is not saved twice")
            SC.scene, SC.part = 1, { 1, 2 }
            check(SC.ApplyCombo(1) == true and SC.scene == 2 and SC.AnimName(1) == "sex_02_5s_f_anim_sn10" and SC.AnimName(2) == "sex_02_5s_f_anim_sn5", "scenes: a saved combination is restored exactly")
            cfg.sceneCombos[2] = { name = "old", scene = "gone", a = 1, b = 2 }
            check(SC.ApplyCombo(2) == false and SC.ApplyCombo(9) == false, "scenes: a combination that no longer exists is refused")
            check(SC.DeleteCombo(2) == true and SC.DeleteCombo(1) == true and #cfg.sceneCombos == 0, "scenes: combinations can be deleted")
            for _, roll in ipairs({ 0, 0.5, 0.999 }) do
                local before = SC.scene
                SC.Random(roll)
                check(SC.scene ~= before and SC.scene >= 1 and SC.scene <= #SC.LIST, "scenes: a random scene is always a different one")
            end
            check(type(SC.SpawnedActors()) == "table", "scenes: spawned NPCs can be listed")
        end
        SC.Stop(true)
        Game.FindEntityByID, Game.GetWorkspotSystem = realFind, realWorkspots
        rawset(GLOBALS, "exEntitySpawner", realSpawner)
        SC.actor, SC.name, SC.scene, SC.part = { nil, nil }, { "-", "-" }, 1, { 1, 2 }
        check(SC.Start() == false, "scenes: nothing starts without Appearance Menu Mod's spawner or actors")
    end

    -- Overlay layout, the beacon and the getting-started card
    do
        local TP4 = M("modules/pages/teleport")
        for _, row in ipairs(VZ.LAYOUT) do
            check(cfg.values["pos" .. row[1] .. "X"] == row[3] and cfg.values["pos" .. row[1] .. "Y"] == row[4], "layout: " .. row[2] .. " starts at its default place")
        end
        cfg.values.posVitalsX, cfg.values.posFeedY = 60, 70
        VZ.ResetLayout()
        check(cfg.values.posVitalsX == 1.5 and cfg.values.posFeedY == 32, "layout: Reset puts every overlay back")

        check(TP4.ToBeacon() == false and TP4.ClearBeacon() == false, "beacon: nothing to go to or remove before one is dropped")
        check(TP4.SetBeacon() == true and type(TP4.beacon) == "table" and type(TP4.beacon.x) == "number", "beacon: dropped where you stand")
        if not BARE then
            for _, id in ipairs({ "compass", "locmarkers", "vitals", "speedo", "combatstats", "killfeed", "threat" }) do F.Set(id, true, true) end
            cfg.values.posCompassY, cfg.values.posStatsX = 0, 100
            for i = 1, 8 do frame(0.1) end
            check(F.byId.compass.enabled and F.byId.locmarkers.enabled, "the beacon and moved overlays draw without errors")
            for _, id in ipairs({ "compass", "locmarkers", "vitals", "speedo", "combatstats", "killfeed", "threat" }) do F.Set(id, false, true) end
            VZ.ResetLayout()
        end
        check(TP4.ToBeacon() ~= false, "beacon: you can teleport to it")
        check(TP4.ClearBeacon() == true and TP4.beacon == nil, "beacon: removed")
        frame(0.05)
        check(cfg.settings.welcomeDone == true or cfg.settings.welcomeDone == false, "the getting-started card has a remembered state")
    end

    -- Iconic perk fusion: text clean-up, generic packages left out, the forged tier kept in the recipe
    do
        local FU = M("modules/fusion")
        local Cfg = M("modules/config")
        check(FU.CleanText("charge time.\\n\\n+100% Armor") == "charge time.\n\n+100% Armor", "fusion: written-out line breaks become real ones")
        check(FU.CleanText(nil) == nil, "fusion: no text stays no text")
        check(FU.IsGeneric("EquipmentGLP.SlowStaminaRegen") and FU.IsGeneric("Items.Base_Submachinegun_inline0")
            and FU.IsGeneric("Items.SmartWeaponTargetsPriorityQueues"), "fusion: class and handling packages are generic")
        check(not FU.IsGeneric("Items.Borg4aHauntedGunWeaponModAbility") and not FU.IsGeneric("Items.TechMod1_Base_inline2"),
            "fusion: an iconic's own packages are offered")
        local saved = Cfg.data.fusions
        Cfg.data.fusions = {
            { id = FU.PREFIX .. "aa", base = "Items.Preset_A", name = "A", quality = 4, plus = 2,
              perks = { { id = "Items.X", field = "OnAttach", text = "a\\nb" } } },
            { id = FU.PREFIX .. "bb", base = "Items.Preset_B", name = "B", quality = "junk",
              perks = { { id = "Items.Y", field = "OnEquip" } } },
        }
        local kept = FU.Sanitize()
        check(#kept == 2 and kept[1].quality == 4 and kept[1].plus == 2, "fusion: a recipe keeps the tier it was forged at")
        check(kept[2].quality == nil and kept[2].plus == nil, "fusion: an unreadable tier is dropped")
        check(kept[1].perks[1].text == "a\nb", "fusion: saved perk text is cleaned on load")
        Cfg.data.fusions = saved
    end

    -- Profiles: the whole setup is saved, restored (including toggles that were off) and deleted
    do
        local PF = M("modules/profiles")
        local before = #cfg.profiles
        F.Set("godmode", true, true)
        cfg.values.flySpeed = 42
        check(PF.Save("  test profile  "), "profiles: a named profile is saved")
        check(not PF.Save("   "), "profiles: a profile needs a name")
        check(#cfg.profiles == before + 1 and cfg.profiles[#cfg.profiles].name == "test profile", "profiles: the name is trimmed")
        local slot = #cfg.profiles
        F.Set("godmode", false, true); F.Set("stamina", true, true)
        cfg.values.flySpeed = 7
        check(PF.Apply(slot), "profiles: applying works")
        check(F.byId.godmode.enabled and not F.byId.stamina.enabled, "profiles: toggles go back to how they were saved, on and off")
        check(cfg.values.flySpeed == 42, "profiles: sliders are restored")
        cfg.profiles[slot].values.flySpeed = 99999
        cfg.profiles[slot].values.noSuchSetting = 5
        cfg.profiles[slot].values.aimVisible = "yes"
        PF.Apply(slot)
        check(cfg.values.flySpeed == 500 and cfg.values.noSuchSetting == nil and type(cfg.values.aimVisible) == "boolean",
            "profiles: a hand-edited profile is clamped and cannot add or mistype settings")
        check(PF.Save("test profile") and #cfg.profiles == slot, "profiles: saving under the same name replaces")
        check(not PF.Apply(99), "profiles: an empty slot is refused")
        -- Sharing: a profile survives the round trip as text, and only known settings come back in
        local shared = PF.Export(slot)
        check(type(shared) == "string" and shared:sub(1, 12) == "NCM-PROFILE:", "profiles: a profile exports as marked text")
        check(PF.Import(shared) and #cfg.profiles == slot + 1, "profiles: exported text imports as a new profile")
        local copy = cfg.profiles[slot + 1]
        check(copy.name == "test profile (2)" and copy.features.godmode == true and copy.values.flySpeed == cfg.profiles[slot].values.flySpeed,
            "profiles: the import keeps toggles and sliders and gets its own name")
        check(not PF.Import("hello") and not PF.Import("NCM-PROFILE:{broken") and not PF.Import(nil), "profiles: text that is not a profile is refused")
        check(PF.Import('NCM-PROFILE:{"name":"x","features":{"godmode":true,"nope":true,"stamina":"yes"},"values":{"flySpeed":"fast","bogus":1,"aimRange":70}}'),
            "profiles: a profile with unknown parts still imports")
        local odd = cfg.profiles[#cfg.profiles]
        check(odd.features.godmode == true and odd.features.nope == nil and odd.features.stamina == nil, "profiles: unknown or mistyped toggles are dropped on import")
        check(odd.values.flySpeed == nil and odd.values.bogus == nil and odd.values.aimRange == 70, "profiles: unknown or mistyped settings are dropped on import")
        check(not PF.Import('NCM-PROFILE:{"name":"empty","features":{"nope":true}}'), "profiles: a profile with nothing usable is refused")
        PF.Delete(#cfg.profiles); PF.Delete(#cfg.profiles)
        PF.Delete(slot)
        check(#cfg.profiles == before, "profiles: a profile is deleted")
        F.Set("godmode", false, true)
        cfg.values.flySpeed = 15
    end

    -- Loot: pools, tiers and the editor's guards
    local LT = M("modules/pages/loot")
    local INV = M("modules/pages/inventory")
    local cat = INV.Catalogue()
    local savedItems, savedState = cat.items, cat.state
    cat.items = {
        { tdbid = TweakDBID.new("Items.w1"), sid = "Items.w1", name = "Test rifle", type = "Wea_Rifle", quality = "Rare", search = "test rifle" },
        { tdbid = TweakDBID.new("Items.q1"), sid = "Items.q1", name = "Quest gun", type = "Wea_Handgun", quality = "Rare", quest = true, search = "quest gun" },
        { tdbid = TweakDBID.new("Items.c1"), sid = "Items.c1", name = "Test jacket", type = "Clo_OuterChest", quality = "Epic", search = "test jacket" },
        { tdbid = TweakDBID.new("Items.p1"), sid = "Items.p1", name = "Test scope", type = "Prt_Scope", quality = "Common", search = "test scope", slots = { scope = true } },
        { tdbid = TweakDBID.new("Items.k1"), sid = "Items.k1", name = "Keycard", type = "Gen_Keycard", quality = "Common", search = "keycard" },
    }
    cat.state = "ready"
    check(#LT.Pool(1, 1) == 3, "anything: weapons, clothing and parts, but no quest items or keycards (" .. #LT.Pool(1, 1) .. ")")
    check(#LT.Pool(2, 1) == 1 and LT.Pool(2, 1)[1].name == "Test rifle", "weapons only, quest gun left out")
    check(#LT.Pool(3, 5) == 1 and #LT.Pool(3, 2) == 0, "rarity narrows the pool")
    cfg.values.lootKind, cfg.values.lootRarity, cfg.values.lootTier = 1, 1, 8
    LT.Give(6); frame(0.02)
    check(#LT.last == 6, "six items rolled and given (" .. #LT.last .. ")")
    LT.Drop(4); frame(0.02)
    check(#LT.last == 4, "four items rolled for a drop")
    local realUpdate = INV.Update
    INV.Update = function() end                                    -- the item list is still being read
    cat.state = "building"
    LT.Give(2); frame(0.02); frame(0.02)
    check(#LT.last == 4, "a loot press waits while the item list is being read")
    cat.state = "ready"
    INV.Update = realUpdate
    frame(0.02); frame(0.02); frame(0.02)
    check(#LT.last == 2, "and carries on by itself once the list is ready (" .. #LT.last .. ")")
    cfg.values.lootKind, cfg.values.lootRarity = 4, 1
    LT.Give(3); frame(0.02)                                        -- nothing matches: a warning, not an error
    check(#LT.PartsFor({ key = "scope" }, "") == 1 and #LT.PartsFor({ key = "muzzle" }, "") == 0, "parts are matched to their slot")
    check(#LT.PartsFor({ key = "scope" }, "zzz") == 0, "the part search filters by name")
    LT.SetTier(5); LT.Install(1, cat.items[4]); LT.RemovePart(1); frame(0.02)   -- nothing selected: ignored
    LT.SelectInHand(); LT.LoadMine(); frame(0.02); frame(0.5)
    LT.SetTier(1); LT.SetTier(99); LT.SetTier(8); frame(0.02)
    cfg.values.lootKind, cfg.values.lootTier = 1, 1
    cfg.settings.lastPage = "loot"; cfg.values.armoryTab = 6; for i = 1, 3 do frame(0.02) end      -- an old page name lands in the Armory
    cfg.values.armoryTab = 7; for i = 1, 3 do frame(0.02) end

    -- Armory: layers, filters, details, pictures, giving
    do
        local AR = M("modules/pages/armory")
        local PIC = M("modules/picture")
        cat.items[1].iconic = true
        cat.items[#cat.items + 1] = { tdbid = TweakDBID.new("Items.w2"), sid = "Items.w2", name = "Alpha pistol", type = "Wea_Handgun", quality = "Legendary", search = "alpha pistol items.w2" }
        local weapons, gear, items = AR.TABS[1], AR.TABS[2], AR.TABS[3]
        local vw = AR.View("weapons")
        vw.class, vw.rarity, vw.sort, vw.iconic, vw.fav, vw.query = 1, 1, 1, false, false, ""
        check(#AR.Results(weapons, vw) == 3, "armory: the weapons tab holds every weapon (" .. #AR.Results(weapons, vw) .. ")")
        vw.class = 2
        check(#AR.Results(weapons, vw) == 2, "armory: a class narrows the list to its item types")
        vw.class, vw.iconic = 1, true
        check(#AR.Results(weapons, vw) == 1 and AR.Results(weapons, vw)[1].sid == "Items.w1", "armory: iconic only")
        vw.iconic, vw.rarity = false, 6
        check(#AR.Results(weapons, vw) == 1 and AR.Results(weapons, vw)[1].name == "Alpha pistol", "armory: rarity filter")
        vw.rarity, vw.sort = 1, 2
        check(AR.Results(weapons, vw)[1].quality == "Legendary", "armory: sorted by rarity, best first")
        vw.sort, vw.query = 1, "ALPHA"
        check(#AR.Results(weapons, vw) == 1, "armory: the search ignores case")
        vw.query, vw.fav = "", true
        cfg.favourites = { ["Items.w1"] = true }
        check(#AR.Results(weapons, vw) == 1, "armory: favourites only")
        vw.fav = false
        cfg.favourites = {}
        check(#AR.Results(gear, AR.View("gear")) == 1 and #AR.Results(items, AR.View("items")) == 2, "armory: gear and items & mods split the rest")

        -- Picking an entry reads its details on the next update; the picture follows the page
        cfg.settings.pictures = true
        local CoreA = M("modules/core")
        local wasOpen = CoreA.overlayOpen
        CoreA.overlayOpen = true                                         -- pictures belong to the open menu
        cfg.settings.lastPage = "armory"; cfg.values.armoryTab = 1
        PIC.Unload()
        local made = ink.created
        AR.Select(weapons, cat.items[1])
        check(vw.item == cat.items[1] and vw.data == nil, "armory: details are not read while drawing")
        for i = 1, 4 do frame(0.02) end
        check(type(vw.data) == "table" and vw.data.sid == "Items.w1" and type(vw.data.rows) == "table", "armory: details are read after picking")
        if not BARE and not NARROW then
            check(vw.data.icon ~= nil, "armory: the item has a picture")
            check(ink.created == made + 2 and ink.visible == true and ink.part ~= nil, "picture: shown beside the menu while its page is open")
            check(type(ink.scale) == "number" and ink.scale > 0 and ink.margin and ink.margin[1] > 1250 and ink.margin[1] < 1920, "picture: fitted and placed to the right of the window, in screen pixels")
            cfg.settings.lastPage = "player"
            for i = 1, 3 do frame(0.2) end
            local t0 = os.clock() while os.clock() - t0 < 0.35 do end        -- the picture's grace time is real time
            frame(0.2)
            check(ink.visible == false, "picture: hidden when no page asks for it")
            cfg.settings.lastPage = "armory"
            for i = 1, 3 do frame(0.02) end
            check(ink.visible == true and ink.created == made + 2, "picture: shown again with the same widgets")
            -- The game reports the size late: the box is filled first, then corrected to the real shape.
            check(ink.size and math.abs(ink.size[1] / ink.size[2] - 2) < 0.01, "picture: keeps its shape when the size is known (" .. tostring(ink.size and ink.size[1] / ink.size[2]) .. ")")
            ink.natural = { X = 0, Y = 0 }
            PIC.Unload()
            for i = 1, 80 do frame(0.02) end
            check(ink.visible == true, "picture: shown while its size is unknown")
            local filled = ink.size and (ink.size[1] / ink.size[2]) or 0
            ink.natural = { X = 300, Y = 300 }
            for i = 1, 5 do frame(0.02) end
            check(ink.size and math.abs(ink.size[1] / ink.size[2] - 1) < 0.01 and math.abs(filled - 1) > 0.2, "picture: corrected once the game reports the size (was " .. tostring(filled) .. ")")
            ink.natural = { X = 512, Y = 256 }
            cfg.settings.pictures = false
            for i = 1, 2 do frame(0.02) end
            local t1 = os.clock() while os.clock() - t1 < 0.35 do end
            frame(0.02)
            check(ink.visible == false, "picture: hidden when pictures are switched off")
            cfg.settings.pictures = true
            PIC.Unload()
            check(PIC.State().image == nil, "picture: the widget is taken off the HUD on unload")
        else
            for i = 1, 3 do frame(0.02) end
            check(ink.visible == false, "picture: nothing is shown without Codeware or without room")
        end

        -- Giving: stacks follow the quantity, gear comes one at a time, "edit" opens the editor
        cfg.recentItems = {}
        AR.Give(cat.items[5], { qty = 25 }); frame(0.02)
        check(cfg.recentItems[1] and cfg.recentItems[1].id == "Items.k1" and cfg.recentItems[1].qty == 25, "armory: a stack is given with its quantity")
        AR.Give(cat.items[1], { qty = 25, tier = 8, equip = true }); frame(0.02)
        check(cfg.recentItems[1].id == "Items.w1" and cfg.recentItems[1].qty == 1, "armory: a weapon is given once whatever the quantity")
        AR.Give(cat.items[3], { tier = 3, edit = true }); frame(0.02)
        check(cfg.values.armoryTab == 7 and LT.edit.id ~= nil and LT.edit.name == "Test jacket", "armory: give & edit opens the item in the editor")
        AR.Give(cat.items[4], { drop = true }); AR.Give(nil); AR.Give({}); frame(0.02)
        for i = 1, 3 do frame(0.6) end                                   -- editor tab with an item: live numbers are read
        AR.Duplicate(); frame(0.02)
        AR.Remove(); frame(0.02)
        check(LT.edit.id == nil, "armory: removing the edited item clears the editor")
        AR.Duplicate(); AR.Remove(); frame(0.02)                          -- nothing selected: ignored
        AR.Unlock({ sid = "Vehicle.v_fake_1", name = "veh1" }); frame(0.02)
        local D = M("modules/itemdata")
        check(D.Pretty("Wea_AssaultRifle") == "Assault Rifle" and D.Pretty("Clo_Head") == "Head", "item data: type names are made readable")
        local rows = D.Rows({ CycleTimeBase = 0.25, CycleTime = 2, MagazineCapacityBase = 30, ProjectilesPerShot = 1, Weight = 0 })
        check(#rows == 2 and rows[1].text == "30 rounds" and rows[2].text == "4 / s", "item data: fixed numbers become readable rows (" .. #rows .. ")")
        check(#D.Rows({}) == 0 and D.Icon("") == nil and D.Icon(nil) == nil, "item data: nothing in, nothing out")
        local fx = D.Effects(TweakDB:GetRecord("Items.Fake1"))
        check(#fx == 2 and fx[1] == "Bleed chance +15% for 0.5 s", "item data: a mod's effect text has its numbers filled in, once (" .. tostring(fx[1]) .. ")")
        check(fx[2] == "Lasts 12 sec longer.", "item data: a stat placeholder takes the value of that stat (" .. tostring(fx[2]) .. ")")
        check(#D.Effects(obj({}, "bare record")) == 0, "item data: a record without effects gives none")
        CoreA.overlayOpen = wasOpen
        table.remove(cat.items)
        cat.items[1].iconic = nil
        cfg.values.armoryTab = 1
        cfg.settings.lastPage = "loot"
    end
    cat.items, cat.state = savedItems, savedState

    -- Quest facts
    local PR = M("modules/pages/progression")
    check(PR.GetFact("ncm_test_fact") == 0, "a fact that was never set reads 0")
    PR.SetFact("ncm_test_fact", 3.7); frame(0.02)
    check(PR.GetFact("ncm_test_fact") == 3, "a fact is set to a whole number")
    PR.SetFact("", 1); PR.SetFact("ncm_test_fact", "x"); PR.ReadFact(""); PR.ReadFact("ncm_test_fact"); frame(0.02)
    check(PR.GetFact("ncm_test_fact") == 3 and PR.GetFact("") == nil, "empty names and non-numbers are ignored")

    -- Money buttons act on the next update; zero and non-numbers do nothing
    PR.AddMoney(0); PR.AddMoney("x"); PR.AddMoney(500); PR.AddMoney(-200); frame(0.02)

    -- One meaning of "1% low" for the overlay and the benchmark: the slowest hundredth of frames, averaged
    do
        local G = M("modules/pages/graphics")
        check(math.abs(G.LowOnePercent({ 0.1, 0.01, 0.01 }) - 10) < 1e-6, "1% low: at least the slowest frame counts")
        local frames = { 0.05, 0.03 }
        for i = 3, 200 do frames[i] = 0.01 end
        check(math.abs(G.LowOnePercent(frames) - 25) < 1e-6, "1% low: averages the slowest 1% of frames")
        check(G.LowOnePercent({}) == 0, "1% low: no frames gives 0")
    end

    -- NPCs frozen or made invulnerable that no longer exist are forgotten
    if not BARE then
        local E4 = M("modules/entities")
        E4.frozen["gone"] = { hash = 987654321 }
        E4.godded["gone"] = { hash = 987654321 }
        for i = 1, 12 do frame(0.5) end
        check(E4.frozen["gone"] == nil and E4.godded["gone"] == nil, "entities: marks on NPCs the game removed are pruned")
    end

    -- The aimbot and ESP keep a measured cost
    do
        local Vz = M("modules/pages/visuals")
        check(type(Vz.perf) == "table" and Vz.perf.esp and Vz.perf.aim and Vz.perf.track, "visuals: cost meters exist")
    end

    -- Self effects
    local P = M("modules/pages/player")
    local s3, r3 = world.statuses, world.removed
    P.SelfEffect(1); frame(0.02)
    check(world.statuses == s3 + 1, "a self effect is applied to the player")
    P.SelfEffect(999); frame(0.02)
    check(world.statuses == s3 + 1, "an unknown self effect does nothing")
    P.ClearNegative(); frame(0.02)
    check(world.removed - r3 >= 10, "clearing negative effects removes each known one (" .. (world.removed - r3) .. ")")

    -- Quality of life
    local q0 = state.quicksaves or 0
    P.QuickSave(); frame(0.02)
    check((state.quicksaves or 0) == q0 + 1, "quick save asks the game to save")
    state.savingLocked = true
    P.QuickSave(); frame(0.02)
    check((state.quicksaves or 0) == q0 + 1, "no quick save while the game has saving locked")
    state.savingLocked = false
    local UI2 = M("modules/ui")
    cfg.pinned = {}
    UI2.TogglePin("godmode"); check(cfg.pinned.godmode == true, "a toggle can be pinned to Favourites")
    cfg.settings.lastPage = "player"; frame(0.02); frame(0.02)
    UI2.TogglePin("godmode"); check(cfg.pinned.godmode == nil, "and unpinned again")
    UI2.TogglePin("no_such_feature"); check(next(cfg.pinned) == nil, "unknown toggles cannot be pinned")
    cfg.pinned = { no_such_feature = true, godmode = true }        -- a stale entry in the config is ignored
    frame(0.02); frame(0.02)
    cfg.pinned = {}
    F.Set("autoammo", true, true); for i = 1, 3 do frame(2) end; F.Set("autoammo", false, true)

    -- Getting into a vehicle
    local m0 = world.mounts
    local car = fakeEntity({ hash = 4242 }, "vehicle", "Vehicle.v_fake_1").handle
    check(E.EnterVehicle(car) == true and world.mounts == m0 + 1, "entering a vehicle sends a mount request")
    state.mounted = true
    check(E.EnterVehicle(car) == false and world.mounts == m0 + 1, "no mount request while already in a vehicle")
    state.mounted = wasMounted
    for i = 1, 20 do frame(0.02) end
end

state.playerPresent = false
for i = 1, 5 do frame() end
state.playerPresent = true
for i = 1, 5 do frame() end
guarded("onShutdown", events.onShutdown)
guarded("config reload", function()
    local data = M("modules/config").Load()
    assert(type(data.settings) == "table" and type(data.locations) == "table", "config shape")
end)

do
    local E = M("modules/entities")
    check(#E.queue == 0, "spawn queue is empty at the end")
end
finish()
