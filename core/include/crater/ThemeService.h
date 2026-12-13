// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2024-2026 Eyetu Kingsley. Part of Crater, see LICENSE and NOTICE.

#pragma once

#include "crater/value/Theme.h"
#include "crater/value/ThemeImportReport.h"

#include <QFuture>
#include <QList>
#include <QObject>
#include <QString>
#include <QStringList>
#include <QVariantList>
#include <QVariantMap>

#include <atomic>
#include <memory>

namespace crater {

class MediaService;
class FontService;

// Theme service — CRUD over themes table in app.sqlite.
//
// Themes are declarative token data (JSON in DB). The kv table stores
// per-kind default theme ids (e.g. `default_song_theme_id` -> 1) so the
// projection can resolve "default theme for song" without a separate API.
class ThemeService : public QObject
{
    Q_OBJECT

    Q_PROPERTY(QList<crater::Theme> allThemes READ allThemes NOTIFY allThemesChanged)
    // A background export (exportThemeAsync) in progress, and how far along
    // it is: 0..1 plus a short stage label for the dialog.
    Q_PROPERTY(bool    exportBusy         READ exportBusy         NOTIFY exportBusyChanged)
    Q_PROPERTY(qreal   exportProgress     READ exportProgress     NOTIFY exportProgressChanged)
    Q_PROPERTY(QString exportProgressText READ exportProgressText NOTIFY exportProgressChanged)

public:
    explicit ThemeService(QObject* parent = nullptr);
    ~ThemeService() override;

    // Wire MediaService + FontService so export/import can bundle and
    // restore referenced assets (ARCHITECTURE.md §10). Call once at
    // startup, before any export/import. Optional — ThemeService still
    // works without these wired for non-asset operations (CRUD, default
    // selection, validation), making it testable in isolation.
    void setMediaService(MediaService* media);
    void setFontService(FontService* font);

    QList<crater::Theme> allThemes();

    // Full theme by id; returns empty Theme on miss.
    Q_INVOKABLE crater::Theme theme(qint64 id);

    // Returns the user-selected default theme for a content kind ("song",
    // "scripture", "presentation", "strongs", "overlay"). Falls back to the first built-in of that
    // kind if no explicit default is set.
    Q_INVOKABLE crater::Theme defaultFor(QString kind);

    // Persists the user's default theme selection for a kind. Updates the
    // `kv` table; idempotent.
    Q_INVOKABLE void setDefaultFor(QString kind, qint64 themeId);

    // CRUD.
    Q_INVOKABLE qint64 create(QString kind, QString name, QVariantMap tokens);
    Q_INVOKABLE void   update(qint64 id, QString name, QVariantMap tokens);
    Q_INVOKABLE void   destroy(qint64 id);

    // Pure validation entry point — used by importThemeFile and also
    // exposed to the editor so users see field-level errors before
    // attempting Save. Returns an empty list when tokens are well-formed.
    Q_INVOKABLE QStringList validateTokens(QVariantMap tokens);

    // The same check without an instance, for the profile importer, which
    // validates themes bound for a profile this service does not have open.
    static QStringList validateThemeTokens(const QVariantMap& tokens);

    // ── Layouts (tokens v3) ─────────────────────────────────────────────
    // Thin QML-facing wrappers over crater::tokens (crater/ThemeTokens.h),
    // which is where the reasoning lives. They are on ThemeService purely
    // because it is the singleton QML already has in scope; none of them
    // touch the database, and the C++ side should call crater::tokens
    // directly rather than routing through here.
    //
    // Every one accepts v2 tokens too — a v2 theme reads as a single
    // default layout — so a render surface never has to branch on version.

    // All layouts of a theme, in author order: [{ id, name, default, nodes }].
    Q_INVOKABLE QVariantList themeLayouts(QVariantMap tokens);

