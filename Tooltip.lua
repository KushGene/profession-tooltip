-- Tooltip.lua
-- Builds the tooltip lines for an item. Up to three sections:
--   1. Recipe item ("Recipe: ...")  – learned / learnable / skill too low     (extras)
--   2. Crafted item                  – from which recipe, with reagents      (extras)
--                                      and where to get the recipe            (extras)
--   3. Reagent                       – which recipes use it                  (core feature)
--   4. Darkmoon Faire turn-in        – amount and reward of the quest        (extras)
-- Finished lines are cached per item and display state (held keys), since tooltips (e.g. in bags)
-- are rebuilt very often.
local _, ns = ...
local L = ns.L

local TRIVIAL = 3
local DIFFICULTY_COLORS = {
    [0] = "ffff8000", -- orange
    [1] = "ffffff00", -- yellow
    [2] = "ff40c040", -- green
    [3] = "ff808080", -- gray
}
local COLOR_UNKNOWN = "ffaaaaaa"
local COLOR_HINT = "ff888888"
local COLOR_TOO_HIGH = "ffff5050"
local COLOR_GOOD = "ff40c040"
local COLOR_GOLD = "ffffd100"
local ICON_CROP = ":0:0:64:64:5:59:5:59|t"
local SECTION_KNOWN = "  |TInterface\\Buttons\\UI-CheckBox-Check:14:14|t"
local SECTION_UNKNOWN = "  |TInterface\\Buttons\\UI-GroupLoot-Pass-Up:14:14|t"
local MAX_CRAFTED_RECIPES = 3
local MAX_SOURCE_VENDORS = 2 -- per unlearned recipe in the "Crafted with" section
local VOLATILE_CACHE_SECONDS = 3 -- stock and prices change -> cache only briefly
local MAX_FULL_LINES = 35 -- full list: more lines run off the screen (some threads have over 100 recipes)
local MIN_FULL_RECIPES = 5 -- full list: every profession shows at least this many

-- ----------------------------------------------------------------------------
-- Cache
-- ----------------------------------------------------------------------------
local cache = {} -- [itemID] = { [state.slot] = { lines = {...} | false, time = n } }

local function ClearCache()
    wipe(cache)
end
ns.On("SETTINGS_CHANGED", ClearCache)
ns.On("DATA_CHANGED", ClearCache)

local function IsVolatile()
    local db = ns.db
    return db.showStockCount or db.showRecipeValue or db.showCraftCost or db.showRecipeVendorPrice
        or db.recipeSort == "price" or db.onlyCraftable or db.bestRecipeOnly
end

-- Darkmoon lines mark quests the character is still too low for
ns.RegisterEvent("PLAYER_LEVEL_UP", function()
    if ns.db.showDarkmoon then ClearCache() end
end)

ns.RegisterEvent("BAG_UPDATE_DELAYED", function()
    if ns.db.showStockCount or ns.db.onlyCraftable or ns.db.bestRecipeOnly then ClearCache() end
end)

-- Both tooltips are GameTooltipTemplate -> RefreshData/IsTooltipType exist
local canRefresh = GameTooltip.RefreshData and GameTooltip.IsTooltipType
local function RefreshItemTooltips()
    if not canRefresh then return end
    for _, tooltip in ipairs({ GameTooltip, ItemRefTooltip }) do
        if tooltip:IsShown() and tooltip:IsTooltipType(Enum.TooltipDataType.Item) then
            tooltip:RefreshData()
        end
    end
end

-- Item names loaded later (reagent list of crafted items) -> rebuild in one batch.
-- Only for items this addon asked for: the event fires for every item the client loads.
local requestedItems = {} -- [itemID] = true while its name is still missing
local itemInfoPending = false
ns.RegisterEvent("GET_ITEM_INFO_RECEIVED", function(_, itemID)
    if not requestedItems[itemID] then return end
    requestedItems[itemID] = nil
    if itemInfoPending then return end
    itemInfoPending = true
    C_Timer.After(0.5, function()
        itemInfoPending = false
        ClearCache()
        RefreshItemTooltips()
        ns.Fire("TOOLTIP_REFRESH")
    end)
end)

-- ----------------------------------------------------------------------------
-- Helpers
-- ----------------------------------------------------------------------------
local function Icon(profession, size)
    return "|T" .. profession.icon .. ":" .. size .. ":" .. size .. ICON_CROP
end

local function Colorize(color, text)
    return "|c" .. color .. text .. "|r"
end

local function ItemName(itemID)
    local name = C_Item.GetItemNameByID(itemID)
    if not name then
        requestedItems[itemID] = true
        C_Item.RequestLoadItemDataByID(itemID)
    end
    return name or ("#" .. itemID)
end
ns.ItemName = ItemName -- for Sources.lua: recipe item names load the same way

local function FormatMoney(copper)
    if GetMoneyString then
        return GetMoneyString(copper, true)
    end
    return math.floor(copper / 10000) .. "g"
end

