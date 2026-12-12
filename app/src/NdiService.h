// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2024-2026 Eyetu Kingsley. Part of Crater, see LICENSE and NOTICE.

#pragma once

#include <QObject>
#include <QString>
#include <QStringList>
#include <QUrl>

#include <memory>

class QQmlEngine;
class QQuickItem;
class QQuickWindow;

namespace crater {

class NdiRenderer;
class NdiSender;
struct NdiRuntime;

// NDI broadcast — loads the NDI runtime and runs one NdiSender per NDI
// output in the OutputService registry (the built-in "ndi" plus any the
// operator adds in Settings > NDI). Each sender renders its own scene and
// pushes it onto the local network as its own source; see NdiSender.h.
//
// Lives in the app layer (not crater-core) because pixel capture requires
// Qt6::Quick (QQuickWindow::grabWindow), and crater-core deliberately stays
// Qt6::Quick-free. The companion services here (FileDialogService,
// MediaPlaybackService, VideoThumbnailer) follow the same pattern.
//
// Runtime loading: `Processing.NDI.Lib.x64.dll` (Windows), `libndi.dylib`
// (macOS) or `libndi.so.6` (Linux) is dynamically loaded via QLibrary at
// construction. If absent (NDI Tools not installed),
// `available` stays false and start() refuses; the Settings dialog reflects
// that via `diagnostic`. We never link against the NDI SDK at build time —
// the ABI we need is mirrored in src/NdiAbi.h.
//
// Capture paths — each sender's start() picks one based on the QSettings
// flag `Settings/useHeadlessNdi` (default true):
//   • Headless (preferred): consume frames from NdiRenderer::frameReady,
//     which renders ProjectionScene into a QRhiTexture via
//     QQuickRenderControl and async-reads back premultiplied R-G-B-A
//     pixels. No OS window dependency; runs at 60 Hz adaptive (drops to
//     30 Hz under sustained paint-cost pressure). See
//     qt/docs/render-pipeline-decouple.md.
//   • Legacy (fallback, built-in output only): `setSourceWindow
//     (QQuickWindow*)` registers a projection window; a 30 Hz QTimer calls
//     grabToImage() on it. Used when the headless renderer is disabled by
//     setting or when its start() fails.
//
// The service-level properties keep their old meaning for the console:
// `sending` and the tally are true when any output's are, start() / stop()
// act on every output, and `streamName` is the built-in output's.
//
// Threading: all public API is invoked from the QML/UI thread. Each sender
// hands its frames to its own send thread, which does the pixel-format
// conversion, scaling and the NDI send off the UI thread.
class NdiService : public QObject
{
    Q_OBJECT

    // True when the NDI runtime library loaded
    // successfully AND initialised. Drives the dialog's "is this section
    // operable" guard.
    Q_PROPERTY(bool    available    READ available    NOTIFY availableChanged)
    // True while ANY NDI output is broadcasting. The top bar button, the
    // overdue chip and the projection window's keep-alive read this.
    Q_PROPERTY(bool    sending      READ sending      NOTIFY sendingChanged)
    // Blank-the-broadcast flag — session-scoped, defaults false, and shared
    // by every NDI output (one "Hide NDI" button in the top bar). When true,
    // each send thread replaces its outgoing frame with an empty one
    // (transparent in BGRA; BGRX and UYVY go out opaque black), regardless
    // of which capture pipeline (legacy grabToImage / headless QRhi) is
    // active. Intercepting at the send boundary makes this bullet-proof:
    // every NDI source path funnels through NdiSender::queueFrame(). Scene-
    // level QML opacity bindings would only catch a subset.
    Q_PROPERTY(bool    blank        READ blank        WRITE setBlank NOTIFY blankChanged)
    // The built-in output's source name. Kept here so existing bindings keep
    // working; each output's own name is on its NdiSender.
    Q_PROPERTY(QString streamName   READ streamName   WRITE setStreamName NOTIFY streamNameChanged)
    // Human-readable status. "NDI Tools not installed", "NDI runtime ready",
    // "Broadcasting as 'Crater Live'", etc. Surfaced verbatim in the
    // NdiSection caption so the operator always knows the actual state.
    Q_PROPERTY(QString diagnostic   READ diagnostic   NOTIFY diagnosticChanged)
    // Tally state, true when ANY output's receivers report it. onProgram =
    // "I have this source on-air"; onPreview = "I'm previewing this source
    // for an upcoming take". Each NdiSender carries its own as well.
    Q_PROPERTY(bool    onProgram    READ onProgram    NOTIFY onProgramChanged)
    Q_PROPERTY(bool    onPreview    READ onPreview    NOTIFY onPreviewChanged)
    // NDI's own download for this platform's runtime installer. Settings
    // > NDI offers it when `available` is false; the runtime is NDI's
    // proprietary library, so Crater links to it instead of bundling it.
    Q_PROPERTY(QUrl    runtimeDownloadUrl READ runtimeDownloadUrl CONSTANT)
    // Ids of the NDI outputs that have a sender, built-in "ndi" first.
    Q_PROPERTY(QStringList outputIds READ outputIds NOTIFY outputIdsChanged)

public:
    explicit NdiService(QObject* parent = nullptr);
    ~NdiService() override;

