-- Night City Menu :: profiles
-- A profile is the whole menu's setup under a name: which toggles are on and where every slider stands.

local ImGui = require("modules/gui")   -- guarded ImGui: scopes left open by an error get closed
local Core = require("modules/core")
local Config = require("modules/config")
local Features = require("modules/features")
local W = require("modules/widgets")

local Profiles = { MAX = 12 }

local draftName = ""

local function List()
    if type(Config.data.profiles) ~= "table" then Config.data.profiles = {} end
    return Config.data.profiles
end

local function CountOn(profile)
    local n = 0
    if type(profile.features) == "table" then
        for _, on in pairs(profile.features) do if on == true then n = n + 1 end end
    end
    return n
end

---Saves the current toggles and sliders under `name`; a profile with that name is replaced.
function Profiles.Save(name)
    name = tostring(name or ""):gsub("^%s+", ""):gsub("%s+$", "")
    if name == "" then Core.Notify("Give the profile a name first.", "warn") return false end
    local profile = { name = name, features = {}, values = {} }
    for _, f in ipairs(Features.list) do
        if f.enabled then profile.features[f.id] = true end
    end
    for key, value in pairs(Config.data.values) do
        if type(value) == "number" or type(value) == "boolean" then profile.values[key] = value end
    end
    local list = List()
    for i, p in ipairs(list) do
        if type(p) == "table" and p.name == name then
            list[i] = profile
            Config.Touch()
            Core.Notify("Profile updated: " .. name)
            return true
        end
    end
    if #list >= Profiles.MAX then
        Core.Notify("Profile list is full (" .. Profiles.MAX .. "). Delete one first.", "warn")
        return false
    end
    table.insert(list, profile)
    Config.Touch()
    Core.Notify("Profile saved: " .. name)
    return true
end

---Puts every slider and toggle the way the profile has them. Toggles not in the profile are switched off.
function Profiles.Apply(index)
    local profile = List()[index]
    if type(profile) ~= "table" then
        Core.Notify("There is no profile in slot " .. tostring(index) .. ".", "warn")
        return false
    end
    if not Core.Player() then Core.Notify("Load a save before applying a profile.", "warn") return false end

    local values = Config.data.values
    if type(profile.values) == "table" then
        for key, value in pairs(profile.values) do
            -- Only settings this version still has, and only with the kind of value it expects.
            if values[key] ~= nil and type(values[key]) == type(value) then values[key] = value end
        end
    end
    Config.Sanitize()

    local wanted = type(profile.features) == "table" and profile.features or {}
    -- Off first, then on: two toggles that exclude each other never fight over the same thing.
    for _, f in ipairs(Features.list) do
        if f.enabled and wanted[f.id] ~= true then Features.Set(f, false, true) end
    end
    local on = 0
    for _, f in ipairs(Features.list) do
        if f.rebuild then pcall(f.rebuild) end          -- pick up the new slider values
        if wanted[f.id] == true then
            if not f.enabled then Features.Set(f, true, true) end
            if f.enabled then on = on + 1 end
        end
    end
    Config.Touch()
    Core.Notify(string.format("Profile applied: %s (%d toggle%s on)", tostring(profile.name), on, on == 1 and "" or "s"))
    return true
end

function Profiles.Delete(index)
    local list = List()
    if list[index] then
        local name = type(list[index]) == "table" and list[index].name or "?"
        table.remove(list, index)
        Config.Touch()
        Core.Notify("Profile deleted: " .. tostring(name), "info")
    end
end

-- Sharing ---------------------------------------------------------------------------------------------
-- A profile travels as one line of text. It is only ever read as settings: names of toggles this
-- version has, and numbers or on/off values for sliders it has. Nothing in it can run.

local MARK = "NCM-PROFILE:"
local importText = ""

---The profile in `index` as text to share, or nil.
function Profiles.Export(index)
    local profile = List()[index]
    if type(profile) ~= "table" then return nil end
    local ok, text = pcall(json.encode, { name = profile.name, features = profile.features, values = profile.values })
    if not ok or type(text) ~= "string" then return nil end
    return MARK .. text
end

