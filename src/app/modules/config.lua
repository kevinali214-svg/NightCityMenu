-- Night City Menu :: config
-- Persists settings, enabled features, saved locations and favourites to config.json in the mod folder.

local Config = {}
local FILE = "config.json"
local BACKUP = "config.bak.json"       -- the file as it was before the last save
local TEMP = "config.tmp.json"         -- a save is written here first, then moved into place

local function Defaults()
    return {
        schema = 3,
        settings = {
            theme = 8,              -- index into Theme.palettes (8 = Edgerunner)
            effects = true,         -- gradients, glow and animation
            opacity = 0.97,         -- main window background
            compactRows = true,     -- toggles on one line; descriptions as tooltips
            fontScale = 1.0,
            toasts = true,
            welcomeDone = false,   -- the Getting started card on Home has been dismissed
            toastSeconds = 3.5,    -- how long a toast stays
            hudWarnings = false,    -- also show the game's own on-screen warning text
            hud = true,             -- show active-features HUD when the overlay is closed
            hudInfo = false,        -- position, heading, clock and vehicle speed on the HUD
            hudCorner = 0,         -- 0 top-left, 1 top-right, 2 bottom-left, 3 bottom-right
            rememberFeatures = true,-- re-enable toggles after a save is loaded / game restart
            pictures = true,        -- Armory: show the game's picture of the picked item beside the menu
            lastPage = "home",
        },
        features = {},              -- [featureId] = true
        values = {                  -- per-feature sliders etc.
            carryCapacity = 500,
            fusionLimit = 4,        -- Armory editor: most iconic perks added to one weapon
            damageMultiplier = 2,
            timeScale = 0.3,
            blinkDistance = 10,
            questStandoff = 25,
            wantedStars = 1,
            moneyAmount = 100000,
            weather = 1,
            spawnLimitNpc = 12,     -- most spawned NPCs alive at once (hard cap in entities.lua)
            spawnLimitVehicle = 6,
            spawnMode = 0,          -- 0 default, 1 friendly, 2 companion, 3 hostile
            spawnCount = 1,
            spawnInvulnerable = false,
            pedRadius = 15,         -- metres, for "everyone nearby" actions
            jumpMultiplier = 3.0,
            speedMultiplier = 2.0,
            flySpeed = 15,          -- noclip, metres per second
            fireRate = 3.0,         -- weapon tuning: times faster
            extraProjectiles = 4,
            magMultiplier = 3,
            bulletEffect = 1,       -- index into the bullet effect list
            timeLapse = 10,         -- game minutes per real second
            auraRadius = 10,        -- metres, kill / freeze aura
            xpMultiplier = 3.0,     -- XP and street cred gained
            radioStation = 1,       -- index into the vehicle radio station list
            factName = "",          -- quest fact last looked up
            factValue = 1,
            bonusHealth = 500,
            bonusArmor = 500,
            bonusRam = 10,
            aimMode = 1,            -- aimbot: 1 while aiming, 2 whenever a weapon is out
            aimPart = 1,            -- 1 head, 2 chest
            aimArea = 12,           -- circle radius, % of screen height
            aimRange = 60,
            aimSmooth = 0,          -- 0 snaps, up to 95
            aimVisible = true,
            aimCircle = true,
            aimNative = true,       -- turn with the game's own look-at when the script file is installed
            espWho = 1,             -- 1 enemies only, 2 everyone
            espRange = 80,
            espBoxes = true,
            espSkeleton = true,
            espHead = false,
            espNames = true,
            espDistance = true,
            espHealth = true,
            espLines = false,
            chamsStyle = 1,
            chamsWho = 1,
            chamsRange = 50,
            espArrows = true,       -- arrows at the screen edge for NPCs that are not on screen
            radarSize = 180,        -- pixels across
            radarRange = 60,        -- metres from the centre to the rim
            radarCorner = 3,        -- 1 top left, 2 top right, 3 bottom left, 4 bottom right
            radarWho = 2,           -- 1 enemies only, 2 everyone
            crossStyle = 1,         -- 1 dot, 2 cross, 3 circle, 4 cross and dot
            crossSize = 6,
            crossThickness = 2,
            crossColor = 1,
            autoHealAt = 40,        -- auto heal: below this % of health
            regenMultiplier = 5,    -- fast health regeneration: added to the regeneration rate multiplier
            headshotBonus = 2,      -- added to the headshot damage multiplier
            shopDiscount = 50,      -- % off vendor prices
            espSight = false,       -- ESP: enemies you cannot see are drawn in another colour
            aimPriority = 1,        -- aimbot: 1 nearest the crosshair, 2 nearest to you, 3 lowest health
            radarLoot = true,       -- radar: also show what World ESP has found
            lastStandAt = 25,       -- last stand: below this % of health
            lastStandScale = 0.3,   -- last stand: world speed
            weatherMinutes = 10,    -- random weather: minutes between changes
            espBoxStyle = 1,        -- 1 full box, 2 corners only
            crossHideAds = false,   -- custom crosshair: hidden while aiming down sights
            espFade = false,        -- ESP: far NPCs are drawn fainter
            radarWaypoints = true,  -- radar: quest objective, map pin and beacon
            radarNorthUp = false,   -- radar: north at the top instead of the way you look
            speedoUnit = 1,         -- speedometer: 1 km/h, 2 mph
            breakMinutes = 60,      -- break reminder
            crossReact = false,     -- custom crosshair: turns red over an enemy
            espWhen = 1,            -- ESP: 1 always, 2 with a weapon out, 3 while aiming
            vitalsWarn = true,      -- vitals: red screen edge at low health
            vitalsWarnAt = 30,      -- % of health
            -- Where each overlay sits, in % of the screen (Aim & ESP > Overlay layout).
            posCompassX = 50, posCompassY = 3,
            posThreatX = 50, posThreatY = 8.5,
            posVitalsX = 1.5, posVitalsY = 46,
            posFeedX = 98, posFeedY = 32,
            posSpeedoX = 50, posSpeedoY = 86,
            posStatsX = 50, posStatsY = 93,
            compassPin = true,      -- compass: show the map pin
            compassQuest = true,    -- compass: show the tracked quest objective
            compassLocations = false,   -- compass: show saved locations within the marker range
            markerRange = 500,      -- location markers: metres
            markerQuest = true,     -- location markers: also mark the tracked quest objective
            markerPin = true,       -- location markers: also mark the map pin
            fovValue = 90,          -- custom field of view, degrees
            zoomFov = 20,
            aimTimeScale = 0.4,     -- bullet time while aiming
            threatRange = 60,       -- threat counter
            autosaveMinutes = 10,
            worldRange = 40,        -- world ESP
            worldContainers = true,
            worldItems = true,
            worldVehicles = false,
            worldEmpty = false,     -- also mark containers that are empty
            lootKind = 1,           -- loot spawner: index into the kind list
            lootRarity = 1,
            lootTier = 1,           -- 1 as found, 2..6 tier 1..5, 7 tier 5+, 8 tier 5++
            lootCount = 5,
            armoryTab = 1,          -- Armory: 1 weapons, 2 gear, 3 items & mods, 4 vehicles, 5 quick give, 6 loot roll, 7 editor
            armoryTier = 1,         -- tier given to weapons and clothing (index into the loot tier list)
            armoryQty = 1,
            vehLightR = 0.1,        -- vehicle light colour, 0..1 per channel
            vehLightG = 0.9,
            vehLightB = 1.0,
            vehLightRainbow = false,-- vehicle lights cycle through every colour
            vehLightCycle = 6,      -- seconds for one trip round the rainbow
        },
        locations = {},             -- { name, x, y, z, yaw }
        favourites = {},            -- [tweakDbIdString] = true
        recentSpawns = {},          -- { kind, record, label }, newest first
        snippets = {},              -- Lua console: { name, code }
        weaponBuilds = {},          -- { name, features = { id = true }, values = { key = number } }
        pinned = {},                -- [featureId] = true: toggles shown in Favourites on the Player page
        recentItems = {},           -- { id, name, qty }, newest first
        sceneCombos = {},           -- Scenes page: saved combinations { name, scene, a, b }
        kits = {},                  -- item kits: { name, items = { { id, name, qty } } }
        profiles = {},              -- { name, features = { id = true }, values = { key = number|boolean } }
        fusions = {},               -- forged weapons: { id, base, name, perks = { { id, field, text, from } } } (modules/fusion.lua)
    }
