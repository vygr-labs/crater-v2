// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2024-2026 Eyetu Kingsley. Part of Crater, see LICENSE and NOTICE.

// Timers & messages themes: the 'overlay' theme kind V016 adds, the five
// built-ins it seeds, and the countdown / count up / clock / message
// designs (scripts/gen-overlay-themes.py has the reasoning).

#include <QDir>
#include <QFile>
#include <QGuiApplication>
#include <QJsonDocument>
#include <QObject>
#include <QStandardPaths>
#include <QTest>

#include "crater/Bootstrap.h"
#include "crater/ThemeService.h"
#include "crater/ThemeTokens.h"
#include "crater/WorkingTheme.h"

#include "db/Connection.h"
#include "db/DbPaths.h"
#include "db/Statement.h"

namespace {

QVariantMap tokensFrom(const QString& json)
{
    return QJsonDocument::fromJson(json.toUtf8()).toVariant().toMap();
}

// One design only: the clock and the message fall back to it.
QVariantMap oneDesignTokens()
{
    return tokensFrom(QStringLiteral(R"({
        "version": 3, "canvas": {"width": 1920, "height": 1080},
        "layouts": [{"id": "countdown", "name": "Countdown", "default": true, "nodes": [
            {"id": "t", "kind": "text",
             "style": {"x": 5, "y": 40, "width": 90, "height": 20, "color": "#ffffff", "tabularNumbers": true},
             "data": {"linkage": "overlayText"}},
            {"id": "c", "kind": "text", "style": {"x": 5, "y": 62, "width": 90, "height": 8, "color": "#ffffff"},
             "data": {"linkage": "overlayCaption"}}
        ]}]})"));
}

QStringList linkagesOf(const QVariantList& nodes)
{
    QStringList out;
    for (const QVariant& v : nodes)
        out << v.toMap().value(QStringLiteral("data")).toMap().value(QStringLiteral("linkage")).toString();
    return out;
}

}  // namespace

class TestOverlayThemes : public QObject
{
    Q_OBJECT

private:
    QString m_dataDir;

    void freshDataDir()
    {
        QDir(m_dataDir).removeRecursively();
        QDir().mkpath(m_dataDir);
    }

    static qint64 scalar(const QString& sql)
    {
        crater::db::Connection conn(crater::db::DbPaths::appDbPath());
        auto q = conn.prepare(sql);
        return q.step() ? q.columnInt64(0) : -1;
    }

private slots:
    void initTestCase()
    {
        QStandardPaths::setTestModeEnabled(true);
        m_dataDir = QStandardPaths::writableLocation(QStandardPaths::AppDataLocation);
        QVERIFY(!m_dataDir.isEmpty());
    }

    void cleanupTestCase()
    {
        QDir(m_dataDir).removeRecursively();
    }

    // Full screen is the default until someone picks another: the look the
    // overlay had before themes.
    void freshInstallDefaultsToFullScreen()
    {
        freshDataDir();
        crater::runAllMigrations();
        crater::ThemeService themes;
        const crater::Theme t = themes.defaultFor(QStringLiteral("overlay"));
        QCOMPARE(t.name, QStringLiteral("Full screen"));
        QCOMPARE(t.kind, QStringLiteral("overlay"));
        QVERIFY(t.isBuiltin);
        QCOMPARE(scalar(QStringLiteral("SELECT count(*) FROM themes WHERE kind = 'overlay' AND is_builtin = 1")), 6);
    }

    // Every built-in validates and carries all four designs, each with the
    // overlay text, and the timer designs with the caption too.
    void builtInsCarryEveryDesign()
    {
        freshDataDir();
        crater::runAllMigrations();
        crater::ThemeService themes;
        int seen = 0;
        for (const crater::Theme& t : themes.allThemes()) {
            if (!t.isBuiltin || t.kind != QLatin1String("overlay")) continue;
            ++seen;
            QCOMPARE(themes.validateTokens(t.tokens), QStringList());
            for (const QString& id : crater::tokens::standardLayoutIds(QStringLiteral("overlay"))) {
                QVERIFY2(themes.hasLayout(t.tokens, id), qPrintable(t.name + " / " + id));
                const QStringList l = linkagesOf(themes.layoutNodes(t.tokens, id, 0, 0));
                QVERIFY2(l.contains(QStringLiteral("overlayText")), qPrintable(t.name + " / " + id));
                if (id == QLatin1String("countdown") || id == QLatin1String("countUp"))
                    QVERIFY2(l.contains(QStringLiteral("overlayCaption")), qPrintable(t.name + " / " + id));
            }
        }
        QCOMPARE(seen, 6);
    }

