-- Legacy.lua
-- Migration from CookingTooltip/AlchemyTooltip: take over settings, disable the old addons.
local _, ns = ...
local L = ns.L

-- Addon name -> global settings table
local LEGACY_ADDONS = {
    { name = "CookingTooltip", settings = "CookingTooltipSettings" },
    { name = "AlchemyTooltip", settings = "AlchemyTooltipSettings" },
}

-- Old setting -> new setting
local SETTING_MAP = {
    showSkillUnknown = "showSkill",
    showSkillKnown = "showSkillKnown",
    hideTrivialKnownOnShift = "hideTrivialKnownOnShift",
}

-- Old checkbox -> { new setting, value if checked, value if unchecked }
local MODE_MAP = {
    detailed = { "showList", "ALWAYS", "NEVER" },
    unknownOnlyOnShift = { "showUnknown", "SHIFT", "ALWAYS" },
}

-- Names of the old addons that are currently loaded
function ns.GetLoadedLegacyAddons()
    local loaded = {}
    for _, legacy in ipairs(LEGACY_ADDONS) do
        if C_AddOns.IsAddOnLoaded(legacy.name) then
            loaded[#loaded + 1] = legacy.name
        end
    end
    return loaded
end

-- Takes over the settings of the first loaded old addon. Returns: true on success
function ns.ImportLegacySettings()
    for _, legacy in ipairs(LEGACY_ADDONS) do
        local old = _G[legacy.settings]
        if C_AddOns.IsAddOnLoaded(legacy.name) and type(old) == "table" then
            for oldKey, newKey in pairs(SETTING_MAP) do
                if old[oldKey] ~= nil then
                    ns.db[newKey] = old[oldKey] and true or false
                end
            end
            for oldKey, mode in pairs(MODE_MAP) do
                if old[oldKey] ~= nil then
                    ns.db[mode[1]] = old[oldKey] and mode[2] or mode[3]
                end
            end
            ns.Fire("SETTINGS_CHANGED")
            return true
        end
    end
    return false
end

function ns.DisableLegacyAddons()
    for _, name in ipairs(ns.GetLoadedLegacyAddons()) do
        C_AddOns.DisableAddOn(name)
    end
    ReloadUI()
end

StaticPopupDialogs["PROFESSIONTOOLTIP_LEGACY"] = {
    text = L["LEGACY_FOUND"],
    button1 = L["LEGACY_IMPORT_AND_DISABLE"],
    button2 = L["LEGACY_LATER"],
    OnAccept = function()
        ns.ImportLegacySettings()
        ns.DisableLegacyAddons()
    end,
    timeout = 0,
    whileDead = true,
    hideOnEscape = true,
    preferredIndex = 3,
}

ns.RegisterEvent("PLAYER_LOGIN", function()
    if not ns.db.legacyCheck then return end
    local loaded = ns.GetLoadedLegacyAddons()
    if #loaded > 0 then
        StaticPopup_Show("PROFESSIONTOOLTIP_LEGACY", table.concat(loaded, ", "))
    end
end)
