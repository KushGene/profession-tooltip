#!/usr/bin/env python3
"""Generates Data/RecipeSources.lua: where each recipe of Data/*.lua is learned.

Where a recipe comes from (trainer, vendor, drop, quest) is not in the game client – the server
knows it. The source is ForeverDB.net's addon data, which ForeverDB publishes for reuse under
GPL-3.0 with an attribution term ("Data from ForeverDB.net (https://foreverdb.net)"):
  https://foreverdb.net/downloads/addon-manifest.json   list of the data files with SHA-256
  Data/Recipes.lua   how a recipe is learned, trainer cost, drops, quests, reputation
  Data/NPCs.lua      vendors: who sells a recipe item, for how much, and where they stand
  Data/Quest*.lua    quest titles and creature names -> IDs (ForeverDB names drops and quests in English)
Parts of it are Classic data (CMaNGOS classic-db, GPL-3.0) until players confirm them in Forever.

The addon shows vendors, drop sources and quests in the client's language. Their names are not in
the client either, so they come from Wowhead's WoW Forever tooltips (as in build_gathering.py):
  nether.wowhead.com/forever/tooltip/<npc|object|quest>/<id>?locale=<n>
and are written to Data/Names/<locale>.lua. A drop source or quest that ForeverDB only names is
matched to an ID by its English name (ForeverDB's quest data, else Wowhead's search) and only
used if Wowhead's English name for that ID is the same; otherwise the English text is kept.
Names are fetched once and then read from Tools/.cache (they don't change); delete the wh_name_*
files there to fetch them again.

Only recipes that are in Data/*.lua get an entry, so run build_data.py first after a patch.
The recipe item is taken from Data/RecipeItems.lua (game client) where the client knows it.

Nothing is written if a download is incomplete, a checksum doesn't match or the data no longer
looks as expected (too few of the addon's recipes found).

Usage:
  python3 Tools/build_sources.py              # normal run
  python3 Tools/build_sources.py --offline    # existing cache only
  python3 Tools/build_sources.py --dry-run    # check only: shows what would change
"""
import argparse
import concurrent.futures
import glob
import hashlib
import json
import os
import re
import sys
import urllib.error
import urllib.parse
import urllib.request

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import build_data  # noqa: E402

SITE = "https://foreverdb.net/"
MANIFEST_URL = SITE + "downloads/addon-manifest.json"
SOURCE_FILES = ("Data/Recipes.lua", "Data/NPCs.lua", "Data/QuestClassic.lua", "Data/QuestForever.lua",
                "Data/Quests.lua")

WOWHEAD_TOOLTIP = "https://nether.wowhead.com/forever/tooltip/{}/{}?locale={}"
WOWHEAD_SEARCH = "https://www.wowhead.com/forever/search/suggestions-template?q={}"
# Client locale -> Wowhead locale ID. esMX, enGB and ptPT use esES, enUS and ptBR (as Locales/ does).
LOCALES = {"enUS": 0, "deDE": 3, "frFR": 2, "esES": 6, "ruRU": 7, "ptBR": 8, "koKR": 1, "zhCN": 4, "zhTW": 10}
LOCALE_CONDITIONS = {"esES": 'not (GetLocale() == "esES" or GetLocale() == "esMX")',
                     "ptBR": 'not (GetLocale() == "ptBR" or GetLocale() == "ptPT")'}
NAME_KINDS = {"n": "npc", "o": "object", "q": "quest"}   # field prefix -> Wowhead tooltip type
SEARCH_TYPES = {1: "n", 2: "o"}                           # Wowhead search result type -> prefix
SEARCH_FACTION = 8                                        # Wowhead search result type of a faction
FETCH_THREADS = 6
# Vendors without a known faction that stand in a capital belong to its faction (uiMapID)
CAPITAL_SIDES = {1453: "A", 1455: "A", 1457: "A", 1454: "H", 1456: "H", 1458: "H"}

CREDIT_LINE = ("-- Data: ForeverDB.net (https://foreverdb.net). Reuse requires this credit "
               "(GPL-3.0 section 7(b)), see README.md.")
GENERATED_LINE = "-- Generated automatically by Tools/build_sources.py"

MAX_VENDORS = 10          # per recipe; the list in the game shows fewer anyway
# ForeverDB names only 3 of the drop sources players have seen; with more of them (a world drop or
# many creatures of a dungeon) those 3 change with every new report. From this many sources without
# a drop chance the recipe is stored as field W instead ("various creatures"), and the addon offers
# the link to the item's page on ForeverDB, which lists all of them.
WORLD_DROP_SOURCES = 4
# Vendor coordinates are the average of players' sightings and move by tenths every day. A vendor
# keeps its old position unless the new one is more than this far away (map percent).
NPC_MOVE_MIN = 1.0
# Reputation discounts on trainer prices (Friendly … Exalted): a changed trainer cost that is old
# cost times one of these (or divided by it) is most likely a discounted price, not a new price.
DISCOUNTS = (0.95, 0.9, 0.85, 0.8)
# Reputation discount: share of the price paid (percent) by reaction (4 Neutral … 8 Exalted).
# Checked in Forever: Friendly nothing, Honored 10 %. Revered and Exalted are assumed like Honored until
# the addon's own observations (players' SavedVariables) show otherwise.
DEFAULT_DISCOUNTS = {4: 100, 5: 100, 6: 90, 7: 90, 8: 90}
REACTION_NAMES = {4: "Neutral", 5: "Freundlich", 6: "Wohlwollend", 7: "Respektvoll", 8: "Ehrfürchtig"}
MIN_DISCOUNT_SAMPLES = 5      # observations a reaction needs before its discount is taken over
MIN_DISCOUNT_SHARE = 0.75     # share of them that must agree
# ForeverDB's profession names -> skill line IDs of the addon
PROFESSION_IDS = {"Alchemy": 171, "Blacksmithing": 164, "Enchanting": 333, "Engineering": 202,
                  "Leatherworking": 165, "Tailoring": 197, "Mining": 186, "Herbalism": 182, "Skinning": 393,
                  "Cooking": 185, "First Aid": 129, "Fishing": 356}
MIN_PRICE_VENDORS = 2     # minimum unlimited vendors to treat a reagent as vendor-bought
MIN_MATCH = 0.9           # share of the addon's recipes ForeverDB must know, else the format changed
MIN_TRANSLATED = 0.8      # share of the names every language must have, else nothing is written
KINDS = ("Lehrer", "Händler", "Drop", "Quest", "automatisch", "nur Rezept-Item")


