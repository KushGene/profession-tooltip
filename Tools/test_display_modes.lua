-- Run from the repository root: luajit Tools/test_display_modes.lua
-- Recipe list, unlearned recipes and other professions: always, while holding a key, or never
local events = {}
CreateFrame = function()
    return {
        RegisterEvent = function() end,
        SetScript = function(_, _, callback) events.dispatch = callback end,
    }
end
wipe = function(t) for key in pairs(t) do t[key] = nil end end
Enum = { TooltipDataType = { Item = 0 } }
local refreshes = 0
GameTooltip = {
    IsShown = function() return true end,
    IsTooltipType = function() return true end,
    RefreshData = function() refreshes = refreshes + 1 end,
}
ItemRefTooltip = { IsShown = function() return false end }
TooltipDataProcessor = { AddTooltipPostCall = function() end }
local held = {}
IsShiftKeyDown = function() return held.SHIFT or false end
IsControlKeyDown = function() return held.CTRL or false end
IsAltKeyDown = function() return held.ALT or false end
GetTime = function() return 0 end
GetLocale = function() return "enUS" end
C_Item = {}
C_Spell = { GetSpellName = function() end }

local checks = 0
local function check(value, message)
    assert(value, message)
    checks = checks + 1
end

local function Load(db)
    ProfessionTooltipDB, ProfessionTooltipCharDB = db, nil
    local ns = {}
    assert(loadfile("Core.lua"))("Test", ns)
    events.dispatch(nil, "ADDON_LOADED", "Test")
    return ns
end