    // The nodes to render for `layoutId`, falling back to the theme's
    // default layout when it has no such id. This is the one call the
    // three render surfaces make. `slideMediaId` fills a picture
    // placeholder from the current slide; pass 0 (or omit) for every other
    // content kind. `backgroundMediaId` is the operator's background, put
    // where the design paints its own (tokens::layoutNodes).
    Q_INVOKABLE QVariantList layoutNodes(QVariantMap tokens,
                                         QString     layoutId,
                                         qint64      slideMediaId      = 0,
                                         qint64      backgroundMediaId = 0);

    // Which per-slide fields the resolved layout binds, derived by scanning
    // its nodes: { title, body, subtitle, bodyRight, image } -> bool. The
    // slide editor uses this to show only the fields a design actually
    // renders.
    Q_INVOKABLE QVariantMap layoutSlots(QVariantMap tokens, QString layoutId);

    // True only when the theme really defines this layout id, as opposed to
    // layoutNodes() having fallen back. Lets the editor flag a slide whose
    // design is missing from the current theme instead of showing the
    // fallback as though it had been chosen.
    Q_INVOKABLE bool hasLayout(QVariantMap tokens, QString layoutId);

    // Presentation-layout vocabulary shared across themes, for pickers and
    // for the "add a standard design" path in the theme editor.
    Q_INVOKABLE QStringList standardLayoutIds(QString kind = {});
    Q_INVOKABLE QString     defaultLayoutName(QString layoutId);

    // ── Design with AI ──────────────────────────────────────────────────
    // The brief a user copies out of the theme editor and pastes into an AI
    // to have a theme designed. Pure text assembly, no database. See
    // crater/ThemePrompt.h for why the whole schema is restated inside it.
    //
    // `brief` is the user's own description, empty meaning "your call".
    // `startFrom` is an optional tokens map to evolve rather than replace.
    Q_INVOKABLE QString designPrompt(QString     kind,
                                     QString     brief     = {},
                                     QVariantMap startFrom = {});

    // Parses the AI's reply back into a theme, WITHOUT touching the
    // database. Returns:
    //   { "ok": bool, "error": "...",
    //     "name": "...", "kind": "...", "tokens": { ... } }
    //
    // Separate from importThemeJsonFile because the editor's paste path
    // wants the tokens in hand to load into the working copy, so the user
    // can look at the result and undo it, rather than having a new row
    // appear in the themes list before anyone has seen it.
    //
    // Tolerant of what a chat UI actually produces: surrounding prose and
    // ```json fences are stripped before parsing. Everything past that is
    // the same validation the file importer runs, so a paste that succeeds
    // here cannot fail on save.
    Q_INVOKABLE QVariantMap parseThemeJsonText(QString text);

    // ── Export (ARCHITECTURE.md §10) ────────────────────────────────────
    // Returns the proposed contents of a .craterheme v2 bundle for theme
    // `id`. Used by the export confirmation dialog (Stage 6b) to show the
    // user which media and fonts will be embedded BEFORE the file is
    // written, so they can opt fonts out before redistribution. Shape:
    //   {
    //     "themeName": "...", "themeKind": "...", "appVersion": "...",
    //     "media": [{ "mediaId": 47, "title": "...", "sourcePath": "...",
    //                 "sizeBytes": 12345, "type": "image"|"video"|"pdf" }, ...],
    //     "fonts": {
    //       "bundleable": [{ "family": "Inter", "sourcePath": "...",
    //                        "sizeBytes": 218904 }, ...],
    //       "systemOnly": ["Arial", ...]
    //     }
    //   }
    // Returns an empty map when the theme id doesn't resolve.
    Q_INVOKABLE QVariantMap resolveExportPlan(qint64 id);

    // Writes a .craterheme v2 bundle (zip) to `filePath` atomically.
    // Bundles every referenced media file plus every bundleable font
    // EXCEPT those whose family appears in `excludedFontFamilies`. The
    // export dialog passes its opt-out list here; programmatic callers
    // pass an empty list to bundle everything resolvable.
    //
    // Returns true on success; on failure see lastExportError().
    Q_INVOKABLE bool exportTheme(qint64       id,
                                 QString      filePath,
                                 QStringList  excludedFontFamilies = {});