end

---Copies keys that are missing from `into` (so new settings appear in old config files).
local function Merge(into, defaults)
    for k, v in pairs(defaults) do
        if into[k] == nil then
            into[k] = v
        elseif type(v) == "table" and type(into[k]) == "table" and #v == 0 and next(v) ~= nil then
            Merge(into[k], v)
        end
    end
    return into
end

-- Allowed ranges for values that would misbehave outside them (a hand-edited config.json).
local RANGES = {
    settings = { theme = { 1, 99 }, opacity = { 0.3, 1 }, fontScale = { 0.8, 1.5 }, hudCorner = { 0, 3 }, toastSeconds = { 1.5, 12 } },
    values = {
        damageMultiplier = { 1, 1000 }, timeScale = { 0.01, 1 }, jumpMultiplier = { 1, 50 }, speedMultiplier = { 1, 50 },
        flySpeed = { 1, 500 }, fireRate = { 1, 100 }, extraProjectiles = { 1, 100 }, magMultiplier = { 1, 100 },
        xpMultiplier = { 1, 100 }, armoryTab = { 1, 7 }, fusionLimit = { 1, 12 },
        -- Values the menu's own controls keep in range; clamped here too so a hand-edited config.json or profile stays sane.
        timeLapse = { 1, 60 }, weather = { 1, 9 }, radioStation = { 1, 15 }, aimMode = { 1, 2 }, aimPart = { 1, 2 }, espWho = { 1, 2 },
        chamsWho = { 1, 2 }, chamsStyle = { 1, 9 }, aimRange = { 10, 150 }, espRange = { 10, 150 }, chamsRange = { 10, 100 },
        lootKind = { 1, 8 }, lootRarity = { 1, 7 }, lootTier = { 1, 8 }, carryCapacity = { 0, 5000 }, bonusHealth = { 0, 5000 },
        bonusArmor = { 0, 5000 }, bonusRam = { 0, 60 }, pedRadius = { 3, 60 }, moneyAmount = { 0, 2147483647 }, armoryTier = { 1, 8 }, armoryQty = { 1, 9999 }, spawnCount = { 1, 30 }, lootCount = { 1, 30 }, wantedStars = { 1, 5 },
        aimSmooth = { 0, 95 }, aimArea = { 1, 100 }, blinkDistance = { 1, 500 }, questStandoff = { 5, 100 },
        radarSize = { 100, 400 }, radarRange = { 10, 200 }, radarCorner = { 1, 4 }, radarWho = { 1, 2 },
        crossStyle = { 1, 4 }, crossSize = { 1, 60 }, crossThickness = { 1, 6 }, crossColor = { 1, 5 },
        autoHealAt = { 5, 95 }, autosaveMinutes = { 2, 60 }, worldRange = { 10, 100 },
        regenMultiplier = { 1, 50 }, headshotBonus = { 0.5, 20 }, shopDiscount = { 5, 100 },
        posCompassX = { 0, 100 }, posCompassY = { 0, 100 }, posThreatX = { 0, 100 }, posThreatY = { 0, 100 },
        posVitalsX = { 0, 100 }, posVitalsY = { 0, 100 }, posFeedX = { 0, 100 }, posFeedY = { 0, 100 },
        posSpeedoX = { 0, 100 }, posSpeedoY = { 0, 100 }, posStatsX = { 0, 100 }, posStatsY = { 0, 100 },
        markerRange = { 50, 5000 }, espWhen = { 1, 3 }, vitalsWarnAt = { 5, 90 }, speedoUnit = { 1, 2 }, breakMinutes = { 10, 240 }, espBoxStyle = { 1, 2 }, weatherMinutes = { 1, 60 }, aimPriority = { 1, 3 }, lastStandAt = { 5, 90 }, lastStandScale = { 0.05, 0.95 },
        vehLightR = { 0, 1 }, vehLightG = { 0, 1 }, vehLightB = { 0, 1 }, vehLightCycle = { 1, 30 },
        fovValue = { 30, 130 }, zoomFov = { 5, 60 }, aimTimeScale = { 0.05, 0.95 }, threatRange = { 10, 150 },
    },
}
local WHOLE = { theme = true, hudCorner = true, wantedStars = true, spawnCount = true, lootCount = true,
                radarCorner = true, radarWho = true, crossStyle = true, crossColor = true, aimPriority = true,
                espBoxStyle = true, speedoUnit = true, espWhen = true, armoryTab = true, armoryTier = true, armoryQty = true, fusionLimit = true,
                timeLapse = true, weather = true, radioStation = true, aimMode = true, aimPart = true, espWho = true, chamsWho = true,
                chamsStyle = true, lootKind = true, lootRarity = true, lootTier = true, moneyAmount = true }

