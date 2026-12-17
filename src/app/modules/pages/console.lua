-- Night City Menu :: Lua console
-- Type Lua, press Run, see what it returned or printed. Code runs with the same access as Cyber
-- Engine Tweaks' own console (the whole game API), plus a few shortcuts from this menu.
-- Code only ever comes from this text box or from snippets you saved yourself; nothing is loaded
-- from files or run automatically.

local ImGui = require("modules/gui")
local Core = require("modules/core")
local Config = require("modules/config")
local Theme = require("modules/theme")
local W = require("modules/widgets")
local E = require("modules/entities")

local Console = {
    code = "",
    output = {},        -- { kind = "in"|"out"|"print"|"error"|"info", text }
    history = {},       -- most recent first, this session only
    snippetName = "",
}

local MAX_OUTPUT = 300
local MAX_HISTORY = 6     -- runs remembered; all of them are shown under History
local MAX_CODE = 8192
local MAX_SECONDS = 3     -- how long a script may run before it is stopped (where the guard exists)
local CHECK_EVERY = 1e4   -- instructions between looks at the clock

local EXAMPLES = {
    { "Where am I?", 'local p = player():GetWorldPosition()\nreturn string.format("%.1f, %.1f, %.1f", p.x, p.y, p.z)' },
    { "Game time", 'local t = Game.GetTimeSystem():GetGameTime()\nreturn string.format("%02d:%02d", t:Hours(), t:Minutes())' },
    { "What am I looking at?", 'local t = target()\nreturn t and t:GetClassName().value or "nothing"' },
    { "Give 10,000 eddies", 'Game.AddToInventory("Items.money", 10000)\nreturn "done"' },
    { "Spawn two Judys", 'spawn("Character.Judy", 2)' },
    { "Count spawned", 'return #spawned() .. " entities spawned by the menu"' },
}

local written = 0         -- lines ever written; the output view scrolls down when this changes

---True when `s` holds nothing but white space (no copy of a long text every frame, unlike gsub).
local function blank(s)
    return not s:find("%S")
end

---tostring that cannot throw: a game object or a script's table may have a __tostring that errors.
local function str(v)
    local ok, s = pcall(tostring, v)
    return ok and type(s) == "string" and s or "(" .. type(v) .. ")"
end

