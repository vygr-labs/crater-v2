// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2024-2026 Eyetu Kingsley. Part of Crater, see LICENSE and NOTICE.

#include "NdiService.h"
#include "NdiAbi.h"
#include "NdiRuntime.h"
#include "NdiSender.h"

#include <QByteArray>
#include <QCoreApplication>
#include <QDebug>
#include <QGuiApplication>
#include <QLibrary>
#include <QQmlEngine>
#include <QStringList>

#include <vector>

namespace crater {

namespace {
const QString kBuiltinId = QStringLiteral("ndi");
}

struct NdiService::Impl
{
    // Loader + resolved entry points. Required: init, destroy, send_create,
    // send_destroy, send_video. Optional: async send + tally — older SDKs
    // may lack them. The send ones live in `rt`, which the senders share.
    QLibrary lib;
    NDIlib_initialize_fn fn_init    = nullptr;
    NDIlib_destroy_fn    fn_destroy = nullptr;
    NdiRuntime           rt;

    bool    available = false;
    bool    blank     = false;   // shared by every output; see NdiService.h
    QString runtimeDiagnostic;   // runtime load state ("NDI runtime ready", …)

    // Aggregates of the senders, cached so change signals fire only on a
    // real change.
    bool    sending   = false;
    bool    onProgram = false;
    bool    onPreview = false;
    QString diagnostic;