---Reads shared profile text and adds it to the list. Unknown toggles and settings are dropped.
function Profiles.Import(text)
    if type(text) ~= "string" then return false end
    text = text:gsub("^%s+", ""):gsub("%s+$", "")
    if text:sub(1, #MARK) ~= MARK then
        Core.Notify("That is not a Night City Menu profile. Paste the whole line, starting with " .. MARK, "warn")
        return false
    end
    local ok, data = pcall(json.decode, text:sub(#MARK + 1))
    if not ok or type(data) ~= "table" then
        Core.Notify("That profile could not be read. It may have been cut off when it was copied.", "warn")
        return false
    end

    local list = List()
    if #list >= Profiles.MAX then
        Core.Notify("Profile list is full (" .. Profiles.MAX .. "). Delete one first.", "warn")
        return false
    end

    local name = type(data.name) == "string" and data.name:gsub("[%c]", ""):gsub("^%s+", ""):gsub("%s+$", "") or ""
    if name == "" then name = "Imported profile" end
    name = name:sub(1, 40)
    local taken = {}
    for _, p in ipairs(list) do if type(p) == "table" then taken[p.name] = true end end
    local unique, n = name, 2
    while taken[unique] do unique = name:sub(1, 36) .. " (" .. n .. ")"; n = n + 1 end

    local profile = { name = unique, features = {}, values = {} }
    local toggles, settings = 0, 0
    if type(data.features) == "table" then
        for id, on in pairs(data.features) do
            if type(id) == "string" and on == true and Features.byId[id] then
                profile.features[id] = true
                toggles = toggles + 1
            end
        end
    end
    local values = Config.data.values
    if type(data.values) == "table" then
        for key, value in pairs(data.values) do
            if type(key) == "string" and (type(value) == "number" or type(value) == "boolean") and type(values[key]) == type(value) then
                profile.values[key] = value
                settings = settings + 1
            end
        end
    end
    if toggles == 0 and settings == 0 then
        Core.Notify("That profile has nothing this version of the menu knows.", "warn")
        return false
    end
    table.insert(list, profile)
    Config.Touch()
    Core.Notify(string.format("Profile imported: %s (%d toggle%s). Press Apply to use it.", unique, toggles, toggles == 1 and "" or "s"))
    return true
end

function Profiles.Draw(now)
    local list = List()
    W.Section("Profiles", "the whole menu's setup under a name")
    ImGui.SetNextItemWidth(220)
    local text, changed = ImGui.InputTextWithHint("##profilename", "Name, e.g. Stealth run", draftName, 40)
    if changed and type(text) == "string" then draftName = text end
    ImGui.SameLine()
    if W.Primary("Save current##profile") then
        local name = draftName
        Core.Defer("save profile", function() if Profiles.Save(name) then draftName = "" end end)
    end
    if #list == 0 then
        W.Dim("No profiles yet. Set the menu up the way you like, name it, and press Save current.")
    end
    for i, p in ipairs(list) do
        if type(p) == "table" then
            ImGui.PushID("profile" .. i)
            if W.Button("Apply") then Core.Defer("apply profile", function() Profiles.Apply(i) end) end
            ImGui.SameLine()
            if ImGui.SetClipboardText then
                if W.Button("Copy") then
                    local shared = Profiles.Export(i)
                    if shared and pcall(ImGui.SetClipboardText, shared) then
                        Core.Notify("Profile copied. Paste it anywhere to share it.", "info")
                    else
                        Core.Notify("Could not copy the profile.", "warn")
                    end
                end
                W.Tooltip("Copies this profile as one line of text that someone else can import.")
                ImGui.SameLine()
            end
            if W.Confirm("delprofile" .. i .. tostring(p.name), "Delete", now, 80) then
                Core.Defer("delete profile", function() Profiles.Delete(i) end)
            end
            ImGui.SameLine()
            ImGui.AlignTextToFramePadding()
            ImGui.Text(tostring(p.name))
            ImGui.SameLine()
            local on = CountOn(p)
            W.Dim(string.format("· %d toggle%s", on, on == 1 and "" or "s"))
            ImGui.PopID()
        end
    end
    ImGui.SetNextItemWidth(220)
    local pasted, edited = ImGui.InputTextWithHint("##profileimport", "Paste a shared profile here", importText, 16384)
    if edited and type(pasted) == "string" then importText = pasted end
    ImGui.SameLine()
    W.BeginDisabled(importText == "")
    if W.Button("Import##profile") then
        local text = importText
        Core.Defer("import profile", function() if Profiles.Import(text) then importText = "" end end)
    end
    W.EndDisabled()
    W.Help("Applying a profile switches every toggle to how it was saved, including off, and restores every slider. The first three profiles can be bound to hotkeys.")
end

return Profiles
