// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2024-2026 Eyetu Kingsley. Part of Crater, see LICENSE and NOTICE.

import QtQuick

// Window-level overlay for all modal UI: dialogs and popover menus.
//
// Each modal type gets its own Loader. The Loader's `active` is driven by
// AppState.activeModal, so when nothing's open all 8 Loaders are inactive
// and the layer holds only an invisible Item — zero overdraw, zero memory.
//
// When a Loader becomes active, it instantiates its component on demand.
// Closing the modal sets activeModal to "", which deactivates the Loader
// and frees the component. No leaks across open/close cycles.
Item {
    id: root

    // ── Settings ────────────────────────────────────────────────────────
    Loader {
        anchors.fill: parent
        active: AppState.activeModal === "settings"
        sourceComponent: SettingsDialog { }
    }

    // ── Update available (Main.qml opens it; see UpdatePromptDialog) ────
    Loader {
        anchors.fill: parent
        active: AppState.activeModal === "updatePrompt"
        sourceComponent: UpdatePromptDialog { }
    }

    // ── Song editor ─────────────────────────────────────────────────────
    Loader {
        anchors.fill: parent
        active: AppState.activeModal === "songEditor"
        sourceComponent: SongEditorDialog { }
    }

    // ── Presentation (sermon-notes) editor ──────────────────────────────
    Loader {
        anchors.fill: parent
        active: AppState.activeModal === "presentationEditor"
        sourceComponent: PresentationEditorDialog { }
    }

    // ── Schedule item editor ────────────────────────────────────────────
    // Edits ONE schedule row's own copy of its slides (the song editor
    // above edits the library record instead). Song + scripture rows.
    Loader {
        anchors.fill: parent
        active: AppState.activeModal === "scheduleItemEditor"
        sourceComponent: ScheduleItemEditorDialog { }
    }

    // The theme editor is now a full-screen workspace, not a modal —
    // see ThemeEditorWorkspace.qml mounted in Main.qml under the
    // AppState.workspaceMode === "themeEditor" gate.

    // ── Naming (e.g., "name your new collection") ───────────────────────
    Loader {
        anchors.fill: parent
        active: AppState.activeModal === "naming"
        sourceComponent: NamingDialog { }
    }

    // ── Confirm (destructive actions) ───────────────────────────────────
    Loader {
        anchors.fill: parent
        active: AppState.activeModal === "confirm"
        sourceComponent: ConfirmDialog { }
    }

    // ── Import ──────────────────────────────────────────────────────────
    Loader {
        anchors.fill: parent
        active: AppState.activeModal === "import"
        sourceComponent: ImportDialog { }
    }

    // ── Bible import (Zefania, OpenSong, OSIS, USFM, USX) ──────────────
    Loader {
        anchors.fill: parent
        active: AppState.activeModal === "bibleImport"
        sourceComponent: BibleImportDialog { }
    }

    // ── Media edit (per-item fit / crop / loop / mute) ──────────────────
    Loader {
        anchors.fill: parent
        active: AppState.activeModal === "mediaEdit"
        sourceComponent: MediaEditDialog { }
    }

    // ── Export theme (.craterheme v2 confirmation, ARCHITECTURE.md §10.3) ─
    Loader {
        anchors.fill: parent
        active: AppState.activeModal === "exportTheme"
        sourceComponent: ExportThemeDialog { }
    }
    Loader {
        anchors.fill: parent
        active: AppState.activeModal === "bulkExportThemes"
        sourceComponent: BulkExportThemesDialog { }
    }

    // ── Profiles (ARCHITECTURE.md §12) ──────────────────────────────────
    // Export / import a .craterprofile, and the ask-at-startup picker.
    Loader {
        anchors.fill: parent
        active: AppState.activeModal === "profileExport"
        sourceComponent: ProfileExportDialog { }
    }
    Loader {
        anchors.fill: parent
        active: AppState.activeModal === "profileImport"
        sourceComponent: ProfileImportDialog { }
    }
    Loader {
        anchors.fill: parent
        active: AppState.activeModal === "profilePicker"
        sourceComponent: ProfilePickerDialog { }
    }
    // Save the schedule to a .craterschedule file, or open one.
    Loader {
        anchors.fill: parent
        active: AppState.activeModal === "scheduleFile"
        sourceComponent: ScheduleFileDialog { }
    }

    // ── Design with AI (theme editor) ───────────────────────────────────
    Loader {
        anchors.fill: parent
        active: AppState.activeModal === "aiDesign"
        sourceComponent: AiDesignDialog { }
    }

    // ── Keyboard shortcut reference (F1 / TopBar keyboard button) ───────
    Loader {
        anchors.fill: parent
        active: AppState.activeModal === "shortcuts"
        sourceComponent: ShortcutsDialog { }
    }

    // ── Timers, clock & live messages ───────────────────────────────────
    Loader {
        anchors.fill: parent
        active: AppState.activeModal === "liveMessages"
        sourceComponent: LiveMessagesDialog { }
    }

    // ── Schedule dropdown popover (anchored under TopBar) ───────────────
    Loader {
        anchors.fill: parent
        active: AppState.activeModal === "scheduleDropdown"
        sourceComponent: ScheduleDropdownPopover { }
    }

    // ── Global search (command palette, Ctrl+K) ─────────────────────────
    // Unlike the other modals, the palette animates OUT: keepAlive holds the
    // Loader active past the activeModal flip until the overlay's closed()
    // signal fires (its exit animation has finished), then it tears down.
    Loader {
        id: globalSearchLoader
        anchors.fill: parent
        active: AppState.activeModal === "globalSearch" || keepAlive
        property bool keepAlive: false
        onActiveChanged: if (active) keepAlive = true
        sourceComponent: GlobalSearchOverlay {
            show: AppState.activeModal === "globalSearch"
            onClosed: globalSearchLoader.keepAlive = false
        }
    }

    // ── Context menu (right-click, gear menus, etc.) ────────────────────
    Loader {
        anchors.fill: parent
        active: AppState.activeModal === "contextMenu"
        sourceComponent: PopoverMenu {
            // Auto-open when instantiated. Properties read from modalProps
            // at load-time; the Loader is destroyed on close so no stale
            // bindings.
            active: true
            anchorX: AppState.modalProps.anchorX || 0
            anchorY: AppState.modalProps.anchorY || 0
            menuWidth: AppState.modalProps.menuWidth || 220
            model: AppState.modalProps.items || []
            // We deliberately do NOT close the modal on itemActivated — the
            // PopoverMenu's own onClicked still calls close() at the end of
            // its handler, which flips `active` and gets us here via
            // onActiveChanged. The guard below stops us clobbering some
            // other modal (e.g. "confirm") that the action handler opened
            // synchronously — previously every site that did that needed
            // a Qt.callLater workaround.
            onActiveChanged: {
                if (!active && AppState.activeModal === "contextMenu")
                    AppState.closeModal()
            }
        }
    }

    // ── Live controls beside the open dialog ────────────────────────────
    // Declared last so it stacks above every dialog's backdrop and card.
    // AppState.liveDockShown carries the setting and the list of modals it
    // stays out of (menus, the palette, small prompts). Same zero-cost rule
    // as the dialogs: nothing exists while no dialog is open. The panel
    // swallows its own clicks, so the backdrop under it never sees them.
    Loader {
        anchors.fill: parent
        active: AppState.liveDockShown
        sourceComponent: LiveControlsDock { }
    }
}
