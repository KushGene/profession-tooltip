-- Recipe auction vs. vendor price comparison and profession skill-cap books.
-- Run from the repository root: luajit Tools/test_recipe_prices_and_books.lua
wipe = function(t) for key in pairs(t) do t[key] = nil end end
tinsert = table.insert
Enum = { TooltipDataType = { Item = 0 } }
local postCall
TooltipDataProcessor = { AddTooltipPostCall = function(_, callback) postCall = callback end }
IsShiftKeyDown = function() return false end
local now = 100
GetTime = function() return now end
GetLocale = function() return "enUS" end
GetMoneyString = function(copper) return copper .. "c" end

local itemNames = {
    [16072] = "Expert Cookbook",
    [16083] = "Expert Fishing - The Bass and You",
    [16084] = "Expert First Aid - Under Wraps",
    [13476] = "Recipe: Mighty Rage Potion",
    [13501] = "Recipe: Major Mana Potion",
}
C_Item = {
    GetItemNameByID = function(itemID) return itemNames[itemID] end,
    GetItemIconByID = function() return 133784 end,
    GetItemInfoInstant = function() return nil end,
    RequestLoadItemDataByID = function() end,
}
C_Spell = { GetSpellName = function(spellID) return nil end }
C_Timer = { After = function(_, callback) callback() end }
UISpecialFrames = {}
StaticPopupDialogs = {}
SlashCmdList = {}

local side = "Alliance"
UnitFactionGroup = function() return side end
local reactions = {}
C_Reputation = {
    GetFactionDataByID = function(factionID)
        return reactions[factionID] and { name = "Faction " .. factionID, reaction = reactions[factionID] } or nil
    end,
}
C_Map = { GetMapInfo = function(id) return { name = "Zone " .. id } end }

local methods = {}
local function widget(kind, name)
    return setmetatable({ kind = kind, name = name, scripts = {}, shown = true, enabled = true, lines = {}, value = 0 }, {
        __index = function(_, method) return methods[method] or function() end end,
    })
end
function methods:SetScript(name, callback) self.scripts[name] = callback end
function methods:SetText(text) self.text = text end
function methods:GetText() return self.text end
function methods:SetShown(shown)
    local wasShown = self.shown
    self.shown = shown and true or false
    if self.shown and not wasShown and self.scripts.OnShow then self.scripts.OnShow(self) end
end
function methods:Show() self:SetShown(true) end
function methods:Hide() self:SetShown(false) end
function methods:IsShown() return self.shown end
function methods:SetChecked(checked) self.checked = checked and true or false end
function methods:GetChecked() return self.checked end
function methods:SetMinMaxValues(low, high) self.min, self.max = low, high end
function methods:SetValue(value)
    self.value = value
    if self.scripts.OnValueChanged then self.scripts.OnValueChanged(self, value) end
