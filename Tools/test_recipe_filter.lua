-- Recipe sorting by price, craftable-only filter, and best-recipe mode.
-- Run from the repository root: luajit Tools/test_recipe_filter.lua
local events = {}
CreateFrame = function()
    return {
        RegisterEvent = function() end,
        SetScript = function(_, _, callback) events.dispatch = callback end,
    }
end
wipe = function(t) for key in pairs(t) do t[key] = nil end end
Enum = { TooltipDataType = { Item = 0 } }
GameTooltip = { IsShown = function() return false end }
ItemRefTooltip = { IsShown = function() return false end }
TooltipDataProcessor = { AddTooltipPostCall = function() end }
local held = {}
IsShiftKeyDown = function() return held.SHIFT or false end
IsControlKeyDown = function() return held.CTRL or false end
IsAltKeyDown = function() return held.ALT or false end
local now = 0
GetTime = function() return now end
GetLocale = function() return "enUS" end
GetMoneyString = function(copper) return copper .. "c" end

local counts = {}
local itemNames = {
    [10] = "Herb A",
    [11] = "Herb B",
    [12] = "Unknown Herb",
    [3371] = "Empty Vial",
}
C_Item = {
    GetItemCount = function(itemID) return counts[itemID] or 0 end,
    GetItemNameByID = function(itemID) return itemNames[itemID] or ("Item " .. itemID) end,
    RequestLoadItemDataByID = function() end,
}
C_Spell = { GetSpellName = function() end }
C_Timer = { After = function(_, callback) callback() end }

local checks = 0
local function check(value, message)
    assert(value, message)
    checks = checks + 1
end
local function has(text, ...)
    for _, part in ipairs({ ... }) do
        if not text:find(part, 1, true) then return false end
    end
    return true
end
local function pos(text, part)
    return text:find(part, 1, true)
end

ProfessionTooltipDB, ProfessionTooltipCharDB = nil, nil
local ns = {}
assert(loadfile("Core.lua"))("Test", ns)
events.dispatch(nil, "ADDON_LOADED", "Test")

check(ns.db.recipeSort == "skill", "default recipeSort is skill")
check(ns.db.onlyCraftable == false, "default onlyCraftable is false")
check(ns.db.bestRecipeOnly == false, "default bestRecipeOnly is false")
check(ns.NEW_OPTIONS.recipeSort and ns.NEW_OPTIONS.onlyCraftable and ns.NEW_OPTIONS.bestRecipeOnly, "new options registered")

assert(loadfile("Locales/enUS.lua"))("Test", ns)
assert(loadfile("Professions.lua"))("Test", ns)
assert(loadfile("Database.lua"))("Test", ns)
assert(loadfile("Data/VendorPrices.lua"))("Test", ns)

ns.char.professions = { [171] = { rank = 150, max = 225 } }
ns.char.scanned[171] = true
ns.IsSpellKnown = function() return false end
ns.GetProfessionName = function() return "Alchemy" end