    bool    available() const;
    bool    sending() const;
    bool    blank() const;
    void    setBlank(bool b);
    QString streamName() const;
    QString diagnostic() const;
    bool    onProgram() const;
    bool    onPreview() const;
    QUrl    runtimeDownloadUrl() const;
    QStringList outputIds() const;

    void setStreamName(const QString& name);

    // The runtime's entry points, for the senders. Null until available.
    const NdiRuntime* runtime() const;

    // Looks for the runtime again when it was missing, so an install made
    // while Crater is open takes effect without a restart. Also runs on its
    // own each time Crater comes back to the foreground. Returns `available`.
    Q_INVOKABLE bool recheckRuntime();

    // Start every NDI output that is included (see NdiSender::included); the
    // built-in one when none is. Returns true if at least one started. Used
    // by the top bar button and "Start NDI when Crater opens".
    Q_INVOKABLE bool start();

    // Stop every NDI output. Safe to call when nothing is sending.
    Q_INVOKABLE void stop();

    // The sender for an NDI output id, or null for an id that isn't one.
    // QML binds to its properties; the object stays owned by NdiService.
    Q_INVOKABLE QObject* sender(const QString& outputId) const;

    // A free source name for a new output: "Crater Live 2", "Crater Live 3"…
    Q_INVOKABLE QString suggestStreamName() const;

    // Wire the projection window the built-in output's legacy capture uses.
    Q_INVOKABLE void setSourceWindow(QQuickWindow* window);
    Q_INVOKABLE void setSourceItem(QQuickItem* item);

    // The QML engine the headless scenes are created in. Builds the built-in
    // output's renderer right away (as Crater always has at launch); added
    // outputs build theirs on first start. releaseEngine() stops everything
    // and destroys the renderers, and must run before the engine is
    // destroyed: their scenes live in it.
    void setEngine(QQmlEngine* engine);
    void releaseEngine();

    // Bring the senders in line with the NDI outputs in the registry: make a
    // sender for each new id, and stop and drop the ones whose output was
    // removed (forgetting their saved settings). "ndi" always exists.
    void syncOutputs(const QStringList& ndiOutputIds);

signals:
    void availableChanged();
    void sendingChanged();
    void blankChanged();
    void streamNameChanged();
    void diagnosticChanged();
    void onProgramChanged();
    void onPreviewChanged();
    void outputIdsChanged();

private:
    bool loadRuntime(bool verbose);
    NdiSender* addSender(const QString& outputId);
    NdiSender* mainSender() const;
    // Re-derive the aggregate sending / tally / diagnostic from the senders
    // and emit what changed.
    void refreshAggregate();

    struct Impl;
    std::unique_ptr<Impl> m_impl;
};

}  // namespace crater
