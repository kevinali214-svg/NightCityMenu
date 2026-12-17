-- Night City Menu :: Spawner page
-- NPCs and vehicles from the running game's own database, so vehicles and characters added by
-- other mods are listed too. Spawning, limits and clean-up live in modules/entities.lua.

local ImGui = require("modules/gui")
local Core = require("modules/core")
local Config = require("modules/config")
local Theme = require("modules/theme")
local W = require("modules/widgets")
local E = require("modules/entities")
local Catalog = require("modules/catalog")

local Spawner = {}

local PAGE_SIZE = 40
local MODES = { "Default behaviour", "Friendly", "Companion (follows and fights)", "Hostile" }
local MODE_IDS = { "default", "friendly", "companion", "hostile" }

-- Story characters that are known to spawn well. Shown only when the record exists in this game.
local QUICK_NPCS = {
    { "Judy", "Character.Judy" }, { "Panam", "Character.Panam" }, { "Jackie", "Character.Jackie" },
    { "Takemura", "Character.Takemura" }, { "Rogue", "Character.Rogue" }, { "Kerry", "Character.Kerry" },
    { "River", "Character.Sobchak" }, { "Alt", "Character.Alt" }, { "Misty", "Character.Misty" },
    { "Viktor", "Character.Victor_Vector" }, { "Claire", "Character.Claire" }, { "Evelyn", "Character.Evelyn" },
    { "Saul", "Character.Saul" }, { "Mitch", "Character.Mitch" }, { "Royce", "Character.Royce" },
    { "Dum Dum", "Character.DumDum" }, { "Placide", "Character.Placide" }, { "Meredith Stout", "Character.Stout" },
    { "Oda", "Character.Cyberninja_Oda_Follower" }, { "Adam Smasher", "Character.Smasher" },
    { "MaxTac soldier", "Character.mq030_max_tac_no_combat" },
}

local NPC_GROUPS = {
    { "All" },
    { "Favourites", fav = true },
    { "Police & MaxTac", { "nccpd", "ncpd", "police", "maxtac", "max_tac", "prevention" } },
    { "Gangs", { "valentino", "maelstrom", "tyger", "sixthstreet", "animals", "mox", "voodoo", "scavenger", "wraith", "aldecaldo", "barghest", "kurtz" } },
    { "Corporations", { "arasaka", "militech", "kangtao", "biotechnica", "netwatch", "trauma", "corpo" } },
    { "Machines", { "drone", "mech", "robot", "android", "minotaur", "octant", "wyvern", "griffin", "bot" } },
    { "Civilians", { "civ", "crowd", "citizen", "homeless", "vendor", "bouncer", "bartender", "nightlife" } },
    { "Cyberpsychos & bosses", { "cyberpsycho", "boss", "psycho" } },
}

local VEHICLE_GROUPS = {
    { "All" },
    { "Favourites", fav = true },
    { "Cars", kind = "car" },
    { "Bikes", kind = "bike" },
    { "Other types", kind = "other" },
    { "Unusual IDs (often mods)", unusual = true },
}

-- Record names the base game uses for vehicles; anything else is probably from a mod.
local BASE_VEHICLE_PREFIXES = { "v_", "av_", "cs_", "q0", "q1", "q2", "q3", "sq", "mq", "ue_", "sts_", "ma_", "wat_", "ep1_", "bls_", "rcr_", "hey_", "cct_", "pac_", "std_" }

local function idString(record)
    local ok, s = pcall(function() return record:GetID().value end)
    if ok and type(s) == "string" and s ~= "" then return s end
    return nil
end

local function pretty(sid)
    local s = sid:gsub("^[%w_]+%.", ""):gsub("_", " ")
    return s
end

local function localized(record)
    local ok, name = pcall(function() return Game.GetLocalizedTextByKey(record:DisplayName()) end)
    if ok and type(name) == "string" and name ~= "" then return name end
    return nil
end

