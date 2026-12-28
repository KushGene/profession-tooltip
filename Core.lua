-- Core.lua
-- Namespace, event bus, internal messages, SavedVariables and small helpers.
local addonName, ns = ...

ns.name = addonName
ns.version = (C_AddOns and C_AddOns.GetAddOnMetadata(addonName, "Version")) or ""
if ns.version:find("@", 1, true) then
    ns.version = "dev" -- loaded straight from the repository (the packager hasn't filled in the version yet)
else
    ns.version = ns.version:gsub("^v", "") -- the packager fills in the tag, e.g. "v1.0.0"
end
ns.ICON = "Interface\\Icons\\INV_Scroll_03"

-- ----------------------------------------------------------------------------
-- Event bus (WoW events) and internal messages
-- ----------------------------------------------------------------------------
local eventFrame = CreateFrame("Frame")
local eventHandlers = {}

-- One erroring handler must not stop the others (errors still reach the default error handler)
local CallHandler = securecallfunction or function(handler, ...) return handler(...) end

function ns.RegisterEvent(event, handler)
    local list = eventHandlers[event]
    if not list then
        list = {}
        eventHandlers[event] = list
        -- pcall: unknown events throw an error on the retail engine
        pcall(eventFrame.RegisterEvent, eventFrame, event)
    end
    list[#list + 1] = handler
end

eventFrame:SetScript("OnEvent", function(_, event, ...)
    local list = eventHandlers[event]
    for i = 1, #list do
        CallHandler(list[i], event, ...)
    end
end)

local messageHandlers = {}

-- Internal messages:
--   SETTINGS_CHANGED     a setting was changed
--   DATA_CHANGED         scanned recipes or profession ranks have changed
--   TOOLTIP_REFRESH      visible tooltips should be rebuilt (item data finished loading)
function ns.On(message, handler)
    local list = messageHandlers[message]
    if not list then
        list = {}
        messageHandlers[message] = list
    end
    list[#list + 1] = handler
end

function ns.Fire(message, ...)
    local list = messageHandlers[message]
    if not list then return end
    for i = 1, #list do
        CallHandler(list[i], message, ...)
    end
end

-- ----------------------------------------------------------------------------
-- Settings
-- ----------------------------------------------------------------------------
-- Account-wide (ProfessionTooltipDB): display settings
-- Per character (ProfessionTooltipCharDB): learned recipes and profession ranks
-- Defaults for a fresh install: the core feature is enabled, extras are off except the
-- Darkmoon Faire turn-ins and surnames.
local DEFAULTS = {
    -- Tab "Tooltip": recipe list
    showList = "ALWAYS",           -- recipe list: "ALWAYS", "SHIFT", "CTRL", "ALT" (while held) or "NEVER"
    showUnknown = "ALWAYS",        -- unlearned recipes in the list: same values without "NEVER"
    showOthers = "NEVER",          -- professions this character has not learned: same values as showList
    showFull = "SHIFT",            -- key that lifts the line limit and shows gray recipes: "SHIFT", "CTRL", "ALT"
    showSkill = true,
    showSkillKnown = false,
    showReagentCount = true,
    groupByKnown = false,          -- separate "Learned" / "Not learned" sections
    maxLinesPerProfession = 5,     -- 0 = as many as fit on the screen (up to 1.5.0 the default was 10)
    unknownFilter = "all",         -- "all", "learnable" (enough skill), "noGray" (hide recipes that are gray for me)
    hideTrivialKnownOnShift = true,
    recipeSort = "skill",          -- "skill" (default) or "price" (highest auction value)
    onlyCraftable = false,         -- show only recipes craftable with bags + bank
    bestRecipeOnly = false,        -- narrow to the single best recipe + missing mats & AH price
    -- Tab "Design"
    showSkillDifficulty = true,
    showUnlearnedDifficulty = false,
    headerStyle = "full",          -- "full" (icon + name), "icon", "name"
    showProfessionRank = false,    -- own profession rank in the header, e.g. 70/150
    showKnownCount = true,         -- "16/82 learned" in the header
    spacing = true,                -- blank lines between professions
    showHints = true,              -- hint lines (Shift, open profession window)
    -- Tab "Professions"
    showOtherProfessionIcons = true, -- icons of other professions while their recipes are not shown
    showUnownedRequirements = false, -- native red requirement lines for professions not learned
    disabledProfessions = {},      -- [skillLineID] = true
    -- Tab "Extras"
    showAltKnown = false,          -- "Known by: <alt>"
    showRecipeItemInfo = false,    -- recipe items: learned / learnable / skill too low
    showRecipeVendorPrice = false, -- recipe items: compare auction price and vendor price
    showCraftedBy = false,         -- crafted items: show the recipe
    showCraftedReagents = true,    --   ... including reagents (sub-option)
    showStockCount = false,        -- "enough for N" from bags + bank
    showRecipeValue = false,       -- auction value of the product (Auctionator)
    showCraftCost = false,         -- crafted items: material cost (Auctionator + vendor prices)
    showRecipeSource = false,      -- unlearned recipes: where to get them (trainer, vendor, drop, quest)
    showDarkmoon = true,           -- items for Darkmoon Faire quests: amount and reward
    showSurname = true,            -- WoW Forever: surname after the character name ("Leo Brightvale")
    -- Window "Missing recipes"
    recipeFilter = "ALL",          -- "ALL" or one of ns.SOURCE_KINDS
    recipeLearnableOnly = false,   -- hide recipes that need more skill than the character has
    -- Tab "General"
    minimap = { show = true, angle = 200 },
    legacyCheck = true,            -- point out CookingTooltip/AlchemyTooltip on login
    characters = {},               -- account-wide: ["Name-Realm"] = { class, professions, known }
    trainerSkills = {},            -- account-wide, from the trainer scan: [spellID] = required rank
    discountSeen = {},             -- account-wide: ["v<npc>:<item>"/"t<npc>:<spell>"] = "<reaction>:<paid/base>"
    seenNewOptions = {},           -- [optionKey] = true once the user has seen the option's "NEW" badge
}

-- Options that currently show a "NEW" badge for existing users until they visit the tab
ns.NEW_OPTIONS = {
    showCraftCost = true,
    showRecipeVendorPrice = true,
    showList = true,
    showUnknown = true,
    showOthers = true,
    showFull = true,
    recipeSort = true,
    onlyCraftable = true,
    bestRecipeOnly = true,
}

-- Last version with new options worth a chat message (text: NEWS_OPTIONS). Raise it together with
-- the text; versions without new options (data updates, fixes) stay silent.
local NEWS_VERSION = "1.7.0"
local NEWS_DELAY = 5 -- seconds after login, so the message is not buried under the login messages

function ns.IsOptionNew(key)
    return key ~= nil
        and ns.NEW_OPTIONS[key] == true
        and not (ns.db and ns.db.seenNewOptions and ns.db.seenNewOptions[key])
end

function ns.MarkOptionSeen(key)
    if key and ns.NEW_OPTIONS[key] and ns.db and ns.db.seenNewOptions then
        ns.db.seenNewOptions[key] = true
    end
end

function ns.MarkAllNewOptionsSeen()
    if not (ns.db and ns.db.seenNewOptions) then return end
    for key in pairs(ns.NEW_OPTIONS) do
        ns.db.seenNewOptions[key] = true
    end
end

local CHAR_DEFAULTS = {
    known = {},       -- [spellID] = difficulty (0 orange, 1 yellow, 2 green, 3 gray)
    extra = {},       -- [spellID] = { profession, name, { itemID, count, ... } } for recipes without a DB entry
    professions = {}, -- [skillLineID] = { rank = n, max = n }
    scanned = {},     -- [skillLineID] = true once the profession window has been scanned
    -- recipeProfession = skillLineID: profession last selected in the "Missing recipes" window
}

local function ApplyDefaults(target, defaults)
    for key, value in pairs(defaults) do
        if target[key] == nil then
            if type(value) == "table" then
                target[key] = ApplyDefaults({}, value)
            else
                target[key] = value
            end
        elseif type(value) == "table" and type(target[key]) == "table" then
            ApplyDefaults(target[key], value)
        end
    end
    return target
end

-- Up to 1.5.0 these were checkboxes. The old keys are removed, so this runs only once.
local function MigrateDisplayModes(db)
    local function Move(oldKey, newKey, whenTrue, whenFalse)
        local old = db[oldKey]
        if old == nil then return end
        if db[newKey] == nil then
            db[newKey] = old and whenTrue or whenFalse
        end
        db[oldKey] = nil
    end
    Move("detailed", "showList", "ALWAYS", "NEVER")
    Move("unknownOnlyOnShift", "showUnknown", "SHIFT", "ALWAYS")
    Move("onlyOwnProfessions", "showOthers", "NEVER", "ALWAYS")
end

function ns.SetOption(key, value)
    ns.db[key] = value
    ns.Fire("SETTINGS_CHANGED", key)
end

function ns.ResetCharacterData()
    wipe(ns.char.known)
    wipe(ns.char.extra)
    wipe(ns.char.scanned)
    ns.Fire("DATA_CHANGED")
end

ns.RegisterEvent("ADDON_LOADED", function(_, loadedName)
    if loadedName ~= addonName then return end
    local isFresh = type(ProfessionTooltipDB) ~= "table" or next(ProfessionTooltipDB) == nil
    if not isFresh then MigrateDisplayModes(ProfessionTooltipDB) end
    ProfessionTooltipDB = ApplyDefaults(type(ProfessionTooltipDB) == "table" and ProfessionTooltipDB or {}, DEFAULTS)
    ProfessionTooltipCharDB = ApplyDefaults(type(ProfessionTooltipCharDB) == "table" and ProfessionTooltipCharDB or {}, CHAR_DEFAULTS)
    ns.db = ProfessionTooltipDB
    ns.char = ProfessionTooltipCharDB
    if isFresh then
        ns.MarkAllNewOptionsSeen()
        ns.db.newsSeen = NEWS_VERSION -- nothing is new for a new user
    else
        for key in pairs(ns.db.seenNewOptions) do
            if not ns.NEW_OPTIONS[key] then
                ns.db.seenNewOptions[key] = nil
            end
        end
    end
end)

-- Once per account after an update that brought new options
ns.RegisterEvent("PLAYER_LOGIN", function()
    if not ns.db or ns.db.newsSeen == NEWS_VERSION then return end
    C_Timer.After(NEWS_DELAY, function()
        ns.db.newsSeen = NEWS_VERSION
        print("|cffffd100Profession Tooltip:|r " .. string.format(ns.L["NEWS_OPTIONS"], ns.version, "|cffffd100/pt|r"))
    end)
end)

-- ----------------------------------------------------------------------------
-- Helpers
-- ----------------------------------------------------------------------------
-- IsPlayerSpell is deprecated -> C_SpellBook.IsSpellKnown (spellBank defaults to Player)
ns.IsSpellKnown = (C_SpellBook and C_SpellBook.IsSpellKnown) or IsPlayerSpell or function() return false end

-- Spell names never change -> resolve once and remember
local spellNameCache = {}

function ns.GetSpellName(spellID)
    local name = spellNameCache[spellID]
    if name == nil then
        name = C_Spell.GetSpellName(spellID)
        if name then
            spellNameCache[spellID] = name
        end
    end
    return name
end