-- Auction price via Auctionator (nil if not available)
local function GetAuctionPrice(itemID)
    local api = Auctionator and Auctionator.API and Auctionator.API.v1
    if not (api and api.GetAuctionPriceByItemID) then return nil end
    local ok, price = pcall(api.GetAuctionPriceByItemID, "ProfessionTooltip", itemID)
    return ok and price or nil
end
ns.GetAuctionPrice = GetAuctionPrice

function ns.IsAuctionatorAvailable()
    local api = Auctionator and Auctionator.API and Auctionator.API.v1
    return api ~= nil and api.GetAuctionPriceByItemID ~= nil
end

local function GetReagentPrice(itemID)
    local ah = GetAuctionPrice(itemID)
    local vendor = ns.GetVendorPrice and ns.GetVendorPrice(itemID)
    if ah and vendor then
        return math.min(ah, vendor)
    end
    return ah or vendor
end

-- Returns: unitCost, totalCost, yield, missingCount (or nil if no reagent has a price)
local function GetCraftCost(spellID, recipe)
    local reagents = ns.GetRecipeReagents(recipe)
    if not reagents then return nil end
    local total, priced, missing = 0, 0, 0
    for i = 1, #reagents, 2 do
        local count = reagents[i + 1]
        local price = GetReagentPrice(reagents[i])
        if price then
            total = total + price * count
            priced = priced + 1
        else
            missing = missing + 1
        end
    end
    if priced == 0 then return nil end
    local yield = (ns.GetCreatedCount and ns.GetCreatedCount(spellID)) or 1
    if yield < 1 then yield = 1 end
    local unitCost = math.floor(total / yield + 0.5)
    return unitCost, total, yield, missing
end

local function FormatCraftCost(spellID, recipe)
    local unitCost, total, yield, missing = GetCraftCost(spellID, recipe)
    if not unitCost then return nil end
    local money
    if yield > 1 and unitCost < 1 then
        money = FormatMoney(total) .. " " .. Colorize(COLOR_HINT, "(×" .. yield .. ")")
    else
        money = FormatMoney(unitCost)
    end
    if missing > 0 then
        return "~" .. money .. " " .. Colorize(COLOR_HINT, "(" .. string.format(L["CRAFT_COST_MISSING"], missing) .. ")")
    end
    return money
end

local function GetRecipeAuctionValue(recipe)
    local created = ns.GetCreatedItem(recipe)
    return created and GetAuctionPrice(created) or nil
end

