-- Night City Menu :: widgets
-- Reusable, themed ImGui building blocks.

local ImGui = require("modules/gui")   -- guarded ImGui: scopes left open by an error get closed
local Config = require("modules/config")
local Theme = require("modules/theme")

local W = {}

local hasDrawList = ImGui.GetWindowDrawList ~= nil and ImGui.ImDrawListAddRectFilled ~= nil

W.hasDrawList = hasDrawList

-- Drawing helpers ---------------------------------------------------------------------------------
-- Rounded corners and draw-list text are tried once; if this CET build does not accept them the menu
-- falls back to square corners / normal text instead of erroring every frame.

local roundedFill, roundedLine, drawText = nil, nil, nil

function W.RectFilled(dl, x1, y1, x2, y2, col, rounding)
    if rounding and rounding > 0 and roundedFill ~= false then
        if pcall(ImGui.ImDrawListAddRectFilled, dl, x1, y1, x2, y2, col, rounding) then roundedFill = true return end
        roundedFill = false
    end
    ImGui.ImDrawListAddRectFilled(dl, x1, y1, x2, y2, col)
end

function W.Rect(dl, x1, y1, x2, y2, col, rounding)
    if rounding and rounding > 0 and roundedLine ~= false then
        if pcall(ImGui.ImDrawListAddRect, dl, x1, y1, x2, y2, col, rounding) then roundedLine = true return end
        roundedLine = false
    end
    ImGui.ImDrawListAddRect(dl, x1, y1, x2, y2, col)
end

-- Optional draw-list calls (gradients, lines): each is tried once, and never again if CET refuses it.
local caps = {}
local function Draw(name, ...)
    local state = caps[name]
    if state == false then return false end
    local fn = ImGui[name]
    if not fn then caps[name] = false return false end
    if state then fn(...) return true end
    local ok = pcall(fn, ...)
    caps[name] = ok
    return ok
end
W.Draw = Draw

---Seconds on a clock that keeps running while the game is paused (for animation).
local hasClock = type(os) == "table" and type(os.clock) == "function"
function W.Now()
    if hasClock then return os.clock() end
    return require("modules/core").time
end

---Rectangle fading from colour c1 on the left to c2 on the right (colours from Theme.U32).
function W.GradientH(dl, x1, y1, x2, y2, c1, c2)
    if not Draw("ImDrawListAddRectFilledMultiColor", dl, x1, y1, x2, y2, c1, c2, c2, c1) then
        ImGui.ImDrawListAddRectFilled(dl, x1, y1, x1 + (x2 - x1) * 0.5, y2, c1)
    end
end

---Rectangle fading from c1 at the top to c2 at the bottom. Nothing is drawn when CET cannot fade.
function W.GradientV(dl, x1, y1, x2, y2, c1, c2)
    Draw("ImDrawListAddRectFilledMultiColor", dl, x1, y1, x2, y2, c1, c1, c2, c2)
end

---Corner marks, HUD style. `corners` picks which: any of "tl", "tr", "bl", "br" (default all four).
function W.Brackets(dl, x1, y1, x2, y2, col, len, corners)
    len = len or 10
    local function mark(cx, cy, dx, dy)
        local hx1, hx2 = math.min(cx, cx + dx * len), math.max(cx, cx + dx * len)
        local vy1, vy2 = math.min(cy, cy + dy * len), math.max(cy, cy + dy * len)
        ImGui.ImDrawListAddRectFilled(dl, hx1, cy - (dy < 0 and 1 or 0), hx2, cy + (dy < 0 and 0 or 1), col)
        ImGui.ImDrawListAddRectFilled(dl, cx - (dx < 0 and 1 or 0), vy1, cx + (dx < 0 and 0 or 1), vy2, col)
    end
    if not corners or corners:find("tl", 1, true) then mark(x1, y1, 1, 1) end
    if not corners or corners:find("tr", 1, true) then mark(x2, y1, -1, 1) end
    if not corners or corners:find("bl", 1, true) then mark(x1, y2, 1, -1) end
    if not corners or corners:find("br", 1, true) then mark(x2, y2, -1, -1) end
