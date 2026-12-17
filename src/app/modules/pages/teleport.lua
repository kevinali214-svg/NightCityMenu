-- Night City Menu :: Teleport page
-- Saved locations (persisted), back-history, blink forward, vertical nudges and raw coordinates.

local ImGui = require("modules/gui")   -- guarded ImGui: scopes left open by an error get closed
local Core = require("modules/core")
local Config = require("modules/config")
local Theme = require("modules/theme")
local W = require("modules/widgets")
local Entities = require("modules/entities")

local Teleport = {}
local history = {}           -- positions before each teleport (for "Back")
local MAX_HISTORY = 25
local ui = { name = "", coords = { 0, 0, 0 }, renaming = nil, renameText = "", filter = "" }

local function Here(player)
    local p = player:GetWorldPosition()
    return { x = p.x, y = p.y, z = p.z, yaw = player:GetWorldYaw() }
end

---Teleports the player (or the vehicle they are driving) to pos.
function Teleport.To(pos, label, skipHistory)
    return Core.WithPlayer("Teleport", function(player)
        local before = not skipHistory and Here(player) or nil
        local target = player
        local vehicle = player:GetMountedVehicle()
        if vehicle then target = vehicle end
        Game.GetTeleportationFacility():Teleport(target, Vector4.new(pos.x, pos.y, pos.z, 1), EulerAngles.new(0, 0, pos.yaw or 0))
        -- Remembered only once the teleport went through, so "Back" never leads to where you already are.
        if before then
            table.insert(history, before)
            if #history > MAX_HISTORY then table.remove(history, 1) end
        end
        if label then Core.Notify("Teleported: " .. label, "info") end
    end)
end

function Teleport.Back()
    local last = table.remove(history)
    if not last then Core.Notify("No teleport history yet.", "warn") return end
    -- A teleport that did not happen (no save loaded, a game error) keeps the place for the next try.
    if Teleport.To(last, "previous position", true) == false then table.insert(history, last) end
end

function Teleport.Blink(distance)
    Core.WithPlayer("Blink", function(player)
        local p = player:GetWorldPosition()
        local f = player:GetWorldForward()
        Teleport.To({ x = p.x + f.x * distance, y = p.y + f.y * distance, z = p.z + 0.5, yaw = player:GetWorldYaw() })
    end)
end

-- Travel: map pin and "where I look" ------------------------------------------------------------------

local TRAVEL_REASON = "NightCityMenuTravel"
local travel = { pin = nil, guard = { count = 0 } }
Teleport.travel = travel

local function RememberPin(controller)
    pcall(function()
        local pos = controller.selectedMappin:GetMappin():GetWorldPosition()
        local x, y, z = pos.x, pos.y, pos.z
        if type(x) ~= "number" or type(y) ~= "number" or type(z) ~= "number" then return end
        if x == 0 and y == 0 then return end
        travel.pin = { x = x, y = y, z = z }
    end)
end

---The pin tracked on the map right now, asked of the game itself, or nil: { x, y, z }.
---Seen in game: "Track waypoint" on the map did not reach the map observer below, so the menu said
---"no map pin yet" with a waypoint tracked. The map system knows which pin is tracked by hand.
local function TrackedPin()
    local found
    pcall(function()
        local mappins = Game.GetMappinSystem()
        local id = mappins:GetManuallyTrackedMappinID()
        if id == nil then return end
        local pin = mappins:GetMappin(id)
        if pin == nil then return end
        local pos = pin:GetWorldPosition()
        local x, y, z = pos.x, pos.y, pos.z
        if type(x) ~= "number" or type(y) ~= "number" or type(z) ~= "number" then return end
        if x ~= x or y ~= y or z ~= z or (x == 0 and y == 0) then return end
        found = { x = x, y = y, z = z }
    end)
    return found
end

---Watches the world map: placing or tracking a pin there remembers where it is.
function Teleport.Init()
    for _, method in ipairs({ "TrackCustomPositionMappin", "TrackMappin" }) do
        ObserveAfter("gameuiWorldMapMenuGameController", method, function(self) RememberPin(self) end)
    end
