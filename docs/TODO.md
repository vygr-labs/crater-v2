# Crater (Qt) — Remaining Work

Punch-list of what's left before v1 / v1.1. Crater is essentially
feature-complete for a v1 core (Bible, Songs, Presentations, Themes + editor,
Schedule, Media, Fonts, Projection + transitions, multi-display output incl. a
stage monitor, NDI, and the operator console are all done). What remains splits into: a couple of
genuinely-unbuilt features, a set of settings toggles that render but do
nothing yet ("Soon"), v1.1-deferred items, tuning/loose ends, and a
forward-looking competitive-parity roadmap (what ProPresenter has that we don't).

Status legend: 🔴 unbuilt feature · 🟡 UI exists but inert · 🔵 v1.1 deferred · 🟢 works, rough edge · 🟣 v2 / competitive parity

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

### Global search (command-palette) — DONE
A cross-library command palette, `Ctrl+K`. `GlobalSearchOverlay.qml` (mounted in
`ModalLayer.qml` under `activeModal === "globalSearch"`, toggled by the Ctrl+K
`Shortcut` in `Main.qml`) is a two-pane palette: grouped results on the left, a
live detail preview on the right. All aggregation is **pure QML** — it calls the
existing `Q_INVOKABLE` searches, so it inherits any ranking work from the
`search-quality` branch with zero merge surface.
- [x] `Ctrl+K` opens/closes a floating overlay driven by `AppState.openGlobalSearch()`
      / `closeGlobalSearch()` + a session-persisted `AppState.globalSearchQuery`.
- [x] Fan-out (200 ms debounce) across Scripture (`BibleService.search` scoped to the
      active translation + a `parseReference` direct hit), Songs (`SongService.search`),
      Strong's (`StrongsService.search`, when available + tab on), Media / Themes
      (client-side title/name filter over `allMedia` / `allThemes`), merged into
      grouped, per-service-ranked results (cap 6/group + "+N more").
- [x] Grouped keyboard nav (↑/↓ across groups) + a **detail preview pane** — song
      lyrics (`fetchSong`), full verse, media thumbnail, theme swatch — so the
      operator confirms the hit before acting. Canonical item builders mirror the
      per-tab builders, so a hit stages/projects/schedules identically to its tab.
- [x] **Configurable per-type primary action** (Settings → Search): each result type
      maps to Preview / Reveal / Go Live (`SettingsService.globalSearchActions`,
      persisted). Defaults differ by type. Every row also exposes all actions as
      buttons; `Enter` = primary, `Ctrl+Enter` = Go Live, `Shift+Enter` = Schedule.
- [x] Empty / no-result states; last query remembered per session.
- [x] **Reveal + Preview + lyric targeting.** Acting on a song/scripture hit now
      *also* reveals and highlights its row in the Songs/Scripture tab, not just
      one pane. For songs the detail pane's lyric sections are selectable (the
      matched verse is pre-selected; click / `Tab` / `Shift+Tab` / double-click to
      retarget) and Enter stages that exact section into Preview — jumped to and
      highlighted — via `AppState.pushLibraryPreview(item, page)`. The palette
      also animates in **and** out (`ModalShell` scale+fade; `ModalLayer` keeps it
      mounted through the exit via a `closed()` signal, respecting Reduce Motion).
- [ ] Follow-ups: fuzzy/typo-tolerant matching; a "recent searches" row; include
      current **schedule items** as a searchable group.

