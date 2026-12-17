-- Night City Menu :: theme
-- Colour palettes and ImGui style push/pop.

local ImGui = require("modules/gui")   -- guarded ImGui: scopes left open by an error get closed
local Theme = {}

local function hex(h, a)
    h = h:gsub("#", "")
    return {
        tonumber(h:sub(1, 2), 16) / 255,
        tonumber(h:sub(3, 4), 16) / 255,
        tonumber(h:sub(5, 6), 16) / 255,
        a or 1,
    }
end

Theme.palettes = {
    {
        name = "Neon Yellow",
        accent = hex("FCEE0A"), accent2 = hex("02D7F2"), danger = hex("FF003C"),
        bg = hex("0B0C10", 0.97), panel = hex("12141B"), raised = hex("1B1E28"),
        border = hex("FCEE0A", 0.35), text = hex("E8E6D9"), dim = hex("8A8C94"),
        onAccent = hex("0B0C10"),
    },
    {
        name = "Netrunner Cyan",
        accent = hex("02D7F2"), accent2 = hex("FF2A6D"), danger = hex("FF003C"),
        bg = hex("05080F", 0.97), panel = hex("0A111C"), raised = hex("102030"),
        border = hex("02D7F2", 0.35), text = hex("D6F6FF"), dim = hex("6F8A99"),
        onAccent = hex("05080F"),
    },
    {
        name = "Corpo Red",
        accent = hex("FF2A3D"), accent2 = hex("F5F5F5"), danger = hex("FFB000"),
        bg = hex("0D0607", 0.97), panel = hex("170B0D"), raised = hex("241114"),
        border = hex("FF2A3D", 0.35), text = hex("F3E7E8"), dim = hex("9A7F82"),
        onAccent = hex("0D0607"),
    },
    {
        name = "Nomad Amber",
        accent = hex("FF9F1C"), accent2 = hex("7BD389"), danger = hex("E63946"),
        bg = hex("0E0B07", 0.97), panel = hex("17130C"), raised = hex("221B11"),
        border = hex("FF9F1C", 0.35), text = hex("F1E9DA"), dim = hex("9B8E77"),
        onAccent = hex("0E0B07"),
    },
    -- Soft dark themes made for the card layout (subtle borders, one bright accent).
    {
        name = "Midnight Blue",
        accent = hex("4C8DFF"), accent2 = hex("8B7CFF"), danger = hex("FF4D6A"),
        bg = hex("090B11", 0.98), panel = hex("10141D"), raised = hex("1A2130"),
        border = hex("FFFFFF", 0.07), text = hex("E4E9F2"), dim = hex("7A869C"),
        onAccent = hex("FFFFFF"),
    },
    {
        name = "Violet Haze",
        accent = hex("A070FF"), accent2 = hex("4CC9F0"), danger = hex("FF4D6A"),
        bg = hex("0B0912", 0.98), panel = hex("131022"), raised = hex("1E1A33"),
        border = hex("FFFFFF", 0.07), text = hex("EAE6F7"), dim = hex("8A84A3"),
        onAccent = hex("FFFFFF"),
    },
    {
        name = "Mint",
        accent = hex("2EE6A6"), accent2 = hex("4C8DFF"), danger = hex("FF4D6A"),
        bg = hex("070D0C", 0.98), panel = hex("0E1615"), raised = hex("172422"),
        border = hex("FFFFFF", 0.07), text = hex("E2F2EE"), dim = hex("7B928D"),
        onAccent = hex("06110E"),
    },
    -- Version 2 looks: sharper, higher contrast, two-colour accents for gradients and glow.
    {
        name = "Edgerunner",
        accent = hex("00E5FF"), accent2 = hex("FF2A8A"), danger = hex("FF4058"),
        bg = hex("06080E", 0.97), panel = hex("0C1019"), raised = hex("172032"),
        border = hex("00E5FF", 0.16), text = hex("E8F3FF"), dim = hex("7C8AA3"),
        onAccent = hex("03141A"),
    },
    {
        name = "Arasaka",
        accent = hex("F2233B"), accent2 = hex("FFC857"), danger = hex("FF7A1A"),
        bg = hex("080607", 0.97), panel = hex("110C0E"), raised = hex("21161A"),
        border = hex("F2233B", 0.20), text = hex("F5ECEC"), dim = hex("9A8588"),
        onAccent = hex("FFFFFF"),
    },
    {
        name = "Synthwave",
        accent = hex("FF4FD8"), accent2 = hex("36E0FF"), danger = hex("FF5A5A"),
        bg = hex("0B0614", 0.97), panel = hex("130B22"), raised = hex("221538"),
        border = hex("FF4FD8", 0.18), text = hex("F3E8FF"), dim = hex("9483B0"),
        onAccent = hex("1A0522"),
    },
    {
        name = "Night City Gold",
        accent = hex("FCEE0A"), accent2 = hex("00E5FF"), danger = hex("FF2A4F"),
        bg = hex("08090C", 0.97), panel = hex("0F1116"), raised = hex("1C1F29"),
        border = hex("FCEE0A", 0.18), text = hex("EEEBDD"), dim = hex("8B8D96"),
        onAccent = hex("0A0A0A"),
    },
}

Theme.DEFAULT = 8       -- Edgerunner
Theme.effects = true    -- gradients, glow and animation (Settings > Appearance)
Theme.opacity = 0.97    -- of the main window's background
Theme.spacingY = 8      -- vertical item spacing pushed below (cards measure their height with it)