end

---The player cannot die for `seconds` (a pin can sit above or below the real ground).
---Teleports close together share one protection, taken away when the last of them runs out: the
---first one's timer must not end the protection of the next. Every timer runs when this build is
---unloaded, so the count always comes back to zero and the protection is always removed. A loaded
---save starts a new count: the old timers then belong to a player who is gone.
local function Protect(player, seconds)
    local guard = travel.guard
    if guard.count == 0 then
        Game.GetGodModeSystem():AddGodMode(player:GetEntityID(), gameGodModeType.Immortal, TRAVEL_REASON)
    end
    guard.count = guard.count + 1
    Core.After(seconds, "travel protection", function()
        guard.count = guard.count - 1
        if guard.count > 0 or guard ~= travel.guard then return end
        local p = Core.Player()
        if p then Game.GetGodModeSystem():RemoveGodMode(p:GetEntityID(), gameGodModeType.Immortal, TRAVEL_REASON) end
    end)
end

function Teleport.ToPin()
    local pin = TrackedPin() or travel.pin
    if not pin then
        Core.Notify("No map pin yet: open the map and place or track a pin, then try again.", "warn")
        return false
    end
    return Core.WithPlayer("Teleport", function(player)
        Protect(player, 10)
        Teleport.To({ x = pin.x, y = pin.y, z = pin.z + 1.5, yaw = player:GetWorldYaw() }, "map pin")
    end)
end

function Teleport.ToLook()
    return Core.WithPlayer("Teleport", function(player)
        local ts = Game.GetTargetingSystem()
        local ok, pos = pcall(function() return ts:GetLookAtPosition(player, true, false) end)
        if not ok then ok, pos = pcall(function() return ts:GetLookAtPosition(player) end) end
        local x, y, z
        if ok and pos ~= nil then
            pcall(function() x, y, z = pos.x, pos.y, pos.z end)
        end
        if type(x) ~= "number" or type(y) ~= "number" or type(z) ~= "number" or (x == 0 and y == 0 and z == 0) then
            Core.Notify("Nothing to land on where you are looking.", "warn")
            return
        end
        local here = player:GetWorldPosition()
        local d = Core.Distance(here, { x = x, y = y, z = z })
        if d < 1.5 then Core.Notify("You are already there.", "info") return end
        if d > 1000 then Core.Notify("That is too far away.", "warn") return end
        local k = (d - 1) / d                      -- stop a metre short of the surface
        Teleport.To({ x = here.x + (x - here.x) * k, y = here.y + (y - here.y) * k, z = here.z + (z - here.z) * k + 0.5,
                      yaw = player:GetWorldYaw() }, "where you were looking")
    end)
end

-- Touring the saved locations ------------------------------------------------------------------------------

local tour = { index = 0 }