---Makes a loaded config safe to use: anything of the wrong type goes back to its default, numbers are clamped.
local function Sanitize(data, defaults)
    for _, key in ipairs({ "settings", "values", "features", "locations", "favourites", "recentSpawns", "snippets", "weaponBuilds", "pinned", "profiles", "recentItems", "kits", "sceneCombos", "fusions" }) do
        if type(data[key]) ~= "table" then data[key] = defaults[key] end
    end
    for _, section in ipairs({ "settings", "values" }) do
        local into, def = data[section], defaults[section]
        for k, v in pairs(def) do
            if type(into[k]) ~= type(v) then into[k] = v end
            local range = RANGES[section][k]
            if range and type(into[k]) == "number" then
                local n = into[k]
                if n ~= n then n = v end                        -- NaN
                if WHOLE[k] then n = math.floor(n + 0.5) end
                into[k] = math.max(range[1], math.min(range[2], n))
            end
        end
    end
    -- Saved locations: anything without usable coordinates is dropped, a missing name is filled in.
    local kept = {}
    for _, loc in ipairs(data.locations) do
        if type(loc) == "table" and type(loc.x) == "number" and type(loc.y) == "number" and type(loc.z) == "number" then
            if type(loc.name) ~= "string" or loc.name == "" then loc.name = "Location " .. (#kept + 1) end
            if type(loc.yaw) ~= "number" then loc.yaw = 0 end
            kept[#kept + 1] = loc
        end
    end
    data.locations = kept
    return data
end

---@return table? data, string? text  the decoded file, or nil and whatever text it held
local function ReadFile(path)
    local f = io.open(path, "r")
    if not f then return nil, nil end
    local text = f:read("*a")
    f:close()
    local ok, decoded = pcall(json.decode, text)
    if ok and type(decoded) == "table" then return decoded, text end
    return nil, text
end

function Config.Load()
    Config.loadError = nil
    local data, text = ReadFile(FILE)
    if not data then
        local broken = type(text) == "string" and text:match("%S") ~= nil
        local kept = false
        if broken then
            -- Unreadable (hand-edit gone wrong, or a write cut short): keep a copy before it is replaced.
            kept = pcall(function()
                local b = assert(io.open("config.bad.json", "w"))
                b:write(text)
                b:close()
            end)
        end
        -- The copy from before the last save is the next best thing, also when a save was interrupted
        -- between moving the old file away and the new one into place.
        data = ReadFile(BACKUP)
        if data then
            if broken then
                Config.loadError = "config.json could not be read, so the menu went back to the copy from before your last change."
                    .. (kept and " The unreadable file was kept as config.bad.json." or "")
            end
            Config.dirty = true
        elseif broken then
            Config.loadError = "config.json could not be read, so the menu started with default settings."
                .. (kept and " Your old file was kept as config.bad.json." or "")
        end
    end
    Config.data = Sanitize(Merge(data or {}, Defaults()), Defaults())
    return Config.data
end

local function WriteFile(path, text)
    local f = io.open(path, "w")
    if not f then return false end
    local ok = pcall(function() f:write(text) end)
    f:close()
    return ok
end

---Writes the config so that a crash or power cut in the middle cannot leave a half-written file: the
---new text goes to a temporary file, the current file becomes the backup, and the new one takes its place.
function Config.Save()
    local ok, text = pcall(json.encode, Config.data)
    if not ok or type(text) ~= "string" then return false end

    local moved = false
    if type(os) == "table" and os.rename and os.remove and WriteFile(TEMP, text) then
        moved = pcall(function()
            os.remove(BACKUP)
            os.rename(FILE, BACKUP)                 -- fails on a first save, when there is no file yet
            assert(os.rename(TEMP, FILE))
        end)
        if not moved then pcall(os.remove, TEMP) end
    end
    if not moved and not WriteFile(FILE, text) then return false end   -- no rename here: write it directly

    Config.dirty = false
    return true
end

---Makes the live settings safe again after something wrote many of them at once (a profile).
function Config.Sanitize()
    Sanitize(Config.data, Defaults())
end

---Marks the config for saving; the actual write is batched in onUpdate.
function Config.Touch()
    Config.dirty = true
end

---Puts settings, sliders and toggles back to their defaults. Saved locations, favourites, snippets, weapon
---builds and pinned toggles are kept. The table itself stays the same one, so nothing holds a stale copy.
function Config.Reset()
    local defaults = Defaults()
    for _, key in ipairs({ "schema", "settings", "values", "features" }) do
        Config.data[key] = defaults[key]
    end
    Config.Save()
    return Config.data
end

return Config
