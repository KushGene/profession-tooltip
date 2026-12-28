-- UI/ConfigWindow.lua
-- Settings window: tabs on the left, live preview on the right.
local _, ns = ...
local L = ns.L
local Widgets = ns.Widgets

local WIDTH, HEIGHT = 820, 680
local HEADER_HEIGHT = 52
local LEFT_X, LEFT_WIDTH = 22, 390
local RIGHT_X = LEFT_X + LEFT_WIDTH + 36
local CONTENT_Y = -HEADER_HEIGHT - 48
local VIEW_HEIGHT = HEIGHT + CONTENT_Y - 20

local MAX_LINE_VALUES = { 5, 8, 10, 15, 20, 30, 0 }
local HEADER_STYLES = { "full", "icon", "name" }
local HEADER_STYLE_LABELS = { full = "STYLE_FULL", icon = "STYLE_ICON", name = "STYLE_NAME" }
local UNKNOWN_FILTERS = { "all", "learnable", "noGray" }
local UNKNOWN_FILTER_LABELS = { all = "FILTER_ALL", learnable = "FILTER_LEARNABLE", noGray = "FILTER_NO_GRAY" }
local RECIPE_SORTS = { "skill", "price" }
local RECIPE_SORT_LABELS = { skill = "SORT_SKILL", price = "SORT_PRICE" }
local DISPLAY_MODES = { "ALWAYS", "SHIFT", "CTRL", "ALT", "NEVER" }
local UNKNOWN_MODES = { "ALWAYS", "SHIFT", "CTRL", "ALT" }
local KEY_MODES = { "SHIFT", "CTRL", "ALT" }
local DISPLAY_MODE_LABELS = { ALWAYS = "MODE_ALWAYS", SHIFT = "KEY_SHIFT", CTRL = "KEY_CTRL", ALT = "KEY_ALT", NEVER = "MODE_NEVER" }
local MAX_CHARACTER_ROWS = 4 -- more pages instead of more rows: the Extras tab is full

local window
local columns = {}
local Refresh -- forward declaration, defined below

local function Option(key, label, desc, enabled, indent)
    return {
        key = key,
        label = L[label],
        desc = L[desc],
        get = function() return ns.db[key] end,
        set = function(value) ns.SetOption(key, value) end,
        enabled = enabled,
        indent = indent,
        isNew = ns.NEW_OPTIONS and ns.NEW_OPTIONS[key] and function() return ns.IsOptionNew(key) end or nil,
    }
end

-- Always, while holding a key, or never
local function DisplayMode(key, label, values, enabled)
    local option = Option(key, label, label .. "_DESC", enabled)
    option.values = values
    option.format = function(value) return L[DISPLAY_MODE_LABELS[value]] end
    return option
end

local function IsDetailed()
    return ns.db.showList ~= "NEVER"
end

local function IsSkillShown()
    return IsDetailed() and ns.db.showSkill
end

local function AreOthersHidden()
    return ns.db.showOthers ~= "ALWAYS"
end

-- "Not scanned yet: Alchemy, Herbalism" or nil
local function GetScanNotice()
    local names = ns.GetUnscannedProfessionNames()
    if #names > 0 then
        return string.format(L["SCAN_PENDING"], table.concat(names, ", "))
    end
end

