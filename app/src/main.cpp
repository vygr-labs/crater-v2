// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2024-2026 Eyetu Kingsley. Part of Crater, see LICENSE and NOTICE.

#include <QApplication>
#include <QDateTime>
#include <QDir>
#include <QElapsedTimer>
#include <QEventLoop>
#include <QFile>

#include <cstdio>
#include <cstdlib>
#include <QFont>
#include <QFontDatabase>
#include <QFuture>
#include <QFutureWatcher>
#include <QIcon>
#include <QMessageBox>
#include <QQmlApplicationEngine>
#include <QQuickWindow>
#include <QQmlEngine>
#include <QQmlError>
#include <QProcess>
#include <QQuickStyle>
#include <QSet>
#include <QStandardPaths>
#include <QTextStream>
#include <QTimer>
#include <QtQml>

#include <memory>

#ifdef Q_OS_WIN
#  ifndef WIN32_LEAN_AND_MEAN
#    define WIN32_LEAN_AND_MEAN
#  endif
#  ifndef NOMINMAX
#    define NOMINMAX
#  endif
#  include <windows.h>
#endif

#include "BrowserCastService.h"  // BrowserCast (removable feature)
#include "ClipboardService.h"
#include "FileDialogService.h"
#include "GraphicsStatus.h"
#include "TextContextMenu.h"
#include "LogReportService.h"
#include "UpdateService.h"
#include "UsageService.h"
#include "MediaPlaybackService.h"
#include "MediaTransport.h"
#include "NewerDataDialog.h"
#include "NdiService.h"
#include "PdfPageImageProvider.h"
#include "ProjectionLayering.h"
#include "RichTextHelper.h"
#include "SingleInstance.h"
#include "StartupGuard.h"
#include "StartupSplash.h"
#include "TranslationService.h"
#include "WindowChrome.h"
#include "VideoThumbnailer.h"

#include "crater/BibleService.h"
#include "crater/HelpLinks.h"
#include "crater/StrongsService.h"
#include "crater/CollectionService.h"
#include "crater/PresentationService.h"
#include "crater/ProfileService.h"
#include "crater/Bootstrap.h"
#include "crater/BibleImporter.h"
#include "crater/EasyWorshipImporter.h"
#include "crater/ElectronDataImporter.h"
#include "crater/LyricsService.h"
#include "crater/FontService.h"
#include "crater/MediaService.h"
#include "crater/OutputService.h"
#include "crater/ProjectionService.h"
#include "crater/ScheduleService.h"
#include "crater/SettingsService.h"
#include "crater/SongService.h"
#include "crater/ThemeService.h"
// NDI lives in the app layer (not crater-core) because pixel capture
// requires Qt6::Quick — see qt/app/src/NdiService.h header comment.
#include "crater/Version.h"
#include "crater/WorkingTheme.h"