local printed, delayed = {}, {}
local realPrint = print
print = function(text) printed[#printed + 1] = text end
C_Timer = { After = function(_, callback) delayed[#delayed + 1] = callback end }
local function Login()
    printed, delayed = {}, {}
    events.dispatch(nil, "PLAYER_LOGIN")
    for _, callback in ipairs(delayed) do callback() end
    return #printed
end

-- 1. Defaults and migration of the old checkboxes
local db = Load(nil).db
check(db.showList == "ALWAYS" and db.showUnknown == "ALWAYS" and db.showOthers == "NEVER" and db.showFull == "SHIFT", "defaults")
check(db.maxLinesPerProfession == 5, "new users start with short lists")
check(Load({ detailed = true, maxLinesPerProfession = 10 }).db.maxLinesPerProfession == 10, "existing users keep their limit")
db = Load({ detailed = true, unknownOnlyOnShift = false, onlyOwnProfessions = true }).db
check(db.showList == "ALWAYS" and db.showUnknown == "ALWAYS" and db.showOthers == "NEVER" and db.showFull == "SHIFT", "old defaults keep their look")
check(db.detailed == nil and db.unknownOnlyOnShift == nil and db.onlyOwnProfessions == nil, "old keys are removed")
db = Load({ detailed = false, unknownOnlyOnShift = true, onlyOwnProfessions = false }).db
check(db.showList == "NEVER" and db.showUnknown == "SHIFT" and db.showOthers == "ALWAYS", "changed checkboxes are taken over")
db.showList, db.showUnknown, db.showOthers = "ALT", "CTRL", "NEVER"
db = Load(db).db
check(db.showList == "ALT" and db.showUnknown == "CTRL" and db.showOthers == "NEVER", "new choices survive the next login")

-- 2. Import from CookingTooltip/AlchemyTooltip
StaticPopupDialogs = {}
C_AddOns = { IsAddOnLoaded = function(name) return name == "CookingTooltip" end, GetAddOnMetadata = function() return "1" end }
CookingTooltipSettings = { detailed = false, unknownOnlyOnShift = true, showSkillKnown = true }
local ns = Load(nil)
assert(loadfile("Locales/enUS.lua"))("Test", ns)
assert(loadfile("Legacy.lua"))("Test", ns)
check(ns.ImportLegacySettings(), "import runs")
check(ns.db.showList == "NEVER" and ns.db.showUnknown == "SHIFT" and ns.db.showSkillKnown == true, "import maps to the new settings")
check(ns.db.detailed == nil and ns.db.unknownOnlyOnShift == nil, "import writes no old keys")

-- 3. Tooltip. Own: Cooking (185, known "Stew", unlearned "Pie"); not learned: Alchemy (171)
ns = Load(nil)
assert(loadfile("Locales/enUS.lua"))("Test", ns)
assert(loadfile("Professions.lua"))("Test", ns)
assert(loadfile("Database.lua"))("Test", ns)
ns.char.professions = { [185] = { rank = 100, max = 150 } }
ns.char.scanned[185] = true
ns.IsSpellKnown = function() return false end
ns.GetProfessionName = function(id) return id == 185 and "Cooking" or "Alchemy" end
ns.RegisterRecipes(171, { [11] = { 50, "Potion", { 10, 1 }, 21 } })
ns.RegisterRecipes(185, {
    [1] = { 50, "Stew", { 10, 1 }, 22, 90, 110, 130 },
    [2] = { 60, "Pie", { 10, 1 }, 23, 90, 110, 130 },
})
ns.char.known[1] = 1
assert(loadfile("Tooltip.lua"))("Test", ns)

local function Text(...)
    held = {}
    for _, key in ipairs({ ... }) do held[key] = true end
    local lines = {}
    ns.AddTooltipLines({ AddLine = function(_, line) lines[#lines + 1] = line end }, 10)
    held = {}
    return table.concat(lines, "\n")
end
local function Has(text, ...)
    for _, part in ipairs({ ... }) do
        if not text:find(part, 1, true) then return false end
    end
    return true
end
local function Set(list, unknown, others)
    ns.SetOption("showList", list)
    ns.SetOption("showUnknown", unknown)
    ns.SetOption("showOthers", others)
end

-- Defaults: as before the update, no key but Shift does anything
local text = Text()
check(Has(text, "Stew", "Pie", "Also used by:") and not Has(text, "Potion") and not Has(text, "Hold"), "default: " .. text)
check(Text("CTRL") == text and Text("ALT") == text and Text("SHIFT") == text, "new keys are opt-in")

-- Other professions on Ctrl follow after the own ones
Set("ALWAYS", "ALWAYS", "CTRL")
text = Text()
check(Has(text, "Stew", "Pie", "Also used by:", "Hold [Ctrl]: other professions") and not Has(text, "Potion"), "others on Ctrl: " .. text)
text = Text("CTRL")
check(Has(text, "Stew", "Potion") and not Has(text, "Also used by:") and not Has(text, "Hold"), "Ctrl: " .. text)
check(text:find("Cooking", 1, true) < text:find("Alchemy", 1, true), "own professions come first")
check(not Has(Text("ALT"), "Potion") and not Has(Text("SHIFT"), "Potion"), "other keys do not show other professions")

-- First request: Shift = recipes, Ctrl = other professions, both = everything
Set("SHIFT", "ALWAYS", "CTRL")
text = Text()
check(Has(text, "Cooking", "Hold [Shift]: recipe list", "[Ctrl]: other professions") and not Has(text, "Stew"), "professions only: " .. text)
check(Has(Text("SHIFT"), "Stew", "Pie") and not Has(Text("SHIFT"), "Potion"), "Shift: recipes")
text = Text("CTRL")
check(Has(text, "Cooking", "Alchemy") and not Has(text, "Stew") and not Has(text, "Potion"), "Ctrl: professions without recipes")
check(Has(Text("SHIFT", "CTRL"), "Stew", "Pie", "Potion"), "Shift+Ctrl: everything")

-- Second request: Ctrl = recipes, Ctrl+Shift = also unlearned
Set("CTRL", "SHIFT", "NEVER")
text = Text()
check(not Has(text, "Stew") and Has(text, "Cooking", "[Ctrl]: recipe list") and not Has(text, "Shift"), "tier 1: " .. text)
text = Text("CTRL")
check(Has(text, "Stew", "1 recipe(s) not known", "[Shift]: unknown recipes") and not Has(text, "Pie"), "tier 2: " .. text)
check(Has(Text("CTRL", "SHIFT"), "Stew", "Pie") and not Has(Text("CTRL", "SHIFT"), "Potion"), "tier 3")

-- Unlearned on a key: professions requested by key still list theirs, permanent ones follow the setting
Set("ALWAYS", "SHIFT", "CTRL")
text = Text("CTRL")
check(Has(text, "Potion") and not Has(text, "Pie"), "requested professions list their recipes: " .. text)
Set("ALWAYS", "SHIFT", "ALWAYS")
check(not Has(Text(), "Potion") and Has(Text("SHIFT"), "Potion"), "permanent other professions follow the unlearned setting")

-- One key for several things, Never, deselected professions, hints off
Set("ALT", "ALT", "ALT")
check(Has(Text(), "Hold [Alt]: recipe list, other professions"), "shared key is listed once")
check(Has(Text("ALT"), "Stew", "Pie", "Potion"), "shared key shows everything")
Set("NEVER", "ALWAYS", "NEVER")
text = Text("SHIFT", "CTRL", "ALT")
check(Has(text, "Cooking", "Also used by:") and not Has(text, "Stew") and not Has(text, "Hold"), "never: " .. text)
Set("ALWAYS", "ALWAYS", "CTRL")
ns.SetProfessionEnabled(171, false)
text = Text("CTRL")
check(not Has(text, "Alchemy") and not Has(Text(), "Hold"), "deselected professions stay hidden, without a hint")
ns.SetProfessionEnabled(171, true)
ns.SetOption("showHints", false)
check(not Has(Text(), "Hold"), "hints can be turned off")
ns.SetOption("showHints", true)

-- Shift still lifts the line limit; the hint names it once
ns.SetOption("maxLinesPerProfession", 1)
check(Has(Text(), "1 more recipe(s)", "[Shift]: full list  •  [Ctrl]: other professions"), "limit hint: " .. Text())
check(Has(Text("SHIFT"), "Stew", "Pie") and not Has(Text("SHIFT"), "full list"), "Shift lifts the limit")

-- The key for the full list can be changed
ns.SetOption("showFull", "ALT")
check(Has(Text(), "[Alt]: full list") and not Has(Text("SHIFT"), "Pie") and Has(Text("ALT"), "Stew", "Pie"), "full list on Alt")
ns.SetOption("hideTrivialKnownOnShift", true)
ns.SetOption("maxLinesPerProfession", 10)
local realDifficulty = ns.GetKnownDifficulty
ns.GetKnownDifficulty = function(spellID) return spellID == 1 and 3 or spellID == 2 and 1 or nil end -- Stew gray, Pie yellow
ns.Fire("DATA_CHANGED")
check(Has(Text("SHIFT"), "1 gray known") and not Has(Text("SHIFT"), "Stew") and Has(Text("ALT"), "Stew"), "gray recipes use the same key")
ns.GetKnownDifficulty = realDifficulty
ns.SetOption("showFull", "SHIFT")

-- 4. Long lists: the full list stays on the screen, useful recipes come first
local many = {}
for i = 1, 100 do many[1000 + i] = { 100 + i, "Long" .. i, { 12, 1 }, 0, 120 + i, 130 + i, 140 + i } end
many[1201] = { 0, "NoSkill", { 12, 1 }, 0 }
many[1202] = { 10, "Outgrown", { 12, 1 }, 0, 20, 30, 40 }
ns.RegisterRecipes(185, many)
ns.InvalidateIndex()
ns.SetOption("maxLinesPerProfession", 5)
local function LongText(...)
    held = {}
    for _, key in ipairs({ ... }) do held[key] = true end
    local lines = {}
    ns.AddTooltipLines({ AddLine = function(_, line) lines[#lines + 1] = line end }, 12)
    held = {}
    return table.concat(lines, "\n"), #lines
end
local count
text, count = LongText()
check(Has(text, "Long1|r", "Long5|r", "97 more", "[Shift]: full list") and count <= 10, "short list: " .. text)
check(not Has(text, "NoSkill") and not Has(text, "Outgrown"), "outgrown and unknown skills do not fill the short list")
text, count = LongText("SHIFT")
check(count <= 45 and Has(text, "Long30|r", "more recipe(s)") and not Has(text, "full list"), "full list fits on the screen: " .. count)
ns.SetOption("maxLinesPerProfession", 0)
text, count = LongText()
check(count <= 45 and not Has(text, "full list"), "limit 'All' has no hint for a key that adds nothing")
ns.SetOption("maxLinesPerProfession", 10)

-- 5. Only keys in use rebuild open tooltips
local function Press(key)
    refreshes = 0
    events.dispatch(nil, "MODIFIER_STATE_CHANGED", key, 1)
    return refreshes
end
Set("ALWAYS", "ALWAYS", "CTRL")
check(Press("LSHIFT") == 1 and Press("RSHIFT") == 1 and Press("LCTRL") == 1 and Press("RCTRL") == 1, "Shift and Ctrl refresh")
check(Press("LALT") == 0, "unused Alt does not refresh")
Set("ALWAYS", "ALWAYS", "ALT")
check(Press("RALT") == 1 and Press("LCTRL") == 0, "refresh follows the settings")
ns.SetOption("showFull", "CTRL")
check(Press("LSHIFT") == 0 and Press("LCTRL") == 1, "Shift is free once the full list uses another key")

-- 6. Chat message: once after an update, never on a fresh install
local function LoadWithTexts(saved)
    local loaded = Load(saved)
    assert(loadfile("Locales/enUS.lua"))("Test", loaded)
    return loaded
end
LoadWithTexts(nil)
check(Login() == 0, "fresh install: no message")
local updated = LoadWithTexts({ detailed = true })
updated.version = "1.6.0"
check(Login() == 1 and Has(printed[1], "Profession Tooltip", "1.6.0", "/pt"), "update: one message")
check(Login() == 0, "only once per session")
LoadWithTexts(updated.db)
check(Login() == 0, "not again at the next login")

realPrint("Display mode tests passed (" .. checks .. " checks)")
