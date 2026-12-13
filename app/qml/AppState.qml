// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2024-2026 Eyetu Kingsley. Part of Crater, see LICENSE and NOTICE.

pragma Singleton

import QtQuick

// AppState — single source of truth for transient UI state.
//
// Per ARCHITECTURE.md §9, anything that holds selected-row, hover, focus,
// or modal-open state lives in QML, not C++. This file is the QML side
// of that contract: no persistence, no DB, no IPC.
//
// All library data and the working schedule moved out to services:
//   - Songs           → SongService.allSongs
//   - Bible           → BibleService.translations() / books() / chapter() / search()
//   - Themes          → ThemeService.allThemes / defaultFor(kind)
//   - Schedule items  → ScheduleService.currentItems (+ savedSchedules, addItem, etc.)
//   - Projection      → ProjectionService (goLive, clear, page nav, theme)
// This file keeps only flow-control state (active tab, modal open, selection
// indices, search text) — things that vanish on quit and don't belong in a DB.
QtObject {
    id: state

    // ─── Tab navigation ─────────────────────────────────────────────────
    // tabKeys is reactive on SettingsService.showStrongsTab — flipping
    // the operator's "Show Strong's tab" setting drops/adds the strongs
    // slot. activeTab fix-up lives in Main.qml's Connections (QtObject
    // can't host child objects, so the bookkeeping moves up to the
    // ApplicationWindow which can).
    // "presentations" sits between media and themes: it is CONTENT, like the
    // three tabs before it, whereas themes is the design surface those tabs
    // feed into. Appended after index 2 on purpose — _onStrongsTabVisibilityChanged
    // below shifts everything at or past index 2, so inserting here needs no
    // change to that arithmetic.
    readonly property var tabKeys: SettingsService.showStrongsTab
        ? ["songs", "scripture", "strongs", "media", "presentations", "themes"]
        : ["songs", "scripture", "media", "presentations", "themes"]
    readonly property int tabCount: tabKeys.length

    property int activeTab: 0
    // Keys of tabs visited this session — LibraryContent keeps a tab's Loader
    // alive once its key appears here. Stored as keys, NOT indices: a tab's
    // index shifts when the Strong's tab is shown/hidden, so an index is not
    // stable identity across that toggle — a key is.
    property var viewedTabs: ["songs"]

    // Internal helper called by Main.qml's Connections when Strong's
    // visibility flips. Strong's lives canonically at index 2 — hiding
    // pushes tabs >= 2 down (or drops to Songs if Strong's was active);
    // re-showing pushes tabs >= 2 back up by one. Implemented as a
    // function rather than a signal handler because QtObject (the root
    // of a QML singleton) refuses non-property children.
    function _onStrongsTabVisibilityChanged() {
        if (SettingsService.showStrongsTab) {
            if (activeTab >= 2) activeTab = activeTab + 1
        } else {
            if (activeTab === 2)      activeTab = 0
            else if (activeTab > 2)   activeTab = activeTab - 1
        }
    }

    function setActiveTab(i) {
        if (i < 0 || i >= tabCount) return
        if (activeTab === i) return
        const key = tabKeys[i]
        if (viewedTabs.indexOf(key) === -1) {
            viewedTabs = viewedTabs.concat([key])
        }
        activeTab = i
    }

    function cycleTab(dir) {
        const next = (activeTab + dir + tabCount) % tabCount
        setActiveTab(next)
    }

    // ─── Schedule selection & live state ────────────────────────────────
    // Selection indices live here (UI state); the schedule items themselves
    // live in ScheduleService.currentItems. Indices remain valid as long as
    // they're bounds-checked against currentItems.length.
    //
    // Two-level model: `selectedScheduleIndex` is the primary / anchor (drives
    // Preview pane + Shift+click range pivot). `selectedScheduleIndices` is
    // the full multi-set (drives Delete batch + per-row "selected" badging).
    // Helpers below keep the two in sync: a single-select click resets the
    // array to one element; Ctrl+click toggles; Shift+click extends the range.
    property int  selectedScheduleIndex: -1   // anchor (drives Preview pane)
    property var  selectedScheduleIndices: [] // multi-selection set; always includes the anchor
    property int  liveScheduleIndex:     -1   // what's on Live pane (-1 = nothing)
    property int  previewSubIndex:        0   // page within selected item shown in Preview
    property int  liveSubIndex:           0   // page within live item shown in Live
    // When auto-advance will step the live item next (epoch ms), and its
    // interval, or 0 while it is not running. LivePanel owns the timer; the
    // stage display reads these to show "NEXT IN 0:07".
    property real autoAdvanceDueAt:       0
    property int  autoAdvanceIntervalMs:  0

    // Operator's staged crop for the previewed image / PDF, in normalized
    // 0..1 coordinates. PreviewPanel mirrors the CroppableMediaPreview's
    // rectangle into this so EVERY go-live entry point — Enter, the TopBar
    // Go Live button, schedule double-click, Ctrl+L — can apply the same
    // crop. Defaults to full-frame; text kinds ignore it entirely.
    property rect previewCropRect: Qt.rect(0, 0, 1, 1)
    property bool showLogo:           false   // Logo button toggled on/off
    property bool isClear:            false   // display cleared (overrides live content)

    // NDI blank is now the C++ NdiService.blank property — intercepts at
    // the frame-send boundary so the toggle works regardless of which
    // capture pipeline is active (legacy grabToImage / headless QRhi) and
    // regardless of single vs dual output mode. The earlier QML-side
    // ndiOpacity property only reached one of those paths; consolidated
    // here as a comment marker so future hackers don't reintroduce it.

    // Projection window visibility — independent of what's on the live channel.
    // Raised by openProjector() (the TopBar "Go Live" button, whose only job is
    // to show the audience window) and by the schedule context-menu's "Send to
    // Live" (goLive(true) — commit that row AND raise). Lowered by endLive()
    // (the windowed projector's close button, its Esc shortcut, or the button's
    // "End Live" face). clearLive() blanks content but does NOT lower the
    // projector. Content-commit gestures (Enter, preview/schedule double-click,
    // library push) deliberately do NOT raise — they call goLive(false) /
    // pushLibraryLive — so staging during rehearsal never pops the audience
    // screen.
    property bool projectorVisible:   false

    // The committed live clip as MediaPlaybackService keys it ("file:///" +
    // path, the string MediaMonitor acquires with), or "" when what's live
    // isn't a video. Read off ProjectionService rather than the Live pane's
    // item so it always names the clip the audience output is playing. The
    // Live transport bar and the video shortcuts in Main.qml both target it.
    readonly property string liveVideoUrl: {
        if (ProjectionService.contentKind !== "video") return ""
        const item = ProjectionService.currentItem
        const p = item && item.mediaPath ? String(item.mediaPath) : ""
        return p.length > 0 ? "file:///" + p : ""
    }

    // ─── Library-pane overrides (NEW) ───────────────────────────────────
    // The Electron app lets the operator click a song in the library and see
    // it immediately in Preview — without first adding it to the schedule.
    // Double-click then promotes it to Live. We replicate that behavior with
    // two override slots that PreviewPanel/LivePanel consult before falling
    // back to schedule-driven state.
    //
    //   libraryPreviewItem ─── canonical schedule-item shape ({kind, title,
    //                          subtitle, pages, songId/scriptureRef/mediaPath, …})
    //                          shown in Preview pane when non-null. Cleared
    //                          when the operator clicks a schedule row.
    //   libraryLiveActive  ─── true when ProjectionService.currentItem was
    //                          pushed straight from a library tab (not via
    //                          the schedule). LivePanel reads from
    //                          ProjectionService.currentItem in that case.
    property var  libraryPreviewItem: null
    property bool libraryLiveActive:  false

    // ─── What is live (read side) ───────────────────────────────────────
    // Two surfaces show and drive the live channel: LivePanel in the console
    // and LiveControlsDock beside an open dialog. Both read these three, so
    // a dock row index means exactly what a LivePanel card index means. They
    // used to be LivePanel's own properties.
    //
    // liveItem is what the audience sees: ProjectionService's go-live
    // snapshot, whether the library or a schedule row sent it. It used to
    // read the schedule row at liveScheduleIndex, so a song edit (which
    // rewrites every row quoting that song) showed up in the live cards and
    // the next click put it on the projector. An edit now reaches live only
    // when the operator sends it again from Preview.
    readonly property var liveItem: {
        if (!libraryLiveActive && liveScheduleIndex < 0) return null
        const it = ProjectionService.currentItem
        return it && it.kind ? it : null
    }

    // Pages that have content to show. Media items (image/video) carry one
    // empty placeholder page, which is dropped here; ThemedMonitor reads
    // item.pages directly, so the monitor still renders the media. Decks
    // skip the filter: every authored slide is projectable, including
    // title-only ones, and the row index has to stay in step with
    // ProjectionService's page index. Mirrors PreviewPanel's filter.
    readonly property var livePages: {
        const it = liveItem
        const raw = it && it.pages ? it.pages : []
        if (it && it.kind === "presentation") return raw
        return raw.filter(function(p) {
            return p && p.content && String(p.content).length > 0
        })
    }

    // Clear does not end "live": it hides text but keeps the theme
    // background (and logo) on the projector, so the channel still counts
    // as live from the operator's side.
    readonly property bool liveIsActive:
        !!((libraryLiveActive && liveItem && (liveItem.pages || liveItem.title))
           || (liveScheduleIndex >= 0 && liveItem !== null))

    function pushLibraryPreview(item, page) {
        libraryPreviewItem = item || null
        // `page` is optional (defaults to 0). The global-search palette passes
        // the matched / operator-selected lyric section so Preview opens jumped
        // to that slide with its card highlighted, not always the first.
        previewSubIndex = (page === undefined || page < 0) ? 0 : page
    }

    function clearLibraryPreview() {
        libraryPreviewItem = null
    }

    // Refresh-only sibling of pushLibraryPreview. Updates the library's
    // preview ONLY when the library already owns the Preview pane; when the
    // schedule owns it (libraryPreviewItem === null, set by
    // selectScheduleItem) this is a no-op.
    //
    // Why the distinction exists: every library tab re-pushes its focused row
    // into Preview on events the operator did not make — the tab's Loader
    // finishing its async build, a corpus/model reload, switching back into
    // the tab, and (Scripture only) a schedule row asking the picker to
    // scroll to its verse. Each of those used pushLibraryPreview, so they
    // CLAIMED the pane. The visible failure: mark up a scripture row in the
    // schedule item editor, and moments later Preview silently reverts to the
    // library's unmarked copy of the same verse — the row still holds the
    // edit, but the operator can no longer see or project it, and a Go Live
    // from Preview pushes the library text instead.
    //
    // Explicit library gestures (clicking a row, arrowing the list, typing a
    // reference) still call pushLibraryPreview and still take the pane. Only
    // the incidental paths route through here.
    function refreshLibraryPreview(item) {
        if (libraryPreviewItem === null) return   // schedule owns Preview
        if (item) libraryPreviewItem = item
        else      libraryPreviewItem = null
    }

    // Canonical song → schedule-item builder. Lives here rather than in a tab
    // because three surfaces need the identical shape: SongsTab (library rows),
    // GlobalSearchOverlay (palette hits), and refreshStagedSong() below. Those
    // first two each carried their own verbatim copy, so a change to subtitle
    // composition or page mapping had to be made twice or it silently drifted.
    //
    // Subtitle composition is gated by the operator's Song > Show author /
    // Show CCLI number toggles. Each part is independently suppressible, joined
    // by " · " for any surviving pairs. Empty when both toggles are off —
    // ProjectionWindow renders an empty subtitle cleanly.
    // A lyric line that is a section tag: "[Chorus]", a bold or coloured
    // "[Chorus]", or a tag with text after it ("[Chorus] x2", "[Verse 1]
    // Amazing grace"). Returns { label, rest } or null. Read through the
    // line's plain text, since a formatted tag line is stored with its marks
    // and never matched the old exact "[...]" test.
    function lyricTagOf(line) {
        const plain = LyricsService.flattenLine(String(line || "")).trim()
        const m = /^\[([^\[\]]*)\]\s*(.*)$/.exec(plain)
        return m ? { label: m[1].trim(), rest: m[2] } : null
    }

    // Split sections at any tag line left inside their lyrics, so the tag
    // labels a section instead of showing on screen as a line of the song.
    // The section editor never parsed tags, so a "[Chorus]" typed or pasted
    // into a multi-line section was saved as lyrics. Text after a tag stays
    // as the new section's first line. A tag with nothing under it (a
    // "[Repeat]" cue) is dropped rather than becoming a blank slide.
    // Sections are { label, lines, ... }; other fields (kind) carry over to
    // the part before the first tag.
    function splitTaggedSections(sections) {
        let out = []
        const isBlank = function(s) {
            return s.lines.every(function(l) { return String(l).trim() === "" })
        }
        for (let i = 0; i < (sections || []).length; i++) {
            const sec = sections[i] || {}
            const lines = sec.lines || []
            let cur = Object.assign({}, sec, { lines: [] })
            let fromTag = false
            for (let j = 0; j < lines.length; j++) {
                const tag = lyricTagOf(lines[j])
                if (!tag) { cur.lines.push(lines[j]); continue }
                // Nothing above the tag (it opens the section): the tag
                // names this section rather than starting an empty one.
                if (isBlank(cur)) {
                    if (tag.label) cur.label = tag.label
                    cur.lines = []
                } else {
                    out.push(cur)
                    cur = { label: tag.label, kind: "other", lines: [] }
                    fromTag = true
                }
                if (tag.rest) cur.lines.push(tag.rest)
            }
            if (fromTag && isBlank(cur)) continue
            if (cur.lines.length === 0) cur.lines = [""]
            out.push(cur)
        }
        return out
    }

    function buildSongItem(song) {
        if (!song || !song.id) return null
        let pages = []
        const sections = splitTaggedSections(song.sections)
        for (let i = 0; i < sections.length; i++) {
            const sec = sections[i]
            pages.push({
                label:   sec.label || "",
                content: (sec.lines && sec.lines.length > 0) ? sec.lines.join("\n") : ""
            })
        }
        if (pages.length === 0)
            pages = [{ label: "", content: song.title + (song.author ? "\n" + song.author : "") }]
        let subtitleParts = []
        if (SettingsService.showSongAuthor && song.author) subtitleParts.push(song.author)
        if (SettingsService.showSongCcli && song.ccli)     subtitleParts.push("CCLI " + song.ccli)
        return {
            kind:     "song",
            title:    song.title,
            subtitle: subtitleParts.join(" · "),
            // Raw credits for the projector's credits line, which applies the
            // Show author / Show CCLI toggles at render time so flipping one
            // reaches a song that is already live (see ProjectionContentLayer).
            credits:  { author: song.author || "", ccli: song.ccli || "" },
            pages:    pages,
            songId:   song.id,
            // Carried through to resolveItemTheme() so Go Live honors the
            // per-song theme override (set via the editor). 0 means "use the
            // user's default for kind=song" — the fallback case.
            themeId:  song.themeId || 0
        }
    }

    // A song item's credits line under Settings > Song > Show author / Show
    // CCLI number. Read off the item's raw `credits` at render time so a
    // toggle reaches a song already on screen. Shared by the `songCredits`
    // text linkage and the projector's fallback credits line.
    //
    // Rows saved before items carried `credits` fall back to their baked
    // subtitle, but only while a toggle is on. Those subtitles were built
    // when both toggles defaulted on, so with both now off by default they
    // would otherwise put credits on screen the operator never asked for.
    function songCreditsText(item) {
        if (!item || item.kind !== "song") return ""
        const c = item.credits
        if (!c) {
            const anyOn = SettingsService.showSongAuthor || SettingsService.showSongCcli
            return anyOn ? (item.subtitle || "") : ""
        }
        let parts = []
        if (SettingsService.showSongAuthor && c.author) parts.push(c.author)
        if (SettingsService.showSongCcli && c.ccli)     parts.push("CCLI " + c.ccli)
        return parts.join(" · ")
    }

    // Build the canonical schedule-item shape from a presentation deck plus
    // the slides PresentationService returned for it.
    //
    // The shape is the same one songs and scriptures produce, which is the
    // point: every downstream consumer — the preview panel, the live panel,
    // the schedule, the projection scene, the stage display — already knows
    // how to walk `pages`, so a deck needed no special case in any of them.
    // Two fields the other kinds leave unset carry the extra information:
    //
    //   pages[i].title — the slide heading, bound by a presentation theme's
    //                    `presentationTitle` text node.
    //   pages[i].notes — the preacher's speaker notes. Read ONLY by
    //                    StageScene, so they reach a confidence monitor and
    //                    never the audience render.
    //
    // `label` is what the Preview pane lists down its side, so it falls back
    // to a slide number rather than showing a column of blanks for a deck
    // whose slides are body-only.
    function buildPresentationItem(deck, slides) {
        if (!deck || (deck.id || 0) === 0) return null
        const list = slides || []
        let pages = []
        for (let i = 0; i < list.length; i++) {
            const s = list[i] || {}
            const t = s.title || ""
            // `content` stays the body for every kind — it is the field the
            // shared renderers read for lyric / scriptureText / presentationBody
            // alike. The v3 slots ride ALONGSIDE it rather than replacing it,
            // so a song or scripture page (which sets none of them) resolves
            // each to "" and renders an empty box the theme's card hugs away.
            pages.push({
                label:     t.length > 0 ? t : qsTr("Slide %1").arg(i + 1),
                content:   s.body  || "",
                title:     t,
                notes:     s.notes || "",
                // Which of the theme's designs draws this slide. Empty means
                // the theme's default, which is what every pre-v3 slide and
                // every non-presentation page carries.
                layout:    s.layout    || "",
                subtitle:  s.subtitle  || "",
                bodyRight: s.bodyRight || "",
                mediaId:   s.mediaId   || 0
            })
        }
        // A deck with no slides is still projectable — as its own title. The
        // alternative (returning null) makes an empty deck silently do
        // nothing when double-clicked, which reads as a broken row.
        if (pages.length === 0) {
            // `label` carries the deck title too: the Preview / Live cards
            // list `label` down their left side, and Preview and Live no
            // longer drop content-free pages for this kind (see
            // PreviewPanel.pages), so a blank label would render as an
            // unlabelled empty card instead of a readable one.
            pages = [{ label: deck.title, content: "", title: deck.title, notes: "",
                       layout: "", subtitle: "", bodyRight: "", mediaId: 0 }]
        }
        return {
            kind:     "presentation",
            title:    deck.title,
            subtitle: pages.length === 1 ? qsTr("1 slide")
                                         : qsTr("%1 slides").arg(pages.length),
            pages:    pages,
            presentationId: deck.id,
            // Per-deck override, resolved the same way song.themeId is: 0
            // falls through to the output pin and then the per-kind default.
            themeId:  deck.themeId || 0
        }
    }

    // ─── Scripture items ────────────────────────────────────────────────
    // The sample reference theme previews show (the Themes tab cards and the
    // theme editor canvas). Built by buildScriptureItem from one verse in the
    // active translation, so a preview reads exactly like the projector,
    // "John 3:16 (KJV)", and follows the sidebar when the translation
    // changes. A reference layer sized from the preview then fits the real
    // text.
    readonly property string previewScriptureRef: {
        const code = (activeLibraryGroup.scripture || "").toUpperCase()
        if (code.length === 0) return "John 3:16"
        const item = buildScriptureItem([{ book: "John", chapter: 3, verse: 16,
                                           text: "-", translationCode: code }], code)
        return item ? item.title : "John 3:16"
    }

    // Canonical verse(s) → schedule-item builder. Moved here from
    // ScriptureTab (which now delegates) for the same reason buildSongItem
    // lives here: the live dock's scripture switch has to project a passage
    // byte-for-byte like the tab does, and two copies drift.
    //
    // `verses` are Verse rows (BibleService.verse / chapter / allVerses) or
    // search hits; anything without text is dropped. `fallbackCode` is the
    // translation stamped on rows that do not carry their own.
    //
    // One verse → one page. Several → one item whose page shows every verse
    // numbered, or one page per verse with the current one lit when
    // Settings > Scripture > Highlight current verse is on (baked here, so a
    // settings change applies to the next passage projected).
    function buildScriptureItem(verses, fallbackCode) {
        // A paragraph row is returned for each verse it covers (BibleService
        // .verse), so a passage looked up verse by verse holds it several
        // times in a row. Keep one.
        const usable = (verses || []).filter(function(v, i, all) {
            if (!v || !v.text || v.text.length === 0) return false
            const p = i > 0 ? all[i - 1] : null
            return !(p && p.book === v.book && p.chapter === v.chapter && p.verse === v.verse)
        })
        if (usable.length === 0) return null

        const first = usable[0]
        const code  = first.translationCode || fallbackCode || ""

        if (usable.length === 1) {
            const ref = first.book + " " + first.chapter + ":" + verseSpan(first)
            return {
                kind:     "scripture",
                title:    ref + " (" + code + ")",
                subtitle: "",
                // Clipboard-ready "quote + attribution" text. Built here so
                // it rides along to Preview / Live / Schedule and any
                // surface holding the item can copy without re-deriving it.
                copyText: scriptureCopyText(usable, fallbackCode),
                pages:    [{ label: ref, content: first.text }],
                scriptureRef: {
                    translationCode: code,
                    book:            first.book,
                    chapter:         first.chapter,
                    verseStart:      first.verse,
                    verseEnd:        lastVerse(first)
                }
            }
        }

        // Verse numbers are wrapped in DSL markup: bold so they read as the
        // heaviest run on the slide, and {color=verse}, a semantic palette
        // name LyricsService.dslToHtml resolves to gold (NodeRenderer swaps
        // in the theme's verseNumberColor when it sets one). The trailing
        // period sits inside the markup so it takes the same styling.
        // activeIndex >= 0 dims every other verse with {color=gray}; dimming
        // is colour-only so glyph metrics, and therefore the auto-fit size,
        // stay identical across the per-verse pages.
        //
        // A paragraph row (The Message) prints once, numbered as its span
        // ("27-29."). Runs of identical text still merge, for verse lists
        // saved before rows carried their span.
        let runs = []
        for (let j = 0; j < usable.length; j++) {
            const v = usable[j]
            const prev = runs.length > 0 ? runs[runs.length - 1] : null
            if (prev && prev.text === v.text && prev.book === v.book
                    && prev.chapter === v.chapter) {
                prev.end = lastVerse(v)
                prev.members.push(j)
            } else {
                runs.push({ text: v.text, book: v.book, chapter: v.chapter,
                            start: v.verse, end: lastVerse(v), members: [j] })
            }
        }
        const composePassage = function(activeIndex) {
            return runs.map(function(r) {
                const span = String(r.start) === String(r.end) ? r.start : r.start + "-" + r.end
                const num  = "{color=verse}**" + span + ".**{/color} "
                const body = (activeIndex < 0 || r.members.indexOf(activeIndex) >= 0)
                    ? r.text
                    : "{color=gray}" + r.text + "{/color}"
                return num + body
            }).join("  ")
        }

        let pages
        if (SettingsService.highlightCurrentVerse) {
            pages = usable.map(function(v, i) {
                return { label:   v.book + " " + v.chapter + ":" + verseSpan(v),
                         content: composePassage(i) }
            })
        } else {
            pages = [{ label: scriptureRangeTitle(usable), content: composePassage(-1) }]
        }

        const last = usable[usable.length - 1]
        return {
            kind:     "scripture",
            title:    scriptureRangeTitle(usable) + " (" + code + ")",
            subtitle: "",
            copyText: scriptureCopyText(usable, fallbackCode),
            pages:    pages,
            // The FIRST verse's coordinates, so schedule → scripture sync
            // still has a single jump target; verseEnd keeps the span.
            // `verses` lists exactly what the passage holds: a Ctrl+click
            // pick or a set of search hits can skip verses or cross
            // chapters, so start..end alone can't rebuild it (see
            // _rebuildScripturePassage).
            scriptureRef: {
                translationCode: code,
                book:            first.book,
                chapter:         first.chapter,
                verseStart:      first.verse,
                verseEnd:        lastVerse(last),
                verses:          usable.map(function(v) {
                    return { book: v.book, chapter: v.chapter, verse: v.verse }
                })
            }
        }
    }

    // Last verse a row covers. A paragraph row (The Message) spans
    // verse..verseEnd; other rows, and the plain {book, chapter, verse}
    // objects saved in schedule items, cover just `verse`.
    function lastVerse(v) {
        const start = parseInt(String(v.verse), 10)
        const end   = parseInt(String(v.verseEnd), 10)
        return (!isNaN(end) && end > start) ? end : v.verse
    }

    // "16" or "16-18": the verse part of a row's reference.
    function verseSpan(v) {
        const end = lastVerse(v)
        return String(end) === String(v.verse) ? String(v.verse) : v.verse + "-" + end
    }

    // Slide text under Settings > Scripture > Show verse numbers. The numbers
    // are baked into a passage (composePassage above), so with the setting
    // off each whole "{color=verse}**N.**{/color} " run is dropped and the
    // verse text after it is untouched. Applied at render time by everything
    // that draws slide text (the projector, Stage display, the Preview and
    // Live cards), so a flip reaches a passage already live and every screen
    // agrees. Text without verse numbers passes through unchanged.
    function withVerseNumberSetting(text) {
        const t = String(text || "")
        if (SettingsService.showVerseNumbers) return t
        return t.replace(/\{color=verse\}\*\*[^*]*\*\*\{\/color\} ?/g, "")
    }

    // "Copy to clipboard" text for a verse array: the verses as one quoted
    // passage, then the reference and translation on the next line, the way
    // the YouVersion app copies a verse.
    //
    //   “For God so loved the world... to condemn the world...”
    //   John 3:16-17 KJV
    //
    // Returns "" when nothing usable is passed so callers can guard on empty.
    function scriptureCopyText(verses, fallbackCode) {
        const usable = (verses || []).filter(function(v) {
            return v && v.text && v.text.length > 0
        })
        if (usable.length === 0) return ""
        const first = usable[0]
        const code = (first.translationCode && first.translationCode.length > 0)
                       ? first.translationCode : (fallbackCode || "")
        const body = usable.map(function(v) { return v.text }).join(" ")
        let ref = scriptureRangeTitle(usable)
        if (ref.length === 0 && first.book)
            ref = first.book + " " + first.chapter + ":" + verseSpan(first)
        const attribution = (code && code.length > 0) ? ref + " " + code : ref
        return "“" + body + "”\n" + attribution
    }

    // An item's copy text in the current shape. Items carry theirs from when
    // they were built, so a schedule saved before the YouVersion shape holds
    // the old one ("text", a blank line, "- John 3:16 (KJV)"), rewritten here.
    function scriptureCopyTextOf(item) {
        const text = String((item && item.copyText) || "")
        const old = text.match(/^"([\s\S]*)"\n\n- ([\s\S]*?)(?: \(([^()]*)\))?$/)
        if (!old) return text
        return "“" + old[1] + "”\n" + old[2] + (old[3] ? " " + old[3] : "")
    }

    // Human reference for a sorted verse array: grouped by (book, chapter),
    // contiguous runs collapsed ("John 3:14-16, 18; Rom 5:8"). The leading
    // integer of each verse is read, so "12", "1-2" and "2a" all work.
    function scriptureRangeTitle(verses) {
        const groups = []        // [{book, chapter, verses:[int]}]
        let current = null
        for (let i = 0; i < verses.length; ++i) {
            const v = verses[i]
            const n = parseInt(String(v.verse), 10)
            if (isNaN(n)) continue
            if (!current || current.book !== v.book || current.chapter !== v.chapter) {
                current = { book: v.book, chapter: v.chapter, verses: [] }
                groups.push(current)
            }
            // A paragraph row counts as every verse it covers.
            const end = parseInt(String(lastVerse(v)), 10)
            for (let k = n; k <= end; ++k)
                if (current.verses.indexOf(k) < 0) current.verses.push(k)
        }
        if (groups.length === 0) return ""
        return groups.map(function(g) {
            return g.book + " " + g.chapter + ":" + _collapseVerseRuns(g.verses)
        }).join("; ")
    }

    // [14,15,16,18] → "14-16, 18". Expects ascending input.
    function _collapseVerseRuns(nums) {
        if (nums.length === 0) return ""
        const out = []
        let start = nums[0], prev = nums[0]
        for (let i = 1; i < nums.length; ++i) {
            const n = nums[i]
            if (n === prev + 1) { prev = n; continue }
            out.push(start === prev ? String(start) : (start + "-" + prev))
            start = n; prev = n
        }
        out.push(start === prev ? String(start) : (start + "-" + prev))
        return out.join(", ")
    }

    // Typed reference → projectable scripture item, or null. Same grammar
    // as the Scripture tab's reference box (BibleService.parseReferenceRange:
    // "jn 3 16", "John 3:16-18", "ps 23"), plus the tab's translation token:
    // a word matching an installed translation code ("rom 8:28 NIV") picks
    // that translation instead of `fallbackCode`.
    //
    // A range running past the end of the chapter stops at the last verse
    // that exists rather than failing outright.
    function scripturePassageFromText(text, fallbackCode) {
        const raw = String(text || "").trim()
        if (raw.length === 0) return null

        const known = {}
        const trs = BibleService.allTranslations()   // hidden ones are still installed
        for (let i = 0; i < trs.length; ++i)
            known[String(trs[i].code).toUpperCase()] = String(trs[i].code)

        let code = String(fallbackCode || "")
        let typedCode = ""
        const kept = []
        const tokens = raw.split(/\s+/)
        for (let i = 0; i < tokens.length; ++i) {
            const up = tokens[i].toUpperCase()
            if (typedCode === "" && known[up] !== undefined) {
                typedCode = known[up]
                continue
            }
            kept.push(tokens[i])
        }
        if (typedCode !== "") code = typedCode
        if (code.length === 0 || kept.length === 0) return null

        const r = BibleService.parseReferenceRange(kept.join(" "))
        if (!r || !r.valid) return null

        // A chapter tops out at 176 verses; the cap only guards against a
        // typo like "ps 119:1-9999" walking the DB for nothing.
        const end = Math.min(r.verseEnd, r.verseStart + 199)
        const verses = []
        for (let n = r.verseStart; n <= end; ++n) {
            const v = BibleService.verse(code, r.book, r.chapter, n)
            if (!v || !v.text || v.text.length === 0) break
            verses.push(v)
            n = Math.max(n, lastVerse(v))   // past the rest of a paragraph row
        }
        return buildScriptureItem(verses, code)
    }

    // ─── Split screen scripture ─────────────────────────────────────────
    // Two passages side by side, or one passage in two translations, on the
    // scripture theme's split design (ThemeTokens::deriveSplitNodes makes
    // one from the theme's own when it has none). The item is an ordinary
    // scripture item to everything that reads one: `scriptureRef`, `title`
    // and the schedule tooling see the LEFT passage first. `splitRight`
    // holds the right one, and every page carries both sides:
    //   { layout: "split", label, ref, content, refRight, contentRight }
    //
    // Each side shows one verse at a time, whatever Highlight current verse
    // says: half the width can't hold a whole passage. A verse longer than
    // splitPartChars breaks into parts, at a sentence or clause end where
    // it can, each part ending (and the next starting) with an ellipsis,
    // and Next steps through the parts before moving to the next verse.
    // When one side has fewer verses or parts, it holds its last one.
    // splitPartChars is Settings > Scripture > Split screen part length;
    // changing it re-splits what's already built (resplitScripture).
    readonly property int splitPartChars: SettingsService.splitPartChars

    // The save picker for a schedule file, named after the loaded schedule.
    // Empty when cancelled; otherwise ends in .craterschedule.
    function chooseScheduleFilePath() {
        const suggested = ProfileService.suggestedScheduleFileName(
            ScheduleService.loadedScheduleName || qsTr("Schedule"))
        let path = FileDialogService.chooseSaveFile(qsTr("Save schedule"), suggested,
                                                    [qsTr("Crater Schedule (*.craterschedule)")])
        if (!path || path.length === 0) return ""
        if (!path.toLowerCase().endsWith(".craterschedule")) path += ".craterschedule"
        return path
    }

    function isSplitItem(item) {
        return !!item && item.kind === "scripture" && !!item.splitRight
    }

    // The verses a scripture item (or a bare scriptureRef) holds, read from
    // the Bible in `code`, its own translation when empty. Empty when any
    // verse can't be read, so a translation missing a verse never makes a
    // half-built split.
    function passageVerses(itemOrRef, code) {
        const r = itemOrRef && (itemOrRef.scriptureRef || itemOrRef)
        if (!r || !r.book) return []
        const c = String(code || r.translationCode || "")
        let refs = (r.verses && r.verses.length > 0) ? r.verses : null
        if (!refs) {
            const start = parseInt(String(r.verseStart !== undefined ? r.verseStart : r.verse), 10)
            let end = parseInt(String(r.verseEnd !== undefined ? r.verseEnd : start), 10)
            if (isNaN(start)) return []
            if (isNaN(end) || end < start) end = start
            refs = []
            for (let n = start; n <= Math.min(end, start + 199); n++)
                refs.push({ book: r.book, chapter: r.chapter, verse: n })
        }
        const out = []
        for (let i = 0; i < refs.length; i++) {
            const v = BibleService.verse(c, String(refs[i].book), Number(refs[i].chapter),
                                         Number(refs[i].verse))
            if (!v || !v.text) return []
            // A paragraph row (The Message) answers for every number it spans.
            const p = out.length > 0 ? out[out.length - 1] : null
            if (p && p.book === v.book && p.chapter === v.chapter && p.verse === v.verse) continue
            out.push(v)
        }
        return out
    }

    // One verse's text in parts of at most splitPartChars. Each cut aims at
    // an even share of what is left, so a verse just over the limit splits
    // in two halves rather than a full part and a scrap, and lands on the
    // last sentence end, else clause end, else space near that aim.
    function splitVerseParts(text) {
        const limit = splitPartChars
        let rest = String(text || "").replace(/\s+/g, " ").trim()
        const parts = []
        while (rest.length > limit) {
            const count = Math.ceil(rest.length / limit)
            const aim = Math.ceil(rest.length / count)
            const lo = Math.floor(aim * 0.6)
            const hi = Math.min(limit, Math.floor(aim * 1.25))
            let cut = -1
            const tries = [/[.;:!?]["'”’)]?\s/g, /[,—–]\s/g, /\s/g]
            for (let t = 0; t < tries.length && cut < 0; t++) {
                let m
                while ((m = tries[t].exec(rest)) !== null) {
                    const end = m.index + m[0].length
                    if (end > hi + 1) break
                    if (end >= lo) cut = end
                }
            }
            if (cut < 0) cut = hi
            parts.push(rest.slice(0, cut).trim())
            rest = rest.slice(cut).trim()
        }
        parts.push(rest)
        return parts
    }

    // Per verse: its label and its parts as slide markup. A passage numbers
    // its verses the way buildScriptureItem does; a single verse doesn't.
    function _splitSide(verses) {
        const numbered = verses.length > 1
        return verses.map(function(v) {
            const parts = splitVerseParts(v.text)
            const n = parts.length
            return {
                label: v.book + " " + v.chapter + ":" + verseSpan(v),
                parts: parts.map(function(p, j) {
                    let s = (j > 0 ? "…" : "") + p + (j < n - 1 ? "…" : "")
                    if (numbered && j === 0)
                        s = "{color=verse}**" + verseSpan(v) + ".**{/color} " + s
                    return s
                })
            }
        })
    }

    // A split item from two single-passage scripture items. Null when
    // either side has no readable verses.
    function buildSplitItem(left, right) {
        if (!left || !right || left.kind !== "scripture" || right.kind !== "scripture")
            return null
        const L = _splitSide(passageVerses(left))
        const R = _splitSide(passageVerses(right))
        if (L.length === 0 || R.length === 0) return null
        const pages = []
        const verses = Math.max(L.length, R.length)
        for (let i = 0; i < verses; i++) {
            const a = L[Math.min(i, L.length - 1)]
            const b = R[Math.min(i, R.length - 1)]
            const parts = Math.max(a.parts.length, b.parts.length)
            for (let j = 0; j < parts; j++) {
                pages.push({
                    layout:       "split",
                    label:        (i < L.length ? a.label : b.label)
                                  + (parts > 1 ? " · " + (j + 1) + "/" + parts : ""),
                    ref:          left.title,
                    content:      a.parts[Math.min(j, a.parts.length - 1)],
                    refRight:     right.title,
                    contentRight: b.parts[Math.min(j, b.parts.length - 1)]
                })
            }
        }
        return {
            kind:         "scripture",
            title:        left.title + " · " + right.title,
            subtitle:     "",
            copyText:     [left.copyText, right.copyText].filter(function(t) { return !!t }).join("\n\n"),
            pages:        pages,
            scriptureRef: left.scriptureRef,
            splitRight:   { title: right.title, scriptureRef: right.scriptureRef,
                            copyText: right.copyText || "" },
            splitLeft:    { title: left.title, copyText: left.copyText || "" }
        }
    }

    // The two sides of a split item as single-passage items (the left one
    // is the item itself when it isn't split). Built fresh from the Bible,
    // so they follow the current Highlight current verse setting.
    function splitSides(item) {
        if (!item || item.kind !== "scripture" || !item.scriptureRef) return null
        const leftCode = String(item.scriptureRef.translationCode || "")
        const left = buildScriptureItem(passageVerses(item), leftCode)
        if (!isSplitItem(item)) return { left: left, right: null }
        const rr = item.splitRight.scriptureRef
        const right = buildScriptureItem(passageVerses(rr), String(rr.translationCode || ""))
        return { left: left, right: right }
    }

    // The previewed passage next to itself in another translation.
    function splitWithTranslation(item, code) {
        const sides = splitSides(item)
        if (!sides || !sides.left) return null
        const right = buildScriptureItem(passageVerses(sides.left, code), code)
        return buildSplitItem(sides.left, right)
    }

    // The previewed passage next to another one, typed as a reference
    // ("Romans 5:8", "Gen 1:1-3 NIV"). Same translation as the left side
    // unless the reference names one.
    function splitWithPassage(item, text) {
        const sides = splitSides(item)
        if (!sides || !sides.left) return null
        const right = scripturePassageFromText(text, sides.left.scriptureRef.translationCode)
        return buildSplitItem(sides.left, right)
    }

    function swapSplitSides(item) {
        const sides = splitSides(item)
        return (sides && sides.left && sides.right) ? buildSplitItem(sides.right, sides.left) : null
    }

    function unsplitItem(item) {
        const sides = splitSides(item)
        return sides ? sides.left : null
    }

    // Put a rebuilt version of the previewed item where the previewed one
    // came from: the library preview, or the selected schedule row (which
    // keeps its id, theme and any name the operator gave it).
    function replacePreviewedItem(next) {
        if (!next) return false
        if (libraryPreviewItem !== null) {
            pushLibraryPreview(next, 0)
            return true
        }
        const items = ScheduleService.currentItems
        if (selectedScheduleIndex < 0 || selectedScheduleIndex >= items.length) return false
        const old = items[selectedScheduleIndex]
        const row = Object.assign({}, next, { id: old.id })
        if (old.themeId) row.themeId = old.themeId
        if (old.backgroundMediaId) row.backgroundMediaId = old.backgroundMediaId
        delete row.liveBackgroundId
        if (old.titleOverride) {
            row.title = old.title
            row.titleOverride = true
        }
        ScheduleService.replaceItem(selectedScheduleIndex, row)
        previewSubIndex = 0
        return true
    }

    // Step the live scripture passage to the verse after its last verse
    // (dir > 0) or before its first (dir < 0), crossing chapter and book
    // boundaries. Goes live through pushLibraryLive, the same path a
    // Scripture tab double-click takes, so the theme, clear state and
    // Preview mirroring all behave the same. Returns false when nothing
    // scripture is live or the Bible ends in that direction.
    function stepLiveScripture(dir) {
        const it = liveItem
        if (!it || it.kind !== "scripture" || !it.scriptureRef) return false
        // A split steps both sides, each to its own next verse.
        if (isSplitItem(it)) {
            const left  = _steppedVerse(it.scriptureRef, dir)
            const right = _steppedVerse(it.splitRight.scriptureRef, dir)
            const next  = (left && right) ? buildSplitItem(left, right) : null
            if (!next) return false
            pushLibraryLive(next, 0)
            return true
        }
        const item = _steppedVerse(it.scriptureRef, dir)
        if (!item) return false
        pushLibraryLive(item, 0)
        return true
    }

    // The single verse after (dir > 0) or before (dir < 0) the passage
    // `r` points at, as a scripture item. Null at either end of the Bible.
    function _steppedVerse(r, dir) {
        // Global-search items spell the opening verse `verse`, schedule and
        // tab items `verseStart` / `verseEnd`.
        const start = parseInt(String(r.verseStart !== undefined ? r.verseStart : r.verse), 10)
        const end   = parseInt(String(r.verseEnd   !== undefined ? r.verseEnd   : start), 10)
        const code  = String(r.translationCode || "")
        if (code.length === 0 || isNaN(start)) return null

        const v = _adjacentVerse(code, String(r.book || ""), Number(r.chapter),
                                 dir > 0 ? (isNaN(end) ? start : end) : start, dir)
        return v ? buildScriptureItem([v], code) : null
    }

    // The verse next to `verse` in reading order. Walks the chapter list
    // rather than probing verse +/- 1, because some translations skip
    // verse numbers (Matthew 17:21 in several modern versions) and a probe
    // would read that gap as the end of the chapter.
    function _adjacentVerse(code, book, chapter, verse, dir) {
        const list = BibleService.chapter(code, book, chapter)
        if (dir > 0) {
            for (let i = 0; i < list.length; ++i)
                if (list[i].verse > verse) return list[i]
            const nextCh = BibleService.chapter(code, book, chapter + 1)
            if (nextCh.length > 0) return nextCh[0]
            const books = BibleService.books(code)
            const bi = _bookIndexIn(books, book)
            if (bi < 0 || bi + 1 >= books.length) return null
            const nextBook = BibleService.chapter(code, books[bi + 1].name, 1)
            return nextBook.length > 0 ? nextBook[0] : null
        }
        for (let i = list.length - 1; i >= 0; --i)
            if (list[i].verse < verse) return list[i]
        if (chapter > 1) {
            const prevCh = BibleService.chapter(code, book, chapter - 1)
            if (prevCh.length > 0) return prevCh[prevCh.length - 1]
        }
        const books = BibleService.books(code)
        const bi = _bookIndexIn(books, book)
        if (bi <= 0) return null
        const prevBook = BibleService.chapter(code, books[bi - 1].name,
                                              books[bi - 1].chapterCount)
        return prevBook.length > 0 ? prevBook[prevBook.length - 1] : null
    }

    function _bookIndexIn(books, name) {
        const want = String(name || "").toLowerCase()
        for (let i = 0; i < books.length; ++i)
            if (String(books[i].name).toLowerCase() === want) return i
        return -1
    }

    // Re-read the staged preview item from the DB after its song was edited.
    //
    // libraryPreviewItem is a plain JS snapshot taken when the operator picked
    // the song, so a later SongService.update() left it stale: double-clicking
    // a lyric card pushed PRE-EDIT content Live, and the only way out was to
    // select a different song and come back (which re-ran fetchSong). The C++
    // side already invalidates its cache and emits allSongsChanged() — nothing
    // on the QML side was listening. Main.qml wires that signal to this.
    //
    // Live is deliberately NOT re-pushed here. ProjectionService snapshots on
    // goLive so an in-progress edit can't reach the audience screen mid-service
    // (see ProjectionService.h). The operator's next Go Live picks up the
    // refreshed item, which is the gesture they were already making.
    function refreshStagedSong() {
        _refreshStagedPreviewSong()
        _refreshScheduleSongs()
    }

    function _refreshStagedPreviewSong() {
        const staged = libraryPreviewItem
        if (!staged || staged.kind !== "song" || !staged.songId) return

        const fresh = SongService.fetchSong(staged.songId)
        if (!fresh || !fresh.id) {
            // Song was deleted out from under the preview — drop the override
            // rather than leave a pane bound to a row that no longer exists.
            clearLibraryPreview()
            return
        }

        const rebuilt = buildSongItem(fresh)
        if (!rebuilt) return
        libraryPreviewItem = rebuilt
        // Hold the operator on the same slide across the edit. Clamp when the
        // edit removed sections so the index never points past the end.
        if (previewSubIndex >= rebuilt.pages.length)
            previewSubIndex = Math.max(0, rebuilt.pages.length - 1)
    }

    // Same staleness, one layer down. Schedule rows store a song's lyrics
    // INLINE (see ScheduleService), so a song edit left every schedule row
    // quoting the pre-edit text — and Preview / Live both read schedule rows
    // when the operator is driving from the schedule rather than the library.
    // Rebuild each affected row in place; ScheduleService.replaceItem no-ops
    // when the rebuilt row is byte-identical, so an unrelated song edit does
    // not dirty the schedule.
    function _refreshScheduleSongs() {
        const items = ScheduleService.currentItems
        for (let i = 0; i < items.length; i++) {
            const merged = _songContentMerged(items[i])
            if (merged) ScheduleService.replaceItem(i, merged)
        }
        // Clamp the staged page when the edit shortened the selected row.
        const sel = (selectedScheduleIndex >= 0
                     && selectedScheduleIndex < ScheduleService.currentItems.length)
                        ? ScheduleService.currentItems[selectedScheduleIndex] : null
        if (sel && sel.pages && previewSubIndex >= sel.pages.length)
            previewSubIndex = Math.max(0, sel.pages.length - 1)
    }

    // Re-read `row`'s song from the library and fold the fresh lyrics back
    // into a COPY of the row. Returns null when there is nothing to do — the
    // row is not a song, the song is gone, or its content is unchanged.
    //
    // Merging rather than substituting matters: a schedule row carries fields
    // buildSongItem knows nothing about — ScheduleService stamps every row
    // with a uuid `id`, and the row may hold a per-item `themeId` override the
    // song itself does not have. Replacing the row wholesale would drop both.
    // A deleted song leaves its row alone: pulling rows out from under the
    // operator mid-service is worse than a stale one, and the row is still
    // removable by hand.
    function _songContentMerged(row) {
        if (!row || row.kind !== "song" || !row.songId) return null
        const fresh = SongService.fetchSong(row.songId)
        if (!fresh || !fresh.id) return null
        const rebuilt = buildSongItem(fresh)
        if (!rebuilt) return null

        let merged = {}
        for (const k in row) merged[k] = row[k]
        // A row the operator renamed keeps its own title (see
        // renameScheduleItem); everything else follows the library.
        if (!row.titleOverride) merged.title = rebuilt.title
        merged.subtitle = rebuilt.subtitle
        merged.credits  = rebuilt.credits
        // Same contract one field over: a row edited in the schedule item
        // editor keeps its own slides. Without this, the next edit to the
        // underlying song would silently discard the operator's markup —
        // which for a highlighted verse means it vanishes mid-service.
        if (!row.contentOverride) merged.pages = rebuilt.pages
        // The row's own theme pin wins; adopt the song's only when the row
        // never had one.
        if (!merged.themeId) merged.themeId = rebuilt.themeId

        if (_itemContentDigest(merged) === _itemContentDigest(row)) return null
        return merged
    }

    // Stable content digest for a canonical item. Order-independent of the
    // map's key order, which matters because an item that has been through
    // C++ comes back as an alphabetically-keyed QVariantMap while a freshly
    // built one carries its literal key order — JSON.stringify would call
    // those two different even when they hold identical content.
    function _itemContentDigest(item) {
        if (!item) return ""
        const pages = item.pages || []
        let flat = []
        for (let i = 0; i < pages.length; i++) {
            const p = pages[i] || {}
            flat.push([p.label || "", p.content || ""])
        }
        // JSON over an ARRAY, not the map: array order is ours, so the digest
        // is stable no matter which side built the item.
        return JSON.stringify([item.title || "", item.subtitle || "",
                               item.themeId || 0, flat])
    }

    // Live-pane commit — "the audience sees this page now". Pages of the
    // go-live snapshot only: an edited song stays on its old lyrics until the
    // operator sends the new version from Preview (see liveItem).
    function commitLivePage(i) {
        liveSubIndex = i
        ProjectionService.setPage(i)
    }

    // One step through the live item's pages, clamped at both ends. Shared
    // by LivePanel's Up / Down and the live dock's prev / next, so both
    // commit through commitLivePage.
    function stepLivePage(delta) {
        const n = livePages.length
        if (n === 0) return
        commitLivePage(Math.max(0, Math.min(n - 1, liveSubIndex + delta)))
    }

    // ── Keeping the projector in step with live settings ────────────────
    // ProjectionService projects a snapshot taken at go-live (see the note on
    // commitLivePage). Two changes are display choices rather than edits, so
    // the operator expects them on screen at once: the live row's theme, and
    // Settings > Scripture > Highlight current verse. These re-send the live
    // item with only that change applied. Show verse numbers needs nothing
    // here because NodeRenderer applies it at render time.

    // Theme set on the schedule row that is live (row menu Theme…, or the
    // bulk theme action). Main.qml calls this on every schedule change.
    //
    // It reacts to the ROW's theme changing since go-live, recorded in
    // _liveRowTheme by goLive(), not to the row and the screen differing.
    // Those can differ legitimately: a song's own theme is adopted when the
    // row has none, and comparing against the screen would strip that again
    // on the next unrelated schedule edit.
    property var _liveRowTheme: ({ id: "", themeId: 0 })

    function syncLiveTheme() {
        if (libraryLiveActive || liveScheduleIndex < 0) return
        const row = ScheduleService.currentItems[liveScheduleIndex]
        const cur = ProjectionService.currentItem
        if (!row || !cur || !cur.kind) return
        const rowId = String(row.id || "")
        if (rowId !== _liveRowTheme.id || rowId !== String(cur.id || "")) return
        const want = Number(row.themeId || 0)
        if (want === _liveRowTheme.themeId) return
        _liveRowTheme = { id: rowId, themeId: want }
        // Media and PDFs have no theme to change.
        if (cur.kind === "image" || cur.kind === "video" || cur.kind === "pdf") return
        const next = Object.assign({}, cur)
        if (want > 0) next.themeId = want
        else          delete next.themeId
        ProjectionService.goLive(next, ProjectionService.pageIndex)
    }

    // Highlight current verse decides the page layout of a multi-verse
    // passage (one page per verse, or the whole passage on one). Main.qml
    // calls this when the setting changes. Every passage in the schedule is
    // re-split, not just the live one: the setting lives in Settings, so it
    // is usually changed while preparing, with the schedule already built,
    // and rows left on the old layout made the setting look broken.
    function relayoutScripture() {
        _relayoutScheduleScripture()
        relayoutLiveScripture()
    }

    // Re-split each scripture row from its verse list. Rows edited in the
    // schedule item editor keep their own slides, and rows built before the
    // list existed are left as they are (see _rebuildScripturePassage).
    //
    // The rebuild is a layout change, not an edit, so a saved schedule that
    // had no unsaved changes is saved again straight after, and stays clean.
    // One that already had unsaved changes is left for the operator to save,
    // since saving here would commit their edits along with it. An untitled
    // schedule has nowhere to save to, so it simply shows as changed.
    function _relayoutScheduleScripture() {
        const wasClean = !ScheduleService.isDirty
        const items = ScheduleService.currentItems
        let changed = false
        for (let i = 0; i < items.length; i++) {
            const row = items[i]
            if (!row || row.kind !== "scripture" || row.contentOverride || isSplitItem(row)) continue
            const rebuilt = _rebuildScripturePassage(row)
            // A single verse, or a layout that came out the same, is
            // skipped, so it neither dirties nor re-saves the schedule.
            if (!rebuilt || JSON.stringify(rebuilt.pages) === JSON.stringify(row.pages))
                continue
            ScheduleService.replaceItem(i, Object.assign({}, row, { pages: rebuilt.pages }))
            changed = true
        }
        if (!changed) return
        if (wasClean && ScheduleService.loadedScheduleId > 0)
            ScheduleService.saveCurrent()
        // The staged row's pages were swapped under Preview, so start it
        // from the top, the same as the live passage.
        const sel = (selectedScheduleIndex >= 0
                     && selectedScheduleIndex < ScheduleService.currentItems.length)
                        ? ScheduleService.currentItems[selectedScheduleIndex] : null
        if (sel && sel.kind === "scripture" && !libraryPreviewItem)
            previewSubIndex = 0
    }

    // Puts the live passage on screen under the new layout. Its schedule row
    // was already rebuilt by _relayoutScheduleScripture.
    function relayoutLiveScripture() {
        const cur = ProjectionService.currentItem
        if (!cur || cur.kind !== "scripture" || cur.contentOverride || isSplitItem(cur)) return
        const rebuilt = _rebuildScripturePassage(cur)
        if (!rebuilt) return

        const next = Object.assign({}, cur, { pages: rebuilt.pages })
        // Back to the top of the passage. Turning highlighting on starts at
        // its first verse, and turning it off leaves a single page.
        const page = 0
        liveSubIndex = page

        // pushLibraryLive mirrors live into Preview. Keep the mirror, or the
        // next Go Live from Preview re-projects the old layout.
        if (libraryLiveActive && libraryPreviewItem
            && libraryPreviewItem.kind === "scripture"
            && libraryPreviewItem.title === cur.title) {
            libraryPreviewItem = next
            previewSubIndex    = page
        }
        ProjectionService.goLive(next, page)
    }

    // Split screen part length changed (Main.qml): every split passage in
    // the schedule, in the Preview and on screen re-breaks its verses. A
    // schedule that had no unsaved changes is saved again, the same rule
    // _relayoutScheduleScripture follows. The live one stays on the verse
    // it was showing, at that verse's first part.
    function resplitScripture() {
        const wasClean = !ScheduleService.isDirty
        const items = ScheduleService.currentItems
        let changed = false
        for (let i = 0; i < items.length; i++) {
            const row = items[i]
            if (!isSplitItem(row)) continue
            const next = _resplit(row)
            if (!next || JSON.stringify(next.pages) === JSON.stringify(row.pages)) continue
            ScheduleService.replaceItem(i, Object.assign({}, row, { pages: next.pages }))
            changed = true
        }
        if (changed && wasClean && ScheduleService.loadedScheduleId > 0)
            ScheduleService.saveCurrent()
        const sel = (selectedScheduleIndex >= 0 && selectedScheduleIndex < ScheduleService.currentItems.length)
                        ? ScheduleService.currentItems[selectedScheduleIndex] : null
        if (changed && isSplitItem(sel) && !libraryPreviewItem)
            previewSubIndex = 0

        const cur = ProjectionService.currentItem
        let liveNext = null
        if (isSplitItem(cur)) {
            const n = _resplit(cur)
            if (n && JSON.stringify(n.pages) !== JSON.stringify(cur.pages)) {
                liveNext = Object.assign({}, cur, { pages: n.pages })
                const was = cur.pages[Math.min(ProjectionService.pageIndex, cur.pages.length - 1)]
                const verse = String((was && was.label) || "").split(" · ")[0]
                let page = 0
                for (let i = 0; i < liveNext.pages.length; i++) {
                    if (String(liveNext.pages[i].label).split(" · ")[0] === verse) { page = i; break }
                }
                liveSubIndex = page
                if (libraryLiveActive && libraryPreviewItem && libraryPreviewItem.title === cur.title) {
                    libraryPreviewItem = liveNext
                    previewSubIndex    = page
                }
                ProjectionService.goLive(liveNext, page)
            }
        }
        // A split staged in the Preview from the library, not live.
        if (isSplitItem(libraryPreviewItem) && libraryPreviewItem !== liveNext) {
            const n = _resplit(libraryPreviewItem)
            if (n && JSON.stringify(n.pages) !== JSON.stringify(libraryPreviewItem.pages)) {
                libraryPreviewItem = Object.assign({}, libraryPreviewItem, { pages: n.pages })
                previewSubIndex = 0
            }
        }
    }

    function _resplit(item) {
        const sides = splitSides(item)
        return (sides && sides.left && sides.right) ? buildSplitItem(sides.left, sides.right) : null
    }

    // The passage `item` holds, rebuilt under the current settings, from the
    // exact verse list buildScriptureItem stamps on it. Null for a single
    // verse (its layout never depends on the setting), for an item built
    // before the list existed (its range may not be contiguous, so it is
    // left as it is), or when any verse can't be read back.
    function _rebuildScripturePassage(item) {
        const r = item.scriptureRef
        const list = r && r.verses
        if (!list || list.length < 2) return null
        const code = String(r.translationCode || "")
        let verses = []
        for (let i = 0; i < list.length; i++) {
            const v = BibleService.verse(code, String(list[i].book),
                                         Number(list[i].chapter), Number(list[i].verse))
            if (!v || !v.text) return null
            verses.push(v)
        }
        return buildScriptureItem(verses, code)
    }

    // Route a go-live through the crop-aware overload for media items so a
    // crop survives EVERY entry point — Enter, the TopBar Go Live button,
    // schedule double-click, Ctrl+L. Two crop sources by kind:
    //   • PDF   — the transient Preview cropper (previewCropRect), framed
    //             ad-hoc per go-live.
    //   • image/video — the item's SAVED crop (item.cropRect, set in the media
    //             edit modal and persisted per item). There is no transient
    //             image/video cropper, so the saved rect is authoritative;
    //             reading previewCropRect here would leak a stale PDF crop.
    // Text kinds use the plain overload, which resets the crop to full-frame
    // (correct — they have no crop concept, and the reset stops a stale media
    // crop from leaking onto a text render).
    // ── Operator background ─────────────────────────────────────────────
    // A picture or video from the Media tab, painted where the theme paints
    // its own background (ThemeService.layoutNodes), so the design's text,
    // scrims and tint still sit over it and the theme itself is untouched.
    // Two scopes, the narrower one winning:
    //   • a schedule row's `backgroundMediaId`, saved with the schedule, so a
    //     service prepared ahead keeps it;
    //   • serviceBackgroundId, for everything from now on. Session only: the
    //     next service starts on the themes' own backgrounds.
    // Go-live stamps the one that applies on the live snapshot as
    // `liveBackgroundId`, so the projector, NDI and the Live monitor show
    // what actually went out, and changing it crossfades like any go-live
    // (syncLiveBackground). Pictures, videos and PDFs have no theme, and a
    // design without a background of its own (a lower third) keeps none.
    property int serviceBackgroundId: 0
    property int _mediaRevision: 0
    readonly property var serviceBackground: {
        _mediaRevision   // dep: the picture may be renamed or deleted
        return _backgroundMedia(serviceBackgroundId)
    }
    readonly property Connections _backgroundMediaWatch: Connections {
        target: MediaService
        function onAllMediaChanged() {
            _mediaRevision++
            if (serviceBackgroundId > 0 && !serviceBackground) serviceBackgroundId = 0
            syncLiveBackground()
        }
    }

    // The library entry for a background id, or null when it isn't a
    // picture or video any more.
    function _backgroundMedia(id) {
        if (!(id > 0)) return null
        const m = MediaService.byId(id)
        return (m && m.id > 0 && (m.type === "image" || m.type === "video")) ? m : null
    }
    function takesBackground(item) {
        const k = item && item.kind
        return !!k && k !== "image" && k !== "video" && k !== "pdf"
    }
    // The background `item` goes live with, 0 for the theme's own. `row` is
    // the schedule row it comes from; null for the library.
    function backgroundFor(item, row) {
        if (!takesBackground(item)) return 0
        if (row && _backgroundMedia(row.backgroundMediaId)) return Number(row.backgroundMediaId)
        return serviceBackground ? serviceBackgroundId : 0
    }
    function _stampBackground(item, row) {
        if (!item) return item
        const want = backgroundFor(item, row)
        if (Number(item.liveBackgroundId || 0) === want) return item
        const next = Object.assign({}, item)
        if (want > 0) next.liveBackgroundId = want
        else          delete next.liveBackgroundId
        return next
    }
    function setServiceBackground(mediaId) {
        serviceBackgroundId = mediaId > 0 ? mediaId : 0
        syncLiveBackground()
    }
    // Pins (or with 0, clears) one schedule row's background. Main.qml's
    // currentItemsChanged handler re-sends the row if it is live.
    function setRowBackground(index, mediaId) {
        const row = ScheduleService.currentItems[index]
        if (!row) return
        const next = Object.assign({}, row)
        if (mediaId > 0) next.backgroundMediaId = mediaId
        else             delete next.backgroundMediaId
        ScheduleService.replaceItem(index, next)
    }
    // Re-sends what is live when the background it should have has moved.
    function syncLiveBackground() {
        const cur = ProjectionService.currentItem
        if (!cur || !takesBackground(cur)) return
        let row = null
        if (!libraryLiveActive) {
            if (liveScheduleIndex < 0) return
            row = ScheduleService.currentItems[liveScheduleIndex]
            if (!row || String(row.id || "") !== String(cur.id || "")) return
        }
        const next = _stampBackground(cur, row)
        if (next !== cur) ProjectionService.goLive(next, ProjectionService.pageIndex)
    }

    function _projectItemLive(item, page) {
        if (!item) { ProjectionService.goLive(item, page); return }
        if (item.kind === "pdf") {
            ProjectionService.goLiveWithCrop(item, page, previewCropRect)
        } else if (item.kind === "image" || item.kind === "video") {
            ProjectionService.goLiveWithCrop(item, page,
                                             item.cropRect || Qt.rect(0, 0, 1, 1))
        } else {
            ProjectionService.goLive(item, page)
        }
    }

    function pushLibraryLive(item, page) {
        if (!item) return
        // `page` is optional and defaults to 0 for the original "library
        // row double-click to push straight to live" callers (MediaTab /
        // SongsTab / ScriptureTab). The preview-card double-click passes
        // the operator's selected page so live picks up the same card the
        // operator was looking at — not always page 0.
        if (page === undefined) page = 0
        // isClear is deliberately left untouched. Clear is a sticky overlay —
        // ProjectionService.goLiveWithCrop preserves it — so staging new content
        // while blanked keeps the screen blanked until an explicit unclear
        // (clearLive / Ctrl+C). The operator's clear survives go-live.
        libraryPreviewItem = item     // mirror to preview so the panes agree
        libraryLiveActive  = true
        liveScheduleIndex  = -1       // signal: live did not come from schedule
        liveSubIndex       = page
        previewSubIndex    = page
        // Theme is resolved reactively by ProjectionWindow.qml — it reads
        // the item's themeId override and ThemeService.defaultFor(kind),
        // so default changes update the live render without re-Go-Live.
        _projectItemLive(_stampBackground(item, null), page)
    }

    function selectScheduleItem(i) {
        // Clicking a schedule row implies the operator is now driving from the
        // schedule, not the library — drop any library-preview override so the
        // two panes don't fight.
        libraryPreviewItem = null

        const n = ScheduleService.currentItems.length
        if (i < 0 || i >= n) {
            selectedScheduleIndex = -1
            selectedScheduleIndices = []
            previewSubIndex = 0
            return
        }
        selectedScheduleIndex = i
        selectedScheduleIndices = [i]
        previewSubIndex = 0
    }

    // Ctrl+click — toggle membership in the multi-set. Anchor follows the
    // last toggled-on row so subsequent Shift+click pivots feel natural; if
    // we toggled the anchor itself off, fall back to the last remaining
    // element or -1.
    function toggleScheduleSelection(i) {
        if (i < 0) return
        libraryPreviewItem = null
        const n = ScheduleService.currentItems.length
        if (i >= n) return
        let s = selectedScheduleIndices.slice()
        const at = s.indexOf(i)
        if (at >= 0) {
            s.splice(at, 1)
            selectedScheduleIndex = (s.length > 0) ? s[s.length - 1] : -1
        } else {
            s.push(i)
            selectedScheduleIndex = i
        }
        selectedScheduleIndices = s
        previewSubIndex = 0
    }

    // Shift+click — replace the multi-set with the contiguous range from
    // the current anchor to i. If there's no anchor, pivot from row 0.
    function extendScheduleSelectionTo(i) {
        if (i < 0) return
        libraryPreviewItem = null
        const n = ScheduleService.currentItems.length
        if (i >= n) return
        const anchor = selectedScheduleIndex >= 0 ? selectedScheduleIndex : 0
        const lo = Math.min(anchor, i)
        const hi = Math.max(anchor, i)
        let s = []
        for (let k = lo; k <= hi; k++) s.push(k)
        selectedScheduleIndices = s
        selectedScheduleIndex = i
        previewSubIndex = 0
    }

    // Open the right editor for a schedule row. There is no single
    // "schedule item editor" because the three kinds keep their editable
    // state in three different places: a song's text lives on the song
    // record, a picture's framing lives on the media record, and a passage
    // is re-chosen in the picker rather than retyped. So this routes.
    //
    // Previously the schedule menu passed { itemIndex } to "songEditor",
    // which reads modalProps.songId — the dialog fell back to its -1
    // "create new song" sentinel and opened blank. Every other kind was
    // routed to a "themeEditor" modal that no longer exists (the theme
    // editor became a full-screen workspace), so Edit did nothing at all.
    //
    // Returns false when the row carries nothing editable, so the menu can
    // dim the entry instead of offering an action that goes nowhere.
    function editScheduleItem(index) {
        const items = ScheduleService.currentItems
        if (index < 0 || index >= items.length) return false
        const item = items[index]
        const kind = item.kind || ""

        if (kind === "song" || kind === "scripture") {
            // Edits a DETACHED copy: the row's own pages, not the library
            // record. That is the point of editing from the schedule —
            // marking up a verse or retiming a song for one service must
            // not rewrite what every future service inherits. The dialog
            // offers "Save to Library" for song rows when the operator does
            // want the change to stick everywhere.
            //
            // This used to open the library song editor for songs, and to
            // do nothing at all for scripture. See ScheduleItemEditorDialog.
            if (!(item.pages && item.pages.length > 0)) return false
            openModal("scheduleItemEditor", { itemIndex: index })
            return true
        }
        if (kind === "image" || kind === "video" || kind === "pdf") {
            const mediaId = Number(item.mediaId || 0)
            if (mediaId <= 0) return false
            openModal("mediaEdit", { mediaId: mediaId })
            return true
        }
        return false
    }

    // Mark Up from the Scripture tab. A passage already in the schedule
    // opens its row, so marking it up again edits that row instead of
    // adding a second copy. One that isn't goes to the editor unsaved
    // (modalProps.pendingItem), and the row is only added when the markup
    // is saved, so backing out leaves the schedule as it was.
    //
    // A pending "Change passage" keeps its own meaning: the pick replaces
    // that row, and the editor opens on it.
    function markUpScripture(item) {
        if (!item) return
        if (passageRepickActive) {
            const at = addItemToSchedule(item)
            if (at >= 0) editScheduleItem(at)
            return
        }
        const row = scheduleRowForPassage(item)
        if (row >= 0) {
            selectScheduleItem(row)
            editScheduleItem(row)
            return
        }
        openModal("scheduleItemEditor", { pendingItem: item })
    }

    // The schedule row holding exactly this passage (same translation, same
    // verses), or -1. The selected row wins when several match, since that
    // is the copy the operator is looking at.
    function scheduleRowForPassage(item) {
        const key = _scripturePassageKey(item)
        if (!key) return -1
        const items = ScheduleService.currentItems
        if (selectedScheduleIndex >= 0 && selectedScheduleIndex < items.length
            && _scripturePassageKey(items[selectedScheduleIndex]) === key)
            return selectedScheduleIndex
        for (let i = 0; i < items.length; i++)
            if (_scripturePassageKey(items[i]) === key) return i
        return -1
    }

    // A single verse carries no `verses` list (see buildScriptureItem), so
    // both shapes are spelled out verse by verse before comparing.
    function _scripturePassageKey(item) {
        if (!item || item.kind !== "scripture" || !item.scriptureRef) return ""
        if (isSplitItem(item)) {
            const left = _scripturePassageKey({ kind: "scripture", scriptureRef: item.scriptureRef })
            const right = _scripturePassageKey({ kind: "scripture", scriptureRef: item.splitRight.scriptureRef })
            return left && right ? left + "||" + right : ""
        }
        const r = item.scriptureRef
        let verses = []
        if (r.verses && r.verses.length > 0) {
            for (let i = 0; i < r.verses.length; i++)
                verses.push(r.verses[i].book + " " + r.verses[i].chapter + ":" + r.verses[i].verse)
        } else {
            for (let v = Number(r.verseStart); v <= Number(r.verseEnd); v++)
                verses.push(r.book + " " + r.chapter + ":" + v)
        }
        if (verses.length === 0) return ""
        return String(r.translationCode || "").toUpperCase() + "|" + verses.join(",")
    }

    // Re-pick a scripture row's passage. Editing the row's TEXT is
    // ScheduleItemEditorDialog's job; changing WHICH verses it holds is
    // this, because the range lives in the Bible DB rather than on the row.
    // Split out of editScheduleItem when that started opening a real editor
    // for scripture — both are useful, so both get a menu entry.
    //
    // Lands the operator in the Scripture tab on that exact verse, in that
    // exact translation, ready to adjust the range. The row is remembered
    // by id in passageRepickId, and the next scripture Add to Schedule
    // replaces it instead of appending (see addItemToSchedule). The id
    // rather than the index, so a reorder in the meantime still hits the
    // right row.
    property string passageRepickId: ""
    // Title of the row being re-picked, for the Scripture tab's banner.
    property string passageRepickTitle: ""

    function repickSchedulePassage(index) {
        const items = ScheduleService.currentItems
        if (index < 0 || index >= items.length) return false
        const item = items[index]
        if ((item.kind || "") !== "scripture" || !item.scriptureRef) return false
        passageRepickId    = String(item.id || "")
        passageRepickTitle = item.title || ""
        // revealResult wants the global-search row shape, whose verse field
        // is `verse`; a schedule ref spells it `verseStart`.
        const r = item.scriptureRef
        revealResult({
            type: "scripture",
            scriptureRef: {
                book:            r.book,
                chapter:         r.chapter,
                verse:           r.verseStart,
                translationCode: r.translationCode || ""
            }
        })
        return true
    }

    // True while the re-pick is pending AND its row still exists, so the
    // banner and the "Replace in Schedule" label drop away when the row is
    // deleted, the schedule cleared or another loaded. Re-evaluates on
    // every schedule change through _passageRepickIndex's read.
    readonly property bool passageRepickActive:
        passageRepickId !== "" && _passageRepickIndex() >= 0

    function cancelPassageRepick() {
        passageRepickId    = ""
        passageRepickTitle = ""
    }

    // Row index of the pending re-pick, or -1 when there is none or the row
    // has since been removed (deleted, schedule cleared or another loaded).
    function _passageRepickIndex() {
        if (!passageRepickId) return -1
        const items = ScheduleService.currentItems
        for (let i = 0; i < items.length; i++)
            if (String(items[i].id || "") === passageRepickId) return i
        return -1
    }

    // Menu-enablement companion to editScheduleItem — same routing, no
    // side effects. Kept separate rather than folded in so the menu can be
    // built without opening anything.
    function canEditScheduleItem(index) {
        const items = ScheduleService.currentItems
        if (index < 0 || index >= items.length) return false
        const item = items[index]
        switch (item.kind || "") {
            // Text rows edit their own pages, so a library id is no longer
            // required — only something to edit.
            case "song":      return !!(item.pages && item.pages.length > 0)
            // The row editor edits one column of text. A split row has two,
            // and editing would drop the right side.
            case "scripture": return !!(item.pages && item.pages.length > 0) && !isSplitItem(item)
            case "image":
            case "video":
            case "pdf":       return Number(item.mediaId || 0) > 0
        }
        return false
    }

    // Retitle one schedule row. The library record is deliberately NOT
    // touched: a service that calls its closer "Response" must not rename
    // that song for every future service.
    //
    // The row is stamped titleOverride so _songContentMerged knows to leave
    // the title alone on the next refresh — without it, the first edit to
    // the underlying song would quietly restore the library name.
    function renameScheduleItem(index) {
        const items = ScheduleService.currentItems
        if (index < 0 || index >= items.length) return
        const item = items[index]
        openModal("naming", {
            title:        qsTr("Rename item"),
            placeholder:  qsTr("Item name"),
            confirmText:  qsTr("Rename"),
            initialValue: item.title || "",
            onConfirm: function(name) {
                const trimmed = String(name || "").trim()
                if (trimmed.length === 0) return
                let next = {}
                for (const k in item) next[k] = item[k]
                next.title = trimmed
                next.titleOverride = true
                ScheduleService.replaceItem(index, next)
            }
        })
    }

    function clearScheduleSelection() {
        selectedScheduleIndex = -1
        selectedScheduleIndices = []
    }

    // ─── Schedule bulk actions (multi-select) ───────────────────────────
    // The schedule keeps its index-keyed selection: it has no filter or
    // sort, and selectedScheduleIndex is what Preview, Delete and the live
    // pointer already read. Every bulk mutation below therefore remaps the
    // indices it disturbs (selection, anchor, live row) itself, and goes
    // through ScheduleService's one-signal batch calls so the panes never
    // see a half-applied change.

    // Ctrl+A with the schedule focused. Keeps the current anchor (and so
    // the Preview pane) where it is; with no anchor, row 0 becomes it.
    function selectAllSchedule() {
        const n = ScheduleService.currentItems.length
        if (n === 0) return
        let s = []
        for (let k = 0; k < n; k++) s.push(k)
        if (selectedScheduleIndex < 0 || selectedScheduleIndex >= n) {
            libraryPreviewItem = null
            selectedScheduleIndex = 0
            previewSubIndex = 0
        }
        selectedScheduleIndices = s
    }

    // Drop a multi-selection back to its anchor row, leaving that row (and
    // so the Preview pane and its current page) exactly as it was. The
    // selection bar's Clear and the first Escape use this.
    function collapseScheduleSelection() {
        const n = ScheduleService.currentItems.length
        selectedScheduleIndices = (selectedScheduleIndex >= 0 && selectedScheduleIndex < n)
            ? [selectedScheduleIndex] : []
    }

    // Select mode for the schedule: the Select toggle in its header, like
    // the library tabs' librarySelectMode. Row checkboxes only show while it
    // is on (or once Ctrl / Shift+click has picked 2+ rows), and a plain
    // click then ticks the row instead of moving Preview. Turning it off
    // drops back to the anchor row.
    property bool scheduleSelectMode: false

    function setScheduleSelectMode(on) {
        if (scheduleSelectMode === !!on) return
        scheduleSelectMode = !!on
        if (!on) collapseScheduleSelection()
    }

    // Row checkbox. Unlike toggleScheduleSelection (Ctrl+click) this never
    // moves the anchor onto the toggled row, so ticking boxes does not keep
    // swapping what the Preview pane shows. The anchor only moves when it
    // is the row being unticked, or when there was none to begin with.
    function toggleScheduleChecked(i) {
        const n = ScheduleService.currentItems.length
        if (i < 0 || i >= n) return
        let s = selectedScheduleIndices.slice()
        const at = s.indexOf(i)
        if (at >= 0) {
            s.splice(at, 1)
            if (selectedScheduleIndex === i)
                selectedScheduleIndex = s.length > 0 ? s[s.length - 1] : -1
        } else {
            s.push(i)
            if (selectedScheduleIndex < 0) {
                libraryPreviewItem = null
                selectedScheduleIndex = i
                previewSubIndex = 0
            }
        }
        selectedScheduleIndices = s
    }

    // Apply a permutation (order[k] = old index of the row that lands at k)
    // and carry the selection, anchor and live pointer to the rows' new
    // positions.
    function applyScheduleOrder(order) {
        if (!ScheduleService.reorder(order)) return false
        let newPos = {}
        for (let k = 0; k < order.length; k++) newPos[order[k]] = k
        const remap = function(i) { return (i in newPos) ? newPos[i] : i }
        selectedScheduleIndices = selectedScheduleIndices.map(remap)
        if (selectedScheduleIndex >= 0) selectedScheduleIndex = remap(selectedScheduleIndex)
        if (liveScheduleIndex >= 0)     liveScheduleIndex     = remap(liveScheduleIndex)
        return true
    }

    // Move up / Move down for the selected rows. Each row steps one place
    // unless the slot ahead of it is the list edge or another selected row
    // that could not move, so a contiguous block travels as a block and
    // stops at the edge rather than reshuffling itself.
    function moveScheduleSelection(dir) {
        const n = ScheduleService.currentItems.length
        const sel = selectedScheduleIndices.filter(function(i) { return i >= 0 && i < n })
        if (sel.length === 0 || (dir !== -1 && dir !== 1)) return
        let isSel = {}
        for (let i = 0; i < sel.length; i++) isSel[sel[i]] = true
        let order = []
        for (let k = 0; k < n; k++) order.push(k)
        if (dir < 0) {
            for (let pos = 1; pos < n; pos++) {
                if (isSel[order[pos]] && !isSel[order[pos - 1]]) {
                    const t = order[pos - 1]; order[pos - 1] = order[pos]; order[pos] = t
                }
            }
        } else {
            for (let pos = n - 2; pos >= 0; pos--) {
                if (isSel[order[pos]] && !isSel[order[pos + 1]]) {
                    const t = order[pos + 1]; order[pos + 1] = order[pos]; order[pos] = t
                }
            }
        }
        applyScheduleOrder(order)
    }

    // Can the selection move that way at all? Drives the bar's enabled
    // state: false once every selected row is already packed against
    // that edge.
    function canMoveScheduleSelection(dir) {
        const n = ScheduleService.currentItems.length
        const sel = selectedScheduleIndices.filter(function(i) { return i >= 0 && i < n })
        if (sel.length === 0) return false
        let isSel = {}
        for (let i = 0; i < sel.length; i++) isSel[sel[i]] = true
        for (let i = 0; i < sel.length; i++) {
            const nb = sel[i] + dir
            if (nb >= 0 && nb < n && !isSel[nb]) return true
        }
        return false
    }

    // Drag a selected row with others selected: the whole group goes, in
    // its current order, packed together where the dragged row was dropped.
    // `target` is the index the dragged row would have taken on its own.
    function moveScheduleSelectionTo(draggedRow, target) {
        const n = ScheduleService.currentItems.length
        const sel = selectedScheduleIndices
            .filter(function(i) { return i >= 0 && i < n })
            .sort(function(a, b) { return a - b })
        if (sel.length === 0 || target === draggedRow) return
        let isSel = {}
        for (let i = 0; i < sel.length; i++) isSel[sel[i]] = true
        let rest = []
        for (let k = 0; k < n; k++) if (!isSel[k]) rest.push(k)
        // How many unselected rows end up above the block: those above the
        // drop point, counting the target row itself when moving down (the
        // dragged row lands below it) but not when moving up.
        let p = 0
        for (let k = 0; k < rest.length; k++) {
            if (target > draggedRow ? rest[k] <= target : rest[k] < target) p++
        }
        applyScheduleOrder(rest.slice(0, p).concat(sel, rest.slice(p)))
    }

    // Remove several rows in one change. Clears the selection (every row it
    // named is gone) and keeps the live pointer on the same row, or drops
    // it when that row was one of those removed: pointing at whatever slid
    // into its index would show the wrong item as live.
    function removeScheduleIndices(indices) {
        const n = ScheduleService.currentItems.length
        const rows = (indices || []).filter(function(i) { return i >= 0 && i < n })
        if (rows.length === 0) return 0
        const live = liveScheduleIndex
        const removed = ScheduleService.removeMany(rows)
        if (live >= 0) {
            if (rows.indexOf(live) >= 0) {
                liveScheduleIndex = -1
            } else {
                let below = 0
                for (let i = 0; i < rows.length; i++) if (rows[i] < live) below++
                liveScheduleIndex = live - below
            }
        }
        clearScheduleSelection()
        return removed
    }

    // Single-row Remove (Delete key with one row selected, the row menu).
    // Carries the live pointer past the removed row like the batch path,
    // but keeps the selection instead of clearing it: rows below move up
    // with their items, and removing the selected row leaves the row that
    // slid into its place selected, as single Remove always did.
    function removeScheduleIndex(i) {
        const n = ScheduleService.currentItems.length
        if (i < 0 || i >= n) return
        const live = liveScheduleIndex
        const sel = selectedScheduleIndices.slice()
        const primary = selectedScheduleIndex
        ScheduleService.removeAt(i)

        const left = n - 1
        const shift = function(k) { return k > i ? k - 1 : k }
        if (live >= 0) liveScheduleIndex = (live === i) ? -1 : shift(live)
        const kept = []
        for (let s = 0; s < sel.length; s++) {
            const k = shift(sel[s])
            if (k < left && kept.indexOf(k) < 0) kept.push(k)
        }
        selectedScheduleIndices = kept
        const p = primary >= 0 ? shift(primary) : -1
        selectedScheduleIndex = (p >= 0 && p < left) ? p
                              : kept.length > 0 ? kept[kept.length - 1] : -1
    }

    // Append a copy of each row, in schedule order. Like the single-row
    // Duplicate, the selection stays where it is; the last copy is
    // scrolled into view.
    function duplicateScheduleIndices(indices) {
        const items = ScheduleService.currentItems
        const rows = (indices || [])
            .filter(function(i) { return i >= 0 && i < items.length })
            .sort(function(a, b) { return a - b })
        for (let i = 0; i < rows.length; i++) {
            // addItem assigns a fresh id; strip the old one so two rows
            // never share an identity.
            const copy = Object.assign({}, items[rows[i]])
            delete copy.id
            ScheduleService.addItem(copy)
        }
        if (rows.length > 0) scheduleItemAppended(ScheduleService.currentItems.length - 1)
    }

    // Per-row theme override for several rows. A theme only applies to rows
    // of its own kind (the single-row menu lists only those), so rows of
    // another kind are left alone. themeId 0 = back to the default, which
    // applies to every row.
    function setScheduleTheme(indices, themeId, themeKind) {
        const items = ScheduleService.currentItems
        for (let i = 0; i < indices.length; i++) {
            const idx = indices[i]
            if (idx < 0 || idx >= items.length) continue
            if (themeId > 0 && (items[idx].kind || "song") !== themeKind) continue
            ScheduleService.setItemTheme(idx, themeId)
        }
    }

    // True for an NDI output's id: the built-in "ndi" and the ones added in
    // Settings > NDI ("ndi-2", "ndi-3"…, OutputService.registerOutput's
    // "<role>-<n>" slugs).
    function isNdiOutput(outputId) {
        const id = String(outputId || "")
        return id === "ndi" || id.indexOf("ndi-") === 0
    }

    // Resolve the effective theme for a schedule item — three-tier priority:
    //   1. Per-item override stored on the item itself
    //   2. Per-output, PER-KIND theme pinned on the OutputBinding registered
    //      with OutputService. The outputId argument identifies which
    //      registry row to consult — "primary" by default. item.kind picks
    //      one of {song, scripture, presentation} within that output's
    //      themes slot.
    //
    //      outputMode collapses NDI / Stage onto Primary in "single" mode —
    //      in that mode NDI mirrors the projection scene, so it should
    //      resolve against the same per-kind slots Primary uses. In "dual"
    //      mode each output stands alone.
    //   3. Per-kind default from ThemeService.defaultFor(kind)
    //
    // The sentinel-check on t.id at each tier handles the case where the
    // referenced theme was deleted; we fall through to the next tier rather
    // than render a bogus theme.
    //
    // outputId defaults to "primary" so existing callers (ThemedMonitor,
    // and any future consumer that doesn't know about per-output themes)
    // get the same behavior they had before this signature change.
    function resolveItemTheme(item, outputId) {
        if (outputId === undefined) outputId = "primary"

        const overrideId = (item && typeof item.themeId === "number") ? item.themeId : 0
        if (overrideId > 0) {
            const t = ThemeService.theme(overrideId)
            if (t.id > 0) return t
        }

        const kind = (item && item.kind) || "song"

        // Single-mode collapse: NDI / Stage have no independent scene, so
        // they read from Primary's per-kind slots. Dual-mode lets each
        // output stand alone.
        let effectiveId = outputId
        if (SettingsService.outputMode !== "dual"
            && (outputId === "ndi" || outputId === "stage")) {
            effectiveId = "primary"
        }

        const pinned = OutputService.themeIdFor(effectiveId, kind)
        if (pinned > 0) {
            const t = ThemeService.theme(pinned)
            if (t.id > 0) return t
        }

        return ThemeService.defaultFor(kind)
    }

    function goLive(raise) {
        // Promote the previewed item to live, and push it through to
        // ProjectionService so ProjectionWindow.qml re-renders on the second
        // monitor. Items in currentItems are already in canonical shape —
        // no translation needed, just resolve the default theme for the kind.
        //
        // Source preference matches the Preview pane: library override first,
        // then the schedule selection. This means the global "Go Live" button
        // and Ctrl+L work whether the operator is staging from the library or
        // the schedule.
        //
        // `raise` controls whether the projection window is ALSO brought up.
        // Only the schedule context-menu's "Send to Live" passes true (commit
        // that row AND show it). Every other caller passes false — Enter, the
        // preview-card double-click, and the schedule double-click all stage to
        // the live channel without popping the audience window. The TopBar "Go
        // Live" button no longer routes here at all; it calls openProjector(),
        // which raises the window without committing anything.
        if (raise === undefined) raise = true

        if (libraryPreviewItem !== null) {
            // Pass the operator's currently-selected preview page so a
            // mid-list double-click sends *that* page to live, not page 0.
            pushLibraryLive(libraryPreviewItem, previewSubIndex)
            if (raise) projectorVisible = true
            return
        }

        if (selectedScheduleIndex < 0) return
        const item = ScheduleService.currentItems[selectedScheduleIndex]
        if (!item) return

        liveScheduleIndex  = selectedScheduleIndex
        liveSubIndex       = previewSubIndex
        libraryLiveActive  = false   // schedule is driving live now
        // Baseline for syncLiveTheme: a later theme change on this row is
        // re-sent to the projector.
        _liveRowTheme = { id: String(item.id || ""), themeId: Number(item.themeId || 0) }
        // isClear left untouched — clear is sticky across go-live (see pushLibraryLive).

        // Theme resolution moved into ProjectionWindow — see pushLibraryLive.
        // Crop-aware: a PDF/image staged with a crop keeps it when the
        // operator hits the Go Live button rather than Enter.
        _projectItemLive(_stampBackground(item, item), previewSubIndex)
        if (raise) projectorVisible = true
    }

    function clearLive() {
        // Toggle "cleared" — hides text on the projector when set,
        // restores text when cleared again. Theme background and logo
        // (if on) stay visible across both states. The live channel itself
        // is never collapsed; we deliberately do NOT touch
        // liveScheduleIndex / liveSubIndex / libraryLiveActive.
        //
        // Clear is independent of content: go-live and page nav are
        // clear-agnostic (ProjectionService.goLiveWithCrop / setPage preserve
        // m_isClear), so this toggle is the only way in or out. unclear() flips
        // m_isClear=false and the text fades back in over the existing
        // background via NodeRenderer's clear-fade — no re-stage, so the live
        // crop / page / item are left intact.
        //
        // Projector window visibility is independent. Only goLive() with
        // raise=true raises; only endLive() lowers.
        if (isClear) {
            ProjectionService.unclear()
            isClear = false
        } else {
            ProjectionService.clear()
            isClear = true
        }
    }

    function openProjector() {
        // Raise the audience projection window WITHOUT touching the live
        // channel. This is the TopBar "Go Live" button's sole job: make the
        // audience screen visible, showing whatever was last committed to live
        // — or the logo / blank theme background if nothing has been pushed
        // yet. Content reaches the live channel through SEPARATE gestures
        // (Enter or a preview-card / schedule double-click → goLive(false); a
        // library row → pushLibraryLive), so "show the screen" and "send the
        // content" are independent actions. That mirrors how operators work:
        // bring the screen up on the pre-service logo, then trigger slides into
        // it. Idempotent — already-open stays open. endLive() is the inverse.
        projectorVisible = true
    }

    function endLive() {
        // Inverse of openProjector() / goLive(true): lower the projection
        // window. ProjectionService content state is preserved — a subsequent
        // raise picks back up where it left off without re-rendering. Distinct
        // from clearLive(), which blanks content but keeps the window raised.
        // Entry points: the windowed projector's close (X) button, the
        // projection window's Esc shortcut, and the TopBar button's "End Live"
        // face (it flips to End Live whenever the projector is open — TopBar.qml).
        projectorVisible = false
    }

    function toggleLogo() {
        showLogo = !showLogo
        ProjectionService.setLogoVisible(showLogo)
    }

    // ─── Modal stack ────────────────────────────────────────────────────
    property string activeModal: ""        // "" | "settings" | "songEditor" | "scheduleItemEditor" | "naming" | "confirm" | "import" | "scheduleDropdown" | "contextMenu" | "shortcuts"
    property var    modalProps: ({})       // dict of props passed to the modal (title, body, callbacks, etc.)
    property string settingsSection: "appearance"  // current section in SettingsDialog

    // Last theme export error, written by ExportThemeDialog when
    // ThemeService.exportTheme returns false. ThemesTab polls this on
    // modal close so the dialog itself doesn't need to know about the
    // tab's banner UI. Cleared by the tab after surfacing.
    property string lastThemeExportError: ""

    // True while a colour picker popover is open. Its own Escape closes it,
    // so the window-level Escape shortcuts (Main.qml, the theme editor)
    // stand down rather than also closing a dialog or deselecting a layer.
    property bool colorPopoverOpen: false

    // True while the text box right-click menu is open (TextBoxMenu). Same
    // rule as colorPopoverOpen: its own Escape closes it, the window-level
    // Escape shortcuts stand down.
    property bool textMenuOpen: false

    function openModal(name, props) {
        modalProps = props || {}
        activeModal = name
    }

    function closeModal() {
        activeModal = ""
        modalProps = {}
    }

    // The open dialog. ModalShell registers every dialog here on creation;
    // what the dialog can do is duck-typed off two optional functions:
    //
    //   requestClose() — a dialog holding unsaved edits defines it. Every
    //     way of dismissing a modal other than the dialog's own buttons
    //     (Escape, a backdrop click, the header X) goes through
    //     requestCloseModal(), so that dialog gets to ask before its edits
    //     go. The prompt has to live INSIDE the dialog: there is one modal
    //     slot, so opening the shared "confirm" modal would replace the
    //     editor and take the edits with it whichever button was pressed.
    //
    //   requestSave() — a dialog with a save concept defines it, and it must
    //     run the SAME function its Save button runs, validation included:
    //     that function closes the dialog on success and leaves it open
    //     (showing why) when it refuses. Used by the save-and-close double
    //     tap below.
    //
    // A QtObject-typed property nulls itself when the dialog is destroyed.
    property QtObject modalCloseOwner: null

    function requestCloseModal() {
        if (modalCloseOwner && typeof modalCloseOwner.requestClose === "function")
            modalCloseOwner.requestClose()
        else
            closeModal()
    }

    // ─── Live controls dock (beside open dialogs) ───────────────────────
    // A dialog covers the console, and every console shortcut is gated off
    // while one is open (consoleShortcutsActive), so without this the
    // operator has to abandon an edit to advance a slide. LiveControlsDock,
    // mounted in ModalLayer above the dialogs, drives the same live state
    // LivePanel does. Gated by SettingsService.liveControlsOverDialogs.
    //
    // Menus, the schedule dropdown, the command palette (it has its own Go
    // Live) and the small naming / confirm prompts are left out: they are
    // brief, and a panel arriving for a two-second prompt is noise.
    readonly property var liveDockExcludedModals:
        ["contextMenu", "scheduleDropdown", "globalSearch", "naming", "confirm"]

    readonly property bool liveDockShown:
        SettingsService.liveControlsOverDialogs
        && activeModal !== ""
        && liveDockExcludedModals.indexOf(activeModal) < 0

    // Session-only placement. Docked (the default) pins the panel to the
    // window's right edge and asks ModalShell to centre the dialog card in
    // the space left of it. Dragging the header floats it at x / y, which
    // stop reserving space. Collapsed folds either form to a thin tab.
    property bool   liveDockCollapsed: false
    property bool   liveDockFloating:  false
    property real   liveDockX: 0
    property real   liveDockY: 0
    property string liveDockTab: "live"          // "live" | "scripture"
    // The scripture switch's typed reference and translation pick, kept
    // across dialogs so reopening an editor finds the panel as it was left.
    // An empty translation follows the live passage, else the Scripture tab.
    property string liveDockScriptureQuery: ""
    property string liveDockTranslation:    ""

    readonly property int liveDockWidth:          300
    readonly property int liveDockCollapsedWidth: 32
    readonly property int liveDockMargin:         12

    // Width the docked panel adds beside the dialog card (panel plus the
    // gap between them). ModalShell shifts its card left by half of this so
    // card and panel sit centred as one pair, then publishes the card's
    // rect in modalCardRect for the panel to attach to. ModalShell drops
    // the reservation when the window is too narrow for the pair; the panel
    // then falls back to the window's right edge, over the dialog.
    readonly property int liveDockReservedWidth:
        (!liveDockShown || liveDockFloating) ? 0
            : (liveDockCollapsed ? liveDockCollapsedWidth : liveDockWidth)
              + liveDockMargin

    // The open dialog card's rect in ModalLayer coordinates while the
    // docked panel is attached to it, else empty.
    property rect modalCardRect: Qt.rect(0, 0, 0, 0)

    // Save through the dialog's own save path. A dialog with nothing to save
    // just closes, through requestCloseModal so a dirty prompt still applies.
    function saveAndCloseModal() {
        if (modalCloseOwner && typeof modalCloseOwner.requestSave === "function")
            modalCloseOwner.requestSave()
        else
            requestCloseModal()
    }

    // ─── Double-tap dialog gestures ─────────────────────────────────────
    // Two fast presses close the open dialog without the usual ceremony:
    //
    //   Escape, Escape         close WITHOUT saving. The first press is an
    //                          ordinary Escape (it closes a clean dialog or
    //                          raises the discard prompt, exactly as before),
    //                          the second one inside the window discards and
    //                          closes with no prompt.
    //   Ctrl+Enter, Ctrl+Enter save and close, via saveAndCloseModal(). One
    //                          Ctrl+Enter alone does nothing.
    //
    // Neither key types anything in a text field, which is why they were
    // picked: a double gesture on a typing key would fire mid-sentence. The
    // Shortcuts live in Main.qml with autoRepeat off, so a held key is one
    // press and never a double tap. Listed in ShortcutsDialog.
    readonly property int doubleTapMs: 400
    property double _modalEscapeAt: 0
    property double _modalSaveTapAt: 0

    // Escape while a modal is open.
    function modalEscape() {
        // A dialog mid-write (a Bible being added) sets closeLocked: even
        // the double tap, which otherwise closes without asking, waits.
        if (modalCloseOwner && modalCloseOwner.closeLocked === true) return
        const now = Date.now()
        const second = now - _modalEscapeAt <= doubleTapMs
        _modalEscapeAt = second ? 0 : now
        if (second) closeModal()
        else        requestCloseModal()
    }

    // True for the second press of a double Escape whose first press already
    // closed the dialog. The surface underneath (schedule deselect, theme
    // editor) checks this so the pair does not also act on it.
    function isTrailingEscape() {
        if (_modalEscapeAt === 0 || Date.now() - _modalEscapeAt > doubleTapMs) return false
        _modalEscapeAt = 0
        return true
    }

    // Ctrl+Enter while a dialog is open.
    function modalSaveTap() {
        const now = Date.now()
        if (now - _modalSaveTapAt <= doubleTapMs) {
            _modalSaveTapAt = 0
            saveAndCloseModal()
        } else {
            _modalSaveTapAt = now
        }
    }

    // True when a real dialog (a ModalShell form) is open, as opposed to the
    // command palette or a popover menu. Ctrl+Enter gates on this: the
    // palette already binds Ctrl+Enter to "go live".
    readonly property bool dialogOpen: activeModal !== ""
                                    && activeModal !== "globalSearch"
                                    && activeModal !== "contextMenu"
                                    && activeModal !== "scheduleDropdown"

    // ─── Keyboard shortcut reference (F1) ───────────────────────────────
    function toggleShortcutHelp() {
        if (activeModal === "shortcuts") closeModal()
        else if (activeModal === "")     openModal("shortcuts", {})
    }

    // Open a context menu anchored at a mouse position inside `originItem`.
    // Replaces the boilerplate every call site used to repeat:
    //
    //     const p = mapToItem(null, mouse.x, mouse.y)
    //     AppState.openModal("contextMenu", {
    //         anchorX: p.x, anchorY: p.y, menuWidth: 220, items: items })
    //
    // `opts` is optional and may carry: `menuWidth` (default 220),
    // `dx` / `dy` (offsets added to the mapped point — handy for menus
    // anchored relative to a button corner, e.g. dx: -220 to right-align).
    function openContextMenuAt(originItem, mouseX, mouseY, items, opts) {
        if (!originItem) return
        const o = opts || {}
        const p = originItem.mapToItem(null, mouseX, mouseY)
        openModal("contextMenu", {
            anchorX:   p.x + (o.dx || 0),
            anchorY:   p.y + (o.dy || 0),
            menuWidth: o.menuWidth || 220,
            items:     items
        })
    }

    // ─── Workspaces ─────────────────────────────────────────────────────
    // Workspaces are full-window UI surfaces that hide the normal operator
    // console behind them — bigger than a modal, suitable for canvas-based
    // editors (theme editor today; future song editor / video composer).
    // workspaceMode = "" means the operator console is shown.
    property string workspaceMode: ""           // "" | "themeEditor"
    property int    editorThemeId: -1           // -1 = new theme
    property string editorThemeKind: "song"     // used when creating a new theme
    // Opened from somewhere that shows the theme it is editing (the Messages
    // dialog's Look): a theme the editor creates, new or as a copy of a
    // built-in, takes over from the one that was on screen.
    property bool   editorUseOnScreen: false

    function openThemeEditor(themeId, themeKind, useOnScreen) {
        editorThemeId     = themeId !== undefined ? themeId : -1
        editorThemeKind   = themeKind || "song"
        editorUseOnScreen = useOnScreen === true
        workspaceMode     = "themeEditor"
    }

    function closeThemeEditor() {
        workspaceMode     = ""
        editorThemeId     = -1
        editorThemeKind   = "song"
        editorUseOnScreen = false
    }

    // ─── Color picker history ───────────────────────────────────────────
    // Recent swatches shown in the custom ColorPicker. Transient; clears
    // on quit. Cap at 8 to keep the swatches row tidy.
    property var recentColors: []

    function pushRecentColor(c) {
        if (!c) return
        const next = [c]
        for (let i = 0; i < recentColors.length && next.length < 8; ++i) {
            if (recentColors[i] !== c) next.push(recentColors[i])
        }
        recentColors = next
    }

    // ─── Per-tab search & group selection ───────────────────────────────
    // Stored as JS objects keyed by tabKey. Switching tabs and back
    // preserves where you were.
    property var searchText: ({
        "songs": "", "scripture": "", "strongs": "", "media": "",
        "presentations": "", "themes": ""
    })

    property var activeLibraryGroup: ({
        "songs":         "all-songs",
        "scripture":     "kjv",
        "strongs":       "greek",
        "media":         "all-media",
        "presentations": "all-presentations",
        "themes":        "all-themes"
    })

    // Seed the active scripture translation from the persisted operator default
    // (SettingsService.defaultScriptureVersion). The literal "kjv" above is the
    // first-run fallback; this overrides it with the saved choice on startup —
    // but only when that translation is actually installed, so a default left
    // pointing at a since-removed version never strands the scripture tab on an
    // empty corpus. Mid-session sidebar switches stay independent: they write
    // activeLibraryGroup directly without touching the saved default. Live
    // re-application when the operator picks a new default is driven from the
    // Settings dropdown (a QtObject can't host a Connections child here).
    Component.onCompleted: {
        const want = (SettingsService.defaultScriptureVersion || "").toLowerCase()
        if (want.length === 0) return
        const trs = BibleService.translations()
        for (let i = 0; i < trs.length; ++i) {
            if (String(trs[i].code).toLowerCase() === want) {
                setLibraryGroup("scripture", want)
                return
            }
        }
    }

    // Per-tab fluid-focus index — the row the operator is currently navigating
    // inside the library list (independent of selection). Arrow keys move it
    // without leaving the search input. -1 means no row is focused.
    property var libraryFluidIndex: ({
        "songs":         -1,
        "scripture":     -1,
        "strongs":       -1,
        "media":         -1,
        "presentations": -1,
        "themes":        -1
    })

    // Per-tab multi-selection — additional row indices beyond the fluid anchor
    // that are also "selected" for batch actions (push live, add to schedule).
    // Empty array = no multi-selection; the fluid anchor alone is the implicit
    // single selection. Always sorted ascending. Read alongside libraryFluidIndex,
    // not as a replacement — tabs decide their own merge policy. Today only
    // ScriptureTab consumes it (shift+click for ranges, ctrl/cmd+click for
    // individual extras), but the slot is per-tab so other library tabs can
    // opt in later without a schema bump.
    property var librarySelectedIndices: ({
        "songs":     [],
        "scripture": [],
        "strongs":   [],
        "media":     [],
        "themes":    []
    })

    // Search-mode keyed per tab. Songs supports title/lyrics/author (filter
    // mode — drives the input placeholder + filter logic). Scripture supports
    // reference/search. Media supports title/search (in-row filter today).
    //
    // Songs' sort mode is intentionally split into librarySortMode (below).
    // Previously the gear-menu sort items hijacked librarySearchMode which
    // also changed the input placeholder — picking "Sort by Newest" from the
    // gear made the placeholder read "Filter newest songs…", which surprised
    // operators who just wanted to sort. Two slots → two intents, no collision.
    property var librarySearchMode: ({
        "songs":     "all",
        "scripture": "reference",
        "media":     "title"
    })

    // Per-mode remembered input for tabs that flip between distinct search
    // modes (today: scripture's reference ↔ search). Operators commonly want
    // to compare a filter result ("Gen 1:1") against an FTS hit ("For God")
    // and toggle back and forth; clearing on every flip throws away that
    // context. setLibrarySearchModeWithMemory stashes the current text under
    // the *previous* mode and rehydrates the input from the new mode's slot.
    //
    // Songs' mode flip (title/lyrics/author) does NOT route through here —
    // its input is shared across modes (changing mode just changes what the
    // text filters against), so there's nothing to remember separately.
    property var searchTextByMode: ({
        "scripture": { "reference": "", "search": "" }
    })

    // Sort-mode keyed per tab. "none" preserves natural ordering (title for
    // songs); other modes drive ORDER BY on the filtered list inside the tab.
    // Songs supports: "none" | "recent" (updated_at DESC) | "oldest"
    // (created_at ASC) | "newest" (created_at DESC).
    property var librarySortMode: ({
        "songs": "none",
        // Decks default to most-recently-edited, which is what the service
        // already returns. On a Sunday morning the deck the operator wants is
        // the one somebody was editing on Saturday night, not the one whose
        // title happens to sort first.
        "presentations": "recent"
    })

    function setSearch(tabKey, text) {
        // Mutating a property var means reassigning the whole object so QML
        // emits the change signal. (Direct key mutation doesn't fire bindings.)
        let copy = Object.assign({}, searchText)
        copy[tabKey] = text
        searchText = copy
    }

    function setLibraryGroup(tabKey, group) {
        let copy = Object.assign({}, activeLibraryGroup)
        copy[tabKey] = group
        activeLibraryGroup = copy
    }

    // A translation the operator removed (Settings > Scripture): the
    // Scripture tab, the live dock and the default version move to the first
    // one left rather than pointing at nothing, and this profile forgets it
    // in its order and hidden list, so adding the same code again starts
    // fresh. translations() reads the library itself, so it is already
    // without the removed one even if BibleService hears of it after this.
    readonly property Connections _removedTranslationWatch: Connections {
        target: BibleImporter
        // A Bible added under a code this profile once hid or placed starts
        // at the end and shown, as the import dialog says.
        function onCompleted(request, code, verses) {
            const up = String(code).toUpperCase()
            const notIt = function(c) { return String(c).toUpperCase() !== up }
            if (!SettingsService.hiddenTranslations.every(notIt))
                SettingsService.hiddenTranslations = SettingsService.hiddenTranslations.filter(notIt)
            if (!SettingsService.translationOrder.every(notIt))
                SettingsService.translationOrder = SettingsService.translationOrder.filter(notIt)
        }
        // A replaced Bible's code keeps its place in this profile's lists,
        // and the old copy starts at the end and hidden. Switching back swaps
        // what the two codes hold, so the same goes for the copy stepping
        // aside.
        function _hideOldCopy(retiredCode) {
            const up = String(retiredCode).toUpperCase()
            const notIt = function(c) { return String(c).toUpperCase() !== up }
            if (!SettingsService.translationOrder.every(notIt))
                SettingsService.translationOrder = SettingsService.translationOrder.filter(notIt)
            if (SettingsService.hiddenTranslations.every(notIt))
                SettingsService.hiddenTranslations = SettingsService.hiddenTranslations.concat([up])
        }
        function onReplaced(request, code, retiredCode, verses) { _hideOldCopy(retiredCode) }
        function onSwitchedBack(request, code, retiredCode) { _hideOldCopy(retiredCode) }
        function onRemoved(request, code) {
            const up = String(code).toUpperCase()
            const notIt = function(c) { return String(c).toUpperCase() !== up }
            if (!SettingsService.hiddenTranslations.every(notIt))
                SettingsService.hiddenTranslations = SettingsService.hiddenTranslations.filter(notIt)
            if (!SettingsService.translationOrder.every(notIt))
                SettingsService.translationOrder = SettingsService.translationOrder.filter(notIt)
            if (state.liveDockTranslation.toUpperCase() === up) state.liveDockTranslation = ""
            const left = BibleService.translations()
            if (left.length === 0) return
            const first = String(left[0].code)
            if (String(SettingsService.defaultScriptureVersion).toUpperCase() === up)
                SettingsService.defaultScriptureVersion = first
            if (String(state.activeLibraryGroup["scripture"] || "").toUpperCase() === up)
                state.setLibraryGroup("scripture", first.toLowerCase())
        }
    }

    function setLibraryFluid(tabKey, idx) {
        let copy = Object.assign({}, libraryFluidIndex)
        copy[tabKey] = idx
        libraryFluidIndex = copy
    }

    function setLibrarySelected(tabKey, indicesArray) {
        let copy = Object.assign({}, librarySelectedIndices)
        // Defensive copy + sort so callers can pass any iterable. Dedup via
        // Set: shift+click ranges can overlap a prior ctrl+click and we don't
        // want duplicate index entries to confuse downstream consumers.
        const sorted = Array.from(new Set(indicesArray || []))
                        .filter(function(i) { return Number.isInteger(i) && i >= 0 })
                        .sort(function(a, b) { return a - b })
        copy[tabKey] = sorted
        librarySelectedIndices = copy
    }

    function clearLibrarySelected(tabKey) {
        if ((librarySelectedIndices[tabKey] || []).length === 0) return
        setLibrarySelected(tabKey, [])
    }

    function setLibrarySearchMode(tabKey, mode) {
        let copy = Object.assign({}, librarySearchMode)
        copy[tabKey] = mode
        librarySearchMode = copy
    }

    // Memory-aware mode flip. Stashes the current input under the outgoing
    // mode's slot, then writes the incoming mode's remembered text BEFORE
    // flipping the mode so binding cascades observe a consistent (text, mode)
    // pair — most importantly TabSearchBar.onIsControlledModeChanged, which
    // hydrates segmented state from searchText when it fires.
    // `nextText`, when given, replaces what the next mode remembered (a
    // scripture search hit opening its chapter in reference mode).
    function setLibrarySearchModeWithMemory(tabKey, nextMode, nextText) {
        const prevMode = librarySearchMode[tabKey]
        if (prevMode === nextMode) return

        let byMode = Object.assign({}, searchTextByMode)
        let tabMem = Object.assign({}, byMode[tabKey] || {})
        tabMem[prevMode] = searchText[tabKey] || ""
        byMode[tabKey]   = tabMem
        searchTextByMode = byMode

        setSearch(tabKey, nextText !== undefined ? nextText : (tabMem[nextMode] || ""))
        setLibrarySearchMode(tabKey, nextMode)
    }

    function setLibrarySortMode(tabKey, mode) {
        let copy = Object.assign({}, librarySortMode)
        copy[tabKey] = mode
        librarySortMode = copy
    }

    // ─── Scripture reference-input sub-mode ─────────────────────────────
    // Two ways to enter "Genesis 1:1" in scripture/reference mode:
    //   "crater"     ─ free text + autocomplete on space + "Interpreted: …"
    //                  hint below the input. Closer to a search box.
    //   "controlled" ─ segmented stage editor: book → chapter → verse, each
    //                  segment auto-selected so the next keystroke replaces
    //                  it. Tab/Space advances; Backspace at stage start
    //                  retreats; click a segment to select it.
    //
    // Default "crater" because the gentle learning curve fits a first-launch
    // operator. Power users can flip via the scripture gear menu. Persisted
    // through SettingsService so the choice survives a restart.
    readonly property string scriptureInputMode: SettingsService.scriptureInputMode   // "crater" | "controlled"

    function setScriptureInputMode(mode) {
        if (mode !== "crater" && mode !== "controlled") return
        SettingsService.scriptureInputMode = mode
    }

    // FTS search scope: when false (default) scripture search is scoped to the
    // active translation; when true it searches across every imported
    // translation at once (each hit carries its own translation chip).
    // Session-only, flipped from the scripture gear menu.
    property bool scriptureSearchAllTranslations: false

    function setScriptureSearchAllTranslations(on) {
        scriptureSearchAllTranslations = !!on
    }

    // ── Recent searches (per tab, session-only) ─────────────────────────────
    // A short most-recent-first history of committed queries per library tab,
    // surfaced as suggestions when the search box is focused and empty. Not
    // persisted; a SettingsService slot can back it later. Capped so the
    // suggestion row stays compact.
    property var recentSearches: ({
        "songs": [], "scripture": [], "strongs": [], "media": []
    })

    readonly property int recentSearchLimit: 8

    function recentSearchesFor(tabKey) {
        return recentSearches[tabKey] || []
    }

    function pushRecentSearch(tabKey, text) {
        var t = (text || "").trim()
        if (t.length < 3) return
        var cur = recentSearches[tabKey] || []
        // De-dupe case-insensitively, newest first.
        var next = [t]
        var tl = t.toLowerCase()
        for (var i = 0; i < cur.length && next.length < recentSearchLimit; i++) {
            if (cur[i].toLowerCase() !== tl) next.push(cur[i])
        }
        var copy = {}
        for (var k in recentSearches) copy[k] = recentSearches[k]
        copy[tabKey] = next
        recentSearches = copy
    }

    function clearRecentSearches(tabKey) {
        var copy = {}
        for (var k in recentSearches) copy[k] = recentSearches[k]
        copy[tabKey] = []
        recentSearches = copy
    }

    // Last view mode the song editor was in. Re-opened editors should
    // land in the operator's last choice rather than always defaulting to
    // structured — a raw-mode user shouldn't have to flip the toggle on
    // every song. Session-only; a SettingsService-backed persistent slot
    // can replace this later without touching the editor wiring.
    property string songEditorViewMode: "structured"   // "structured" | "raw"

    function setSongEditorViewMode(mode) {
        if (mode !== "structured" && mode !== "raw") return
        songEditorViewMode = mode
    }

    // ─── Media tab view state (transient UI choices only) ───────────────
    // The media library itself lives in crater::MediaService (see
    // ARCHITECTURE.md §1/§4/§9: file-backed data belongs in crater-core,
    // not QML). The projection's logo-background path lives in
    // ProjectionService (it's persisted user data). What stays here is
    // genuinely transient UI state — current view mode, grid density,
    // sort preferences, batch selection — exactly the kind §9 calls out
    // for QML/AppState ownership. These reset to defaults on app launch.
    //
    // When SettingsService lands these will move to it for persistence,
    // but they don't belong in MediaService either — a service should not
    // know whether the operator prefers grid view vs list view.
    property string mediaViewMode:   "grid"     // "grid" | "list"
    property int    mediaGridColumns: 6         // 4 / 6 / 8 / 10 / 12
    property string mediaSortField:  "name"     // "name" | "date" | "size" | "type"
    property string mediaSortOrder:  "asc"      // "asc" | "desc"
    property string mediaTypeFilter: "all"      // "all" | "image" | "video" | "pdf"

    // ─── Library multi-selection (songs / media / presentations / themes) ─
    // The rows the operator has checked, per tab, keyed by item ID rather
    // than row index so a selection survives re-sorting or narrowing the
    // list. Distinct from libraryFluidIndex: the fluid row is the single
    // "current" item that drives Preview, these are the extra rows bulk
    // actions apply to. The LibrarySelection helper each tab instantiates
    // owns the click semantics and prunes ids that leave the library.
    //
    // Scripture is deliberately not in this list: its multi-select builds
    // verse ranges, which are positional, and lives in
    // librarySelectedIndices above.
    readonly property var multiSelectTabs: ["songs", "media", "presentations", "themes"]

    property var librarySelection: ({
        "songs": [], "media": [], "presentations": [], "themes": []
    })
    // Shift+click pivot per tab: the id of the last row clicked without
    // Shift. Kept apart from the selection so a range can be re-drawn from
    // the same pivot.
    property var librarySelectionAnchor: ({})

    function setLibrarySelection(tabKey, ids) {
        let seen = {}
        let out = []
        const src = ids || []
        for (let i = 0; i < src.length; i++) {
            const k = String(src[i])
            if (seen[k]) continue
            seen[k] = true
            out.push(src[i])
        }
        let copy = Object.assign({}, librarySelection)
        copy[tabKey] = out
        librarySelection = copy
    }

    // Select mode per tab: the Select toggle in the tab's top bar. Row
    // checkboxes only show while it is on (or something is already checked
    // through Ctrl / Shift+click), and a plain click then ticks the row
    // instead of moving Preview. Turning it off drops the ticks.
    property var librarySelectMode: ({})

    function setLibrarySelectMode(tabKey, on) {
        if (!!librarySelectMode[tabKey] === !!on) return
        let copy = Object.assign({}, librarySelectMode)
        copy[tabKey] = !!on
        librarySelectMode = copy
        if (!on) clearLibrarySelection(tabKey)
    }

    function clearLibrarySelection(tabKey) {
        if ((librarySelection[tabKey] || []).length === 0) return
        setLibrarySelection(tabKey, [])
    }

    function setLibrarySelectionAnchor(tabKey, id) {
        if (librarySelectionAnchor[tabKey] === id) return
        let copy = Object.assign({}, librarySelectionAnchor)
        copy[tabKey] = id
        librarySelectionAnchor = copy
    }

    // Ctrl+A. Window-level (Main.qml) when no text field holds the keyboard,
    // and from TabSearchBar when the schedule was last worked in. Routes by the panel that
    // owns keyboard focus: the schedule selects every row itself, a library
    // tab gets librarySelectAll() because only the tab knows what is
    // currently visible. Returns false when nothing took it.
    signal librarySelectAll()
    // Ctrl+A in the Songs tab selects the search text, never the songs.
    // Typing there is forwarded into the search box while the keyboard can
    // still sit on the list, so the operator reads Ctrl+A as "select what I
    // typed"; ticking the whole library instead left the next Delete or
    // drag acting on every song. Rows are still ticked by click or the
    // select toggle.
    signal searchSelectAll()

    function requestSelectAll() {
        if (activeFocusPanel === "schedule") {
            selectAllSchedule()
            return true
        }
        if (activeFocusPanel !== "library") return false
        if (tabKeys[activeTab] === "songs") {
            searchSelectAll()
            return true
        }
        if (multiSelectTabs.indexOf(tabKeys[activeTab]) < 0) return false
        librarySelectAll()
        return true
    }

    // Escape, first stage: drop the active library tab's checked rows.
    // Returns false when there was nothing to clear, so the caller can fall
    // through to its older meaning (deselecting the schedule row).
    // Escape with library focus: drop the ticks first, then leave select
    // mode on the next press.
    function clearActiveLibrarySelection() {
        if (activeFocusPanel !== "library") return false
        const key = tabKeys[activeTab]
        if ((librarySelection[key] || []).length > 0) {
            clearLibrarySelection(key)
            return true
        }
        if (librarySelectMode[key]) {
            setLibrarySelectMode(key, false)
            return true
        }
        return false
    }

    // Sidebar group + media type filter move together: clicking "Images" in
    // the sidebar should both highlight the row (activeLibraryGroup) AND
    // narrow the grid to images (mediaTypeFilter). Wrapping both writes in
    // one function keeps the two slots from drifting out of sync.
    //
    // The "favorites" group does NOT touch mediaTypeFilter — favorites can
    // be a mix of images and videos, and the favorites filter is applied
    // separately inside MediaTab.filteredMedia.
    function setMediaGroup(groupId) {
        setLibraryGroup("media", groupId)
        mediaTypeFilter =
            groupId === "images" ? "image" :
            groupId === "videos" ? "video" :
            groupId === "pdfs"   ? "pdf"   :
                                   "all"
    }

    // ─── Library keyboard events ────────────────────────────────────────
    // The per-tab search input (TabSearchBar) lives in the sidebar but
    // keyboard navigation (arrow keys / Enter) should drive the active tab's
    // library list. We bridge the two via signals on this singleton: the
    // search input emits them; the active tab listens and reacts.
    //
    // Each tab guards its handler with `tabKeys[activeTab] === tabKey` so
    // background-loaded tabs ignore navigation meant for the foreground one.
    // `extend` carries the Shift modifier through to the tab. Tabs with a
    // multi-selection model (ScriptureTab today) grow the set from the
    // anchor instead of moving it, so an operator can build a combined
    // passage from the keyboard the way Shift+click already does with the
    // mouse. Tabs without one ignore the argument and keep single-row
    // navigation — a QML signal handler is free to omit trailing params.
    signal libraryNavigateUp(bool extend)
    signal libraryNavigateDown(bool extend)
    signal libraryNavigateLeft()
    signal libraryNavigateRight()
    signal libraryActivate()
    // Ctrl+T → "stage this": add the active library tab's currently fluid-
    // focused item to the schedule. Per-tab handlers (ScriptureTab, SongsTab,
    // MediaTab) gate themselves with `tabKeys[activeTab] === tabKey`. Tabs
    // without schedule semantics (Strongs, Themes) simply ignore the signal.
    signal libraryAddToSchedule()

    // ─── Preview / Live page navigation ─────────────────────────────────
    // Emitted by Main.qml's Up/Down shortcuts when activeFocusPanel is
    // "preview" or "live". The respective panel owns the clamp logic
    // because the page count is filtered locally (empty-content pages
    // are stripped out before display) and only the panel knows the
    // visible length.
    signal previewNavigateUp()
    signal previewNavigateDown()
    signal liveNavigateUp()
    signal liveNavigateDown()

    // Home / End / Page Up / Page Down in the same two panels. `where` is
    // "first", "last", "nextChorus" or "prevChorus". Like the arrows, each
    // panel resolves it against its own visible page list (pageJumpTarget).
    signal previewJump(string where)
    signal liveJump(string where)

    // Sends a jump to whichever of Preview / Live holds focus. False when
    // neither does, or that pane has nothing to page through, so the caller
    // (the search box) can give the key to its caret instead.
    function routePageJump(where) {
        if (activeFocusPanel === "live") {
            if (livePages.length === 0) return false
            liveJump(where)
            return true
        }
        if (activeFocusPanel === "preview") {
            const item = libraryPreviewItem !== null ? libraryPreviewItem
                       : (selectedScheduleIndex >= 0
                          && selectedScheduleIndex < ScheduleService.currentItems.length
                              ? ScheduleService.currentItems[selectedScheduleIndex] : null)
            if (!item || ((!item.pages || item.pages.length === 0) && !(item.pageCount > 0)))
                return false
            previewJump(where)
            return true
        }
        return false
    }

    // The page a jump lands on, or -1 when there is nowhere to go (no
    // pages, or no chorus further on in that direction).
    function pageJumpTarget(pages, from, where) {
        const n = pages ? pages.length : 0
        if (n === 0) return -1
        if (where === "first") return 0
        if (where === "last")  return n - 1
        const step = where === "nextChorus" ? 1 : -1
        for (let i = from + step; i >= 0 && i < n; i += step)
            if (isChorusLabel(pages[i] ? pages[i].label : "")) return i
        return -1
    }

    // A song page counts as a chorus when its section label starts with
    // "chorus" or "refrain", or is a "Tag" section (the operator's own
    // labels; core's inferKindFromLabel reads them much the same way).
    // "Pre-chorus" and "Tagline" do not count.
    function isChorusLabel(label) {
        const l = String(label || "").trim().toLowerCase()
        return l.startsWith("chorus") || l.startsWith("refrain") || l === "tag" || l.startsWith("tag ")
    }

    // ── Live scrub (Ctrl+Arrow) ─────────────────────────────────────────
    // Plain Up/Down in the Live pane is a control gesture: every press goes
    // straight to the projector. That's right for advancing a song mid-verse
    // and wrong for "where do I want to be next?" — the operator can't look
    // ahead without the congregation seeing them do it.
    //
    // Ctrl+Arrow walks a highlight through the live item's pages while the
    // chord is held, touching nothing on the projector; releasing Ctrl sends
    // the highlighted page. So the whole hunt costs the audience one cut
    // instead of one per keypress.
    //
    // -1 means "not scrubbing", which is also what makes a bare Ctrl tap a
    // no-op: the release handler finds nothing staged and returns. LivePanel
    // owns the clamping for the same reason it owns liveNavigate's — only it
    // knows how many pages survived the empty-content filter.
    property int liveScrubIndex: -1
    signal liveScrubUp()
    signal liveScrubDown()
    signal liveScrubCommit()
    // Enter on a preview card → push to live. Same call path as the
    // existing preview-card double-click (goLive(false), no projector
    // raise). PreviewPanel owns the handler so it can read its own
    // previewSubIndex / selectedItem at activation time.
    signal previewActivate()

    // ─── Active focus panel ─────────────────────────────────────────────
    // Names which UI surface currently "owns" keyboard navigation. The
    // window-level Up/Down/Delete shortcuts in Main.qml read this to decide
    // whether to route to the schedule list or the library list — so an
    // operator browsing scripture verses isn't moving the schedule selection
    // every time they press an arrow.
    //
    // Default "library" because TabSearchBar auto-focuses its input on tab
    // change (Component.onCompleted + onActiveTabChanged). Panel-level focus
    // handlers update it: search-input focus → "library", schedule row click
    // → "schedule". Future panels (preview, live) will claim it the same way.
    //
    // Analogous to electron's FocusContext.currentPanel().
    property string activeFocusPanel: "library"   // "library" | "schedule" | "preview" | "live"

    // True when the operator console itself owns the keyboard: no modal
    // over it, no full-screen workspace in front of it.
    //
    // Every window-level Shortcut in Main.qml gates on this. Qt resolves a
    // sequence across ALL enabled Shortcuts in the window, and when two
    // match it fires activatedAmbiguously() on both rather than activated()
    // on either — so an ungated console shortcut does not merely run at a
    // bad moment, it silently kills the dialog's binding for the same keys.
    // That is what happened to Ctrl+S (console "save schedule" against the
    // song editor's and the theme editor's own saves) and to Up / Down
    // (console page navigation against the theme editor's node nudge).
    readonly property bool consoleShortcutsActive:
        activeModal === "" && workspaceMode === ""

    // Shortcut text the way the operator's keyboard spells it. Labels in
    // app/qml are written once, PC style ("Ctrl+Shift+S"), because that is
    // also how the Shortcut {} blocks spell them. On macOS Qt binds "Ctrl"
    // to Command, so the label has to say ⌘ or it names a key that does
    // something else. Modifiers come out in Apple's order (⌃⌥⇧⌘) with no
    // separators: "Ctrl+Shift+S" -> "⇧⌘S". Two exceptions follow the
    // bindings: Ctrl+Tab is bound to the physical Control key on macOS
    // (⌘Tab is the app switcher), so it reads ⌃Tab; and a bare "Ctrl" in a
    // sentence ("release Ctrl") becomes ⌘. Elsewhere the text is returned
    // unchanged.
    function keyText(s) {
        if (Qt.platform.os !== "osx" || !s) return s
        // The delete chip: Main.qml and the theme editor bind Backspace
        // there, which is the key a Mac keyboard labels "delete".
        if (s === "Del") return "⌫"
        return String(s)
            .replace(/((?:Ctrl|Shift|Alt|Meta)\+)+(Tab|Click|click|drag|.)/g,
                     function(all, _last, key) {
                const mods = all.slice(0, all.length - key.length)
                const has = function(m) { return mods.indexOf(m + "+") >= 0 }
                const ctrlIsControl = key === "Tab"
                let out = ""
                if (has("Meta") || (ctrlIsControl && has("Ctrl"))) out += "⌃"
                if (has("Alt"))   out += "⌥"
                if (has("Shift")) out += "⇧"
                if (has("Ctrl") && !ctrlIsControl) out += "⌘"
                // "⌘-click" reads as a gesture, "⌘Click" as a key named Click.
                if (key === "Click" || key === "click" || key === "drag")
                    return out + "-" + key.toLowerCase()
                return out + key
            })
            .replace(/\bCtrl\b/g, "⌘")
    }


    function setActiveFocus(panel) {
        if (!panel || panel === activeFocusPanel) return
        activeFocusPanel = panel
    }

    // ─── Cross-panel sync signals ───────────────────────────────────────
    // Schedule → Scripture: clicking a scripture row in the working schedule
    // should auto-scroll the scripture picker to that verse, switching
    // translation if needed. Emitted by SchedulePanel; consumed by ScriptureTab.
    // verse is `var` because the underlying field can be a number ("3") or a
    // string ("1-2", "2a") — see ScriptureTab.verseMatches().
    signal syncScriptureFromSchedule(string book, int chapter, var verse, string translation)

    // Schedule → Songs: clicking a song row in the schedule should scroll the
    // songs library to that song so the operator sees what they're editing.
    // Emitted by SchedulePanel when the clicked item.kind === "song"; consumed
    // by SongsTab. var (not qint64) so the signal handler gets the raw value
    // regardless of whether the schedule item carries it as int or string.
    signal syncSongFromSchedule(var songId)

    // A song was created (song editor or Duplicate). SongsTab moves the
    // highlight onto it, since the new row can sort anywhere in the list.
    signal songCreated(var songId)

    // Translation dblclick → push live: double-clicking a translation row in
    // the sidebar should push the currently focused verse Live in the new
    // translation. LibrarySidebar emits, ScriptureTab handles (only it knows
    // which verse the operator is focused on).
    signal requestPushLiveInTranslation(string translationCode)

    // Emitted right after a row is appended to the working schedule, carrying
    // the new row's index. SchedulePanel listens and scrolls it into view.
    //
    // It exists because the panel cannot tell an append apart from any other
    // change on its own, and a row appended to a long schedule lands out of
    // sight. Watching for "the count went up" would also fire on loading a
    // saved schedule, which should open at the top, hence an explicit signal
    // rather than a heuristic. ScheduleService::addItem always appends, so
    // the index is the new last row, except after a library drop, which
    // sends the row it inserted (dropLibraryDragAt).
    signal scheduleItemAppended(int index)

    // Convenience for the "Add to Schedule" right-click action — adds the
    // item AND selects it so the operator gets immediate visual feedback.
    // Returns the row the item landed in, or -1 when nothing was added.
    //
    // While a "Change passage" is pending (passageRepickId), a scripture
    // item replaces that row instead of appending. The row keeps its id,
    // theme and any name the operator gave it.
    function addItemToSchedule(item) {
        if (!item) return -1
        if (passageRepickActive && item.kind === "scripture") {
            const at = _passageRepickIndex()
            cancelPassageRepick()
            if (at >= 0) {
                const old = ScheduleService.currentItems[at]
                const next = Object.assign({}, item)
                next.id = old.id
                if (old.themeId) next.themeId = old.themeId
                if (old.backgroundMediaId) next.backgroundMediaId = old.backgroundMediaId
                delete next.liveBackgroundId
                if (old.titleOverride) {
                    next.title = old.title
                    next.titleOverride = true
                }
                ScheduleService.replaceItem(at, next)
                selectScheduleItem(at)
                return at
            }
        }
        // A pick whose row has gone (deleted, schedule cleared) is dropped,
        // so a later Add to Schedule appends as normal.
        if (passageRepickId && !passageRepickActive) cancelPassageRepick()
        // A Preview mirror of the live item carries the background it went
        // out with; that is a fact about that go-live, not part of the item.
        if (item.liveBackgroundId !== undefined) {
            item = Object.assign({}, item)
            delete item.liveBackgroundId
        }
        ScheduleService.addItem(item)
        // selectScheduleItem keeps the multi-set in sync with the primary
        // index and clears any active library-preview override.
        selectScheduleItem(ScheduleService.currentItems.length - 1)
        scheduleItemAppended(ScheduleService.currentItems.length - 1)
        return ScheduleService.currentItems.length - 1
    }

    // ─── Library drag to the schedule ────────────────────────────────────
    // Double-click then drag on a library row (ScheduleDragSource) carries
    // it to the schedule. The row's MouseArea keeps the mouse for the whole
    // drag and reports the pointer here in window coordinates. Main shows a
    // label under the pointer, and SchedulePanel shows where the item would
    // land and calls dropLibraryDragAt on release.
    property bool   libraryDragActive: false
    property string libraryDragLabel: ""
    property real   libraryDragX: 0
    property real   libraryDragY: 0
    property var    _libraryDragAdd: null

    signal libraryDragReleased()

    function beginLibraryDrag(label, add) {
        _libraryDragAdd = add
        libraryDragLabel = label
        libraryDragActive = true
    }
    function moveLibraryDrag(x, y) {
        libraryDragX = x
        libraryDragY = y
    }
    function endLibraryDrag(x, y) {
        moveLibraryDrag(x, y)
        libraryDragReleased()
        cancelLibraryDrag()
    }
    function cancelLibraryDrag() {
        libraryDragActive = false
        libraryDragLabel = ""
        _libraryDragAdd = null
    }

    // Adds the dragged item through its tab's own Add to Schedule, so it is
    // built, selected and (during a Change passage) replaced exactly as the
    // menu action would, then moves the rows that added to `index`.
    function dropLibraryDragAt(index) {
        const add = _libraryDragAdd
        if (typeof add !== "function") return
        const before = ScheduleService.currentItems.length
        add()
        const after = ScheduleService.currentItems.length
        // Nothing appended (no item, or a Change passage replaced its row),
        // or dropped below the last row, where the append already put it.
        if (after <= before || index >= before) return
        let order = []
        for (let k = 0; k < index; k++) order.push(k)
        for (let k = before; k < after; k++) order.push(k)
        for (let k = index; k < before; k++) order.push(k)
        applyScheduleOrder(order)
        // The append scrolled to the bottom. Bring the dropped row back.
        scheduleItemAppended(index + after - before - 1)
    }

    // ─── Global search (command palette, Ctrl+K) ─────────────────────────
    // A cross-library search overlay. Driven through the modal stack
    // (activeModal === "globalSearch") so Escape-to-close and the ModalLayer
    // z-order come for free. The query lives here rather than inside the
    // overlay so it survives close/re-open within a session ("remember last
    // query"); it is deliberately session-only, never persisted.
    property string globalSearchQuery: ""

    function openGlobalSearch() {
        // Don't stack the palette on top of another modal (settings, editor):
        // the Ctrl+K shortcut is already gated on activeModal === "", but keep
        // the guard so programmatic callers can't wedge the modal stack.
        if (activeModal !== "" && activeModal !== "globalSearch") return
        openModal("globalSearch", {})
    }

    function closeGlobalSearch() {
        if (activeModal === "globalSearch") closeModal()
    }

    // Resolve a library tabKey to its live tab index. tabKeys shifts when the
    // Strong's tab is hidden, so an index can't be hard-coded. Returns -1 when
    // the tab isn't currently present (e.g. a Strong's hit while the tab is
    // off — the caller falls back to a no-op reveal).
    function tabIndexFor(tabKey) {
        const keys = tabKeys
        for (let i = 0; i < keys.length; i++)
            if (keys[i] === tabKey) return i
        return -1
    }

    // Reveal a global-search result in its own library tab: switch tabs, then
    // surface the item — jump the scripture / song lists via the existing
    // schedule-sync signals, or seed the filter-based tabs' search box so the
    // list narrows to the hit. Closes the palette so focus lands in the tab.
    //
    // `result` is the overlay's row shape:
    //   { type, title, item, scriptureRef?, songId?, revealQuery? }
    // where `type` is both the SettingsService action key AND the library
    // tabKey (the two vocabularies share the same strings).
    function revealResult(result) {
        if (!result) return
        closeGlobalSearch()
        const idx = tabIndexFor(result.type)
        if (idx >= 0) setActiveTab(idx)
        if (result.type === "scripture" && result.scriptureRef) {
            const r = result.scriptureRef
            setLibraryGroup("scripture", String(r.translationCode || "").toLowerCase())
            syncScriptureFromSchedule(r.book, r.chapter, r.verse, r.translationCode || "")
        } else if (result.type === "songs" && result.songId) {
            syncSongFromSchedule(result.songId)
        } else if (result.revealQuery !== undefined) {
            setSearch(result.type, result.revealQuery)
        }
    }

    // Fire a global-search result's action. With no override, the per-type
    // primary from SettingsService.globalSearchActions applies (what Enter /
    // row-click does); the row's secondary buttons pass an explicit override
    // ("preview" | "reveal" | "golive" | "schedule").
    function runGlobalSearchAction(result, actionOverride) {
        if (!result) return
        let action = actionOverride || ""
        if (action === "") {
            const map = SettingsService.globalSearchActions || ({})
            action = map[result.type] || "reveal"
        }
        // Themes carry no projectable content — preview / golive have nothing
        // to stage, so they collapse to reveal.
        if (result.type === "themes" && (action === "preview" || action === "golive"))
            action = "reveal"

        if (action === "reveal") { revealResult(result); return }

        // The projectable actions need the built canonical schedule-item. If a
        // row somehow lacks one, fall back to revealing it rather than no-op.
        const item = result.item
        if (!item) { revealResult(result); return }

        if (action === "golive") {
            closeGlobalSearch()
            pushLibraryLive(item, result.page || 0)
        } else if (action === "schedule") {
            // Keep the palette open so the operator can queue several items in
            // a row without re-opening it each time.
            addItemToSchedule(item)
        } else { // "preview"
            // Songs & scriptures aren't just staged — they're also revealed and
            // highlighted in their own library tab, so the palette hit behaves
            // like "take me to this item": the row lights up in Songs/Scripture
            // AND the slide lands in Preview.
            if (result.type === "songs") {
                revealResult(result)                       // switch tab + highlight the song row (closes palette)
                pushLibraryPreview(item, result.page || 0) // stage, jumped to the matched / selected lyric section
                setActiveFocus("preview")                  // so that section's card shows the full active highlight
            } else if (result.type === "scripture") {
                // revealResult already stages the verse to Preview (via the
                // Scripture tab's pushPreviewFor) AND highlights its row, with
                // the tab's richer item (carries copyText for the copy button).
                revealResult(result)
            } else {
                closeGlobalSearch()
                pushLibraryPreview(item, result.page || 0)
            }
        }
    }
}