    // A theme with only a countdown design still shows a clock and a
    // message: they fall back to it.
    void missingDesignsFallBackToTheDefault()
    {
        freshDataDir();
        crater::runAllMigrations();
        crater::ThemeService themes;
        const QVariantMap tok = oneDesignTokens();
        QCOMPARE(themes.validateTokens(tok), QStringList());
        const qint64 id = themes.create(QStringLiteral("overlay"), QStringLiteral("Ours"), tok);
        QVERIFY(id > 0);
        QVERIFY(!themes.hasLayout(tok, QStringLiteral("clock")));
        QVERIFY(linkagesOf(themes.layoutNodes(tok, QStringLiteral("clock"), 0, 0))
                    .contains(QStringLiteral("overlayText")));
        QVERIFY(linkagesOf(themes.layoutNodes(tok, QStringLiteral("message"), 0, 0))
                    .contains(QStringLiteral("overlayText")));
        themes.setDefaultFor(QStringLiteral("overlay"), id);
        QCOMPARE(themes.defaultFor(QStringLiteral("overlay")).id, id);
    }

    // The editor's "Add design" menu offers the overlay's own designs for
    // an overlay theme and the deck designs for everything else.
    void standardDesignsFollowTheKind()
    {
        QCOMPARE(crater::tokens::standardLayoutIds(QStringLiteral("overlay")),
                 (QStringList{ "countdown", "countUp", "clock", "message" }));
        QVERIFY(crater::tokens::standardLayoutIds().contains(QStringLiteral("section")));
        QCOMPARE(crater::tokens::defaultLayoutName(QStringLiteral("countUp")), QStringLiteral("Count up"));

        crater::WorkingTheme wt;
        wt.loadFrom(oneDesignTokens());
        QCOMPARE(wt.unusedStandardLayoutIds(QStringLiteral("overlay")),
                 (QStringList{ "countUp", "clock", "message" }));

        // An added overlay design copies the default's time and caption and
        // gains no slide title or body.
        QVERIFY(!wt.addLayout(QStringLiteral("clock"), {}).isEmpty());
        wt.setCurrentLayout(QStringLiteral("clock"));
        QStringList l;
        for (const QVariant& v : wt.nodes())
            l << v.toMap().value(QStringLiteral("data")).toMap().value(QStringLiteral("linkage")).toString();
        l.sort();
        QCOMPARE(l, (QStringList{ "overlayCaption", "overlayText" }));
    }

    void overlayThemeFileImports()
    {
        freshDataDir();
        crater::runAllMigrations();
        const QString path = QDir(m_dataDir).filePath(QStringLiteral("mine.theme.json"));
        {
            QFile f(path);
            QVERIFY(f.open(QIODevice::WriteOnly));
            QVariantMap env{ { QStringLiteral("name"), QStringLiteral("From a file") },
                             { QStringLiteral("kind"), QStringLiteral("overlay") },
                             { QStringLiteral("tokens"), oneDesignTokens() } };
            f.write(QJsonDocument::fromVariant(env).toJson());
        }
        crater::ThemeService themes;
        const qint64 id = themes.importThemeJsonFile(path);
        QVERIFY2(id > 0, qPrintable(themes.lastImportError()));
        QCOMPARE(themes.theme(id).kind, QStringLiteral("overlay"));
    }

    // An upgrade keeps every theme and id, and the next id is still past
    // the highest ever handed out.
    void upgradeKeepsEveryThemeAndId()
    {
        freshDataDir();
        crater::runAllMigrations();
        qint64 ours = 0;
        {
            crater::ThemeService themes;
            ours = themes.create(QStringLiteral("song"), QStringLiteral("Ours"),
                                 themes.defaultFor(QStringLiteral("song")).tokens);
            QVERIFY(ours > 0);
        }
        const qint64 before = scalar(QStringLiteral("SELECT count(*) FROM themes WHERE kind <> 'overlay'"));
        {
            crater::db::Connection conn(crater::db::DbPaths::appDbPath());
            conn.exec(u"DELETE FROM themes WHERE kind = 'overlay'");
            conn.exec(u"UPDATE themes SET created_at = created_at - 86400000");
            conn.setUserVersion(15);
        }
        crater::runAllMigrations();
        QCOMPARE(scalar(QStringLiteral("SELECT count(*) FROM themes WHERE kind <> 'overlay'")), before);
        QCOMPARE(scalar(QStringLiteral("SELECT count(*) FROM themes WHERE kind = 'overlay' AND is_builtin = 1")), 6);
        crater::ThemeService themes;
        QCOMPARE(themes.theme(ours).name, QStringLiteral("Ours"));
        QVERIFY(scalar(QStringLiteral("SELECT min(id) FROM themes WHERE kind = 'overlay'")) > ours);
    }
};

QTEST_MAIN(TestOverlayThemes)
#include "test_overlay_themes.moc"