-- ----------------------------------------------------------------------------
-- Tabs
-- ----------------------------------------------------------------------------
local function BuildTooltipTab(page)
    local col = Widgets.NewColumn(page, 0, 0, LEFT_WIDTH)
    col:Header(L["SECTION_DISPLAY"])
    col:Choice(DisplayMode("showList", "OPT_SHOW_LIST", DISPLAY_MODES))
    col:Choice(DisplayMode("showUnknown", "OPT_SHOW_UNKNOWN", UNKNOWN_MODES, IsDetailed))
    col:Choice(DisplayMode("showFull", "OPT_SHOW_FULL", KEY_MODES, IsDetailed))
    col:Choice(DisplayMode("showOthers", "OPT_SHOW_OTHERS", DISPLAY_MODES))
    col:Check(Option("showOtherProfessionIcons", "OPT_OTHER_ICONS", "OPT_OTHER_ICONS_DESC", AreOthersHidden, true))
    col:Header(L["SECTION_RECIPES"])
    col:Check(Option("bestRecipeOnly", "OPT_BEST_RECIPE", "OPT_BEST_RECIPE_DESC", IsDetailed))
    col:Check(Option("onlyCraftable", "OPT_ONLY_CRAFTABLE", "OPT_ONLY_CRAFTABLE_DESC", IsDetailed))
    local sortOption = Option("recipeSort", "OPT_RECIPE_SORT", "OPT_RECIPE_SORT_DESC", IsDetailed)
    sortOption.values = RECIPE_SORTS
    sortOption.format = function(value) return L[RECIPE_SORT_LABELS[value]] end
    col:Choice(sortOption)
    col:Check(Option("showSkill", "OPT_SKILL", "OPT_SKILL_DESC", IsDetailed))
    col:Check(Option("showSkillKnown", "OPT_SKILL_KNOWN", "OPT_SKILL_KNOWN_DESC", IsSkillShown, true))
    col:Check(Option("showReagentCount", "OPT_REAGENT_COUNT", "OPT_REAGENT_COUNT_DESC", IsDetailed))
    col:Check(Option("groupByKnown", "OPT_GROUP_KNOWN", "OPT_GROUP_KNOWN_DESC", IsDetailed))
    col:Choice({
        label = L["OPT_MAX_LINES"],
        desc = L["OPT_MAX_LINES_DESC"],
        values = MAX_LINE_VALUES,
        format = function(value) return value == 0 and L["UNLIMITED"] or tostring(value) end,
        get = function() return ns.db.maxLinesPerProfession end,
        set = function(value) ns.SetOption("maxLinesPerProfession", value) end,
    })
    col:Choice({
        label = L["OPT_UNKNOWN_FILTER"],
        desc = L["OPT_UNKNOWN_FILTER_DESC"],
        values = UNKNOWN_FILTERS,
        format = function(value) return L[UNKNOWN_FILTER_LABELS[value]] end,
        get = function() return ns.db.unknownFilter end,
        set = function(value) ns.SetOption("unknownFilter", value) end,
    })
    col:Check(Option("hideTrivialKnownOnShift", "OPT_HIDE_TRIVIAL", "OPT_HIDE_TRIVIAL_DESC", IsDetailed))
    return col
end

local function BuildDesignTab(page)
    local col = Widgets.NewColumn(page, 0, 0, LEFT_WIDTH)
    col:Header(L["SECTION_HEADER"])
    col:Choice({
        label = L["OPT_HEADER_STYLE"],
        desc = L["OPT_HEADER_STYLE_DESC"],
        values = HEADER_STYLES,
        format = function(value) return L[HEADER_STYLE_LABELS[value]] end,
        get = function() return ns.db.headerStyle end,
        set = function(value) ns.SetOption("headerStyle", value) end,
    })
    col:Check(Option("showProfessionRank", "OPT_SHOW_RANK", "OPT_SHOW_RANK_DESC"))
    col:Check(Option("showKnownCount", "OPT_SHOW_KNOWN_COUNT", "OPT_SHOW_KNOWN_COUNT_DESC"))
    col:Space(6)
    col:Header(L["SECTION_LAYOUT"])
    col:Check(Option("spacing", "OPT_SPACING", "OPT_SPACING_DESC", IsDetailed))
    col:Check(Option("showHints", "OPT_HINTS", "OPT_HINTS_DESC"))
    col:Header(L["SECTION_RECIPE_COLORS"])
    col:Check(Option("showSkillDifficulty", "OPT_SKILL_DIFFICULTY", "OPT_SKILL_DIFFICULTY_DESC"))
    col:Check(Option("showUnlearnedDifficulty", "OPT_UNLEARNED_DIFFICULTY", "OPT_UNLEARNED_DIFFICULTY_DESC"))
    return col
end

local function CreateProfessionRow(page, col, profession)
    local row = CreateFrame("CheckButton", nil, page, "UICheckButtonTemplate")
    row:SetSize(22, 22)
    row:SetPoint("TOPLEFT", col.x, col.y + 2)
    row:SetHitRectInsets(0, -(col.width - 22), 0, 0)

    local icon = page:CreateTexture(nil, "ARTWORK")
    icon:SetSize(18, 18)
    icon:SetPoint("LEFT", row, "RIGHT", 4, 0)
    icon:SetTexture(profession.icon)
    icon:SetTexCoord(0.08, 0.92, 0.08, 0.92)

    local name = page:CreateFontString(nil, "ARTWORK", "GameFontHighlight")
    name:SetPoint("LEFT", icon, "RIGHT", 6, 0)
    name:SetText(ns.GetProfessionName(profession.id))

    local rankText = page:CreateFontString(nil, "ARTWORK", "GameFontHighlightSmall")
    rankText:SetPoint("RIGHT", page, "TOPLEFT", col.x + col.width, col.y - 9)

    row:SetScript("OnClick", function(button)
        ns.SetProfessionEnabled(profession.id, button:GetChecked() and true or false)
    end)

    local item = {}
    function item.Refresh()
        local enabled = not ns.db.disabledProfessions[profession.id]
        local owned = ns.HasProfession(profession.id)
        row:SetChecked(enabled)
        -- Dimmed if the recipes never appear: deselected, or not learned and other professions are off
        local active = enabled and (owned or ns.db.showOthers ~= "NEVER")
        name:SetFontObject(active and "GameFontHighlight" or "GameFontDisable")
        icon:SetDesaturated(not active)
        local rank, maxRank = ns.GetProfessionRank(profession.id)
        rankText:SetText(rank and ("|cffffd100" .. rank .. "|r / " .. maxRank) or ("|cff808080" .. L["NOT_LEARNED"] .. "|r"))
    end
    col:Add(item, 25)