    // Built-in "ndi" first, then added outputs in registry order. Owned
    // (QObject children of the service).
    std::vector<NdiSender*> senders;
    QQmlEngine*             engine = nullptr;
};

NdiService::NdiService(QObject* parent)
    : QObject(parent)
    , m_impl(std::make_unique<Impl>())
{
    loadRuntime(true);
    // The built-in output always exists, whether or not the runtime loaded:
    // Settings binds to it either way.
    addSender(kBuiltinId);
    refreshAggregate();

    // An operator who sees "runtime not found" goes off to install it and
    // then switches back to Crater. Look again at that moment, so NDI turns
    // on without a restart. A failed probe is a handful of dlopen misses.
    if (auto* gui = qobject_cast<QGuiApplication*>(QCoreApplication::instance())) {
        connect(gui, &QGuiApplication::applicationStateChanged, this,
                [this](Qt::ApplicationState state) {
                    if (state == Qt::ApplicationActive && !m_impl->available)
                        recheckRuntime();
                });
    }
}

bool NdiService::recheckRuntime()
{
    if (m_impl->available) return true;
    const QString before = m_impl->runtimeDiagnostic;
    // A runtime that loaded but failed its symbol check or initialise is
    // let go, so a newer install at the same path is the one probed.
    if (m_impl->lib.isLoaded()) m_impl->lib.unload();
    const bool found = loadRuntime(false);
    if (found) emit availableChanged();
    if (m_impl->runtimeDiagnostic != before) refreshAggregate();
    return found;
}

QUrl NdiService::runtimeDownloadUrl() const
{
    // NDI's short links to its own runtime installers (they redirect to
    // downloads.ndi.tv). Linux has no runtime installer: the SDK carries it.
#if defined(Q_OS_WIN)
    return QUrl(QStringLiteral("https://ndi.link/NDIRedistV6"));
#elif defined(Q_OS_MACOS)
    return QUrl(QStringLiteral("https://ndi.link/NDIRedistV6Apple"));
#else
    return QUrl(QStringLiteral("https://ndi.video/for-developers/ndi-sdk/download/"));
#endif
}

bool NdiService::loadRuntime(bool verbose)
{
    // Locate the NDI runtime. We log each attempt so the log tells a clear
    // story when load still fails despite NDI being present.
    QStringList candidates;

    // Env vars set by the NDI 5 / NDI 6 installers on every platform — these
    // survive any PATH issues. Strip trailing slash defensively before
    // appending.
    auto appendFromEnv = [&candidates](const char* envName, const QString& fileName) {
        const QByteArray raw = qgetenv(envName);
        if (raw.isEmpty()) return;
        QString dir = QString::fromLocal8Bit(raw);
        while (dir.endsWith(QLatin1Char('/')) || dir.endsWith(QLatin1Char('\\'))) {
            dir.chop(1);
        }
        candidates << (dir + QLatin1Char('/') + fileName);
    };

#if defined(Q_OS_WIN)
    // `Processing.NDI.Lib.x64.dll` on PATH is the happy path; in practice
    // the installer's PATH update doesn't always propagate to a running app,
    // so we also probe the env vars and the known install paths.
    const QString dllName = QStringLiteral("Processing.NDI.Lib.x64.dll");
    candidates << QStringLiteral("Processing.NDI.Lib.x64");  // PATH search
    appendFromEnv("NDI_RUNTIME_DIR_V6", dllName);
    appendFromEnv("NDI_RUNTIME_DIR_V5", dllName);
    appendFromEnv("NDI_RUNTIME_DIR_V4", dllName);
    appendFromEnv("NDI_SDK_DIR", dllName);

    // Standard install paths, derived from %ProgramFiles% so the search
    // works on systems where Windows isn't on C:\ (or where Program Files
    // is localised — e.g. "Programmes" on French Windows). The env var
    // name itself stays in English regardless of OS locale, so resolution
    // is deterministic. We also probe %ProgramFiles(x86)% in case a
    // future 32-bit installer ever lands there.
    static constexpr const char* kRelPaths[] = {
        "NDI/NDI 6 Tools/Bin/x64/Processing.NDI.Lib.x64.dll",
        "NDI/NDI 6 Tools/Bin/Processing.NDI.Lib.x64.dll",
        "NDI/NDI 6 Runtime/v6/Processing.NDI.Lib.x64.dll",
        "NDI/NDI 5 Tools/Bin/x64/Processing.NDI.Lib.x64.dll",
        "NDI/NDI 5 Tools/Bin/Processing.NDI.Lib.x64.dll",
        "NDI/NDI 5 Runtime/v5/Processing.NDI.Lib.x64.dll",
        "NDI 5 Tools/Bin/x64/Processing.NDI.Lib.x64.dll",
        "NDI 6 SDK/Bin/x64/Processing.NDI.Lib.x64.dll",
        "NDI 5 SDK/Bin/x64/Processing.NDI.Lib.x64.dll",
        "NDI 4 SDK/Bin/x64/Processing.NDI.Lib.x64.dll",
        "NewTek/NDI 5 Tools/Bin/x64/Processing.NDI.Lib.x64.dll",
        "NewTek/NDI 5 SDK/Bin/x64/Processing.NDI.Lib.x64.dll",
        "NewTek/NDI 4 SDK/Bin/x64/Processing.NDI.Lib.x64.dll",
    };
    auto withPrefix = [&candidates](const QString& prefix) {
        if (prefix.isEmpty()) return;
        QString cleanPrefix = prefix;
        while (cleanPrefix.endsWith(QLatin1Char('/'))
            || cleanPrefix.endsWith(QLatin1Char('\\'))) {
            cleanPrefix.chop(1);
        }
        for (const char* rel : kRelPaths) {
            candidates << (cleanPrefix
                + QLatin1Char('/')
                + QString::fromLatin1(rel));
        }
    };
    withPrefix(qEnvironmentVariable("ProgramFiles"));
    withPrefix(qEnvironmentVariable("ProgramFiles(x86)"));
#elif defined(Q_OS_MACOS)
    // The NDI runtime that NDI Tools installs is expected at
    // /usr/local/lib/libndi.dylib, which the bare-name dlopen also reaches
    // through dyld's default fallback path. The SDK keeps its own copy.
    const QString dylibName = QStringLiteral("libndi.dylib");
    appendFromEnv("NDI_RUNTIME_DIR_V6", dylibName);
    appendFromEnv("NDI_RUNTIME_DIR_V5", dylibName);
    candidates << dylibName
               << QStringLiteral("/usr/local/lib/libndi.dylib")
               << QStringLiteral("/Library/NDI SDK for Apple/lib/macOS/libndi.dylib");
#else
    // Linux ships the library versioned per major (libndi.so.6 for NDI 6).
    // Bare names go through the normal ld.so search, which covers the
    // distro packages and an SDK install registered with ldconfig.
    appendFromEnv("NDI_RUNTIME_DIR_V6", QStringLiteral("libndi.so.6"));
    appendFromEnv("NDI_RUNTIME_DIR_V5", QStringLiteral("libndi.so.5"));
    candidates << QStringLiteral("libndi.so.6")
               << QStringLiteral("libndi.so.5")
               << QStringLiteral("/usr/local/lib/libndi.so.6")
               << QStringLiteral("/usr/local/lib/libndi.so.5");
#endif

    if (verbose)
        qInfo() << "NDI: probing for runtime library across" << candidates.size() << "candidate paths";
    QString lastError;
    for (const QString& path : std::as_const(candidates)) {
        m_impl->lib.setFileName(path);
        if (m_impl->lib.load()) {
            qInfo().noquote() << "NDI: loaded runtime from" << m_impl->lib.fileName();
            break;
        }
        lastError = m_impl->lib.errorString();
        if (verbose)
            qInfo().noquote() << "NDI:   miss" << path << "—" << lastError;
    }

    if (!m_impl->lib.isLoaded()) {
        // The Windows wording is kept verbatim: the translation catalogs key
        // on it. The other platforms name their own library file.
#if defined(Q_OS_WIN)
        m_impl->runtimeDiagnostic = tr(
            "NDI runtime not found. Install NDI Tools (ndi.video/tools) or set "
            "NDI_RUNTIME_DIR_V6 / V5 to the directory containing "
            "Processing.NDI.Lib.x64.dll.");
#elif defined(Q_OS_MACOS)
        // NDI Tools for Mac carries its own copy inside each app; the runtime
        // other apps load is the separate installer Settings > NDI offers.
        m_impl->runtimeDiagnostic = tr(
            "NDI runtime not found. Download it below, then come back to Crater.");
#else
        m_impl->runtimeDiagnostic = tr(
            "NDI runtime not found. Install the NDI SDK for Linux (ndi.video) or "
            "set NDI_RUNTIME_DIR_V6 to the directory containing libndi.so.6.");
#endif
        if (verbose)
            qWarning().noquote() << "NDI: all probe paths failed; last error =" << lastError;
        else
            qInfo() << "NDI: runtime still not found";
        return false;
    }

    // Required symbols.
    NdiRuntime& rt = m_impl->rt;
    m_impl->fn_init    = (NDIlib_initialize_fn)
        m_impl->lib.resolve("NDIlib_initialize");
    m_impl->fn_destroy = (NDIlib_destroy_fn)
        m_impl->lib.resolve("NDIlib_destroy");
    rt.send_create  = (NDIlib_send_create_fn)
        m_impl->lib.resolve("NDIlib_send_create");
    rt.send_destroy = (NDIlib_send_destroy_fn)
        m_impl->lib.resolve("NDIlib_send_destroy");
    rt.send_video   = (NDIlib_send_send_video_v2_fn)
        m_impl->lib.resolve("NDIlib_send_send_video_v2");

    if (!m_impl->fn_init || !m_impl->fn_destroy
     || !rt.send_create || !rt.send_destroy || !rt.send_video) {
        m_impl->runtimeDiagnostic = tr(
            "NDI runtime found but required symbols missing — incompatible SDK version.");
        qWarning() << "NDI: failed to resolve one or more required entry points";
        return false;
    }

    // Optional symbols. Async send avoids UI-thread blocks when the
    // runtime's frame clock kicks in; we fall back to sync if absent.
    // get_tally drives the on-air/preview Q_PROPERTYs; without it
    // those simply never update from defaults.
    rt.send_video_async = (NDIlib_send_send_video_async_v2_fn)
        m_impl->lib.resolve("NDIlib_send_send_video_async_v2");
    rt.send_get_tally   = (NDIlib_send_get_tally_fn)
        m_impl->lib.resolve("NDIlib_send_get_tally");
    if (!rt.send_video_async) {
        qInfo() << "NDI: async send unavailable, falling back to sync send";
    }
    if (!rt.send_get_tally) {
        qInfo() << "NDI: tally polling unavailable on this runtime";
    }

    if (!m_impl->fn_init()) {
        // NDIlib_initialize() returns false if the host CPU lacks SSSE3
        // (extremely rare for modern hardware) or another initialisation
        // step failed inside the SDK.
        m_impl->runtimeDiagnostic = tr(
            "NDI runtime initialisation failed (unsupported CPU feature set?).");
        qWarning() << "NDI: NDIlib_initialize returned false";
        return false;
    }

    m_impl->available = true;
    m_impl->runtimeDiagnostic = tr("NDI runtime ready");
    qInfo() << "NDI: runtime initialised";
    return true;
}

NdiService::~NdiService()
{
    // Senders first: each joins its threads and destroys its send instance,
    // which must happen before the runtime is torn down. Stop them all while
    // the list is whole (a stop re-reads the list through refreshAggregate),
    // then take the list out before deleting, so nothing walks a sender
    // that is already gone.
    for (NdiSender* s : m_impl->senders) s->stop();
    std::vector<NdiSender*> senders;
    senders.swap(m_impl->senders);
    for (NdiSender* s : senders) {
        s->disconnect(this);
        delete s;
    }
    if (m_impl->available && m_impl->fn_destroy) m_impl->fn_destroy();
}

bool    NdiService::available() const  { return m_impl->available; }
bool    NdiService::sending() const    { return m_impl->sending; }
bool    NdiService::blank() const      { return m_impl->blank; }
QString NdiService::diagnostic() const { return m_impl->diagnostic; }
bool    NdiService::onProgram() const  { return m_impl->onProgram; }
bool    NdiService::onPreview() const  { return m_impl->onPreview; }

const NdiRuntime* NdiService::runtime() const
{
    return m_impl->available ? &m_impl->rt : nullptr;
}

QString NdiService::streamName() const
{
    NdiSender* s = mainSender();
    return s ? s->streamName() : QString();
}

void NdiService::setStreamName(const QString& name)
{
    if (NdiSender* s = mainSender()) s->setStreamName(name);
}

QStringList NdiService::outputIds() const
{
    QStringList ids;
    for (NdiSender* s : m_impl->senders) ids.append(s->outputId());
    return ids;
}

void NdiService::setBlank(bool b)
{
    // Idempotent — no signal storm if the operator rapid-clicks the toggle.
    // Each sender stamps this flag on the frames it queues and its send
    // thread empties them, so flipping it takes effect on the very next
    // outgoing frame (within ~16-33 ms depending on path).
    if (m_impl->blank == b) return;
    m_impl->blank = b;
    for (NdiSender* s : m_impl->senders) s->applyBlank(b);
    emit blankChanged();
}

QObject* NdiService::sender(const QString& outputId) const
{
    for (NdiSender* s : m_impl->senders)
        if (s->outputId() == outputId) return s;
    return nullptr;
}

NdiSender* NdiService::mainSender() const
{
    return m_impl->senders.empty() ? nullptr : m_impl->senders.front();
}

QString NdiService::suggestStreamName() const
{
    QStringList taken;
    for (NdiSender* s : m_impl->senders) taken.append(s->streamName());
    for (int n = 2; n < 100; ++n) {
        const QString name = QStringLiteral("Crater Live %1").arg(n);
        if (!taken.contains(name, Qt::CaseInsensitive)) return name;
    }
    return QStringLiteral("Crater Live");
}

NdiSender* NdiService::addSender(const QString& outputId)
{
    auto* s = new NdiSender(outputId, this);
    // QML reaches senders through sender(), a method call, which would hand
    // them to the JavaScript garbage collector by default.
    QQmlEngine::setObjectOwnership(s, QQmlEngine::CppOwnership);
    s->setEngine(m_impl->engine);
    connect(s, &NdiSender::sendingChanged,    this, &NdiService::refreshAggregate);
    connect(s, &NdiSender::diagnosticChanged, this, &NdiService::refreshAggregate);
    connect(s, &NdiSender::onProgramChanged,  this, &NdiService::refreshAggregate);
    connect(s, &NdiSender::onPreviewChanged,  this, &NdiService::refreshAggregate);
    connect(s, &NdiSender::streamNameChanged, this, [this, s] {
        if (s == mainSender()) emit streamNameChanged();
        refreshAggregate();
    });
    m_impl->senders.push_back(s);
    return s;
}

void NdiService::syncOutputs(const QStringList& ndiOutputIds)
{
    bool changed = false;

    // Drop senders whose output is gone. The built-in one never goes.
    for (auto it = m_impl->senders.begin(); it != m_impl->senders.end();) {
        NdiSender* s = *it;
        if (s->outputId() == kBuiltinId || ndiOutputIds.contains(s->outputId())) {
            ++it;
            continue;
        }
        it = m_impl->senders.erase(it);
        s->stop();
        s->forgetSettings();
        s->deleteLater();   // QML may still hold it for the rest of this pass
        changed = true;
    }

    for (const QString& id : ndiOutputIds) {
        if (id == kBuiltinId || sender(id)) continue;
        NdiSender* s = addSender(id);
        // An output added while NDI is on joins the broadcast at once:
        // the operator added it to use it.
        if (m_impl->sending) s->start();
        changed = true;
    }

    if (changed) {
        emit outputIdsChanged();
        refreshAggregate();
    }
}

bool NdiService::start()
{
    if (!m_impl->available) return false;
    bool any = false;
    bool anyIncluded = false;
    for (NdiSender* s : m_impl->senders) {
        if (!s->included()) continue;
        anyIncluded = true;
        if (s->start()) any = true;
    }
    // Nothing ticked: the button still means "NDI on", so the built-in
    // output goes, as it did before there could be more than one.
    if (!anyIncluded) {
        if (NdiSender* s = mainSender()) {
            s->setIncluded(true);
            any = s->start();
        }
    }
    return any;
}

void NdiService::stop()
{
    for (NdiSender* s : m_impl->senders) s->stop();
}

void NdiService::setSourceWindow(QQuickWindow* window)
{
    if (NdiSender* s = mainSender()) s->setSourceWindow(window);
}

void NdiService::setSourceItem(QQuickItem* item)
{
    if (NdiSender* s = mainSender()) s->setSourceItem(item);
}

void NdiService::setEngine(QQmlEngine* engine)
{
    m_impl->engine = engine;
    for (NdiSender* s : m_impl->senders) s->setEngine(engine);
    // The built-in output's renderer is built now, as it always was at
    // launch, so its first start costs no scene compile. Added outputs
    // build theirs when first started.
    if (NdiSender* s = mainSender()) s->ensureRenderer();
}

void NdiService::releaseEngine()
{
    stop();
    for (NdiSender* s : m_impl->senders) {
        s->releaseRenderer();
        s->setEngine(nullptr);
    }
    m_impl->engine = nullptr;
}

void NdiService::refreshAggregate()
{
    bool sending = false, program = false, preview = false;
    QStringList names;
    QString failure;
    for (NdiSender* s : m_impl->senders) {
        if (s->sending()) {
            sending = true;
            names.append(s->streamName());
        } else if (failure.isEmpty() && !s->diagnostic().isEmpty()) {
            failure = s->diagnostic();
        }
        program = program || s->onProgram();
        preview = preview || s->onPreview();
    }

    // One source reads as it always has; several are listed by name. A
    // sender that failed to start explains itself when nothing is sending.
    QString diag;
    if (!m_impl->available)   diag = m_impl->runtimeDiagnostic;
    else if (names.size() == 1)
        diag = tr("Broadcasting on local network as \"%1\"").arg(names.front());
    else if (names.size() > 1)
        diag = tr("Broadcasting on local network as \"%1\"")
                   .arg(names.join(QStringLiteral("\", \"")));
    else if (!failure.isEmpty()) diag = failure;
    else                         diag = m_impl->runtimeDiagnostic;

    if (m_impl->sending != sending)   { m_impl->sending = sending;   emit sendingChanged(); }
    if (m_impl->onProgram != program) { m_impl->onProgram = program; emit onProgramChanged(); }
    if (m_impl->onPreview != preview) { m_impl->onPreview = preview; emit onPreviewChanged(); }
    if (m_impl->diagnostic != diag)   { m_impl->diagnostic = diag;   emit diagnosticChanged(); }
}

}  // namespace crater
