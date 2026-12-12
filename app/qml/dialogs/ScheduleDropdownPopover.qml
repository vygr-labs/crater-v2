// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2024-2026 Eyetu Kingsley. Part of Crater, see LICENSE and NOTICE.

import QtQuick
import QtQuick.Controls.Basic

// Schedule dropdown — opens under the TopBar's "Schedule" pill button.
// Lists ScheduleService.savedSchedules with hover-revealed rename + delete
// icons on each row, then a set of action items at the bottom:
//   - "Save" (only when a schedule is loaded; updates that row)
//   - "Save as new…" / "Save current as…" (always; creates a new row)
//   - "Save to file…" (when the schedule has items) / "Open from file…"
//     (.craterschedule, see ScheduleFileDialog)
//   - "Close loaded schedule" (only when a schedule is loaded)
//   - "New empty schedule" (clears working items + loaded pointer)
//
// The saved list scrolls and the actions stay pinned below it, so the popover
// never runs past the window: a church with a year of saved services must
// still reach "New empty schedule".
//
// Implemented bespoke (not via PopoverMenu) because PopoverMenu's flat model
// can't express per-row hover affordances. Visual chrome mirrors PopoverMenu
// so the popover hierarchy stays cohesive.
Item {
    id: root

    readonly property real anchorX: AppState.modalProps.anchorX || 0
    readonly property real anchorY: AppState.modalProps.anchorY || 0

    anchors.fill: parent
    z: 500

    // Entrance animation gate. Mirrors PopoverMenu's `active` toggle but
    // driven by mount/unmount instead of a property — the dropdown is
    // brought up by ModalLayer when scheduleDropdown is the active modal,
    // so we flip _open after Component.onCompleted on the next event loop
    // tick (Qt.callLater) so the body renders one frame at opacity 0 /
    // scale 0.96 before the Behaviors take over.
    property bool _open: false
    Component.onCompleted: Qt.callLater(function() { root._open = true })

    function close() { AppState.closeModal() }

    // Human-readable relative time. Larger increments collapse to a date so the
    // dropdown doesn't end up with awkward "47 days ago" entries.
    function relTime(ms) {
        if (!ms) return ""
        const diff = Date.now() - ms
        if (diff < 60000)     return qsTr("Just now")
        if (diff < 3600000)   { const m = Math.floor(diff / 60000);   return m === 1 ? qsTr("1 minute ago") : qsTr("%1 minutes ago").arg(m) }
        if (diff < 86400000)  { const h = Math.floor(diff / 3600000); return h === 1 ? qsTr("1 hour ago")   : qsTr("%1 hours ago").arg(h) }
        if (diff < 604800000) { const d = Math.floor(diff / 86400000); return d === 1 ? qsTr("Yesterday")    : qsTr("%1 days ago").arg(d) }
        return Qt.formatDate(new Date(ms), "yyyy-MM-dd")
    }

    // Backdrop — catches clicks outside the popover body.
    MouseArea {
        anchors.fill: parent
        onPressed: function(mouse) { root.close(); mouse.accepted = true }
    }

    Rectangle {
        id: body
        x: Math.max(8, Math.min(root.anchorX, root.width - width - 8))
        y: Math.max(8, Math.min(root.anchorY, root.height - height - 8))
        width: 380
        height: contents.implicitHeight + Theme.space.sm * 2
        color: Theme.color.bgMenu
        border.color: Theme.color.borderStrong
        border.width: 1
        radius: 0

        transformOrigin: Item.TopLeft
        opacity: root._open ? 1.0 : 0.0
        scale:   root._open ? 1.0 : 0.96
        Behavior on opacity { NumberAnimation { duration: Theme.motion.instant; easing.type: Easing.OutCubic } }
        Behavior on scale   { NumberAnimation { duration: Theme.motion.instant; easing.type: Easing.OutCubic } }

        // Layered drop shadow — three offset rectangles with progressively
        // larger inflations and lower opacity. Mirrors PopoverMenu (see
        // its identical block) so floating surfaces share one shadow
        // language across the app without pulling in QtQuick.Effects.
        Rectangle {
            anchors.fill: parent
            anchors.margins: -12
            anchors.topMargin: -6
            anchors.bottomMargin: -18
            radius: parent.radius + 12
            color: "#00000018"
            z: -3
        }
        Rectangle {
            anchors.fill: parent
            anchors.margins: -6
            anchors.topMargin: -3
            anchors.bottomMargin: -10
            radius: parent.radius + 6
            color: "#00000028"
            z: -2
        }
        Rectangle {
            anchors.fill: parent
            anchors.margins: -1
            anchors.topMargin: 1
            radius: parent.radius + 1
            color: "#00000048"
            z: -1
        }

        // Absorb clicks landing on blank areas of the body so they don't
        // fall through to the backdrop's onPressed handler (which would
        // close the popover) and onward. `Qt.NoButton` looks like blocking
        // but actually rejects the event and lets Qt propagate it — see
        // the matching note in ModalShell.qml.
        MouseArea {
            anchors.fill: parent
            acceptedButtons: Qt.AllButtons
            hoverEnabled: true
            onPressed: function(m) { m.accepted = true }
            onClicked: function(m) { m.accepted = true }
            onWheel:   function(w) { w.accepted = true }
        }

        Column {
            id: contents
            anchors.left: parent.left
            anchors.right: parent.right
            anchors.top: parent.top
            anchors.margins: Theme.space.sm
            spacing: 2

            // ── Saved schedules ─────────────────────────────────────────
            // Gets the height left below the Schedule button after the
            // actions (at least three rows, when the popover slides up to
            // make room), and scrolls past that.
            ListView {
                id: savedList
                width: contents.width
                readonly property real _room: root.height - root.anchorY - 8 - Theme.space.sm * 2
                                              - actionsCol.implicitHeight - emptyState.height
                                              - contents.spacing * 2
                height: Math.min(contentHeight, Math.max(38 * 3, _room))
                clip: true
                boundsBehavior: Flickable.StopAtBounds
                model: ScheduleService.savedSchedules
                ScrollBar.vertical: AppScrollBar {}
                // Open on the loaded schedule, wherever it sits in the list.
                // A tick late: on completion the list hasn't its height yet.
                function _showLoaded() {
                    const list = ScheduleService.savedSchedules
                    for (let i = 0; i < list.length; ++i)
                        if (list[i].id === ScheduleService.loadedScheduleId) {
                            positionViewAtIndex(i, ListView.Center)
                            break
                        }
                }
                Component.onCompleted: Qt.callLater(_showLoaded)
                delegate: Item {
                    id: savedRow
                    // Clear of the scrollbar's lane while the list overflows,
                    // so it never sits over the row's delete button
                    // (as Combobox does).
                    width: savedList.contentHeight > savedList.height
                           ? savedList.width - Theme.size.scrollBar : savedList.width
                    height: 38

                    readonly property bool _loaded:
                        ScheduleService.loadedScheduleId === modelData.id
                    readonly property var _model: modelData

                    Rectangle {
                        anchors.fill: parent
                        radius: 0
                        color: rowMa.containsMouse ? Theme.color.overlay : "transparent"

                        // Loaded checkmark / file-text default.
                        AppIcon {
                            id: leftIcon
                            anchors.left: parent.left
                            anchors.leftMargin: Theme.space.md
                            anchors.verticalCenter: parent.verticalCenter
                            name: savedRow._loaded ? "check" : "file-text"
                            size: Theme.icon.sm
                            color: savedRow._loaded ? Theme.color.brand
                                                    : Theme.color.textSecondary
                        }

                        // Name.
                        Text {
                            id: nameText
                            anchors.left: leftIcon.right
                            anchors.leftMargin: Theme.space.md
                            anchors.verticalCenter: parent.verticalCenter
                            anchors.right: detailText.left
                            anchors.rightMargin: Theme.space.sm
                            text: savedRow._model.name
                            color: Theme.color.textPrimary
                            font.family: Theme.font.family
                            font.pixelSize: Theme.font.bodySize
                            font.weight: savedRow._loaded ? Theme.font.weightMedium
                                                          : Theme.font.weightRegular
                            elide: Text.ElideRight
                        }

                        // Detail: item count + relative time. Squeezed when the
                        // hover actions appear by always reserving their width
                        // in the layout (the icons fade in/out rather than
                        // appear/disappear so the metric doesn't reflow).
                        Text {
                            id: detailText
                            anchors.right: actions.left
                            anchors.rightMargin: Theme.space.sm
                            anchors.verticalCenter: parent.verticalCenter
                            text: savedRow._model.itemCount
                                + (savedRow._model.itemCount === 1 ? qsTr(" item · ") : qsTr(" items · "))
                                + root.relTime(savedRow._model.modifiedAt)
                            color: Theme.color.textTertiary
                            font.family: Theme.font.family
                            font.pixelSize: Theme.font.smallSize
                        }

                        // Hover affordances. Width is reserved in layout
                        // regardless of hover; opacity is the only thing that
                        // changes, so click targets are stable and the row's
                        // metrics don't shift as the cursor enters.
                        Row {
                            id: actions
                            anchors.right: parent.right
                            anchors.rightMargin: Theme.space.sm
                            anchors.verticalCenter: parent.verticalCenter
                            spacing: 2
                            width: 52
                            opacity: rowMa.containsMouse || renameMa.containsMouse || delMa.containsMouse
                                   ? 1.0 : 0.0
                            Behavior on opacity { NumberAnimation { duration: Theme.motion.instant } }

                            // Rename icon
                            Item {
                                width: 24; height: 24
                                Rectangle {
                                    anchors.fill: parent
                                    radius: 0
                                    color: renameMa.containsMouse ? Theme.color.elevated : "transparent"
                                }
                                AppIcon {
                                    anchors.centerIn: parent
                                    name: "edit"
                                    size: Theme.icon.sm
                                    color: Theme.color.textSecondary
                                }
                                MouseArea {
                                    id: renameMa
                                    anchors.fill: parent
                                    hoverEnabled: true
                                    cursorShape: Qt.PointingHandCursor
                                    onClicked: {
                                        const sid = savedRow._model.id
                                        const oldName = savedRow._model.name
                                        root.close()
                                        Qt.callLater(function() {
                                            AppState.openModal("naming", {
                                                title: qsTr("Rename schedule"),
                                                placeholder: qsTr("Schedule name"),
                                                confirmText: qsTr("Rename"),
                                                initialValue: oldName,
                                                onConfirm: function(n) {
                                                    ScheduleService.rename(sid, n)
                                                }
                                            })
                                        })
                                    }
                                }
                            }

                            // Delete icon
                            Item {
                                width: 24; height: 24
                                Rectangle {
                                    anchors.fill: parent
                                    radius: 0
                                    color: delMa.containsMouse
                                         ? Qt.darker(Theme.color.live, 1.6)
                                         : "transparent"
                                }
                                AppIcon {
                                    anchors.centerIn: parent
                                    name: "trash"
                                    size: Theme.icon.sm
                                    color: delMa.containsMouse
                                         ? Theme.color.live
                                         : Theme.color.textSecondary
                                }
                                MouseArea {
                                    id: delMa
                                    anchors.fill: parent
                                    hoverEnabled: true
                                    cursorShape: Qt.PointingHandCursor
                                    onClicked: {
                                        const sid = savedRow._model.id
                                        const sname = savedRow._model.name
                                        root.close()
                                        Qt.callLater(function() {
                                            AppState.openModal("confirm", {
                                                title: qsTr("Delete schedule?"),
                                                body:  qsTr("Delete \"") + sname + qsTr("\"? This cannot be undone."),
                                                confirmText: qsTr("Delete"),
                                                onConfirm: function() {
                                                    ScheduleService.deleteSaved(sid)
                                                }
                                            })
                                        })
                                    }
                                }
                            }
                        }

                        // Row click → load. Anchors stop before the actions so
                        // clicks on the icons aren't intercepted as "load".
                        MouseArea {
                            id: rowMa
                            anchors.left: parent.left
                            anchors.top: parent.top
                            anchors.bottom: parent.bottom
                            anchors.right: actions.left
                            anchors.rightMargin: Theme.space.sm
                            hoverEnabled: true
                            cursorShape: Qt.PointingHandCursor
                            onClicked: {
                                ScheduleService.load(savedRow._model.id)
                                root.close()
                            }
                        }
                    }
                }
            }

            // Empty state.
            Item {
                id: emptyState
                visible: ScheduleService.savedSchedules.length === 0
                width: contents.width
                height: visible ? 32 : 0
                Text {
                    anchors.centerIn: parent
                    text: qsTr("No saved schedules")
                    color: Theme.color.textTertiary
                    font.family: Theme.font.family
                    font.pixelSize: Theme.font.smallSize
                }
            }

            // Pinned under the list: measured on its own so the list can be
            // sized to what's left.
            Column {
                id: actionsCol
                width: contents.width
                spacing: 2

                // Separator before action items.
                Rectangle {
                    anchors.left: parent.left
                    anchors.right: parent.right
                    height: 1
                    color: Theme.color.borderSubtle
                }

                // ── Save (update loaded row) — only when a schedule is loaded ──
                ActionItem {
                    visible: ScheduleService.loadedScheduleId > 0
                    iconName: "save"
                    label: qsTr("Save") + (ScheduleService.isDirty ? "  •" : "")
                    emphasize: ScheduleService.isDirty
                    onTriggered: {
                        ScheduleService.saveCurrent()
                        root.close()
                    }
                }

                // ── Save as new (always available) ─────────────────────────
                ActionItem {
                    iconName: "copy"
                    label: ScheduleService.loadedScheduleId > 0
                         ? qsTr("Save as new…")
                         : qsTr("Save current as…")
                    onTriggered: {
                        root.close()
                        Qt.callLater(function() {
                            AppState.openModal("naming", {
                                title:       qsTr("Save schedule as"),
                                placeholder: qsTr("e.g., Sunday AM - June 5"),
                                confirmText: qsTr("Save"),
                                onConfirm: function(name) {
                                    if (name && name.length > 0) {
                                        ScheduleService.saveAs(name)
                                    }
                                }
                            })
                        })
                    }
                }

                // ── Schedule files (.craterschedule) ─────────────────────────
                // For moving a service plan to another computer: the file
                // carries what the schedule uses (ScheduleFileDialog).
                ActionItem {
                    visible: ScheduleService.currentItems.length > 0
                    iconName: "download"
                    label: qsTr("Save to file…")
                    // With nothing to leave out, there's nothing to ask: straight
                    // to the file picker, and the dialog only shows the result.
                    onTriggered: {
                        root.close()
                        Qt.callLater(function() {
                            if (ProfileService.scheduleMediaSize(ScheduleService.currentItems).count > 0) {
                                AppState.openModal("scheduleFile", { mode: "save" })
                                return
                            }
                            const path = AppState.chooseScheduleFilePath()
                            if (path.length > 0)
                                AppState.openModal("scheduleFile", { mode: "save", path: path })
                        })
                    }
                }
                ActionItem {
                    iconName: "upload"
                    label: qsTr("Open from file…")
                    onTriggered: {
                        root.close()
                        Qt.callLater(function() {
                            const path = FileDialogService.chooseOpenFile(
                                qsTr("Open schedule"), [qsTr("Crater Schedule (*.craterschedule)")],
                                "scheduleFile")
                            if (path && path.length > 0)
                                AppState.openModal("scheduleFile", { mode: "open", path: path })
                        })
                    }
                }

                // ── Close loaded — only when loaded ────────────────────────
                ActionItem {
                    visible: ScheduleService.loadedScheduleId > 0
                    iconName: "x"
                    label: qsTr("Close loaded schedule")
                    onTriggered: {
                        ScheduleService.closeLoaded()
                        root.close()
                    }
                }

                // ── New empty schedule ─────────────────────────────────────
                ActionItem {
                    iconName: "plus"
                    label: qsTr("New empty schedule")
                    onTriggered: {
                        ScheduleService.clearAll()
                        AppState.clearScheduleSelection()
                        AppState.liveScheduleIndex = -1
                        AppState.libraryLiveActive = false
                        AppState.clearLibraryPreview()
                        root.close()
                    }
                }
            }
        }
    }

    // Inline component — keeps the action-item markup tight without leaking
    // a separate file into the qrc index. Lives in the file scope so each
    // declaration above stays a one-liner instead of a 20-line Item block.
    component ActionItem : Item {
        id: ai
        property string iconName: ""
        property string label: ""
        property bool   emphasize: false
        signal triggered()

        width: parent ? parent.width : 0
        height: visible ? 32 : 0

        Rectangle {
            anchors.fill: parent
            radius: 0
            color: aiMa.containsMouse ? Theme.color.overlay : "transparent"

            Row {
                anchors.left: parent.left
                anchors.leftMargin: Theme.space.md
                anchors.verticalCenter: parent.verticalCenter
                spacing: Theme.space.md

                AppIcon {
                    anchors.verticalCenter: parent.verticalCenter
                    name: ai.iconName
                    size: Theme.icon.sm
                    color: Theme.color.textSecondary
                }
                Text {
                    anchors.verticalCenter: parent.verticalCenter
                    text: ai.label
                    color: Theme.color.textPrimary
                    font.family: Theme.font.family
                    font.pixelSize: Theme.font.bodySize
                    font.weight: ai.emphasize ? Theme.font.weightMedium
                                              : Theme.font.weightRegular
                }
            }
            MouseArea {
                id: aiMa
                anchors.fill: parent
                hoverEnabled: true
                cursorShape: Qt.PointingHandCursor
                onClicked: ai.triggered()
            }
        }
    }
}
