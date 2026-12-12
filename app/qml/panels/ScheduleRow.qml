// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2024-2026 Eyetu Kingsley. Part of Crater, see LICENSE and NOTICE.

import QtQuick

// One row in the schedule list. Visual language mirrors electron's
// ScheduleItem: a flat hstack — no card, no rounded corners, no kind pill,
// no index number, no Preview/Live badges. Selection is signaled by a 3px
// left border + faint bg wash; the primary (focused) selected row gets a
// deeper brand-tinted bg; drag-over surfaces as a top border. Live state is
// owned by LivePanel — putting it back on the row would duplicate the
// authoritative indicator and add visual noise in a dense schedule.
//
// Emits clicked(button, modifiers), doubleClicked, rightClicked(x, y), and
// drag lifecycle signals (dragStarted / dragMoved / dragReleased /
// dragCanceled). The host panel keeps the drag state and triggers
// ScheduleService.moveItem on release.
Item {
    id: root

    property int    rowIndex: 0
    property string title: ""
    property string subtitle: ""
    // The canonical kind ("song", "scripture", "image", "video", "presentation").
    // Label + color + icon are derived from this via Theme helpers — no
    // presentation metadata stored on schedule items.
    property string kind: ""

    property bool isLive: false               // unused visually here; LivePanel owns the indicator
    property bool isSelected: false           // a member of the multi-selection set
    property bool isPrimarySelected: false    // the anchor (drives Preview pane)
    property bool hasThemeOverride: false
    // Row goes live over its own background (Media tab > Use as Background).
    property bool hasBackgroundOverride: false
    // Row has operator edits that no longer match its library source
    // (set by ScheduleItemEditorDialog). Worth surfacing: an edited
    // row silently stops following the song it came from, so without a
    // mark the divergence is invisible until it is on screen.
    property bool hasContentOverride: false
    // The panel's Select toggle is on, or 2+ rows are selected: every row
    // shows its checkbox. Never on hover alone.
    property bool selectionMode: false

    // Drag state. The row translates by dragOffsetY while a drag is in
    // progress; ListView delegate positioning isn't touched so the operator
    // sees the row "float" without ListView relayout fighting it.
    property bool isDragging: false
    property real dragOffsetY: 0

    readonly property color _kindColor: Theme.scheduleColor(kind)
    readonly property string _kindIcon: Theme.scheduleKindIcon(kind)

    // True while the schedule pane owns keyboard focus. When the operator
    // clicks into Library / Preview / Live, this flips false and the
    // selected-row wash + 3px left rail mute to neutral so the eye knows
    // which pane the arrow keys will move next.
    readonly property bool _paneFocused: AppState.activeFocusPanel === "schedule"

    // Clicks pass through modifiers so the host can route Ctrl+/Shift+ to
    // multi-select helpers without each row knowing about the selection model.
    signal clicked(int mouseButton, int keyboardModifiers)
    signal doubleClicked()
    signal rightClicked(real mouseX, real mouseY)
    // Row checkbox clicked. Toggles membership without moving the anchor
    // row (AppState.toggleScheduleChecked), unlike a Ctrl+click.
    signal checkToggled()

    // Drag lifecycle. The panel uses these to compute a drop-target index
    // and call ScheduleService.moveItem on release.
    signal dragStarted(int rowIndex)
    signal dragMoved(int rowIndex, real offsetY)
    signal dragReleased(int rowIndex, real offsetY)
    // The drag ended without a drop (the press was cancelled, or the row
    // was removed). The panel clears its drag state and moves nothing.
    signal dragCanceled(int rowIndex)

    implicitHeight: Theme.size.scheduleRowHeight
    implicitWidth: 400

    // Elevate the whole delegate above siblings while dragging so the
    // floating row paints over neighbours. Setting z on the inner item
    // alone wouldn't work — ListView stacks delegates inside contentItem,
    // and a child's z only reorders within its own delegate subtree.
    z: isDragging ? 100 : 0

    // A row removed mid-drag never sees its release. Tell the panel the drag
    // is over, with no move, or the list stays frozen with the line up.
    Component.onDestruction: if (isDragging) dragCanceled(rowIndex)

    // ── Row body ────────────────────────────────────────────────────────
    // Flat container — translates by dragOffsetY during a drag.
    Item {
        id: body
        anchors.fill: parent
        y: root.dragOffsetY
        opacity: root.isDragging ? 0.92 : 1.0
        Behavior on opacity { NumberAnimation { duration: Theme.motion.instant } }

        // Background wash. Four distinct states, modulated by pane focus:
        //   primary-selected + pane focused    → opaque brandSubtle (deep wash)
        //   primary-selected + pane unfocused  → selectionUnfocused (neutral gray)
        //   selected + pane focused (non-primary) → brandSubtle at 0.55 (medium wash)
        //   selected + pane unfocused           → selectionUnfocused at 0.55
        //   hover                               → rowHoverBrand
        //   default                             → transparent
        // The brandSubtle RGB was updated from the legacy Radix-green values
        // (#173c13 = rgb 23,60,19) to the new cyan brand (#0E2528 = rgb
        // 14,37,40) — the prior hardcoded rgba on the medium-wash branch
        // was a stale-green leak that the brand-block swap missed.
        Rectangle {
            anchors.fill: parent
            color: root.isPrimarySelected
                   ? (root._paneFocused ? Theme.color.brandSubtle
                                        : Theme.color.selectionUnfocused)
                 : root.isSelected
                   ? (root._paneFocused ? Qt.rgba(14/255, 37/255, 40/255, 0.55)
                                        : Qt.rgba(39/255, 39/255, 42/255, 0.55))
                 : rowHover.hovered       ? Theme.color.rowHoverBrand
                                          : "transparent"
            Behavior on color { ColorAnimation { duration: Theme.motion.instant } }
        }

        // Hover also tints selected rows. The row just clicked is always
        // selected, so without this the pointer never got any feedback.
        Rectangle {
            anchors.fill: parent
            color: Theme.color.rowHoverBrand
            visible: root.isSelected && rowHover.hovered && !root.isDragging
        }

        // Covers the drag handle too, which the click area leaves out.
        HoverHandler { id: rowHover }

        // 3px brand-colored left edge for any member of the selection set.
        // When the schedule pane is unfocused, the rail mutes to a neutral
        // borderStrong gray — the selection cue still reads (you can see
        // the rail) but it no longer carries brand presence, matching the
        // muted bg wash.
        Rectangle {
            anchors.left: parent.left
            anchors.top: parent.top
            anchors.bottom: parent.bottom
            width: 3
            visible: root.isSelected
            color: root._paneFocused ? Qt.lighter(Theme.color.brand, 1.6)
                                     : Theme.color.borderStrong
        }

        // ── Drag handle column ───────────────────────────────────────────
        // Always-visible grip — used to be a grip↔check swap on selection,
        // but selection is already strongly signaled by the 3px brand left
        // edge, the brandSubtle bg wash, the brighter title weight, and
        // the kind-icon recoloring. A fifth selection cue (the check) was
        // visual noise, and swapping the handle glyph also momentarily
        // hid the drag affordance for selected rows. Width matches
        // electron's px={2} + icon — ~28px total.
        Item {
            id: handle
            anchors.left: parent.left
            anchors.top: parent.top
            anchors.bottom: parent.bottom
            width: 28

            AppIcon {
                anchors.centerIn: parent
                name: "grip-vertical"
                size: Theme.icon.md
                color: handleMa.containsMouse || root.isDragging
                       ? Theme.color.textSecondary : Theme.color.textTertiary
                // Sit at full opacity whenever the row is hovered, being
                // dragged, OR currently selected — so the handle visually
                // ranks alongside the other "active row" cues.
                opacity: handleMa.containsMouse || root.isDragging
                       || rowHover.hovered         || root.isSelected
                         ? 1.0 : 0.6
                Behavior on opacity { NumberAnimation { duration: Theme.motion.instant } }
            }

            MouseArea {
                id: handleMa
                anchors.fill: parent
                hoverEnabled: true
                cursorShape: root.isDragging ? Qt.ClosedHandCursor : Qt.OpenHandCursor
                preventStealing: true

                property real pressStartY: 0

                onPressed: function(mouse) {
                    pressStartY = mouse.y
                    root.isDragging = true
                    root.dragStarted(root.rowIndex)
                }
                onPositionChanged: function(mouse) {
                    if (root.isDragging) {
                        root.dragOffsetY = (mouse.y - pressStartY)
                        root.dragMoved(root.rowIndex, root.dragOffsetY)
                    }
                }
                onReleased: {
                    const finalOffset = root.dragOffsetY
                    root.isDragging = false
                    root.dragOffsetY = 0
                    root.dragReleased(root.rowIndex, finalOffset)
                }
                // The panel has to hear about it too, or it keeps the row as
                // dragging: the list stays frozen and the drop line stays up.
                onCanceled: {
                    if (!root.isDragging) return
                    root.isDragging = false
                    root.dragOffsetY = 0
                    root.dragCanceled(root.rowIndex)
                }
            }
        }

        // ── Multi-select checkbox ────────────────────────────────────────
        // Between the grip and the kind icon, shown in select mode or
        // while 2+ rows are selected. The grip keeps its column, so the drag affordance
        // never disappears (the reason the old grip/check swap was dropped).
        // z above the row's click area so the toggle reaches it.
        readonly property bool _checkVisible: root.selectionMode
        SelectCheck {
            id: rowCheck
            z: 2
            visible: body._checkVisible
            anchors.left: handle.right
            anchors.verticalCenter: parent.verticalCenter
            checked: root.isSelected
            onToggled: root.checkToggled()
        }

        // ── Kind icon ────────────────────────────────────────────────────
        // Small kind-tinted glyph (music / book / image / video / …) that
        // sits at a single muted tone regardless of selection state. The
        // earlier ladder (lighter when primary-selected, base when in the
        // multi-select set, darker otherwise) made the icon double as a
        // selection cue, but the bg wash + left rail + title weight
        // already carry that signal — the icon brightening on click read
        // as visual chatter. Keeping it at the darker baseline always
        // leaves the icon as a pure "kind tag" that doesn't shift under
        // the operator while they're working. Steps right of the checkbox
        // while it shows.
        AppIcon {
            id: kindIcon
            anchors.left: body._checkVisible ? rowCheck.right : handle.right
            anchors.leftMargin: body._checkVisible ? Theme.space.sm : 0
            anchors.verticalCenter: parent.verticalCenter
            name: root._kindIcon
            size: Theme.icon.md
            color: Qt.darker(root._kindColor, 1.15)
            opacity: 0.85
        }

        // ── Title ────────────────────────────────────────────────────────
        // Single-line, truncated. No subtitle (electron's schedule rows are
        // a single line; the title field already carries enough info for
        // scriptures ("Genesis 1:4 (KJV)") and songs ("Amazing Grace")).
        Text {
            id: titleText
            anchors.left: kindIcon.right
            anchors.leftMargin: Theme.space.sm
            // Stops at the leftmost mark showing. They sit right to left:
            // theme, edited, background.
            anchors.right: bgMark.visible    ? bgMark.left
                         : editMark.visible  ? editMark.left
                         : themeMark.visible ? themeMark.left
                                             : parent.right
            anchors.rightMargin: Theme.space.md
            anchors.verticalCenter: parent.verticalCenter
            text: root.title
            color: root.isPrimarySelected ? Theme.color.textPrimary
                 : root.isSelected        ? Theme.color.textPrimary
                                          : Theme.color.textTitle
            font.family: Theme.font.family
            font.pixelSize: Theme.font.bodySize
            font.weight: (root.isPrimarySelected || root.isSelected)
                         ? Theme.font.weightMedium
                         : Theme.font.weightRegular
            elide: Text.ElideRight
        }

        // ── Theme-override glyph ─────────────────────────────────────────
        // Tiny palette mark on the right edge when this item carries a
        // non-default theme. Tinted in the row's kind color so it reads as
        // an annotation on the same item, not a separate semantic class.
        AppIcon {
            id: themeMark
            visible: root.hasThemeOverride
            anchors.right: parent.right
            anchors.rightMargin: Theme.space.md
            anchors.verticalCenter: parent.verticalCenter
            name: "palette"
            size: Theme.icon.sm
            color: Qt.lighter(root._kindColor, 1.1)
            opacity: 0.85
        }

        // ── Edited glyph ─────────────────────────────────────────────────
        // Same annotation language as themeMark above: tinted in the row's
        // kind color so it reads as a note about this item rather than a
        // separate semantic class. Sits inboard of the theme mark so the
        // two stack in a fixed order when a row carries both.
        AppIcon {
            id: editMark
            visible: root.hasContentOverride
            anchors.right: themeMark.visible ? themeMark.left : parent.right
            anchors.rightMargin: themeMark.visible ? Theme.space.xs
                                                   : Theme.space.md
            anchors.verticalCenter: parent.verticalCenter
            name: "edit-3"
            size: Theme.icon.sm
            color: Qt.lighter(root._kindColor, 1.1)
            opacity: 0.85
        }

        // ── Background glyph ─────────────────────────────────────────────
        // The row's own background, in the same annotation language, inboard
        // of the edit and theme marks.
        AppIcon {
            id: bgMark
            visible: root.hasBackgroundOverride
            anchors.right: editMark.visible  ? editMark.left
                         : themeMark.visible ? themeMark.left
                                             : parent.right
            anchors.rightMargin: (editMark.visible || themeMark.visible) ? Theme.space.xs
                                                                         : Theme.space.md
            anchors.verticalCenter: parent.verticalCenter
            name: "image"
            size: Theme.icon.sm
            color: Qt.lighter(root._kindColor, 1.1)
            opacity: 0.85
        }

        // ── Drag-over top accent ─────────────────────────────────────────
        // The host SchedulePanel renders the global insertion line in the
        // ListView contentItem; this row-local indicator (currently unused)
        // would slot in here if we ever want per-row drop affordance.

        // ── Click area (everything to the right of the drag handle) ──────
        // Double-click then drag (press a second time and hold, the way
        // Explorer starts a drag) moves the row like the handle does. The
        // second press only arms it. Moving past the system drag distance
        // picks the row up, and releasing without moving is the ordinary
        // double-click.
        MouseArea {
            id: ma
            anchors.fill: parent
            anchors.leftMargin: handle.width
            hoverEnabled: true
            cursorShape: root.isDragging ? Qt.ClosedHandCursor : Qt.PointingHandCursor
            acceptedButtons: Qt.LeftButton | Qt.RightButton
            // Keeps the list from taking the second press as a flick.
            preventStealing: _armed

            property bool _armed: false
            property real _pressY: 0

            // In the delegate's coordinates. The body this area sits in
            // moves with the drag, so its own coordinates would too.
            function _rowY(mouse) { return ma.mapToItem(root, mouse.x, mouse.y).y }

            onClicked: function(mouse) {
                if (mouse.button === Qt.RightButton) {
                    root.rightClicked(mouse.x, mouse.y)
                } else {
                    root.clicked(mouse.button, mouse.modifiers)
                }
            }
            onDoubleClicked: function(mouse) {
                if (mouse.button !== Qt.LeftButton) return
                _armed = true
                _pressY = _rowY(mouse)
            }
            onPositionChanged: function(mouse) {
                if (!_armed) return
                const dy = _rowY(mouse) - _pressY
                if (!root.isDragging) {
                    if (Math.abs(dy) < Qt.styleHints.startDragDistance) return
                    root.isDragging = true
                    root.dragStarted(root.rowIndex)
                }
                root.dragOffsetY = dy
                root.dragMoved(root.rowIndex, dy)
            }
            onReleased: {
                if (!_armed) return
                _armed = false
                if (root.isDragging) {
                    const finalOffset = root.dragOffsetY
                    root.isDragging = false
                    root.dragOffsetY = 0
                    root.dragReleased(root.rowIndex, finalOffset)
                } else {
                    root.doubleClicked()
                }
            }
            onCanceled: {
                _armed = false
                if (!root.isDragging) return
                // Put the row back where it was, with no move.
                root.isDragging = false
                root.dragOffsetY = 0
                root.dragCanceled(root.rowIndex)
            }
        }
    }
}
