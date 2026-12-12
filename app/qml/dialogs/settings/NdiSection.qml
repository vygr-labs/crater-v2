// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2024-2026 Eyetu Kingsley. Part of Crater, see LICENSE and NOTICE.

import QtQuick
import QtQuick.Layouts

// NDI — Network Device Interface broadcast outputs.
// Wired to NdiService: dynamic loading at startup, real send pipeline, one
// NdiSender per output. The main output always exists; "Add NDI output"
// registers more (role "ndi" in OutputService), each its own source on the
// network with its own theme, name and stills-only mode (NdiOutputCard).
// Pixel-format + resolution are live (persisted in SettingsService, read by
// NdiService at broadcast start). Audio stays Soon — it needs a capture
// subsystem, not a toggle (no PCM tap exists; see NdiService.h header).
Item {
    id: root

    // Still-Soon audio row placeholder (deferred — needs a capture subsystem).
    property bool   includeAudio: false

    // Pixel-format + resolution options. `value` is the SettingsService enum
    // string; NdiService maps it to a FourCC / target size at start().
    readonly property var _formatOptions: [
        { label: qsTr("BGRA: full color + alpha"), value: "bgra" },
        { label: qsTr("BGRX: opaque"),             value: "bgrx" },
        { label: qsTr("UYVY: low bandwidth"),      value: "uyvy" }
    ]
    readonly property var _resolutionOptions: [
        { label: qsTr("Native (1080p)"),  value: "native" },
        { label: qsTr("720p (1280×720)"), value: "720p" }
    ]
    function _labelFor(opts, val) {
        for (let i = 0; i < opts.length; i++)
            if (opts[i].value === val) return opts[i].label
        return opts.length > 0 ? opts[0].label : ""
    }

    Flickable {
        anchors.fill: parent
        contentHeight: layout.implicitHeight
        clip: true
        boundsBehavior: Flickable.StopAtBounds

        ColumnLayout {
            id: layout
            anchors.left: parent.left
            anchors.right: parent.right
            anchors.leftMargin: Theme.space.xl
            anchors.rightMargin: Theme.space.xl
            anchors.topMargin: Theme.space.xxxl
            spacing: 0

            // ── Status banner ────────────────────────────────────────────
            // Three states drive the banner colour:
            //   • not available (runtime missing) → live-red wash
            //   • available but not sending       → subtle brand wash
            //   • sending                         → bright brand
            // Caption text comes verbatim from NdiService.diagnostic so we
            // never invent a status string that diverges from runtime state.
            // Tally (PGM / PVW) is per output, on each output's card below.
            Rectangle {
                Layout.fillWidth: true
                Layout.preferredHeight: 40
                radius: 0
                color: !NdiService.available    ? Theme.color.liveSubtle
                     : NdiService.sending       ? Theme.color.brand
                                                : Theme.color.brandSubtle
                border.color: !NdiService.available ? Theme.color.live
                            : NdiService.sending    ? Theme.color.brand
                                                    : Theme.color.brand
                border.width: 1

                // Left cluster — icon + diagnostic prose.
                Row {
                    anchors.left: parent.left
                    anchors.verticalCenter: parent.verticalCenter
                    anchors.right: parent.right
                    anchors.leftMargin: Theme.space.md
                    anchors.rightMargin: Theme.space.sm
                    spacing: Theme.space.sm

                    AppIcon {
                        anchors.verticalCenter: parent.verticalCenter
                        name: !NdiService.available ? "alert-triangle"
                            : NdiService.sending    ? "radio"
                                                    : "info"
                        // When sending, the band fills with the deep brand teal,
                        // so the ink must be contrast-aware (white on a deep fill,
                        // brandInk only on a bright one) — same rule as PrimaryButton.
                        color: !NdiService.available ? Theme.color.live
                             : NdiService.sending    ? (Theme.color.brand.hslLightness > 0.45 ? Theme.color.brandInk : "#ffffff")
                                                     : Theme.color.brand
                        size: Theme.icon.sm
                    }
                    Text {
                        anchors.verticalCenter: parent.verticalCenter
                        text: NdiService.diagnostic
                        color: NdiService.sending ? (Theme.color.brand.hslLightness > 0.45 ? Theme.color.brandInk : "#ffffff")
                                                  : Theme.color.textPrimary
                        font.family: Theme.font.family
                        font.pixelSize: Theme.font.smallSize
                        font.weight: NdiService.sending ? Theme.font.weightMedium
                                                        : Theme.font.weightRegular
                        elide: Text.ElideRight
                        width: Math.max(0, parent.width - parent.spacing - Theme.icon.sm)
                    }
                }

            }

            // ── Get the runtime ──────────────────────────────────────────
            // Only while the runtime is missing. The download is NDI's own
            // installer (NdiService.runtimeDownloadUrl). Crater looks again
            // when it comes back to the foreground, so after installing the
            // operator just returns here; "Check again" is for the cases
            // where focus never left (installer run from another Space, a
            // managed Mac pushing the package).
            SettingRow {
                visible: !NdiService.available
                title: qsTr("NDI runtime")
                description: qsTr("A free download from NDI. Run the installer, then come back here. No restart needed.")
                GhostButton {
                    text: qsTr("Check again")
                    iconName: "refresh-cw"
                    onClicked: NdiService.recheckRuntime()
                }
                PrimaryButton {
                    text: qsTr("Download NDI runtime")
                    iconName: "download"
                    onClicked: Qt.openUrlExternally(NdiService.runtimeDownloadUrl)
                }
            }
            Rectangle {
                visible: !NdiService.available
                Layout.fillWidth: true; Layout.preferredHeight: 1; color: Theme.color.borderSubtle
            }

            // ── BROADCAST ────────────────────────────────────────────────
            SettingsSectionHeader { title: qsTr("Broadcast") }

            // One card per NDI output, the main one first.
            Repeater {
                model: NdiService.outputIds
                delegate: NdiOutputCard {
                    Layout.fillWidth: true
                    outputId: modelData
                }
            }

            // ── Add NDI output ───────────────────────────────────────────
            // Registers at once with the next free source name, like Add
            // output in Settings > Projection (a naming dialog would replace
            // this page: AppState holds one activeModal). It starts with the
            // others if NDI is on. Capped at four: each output renders its
            // own scene, and past that a church PC runs out of room.
            Item {
                Layout.fillWidth: true
                Layout.topMargin: Theme.space.sm
                Layout.bottomMargin: Theme.space.sm
                Layout.preferredHeight: 36
                visible: NdiService.outputIds.length < 4

                Row {
                    id: addNdiRow
                    anchors.left: parent.left
                    anchors.verticalCenter: parent.verticalCenter
                    spacing: Theme.space.sm
                    opacity: NdiService.available ? 1.0 : 0.45
                    AppIcon {
                        anchors.verticalCenter: parent.verticalCenter
                        name: "plus"
                        color: Theme.color.brand
                        size: Theme.icon.sm
                    }
                    Text {
                        anchors.verticalCenter: parent.verticalCenter
                        text: qsTr("Add NDI output")
                        color: Theme.color.brand
                        font.family: Theme.font.family
                        font.pixelSize: Theme.font.smallSize
                        font.weight: Theme.font.weightMedium
                    }
                }
                MouseArea {
                    anchors.left: addNdiRow.left
                    anchors.top: parent.top
                    anchors.bottom: parent.bottom
                    width: addNdiRow.width
                    enabled: NdiService.available
                    hoverEnabled: true
                    cursorShape: Qt.PointingHandCursor
                    onClicked: {
                        const name = NdiService.suggestStreamName()
                        const id = OutputService.registerOutput(
                            "ndi", qsTr("NDI %1").arg(NdiService.outputIds.length + 1))
                        const s = NdiService.sender(id)
                        if (s) s.streamName = name
                    }
                }
            }
            Rectangle { Layout.fillWidth: true; Layout.preferredHeight: 1; color: Theme.color.borderSubtle }

            // Read once at launch (main.cpp). The switch above and the top
            // bar NDI button still turn it off and on for the session.
            SettingRow {
                title: qsTr("Start NDI when Crater opens")
                description: qsTr("Every output switched on above is ready for OBS or vMix before the service starts")
                dimmed: !NdiService.available
                ToggleSwitch {
                    value: SettingsService.ndiStartOnLaunch
                    enabled: NdiService.available
                    opacity: NdiService.available ? 1.0 : 0.45
                    onToggled: SettingsService.ndiStartOnLaunch = !SettingsService.ndiStartOnLaunch
                }
            }
            Rectangle { Layout.fillWidth: true; Layout.preferredHeight: 1; color: Theme.color.borderSubtle }

            SettingRow {
                title: qsTr("Pixel format")
                description: qsTr("For every NDI output. UYVY halves bandwidth; applies on next broadcast")
                Combobox {
                    width: 220
                    searchable: false
                    options: root._formatOptions
                    value: root._labelFor(root._formatOptions, SettingsService.ndiPixelFormat)
                    onValueSelected: function(v) { SettingsService.ndiPixelFormat = v }
                }
            }
            Rectangle { Layout.fillWidth: true; Layout.preferredHeight: 1; color: Theme.color.borderSubtle }

            SettingRow {
                title: qsTr("Resolution")
                description: qsTr("For every NDI output. Downscale the broadcast; applies on next broadcast")
                Combobox {
                    width: 220
                    searchable: false
                    options: root._resolutionOptions
                    value: root._labelFor(root._resolutionOptions, SettingsService.ndiResolution)
                    onValueSelected: function(v) { SettingsService.ndiResolution = v }
                }
            }
            Rectangle { Layout.fillWidth: true; Layout.preferredHeight: 1; color: Theme.color.borderSubtle }

            // Withhold picture / video items from the broadcast while still
            // sending everything else. Distinct from the Blank control on the
            // Live bar, which zeroes the entire outgoing frame at the send
            // boundary: this one only empties the media branch of the NDI
            // scene, so lyrics and scripture keep reaching receivers.
            //
            // Gated on the headless renderer. On the legacy grabToImage path
            // NDI re-photographs the audience window instead of rendering its
            // own scene, so there is nothing separate to suppress — better to
            // disable the row and say why than to ship a toggle that quietly
            // does nothing.
            SettingRow {
                title: qsTr("Hide pictures and video")
                description: SettingsService.useHeadlessNdi
                    ? qsTr("Send a blank frame while an image or video is live. Lyrics and scripture still go out.")
                    : qsTr("Needs the headless renderer, below. The legacy path mirrors the audience screen as-is.")
                ToggleSwitch {
                    id: hideMediaToggle
                    enabled: SettingsService.useHeadlessNdi
                    opacity: SettingsService.useHeadlessNdi ? 1.0 : 0.45
                    value: SettingsService.ndiHideMedia
                    onToggled: SettingsService.ndiHideMedia = !SettingsService.ndiHideMedia
                }
            }
            Rectangle { Layout.fillWidth: true; Layout.preferredHeight: 1; color: Theme.color.borderSubtle }

            SettingRow {
                title: qsTr("Include audio")
                description: qsTr("Tap the projection's audio output and broadcast it")
                Row {
                    spacing: Theme.space.md

                    Badge {
                        anchors.verticalCenter: parent.verticalCenter
                        text: qsTr("Soon")
                        background: Theme.color.overlay
                        foreground: Theme.color.textTertiary
                    }
                    ToggleSwitch {
                        anchors.verticalCenter: parent.verticalCenter
                        value: root.includeAudio
                        opacity: 0.45
                        enabled: false
                        onToggled: { }
                    }
                }
            }

            // ── RENDERING ────────────────────────────────────────────────
            // Single vs dual scene-graph pipeline. Single (default) is the
            // lower-cost path: NDI grabs from the projection window's
            // render and mirrors whatever the operator is projecting. Dual
            // spins up a dedicated NdiCanvas with its own ProjectionScene
            // so NDI can render a different theme — costs one extra
            // scene-graph evaluation per frame while broadcasting, which
            // is negligible for text+image themes and notable for video
            // backgrounds (decode runs twice).
            //
            // Dual mode also collapses the projection window's "stay
            // alive offscreen during NDI broadcast" trick: NdiCanvas owns
            // the always-alive role, projection can fully Hide whenever
            // the operator closes it.
            SettingsSectionHeader { title: qsTr("Rendering") }

            SettingRow {
                title: qsTr("Dual output mode")
                description: qsTr("Render the main NDI output with its own theme assignment. Added outputs always have their own. Costs slightly more GPU while broadcasting.")
                ToggleSwitch {
                    id: dualToggle
                    value: SettingsService.outputMode === "dual"
                    onToggled: SettingsService.outputMode =
                        (SettingsService.outputMode === "dual" ? "single" : "dual")
                }
            }

            // Headless NDI renderer — the production-default path. Renders the
            // NDI scene directly into a GPU texture (QQuickRenderControl + QRhi)
            // and async-reads back to NDI at 60 Hz adaptive. Flipping this off
            // falls back to the legacy `grabToImage` path on the NdiCanvas Item;
            // intended only if a particular GPU misbehaves with QRhi readback.
            SettingRow {
                title: qsTr("Headless renderer")
                description: qsTr("Capture frames via GPU texture readback. Smoother and lower-CPU than the legacy path.")
                ToggleSwitch {
                    id: headlessToggle
                    value: SettingsService.useHeadlessNdi
                    onToggled: SettingsService.useHeadlessNdi = !SettingsService.useHeadlessNdi
                }
            }

            // On-demand rendering — renders an NDI frame only when the scene
            // actually changes (text advance, transition), idling between
            // updates and re-sending the last frame at a low keepalive rate,
            // capped at 30 Hz. Large CPU saver for mostly-static broadcasts
            // (e.g. a dual-output lower-third) on weak hardware. Headless path
            // only — the legacy grabToImage fallback ignores it — so it's
            // disabled when the headless renderer is off. Applies on the next
            // broadcast start, matching the headless toggle's lifecycle.
            SettingRow {
                title: qsTr("On-demand rendering (low CPU)")
                description: qsTr("Only render when the scene changes; idle between updates. Caps at 30 Hz. Best for static lower-thirds. Applies on next broadcast start.")
                ToggleSwitch {
                    id: onDemandToggle
                    enabled: SettingsService.useHeadlessNdi
                    opacity: SettingsService.useHeadlessNdi ? 1.0 : 0.45
                    value: SettingsService.ndiOnDemand
                    onToggled: SettingsService.ndiOnDemand = !SettingsService.ndiOnDemand
                }
            }

            Item { Layout.fillWidth: true; Layout.preferredHeight: Theme.space.xl }
        }
    }
}
