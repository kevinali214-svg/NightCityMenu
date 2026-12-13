-- ============================================================================================
--  NIGHT CITY MENU · LOADER
--  The only file CET loads directly. It loads the menu from app/ and hot-swaps it whenever
--  app/build.json changes (written by tools/deploy.ps1), without reloading CET.
--
--  How hot reload stays safe:
--   * CET events, hotkeys, Observe and Override are registered ONCE by the loader and forwarded
--     to whichever app build is current, so reloading never stacks duplicate hooks.
--   * A new build is loaded completely before the old one is unloaded. If it fails, the old build
--     keeps running and the error is shown in a small loader window.
-- ============================================================================================

local Loader = {
    version = "1.0",
    app = nil,            -- current build
    stamp = nil,          -- raw text of app/build.json for the current build
    build = {},           -- parsed build.json
    inited = false,       -- CET onInit has fired
    loading = true,       -- true while CET is loading this file (hotkeys can only be registered now)
    overlayOpen = false,
    autoReload = true,
    isReload = false,
    error = nil,
    reloads = 0,
}

local APP_DIR = "app/"
local STAMP_FILE = APP_DIR .. "build.json"
local realHooks = {}      -- keys of hooks registered with CET

-- Values every app module receives as locals (on the same line, so line numbers in errors stay right).
local HEADER = "local require, registerForEvent, registerHotkey, registerInput, Observe, ObserveBefore, ObserveAfter, Override, Loader = ...; "

local function log(msg) spdlog.info("[NCM Loader] " .. msg) end
local function logError(msg) spdlog.error("[NCM Loader] " .. msg) end

local function readFile(path)
    local f = io.open(path, "r")
    if not f then return nil end
    local text = f:read("*a")
    f:close()
    return text
end

local function fire(app, name, ...)
    local fn = app and app.events[name]
    if not fn then return true end
    local ok, err = pcall(fn, ...)
    if not ok then
        local msg = name .. ": " .. tostring(err)
        if app.lastError ~= msg then
            app.lastError = msg
            logError(msg)
        end
    end
    return ok
end

-- Hook proxies ---------------------------------------------------------------------------------------

local function observeProxy(kind, cetFn)
    return function(class, method, fn)
        local app = Loader.pendingApp or Loader.app
        local key = kind .. "|" .. class .. "|" .. method
        app.observers[key] = app.observers[key] or {}
        table.insert(app.observers[key], fn)
        if not realHooks[key] then
            realHooks[key] = true
            cetFn(class, method, function(...)
                local list = Loader.app and Loader.app.observers[key]
                if not list then return end
                for _, handler in ipairs(list) do
                    local ok, err = pcall(handler, ...)
                    if not ok then logError(key .. ": " .. tostring(err)) end
                end
            end)
        end
    end
end

local function overrideProxy(class, method, fn)
    local app = Loader.pendingApp or Loader.app
    local key = "Override|" .. class .. "|" .. method
    app.overrides[key] = fn
    if realHooks[key] then return end
    realHooks[key] = true
    Override(class, method, function(...)
        local n = select("#", ...)
        local args = { ... }
        local handler = Loader.app and Loader.app.overrides[key]
        if handler then
            local result = { pcall(handler, ...) }
            if result[1] then return unpack(result, 2, table.maxn(result)) end
            logError(key .. ": " .. tostring(result[2]))
        end
        -- No handler (or it failed): behave as if there were no override.
        return args[n](unpack(args, 1, n - 1))
    end)
end

local function hotkeyProxy(cetRegister, isInput)
    return function(id, label, fn)
        local app = Loader.pendingApp or Loader.app
        app.hotkeys[id] = fn
        local key = "hk|" .. id
        if realHooks[key] then return end
        if not Loader.loading then
            -- CET only accepts new bindings while mods load: needs "Reload All Mods" once.
            table.insert(app.newHotkeys, label)
            return
        end
        realHooks[key] = true
        cetRegister(id, label, function(...)
            local handler = Loader.app and Loader.app.hotkeys[id]
            if handler then
                local ok, err = pcall(handler, ...)
                if not ok then logError("hotkey " .. id .. ": " .. tostring(err)) end
            end
        end)
    end
end

local proxies = {
    Observe = observeProxy("Observe", function(...) Observe(...) end),
    ObserveBefore = observeProxy("ObserveBefore", function(...) ObserveBefore(...) end),
    ObserveAfter = observeProxy("ObserveAfter", function(...) ObserveAfter(...) end),
    Override = overrideProxy,
    registerHotkey = hotkeyProxy(function(...) registerHotkey(...) end),
    registerInput = hotkeyProxy(function(...) registerInput(...) end, true),
}

-- Loading a build --------------------------------------------------------------------------------------