end

-- Icons: Cyber Engine Tweaks ships the Material Design icon font and a table of its glyphs.
local glyphs = type(IconGlyphs) == "table" and IconGlyphs or nil
W.hasIcons = glyphs ~= nil

---The glyph for an icon name ("Home", "Pistol", ...), or nil when this CET has no icon font.
function W.Icon(name)
    if not glyphs or not name then return nil end
    local g = glyphs[name]
    if type(g) == "string" and g ~= "" then return g end
    return nil
end

---"<icon>  text" when the icon exists, otherwise just the text.
function W.Label(icon, text)
    local g = W.Icon(icon)
    if g then return g .. "  " .. text end
    return text
end

---Outlines the last item while the mouse is over it.
local function HoverGlow(color)
    if not (hasDrawList and Theme.effects and ImGui.GetItemRectMin and ImGui.GetItemRectMax) then return end
    if not ImGui.IsItemHovered() then return end
    local x1, y1 = ImGui.GetItemRectMin()
    local x2, y2 = ImGui.GetItemRectMax()
    if type(x1) ~= "number" or type(y1) ~= "number" or type(x2) ~= "number" or type(y2) ~= "number" then return end
    W.Rect(ImGui.GetWindowDrawList(), x1, y1, x2, y2, Theme.U32(color, 0.8), 4)
end

---Puts the next item on the same row, `spacing` pixels after the last one.
---W.SameLine(spacing) does not do this in Cyber Engine Tweaks (seen in game: the next item starts
---a new row), so the gap is set through the item spacing instead.
function W.SameLine(spacing)
    if not spacing then ImGui.SameLine() return end
    ImGui.PushStyleVar(ImGuiStyleVar.ItemSpacing, spacing, Theme.spacingY)
    ImGui.SameLine()
    ImGui.PopStyleVar(1)
end

function W.LineHeight()
    local h = ImGui.GetTextLineHeight and ImGui.GetTextLineHeight()
    if type(h) == "number" and h > 0 then return h end
    return ImGui.GetFrameHeight() - 12
end

function W.TextWidth(text)
    local w = ImGui.CalcTextSize and ImGui.CalcTextSize(text)
    if type(w) == "number" then return w end
    return #text * 7
end

---Draws text at a screen position without moving the layout cursor.
function W.TextAt(x, y, color, text, alpha)
    if hasDrawList and drawText ~= false and ImGui.ImDrawListAddText then
        if pcall(ImGui.ImDrawListAddText, ImGui.GetWindowDrawList(), x, y, Theme.U32(color, alpha), text) then
            drawText = true
            return
        end
        drawText = false
    end
    local cx, cy = ImGui.GetCursorScreenPos()
    ImGui.SetCursorScreenPos(x, y)
    ImGui.TextColored(color[1], color[2], color[3], (color[4] or 1) * (alpha or 1), text)
    ImGui.SetCursorScreenPos(cx, cy)
end

local function mix(a, b, t)
    return { a[1] + (b[1] - a[1]) * t, a[2] + (b[2] - a[2]) * t, a[3] + (b[3] - a[3]) * t, 1 }
end

-- Switch ---------------------------------------------------------------------------------------------

---Width and height of W.Switch (for right-aligning it).
function W.SwitchSize()
    local h = math.floor(ImGui.GetFrameHeight() * 0.72)
    return math.floor(h * 1.85), h
end

local switchAnim = {}

