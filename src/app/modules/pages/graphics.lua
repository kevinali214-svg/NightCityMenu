-- Night City Menu :: Graphics page
-- FPS counter overlay, live editing of the game's graphics settings, a tuned preset with undo,
-- and a benchmark recorder for comparing settings.

local ImGui = require("modules/gui")   -- guarded ImGui: scopes left open by an error get closed
local Core = require("modules/core")
local Config = require("modules/config")
local Features = require("modules/features")
local Theme = require("modules/theme")
local W = require("modules/widgets")

local Graphics = {}

-- =====================================================================================================
-- Frame statistics
-- =====================================================================================================

local RING = 600                       -- frame times kept for the 1% low
local times, head, count = {}, 0, 0    -- ring buffer of frame times (seconds)
local graph, GRAPH_N = {}, 120         -- fps samples for the graph (one every 0.1 s)
for i = 1, GRAPH_N do graph[i] = 0 end

local stats = { fps = 0, ms = 0, low1 = 0, min = 0, max = 0 }
local acc = { t = 0, n = 0, graphT = 0, statT = 0 }

local bench = nil                      -- running benchmark: { left, label, sum, n, frames = {}, settings }
local sorted = {}                      -- reused for the twice-a-second sort, so it makes no garbage

local function SlowestFirst(x, y) return x > y end

---"1% low": the frame rate of the slowest hundredth of the frames, averaged. The overlay and the
---benchmark both use this, so their numbers mean the same thing. `slowestFirst` is sorted, longest first.
local function LowOnePercent(slowestFirst)
    local n = #slowestFirst
    if n == 0 then return 0 end
    local worst = math.max(1, math.floor(n * 0.01))
    local sum = 0
    for i = 1, worst do sum = sum + slowestFirst[i] end
    return sum > 0 and worst / sum or 0
end
Graphics.LowOnePercent = LowOnePercent