local function newApp()
    local app = { events = {}, observers = {}, overrides = {}, hotkeys = {}, newHotkeys = {}, modules = {} }

    local function registerForEventProxy(name, fn) app.events[name] = fn end

    local function appRequire(name)
        local cached = app.modules[name]
        if cached ~= nil then return cached end
        local path = APP_DIR .. name .. ".lua"
        local text = readFile(path)
        if not text then error("module not found: " .. path, 2) end
        local chunk, err = loadstring(HEADER .. text, "@" .. path)
        if not chunk then error(err, 0) end
        local result = chunk(appRequire, registerForEventProxy, proxies.registerHotkey, proxies.registerInput,
            proxies.Observe, proxies.ObserveBefore, proxies.ObserveAfter, proxies.Override, Loader)
        if result == nil then result = true end
        app.modules[name] = result
        return result
    end

    app.require = appRequire
    return app
end

local function readStamp()
    local text = readFile(STAMP_FILE)
    local parsed = {}
    if text then
        local ok, decoded = pcall(json.decode, text)
        if ok and type(decoded) == "table" then parsed = decoded end
    end
    return text, parsed
end

---Loads the build in app/ and swaps it in. Returns true on success.
function Loader.Reload(reason)
    local stampText, stamp = readStamp()
    local old = Loader.app

    -- Let the running build save its state first (the new build reads config.json while loading).
    if old then fire(old, "onBeforeReload") end

    local app = newApp()
    Loader.pendingApp = app
    Loader.isReload = old ~= nil
    local ok, err = pcall(app.require, "init")
    if ok and Loader.inited then
        -- onInit of the new build installs its hooks; it must succeed before the swap
        local fn = app.events.onInit
        if fn then ok, err = pcall(fn) end
    end
    Loader.pendingApp = nil
    Loader.stamp = stampText    -- remember even on failure, so a broken build isn't retried every second

    if not ok then
        Loader.error = tostring(err)
        logError("build " .. tostring(stamp.build or "?") .. " failed to load: " .. Loader.error)
        if old then fire(old, "onReloadFailed", Loader.error) end
        return false
    end

    if old then fire(old, "onUnload") end
    Loader.app = app
    Loader.build = stamp
    Loader.error = nil
    if old then Loader.reloads = Loader.reloads + 1 end
    if Loader.overlayOpen then fire(app, "onOverlayOpen") end
    if old then fire(app, "onHotReload", reason or "build changed") end
    log(string.format("build %s loaded (%s)", tostring(stamp.build or "dev"), reason or "startup"))
    return true
end

---Reload at the start of the next update, never in the middle of the running build's own code.
function Loader.RequestReload(reason)
    Loader.requested = reason or "requested"
end

-- CET events ---------------------------------------------------------------------------------------------

Loader.Reload("startup")
Loader.loading = false

-- A packaged release has nothing deploying into it: no polling for new builds and no developer hotkey.
if Loader.build.release then
    Loader.autoReload = false
else
    registerHotkey("ncm_loader_reload", "Reload menu (dev)", function() Loader.RequestReload("hotkey") end)
end

registerForEvent("onInit", function()
    Loader.inited = true
    if Loader.app then fire(Loader.app, "onInit") end
end)

local pollTimer = 0
registerForEvent("onUpdate", function(dt)
    pollTimer = pollTimer + dt
    if Loader.requested then
        local reason = Loader.requested
        Loader.requested = nil
        Loader.Reload(reason)
    elseif Loader.autoReload and pollTimer >= 1 then
        pollTimer = 0
        local text = readFile(STAMP_FILE)
        if text and text ~= Loader.stamp then Loader.Reload("new build deployed") end
    end
    if Loader.app then fire(Loader.app, "onUpdate", dt) end
end)

registerForEvent("onDraw", function()
    if Loader.app then fire(Loader.app, "onDraw") end
    if Loader.error and Loader.overlayOpen then
        ImGui.SetNextWindowSize(520, 0, ImGuiCond.FirstUseEver)
        if ImGui.Begin("Night City Menu - loader") then
            ImGui.TextColored(1, 0.3, 0.3, 1, Loader.app and "New build failed to load. The previous build is still running."
                or "The menu failed to load.")
            ImGui.TextWrapped(Loader.error)
            if ImGui.Button("Retry") then Loader.RequestReload("retry") end
        end
        ImGui.End()
    end
end)

registerForEvent("onOverlayOpen", function()
    Loader.overlayOpen = true
    if Loader.app then fire(Loader.app, "onOverlayOpen") end
end)

registerForEvent("onOverlayClose", function()
    Loader.overlayOpen = false
    if Loader.app then fire(Loader.app, "onOverlayClose") end
end)

registerForEvent("onShutdown", function()
    if Loader.app then fire(Loader.app, "onShutdown") end
end)

return Loader