end

local function BuildProfessionsTab(page)
    local col = Widgets.NewColumn(page, 0, 0, LEFT_WIDTH)
    col:Header(L["SECTION_FILTER"])
    col:Check(Option("showUnownedRequirements", "OPT_UNOWNED_REQUIREMENTS", "OPT_UNOWNED_REQUIREMENTS_DESC"))
    col:Header(L["SECTION_PROFESSION_LIST"])
    for _, profession in ipairs(ns.Professions) do
        CreateProfessionRow(page, col, profession)
    end
    return col
end

local function IsCraftedShown()
    return ns.db.showCraftedBy
end

-- One row of the alt list: name, profession icons, delete button
local function CreateCharacterRow(page, col, index)
    local y = col.y - (index - 1) * 22
    local name = page:CreateFontString(nil, "ARTWORK", "GameFontHighlight")
    name:SetPoint("TOPLEFT", col.x, y)

    local icons = page:CreateFontString(nil, "ARTWORK", "GameFontHighlight")
    icons:SetPoint("LEFT", name, "RIGHT", 8, 0)

    local delete = CreateFrame("Button", nil, page, "UIPanelButtonTemplate")
    delete:SetSize(22, 18)
    delete:SetText("×")
    delete:SetPoint("TOPRIGHT", page, "TOPLEFT", col.x + col.width, y + 3)

    local row = {}
    function row.Set(character)
        name:SetShown(character ~= nil)
        icons:SetShown(character ~= nil)
        delete:SetShown(character ~= nil and not character.isPlayer)
        if not character then return end
        name:SetText(character.colored .. (character.isPlayer and (" |cff888888" .. L["CURRENT_CHARACTER"] .. "|r") or ""))
        local parts = {}
        for _, profession in ipairs(ns.Professions) do
            local info = character.entry.professions and character.entry.professions[profession.id]
            if info then
                parts[#parts + 1] = "|T" .. profession.icon .. ":14:14:0:0:64:64:5:59:5:59|t" .. info.rank
            end
        end
        icons:SetText(table.concat(parts, "  "))
        delete:SetScript("OnClick", function() ns.DeleteCharacter(character.key) end)
    end
    return row
end

local function BuildExtrasTab(page)
    local col = Widgets.NewColumn(page, 0, 0, LEFT_WIDTH)
    col:Header(L["SECTION_EXTRAS"])
    col:Check(Option("showAltKnown", "OPT_ALT_KNOWN", "OPT_ALT_KNOWN_DESC"))
    col:Check(Option("showRecipeItemInfo", "OPT_RECIPE_ITEMS", "OPT_RECIPE_ITEMS_DESC"))
    col:Check(Option("showRecipeVendorPrice", "OPT_RECIPE_VENDOR_PRICE", "OPT_RECIPE_VENDOR_PRICE_DESC"))
    col:Check(Option("showCraftedBy", "OPT_CRAFTED_BY", "OPT_CRAFTED_BY_DESC"))
    col:Check(Option("showCraftedReagents", "OPT_CRAFTED_REAGENTS", "OPT_CRAFTED_REAGENTS_DESC", IsCraftedShown, true))
    col:Check(Option("showStockCount", "OPT_STOCK", "OPT_STOCK_DESC", IsDetailed))
    col:Check(Option("showRecipeValue", "OPT_VALUE", "OPT_VALUE_DESC", ns.IsAuctionatorAvailable))
    col:Check(Option("showCraftCost", "OPT_CRAFT_COST", "OPT_CRAFT_COST_DESC", ns.IsAuctionatorAvailable))
    col:Check(Option("showDarkmoon", "OPT_DARKMOON", "OPT_DARKMOON_DESC"))
    col:Space(6)
    col:Header(L["SECTION_CHARACTERS"])
    col:Check(Option("showSurname", "OPT_SURNAME", "OPT_SURNAME_DESC"))

    local rows = {}
    for i = 1, MAX_CHARACTER_ROWS do
        rows[i] = CreateCharacterRow(page, col, i)
    end
    local previous = CreateFrame("Button", nil, page, "UIPanelButtonTemplate")
    previous:SetSize(24, 20)
    previous:SetText("<")
    previous:SetPoint("TOPLEFT", col.x, col.y - MAX_CHARACTER_ROWS * 22)
    local counter = page:CreateFontString(nil, "ARTWORK", "GameFontDisableSmall")
    counter:SetPoint("LEFT", previous, "RIGHT", 8, 0)
    local nextButton = CreateFrame("Button", nil, page, "UIPanelButtonTemplate")
    nextButton:SetSize(24, 20)
    nextButton:SetText(">")
    nextButton:SetPoint("LEFT", counter, "RIGHT", 8, 0)

    local currentPage = 1
    local item = {}
    function item.Refresh()
        local characters = ns.GetCharacters()
        local pageCount = math.max(1, math.ceil(#characters / MAX_CHARACTER_ROWS))
        currentPage = math.min(currentPage, pageCount)
        for i, row in ipairs(rows) do
            row.Set(characters[(currentPage - 1) * MAX_CHARACTER_ROWS + i])
        end
        previous:SetShown(pageCount > 1)
        counter:SetShown(pageCount > 1)
        nextButton:SetShown(pageCount > 1)
        counter:SetText(currentPage .. " / " .. pageCount)
        previous:SetEnabled(currentPage > 1)
        nextButton:SetEnabled(currentPage < pageCount)
    end
    previous:SetScript("OnClick", function()
        currentPage = math.max(1, currentPage - 1)
        item.Refresh()
    end)
    nextButton:SetScript("OnClick", function()
        currentPage = currentPage + 1
        item.Refresh()
    end)
    col:Add(item, MAX_CHARACTER_ROWS * 22 + 24)
    return col
end

local function BuildGeneralTab(page)
    local col = Widgets.NewColumn(page, 0, 0, LEFT_WIDTH)
    col:Header(L["SECTION_GENERAL"])
    col:Check({
        label = L["OPT_MINIMAP"],
        desc = L["OPT_MINIMAP_DESC"],
        get = function() return ns.db.minimap.show end,
        set = function(value)
            ns.db.minimap.show = value
            ns.Fire("SETTINGS_CHANGED", "minimap")
        end,
    })
    col:Space(6)
    col:Header(L["SECTION_DATA"])

    local stats = page:CreateFontString(nil, "ARTWORK", "GameFontHighlight")
    stats:SetPoint("TOPLEFT", col.x, col.y)
    stats:SetWidth(col.width)
    stats:SetJustifyH("LEFT")

    local scanNotice = page:CreateFontString(nil, "ARTWORK", "GameFontNormalSmall")
    scanNotice:SetPoint("TOPLEFT", stats, "BOTTOMLEFT", 0, -6)
    scanNotice:SetWidth(col.width)
    scanNotice:SetJustifyH("LEFT")

    local dbInfo = page:CreateFontString(nil, "ARTWORK", "GameFontDisableSmall")
    dbInfo:SetPoint("TOPLEFT", scanNotice, "BOTTOMLEFT", 0, -6)

    local reset = CreateFrame("Button", nil, page, "UIPanelButtonTemplate")
    reset:SetSize(200, 24)
    reset:SetPoint("TOPLEFT", dbInfo, "BOTTOMLEFT", 0, -12)
    reset:SetText(L["RESET_SCAN"])
    reset:SetScript("OnClick", function()
        StaticPopup_Show("PROFESSIONTOOLTIP_RESET_SCAN")
    end)

    local slashHint = page:CreateFontString(nil, "ARTWORK", "GameFontDisableSmall")
    slashHint:SetPoint("TOPLEFT", reset, "BOTTOMLEFT", 0, -18)
    slashHint:SetText(L["SLASH_HINT"])

    local item = {}
    function item.Refresh()
        local recipes, professions = 0, {}
        for spellID in pairs(ns.char.known) do
            local _, professionID = ns.GetRecipe(spellID)
            if professionID then
                recipes = recipes + 1
                professions[professionID] = true
            end
        end
        local professionCount = 0
        for _ in pairs(professions) do professionCount = professionCount + 1 end
        stats:SetText(recipes > 0 and string.format(L["SCAN_STATS"], recipes, professionCount) or L["SCAN_NONE"])
        scanNotice:SetText(GetScanNotice() or "")
        dbInfo:SetText(string.format(L["DATA_INFO"], ns.GetDatabaseStats()) .. "\n" .. string.format(L["TRAINER_INFO"], ns.GetTrainerSkillCount()))
    end
    col:Add(item, 150)

    -- Migration from CookingTooltip/AlchemyTooltip
    col:Header(L["SECTION_LEGACY"])
    col:Check(Option("legacyCheck", "OPT_LEGACY_CHECK", "OPT_LEGACY_CHECK_DESC"))

    local legacyStatus = page:CreateFontString(nil, "ARTWORK", "GameFontHighlightSmall")
    legacyStatus:SetPoint("TOPLEFT", col.x, col.y)
    legacyStatus:SetWidth(col.width)
    legacyStatus:SetJustifyH("LEFT")

    local import = CreateFrame("Button", nil, page, "UIPanelButtonTemplate")
    import:SetSize(185, 24)
    import:SetPoint("TOPLEFT", legacyStatus, "BOTTOMLEFT", 0, -8)
    import:SetText(L["LEGACY_IMPORT"])
    import:SetScript("OnClick", ns.ImportLegacySettings)

    local disable = CreateFrame("Button", nil, page, "UIPanelButtonTemplate")
    disable:SetSize(185, 24)
    disable:SetPoint("LEFT", import, "RIGHT", 8, 0)
    disable:SetText(L["LEGACY_DISABLE"])
    disable:SetScript("OnClick", ns.DisableLegacyAddons)

    local legacy = {}
    function legacy.Refresh()
        local loaded = ns.GetLoadedLegacyAddons()
        legacyStatus:SetText(#loaded > 0 and string.format(L["LEGACY_ACTIVE"], table.concat(loaded, ", ")) or L["LEGACY_NONE"])
        import:SetEnabled(#loaded > 0)
        disable:SetEnabled(#loaded > 0)
    end
    col:Add(legacy, 60)
    return col
end

local TABS = {
    { label = "TAB_TOOLTIP", build = BuildTooltipTab },
    { label = "TAB_DESIGN", build = BuildDesignTab },
    { label = "TAB_PROFESSIONS", build = BuildProfessionsTab },
    { label = "TAB_EXTRAS", build = BuildExtrasTab },
    { label = "TAB_GENERAL", build = BuildGeneralTab },
}

-- ----------------------------------------------------------------------------
-- Preview
-- ----------------------------------------------------------------------------
local PREVIEW_RECIPES = {
    { profession = 185, item = 6325 },  -- Recipe: Brilliant Smallfish (Cooking, both factions)
    { profession = 171, item = 5640 },  -- Recipe: Rage Potion (Alchemy, both factions)
    { profession = 129, item = 16112 }, -- Manual: Heavy Silk Bandage (First Aid, both factions)
}

local function GetPreviewRecipe()
    for _, entry in ipairs(PREVIEW_RECIPES) do
        if ns.IsProfessionShown(entry.profession) then return entry.item end
    end
    for _, entry in ipairs(PREVIEW_RECIPES) do
        if not ns.db.disabledProfessions[entry.profession] then return entry.item end
    end
    return PREVIEW_RECIPES[1].item
end

-- Sample reagents of the professions shown in the tooltip (otherwise of all professions), plus a sample vendor recipe
local function GetPreviewItems()
    local items, seen = {}, {}
    local function Collect(onlyShown)
        for _, profession in ipairs(ns.Professions) do
            local itemID = profession.previewItem
            if not seen[itemID] and (not onlyShown or ns.IsProfessionShown(profession.id)) then
                seen[itemID] = true
                items[#items + 1] = itemID
            end
        end
    end
    Collect(true)
    if #items == 0 then
        Collect(false)
    end
    local recipeItem = GetPreviewRecipe()
    if recipeItem and not seen[recipeItem] then
        items[#items + 1] = recipeItem
    end
    return items
end

local function IndexOf(list, value)
    for i, v in ipairs(list) do
        if v == value then return i end
    end
end

local function CreatePreview(parent)
    local preview = {}

    local header = Widgets.NewColumn(parent, RIGHT_X, -HEADER_HEIGHT - 20, WIDTH - RIGHT_X - 22)
    header:Header(L["PREVIEW"])

    local nextButton = CreateFrame("Button", nil, parent, "UIPanelButtonTemplate")
    nextButton:SetSize(24, 20)
    nextButton:SetText(">")
    nextButton:SetPoint("TOPRIGHT", -22, -HEADER_HEIGHT - 14)

    local prevButton = CreateFrame("Button", nil, parent, "UIPanelButtonTemplate")
    prevButton:SetSize(24, 20)
    prevButton:SetText("<")
    prevButton:SetPoint("RIGHT", nextButton, "LEFT", -4, 0)

    local counter = parent:CreateFontString(nil, "ARTWORK", "GameFontDisableSmall")
    counter:SetPoint("RIGHT", prevButton, "LEFT", -6, 0)

    local box = CreateFrame("Frame", nil, parent, "BackdropTemplate")
    box:SetPoint("TOPLEFT", RIGHT_X, CONTENT_Y)
    box:SetPoint("BOTTOMRIGHT", -22, 46)
    Widgets.Backdrop(box, { 0, 0, 0, 0.35 }, { 1, 1, 1, 0.08 })

    local emptyText = box:CreateFontString(nil, "ARTWORK", "GameFontDisableSmall")
    emptyText:SetPoint("BOTTOMLEFT", 10, 10)
    emptyText:SetPoint("BOTTOMRIGHT", -10, 10)
    emptyText:SetJustifyH("LEFT")
    emptyText:SetText(L["PREVIEW_EMPTY"])

    local hint = parent:CreateFontString(nil, "ARTWORK", "GameFontDisableSmall")
    hint:SetPoint("TOPLEFT", box, "BOTTOMLEFT", 2, -8)
    hint:SetText(L["PREVIEW_HINT"])

    -- Hint while own profession windows haven't been scanned yet
    local scanNotice = box:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
    scanNotice:SetPoint("BOTTOMLEFT", emptyText, "TOPLEFT", 0, 8)
    scanNotice:SetPoint("BOTTOMRIGHT", emptyText, "TOPRIGHT", 0, 8)
    scanNotice:SetJustifyH("LEFT")

    local tooltip = CreateFrame("GameTooltip", "ProfessionTooltipPreview", box, "GameTooltipTemplate")
    tooltip:SetScale(0.9)

    function preview.Render()
        -- Rebuild the list (filters/professions may have changed), keep the current item if possible
        local items = GetPreviewItems()
        local index = IndexOf(items, preview.itemID) or 1
        local itemID = items[index]
        preview.itemID = itemID
        counter:SetText(index .. " / " .. #items)
        prevButton:SetEnabled(#items > 1)
        nextButton:SetEnabled(#items > 1)
        tooltip:SetOwner(box, "ANCHOR_NONE")
        tooltip:ClearAllPoints()
        tooltip:SetPoint("TOPLEFT", box, "TOPLEFT", 8, -8)
        tooltip:SetItemByID(itemID)
        local hasLines = ns.AddTooltipLines(tooltip, itemID)
        emptyText:SetText(hasLines and "" or L["PREVIEW_EMPTY"])
        scanNotice:SetText(GetScanNotice() or "")
        tooltip:Show()
    end

    local function Step(delta)
        local items = GetPreviewItems()
        local index = IndexOf(items, preview.itemID) or 1
        preview.itemID = items[(index - 1 + delta) % #items + 1]
        preview.Render()
    end
    prevButton:SetScript("OnClick", function() Step(-1) end)
    nextButton:SetScript("OnClick", function() Step(1) end)

    return preview
end

-- ----------------------------------------------------------------------------
-- Window
-- ----------------------------------------------------------------------------
local function CreateHeader(frame)
    local header = CreateFrame("Frame", nil, frame, "BackdropTemplate")
    header:SetPoint("TOPLEFT", 1, -1)
    header:SetPoint("TOPRIGHT", -1, -1)
    header:SetHeight(HEADER_HEIGHT)
    Widgets.Backdrop(header, { 0.12, 0.09, 0.06, 1 }, { 0, 0, 0, 0 })

    local accent = header:CreateTexture(nil, "ARTWORK")
    accent:SetColorTexture(Widgets.ACCENT[1], Widgets.ACCENT[2], Widgets.ACCENT[3], 0.7)
    accent:SetHeight(2)
    accent:SetPoint("BOTTOMLEFT")
    accent:SetPoint("BOTTOMRIGHT")

    local icon = header:CreateTexture(nil, "ARTWORK")
    icon:SetSize(34, 34)
    icon:SetPoint("LEFT", 14, 0)
    icon:SetTexture(ns.ICON)
    icon:SetTexCoord(0.08, 0.92, 0.08, 0.92)

    local title = header:CreateFontString(nil, "ARTWORK", "GameFontNormalLarge")
    title:SetPoint("TOPLEFT", icon, "TOPRIGHT", 10, -2)
    title:SetText("Profession Tooltip")

    local version = header:CreateFontString(nil, "ARTWORK", "GameFontDisableSmall")
    version:SetPoint("LEFT", title, "RIGHT", 8, -1)
    version:SetText(ns.version ~= "" and ("v" .. ns.version) or "")

    local subtitle = header:CreateFontString(nil, "ARTWORK", "GameFontHighlightSmall")
    subtitle:SetPoint("TOPLEFT", title, "BOTTOMLEFT", 0, -3)
    subtitle:SetText(L["SUBTITLE"])

    local close = CreateFrame("Button", nil, header, "UIPanelCloseButton")
    close:SetPoint("RIGHT", -6, 0)
    close:SetScript("OnClick", function() frame:Hide() end)

    local recipes = CreateFrame("Button", nil, header, "UIPanelButtonTemplate")
    recipes:SetSize(190, 22)
    recipes:SetPoint("RIGHT", close, "LEFT", -8, 0)
    recipes:SetText(L["RECIPES_TITLE"])
    recipes:SetScript("OnClick", function() ns.ToggleRecipeWindow() end)
end

local function CreateTabs(frame)
    local buttons, scrolls, sliders = {}, {}, {}
    local activeTab

    local function HasNewOptions(index)
        local col = columns[index]
        if not (col and col.newKeys) then return false end
        for _, key in ipairs(col.newKeys) do
            if ns.IsOptionNew(key) then
                return true
            end
        end
        return false
    end

    local function UpdateTabDots()
        for i, button in ipairs(buttons) do
            button.newDot:SetShown(HasNewOptions(i))
        end
    end

    local function MarkTabSeen(index)
        local col = index and columns[index]
        if not (col and col.newKeys) then return end
        local changed = false
        for _, key in ipairs(col.newKeys) do
            if ns.IsOptionNew(key) then
                ns.MarkOptionSeen(key)
                changed = true
            end
        end
        if changed then
            col:Refresh()
            UpdateTabDots()
        end
    end

    local function Select(index)
        if activeTab and activeTab ~= index and frame:IsShown() then
            MarkTabSeen(activeTab)
        end
        activeTab = index
        ns.db.lastTab = index
        for i, button in ipairs(buttons) do
            local selected = (i == index)
            scrolls[i]:SetShown(selected)
            sliders[i]:SetShown(selected and sliders[i].maxScroll > 0)
            button.underline:SetShown(selected)
            button.text:SetFontObject(selected and "GameFontHighlight" or "GameFontNormal")
        end
    end

    local x = LEFT_X
    for i, tab in ipairs(TABS) do
        local button = CreateFrame("Button", nil, frame)
        button.text = button:CreateFontString(nil, "ARTWORK", "GameFontNormal")
        button.text:SetPoint("CENTER")
        button.text:SetText(L[tab.label])
        button:SetSize(button.text:GetStringWidth() + 18, 26)
        button:SetPoint("TOPLEFT", x, -HEADER_HEIGHT - 12)
        button:SetHighlightTexture("Interface\\Buttons\\WHITE8x8")
        button:GetHighlightTexture():SetVertexColor(1, 1, 1, 0.06)
        button.underline = button:CreateTexture(nil, "ARTWORK")
        button.underline:SetColorTexture(unpack(Widgets.ACCENT))
        button.underline:SetHeight(2)
        button.underline:SetPoint("BOTTOMLEFT")
        button.underline:SetPoint("BOTTOMRIGHT")
        button.newDot = button:CreateTexture(nil, "ARTWORK")
        button.newDot:SetSize(6, 6)
        button.newDot:SetPoint("TOPRIGHT", -3, -3)
        button.newDot:SetColorTexture(unpack(Widgets.ACCENT))
        button.newDot:Hide()
        button:SetScript("OnClick", function() Select(i) end)
        x = x + button:GetWidth() + 2
        buttons[i] = button

        local scroll = CreateFrame("ScrollFrame", nil, frame)
        scroll:SetPoint("TOPLEFT", LEFT_X, CONTENT_Y)
        scroll:SetSize(LEFT_WIDTH, VIEW_HEIGHT)
        scroll:EnableMouseWheel(true)

        local page = CreateFrame("Frame", nil, scroll)
        local col = tab.build(page)
        columns[#columns + 1] = col
        local contentHeight = math.max(VIEW_HEIGHT, -col.y + 8)
        page:SetSize(LEFT_WIDTH, contentHeight)
        scroll:SetScrollChild(page)

        local maxScroll = math.max(0, contentHeight - VIEW_HEIGHT)
        local slider = CreateFrame("Slider", nil, frame)
        slider:SetOrientation("VERTICAL")
        slider:SetWidth(6)
        slider:SetPoint("TOPLEFT", LEFT_X + LEFT_WIDTH + 6, CONTENT_Y)
        slider:SetHeight(VIEW_HEIGHT)
        slider:SetThumbTexture("Interface\\Buttons\\WHITE8x8")
        local thumb = slider:GetThumbTexture()
        thumb:SetSize(6, 36)
        thumb:SetVertexColor(Widgets.ACCENT[1], Widgets.ACCENT[2], Widgets.ACCENT[3], 0.7)
        slider:SetMinMaxValues(0, maxScroll)
        slider:SetValueStep(1)
        slider:SetValue(0)
        slider.maxScroll = maxScroll
        slider:SetScript("OnValueChanged", function(_, value)
            scroll:SetVerticalScroll(value)
        end)
        scroll:SetScript("OnMouseWheel", function(_, delta)
            local nextValue = math.max(0, math.min(maxScroll, slider:GetValue() - delta * 28))
            slider:SetValue(nextValue)
        end)
        scrolls[i] = scroll
        sliders[i] = slider
    end

    local tabLine = Widgets.Line(frame, 0.08)
    tabLine:SetHeight(1)
    tabLine:SetPoint("TOPLEFT", LEFT_X, -HEADER_HEIGHT - 38)
    tabLine:SetWidth(LEFT_WIDTH)

    frame.UpdateTabDots = UpdateTabDots
    frame.MarkActiveTabSeen = function() MarkTabSeen(activeTab) end
    Select(TABS[ns.db.lastTab] and ns.db.lastTab or 1) -- lastTab may be missing or out of range
end

local function CreateWindow()
    local frame = CreateFrame("Frame", "ProfessionTooltipConfigFrame", UIParent, "BackdropTemplate")
    frame:SetSize(WIDTH, HEIGHT)
    frame:SetPoint("CENTER")
    Widgets.KeepBelowMap(frame)
    frame:SetToplevel(true)
    frame:SetClampedToScreen(true)
    frame:SetMovable(true)
    frame:EnableMouse(true)
    frame:RegisterForDrag("LeftButton")
    frame:SetScript("OnDragStart", frame.StartMoving)
    frame:SetScript("OnDragStop", frame.StopMovingOrSizing)
    Widgets.Backdrop(frame, { 0.05, 0.05, 0.06, 0.96 }, { 0.30, 0.30, 0.33, 1 })
    tinsert(UISpecialFrames, "ProfessionTooltipConfigFrame") -- ESC closes the window

    CreateHeader(frame)
    CreateTabs(frame)

    local divider = Widgets.Line(frame, 0.08)
    divider:SetWidth(1)
    divider:SetPoint("TOPLEFT", RIGHT_X - 18, -HEADER_HEIGHT - 12)
    divider:SetPoint("BOTTOMLEFT", RIGHT_X - 18, 20)

    frame.preview = CreatePreview(frame)
    frame:Hide()
    frame:SetScript("OnShow", function() Refresh() end)
    frame:SetScript("OnHide", function() frame.MarkActiveTabSeen() end)
    return frame
end

Refresh = function()
    if not (window and window:IsShown()) then return end
    for _, col in ipairs(columns) do
        col:Refresh()
    end
    window.UpdateTabDots()
    window.preview.Render()
end

function ns.ToggleConfigWindow()
    if not window then
        window = CreateWindow()
    end
    window:SetShown(not window:IsShown())
end

function ns.OpenConfigWindow()
    if not (window and window:IsShown()) then
        ns.ToggleConfigWindow()
    end
end

ns.On("SETTINGS_CHANGED", Refresh)
ns.On("DATA_CHANGED", Refresh)
-- Update the preview live: held keys and item data loaded later
local function RenderPreview()
    if window and window:IsShown() then
        window.preview.Render()
    end
end
ns.RegisterEvent("MODIFIER_STATE_CHANGED", RenderPreview)
-- Only the previewed item itself; its reagent names arrive via TOOLTIP_REFRESH
ns.RegisterEvent("GET_ITEM_INFO_RECEIVED", function(_, itemID)
    if window and window.preview.itemID == itemID then
        RenderPreview()
    end
end)
ns.On("TOOLTIP_REFRESH", RenderPreview)

StaticPopupDialogs["PROFESSIONTOOLTIP_RESET_SCAN"] = {
    text = L["RESET_SCAN_CONFIRM"],
    button1 = YES,
    button2 = NO,
    OnAccept = ns.ResetCharacterData,
    timeout = 0,
    whileDead = true,
    hideOnEscape = true,
    preferredIndex = 3,
}

SLASH_PROFESSIONTOOLTIP1 = "/pt"
SLASH_PROFESSIONTOOLTIP2 = "/proftip"
SlashCmdList["PROFESSIONTOOLTIP"] = function(message)
    local command = (message or ""):lower():match("^%s*(%S*)")
    if command == "recipes" or command == "missing" then
        ns.ToggleRecipeWindow()
    else
        ns.ToggleConfigWindow()
    end
end