### Presentation decks (sermon notes) — DONE
Crater had three ways to put words on a screen (song lyrics, a scripture
passage, a Strong's definition) and all three were *lookups* — the operator
finds text that already exists. A deck is the missing fourth case, where the
words do not exist until somebody writes them: sermon points, announcements, a
welcome slide.
- [x] `PresentationService` + `Presentation` value type over a new
      `presentations` table (**V010**). Slides live in one JSON column: a deck is
      read and written whole, is a few KB, and nothing queries across slides.
- [x] Slide shape is `{title, body, notes}`. `title`/`body` are what the
      congregation sees; **`notes` are the preacher's**, read only by
      `StageScene`, so they reach a confidence monitor and never the audience.
- [x] `PresentationsTab` (library, between Media and Themes) + a
      `PresentationEditorDialog` with slide reorder / duplicate / delete, a
      per-deck theme override, and a dot marking slides that carry notes.
- [x] `AppState.buildPresentationItem` emits the same canonical item shape every
      other kind uses, so Preview / Live / Schedule / projection needed no
      special case — decks just fill two page fields the other kinds leave unset.
- [x] **Presentation themes.** New `presentationTitle` / `presentationBody` text
      linkages (validated in `ThemeService`, resolved in the live layer, the
      library monitors, the tile previews and the editor canvas), a new
      `group.anchor: "center"` in `ThemedNodeGraph`, and three built-in themes in
      V010 — the V001 "Stage Bold" row is rewritten in place because its v1
      single-`custom`-text-node shape could not render a slide even in principle.
- [ ] Follow-ups: decks are not in the `Ctrl+K` global search yet; no import
      from PowerPoint / Google Slides; slide reorder is buttons, not drag.

### Onboarding & shortcut discoverability — not built
Nothing today teaches a new operator the app, and its power features are
invisible: `Ctrl+K` global search, `Ctrl+L` logo toggle, the Preview / Live /
Schedule arrow-key navigation, and the palette's `Ctrl+Enter` / `Shift+Enter`
modifiers are undiscoverable — you only know them if you've read the code.
- [ ] **In-app tutorial / first-run walkthrough.** A guided onboarding tour
      (coach-marks or a step-through) that introduces the console on first launch
      — Library tabs, Schedule, the Preview → Live flow, Themes — with a way to
      re-open it later (a Help entry). Gate it on a persisted "seen" flag (a
      `SettingsService` bool, mirroring `hasExplicitLanguage()`).
- [ ] **Keyboard-shortcut reference.** A discoverable cheat-sheet of every
      shortcut — a `?` / `Ctrl+/` overlay and/or a Settings ▸ Shortcuts page — so
      operators can actually find `Ctrl+K` and friends. Today shortcuts are
      scattered across `Main.qml` `Shortcut`s and per-view `Keys` handlers;
      consider centralizing them into one registry so the sheet can't drift out
      of sync with what the keys really do.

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
- [x] **Language** switcher — DONE. Full runtime i18n: the console is authored
      with `qsTr()` (559 unique strings), harvested via `lupdate` into
      `app/i18n/crater_<code>.ts` catalogs. `app/src/TranslationService.{h,cpp}`
      (QML singleton) installs the persisted catalog before first paint and
      swaps it **live** (`QTranslator` + `QQmlEngine::retranslate()`, no restart);
      choice persists in `SettingsService.language`. The Appearance picker is a
      searchable `Combobox` over `TranslationService.availableLanguages`. Ships
      20 AI/community-assisted languages (es, pt_BR, fr, de, it, nl, ru, uk, pl,
      ro, zh_CN, zh_TW, ko, ja, id, fil, sw, hi, vi, ar) + English source;
      untranslated strings fall back to English. Drop-in `crater_<code>.qm` in
      `<AppData>/Crater/translations/` adds languages with no rebuild. Pipeline +
      docs in `tools/i18n/` and `app/i18n/README.md`.
  - [x] *Auto-detect OS language on first run* — DONE.
        `TranslationService::detectSystemLanguage()` matches
        `QLocale::system().uiLanguages()` to a shipped catalog (exact region →
        language-only → Chinese script/region routing); adopted before first
        paint on a fresh install and persisted. `SettingsService.hasExplicitLanguage()`
        distinguishes first run from an explicit English choice.
  - [ ] **RTL layout mirroring (Arabic / Hebrew)** — own PR, multi-day; NOT a
        flag flip. Arabic text already renders RTL inside its fields, but the
        console layout is LTR. Plan: gate `LayoutMirroring.enabled` +
        `childrenInherit` on the active locale's RTL flag (auto-mirrors anchors /
        `Row` / positioners / Layouts — ~60–70%), then hand-fix what it doesn't
        touch: window-level popovers (`PopoverMenu` / `Combobox` / context menu
        position via manual `mapToItem` + `x`), directional icons (chevrons /
        arrows), hardcoded `Text.AlignLeft/Right`, and gradient / drop-shadow
        directions. The absolute-positioned theme-editor canvas likely stays LTR
        by design. Requires Arabic visual QA across ~54 QML files.
  - [ ] *Smaller i18n follow-ups:* expand the bundled language set; optional
        `QLocale::setDefault()` on switch so numbers / dates localize too; a few
        strings use a bare `%2` plural hack (`"Delete %1 item%2?"`) that other
        languages can't pluralize — needs a real plural form.

