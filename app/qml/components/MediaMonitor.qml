// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2024-2026 Eyetu Kingsley. Part of Crater, see LICENSE and NOTICE.

import QtQuick
import QtQuick.Window
import QtMultimedia
import Crater

// Reusable media monitor — renders an image or a video at the caller's
// geometry, honoring a fit mode (contain / cover / stretch) and an optional
// normalized crop sub-region. Used by the projection scene, the Preview /
// Live mini-monitors (via ThemedMonitor), and LogoView.
//
// Fit + crop:
//   • fitMode picks how the frame maps to this monitor: "contain"
//     (PreserveAspectFit, letterbox), "cover" (PreserveAspectCrop, fill +
//     clip overflow), or "stretch" (Stretch, aspect ignored). The sentinel
//     "default" resolves to SettingsService.mediaDefaultFit so callers can
//     pass a media item's own fit_mode straight through.
//   • cropRect is a normalized 0..1 sub-region applied BEFORE fit. Identity
//     {0,0,1,1} = whole frame. Images clip via Image.sourceClipRect (exact,
//     crisp). Video has no clip-rect in Qt 6, so a cropped video is rendered
//     through an oversized, offset, clipped VideoOutput that maps the chosen
//     sub-rect onto the monitor (fills the crop box; fit is a no-op once
//     cropped — the crop rectangle defines the framing).
//
// Performance contract:
//   • Videos go through the shared MediaPlaybackService. When two surfaces
//     point at the same source URL — the common case once the operator has
//     gone live — the service runs ONE QMediaPlayer + sink and broadcasts
//     each decoded frame to every attached VideoOutput sink.
//   • Image.sourceSize binds to (width × Screen.devicePixelRatio) so a 4K
//     JPEG decodes only to the resolution actually shown. (The cropped image
//     branch decodes at natural size so its sourceClipRect stays exact.)
//   • The Loader gate keeps non-media items free of any Image or VideoOutput.
//   • Token lifecycle: created on path/kind change, destroyed on the
//     component's destruction or when the path empties. No grace period.
//
// Audio model:
//   • The shared player's audio is muted iff NO subscriber wants audio.
//   • Preview always says "muted: true"; Live says "muted: false" unless the
//     item is force-muted. When both subscribe to the same URL the bus is
//     driven once — no double-routing risk.
//
// Why this design (and not VideoOutput.videoSink binding):
//   In Qt 6 VideoOutput's videoSink is read-only — it creates its own
//   sink internally. The supported way to drive a VideoOutput from
//   shared decoded frames is to push them in via the public
//   QVideoSink::setVideoFrame slot. The service does that for every
//   attached output on every decoded frame.
Item {
    id: root

    // ── Inputs ──────────────────────────────────────────────────────────
    property string mediaKind: ""       // "image" | "video" | "" (inactive)
    property string mediaPath: ""       // absolute file path (no file:/// prefix)
    property bool   muted: true         // preview: true, live: false
    // "contain" | "cover" | "stretch" | "default" (→ SettingsService default).
    property string fitMode: "contain"
    // Normalized 0..1 crop sub-region, applied before fit. Identity = whole frame.
    property rect   cropRect: Qt.rect(0, 0, 1, 1)
    // Video only: restart at end (true) or play once + hold last frame (false).
    property bool   loop: true
    // Video only: hold on the first frame that arrives instead of playing.
    // An NDI output in stills-only mode sets it (NdiSender.h). The player
    // itself keeps running for every other screen showing the video.
    property bool   freeze: false
    // True once an uncropped image has finished decoding. LogoView waits on
    // it so a logo never fades in over an empty (black) frame.
    readonly property bool imageReady:
        mediaKind === "image" && !_cropped && loader.item !== null
        && loader.item.status === Image.Ready

    // True once the picture has decoded, or the video has its first frame
    // (or loading failed, so there is nothing to wait for). The projection
    // scene waits on this before fading new content in, so the audience
    // never watches a fade into black and then the media popping in.
    readonly property bool mediaReady:
        !_isMedia || (loader.item !== null && loader.item.loaded === true)

    readonly property bool _isMedia:
        mediaPath.length > 0 && (mediaKind === "image" || mediaKind === "video")

    readonly property bool _cropped:
        cropRect.x !== 0 || cropRect.y !== 0
        || cropRect.width !== 1 || cropRect.height !== 1

    // Resolve the effective fit token, mapping the "default" sentinel (and any
    // stray value) onto the global default so the render is always well-defined.
    function _effFit() {
        if (fitMode === "contain" || fitMode === "cover" || fitMode === "stretch")
            return fitMode
        return SettingsService.mediaDefaultFit
    }
    function _imgFill() {
        const f = _effFit()
        return f === "cover"   ? Image.PreserveAspectCrop
             : f === "stretch" ? Image.Stretch
                               : Image.PreserveAspectFit
    }
    function _voFill() {
        const f = _effFit()
        return f === "cover"   ? VideoOutput.PreserveAspectCrop
             : f === "stretch" ? VideoOutput.Stretch
                               : VideoOutput.PreserveAspectFit
    }

    // ── Shared-decoder subscription (videos only) ───────────────────────
    // sharedToken >= 0 when we hold an active subscription. activeUrl
    // tracks which URL we acquired against so we can detect "same URL
    // again" and skip the release/acquire churn.
    //
    // No leading underscore on the property names so QML's auto-generated
    // signal names (sharedTokenChanged) and handlers (onSharedTokenChanged)
    // stay clean — underscore-prefixed properties create awkward handler
    // names in Connections blocks.
    property int    sharedToken: -1
    property string activeUrl: ""

    function _videoUrl() {
        return (mediaKind === "video" && mediaPath.length > 0)
                   ? "file:///" + mediaPath
                   : ""
    }

    function _refreshToken() {
        const url = _videoUrl()
        if (sharedToken >= 0 && activeUrl === url) {
            // Same URL — just sync audio + loop preference instead of re-subbing.
            MediaPlaybackService.setWantsAudio(sharedToken, !muted)
            MediaPlaybackService.setLoop(sharedToken, loop)
            return
        }
        if (sharedToken >= 0) {
            MediaPlaybackService.release(sharedToken)
            sharedToken = -1
            activeUrl   = ""
        }
        if (url.length > 0) {
            sharedToken = MediaPlaybackService.acquire(url, !muted, loop)
            activeUrl   = url
        }
    }

    onMediaPathChanged: Qt.callLater(_refreshToken)
    onMediaKindChanged: Qt.callLater(_refreshToken)
    onMutedChanged: {
        // Cheap path — the service handles a mute flip without churning
        // the player.
        if (sharedToken >= 0) MediaPlaybackService.setWantsAudio(sharedToken, !muted)
    }
    onLoopChanged: {
        // Also cheap — updates the shared player's loop count in place.
        if (sharedToken >= 0) MediaPlaybackService.setLoop(sharedToken, loop)
    }
    Component.onCompleted: _refreshToken()
    Component.onDestruction: {
        if (sharedToken >= 0) MediaPlaybackService.release(sharedToken)
    }

    Loader {
        id: loader
        anchors.fill: parent
        active: root._isMedia
        sourceComponent: root.mediaKind === "video" ? videoComp
                       : root._cropped               ? imageCropComp
                                                     : imageComp
    }

    // ── Image branch (uncropped) ────────────────────────────────────────
    Component {
        id: imageComp
        Image {
            readonly property bool loaded: status === Image.Ready || status === Image.Error
            source: "file:///" + root.mediaPath
            fillMode: root._imgFill()
            asynchronous: true
            cache: true
            // Keep the last picture up while a new source or size decodes.
            // A projector layer reuses this Image when a new picture arrives
            // mid-fade, and the stage can resize at fade start; without it
            // either one blanks the frame to black until the decode lands.
            retainWhileLoading: true
            // DPR-aware texture cap. On a standard 280×158 mini-monitor
            // this decodes to ~280×158 pixels, not the 4K native of the
            // source — ~9× less memory + scanout work on Hi-DPI laptops
            // with 4K source images. width/height read 0 briefly during
            // initial layout; the 512×288 fallback covers that window.
            sourceSize.width:
                width  > 0 ? Math.ceil(width  * Screen.devicePixelRatio) : 512
            sourceSize.height:
                height > 0 ? Math.ceil(height * Screen.devicePixelRatio) : 288
        }
    }

    // ── Image branch (cropped) ──────────────────────────────────────────
    // sourceClipRect (Qt 6.6+) crops in source-PIXEL space, so the normalized
    // cropRect must be scaled by the source's NATURAL dimensions. Those can't be
    // read off the visible Image itself: once sourceClipRect is set, Image's
    // sourceSize reports the CLIPPED pixmap size (Qt returns the loaded pixmap's
    // size when sourceSize is unset), not the natural size — feeding that back
    // into the clip math shrinks the rect on every reload until it collapses to
    // nothing (a black frame). So a hidden, un-clipped probe Image carries the
    // true natural size and the visible Image clips against that. Combined with
    // the fit fillMode the cropped region maps onto the monitor (contain
    // letterboxes any aspect mismatch, cover fills + clips, stretch distorts).
    Component {
        id: imageCropComp
        Item {
            // Both decodes: the probe for the size, and the visible image,
            // which is a separate load because of its clip rect.
            readonly property bool loaded:
                (cropProbe.status === Image.Ready || cropProbe.status === Image.Error)
                && (cropShown.status === Image.Ready || cropShown.status === Image.Error)
            // Natural-size probe: no sourceSize cap, no clip, never painted. Its
            // implicit size IS the source's true pixel dimensions.
            Image {
                id: cropProbe
                source: "file:///" + root.mediaPath
                asynchronous: true
                cache: true
                visible: false
            }
            Image {
                id: cropShown
                anchors.fill: parent
                source: "file:///" + root.mediaPath
                fillMode: root._imgFill()
                asynchronous: true
                cache: true
                // Stay dark until the probe reports the natural size — the first
                // paint before the clip is computable would otherwise flash the
                // whole uncropped frame, briefly wrong on a live projection.
                visible: cropProbe.status === Image.Ready
                sourceClipRect: {
                    const nw = cropProbe.implicitWidth
                    const nh = cropProbe.implicitHeight
                    if (nw <= 0 || nh <= 0) return Qt.rect(0, 0, 0, 0)
                    const c = root.cropRect
                    return Qt.rect(c.x * nw, c.y * nh,
                                   c.width * nw, c.height * nh)
                }
            }
        }
    }

    // ── Video branch ────────────────────────────────────────────────────
    // VideoOutput owns its own QVideoSink (read-only in Qt 6). The service
    // pushes decoded frames into that sink via setVideoFrame. We attach on
    // creation + on token changes, detach on destruction.
    //
    // Crop: with no source-clip in Qt 6, an oversized + offset + clipped
    // VideoOutput does it. Sizing the output to (box / cropW) × (box / cropH)
    // and offsetting by -cropX/-cropY maps the normalized sub-rect exactly onto
    // the monitor; Stretch fills that oversized output. Aspect stays true when
    // the crop matches the video's aspect (the cropper's 16:9 lock on 16:9
    // footage) — an off-aspect crop of off-aspect footage distorts slightly.
    Component {
        id: videoComp
        Item {
            id: vwrap
            anchors.fill: parent
            clip: root._cropped

            // A video with transparency (an animated logo) goes through a
            // premultiplying layer so what's behind it shows through. See
            // shaders/premultiply.frag. On this wrapper rather than the
            // VideoOutput, so a cropped video's layer is the monitor's size,
            // not the oversized output's.
            layer.enabled: MediaPlaybackService.alphaRevision >= 0
                           && MediaPlaybackService.hasAlpha(root.activeUrl)
            // Scaled up on a big screen and far down in the monitors.
            layer.smooth: true
            layer.mipmap: true
            layer.effect: ShaderEffect {
                fragmentShader: "qrc:/crater/shaders/premultiply.frag.qsb"
            }

            // True once a frame from THIS item's player has arrived.
            // Attaching to a player that is already running pushes its
            // current frame straight away (MediaPlaybackService::
            // attachOutput). Keyed on the url, because the Loader keeps this
            // item when only the path changes and the old video's frames
            // must not count for the new one.
            property string _frameUrl: ""
            readonly property bool loaded: _frameUrl.length > 0
                                        && _frameUrl === root.activeUrl
                                        && root.activeUrl === root._videoUrl()
            Connections {
                target: vo.videoSink
                function onVideoFrameChanged() {
                    // An empty frame (sent on stop or a source change) has
                    // no size and doesn't count.
                    if (root.sharedToken >= 0 && vo.videoSink.videoSize.width > 0) {
                        vwrap._frameUrl = root.activeUrl
                        if (root.freeze) Qt.callLater(vwrap._hold)
                    }
                }
            }
            // Freeze: let go of the player once a frame is up. The sink keeps
            // the last frame it was given, so the picture stays. Deferred,
            // because this runs inside the player's loop over its outputs.
            function _hold() {
                if (root.freeze && vo.videoSink && vwrap._frameUrl === root.activeUrl)
                    MediaPlaybackService.detachOutput(vo.videoSink)
            }
            Connections {
                target: root
                function onFreezeChanged() {
                    // Thawed: pick the running video back up.
                    if (!root.freeze && root.sharedToken >= 0 && vo.videoSink)
                        MediaPlaybackService.attachOutput(root.sharedToken, vo.videoSink)
                    else if (root.freeze) vwrap._hold()
                }
            }

            VideoOutput {
                id: vo
                readonly property real _cw: Math.max(0.01, root.cropRect.width)
                readonly property real _ch: Math.max(0.01, root.cropRect.height)
                width:  root._cropped ? vwrap.width  / _cw : vwrap.width
                height: root._cropped ? vwrap.height / _ch : vwrap.height
                x: root._cropped ? -root.cropRect.x * width  : 0
                y: root._cropped ? -root.cropRect.y * height : 0
                fillMode: root._cropped ? VideoOutput.Stretch : root._voFill()

                // Re-attach whenever the upstream token changes (path swap
                // within the same kind). attachOutput is idempotent for
                // same-entry calls and moves the sink for cross-entry ones.
                Connections {
                    target: root
                    function onSharedTokenChanged() {
                        if (vo.videoSink) {
                            if (root.sharedToken >= 0) {
                                MediaPlaybackService.attachOutput(
                                    root.sharedToken, vo.videoSink)
                            } else {
                                MediaPlaybackService.detachOutput(vo.videoSink)
                            }
                        }
                    }
                }

                Component.onCompleted: {
                    if (root.sharedToken >= 0 && vo.videoSink) {
                        MediaPlaybackService.attachOutput(root.sharedToken, vo.videoSink)
                    }
                }
                Component.onDestruction: {
                    if (vo.videoSink) MediaPlaybackService.detachOutput(vo.videoSink)
                }
            }
        }
    }
}