namespace {

QFile* g_logFile = nullptr;

void messageHandler(QtMsgType type, const QMessageLogContext& /*ctx*/, const QString& msg)
{
    const char* label = "    ";
    switch (type) {
    case QtDebugMsg:    label = "DEBUG"; break;
    case QtInfoMsg:     label = "INFO "; break;
    case QtWarningMsg:  label = "WARN "; break;
    case QtCriticalMsg: label = "CRIT "; break;
    case QtFatalMsg:    label = "FATAL"; break;
    }

    const QString line = QStringLiteral("[%1] %2 %3")
                             .arg(QDateTime::currentDateTime().toString(Qt::ISODateWithMs),
                                  QString::fromLatin1(label),
                                  msg);

    if (g_logFile && g_logFile->isOpen()) {
        QTextStream ts(g_logFile);
        ts << line << "\n";
        g_logFile->flush();
    }

    // Errors also go to the startup trace, which outlives a launch that dies
    // and is what gets reported (see StartupGuard.h).
    if (type == QtCriticalMsg || type == QtFatalMsg) {
        const QByteArray m = msg.left(400).toUtf8();
        if (type == QtFatalMsg) crater::startup::markFatal(m.constData());
        else                    crater::startup::mark(("critical: " + m).constData());
    }

    if (type == QtFatalMsg) {
        abort();
    }
}

// Walk up from the executable's directory looking for the project root
// (signaled by a sibling `qt/CMakeLists.txt` or `electron/` folder).
// If found, log to <repo>/personal/ so dev iterations have logs at hand.
// Otherwise — production install — log to per-user AppDataLocation.
QString resolveLogDir()
{
    QDir d(QCoreApplication::applicationDirPath());
    for (int hop = 0; hop < 6; ++hop) {
        const bool looksLikeRepo = d.exists(QStringLiteral("qt/CMakeLists.txt"))
                                || d.exists(QStringLiteral("electron"));
        if (looksLikeRepo) {
            QDir personal(d.absoluteFilePath(QStringLiteral("personal")));
            if (!personal.exists()) {
                personal.mkpath(QStringLiteral("."));
            }
            return personal.absolutePath();
        }
        if (!d.cdUp()) {
            break;
        }
    }

    QDir prod(QStandardPaths::writableLocation(QStandardPaths::AppDataLocation));
    if (!prod.exists()) {
        prod.mkpath(QStringLiteral("."));
    }
    return prod.absolutePath();
}

QString initLogging()
{
    const QString dir  = resolveLogDir();
    const QString path = QDir(dir).filePath(QStringLiteral("crater.log"));

    g_logFile = new QFile(path);
    if (!g_logFile->open(QIODevice::WriteOnly | QIODevice::Append | QIODevice::Text)) {
        // Logging to stderr at least; not fatal.
        fprintf(stderr, "Crater: could not open log file %s\n", qPrintable(path));
    }

    qInstallMessageHandler(messageHandler);
    return path;
}

// Milliseconds the process spent in the OS loader BEFORE main() ran —
// mapping crater.exe and every linked DLL (Qt Quick, Multimedia, Network,
// the FFmpeg set, the NDI runtime…), running C++ static initializers, and
// any antivirus on-access scan. On a cold disk cache — or when the working
// directory sits inside a OneDrive-synced folder — this phase routinely
// dwarfs every in-process startup cost, yet no other log line can see it.
// Computed from the Win32 process creation time; returns -1 off Windows.
qint64 loaderMsBeforeMain()
{
#ifdef Q_OS_WIN
    FILETIME created {}, exited {}, kernelT {}, userT {};
    if (GetProcessTimes(GetCurrentProcess(), &created, &exited, &kernelT, &userT)) {
        ULARGE_INTEGER c {};
        c.LowPart  = created.dwLowDateTime;
        c.HighPart = created.dwHighDateTime;
        FILETIME nowFt {};
        GetSystemTimeAsFileTime(&nowFt);
        ULARGE_INTEGER n {};
        n.LowPart  = nowFt.dwLowDateTime;
        n.HighPart = nowFt.dwHighDateTime;
        // FILETIME ticks are 100 ns; /10000 converts to milliseconds.
        return static_cast<qint64>((n.QuadPart - c.QuadPart) / 10000);
    }
#endif
    return -1;
}

// Establish the application-wide default font with a real fallback chain.
// QML's `font` value type only exposes `family` (not `families`), so we
// install fallbacks here at the QFont level. Anything that doesn't override
// `font.family` in QML inherits this and gets the same fallback behavior.
//
// Funnel Sans is registered first so it wins on every platform — the rest
// remain as graceful degradation for environments where the bundled font
// failed to load (e.g. resource stripped, registration error).
void initDefaultFont()
{
    QFont f;
    f.setFamilies({
        QStringLiteral("Funnel Sans"),
        QStringLiteral("Segoe UI Variable Display"),
        QStringLiteral("Segoe UI"),
        QStringLiteral(".AppleSystemUIFont"),
        QStringLiteral("SF Pro Display"),
        QStringLiteral("Inter"),
        QStringLiteral("Cantarell"),
        QStringLiteral("Helvetica Neue"),
    });
    f.setPixelSize(13);
    QApplication::setFont(f);
}

// Bundle Lucide as our icon font. AppIcon.qml renders glyphs by codepoint
// from this font; LucideIcons.qml maps human-readable names to codepoints.
void registerIconFont()
{
    const int id = QFontDatabase::addApplicationFont(QStringLiteral(":/fonts/lucide.ttf"));
    if (id < 0) {
        qWarning() << "Failed to load Lucide icon font from qrc:/fonts/lucide.ttf";
        return;
    }
    const QStringList families = QFontDatabase::applicationFontFamilies(id);
    qInfo().noquote() << "Lucide font registered as:" << families.join(", ");
}

// Bundle Funnel Sans as the body font — matches the electron renderer.
// Registered before initDefaultFont() runs so the variable font is on the
// QFontDatabase by the time the default QFont is constructed.
void registerBodyFont()
{
    const int id = QFontDatabase::addApplicationFont(
        QStringLiteral(":/fonts/FunnelSans-VariableFont_wght.ttf"));
    if (id < 0) {
        qWarning() << "Failed to load Funnel Sans from qrc:/fonts/FunnelSans-VariableFont_wght.ttf"
                   << "— body text will fall back to the system UI font.";
        return;
    }
    const QStringList families = QFontDatabase::applicationFontFamilies(id);
    qInfo().noquote() << "Funnel Sans registered as:" << families.join(", ");
}

// Profile switch relaunch (ARCHITECTURE.md §12). ProfileService asks for a
// restart; we quit the event loop and start the new process from a Qt post
// routine, which runs in ~QApplication, after every service on main()'s
// stack has been destroyed. By then each database is closed and the LAN
// ports (BrowserCast) and NDI source are released, so the new process
// starts against a clean slate instead of racing the old one for them.
QString g_relaunchProfile;

void relaunchIntoProfile()
{
    if (g_relaunchProfile.isEmpty()) return;
    const QStringList args{ QStringLiteral("--profile=") + g_relaunchProfile };
    if (!QProcess::startDetached(QCoreApplication::applicationFilePath(), args))
        qWarning().noquote() << "Profile switch: could not relaunch"
                             << QCoreApplication::applicationFilePath();
}

}  // namespace