---Teleports to the next (step 1) or previous (step -1) saved location, going round at the ends.
function Teleport.Cycle(step)
    local locs = Config.data.locations
    if #locs == 0 then Core.Notify("No saved locations yet.", "info") return false end
    tour.index = (tour.index - 1 + step) % #locs + 1
    local loc = locs[tour.index]
    return Teleport.To(loc, string.format("%s (%d/%d)", tostring(loc.name), tour.index, #locs))
end
Teleport.tour = tour

---Teleports to the saved location in position `slot` of your own order (hotkeys for the first three).
function Teleport.ToSlot(slot)
    local loc = Config.data.locations[slot]
    if not loc then Core.Notify("There is no saved location " .. tostring(slot) .. " yet.", "info") return false end
    return Teleport.To(loc, tostring(loc.name))
end

Teleport.SORTS = { "My order", "By name", "Nearest first" }

---The saved locations' indexes in the order they are shown.
function Teleport.Order(sort, pos)
    local locs = Config.data.locations
    local order = {}
    for i = 1, #locs do order[i] = i end
    -- Drawn on every frame: each location's sort key is worked out once, not on every comparison.
    local key
    if sort == 2 then
        key = {}
        for i = 1, #locs do key[i] = string.lower(tostring(locs[i].name)) end
    elseif sort == 3 and pos then
        key = {}
        for i = 1, #locs do key[i] = (locs[i].x - pos.x) ^ 2 + (locs[i].y - pos.y) ^ 2 end
    end
    if key then
        table.sort(order, function(a, b)
            local ka, kb = key[a], key[b]
            if ka == kb then return a < b end
            return ka < kb
        end)
    end
    return order
end

-- Beacon: a temporary mark, not saved ------------------------------------------------------------------------

---Drops the beacon where you stand (or moves it there). Location markers and the compass show it.
function Teleport.SetBeacon()
    local player = Core.Player()
    if not player then Core.Notify("Load a save first.", "warn") return false end
    local h = Here(player)
    Teleport.beacon = { x = h.x, y = h.y, z = h.z, yaw = h.yaw }
    Core.Notify("Beacon dropped here. Location markers and the compass point to it.", "info")
    return true
end

function Teleport.ClearBeacon()
    if not Teleport.beacon then return false end
    Teleport.beacon = nil
    Core.Notify("Beacon removed.", "info")
    return true
end

function Teleport.ToBeacon()
    local b = Teleport.beacon
    if not b then Core.Notify("There is no beacon. Drop one first.", "info") return false end
    return Teleport.To(b, "the beacon")
end

---The last map pin the menu saw, or nil: { x, y, z }.
function Teleport.Pin() return TrackedPin() or travel.pin end

-- The tracked quest objective ----------------------------------------------------------------------------------
-- The journal knows which objective is tracked; the map knows where its markers are. An objective can have
-- several markers (or none, while it is only a line of text), so the nearest one is used.

local quest = { at = -math.huge, target = nil }

local function ReadQuestTarget()
    local player = Core.Player()
    if not player then return nil end
    local here = player:GetWorldPosition()
    local journal = Game.GetJournalManager()
    local entry = journal:GetTrackedEntry()
    if not entry then return nil end
    local hash = journal:GetEntryHash(entry)
    local results = { Game.GetMappinSystem():GetQuestMappinPositionsByObjective(hash) }
    local best, bestDist = nil, math.huge
    local function consider(p)
        local ok, x, y, z = pcall(function() return p.x, p.y, p.z end)
        if not ok or type(x) ~= "number" or type(y) ~= "number" or type(z) ~= "number" then return end
        if x ~= x or y ~= y or z ~= z or (x == 0 and y == 0) then return end
        local d = (x - here.x) ^ 2 + (y - here.y) ^ 2
        if d < bestDist then best, bestDist = { x = x, y = y, z = z }, d end
    end
    for _, value in ipairs(results) do
        if type(value) == "table" then
            for _, p in ipairs(value) do consider(p) end
        end
    end
    return best
end

---Where the tracked quest objective is, or nil when nothing is tracked or it has no marker. Read once a second.
function Teleport.QuestTarget()
    if Core.time - quest.at >= 1 then
        quest.at = Core.time
        local ok, target = pcall(ReadQuestTarget)
        quest.target = ok and target or nil
        -- Said once, so the log shows whether the game answers this on the installed patch.
        if not ok and not quest.saidFail then
            quest.saidFail = true
            Core.Log("warn", "Quest marker: could not read the tracked objective: " .. tostring(target))
        elseif ok and target and not quest.saidFound then
            quest.saidFound = true
            Core.Log("info", "Quest marker: tracked objective found on the map")
        end
    end
    return quest.target
end

-- Another save is another place: "Back", the beacon, the last map pin and the protection count do not carry over.
Core.OnSessionStart(function()
    for i = #history, 1, -1 do history[i] = nil end
    Teleport.beacon = nil
    travel.pin, travel.shown, travel.shownAt = nil, nil, nil
    travel.guard = { count = 0 }
    quest.at, quest.target = -math.huge, nil
end)

---Where to arrive for a marker: `standoff` metres short of it, on the side `here` is on, turned
---`angle` degrees round the marker.
function Teleport.ShortOf(marker, here, standoff, angle)
    local ux, uy = here.x - marker.x, here.y - marker.y
    local d = math.sqrt(ux * ux + uy * uy)
    if d < 0.01 then ux, uy, d = 1, 0, 1 end
    ux, uy = ux / d, uy / d
    local a = math.rad(angle or 0)
    local rx, ry = ux * math.cos(a) - uy * math.sin(a), ux * math.sin(a) + uy * math.cos(a)
    return { x = marker.x + rx * standoff, y = marker.y + ry * standoff, z = marker.z }
end

local SETTLE_ANGLES = { 0, 25, -25, 50, -50, 80, -80, 120, -120 }

---Once the area around the arrival point has loaded, the player is put on walkable ground at the
---same distance from the marker. Tried a few times: far-away ground is not known right after arriving.
---`arrival` is where the player landed, taken on the first try.
local function SettleShortOf(marker, from, standoff, arrival, try)
    local player = Core.Player()
    if not player then return end
    local now = player:GetWorldPosition()
    -- Where the player is a second after arriving is where they landed; moved on from there since
    -- means they are already walking or driving, and are left alone.
    if try == 1 then arrival = { x = now.x, y = now.y } end
    if (now.x - arrival.x) ^ 2 + (now.y - arrival.y) ^ 2 > 36 then return end
    -- Seen in game: a marker on an upper floor (an apartment) drops you to the street below it, which
    -- is fine. Where you came to rest is checked first, and only if that is not walkable ground are
    -- other spots at the same distance tried, at the marker's height and then at yours.
    local okHere, here = pcall(Entities.GroundAt, now, now)
    if okHere and here then
        Core.Notify(string.format("You are on walkable ground %.0f m from the objective. Walk in from here.",
            math.sqrt((now.x - marker.x) ^ 2 + (now.y - marker.y) ^ 2)), "ok")
        return
    end
    for _, level in ipairs({ marker.z, now.z }) do
        for _, angle in ipairs(SETTLE_ANGLES) do
            local spot = Teleport.ShortOf(marker, from, standoff, angle)
            spot.z = level
            local ok, ground = pcall(Entities.GroundAt, spot, spot)
            if ok and ground then
                local gx, gy, gz
                pcall(function() gx, gy, gz = ground.x, ground.y, ground.z end)
                if type(gx) == "number" and type(gz) == "number" then
                    Teleport.To({ x = gx, y = gy, z = gz + 0.3, yaw = player:GetWorldYaw() }, nil, true)
                    Core.Notify(string.format("Moved onto walkable ground %.0f m from the objective. Walk in from here.", standoff), "ok")
                    return
                end
            end
        end
    end
    if try < 4 then
        Core.After(1.2, "quest arrival", function() SettleShortOf(marker, from, standoff, arrival, try + 1) end)
    else
        Core.Notify("No walkable ground found at the arrival point: you may be on a roof or behind a wall. TP back undoes it.", "warn")
    end
end

---Teleports towards the tracked quest objective's nearest marker and stops short of it, on the side
---you are coming from, so that you walk into whatever the quest is waiting for there. The game does
---not tell scripts where a quest's trigger areas are or how big, so the distance is the player's
---choice. `exact` lands on the marker itself, as this used to.
function Teleport.ToQuest(exact)
    quest.at = -math.huge                  -- read it fresh: the tracked quest may just have changed
    local q = Teleport.QuestTarget()
    if not q then
        Core.Notify("No quest marker: track a quest in the journal. Objectives without a map marker cannot be reached this way.", "warn")
        return false
    end
    local player = Core.Player()
    if not player then return false end
    local here = player:GetWorldPosition()
    local standoff = Core.Clamp(tonumber(Config.data.values.questStandoff) or 25, 5, 100)
    if exact then
        return Core.WithPlayer("Teleport", function(p)
            Protect(p, 10)
            Teleport.To({ x = q.x, y = q.y, z = q.z + 1.5, yaw = p:GetWorldYaw() }, "quest objective (on the marker)")
        end)
    end
    local from = { x = here.x, y = here.y, z = here.z }
    local d = math.sqrt((here.x - q.x) ^ 2 + (here.y - q.y) ^ 2)
    if d <= standoff + 3 then
        Core.Notify(string.format("The objective is %.0f m away: walk the rest, so the quest sees you arrive.", d), "info")
        return false
    end
    return Core.WithPlayer("Teleport", function(p)
        Protect(p, 12)
        local arrival = Teleport.ShortOf(q, from, standoff, 0)
        -- Facing the objective.
        local yaw = math.deg(math.atan2(-(q.x - arrival.x), q.y - arrival.y))
        Teleport.To({ x = arrival.x, y = arrival.y, z = q.z + 1.5, yaw = yaw }, string.format("%.0f m short of the quest objective", standoff))
        Core.After(1.0, "quest arrival", function() SettleShortOf(q, from, standoff, nil, 1) end)
    end)
end

-- Sharing saved locations ---------------------------------------------------------------------------------
-- The whole list travels as one line of text. It is only ever read as names and coordinates.

local MARK = "NCM-LOCATIONS:"
Teleport.MAX_LOCATIONS = 200
local importText = ""

local function Finite(n) return type(n) == "number" and n == n and n > -20000 and n < 20000 end

function Teleport.ExportLocations()
    local out = {}
    for _, loc in ipairs(Config.data.locations) do
        out[#out + 1] = { name = loc.name, x = loc.x, y = loc.y, z = loc.z, yaw = loc.yaw }
    end
    if #out == 0 then return nil end
    local ok, text = pcall(json.encode, out)
    if not ok or type(text) ~= "string" then return nil end
    return MARK .. text
end

---Adds shared locations to the list. Ones already saved (same name, same spot) are skipped.
---@return integer|false added
function Teleport.ImportLocations(text)
    if type(text) ~= "string" then return false end
    text = text:gsub("^%s+", ""):gsub("%s+$", "")
    if text:sub(1, #MARK) ~= MARK then
        Core.Notify("That is not a Night City Menu location list. Paste the whole line, starting with " .. MARK, "warn")
        return false
    end
    local ok, data = pcall(json.decode, text:sub(#MARK + 1))
    if not ok or type(data) ~= "table" then
        Core.Notify("That list could not be read. It may have been cut off when it was copied.", "warn")
        return false
    end
    local locs = Config.data.locations
    local added, skipped, full = 0, 0, false
    for _, item in ipairs(data) do
        if #locs >= Teleport.MAX_LOCATIONS then full = true break end
        if type(item) == "table" and Finite(item.x) and Finite(item.y) and Finite(item.z) then
            local name = type(item.name) == "string" and item.name:gsub("[%c]", ""):gsub("^%s+", ""):gsub("%s+$", "") or ""
            if name == "" then name = string.format("Location %d", #locs + 1) end
            name = name:sub(1, 64)
            local known = false
            for _, have in ipairs(locs) do
                if have.name == name and math.abs(have.x - item.x) < 0.5 and math.abs(have.y - item.y) < 0.5 and math.abs(have.z - item.z) < 0.5 then
                    known = true
                    break
                end
            end
            if known then
                skipped = skipped + 1
            else
                locs[#locs + 1] = { name = name, x = item.x, y = item.y, z = item.z, yaw = Finite(item.yaw) and item.yaw or 0 }
                added = added + 1
            end
        end
    end
    local fullText = string.format("You have %d saved locations, the most the menu keeps: delete some to import the rest.", Teleport.MAX_LOCATIONS)
    if added == 0 then
        if full then Core.Notify(fullText, "warn") return false end
        Core.Notify(skipped > 0 and "You already have every location in that list." or "That list has no usable locations.", "info")
        return false
    end
    Config.Touch()
    Core.Notify(string.format("%d location%s imported%s.%s", added, added == 1 and "" or "s",
        skipped > 0 and string.format(" (%d you already had)", skipped) or "", full and " " .. fullText or ""))
    return added
end

local function DrawSharing()
    local locs = Config.data.locations
    if ImGui.SetClipboardText and #locs > 0 then
        if W.Button("Copy all##locs") then
            local shared = Teleport.ExportLocations()
            if shared and pcall(ImGui.SetClipboardText, shared) then
                Core.Notify(string.format("%d location%s copied. Paste the text anywhere to share them.", #locs, #locs == 1 and "" or "s"), "info")
            else
                Core.Notify("Could not copy the locations.", "warn")
            end
        end
        W.Tooltip("Copies every saved location as one line of text that someone else can import.")
        ImGui.SameLine()
    end
    ImGui.SetNextItemWidth(220)
    local pasted, edited = ImGui.InputTextWithHint("##locimport", "Paste shared locations here", importText, 32768)
    if edited and type(pasted) == "string" then importText = pasted end
    ImGui.SameLine()
    W.BeginDisabled(importText == "")
    if W.Button("Import##locs") then
        local text = importText
        Core.Defer("import locations", function() if Teleport.ImportLocations(text) then importText = "" end end)
    end
    W.EndDisabled()
end

local function DrawTravel()
    -- Asked of the game twice a second, not on every frame.
    if Core.time - (travel.shownAt or -1) > 0.5 then travel.shownAt, travel.shown = Core.time, Teleport.Pin() end
    local shown = travel.shown
    W.Section("Travel", shown and string.format("pin at %.0f, %.0f, %.0f", shown.x, shown.y, shown.z) or "no map pin yet")
    if W.Primary("Teleport to map pin") then Core.Defer("teleport to pin", Teleport.ToPin) end
    ImGui.SameLine()
    if W.Button("Teleport to quest objective") then Core.Defer("teleport to quest", function() Teleport.ToQuest() end) end
    W.Tooltip("Stops short of the nearest marker of the quest you are tracking, on the side you come from, and puts you on walkable ground there. You walk the last stretch, so the quest sees you arrive. Skipping ahead can still confuse a quest: save first.")
    ImGui.SameLine()
    if W.Button("Teleport to where I look") then Core.Defer("teleport to look", Teleport.ToLook) end
    do
        local values = Config.data.values
        ImGui.SetNextItemWidth(240 * (tonumber(Config.data.settings.fontScale) or 1))
        local m, used = ImGui.SliderInt("##queststandoff", values.questStandoff or 25, 5, 100, "%d m")
        if used then values.questStandoff = m; Config.Touch() end
        ImGui.SameLine()
        W.Dim("short of the quest marker")
        ImGui.SameLine()
        W.Tooltip("How far from the quest marker you arrive. The game does not tell mods where a quest's trigger areas are, so pick more for big outdoor objectives and less indoors.")
        if ImGui.SmallButton("Onto the marker instead") then Core.Defer("teleport to quest exact", function() Teleport.ToQuest(true) end) end
        W.Tooltip("Lands on the marker itself. This can put you inside the area a quest expects you to walk into, and some quests then do not continue.")
    end
    if W.Button(Teleport.beacon and "Move beacon here" or "Drop a beacon here") then Core.Defer("beacon", Teleport.SetBeacon) end
    if Teleport.beacon then
        ImGui.SameLine()
        if W.Button("Teleport to beacon") then Core.Defer("teleport to beacon", Teleport.ToBeacon) end
        ImGui.SameLine()
        if W.Button("Remove beacon") then Teleport.ClearBeacon() end
    end
    W.Help("A beacon is a temporary mark that is not saved. Switch on Location markers or the Compass (Aim & ESP page) to see it on screen.\n\n"
        .. "Map pin: open the map and place or track a pin; the menu remembers the last one. You cannot die for 10 seconds after a pin teleport, "
        .. "and Back returns you if you land somewhere bad.")
end

function Teleport.Nudge(dz)
    Core.WithPlayer("Nudge", function(player)
        local h = Here(player)
        h.z = h.z + dz
        Teleport.To(h)
    end)
end

function Teleport.SaveHere(name)
    -- The same cap as importing: the list is drawn on every frame and written to config.json, and the hotkey adds one on every press.
    if #Config.data.locations >= Teleport.MAX_LOCATIONS then
        Core.Notify(string.format("You have %d saved locations, the most the menu keeps. Delete some first.", Teleport.MAX_LOCATIONS), "warn")
        return false
    end
    return Core.WithPlayer("Save location", function(player)
        local h = Here(player)
        if not name or name == "" then name = string.format("Location %d", #Config.data.locations + 1) end
        h.name = name
        table.insert(Config.data.locations, h)
        Config.Touch()
        Core.Notify("Saved location: " .. name)
    end)
end

-- Drawing ----------------------------------------------------------------------------------------------

local function DrawPosition()
    local pos = Core.cache.pos
    W.Section("Position")
    if pos then
        ImGui.Text(string.format("X %.2f   Y %.2f   Z %.2f   Yaw %.0f°", pos.x, pos.y, pos.z, Core.cache.yaw or 0))
        ImGui.SameLine()
        if ImGui.SmallButton("Copy") and ImGui.SetClipboardText then
            ImGui.SetClipboardText(string.format("%.3f, %.3f, %.3f", pos.x, pos.y, pos.z))
            Core.Notify("Coordinates copied.", "info")
        end
    else
        W.Dim("Unknown (no save loaded)")
    end

    local v = Config.data.values
    if W.Primary("Blink forward", 130) then local n = v.blinkDistance; Core.Defer("blink", function() Teleport.Blink(n) end) end
    ImGui.SameLine()
    ImGui.SetNextItemWidth(160)
    local d, used = ImGui.SliderInt("##blink", v.blinkDistance, 2, 200, "%d m")
    if used then v.blinkDistance = d; Config.Touch() end
    ImGui.SameLine()
    if W.Button("Up 10 m") then Core.Defer("nudge", function() Teleport.Nudge(10) end) end
    ImGui.SameLine()
    if W.Button("Down 2 m") then Core.Defer("nudge", function() Teleport.Nudge(-2) end) end

    W.BeginDisabled(#history == 0)   -- the Back button below changes #history; the region remembers its own state
    if W.Button(string.format("Back (%d)", #history), 130) then Core.Defer("teleport back", Teleport.Back) end
    W.EndDisabled()
    W.Tooltip("Return to where you were before the last teleport.")
end

local function DrawCoords()
    W.Section("Go to coordinates")
    local c = ui.coords
    for i, axis in ipairs({ "X", "Y", "Z" }) do
        if i > 1 then ImGui.SameLine() end
        ImGui.SetNextItemWidth(110)
        local n = ImGui.InputFloat(axis .. "##coord", c[i], 0, 0, "%.2f")
        -- The map is a few kilometres across: anything far outside it is a typo, and would drop you into the void.
        if type(n) == "number" and n == n then c[i] = Core.Clamp(n, -20000, 20000) end
    end
    ImGui.SameLine()
    local empty = c[1] == 0 and c[2] == 0 and c[3] == 0
    W.BeginDisabled(empty)
    if W.Primary("Go##coords") then
        local to = { x = c[1], y = c[2], z = c[3], yaw = Core.cache.yaw }
        Core.Defer("teleport", function() Teleport.To(to, "coordinates") end)
    end
    W.EndDisabled()
    ImGui.SameLine()
    if ImGui.SmallButton("Use current") and Core.cache.pos then
        ui.coords = { Core.cache.pos.x, Core.cache.pos.y, Core.cache.pos.z }
    end
end

local function DrawSaved(now)
    local locs = Config.data.locations
    W.Section("Saved locations", tostring(#locs))

    ImGui.SetNextItemWidth(240)
    local typed = ImGui.InputTextWithHint("##locname", "Name (optional)", ui.name, 64)
    if type(typed) == "string" then ui.name = typed end
    ImGui.SameLine()
    if W.Primary("Save current position") then
        Teleport.SaveHere(ui.name)
        ui.name = ""
    end

    DrawSharing()

    if #locs == 0 then
        W.Wrapped("Nothing saved yet. Stand somewhere you like and press \"Save current position\" (or use the hotkey).")
        return
    end

    ImGui.SetNextItemWidth(240)
    local filterText = ImGui.InputTextWithHint("##locfilter", "Filter...", ui.filter, 64)
    if type(filterText) == "string" then ui.filter = filterText end
    ImGui.SameLine()
    ImGui.SetNextItemWidth(150)
    local sortIndex, sorted = ImGui.Combo("##locsort", (ui.sort or 1) - 1, Teleport.SORTS, #Teleport.SORTS)
    if sorted and type(sortIndex) == "number" then ui.sort = sortIndex + 1; ui.renaming = nil end
    local manual = (ui.sort or 1) == 1

    ImGui.BeginChild("##locs", 0, 260, true)
    local filter = string.lower(ui.filter)
    local removeIndex, moveFrom, moveTo = nil, nil, nil
    for _, i in ipairs(Teleport.Order(ui.sort or 1, Core.cache.pos)) do
        local loc = locs[i]
        if filter == "" or string.lower(loc.name):find(filter, 1, true) then
            ImGui.PushID(i)
            if W.Primary("Go", 44) then local to = loc; Core.Defer("teleport", function() Teleport.To(to, to.name) end) end
            ImGui.SameLine()
            if ui.renaming == i then
                ImGui.SetNextItemWidth(200)
                local text, enter = ImGui.InputText("##rn", ui.renameText, 64, ImGuiInputTextFlags.EnterReturnsTrue)
                if type(text) == "string" then ui.renameText = text end
                ImGui.SameLine()
                if enter or ImGui.SmallButton("OK") then
                    loc.name = ui.renameText ~= "" and ui.renameText or loc.name
                    ui.renaming = nil
                    Config.Touch()
                end
            else
                ImGui.AlignTextToFramePadding()
                ImGui.Text(loc.name)
                W.Tooltip(string.format("%.1f, %.1f, %.1f", loc.x, loc.y, loc.z))
                if Core.cache.pos then
                    local dx, dy = loc.x - Core.cache.pos.x, loc.y - Core.cache.pos.y
                    ImGui.SameLine()
                    W.Dim(string.format("%.0f m", math.sqrt(dx * dx + dy * dy)))
                end
                ImGui.SameLine()
                if ImGui.SmallButton("Rename") then ui.renaming = i; ui.renameText = loc.name end
            end
            if manual then      -- moving rows only means something in your own order
                ImGui.SameLine()
                if ImGui.SmallButton("^") and i > 1 then moveFrom, moveTo = i, i - 1 end
                ImGui.SameLine()
                if ImGui.SmallButton("v") and i < #locs then moveFrom, moveTo = i, i + 1 end
            end
            ImGui.SameLine()
            -- Keyed by the location as well as the row, so a half-confirmed Delete never lands on another one.
            if W.Confirm("del" .. i .. tostring(loc.name), "Delete", now) then removeIndex = i end
            ImGui.PopID()
        end
    end
    ImGui.EndChild()

    if moveFrom then
        locs[moveFrom], locs[moveTo] = locs[moveTo], locs[moveFrom]
        ui.renaming = nil       -- rows moved: a rename in progress would now point at a different one
        Config.Touch()
    end
    if removeIndex then
        ui.renaming = nil
        local removed = table.remove(locs, removeIndex)
        Config.Touch()
        Core.Notify("Deleted " .. removed.name, "info")
    end
end

function Teleport.Draw(now)
    DrawTravel()
    DrawPosition()
    DrawSaved(now)
    DrawCoords()
    ImGui.Spacing()
    Theme.Text(Theme.current.dim, "Teleporting while driving moves the vehicle with you.")
end

return Teleport