-- Missing reagents from bags + bank. Returns list of { itemID, missing } (empty when all available).
local function GetMissingReagents(recipe)
    local missing = {}
    local reagents = ns.GetRecipeReagents(recipe)
    if not reagents then return missing end
    local getCount = C_Item and C_Item.GetItemCount
    for i = 1, #reagents, 2 do
        local rID = reagents[i]
        local need = reagents[i + 1]
        local have = getCount and getCount(rID, true) or 0
        if have < need then
            missing[#missing + 1] = { itemID = rID, missing = need - have }
        end
    end
    return missing
end

local function TotalMissingCount(missing)
    local total = 0
    for i = 1, #missing do
        total = total + missing[i].missing
    end
    return total
end

local function FormatMissingReagentsLine(missing)
    if #missing == 0 then
        return "      " .. Colorize(COLOR_GOOD, L["BEST_RECIPE_READY"])
    end
    local parts = {}
    for i = 1, #missing do
        local m = missing[i]
        parts[#parts + 1] = m.missing .. "× " .. ItemName(m.itemID)
    end
    local costSuffix = ""
    if ns.IsAuctionatorAvailable() then
        local total, priced, unpriced = 0, 0, 0
        for i = 1, #missing do
            local m = missing[i]
            local price = GetReagentPrice(m.itemID)
            if price then
                total = total + price * m.missing
                priced = priced + 1
            else
                unpriced = unpriced + 1
            end
        end
        if priced > 0 then
            local costText = (unpriced > 0 and "~" or "") .. FormatMoney(total)
            costSuffix = "  " .. Colorize(COLOR_HINT, "(") .. costText .. Colorize(COLOR_HINT, ")")
        end
    end
    return "      " .. Colorize(COLOR_TOO_HIGH, L["MISSING_REAGENTS"]) .. " " .. Colorize("ffcccccc", table.concat(parts, ", ")) .. costSuffix
end

-- Should an unlearned recipe appear according to the filter?
local function PassesUnknownFilter(spellID, rank)
    local filter = ns.db.unknownFilter
    if filter == "all" or not rank then return true end
    local recipe = ns.GetRecipe(spellID)
    if filter == "learnable" then
        local skill = ns.GetRequiredSkill(spellID, recipe)
        return skill == 0 or skill <= rank -- don't filter out an unknown learning rank
    end
    -- "noGray": hide recipes that would already be gray for me
    local grayAt = ns.GetGrayAt(recipe)
    return not grayAt or rank < grayAt
end

-- ----------------------------------------------------------------------------
-- Lines
-- ----------------------------------------------------------------------------
-- Profession line depending on the design settings, e.g. "[Icon] Leatherworking  70/150 • 16/82 learned"
local function FormatHeader(profession, rank, maxRank, knownCount, totalCount)
    local db = ns.db
    local text
    if db.headerStyle == "icon" then
        text = Icon(profession, 16)
    elseif db.headerStyle == "name" then
        text = Colorize(COLOR_GOLD, ns.GetProfessionName(profession.id))
    else
        text = Icon(profession, 14) .. " " .. Colorize(COLOR_GOLD, ns.GetProfessionName(profession.id))
    end

    local details = {}
    if db.showProfessionRank and rank then
        details[#details + 1] = rank .. "/" .. maxRank
    end
    if db.showKnownCount then
        details[#details + 1] = string.format(L["KNOWN_OF"], knownCount, totalCount)
    end
    if #details > 0 then
        -- Use the recipe-line bullet: the middle dot is missing in the ruRU tooltip font.
        text = text .. "  " .. Colorize(COLOR_HINT, table.concat(details, "  •  "))
    end
    return text
end

-- Display color must not be used as learned status (skill labels, alts, filters).
local function RecipeNameColor(spellID, knownDifficulty)
    local difficulty = knownDifficulty
    if difficulty == nil and ns.db.showUnlearnedDifficulty then
        difficulty = ns.GetRecipeDifficulty(spellID)
    end
    return difficulty and DIFFICULTY_COLORS[difficulty] or COLOR_UNKNOWN
end

local function UnlearnedLabel()
    return " " .. Colorize(COLOR_HINT, "(" .. L["SECTION_UNKNOWN"] .. ")")
end

local function RequiredSkillColor(spellID, knownDifficulty, professionRank, skill)
    if knownDifficulty == nil and professionRank and professionRank < skill then
        return COLOR_TOO_HIGH
    end
    if ns.db.showSkillDifficulty then
        local difficulty = knownDifficulty or ns.GetRecipeDifficulty(spellID)
        if difficulty ~= nil then return DIFFICULTY_COLORS[difficulty] end
    end
    return COLOR_UNKNOWN
end

local function FormatRecipeLine(spellID, itemID, difficulty, professionRank, forceValue)
    local db = ns.db
    local recipe = ns.GetRecipe(spellID)
    local name = ns.GetRecipeName(spellID, recipe) or ("#" .. spellID)
    local text = "   • " .. Colorize(RecipeNameColor(spellID, difficulty), name)
    if difficulty == nil and db.showUnlearnedDifficulty and not db.groupByKnown then
        text = text .. UnlearnedLabel()
    end

    local count = ns.GetReagentCount(recipe, itemID)
    if db.showReagentCount and count > 1 then
        text = text .. " " .. Colorize("ffcccccc", "×" .. count)
    end
    if db.showStockCount and count > 0 then
        local crafts = math.floor(C_Item.GetItemCount(itemID, true) / count)
        text = text .. " " .. Colorize(crafts > 0 and "ff80c0ff" or COLOR_HINT, string.format(L["ENOUGH_FOR"], crafts))
    end

    local skill = ns.GetRequiredSkill(spellID, recipe) -- 0 = unknown (trainer recipe without data)
    if skill > 0 and db.showSkill and (not difficulty or db.showSkillKnown) then
        text = text .. " " .. Colorize(RequiredSkillColor(spellID, difficulty, professionRank, skill), "(" .. skill .. ")")
    end

    if db.showRecipeValue or forceValue then
        local price = GetRecipeAuctionValue(recipe)
        if price then
            text = text .. "  " .. FormatMoney(price)
        end
    end

    if not difficulty and db.showAltKnown then
        local alts = ns.GetAltsKnowing(spellID)
        if alts then
            text = text .. " " .. Colorize(COLOR_HINT, "– " .. table.concat(alts, ", "))
        end
    end

    if not difficulty and db.showRecipeSource then
        local summary = ns.GetSourceSummary(spellID)
        if summary then
            text = text .. " " .. Colorize(COLOR_HINT, "[" .. summary .. "]")
        end
    end
    return text
end

-- ----------------------------------------------------------------------------
-- Section 1: recipe item
-- ----------------------------------------------------------------------------
local function AddRecipePriceLines(lines, itemID, spellID, indent)
    if not ns.GetRecipeVendorPrice then return end
    local vendorPrice, limited = ns.GetRecipeVendorPrice(spellID)
    if not vendorPrice then return end
    local ahPrice = GetAuctionPrice(itemID)
    if ahPrice then
        lines[#lines + 1] = indent .. Colorize(COLOR_HINT, L["RECIPE_AUCTION_PRICE"]) .. " " .. FormatMoney(ahPrice)
    end
    local vendorText = indent .. Colorize(COLOR_HINT, L["RECIPE_VENDOR_PRICE"]) .. " " .. FormatMoney(vendorPrice)
    if limited then
        vendorText = vendorText .. " " .. Colorize(COLOR_HINT, "(" .. L["SOURCE_LIMITED"] .. ")")
    end
    lines[#lines + 1] = vendorText
end

local function ResolveRecipeOrBook(itemID)
    local spellID = ns.GetSpellTaughtBy(itemID)
    if not spellID then return nil end
    local recipe, professionID = ns.GetRecipe(spellID)
    local book
    if not recipe and ns.GetSkillBook then
        book, professionID = ns.GetSkillBook(spellID)
    end
    if not (recipe or book) or ns.db.disabledProfessions[professionID] then return nil end
    return spellID, recipe, book, professionID
end

local function AddRecipeItemSection(lines, itemID)
    local spellID, recipe, book, professionID = ResolveRecipeOrBook(itemID)
    if not spellID then return end

    local profession = ns.GetProfession(professionID)
    local skill = recipe and ns.GetRequiredSkill(spellID, recipe) or book.skill
    local rank = ns.GetProfessionRank(professionID)
    local known = recipe and (ns.GetKnownDifficulty(spellID) ~= nil) or (book and ns.IsSkillBookKnown(spellID))
    local status
    if known then
        status = Colorize(COLOR_GOOD, L["RECIPE_KNOWN"])
    elseif not rank then
        status = Colorize(COLOR_UNKNOWN, L["RECIPE_NO_PROFESSION"])
    elseif skill > 0 and rank < skill then
        status = Colorize(COLOR_TOO_HIGH, string.format(L["RECIPE_SKILL_TOO_LOW"], skill, rank))
    else
        status = Colorize(COLOR_GOOD, L["RECIPE_LEARNABLE"])
    end
    lines[#lines + 1] = Icon(profession, 14) .. " " .. Colorize(COLOR_GOLD, ns.GetProfessionName(professionID) .. ":") .. " " .. status

    if recipe and ns.db.showAltKnown then
        local knowing = ns.GetAltsKnowing(spellID)
        if knowing then
            lines[#lines + 1] = "   " .. Colorize(COLOR_HINT, L["KNOWN_BY"]) .. " " .. table.concat(knowing, ", ")
        end
        local learners = ns.GetAltsAbleToLearn(spellID)
        if learners then
            lines[#lines + 1] = "   " .. Colorize(COLOR_HINT, L["LEARNABLE_BY"]) .. " " .. table.concat(learners, ", ")
        end
    end

    if ns.db.showRecipeVendorPrice then
        AddRecipePriceLines(lines, itemID, spellID, "   ")
    end
end

local function AddRecipePriceSection(lines, itemID)
    local spellID = ResolveRecipeOrBook(itemID)
    if not spellID then return end
    AddRecipePriceLines(lines, itemID, spellID, "")
end

-- ----------------------------------------------------------------------------
-- Section 2: crafted item
-- ----------------------------------------------------------------------------
local function AddCraftedSection(lines, itemID)
    local spells = ns.GetRecipesCreating(itemID)
    if not spells then return end
    local shown = 0
    for _, spellID in ipairs(spells) do
        local recipe, professionID = ns.GetRecipe(spellID)
        if shown < MAX_CRAFTED_RECIPES and not ns.db.disabledProfessions[professionID] then
            shown = shown + 1
            local difficulty = ns.GetKnownDifficulty(spellID)
            local name = ns.GetRecipeName(spellID, recipe) or ("#" .. spellID)
            local text = Colorize(COLOR_HINT, L["CRAFTED_BY"]) .. " " .. Icon(ns.GetProfession(professionID), 14) .. " "
                .. Colorize(RecipeNameColor(spellID, difficulty), name)
            if difficulty == nil and ns.db.showUnlearnedDifficulty then
                text = text .. UnlearnedLabel()
            end
            local skill = ns.GetRequiredSkill(spellID, recipe)
            if skill > 0 and ns.db.showSkill then
                local rank = ns.GetProfessionRank(professionID)
                text = text .. " " .. Colorize(RequiredSkillColor(spellID, difficulty, rank, skill), "(" .. skill .. ")")
            end
            lines[#lines + 1] = text

            if ns.db.showCraftedReagents then
                local parts = {}
                local reagents = ns.GetRecipeReagents(recipe)
                for i = 1, #reagents, 2 do
                    parts[#parts + 1] = reagents[i + 1] .. "× " .. ItemName(reagents[i])
                end
                lines[#lines + 1] = "   " .. Colorize("ffcccccc", table.concat(parts, ", "))
            end

            if ns.db.showCraftCost and ns.IsAuctionatorAvailable() then
                local costText = FormatCraftCost(spellID, recipe)
                if costText then
                    lines[#lines + 1] = "   " .. Colorize(COLOR_HINT, L["CRAFT_COST"]) .. " " .. costText
                end
            end

            -- Where to get the recipe, while it isn't learned
            local sourceLines = difficulty == nil and ns.db.showRecipeSource and ns.GetSourceLines(spellID, MAX_SOURCE_VENDORS)
            if sourceLines then
                for _, line in ipairs(sourceLines) do
                    lines[#lines + 1] = "   " .. line
                end
            end
        end
    end
end

local function AddCraftCostSection(lines, itemID)
    if not ns.IsAuctionatorAvailable() then return end
    local spells = ns.GetRecipesCreating(itemID)
    if not spells then return end
    local bestSpellID, bestRecipe, bestUnitCost, bestTotal, bestMissing
    for _, spellID in ipairs(spells) do
        local recipe, professionID = ns.GetRecipe(spellID)
        if recipe and not ns.db.disabledProfessions[professionID] then
            local unitCost, total, _, missing = GetCraftCost(spellID, recipe)
            if unitCost then
                local better = not bestSpellID
                if not better then
                    if (missing == 0) ~= (bestMissing == 0) then
                        better = missing == 0
                    elseif unitCost ~= bestUnitCost then
                        better = unitCost < bestUnitCost
                    elseif total ~= bestTotal then
                        better = total < bestTotal
                    end
                end
                if better then
                    bestSpellID, bestRecipe, bestUnitCost, bestTotal, bestMissing = spellID, recipe, unitCost, total, missing
                end
            end
        end
    end
    if bestSpellID then
        lines[#lines + 1] = Colorize(COLOR_HINT, L["CRAFT_COST"]) .. " " .. FormatCraftCost(bestSpellID, bestRecipe)
    end
end

-- ----------------------------------------------------------------------------
-- Section 3: reagent
-- ----------------------------------------------------------------------------
-- Unlearned recipes come sorted by skill. Those that no longer grant skill-ups, then those with
-- an unknown skill go last, so a shortened list starts with the useful ones.
local function SortUnknown(unknown, priceMap)
    local buckets = { {}, {}, {} }
    for _, spellID in ipairs(unknown) do
        local index = 1
        if ns.GetRequiredSkill(spellID, ns.GetRecipe(spellID)) == 0 then
            index = 3
        elseif ns.GetRecipeDifficulty(spellID) == TRIVIAL then
            index = 2
        end
        table.insert(buckets[index], spellID)
    end
    local sorted, order = {}, {}
    for _, bucket in ipairs(buckets) do
        for _, spellID in ipairs(bucket) do
            sorted[#sorted + 1] = spellID
            order[spellID] = #sorted
        end
    end
    if priceMap then
        table.sort(sorted, function(a, b)
            local priceA, priceB = priceMap[a], priceMap[b]
            if (priceA ~= nil) ~= (priceB ~= nil) then
                return priceA ~= nil
            end
            if priceA and priceB and priceA ~= priceB then
                return priceA > priceB
            end
            return order[a] < order[b]
        end)
    end
    return sorted
end

local HINT_KEYS = { "SHIFT", "CTRL", "ALT" }

local function IsKeyMode(mode)
    return mode ~= "ALWAYS" and mode ~= "NEVER"
end

-- "Hold [Shift]: full list  •  [Ctrl]: other professions" – only keys that change this tooltip.
-- hints: [key] = { text, ... }
local function FormatKeyHint(hints)
    local parts = {}
    for _, key in ipairs(HINT_KEYS) do
        if hints[key] then
            parts[#parts + 1] = "[" .. L["KEY_" .. key] .. "]: " .. table.concat(hints[key], ", ")
        end
    end
    if #parts > 0 then
        return string.format(L["HINT_HOLD"], table.concat(parts, "  •  "))
    end
end

-- Appends the lines of a displayed profession. Returns: hasKnown
-- want: collects what a held key would add (full, list, unknown)
local function AddProfessionGroup(lines, itemID, professionID, spells, state, want)
    local db = ns.db
    local profession = ns.GetProfession(professionID)
    local rank, maxRank = ns.GetProfessionRank(professionID)

    local difficulties = {} -- [spellID] = difficulty, learned recipes only
    local known, unknown = {}, {}
    local hasSkillupKnown = false
    for _, spellID in ipairs(spells) do
        local difficulty = ns.GetKnownDifficulty(spellID)
        if difficulty then
            difficulties[spellID] = difficulty
            known[#known + 1] = spellID
            if difficulty ~= TRIVIAL then
                hasSkillupKnown = true
            end
        elseif PassesUnknownFilter(spellID, rank) then
            unknown[#unknown + 1] = spellID
        end
    end

    lines[#lines + 1] = FormatHeader(profession, rank, maxRank, #known, #spells)
    if not state.list then
        want.list = true
        return #known > 0
    end

    local full = state.full
    -- Other professions requested by key: all their recipes are unlearned, a mere count would be useless
    local showUnknown = state.unknown or (IsKeyMode(db.showOthers) and not ns.HasProfession(professionID))
    local onlyCraftable = db.onlyCraftable and not full
    local hasAH = ns.IsAuctionatorAvailable()

    -- Best recipe mode: single highest-value recipe with missing reagents and AH cost
    if db.bestRecipeOnly and not full then
        local candidates = #known > 0 and known or (showUnknown and unknown or {})
        local bestIsKnown = #known > 0
        local bestSpellID, bestPrice, bestMissing, bestMissingCount, bestTrivial, bestSkill
        for _, spellID in ipairs(candidates) do
            local recipe = ns.GetRecipe(spellID)
            local missing = GetMissingReagents(recipe)
            if not onlyCraftable or #missing == 0 then
                local price = hasAH and GetRecipeAuctionValue(recipe) or nil
                local missingCount = TotalMissingCount(missing)
                local trivial = bestIsKnown and difficulties[spellID] == TRIVIAL or false
                local skill = ns.GetRecipeSkill(recipe)
                local better = not bestSpellID
                if not better then
                    if (price ~= nil) ~= (bestPrice ~= nil) then
                        better = price ~= nil
                    elseif price and bestPrice and price ~= bestPrice then
                        better = price > bestPrice
                    elseif missingCount ~= bestMissingCount then
                        better = missingCount < bestMissingCount
                    elseif trivial ~= bestTrivial then
                        better = bestTrivial
                    elseif skill ~= bestSkill then
                        better = skill > bestSkill
                    else
                        better = spellID < bestSpellID
                    end
                end
                if better then
                    bestSpellID, bestPrice, bestMissing, bestMissingCount, bestTrivial, bestSkill =
                        spellID, price, missing, missingCount, trivial, skill
                end
            end
        end

        if bestSpellID then
            lines[#lines + 1] = FormatRecipeLine(bestSpellID, itemID, bestIsKnown and difficulties[bestSpellID] or nil, rank, true)
            lines[#lines + 1] = FormatMissingReagentsLine(bestMissing)
            if bestIsKnown then
                local otherKnown = #known - 1
                if showUnknown then
                    local otherTotal = otherKnown + #unknown
                    if otherTotal > 0 then
                        lines[#lines + 1] = "   " .. Colorize(COLOR_UNKNOWN, string.format(L["MORE_RECIPES"], otherTotal))
                        want.full = true
                    end
                else
                    if otherKnown > 0 then
                        lines[#lines + 1] = "   " .. Colorize(COLOR_UNKNOWN, string.format(L["MORE_RECIPES"], otherKnown))
                        want.full = true
                    end
                    if #unknown > 0 then
                        lines[#lines + 1] = "   " .. Colorize(COLOR_UNKNOWN, string.format(L["UNKNOWN_COUNT"], #unknown))
                        want.unknown = true
                    end
                end
            else
                local otherTotal = #unknown - 1
                if otherTotal > 0 then
                    lines[#lines + 1] = "   " .. Colorize(COLOR_UNKNOWN, string.format(L["MORE_RECIPES"], otherTotal))
                    want.full = true
                end
            end
        elseif #known == 0 and #unknown > 0 and not showUnknown then
            lines[#lines + 1] = "   " .. Colorize(COLOR_UNKNOWN, string.format(L["UNKNOWN_COUNT"], #unknown))
            want.unknown = true
        elseif onlyCraftable and (#known > 0 or (showUnknown and #unknown > 0)) then
            lines[#lines + 1] = "   " .. Colorize(COLOR_UNKNOWN, L["NONE_CRAFTABLE"])
            want.full = true
        end
        return #known > 0
    end

    local priceMap
    if db.recipeSort == "price" and hasAH then
        priceMap = {}
        for _, spellID in ipairs(known) do
            priceMap[spellID] = GetRecipeAuctionValue(ns.GetRecipe(spellID))
        end
        for _, spellID in ipairs(unknown) do
            priceMap[spellID] = GetRecipeAuctionValue(ns.GetRecipe(spellID))
        end
    end

    local limit = db.maxLinesPerProfession
    local shortened = not full and limit > 0 -- the key for the full list would show more
    if not shortened then
        limit = math.max(limit, MAX_FULL_LINES - #lines, MIN_FULL_RECIPES)
    end
    local shown, trivialHidden, uncraftableHidden = 0, 0, 0
    local hideTrivial = db.hideTrivialKnownOnShift and not full and hasSkillupKnown
    local grouped = db.groupByKnown
    local unknownCountShown = false

    local function AddOverflow(count)
        if count > 0 then
            lines[#lines + 1] = "   " .. Colorize(COLOR_UNKNOWN, string.format(L["MORE_RECIPES"], count))
            want.full = want.full or shortened
        end
    end

    -- Learned recipes: highest price first (when enabled), then skill-ups first, then highest skill, then spell ID (stable)
    table.sort(known, function(a, b)
        if priceMap then
            local priceA, priceB = priceMap[a], priceMap[b]
            if (priceA ~= nil) ~= (priceB ~= nil) then
                return priceA ~= nil
            end
            if priceA and priceB and priceA ~= priceB then
                return priceA > priceB
            end
        end
        local trivialA, trivialB = difficulties[a] == TRIVIAL, difficulties[b] == TRIVIAL
        if trivialA ~= trivialB then
            return trivialB
        end
        local skillA = ns.GetRecipeSkill(ns.GetRecipe(a))
        local skillB = ns.GetRecipeSkill(ns.GetRecipe(b))
        if skillA ~= skillB then
            return skillA > skillB
        end
        return a < b
    end)

    if grouped and #known > 0 then
        lines[#lines + 1] = SECTION_KNOWN .. " " .. Colorize(COLOR_GOOD, L["SECTION_KNOWN"])
    end
    local overflowKnown = 0
    for _, spellID in ipairs(known) do
        local difficulty = difficulties[spellID]
        if hideTrivial and difficulty == TRIVIAL then
            trivialHidden = trivialHidden + 1
        elseif onlyCraftable and #GetMissingReagents(ns.GetRecipe(spellID)) > 0 then
            uncraftableHidden = uncraftableHidden + 1
        elseif shown < limit then
            lines[#lines + 1] = FormatRecipeLine(spellID, itemID, difficulty, rank)
            shown = shown + 1
        else
            overflowKnown = overflowKnown + 1
        end
    end
    if trivialHidden > 0 then
        lines[#lines + 1] = "   " .. Colorize(COLOR_UNKNOWN, string.format(L["TRIVIAL_HIDDEN"], trivialHidden))
        want.full = true
    end
    if grouped then
        AddOverflow(overflowKnown)
        overflowKnown = 0
    end

    local overflowUnknown = 0
    if #unknown > 0 then
        if grouped then
            lines[#lines + 1] = SECTION_UNKNOWN .. " " .. Colorize(COLOR_TOO_HIGH, L["SECTION_UNKNOWN"])
        end
        if not showUnknown then
            lines[#lines + 1] = "   " .. Colorize(COLOR_UNKNOWN, string.format(L["UNKNOWN_COUNT"], #unknown))
            want.unknown = true
            unknownCountShown = true
        else
            for _, spellID in ipairs(SortUnknown(unknown, priceMap)) do
                if onlyCraftable and #GetMissingReagents(ns.GetRecipe(spellID)) > 0 then
                    uncraftableHidden = uncraftableHidden + 1
                elseif shown < limit then
                    lines[#lines + 1] = FormatRecipeLine(spellID, itemID, nil, rank)
                    shown = shown + 1
                else
                    overflowUnknown = overflowUnknown + 1
                end
            end
        end
    end
    if uncraftableHidden > 0 then
        want.full = true
        if shown == 0 and trivialHidden == 0 and not unknownCountShown then
            lines[#lines + 1] = "   " .. Colorize(COLOR_UNKNOWN, L["NONE_CRAFTABLE"])
        else
            AddOverflow(overflowKnown + overflowUnknown + uncraftableHidden)
        end
    else
        AddOverflow(overflowKnown + overflowUnknown)
    end
    return #known > 0
end

local function AddIngredientSection(lines, itemID, state)
    local spells = ns.GetRecipesForItem(itemID)
    if not spells then return end
    local db = ns.db

    -- The list is sorted by profession -> split it into groups.
    -- Other professions (not learned, but not deselected) only appear as an icon until they
    -- are shown; by key they follow after the own professions.
    local groups, order, requested = {}, {}, {}
    local others, isOther = {}, {}
    for _, spellID in ipairs(spells) do
        local _, professionID = ns.GetRecipe(spellID)
        if ns.IsProfessionShown(professionID, state.others) then
            local group = groups[professionID]
            if not group then
                group = {}
                groups[professionID] = group
                local list = (IsKeyMode(db.showOthers) and not ns.HasProfession(professionID)) and requested or order
                list[#list + 1] = professionID
            end
            group[#group + 1] = spellID
        elseif db.showOtherProfessionIcons and not db.disabledProfessions[professionID] and not isOther[professionID] then
            isOther[professionID] = true
            others[#others + 1] = professionID
        end
    end
    for _, professionID in ipairs(requested) do
        order[#order + 1] = professionID
    end
    if #order == 0 and #others == 0 then return end

    local want, wantScanHint = {}, false
    for index, professionID in ipairs(order) do
        if index > 1 and state.list and db.spacing then
            lines[#lines + 1] = " "
        end
        local hasKnown = AddProfessionGroup(lines, itemID, professionID, groups[professionID], state, want)
        -- Hint only while neither a scan nor IsSpellKnown has found anything for an own profession
        if ns.HasProfession(professionID) and not ns.char.scanned[professionID] and not hasKnown then
            wantScanHint = true
        end
    end

    if #others > 0 then
        local icons = {}
        for i, professionID in ipairs(others) do
            icons[i] = Icon(ns.GetProfession(professionID), 16)
        end
        if #order > 0 and state.list and db.spacing then
            lines[#lines + 1] = " "
        end
        lines[#lines + 1] = Colorize(COLOR_HINT, L["OTHER_PROFESSIONS"]) .. "  " .. table.concat(icons, " ")
    end

    if wantScanHint and db.showHints then
        lines[#lines + 1] = Colorize(COLOR_HINT, L["HINT_SCAN"])
    end
    if db.showHints then
        local hints = {}
        local function AddHint(key, text)
            hints[key] = hints[key] or {}
            table.insert(hints[key], L[text])
        end
        if want.full then AddHint(db.showFull, "HINT_FULL") end
        if want.list and IsKeyMode(db.showList) then AddHint(db.showList, "HINT_LIST") end
        -- "full list" already covers the unlearned recipes on the same key
        if want.unknown and not (want.full and db.showUnknown == db.showFull) then AddHint(db.showUnknown, "HINT_UNKNOWN") end
        if #others > 0 and IsKeyMode(db.showOthers) then AddHint(db.showOthers, "HINT_OTHERS") end
        local hint = FormatKeyHint(hints)
        if hint then
            lines[#lines + 1] = Colorize(COLOR_HINT, hint)
        end
    end
end

-- ----------------------------------------------------------------------------
-- Section 4: Darkmoon Faire turn-in
-- ----------------------------------------------------------------------------
local function AddDarkmoonSection(lines, itemID)
    local turnIn = ns.DarkmoonTurnIns and ns.DarkmoonTurnIns[itemID]
    if not turnIn then return end
    local count, reward, rewardCount, minLevel = turnIn[1], turnIn[2], turnIn[3], turnIn[4]
    local icon = C_Item.GetItemIconByID and C_Item.GetItemIconByID(ns.DARKMOON_TICKET)
    -- Tickets as text: no item name to wait for. No arrow character: the game fonts lack it
    local rewardText
    if reward == ns.DARKMOON_TICKET then
        rewardText = rewardCount == 1 and L["DARKMOON_TICKET"] or string.format(L["DARKMOON_TICKETS"], rewardCount)
    else
        rewardText = (rewardCount > 1 and (rewardCount .. "× ") or "") .. ItemName(reward)
    end
    local text = (icon and ("|T" .. icon .. ":14:14" .. ICON_CROP .. " ") or "")
        .. Colorize(COLOR_GOLD, L["DARKMOON_FAIRE"] .. ":") .. " " .. string.format(L["DARKMOON_TURNIN"], count, rewardText)
    if minLevel > 1 then
        local color = UnitLevel("player") < minLevel and COLOR_TOO_HIGH or COLOR_HINT
        text = text .. " " .. Colorize(color, "(" .. string.format(L["DARKMOON_MIN_LEVEL"], minLevel) .. ")")
    end
    lines[#lines + 1] = text
end

-- ----------------------------------------------------------------------------
-- Assembly
-- ----------------------------------------------------------------------------
local function BuildLines(itemID, state)
    local db = ns.db
    local lines = {}
    local function Section(add, ...)
        local before = #lines
        if before > 0 and db.spacing then
            lines[#lines + 1] = " "
        end
        add(lines, ...)
        if #lines == before + 1 and lines[#lines] == " " then
            lines[#lines] = nil -- section was empty -> remove the blank line again
        end
    end
    if db.showRecipeItemInfo then
        Section(AddRecipeItemSection, itemID)
    elseif db.showRecipeVendorPrice then
        Section(AddRecipePriceSection, itemID)
    end
    if db.showCraftedBy then
        Section(AddCraftedSection, itemID)
    elseif db.showCraftCost then
        Section(AddCraftCostSection, itemID)
    end
    Section(AddIngredientSection, itemID, state)
    if db.showDarkmoon then
        Section(AddDarkmoonSection, itemID)
    end
    return #lines > 0 and lines or false
end

-- What the held keys show right now. slot: one number per distinct content (cache key)
local function GetDisplayState()
    local db = ns.db
    local held = {
        SHIFT = IsShiftKeyDown(),
        CTRL = IsControlKeyDown and IsControlKeyDown(),
        ALT = IsAltKeyDown and IsAltKeyDown(),
    }
    local function Active(mode)
        return mode == "ALWAYS" or held[mode] or false
    end
    local state = {
        full = Active(db.showFull),
        list = Active(db.showList),
        unknown = Active(db.showUnknown),
        others = Active(db.showOthers),
    }
    state.slot = (state.full and 1 or 0) + (state.list and 2 or 0) + (state.unknown and 4 or 0) + (state.others and 8 or 0)
    return state
end

-- Appends the lines to a tooltip. Returns: true if anything was appended.
function ns.AddTooltipLines(tooltip, itemID)
    if not itemID then return false end
    local state = GetDisplayState()
    local slot = state.slot
    local entry = cache[itemID]
    if not entry then
        entry = {}
        cache[itemID] = entry
    end
    local cached = entry[slot]
    if not cached or (IsVolatile() and GetTime() - cached.time > VOLATILE_CACHE_SECONDS) then
        cached = { lines = BuildLines(itemID, state), time = GetTime() }
        entry[slot] = cached
    end
    local lines = cached.lines
    if not lines then return false end

    tooltip:AddLine(" ")
    for i = 1, #lines do
        tooltip:AddLine(lines[i], 1, 1, 1)
    end
    return true
end

-- A used key changes the content -> rebuild the open item tooltips immediately
ns.RegisterEvent("MODIFIER_STATE_CHANGED", function(_, key)
    local db = ns.db
    key = type(key) == "string" and key:match("^[LR](%u+)$") -- "LCTRL" -> "CTRL"
    if not (db and key) then return end
    if key ~= db.showFull and key ~= db.showList and key ~= db.showUnknown and key ~= db.showOthers then return end
    RefreshItemTooltips()
end)

TooltipDataProcessor.AddTooltipPostCall(Enum.TooltipDataType.Item, function(tooltip, data)
    if tooltip ~= GameTooltip and tooltip ~= ItemRefTooltip then return end
    local itemID = data and data.id
    if itemID == nil or (issecretvalue and issecretvalue(itemID)) then return end
    if ns.AddTooltipLines(tooltip, itemID) then
        tooltip:Show()
    end
end)
