# Development

Notes for working on Profession Tooltip. For what the addon does, see the [README](README.md).

## Structure

| File | Purpose |
|---|---|
| `Core.lua` | Namespace, event bus (`ns.RegisterEvent`), internal messages (`ns.On`/`ns.Fire`), SavedVariables, spell name cache |
| `Locales/*.lua` | Texts; `enUS` is the base, other languages only override what they translate |
| `Professions.lua` | List of professions (skill line ID, icon, order), detection via `GetProfessions()` |
| `Database.lua` | Recipe registry, indexes ingredient → recipes and item → recipes (built once, on demand) |
| `Data/<Profession>.lua` | **Generated** recipe data, one file per profession |
| `Data/RecipeItems.lua` | **Generated**: recipe item → taught spell |
| `Data/CreatedCounts.lua` | **Generated**: crafted quantity for recipes producing more than 1 item |
| `Data/RecipeSources.lua` | **Generated** by `Tools/build_sources.py`: where each recipe is learned (trainer, vendor, drop, quest) and the vendors' places, packed in strings |
| `Data/VendorPrices.lua` | **Generated** by `Tools/build_sources.py`: unit vendor buy prices for unlimited vendor reagents |
| `Data/Names/<locale>.lua` | **Generated** by `Tools/build_sources.py`: names of vendors, drop sources and quests by ID; `enUS` is always loaded, the others only for their client language |
| `Data/Darkmoon.lua` | **Maintained by hand** (26 items, no generator): items Darkmoon Faire quests take, amount, reward and level, from CMaNGOS classic-db `quest_template` (the client has no quest requirements); source quest IDs are in the file header |
| `Sources.lua` | Unpacks recipe sources on demand and turns them into text (short tag, detailed lines), filters vendors by faction, sets the map pin; zone, faction and currency names come from the client |
| `Characters.lua` | Account-wide snapshot per character (for "Known by" / "Learnable by") |
| `Scanner.lua` | Reads learned recipes and their difficulty from the open profession window |
| `Tooltip.lua` | Builds the tooltip sections (recipe item, crafted with, ingredient); lines are cached per item and held keys that matter (`showList`, `showUnknown`, `showOthers`, `showFull`) |
| `GatheringTooltip.lua`, `Data/Gathering.lua` | Required ranks on red world gathering labels; `Data/Gathering.lua` is **generated** by `Tools/build_gathering.py` (object IDs, node names in every client language), skinning requirements follow the creature level |
| `Legacy.lua` | Transition from Cooking Tooltip / Alchemy Tooltip (take over settings, disable old addons) |
| `UI/Widgets.lua` | Reusable UI building blocks (`Column:Header/Check/Choice`) |
| `UI/ConfigWindow.lua` | Settings window with tabs and live preview |
| `UI/RecipeWindow.lua` | Window "Missing recipes": unlearned recipes of a profession with required skill and source, filters, own scrolling list |
| `UI/MinimapButton.lua`, `UI/SettingsPanel.lua` | Minimap button (left-click settings, right-click missing recipes), entry under Options → AddOns |
| `Libs/` | Bundled LibStub, CallbackHandler, LibDataBroker and LibDBIcon (loaded before addon code); see `Libs/README.md` for sources |
| `Tools/` | Data generator for `Data/*.lua` (not loaded by WoW, not part of the release) |

Data flow: data files register recipes → `Database` builds the ingredient index → `Scanner`
remembers per character which spells are learned → `Tooltip` combines both.
Changes to settings or scan data fire `SETTINGS_CHANGED` or `DATA_CHANGED`; the tooltip cache
and the settings window listen to them.

Recipe format in `Data/*.lua`:

```lua
[spellID] = { requiredSkill (0 = unknown), "Fallback name", { itemID, count, ... },
               createdItem (0 = none), yellowAt, greenAt, grayAt },
```

The tooltip shows the localized spell name from the client; the fallback name is only used if
the client does not know the spell.

## How learned recipes are detected

1. **Scan:** When a profession window is opened, `Scanner.lua` reads all learned recipes.
   Recipes that are not (yet) in the data are added together with their reagents.
2. **Without scan:** `C_SpellBook.IsSpellKnown(spellID)` reports learned recipes even if the window was
   never opened.
3. **Color:** Calculated from the current profession skill and the difficulty levels in the
   data, so it stays up to date while skilling – without another scan.

## Testing in game

Offline regression checks (run from the repository root):

```sh
luajit Tools/test_gathering.lua
luajit Tools/test_review.lua
luajit Tools/test_unlearned_difficulty.lua
luajit Tools/test_locales.lua
luajit Tools/test_professions.lua
luajit Tools/test_minimap.lua
luajit Tools/test_sources.lua
luajit Tools/test_extras.lua
luajit Tools/test_craft_cost.lua
luajit Tools/test_display_modes.lua
python3 -m unittest discover -s Tools -p 'test_*.py'
```

The same tests run on every push (`.github/workflows/tests.yml`) and before a release is built.

To test in game, link the repository into the AddOns folder of the Forever client:

```sh
ln -s /path/to/ProfessionTooltip \
      "/path/to/World of Warcraft/_forever_/Interface/AddOns/ProfessionTooltip"
```

When the addon runs directly from the repository, the settings window shows the version "dev".
Inside the repository the data generator needs to know the WoW folder:

```sh
WOW_DIR="/path/to/World of Warcraft" python3 Tools/build_data.py
```

## Regenerating the data

The recipe data is extracted from the WoW: Forever game files with `Tools/build_data.py` and
shipped with the addon. After a game patch: run the script, bump the version, publish an
update. See [Tools/README.md](Tools/README.md) for details.

Where recipes come from is not in the game files. `Tools/build_sources.py` takes it from
ForeverDB.net's published addon data and writes `Data/RecipeSources.lua`; run it after
`build_data.py`, since it only covers recipes that are in `Data/*.lua`. The data is GPL-3.0 with
an attribution term: the "Data: ForeverDB.net" line in the file, the credit in the README and the
credit line in the "Missing recipes" window must stay.

## Release

1. In `CHANGELOG.md`, rename `## Unreleased` to the new version (e.g. `## 1.1.0 – 2026-11-10`) and commit.
   Only this section is posted as "What's new" on CurseForge, Wago and GitHub
   (`.github/scripts/extract_changelog.py`); the release stops if the section is missing.
   If the version brings new options, also raise `NEWS_VERSION` in `Core.lua` to it and update the
   `NEWS_OPTIONS` text in all locales: existing users then see it once in chat. Otherwise leave both alone.
2. Create and push a tag – the version in the TOC is taken from the tag automatically:
   ```sh
   git tag v1.0.0
   git push origin v1.0.0
   ```
3. The GitHub Action (`.github/workflows/release.yml`) builds the zip with the BigWigs packager
   (without `Tools/`) and publishes it as a GitHub release.

Additional upload targets are set up once:

| Target | Secret in the GitHub repo (Settings → Secrets → Actions) | Entry in `ProfessionTooltip.toc` |
|---|---|---|
| Wago | `WAGO_API_TOKEN` (wago.io → Account → API Keys) | `## X-Wago-ID: <ID>` |
| CurseForge | `CF_API_KEY` (curseforge.com → Account → API Tokens) | `## X-Curse-Project-ID: <project ID>` |

Alternatively, Wago can pick up the GitHub releases directly via its GitHub integration.
