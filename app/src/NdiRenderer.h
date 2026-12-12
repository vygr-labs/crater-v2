// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2024-2026 Eyetu Kingsley. Part of Crater, see LICENSE and NOTICE.

#pragma once

#include <QImage>
#include <QObject>

#include <memory>

class QQmlEngine;

namespace crater {

// Headless NDI render path. Builds a QQuickRenderControl-driven scene graph
// that renders ProjectionScene (outputKind = the NDI output's id, "ndi" for
// the built-in one) directly into a QRhiTexture we own, then async-reads back
// BGRA pixels for that output's NdiSender. One renderer per NDI output.
//
// Why headless rather than the legacy "hidden Item inside the main window +
// grabToImage" path: capture reliability. grabToImage requires a live render
// context on the source QQuickWindow; the Windows compositor doesn't reliably
// allocate one for offscreen windows (the bug that motivated this rewrite).
// A self-managed QRhi pipeline removes the OS-window dependency entirely.
// See qt/docs/render-pipeline-decouple.md for full rationale.
//
// Construction is cheap (Qt objects only, no GPU work) so the instance can
// live as long as the app. start() does the QRhi init + render target
// allocation; stop() symmetrically tears those down. The renderer can be
// stopped and started repeatedly without leaking GPU memory.
//
// Threading: GUI thread only. QQuickRenderControl runs synchronously on
// the calling thread. We trigger render() from a QTimer. Async readback
// is handled via QRhi's resource-update batch — completion fires on the
// next beginFrame().
class NdiRenderer : public QObject
{
    Q_OBJECT
    Q_PROPERTY(bool available READ isAvailable NOTIFY availableChanged)
    Q_PROPERTY(int  framerate READ framerate  NOTIFY framerateChanged)

public:
    // `engine` is the main app's QQmlApplicationEngine. We share it (rather
    // than spinning up a second engine) so the Crater singletons —
    // ProjectionService, SettingsService, AppState, ThemeService — resolve
    // to the same instances the main UI sees. A separate engine would yield
    // singleton duplicates and the NDI scene would diverge from live state.
    NdiRenderer(QQmlEngine* engine, const QString& outputId, QObject* parent = nullptr);
    ~NdiRenderer() override;

    // True between successful start() and matching stop(). Used by
    // NdiService::start() to decide between the headless path and the
    // legacy grabToImage fallback.
    bool isAvailable() const;

    bool isRunning() const;

    // Effective tick rate in Hz. Adaptive scheduler (Phase D) demotes
    // between 60 and 30 based on observed paint cost.
    int framerate() const;

    // Begin rendering. Allocates the QRhi texture target, initialises the
    // render control, and starts the render tick. Returns true on success;
    // false if QRhi init failed (in which case isAvailable() stays false
    // and the caller should fall back to the legacy path).
    Q_INVOKABLE bool start();

    // Stop rendering and release GPU resources. Safe to call when not
    // running. Flushes any in-flight readbacks before destroying textures
    // so the GPU never holds a dangling reference.
    Q_INVOKABLE void stop();

    // Scene hints, applied at once. Blank fades the scene to nothing (the
    // sender empties the frames regardless; this only saves the drawing).
    // Stills-only sets ProjectionScene.stillsOnly: video held on one frame,
    // no theme motion, cuts instead of fades. See NdiSender.h.
    void setBlank(bool blank);
    void setStillsOnly(bool on);

    // On-demand cadence: draw only after the scene changes, re-send the last
    // frame as a keepalive between changes, 30 Hz cap. Read by start() and
    // applied immediately when already running.
    void setOnDemand(bool on);

signals:
    void availableChanged();
    void framerateChanged();

    // Emitted on the GUI thread after each successful async readback, and
    // again for the on-demand keepalive. The QImage is the raw readback,
    // wrapped without a copy: Format_RGBA8888_Premultiplied (R-G-B-A bytes,
    // colour premultiplied by alpha), read-only, and shared with the
    // renderer's keepalive copy, so consumers that write to it detach.
    // `bottomUp` is true when the rows are stored bottom-up (OpenGL). The
    // byte swap, flip and straight alpha for NDI's BGRA are the consumer's
    // job (NdiService, on its send thread).
    void frameReady(const QImage& image, bool bottomUp);

private slots:
    void renderTick();

private:
    // Adds one tick's cost to the adaptive scheduler and re-evaluates the
    // framerate (60 <-> 30 Hz).
    void recordTickCost(qint64 elapsedMs);

    struct Impl;
    std::unique_ptr<Impl> m_impl;
};

}  // namespace crater
