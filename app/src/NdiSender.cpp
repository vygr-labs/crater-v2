// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2024-2026 Eyetu Kingsley. Part of Crater, see LICENSE and NOTICE.

#include "NdiSender.h"
#include "NdiAbi.h"
#include "NdiRenderer.h"
#include "NdiRuntime.h"
#include "NdiService.h"

#include <QByteArray>
#include <QCoreApplication>
#include <QDebug>
#include <QImage>
#include <QMetaObject>
#include <QPointer>
#include <QQuickItem>
#include <QQuickItemGrabResult>
#include <QQuickWindow>
#include <QSettings>
#include <QSharedPointer>
#include <QSize>
#include <QTimer>

#include <atomic>
#include <memory>
#include <condition_variable>
#include <mutex>
#include <optional>
#include <thread>

namespace crater {

namespace {

// Per-output settings live under "Ndi/<outputId>/". The built-in output's
// default name is the one Crater has always broadcast under, so receivers
// that already know "Crater Live" keep finding it.
QString settingKey(const QString& outputId, const char* leaf)
{
    return QStringLiteral("Ndi/%1/%2").arg(outputId, QLatin1String(leaf));
}

// Crater's machine-wide settings: the store SettingsService and
// OutputService write ("Voyager Labs" / "Crater"). Named explicitly because a
// bare QSettings() on macOS keys off the organisation DOMAIN and lands in a
// different plist, where Settings > NDI's choices never arrive.
std::unique_ptr<QSettings> craterSettings()
{
    return std::make_unique<QSettings>(QCoreApplication::organizationName(),
                                       QCoreApplication::applicationName());
}

// Status text. Kept in NdiService's translation context, where these
// strings lived before senders split out, so the existing catalogs still
// translate them; the new ones join that context too. Call sites wrap the
// text in QT_TRANSLATE_NOOP so lupdate still extracts it.
QString ndiTr(const char* text)
{
    return QCoreApplication::translate("crater::NdiService", text);
}

QString defaultStreamName(const QString& outputId)
{
    if (outputId == QStringLiteral("ndi")) return QStringLiteral("Crater Live");
    // "ndi-2" → "Crater Live 2". NdiService::suggestStreamName normally
    // picks the name before the sender exists; this is the fallback.
    const QString n = outputId.section(QLatin1Char('-'), 1);
    return n.isEmpty() ? QStringLiteral("Crater Live ") + outputId
                       : QStringLiteral("Crater Live ") + n;
}

}  // namespace

// One frame handed from the GUI thread to the send thread. `image` holds
// premultiplied colour in any 32-bit premultiplied format and may share its
// pixels with the renderer's keepalive copy, so the send thread only reads it.
struct NdiSender::SendJob
{
    QImage image;
    bool   bottomUp  = false;  // rows arrive bottom-up (OpenGL readback)
    bool   overBlack = true;   // BGRX/UYVY take the colour over black
    bool   blank     = false;  // send an empty frame instead
    int    rateN     = 60000;
    int    rateD     = 1001;
};

struct NdiSender::Impl
{
    QString     outputId;
    NdiService* service = nullptr;
    QQmlEngine* engine  = nullptr;

    // Active sender instance (nullptr when not broadcasting).
    NDIlib_send_instance_t sender = nullptr;
    // The runtime the instance came from. Held while sending so the send and
    // tally threads never reach back into NdiService.
    const NdiRuntime* rt = nullptr;

    // Q_PROPERTY-backing state.
    bool    sending    = false;
    QString streamName;
    bool    stillsOnly = false;
    bool    included   = true;
    QString diagnostic;
    bool    onProgram  = false;
    bool    onPreview  = false;

    // Legacy capture target (built-in output only) — set by
    // setSourceWindow() / setSourceItem(). See NdiService.h.
    QPointer<QQuickWindow> sourceWindow;
    QPointer<QQuickItem>   sourceItem;