# ----------------------------------------------------------------------------
# Lua table literals -> Python (the data files are Lua source; they are parsed, never executed)
# ----------------------------------------------------------------------------
_TOKEN = re.compile(r'\s*(?:(--[^\n]*)|("(?:[^"\\]|\\.)*")|(-?\d+\.?\d*(?:[eE][-+]?\d+)?)|([A-Za-z_]\w*)|(\S))')
_NAMES = {"true": True, "false": False, "nil": None}


def _tokens(text):
    pos, result = 0, []
    while True:
        match = _TOKEN.match(text, pos)
        if not match:
            return result
        pos = match.end()
        comment, string, number, name, punctuation = match.groups()
        if string:
            result.append(("string", re.sub(r"\\(.)", r"\1", string[1:-1])))
        elif number:
            result.append(("number", float(number) if re.search(r"[.eE]", number) else int(number)))
        elif name:
            result.append(("name", name))
        elif punctuation:
            result.append(("punct", punctuation))


def _value(tokens, pos):
    kind, value = tokens[pos]
    if kind in ("string", "number"):
        return value, pos + 1
    if kind == "name" and value in _NAMES:
        return _NAMES[value], pos + 1
    if (kind, value) != ("punct", "{"):
        raise ValueError(f"unerwartetes Lua-Token {value!r}")
    pos += 1
    array, keyed = [], {}
    while tokens[pos] != ("punct", "}"):
        if tokens[pos] == ("punct", "["):
            key, pos = _value(tokens, pos + 1)
            if tokens[pos] != ("punct", "]") or tokens[pos + 1] != ("punct", "="):
                raise ValueError("Lua-Tabelle: ']=' erwartet")
            keyed[key], pos = _value(tokens, pos + 2)
        elif tokens[pos][0] == "name" and tokens[pos + 1] == ("punct", "="):
            keyed[tokens[pos][1]], pos = _value(tokens, pos + 2)
        else:
            item, pos = _value(tokens, pos)
            array.append(item)
        if tokens[pos] in (("punct", ","), ("punct", ";")):
            pos += 1
    if keyed:
        keyed.update({index: item for index, item in enumerate(array, 1)})
        return keyed, pos + 1
    return array, pos + 1


def lua_tables(text):
    """{name: value} for every top-level "ns.<name> = <table>" of a Lua data file."""
    starts = [(match[1], match.end()) for match in re.finditer(r"(?m)^ns\.(\w+)\s*=\s*", text)]
    result = {}
    for index, (name, start) in enumerate(starts):
        end = text.rfind("\n", 0, starts[index + 1][1]) if index + 1 < len(starts) else len(text)
        try:
            result[name] = _value(_tokens(text[start:end]), 0)[0]
        except (ValueError, IndexError) as error:
            raise ValueError(f"ns.{name}: {error}") from error
    return result


# ----------------------------------------------------------------------------
# Conversion
# ----------------------------------------------------------------------------
def clean(text):
    """Text for a "|"- and ","-separated field inside a Lua string."""
    return re.sub(r"\s+", " ", str(text).replace("|", "/").replace(",", ";")).strip()


def number(value):
    """Lua number without a trailing .0"""
    return str(int(value)) if float(value).is_integer() else str(value)


def as_list(value):
    """Lua array that the parser returned as list (or as dict, if it also had keys)."""
    if isinstance(value, dict):
        return [value[index] for index in sorted(key for key in value if isinstance(key, int))]
    return list(value or ())


def fold(name):
    return re.sub(r"\s+", " ", name).strip().casefold()


class Resolver:
    """English names of drop sources and quests -> IDs, checked against Wowhead's English name.

    creatures / quests: {folded English name: [candidate IDs]} from ForeverDB's quest data.
    names: NameSource (Wowhead), or None to keep every name as English text.
    """

    def __init__(self, creatures=None, quests=None, names=None):
        self.creatures, self.quests, self.names = creatures or {}, quests or {}, names
        self.english = {}  # (kind, id) -> English name, of every ID that is used

    def _confirmed(self, kind, candidates, name):
        """First candidate ID whose English name on Wowhead is `name` (or None)."""
        for candidate in candidates:
            found = self.names and self.names.name(kind, candidate, "enUS")
            if found and fold(found) == fold(name):
                self.english[(kind, candidate)] = found
                return candidate
        return None

    def source(self, name):
        """Drop source -> ("n" or "o", id) or None."""
        numbered = re.fullmatch(r"NPC (\d+)", name)
        if numbered:  # ForeverDB has no name for it either
            found = self.names and self.names.name("n", int(numbered[1]), "enUS")
            if found:
                self.english[("n", int(numbered[1]))] = found
                return "n", int(numbered[1])
            return None
        npc = self._confirmed("n", self.creatures.get(fold(name), ()), name)
        if npc:
            return "n", npc
        for kind, candidate in (self.names.search(name) if self.names else ()):
            if self._confirmed(kind, [candidate], name):
                return kind, candidate
        return None

    def quest(self, title):
        numbered = re.fullmatch(r"Quest (\d+)", title)
        if numbered:
            found = self.names and self.names.name("q", int(numbered[1]), "enUS")
            if found:
                self.english[("q", int(numbered[1]))] = found
                return int(numbered[1])
            return None
        return self._confirmed("q", self.quests.get(fold(title), ()), title)

    def quests_field(self, text):
        """"Title, Other Title" -> ["123", "=Other Title"]. Titles may contain commas themselves,
        so the longest run of pieces that is a known title wins. No duplicates."""
        pieces = [piece.strip() for piece in text.split(",") if piece.strip()]
        tokens, start = [], 0
        while start < len(pieces):
            for end in range(len(pieces), start, -1):
                title = ", ".join(pieces[start:end])
                quest = self.quest(title)
                if quest or end == start + 1:
                    token = str(quest) if quest else "=" + clean(title)
                    if token not in tokens:
                        tokens.append(token)
                    start = end
                    break
        return tokens

    def drops_field(self, text):
        """"Kobold Miner 2.5%, world drop (level 5-25 creatures)" -> ["n40:2.5", "w5-25"]"""
        tokens = []
        for piece in (piece.strip() for piece in text.split(",")):
            world = re.fullmatch(r"world drop \(level (\d+)-(\d+) creatures\)", piece)
            if world:
                tokens.append(f"w{world[1]}-{world[2]}")
                continue
            chance = re.search(r"\s+(\d+(?:\.\d+)?)%$", piece)
            name = piece[:chance.start()] if chance else piece
            if not name:
                continue
            found = self.source(name)
            token = f"{found[0]}{found[1]}" if found else "=" + clean(name)
            tokens.append(token + (f":{chance[1]}" if chance else ""))
        return tokens


