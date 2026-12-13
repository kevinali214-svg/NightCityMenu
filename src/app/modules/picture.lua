-- Night City Menu :: picture
-- Shows one of the game's own pictures (an item, mod or vehicle icon) beside the menu.
-- Cyber Engine Tweaks cannot draw game textures in its own windows, so the picture is a widget on the
-- game's HUD layer (which needs Codeware), and a see-through window of ours frames it and labels it.
-- Pages ask for a picture every frame they want one (Picture.Request); when nobody asks, it is hidden.
-- The widget is only touched from the game update, never while the overlay is being drawn.

local ImGui = require("modules/gui")
local Core = require("modules/core")
local Config = require("modules/config")
local Theme = require("modules/theme")
local W = require("modules/widgets")

local Picture = {
    anchor = nil,       -- the main window: { x, y, w, h } in pixels, set by the UI every frame
    reason = nil,       -- why no picture can be shown, as text for the page
}

local state = {
    image = nil, panel = nil, root = nil,
    key = nil, since = 0,           -- which picture the widget shows, and since when
    failed = false,
    want = nil,                     -- { icon, title, caption } asked for during this draw
    rect = nil, keep = 0,           -- where to show it (pixels) and until when
    hidden = true,
}

local BOX_W, BOX_H = 400, 230

local function optional(name)
    local ok, v = pcall(name)
    if ok then return v end
    return nil
end

---Whether pictures can be shown at all in this game (Codeware present, not switched off).
function Picture.Available()
    if Config.data.settings.pictures == false then Picture.reason = "Pictures are switched off." return false end
    if state.failed then return false end
    if state.image then return true end
    local ok = optional(function() return inkImage ~= nil and inkImage.new ~= nil end) == true
    if not ok then Picture.reason = "Pictures need the Codeware mod." end
    return ok
end

---Asks for a picture this frame. icon = { key, atlas, part } from modules/itemdata.
function Picture.Request(icon, title, caption)
    if type(icon) ~= "table" or icon.atlas == nil or icon.part == nil then return end
    state.want = { icon = icon, title = tostring(title or ""), caption = tostring(caption or "") }
end

-- The widget ---------------------------------------------------------------------------------------------

local function Layer()
    local system = optional(function() return Game.GetInkSystem() end) or optional(function() return GameInstance.GetInkSystem() end)
    if system == nil then error("the game's UI system is not available (Codeware missing?)") end
    local root = system:GetLayer(CName.new("inkHUDLayer")):GetVirtualWindow()
    if root == nil then error("the HUD layer has no window") end
    return root
end

local function Ensure()
    if state.image then return true end
    if state.failed then return false end
    local ok, err = pcall(function()
        local root = Layer()
        local panel
        pcall(function()
            panel = inkRectangle.new()
            panel:SetName(CName.new("ncm_picture_panel"))
            panel:SetTintColor(HDRColor.new({ Red = 0.02, Green = 0.03, Blue = 0.05, Alpha = 1.0 }))
            panel:SetOpacity(0.86)
            panel:SetVisible(false)
            panel:Reparent(root, -1)
        end)
        -- A second copy at its natural size, kept only to be measured: the game reports the size of a widget
        -- that sizes itself, not of one given a size. Measured in game: a fully see-through widget is never
        -- laid out and reports 0 x 0, so this one is drawn at 1% and sits behind the shown picture.
        local probe
        pcall(function()
            probe = inkImage.new()
            probe:SetName(CName.new("ncm_picture_probe"))
            probe:SetFitToContent(true)
            probe:SetOpacity(0.01)
            probe:SetVisible(false)
            probe:Reparent(root, -1)
        end)
        local image = inkImage.new()
        image:SetName(CName.new("ncm_picture"))
        pcall(function() image:SetRenderTransformPivot(Vector2.new({ X = 0, Y = 0 })) end)
        image:SetVisible(false)
        image:Reparent(root, -1)
        state.root, state.panel, state.image, state.probe, state.key, state.hidden = root, panel, image, probe, nil, true
        Core.Log("info", "Picture: widget added to the HUD layer (" .. tostring(root) .. "), backdrop " .. (panel and "yes" or "no"))
    end)
    if not ok then
        state.failed = true
        Picture.reason = "Pictures need the Codeware mod (it was not found, or does not work on this game version)."
        Core.LogOnce("picture: " .. tostring(err))
    end
    return ok
