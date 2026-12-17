-- Night City Menu :: item data
-- Reads what the game's database says about an item or a vehicle: its picture, description, class and
-- the numbers that are fixed in its record. Also reads the live numbers of an item the player owns.
-- Everything here talks to the game, so it is called from deferred actions, never while drawing.

local Core = require("modules/core")

local D = {}

local function text(v)
    if type(v) == "string" then return v end
    return nil
end

---The plain name of a CName / enum value / record ID the game handed us, or nil.
local function nameOf(v)
    if type(v) == "string" then return v end
    local ok, s = pcall(function() return v.value end)
    if ok and type(s) == "string" then return s end
    return nil
end

local function localized(key)
    local ok, s = pcall(function() return Game.GetLocalizedTextByKey(key) end)
    if ok and type(s) == "string" and s ~= "" then return s end
    return nil
end

---Text that may be a "LocKey#123" reference.
local function resolve(s)
    if type(s) ~= "string" or s == "" then return nil end
    if s:sub(1, 7) == "LocKey#" then
        local ok, out = pcall(function() return Game.GetLocalizedText(s) end)
        if ok and type(out) == "string" and out ~= "" and out ~= s then return out end
        return nil
    end
    return s
end

---"Wea_AssaultRifle" -> "Assault Rifle"
function D.Pretty(itype)
    local s = tostring(itype or ""):gsub("^%a+_", "")
    s = s:gsub("(%l)(%u)", "%1 %2")
    return s
end

-- Pictures ---------------------------------------------------------------------------------------------------

local function IconFromRecord(rec, key)
    if rec == nil then return nil end
    local atlas, part
    local ok = pcall(function() atlas, part = rec:AtlasResourcePath(), rec:AtlasPartName() end)
    if not ok or atlas == nil or part == nil then return nil end
    local partName = nameOf(part)
    if partName == nil or partName == "" or partName == "None" then return nil end
    return { key = key .. "|" .. partName, atlas = atlas, part = part }
end

---The picture record "UIIcon.<name>", as { key, atlas, part }, or nil.
function D.Icon(name)
    if type(name) ~= "string" or name == "" or name == "None" then return nil end
    local ok, rec = pcall(function() return TweakDB:GetRecord("UIIcon." .. name) end)
    if not ok then return nil end
    return IconFromRecord(rec, name)
end

---Whether the player character uses the male item pictures.
local function MaleIcons()
    local male = false
    pcall(function() male = nameOf(Game.GetPlayer():GetResolvedGenderName()) == "Male" end)
    return male
end

---The picture the game's inventory shows for an item record.
function D.ItemIcon(record, tdbid)
    local path
    pcall(function() path = text(record:IconPath()) end)
    local icon = D.Icon(path)
    if icon then return icon end
    -- No fixed picture: the game works the name out from the item (as its inventory screen does).
    local name
    pcall(function()
        name = nameOf(IconsNameResolver.GetIconsNameResolver():TranslateItemToIconName(tdbid, MaleIcons()))
    end)
    return D.Icon(name)
end

-- Fixed numbers in a record ----------------------------------------------------------------------------------

local function statName(mod)
    local name
    pcall(function() name = nameOf(mod:StatType():StatType()) end)
    if name == nil then
        pcall(function() name = (nameOf(mod:StatType():GetID()) or ""):gsub("^[%w_]+%.", "") end)
    end
    if name == "" then return nil end
    return name
end

local function addModifier(acc, mod)
    local value
    if not pcall(function() value = mod:Value() end) or type(value) ~= "number" then return end   -- not a fixed number
    local stat = statName(mod)
    if not stat then return end
    local kind = "Additive"
    pcall(function() kind = nameOf(mod:ModifierType()) or kind end)
    local e = acc[stat]
    if not e then e = { add = 0, mul = 1, seen = false } acc[stat] = e end
    if kind == "Multiplier" then e.mul = e.mul * value
    elseif kind == "AdditiveMultiplier" then e.mul = e.mul * (1 + value)
    else e.add, e.seen = e.add + value, true end
end