-- Reagent 10 used by:
-- Known:
--   1: LowSkillCheap   (skill 10,  orange/yellow diff=1, created 101, needs 10x1 + 11x2)
--   2: HighSkillMid    (skill 100, orange/yellow diff=1, created 102, needs 10x1 + 3371x1)
--   3: MidSkillPricy   (skill 50,  orange/yellow diff=1, created 103, needs 10x2 + 11x3)
--   4: GrayMostValuable(skill 20,  gray diff=3,          created 104, needs 10x1 + 11x1 + 12x2)
--   5: UnpricedKnown   (skill 120, orange/yellow diff=1, created 105, needs 10x1)
-- Unknown:
--   11: UnkCheap       (skill 60,  created 111, needs 10x1)
--   12: UnkExpensive   (skill 80,  created 112, needs 10x1 + 11x1)
--   13: UnkUnpriced    (skill 90,  created 113, needs 10x1)
ns.RegisterRecipes(171, {
    [1] = { 10,  "LowSkillCheap",    { 10, 1, 11, 2 },       101, 20, 40, 60 },
    [2] = { 100, "HighSkillMid",     { 10, 1, 3371, 1 },     102, 120, 140, 160 },
    [3] = { 50,  "MidSkillPricy",    { 10, 2, 11, 3 },       103, 120, 140, 160 },
    [4] = { 20,  "GrayMostValuable", { 10, 1, 11, 1, 12, 2 },104, 30, 50, 70 },
    [5] = { 120, "UnpricedKnown",    { 10, 1 },              105, 130, 160, 190 },
    [11] = { 60, "UnkCheap",         { 10, 1 },              111, 120, 140, 160 },
    [12] = { 80, "UnkExpensive",     { 10, 1, 11, 1 },       112, 120, 140, 160 },
    [13] = { 90, "UnkUnpriced",      { 10, 1 },              113, 120, 140, 160 },
})
ns.char.known[1] = 1
ns.char.known[2] = 1
ns.char.known[3] = 1
ns.char.known[4] = 3
ns.char.known[5] = 1

-- Separate reagent 20 for unknown-only fallback tests
ns.RegisterRecipes(171, {
    [21] = { 60, "OnlyUnkCheap",     { 20, 1 },              121, 120, 140, 160 },
    [22] = { 40, "OnlyUnkBest",      { 20, 1, 11, 2 },       122, 120, 140, 160 },
})
-- Separate reagent 30 for known tie-breaker & single-recipe tests
ns.RegisterRecipes(171, {
    [31] = { 50, "TieMoreMissing",   { 30, 1, 11, 3 },       131, 120, 140, 160 },
    [32] = { 40, "TieLessMissing",   { 30, 1, 11, 1 },       132, 120, 140, 160 },
})
ns.char.known[31] = 1
ns.char.known[32] = 1

assert(loadfile("Tooltip.lua"))("Test", ns)

local ahPrices = {
    [101] = 100,
    [102] = 300,
    [103] = 500,
    [104] = 900,
    [111] = 150,
    [112] = 600,
    [121] = 100,
    [122] = 800,
    [131] = 400,
    [132] = 400,
    [11] = 50,
    [3371] = 500, -- vendor price is 4c -> min(500, 4) = 4c
}