function Graphics.Update(dt)
    if not dt or dt <= 0 or dt > 1 then return end   -- ignore pauses / loading hitches

    head = head % RING + 1
    times[head] = dt
    if count < RING then count = count + 1 end

    acc.t, acc.n = acc.t + dt, acc.n + 1
    acc.graphT, acc.statT = acc.graphT + dt, acc.statT + dt

    if acc.graphT >= 0.1 then
        table.remove(graph, 1)
        table.insert(graph, acc.n > 0 and acc.n / acc.t or 0)
        acc.graphT = 0
    end

    if acc.statT >= 0.5 then
        stats.fps = acc.n / acc.t
        stats.ms = 1000 * acc.t / acc.n
        acc.t, acc.n, acc.statT = 0, 0, 0

        for i = 1, count do sorted[i] = times[i] end
        table.sort(sorted, SlowestFirst)
        stats.low1 = LowOnePercent(sorted)
        stats.min = sorted[1] and 1 / sorted[1] or 0
        stats.max = sorted[#sorted] and 1 / sorted[#sorted] or 0
    end

    if bench then
        bench.left = bench.left - dt
        bench.sum, bench.n = bench.sum + dt, bench.n + 1
        table.insert(bench.frames, dt)
        if bench.left <= 0 then Graphics.FinishBenchmark() end
    end
end

-- =====================================================================================================
-- Game settings access
-- =====================================================================================================

local function Settings() return Game.GetSettingsSystem() end

local function NameStr(v)
    if type(v) == "string" or type(v) == "number" or type(v) == "boolean" then return v end
    local ok, s = pcall(function() return Game.NameToString(v) end)
    if ok and s then return s end
    return tostring(v)
end

---Turns "UI-Settings-Video-QualitySetting-Off" into "Off"; leaves normal values alone.
local function Pretty(v)
    v = tostring(v)
    if v:find("^UI%-") then return (v:match("([^%-]+)$") or v) end
    if v == "" then return "(none)" end
    return v
end

---Reads one setting. Returns nil when it doesn't exist in this game version.
---@return table? { var, kind = "bool"|"list"|"int"|"float"|"other", value, index, options, min, max }
local function Read(group, name)
    local ok, info = pcall(function()
        local ss = Settings()
        if not ss:HasVar(group, name) then return nil end
        local var = ss:GetVar(group, name)
        local t = var:GetType().value
        local r = { var = var, type = t }
        if t == "Bool" then
            r.kind, r.value = "bool", var:GetValue()
        elseif t == "IntList" or t == "FloatList" or t == "StringList" or t == "NameList" then
            r.kind = "list"
            r.index = var:GetIndex()
            r.options = {}
            local values = var:GetValues()
            if type(values) ~= "table" then return nil end
            for i, o in ipairs(values) do r.options[i] = NameStr(o) end
            r.value = r.options[r.index + 1]
        elseif t == "Int" or t == "Float" then
            r.kind = t == "Int" and "int" or "float"
            r.value = var:GetValue()
            r.min, r.max = var:GetMinValue(), var:GetMaxValue()
        else
            r.kind, r.value = "other", NameStr(var:GetValue())
        end
        return r
    end)
    if ok then return info end
    return nil
end

---Index (0-based) of the option that equals `wanted`, or failing that contains it (case-insensitive).
local function FindOption(options, wanted)
    wanted = string.lower(tostring(wanted))
    for i, o in ipairs(options) do if string.lower(tostring(o)) == wanted then return i - 1 end end
    for i, o in ipairs(options) do
        if string.lower(Pretty(o)) == wanted then return i - 1 end
    end
    for i, o in ipairs(options) do
        if string.find(string.lower(tostring(o)), wanted, 1, true) then return i - 1 end
    end
    return nil
end

---Sets a setting (staged until Apply). `value` is a bool, number, or option text for lists.
local function Write(group, name, value)
    local r = Read(group, name)
    if not r then return false, "not available" end
    -- Values that are already right are left alone: re-writing a restart-required setting with the
    -- same value can still make the game ask for a restart. Second result: true when it changed.
    if r.kind == "bool" then
        -- Only a real true/false: text meant for a list must never switch a setting off by accident.
        if type(value) ~= "boolean" then return false, "expects on/off" end
        if r.value == value then return true, false end
        r.var:SetValue(value)
    elseif r.kind == "list" then
        local idx
        if type(value) == "number" then
            idx = math.floor(value)
            if idx < 0 or idx >= #r.options then return false, "option " .. idx .. " does not exist here" end
        elseif type(value) == "table" then            -- first choice that this game/PC offers
            for _, choice in ipairs(value) do
                idx = FindOption(r.options, choice)
                if idx then break end
            end
        else
            idx = FindOption(r.options, value)
        end
        if idx == nil then return false, "no option '" .. tostring(type(value) == "table" and value[1] or value) .. "'" end
        if idx == r.index then return true, false end
        r.var:SetIndex(idx)
    elseif r.kind == "int" or r.kind == "float" then
        if type(value) ~= "number" then return false, "expects a number" end
        if type(r.min) == "number" and type(r.max) == "number" and r.max > r.min then value = math.max(r.min, math.min(r.max, value)) end
        if type(r.value) == "number" and type(value) == "number" and math.abs(r.value - value) < 0.0001 then return true, false end
        r.var:SetValue(value)
    else
        return false, "unsupported type " .. tostring(r.type)
    end
    return true, true
end

local function Pending()
    local ok, v = pcall(function() return Settings():NeedsConfirmation() end)
    return ok and v
end

---One line describing frame generation as the game currently has it (for the log).
local function FrameGenState()
    local kind, fg = Read("/graphics/presets", "FrameGeneration"), Read("/graphics/presets", "DLSSFrameGen")
    return string.format("frame generation type=%s, DLSS switch=%s",
        kind and Pretty(kind.value) or "?", fg and tostring(fg.value) or "?")
end

---Writes the game's settings file now instead of only when its own settings screen closes.
local function SaveUserSettings()
    return pcall(function() GetSingleton("inkMenuScenario"):GetSystemRequestsHandler():RequestSaveUserSettings() end)
end

-- The page shows about 45 settings and each one is several calls into the game, so what is shown is
-- read at most twice a second, and again at once after anything here has changed a setting.
local SHOWN_SECONDS = 0.5
local shown, shownAt = {}, -math.huge

local function Refresh() shownAt = -math.huge end

---The setting as last read for the page, and its option texts for a list.
local function Shown(r)
    local now = os.clock()
    if now - shownAt > SHOWN_SECONDS or now < shownAt then shown, shownAt = {}, now end
    local key = r[1] .. r[2]
    local e = shown[key]
    if not e then
        local cur = Read(r[1], r[2])
        e = { cur = cur }
        if cur and cur.kind == "list" then
            e.labels = {}
            for i, o in ipairs(cur.options) do e.labels[i] = Pretty(o) end
        end
        shown[key] = e
    end
    return e.cur, e.labels
end

function Graphics.Apply(silent)
    Refresh()
    return Core.Try("Apply graphics", function()
        local ss = Settings()
        ss:ConfirmChanges()
        local restart, reload = false, false
        pcall(function() restart = ss:NeedsRestartToApply() end)
        pcall(function() reload = ss:NeedsLoadLastCheckpoint() end)
        if restart then
            -- Settings that need a restart (frame generation is one) are only kept once the game's own
            -- "restart required" prompt has been confirmed. Without it the game quietly drops them.
            local asked = pcall(function() ss:RequestNeedsRestartDialog() end)
            Core.Log("info", "Restart-required change: game prompt " .. (asked and "requested" or "NOT available") .. "; " .. FrameGenState())
            Core.Notify("Close the CET overlay, CONFIRM the game's restart prompt, then restart the game.", "warn")
        elseif reload then
            Core.Notify("Graphics applied. Some changes need a reload of the last save.", "warn")
        elseif not silent then
            Core.Notify("Graphics settings applied.")
        end
        local saved = SaveUserSettings()
        if not saved then Core.Log("warn", "Could not ask the game to save its settings file.") end
    end)
end

function Graphics.Discard()
    Refresh()
    Core.Try("Discard graphics", function()
        Settings():RejectChanges()
        Core.Notify("Pending graphics changes discarded.", "info")
    end)
end

-- =====================================================================================================
-- Settings shown on the page.  cost: how much FPS the setting typically takes when raised.
-- =====================================================================================================

local P, A, RT, B, D = "/graphics/presets", "/graphics/advanced", "/graphics/raytracing", "/graphics/basic", "/video/display"

local SECTIONS = {
    { title = "Upscaling & frame generation", note = "The biggest FPS levers. DLSS renders at a lower resolution and upscales the picture.", rows = {
        { P, "ResolutionScaling", "Upscaler", cost = "huge", tip = "DLSS is best on NVIDIA cards." },
        { P, "DLSS", "DLSS mode", cost = "huge", tip = "Quality = sharpest, Balanced = in between, Performance = most FPS (what the Balanced quality preset uses)." },
        { P, "DLSS_BackendPreset", "DLSS model", tip = "Transformer looks noticeably sharper than Legacy for a few % FPS. Transformer2 is newer and heavier on 40-series cards." },
        { P, "DLSS_NewSharpness", "DLSS sharpness" },
        { P, "DLSSFrameGen", "DLSS Frame Generation", cost = "huge", tip = "Roughly doubles displayed FPS. Needs Windows hardware GPU scheduling on." },
        { P, "FrameGeneration", "Frame generation type", tip = "Pick DLSS on an RTX card (needs Windows hardware GPU scheduling). Off here also turns DLSS Frame Generation off." },
        { D, "ReflexMode", "NVIDIA Reflex", tip = "Lowers input lag. Keep Enabled (forced on with Frame Generation)." },
        { P, "DynamicResolutionScaling", "Dynamic resolution", tip = "Leave off when using DLSS." },
    } },
    { title = "Display", rows = {
        { D, "VSync", "V-Sync", tip = "Off with G-Sync/FreeSync and Reflex." },
        { D, "MaximumFPS_OnOff", "FPS limit" },
        { D, "MaximumFPS_Value", "FPS limit value" },
        { D, "Resolution", "Resolution", readonly = true },
        { D, "WindowMode", "Window mode", readonly = true },
    } },
    { title = "Quality", rows = {
        { P, "TextureQuality", "Texture quality", cost = "vram", tip = "The biggest user of video memory. Changes need a restart." },
        { A, "ScreenSpaceReflectionsQuality", "Screen space reflections", cost = "high", tip = "Ultra/Psycho cost a lot for little gain. High is the sweet spot." },
        { A, "VolumetricFogResolution", "Volumetric fog", cost = "high" },
        { A, "VolumetricCloudsQuality", "Volumetric clouds", cost = "high" },
        { A, "AmbientOcclusion", "Ambient occlusion", cost = "medium" },
        { A, "CascadedShadowsResolution", "Cascaded shadow resolution", cost = "medium" },
        { A, "CascadedShadowsRange", "Cascaded shadow range", cost = "medium" },
        { A, "LocalShadowsQuality", "Local shadows", cost = "medium" },
        { A, "DistantShadowsResolution", "Distant shadows", cost = "low" },
        { A, "ShadowMeshQuality", "Shadow mesh quality", cost = "low" },
        { A, "MirrorQuality", "Mirror quality", cost = "medium" },
        { A, "SubsurfaceScatteringQuality", "Subsurface scattering", cost = "low" },
        { A, "MaxDynamicDecals", "Dynamic decals", cost = "low" },
        { A, "LODPreset", "Level of detail", cost = "medium" },
        { A, "ColorPrecision", "Color precision", cost = "low" },
        { A, "Anisotropy", "Anisotropic filtering", cost = "low" },
        { A, "ContactShadows", "Contact shadows", cost = "low" },
        { A, "FacialTangentUpdates", "Improved facial lighting", cost = "low" },
        { "/gameplay/performance", "CrowdDensity", "Crowd density", cost = "cpu" },
    } },
    { title = "Ray tracing", note = "The most expensive settings in the game. Needs a graphics card that supports ray tracing, and usually an upscaler.", rows = {
        { RT, "RayTracing", "Ray tracing", cost = "huge" },
        { RT, "RayTracedReflections", "RT reflections", cost = "high" },
        { RT, "RayTracedSunShadows", "RT sun shadows", cost = "medium" },
        { RT, "RayTracedLocalShadows", "RT local shadows", cost = "medium" },
        { RT, "RayTracedLighting", "RT lighting", cost = "high" },
        { RT, "RayTracedPathTracing", "Path tracing", cost = "huge", tip = "Extremely demanding: for top-end graphics cards only." },
    } },
    { title = "Post-processing", rows = {
        { B, "FieldOfView", "Field of view" },
        { B, "MotionBlur", "Motion blur" },
        { B, "DepthOfField", "Depth of field" },
        { B, "LensFlares", "Lens flares" },
        { B, "FilmGrain", "Film grain" },
        { B, "ChromaticAberration", "Chromatic aberration" },
        { B, "Vignette", "Vignette" },
    } },
}

-- Presets are written to suit any PC: every entry is applied only if this game and graphics card offer
-- it, and a list of choices means "the first one that exists here" (DLSS on NVIDIA, else FSR, else XeSS).
-- Balanced: upscaler on, no frame generation, the expensive-but-subtle effects lowered, the rest kept high.
local UPSCALER = { "DLSS", "FSR", "XeSS" }
local PRESETS = {
    {
        id = "balanced", name = "Balanced quality",
        blurb = "Upscaling on (DLSS, FSR or XeSS, whichever your card has), no frame generation, high textures and shadows, costly effects trimmed. No ray tracing.",
        values = {
            { P, "ResolutionScaling", UPSCALER }, { P, "DLSS", "Performance" }, { P, "DLSS_BackendPreset", "Transformer" },
            { P, "DLSSFrameGen", false }, { P, "FrameGeneration", "Off" }, { P, "DynamicResolutionScaling", false },
            { D, "ReflexMode", "Enabled" }, { D, "VSync", "Off" }, { D, "MaximumFPS_OnOff", false },
            { P, "TextureQuality", "High" },
            { A, "ScreenSpaceReflectionsQuality", "High" }, { A, "VolumetricFogResolution", "Medium" },
            { A, "VolumetricCloudsQuality", "Medium" }, { A, "AmbientOcclusion", "Medium" },
            { A, "CascadedShadowsResolution", "Medium" }, { A, "CascadedShadowsRange", "Medium" },
            { A, "LocalShadowsQuality", "Medium" }, { A, "DistantShadowsResolution", "High" },
            { A, "ShadowMeshQuality", "High" }, { A, "MirrorQuality", "Medium" }, { A, "SubsurfaceScatteringQuality", "High" },
            { A, "MaxDynamicDecals", "High" }, { A, "LODPreset", "High" }, { A, "ColorPrecision", "High" },
            { A, "Anisotropy", "16" }, { A, "ContactShadows", true }, { A, "FacialTangentUpdates", true },
            { RT, "RayTracing", false }, { RT, "RayTracedPathTracing", false },
            { "/gameplay/performance", "CrowdDensity", "High" },
        },
    },
    {
        id = "quality", name = "Quality + RT reflections",
        blurb = "Balanced with a sharper upscaler mode and ray-traced reflections. Much lower FPS; needs a card that supports ray tracing.",
        base = "balanced", needs = { RT, "RayTracing" },
        values = {
            { P, "DLSS", "Quality" }, { RT, "RayTracing", true }, { RT, "RayTracedReflections", true },
            { RT, "RayTracedSunShadows", false }, { RT, "RayTracedLocalShadows", false }, { RT, "RayTracedLighting", "Off" },
        },
    },
    {
        id = "performance", name = "Max FPS",
        blurb = "Balanced plus Frame Generation and medium effects, for the most frames on screen.",
        base = "balanced",
        values = {
            -- NVIDIA frame generation: with Windows GPU scheduling on, the "FrameGeneration" list offers
            -- "DLSS" and choosing "Off" there switches DLSSFrameGen back off. Without it the list only
            -- has Off/FSR3 and the DLSSFrameGen switch is all there is.
            { P, "DLSSFrameGen", true }, { P, "FrameGeneration", { "DLSS", "FSR", "Off" } },
            { P, "DLSS", "Performance" }, { A, "ScreenSpaceReflectionsQuality", "Medium" },
            -- Volumetric clouds have no "Low" in this game (Off/Medium/High/Ultra): Medium comes from the base.
            { A, "VolumetricFogResolution", "Low" },
            { A, "CascadedShadowsResolution", "Low" }, { A, "LocalShadowsQuality", "Low" }, { A, "MirrorQuality", "Low" },
        },
    },
}

local function PresetValues(id)
    for _, p in ipairs(PRESETS) do
        if p.id == id then
            local out = {}
            if p.base then for _, v in ipairs(PresetValues(p.base)) do table.insert(out, v) end end
            for _, v in ipairs(p.values) do table.insert(out, v) end
            return out
        end
    end
    return {}
end

local function AllRows()
    local out = {}
    for _, s in ipairs(SECTIONS) do
        for _, r in ipairs(s.rows) do if not r.readonly then table.insert(out, r) end end
    end
    return out
end

---Saves every editable setting so a preset can be undone.
local function Snapshot()
    local snap = {}
    for _, r in ipairs(AllRows()) do
        local cur = Read(r[1], r[2])
        if cur then
            local v = cur.value
            local text = nil
            -- Lists are restored by the option's text: the list itself can differ after a game update,
            -- a driver change or a new graphics card, and then a remembered position would be wrong.
            if cur.kind == "list" then v, text = cur.index, tostring(cur.value) end
            table.insert(snap, { r[1], r[2], v, text })
        end
    end
    return snap
end

function Graphics.ApplyPreset(id)
    Core.WithPlayer("Preset", function()
        for _, p in ipairs(PRESETS) do
            if p.id == id and p.needs and not Read(p.needs[1], p.needs[2]) then
                Core.Notify(p.name .. " needs a setting this PC or game version does not offer. Nothing was changed.", "warn")
                return
            end
        end
        if type(Config.data.values.graphicsUndo) ~= "table" then
            Config.data.values.graphicsUndo = Snapshot()   -- keep the very first snapshot (your own settings)
        end
        local skipped, changed = {}, {}
        for _, v in ipairs(PresetValues(id)) do
            -- One setting the game refuses is skipped like a missing one; it must not stop the rest
            -- half way, with the snapshot already taken and nothing confirmed.
            local called, ok, info = pcall(Write, v[1], v[2], v[3])
            if not called then ok, info = false, ok end      -- ok holds the error text here
            if not ok then
                table.insert(skipped, v[2] .. " (" .. tostring(info) .. ")")
            elseif info then
                table.insert(changed, v[2])
            end
        end
        Core.Log("info", "Preset '" .. id .. "' changed: " .. (#changed > 0 and table.concat(changed, ", ") or "nothing (already set)"))
        Config.data.values.graphicsPreset = id
        Config.Touch()
        Graphics.Apply(true)
        if #skipped > 0 then
            Core.Log("warn", "Preset skipped: " .. table.concat(skipped, ", "))
            Core.Notify(string.format("Preset applied (%d setting(s) not available, see log).", #skipped), "warn")
        else
            Core.Notify("Preset applied.")
        end
    end)
end

function Graphics.Undo()
    local snap = Config.data.values.graphicsUndo
    if type(snap) ~= "table" then Core.Notify("Nothing to undo.", "warn") return end
    Core.Try("Undo graphics", function()
        local failed = {}
        for _, v in ipairs(snap) do
            local ok, done = false, nil
            if type(v[4]) == "string" then ok, done = pcall(Write, v[1], v[2], v[4]) end       -- by option text
            if not (ok and done) then ok, done = pcall(Write, v[1], v[2], v[3]) end           -- older snapshots: by position
            if not (ok and done) then failed[#failed + 1] = tostring(v[2]) end
        end
        if not Graphics.Apply(true) then
            Core.Notify("The game did not accept the restore. Your saved settings are kept: try Undo again.", "error")
            return
        end
        Config.data.values.graphicsUndo = nil
        Config.data.values.graphicsPreset = nil
        Config.Touch()
        if #failed > 0 then
            Core.Log("warn", "Undo could not restore: " .. table.concat(failed, ", "))
            Core.Notify(string.format("Your previous graphics settings are back, except %d that this PC no longer offers (see log).", #failed), "warn")
        else
            Core.Notify("Your previous graphics settings are back.")
        end
    end)
end

-- =====================================================================================================
-- Benchmark
-- =====================================================================================================

local BENCH_SECONDS = 20
local benchName = ""
local benchRuns = 0

---True when NVIDIA or FSR frame generation is really selected.
local function FrameGenOn()
    local kind = Read(P, "FrameGeneration")
    if kind and kind.kind == "list" and kind.value ~= nil then
        local hasDlss = FindOption(kind.options, "DLSS") ~= nil
        if Pretty(kind.value) ~= "Off" then return true end
        if hasDlss then return false end              -- the list is in charge when it offers DLSS
    end
    local fg = Read(P, "DLSSFrameGen")
    return (fg and fg.value == true) or false
end

local function SettingsSummary()
    local parts = {}
    local up = Read(P, "ResolutionScaling")
    local dl = Read(P, "DLSS")
    local rt = Read(RT, "RayTracing")
    if up then table.insert(parts, Pretty(up.value)) end
    if dl and up and tostring(up.value):find("DLSS") then table.insert(parts, Pretty(dl.value)) end
    table.insert(parts, FrameGenOn() and "FG on" or "FG off")
    if rt then table.insert(parts, rt.value and "RT on" or "RT off") end
    return table.concat(parts, ", ")
end

function Graphics.StartBenchmark()
    if bench then return end
    -- Numbering carries on from the results kept from earlier sessions, so two rows never share a name.
    local kept = Config.data.values.benchmarks
    local last = 0
    if type(kept) == "table" then
        for _, r in ipairs(kept) do
            local k = type(r) == "table" and tonumber(tostring(r.label):match("^Run (%d+)$")) or nil
            if k and k > last then last = k end
        end
    end
    benchRuns = math.max(benchRuns, last) + 1
    local n = benchRuns
    local label = benchName ~= "" and benchName or ("Run " .. n)
    bench = { left = BENCH_SECONDS, label = label, sum = 0, n = 0, frames = {}, settings = SettingsSummary() }
    Core.Notify("Benchmark started: play normally for " .. BENCH_SECONDS .. " s.", "info")
end

function Graphics.FinishBenchmark()
    local b = bench
    bench = nil
    if not b or b.n == 0 then return end
    table.sort(b.frames, SlowestFirst)
    local result = {
        label = b.label, settings = b.settings, time = os.date("%H:%M"),
        avg = b.n / b.sum, low1 = LowOnePercent(b.frames),
    }
    if type(Config.data.values.benchmarks) ~= "table" then Config.data.values.benchmarks = {} end
    table.insert(Config.data.values.benchmarks, result)
    while #Config.data.values.benchmarks > 12 do table.remove(Config.data.values.benchmarks, 1) end
    Config.Touch()
    Core.Notify(string.format("Benchmark '%s': %.0f FPS avg, %.0f 1%% low", result.label, result.avg, result.low1))
end

-- =====================================================================================================
-- FPS overlay feature
-- =====================================================================================================

Features.Define({
    id = "fps", page = "graphics", group = "FPS counter",
    name = "FPS counter",
    desc = "On-screen FPS, frame time, 1% low and a live graph. Works with the overlay closed.",
    needsPlayer = false,
})

local CORNERS = { "Top left", "Top right", "Bottom left", "Bottom right" }

local GOOD, CLOSE, BAD = { 0.35, 0.95, 0.45, 1 }, { 1, 0.8, 0.2, 1 }, { 1, 0.3, 0.3, 1 }

-- The fps settings have no defaults in config.lua, so a hand-edited config.json is not cleaned up for
-- them: read them as numbers here, or a stray string would break the counter on every frame.
local function Target() return tonumber(Config.data.values.fpsTarget) or 60 end
local function Corner()
    local c = tonumber(Config.data.values.fpsCorner)
    return c and Core.Clamp(math.floor(c), 0, #CORNERS - 1) or 1
end

local function FpsColor(fps)
    fps = tonumber(fps) or 0
    local target = Target()
    if fps >= target then return GOOD end
    if fps >= target * 0.75 then return CLOSE end
    return BAD
end

local fgCache = { t = -10, on = false }

function Graphics.DrawOverlay()
    if not Features.byId.fps.enabled then return end
    local v = Config.data.values
    if Core.time - fgCache.t > 2 then fgCache.t, fgCache.on = Core.time, FrameGenOn() end

    local sw, sh = GetDisplayResolution()
    local corner = Corner()
    local pad = 14
    local x = (corner == 1 or corner == 3) and (sw - pad) or pad
    local y = (corner >= 2) and (sh - pad) or pad
    ImGui.SetNextWindowPos(x, y, ImGuiCond.Always, (corner == 1 or corner == 3) and 1 or 0, (corner >= 2) and 1 or 0)
    ImGui.SetNextWindowBgAlpha(0.55)
    local f = ImGuiWindowFlags
    Theme.Push()
    if ImGui.Begin("##ncm_fps", f.NoDecoration + f.NoInputs + f.AlwaysAutoResize + f.NoSavedSettings + f.NoFocusOnAppearing + f.NoNav) then
        local c = FpsColor(stats.fps)
        ImGui.SetWindowFontScale(v.fpsCompact and 1.0 or 1.15)
        ImGui.TextColored(c[1], c[2], c[3], 1, string.format("%3.0f FPS", stats.fps))
        if not v.fpsCompact then
            ImGui.SetWindowFontScale(0.9)
            ImGui.SameLine()
            W.Dim(string.format("%.1f ms", stats.ms))
            local lc = FpsColor(stats.low1)
            ImGui.TextColored(lc[1], lc[2], lc[3], 1, string.format("1%% low %3.0f", stats.low1))
            ImGui.SameLine()
            W.Dim(string.format("min %.0f / max %.0f", stats.min, stats.max))
            if fgCache.on then W.Dim("Frame Gen on: more frames are shown") end
            if v.fpsGraph ~= false and ImGui.PlotLines then
                pcall(ImGui.PlotLines, "##fpsgraph", graph, #graph, 0, "", 0, math.max(60, stats.max * 1.1), 190, 40)
            end
        end
        if bench then
            Theme.Text(Theme.current.accent, string.format("BENCH %s  %.0fs", bench.label, math.max(0, bench.left)))
        end
    end
    ImGui.End()
    Theme.Pop()
end

-- =====================================================================================================
-- Page
-- =====================================================================================================

local COST_COLORS = {
    huge = { 1, 0.35, 0.35, 1 }, high = { 1, 0.55, 0.25, 1 }, medium = { 1, 0.85, 0.3, 1 },
    low = { 0.55, 0.85, 0.55, 1 }, vram = { 0.6, 0.7, 1, 1 }, cpu = { 0.6, 0.7, 1, 1 },
}
local COST_LABEL = { huge = "big FPS impact", high = "high cost", medium = "medium cost", low = "low cost", vram = "uses VRAM", cpu = "uses CPU" }

local saveQueued = false

---A row was changed by hand. The game is told on the next update, never while the overlay is being
---drawn: changing render settings in the middle of a frame has crashed graphics drivers.
local function Change(r, value)
    Core.Defer(r[3], function()
        Refresh()
        local called, ok, changed = pcall(Write, r[1], r[2], value)
        if not (called and ok) then
            -- Write's second result (or pcall's error) says why.
            Core.Notify(r[3] .. ": " .. tostring(called and changed or ok), "warn")
            return
        end
        if not changed then return end
        if Config.data.values.graphicsPreset then Config.data.values.graphicsPreset = nil; Config.Touch() end
        -- Settings that take effect at once still have to reach the game's settings file.
        if not saveQueued then
            saveQueued = true
            Core.After(2, "save graphics", function()
                saveQueued = false
                if not Pending() then SaveUserSettings() end
            end)
        end
    end)
end

local function DrawRow(r)
    local cur, labels = Shown(r)
    if not cur then return end
    ImGui.PushID(r[1] .. r[2])
    ImGui.AlignTextToFramePadding()
    ImGui.Text(r[3])
    if r.tip then W.Tooltip(r.tip) end
    if r.cost then
        ImGui.SameLine(200)
        local c = COST_COLORS[r.cost]
        ImGui.TextColored(c[1], c[2], c[3], 0.9, COST_LABEL[r.cost])
    end
    ImGui.SameLine(320)
    ImGui.SetNextItemWidth(220)

    if r.readonly then
        W.Dim(Pretty(cur.value))
    elseif cur.kind == "bool" then
        local v, pressed = W.Switch(r[2], cur.value == true)
        if pressed then Change(r, v) end
    elseif cur.kind == "list" then
        local idx, changed = ImGui.Combo("##v", cur.index, labels, #labels)
        if changed and type(idx) == "number" then Change(r, idx) end
    elseif cur.kind == "int" then
        local v, used = ImGui.SliderInt("##v", cur.value, cur.min or 0, cur.max or 100)
        if used and type(v) == "number" then Change(r, v) end
    elseif cur.kind == "float" then
        local v, used = ImGui.SliderFloat("##v", cur.value, cur.min or 0, cur.max or 1, "%.2f")
        if used and type(v) == "number" then Change(r, v) end
    else
        W.Dim(Pretty(cur.value))
    end
    ImGui.PopID()
end

local open = { ["Upscaling & frame generation"] = true }

local function DrawPresets(now)
    W.Section("Presets", "each changes about 30 settings at once; click twice to confirm")
    local active = Config.data.values.graphicsPreset
    for _, p in ipairs(PRESETS) do
        if W.Confirm("preset" .. p.id, p.name .. (active == p.id and "  (active)" or ""), now, 250) then
            Core.Defer("Preset", function() Graphics.ApplyPreset(p.id) end)
        end
        ImGui.SameLine()
        W.Wrapped(p.blurb)
    end
    W.Help("A preset only changes settings your PC offers, and skips the rest. Your own settings are saved first, so Undo brings them back. Texture quality changes need a game restart.")
    local hasUndo = type(Config.data.values.graphicsUndo) == "table"
    W.BeginDisabled(not hasUndo)
    if W.Confirm("gfxundo", "Undo: restore my original settings", now, 360) then Core.Defer("Undo graphics", Graphics.Undo) end
    W.EndDisabled()
    W.Tooltip("Your settings from before the first preset were saved and can be restored exactly.")
end

local function DrawFpsSettings()
    local f = Features.byId.fps
    if not f.enabled then return end
    local v = Config.data.values
    ImGui.Indent(48)
    ImGui.SetNextItemWidth(140)
    local c, ch = ImGui.Combo("Position##fps", Corner(), CORNERS, #CORNERS)
    if ch then v.fpsCorner = c; Config.Touch() end
    ImGui.SameLine()
    ImGui.SetNextItemWidth(120)
    local t, used = ImGui.SliderInt("Target FPS##fps", Target(), 30, 200)
    if used then v.fpsTarget = t; Config.Touch() end
    W.Help("The counter turns green at or above this, yellow a bit below, red well below.")
    local compact, p1 = ImGui.Checkbox("Compact##fps", v.fpsCompact == true)
    if p1 then v.fpsCompact = compact; Config.Touch() end
    ImGui.SameLine()
    local g, p2 = ImGui.Checkbox("Graph##fps", v.fpsGraph ~= false)
    if p2 then v.fpsGraph = g; Config.Touch() end
    ImGui.Unindent(48)
end

local function DrawBenchmark()
    W.Section("Benchmark", "compare settings with numbers, not feelings")
    if bench then
        ImGui.ProgressBar(1 - bench.left / BENCH_SECONDS, 300, 0, string.format("%s: %.0f s left", bench.label, math.max(0, bench.left)))
        ImGui.SameLine()
        if W.Button("Cancel##bench") then bench = nil end
    else
        ImGui.SetNextItemWidth(200)
        local typed, edited = ImGui.InputTextWithHint("##benchname", "Label (e.g. 'before preset')", benchName, 48)
        if edited and type(typed) == "string" then benchName = typed end
        ImGui.SameLine()
        if W.Primary("Run " .. BENCH_SECONDS .. " s benchmark") then Graphics.StartBenchmark() end
        W.Dim("Stand in the same busy spot each time (e.g. a crowded street) for a fair comparison.")
    end

    local list = Config.data.values.benchmarks
    if type(list) ~= "table" then list = {} end
    if #list > 0 and ImGui.BeginTable and ImGui.BeginTable("##bench", 5, ImGuiTableFlags.RowBg + ImGuiTableFlags.BordersInnerH) then
        local stretch = ImGuiTableColumnFlags.WidthStretch or 0
        ImGui.TableSetupColumn("Run", stretch, 1.4); ImGui.TableSetupColumn("Avg FPS", stretch, 0.9); ImGui.TableSetupColumn("1% low", stretch, 0.9)
        ImGui.TableSetupColumn("Settings", stretch, 4); ImGui.TableSetupColumn("Time", stretch, 0.8)
        ImGui.TableHeadersRow()
        for i = #list, 1, -1 do
            local r = list[i]
            -- A damaged entry in config.json is left out instead of breaking the table.
            if type(r) == "table" and type(r.avg) == "number" and type(r.low1) == "number" then
                ImGui.TableNextRow()
                ImGui.TableNextColumn(); ImGui.Text(tostring(r.label))
                ImGui.TableNextColumn(); local c = FpsColor(r.avg); ImGui.TextColored(c[1], c[2], c[3], 1, string.format("%.0f", r.avg))
                ImGui.TableNextColumn(); local l = FpsColor(r.low1); ImGui.TextColored(l[1], l[2], l[3], 1, string.format("%.0f", r.low1))
                ImGui.TableNextColumn(); W.Dim(tostring(r.settings or ""))
                ImGui.TableNextColumn(); W.Dim(tostring(r.time or ""))
            end
        end
        ImGui.EndTable()
        if ImGui.SmallButton("Clear results") then Config.data.values.benchmarks = {}; Config.Touch() end
    end
end

local function DrawPendingBar(pending)
    if not pending then return end
    local p = Theme.current
    Theme.Text(p.accent, "You have unapplied graphics changes.")
    ImGui.SameLine()
    if W.Primary("Apply##gfx") then Core.Defer("Apply graphics", function() Graphics.Apply() end) end
    ImGui.SameLine()
    if W.Button("Discard##gfx") then Core.Defer("Discard graphics", Graphics.Discard) end
end

function Graphics.Draw(now)
    -- live stats line
    local c = FpsColor(stats.fps)
    ImGui.TextColored(c[1], c[2], c[3], 1, string.format("%.0f FPS", stats.fps))
    ImGui.SameLine()
    W.Dim(string.format("%.1f ms   1%% low %.0f   (game frames; Frame Generation shows more)", stats.ms, stats.low1))

    DrawFpsSettings()
    local pending = Pending()
    ImGui.PushID("top")
    DrawPendingBar(pending)
    ImGui.PopID()
    DrawPresets(now)
    DrawBenchmark()

    W.Section("Live settings", "some change at once; the rest wait until you press Apply")
    for _, s in ipairs(SECTIONS) do
        local isOpen = open[s.title]
        if ImGui.CollapsingHeader then
            local flags = isOpen and ImGuiTreeNodeFlags and ImGuiTreeNodeFlags.DefaultOpen or 0
            isOpen = ImGui.CollapsingHeader(s.title, flags)
        end
        if isOpen then
            if s.note then W.Wrapped(s.note) end
            for _, r in ipairs(s.rows) do DrawRow(r) end
            ImGui.Spacing()
        end
    end
    ImGui.PushID("bottom")
    DrawPendingBar(pending)
    ImGui.PopID()
end

---Logged at every session start: shows whether frame generation survived the restart.
function Graphics.LogState()
    Core.Log("info", "Graphics: " .. SettingsSummary() .. "; " .. FrameGenState())
end

---Writes every available option list to graphics_options.json (for tuning presets to this game version).
function Graphics.DumpOptions()
    local out = {}
    for _, s in ipairs(SECTIONS) do
        for _, r in ipairs(s.rows) do
            local cur = Read(r[1], r[2])
            if cur then
                out[#out + 1] = { group = r[1], name = r[2], kind = cur.kind, value = cur.value,
                                  options = cur.options, min = cur.min, max = cur.max }
            end
        end
    end
    local ok, text = pcall(json.encode, out)
    if ok then
        local f = io.open("graphics_options.json", "w")
        if f then f:write(text); f:close() end
    end
end

return Graphics
