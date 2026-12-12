-- Night City Menu :: theme
-- Colour palettes and ImGui style push/pop.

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
}

Theme.current = Theme.palettes[1]

function Theme.Select(index)
    Theme.current = Theme.palettes[index] or Theme.palettes[1]
end

function Theme.Names()
    local names = {}
    for i, p in ipairs(Theme.palettes) do names[i] = p.name end
    return names
end

---Returns colour with alpha multiplied.
function Theme.A(c, alpha)
    return { c[1], c[2], c[3], (c[4] or 1) * alpha }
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

    col(ImGuiCol.WindowBg, p.bg)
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

    var(ImGuiStyleVar.WindowRounding, 2)
    var(ImGuiStyleVar.ChildRounding, 2)
    var(ImGuiStyleVar.FrameRounding, 2)
    var(ImGuiStyleVar.GrabRounding, 1)
    var(ImGuiStyleVar.PopupRounding, 2)
    var(ImGuiStyleVar.ScrollbarSize, 10)
    var(ImGuiStyleVar.WindowBorderSize, 1)
    var(ImGuiStyleVar.FrameBorderSize, 0)
    var(ImGuiStyleVar.WindowPadding, 12, 10)
    var(ImGuiStyleVar.FramePadding, 8, 5)
    var(ImGuiStyleVar.ItemSpacing, 8, 7)
end

function Theme.Pop()
    if pushedVars > 0 then ImGui.PopStyleVar(pushedVars) end
    if pushedColors > 0 then ImGui.PopStyleColor(pushedColors) end
    pushedColors, pushedVars = 0, 0
end

return Theme