def vendor_entries(item_ids, sold, npcs):
    """[(npc, price, limited)] for the recipe items, vendors with a known place only."""
    entries, seen = [], set()
    for item_id in item_ids:
        row = as_list(sold.get(item_id))
        for npc, price, _stack, limited in zip(row[0::4], row[1::4], row[2::4], row[3::4]):
            if npc in npcs and npc not in seen:
                seen.add(npc)
                entries.append((npc, int(price or 0), 1 if limited else 0))
    # ForeverDB's order changes between exports; a fixed order keeps the data stable
    return sorted(entries)[:MAX_VENDORS]


def encode_source(row, info, own_items, sold, npcs, resolver):
    """One recipe -> (encoded string or None, set of kinds, vendor NPCs).

    Fields are separated by "|", the first character names the field:
      a                          learned together with the profession
      t<copper>:<A>:<H>:<seen>   trainer: cost, 1/0 = taught by trainers of this side, 1 = seen at a Forever trainer
      i<item>                    recipe item
      v<npc>:<copper>:<limited>,…  vendors of the recipe item (may be empty: sold, vendor unknown)
      r<faction>                 reputation the vendor asks for
      f<amount>                  price in Merchant's Favor
      q<quest>,…                 quests that reward the recipe: quest ID, or =<English title>
      d<source>,…                drop sources: n<npc>, o<object>, w<from>-<to> (world drop from
                                 creatures of these levels) or =<English name>; n, o and = may end
                                 in :<chance in percent>
      n<count>                   drop sources in total
      W                          various creatures: more drop sources than ForeverDB names, none named
      x                          uncertain whether it can be obtained in Forever
    """
    learned = row[9] if len(row) > 9 and isinstance(row[9], str) else ""
    fields, kinds = [], set()
    if learned == "a":
        fields.append("a")
        kinds.add("automatisch")
    if learned == "t" or "tc" in info:
        # Only whether a side has trainers: the counts grow with every trainer players find
        per_side = [1 if count and int(count) > 0 else 0 for count in (as_list(info.get("tn")) + [0, 0])[:2]]
        fields.append(f"t{int(info.get('tc', 0))}:{per_side[0]}:{per_side[1]}:{1 if info.get('tf') else 0}")
        kinds.add("Lehrer")

    items = list(own_items)
    if learned[:1] == "i" and learned[1:].isdigit() and int(learned[1:]) not in items:
        items.append(int(learned[1:]))
    if items:
        fields.append(f"i{items[0]}")

    vendors = vendor_entries(items, sold, npcs)
    if vendors or info.get("v") or info.get("vf"):
        fields.append("v" + ",".join(f"{npc}:{price}:{limited}" for npc, price, limited in vendors))
        kinds.add("Händler")
    if info.get("rp"):
        fields.append(f"r{int(info['rp'])}")
    if info.get("fav"):
        fields.append(f"f{int(info['fav'])}")
    quests = resolver.quests_field(str(info["q"])) if info.get("q") else []
    if quests:
        fields.append("q" + ",".join(quests))
        kinds.add("Quest")
    drops = resolver.drops_field(str(info["dr"])) if info.get("dr") else []
    if drops and is_world_drop(str(info["dr"]), info.get("dn")):
        fields.append("W")
        kinds.add("Drop")
    elif drops:
        fields.append("d" + ",".join(sorted(drops, key=drop_order)))
        if info.get("dn"):
            fields.append(f"n{int(info['dn'])}")
        kinds.add("Drop")
    if items and not kinds:
        kinds.add("nur Rezept-Item")
    if not fields:
        return None, kinds, []
    if info.get("sp"):
        fields.append("x")
    return "|".join(fields), kinds, [npc for npc, _, _ in vendors]


def drop_order(token):
    """Fixed order of drop tokens: highest chance first, then by kind and ID (ForeverDB's varies)."""
    chance = re.search(r":([\d.]+)$", token)
    number_ = re.match(r"[no](\d+)", token)
    return (-float(chance[1]) if chance else 0.0, token[:1], int(number_[1]) if number_ else 0, token)


def is_world_drop(text, total):
    """Many drop sources seen by players (no Classic drop chance among them)."""
    if "%" in text or "world drop" in text:
        return False
    count = int(total) if total else len([piece for piece in text.split(",") if piece.strip()])
    return count >= WORLD_DROP_SOURCES


def keep_npc_places(npcs, old_npcs):
    """Vendors that moved less than NPC_MOVE_MIN keep their old position (the rest is updated)."""
    kept = {}
    for npc, encoded in npcs.items():
        new, old = encoded.split("|"), old_npcs.get(npc, "").split("|")
        if len(old) >= 4 and len(new) >= 4 and old[1] == new[1]:
            try:
                moved = max(abs(float(new[2]) - float(old[2])), abs(float(new[3]) - float(old[3])))
            except ValueError:
                moved = NPC_MOVE_MIN + 1
            if moved <= NPC_MOVE_MIN:
                new[2], new[3] = old[2], old[3]
        kept[npc] = "|".join(new)
    return kept


def add_factions(npcs, factions):
    """Vendor strings get their faction as 7th field (empty: no faction, no discount)."""
    return {npc: "|".join(encoded.split("|")[:6] + [str(factions.get(npc, ""))]) for npc, encoded in npcs.items()}


def trainer_factions(npcs_text, factions):
    """{skill line ID: "faction,faction"}: the factions whose trainers teach a profession. Their
    reputation gives a discount on the trainer cost. Which trainer teaches which recipe is not
    known, only which trainers a profession has."""
    tables = lua_tables(npcs_text)
    result = {}
    for profession, trainers in (tables.get("profTrainers") or {}).items():
        skill_line = PROFESSION_IDS.get(profession)
        ids = sorted({factions[npc] for npc in as_list(trainers) if npc in factions})
        if skill_line and ids:
            result[skill_line] = ",".join(str(faction) for faction in ids)
    return result


def reagent_vendor_npcs(npcs_text, prices):
    """Vendors that sell a reagent of Data/VendorPrices.lua (the addon compares their prices, too)."""
    tables = lua_tables(npcs_text)
    sold, npcs = tables.get("sold", {}), tables.get("npcs", {})
    found = set()
    for item_id in prices:
        row = as_list(sold.get(item_id))
        found.update(npc for npc, limited in zip(row[0::4], row[3::4]) if npc in npcs and not limited)
    return found