local function emit(kind, text)
    text = str(text)
    if #text > 4000 then text = text:sub(1, 4000) .. " ... (cut)" end
    local out = Console.output
    for line in (text .. "\n"):gmatch("(.-)\r?\n") do
        out[#out + 1] = { kind = kind, text = line }
        written = written + 1
    end
    -- Oldest lines go in one pass (a long text adds many lines at once).
    local extra = #out - MAX_OUTPUT
    if extra > 0 then
        for i = 1, MAX_OUTPUT do out[i] = out[i + extra] end
        for i = #out, MAX_OUTPUT + 1, -1 do out[i] = nil end
    end
end

---Readable text for a returned value.
local function show(v, depth)
    local t = type(v)
    if t == "string" then return depth and string.format("%q", v) or v end
    if t ~= "table" then return str(v) end
    if depth then return "{...}" end
    local parts, n = {}, 0
    for k, x in pairs(v) do
        n = n + 1
        if n > 25 then parts[#parts + 1] = "..." break end
        parts[#parts + 1] = str(k) .. " = " .. show(x, true)
    end
    return "{ " .. table.concat(parts, ", ") .. " }"
end

local function pack(...) return select("#", ...), { ... } end

-- Shortcuts scripts can use. They are handed to the script as local variables (see PRELUDE), so
-- nothing global is replaced and it works on builds without setfenv.
local PRELUDE = "local print, player, target, spawn, spawned, notify = ...; "
local shortcuts = {
    function(...)                                   -- print
        local n, args = pack(...)
        local out = {}
        for i = 1, n do out[i] = show(args[i]) end
        emit("print", table.concat(out, "    "))
    end,
    function() return Core.Player() end,            -- player
    function() return E.LookedAt() end,             -- target
    function(record, count, kind)                   -- spawn
        return E.Request(kind == "vehicle" and "vehicle" or "npc", record, record, {}, count or 1)
    end,
    function()                                      -- spawned
        -- A copy: a script that changes the list it got must not make the menu lose track of its spawns.
        local copy = {}
        for i, s in ipairs(E.list) do copy[i] = s end
        return copy
    end,
    function(text) Core.Notify(str(text), "info") end,        -- notify
}

---True when a runaway script can be stopped on this build.
function Console.HasGuard()
    return type(debug) == "table" and type(debug.sethook) == "function"
end

---Compiles and runs `code`. Returns true when it ran without an error.
function Console.Execute(code)
    if type(code) ~= "string" or blank(code) then return false end
    emit("in", "> " .. (code:gsub("\n", "\n  ")))
    if type(loadstring) ~= "function" then
        emit("error", "This Cyber Engine Tweaks build does not allow running code from a mod.")
        return false
    end

    -- A bare record name ("Character.Judy", "Vehicle.v_sport2_quadra_type66") is not Lua, but what
    -- is meant is obvious: spawn it.
    local record = code:match("^%s*([%a_][%w_]*%.[%w_]+)%s*$")
    if record then
        local prefix = record:match("^([%a_][%w_]*)%.")
        local okGlobal, value = pcall(function() return (_G or {})[prefix] end)
        local isLuaValue = okGlobal and value ~= nil
        local okRecord, found = pcall(function() return TweakDB:GetRecord(record) end)
        -- Only for things that can be spawned: "Items.money" and the like are left to Lua.
        local low = string.lower(prefix)
        local spawnable = low == "character" or low == "vehicle"
        if spawnable and not isLuaValue and okRecord and found ~= nil then
            local kind = low == "vehicle" and "vehicle" or "npc"
            if E.Request(kind, record, record, {}, 1) then
                emit("out", "Spawning " .. record .. "  (same as: spawn(\"" .. record .. "\"" .. (kind == "vehicle" and ", 1, \"vehicle\"" or "") .. "))")
                return true
            end
            emit("error", "Could not queue the spawn (see the message on screen).")
            return false
        end
    end

    -- Like a calculator: "1 + 1" works without writing "return".
    local fn, err = loadstring(PRELUDE .. "return " .. code, "=console")
    if not fn then fn, err = loadstring(PRELUDE .. code, "=console") end
    if not fn then
        emit("error", str(err))
        return false
    end

    local guarded = Console.HasGuard()
    if guarded then
        -- Count hooks only fire in interpreted code, so the script is kept out of the JIT.
        if jit and jit.off then pcall(jit.off, fn, true) end
        -- A time limit rather than a step count: a loop of slow game calls is caught as quickly as a
        -- tight one. Once over the limit, every further step of the script fails, so a script that
        -- catches the error and carries on looping is still stopped.
        local deadline = (os.clock and os.clock() or 0) + MAX_SECONDS
        local tripped = false
        local hook
        hook = function()
            if not tripped then
                if not os.clock or os.clock() < deadline then return end
                tripped = true
                debug.sethook(hook, "", 1)
            end
            -- Only the script itself is interrupted, never the menu's own code around it.
            -- (Level 2 is the function that was running when the hook fired. No pcall here: it would add a level.)
            local info = debug.getinfo(2, "S")
            if info and info.source ~= "=console" then return end
            error("stopped: the script ran too long (more than " .. MAX_SECONDS .. " seconds; endless loop?)", 2)
        end
        debug.sethook(hook, "", CHECK_EVERY)
    end
    local started = os.clock and os.clock() or 0
    local n, results = pack(pcall(fn, unpack(shortcuts)))
    if guarded then debug.sethook() end

    local ms = ((os.clock and os.clock() or 0) - started) * 1000
    if not results[1] then
        emit("error", str(results[2]))
        return false
    end
    if n > 1 then
        local out = {}
        for i = 2, n do out[#out + 1] = show(results[i]) end
        emit("out", table.concat(out, ", "))
    end
    if ms >= 50 then emit("info", string.format("took %.0f ms", ms)) end
    return true
end

---Queues the code for the next game update (never runs while the overlay is being drawn).
function Console.Run(code)
    code = code or Console.code
    if type(code) ~= "string" or blank(code) then
        Core.Notify("The Lua console is empty.", "info")
        return
    end
    -- Newest first; running something again moves it to the top instead of listing it twice.
    local history = Console.history
    for i = #history, 1, -1 do
        if history[i] == code then table.remove(history, i) end
    end
    table.insert(history, 1, code)
    for i = #history, MAX_HISTORY + 1, -1 do history[i] = nil end
    Core.Defer("Lua console", function()
        local ok = Console.Execute(code)
        Core.Log(ok and "info" or "warn", "Lua console: ran " .. #code .. " characters" .. (ok and "" or " (error)"))
    end)
end

-- Drawing ----------------------------------------------------------------------------------------------

local function firstLine(code)
    local line = code:match("^%s*([^\n]*)") or ""
    if #line > 48 then line = line:sub(1, 45) .. "..." end
    return line
end

local function DrawEditor()
    W.Section("Lua console", "runs with the full game API")
    local w = ImGui.GetContentRegionAvail()
    if ImGui.InputTextMultiline then
        local text, changed = ImGui.InputTextMultiline("##luacode", Console.code, MAX_CODE, w, 150)
        if changed and type(text) == "string" then Console.code = text end
    else
        ImGui.SetNextItemWidth(w)
        local text, changed = ImGui.InputText("##luacode", Console.code, MAX_CODE)
        if changed and type(text) == "string" then Console.code = text end
    end

    if W.Primary("Run", 90) then Console.Run() end
    W.Tooltip("Also available as a hotkey: \"Run Lua console code\" in CET > Bindings.")
    ImGui.SameLine()
    if W.Button("Clear code") then Console.code = "" end
    ImGui.SameLine()
    if W.Button("Clear output") then Console.output = {} end
    if not Console.HasGuard() then
        W.Wrapped("This build cannot stop a runaway script: an endless loop (while true do end) freezes the game until you close it.")
    end
    W.Dim("Shortcuts: player()  target()  spawn(record, count)  spawned()  notify(text)  print(...)")
end

-- Theme colour of each kind of output line (anything else is plain text).
local KIND_COLOR = { error = "danger", ["in"] = "dim", out = "accent", info = "dim" }
local scrolledAt = -1     -- `written` when the view was last scrolled down

local function DrawOutput()
    local p = Theme.current
    W.Section("Output", tostring(#Console.output) .. " lines")
    if #Console.output == 0 then
        W.Dim("Nothing yet. Try:  1 + 1")
        return
    end
    ImGui.BeginChild("##luaout", 0, 190, true)
    for _, line in ipairs(Console.output) do
        local c = p[KIND_COLOR[line.kind] or "text"]
        ImGui.PushStyleColor(ImGuiCol.Text, c[1], c[2], c[3], 1)
        ImGui.TextWrapped(line.text)
        ImGui.PopStyleColor(1)
    end
    -- Keep the newest line in view. Counted by lines written, not lines kept: once the output is full
    -- its length stays the same while new lines keep arriving.
    if ImGui.SetScrollHereY and scrolledAt ~= written then
        ImGui.SetScrollHereY(1.0)
        scrolledAt = written
    end
    ImGui.EndChild()
end

local function DrawSnippets(now)
    W.Section("Snippets", "saved with the menu's settings")
    local list = Config.data.snippets
    ImGui.SetNextItemWidth(220)
    local name, changed = ImGui.InputTextWithHint("##snipname", "Name for the code above...", Console.snippetName, 48)
    if changed and type(name) == "string" then Console.snippetName = name end
    ImGui.SameLine()
    -- Entries are checked for being tables: config.json is a file people can edit by hand.
    local replaces = false
    for _, s in ipairs(list) do
        if type(s) == "table" and s.name == Console.snippetName then replaces = true break end
    end
    local full = #list >= 30 and not replaces
    local canSave = Console.snippetName ~= "" and not blank(Console.code) and not full
    W.BeginDisabled(not canSave)
    if W.Button("Save") then
        for i = #list, 1, -1 do
            if type(list[i]) ~= "table" or list[i].name == Console.snippetName then table.remove(list, i) end
        end
        table.insert(list, 1, { name = Console.snippetName, code = Console.code })
        Console.snippetName = ""
        Config.Touch()
        Core.Notify("Snippet saved.", "info")
    end
    W.EndDisabled()

    for i, s in ipairs(list) do
        if type(s) == "table" and type(s.code) == "string" then
            ImGui.PushID(i)
            if ImGui.SmallButton("Load") then Console.code = s.code end
            ImGui.SameLine()
            if ImGui.SmallButton("Run") then Console.Run(s.code) end
            ImGui.SameLine()
            if W.Confirm("delsnip" .. i, "x", now) then
                table.remove(list, i)
                Config.Touch()
                ImGui.PopID()
                break
            end
            ImGui.SameLine()
            ImGui.Text(tostring(s.name))
            W.Tooltip(s.code)
            ImGui.PopID()
        end
    end

    W.Dim("Examples")
    for i, ex in ipairs(EXAMPLES) do
        if i > 1 and i % 3 ~= 1 then ImGui.SameLine() end
        if ImGui.SmallButton(ex[1] .. "##ex" .. i) then Console.code = ex[2] end
        W.Tooltip(ex[2])
    end

    if #Console.history > 0 then
        W.Dim("History")
        for i, code in ipairs(Console.history) do
            if ImGui.SmallButton(firstLine(code) .. "##hist" .. i) then Console.code = code end
            W.Tooltip(code)
        end
    end
end

function Console.Draw(now)
    DrawEditor()
    DrawOutput()
    DrawSnippets(now)
end

return Console