### Scripture (`app/qml/dialogs/settings/ScriptureSection.qml`)
- [x] **Highlight current verse** — DONE. `SettingsService.highlightCurrentVerse`
      (default off). When on, `ScriptureTab.buildItemFromVerses` bakes a
      multi-verse passage into one page per verse (whole passage shown, active
      verse bright, rest dimmed `{color=gray}`), so the existing slide nav walks
      the highlight — no `ProjectionService`/render-layer change. Dimming is
      color-only so the auto-fit size is stable across pages.
- [x] **Show book:chapter in footer** — DONE. `SettingsService.showScriptureFooter`
      (default off) + a render-time reference-line overlay in
      `ProjectionContentLayer` (composed from `scriptureRef`), drawn on top of
      the theme so it's honored regardless of theme authoring; hides when blanked.

### Song (`app/qml/dialogs/settings/SongSection.qml`)
- [x] **Default theme** picker — DONE. A `Combobox` bound to
      `ThemeService.defaultFor/setDefaultFor("song")` — the existing kv-backed
      per-kind default (a second entry point to ThemesTab's "Set as default"),
      not a new `SettingsService` key.
- [x] **Auto-advance slides** — DONE. `SettingsService.autoAdvance` /
      `autoAdvanceDelaySeconds` / `autoAdvanceLoop`; a `Timer` in `LivePanel`
      re-arms a full delay on each page change and is gated on a live,
      multi-slide, non-blanked item. Delay + stop/loop controls added.

### NDI (`app/qml/dialogs/settings/NdiSection.qml`)
- [x] **Quality / format** selector — DONE. `SettingsService.ndiPixelFormat`
      (bgra/bgrx/uyvy) + `ndiResolution` (native/720p), read by `NdiService` at
      broadcast start. Both frame builders route through `sendResolvedFrame()`:
      BGRA/BGRX direct, a BT.709 UYVY 4:2:2 packer (second ping-pong buffer),
      and an optional `scaled()` downscale. Format/Resolution pickers replace
      the disabled chip. *UYVY color path is unverified on a real receiver.*
- [ ] **Include audio**, `:231-254` — **deferred (large, not a toggle).** No PCM
      tap exists: QtMultimedia's `QAudioOutput` is playback-only (no sample
      callback / probe), and the NDI wrapper (`NdiAbi.h`) has no audio ABI. Needs
      (a) mechanical NDI audio-frame ABI + `clock_audio=true`, and (b) a real
      capture subsystem — either re-architecting `MediaPlaybackService` audio
      onto a `QAudioSink`/`QIODevice` we own, or Windows WASAPI loopback. Scope
      also needs defining (today only foreground video on the open primary output
      makes sound; theme-video backgrounds are muted). Row stays "Soon".

---

## 🔵 v1.1 (explicitly deferred; preview UI exists)

### Phone remote-control server
The interactive remote (go-live / next / prev / blank / search / add-to-schedule from a phone).
- [ ] WebSocket/TCP control server + message-schema validator + PIN auth + LAN-bind + rate limit (see architecture.md §5.2). None exists.
- [ ] Enable the disabled preview controls in `RemoteControlSection.qml:167-222` (enable toggle, port, require-password).
- Note: `BrowserCastService` (`app/src/BrowserCastService.cpp`) is real and working, but it's a **one-way, view-only** MJPEG/video cast to a TV/phone browser — not a control channel. Self-documented as "temporary / removable."

