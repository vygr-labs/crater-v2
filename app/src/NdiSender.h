// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2024-2026 Eyetu Kingsley. Part of Crater, see LICENSE and NOTICE.

#pragma once

#include <QObject>
#include <QString>

#include <memory>

class QImage;
class QQmlEngine;
class QQuickItem;
class QQuickWindow;

namespace crater {

class NdiRenderer;
class NdiService;
struct NdiRuntime;

// One NDI source on the network, tied to one output in the OutputService
// registry ("ndi" for the built-in one, "ndi-2", "ndi-3"... for the ones the
// operator adds in Settings > NDI). Each sender owns everything a broadcast
// needs: the NDI send instance, its own headless renderer (a ProjectionScene
// with outputKind = this output's id, so it resolves this output's theme
// pins and transitions), a send thread and a tally thread. Two senders run
// side by side without sharing any per-frame state, which is what lets a
// church send a full-screen feed to the stream and a keyable lower third to
// the switcher at the same time.
//
// The runtime itself (the loaded library and its entry points) and the
// Blank switch are shared, and belong to NdiService.
//
// Persisted per output under QSettings "Ndi/<outputId>/…":
//   streamName  the source name receivers list
//   stillsOnly  the low-resource mode described below
//   included    whether NdiService::start() (the top bar button and "Start
//               NDI when Crater opens") brings this output up
//
// Stills only: the scene shows what is live without motion. Theme video
// backgrounds and video items hold one frame, theme animations stop, and
// slide changes cut instead of fading. The renderer then draws only when the
// slide changes and re-sends that frame a few times a second, so a sender
// that would otherwise render, read back and convert 1080p at up to 60 Hz
// does it once per slide. For a second feed whose job is words (a lower third
// for the stream, a confidence feed), that is nearly all of the CPU, GPU and
// network it would have cost.
//
// Threading: the public API is GUI-thread only, like NdiService's.
class NdiSender : public QObject
{
    Q_OBJECT
    Q_PROPERTY(QString outputId   READ outputId   CONSTANT)
    Q_PROPERTY(bool    sending    READ sending    NOTIFY sendingChanged)
    Q_PROPERTY(QString streamName READ streamName WRITE setStreamName NOTIFY streamNameChanged)
    Q_PROPERTY(bool    stillsOnly READ stillsOnly WRITE setStillsOnly NOTIFY stillsOnlyChanged)
    Q_PROPERTY(bool    included   READ included   WRITE setIncluded   NOTIFY includedChanged)
    Q_PROPERTY(QString diagnostic READ diagnostic NOTIFY diagnosticChanged)
    Q_PROPERTY(bool    onProgram  READ onProgram  NOTIFY onProgramChanged)
    Q_PROPERTY(bool    onPreview  READ onPreview  NOTIFY onPreviewChanged)

public:
    NdiSender(const QString& outputId, NdiService* service);
    ~NdiSender() override;

    QString outputId() const;
    bool    sending() const;
    QString streamName() const;
    bool    stillsOnly() const;
    bool    included() const;
    QString diagnostic() const;
    bool    onProgram() const;
    bool    onPreview() const;

    void setStreamName(const QString& name);
    void setStillsOnly(bool on);
    void setIncluded(bool on);

    Q_INVOKABLE bool start();
    Q_INVOKABLE void stop();

    // Legacy capture (grabToImage on a live window). Only the built-in "ndi"
    // output has one: Main.qml points it at the projection window or the
    // NdiCanvas. Every other output needs the headless renderer.
    void setSourceWindow(QQuickWindow* window);
    void setSourceItem(QQuickItem* item);

    // The QML engine the headless scene is created in. The renderer is built
    // on first start (the built-in output builds it at launch, as before) and
    // released by releaseRenderer(), which must run before the engine goes.
    void setEngine(QQmlEngine* engine);
    void ensureRenderer();
    void releaseRenderer();

    // NdiService calls this when Blank flips, so the scene can stop drawing
    // what the send thread is about to throw away.
    void applyBlank(bool blank);

    // Removes this output's saved settings. Used when the output is deleted.
    void forgetSettings();

signals:
    void sendingChanged();
    void streamNameChanged();
    void stillsOnlyChanged();
    void includedChanged();
    void diagnosticChanged();
    void onProgramChanged();
    void onPreviewChanged();

private:
    struct SendJob;
    void setDiagnostic(const QString& text);
    void captureFrame();
    void onHeadlessFrame(const QImage& image, bool bottomUp);
    void queueFrame(QImage image, bool bottomUp, bool overBlack, int rateN, int rateD);
    void sendLoop();
    void sendResolvedFrame(const SendJob& job);
    void tallyLoop();

    struct Impl;
    std::unique_ptr<Impl> m_impl;
};

}  // namespace crater