# ----------------------------------------------------------------------------
# Reputation discounts observed by the addon (players' SavedVariables)
# ----------------------------------------------------------------------------
def discount_observations(paths):
    """{reaction: {percent paid (5 % steps): count}} from the addon's ns.db.discountSeen of these
    SavedVariables files: ["v<npc>:<item>" or "t<npc>:<spell>"] = "<reaction>:<paid/base>". Every
    vendor item and trainer recipe counts once per file (its latest visit)."""
    counts, files = {}, 0
    for path in paths:
        try:
            with open(path, encoding="utf8", errors="replace") as f:
                block = re.search(r'\["discountSeen"\]\s*=\s*\{([^{}]*)\}', f.read())
        except OSError:
            continue
        if not block:
            continue
        files += 1
        for _key, reaction, ratio in re.findall(r'\["([vt]\d+:\d+)"\]\s*=\s*"(\d):([\d.]+)"', block[1]):
            percent = int(round(float(ratio) * 20)) * 5  # 0.897 (rounded down by a trainer) -> 90
            if 50 <= percent <= 100:
                bucket = counts.setdefault(int(reaction), {})
                bucket[percent] = bucket.get(percent, 0) + 1
    return counts, files


def derive_discounts(observations, previous):
    """-> ({reaction: percent paid}, {reaction: source text}). A reaction takes the value most of its
    observations agree on; otherwise the previous value (or the default) stays. Higher standings
    never pay more than lower ones."""
    result = dict(DEFAULT_DISCOUNTS)
    result.update({reaction: value for reaction, value in previous.items() if reaction in result})
    sources = {reaction: ("Bestand" if reaction in previous else "Standard") for reaction in result}
    for reaction in sorted(result):
        bucket = observations.get(reaction, {})
        total = sum(bucket.values())
        if not total:
            continue
        percent, count = max(bucket.items(), key=lambda item: (item[1], -item[0]))
        if total >= MIN_DISCOUNT_SAMPLES and count >= MIN_DISCOUNT_SHARE * total:
            lower = [result[r] for r in result if r < reaction]
            if lower and percent > min(lower):
                sources[reaction] = f"Widerspruch: {percent} % beobachtet, bleibt {result[reaction]} %"
                continue
            result[reaction] = percent
            sources[reaction] = f"beobachtet ({count} von {total})"
        else:
            sources[reaction] += f" (zu wenig/uneinig: {total} Beobachtungen)"
    return result, sources


def read_number_table(path, name):
    """{key: number} of a ns.<name>({ [key] = number, … }) table in an existing data file."""
    if not os.path.exists(path):
        return {}
    with open(path, encoding="utf8") as f:
        block = re.search(r"ns\." + name + r"\(\{([^}]*)\}\)", f.read())
    return {int(a): int(b) for a, b in re.findall(r"\[(\d+)\] = (\d+),", block[1])} if block else {}


def read_discounts(path):
    return read_number_table(path, "RegisterDiscounts")


def saved_variables(wow_dir, extra):
    """The addon's SavedVariables of every account of the Forever client, plus extra files
    (other players can send theirs)."""
    install = build_data.installation_dir(wow_dir, build_data.PRODUCT) if wow_dir else None
    paths = sorted(glob.glob(os.path.join(install, "WTF", "Account", "*", "SavedVariables",
                                          "ProfessionTooltip.lua"))) if install else []
    return paths + list(extra or [])


def trainer_npcs(npcs_text):
    return {npc for trainers in (lua_tables(npcs_text).get("profTrainers") or {}).values()
            for npc in as_list(trainers) if isinstance(npc, int)}


def trainer_cost(encoded):
    for field in encoded.split("|"):
        if field[:1] == "t":
            return int(field[1:].split(":")[0])
    return None


