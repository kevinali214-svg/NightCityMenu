-- Night City Menu :: widgets
-- Reusable, themed ImGui building blocks.

local Theme = require("modules/theme")

local W = {}

local hasDrawList = ImGui.GetWindowDrawList ~= nil and ImGui.ImDrawListAddRectFilled ~= nil

---Angular toggle switch. Returns the new value and whether it was clicked.
function W.Switch(id, value)
    local p = Theme.current
    if not hasDrawList then
        local v, pressed = ImGui.Checkbox("##" .. id, value)
        return v, pressed
    end

    local h = ImGui.GetFrameHeight() - 4
    local w = h * 1.9
    local x, y = ImGui.GetCursorScreenPos()
    y = y + 2
    ImGui.SetCursorScreenPos(x, y)
    local pressed = ImGui.InvisibleButton("##sw_" .. id, w, h)
    local hovered = ImGui.IsItemHovered()
    local dl = ImGui.GetWindowDrawList()
    local gap = 3
    local knob = h - gap * 2

    if pressed then value = not value end

    if value then
        ImGui.ImDrawListAddRectFilled(dl, x, y, x + w, y + h, Theme.U32(p.accent, hovered and 0.32 or 0.22))
        ImGui.ImDrawListAddRect(dl, x, y, x + w, y + h, Theme.U32(p.accent))
        ImGui.ImDrawListAddRectFilled(dl, x + w - gap - knob, y + gap, x + w - gap, y + h - gap, Theme.U32(p.accent))
    else
        ImGui.ImDrawListAddRectFilled(dl, x, y, x + w, y + h, Theme.U32(p.raised))
        ImGui.ImDrawListAddRect(dl, x, y, x + w, y + h, Theme.U32(p.dim, hovered and 0.9 or 0.5))
        ImGui.ImDrawListAddRectFilled(dl, x + gap, y + gap, x + gap + knob, y + h - gap, Theme.U32(p.dim))
    end
    return value, pressed
end

---Upper-case section title with an accent rule underneath.
function W.Section(title, subtitle)
    local p = Theme.current
    ImGui.Spacing()
    Theme.Text(p.accent, string.upper(title))
    if subtitle then
        ImGui.SameLine()
        Theme.Text(p.dim, subtitle)
    end
    if hasDrawList then
        local x, y = ImGui.GetCursorScreenPos()
        local w = ImGui.GetContentRegionAvail()
        local dl = ImGui.GetWindowDrawList()
        ImGui.ImDrawListAddRectFilled(dl, x, y, x + 36, y + 2, Theme.U32(p.accent))
        ImGui.ImDrawListAddRectFilled(dl, x + 40, y + 1, x + w, y + 2, Theme.U32(p.border))
        ImGui.Dummy(w, 6)
    else
        ImGui.Separator()
    end
end

function W.Dim(text)
    Theme.Text(Theme.current.dim, text)
end

function W.Wrapped(text)
    local p = Theme.current
    ImGui.PushStyleColor(ImGuiCol.Text, p.dim[1], p.dim[2], p.dim[3], 1)
    ImGui.TextWrapped(text)
    ImGui.PopStyleColor(1)
end

function W.Tooltip(text)
    if text and ImGui.IsItemHovered() then
        ImGui.SetTooltip(text)
    end
end

---(?) marker with tooltip.
function W.Help(text)
    ImGui.SameLine()
    W.Dim("(?)")
    W.Tooltip(text)
end

local function styledButton(label, base, w, h, textCol)
    ImGui.PushStyleColor(ImGuiCol.Button, base[1], base[2], base[3], 0.85)
    ImGui.PushStyleColor(ImGuiCol.ButtonHovered, base[1], base[2], base[3], 1.0)
    ImGui.PushStyleColor(ImGuiCol.ButtonActive, base[1] * 0.8, base[2] * 0.8, base[3] * 0.8, 1.0)
    ImGui.PushStyleColor(ImGuiCol.Text, textCol[1], textCol[2], textCol[3], 1)
    local pressed = ImGui.Button(label, w or 0, h or 0)
    ImGui.PopStyleColor(4)
    return pressed
end

function W.Primary(label, w, h)
    return styledButton(label, Theme.current.accent, w, h, Theme.current.onAccent)
end

function W.Danger(label, w, h)
    return styledButton(label, Theme.current.danger, w, h, { 1, 1, 1 })
end

function W.Button(label, w, h)
    return ImGui.Button(label, w or 0, h or 0)
end

---Button that needs a second click within 3 s to fire (for destructive actions).
local armed = {}
function W.Confirm(id, label, now, w)
    local isArmed = armed[id] and now - armed[id] < 3
    local pressed
    if isArmed then
        pressed = W.Danger("Confirm?##" .. id, w)
    else
        pressed = W.Button(label .. "##" .. id, w)
    end
    if pressed then
        if isArmed then
            armed[id] = nil
            return true
        end
        armed[id] = now
    end
    return false
end

---Small coloured tag like  [ ON ]
function W.Chip(text, color)
    local p = Theme.current
    color = color or p.accent
    ImGui.PushStyleColor(ImGuiCol.Button, color[1], color[2], color[3], 0.18)
    ImGui.PushStyleColor(ImGuiCol.ButtonHovered, color[1], color[2], color[3], 0.18)
    ImGui.PushStyleColor(ImGuiCol.ButtonActive, color[1], color[2], color[3], 0.18)
    ImGui.PushStyleColor(ImGuiCol.Text, color[1], color[2], color[3], 1)
    ImGui.PushStyleVar(ImGuiStyleVar.FramePadding, 6, 1)
    ImGui.SmallButton(text)
    ImGui.PopStyleVar(1)
    ImGui.PopStyleColor(4)
end

---Integer field with -/+ buttons. Returns value, changed.
function W.Stepper(id, value, min, max, step, width)
    step = step or 1
    local changed = false
    ImGui.PushID(id)
    if ImGui.Button("-", 0, 0) then value = value - step; changed = true end
    ImGui.SameLine(0, 4)
    ImGui.SetNextItemWidth(width or 80)
    local v, used = ImGui.InputInt("##v", value, 0, 0)
    if used then value = v; changed = true end
    ImGui.SameLine(0, 4)
    if ImGui.Button("+", 0, 0) then value = value + step; changed = true end
    ImGui.PopID()
    return math.max(min, math.min(max, value)), changed
end

---Greys out the following widgets when `cond` is true. Always pair with W.EndDisabled(cond).
function W.BeginDisabled(cond)
    if not cond then return end
    if ImGui.BeginDisabled then ImGui.BeginDisabled(true)
    else ImGui.PushStyleVar(ImGuiStyleVar.Alpha, 0.45) end
end

function W.EndDisabled(cond)
    if not cond then return end
    if ImGui.EndDisabled then ImGui.EndDisabled()
    else ImGui.PopStyleVar(1) end
end

---Key / value row used in info panels.
function W.KeyValue(key, value, width)
    W.Dim(key)
    ImGui.SameLine(width or 140)
    ImGui.Text(tostring(value))
end

return W