end
function methods:GetStringHeight() return 12 end
function methods:GetStringWidth() return 40 end
function methods:GetWidth() return 60 end
function methods:CreateFontString() return widget("FontString") end
function methods:CreateTexture() return widget("Texture") end
function methods:GetHighlightTexture() return widget("Texture") end
function methods:GetThumbTexture() return widget("Texture") end
function methods:AddLine(text) self.lines[#self.lines + 1] = text end
function methods:SetOwner() self.lines = {} end
function methods:SetItemByID(itemID) self.item = itemID end
function methods:SetSpellByID(spellID) self.spell = spellID end

local frames = {}
CreateFrame = function(kind, name)
    local frame = widget(kind, name)
    frames[#frames + 1] = frame
    return frame
end
UIParent = widget("Frame")
GameTooltip, ItemRefTooltip = widget("GameTooltip"), widget("GameTooltip")

local checks = 0
local function check(value, message)
    assert(value, message)
    checks = checks + 1
end
local function contains(text, part) return text:find(part, 1, true) ~= nil end

-- Boot addon modules cleanly
ProfessionTooltipDB = nil
ProfessionTooltipCharDB = nil
local ns = {}
assert(loadfile("Core.lua"))("Test", ns)
local dispatch
for _, frame in ipairs(frames) do
    if frame.scripts.OnEvent then dispatch = frame.scripts.OnEvent end
end
dispatch(nil, "ADDON_LOADED", "Test")

local ranks = {
    [129] = { 130, 150 }, -- First Aid 130/150 (can learn Expert book)
    [185] = { 210, 225 }, -- Cooking 210/225 (already Expert)
    [356] = { 50, 150 },  -- Fishing 50/150 (skill too low for Expert book)
    [171] = { 300, 300 }, -- Alchemy 300/300
}
ns.Professions = {
    { id = 171, key = "ALCHEMY", icon = "Alchemy", order = 1 },
    { id = 185, key = "COOKING", icon = "Cooking", order = 2 },
    { id = 129, key = "FIRST_AID", icon = "FirstAid", order = 3 },
    { id = 356, key = "FISHING", icon = "Fishing", order = 4 },
}
local profById = {}
for _, p in ipairs(ns.Professions) do profById[p.id] = p end
ns.GetProfession = function(id) return profById[id] end
ns.GetProfessionRank = function(id) if ranks[id] then return ranks[id][1], ranks[id][2] end end
ns.HasProfession = function(id) return ranks[id] ~= nil end
ns.GetProfessionName = function(id) return profById[id] and profById[id].key or "?" end
ns.IsProfessionShown = function() return true end
ns.IsSpellKnown = function() return false end
ns.GetAltsKnowing = function() end
ns.GetAltsAbleToLearn = function() end

assert(loadfile("Locales/enUS.lua"))("Test", ns)
assert(loadfile("Database.lua"))("Test", ns)
assert(loadfile("Sources.lua"))("Test", ns)
assert(loadfile("Data/RecipeSources.lua"))("Test", ns)
assert(loadfile("Data/SkillBooks.lua"))("Test", ns)
assert(loadfile("Data/FirstAid.lua"))("Test", ns)
assert(loadfile("Data/Fishing.lua"))("Test", ns)
assert(loadfile("Data/Cooking.lua"))("Test", ns)
assert(loadfile("Data/Alchemy.lua"))("Test", ns)
assert(loadfile("Data/RecipeItems.lua"))("Test", ns)
assert(loadfile("Tooltip.lua"))("Test", ns)
local L = ns.L

-- ----------------------------------------------------------------------------
-- 1. GetRecipeVendorPrice: faction filter, reputation discount, limited tie-break
-- ----------------------------------------------------------------------------
ns.RegisterRecipeSources({
    [90001] = "i99001|v9101:5000:1,9102:5000:0,9103:3000:0",
    [90002] = "i99002|dn40:1.0",
    [90003] = "i99003|v9101:25:0",
})
ns.RegisterSourceNPCs({
    [9101] = "Ally Limited|1453|10|10|A|1|72",
    [9102] = "Ally Unlimited|1453|20|20|A|1|72",
    [9103] = "Horde Cheap|1454|30|30|H|1|76",
})
ns.RegisterRecipes(171, {
    [90001] = { 200, "Test Vendor Recipe", { 2447, 1 }, 0 },
    [90002] = { 200, "Test Drop Recipe", { 2447, 1 }, 0 },
    [90003] = { 200, "Test Rounded Recipe", { 2447, 1 }, 0 },
})
ns.RegisterRecipeItems({ [99001] = 90001, [99002] = 90002, [99003] = 90003 })

local price, limited = ns.GetRecipeVendorPrice(90001)
check(price == 5000 and limited == false, "Alliance picks non-limited 5000c over limited 5000c and ignores Horde 3000c")

reactions[72] = 6 -- Honored: 10% discount -> 4500c; 25 * 0.9 = 22.5 -> math.ceil -> 23c
price, limited = ns.GetRecipeVendorPrice(90001)
check(price == 4500 and limited == false, "Honored discount applied to vendor price: " .. tostring(price))
check(ns.GetRecipeVendorPrice(90003) == 23, "vendor discount rounds up to whole copper (22.5 -> 23)")
check(ns.GetRecipeVendorPrice(90002) == nil, "drop-only recipe has nil vendor price")

-- ----------------------------------------------------------------------------
-- 2. Tooltip AH vs. Vendor price comparison (with & without showRecipeItemInfo)
-- ----------------------------------------------------------------------------
local ahPrices = {
    [99001] = 12000,
    [99002] = 8000,
    [16084] = 25000,
}
Auctionator = {
    API = {
        v1 = {
            GetAuctionPriceByItemID = function(_, itemID) return ahPrices[itemID] end,
        },
    },
}

local function itemTooltipText(itemID)
    GameTooltip.lines = {}
    postCall(GameTooltip, { id = itemID })
    return table.concat(GameTooltip.lines, "\n")
end

check(ns.db.showRecipeVendorPrice == false, "showRecipeVendorPrice defaults to false")
check(not contains(itemTooltipText(99001), L["RECIPE_VENDOR_PRICE"]), "vendor price hidden when option is off")

-- Option enabled, showRecipeItemInfo OFF -> still shows AH + Vendor comparison
ns.SetOption("showRecipeVendorPrice", true)
local txt = itemTooltipText(99001)
local ahPos = txt:find(L["RECIPE_AUCTION_PRICE"] .. "|r 12000c", 1, true)
local vPos = txt:find(L["RECIPE_VENDOR_PRICE"] .. "|r 4500c", 1, true)
check(ahPos and vPos and ahPos < vPos, "AH price appears above vendor price without showRecipeItemInfo: " .. txt)
check(not contains(itemTooltipText(99002), L["RECIPE_AUCTION_PRICE"]), "drop-only recipe does not show AH/Vendor comparison")

-- Option enabled, showRecipeItemInfo ON -> indented under recipe item status
ns.SetOption("showRecipeItemInfo", true)
txt = itemTooltipText(99001)
check(contains(txt, L["RECIPE_LEARNABLE"]) and contains(txt, "   |cff888888" .. L["RECIPE_AUCTION_PRICE"] .. "|r 12000c")
    and contains(txt, "   |cff888888" .. L["RECIPE_VENDOR_PRICE"] .. "|r 4500c"), "indented AH + Vendor lines with showRecipeItemInfo")

-- Limited supply marker & no Auctionator price
ns.RegisterRecipeSources({ [90004] = "i99004|v9101:5000:1" })
ns.RegisterRecipes(171, { [90004] = { 200, "Test Limited Recipe", { 2447, 1 }, 0 } })
ns.RegisterRecipeItems({ [99004] = 90004 })
txt = itemTooltipText(99004)
check(not contains(txt, L["RECIPE_AUCTION_PRICE"]) and contains(txt, L["RECIPE_VENDOR_PRICE"] .. "|r 4500c")
    and contains(txt, "(" .. L["SOURCE_LIMITED"] .. ")"), "shows vendor price with limited tag even without AH price: " .. txt)

-- Volatile cache expires after > 3s
ahPrices[99004] = 7777
check(not contains(itemTooltipText(99004), "7777c"), "cached within 3 seconds")
now = 104
check(contains(itemTooltipText(99004), "7777c"), "rebuilt after 3 seconds because IsVolatile() includes showRecipeVendorPrice")

-- ----------------------------------------------------------------------------
-- 3. SkillBooks: Database, Tooltip status + price, and Missing Recipes window
-- ----------------------------------------------------------------------------
check(ns.GetSpellTaughtBy(16072) == 3413 and ns.GetSpellTaughtBy(16084) == 7924 and ns.GetSpellTaughtBy(16083) == 7732,
    "GetSpellTaughtBy resolves all 3 skill books")
check(ns.GetRecipeItem(3413) == 16072 and ns.GetRecipeItem(7924) == 16084 and ns.GetRecipeItem(7732) == 16083,
    "GetRecipeItem resolves all 3 skill books")
check(not ns.IsSkillBookKnown(7924), "First Aid 130/150: Expert First Aid is NOT known")
check(ns.IsSkillBookKnown(3413), "Cooking 210/225: Expert Cookbook IS known")
check(not ns.IsSkillBookKnown(7732), "Fishing 50/150: Expert Fishing is NOT known")

-- Tooltip on Expert First Aid book (16084)
txt = itemTooltipText(16084)
check(contains(txt, "FIRST_AID:") and contains(txt, L["RECIPE_LEARNABLE"]), "First Aid book shows learnable status: " .. txt)
check(contains(txt, L["RECIPE_AUCTION_PRICE"] .. "|r 25000c") and contains(txt, L["RECIPE_VENDOR_PRICE"] .. "|r 9000c"),
    "First Aid book shows AH (25000c) above discounted Vendor (9000c): " .. txt)

-- Tooltip on Expert Cookbook (16072) -> already known
check(contains(itemTooltipText(16072), L["RECIPE_KNOWN"]), "Cooking 210/225 shows Expert Cookbook as already known")
-- Tooltip on Expert Fishing (16083) -> skill too low (50 < 125)
check(contains(itemTooltipText(16083), string.format(L["RECIPE_SKILL_TOO_LOW"], 125, 50)),
    "Fishing 50/150 shows Expert Fishing skill too low")

-- RecipeWindow integration
assert(loadfile("UI/Widgets.lua"))("Test", ns)
frames = {}
assert(loadfile("UI/RecipeWindow.lua"))("Test", ns)
ns.char.recipeProfession = 129 -- First Aid
ns.ToggleRecipeWindow()

local rows, professionButtons = {}, {}
for _, frame in ipairs(frames) do
    if rawget(frame, "profession") then professionButtons[#professionButtons + 1] = frame end
    if rawget(frame, "skill") then rows[#rows + 1] = frame end
end
check(#professionButtons == 4, "all 4 professions appear in RecipeWindow")

local function findEntry(spellID)
    for _, row in ipairs(rows) do
        if row.shown and row.entry and row.entry.spellID == spellID then return row end
    end
end

local faRow = findEntry(7924)
check(faRow ~= nil and faRow.entry.name == "Expert First Aid - Under Wraps" and faRow.entry.skill == 125 and not faRow.entry.tooHigh,
    "Expert First Aid appears in Missing Recipes for First Aid 130/150")
check(faRow.source.text == L["SOURCE_VENDOR"], "First Aid book source summary is Vendor")

-- Hovering row shows AH price + Vendor line + item preview
faRow.scripts.OnEnter(faRow)
local rowTip = table.concat(GameTooltip.lines, "\n")
check(contains(rowTip, L["RECIPE_AUCTION_PRICE"] .. " 25000c"), "row tooltip shows AH price when option enabled")
check(contains(rowTip, "Deneb Walker") and contains(rowTip, "9000c"), "row tooltip shows Alliance vendor with discount")
check(not contains(rowTip, "Balai Lok'Wein"), "Horde vendor hidden for Alliance")

-- Clicking row opens map on Alliance vendor (zone 1417)
local openedMap
OpenWorldMap = function(mapID) openedMap = mapID end
faRow.scripts.OnClick(faRow, "LeftButton")
check(openedMap == 1417, "clicking skill book opens map on Deneb Walker (zone 1417)")
OpenWorldMap = nil

-- Switching to Cooking (210/225): Expert Cookbook is NOT missing
for _, b in ipairs(professionButtons) do
    if b.profession.id == 185 then b.scripts.OnClick(b) end
end
check(findEntry(3413) == nil, "Expert Cookbook is hidden when Cooking maxRank >= 225")

-- Switching to Fishing (50/150): Expert Fishing IS missing and tooHigh, hidden by learnableOnly
for _, b in ipairs(professionButtons) do
    if b.profession.id == 356 then b.scripts.OnClick(b) end
end
local fishRow = findEntry(7732)
check(fishRow ~= nil and fishRow.entry.tooHigh == true, "Expert Fishing appears as tooHigh at Fishing 50/150")
ns.SetOption("recipeLearnableOnly", true)
check(findEntry(7732) == nil, "Expert Fishing hidden when learnableOnly is enabled")
ns.SetOption("recipeLearnableOnly", false)
ns.SetOption("recipeFilter", "DROP")
check(findEntry(7732) == nil, "Expert Fishing hidden under DROP filter")
ns.SetOption("recipeFilter", "VENDOR")
check(findEntry(7732) ~= nil, "Expert Fishing shown under VENDOR filter")

-- Raising Fishing maxRank to 225 removes Expert Fishing
ranks[356] = { 150, 225 }
ns.Fire("DATA_CHANGED")
check(findEntry(7732) == nil, "Expert Fishing disappears once maxRank reaches 225")

print(string.format("Recipe prices & skill book tests passed (%d checks)", checks))
