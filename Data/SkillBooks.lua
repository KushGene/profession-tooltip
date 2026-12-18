-- Data/SkillBooks.lua
-- Profession skill-cap books (Expert 150 -> 225) in WoW: Forever.
-- Kept separate from Data/<Profession>.lua because they have no reagents or crafted item
-- and their learned status is checked via the profession's max rank, not IsSpellKnown.
local _, ns = ...

-- [spellID] = { professionID, requiredSkill, targetMaxRank, itemID, "fallback name" }
ns.RegisterSkillBooks({
    [3413] = { 185, 125, 225, 16072, "Expert Cookbook" },
    [7924] = { 129, 125, 225, 16084, "Expert First Aid - Under Wraps" },
    [7732] = { 356, 125, 225, 16083, "Expert Fishing - The Bass and You" },
})

-- Vendor sources (ForeverDB.net) so Sources.lua handles tooltips, discounts, and map pins
ns.RegisterRecipeSources({
    [3413] = "i16072|v3955:10000:0,12033:10000:0",
    [7924] = "i16084|v2805:10000:0,13476:10000:0",
    [7732] = "i16083|v2626:10000:0",
})

-- Vendor NPCs not already in Data/RecipeSources.lua (2805 & 13476 are already there)
ns.RegisterSourceNPCs({
    [2626] = "Old Man Heming|1434|27.4|77.1||1|21",
    [3955] = "Shandrina|1440|49.6|67.1|A|1|69",
    [12033] = "Wulan|1443|26.2|69.8|H|1|81",
})