    // Two-slot frame buffer ping-pong. NDIlib_send_send_video_async_v2
    // keeps the most-recently-sent buffer referenced until the NEXT call
    // for the same sender. We alternate slots so the buffer NDI is
    // currently consuming is never the one we're about to overwrite.
    QImage frameBuffers[2];
    int    activeBuffer = 0;

    // Broadcast format, resolved from Settings at start(). fourCC is the
    // direct 32-bit format for the BGRA/BGRX paths; packUyvy switches to the
    // 4:2:2 packer, which writes into uyvyBuffers[activeBuffer] — a second
    // ping-pong pair so the buffer NDI's async send still references stays
    // alive. targetSize, when valid, downscales each frame before send.
    NDIlib_FourCC_video_type_e ndiFourCC = NDIlib_FourCC_video_type_BGRA;
    bool       packUyvy  = false;
    QSize      targetSize;               // invalid → native (no downscale)
    QByteArray uyvyBuffers[2];

    // In-flight throttle for the legacy async grab path.
    bool   captureInFlight = false;
    QTimer captureTimer;

    // Headless capture. The renderer is this output's own (outputKind =
    // outputId); created by ensureRenderer(), destroyed by releaseRenderer().
    NdiRenderer*            renderer      = nullptr;
    bool                    usingHeadless = false;
    QMetaObject::Connection frameConnection;

    // Tally polling thread; see tallyLoop().
    std::thread       tallyThread;
    std::atomic<bool> tallyStop{false};

