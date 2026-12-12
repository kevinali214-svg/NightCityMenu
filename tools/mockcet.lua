-- Mock Cyber Engine Tweaks environment for running Night City Menu outside the game.
-- Usage (from a copy of the mod folder):  luajit mockcet.lua <modDir>
local modDir = arg[1] or "."
package.path = modDir .. "/?.lua;" .. package.path

local errors, infos = {}, {}
EXPECT_ERRORS, EXPECTED = false, {}
local function fail(msg) table.insert(errors, msg) end

-- "magic" value: any field / call returns another magic, so unknown game APIs never crash -----------
local function magic(name)
    return setmetatable({}, {
        __index = function(_, k)
            if k == "value" then return name end
            if k == "hash" then return 42 end
            return magic(name .. "." .. tostring(k))
        end,
        __call = function() return magic(name .. "()") end,
        __tostring = function() return "<" .. name .. ">" end,
        __concat = function(a, b) return tostring(a) .. tostring(b) end,
    })
end

local function obj(fields, name)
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
local state = { mounted = true, playerPresent = true }

local vehicle = obj({
    GetWorldPosition = function() return { x = 1, y = 2, z = 3 } end,
    GetWorldYaw = function() return 45 end,
    GetEntityID = function() return obj({ hash = 7 }, "vehId") end,
    vehicleComponent = obj({ RepairVehicle = function() end }, "vc"),
}, "vehicle")

local player = obj({
    GetEntityID = function() return obj({ hash = 1 }, "playerId") end,
    GetWorldPosition = function() return { x = 10, y = 20, z = 30 } end,
    GetWorldForward = function() return { x = 1, y = 0, z = 0 } end,
    GetWorldYaw = function() return 90 end,
    GetMountedVehicle = function() return state.mounted and vehicle or nil end,
    GetActiveWeapon = function() return obj({ GetItemID = function() return magic("itemId") end }, "weapon") end,
    IsPlayer = function() return true end,
    SetWarningMessage = function() end,
}, "player")

