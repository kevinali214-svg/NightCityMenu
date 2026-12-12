-- Night City Menu :: config
-- Persists settings, enabled features, saved locations and favourites to config.json in the mod folder.

local Config = {}
local FILE = "config.json"

local function Defaults()
    return {
        schema = 1,
        settings = {
            theme = 1,              -- index into Theme.palettes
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
        },
        locations = {},             -- { name, x, y, z, yaw }
        favourites = {},            -- [tweakDbIdString] = true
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