end

local function Hide()
    if state.hidden or not state.image then return end
    state.hidden = true
    pcall(function() if state.probe then state.probe:SetVisible(false) end end)
    pcall(function() state.image:SetVisible(false) end)
    pcall(function() if state.panel then state.panel:SetVisible(false) end end)
end

---HUD units per screen pixel. The HUD layer's window is laid out in screen pixels (measured in game:
---3440 x 1440 on a 3440 x 1440 screen), so this is 1 unless the game reports a window of another size.
function Picture.Scale()
    local w = GetDisplayResolution()
    w = tonumber(w) or 0
    local rw = 0
    pcall(function() rw = tonumber(state.root:GetDesiredSize().X) or 0 end)
    if w < 1 or rw < 1 then return 1 end
    local k = rw / w
    if k < 0.25 or k > 4 then return 1 end
    return k
end

local function Apply(icon, rect, now)
    if not Ensure() then return end
    local image, probe = state.image, state.probe
    if state.key ~= icon.key then
        image:SetAtlasResource(icon.atlas)
        image:SetTexturePart(icon.part)
        pcall(function() image:SetFitToContent(false) end)
        if probe then
            pcall(function()
                probe:SetAtlasResource(icon.atlas)
                probe:SetTexturePart(icon.part)
            end)
        end
        state.key, state.since = icon.key, now
    end
    local k = Picture.Scale()
    local bx, by, bw, bh = rect.x * k, rect.y * k, rect.w * k, rect.h * k

    if state.panel then
        pcall(function()
            state.panel:SetMargin(rect.px * k, rect.py * k, 0, 0)
            state.panel:SetSize(rect.pw * k, rect.ph * k)
            state.panel:SetVisible(true)
        end)
    end

    -- The picture's own size, read from the see-through copy every update: when the game reports it
    -- late, the shown copy is corrected then, instead of staying stretched.
    local dw, dh = 0, 0
    if probe then
        pcall(function()
            probe:SetVisible(true)
            local d = probe:GetDesiredSize()
            dw, dh = tonumber(d.X) or 0, tonumber(d.Y) or 0
        end)
    end
    image:SetScale(Vector2.new({ X = 1, Y = 1 }))
    if dw > 1 and dh > 1 then
        -- Fit it into the box without changing its shape.
        local f = math.min(bw / dw, bh / dh)
        image:SetSize(dw * f, dh * f)
        image:SetMargin(bx + (bw - dw * f) / 2, by + (bh - dh * f) / 2, 0, 0)
        image:SetOpacity(1)
        image:SetVisible(true)
        pcall(function() probe:SetMargin(bx + (bw - dw) / 2, by + (bh - dh) / 2, 0, 0) end)
    elseif now - state.since > 0.75 then
        -- Not known yet: fill the box for now instead of showing nothing.
        image:SetSize(bw, bh)
        image:SetMargin(bx, by, 0, 0)
        image:SetOpacity(1)
        image:SetVisible(true)
    else
        image:SetMargin(bx, by, 0, 0)
        image:SetOpacity(0)
        image:SetVisible(true)
    end
    state.hidden = false
end

---Game update: move, change or hide the widget to match what the last draw asked for.
function Picture.Update()
    local now = W.Now()
    local show = state.rect and state.icon and now <= state.keep and not Core.cleanScreen
    if not show then Hide() return end
    local ok, err = pcall(Apply, state.icon, state.rect, now)
    if not ok then
        Core.LogOnce("picture: " .. tostring(err))
        state.failed = true
        Picture.reason = "Pictures do not work in this game version."
        Hide()
    end