    // Send thread with a one-slot mailbox; see sendLoop().
    std::thread             sendThread;
    std::mutex              sendMutex;
    std::condition_variable sendCv;
    std::optional<SendJob>  pendingJob;
    bool                    sendStop = false;
};

NdiSender::NdiSender(const QString& outputId, NdiService* service)
    : QObject(service)
    , m_impl(std::make_unique<Impl>())
{
    m_impl->outputId = outputId;
    m_impl->service  = service;

    const auto s = craterSettings();
    m_impl->streamName = s->value(settingKey(outputId, "streamName"),
                                  defaultStreamName(outputId)).toString();
    m_impl->stillsOnly = s->value(settingKey(outputId, "stillsOnly"), false).toBool();
    m_impl->included   = s->value(settingKey(outputId, "included"), true).toBool();

    // Legacy capture timer — ~30 Hz. PreciseTimer because frame pacing
    // matters: drift here shows up as choppy playback in OBS.
    m_impl->captureTimer.setInterval(33);
    m_impl->captureTimer.setTimerType(Qt::PreciseTimer);
    connect(&m_impl->captureTimer, &QTimer::timeout,
            this, [this]() { captureFrame(); });
}

NdiSender::~NdiSender()
{
    stop();
    releaseRenderer();
}

QString NdiSender::outputId() const   { return m_impl->outputId; }
bool    NdiSender::sending() const    { return m_impl->sending; }
QString NdiSender::streamName() const { return m_impl->streamName; }
bool    NdiSender::stillsOnly() const { return m_impl->stillsOnly; }
bool    NdiSender::included() const   { return m_impl->included; }
QString NdiSender::diagnostic() const { return m_impl->diagnostic; }
bool    NdiSender::onProgram() const  { return m_impl->onProgram; }
bool    NdiSender::onPreview() const  { return m_impl->onPreview; }

void NdiSender::setDiagnostic(const QString& text)
{
    if (m_impl->diagnostic == text) return;
    m_impl->diagnostic = text;
    emit diagnosticChanged();
}

void NdiSender::setStreamName(const QString& name)
{
    const QString trimmed = name.trimmed();
    if (trimmed.isEmpty() || m_impl->streamName == trimmed) return;
    m_impl->streamName = trimmed;
    craterSettings()->setValue(settingKey(m_impl->outputId, "streamName"), trimmed);
    emit streamNameChanged();

    // Renaming a live stream requires tearing down + recreating the sender.
    // Receivers (OBS) see this as the source disappearing + reappearing —
    // acceptable for a settings tweak.
    if (m_impl->sending) {
        stop();
        start();
    }
}

void NdiSender::setStillsOnly(bool on)
{
    if (m_impl->stillsOnly == on) return;
    m_impl->stillsOnly = on;
    craterSettings()->setValue(settingKey(m_impl->outputId, "stillsOnly"), on);
    // Takes effect at once: the scene drops (or regains) its motion on the
    // next tick, and the renderer switches cadence without a restart.
    if (m_impl->renderer) {
        m_impl->renderer->setStillsOnly(on);
        const bool onDemand = on || craterSettings()
            ->value(QStringLiteral("Settings/ndiOnDemand"), false).toBool();
        m_impl->renderer->setOnDemand(onDemand);
    }
    emit stillsOnlyChanged();
}

void NdiSender::setIncluded(bool on)
{
    if (m_impl->included == on) return;
    m_impl->included = on;
    craterSettings()->setValue(settingKey(m_impl->outputId, "included"), on);
    emit includedChanged();
}

void NdiSender::forgetSettings()
{
    craterSettings()->remove(QStringLiteral("Ndi/") + m_impl->outputId);
}

void NdiSender::setSourceWindow(QQuickWindow* window) { m_impl->sourceWindow = window; }
void NdiSender::setSourceItem(QQuickItem* item)       { m_impl->sourceItem = item; }

void NdiSender::setEngine(QQmlEngine* engine) { m_impl->engine = engine; }

void NdiSender::ensureRenderer()
{
    if (m_impl->renderer || !m_impl->engine) return;
    m_impl->renderer = new NdiRenderer(m_impl->engine, m_impl->outputId, this);
    m_impl->renderer->setStillsOnly(m_impl->stillsOnly);
    m_impl->renderer->setBlank(m_impl->service->blank());
}

void NdiSender::releaseRenderer()
{
    if (!m_impl->renderer) return;
    if (m_impl->usingHeadless) stop();
    delete m_impl->renderer;
    m_impl->renderer = nullptr;
}

void NdiSender::applyBlank(bool blank)
{
    if (m_impl->renderer) m_impl->renderer->setBlank(blank);
}

bool NdiSender::start()
{
    const NdiRuntime* rt = m_impl->service->runtime();
    if (!rt) {
        setDiagnostic(m_impl->service->diagnostic());
        return false;
    }
    if (m_impl->sending) return true;

    const bool isBuiltin = m_impl->outputId == QStringLiteral("ndi");

    // Decide capture path. Read the flags from Crater's settings store
    // directly so we don't take a hard dependency on SettingsService (which
    // is a QML singleton, not a C++ one accessible here). Defaults match
    // SettingsService's compiled-in ones.
    const auto settingsStore = craterSettings();
    QSettings& settings = *settingsStore;
    const bool wantHeadless = settings
        .value(QStringLiteral("Settings/useHeadlessNdi"), true).toBool();
    const bool onDemand = m_impl->stillsOnly || settings
        .value(QStringLiteral("Settings/ndiOnDemand"), false).toBool();

    bool useHeadless = false;
    if (wantHeadless) {
        ensureRenderer();
        if (m_impl->renderer) {
            m_impl->renderer->setStillsOnly(m_impl->stillsOnly);
            m_impl->renderer->setOnDemand(onDemand);
            if (m_impl->renderer->start()) {
                useHeadless = true;
            } else {
                qWarning().noquote() << "NDI" << m_impl->outputId
                                     << ": headless renderer start() failed";
            }
        }
    }

    // The legacy path re-photographs a live window, and only the built-in
    // output has one to photograph. Every added output brings its own scene,
    // which only the headless renderer can draw.
    if (!useHeadless) {
        if (!isBuiltin) {
            setDiagnostic(wantHeadless
                ? ndiTr(QT_TRANSLATE_NOOP("crater::NdiService", "This output's renderer could not start on this computer's graphics."))
                : ndiTr(QT_TRANSLATE_NOOP("crater::NdiService", "This output needs the headless renderer (Settings > NDI > Rendering).")));
            return false;
        }
        if (!m_impl->sourceWindow) {
            setDiagnostic(ndiTr(QT_TRANSLATE_NOOP("crater::NdiService", "NDI: no projection window registered")));
            return false;
        }
        qWarning() << "NDI: falling back to legacy grabToImage path";
    }

    NDIlib_send_create_t create = {};
    const QByteArray name = m_impl->streamName.toUtf8();
    create.p_ndi_name  = name.constData();
    create.p_groups    = nullptr;     // default group only — most receivers
    create.clock_video = true;        // let NDI rate-limit our sends
    create.clock_audio = false;

    m_impl->sender = rt->send_create(&create);
    if (!m_impl->sender) {
        if (useHeadless) m_impl->renderer->stop();
        setDiagnostic(ndiTr(QT_TRANSLATE_NOOP("crater::NdiService", "NDI sender creation failed")));
        return false;
    }

    m_impl->rt              = rt;
    m_impl->sending         = true;
    m_impl->usingHeadless   = useHeadless;
    m_impl->activeBuffer    = 0;       // reset ping-pong
    m_impl->captureInFlight = false;   // clean slate after a previous stop

    // Resolve broadcast format + resolution from Settings, shared by every
    // output. Snapshot here so the frame builders don't re-read per frame; a
    // change applies on the next broadcast (re)start. Unknown values fall
    // back to the original fixed path (BGRA, native).
    {
        const QString fmt = settings
            .value(QStringLiteral("Settings/ndiPixelFormat"), QStringLiteral("bgra"))
            .toString().toLower();
        m_impl->packUyvy  = (fmt == QStringLiteral("uyvy"));
        m_impl->ndiFourCC = (fmt == QStringLiteral("bgrx"))
                                ? NDIlib_FourCC_video_type_BGRX
                                : NDIlib_FourCC_video_type_BGRA;

        const QString res = settings
            .value(QStringLiteral("Settings/ndiResolution"), QStringLiteral("native"))
            .toString().toLower();
        m_impl->targetSize = (res == QStringLiteral("720p")) ? QSize(1280, 720) : QSize();
    }

    // The send thread reads the sender and the format snapshot above, so it
    // starts only once they are final. stop() joins it before either changes.
    {
        std::lock_guard<std::mutex> lock(m_impl->sendMutex);
        m_impl->sendStop = false;
        m_impl->pendingJob.reset();
    }
    m_impl->sendThread = std::thread([this]() { sendLoop(); });

    if (useHeadless) {
        m_impl->frameConnection = connect(
            m_impl->renderer, &NdiRenderer::frameReady,
            this, [this](const QImage& img, bool bottomUp) {
                onHeadlessFrame(img, bottomUp);
            });
    } else {
        m_impl->captureTimer.start();
    }

    // Tally polling, only when the runtime has get_tally. The thread
    // terminates within 100ms of tallyStop being set.
    if (rt->send_get_tally) {
        m_impl->tallyStop.store(false);
        m_impl->tallyThread = std::thread([this]() { tallyLoop(); });
    }

    setDiagnostic(ndiTr(QT_TRANSLATE_NOOP("crater::NdiService", "Broadcasting on local network as \"%1\"")).arg(m_impl->streamName));
    emit sendingChanged();
    qInfo().noquote() << "NDI" << m_impl->outputId << ": broadcasting as"
                      << m_impl->streamName << "via"
                      << (useHeadless ? "headless renderer" : "legacy grabToImage")
                      << "path" << (m_impl->stillsOnly ? "(stills only)" : "");
    return true;
}

void NdiSender::stop()
{
    if (!m_impl->sending) return;

    // Tear down the capture path we actually used (set in start()).
    if (m_impl->usingHeadless) {
        QObject::disconnect(m_impl->frameConnection);
        if (m_impl->renderer) m_impl->renderer->stop();
    } else {
        m_impl->captureTimer.stop();
    }

    // Tally thread first: its loop calls get_tally(sender), which would
    // crash on a freed instance.
    m_impl->tallyStop.store(true);
    if (m_impl->tallyThread.joinable()) m_impl->tallyThread.join();

    if (m_impl->onProgram) { m_impl->onProgram = false; emit onProgramChanged(); }
    if (m_impl->onPreview) { m_impl->onPreview = false; emit onPreviewChanged(); }

    // Join the send thread BEFORE destroying the sender, for the same reason.
    // A frame still waiting in the mailbox is dropped.
    {
        std::lock_guard<std::mutex> lock(m_impl->sendMutex);
        m_impl->sendStop = true;
        m_impl->pendingJob.reset();
    }
    m_impl->sendCv.notify_one();
    if (m_impl->sendThread.joinable()) m_impl->sendThread.join();

    if (m_impl->sender && m_impl->rt) m_impl->rt->send_destroy(m_impl->sender);
    m_impl->sender = nullptr;
    m_impl->rt     = nullptr;
    // Release the held buffers — NDI no longer references them.
    m_impl->frameBuffers[0] = QImage();
    m_impl->frameBuffers[1] = QImage();
    m_impl->uyvyBuffers[0]  = QByteArray();
    m_impl->uyvyBuffers[1]  = QByteArray();

    m_impl->sending       = false;
    m_impl->usingHeadless = false;
    setDiagnostic(QString());
    emit sendingChanged();
    qInfo().noquote() << "NDI" << m_impl->outputId << ": broadcast stopped";
}

void NdiSender::captureFrame()
{
    if (!m_impl->sending || !m_impl->sourceWindow || !m_impl->sender) return;

    // Skip if a previous grab is still pending — natural backpressure that
    // keeps capture requests from queuing faster than the render serves.
    if (m_impl->captureInFlight) return;

    // Prefer the canvas-native render item, so NDI broadcasts full 1920×1080
    // however small the visible projection window is.
    QQuickItem* root = m_impl->sourceItem
        ? m_impl->sourceItem.data()
        : m_impl->sourceWindow->contentItem();
    if (!root) return;

    auto result = root->grabToImage();
    if (!result) return;

    m_impl->captureInFlight = true;

    // Qt::SingleShotConnection is critical: without it the connection keeps
    // the lambda, and with it the captured grab result, alive forever — at
    // 30 Hz and ~8 MB per 1080p frame that leaked ~240 MB/s.
    connect(result.data(), &QQuickItemGrabResult::ready, this, [this, result]() {
        m_impl->captureInFlight = false;
        if (!m_impl->sending || !m_impl->sender) return;
        QImage img = result->image();
        if (img.isNull()) return;
        // overBlack=false: this path has always sent BGRX and UYVY the
        // straight colour. 30000/1001 (29.97) is its advertised rate.
        queueFrame(std::move(img), /*bottomUp*/ false, /*overBlack*/ false,
                   30000, 1001);
    }, Qt::SingleShotConnection);
}

// The two byte orders the send thread reads: RGBA8888 (R,G,B,A in memory,
// the renderer's readback) and ARGB32 (B,G,R,A on little-endian). Anything
// else is converted to ARGB32_Premultiplied first.
static bool isRgbaOrder(const QImage& img)
{
    return img.format() == QImage::Format_RGBA8888_Premultiplied
        || img.format() == QImage::Format_RGBA8888;
}

// Source row for output row y, so bottom-up rows read out top-down.
static const uchar* sourceRow(const QImage& img, int y, bool bottomUp)
{
    return img.constScanLine(bottomUp ? img.height() - 1 - y : y);
}

// Pack a 32-bit image in either byte order into UYVY 4:2:2, flipping rows if
// bottomUp. The alpha byte is ignored, so premultiplied input goes out as the
// frame composited over black and straight input as the colour alone.
// Two horizontal pixels share one U/V pair (averaged); each keeps its own
// luma. BT.709 limited-range coefficients (video range 16–235 luma), scaled
// by 256. UYVY byte order per pixel-pair: U, Y0, V, Y1.
static void packToUyvy(const QImage& img, bool bottomUp, QByteArray& out)
{
    const int w = img.width();
    const int h = img.height();
    if (w <= 0 || h <= 0) { out.clear(); return; }
    const int stride = w * 2;                 // 2 bytes per pixel
    out.resize(stride * h);                   // no-op once capacity is reached
    auto* dstBase = reinterpret_cast<uint8_t*>(out.data());
    const int rOff = isRgbaOrder(img) ? 0 : 2;
    const int bOff = 2 - rOff;

    auto clamp8 = [](int v) -> uint8_t {
        return uint8_t(v < 0 ? 0 : (v > 255 ? 255 : v));
    };

    for (int y = 0; y < h; ++y) {
        const uchar* src = sourceRow(img, y, bottomUp);
        uint8_t* d = dstBase + y * stride;
        for (int x = 0; x < w; x += 2) {
            const int r0 = src[4 * x + rOff];
            const int g0 = src[4 * x + 1];
            const int b0 = src[4 * x + bOff];
            const int x1 = (x + 1 < w) ? (x + 1) : x;   // clamp odd last column
            const int r1 = src[4 * x1 + rOff];
            const int g1 = src[4 * x1 + 1];
            const int b1 = src[4 * x1 + bOff];

            const int y0 = clamp8((( 47 * r0 + 157 * g0 + 16 * b0) >> 8) + 16);
            const int y1 = clamp8((( 47 * r1 + 157 * g1 + 16 * b1) >> 8) + 16);
            const int ra = (r0 + r1) >> 1, ga = (g0 + g1) >> 1, ba = (b0 + b1) >> 1;
            const int u  = clamp8(((-26 * ra -  87 * ga + 112 * ba) >> 8) + 128);
            const int v  = clamp8((( 112 * ra - 102 * ga -  10 * ba) >> 8) + 128);

            d[0] = uint8_t(u);
            d[1] = uint8_t(y0);
            d[2] = uint8_t(v);
            d[3] = uint8_t(y1);
            d += 4;
        }
    }
}

// Copy a 32-bit image in either byte order into BGRX memory, which NDI
// defines as "blue, green, red, 255", flipping rows if bottomUp. One pass.
// Writes into `out`, reusing its pixels when it is an unshared RGB32 image of
// the right size (the ping-pong slot NDI has released), so a steady stream
// doesn't allocate and page in a fresh 8 MB buffer every frame.
static void toOpaqueBgrx(const QImage& img, bool bottomUp, QImage& out)
{
    if (out.size() != img.size() || out.format() != QImage::Format_RGB32 || !out.isDetached())
        out = QImage(img.size(), QImage::Format_RGB32);   // 0xffRRGGBB = B,G,R,255
    if (out.isNull()) return;
    const bool rgba = isRgbaOrder(img);
    const int w = out.width();
    for (int y = 0; y < out.height(); ++y) {
        const auto* s = reinterpret_cast<const quint32*>(sourceRow(img, y, bottomUp));
        auto* d = reinterpret_cast<quint32*>(out.scanLine(y));
        if (rgba) {
            // R,G,B,A bytes read little-endian as 0xAABBGGRR: swap R and B.
            for (int x = 0; x < w; ++x) {
                const quint32 v = s[x];
                d[x] = 0xff000000u | ((v & 0xffu) << 16) | (v & 0xff00u) | ((v >> 16) & 0xffu);
            }
        } else {
            for (int x = 0; x < w; ++x) d[x] = s[x] | 0xff000000u;
        }
    }
}


void NdiSender::queueFrame(QImage image, bool bottomUp, bool overBlack,
                           int rateN, int rateD)
{
    SendJob job;
    job.image     = std::move(image);
    job.bottomUp  = bottomUp;
    job.overBlack = overBlack;
    job.blank     = m_impl->service->blank();
    job.rateN     = rateN;
    job.rateD     = rateD;
    {
        std::lock_guard<std::mutex> lock(m_impl->sendMutex);
        m_impl->pendingJob = std::move(job);   // replaces a frame not yet taken
    }
    m_impl->sendCv.notify_one();
}

void NdiSender::sendLoop()
{
    for (;;) {
        SendJob job;
        {
            std::unique_lock<std::mutex> lock(m_impl->sendMutex);
            m_impl->sendCv.wait(lock, [this]() {
                return m_impl->sendStop || m_impl->pendingJob.has_value();
            });
            if (m_impl->sendStop) return;
            job = std::move(*m_impl->pendingJob);
            m_impl->pendingJob.reset();
        }
        sendResolvedFrame(job);
    }
}

void NdiSender::sendResolvedFrame(const SendJob& job)
{
    // Runs on the send thread. `job.image` holds premultiplied colour and
    // may share pixels with the renderer's keepalive copy, so nothing here
    // writes to it: every step produces a new image.
    //
    // Only BGRA carries alpha, and NDI's BGRA is straight alpha, so it
    // divides the alpha back out. BGRX and UYVY ignore alpha. For the
    // headless renderer (overBlack) they take the premultiplied colour,
    // which is the frame over black, the same pixels that renderer sent when
    // it drew on opaque black. The legacy grab (not overBlack) sends them
    // the straight colour, as it always has.
    const QSize outSize = m_impl->targetSize.isValid() ? m_impl->targetSize
                                                       : job.image.size();
    const bool bgra = !m_impl->packUyvy
                   && m_impl->ndiFourCC == NDIlib_FourCC_video_type_BGRA;
    bool bottomUp = job.bottomUp;

    QImage img = job.image;
    if (job.blank || img.isNull()) {
        // Zeroed premultiplied pixels: transparent in BGRA, and black once
        // BGRX/UYVY drop the alpha.
        img = QImage(outSize, QImage::Format_ARGB32_Premultiplied);
        img.fill(0);
        bottomUp = false;
    } else if (img.size() != outSize) {
        // Scaling premultiplied is what filters edges correctly, and Qt's
        // smooth scaler returns premultiplied anyway. The converted copy is
        // ours, so flip it in place first and the steps below see top-down
        // rows.
        img = img.convertToFormat(QImage::Format_ARGB32_Premultiplied);
        if (bottomUp) img.flip(Qt::Vertical);
        bottomUp = false;
        img = img.scaled(outSize, Qt::IgnoreAspectRatio, Qt::SmoothTransformation);
    }
    if (img.isNull()) return;   // allocation failed; skip this frame

    if (bgra || !job.overBlack) {
        // Straight colour: BGRA always, BGRX/UYVY on the legacy path. One
        // pass from either premultiplied byte order.
        img = img.convertToFormat(QImage::Format_ARGB32);
        if (bottomUp) img.flip(Qt::Vertical);   // fresh copy, flips in place
        bottomUp = false;
    } else if (!isRgbaOrder(img) && img.format() != QImage::Format_ARGB32_Premultiplied) {
        img = img.convertToFormat(QImage::Format_ARGB32_Premultiplied);
    }
    if (img.isNull()) return;

    // Fill the other ping-pong slot so we never overwrite the buffer NDI is
    // still reading from (the previous send's). NDI releases that one when
    // we issue this send. activeBuffer only moves once a send is certain, or
    // a skipped frame would point the next one at the slot NDI still holds.
    const int slot = m_impl->activeBuffer ^ 1;

    NDIlib_video_frame_v2_t frame = {};
    frame.xres                  = img.width();
    frame.yres                  = img.height();
    frame.frame_rate_N          = job.rateN;
    frame.frame_rate_D          = job.rateD;
    frame.picture_aspect_ratio  = img.height() > 0
        ? float(img.width()) / float(img.height())
        : 16.0f / 9.0f;
    frame.frame_format_type     = NDIlib_frame_format_type_progressive;
    frame.timecode              = 0;       // 0 = "synthesise on receive"
    frame.p_metadata            = nullptr;
    frame.timestamp             = 0;

    if (m_impl->packUyvy) {
        QByteArray& buf = m_impl->uyvyBuffers[slot];
        packToUyvy(img, bottomUp, buf);
        frame.FourCC               = NDIlib_FourCC_video_type_UYVY;
        frame.p_data               = reinterpret_cast<uint8_t*>(buf.data());
        frame.line_stride_in_bytes = img.width() * 2;
    } else {
        // BGRA is straight ARGB32 by now. BGRX gets its colour (over black
        // on the headless path, straight on the legacy one) with an opaque
        // 4th byte. Same B,G,R,A memory layout; only the FourCC differs.
        QImage& dst = m_impl->frameBuffers[slot];
        if (bgra) dst = img;
        else      toOpaqueBgrx(img, bottomUp, dst);
        if (dst.isNull()) return;
        frame.FourCC               = m_impl->ndiFourCC;
        frame.p_data               = const_cast<uint8_t*>(dst.constBits());
        frame.line_stride_in_bytes = dst.bytesPerLine();
    }

    m_impl->activeBuffer = slot;

    // Prefer async send when the runtime exposes it (returns after queueing);
    // fall back to sync on older SDKs.
    if (m_impl->rt->send_video_async) {
        m_impl->rt->send_video_async(m_impl->sender, &frame);
    } else {
        m_impl->rt->send_video(m_impl->sender, &frame);
    }
}

void NdiSender::onHeadlessFrame(const QImage& image, bool bottomUp)
{
    // Recheck guards — flag flipped or stop() ran between the renderer's
    // emit and our slot invocation. The connection itself is disconnected
    // by stop(), but a single in-flight signal can still arrive.
    if (!m_impl->sending || !m_impl->sender) return;
    if (image.isNull()) return;

    // Blank is applied on the send thread, same as the legacy path.
    // 60000/1001 (≈59.94) is the headless renderer's advertised rate.
    // Advertising 60 is fine even when adaptive demotion drops delivery to
    // 30; receivers handle the gap because clock_video was set true at create.
    queueFrame(image, bottomUp, /*overBlack*/ true, 60000, 1001);
}

void NdiSender::tallyLoop()
{
    // Runs on a dedicated worker thread. Waits inside the NDI runtime's
    // blocking get_tally call (which wakes when tally state changes or
    // the 100ms timeout elapses). Any tally change is posted back to the
    // GUI thread via QMetaObject::invokeMethod with Qt::QueuedConnection
    // so QML bindings observe atomic property updates on their natural
    // thread.
    NDIlib_tally_t tally = {};
    bool prevProgram = false;
    bool prevPreview = false;

    while (!m_impl->tallyStop.load()) {
        if (!m_impl->sender || !m_impl->rt || !m_impl->rt->send_get_tally) break;
        m_impl->rt->send_get_tally(m_impl->sender, &tally, 100);
        if (m_impl->tallyStop.load()) break;

        if (tally.on_program != prevProgram) {
            prevProgram = tally.on_program;
            const bool v = tally.on_program;
            QMetaObject::invokeMethod(this, [this, v]() {
                if (m_impl->onProgram == v) return;
                m_impl->onProgram = v;
                emit onProgramChanged();
            }, Qt::QueuedConnection);
        }
        if (tally.on_preview != prevPreview) {
            prevPreview = tally.on_preview;
            const bool v = tally.on_preview;
            QMetaObject::invokeMethod(this, [this, v]() {
                if (m_impl->onPreview == v) return;
                m_impl->onPreview = v;
                emit onPreviewChanged();
            }, Qt::QueuedConnection);
        }
    }
}

}  // namespace crater