int main(int argc, char* argv[])
{
    // Wall clock from the first instruction of main(). Every "[startup]"
    // marker below logs elapsed() against this, so a single launch's log
    // reads top-to-bottom as a cost breakdown of the startup pipeline.
    QElapsedTimer startupClock;
    startupClock.start();

    // One Crater per user (SingleInstance.h). Before the startup trace, so
    // a launch that only hands over to the running Crater leaves the
    // running one's trace alone.
    if (!crater::instance::claim(argc, argv)) return 0;

    // Startup trace (StartupGuard.h) BEFORE any Qt code runs, so a launch
    // that dies anywhere leaves a trail, and the graphics fallback is chosen
    // before Qt reads its environment. If even this trace doesn't appear,
    // the binary failed to load (most often a missing DLL).
    crater::startup::begin(argc);
    // Errors from here on reach the trace; initLogging() adds the log file.
    qInstallMessageHandler(messageHandler);

    QApplication::setOrganizationName(QStringLiteral("Voyager Labs"));
    QApplication::setOrganizationDomain(QStringLiteral("voyagerlabs.tech"));
    QApplication::setApplicationName(QStringLiteral("Crater"));
    QApplication::setApplicationVersion(crater::versionString());

    qputenv("QT_QUICK_CONTROLS_STYLE", "Basic");

    // Force the FFmpeg multimedia backend. Qt 6.7+ picks it by default on
    // Windows, but earlier 6.x versions ship the WMF (Windows Media
    // Foundation) backend which has weaker HW-decode coverage for HEVC
    // profiles and VP9. Setting this explicitly removes the version
    // sensitivity. If FFmpeg isn't present in the runtime, Qt silently
    // falls back to the native backend — so this is safe to set.
    qputenv("QT_MEDIA_BACKEND", "ffmpeg");

#ifdef Q_OS_LINUX
    // Prefer X11 (XWayland on a Wayland session) unless the operator picked
    // a platform. Wayland never lets a client place or stack its own
    // windows, and the projection window depends on both: it parks itself
    // off the desktop while NDI still needs frames, anchors its windowed
    // thumbnail to a corner of the target screen, and uses the stay-on-top
    // and stay-on-bottom hints. "xcb;wayland" still falls back to native
    // Wayland on a session with no XWayland, and QT_QPA_PLATFORM=wayland
    // opts in explicitly.
    if (!qEnvironmentVariableIsSet("QT_QPA_PLATFORM"))
        qputenv("QT_QPA_PLATFORM", "xcb;wayland");

    // Matches packaging/linux/crater.desktop, so the dock and task switcher
    // group Crater's windows under the launcher's icon.
    QGuiApplication::setDesktopFileName(QStringLiteral("crater"));
#endif

    QApplication app(argc, argv);

    // Brand mark for every Qt-managed window surface (title bar, taskbar
    // while running, alt-tab, dock on macOS). Loaded from the qrc-bundled
    // ICO — the same source asset the Windows .rc embeds into crater.exe
    // for pre-launch surfaces (File Explorer, start-menu shortcut), kept
    // in lockstep at build time by both pointing at qt/packaging/crater.ico.
    QApplication::setWindowIcon(QIcon(QStringLiteral(":/brand/crater.ico")));

    crater::startup::mark("QApplication constructed");
    crater::instance::listen();

    const QString logPath = initLogging();
    qInfo().noquote() << "──────── Crater" << crater::versionString() << "starting ────────";
    qInfo().noquote() << "Log file:" << logPath;
    qInfo().noquote() << "Graphics level:" << crater::startup::graphicsLevel()
                      << "(0 hardware, 1 Direct3D software, 2 Qt Quick software)"
                      << (crater::startup::graphicsChosenByHand()
                              ? "with the backend set by environment"
                              : crater::startup::graphicsMode() == crater::graphics::Mode::OpenGl
                                    ? "with OpenGL after a graphics driver crash"
                                    : "");
    // The last launch died before the console appeared: send what it left.
    // Only then; a healthy launch never reports anything.
    crater::startup::reportPreviousFailure(logPath);
    // The last session crashed after the console was up (mid-service).
    crater::startup::logPreviousCrash();

    // ─── Startup cost breakdown ─────────────────────────────────────────
    // The pre-main() figure is the OS loader cost — see loaderMsBeforeMain().
    // It is invisible to every other measurement we have, and on a cold
    // launch it is typically the largest single slice of perceived startup.
    {
        const qint64 preMain = loaderMsBeforeMain();
        if (preMain >= 0) {
            qInfo().noquote() << "[startup] OS loader + static init before main():"
                              << preMain << "ms";
        }
    }
    qInfo().noquote() << "[startup] Qt init + logging ready: +"
                      << startupClock.elapsed() << "ms";

    // Order: register the font face on QFontDatabase first so the default
    // QFont we build next can pick it up immediately.
    registerBodyFont();
    initDefaultFont();
    registerIconFont();
    QQuickStyle::setStyle(QStringLiteral("Basic"));

    // Something on screen at once on every launch, up until the console
    // paints its first frame (StartupSplash.h). Painted here and now, since
    // the event loop doesn't run again until the console is built. After the
    // fonts, so it draws in the console's face.
    auto splash = std::make_unique<crater::StartupSplash>();
    splash->show();
    splash->repaint();
    QCoreApplication::processEvents();

    // ─── Stage 0: pick the profile ──────────────────────────────────────
    // Every database, media folder and per-profile preference below
    // resolves under the profile chosen here (ARCHITECTURE.md §12), so this
    // must run before the first DB is opened. Declared before every service
    // so it outlives them all. A launch with --profile=<id> (a switch)
    // opens that profile; otherwise the last one used.
    crater::ProfileService profileService;
    profileService.activate(QCoreApplication::arguments());
    QObject::connect(&profileService, &crater::ProfileService::restartRequested,
                     &app, [](const QString& profileId) {
                         if (!g_relaunchProfile.isEmpty()) return;   // already on the way out
                         qInfo().noquote() << "Profile switch: restarting into" << profileId;
                         g_relaunchProfile = profileId;
                         qAddPostRoutine(relaunchIntoProfile);
                         QCoreApplication::quit();
                     });

    // ─── Stage 1: run schema migrations ─────────────────────────────────
    // Each DB is created on demand inside the active profile's folder
    // (AppDataLocation for the Default profile); migrations are idempotent
    // so this is safe to call every launch.
    // Data a newer Crater upgraded (a rollback, two versions side by side)
    // gets its own prompt: what to install, or the copy kept before that
    // upgrade. Choosing the copy puts it in place and runs the migrations
    // again on it.
    for (;;) {
        try {
            crater::runAllMigrations();
            break;
        } catch (const crater::NewerDataError& e) {
            for (const crater::NewerData& d : e.databases())
                qCritical().noquote() << "Data newer than this build:" << d.name << "at v"
                                      << d.dataVersion << "(this build knows v" << d.knownVersion
                                      << "), saved by" << (d.savedBy.isEmpty() ? QStringLiteral("?") : d.savedBy)
                                      << "backup:" << (d.backupPath.isEmpty() ? QStringLiteral("none") : d.backupPath);
            splash->hide();
            if (crater::showNewerDataDialog(e.databases()) != crater::NewerDataChoice::Restored) {
                crater::startup::markExit("data from a newer version");
                return 0;
            }
            splash->show();
            splash->repaint();
            QCoreApplication::processEvents();
        } catch (const std::exception& e) {
            qCritical().noquote() << "Migration failed:" << e.what();
            crater::startup::markExit("database setup failed");
            splash->close();
            QMessageBox::critical(nullptr, QObject::tr("Crater can't start"),
                QObject::tr("Crater could not set up its database:\n\n%1\n\n"
                            "A report will be sent to the Crater team the next time Crater opens.")
                    .arg(QString::fromLocal8Bit(e.what())));
            return -1;
        }
    }
    crater::startup::mark("migrations done");
    qInfo().noquote() << "[startup] schema migrations done: +"
                      << startupClock.elapsed() << "ms";

    // ─── Stage 2: one-time data import ──────────────────────────────────
    // First launch: copy bible verses from electron's bundled DB into our
    // fresh schemas. Idempotent (writes a sentinel file). It takes up to half
    // a minute on a modest PC, so a splash shows progress while the import
    // runs on its worker thread and stays up until the main window appears.
    {
        crater::ElectronDataImporter importer;
        if (importer.needsImport() && importer.legacyAvailable()) {
            qInfo() << "Running first-run data import (this can take a few seconds)...";
            splash->setFirstRun();
            splash->repaint();
            QObject::connect(&importer, &crater::ElectronDataImporter::progress,
                             [](int percent, const QString& stage) {
                                 qInfo().noquote() << "  import:" << percent << "%" << stage;
                             });
            QObject::connect(&importer, &crater::ElectronDataImporter::progress,
                             splash.get(), &crater::StartupSplash::setProgress);
            // A local event loop instead of waitForFinished(), so the splash
            // paints and Windows never marks the app as not responding.
            QFutureWatcher<bool> watcher;
            QEventLoop wait;
            QObject::connect(&watcher, &QFutureWatcher<bool>::finished, &wait, &QEventLoop::quit);
            auto future = importer.run();
            watcher.setFuture(future);
            if (!future.isFinished())
                wait.exec();
            splash->setOpening();
            QCoreApplication::processEvents();
            qInfo() << "Data import complete.";
        } else if (!importer.legacyAvailable() && importer.needsImport()) {
            qWarning() << "No legacy bibles.sqlite found — Bible DB will be empty "
                          "until a copy is placed under <exe>/legacy/ or the electron "
                          "repo is reachable from the working directory.";
        }
    }

    crater::startup::mark("data import checked");

    // ─── Stage 3: construct services ────────────────────────────────────
    // Order matters lightly: ThemeService and ScheduleService both touch
    // app.sqlite but use separate connections, so order is irrelevant. Each
    // service opens its own SQLite connection in its constructor.
    crater::BibleService      bibleService;
    // Strong's concordance. Opens two READ-ONLY bundled DBs (dictionary +
    // KJV-with-Strong's) in its ctor; if either is absent the service reports
    // it unavailable and the tab shows a "data not found" state. No deps.
    crater::StrongsService    strongsService;
    crater::SongService       songService;
    // Song collections — named groupings over songs.sqlite (its own connection,
    // separate from SongService's). No construction-order dependency.
    crater::CollectionService collectionService;
    // Presentation decks (sermon notes). Opens its own connection to
    // app.sqlite, so it has no construction-order dependency on the other
    // app-DB services -- same pattern CollectionService follows against
    // songs.sqlite.
    crater::PresentationService presentationService;
    crater::ScheduleService   scheduleService;
    crater::ThemeService      themeService;
    crater::MediaService      mediaService;
    // FontService must come BEFORE QML loads so user-imported fonts get
    // re-registered with QFontDatabase on this session's first paint;
    // see FontService.h's Lifecycle note. No service deps.
    crater::FontService       fontService;
    // Wire ThemeService -> MediaService/FontService for bundle export and
    // import (ARCHITECTURE.md §10). Construction order above already put
    // both downstream services first.
    themeService.setMediaService(&mediaService);
    themeService.setFontService(&fontService);
    // Clean up any .import-staging/ leftovers from a process kill in a
    // prior session (§10.4). Idempotent.
    crater::ThemeService::sweepImportStaging();
    // Reclaim any orphaned files in managed media storage — files whose
    // DB rows were deleted but whose on-disk file was held by a Windows
    // file lock or other transient failure during remove(). Synchronous
    // and racing-write-free: this runs before any QML loads and before
    // any import path can fire, so the (id, path) snapshot it reads is
    // authoritative for the duration of the sweep. Idempotent: empty
    // libraries are a no-op.
    mediaService.sweepOrphans();
    // Opening a schedule file merges its themes, media, songs, decks and
    // fonts into this profile from a worker thread. Re-read them so the
    // schedule it loads finds everything without a restart.
    QObject::connect(&profileService, &crater::ProfileService::librariesChanged, &app, [&] {
        fontService.reload();
        themeService.reload();
        mediaService.reload();
        songService.reload();
        presentationService.reload();
        scheduleService.reload();
    });
    crater::OutputService     outputService;
    // Hand OutputService a ThemeService reference so its one-shot legacy
    // migration (Settings/themeIdFor* → Outputs/<id>/themes) can look up
    // each pinned theme's kind. Migration is scheduled on the next event
    // loop tick — order between this call and QML load doesn't matter.
    outputService.attachThemeService(&themeService);
    crater::ProjectionService projectionService;
    // SettingsService is constructed BEFORE QML loads so Theme.uiScale +
    // any other early bindings have a populated source. No service deps;
    // it owns its own QSettings instance.
    crater::SettingsService   settingsService;
    // Translation preloading is an operator choice; BibleService stays
    // unaware of settings and just takes the flag.
    bibleService.setPreloadAll(settingsService.preloadTranslations());
    // The Bible library is shared by every profile; this profile's settings
    // say which translations it shows and in what order.
    const auto applyBibleView = [&] {
        bibleService.setView(settingsService.translationOrder(),
                             settingsService.hiddenTranslations());
    };
    // A translation removed while another profile was open is still in this
    // one's order or hidden list. Forget it, so adding the same code again
    // starts shown and at the end here too, as in the profile that removed
    // it (AppState's _removedTranslationWatch). A switch relaunches, so once
    // at startup covers every profile.
    {
        QSet<QString> installed;
        for (const QVariant& t : bibleService.allTranslations())
            installed.insert(t.toMap().value(QStringLiteral("code")).toString().toUpper());
        // An unreadable library lists nothing, which proves nothing.
        if (!installed.isEmpty()) {
            const auto installedOnly = [&installed](QStringList codes) {
                codes.removeIf([&installed](const QString& c) { return !installed.contains(c.toUpper()); });
                return codes;
            };
            if (const QStringList order = installedOnly(settingsService.translationOrder());
                order != settingsService.translationOrder())
                settingsService.setTranslationOrder(order);
            if (const QStringList hidden = installedOnly(settingsService.hiddenTranslations());
                hidden != settingsService.hiddenTranslations())
                settingsService.setHiddenTranslations(hidden);
        }
    }
    applyBibleView();
    QObject::connect(&settingsService, &crater::SettingsService::translationOrderChanged,
                     &bibleService, applyBibleView);
    QObject::connect(&settingsService, &crater::SettingsService::hiddenTranslationsChanged,
                     &bibleService, applyBibleView);
    QObject::connect(&settingsService, &crater::SettingsService::preloadTranslationsChanged,
                     &bibleService, [&] {
                         bibleService.setPreloadAll(settingsService.preloadTranslations());
                     });
    // "Clear schedule when Crater closes". Hooked to aboutToQuit, which every
    // clean exit passes through (console close, the updater's quit), and
    // deliberately not to startup: a crash or a killed process skips it, so
    // the schedule of an interrupted service is still there on relaunch.
    // ScheduleService decides what is safe to clear; this only reads the
    // setting at the moment of quitting.
    QObject::connect(&app, &QCoreApplication::aboutToQuit, &scheduleService, [&] {
        if (settingsService.clearScheduleOnClose())
            scheduleService.clearWorkingOnShutdown();
    });
    // NDI sender. Dynamic-loads Processing.NDI.Lib.x64.dll at construction;
    // if absent, NdiService.available stays false and the dialog reflects
    // that. Source window is wired from Main.qml's Component.onCompleted.
    crater::NdiService        ndiService;
    crater::FileDialogService fileDialogService;
    crater::TextContextMenu   textContextMenu;
    // Thin QtGui clipboard shim — lets QML copy scripture text to the system
    // clipboard, with a Win32 fallback for every copy; see ClipboardService.h
    // for both, and why it's in the app target rather than crater-core.
    crater::ClipboardService  clipboardService;
    // LogReportService uploads crater.log to voyagerlabs.tech on an explicit
    // operator action (Settings > Diagnostics) — see ARCHITECTURE.md §11. It
    // takes the path main.cpp logs to so it reports the exact file in use.
    crater::LogReportService  logReportService(logPath);
    // What the console draws with (StartupGuard.h), for Settings >
    // Diagnostics and the notice after a driver crash moved it to OpenGL.
    crater::GraphicsStatus    graphicsStatus;
    // Tutorial, docs and website addresses for Settings > Help.
    crater::HelpLinks         helpLinks;
    // In-app updates (docs/auto-update.md). Constructing it touches nothing
    // but QSettings; the first network request is armed further down, after
    // the UI is up, and only when a check is actually due.
    crater::UpdateService     updateService;
    // Anonymous usage numbers, only once the operator switches them on in
    // Settings > Diagnostics (ARCHITECTURE.md §11). Counts each go-live by kind.
    crater::UsageService      usageService;
    QObject::connect(&projectionService, &crater::ProjectionService::wentLive,
                     &usageService, [&] {
                         usageService.noteWentLive(projectionService.currentItem());
                     });
    // VideoThumbnailer takes &mediaService — it queries allMedia(), writes
    // probed durations back via setVideoMeta(), and uses thumbsDir() for
    // the on-disk layout. Must come after mediaService is constructed.
    crater::VideoThumbnailer  videoThumbnailer(&mediaService);
    // MediaPlaybackService owns one QMediaPlayer per active source URL,
    // refcounted across Preview / Live / Projection subscribers. No
    // dependencies on other services — it's a pure caching player pool.
    crater::MediaPlaybackService mediaPlaybackService;
    // Output volume is persisted in SettingsService (the Live transport's
    // slider and Settings > Media both write it); the player pool just
    // follows. Mute is session-only and lives on the pool itself.
    mediaPlaybackService.setVolume(settingsService.mediaVolume());
    QObject::connect(&settingsService, &crater::SettingsService::mediaVolumeChanged,
                     &mediaPlaybackService, [&] {
                         mediaPlaybackService.setVolume(settingsService.mediaVolume());
                     });
    // Every go-live of a video opens on its first frame. Without this the
    // clip resumed wherever the shared player happened to be: the Preview
    // monitor subscribes to the same per-URL player, so a clip previewed for
    // a minute went live a minute in, and a play-once clip that had already
    // finished in Preview went live as a frozen last frame. Also re-seeds the
    // loop flag from the item, dropping any loop toggle from the last airing.
    QObject::connect(&projectionService, &crater::ProjectionService::wentLive,
                     &mediaPlaybackService, [&] {
                         const QVariantMap item = projectionService.currentItem();
                         if (item.value(QStringLiteral("kind")).toString() != QLatin1String("video"))
                             return;
                         const QString path = item.value(QStringLiteral("mediaPath")).toString();
                         if (path.isEmpty()) return;
                         const QVariant loop = item.value(QStringLiteral("loopVideo"));
                         mediaPlaybackService.cueForLive(QStringLiteral("file:///") + path,
                                                         loop.isValid() ? loop.toBool() : true);
                     });
    // LyricsService is a stateless QML-callable wrapper around the pure
    // crater::lyrics DSL functions (parse / serialize / HTML / palette).
    // Used by NodeRenderer to render formatted lyric/scripture text via
    // Text { textFormat: Text.RichText }, and by the song editor toolbar.
    crater::LyricsService     lyricsService;
    // RichTextHelper drives the song editor's formatting toolbar — bold /
    // italic / underline / color toggles operate on the live QTextCursor
    // of the WYSIWYG TextEdit instance the toolbar targets. Lives in the
    // app target because it depends on QQuickTextDocument (Qt6::Quick),
    // which crater-core can't link per ARCHITECTURE.md §1.
    crater::RichTextHelper    richTextHelper;
    // EasyWorship song-library importer. A one-shot operation object, not a
    // service — the Songs tab's import dialog drives it through signals. It
    // holds no state between runs, so one instance serves every import.
    crater::EasyWorshipImporter easyWorshipImporter;
    // Bible files (Zefania, OpenSong, OSIS, USFM, USX) into the shared
    // library, and removing ones the operator added. Same one-shot shape.
    crater::BibleImporter bibleImporter;
    // BrowserCast (removable feature) — serves the live projection to a TV's
    // web browser over the LAN. Reads projectionService to choose MJPEG vs
    // native-video delivery; its capture source item is wired in Main.qml.
    crater::BrowserCastService browserCastService(&projectionService);
    // Win32 z-order keeper for the projection when it shares the console's
    // display. Installs a native event filter, so it must outlive every
    // window: constructed here, destroyed after app.exec() returns.
    crater::ProjectionLayering projectionLayering;
    qInfo().noquote() << "[startup] crater-core services constructed: +"
                      << startupClock.elapsed() << "ms";

    // ─── Stage 4: register as QML singletons ────────────────────────────
    // Plain Q_OBJECTs registered via qmlRegisterSingletonInstance — main.cpp
    // owns the lifecycle, QML sees them as singletons under the "Crater" URI.
    qmlRegisterSingletonInstance("Crater", 1, 0, "BibleService",       &bibleService);
    qmlRegisterSingletonInstance("Crater", 1, 0, "StrongsService",     &strongsService);
    qmlRegisterSingletonInstance("Crater", 1, 0, "SongService",        &songService);
    qmlRegisterSingletonInstance("Crater", 1, 0, "CollectionService",  &collectionService);
    qmlRegisterSingletonInstance("Crater", 1, 0, "PresentationService", &presentationService);
    qmlRegisterSingletonInstance("Crater", 1, 0, "ScheduleService",    &scheduleService);
    qmlRegisterSingletonInstance("Crater", 1, 0, "ThemeService",       &themeService);
    qmlRegisterSingletonInstance("Crater", 1, 0, "MediaService",       &mediaService);
    qmlRegisterSingletonInstance("Crater", 1, 0, "FontService",        &fontService);
    qmlRegisterSingletonInstance("Crater", 1, 0, "OutputService",      &outputService);
    qmlRegisterSingletonInstance("Crater", 1, 0, "ProjectionService",  &projectionService);
    qmlRegisterSingletonInstance("Crater", 1, 0, "SettingsService",    &settingsService);
    qmlRegisterSingletonInstance("Crater", 1, 0, "ProfileService",     &profileService);
    qmlRegisterSingletonInstance("Crater", 1, 0, "NdiService",         &ndiService);
    // Title bar maximize / restore (WindowChrome.h).
    crater::WindowControls windowControls;
    qmlRegisterSingletonInstance("Crater", 1, 0, "WindowControls",     &windowControls);
    qmlRegisterSingletonInstance("Crater", 1, 0, "FileDialogService",     &fileDialogService);
    qmlRegisterSingletonInstance("Crater", 1, 0, "TextContextMenu",       &textContextMenu);
    qmlRegisterSingletonInstance("Crater", 1, 0, "ClipboardService",      &clipboardService);
    qmlRegisterSingletonInstance("Crater", 1, 0, "LogReportService",      &logReportService);
    qmlRegisterSingletonInstance("Crater", 1, 0, "GraphicsStatus",        &graphicsStatus);
    qmlRegisterSingletonInstance("Crater", 1, 0, "HelpLinks",             &helpLinks);
    qmlRegisterSingletonInstance("Crater", 1, 0, "UpdateService",         &updateService);
    qmlRegisterSingletonInstance("Crater", 1, 0, "UsageService",          &usageService);
    qmlRegisterSingletonInstance("Crater", 1, 0, "VideoThumbnailer",      &videoThumbnailer);
    qmlRegisterSingletonInstance("Crater", 1, 0, "MediaPlaybackService",  &mediaPlaybackService);
    // Per-URL transport view (position / duration / play state) for the Live
    // and Preview video controls. Creatable, unlike the services: each bar
    // owns one and points it at the clip it drives.
    qmlRegisterType<crater::MediaTransport>("Crater", 1, 0, "MediaTransport");
    qmlRegisterSingletonInstance("Crater", 1, 0, "LyricsService",         &lyricsService);
    qmlRegisterSingletonInstance("Crater", 1, 0, "RichTextHelper",        &richTextHelper);
    qmlRegisterSingletonInstance("Crater", 1, 0, "EasyWorshipImporter",   &easyWorshipImporter);
    qmlRegisterSingletonInstance("Crater", 1, 0, "BibleImporter",         &bibleImporter);
    qmlRegisterSingletonInstance("Crater", 1, 0, "BrowserCastService",    &browserCastService);  // BrowserCast (removable feature)
    qmlRegisterSingletonInstance("Crater", 1, 0, "ProjectionLayering",    &projectionLayering);
    // BrowserCast (removable feature) — the LAN server is started on demand
    // by the operator toggle in Settings > Remote Control, not at launch.

    // After every successful import, backfill thumbs for the new videos.
    // The ensureForAllVideos() walk is cheap when nothing is missing, so we
    // also call it once at startup to cover rows imported in prior sessions
    // (e.g. before this feature shipped, or after a thumbs/ dir wipe).
    QObject::connect(&mediaService, &crater::MediaService::importFinished,
                     &videoThumbnailer,
                     [&](int /*imported*/, int /*skipped*/) {
                         videoThumbnailer.ensureForAllVideos();
                     });
    videoThumbnailer.ensureForAllVideos();

    // When an EasyWorship import finishes, refresh SongService so the Songs
    // tab reflects the new songs immediately. The importer wrote songs.sqlite
    // directly on a worker thread, bypassing SongService's in-memory cache —
    // reload() drops that cache and emits allSongsChanged().
    QObject::connect(&easyWorshipImporter, &crater::EasyWorshipImporter::completed,
                     &songService,
                     [&songService](int /*imported*/, int /*skipped*/) {
                         songService.reload();
                     });
    // Likewise a Bible added, replaced or removed: BibleImporter wrote
    // bibles.sqlite on its own connection, so BibleService drops what it
    // cached for that code and every translation list re-reads. A swap
    // changes what two codes mean.
    QObject::connect(&bibleImporter, &crater::BibleImporter::completed, &bibleService,
                     [&bibleService](int, const QString& code, int) { bibleService.libraryChanged(code); });
    QObject::connect(&bibleImporter, &crater::BibleImporter::replaced, &bibleService,
                     [&bibleService](int, const QString& code, const QString& retiredCode, int) {
                         bibleService.libraryChanged(retiredCode);
                         bibleService.libraryChanged(code);
                     });
    QObject::connect(&bibleImporter, &crater::BibleImporter::switchedBack, &bibleService,
                     [&bibleService](int, const QString& code, const QString& retiredCode) {
                         bibleService.libraryChanged(retiredCode);
                         bibleService.libraryChanged(code);
                     });
    QObject::connect(&bibleImporter, &crater::BibleImporter::removed, &bibleService,
                     [&bibleService](int, const QString& code) { bibleService.libraryChanged(code); });

    // Warm up pdfium on a worker thread now so the operator's first PDF
    // view doesn't pay its multi-second one-time global init. No-op when
    // the library has no PDF — see MediaService::prewarmPdf.
    //
    // The before/after elapsed bracket measures only what prewarmPdf()
    // costs the MAIN thread (queuing a QtConcurrent::run task). pdfium's
    // actual cold init runs on the worker and is deliberately NOT counted
    // here — if this delta isn't tiny, the warm-up isn't as off-thread as
    // the design assumes, and that's the bug to chase.
    const qint64 beforePrewarm = startupClock.elapsed();
    mediaService.prewarmPdf();
    qInfo().noquote() << "[startup] pdfium prewarm dispatched (main-thread cost"
                      << (startupClock.elapsed() - beforePrewarm) << "ms): +"
                      << startupClock.elapsed() << "ms";

    // WorkingTheme is per-instance (one per open editor), not a singleton —
    // each invocation of the theme editor creates a fresh one in QML.
    qmlRegisterType<crater::WorkingTheme>("Crater", 1, 0, "WorkingTheme");

    // ─── Stage 5: launch QML ────────────────────────────────────────────
    QQmlApplicationEngine engine;

    QObject::connect(&engine, &QQmlEngine::warnings,
                     [](const QList<QQmlError>& warnings) {
                         for (const QQmlError& w : warnings) {
                             qWarning().noquote() << "QML:" << w.toString();
                         }
                     });

    QObject::connect(
        &engine,
        &QQmlApplicationEngine::objectCreationFailed,
        &app,
        [s = splash.get()]() {
            qCritical() << "QML object creation failed — see warnings above. Exiting.";
            crater::startup::markExit("QML object creation failed");
            s->close();
            QMessageBox::critical(nullptr, QObject::tr("Crater can't start"),
                QObject::tr("Crater could not load its main window.\n\n"
                            "A report will be sent to the Crater team the next time Crater opens."));
            QCoreApplication::exit(-1);
        },
        Qt::QueuedConnection);

    // ─── UI language ────────────────────────────────────────────────────
    // Install the operator's chosen translation catalog BEFORE loadFromModule
    // so the very first paint is already localized (no retranslate needed
    // pre-load). TranslationService also owns the LIVE switch: writing
    // SettingsService.language — or calling TranslationService.setLanguage() —
    // swaps the QTranslator and calls engine.retranslate(), re-evaluating every
    // qsTr() binding across the console with no restart. Must come after the
    // engine exists (it holds the engine to retranslate) and before QML loads
    // (so the singleton resolves and the catalog is already installed).
    crater::TranslationService translationService(&app, &engine, &settingsService);
    translationService.applyPersistedLanguage();
    qmlRegisterSingletonInstance("Crater", 1, 0, "TranslationService", &translationService);

    // Register the PDF image provider BEFORE loading QML so any binding
    // hit during component creation can already resolve image://pdfpage/...
    // URLs. The engine takes ownership of the provider (per Qt docs) — we
    // hand off a heap-allocated instance and never delete it ourselves.
    engine.addImageProvider(QStringLiteral("pdfpage"),
                            new crater::PdfPageImageProvider(&mediaService));

    qInfo() << "Loading QML from module Crater / Main";
    crater::startup::mark("qml loading");
    engine.loadFromModule("Crater", "Main");
    crater::startup::mark("qml loaded");
    qInfo().noquote() << "[startup] QML loaded, main window realized: +"
                      << startupClock.elapsed() << "ms";

    // Hand the operator console back to the Windows shell. Must come after
    // loadFromModule — the HWND does not exist until the root Window is
    // realized — and it is scoped to that one window on purpose: the
    // projection window owns its own fullscreen/windowed chrome and must
    // not be given a resize frame. See WindowChrome.h for why the frameless
    // hint costs us Win+Arrow in the first place.
    if (!engine.rootObjects().isEmpty()) {
        if (auto* consoleWindow =
                qobject_cast<QQuickWindow*>(engine.rootObjects().constFirst())) {
            crater::installNativeWindowChrome(consoleWindow);
            crater::instance::setConsole(consoleWindow);
            fileDialogService.setOwner(consoleWindow);
            textContextMenu.attach(consoleWindow);
            crater::restoreWindowPlacement(consoleWindow);

            // The first painted frame is what "this launch worked" means to
            // the startup guard.
            QObject::connect(consoleWindow, &QQuickWindow::frameSwapped, consoleWindow,
                             [&startupClock] {
                                 crater::startup::markReady();
                                 qInfo().noquote() << "[startup] first frame on screen: +"
                                                   << startupClock.elapsed() << "ms";
                             },
                             static_cast<Qt::ConnectionType>(Qt::DirectConnection
                                                             | Qt::SingleShotConnection));
            // The splash fades out when the console is actually drawn, not
            // when its QML is loaded: between the two the window is on the
            // taskbar with nothing on screen. Queued, since frameSwapped
            // comes from the render thread.
            QObject::connect(consoleWindow, &QQuickWindow::frameSwapped, splash.get(),
                             &crater::StartupSplash::fadeOut,
                             static_cast<Qt::ConnectionType>(Qt::QueuedConnection
                                                             | Qt::SingleShotConnection));
            // A console that opens minimized draws nothing, so don't leave
            // the splash on top of everything waiting for a frame.
            QTimer::singleShot(15000, splash.get(), &crater::StartupSplash::fadeOut);

            // The graphics backend could not start on this PC (an old GPU, a
            // broken driver, a remote session). Unhandled, Qt aborts without
            // a word and Crater simply never appears. Instead, record it and
            // start again one rung down the graphics ladder, which
            // StartupGuard picks from this launch's trace. The ladder ends at
            // Qt Quick's software renderer, so this can't loop.
            QObject::connect(consoleWindow, &QQuickWindow::sceneGraphError, &app,
                             [s = splash.get()](QQuickWindow::SceneGraphError, const QString& message) {
                qCritical().noquote() << "Scene graph error:" << message;
                s->close();
                crater::startup::markFatal(
                    ("scene graph: " + message.left(300)).toUtf8().constData());
                if (crater::startup::mayRestartForGraphics()) {
                    crater::startup::markExit("restarting with simpler graphics");
                    crater::startup::prepareGraphicsRestart();
                    QProcess::startDetached(QCoreApplication::applicationFilePath(),
                                            QCoreApplication::arguments().mid(1));
                    // Gone at once, like the crash path in StartupGuard: a
                    // normal quit would run the aboutToQuit hooks, and
                    // "Clear schedule when Crater closes" would empty the
                    // schedule just because the graphics needed a retry.
                    std::_Exit(1);
                } else {
                    crater::startup::markExit("graphics unavailable");
                    QMessageBox::critical(nullptr, QObject::tr("Crater can't start"),
                        QObject::tr("Crater could not start its display on this computer:\n\n%1\n\n"
                                    "A report will be sent to the Crater team the next time Crater opens.")
                            .arg(message));
                }
                QCoreApplication::exit(1);
            }, Qt::QueuedConnection);
        }
    }

    // ─── Stage 6: wire the headless NDI renderers ───────────────────────
    // Must come AFTER loadFromModule — each renderer shares the engine to
    // resolve the Crater singletons (ProjectionService, SettingsService,
    // AppState, etc.). Loading Main.qml first ensures the Crater module
    // is registered so the inline scene QML in NdiRenderer can `import
    // Crater`. Each NDI output's sender picks the headless path when
    // SettingsService.useHeadlessNdi is true and its renderer's start()
    // succeeds; the built-in output otherwise falls back to the legacy
    // grabToImage path. setEngine builds the built-in output's renderer
    // now; outputs added in Settings > NDI build theirs on first start.
    ndiService.setEngine(&engine);
    // The renderers' scenes live in the engine, so they must be destroyed
    // before it. This guard is declared after the engine, so it unwinds
    // first.
    struct NdiEngineGuard {
        crater::NdiService& ndi;
        ~NdiEngineGuard() { ndi.releaseEngine(); }
    } ndiEngineGuard { ndiService };

    // One sender per NDI output in the registry. The built-in "ndi" always
    // has one; Settings > NDI adds and removes the rest through
    // OutputService, and this keeps the senders in step.
    const auto syncNdiOutputs = [&outputService, &ndiService] {
        QStringList ids;
        for (const crater::OutputBinding& b : outputService.outputs())
            if (b.role == QStringLiteral("ndi")) ids.append(b.id);
        ndiService.syncOutputs(ids);
    };
    syncNdiOutputs();
    QObject::connect(&outputService, &crater::OutputService::outputsChanged,
                     &ndiService, syncNdiOutputs);
    qInfo().noquote() << "[startup] NDI renderer ready, entering event loop: +"
                      << startupClock.elapsed() << "ms";

    // Start NDI with Crater (Settings > NDI > "Start NDI when Crater opens")
    // so OBS or vMix can find the sources before the service starts. Queued
    // to the first event-loop pass so the console paints first, and placed
    // after setEngine so the headless path is available. Starts every NDI
    // output that is switched on. A failure only updates the diagnostics,
    // which Settings > NDI shows. Nothing pops up at startup.
    if (settingsService.ndiStartOnLaunch() && ndiService.available())
        QTimer::singleShot(0, &ndiService, [&ndiService] { ndiService.start(); });

    // Arm the launch-time update check. Returns immediately when auto-check
    // is off or the last one was minutes ago; when it is due, it only starts a
    // timer — the request itself fires well after startup so it never
    // competes with migrations or the first QML load (docs/auto-update.md).
    updateService.armStartupCheck();
    // Does nothing unless usage sharing is on.
    usageService.armStartupReport();

    crater::startup::mark("event loop");
    return app.exec();
}
