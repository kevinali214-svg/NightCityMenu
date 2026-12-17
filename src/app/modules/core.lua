-- Night City Menu :: core
-- Shared state, safe-call wrapper, logging, toasts, timers and player helpers.

local Core = {
    version = "2.3.0",
    overlayOpen = false,
    time = 0,                 -- seconds since the mod loaded (advanced in onUpdate)
    sessionKey = nil,         -- changes every time a save is loaded
    log = {},                 -- recent actions and errors, newest last
    toasts = {},
    cache = {                 -- values read from the game a few times per second, never per frame
        valid = false,
        level = 0, streetCred = 0, money = 0,
        hour = 0, minute = 0,
        pos = nil, yaw = 0,
        inVehicle = false, heat = 0,
    },
    timers = {},
    sessionHandlers = {},
}

local MAX_LOG = 200

-- live.log is appended to for as long as the mod is installed: start it afresh once it gets big,
-- keeping the previous one as live.old.log.
pcall(function()
    local f = io.open("live.log", "r")
    if not f then return end
    local size = f:seek("end")
    if type(size) == "number" and size > 512 * 1024 then
        f:seek("set", 0)
        local text = f:read("*a")
        f:close()
        local old = io.open("live.old.log", "w")
        if old then old:write(text) old:close() end
        local fresh = io.open("live.log", "w")
        if fresh then fresh:close() end
    else
        f:close()
    end
end)

---@param kind "info"|"ok"|"warn"|"error"
function Core.Log(kind, text)
    text = tostring(text)
    table.insert(Core.log, { t = os.date("%H:%M:%S"), kind = kind, text = text })
    if #Core.log > MAX_LOG then table.remove(Core.log, 1) end
    -- CET buffers its own log file until the game exits; this one is readable while playing.
    pcall(function()
        local f = io.open("live.log", "a")
        if f then f:write(os.date("%Y-%m-%d %H:%M:%S") .. " " .. kind .. " " .. tostring(text) .. "\n") f:close() end
    end)
    if kind == "error" then
        spdlog.error("[NightCityMenu] " .. text)
    else
        spdlog.info("[NightCityMenu] " .. text)
    end
end

