-- Night City Menu :: catalogue
-- Reads every record of one type from the game's database (TweakDB) into a searchable list.
-- Records are read a little per frame, inside a time budget, so opening a browser never freezes the
-- game - whether the database has 300 records or 30,000. Because the list comes from the running
-- game, anything added by other mods (modded vehicles, custom NPCs) shows up by itself.

local Core = require("modules/core")

local Catalog = { all = {} }
Catalog.__index = Catalog

local BUDGET = 0.002     -- seconds of work per frame
local hasClock = type(os) == "table" and type(os.clock) == "function"
local CHUNK = hasClock and 25 or 120      -- records between two looks at the clock (or per frame without one)
local clock = hasClock and os.clock or function() return 0 end

---def = { name = "vehicles", recordType = "gamedataVehicle_Record", index = function(record) -> item or nil }
---An item needs: sid (record name), name (shown), search (lower-case haystack).
function Catalog.New(def)
    local self = setmetatable({
        def = def, state = "idle",       -- idle | building | ready | failed
        records = nil, index = 0, items = {}, skipped = 0,
        cacheKey = nil, cache = {},
    }, Catalog)
    table.insert(Catalog.all, self)
    return self
end

function Catalog:Start()
    if self.state == "building" then return end
    local ok, records = pcall(function() return TweakDB:GetRecords(self.def.recordType) end)
    if not ok or type(records) ~= "table" then
        self.state = "failed"
        Core.Notify("Could not read " .. self.def.name .. " from the game database.", "error")
        return
    end
    self.records, self.index, self.items, self.skipped = records, 0, {}, 0
    self.state, self.cacheKey = "building", nil
    Core.Log("info", "Indexing " .. #records .. " " .. self.def.name .. " records")
end

function Catalog:Progress()
    if self.state ~= "building" or not self.records then return 0, 0 end
    return self.index, #self.records
end

function Catalog:Update()
    if self.state ~= "building" then return end
    local records, indexFn = self.records, self.def.index
    local total = #records
    local deadline = clock() + BUDGET
    repeat
        local stop = math.min(total, self.index + CHUNK)
        for i = self.index + 1, stop do
            local ok, item = pcall(indexFn, records[i])
            if ok and item then
                self.items[#self.items + 1] = item
            else
                self.skipped = self.skipped + 1
            end
        end
        self.index = stop
    until self.index >= total or not hasClock or clock() >= deadline

    if self.index >= total then
        table.sort(self.items, function(a, b)
            if a.name ~= b.name then return a.name < b.name end
            return a.sid < b.sid
        end)
        self.state, self.records, self.cacheKey = "ready", nil, nil
        Core.Notify(string.format("%s ready: %d entries.", self.def.name:gsub("^%l", string.upper), #self.items), "info")
    end
end

---Items matching `query` (plain text) and `accept(item, extra)`. The result is cached under `key`, so the
---list is only re-filtered when the search text or filter actually changes. `extra` lets a caller pass
---a fixed filter function instead of building a new closure on every frame.
function Catalog:Filter(query, key, accept, extra)
    key = tostring(query) .. "|" .. tostring(key) .. "|" .. #self.items
    if key == self.cacheKey then return self.cache end
    local q = string.lower(query or "")
    local out = {}
    for _, item in ipairs(self.items) do
        if (q == "" or item.search:find(q, 1, true)) and (accept == nil or accept(item, extra)) then
            out[#out + 1] = item
        end
    end
    self.cacheKey, self.cache = key, out
    return out
end

---Called every frame from onUpdate.
function Catalog.UpdateAll()
    for _, c in ipairs(Catalog.all) do
        if c.state == "building" then c:Update() end
    end
end

return Catalog