---Sums the fixed stat modifiers of an item record: { [statName] = number }.
function D.RecordStats(record)
    local acc = {}
    local function each(list)
        if type(list) ~= "table" then return end
        for i = 1, math.min(#list, 96) do pcall(addModifier, acc, list[i]) end
    end
    pcall(function() each(record:StatModifiers()) end)
    pcall(function()
        local groups = record:StatModifierGroups()
        if type(groups) ~= "table" then return end
        for i = 1, math.min(#groups, 32) do
            pcall(function() each(groups[i]:StatModifiers()) end)
        end
    end)
    -- Only the plain sums are kept. The multipliers in a record belong to formulas the game works out
    -- per level and tier (seen in game: "CycleTime = 1 x 2" next to the real "CycleTimeBase = 0.4").
    local out = {}
    for stat, e in pairs(acc) do
        if e.seen then out[stat] = e.add end
    end
    return out
end

local function num(v, digits)
    if math.abs(v - math.floor(v + 0.5)) < 0.005 then return string.format("%d", math.floor(v + 0.5)) end
    return string.format("%." .. (digits or 2) .. "f", v)
end

-- label, icon, stats tried in order, how to print
-- A record holds its real numbers in the "...Base" stats, so those come first there.
local RECORD_ROWS = {
    { "Magazine",      "Ammunition",     { "MagazineCapacityBase", "MagazineCapacity" }, function(v) return num(v, 0) .. " rounds" end },
    { "Fire rate",     "Speedometer",    { "CycleTimeBase" }, function(v) if v <= 0 then return nil end return num(1 / v, 1) .. " / s" end },
    { "Attack speed",  "Speedometer",    { "AttacksPerSecondBase" }, function(v) return num(v, 2) .. " / s" end },
    { "Reload",        "Reload",         { "ReloadTimeBase", "ReloadTime" }, function(v) return num(v, 2) .. " s" end },
    { "Range",         "RulerSquare",    { "EffectiveRange", "Range" }, function(v) return num(v, 0) .. " m" end },
    { "Pellets",       "DotsHexagon",    { "ProjectilesPerShotBase", "ProjectilesPerShot" }, function(v) if v <= 1 then return nil end return num(v, 0) end },
    { "Charge time",   "TimerOutline",   { "BaseChargeTime" }, function(v) return num(v, 2) .. " s" end },
    { "Armor",         "Shield",         { "Armor" }, function(v) return num(v, 1) end },
    { "Zoom",          "MagnifyPlus",    { "ZoomLevel" }, function(v) return "x" .. num(v, 1) end },
    { "Weight",        "WeightKilogram", { "Weight" }, function(v) return num(v, 1) end },
}
-- An owned item reports the finished numbers.
local LIVE_ROWS = {
    { "DPS",           "Flash",          { "EffectiveDPS", "DPS" }, function(v) return num(v, 1) end },
    { "Damage / hit",  "Bullseye",       { "EffectiveDamagePerHit", "DamagePerHit" }, function(v) return num(v, 1) end },
    { "Magazine",      "Ammunition",     { "MagazineCapacity", "MagazineCapacityBase" }, function(v) return num(v, 0) .. " rounds" end },
    { "Fire rate",     "Speedometer",    { "CycleTime", "CycleTimeBase" }, function(v) if v <= 0 then return nil end return num(1 / v, 1) .. " / s" end },
    { "Attack speed",  "Speedometer",    { "AttacksPerSecond", "AttacksPerSecondBase" }, function(v) return num(v, 2) .. " / s" end },
    { "Reload",        "Reload",         { "ReloadTime", "ReloadTimeBase" }, function(v) return num(v, 2) .. " s" end },
    { "Range",         "RulerSquare",    { "EffectiveRange", "Range" }, function(v) return num(v, 0) .. " m" end },
    { "Pellets",       "DotsHexagon",    { "ProjectilesPerShot", "ProjectilesPerShotBase" }, function(v) if v <= 1 then return nil end return num(v, 0) end },
    -- The game's own weapon card shows this stat as a bonus ("+85%"), not as a multiplier: read as
    -- "x0.85" it looked like headshots did less damage.
    { "Headshot bonus", "Target",        { "HeadshotDamageMultiplier" }, function(v) return (v >= 0 and "+" or "") .. num(v * 100, 0) .. " %" end },
    { "Crit chance",   "Percent",        { "CritChance" }, function(v) return num(v, 1) .. " %" end },
    { "Crit damage",   "Flash",          { "CritDamage" }, function(v) return num(v, 0) .. " %" end },
    { "Armor",         "Shield",         { "Armor" }, function(v) return num(v, 1) end },
}

---Turns { stat = number } into rows for the page: { { label, icon, text } }. Zero values are left out.
function D.Rows(stats, live)
    local rows = {}
    for _, row in ipairs(live and LIVE_ROWS or RECORD_ROWS) do
        for _, stat in ipairs(row[3]) do
            local v = stats[stat]
            if type(v) == "number" and v > 0 then
                local shown = row[4](v)
                if shown then rows[#rows + 1] = { label = row[1], icon = row[2], text = shown } end
                break
            end
        end
    end
    return rows
end

-- Items ------------------------------------------------------------------------------------------------------

local cache, cached = {}, 0
local function remember(key, value)
    if cached > 80 then cache, cached = {}, 0 end
    cache[key], cached = value, cached + 1
    return value
end

function D.Forget() cache, cached = {}, 0 end

---Fills the {int_N}, {float_N} and {stat_N} placeholders of an effect text from its package.
---`memo.own` keeps the item's own stats once they are read (shared by all packages of one record).
local function fillText(record, s, ui, pkg, memo)
    local ints, floats = {}, {}
    pcall(function() ints = ui:IntValues() or {} end)
    pcall(function() floats = ui:FloatValues() or {} end)
    s = s:gsub("{int_(%d+)}", function(n)
        local v = type(ints) == "table" and ints[tonumber(n) + 1]
        return type(v) == "number" and num(v, 0) or nil
    end)
    s = s:gsub("{float_(%d+)}", function(n)
        local v = type(floats) == "table" and floats[tonumber(n) + 1]
        if type(v) ~= "number" then return nil end
        local shown = num(v, 2)
        if shown:find(".", 1, true) then shown = shown:gsub("0+$", ""):gsub("%.$", "") end
        return shown
    end)
    -- "{stat_0}" is the value of the first stat the text names (seen in game: "Increases Berserk
    -- duration by {stat_0} sec."): the package's own modifiers first, then the item's.
    if s:find("{stat_", 1, true) then
        local stats, acc = {}, {}
        pcall(function() stats = ui:Stats() or {} end)
        pcall(function()
            local list = pkg:Stats()
            for i = 1, math.min(#list, 32) do pcall(addModifier, acc, list[i]) end
        end)
        s = s:gsub("{stat_(%d+)}", function(n)
            local name
            pcall(function() name = nameOf(stats[tonumber(n) + 1]:StatType()) end)
            if not name then return nil end
            local v = acc[name] and acc[name].seen and acc[name].add
            if type(v) ~= "number" then
                memo.own = memo.own or D.RecordStats(record)
                v = memo.own[name]
            end
            if type(v) ~= "number" then return nil end
            local shown = num(v, 2)
            if shown:find(".", 1, true) then shown = shown:gsub("0+$", ""):gsub("%.$", "") end
            return shown
        end)
    end
    return s
end

---The game's own words for one effect package, numbers filled in and tooltip markup removed.
---Returns the text (nil when the package has none) and whether every placeholder could be filled.
local function packageText(record, pkg, memo)
    local ui = pkg:UIData()
    if ui == nil then return nil, false end
    local s = resolve(text(ui:LocalizedDescription()))
    if not s then return nil, false end
    -- The game's text carries markup for its own tooltips: <Rich color="...">+25% damage</>.
    s = (fillText(record, s, ui, pkg, memo):gsub("<[^<>]->", ""))
    -- Some descriptions carry their line breaks written out ("charge time.\n\n+100% Armor penetration").
    s = (s:gsub("\\n", "\n"))
    return s, not s:find("{", 1, true)
end

---What a mod, quickhack or attachment does, in the game's own words: the text of the effect packages it
---applies ("Increases Bleed chance by {int_0}%"), with the package's numbers filled in. Lines whose
---numbers cannot be filled in are left out.
local skipped, skippedCount = {}, 0        -- texts already logged as left out (forgotten past 200)
function D.Effects(record)
    local out, seen, memo = {}, {}, {}
    local function add(list)
        if type(list) ~= "table" then return end
        for _, pkg in ipairs(list) do
            pcall(function()
                local s, complete = packageText(record, pkg, memo)
                if not s then return end
                if not complete then
                    if not skipped[s] then
                        if skippedCount >= 200 then skipped, skippedCount = {}, 0 end
                        skipped[s], skippedCount = true, skippedCount + 1
                        Core.Log("info", "Effect text left out (numbers not filled in): " .. s)
                    end
                    return
                end
                if s == "" or seen[s] or #out >= 6 then return end
                seen[s] = true
                out[#out + 1] = s
            end)
        end
    end
    for _, method in ipairs({ "OnAttach", "OnEquip" }) do
        pcall(function() add(record[method](record)) end)
    end
    return out
end

---Every effect package a record applies, as { id = "Items.Some_Package", field = "OnAttach"|"OnEquip",
---text = the game's words or nil }. Unlike D.Effects nothing is left out: a package the game does not
---describe can still be the one that does the work (an iconic weapon's special effect often is).
---A placeholder that cannot be filled shows as "?".
function D.Packages(record)
    local out, seen, memo = {}, {}, {}
    for _, field in ipairs({ "OnAttach", "OnEquip" }) do
        pcall(function()
            local list = record[field](record)
            if type(list) ~= "table" then return end
            for i = 1, math.min(#list, 48) do
                pcall(function()
                    local pkg = list[i]
                    local id = nameOf(pkg:GetID())
                    if not id or id == "" or seen[id] then return end
                    seen[id] = true
                    local words
                    pcall(function()
                        local s = packageText(record, pkg, memo)
                        if s then
                            s = s:gsub("{[%w_]+}", "?"):gsub("^%s+", ""):gsub("%s+$", "")
                            if s ~= "" then words = s end
                        end
                    end)
                    out[#out + 1] = { id = id, field = field, text = words }
                end)
            end
        end)
    end
    return out
end

---Everything the detail panel shows about a catalogue item ({ tdbid, sid, name, type, quality }).
function D.Item(item)
    local key = "item|" .. tostring(item.sid)
    if cache[key] then return cache[key] end
    local d = { sid = item.sid, name = item.name, type = item.type, quality = item.quality, rows = {}, tags = {} }
    local record
    pcall(function() record = TweakDB:GetRecord(item.tdbid) end)
    if record == nil then return remember(key, d) end

    pcall(function() d.desc = localized(record:LocalizedDescription()) end)
    pcall(function()
        local evolution = nameOf(record:Evolution():Type())
        if evolution and evolution ~= "" and evolution ~= "None" and evolution ~= "Invalid" then d.tags[#d.tags + 1] = evolution end
    end)
    pcall(function()
        if record:TagsContains(CName.new("IconicWeapon")) == true then d.iconic = true end
    end)
    d.rows = D.Rows(D.RecordStats(record))
    d.effects = {}
    pcall(function() d.effects = D.Effects(record) end)
    d.icon = D.ItemIcon(record, item.tdbid)
    return remember(key, d)
end

-- Vehicles ---------------------------------------------------------------------------------------------------

---Everything the detail panel shows about a vehicle from the Spawner's catalogue ({ sid, name, kind }).
function D.Vehicle(item)
    local key = "vehicle|" .. tostring(item.sid)
    if cache[key] then return cache[key] end
    local d = { sid = item.sid, name = item.name, type = item.kind, rows = {}, tags = {}, vehicle = true }
    local record
    pcall(function() record = TweakDB:GetRecord(item.sid) end)
    if record == nil then return remember(key, d) end

    pcall(function() d.icon = IconFromRecord(record:Icon(), tostring(item.sid)) end)
    pcall(function()
        local model = text(record:Model():EnumName())
        if model and model ~= "" and model ~= "Invalid" then d.tags[#d.tags + 1] = model end
    end)
    pcall(function()
        local ui = record:VehicleUIData()
        local function row(label, icon, value, unit)
            if type(value) == "number" and value > 0 then
                d.rows[#d.rows + 1] = { label = label, icon = icon, text = num(value, 0) .. unit }
            elseif type(value) == "string" and value ~= "" then
                d.rows[#d.rows + 1] = { label = label, icon = icon, text = value }
            end
        end
        pcall(function() row("Power", "Engine", ui:Horsepower(), " hp") end)
        pcall(function() row("Mass", "WeightKilogram", ui:Mass(), " kg") end)
        pcall(function() row("Drive", "CarCog", resolve(text(ui:DriveLayout())), "") end)
        pcall(function() row("Year", "CalendarBlank", resolve(text(ui:ProductionYear())), "") end)
        pcall(function() d.desc = resolve(text(ui:Info())) end)
    end)
    return remember(key, d)
end

-- Items the player owns --------------------------------------------------------------------------------------

---Live numbers of an item in the player's inventory, as rows. Empty when the game gives none.
function D.Live(player, itemID)
    local rows, values = {}, {}
    local ok = pcall(function()
        local data = Game.GetTransactionSystem():GetItemData(player, itemID)
        if data == nil then return end
        local stats = data:GetStatsObjectID()
        local ss = Game.GetStatsSystem()
        local function read(stat)
            local v
            pcall(function() v = ss:GetStatValue(stats, gamedataStatType[stat]) end)
            if type(v) == "number" then values[stat] = v end
        end
        for _, row in ipairs(LIVE_ROWS) do
            for _, stat in ipairs(row[3]) do read(stat) end
        end
        read("Quality"); read("IsItemPlus")
    end)
    if not ok then return rows end
    for _, r in ipairs(D.Rows(values, true)) do rows[#rows + 1] = r end
    if type(values.Quality) == "number" then
        local tier = math.floor(values.Quality + 0.5) + 1
        local plus = math.floor((values.IsItemPlus or 0) + 0.5)
        rows[#rows + 1] = { label = "Tier", icon = "Star", text = tostring(Core.Clamp(tier, 1, 5)) .. string.rep("+", Core.Clamp(plus, 0, 2)) }
    end
    return rows
end

---The picture of an item the player owns.
function D.OwnedIcon(itemID)
    local icon
    pcall(function()
        local tdbid = ItemID.GetTDBID(itemID)
        icon = D.ItemIcon(TweakDB:GetRecord(tdbid), tdbid)
    end)
    return icon
end

return D
