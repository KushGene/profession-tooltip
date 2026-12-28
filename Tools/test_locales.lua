-- Run from the repository root: luajit Tools/test_locales.lua
local keys = {
    "SECTION_RECIPE_COLORS", "OPT_SKILL_DIFFICULTY", "OPT_SKILL_DIFFICULTY_DESC",
    "OPT_UNLEARNED_DIFFICULTY", "OPT_UNLEARNED_DIFFICULTY_DESC",
    "SECTION_DISPLAY", "OPT_SHOW_LIST", "OPT_SHOW_LIST_DESC", "OPT_SHOW_UNKNOWN", "OPT_SHOW_UNKNOWN_DESC",
    "OPT_SHOW_FULL", "OPT_SHOW_FULL_DESC", "OPT_SHOW_OTHERS", "OPT_SHOW_OTHERS_DESC", "NEWS_OPTIONS", "MODE_ALWAYS", "MODE_NEVER",
    "HINT_HOLD", "HINT_FULL", "HINT_LIST", "HINT_UNKNOWN", "HINT_OTHERS",
    "OPT_UNOWNED_REQUIREMENTS", "OPT_UNOWNED_REQUIREMENTS_DESC",
    "MINIMAP_TOOLTIP_RIGHT", "RECIPES_TITLE", "RECIPES_FILTER", "RECIPES_LEARNABLE", "RECIPES_LEARNABLE_DESC",
    "RECIPES_SUMMARY", "RECIPES_SHOWN", "RECIPES_EMPTY", "OPT_RECIPE_SOURCE", "OPT_RECIPE_SOURCE_DESC",
    "SOURCE_TRAINER", "SOURCE_VENDOR", "SOURCE_OTHER", "SOURCE_AUTO", "SOURCE_ITEM", "SOURCE_LIMITED",
    "SOURCE_MORE_VENDORS", "SOURCE_UNKNOWN", "SOURCE_UNCERTAIN", "SOURCE_CREDIT",
    "SOURCE_WORLD_DROP", "RECIPES_CLICK_MAP", "SOURCE_WORLD_DROP_MANY", "RECIPES_CLICK_LINK",
    "RECIPES_RIGHTCLICK_LINK", "LINK_TITLE", "LINK_HINT", "SOURCE_DISCOUNT", "SOURCE_TRAINER_DISCOUNT",
    "OPT_DARKMOON", "OPT_DARKMOON_DESC", "DARKMOON_FAIRE", "DARKMOON_MIN_LEVEL", "OPT_SURNAME", "OPT_SURNAME_DESC",
    "DARKMOON_TURNIN", "DARKMOON_TICKET", "DARKMOON_TICKETS",
    "OPT_CRAFT_COST", "OPT_CRAFT_COST_DESC", "CRAFT_COST", "CRAFT_COST_MISSING", "NEW_BADGE",
    "OPT_RECIPE_VENDOR_PRICE", "OPT_RECIPE_VENDOR_PRICE_DESC", "RECIPE_AUCTION_PRICE", "RECIPE_VENDOR_PRICE",
    "OPT_RECIPE_SORT", "OPT_RECIPE_SORT_DESC", "SORT_SKILL", "SORT_PRICE",
    "OPT_ONLY_CRAFTABLE", "OPT_ONLY_CRAFTABLE_DESC",
    "OPT_BEST_RECIPE", "OPT_BEST_RECIPE_DESC",
    "MISSING_REAGENTS", "BEST_RECIPE_READY", "NONE_CRAFTABLE",
}
local files = { "deDE", "frFR", "esES", "ruRU", "ptBR", "koKR", "zhCN", "zhTW" }
-- Translations that are the same word as in English
local sameAsEnglish = { frFR = { DARKMOON_TICKET = true, DARKMOON_TICKETS = true } }
local checks = 0
for _, locale in ipairs({ "enUS", "enGB", "deDE", "frFR", "esES", "esMX", "ruRU", "ptBR", "ptPT", "koKR", "zhCN", "zhTW" }) do
    GetLocale = function() return locale end
    local ns = {}
    assert(loadfile("Locales/enUS.lua"))("Test", ns)
    local english = {}
    for _, key in ipairs(keys) do english[key] = ns.L[key] end
    for _, file in ipairs(files) do assert(loadfile("Locales/" .. file .. ".lua"))("Test", ns) end
    for _, key in ipairs(keys) do
        assert(type(ns.L[key]) == "string" and ns.L[key] ~= "" and ns.L[key] ~= key, locale .. ": missing " .. key)
        if locale ~= "enUS" and locale ~= "enGB" and not (sameAsEnglish[locale] and sameAsEnglish[locale][key]) then
            assert(ns.L[key] ~= english[key], locale .. ": English fallback for " .. key)
        end
        checks = checks + 1
    end
    -- Texts the code fills in must keep their placeholders in every language
    for key, count in pairs({ RECIPES_SUMMARY = 2, RECIPES_SHOWN = 1, SOURCE_MORE_VENDORS = 1, DARKMOON_MIN_LEVEL = 1, DARKMOON_TICKETS = 1, DARKMOON_TURNIN = 1, CRAFT_COST_MISSING = 1 }) do
        local _, found = ns.L[key]:gsub("%%d", "")
        assert(found == count and not ns.L[key]:find("%%%d%$"), locale .. ": placeholders of " .. key)
    end
    assert(select(2, ns.L.SOURCE_WORLD_DROP:gsub("%%s", "")) == 1, locale .. ": placeholder of SOURCE_WORLD_DROP")
    assert(select(2, ns.L.SOURCE_DISCOUNT:gsub("%%s", "")) == 1 and ns.L.SOURCE_DISCOUNT:find("%%d.*%%s"),
        locale .. ": placeholders of SOURCE_DISCOUNT (percent before faction)")
    assert(select(2, ns.L.SOURCE_TRAINER_DISCOUNT:gsub("%%s", "")) == 2, locale .. ": placeholders of SOURCE_TRAINER_DISCOUNT")
    assert(pcall(string.format, ns.L.SOURCE_DISCOUNT, 10, "X") and pcall(string.format, ns.L.SOURCE_TRAINER_DISCOUNT, "1", "X"),
        locale .. ": discount texts must format")
    assert(select(2, ns.L.DARKMOON_TURNIN:gsub("%%s", "")) == 1 and ns.L.DARKMOON_TURNIN:find("%%d.*%%s"),
        locale .. ": placeholders of DARKMOON_TURNIN (count before reward)")
    assert(ns.L.KEY_SHIFT ~= "KEY_SHIFT" and ns.L.KEY_CTRL ~= "KEY_CTRL" and ns.L.KEY_ALT ~= "KEY_ALT", locale .. ": key names")
    assert(select(2, ns.L.HINT_HOLD:gsub("%%s", "")) == 1 and pcall(string.format, ns.L.HINT_HOLD, "X"),
        locale .. ": placeholder of HINT_HOLD")
    assert(select(2, ns.L.NEWS_OPTIONS:gsub("%%s", "")) == 2 and pcall(string.format, ns.L.NEWS_OPTIONS, "1.6.0", "/pt"),
        locale .. ": placeholders of NEWS_OPTIONS")
    -- "→" (U+2192) is missing in the game fonts and shows as a box
    for key, text in pairs(ns.L) do
        assert(type(text) ~= "string" or not text:find("\226\134\146", 1, true), locale .. ": arrow in " .. tostring(key))
    end
    assert(ns.L.SOURCE_CREDIT:find("ForeverDB.net (https://foreverdb.net)", 1, true), locale .. ": source credit")
    assert(ns.L.SOURCE_DROP ~= "SOURCE_DROP" and ns.L.SOURCE_QUEST ~= "SOURCE_QUEST"
        and ns.L.SOURCE_REPUTATION ~= "SOURCE_REPUTATION" and ns.L.SOURCE_FAVOR ~= "SOURCE_FAVOR", locale .. ": source labels")
    assert(ns.L.SECTION_UNKNOWN ~= "SECTION_UNKNOWN", locale .. ": missing unlearned status")
    for _, key in ipairs({ "ALCHEMY", "BLACKSMITHING", "ENCHANTING", "ENGINEERING", "LEATHERWORKING", "TAILORING",
        "MINING", "HERBALISM", "SKINNING", "COOKING", "FIRST_AID", "FISHING" }) do
        local name = ns.L["PROFESSION_" .. key]
        assert(name ~= "PROFESSION_" .. key and name ~= "", locale .. ": missing profession name " .. key)
    end
    if locale ~= "enUS" and locale ~= "enGB" then
        assert(ns.L.PROFESSION_MINING ~= "Mining", locale .. ": profession names must be translated")
    end
end
print("Locale tests passed (12 locales, " .. checks .. " translated settings checked)")
