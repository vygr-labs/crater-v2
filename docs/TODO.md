# Crater (Qt) — Remaining Work

Punch-list of what's left before v1 / v1.1. Crater is essentially
feature-complete for a v1 core (Bible, Songs, Themes + editor, Schedule,
Media, Fonts, Projection + transitions, multi-monitor routing, NDI, and the
operator console are all done). What remains splits into: a couple of
genuinely-unbuilt features, a set of settings toggles that render but do
nothing yet ("Soon"), v1.1-deferred items, and tuning/loose ends.

Status legend: 🔴 unbuilt feature · 🟡 UI exists but inert · 🔵 v1.1 deferred · 🟢 works, rough edge

Line references are anchors, not guarantees — verify against current code before starting an item.

---

## 🔴 Features not built yet

### Strong's concordance — DONE (packaging pending)
Shipped: `StrongsService` (`core/src/StrongsService.cpp`) over two read-only bundled DBs (dictionary + KJV-with-Strong's), the `StrongsTab` with a Dictionary view (number/keyword search, language-scoped, full definition) and an interlinear Reader view (tappable Greek/Hebrew word tags → definition), and projection of a selected definition as auto-sized slides (falls back to the scripture theme).
- [x] `StrongsService` — lookup / search / browse / sections / resolveReference / chapter / tokenize.
- [x] Dictionary tab view + interlinear Reader view (`app/qml/tabs/strongs/`).
- [x] Projection render for a selected Strong's definition (`kind:"strongs"`, no-theme gates added).
- [x] **Packaging (scripts + CI)**: release.ps1 / release.sh stage both `strongs-*.sqlite` into `<exe>/legacy/` (three-tier resolve: `packaging/` cache → sibling electron tree → `data-v1` release download, SHA-256 verified); both CI workflows cache them; `.gitignore` updated. Installer picks up `legacy/` automatically.
- [x] **Uploaded both DBs to the `data-v1` GitHub release** so CI's download fallback works on a cold cache. SHA-256s baked into the release scripts: dictionary `27890d55…`, bible `8934fdf6…`.

Strong's is now fully shipped end-to-end (engine + UI + projection + packaging + CI).
- [ ] Dedicated `strongs` theme kind + per-output pinning (currently reuses the scripture theme). Optional.
- [ ] Minor: Dictionary and Reader share one search box (keyword vs reference), so toggling views leaves stale text.

### Song collections — DONE
Shipped: `CollectionService` over `collections` + `collection_songs` (V003 migration in songs.sqlite; many-to-many, cascade delete). Favorites stays a separate `is_favorite` flag.
- [x] `CollectionService` — create / rename / duplicate / destroy / addSong / removeSong / songIdsFor + a `collections` property with counts.
- [x] Sidebar "My Collections" lists real collections as expandable subgroups; bottom "+ ⚙" strip is live (create + manage the selected collection). Selection encoded as `collection:<id>`.
- [x] SongsTab filters to a selected collection; song context menu has an "Add to Collection…" submenu + "Remove from Collection".
- [ ] Optional later: drag-reorder of collections and of songs within a collection (schema has `sort_order`, no UI yet).

### Global search (command-palette)
Today search is **per-tab only** — each library tab owns its own `TabSearchBar`
bound to `AppState.searchText.<tab>` + `AppState.librarySearchMode.<tab>`. There
is no single entry point that searches *across* libraries. Build one.
- [ ] Global shortcut (e.g. `Ctrl+K` / `Ctrl+F`) that opens a floating search
      overlay with a single text input, mounted in `ModalLayer.qml` and driven
      by new `AppState` state (`globalSearch.open`, `globalSearch.query`).
- [ ] Fan out the typed query across the existing services and merge results into
      one grouped, ranked list: Scripture (`BibleService::search`), Songs
      (`SongService::search`), Strong's (`StrongsService::search`), Media
      (`MediaService`), Themes (`ThemeService`), Schedule items. Debounce like
      `ScriptureTab._debouncedQuery` (`ScriptureTab.qml:51-58`).
- [ ] Grouped results with keyboard nav (↑/↓ across groups, Enter to act) and a
      per-row primary action: reveal in its tab, add to schedule, or send to
      Preview/Live. Reuse `SearchHit`/`Song` value types where possible.
- [ ] Empty / loading / no-result states; remember last query per session.

---

## 🟡 Settings that render but do nothing (disabled + "Soon" badge)

Each needs backing infrastructure, not just flipping `enabled: true`.

### Appearance (`app/qml/dialogs/settings/AppearanceSection.qml`)
- [x] Theme picker (**Dark / Light / Midnight / Auto**) — DONE. `Theme.qml` now
      holds a palette registry (`_darkPalette` / `_lightPalette` /
      `_midnightPalette`) and `Theme.color` is a live binding on the active
      palette, so every `Theme.color.*` site recolors instantly with no restart.
      Selection persists via the existing `SettingsService.themeMode`;
      **Auto** follows the OS via `Qt.styleHints.colorScheme`. Operator-console
      only (projected slides use their own `.craterheme` themes). Add a theme =
      add a palette QtObject + one row to `Theme.themes`. (QML-only, no C++.)
- [x] **Tier 1 extra themes** — DONE. Added **High Contrast** (accessibility:
      pure-black surfaces, AA/AAA text at every tier, bright saturated accents,
      cyan-on-black brand), **Dusk** (warm low-blue dark for dim booths /
      long rehearsals), and **Sepia** (warm parchment light for long reads,
      ties to the warm-gold heritage). Same mechanism — one palette QtObject +
      one `Theme.themes` row each. Picker `Flow` wraps to 6 swatches unchanged.
- [x] **Tier 2/3 extra themes** — DONE. Added all eight as full 45-token
      palette QtObjects (+ registry row + `paletteFor()` case each). *Tier 2
      established palettes*: **Nord** (frost-cyan brand), **Solarized
      Dark/Light** (cyan brand, kept for teal continuity), **Gruvbox** (muted
      blue-teal brand), **Dracula** (purple brand). *Tier 3 brand-hue variants
      of Dark* (Dark's neutrals, only the brand family swapped): **Royal
      Purple** (violet-800), **Amber** (goldenrod), **Ecclesial Blue**
      (blue-800). Picker now shows 14 swatches + Auto; the `Flow` wraps.
      Note: **Amber** is the one to watch — its gold selection accent shares a
      temperature with Preview champagne / Warning amber; drop it first if the
      warm hues blur.
- [ ] *Deferred refactor (not blocking):* base-palette + per-theme override
      layer so a variant is ~5 tokens instead of a full ~45-token copy. Today
      all 14 palettes spell out every token (no inheritance) — fine at this
      count, worth doing before the next wave of variants.
- [ ] **Language** switcher, `:143-156` — no i18n catalog.

### Scripture (`app/qml/dialogs/settings/ScriptureSection.qml`)
- [ ] **Highlight current verse**, `:76-100` — no verse-rendering site to highlight.
- [ ] **Show book:chapter in footer**, `:103-127` — no slide-footer rendering.

### Song (`app/qml/dialogs/settings/SongSection.qml`)
- [ ] **Default theme** picker, `:55-79` — needs a theme popover (shared `SelectChip` dropdown is itself a "future wire-up").
- [ ] **Auto-advance slides**, `:84-108` — no timer infrastructure.

### NDI (`app/qml/dialogs/settings/NdiSection.qml`)
- [ ] **Quality / format** selector, `:204-227` — fixed to Native BGRA for v1.
- [ ] **Include audio**, `:231-254` — no audio tap.

---

## 🔵 v1.1 (explicitly deferred; preview UI exists)

### Phone remote-control server
The interactive remote (go-live / next / prev / blank / search / add-to-schedule from a phone).
- [ ] WebSocket/TCP control server + message-schema validator + PIN auth + LAN-bind + rate limit (see architecture.md §5.2). None exists.
- [ ] Enable the disabled preview controls in `RemoteControlSection.qml:167-222` (enable toggle, port, require-password).
- Note: `BrowserCastService` (`app/src/BrowserCastService.cpp`) is real and working, but it's a **one-way, view-only** MJPEG/video cast to a TV/phone browser — not a control channel. Self-documented as "temporary / removable."

### Multi-output (stage monitor + dynamic outputs)
- [ ] `OutputService` already has the full registry / theme-slot / transition plumbing (`registerOutput`, `stage` builtin), but **no window renders anything except `primary` and `ndi`**. Wire a real Stage Monitor window + generic dynamic-output windows to consume the existing bindings (`app/qml/components/ProjectionScene.qml:18` marks stage "reserved for v1.1").
- [ ] The Projection settings rows are aspirational mockups: NDI toggle `ProjectionSection.qml:370-411`, Stage Monitor `:415-456`, "Add output" (decorative) `:459-487`, "Clear output when idle" (no idle timer) `:503-527`.
- [ ] Theme context-menu "Set for Stage Monitor (Soon)" (`ThemesTab.qml:738-746`) writes to `OutputService.setThemeIdFor("stage", …)` but nothing consumes it yet.

### Auto-update
- [ ] No `UpdateService` / in-app updater. Updates are manual via `scripts/release.{ps1,sh}` + the CI release workflow only.

---

## 🟢 Tuning / loose ends (works, but rough)

### NDI
- [ ] On-demand render mode (latest commit `d08c17c`) ships **off-by-default** (`app/src/NdiRenderer.cpp:349`, toggle `NdiSection.qml:350`) — finish validating, then decide default.
- [ ] Canvas size **hardcoded 1920×1080** (`NdiRenderer.cpp:32-33`) — the headless path won't render themes whose canvas isn't 1080p. Parameterize.
- [ ] Two capture paths advertise **different frame rates** — legacy `30000/1001` (`NdiService.cpp:516`) vs headless `60000/1001` (`NdiService.cpp:576`). Reconcile.

### Search quality — Scripture & Songs — mostly DONE
Both FTS5 **trigram** searches (Scripture `BibleService::search`, Songs
`SongService::search`) were raised to a "great search" bar. The core wins:
- [x] **Safe query sanitization** — new shared `crater::db::buildFtsQuery`
      (`core/src/db/FtsQuery.cpp`) turns raw input into a valid FTS5 MATCH:
      every term becomes a quoted string literal (operator chars inert), sub-3-
      char terms the trigram tokenizer can't match are dropped, and a small
      operator set is honored — `"quoted phrases"`, `a OR b`, `-term`/`NOT`.
      Fixes the whole silent-empty class (`God is love` used to return nothing
      because `is` zeroed the AND; a stray quote used to be a swallowed syntax
      error). Wired into both services.
- [x] **Ranked results.** Songs now use a **title-weighted** `bm25(songs_fts,
      10, 6, 1)` (title ≫ author ≫ lyrics) instead of equal weights; Scripture
      was already bm25-ordered. Both `ORDER BY score`.
- [x] **Match highlighting.** Shared `SearchFormat` singleton
      (`app/qml/SearchFormat.qml`) bolds matched terms in the verse text, song
      title/author, and the lyric snippet (`Text.StyledText`). *Note:* the FTS
      tables are **contentless**, so SQLite's `snippet()`/`highlight()` can't be
      used — highlight is built from the joined-back text instead.
- [x] **Matched-lyric snippet.** `Song.snippet` carries a word-boundary excerpt
      of the first matching lyric line (`SongService::makeSnippet`), shown in the
      result row in place of the author subtitle for lyrics hits.
- [x] **Search all translations.** Scripture gear-menu toggle
      (`AppState.scriptureSearchAllTranslations`) searches every imported version
      at once; each hit shows its own translation chip.
- [x] **Strong's LIKE escaping** — `%`/`_` in the query are now escaped
      (`ESCAPE '\'`) so they match literally instead of acting as wildcards.

Remaining follow-ups (nice-to-have, not blocking):
- [x] **Unified song search — title AND lyrics together — DONE.** New **All**
      mode (now the default) in the Songs search dropdown runs one unified FTS
      match across title + author + lyrics (title-weighted bm25 + snippet + the
      typo-tolerant fuzzy fallback). The old "lyrics" mode — which was silently
      cross-field — is now genuinely lyrics-scoped via an FTS column filter
      (`SongService::search(query, field)` → `{lyrics}:(…)`). Title/Author stay
      as optional narrowing substring filters. Follow-up below still covers
      routing Title/Author through FTS for ranking + fuzzy.
- [ ] **More scoping.** Scripture book / testament filters; Songs field-scoped
      (title-only vs lyrics) + filter by collection — the title/author modes are
      still in-memory JS substring filters (`SongsTab.qml`), not FTS.
- [x] **Typo tolerance** for Songs — DONE. When exact FTS returns nothing,
      `SongService::search` runs a bounded-Levenshtein fuzzy fallback over song
      title + author word tokens (`boundedLevenshtein`/`fuzzyScore`), returning
      the closest matches flagged `Song.fuzzy`. SongsTab labels the set
      "N similar to …". Runs in the default (cross-field lyrics) mode; the
      title/author JS-substring modes don't fuzz yet (folded into the unified-
      search item above).
- [x] **Recent-search history** — DONE. Session-only per-tab history
      (`AppState.recentSearches` / `pushRecentSearch`, capped at 8, de-duped),
      captured when the search box loses focus with a real query, surfaced as a
      "Recent ⌄" pill in `TabSearchBar` that opens a context menu of past
      queries (+ Clear). (Sort options — recent/newest/oldest — already exist in
      the Songs gear menu via `librarySortMode`.)
- [ ] Highlight the current verse on the **projected slide** once "Highlight
      current verse" lands (`ScriptureSection.qml:76-100`).

### Media
- [ ] Video duration extraction works for new imports, but there's **no backfill**: a video imported before the V004 column (thumbnail already on disk) is skipped by `ensureForAllVideos` (`VideoThumbnailer.cpp:118`), so its duration badge stays hidden. Add a one-time re-probe.

### Tests
- [ ] Tests are OFF by default (`core/CMakeLists.txt:172`); only `LyricsDSL` and the `.craterheme` bundle round-trip are covered.
- [ ] No coverage for **Bible FTS search** or **MediaService import boundary-validation** — the two riskiest areas. Also untested: Song/Schedule/Projection/Output/Settings/Font services, the DB layer, migrations, and both importers.

### Housekeeping
- [ ] App migration numbering skips **V007** — files go V001–V006 then V008 (`core/CMakeLists.txt:155-164`, `core/src/db/migrations/app/`). Confirm the skip is intentional (reserved / removed) and not a lost migration.
- [ ] README porting-status table was stale; refreshed to match reality.