local function fakeRecord(i)
    local types = { "Wea_Rifle", "Clo_Head", "Cyb_Ability", "Con_Edible", "Prt_Scope", "Gen_CraftingMaterial", "Gad_Grenade", "Misc" }
    return obj({
        GetID = function() return { value = "Items.Fake" .. i } end,
        DisplayName = function() return "key" .. i end,
        ItemType = function() return obj({ Type = function() return { value = types[(i % #types) + 1] } end }) end,
        Quality = function() return obj({ Type = function() return { value = ({ "Common", "Rare", "Legendary" })[(i % 3) + 1] } end }) end,
        Manufacturer = function() return obj({ EnumName = function() return "Quadra" end }) end,
        Type = function() return obj({ EnumName = function() return "Car" end }) end,
    }, "record")
end

local gameTime = obj({ Hours = function() return 13 end, Minutes = function() return 37 end }, "gameTime")

GetSingleton = function(name)
    return { GetSystemRequestsHandler = function() return {
        RequestSaveUserSettings = function() settingsState.saves = settingsState.saves + 1 end,
    } end }
end

Game = obj({
    GetPlayer = function() return state.playerPresent and player or nil end,
    GetStatPoolsSystem = function() return obj({ GetStatPoolValue = function() return 50 end }, "sps") end,
    GetTransactionSystem = function() return obj({ GetItemQuantity = function() return 123456 end }, "ts") end,
    GetTimeSystem = function() return obj({
        GetGameTime = function() return gameTime end,
        GetGameTimeStamp = function() return 100000.5 end,
    }, "time") end,
    GetScriptableSystemsContainer = function() return obj({
        Get = function() return obj({ GetHeatStageAsInt = function() return 2 end }, "prevention") end,
    }, "ssc") end,
    GetGodModeSystem = function() return obj({ GetGodModeCount = function() return 0 end }, "gms") end,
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
}, "Game")

PlayerDevelopmentSystem = obj({ GetInstance = function() return obj({
    GetDevelopmentData = function() return obj({
        GetProficiencyLevel = function() return 20 end,
        GetDevPoints = function() return 3 end,
    }, "devdata") end,
}, "pds") end }, "PDS")

TweakDB = obj({
    GetRecords = function() local t = {} for i = 1, 600 do t[i] = fakeRecord(i) end return t end,
    GetRecord = function(_, id) if type(id) == "string" and id:find("^Items%.") then return fakeRecord(1) end return id and fakeRecord(1) or nil end,
}, "TweakDB")

for _, n in ipairs({ "gamedataStatType", "gamedataStatPoolType", "gameStatModifierType", "gamedataProficiencyType",
                     "gamedataDevelopmentPointType", "telemetryLevelGainReason", "gameGodModeType", "RPGManager",
                     "ItemID", "TweakDBID", "Vector4", "EulerAngles", "StatusEffectSystem", "ScriptedPuppet" }) do
    _G[n] = magic(n)
end
StatusEffectSystem = obj({ ObjectHasStatusEffectWithTag = function() return false end }, "SES")

-- CET globals ------------------------------------------------------------------------------------------
local events, hotkeys, observers = {}, {}, {}
function registerForEvent(name, fn) events[name] = fn end
function registerHotkey(id, label, fn) hotkeys[id] = { label = label, fn = fn } end
function registerInput(id, label, fn) hotkeys[id] = { label = label, fn = function() fn(true) end } end
function Observe(c, m, fn) table.insert(observers, { c, m, fn }) end
ObserveBefore, ObserveAfter, Override = Observe, Observe, Observe
function GetDisplayResolution() return 1920, 1080 end
spdlog = {
    info = function(m) table.insert(infos, m) end,
    error = function(m) if EXPECT_ERRORS then table.insert(EXPECTED, m) else fail("spdlog.error: " .. m) end end,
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
    Button = function(l, ...) checkArgs("Button", l, ...) labelsSeen[tostring(l)] = true return clickAll end,
    SmallButton = function(l) labelsSeen[tostring(l)] = true return clickAll end,
    InvisibleButton = function() return clickAll end,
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
    Combo = function(l, i, items, n) assert(type(i) == "number" and type(items) == "table" and n == #items, "Combo " .. l) return i, false end,
    Text = function(t) assert(type(t) == "string", "Text needs a string") end,
    TextColored = function(r, g, b, a, t) assert(type(a) == "number" and type(t) == "string", "TextColored args") end,
    TextWrapped = function(t) assert(type(t) == "string", "TextWrapped needs a string") end,
    SetTooltip = function(t) assert(type(t) == "string", "SetTooltip needs a string") end,
    IsItemHovered = function() return true end,
    GetContentRegionAvail = function() return 400, 300 end,
    GetCursorScreenPos = function() return 100, 100 end,
    GetCursorPosX = function() return 10 end,
    GetFrameHeight = function() return 22 end,
    GetWindowDrawList = function() return {} end,
    GetColorU32 = function(r, g, b, a) assert(type(a) == "number", "GetColorU32 alpha") return 0 end,
    PlotLines = function(l, values, n) assert(type(values) == "table" and n == #values, "PlotLines values") end,
    CollapsingHeader = function() return true end,
    ProgressBar = function(f) assert(type(f) == "number", "ProgressBar fraction") end,
}, { __index = function(_, k) return function() return false end end })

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
local function check(cond, msg) if not cond then fail("CHECK: " .. msg) end end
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

local pages = { "player", "combat", "progression", "inventory", "vehicles", "world", "teleport", "graphics", "settings" }
local function visitAll(click)
    for _, p in ipairs(pages) do
        M("modules/config").data.settings.lastPage = p
        clickAll = click
        frame()
        clickAll = false
        frame()
    end
end
visitAll(false)

-- Sidebar navigation: clicking a page that is listed BEFORE the current one must switch to it.
do
    local cfg = M("modules/config").data.settings
    cfg.lastPage = "settings"
    frame()
    clickLabel = " //  Player##navplayer"; frame(); clickLabel = nil
    check(labelsSeen[" //  Player##navplayer"], "sidebar shows the Player entry")
    check(cfg.lastPage == "player", "clicking Player in the sidebar switches page (got " .. tostring(cfg.lastPage) .. ")")
    frame(); frame()
    check(cfg.lastPage == "player", "page stays on Player on the following frames")
    for _, pg in ipairs(pages) do
        local found = false
        for l in pairs(labelsSeen) do
            if l:find("##nav" .. pg, 1, true) and l:match("^%s*%S+%s+%a") and not l:match("^[^#]*##.*##") then found = true end
        end
        check(found, "sidebar label for '" .. pg .. "' is visible (no '##' in the icon)")
    end
end

visitAll(true)
for i = 1, 5 do frame() end   -- let any reload requested by a clicked "Reload now" happen
M("modules/config").data.settings.lastPage = "inventory"
for i = 1, 10 do frame() end

local UI = M("modules/ui")
UI.search = "inf"; frame(); UI.search = ""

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
    G.StartBenchmark()
    for i = 1, 25 * 60 do guarded("onUpdate", events.onUpdate, 1 / 60) end
    local res = M("modules/config").data.values.benchmarks
    check(res and #res == 1, "benchmark recorded one result")
    if res and res[1] then
        check(math.abs(res[1].avg - 60) < 1, "benchmark avg ~60 fps (got " .. string.format("%.1f", res[1].avg) .. ")")
    end
    M("modules/config").data.settings.lastPage = "graphics"
    clickAll = true; frame(); clickAll = false; frame()
    frame()
    G.DumpOptions()
    local f = io.open("graphics_options.json", "r")
    check(f ~= nil, "graphics options dump written")
    if f then f:close() end
end

-- Hot reload: good build ------------------------------------------------------------------------------
Features = M("modules/features")
Features.Set("godmode", true); Features.Set("slowmo", true)
for i = 1, 3 do frame() end
local reloadsBefore = Loader.reloads
local oldApp = Loader.app
writeFile("app/build.json", '{"build":2,"time":"test","notes":"hot reload test"}')
for i = 1, 8 do frame(0.2) end
check(Loader.reloads == reloadsBefore + 1, "good build was hot reloaded")
check(Loader.app ~= oldApp, "app instance was swapped")
check(#observers == observerCount, "no duplicate CET hooks after reload (" .. #observers .. " vs " .. observerCount .. ")")
check(not oldApp.modules["modules/features"].byId.godmode.enabled, "old build's features were unloaded")
check(M("modules/features").byId.godmode.enabled, "godmode restored in new build")
check(M("modules/features").byId.slowmo.enabled, "slowmo restored in new build")
visitAll(false)

-- Hot reload: broken build must keep the old one running ------------------------------------------------
local worldPath = "app/modules/pages/world.lua"
local worldSrc = readAll(worldPath)
local goodApp = Loader.app
writeFile(worldPath, worldSrc .. "\nthis is not lua (\n")
EXPECT_ERRORS = true
writeFile("app/build.json", '{"build":3}')
for i = 1, 8 do frame(0.2) end
EXPECT_ERRORS = false
check(Loader.app == goodApp, "broken build did not replace the running one")
check(Loader.error ~= nil, "loader reports the broken build")
check(M("modules/features").byId.godmode.enabled, "features still on after failed reload")
visitAll(false)

-- ...and recovers on the next good build
writeFile(worldPath, worldSrc)
writeFile("app/build.json", '{"build":4}')
for i = 1, 8 do frame(0.2) end
check(Loader.error == nil, "loader error cleared after fixed build")
check(Loader.app ~= goodApp, "fixed build was loaded")
check(#observers == observerCount, "still no duplicate hooks")

-- Overlay closed, save unloaded/reloaded, shutdown ------------------------------------------------------
guarded("onOverlayClose", events.onOverlayClose)
for i = 1, 5 do frame() end
state.playerPresent = false
for i = 1, 5 do frame() end
state.playerPresent = true
for i = 1, 5 do frame() end
guarded("onShutdown", events.onShutdown)
guarded("config reload", function()
    local data = M("modules/config").Load()
    assert(type(data.settings) == "table" and type(data.locations) == "table", "config shape")
end)

print(string.format("hot reloads=%d  expected loader errors=%d", Loader.reloads, #EXPECTED))
local seen = {}
for _, e in ipairs(errors) do
    if not seen[e] then seen[e] = true; print("ERROR  " .. e) end
end
print(#errors == 0 and "RESULT: PASS" or ("RESULT: " .. #errors .. " problem(s)"))
os.exit(#errors == 0 and 0 or 1)
