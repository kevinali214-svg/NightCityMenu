-- Night City Menu :: config
-- Persists settings, enabled features, saved locations and favourites to config.json in the mod folder.

local Config = {}
local FILE = "config.json"

local function Defaults()
    return {
        schema = 2,
        settings = {
            theme = 5,              -- index into Theme.palettes (5 = Midnight Blue)
            compactRows = true,     -- toggles on one line; descriptions as tooltips
            fontScale = 1.0,
            toasts = true,
            hudWarnings = false,    -- also show the game's own on-screen warning text
            hud = true,             -- show active-features HUD when the overlay is closed
            hudCorner = 0,          -- 0 top-left, 1 top-right, 2 bottom-left, 3 bottom-right
            rememberFeatures = true,-- re-enable toggles after a save is loaded / game restart
            lastPage = "player",
        },
        features = {},              -- [featureId] = true
        values = {                  -- per-feature sliders etc.
            carryCapacity = 500,
            damageMultiplier = 2,
            timeScale = 0.3,
            blinkDistance = 10,
            wantedStars = 1,
            giveAmount = 1,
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
        },
        locations = {},             -- { name, x, y, z, yaw }
        favourites = {},            -- [tweakDbIdString] = true
        recentSpawns = {},          -- { kind, record, label }, newest first
        snippets = {},              -- Lua console: { name, code }
        weaponBuilds = {},          -- { name, features = { id = true }, values = { key = number } }
        pinned = {},                -- [featureId] = true: toggles shown in Favourites on the Player page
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

function Config.Load()
    local data = nil
    local f = io.open(FILE, "r")
    if f then
        local text = f:read("*a")
        f:close()
        local ok, decoded = pcall(json.decode, text)
        if ok and type(decoded) == "table" then data = decoded end
    end
    Config.data = Merge(data or {}, Defaults())
    -- Schema 2: the card layout arrived with its own themes; move existing installs onto the new default once.
    if (tonumber(Config.data.schema) or 1) < 2 then
        Config.data.schema = 2
        Config.data.settings.theme = 5
        Config.dirty = true
    end
    return Config.data
end

function Config.Save()
    local ok, text = pcall(json.encode, Config.data)
    if not ok then return false end
    local f = io.open(FILE, "w")
    if not f then return false end
    f:write(text)
    f:close()
    Config.dirty = false
    return true
end

---Marks the config for saving; the actual write is batched in onUpdate.
function Config.Touch()
    Config.dirty = true
end

function Config.Reset()
    Config.data = Defaults()
    Config.Save()
    return Config.data
end

return Config