---Pill toggle switch with a sliding knob. Returns the new value and whether it was clicked.
function W.Switch(id, value)
    local p = Theme.current
    if not hasDrawList then
        local v, pressed = ImGui.Checkbox("##" .. id, value)
        return v, pressed
    end

    local w, h = W.SwitchSize()
    local fh = ImGui.GetFrameHeight()
    local x, y = ImGui.GetCursorScreenPos()
    local pressed = ImGui.InvisibleButton("##sw_" .. id, w, fh)
    local hovered = ImGui.IsItemHovered()
    if pressed then value = not value end

    local target = value and 1 or 0
    local t = switchAnim[id]
    if t == nil then t = target end
    t = t + (target - t) * 0.3
    if math.abs(target - t) < 0.02 then t = target end
    switchAnim[id] = t

    local dl = ImGui.GetWindowDrawList()
    local top = y + (fh - h) / 2
    local track = mix(p.raised, p.accent, t)
    if Theme.effects and t > 0.05 then
        W.RectFilled(dl, x - 2, top - 2, x + w + 2, top + h + 2, Theme.U32(p.accent, 0.20 * t), h / 2 + 2)
    end
    W.RectFilled(dl, x, top, x + w, top + h, Theme.U32(track, hovered and 1 or 0.9), h / 2)
    if hovered or t < 1 then
        W.Rect(dl, x, top, x + w, top + h, Theme.U32(hovered and p.accent or p.dim, hovered and 0.8 or 0.35 * (1 - t)), h / 2)
    end
    local r = h / 2 - 3
    local cx = x + 3 + r + t * (w - 2 * r - 6)
    W.RectFilled(dl, cx - r, top + 3, cx + r, top + h - 3, Theme.U32(mix(p.dim, p.onAccent, t)), r)
    return value, pressed
end

-- Cards and grid -------------------------------------------------------------------------------------
-- A card is a rounded panel with a title. Pages just call W.Section(title): it closes the card before
-- it and opens a new one, so page code stays a flat list of sections. The panel is drawn behind the
-- content using the height measured on the previous frame.

local layout = { card = nil, grid = nil, heights = {}, scope = "", n = 0 }

---Called once per frame before a page is drawn. `scope` keeps card heights apart per page.
function W.BeginFrame(scope)
    layout.scope, layout.n, layout.seen = tostring(scope), 0, {}
end

function W.EndCard()
    local c = layout.card
    if not c then return end
    layout.card = nil
    if c.open then ImGui.EndTable() end
    local _, cy = ImGui.GetCursorScreenPos()
    layout.heights[c.key] = cy - c.y - Theme.spacingY
    ImGui.Dummy(0, 2)
end

function W.BeginCard(title, subtitle)
    W.EndCard()
    local p = Theme.current
    layout.n = layout.n + 1
    -- Keyed by title (plus a count for repeated titles), so a card that appears or disappears above
    -- does not make the ones below lose their remembered height for a frame.
    local base = layout.scope .. "/" .. tostring(title)
    layout.seen = layout.seen or {}
    local count = (layout.seen[base] or 0) + 1
    layout.seen[base] = count
    local key = count == 1 and base or (base .. "/" .. count)
    local x, y = ImGui.GetCursorScreenPos()
    local w = ImGui.GetContentRegionAvail()
    local h = layout.heights[key]
    if hasDrawList and h and h > 4 then
        local dl = ImGui.GetWindowDrawList()
        local fx = Theme.effects
        if fx then W.RectFilled(dl, x + 2, y + 3, x + w + 2, y + h + 3, Theme.U32({ 0, 0, 0 }, 0.30), 6) end
        W.RectFilled(dl, x, y, x + w, y + h, Theme.U32(p.panel), 6)
        if fx then
            W.GradientV(dl, x + 1, y + 1, x + w - 1, y + math.min(h - 1, 46), Theme.U32(p.accent, 0.075), Theme.U32(p.accent, 0))
        end
        W.Rect(dl, x, y, x + w, y + h, Theme.U32(p.border), 6)
        if fx then
            W.GradientH(dl, x + 8, y, x + 8 + math.min(w * 0.5, 240), y + 2, Theme.U32(p.accent, 0.95), Theme.U32(p.accent, 0))
            if h > 30 then W.Brackets(dl, x + 5, y + 5, x + w - 5, y + h - 5, Theme.U32(p.accent2, 0.55), 8, "br") end
        end
    end

    -- A one-cell table gives the card its own padded, clipped content area that grows with its content.
    local open = false
    if ImGui.BeginTable then
        local padded = ImGuiStyleVar.CellPadding ~= nil
        if padded then ImGui.PushStyleVar(ImGuiStyleVar.CellPadding, 14, 12) end
        -- PadOuterX: without it a borderless table has no padding on its left and right edges.
        open = ImGui.BeginTable("##card" .. layout.n, 1, ImGuiTableFlags.PadOuterX or 0)
        if open then
            ImGui.TableNextRow()
            ImGui.TableNextColumn()
        end
        if padded then ImGui.PopStyleVar(1) end
    end
    layout.card = { key = key, y = y, open = open }

    if title and title ~= "" then
        if hasDrawList then
            local tx, ty = ImGui.GetCursorScreenPos()
            W.RectFilled(ImGui.GetWindowDrawList(), tx, ty + 2, tx + 3, ty + W.LineHeight() - 2, Theme.U32(p.accent), 1.5)
            ImGui.SetCursorPosX(ImGui.GetCursorPosX() + 10)
        end
        Theme.Text(p.text, string.upper(title))
        if subtitle then
            ImGui.SameLine()
            Theme.Text(p.dim, subtitle)
        end
        if hasDrawList and Theme.effects then
            local lx, ly = ImGui.GetCursorScreenPos()
            local lw = ImGui.GetContentRegionAvail()
            if type(lw) == "number" and lw > 20 then
                ImGui.ImDrawListAddRectFilled(ImGui.GetWindowDrawList(), lx, ly - 2, lx + lw, ly - 1, Theme.U32(p.text, 0.06))
            end
        end
        ImGui.Dummy(0, 2)
    end