Theme.current = Theme.palettes[Theme.DEFAULT]

function Theme.Select(index)
    Theme.current = Theme.palettes[index] or Theme.palettes[Theme.DEFAULT]
end

local names = {}
for i, p in ipairs(Theme.palettes) do names[i] = p.name end

---The palette names, in order (one shared list: the Settings combo asks for it every frame).
function Theme.Names()
    return names
end

function Theme.U32(c, alpha)
    return ImGui.GetColorU32(c[1], c[2], c[3], (c[4] or 1) * (alpha or 1))
end

function Theme.Text(c, text)
    ImGui.TextColored(c[1], c[2], c[3], c[4] or 1, text)
end

local pushedColors, pushedVars = 0, 0

local function col(idx, c, alpha)
    if idx == nil then return end
    ImGui.PushStyleColor(idx, c[1], c[2], c[3], (c[4] or 1) * (alpha or 1))
    pushedColors = pushedColors + 1
end

local function var(idx, a, b)
    if idx == nil then return end
    if b ~= nil then ImGui.PushStyleVar(idx, a, b) else ImGui.PushStyleVar(idx, a) end
    pushedVars = pushedVars + 1
end

function Theme.Push()
    local p = Theme.current
    pushedColors, pushedVars = 0, 0

    if ImGuiCol.WindowBg ~= nil then         -- the opacity setting replaces the palette's own alpha
        ImGui.PushStyleColor(ImGuiCol.WindowBg, p.bg[1], p.bg[2], p.bg[3], Theme.opacity)
        pushedColors = pushedColors + 1
    end
    col(ImGuiCol.ChildBg, p.panel, 0.0)
    col(ImGuiCol.PopupBg, p.panel)
    col(ImGuiCol.Border, p.border)
    col(ImGuiCol.Text, p.text)
    col(ImGuiCol.TextDisabled, p.dim)
    col(ImGuiCol.TitleBg, p.bg)
    col(ImGuiCol.TitleBgActive, p.bg)
    col(ImGuiCol.TitleBgCollapsed, p.bg)
    col(ImGuiCol.FrameBg, p.raised)
    col(ImGuiCol.FrameBgHovered, p.accent, 0.18)
    col(ImGuiCol.FrameBgActive, p.accent, 0.28)
    col(ImGuiCol.Button, p.raised)
    col(ImGuiCol.ButtonHovered, p.accent, 0.30)
    col(ImGuiCol.ButtonActive, p.accent, 0.55)
    col(ImGuiCol.Header, p.accent, 0.16)
    col(ImGuiCol.HeaderHovered, p.accent, 0.26)
    col(ImGuiCol.HeaderActive, p.accent, 0.40)
    col(ImGuiCol.CheckMark, p.accent)
    col(ImGuiCol.SliderGrab, p.accent, 0.85)
    col(ImGuiCol.SliderGrabActive, p.accent)
    col(ImGuiCol.Separator, p.border)
    col(ImGuiCol.ScrollbarBg, p.bg, 0.0)
    col(ImGuiCol.ScrollbarGrab, p.accent, 0.25)
    col(ImGuiCol.ScrollbarGrabHovered, p.accent, 0.45)
    col(ImGuiCol.ScrollbarGrabActive, p.accent, 0.65)
    col(ImGuiCol.PlotHistogram, p.accent)
    col(ImGuiCol.ResizeGrip, p.accent, 0.20)
    col(ImGuiCol.ResizeGripHovered, p.accent, 0.50)
    col(ImGuiCol.ResizeGripActive, p.accent, 0.80)
    col(ImGuiCol.Tab, p.raised)
    col(ImGuiCol.TabHovered, p.accent, 0.35)
    col(ImGuiCol.TabActive, p.accent, 0.25)
    col(ImGuiCol.TableHeaderBg, p.raised)
    col(ImGuiCol.TableBorderStrong, p.border)
    col(ImGuiCol.TableBorderLight, p.border, 0.4)
    col(ImGuiCol.TableRowBgAlt, p.raised, 0.35)
    col(ImGuiCol.TextSelectedBg, p.accent, 0.35)

    var(ImGuiStyleVar.WindowRounding, 8)
    var(ImGuiStyleVar.ChildRounding, 6)
    var(ImGuiStyleVar.FrameRounding, 4)
    var(ImGuiStyleVar.GrabRounding, 3)
    var(ImGuiStyleVar.PopupRounding, 6)
    var(ImGuiStyleVar.ScrollbarRounding, 8)
    var(ImGuiStyleVar.TabRounding, 4)
    var(ImGuiStyleVar.ScrollbarSize, 8)
    var(ImGuiStyleVar.GrabMinSize, 12)
    var(ImGuiStyleVar.WindowBorderSize, 1)
    var(ImGuiStyleVar.ChildBorderSize, 1)   -- 0 would also remove the padding of child windows
    var(ImGuiStyleVar.FrameBorderSize, 0)
    var(ImGuiStyleVar.WindowPadding, 14, 14)
    var(ImGuiStyleVar.FramePadding, 10, 6)
    var(ImGuiStyleVar.ItemSpacing, 8, Theme.spacingY)
end

function Theme.Pop()
    if pushedVars > 0 then ImGui.PopStyleVar(pushedVars) end
    if pushedColors > 0 then ImGui.PopStyleColor(pushedColors) end
    pushedColors, pushedVars = 0, 0
end

return Theme