    // The same export on a worker thread, for the export dialog: a theme
    // with a video background can take a while to package, and on the UI
    // thread the window froze until it finished. Paths are resolved before
    // the worker starts, so it never touches another service. Returns false
    // (see lastExportError) when it could not start. Progress through
    // exportBusy / exportProgress / exportProgressText, the result through
    // exportFinished. One export at a time.
    Q_INVOKABLE bool exportThemeAsync(qint64      id,
                                      QString     filePath,
                                      QStringList excludedFontFamilies = {});

    // Stops a running exportThemeAsync. The partly written file is
    // discarded and exportFinished reports cancelled.
    Q_INVOKABLE void cancelExport();

    bool    exportBusy() const;
    qreal   exportProgress() const;
    QString exportProgressText() const;

    Q_INVOKABLE QString lastExportError() const;

    // ── Import (ARCHITECTURE.md §10) ────────────────────────────────────
    // Reads a .craterheme v2 bundle and inserts it as a new non-builtin
    // theme. Best-effort: per-asset failures populate the import report
    // but do not abort. Catastrophic failures (not a zip, manifest
    // invalid, theme INSERT fails) roll back and leave themeId == 0.
    //
    // Name collisions append " (Import)", " (Import 2)", etc., within
    // the same themeKind.
    //
    // v1 (JSON-only) files are deliberately not supported — they would
    // import with broken mediaId references; we refuse with a clear error
    // pointing the user at re-exporting from the original install.
    Q_INVOKABLE crater::ThemeImportReport importThemeFile(QString filePath);

    // Imports a plain-JSON theme — the format a designer (or Claude) authors
    // by hand. The file is a single JSON object:
    //   { "name": "...", "kind": "song"|"scripture"|"presentation"|"strongs"|"overlay",
    //     "tokens": { "version": 2, "canvas": {...}, "nodes": [...] } }
    // Validates the tokens and inserts a new non-builtin theme with a
    // collision-safe name. Returns the new id, or 0 on failure — see
    // lastImportError() for the parse / validation message.
    //
    // Distinct from importThemeFile (the .craterheme ZIP bundle): a JSON theme
    // references no bundled media/font assets, so it skips the entire asset
    // relocation machinery — gradients, solid colors and system fonts only.
    // See qt/docs/theme-schema.md for the authored format.
    Q_INVOKABLE qint64 importThemeJsonFile(QString filePath);

    Q_INVOKABLE QString lastImportError() const;

    // Removes any leftover .import-staging/<uuid>/ directories from a
    // process kill mid-import. Idempotent. Call once at startup, after
    // FontService and MediaService are constructed (Stage 7c).
    static void sweepImportStaging();

    // Deep-copies an existing theme (built-in or user) with a new name.
    // Returns the new id, or 0 on failure.
    Q_INVOKABLE qint64 duplicateTheme(qint64 id, QString newName);

    // Re-read the library after another connection wrote to it (opening a
    // schedule file merges its themes, media, songs and decks into this
    // profile's databases from a worker thread; see ProfileService).
    void reload();

signals:
    void allThemesChanged();
    // Fires when a default-for-kind selection changes. Separate from
    // allThemesChanged because the kv-table writes done by setDefaultFor
    // don't touch the themes table — overloading allThemesChanged would
    // force every tile to recompute on unrelated edits.
    void defaultsChanged();
    void exportBusyChanged();
    void exportProgressChanged();
    // `error` is empty on success. A cancelled export reports ok = false,
    // cancelled = true.
    void exportFinished(bool ok, bool cancelled, QString error, QString filePath);

private:
    struct Impl;
    std::unique_ptr<Impl> m_impl;
    QString m_lastImportError;
    QString m_lastExportError;
    MediaService* m_media = nullptr;
    FontService*  m_fonts = nullptr;
    bool          m_exportBusy = false;
    qreal         m_exportProgress = 0;
    QString       m_exportProgressText;
    std::shared_ptr<std::atomic<bool>> m_exportCancel;
    QFuture<void> m_exportTask;
    void invalidateCache();
};

}  // namespace crater