### Multi-output (stage monitor + dynamic outputs) — DONE
Shipped: every registered output now carries its own **display assignment**,
enable flag and content mode, and `Main.qml` instantiates a window per enabled
entry. That was the one missing piece — the registry could always describe how
an output should *look*, but not where it should *go*, so a second window had
nowhere to be.
- [x] `OutputBinding` gained `enabled` / `screenIndex` / `screenName` /
      `contentMode`; `OutputService` gained the matching accessors plus
      `screenIsContested`. `screenIndexFor("primary")` deliberately **aliases**
      the pre-existing global `selectedScreenIndex` rather than duplicating it,
      so the Output settings picker and the replug-by-name recovery keep one
      source of truth.
- [x] **Replug survival for extra outputs.** `resolveStrictScreenIndex` re-resolves
      by remembered display NAME on hot-plug, and returns -1 (dark) rather than
      clamping when that display is gone — a confidence monitor must never walk
      onto the operator console mid-service the way a clamped index would.
- [x] `OutputWindow.qml` — one window per extra output. Kept separate from
      `ProjectionWindow.qml` on purpose: that file's ~250 lines of single-screen
      safety logic exist because the AUDIENCE output shares a machine with the
      console, and none of it applies to an output given a display by name.
- [x] `StageScene.qml` — a real **presenter view**: live text fitted to its
      area, the preacher's speaker notes, the next page's first lines (or the
      next schedule row), a clock, and an amber tag when the audience screen is
      blanked or showing the logo. Deliberately unthemed (see its header).
- [x] Stage display settings (Settings ▸ Projection ▸ Stage Display): show next,
      notes, clock and timer, and a text size. `SettingsService.stageDisplay`.
- [x] Stage timer: a service timer or countdown started from the top bar's
      Stage timer button, shown in the stage display's top bar (`StageTimer`).
- [x] Settings ▸ Projection ▸ Multiple Outputs is live — per-output screen picker
      (incl. "Not assigned"), Mirror/Stage mode, enable toggle, inline rename,
      remove, plus contested-screen / on-console / display-gone warnings. "Add
      output" registers for real.
- [x] Theme context-menu no longer says "(Soon)": it enumerates every registered
      output in mirror mode, and says *why* when there are none to offer.
- [ ] Remaining from this section: **"Clear output when idle"**
      (`ProjectionSection.qml`) is still a mockup — no idle timer exists.

### Auto-update
- [x] **DONE — shipped, see `docs/auto-update.md`.** `UpdateService`
      (`app/src/`) checks GitHub's `/releases/latest` on each launch,
      downloads the platform installer, verifies its SHA-256 against the
      release's `SHA256SUMS.txt` (or the asset's API digest) and refuses to
      install anything it cannot verify. Settings > Updates is the whole
      operator surface; a dot on the settings gear is the only ambient
      affordance. Installing is always an explicit press behind a confirm —
      nothing restarts the app on a timer. The release workflow now emits
      `SHA256SUMS.txt`, and `crater.iss` gained a `/LAUNCH=1` parameter so a
      silent in-app update brings Crater back up.
- [ ] *Follow-ups:* artifacts are unsigned, so the hash chain plus TLS is the
      whole integrity story — code signing needs a certificate. macOS is
      "open the .dmg and drag", not a real self-replace. `fetchChecksums()`
      first runs for real on the next release, since no published release
      carries `SHA256SUMS.txt` yet.

---

## 🟣 Competitive gaps vs ProPresenter (v2 / market-parity roadmap)

Forward-looking, beyond the v1/v1.1 punch-list above: features ProPresenter (the
incumbent) ships that Crater does not. Core slide-driving is already at rough
parity (Bible, Songs, Themes + editor, Schedule, Media, transitions, NDI out,
operator console) — the gaps are mostly **production / integration**, not
presentation. Ordered by how much a real church deployment feels each one.