def suspicious_trainer_costs(sources, old_sources):
    """[(spell, old cost, new cost, reason)] for trainer costs that look like a discounted price."""
    found = []
    for spell, encoded in sorted(sources.items()):
        new = trainer_cost(encoded)
        if not new:
            continue
        old = trainer_cost(old_sources.get(spell, ""))
        if old and old != new:
            for factor in DISCOUNTS:
                if abs(new - round(old * factor)) <= 1 or abs(old - round(new * factor)) <= 1:
                    found.append((spell, old, new, f"Ruf-Rabatt? (×{factor} bzw. ÷{factor})"))
                    break
        # From 10s on, a price with copper that isn't 50c (11s 11c), or with copper that is exactly
        # 90 % (Honored) of a whole silver price (28s 80c of 32s), is most likely a converted discount.
        # Whole silver prices (18s, maybe 90 % of 20s) are too often real to report.
        if new >= 1000 and new % 100 and (new % 50 or (new * 10 % 9 == 0 and new * 10 // 9 % 100 == 0)):
            found.append((spell, old, new, "unrunder Preis (umgerechneter Rabatt?)"))
    return found


# Trainer costs that were changed on purpose after a check in the game or on Wowhead: spell ID -> copper.
# Add the value here only after confirming it; the next run then takes it over.
CONFIRMED_TRAINER_COSTS = {}


def with_trainer_cost(encoded, copper):
    """Replaces the cost of the first t field, keeps its trainer flags."""
    fields = encoded.split("|")
    for index, field in enumerate(fields):
        if field[:1] == "t":
            fields[index] = f"t{copper}" + (field[field.index(":"):] if ":" in field else "")
            break
    return "|".join(fields)


def hold_trainer_costs(sources, old_sources):
    """Keeps the old trainer cost where a change looks like a discounted price (ForeverDB's 1111 for
    the 1000 price of Green Iron Bracers, 3501: Wowhead shows 10 silver). The new cost is not written
    until it is confirmed in CONFIRMED_TRAINER_COSTS. sources is changed in place.
    Returns [(spell, kept cost, rejected cost, reason)]."""
    held, seen = [], set()
    for spell, old, new, reason in suspicious_trainer_costs(sources, old_sources):
        if old is None or old == new or spell in seen or CONFIRMED_TRAINER_COSTS.get(spell) == new:
            continue
        seen.add(spell)
        held.append((spell, old, new, reason))
        sources[spell] = with_trainer_cost(sources[spell], old)
    return held


def encode_npc(npc):
    """{name, title, map, x, y, side, seen} -> "name|uiMap|x|y|side|seen" """
    npc = as_list(npc) + [""] * 7
    name, _title, ui_map, x, y, side, seen = npc[:7]
    if side not in ("A", "H"):
        side = CAPITAL_SIDES.get(ui_map, "")
    return "|".join([clean(name), number(ui_map or 0), number(x or 0), number(y or 0), side, "1" if seen else "0"])


def name_index(*tables):
    """Tables {id: "name|…"} -> {folded name: [ids]}, earlier tables first."""
    index = {}
    for table in tables:
        for key, value in (table or {}).items():
            if isinstance(key, int) and isinstance(value, str):
                ids = index.setdefault(fold(value.split("|", 1)[0]), [])
                if key not in ids:
                    ids.append(key)
    return index


def quest_index(texts):
    """ForeverDB's quest files -> ({creature name: [ids]}, {quest title: [ids]})"""
    classic = lua_tables(texts.get("Data/QuestClassic.lua", ""))
    forever = lua_tables(texts.get("Data/QuestForever.lua", ""))
    found = {}
    for row in as_list(lua_tables(texts.get("Data/Quests.lua", "")).get("newQuests")):
        row = as_list(row)
        if len(row) > 1 and isinstance(row[0], int) and isinstance(row[1], str):
            found[row[0]] = row[1]
    return (name_index(classic.get("qcNpc")),
            name_index(forever.get("qfQuests"), found, classic.get("qcQuests")))


def build(recipes_text, npcs_text, own_recipes, own_recipe_items, resolver=None):
    """-> (sources {spell: string}, npcs {npc: string}, stats {profession file: {kind: count}}, matched)."""
    resolver = resolver or Resolver()
    recipe_tables, npc_tables = lua_tables(recipes_text), lua_tables(npcs_text)
    for name, tables in (("recipes", recipe_tables), ("recipeInfo", recipe_tables),
                         ("npcs", npc_tables), ("sold", npc_tables)):
        if not isinstance(tables.get(name), dict):
            raise ValueError(f"ns.{name} fehlt in den ForeverDB-Daten (Format geändert?)")
    rows = {}
    for profession_rows in recipe_tables["recipes"].values():
        for row in as_list(profession_rows):
            row = as_list(row)
            if row and isinstance(row[0], int):
                rows[row[0]] = row
    info, sold, npcs = recipe_tables["recipeInfo"], npc_tables["sold"], npc_tables["npcs"]

    items_by_spell = {}
    for item_id, spell_id in sorted(own_recipe_items.items()):
        items_by_spell.setdefault(spell_id, []).append(item_id)

    sources, used_npcs, stats, matched = {}, set(), {}, 0
    for spell_id, file_name in sorted(own_recipes.items()):
        counts = stats.setdefault(file_name, {kind: 0 for kind in KINDS + ("unbekannt", "Rezepte")})
        counts["Rezepte"] += 1
        row = rows.get(spell_id)
        matched += row is not None
        encoded, kinds, vendors = encode_source(row or [], info.get(spell_id) or {},
                                                items_by_spell.get(spell_id, ()), sold, npcs, resolver)
        if encoded:
            sources[spell_id] = encoded
            used_npcs.update(vendors)
        for kind in kinds or ("unbekannt",):
            counts[kind] += 1
    return sources, {npc: encode_npc(npcs[npc]) for npc in sorted(used_npcs)}, stats, matched


def referenced_ids(sources, npcs):
    """Everything the addon needs a name for: {(kind, id)} with kind n (npc), o (object), q (quest)."""
    ids = {("n", npc) for npc in npcs}
    for encoded in sources.values():
        for field in encoded.split("|"):
            if field[:1] == "d":
                ids.update((kind, int(number_)) for kind, number_ in re.findall(r"(?:^d|,)([no])(\d+)", field))
            elif field[:1] == "q":
                ids.update(("q", int(token)) for token in field[1:].split(",") if token.isdigit())
    return ids


# ----------------------------------------------------------------------------
# Names from Wowhead (cached for good: a creature's name doesn't change)
# ----------------------------------------------------------------------------
class NameSource:
    def __init__(self, cache_dir, offline):
        self.cache_dir, self.offline = cache_dir, offline
        self.failed = 0  # requests that failed (not: pages that don't exist)
        os.makedirs(cache_dir, exist_ok=True)

    def _get(self, url, key):
        """Body of the page, "" if it doesn't exist, None if it couldn't be fetched."""
        path = os.path.join(self.cache_dir, key)
        if os.path.exists(path):
            with open(path, encoding="utf8") as f:
                return f.read()
        if self.offline:
            self.failed += 1
            return None
        try:
            request = urllib.request.Request(url, headers={"User-Agent": build_data.USER_AGENT})
            body = build_data.urlopen(request).read().decode("utf8")
        except urllib.error.HTTPError as error:
            if error.code != 404:
                self.failed += 1
                return None
            body = ""
        except (OSError, UnicodeDecodeError, ValueError):
            self.failed += 1
            return None
        temp = f"{path}.{os.getpid()}.{id(body)}.tmp"
        with open(temp, "w", encoding="utf8") as f:
            f.write(body)
        os.replace(temp, path)
        return body

    def name(self, kind, id_, locale):
        body = self._get(WOWHEAD_TOOLTIP.format(NAME_KINDS[kind], id_, LOCALES[locale]),
                         f"wh_name_{kind}{id_}_{LOCALES[locale]}")
        try:
            name = json.loads(body).get("name") if body else None
        except (ValueError, AttributeError):
            return None
        return name.strip() if isinstance(name, str) and name.strip() else None

    def search(self, name):
        """[(kind, id)] of the NPCs and objects called exactly `name`."""
        key = "wh_search_" + hashlib.sha1(fold(name).encode("utf8")).hexdigest()[:16]
        body = self._get(WOWHEAD_SEARCH.format(urllib.parse.quote_plus(name)), key)
        try:
            results = json.loads(body).get("results", []) if body else []
        except (ValueError, AttributeError):
            return []
        return [(SEARCH_TYPES[result["type"]], result["id"]) for result in results
                if isinstance(result, dict) and result.get("type") in SEARCH_TYPES
                and isinstance(result.get("id"), int) and fold(str(result.get("name", ""))) == fold(name)]

    def faction(self, npc):
        """Faction ID of an NPC (the reputation its prices depend on), or None.
        Wowhead's English tooltip names it in the row after the level ("Level 40 Humanoid"),
        and Wowhead's search turns the name into the ID."""
        body = self._get(WOWHEAD_TOOLTIP.format("npc", npc, LOCALES["enUS"]), f"wh_name_n{npc}_{LOCALES['enUS']}")
        try:
            tooltip = json.loads(body).get("tooltip", "") if body else ""
        except (ValueError, AttributeError):
            return None
        rows = [re.sub(r"<[^>]+>", "", row).strip()
                for row in re.findall(r"<tr><td>(.*?)</td></tr>", str(tooltip), re.S)]
        for index, row in enumerate(rows[:-1]):
            if row.startswith("Level "):
                return self.faction_id(rows[index + 1])
        return None

    def faction_id(self, name):
        if not name:
            return None
        key = "wh_search_" + hashlib.sha1(fold(name).encode("utf8")).hexdigest()[:16]
        body = self._get(WOWHEAD_SEARCH.format(urllib.parse.quote_plus(name)), key)
        try:
            results = json.loads(body).get("results", []) if body else []
        except (ValueError, AttributeError):
            return None
        for result in results:
            if (isinstance(result, dict) and result.get("type") == SEARCH_FACTION
                    and isinstance(result.get("id"), int) and fold(str(result.get("name", ""))) == fold(name)):
                return result["id"]
        return None

    def factions(self, npcs):
        """{npc: faction ID} for the NPCs that belong to a faction."""
        with concurrent.futures.ThreadPoolExecutor(FETCH_THREADS) as pool:
            found = list(pool.map(self.faction, sorted(npcs)))
        return {npc: faction for npc, faction in zip(sorted(npcs), found) if faction}

    def all_names(self, ids):
        """{locale: {(kind, id): name}} for every language; missing names are left out."""
        jobs = [(kind, id_, locale) for kind, id_ in sorted(ids) for locale in LOCALES]
        with concurrent.futures.ThreadPoolExecutor(FETCH_THREADS) as pool:
            names = list(pool.map(lambda job: self.name(*job), jobs))
        result = {locale: {} for locale in LOCALES}
        for (kind, id_, locale), name in zip(jobs, names):
            if name:
                result[locale][(kind, id_)] = name
        return result


# ----------------------------------------------------------------------------
# Download
# ----------------------------------------------------------------------------
def fetch_sources(web):
    """-> ({path: text}, data version). Exits if a file is missing or its checksum is wrong."""
    manifest_text = web.get(MANIFEST_URL, "fdb_addon_manifest.json")
    if manifest_text is None:
        sys.exit("ForeverDB-Dateiliste (addon-manifest.json) nicht erreichbar und nicht im Cache.")
    try:
        data = json.loads(manifest_text)["data"]
        files = {entry["path"]: entry for entry in data["files"]}
    except (ValueError, KeyError, TypeError):
        sys.exit("ForeverDB-Dateiliste hat ein unerwartetes Format.")
    texts = {}
    for path in SOURCE_FILES:
        entry = files.get(path)
        if not entry:
            sys.exit(f"{path} steht nicht mehr in der ForeverDB-Dateiliste.")
        text = web.get(SITE + entry["url"], "fdb_addon_" + os.path.basename(path))
        if text is None:
            sys.exit(f"{path} nicht erreichbar und nicht im Cache – später erneut ausführen.")
        if hashlib.sha256(text.encode("utf8")).hexdigest() != entry.get("sha256"):
            sys.exit(f"{path}: Prüfsumme passt nicht zur Dateiliste (unvollständiger Download oder "
                     "veralteter Cache) – später erneut ausführen. Es wurde nichts geschrieben.")
        texts[path] = text
    return texts, str(data.get("version", "?"))


# ----------------------------------------------------------------------------
# Output
# ----------------------------------------------------------------------------
def output_lines(sources, npcs, version, trainers=None, npc_factions=None, discounts=None):
    lines = [
        "-- Data/RecipeSources.lua",
        CREDIT_LINE,
        f"{GENERATED_LINE} from ForeverDB's addon data ({version}).",
        "-- Do not edit by hand; run the script again instead.",
        "-- Parts are Classic data (CMaNGOS classic-db, GPL-3.0) until players confirm them in Forever.",
        "local _, ns = ...",
        "",
        "-- [spellID] = \"field|field|…\", the first character names the field:",
        "--   a automatic, t<copper>:<A has trainers 1/0>:<H 1/0>:<seen in Forever>, i<recipe item>,",
        "--   v<npc>:<copper>:<limited>,… vendors, r<faction> reputation, f<Merchant's Favor>,",
        "--   q<quest ID or =English title>,…  d<drop source>,… with n<npc>, o<object>,",
        "--   w<from>-<to> (world drop, creature levels) or =<English name>, each optionally",
        "--   :<chance in percent>; n<drop sources in total>, W various creatures (list on ForeverDB),",
        "--   x uncertain in Forever.",
        "--   Names of NPCs, objects and quests: Data/Names/<locale>.lua",
        "ns.RegisterRecipeSources({",
    ]
    for spell_id, encoded in sorted(sources.items()):
        lines.append(f"    [{spell_id}] = {build_data.lua_string(encoded)},")
    lines += ["})", "", "-- [npc] = \"name|uiMapID|x|y|side (A/H/empty)|seen in Forever|faction\"",
              "-- (faction: its reputation gives a discount from Honored on, empty if none)",
              "ns.RegisterSourceNPCs({"]
    for npc, encoded in sorted(npcs.items()):
        lines.append(f"    [{npc}] = {build_data.lua_string(encoded)},")
    lines.append("})")
    if trainers:
        lines += ["", "-- [skill line] = \"faction,…\": factions whose trainers teach the profession",
                  "ns.RegisterTrainerFactions({"]
        for skill_line, encoded in sorted(trainers.items()):
            lines.append(f"    [{skill_line}] = {build_data.lua_string(encoded)},")
        lines.append("})")
    if npc_factions:
        lines += ["", "-- [npc] = faction: trainers and reagent vendors (to compare their prices in the game)",
                  "ns.RegisterNPCFactions({"]
        for npc, faction in sorted(npc_factions.items()):
            lines.append(f"    [{npc}] = {faction},")
        lines.append("})")
    if discounts:
        lines += ["", "-- [reaction] = percent of the price paid (4 Neutral … 8 Exalted): reputation discount",
                  "ns.RegisterDiscounts({"]
        for reaction, percent in sorted(discounts.items()):
            lines.append(f"    [{reaction}] = {percent},")
        lines.append("})")
    return lines


def names_lines(locale, names):
    """Data/Names/<locale>.lua: the names of one language ({(kind, id): name})."""
    lines = [
        f"-- Data/Names/{locale}.lua",
        f"{GENERATED_LINE}: names of vendors, drop sources and quests",
        "-- from Wowhead's WoW Forever tooltips (wowhead.com). Do not edit by hand.",
    ]
    if locale != "enUS":
        condition = LOCALE_CONDITIONS.get(locale, f'GetLocale() ~= "{locale}"')
        lines.append(f"if {condition} then return end")
    lines += ["local _, ns = ...", "", "-- n = NPCs, o = objects, q = quests: [ID] = name", "ns.RegisterSourceNames({"]
    for kind in sorted(NAME_KINDS):
        lines.append(f"    {kind} = {{")
        for (_, id_), name in sorted((key, name) for key, name in names.items() if key[0] == kind):
            lines.append(f"        [{id_}] = {build_data.lua_string(name)},")
        lines.append("    },")
    lines.append("})")
    return lines


def read_existing(path):
    """Existing file -> ({spell: string}, {npc: string})"""
    if not os.path.exists(path):
        return {}, {}
    with open(path, encoding="utf8") as f:
        text = f.read()
    text = re.split(r"ns\.Register(?:TrainerFactions|NPCFactions|Discounts)\(", text, maxsplit=1)[0]
    parts = text.split("ns.RegisterSourceNPCs(", 1)
    entry = re.compile(r'(?m)^\s*\[(\d+)\] = "((?:[^"\\]|\\.)*)",')
    return tuple({int(key): build_data.lua_unescape(value) for key, value in entry.findall(part)}
                 for part in (parts[0], parts[1] if len(parts) > 1 else ""))


def vendor_reagent_prices(npcs_text, reagent_ids):
    """{item_id: unit copper price} for reagents sold in unlimited quantity by >= MIN_PRICE_VENDORS NPCs."""
    npc_tables = lua_tables(npcs_text)
    sold = npc_tables.get("sold", {})
    npcs = npc_tables.get("npcs", {})
    prices = {}
    for item_id in sorted(reagent_ids):
        row = as_list(sold.get(item_id))
        if not row:
            continue
        by_npc = {}
        for npc, price, stack, limited in zip(row[0::4], row[1::4], row[2::4], row[3::4]):
            if npc in npcs and not limited and price and price > 0:
                unit = max(1, int(round(price / (stack or 1))))
                if npc not in by_npc or unit < by_npc[npc]:
                    by_npc[npc] = unit
        if len(by_npc) >= MIN_PRICE_VENDORS:
            prices[item_id] = min(by_npc.values())
    return prices


def vendor_prices_lines(prices, version):
    lines = [
        "-- Data/VendorPrices.lua",
        CREDIT_LINE,
        f"{GENERATED_LINE} from ForeverDB's addon data ({version}).",
        "-- Do not edit by hand; run the script again instead.",
        "local _, ns = ...",
        "",
        "-- [itemID] = unit buy price in copper (unlimited vendor reagents)",
        "ns.RegisterVendorPrices({",
    ]
    for item_id, price in sorted(prices.items()):
        lines.append(f"    [{item_id}] = {price},")
    lines.append("})")
    return lines


def read_vendor_prices(path):
    if not os.path.exists(path):
        return {}
    with open(path, encoding="utf8") as f:
        return {int(a): int(b) for a, b in re.findall(r"\[(\d+)\] = (\d+),", f.read())}


def count_changes(old, new):
    return (len(set(new) - set(old)), len(set(old) - set(new)),
            sum(1 for key in set(old) & set(new) if old[key] != new[key]))


def print_report(stats, version, sources, npcs, old_sources, old_npcs, dry_run,
                 vendor_prices=None, old_vendor_prices=None, more_rows=(), held=()):
    bold, dim, green, yellow = build_data.bold, build_data.dim, build_data.green, build_data.yellow
    print(bold("Profession Tooltip – Bezugsquellen der Rezepte"
               + (" (Testlauf, es wird nichts geschrieben)" if dry_run else "")))
    print(dim("═" * 78))
    print(f"  {'Quelle':14} ForeverDB.net, Addon-Daten {version}")
    build_data.heading("Bezugsquellen pro Beruf")
    print(dim(f"  {'Beruf':18} {'Rezepte':>7} {'Lehrer':>7} {'Händler':>8} {'Drop':>6} {'Quest':>6} "
              f"{'autom.':>7} {'nur Item':>9} {'unbekannt':>10}"))
    total = {}
    for file_name, counts in stats.items():
        unknown = counts["unbekannt"]
        print(f"  {build_data.DISPLAY_NAMES.get(file_name, file_name):18} {counts['Rezepte']:>7} "
              f"{counts['Lehrer']:>7} {counts['Händler']:>8} {counts['Drop']:>6} {counts['Quest']:>6} "
              f"{counts['automatisch']:>7} {counts['nur Rezept-Item']:>9} "
              f"{(yellow if unknown else str)(f'{unknown:>10}')}")
        for kind, count in counts.items():
            total[kind] = total.get(kind, 0) + count
    print(dim("  " + "─" * 86))
    print(bold(f"  {'Summe':18} {total.get('Rezepte', 0):>7} {total.get('Lehrer', 0):>7} "
               f"{total.get('Händler', 0):>8} {total.get('Drop', 0):>6} {total.get('Quest', 0):>6} "
               f"{total.get('automatisch', 0):>7} {total.get('nur Rezept-Item', 0):>9} "
               f"{total.get('unbekannt', 0):>10}"))
    print(dim("  Ein Rezept kann mehrere Quellen haben. „nur Item“: das Rezept-Item ist bekannt, "
              "seine Herkunft nicht."))

    build_data.heading("Änderungen gegenüber den vorhandenen Daten")
    changes = 0
    rows = [("Rezepte", old_sources, sources), ("Händler-NPCs", old_npcs, npcs)]
    if vendor_prices is not None:
        rows.append(("Händler-Preise", old_vendor_prices or {}, vendor_prices))
    rows += list(more_rows)
    for label, old, new in rows:
        added, removed, changed = count_changes(old, new)
        changes += added + removed + changed
        print(f"  {label:14} {len(new):>5} Einträge   {added} neu, {removed} entfernt, {changed} geändert")
    print()
    suspicious = suspicious_trainer_costs(sources, old_sources)
    if suspicious:
        print("  " + yellow(f"⚠ {len(suspicious)} Lehrerkosten prüfen – im Spiel beim Lehrer "
                            "(ohne Ruf-Rabatt) oder auf Wowhead Forever:"))
        for spell, old, new, reason in suspicious:
            change = f"{new:>6} (unverändert)" if old == new else f"{old if old is not None else '–':>6} → {new}"
            print(f"    {spell:>8}  {change:<22} {reason}")
        print()
    if held:
        print("  " + yellow(f"⏸ {len(held)} Lehrerkosten nicht übernommen – der alte Wert bleibt, bis sie "
                            "im Spiel bestätigt sind (CONFIRMED_TRAINER_COSTS in Tools/build_sources.py):"))
        for spell, old, new, reason in held:
            print(f"    {spell:>8}  {old} bleibt, neu wäre {new}  {reason}")
        print()
    if changes == 0:
        print("  " + green("✔ Keine Änderungen – die Daten sind aktuell."))
    elif dry_run:
        print("  " + yellow(f"➜ {changes} Änderung(en) – ohne --dry-run ausführen, um sie zu übernehmen."))
    else:
        print("  " + yellow(f"➜ {changes} Änderung(en) übernommen – Data/RecipeSources.lua wurde aktualisiert."))
    print()


def main():
    tools_dir = os.path.dirname(os.path.abspath(__file__))
    data_dir = os.path.join(os.path.dirname(tools_dir), "Data")
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--cache", default=os.path.join(tools_dir, ".cache"))
    parser.add_argument("--offline", action="store_true", help="keine Web-Zugriffe (nur der Cache)")
    parser.add_argument("--dry-run", action="store_true", help="nur prüfen und berichten, keine Dateien schreiben")
    parser.add_argument("--wow-dir", default=os.environ.get("WOW_DIR"),
                        help="WoW-Ordner (oder WOW_DIR): liest die Rabatt-Beobachtungen des Addons aus den "
                             "SavedVariables aller Accounts")
    parser.add_argument("--discounts", action="append", metavar="DATEI", default=[],
                        help="weitere ProfessionTooltip.lua (SavedVariables anderer Spieler) mit Rabatt-Beobachtungen")
    args = parser.parse_args()

    own_recipes, own_reagents = {}, set()
    for file_name, _ in build_data.PROFESSIONS.values():
        for spell_id, (_, _, reagents, _, _) in build_data.read_data_file(os.path.join(data_dir, file_name + ".lua")).items():
            own_recipes[spell_id] = file_name
            for item_id, _ in reagents:
                own_reagents.add(item_id)
    if not own_recipes:
        sys.exit("Keine Rezepte in Data/*.lua gefunden – zuerst Tools/build_data.py ausführen.")
    own_recipe_items = build_data.read_recipe_items(os.path.join(data_dir, "RecipeItems.lua"))

    print(build_data.dim("Lade ForeverDB-Addon-Daten …"), flush=True)
    texts, version = fetch_sources(build_data.WebCache(args.cache, args.offline))
    name_source = NameSource(args.cache, args.offline)
    print(build_data.dim("Ordne Drop-Quellen und Quests zu, lade Namen von Wowhead "
                         "(beim ersten Lauf einige Minuten) …"), flush=True)
    try:
        creatures, quests = quest_index(texts)
        sources, npcs, stats, matched = build(texts["Data/Recipes.lua"], texts["Data/NPCs.lua"],
                                              own_recipes, own_recipe_items,
                                              Resolver(creatures, quests, name_source))
    except ValueError as error:
        sys.exit(f"ForeverDB-Daten nicht lesbar: {error}. Es wurde nichts geschrieben.")
    if matched < MIN_MATCH * len(own_recipes):
        sys.exit(f"ForeverDB kennt nur {matched} von {len(own_recipes)} Rezepten – das Datenformat hat sich "
                 "vermutlich geändert. Es wurde nichts geschrieben.")

    ids = referenced_ids(sources, npcs)
    names = name_source.all_names(ids)
    if name_source.failed:
        sys.exit(f"{name_source.failed} Namensabfrage(n) bei Wowhead fehlgeschlagen – später erneut ausführen "
                 "(bereits geladene Namen bleiben im Cache). Es wurde nichts geschrieben.")
    poor = [locale for locale in LOCALES if len(names[locale]) < MIN_TRANSLATED * len(ids)]
    if poor:
        sys.exit(f"Zu wenige Namen für {', '.join(poor)} erhalten. Es wurde nichts geschrieben.")

    vendor_prices = vendor_reagent_prices(texts["Data/NPCs.lua"], own_reagents)
    print(build_data.dim("Lade die Fraktionen der Händler und Lehrer von Wowhead …"), flush=True)
    others = trainer_npcs(texts["Data/NPCs.lua"]) | reagent_vendor_npcs(texts["Data/NPCs.lua"], vendor_prices)
    factions = name_source.factions(set(npcs) | others)
    if name_source.failed:
        sys.exit(f"{name_source.failed} Fraktionsabfrage(n) bei Wowhead fehlgeschlagen – später erneut ausführen. "
                 "Es wurde nichts geschrieben.")
    trainers = trainer_factions(texts["Data/NPCs.lua"], factions)

    path = os.path.join(data_dir, "RecipeSources.lua")
    old_sources, old_npcs = read_existing(path)
    held = hold_trainer_costs(sources, old_sources)
    npcs = add_factions(keep_npc_places(npcs, old_npcs), factions)
    npc_factions = {npc: factions[npc] for npc in others - set(npcs) if npc in factions}
    sv_paths = saved_variables(args.wow_dir, args.discounts)
    observations, sv_files = discount_observations(sv_paths)
    old_discounts = read_discounts(path)
    old_npc_factions = read_number_table(path, "RegisterNPCFactions")
    discounts, discount_sources = derive_discounts(observations, old_discounts)
    vendor_path = os.path.join(data_dir, "VendorPrices.lua")
    old_vendor_prices = read_vendor_prices(vendor_path)
    names_changed = []
    if not args.dry_run:
        build_data.write_if_changed(path, output_lines(sources, npcs, version, trainers, npc_factions, discounts),
                                    GENERATED_LINE)
        build_data.write_if_changed(vendor_path, vendor_prices_lines(vendor_prices, version), GENERATED_LINE)
        os.makedirs(os.path.join(data_dir, "Names"), exist_ok=True)
        for locale in LOCALES:
            if build_data.write_if_changed(os.path.join(data_dir, "Names", locale + ".lua"),
                                           names_lines(locale, names[locale]), GENERATED_LINE):
                names_changed.append(locale)
    print_report(stats, version, sources, npcs, old_sources, old_npcs, args.dry_run,
                 vendor_prices, old_vendor_prices,
                 [("NPC-Fraktionen", old_npc_factions, npc_factions),
                  ("Ruf-Rabatte", old_discounts, discounts)], held=held)
    english_only = sum(len(re.findall(r"(?:^[dq]|,)=", field)) for encoded in sources.values()
                       for field in encoded.split("|") if field[:1] in ("d", "q"))
    print(f"  Namen: {len(ids)} NPCs, Objekte und Quests; je Sprache: "
          + ", ".join(f"{locale} {len(names[locale])}" for locale in LOCALES))
    print(f"  Ohne ID (bleiben englisch): {english_only} Angaben")
    with_faction = sum(1 for encoded in npcs.values() if encoded.split("|")[6:7] not in ([], [""]))
    print(f"  Fraktionen (Ruf-Rabatt): {with_faction} von {len(npcs)} Rezepthändlern, Lehrer von "
          f"{len(trainers)} Berufen, {len(npc_factions)} weitere Lehrer und Zutatenhändler")
    build_data.heading("Ruf-Rabatt (Anteil des Preises)")
    print(f"  Beobachtungen aus {sv_files} SavedVariables-Datei(en) von {len(sv_paths)}"
          + ("" if args.wow_dir or args.discounts else " – WOW_DIR setzen, um sie zu lesen"))
    for reaction, percent in sorted(discounts.items()):
        seen = ", ".join(f"{p} %: {n}" for p, n in sorted(observations.get(reaction, {}).items(), reverse=True))
        print(f"  {REACTION_NAMES[reaction]:12} {percent:>3} %   {discount_sources[reaction]}"
              + (f"   [{seen}]" if seen else ""))
    if names_changed:
        print(f"  Data/Names aktualisiert: {', '.join(names_changed)}")
    print()


if __name__ == "__main__":
    main()