---Shows a toast in the corner of the screen (and optionally the game's own HUD warning).
---@param kind "info"|"ok"|"warn"|"error"
function Core.Notify(text, kind)
    kind = kind or "ok"
    Core.Log(kind, text)
    local cfg = Core.config
    if cfg and cfg.settings.toasts then
        table.insert(Core.toasts, { text = text, kind = kind, born = Core.time })
        if #Core.toasts > 5 then table.remove(Core.toasts, 1) end
    end
    if cfg and cfg.settings.hudWarnings and kind ~= "error" then
        local player = Core.Player()
        if player then pcall(function() player:SetWarningMessage(text) end) end
    end
end

---Runs fn in protected mode. Errors become a red toast instead of breaking the frame.
---@return boolean ok, any result
function Core.Try(label, fn, ...)
    local ok, result = pcall(fn, ...)
    if not ok then
        Core.Notify(label .. " failed: " .. tostring(result), "error")
    end
    return ok, result
end

---Like Try, but logs quietly (for things that run every frame / every tick). The same error is
---written to the log once, however many frames it repeats for.
function Core.TryQuiet(label, fn, ...)
    local ok, result = pcall(fn, ...)
    if not ok then Core.LogOnce(label .. ": " .. tostring(result)) end
    return ok, result
end

local seenErrors, seenCount = {}, 0
function Core.LogOnce(msg)
    Core.errorCount = (Core.errorCount or 0) + 1
    if seenErrors[msg] then return end
    if seenCount >= 300 then seenErrors, seenCount = {}, 0 end
    seenErrors[msg], seenCount = true, seenCount + 1
    Core.Log("error", msg)
end

---@return PlayerPuppet?
function Core.Player()
    local ok, player = pcall(Game.GetPlayer)
    if not ok or player == nil then return nil end
    return player
end

---Hides or shows everything the menu draws over the game (HUD, ESP, radar, FPS counter). Toggles keep
---running; only the drawing stops. Not saved: a restart always starts with the overlays shown.
function Core.SetCleanScreen(on)
    Core.cleanScreen = on == true
    Core.Notify(Core.cleanScreen and "Clean screen: overlays hidden. Press the hotkey again to show them." or "Overlays shown.", "info")
end

local aimState = nil
---True while the player aims down sights.
function Core.IsAiming(player)
    if aimState == nil then
        aimState = 6
        pcall(function()
            local n = EnumInt(gamePSMUpperBodyStates.Aim)
            if type(n) == "number" then aimState = n end
        end)
    end
    local ok, state = pcall(function()
        return player:GetPlayerStateMachineBlackboard():GetInt(GetAllBlackboardDefs().PlayerStateMachine.UpperBody)
    end)
    return ok and state == aimState
end

function Core.InGame()
    return Core.sessionKey ~= nil and Core.Player() ~= nil
end

---Calls fn with the player if there is one, otherwise warns.
function Core.WithPlayer(label, fn)
    local player = Core.Player()
    if not player then
        Core.Notify("Load a save first.", "warn")
        return false
    end
    return Core.Try(label, fn, player)
end

---Queues fn to run on the next game update instead of right now. Button handlers run while the
---overlay is being drawn; changing render settings (DLSS mode, etc.) from there has crashed the GPU
---driver, so those go through here.
function Core.Defer(label, fn)
    Core.deferred = Core.deferred or {}
    table.insert(Core.deferred, { label = label, fn = fn })
end

---Called from onUpdate.
function Core.RunDeferred()
    Core.RunDelayed(false)
    local list = Core.deferred
    if not list or #list == 0 then return end
    Core.deferred = {}
    for _, d in ipairs(list) do Core.Try(d.label, d.fn) end
end

---Runs fn once, `seconds` from now (checked on every game update).
---True while the game is paused or a full-screen menu is up (pause menu, map, inventory). Asked of
---the game directly, at most ten times a second: the cached copy is only refreshed while the game
---runs, so it still said "not paused" on the pause menu and the overlays were drawn over it.
local pausedAt, pausedValue = -1, false
function Core.Paused()
    local now = os.clock()
    if now - pausedAt < 0.1 then return pausedValue end
    pausedAt = now
    local paused = false
    pcall(function() paused = Game.GetTimeSystem():IsPausedState() == true end)
    if not paused then
        pcall(function()
            local defs = GetAllBlackboardDefs()
            paused = Game.GetBlackboardSystem():Get(defs.UI_System):GetBool(defs.UI_System.IsInMenu) == true
        end)
    end
    pausedValue = paused
    return paused
end

function Core.After(seconds, label, fn)
    Core.delayed = Core.delayed or {}
    table.insert(Core.delayed, { at = Core.time + seconds, label = label, fn = fn })
end

---Called from onUpdate. With `all`, runs everything now (used when this build is being unloaded).
function Core.RunDelayed(all)
    local list = Core.delayed
    if not list or #list == 0 then return end
    Core.delayed = {}
    for _, d in ipairs(list) do
        if all or Core.time >= d.at then
            Core.TryQuiet(d.label, d.fn)
        else
            table.insert(Core.delayed, d)
        end
    end
end

---Runs fn at most once every `interval` seconds.
function Core.Every(id, interval, fn)
    local last = Core.timers[id] or -math.huge
    if Core.time - last >= interval then
        Core.timers[id] = Core.time
        fn()
    end
end

function Core.OnSessionStart(fn)
    table.insert(Core.sessionHandlers, fn)
end

---Detects a loaded save (the player entity changes on every load) and fires session handlers.
function Core.UpdateSession()
    local player = Core.Player()
    local key = nil
    if player then
        local ok, hash = pcall(function() return tostring(player:GetEntityID().hash) end)
        if ok then key = hash end
    end

    if key ~= Core.sessionKey then
        Core.sessionKey = key
        Core.cache.valid = false
        if key then
            Core.Log("info", "Session started")
            for _, fn in ipairs(Core.sessionHandlers) do
                Core.TryQuiet("session handler", fn)
            end
        end
    end
end

---Refreshes the cached HUD values. Cheap, called a few times per second.
function Core.RefreshCache()
    local c = Core.cache
    local player = Core.Player()
    if not player then c.valid = false return end

    pcall(function()
        local data = PlayerDevelopmentSystem.GetInstance(player):GetDevelopmentData(player)
        c.level = data:GetProficiencyLevel(gamedataProficiencyType.Level)
        c.streetCred = data:GetProficiencyLevel(gamedataProficiencyType.StreetCred)
    end)
    pcall(function()
        c.money = Game.GetTransactionSystem():GetItemQuantity(player, ItemID.FromTDBID(TweakDBID.new("Items.money")))
    end)
    pcall(function()
        local t = Game.GetTimeSystem():GetGameTime()
        c.hour, c.minute = t:Hours(), t:Minutes()
    end)
    pcall(function()
        local p = player:GetWorldPosition()
        c.pos = { x = p.x, y = p.y, z = p.z }
        c.yaw = player:GetWorldYaw()
    end)
    c.paused = false
    pcall(function() c.paused = Game.GetTimeSystem():IsPausedState() == true end)
    c.speed = nil
    pcall(function()
        local vehicle = player:GetMountedVehicle()
        c.inVehicle = vehicle ~= nil
        if vehicle then
            local speed = vehicle:GetCurrentSpeed()
            if type(speed) == "number" then c.speed = math.abs(speed) end
        end
    end)
    pcall(function()
        c.heat = Game.GetScriptableSystemsContainer():Get("PreventionSystem"):GetHeatStageAsInt()
    end)
    c.valid = true
end

-- Small utilities --------------------------------------------------------------------------------

---Distance in metres between two positions (tables or vectors with x, y, z).
function Core.Distance(a, b)
    local dx, dy, dz = a.x - b.x, a.y - b.y, a.z - b.z
    return math.sqrt(dx * dx + dy * dy + dz * dz)
end

---The name the game shows for an entity, or nil when it has none. Some objects answer with a bare
---text reference ("LocKey#47008"); that is looked up, and dropped when the game has no text for it.
function Core.DisplayName(ent)
    local ok, n = pcall(function() return ent:GetDisplayName() end)
    if not ok or type(n) ~= "string" or n == "" then return nil end
    if n:sub(1, 7) == "LocKey#" then
        local found, text = pcall(function() return Game.GetLocalizedText(n) end)
        if found and type(text) == "string" and text ~= "" and text:sub(1, 7) ~= "LocKey#" then return text end
        return nil
    end
    return n
end

function Core.Clamp(v, lo, hi)
    if v < lo then return lo end
    if v > hi then return hi end
    return v
end

function Core.FormatMoney(n)
    local s = tostring(math.floor(n or 0))
    local out = s:reverse():gsub("(%d%d%d)", "%1,"):reverse()
    return (out:gsub("^,", ""))
end

function Core.Contains(haystack, needle)
    return string.find(string.lower(haystack or ""), needle, 1, true) ~= nil
end

---Creates a stat modifier, or nil when the stat does not exist in this game version.
function Core.StatModifier(statName, modType, value)
    local ok, mod = pcall(function()
        local stat = gamedataStatType[statName]
        if stat == nil then error("unknown stat " .. statName) end
        return RPGManager.CreateStatModifier(stat, gameStatModifierType[modType], value)
    end)
    if ok then return mod end
    Core.Log("warn", "Stat modifier unavailable: " .. statName)
    return nil
end

---Adds/removes a list of stat modifiers on an entity or stats object. Removing first keeps them from stacking.
function Core.ApplyModifiers(statsId, modifiers, enabled)
    local ss = Game.GetStatsSystem()
    for _, m in ipairs(modifiers) do
        ss:RemoveModifier(statsId, m)
        if enabled then ss:AddModifier(statsId, m) end
    end
end

---Sets a stat pool to its maximum when it is below it. Pool names are gamedataStatPoolType names.
function Core.RefillPools(player, poolNames, skip)
    local sps = Game.GetStatPoolsSystem()
    local id = player:GetEntityID()
    for _, name in ipairs(poolNames) do
        local pool = gamedataStatPoolType[name]
        if pool ~= nil and not (skip and skip(name)) then
            if sps:GetStatPoolValue(id, pool, true) < 100 then
                sps:RequestSettingStatPoolMaxValue(id, pool, player)
            end
        end
    end
end

return Core