Several PP features already have a home above and are **not** repeated here:
Stage Display → *Multi-output* (done), interactive phone control → *Phone
remote-control server* (§🔵), in-app updates → *Auto-update* (done), cross-library
search → *Global search* (§🔴), verse highlight / book:chapter footer /
auto-advance → *Scripture & Song settings* (§🟡).

### Tier 1 — biggest deployment blockers
- [ ] **Planning Center Online + CCLI SongSelect integration.** Import service
      plans from PCO and pull song lyrics legally from SongSelect, with CCLI
      usage reporting. The single biggest "why we bought ProPresenter" feature
      for US churches. New `PlanningCenterService` / `SongSelectService` (OAuth +
      REST), mapping imports onto the existing `ScheduleService` + `SongService`.
- [ ] **Props / lower-thirds / overlay layer.** A persistent overlay drawn
      *above* the current slide and toggled independently — logos, name tags,
      sponsor bugs, "baby in the nursery" banners — without disturbing what's
      live. New always-on output layer in `ProjectionScene.qml` + a Props
      library/tab; distinct from the theme/content layer.
- [x] **Timers, clocks & live messages.** A live overlay on the audience
      output (projector, mirror outputs and NDI): countdown by duration or to a
      time of day, count-up with pause and resume, wall clock, and free-text
      messages with quick presets. Position top / center / bottom, background
      none / dim / solid. It sits above the content and the logo, so it stays
      through clear, logo and slide changes. `LiveMessages` (state) and
      `LiveOverlayLayer` (in `ProjectionScene`), opened from the TopBar
      **Messages** button or **Ctrl+Shift+M**. The stage display keeps its own
      `StageTimer`.
  - [x] The overlay's look (position, background, clock format) is kept
        across restarts (`SettingsService.overlayStyle`). A countdown can
        hide itself at zero. The stage display shows what the overlay is
        showing, as an "ON SCREEN" tag.
  - [x] **Stage dialog** (top bar **Stage**, **Ctrl+Shift+T**): the stage
        timer (countdown of any length, until a time of day, count up), and
        messages to the stage only (`StageMessage`: a banner that flashes in
        and stays until cleared), beside a live preview of the stage display.
        Settings gains the stage clock format, the countdown warning time and
        a preview. The stage shows both passages of split scripture, the
        picture for an image, and a video's time left.
  - [x] **Media on the stage.** A live video plays on the stage display
        (muted, from the audience output's own decoder, so no second decode)
        and fills the body, since the pastor watches it from the pulpit. Its
        timing sits in the header (VIDEO LEFT 1:31, ENDS 19:37, LOOPS, NO
        SOUND; amber when paused and for the last ten seconds) with a thin
        progress line under it. A presentation slide that is only a picture or
        video shows it, and the Next box shows the next picture slide. While
        auto-advance runs, the header shows NEXT IN 0:07.
  - [ ] Follow-ups: the operator's own message presets; per-output targeting
        of the overlay (audience only, NDI only); the overlay's font following
        the theme.

### Tier 2 — strong differentiators
- [ ] **Live video input as a source.** Bring a camera / NDI / Syphon feed in as
      a slide background or full-screen source. Today NDI and `BrowserCastService`
      are **output-only** — nothing comes in. Needs a capture/input path
      (`QMediaCaptureSession` / NDI receiver) surfaced as a media source.
- [ ] **Masks / edge-blend / warp.** Screen-shaping for projection mapping. The
      *multiple independent outputs* half of this is now done (see Multi-output
      above): several screens can run different content, each with its own theme
      pin, transition and content mode. What remains is the geometry work —
      per-output masks, edge blending and keystone / warp — which needs a
      transform stage between the canvas and the window that does not exist yet.
- [ ] **Built-in recording & streaming.** Record the program output to disk and
      stream to RTMP / YouTube / Facebook. No capture pipeline exists today.
- [ ] **MIDI / macros / triggers / "Looks."** Hardware (MIDI) control, macro
      recording, and one-tap multi-layer output presets ("Looks"). Absent.
- [ ] **Audio bin / playlists / background audio.** A managed audio library
      separate from video (walk-in music, stingers). Crater plays a video's own
      track via `MediaPlaybackService` but has no audio-only library or playlist.

### Tier 3 — nice-to-have / scripted-service features
- [ ] **Song arrangements.** Multiple reorderable verse/chorus arrangements per
      song (the LyricsDSL already models sections; an arrangement is an ordered
      sequence over them + a picker). Confirm against the current `SongService`
      before starting.
- [ ] **Multi-language / dual-translation lines.** Two translations or languages
      rendered on one slide at once (e.g. native + English).
- [ ] **Timeline / SMPTE timecode sync** for fully scripted, time-locked services.
- [ ] **Network sync between operator machines** (master/follower), so a backup
      or secondary station mirrors live state. Crater is single-machine.
- [ ] **Free-form multi-object slide editor** — arbitrary text boxes + shapes +
      multiple media per slide. Crater is template/theme-driven, not free
      composition; a large editor rework, listed for completeness.
- [ ] **Chord charts** on the stage / musician display.

**Where Crater already leads PP:** the **Strong's concordance + interlinear
reader** has no real ProPresenter equivalent — a genuine differentiator for
study-heavy churches. NDI output is built-in (PP tiers some outputs behind
paid editions), and the `.craterheme` theme editor + projection transitions
are solid.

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

#### Image / video display options — DONE
Per-item presentation for projected image/video items, plus an app-wide default.
- [x] **Persistence** (`V009__media_display.sql`): `fit_mode`, `crop_x/y/w/h`,
      `loop_video`, `muted` columns on `media`; surfaced on `MediaItem` and set
      via `MediaService.setFitMode` / `setDisplayOptions`.
- [x] **Fit mode** — Contain / Cover / Stretch (+ a "Default" sentinel that
      follows the global `SettingsService.mediaDefaultFit`). Resolved and applied
      inside `MediaMonitor` for image AND video across all surfaces (projection
      scene, Preview/Live mini-monitors, logo).
- [x] **Crop** — a saved normalized rect per item (was "deferred" for images);
      images clip via `Image.sourceClipRect`, video via a clipped/scaled
      `VideoOutput` (Qt 6 has no video source-clip). Edited in the new **Edit
      media** modal (crop against the still/first-frame poster). Applied at
      go-live through `item.cropRect` → `goLiveWithCrop`.
- [x] **Video loop / mute** — per item; loop threads through the shared
      `MediaPlaybackService` (per-URL, last-writer-wins), mute ORs into the audio
      routing.
- [x] **UI** — new **Settings ▸ Media** pane (global default fit); Media-tile
      right-click **Edit…** + **Fit ▸** quick submenu; a compact Contain/Cover/
      Stretch bar in the Preview panel. *Caveat: cropped-video aspect is only
      exact when the crop matches the clip's aspect (the 16:9-locked cropper on
      16:9 footage); an off-aspect crop of off-aspect footage distorts slightly.*

- [ ] Video duration extraction works for new imports, but there's **no backfill**: a video imported before the V004 column (thumbnail already on disk) is skipped by `ensureForAllVideos` (`VideoThumbnailer.cpp:118`), so its duration badge stays hidden. Add a one-time re-probe.

### Tests
- [ ] Tests are OFF by default (`core/CMakeLists.txt:172`); only `LyricsDSL` and the `.craterheme` bundle round-trip are covered.
- [ ] No coverage for **Bible FTS search** or **MediaService import boundary-validation** — the two riskiest areas. Also untested: Song/Schedule/Projection/Output/Settings/Font services, the DB layer, migrations, and both importers.

### Housekeeping
- [ ] App migration numbering skips **V007** — files go V001–V006 then V008 (`core/CMakeLists.txt:155-164`, `core/src/db/migrations/app/`). Confirm the skip is intentional (reserved / removed) and not a lost migration.
- [ ] README porting-status table was stale; refreshed to match reality.