local function Text(itemID, ...)
    held = {}
    for _, key in ipairs({ ... }) do held[key] = true end
    local lines = {}
    ns.AddTooltipLines({ AddLine = function(_, line) lines[#lines + 1] = line end }, itemID)
    held = {}
    return table.concat(lines, "\n")
end

-- 1. Without Auctionator, recipeSort = "price" gracefully falls back to skill sort
Auctionator = nil
ns.SetOption("recipeSort", "price")
ns.SetOption("maxLinesPerProfession", 0)
ns.SetOption("hideTrivialKnownOnShift", false)
local t = Text(10)
check(pos(t, "UnpricedKnown") < pos(t, "HighSkillMid") and pos(t, "HighSkillMid") < pos(t, "MidSkillPricy"),
    "without Auctionator falls back to skill order: " .. t)

-- Enable Auctionator mock
Auctionator = {
    API = {
        v1 = {
            GetAuctionPriceByItemID = function(_, itemID) return ahPrices[itemID] end,
        },
    },
}
ns.Fire("DATA_CHANGED")

-- 2. recipeSort = "price": priced before unpriced, highest price first (known & unknown)
t = Text(10)
check(pos(t, "GrayMostValuable") < pos(t, "MidSkillPricy")
    and pos(t, "MidSkillPricy") < pos(t, "HighSkillMid")
    and pos(t, "HighSkillMid") < pos(t, "LowSkillCheap")
    and pos(t, "LowSkillCheap") < pos(t, "UnpricedKnown"),
    "known sorted by highest price, unpriced last: " .. t)
check(pos(t, "UnkExpensive") < pos(t, "UnkCheap") and pos(t, "UnkCheap") < pos(t, "UnkUnpriced"),
    "unknown sorted by highest price, unpriced last: " .. t)

-- Tie-breaking on skill when prices are equal (or both unpriced)
ns.SetOption("recipeSort", "skill")
t = Text(10)
check(pos(t, "UnpricedKnown") < pos(t, "HighSkillMid") and pos(t, "MidSkillPricy") < pos(t, "LowSkillCheap"),
    "skill sort restored: " .. t)

-- 3. onlyCraftable = true: filters using C_Item.GetItemCount, sets overflow & Shift hint
ns.SetOption("onlyCraftable", true)
counts = { [10] = 0 }
t = Text(10)
check(has(t, "No recipe craftable with your materials", "Hold [Shift]: full list"),
    "none craftable shows message and Shift hint: " .. t)

-- Shift reveals all recipes even when none are craftable
t = Text(10, "SHIFT")
check(has(t, "HighSkillMid", "LowSkillCheap", "UnkExpensive") and not has(t, "No recipe craftable"),
    "Shift overrides onlyCraftable: " .. t)

-- Add mats for HighSkillMid (10x1, 3371x1), UnpricedKnown (10x1), UnkCheap (10x1), UnkUnpriced (10x1)
-- Also verify BAG_UPDATE_DELAYED clears the cache immediately
counts = { [10] = 1, [3371] = 1 }
events.dispatch(nil, "BAG_UPDATE_DELAYED")
t = Text(10)
check(has(t, "HighSkillMid", "UnpricedKnown", "UnkCheap", "UnkUnpriced"),
    "craftable recipes shown after bag update: " .. t)
check(not has(t, "LowSkillCheap", "MidSkillPricy", "GrayMostValuable", "UnkExpensive"),
    "uncraftable recipes hidden: " .. t)
check(has(t, "4 more recipe(s)", "Hold [Shift]: full list"),
    "hidden uncraftable count and Shift hint even with limit=All: " .. t)

-- 4. Combined onlyCraftable + recipeSort = "price"
ns.SetOption("recipeSort", "price")
counts = { [10] = 2, [11] = 3, [3371] = 1 }
events.dispatch(nil, "BAG_UPDATE_DELAYED")
t = Text(10)
check(pos(t, "MidSkillPricy") < pos(t, "HighSkillMid")
    and pos(t, "HighSkillMid") < pos(t, "LowSkillCheap")
    and pos(t, "LowSkillCheap") < pos(t, "UnpricedKnown"),
    "combined craftable + price sort: " .. t)
check(not has(t, "GrayMostValuable"), "gray recipe still uncraftable without Herb 12: " .. t)
check(has(t, "UnkExpensive") and pos(t, "UnkExpensive") < pos(t, "UnkCheap"),
    "combined craftable + price sort for unknown: " .. t)

-- 5. bestRecipeOnly = true: picks highest-priced known (including gray), shows AH price without showRecipeValue
ns.SetOption("onlyCraftable", false)
ns.SetOption("bestRecipeOnly", true)
ns.SetOption("showRecipeValue", false)
ns.SetOption("hideTrivialKnownOnShift", true)
counts = { [10] = 1, [11] = 0, [12] = 0 } -- missing 1x Herb B (50c) and 2x Unknown Herb (no price)
events.dispatch(nil, "BAG_UPDATE_DELAYED")
t = Text(10)
check(has(t, "GrayMostValuable", "900c") and not has(t, "MidSkillPricy", "HighSkillMid"),
    "best recipe picks highest-priced known including gray and shows AH price: " .. t)
check(has(t, "Missing:", "1× Herb B", "2× Unknown Herb", "|cff888888(|r~50c|cff888888)|r"),
    "missing reagents with partial AH cost (~): " .. t)
check(has(t, "7 more recipe(s)", "Hold [Shift]: full list"),
    "best recipe shows overflow count and Shift hint: " .. t)

-- With showRecipeValue = true, price must not be duplicated
ns.SetOption("showRecipeValue", true)
t = Text(10)
local _, priceHits = t:gsub("900c", "")
check(priceHits == 1, "AH price shown only once when showRecipeValue is also on: " .. t)
ns.SetOption("showRecipeValue", false)

-- When all reagents of best recipe are available, shows BEST_RECIPE_READY
counts = { [10] = 1, [11] = 1, [12] = 2 }
events.dispatch(nil, "BAG_UPDATE_DELAYED")
t = Text(10)
check(has(t, "GrayMostValuable", "All materials available") and not has(t, "Missing:"),
    "best recipe ready message: " .. t)

-- Shift expands best recipe mode to full list
t = Text(10, "SHIFT")
check(has(t, "MidSkillPricy", "HighSkillMid", "LowSkillCheap", "GrayMostValuable"),
    "Shift expands best recipe mode: " .. t)

-- bestRecipeOnly + onlyCraftable: skips uncraftable GrayMostValuable, picks craftable MidSkillPricy
ns.SetOption("onlyCraftable", true)
counts = { [10] = 2, [11] = 3, [3371] = 1 }
events.dispatch(nil, "BAG_UPDATE_DELAYED")
t = Text(10)
check(has(t, "MidSkillPricy", "500c", "All materials available") and not has(t, "GrayMostValuable"),
    "bestRecipeOnly + onlyCraftable picks best craftable known: " .. t)

-- bestRecipeOnly + onlyCraftable when nothing is craftable
counts = { [10] = 0 }
events.dispatch(nil, "BAG_UPDATE_DELAYED")
t = Text(10)
check(has(t, "No recipe craftable with your materials", "Hold [Shift]: full list"),
    "bestRecipeOnly + onlyCraftable none craftable: " .. t)

-- bestRecipeOnly falls back to best unknown when no known exists
ns.SetOption("onlyCraftable", false)
counts = { [20] = 1, [11] = 0 }
events.dispatch(nil, "BAG_UPDATE_DELAYED")
t = Text(20)
check(has(t, "OnlyUnkBest", "800c", "Missing:", "2× Herb B", "|cff888888(|r100c|cff888888)|r", "1 more recipe(s)", "Hold [Shift]: full list"),
    "bestRecipeOnly unknown fallback with full AH cost: " .. t)

-- bestRecipeOnly tie-breaking: fewer total missing units wins when prices tie
counts = { [30] = 1, [11] = 0 }
events.dispatch(nil, "BAG_UPDATE_DELAYED")
t = Text(30)
check(has(t, "TieLessMissing", "400c", "1× Herb B", "|cff888888(|r50c|cff888888)|r") and not has(t, "TieMoreMissing"),
    "fewer missing units breaks AH price ties: " .. t)

-- bestRecipeOnly when Auctionator is unavailable: still picks best by missing count and omits AH price
Auctionator = nil
ns.Fire("DATA_CHANGED")
t = Text(30)
check(has(t, "TieLessMissing", "Missing:", "1× Herb B") and not has(t, "400c", "50c"),
    "bestRecipeOnly works cleanly without Auctionator: " .. t)

-- Vendor price is used for missing reagent cost when cheaper than AH
Auctionator = {
    API = {
        v1 = {
            GetAuctionPriceByItemID = function(_, itemID) return ahPrices[itemID] end,
        },
    },
}
ns.RegisterRecipes(171, {
    [41] = { 50, "VialRecipe", { 40, 1, 3371, 2 }, 141, 120, 140, 160 },
})
ns.InvalidateIndex()
ns.char.known[41] = 1
ahPrices[141] = 250
counts = { [40] = 1, [3371] = 0 }
ns.Fire("DATA_CHANGED")
t = Text(40)
check(has(t, "VialRecipe", "250c", "2× Empty Vial", "|cff888888(|r8c|cff888888)|r"),
    "vendor price min(ah, vendor) used for missing reagent cost (2*4c = 8c): " .. t)

print("Recipe filter tests passed (" .. checks .. " checks)")