local npcs = Catalog.New({
    name = "characters", recordType = "gamedataCharacter_Record",
    index = function(record)
        local sid = idString(record)
        if not sid then return nil end
        local low = string.lower(sid)
        if low:find("player", 1, true) then return nil end      -- never spawn copies of the player record
        local name = localized(record) or pretty(sid)
        return { sid = sid, name = name, low = low, search = string.lower(name) .. " " .. low }
    end,
})

local vehicles = Catalog.New({
    name = "vehicles", recordType = "gamedataVehicle_Record",
    index = function(record)
        local sid = idString(record)
        if not sid then return nil end
        local low = string.lower(sid)
        local name = localized(record) or pretty(sid)
        local maker, kind = "", ""
        pcall(function() maker = tostring(record:Manufacturer():EnumName()) end)
        pcall(function() kind = tostring(record:Type():EnumName()) end)
        if maker ~= "" and maker ~= "Invalid" then name = maker .. " " .. name end
        local lk = string.lower(kind)
        local class = lk:find("bike", 1, true) and "bike" or (lk:find("car", 1, true) and "car" or "other")
        local tail = low:gsub("^[%w_]+%.", "")
        local unusual = not low:find("^vehicle%.")
        if not unusual then
            unusual = true
            for _, prefix in ipairs(BASE_VEHICLE_PREFIXES) do
                if tail:sub(1, #prefix) == prefix then unusual = false break end
            end
        end
        return { sid = sid, name = name, kind = kind, class = class, unusual = unusual,
                 search = string.lower(name) .. " " .. low .. " " .. lk }
    end,
})

---The vehicle catalogue, shared with the Armory page.
function Spawner.VehicleCatalogue() return vehicles end

local ui = {
    npc = { query = "", group = 1, page = 0 },
    vehicle = { query = "", group = 1, page = 0 },
    favRev = 0,
    customId = { npc = "", vehicle = "" },
}

local known = { at = -math.huge, ids = {} }

---Whether a record exists in this game. Cached for a few seconds: asking the database is not free.
local function Exists(record)
    if Core.time - known.at > 5 then known.at, known.ids = Core.time, {} end
    local v = known.ids[record]
    if v == nil then
        local ok, rec = pcall(function() return TweakDB:GetRecord(record) end)
        v = ok and rec ~= nil
        known.ids[record] = v
    end
    return v
end

local RECORD_CLASS = { npc = "gamedataCharacter_Record", vehicle = "gamedataVehicle_Record" }
local kinds = { at = -math.huge, ids = {} }

---Whether a record that exists is the right sort of thing to spawn as `kind`. Only a definite "no" counts.
local function IsKind(record, kind)
    if Core.time - kinds.at > 5 then kinds.at, kinds.ids = Core.time, {} end
    local key = kind .. "|" .. record
    local v = kinds.ids[key]
    if v == nil then
        local ok, is = pcall(function() return TweakDB:GetRecord(record):IsA(RECORD_CLASS[kind]) end)
        v = not (ok and is == false)
        kinds.ids[key] = v
    end
    return v
end

-- Actions --------------------------------------------------------------------------------------------

local function Remember(kind, record, label)
    local recent = Config.data.recentSpawns
    for i = #recent, 1, -1 do
        if recent[i].record == record then table.remove(recent, i) end
    end
    table.insert(recent, 1, { kind = kind, record = record, label = label })
    while #recent > 8 do table.remove(recent) end
    Config.Touch()
end

---Spawns with the options chosen on the page.
function Spawner.Spawn(kind, record, label, count)
    local v = Config.data.values
    local opts = {}
    if kind == "npc" then
        opts.mode = MODE_IDS[(v.spawnMode or 0) + 1] or "default"
        opts.invulnerable = v.spawnInvulnerable == true
    end
    count = count or (kind == "npc" and v.spawnCount or 1)
    if E.Request(kind, record, label, opts, count) then
        Remember(kind, record, label)
        Core.Log("info", string.format("Spawn queued: %dx %s (%s)", count, record, kind))
    end
end

---Queues every member of a squad preset as a companion. Returns how many were queued.
function Spawner.SpawnSquad(index)
    local squad = Spawner.SQUADS[index]      -- (the presets are defined further down this file)
    if not squad then return 0 end
    local n, refused = 0, false
    for _, record in ipairs(squad[2]) do
        if Exists(record) then
            if E.Request("npc", record, squad[1], { mode = "companion" }, 1) then
                n = n + 1
            else
                refused = true      -- the reason was already shown once: do not repeat it for every member
                break
            end
        end
    end
    if n > 0 then
        Core.Log("info", string.format("Spawn queued: squad %s (%d)", squad[1], n))
    elseif not refused then
        Core.Notify("None of the " .. squad[1] .. " squad exist in this game version.", "warn")
    end
    return n
end

function Spawner.RespawnLast()
    local last = Config.data.recentSpawns[1]
    if not last then Core.Notify("Nothing spawned yet.", "info") return end
    Spawner.Spawn(last.kind, last.record, last.label, 1)
end

-- Drawing ----------------------------------------------------------------------------------------------

local function DrawUnavailable()
    local ok, why = E.Available()
    if ok then return false end
    W.Section("Spawner unavailable")
    Theme.Text(Theme.current.danger, why)
    W.Wrapped("Install Codeware (and its requirement RED4ext), restart the game, and this page works. Everything else in the menu is unaffected.")
    return true
end

local function DrawStatus()
    local npcLive, npcQueued = E.Count("npc")
    local vehLive, vehQueued = E.Count("vehicle")
    local text = string.format("NPCs %d / %d    Vehicles %d / %d", npcLive, E.Limit("npc"), vehLive, E.Limit("vehicle"))
    if npcQueued + vehQueued > 0 then text = text .. string.format("    %d queued", npcQueued + vehQueued) end
    W.Dim(text)
    if E.holding then
        ImGui.SameLine()
        Theme.Text(Theme.current.accent2, E.holding)
    end
end

local function DrawRecent(kind)
    local shown = 0
    for i, r in ipairs(Config.data.recentSpawns) do
        if r.kind == kind and type(r.record) == "string" then
            if shown == 0 then
                W.Dim("Recent")
            end
            ImGui.SameLine()
            if ImGui.SmallButton(tostring(r.label or r.record) .. "##recent" .. i) then
                Spawner.Spawn(kind, r.record, r.label, 1)
            end
            W.Tooltip(r.record)
            shown = shown + 1
            if shown >= 4 then break end
        end
    end
end

local function FavButton(item)
    local fav = Config.data.favourites[item.sid] == true
    local p = Theme.current
    if fav then ImGui.PushStyleColor(ImGuiCol.Text, p.accent[1], p.accent[2], p.accent[3], 1) end
    if ImGui.SmallButton(fav and "*" or ".") then
        Config.data.favourites[item.sid] = (not fav) or nil
        ui.favRev = ui.favRev + 1
        Config.Touch()
    end
    if fav then ImGui.PopStyleColor(1) end
    W.Tooltip(fav and "Remove from favourites" or "Add to favourites")
end

---Search box, group filter, pager and result table shared by both browsers.
-- Reading the game database is started on the next game update, not while drawing (as the Armory does).
local function StartReading(catalog)
    Core.Defer(catalog.def.name .. " list", function() catalog:Start() end)
end

-- The group names for the filter combo, built once per group list instead of on every frame.
local groupLabels = {}
local function GroupLabels(groups)
    local labels = groupLabels[groups]
    if not labels then
        labels = {}
        for i, g in ipairs(groups) do labels[i] = g[1] end
        groupLabels[groups] = labels
    end
    return labels
end

local function DrawBrowser(kind, catalog, groups, view, accept)
    if catalog.state == "idle" or catalog.state == "failed" then
        W.Wrapped("Reads every " .. (kind == "npc" and "character" or "vehicle") .. " the game knows, including ones added by mods. Takes a few seconds the first time.")
        if W.Primary("Load the list##" .. kind) then StartReading(catalog) end
        return
    end
    if catalog.state == "building" then
        local done, total = catalog:Progress()
        ImGui.ProgressBar(total > 0 and done / total or 0, -1, 0, string.format("Reading %d / %d", done, total))
        return
    end

    ImGui.SetNextItemWidth(240)
    local q, changed = ImGui.InputTextWithHint("##search" .. kind, "Search name or ID...", view.query, 96)
    if changed and type(q) == "string" and q ~= view.query then view.query = q; view.page = 0 end
    ImGui.SameLine()
    ImGui.SetNextItemWidth(210)
    local labels = GroupLabels(groups)
    local idx, picked = ImGui.Combo("##group" .. kind, view.group - 1, labels, #labels)
    if picked then view.group = Core.Clamp(idx + 1, 1, #groups); view.page = 0 end
    ImGui.SameLine()
    if ImGui.SmallButton("Reload##" .. kind) then StartReading(catalog) end
    W.Tooltip("Read the list again (after installing a mod without restarting, for example).")

    local group = groups[view.group] or groups[1]
    local results = catalog:Filter(view.query, view.group .. "/" .. ui.favRev, accept, group)
    local first, last = W.Pager(kind, view, #results, PAGE_SIZE)

    local flags = ImGuiTableFlags.RowBg + ImGuiTableFlags.BordersInnerH + ImGuiTableFlags.ScrollY + ImGuiTableFlags.SizingStretchProp
    if ImGui.BeginTable("##list" .. kind, 4, flags, 0, 320) then
        ImGui.TableSetupScrollFreeze(0, 1)
        ImGui.TableSetupColumn("", ImGuiTableColumnFlags.WidthFixed, 24)
        ImGui.TableSetupColumn("Name", ImGuiTableColumnFlags.WidthStretch, 3)
        ImGui.TableSetupColumn(kind == "npc" and "Record" or "Type", ImGuiTableColumnFlags.WidthStretch, 2)
        ImGui.TableSetupColumn("", ImGuiTableColumnFlags.WidthFixed, 70)
        ImGui.TableHeadersRow()
        for i = first, last do
            local item = results[i]
            ImGui.PushID(i)
            ImGui.TableNextRow()
            ImGui.TableNextColumn()
            FavButton(item)
            ImGui.TableNextColumn()
            ImGui.Text(item.name)
            W.Tooltip(item.sid)
            ImGui.TableNextColumn()
            W.Dim(kind == "npc" and item.sid or (item.kind ~= "" and item.kind or "-"))
            ImGui.TableNextColumn()
            if ImGui.SmallButton("Spawn") then Spawner.Spawn(kind, item.sid, item.name) end
            ImGui.PopID()
        end
        ImGui.EndTable()
    end
end

local function acceptNpc(item, group)
    if group.fav then return Config.data.favourites[item.sid] == true end
    local words = group[2]
    if not words then return true end
    for _, w in ipairs(words) do
        if item.low:find(w, 1, true) then return true end
    end
    return false
end

local function acceptVehicle(item, group)
    if group.fav then return Config.data.favourites[item.sid] == true end
    if group.kind then return item.class == group.kind end
    if group.unusual then return item.unusual end
    return true
end

local function DrawCustom(kind, hint)
    ImGui.SetNextItemWidth(300)
    local text, changed = ImGui.InputTextWithHint("##custom" .. kind, hint, ui.customId[kind], 256)
    if changed and type(text) == "string" then ui.customId[kind] = text end
    ImGui.SameLine()
    local id = (ui.customId[kind]:gsub("^%s+", ""):gsub("%s+$", ""))
    local exists = id ~= "" and Exists(id)
    local valid = exists and IsKind(id, kind)
    W.BeginDisabled(not valid)
    if W.Button("Spawn by ID##" .. kind) then Spawner.Spawn(kind, id, pretty(id)) end
    W.EndDisabled()
    if id ~= "" and not valid then
        ImGui.SameLine()
        W.Chip(not exists and "unknown ID" or (kind == "npc" and "not a character" or "not a vehicle"), Theme.current.danger)
    end
end

local function DrawNpcs()
    local v = Config.data.values
    W.Section("Spawn options")
    ImGui.SetNextItemWidth(250)
    local mode, picked = ImGui.Combo("Behaviour##spawnmode", Core.Clamp(v.spawnMode or 0, 0, #MODES - 1), MODES, #MODES)
    if picked then v.spawnMode = mode; Config.Touch() end
    ImGui.SameLine()
    local count, changed = W.Stepper("spawncount", v.spawnCount or 1, 1, 10, 1, 60)
    if changed then v.spawnCount = count; Config.Touch() end
    ImGui.SameLine()
    W.Dim("at once")
    local inv, ticked = ImGui.Checkbox("Invulnerable##spawninv", v.spawnInvulnerable == true)
    if ticked then v.spawnInvulnerable = inv; Config.Touch() end
    W.Help("Spawned NPCs cannot be hurt. Turn it off in NPC Control per NPC.")

    W.Section("Story characters", "one click")
    local shown, x = 0, 0
    local avail = ImGui.GetContentRegionAvail()
    for _, entry in ipairs(QUICK_NPCS) do
        if Exists(entry[2]) then
            local w = W.TextWidth(entry[1]) + 28
            if shown > 0 and x + w < avail then ImGui.SameLine() else x = 0 end
            if W.Button(entry[1] .. "##q" .. entry[2]) then Spawner.Spawn("npc", entry[2], entry[1]) end
            W.Tooltip(entry[2])
            x = x + w
            shown = shown + 1
        end
    end
    if shown == 0 then W.Dim("None of the known story records exist in this game version.") end
    DrawRecent("npc")

    W.Section("All characters", "everything in the game database")
    W.Wrapped("Not every record is a complete character. One that cannot appear is removed again after a few seconds.")
    DrawBrowser("npc", npcs, NPC_GROUPS, ui.npc, acceptNpc)
    DrawCustom("npc", "Record ID, e.g. Character.Judy")
end

local function DrawVehicles()
    W.Section("Vehicles", "appear in front of you, unlocked")
    DrawRecent("vehicle")
    DrawBrowser("vehicle", vehicles, VEHICLE_GROUPS, ui.vehicle, acceptVehicle)
    DrawCustom("vehicle", "Record ID, e.g. Vehicle.v_sport2_quadra_type66")
    W.Wrapped("Vehicles from mods are in this list automatically. The \"Unusual IDs\" filter shows records that do not follow the base game's naming, which is how most modded vehicles look.")
end

local function DrawSpawned(now)
    local v = Config.data.values
    W.Section("Limits")
    ImGui.SetNextItemWidth(220)
    local n, used = ImGui.SliderInt("NPCs at once##limnpc", E.Limit("npc"), 1, E.HARD_LIMIT.npc)
    if used then v.spawnLimitNpc = n; Config.Touch() end
    W.Help("More NPCs cost frame rate. The spawn queue pauses by itself when the frame rate gets very low.")
    ImGui.SetNextItemWidth(220)
    local m, used2 = ImGui.SliderInt("Vehicles at once##limveh", E.Limit("vehicle"), 1, E.HARD_LIMIT.vehicle)
    if used2 then v.spawnLimitVehicle = m; Config.Touch() end

    W.Section("Spawned by this menu", string.format("%d", #E.list))
    if #E.list == 0 and #E.queue == 0 then
        W.Dim("Nothing yet. Spawns disappear when you load a save; they are never written into save files.")
    else
        if W.Confirm("despawnnpcs", "Despawn all NPCs", now) then Core.Defer("Despawn", function() E.DespawnAll("npc") end) end
        ImGui.SameLine()
        if W.Confirm("despawnvehs", "Despawn all vehicles", now) then Core.Defer("Despawn", function() E.DespawnAll("vehicle") end) end

        local flags = ImGuiTableFlags.RowBg + ImGuiTableFlags.BordersInnerH + ImGuiTableFlags.SizingStretchProp
        if ImGui.BeginTable("##spawned", 4, flags) then
            ImGui.TableSetupColumn("Name", ImGuiTableColumnFlags.WidthStretch, 3)
            ImGui.TableSetupColumn("Kind", ImGuiTableColumnFlags.WidthStretch, 1)
            ImGui.TableSetupColumn("State", ImGuiTableColumnFlags.WidthStretch, 1)
            ImGui.TableSetupColumn("", ImGuiTableColumnFlags.WidthFixed, W.TextWidth("Control") + W.TextWidth("Despawn") + 44)
            ImGui.TableHeadersRow()
            for i, e in ipairs(E.list) do
                ImGui.PushID(i)
                ImGui.TableNextRow()
                ImGui.TableNextColumn()
                ImGui.Text(tostring(e.label))
                W.Tooltip(tostring(e.record))
                ImGui.TableNextColumn()
                W.Dim(e.kind == "npc" and "NPC" or "Vehicle")
                ImGui.TableNextColumn()
                if e.state == "live" then Theme.Text(Theme.current.accent, "here")
                elseif e.state == "spawning" then W.Dim("spawning...")
                elseif e.state == "dead" then Theme.Text(Theme.current.danger, "dead")
                else W.Dim("far away") end
                ImGui.TableNextColumn()
                if e.kind == "npc" then
                    if ImGui.SmallButton("Control") then
                        local Peds = require("modules/pages/peds")
                        Peds.Lock(e.id, e.label)
                        Config.data.settings.lastPage = "peds"
                        Config.Touch()
                    end
                    W.Tooltip("Open NPC Control with this NPC as the target.")
                    ImGui.SameLine()
                end
                if ImGui.SmallButton("Despawn") then
                    Core.Defer("Despawn", function() if E.Despawn(e) then Core.Notify("Despawned " .. tostring(e.label), "info") end end)
                end
                ImGui.PopID()
            end
            ImGui.EndTable()
        end
    end
    W.Dim(string.format("This session: %d spawned, %d failed, %d despawned", E.stats.spawned, E.stats.failed, E.stats.despawned))
end

local TABS = { "NPCs", "Vehicles", "Spawned", "Squad" }

-- Squads: bodyguards that spawn as companions ---------------------------------------------------------

local SQUADS = {
    { "Story crew", { "Character.Judy", "Character.Panam", "Character.Jackie", "Character.Takemura" } },
    { "NCPD patrol", { "Character.arr_ncpd_constable_ranged1_lexington_ma", "Character.arr_ncpd_inspector_ranged1_lexington_ma",
                       "Character.arr_ncpd_investigator_officer_omaha_wa", "Character.arr_ncpd_enforcer_shotgun2_tactician_ma_rare" } },
    { "MaxTac", { "Character.maxtac_av_mantis_wa", "Character.maxtac_av_riffle_ma", "Character.maxtac_av_LMG_mb",
                  "Character.maxtac_av_sniper_wa_elite" } },
    { "Arasaka", { "Character.arasaka_ranger1_ranged2_masamune_ma", "Character.arasaka_ranger1_ranged2_shingen_wa",
                   "Character.arasaka_ninja_fmelee3_katana_wa_elite", "Character.arasaka_sniper_sniper3_ashura_ma_elite" } },
    { "Valentinos", { "Character.arr_valentinos_grunt1_ranged1_nova_ma", "Character.arr_valentinos_grunt1_ranged1_nue_wa",
                      "Character.arr_valentinos_grunt2_ranged2_ajax_ma", "Character.arr_valentinos_elite2_ranged3_dual_ma_rare" } },
    { "Militech", { "Character.arr_militech_ranger1_ranged1_saratoga_ma", "Character.arr_militech_ranger2_ranged2_omaha_ma",
                    "Character.arr_militech_ranger1_ranged1_saratoga_ma", "Character.arr_militech_ranger2_ranged2_omaha_ma" } },
}
Spawner.SQUADS = SQUADS

local function IsSquadMember(entry)
    return entry.kind == "npc" and entry.state ~= "dead" and type(entry.opts) == "table" and entry.opts.mode == "companion"
end

function Spawner.SquadSize()
    local n = 0
    for _, entry in ipairs(E.list) do if IsSquadMember(entry) then n = n + 1 end end
    return n
end

---Runs fn(npc) on every companion spawned by the menu, on the next game update.
function Spawner.SquadDo(label, fn)
    Core.Defer(label, function()
        local n = 0
        for _, entry in ipairs(E.list) do
            if IsSquadMember(entry) then
                local ent = E.Resolve(entry.id)
                if ent and pcall(fn, ent) then n = n + 1 end
            end
        end
        Core.Notify(string.format("%s: %d squad member(s)", label, n), n > 0 and "ok" or "info")
    end)
end

---Companions fight whoever is hostile to you, so "attack" marks the NPC under the crosshair hostile.
function Spawner.SquadAttack()
    Core.Defer("Squad attack", function()
        local target = E.LookedAt()
        if not target or not E.IsNPC(target) then
            Core.Notify("Look at the NPC your squad should attack.", "warn")
            return
        end
        local entry = E.EntryFor(target)
        if entry and IsSquadMember(entry) then
            Core.Notify("That is one of your own squad.", "warn")
            return
        end
        E.SetAttitude(target, "hostile")
        Core.Notify("Target marked hostile: your squad will engage.")
    end)
end

function Spawner.DismissSquad()
    Core.Defer("Dismiss squad", function()
        local n = 0
        for i = #E.list, 1, -1 do
            local entry = E.list[i]
            if IsSquadMember(entry) and E.Despawn(entry, true) then n = n + 1 end
        end
        Core.Notify(string.format("Squad dismissed: %d", n), "info")
    end)
end

local function DrawSquad(now)
    W.Section("Call a squad", "four bodyguards who follow you and fight your enemies")
    for i, squad in ipairs(SQUADS) do
        if (i - 1) % 3 ~= 0 then ImGui.SameLine() end
        if W.Button(squad[1] .. "##squad", 150) then
            local index = i
            Core.Defer("spawn squad", function() Spawner.SpawnSquad(index) end)
        end
    end
    W.Help("Squads count towards the NPC limit on the Spawned tab. Any NPC you spawn as a companion is part of the squad too.")

    W.Section("Squad orders", Spawner.SquadSize() .. " in the squad")
    if W.Primary("Follow me", 110) then Spawner.SquadDo("Following", E.FollowPlayer) end
    ImGui.SameLine()
    if W.Button("Hold here", 110) then Spawner.SquadDo("Holding", function(npc) return E.HoldPosition(npc, 600) end) end
    ImGui.SameLine()
    if W.Button("Bring to me", 110) then Spawner.SquadDo("Brought", E.BringToPlayer) end
    ImGui.SameLine()
    if W.Button("Attack my target", 140) then Spawner.SquadAttack() end
    if W.Confirm("dismisssquad", "Dismiss squad", now, 130) then Spawner.DismissSquad() end
end

function Spawner.Draw(now)
    if DrawUnavailable() then return end
    local v = Config.data.values
    local tab, changed = W.Segmented("spawntab", { TABS[1], TABS[2], string.format("%s (%d)", TABS[3], #E.list), TABS[4] },
        Core.Clamp(v.spawnerTab or 1, 1, 4))
    if changed then v.spawnerTab = tab; Config.Touch() end
    DrawStatus()
    if tab == 1 then DrawNpcs()
    elseif tab == 2 then DrawVehicles()
    elseif tab == 3 then DrawSpawned(now)
    else DrawSquad(now) end
end

return Spawner