end

---Starts a two-column area; cards opened after this stack in the left column until W.GridNext().
function W.BeginGrid(id)
    W.EndCard()
    local open = false
    if ImGui.BeginTable then
        open = ImGui.BeginTable("##grid" .. tostring(id), 2, ImGuiTableFlags.SizingStretchSame or 0)
        if open then
            ImGui.TableNextRow()
            ImGui.TableNextColumn()
        end
    end
    layout.grid = { open = open }
end

function W.GridNext()
    W.EndCard()
    if layout.grid and layout.grid.open then ImGui.TableNextColumn() end
end

function W.EndGrid()
    W.EndCard()
    local g = layout.grid
    layout.grid = nil
    if g and g.open then ImGui.EndTable() end
end

---Closes whatever card/grid is still open at the end of a page.
function W.ResetLayout()
    W.EndGrid()
end

local disabledStack = {}   -- conditions of the open W.BeginDisabled regions

---Forgets open cards/grids/disabled regions without touching ImGui. Used after drawing failed: the
---guarded ImGui layer has already closed everything, this only brings the bookkeeping back in line.
function W.AbortLayout()
    layout.card, layout.grid = nil, nil
    disabledStack = {}
end

---Snapshot of the layout bookkeeping, for W.RestoreLayout after a guarded part failed.
function W.LayoutState()
    return { card = layout.card, grid = layout.grid, disabled = #disabledStack }
end

function W.RestoreLayout(state)
    layout.card, layout.grid = state.card, state.grid
    for i = #disabledStack, state.disabled + 1, -1 do disabledStack[i] = nil end
end

---Row of pill tabs. Returns the selected index (1-based) and whether it changed.
function W.Segmented(id, labels, selected)
    local p = Theme.current
    local changed = false
    ImGui.PushStyleVar(ImGuiStyleVar.ItemSpacing, 4, Theme.spacingY)
    for i, label in ipairs(labels) do
        if i > 1 then ImGui.SameLine() end
        local on = i == selected
        local pressed
        if on then
            pressed = W.Primary(label .. "##" .. id .. i)
        else
            ImGui.PushStyleColor(ImGuiCol.Text, p.dim[1], p.dim[2], p.dim[3], 1)
            pressed = ImGui.Button(label .. "##" .. id .. i, 0, 0)
            ImGui.PopStyleColor(1)
        end
        if pressed and not on then selected, changed = i, true end
    end
    ImGui.PopStyleVar(1)
    return selected, changed
end

---"< page 2 / 7 >" for a long list. view.page is 0-based and kept in range.
---Returns the first and last index to draw.
function W.Pager(id, view, total, pageSize)
    local pages = math.max(1, math.ceil(total / pageSize))
    view.page = math.max(0, math.min(pages - 1, view.page or 0))
    W.Dim(string.format("%d results", total))
    ImGui.SameLine()
    if ImGui.SmallButton("<##" .. id) then view.page = math.max(0, view.page - 1) end
    ImGui.SameLine()
    ImGui.Text(string.format("page %d / %d", view.page + 1, pages))
    ImGui.SameLine()
    if ImGui.SmallButton(">##" .. id) then view.page = math.min(pages - 1, view.page + 1) end
    local first = view.page * pageSize + 1
    return first, math.min(total, first + pageSize - 1)
end

---Section title: starts a new card.
function W.Section(title, subtitle)
    W.BeginCard(title, subtitle)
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

---A fixed button width, widened when the label would not fit in it (text sizes and fonts differ per setup).
local function FitWidth(label, w)
    if not w or w <= 0 then return w or 0 end
    local text = tostring(label):match("^(.-)##") or tostring(label)
    return math.max(w, W.TextWidth(text) + 18)
end
W.FitWidth = FitWidth

local function styledButton(label, base, w, h, textCol)
    w = FitWidth(label, w)
    ImGui.PushStyleColor(ImGuiCol.Button, base[1], base[2], base[3], 0.85)
    ImGui.PushStyleColor(ImGuiCol.ButtonHovered, base[1], base[2], base[3], 1.0)
    ImGui.PushStyleColor(ImGuiCol.ButtonActive, base[1] * 0.8, base[2] * 0.8, base[3] * 0.8, 1.0)
    ImGui.PushStyleColor(ImGuiCol.Text, textCol[1], textCol[2], textCol[3], 1)
    local pressed = ImGui.Button(label, w or 0, h or 0)
    ImGui.PopStyleColor(4)
    HoverGlow(Theme.current.text)
    return pressed
end

function W.Primary(label, w, h)
    return styledButton(label, Theme.current.accent, w, h, Theme.current.onAccent)
end

function W.Danger(label, w, h)
    return styledButton(label, Theme.current.danger, w, h, { 1, 1, 1 })
end

function W.Button(label, w, h)
    local pressed = ImGui.Button(label, FitWidth(label, w), h or 0)
    HoverGlow(Theme.current.accent)
    return pressed
end

---Shortens text with ".." so that it fits `width` pixels.
local fitCache, fitCount = {}, 0
function W.Fit(text, width)
    local key = text .. "|" .. math.floor(width) .. "|" .. tostring(Config.data.settings.fontScale)
    local hit = fitCache[key]
    if hit then return hit end
    local out = text
    if W.TextWidth(text) > width then
        local n = #text
        while n > 1 and W.TextWidth(text:sub(1, n) .. "..") > width do n = n - 1 end
        out = text:sub(1, n) .. ".."
    end
    if fitCount > 300 then fitCache, fitCount = {}, 0 end
    fitCache[key], fitCount = out, fitCount + 1
    return out
end

---A clickable tile: icon, title and an optional second line. Returns true when clicked.
function W.Tile(id, icon, title, sub, w, h, color)
    local p = Theme.current
    color = color or p.accent
    if not hasDrawList then return ImGui.Button(title .. "##tile" .. id, w, 0) end
    local x, y = ImGui.GetCursorScreenPos()
    local pressed = ImGui.InvisibleButton("##tile" .. id, w, h)
    local hovered = ImGui.IsItemHovered()
    local dl = ImGui.GetWindowDrawList()
    W.RectFilled(dl, x, y, x + w, y + h, Theme.U32(p.raised, hovered and 1 or 0.55), 5)
    if hovered and Theme.effects then
        W.GradientH(dl, x + 1, y + 1, x + w - 1, y + h - 1, Theme.U32(color, 0.22), Theme.U32(color, 0))
    end
    W.Rect(dl, x, y, x + w, y + h, hovered and Theme.U32(color, 0.85) or Theme.U32(p.text, 0.06), 5)
    W.RectFilled(dl, x, y + 7, x + 3, y + h - 7, Theme.U32(color, hovered and 1 or 0.65), 1.5)

    local lh = W.LineHeight()
    local tx = x + 13
    local glyph = W.Icon(icon)
    if glyph then
        W.TextAt(tx, y + (h - lh) / 2, color, glyph)
        tx = tx + W.TextWidth(glyph) + 9
    end
    local room = x + w - tx - 8
    if sub and sub ~= "" and h >= lh * 2 + 10 then
        W.TextAt(tx, y + h / 2 - lh - 1, p.text, W.Fit(title, room))
        W.TextAt(tx, y + h / 2 + 1, p.dim, W.Fit(sub, room))
    else
        W.TextAt(tx, y + (h - lh) / 2, p.text, W.Fit(title, room))
    end
    return pressed
end

---A read-only tile: small label above a value.
function W.Stat(icon, label, value, w, h, color)
    local p = Theme.current
    color = color or p.accent
    if not hasDrawList then
        W.Dim(label)
        ImGui.SameLine()
        Theme.Text(color, tostring(value))
        return
    end
    local x, y = ImGui.GetCursorScreenPos()
    ImGui.Dummy(w, h)
    local dl = ImGui.GetWindowDrawList()
    W.RectFilled(dl, x, y, x + w, y + h, Theme.U32(p.raised, 0.55), 5)
    if Theme.effects then W.GradientH(dl, x, y + h - 2, x + w, y + h, Theme.U32(color, 0.9), Theme.U32(color, 0)) end
    local lh = W.LineHeight()
    local tx = x + 11
    local glyph = W.Icon(icon)
    if glyph then
        W.TextAt(tx, y + (h - lh) / 2, color, glyph)
        tx = tx + W.TextWidth(glyph) + 9
    end
    local room = x + w - tx - 6
    W.TextAt(tx, y + h / 2 - lh - 1, p.dim, W.Fit(string.upper(label), room))
    W.TextAt(tx, y + h / 2 + 1, p.text, W.Fit(tostring(value), room))
end

---How many tiles of at least `minW` fit side by side, and how wide each then is.
function W.Columns(count, minW, gap)
    local avail = ImGui.GetContentRegionAvail()
    if type(avail) ~= "number" or avail < 1 then avail = minW end
    local cols = math.max(1, math.min(count, math.floor((avail + gap) / (minW + gap))))
    return cols, math.max(40, math.floor((avail - gap * (cols - 1)) / cols))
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
    W.SameLine(4)
    ImGui.SetNextItemWidth(width or 80)
    local v, used = ImGui.InputInt("##v", value, 0, 0)
    if used then value = v; changed = true end
    W.SameLine(4)
    if ImGui.Button("+", 0, 0) then value = value + step; changed = true end
    ImGui.PopID()
    return math.max(min, math.min(max, value)), changed
end

---Greys out the following widgets when `cond` is true. Always pair with W.EndDisabled().
---The region remembers its own condition, so it closes correctly even when a button inside it
---changed whatever the condition was computed from.
function W.BeginDisabled(cond)
    cond = cond and true or false
    disabledStack[#disabledStack + 1] = cond
    if not cond then return end
    if ImGui.BeginDisabled then ImGui.BeginDisabled(true)
    else ImGui.PushStyleVar(ImGuiStyleVar.Alpha, 0.45) end
end

function W.EndDisabled()
    local n = #disabledStack
    if n == 0 then return end
    local cond = disabledStack[n]
    disabledStack[n] = nil
    if not cond then return end
    if ImGui.EndDisabled then ImGui.EndDisabled()
    else ImGui.PopStyleVar(1) end
end

---Key / value row used in info panels.
function W.KeyValue(key, value, width)
    local start = ImGui.GetCursorPosX()
    if type(start) ~= "number" then start = 0 end
    W.Dim(key)
    -- The value column moves right for a label too long for it, so the two never overlap.
    local col = (width or 150) * (tonumber(Config.data.settings.fontScale) or 1)
    ImGui.SameLine(math.max(col, start + W.TextWidth(tostring(key)) + 14))
    ImGui.Text(tostring(value))
end

return W