end

-- The frame around it ----------------------------------------------------------------------------------------

local FLAGS = nil

local lastReason = nil

---Draws the see-through frame beside the main window and remembers where the picture goes.
function Picture.Draw()
    local want = state.want
    state.want = nil
    if Picture.reason ~= lastReason then
        lastReason = Picture.reason
        if lastReason then Core.Log("info", "Picture: " .. lastReason) end
    end
    if not want or not Core.overlayOpen or not Picture.Available() then state.rect = nil return end
    local a = Picture.anchor
    if type(a) ~= "table" or type(a.x) ~= "number" or type(a.w) ~= "number" then state.rect = nil return end

    local scale = tonumber(Config.data.settings.fontScale) or 1
    local lh = W.LineHeight()
    local w, boxH = BOX_W * scale, BOX_H * scale
    local h = boxH + lh * 2 + 30
    local sw, sh = GetDisplayResolution()
    sw, sh = tonumber(sw) or 1920, tonumber(sh) or 1080
    local x
    if a.x + a.w + 10 + w <= sw then x = a.x + a.w + 10
    elseif a.x - 10 - w >= 0 then x = a.x - 10 - w
    else
        Picture.reason = "No room beside the menu: move or narrow the window to see the picture."
        state.rect = nil
        return
    end
    Picture.reason = nil
    local y = Core.Clamp(a.y + 56, 0, math.max(0, sh - h))

    if not FLAGS then
        local f = ImGuiWindowFlags
        FLAGS = f.NoDecoration + f.NoInputs + f.NoSavedSettings + f.NoFocusOnAppearing + f.NoNav + f.NoBackground
    end
    local p = Theme.current
    Theme.Push()
    ImGui.SetNextWindowPos(x, y, ImGuiCond.Always)
    ImGui.SetNextWindowSize(w, h, ImGuiCond.Always)
    if ImGui.Begin("##ncm_picture", FLAGS) then
        ImGui.SetWindowFontScale(scale)
        if W.hasDrawList then
            local dl = ImGui.GetWindowDrawList()
            W.Rect(dl, x, y, x + w, y + h, Theme.U32(p.border), 6)
            W.GradientH(dl, x + 8, y, x + 8 + w * 0.5, y + 2, Theme.U32(p.accent, 0.95), Theme.U32(p.accent, 0))
            W.Brackets(dl, x + 5, y + 5, x + w - 5, y + h - 5, Theme.U32(p.accent2, 0.6), 10)
        end
        Theme.Text(p.text, W.Fit(want.title, w - 28))
        ImGui.Dummy(1, boxH + 2)
        if want.caption ~= "" then Theme.Text(p.dim, W.Fit(want.caption, w - 28)) end
    end
    ImGui.End()
    Theme.Pop()

    state.icon = want.icon
    state.rect = { px = x, py = y, pw = w, ph = h, x = x + 14, y = y + lh + 16, w = w - 28, h = boxH - 8 }
    state.keep = W.Now() + 0.3
end

-- Life cycle -----------------------------------------------------------------------------------------------

---Takes the widgets off the HUD. Called when the menu unloads and when another save is loaded.
function Picture.Unload()
    pcall(function() if state.root and state.probe then state.root:RemoveChild(state.probe) end end)
    pcall(function() if state.root and state.image then state.root:RemoveChild(state.image) end end)
    pcall(function() if state.root and state.panel then state.root:RemoveChild(state.panel) end end)
    state.image, state.probe, state.panel, state.root, state.key = nil, nil, nil, nil, nil
    state.rect, state.want, state.hidden = nil, nil, true
end

function Picture.OnSession()
    Picture.Unload()
    state.failed = false        -- a new session may have what the last one lacked
end

---For tests: what the widget currently shows.
function Picture.State() return state end

return Picture
