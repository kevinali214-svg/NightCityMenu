-- Night City Menu :: guarded ImGui
-- Every module draws through this table instead of the global ImGui. Calls go straight through, but
-- everything that has to be closed again (windows, child windows, tables, pushed IDs / colours /
-- style vars, groups, ...) is remembered. When a page throws an error half way through drawing,
-- Gui.Unwind closes whatever it left open. Unclosed ImGui scopes are what turns a harmless Lua error
-- into a broken overlay or a crash, so this is the menu's seat belt.
--
--   local mark = Gui.Mark()
--   if not pcall(draw) then Gui.Unwind(mark) end

local real = ImGui

local Gui = setmetatable({}, {
    -- Anything not wrapped below is the real function (looked up once, then cached).
    __index = function(t, k)
        local v = real[k]
        if v ~= nil then rawset(t, k, v) end
        return v
    end,
})

local stack = {}     -- open scopes, oldest first: "window", "child", "table", "id", ...
local unwound = 0    -- scopes closed by Unwind since the mod loaded (shown in Settings > Diagnostics)

-- opener, closer, kind, conditional (closer only needed when the opener returned true), counted (closer takes n)
local PAIRS = {
    { "Begin",           "End",            "window" },
    { "BeginChild",      "EndChild",       "child" },
    { "BeginTable",      "EndTable",       "table",    true },
    { "BeginGroup",      "EndGroup",       "group" },
    { "BeginDisabled",   "EndDisabled",    "disabled" },
    { "BeginTooltip",    "EndTooltip",     "tooltip" },
    { "BeginCombo",      "EndCombo",       "combo",    true },
    { "BeginTabBar",     "EndTabBar",      "tabbar",   true },
    { "BeginTabItem",    "EndTabItem",     "tabitem",  true },
    { "BeginPopup",      "EndPopup",       "popup",    true },
    { "TreeNode",        "TreePop",        "tree",     true },
    { "PushID",          "PopID",          "id" },
    { "PushItemWidth",   "PopItemWidth",   "width" },
    { "PushStyleColor",  "PopStyleColor",  "color",    false, true },
    { "PushStyleVar",    "PopStyleVar",    "var",      false, true },
    { "Indent",          "Unindent",       "indent" },
}

local closers = {}   -- kind -> function that closes one scope of that kind

local function removeTop(kind)
    for i = #stack, 1, -1 do
        if stack[i] == kind then
            table.remove(stack, i)
            return
        end
    end
end

for _, p in ipairs(PAIRS) do
    local openName, closeName, kind, conditional, counted = p[1], p[2], p[3], p[4], p[5]
    local open, close = real[openName], real[closeName]
    if open and close then
        -- Arguments are forwarded untouched (never padded with nil): the real functions are overloaded.
        Gui[openName] = function(...)
            local a, b, c = open(...)
            if not conditional or a then stack[#stack + 1] = kind end
            return a, b, c
        end
        Gui[closeName] = function(...)
            local n = counted and (...) or 1
            for _ = 1, (type(n) == "number" and n or 1) do removeTop(kind) end
            return close(...)
        end
        if counted then
            closers[kind] = function() close(1) end
        else
            closers[kind] = function() close() end
        end
    end
end

-- ImGui scales text by a window's own font scale times its direct parent's, and no further up. The main
-- window carries the "Text size" setting, so its children get it, but a box inside a child would fall
-- back to normal size. Such boxes are given the scale themselves here.
Gui.fontScale = 1
if Gui.BeginChild and real.SetWindowFontScale then
    local beginChild = Gui.BeginChild
    Gui.BeginChild = function(...)
        local children = 0
        for i = 1, #stack do
            if stack[i] == "child" then children = children + 1 end
        end
        local a, b, c = beginChild(...)
        if children == 1 and Gui.fontScale ~= 1 then pcall(real.SetWindowFontScale, Gui.fontScale) end
        return a, b, c
    end
end

---Current depth; pass it to Unwind later.
function Gui.Mark()
    return #stack
end

---Closes every scope opened since `mark`, newest first. Returns how many were closed.
function Gui.Unwind(mark)
    local n = 0
    for i = #stack, (mark or 0) + 1, -1 do
        local kind = stack[i]
        stack[i] = nil
        local close = closers[kind]
        if close then pcall(close) end
        n = n + 1
    end
    unwound = unwound + n
    return n
end

---Runs fn protected and closes anything it left open, whether it failed or just forgot.
---@return boolean ok, any errorOrResult, integer closed
function Gui.Protect(fn, ...)
    local mark = #stack
    local ok, result = pcall(fn, ...)
    local closed = 0
    if #stack > mark then closed = Gui.Unwind(mark) end
    return ok, result, closed
end

function Gui.Depth() return #stack end
function Gui.UnwoundTotal() return unwound end

return Gui
