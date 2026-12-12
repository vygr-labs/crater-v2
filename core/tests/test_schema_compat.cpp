// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2024-2026 Eyetu Kingsley. Part of Crater, see LICENSE and NOTICE.

// Data from a newer Crater: the compatibility record, the refusal, and the
// way back through the copy kept before an upgrade. Everything runs through
// the real app migrations, and "newer" is made by raising user_version past
// them, which is exactly what a newer build's migration leaves behind.

#include <QCoreApplication>
#include <QDir>
#include <QFile>
#include <QDateTime>
#include <QFileInfo>
#include <QStandardPaths>
#include <QTest>

#include "crater/Bootstrap.h"

#include "db/Connection.h"
#include "db/DbPaths.h"
#include "db/Migrator.h"
#include "db/Statement.h"

using crater::db::Connection;
using crater::db::DbPaths;
using crater::db::Migrator;

class TestSchemaCompat : public QObject
{
    Q_OBJECT

private:
    QString m_dataDir;
    qint64  m_appHighest = 0;

    void freshDataDir()
    {
        QDir(m_dataDir).removeRecursively();
        QDir().mkpath(m_dataDir);
    }

    static QString meta(const QString& path, const QString& key)
    {
        Connection conn(path, crater::db::OpenMode::ReadOnly);
        auto q = conn.prepare(u"SELECT value FROM crater_meta WHERE key = ?");
        q.bind(1, key);
        return q.step() ? q.columnText(0) : QString();
    }

    static void setMeta(const QString& path, const QString& key, const QString& value)
    {
        Connection conn(path);
        auto q = conn.prepare(u"INSERT OR REPLACE INTO crater_meta (key, value) VALUES (?, ?)");
        q.bind(1, key).bind(2, value);
        q.step();
    }

    static qint64 userVersion(const QString& path)
    {
        Connection conn(path, crater::db::OpenMode::ReadOnly);
        return conn.userVersion();
    }

    // What a newer build leaves: the schema moved past ours, its version
    // recorded, and how far back it is still readable.
    static void makeNewer(const QString& path, qint64 version, const QString& savedBy,
                          qint64 oldestReader)
    {
        Connection conn(path);
        conn.setUserVersion(version);
        conn.exec(u"CREATE TABLE IF NOT EXISTS from_the_future (x INTEGER)");
        auto q = conn.prepare(u"INSERT OR REPLACE INTO crater_meta (key, value) VALUES (?, ?)");
        q.bind(1, QStringLiteral("saved_by")).bind(2, savedBy);
        q.step();
        q.reset(true);
        q.bind(1, QStringLiteral("oldest_reader")).bind(2, QString::number(oldestReader));
        q.step();
    }

    // Upgrade backups are plain copies of the database file. Checkpoint
    // first so the copy holds everything, as it would after a clean exit.
    static void copyAsBackup(const QString& path, const QString& to)
    {
        { Connection conn(path); conn.exec(u"PRAGMA wal_checkpoint(TRUNCATE)"); }
        QFile::remove(to);
        QVERIFY(QFile::copy(path, to));
    }

private slots:
    void initTestCase()
    {
        QStandardPaths::setTestModeEnabled(true);
        QCoreApplication::setApplicationVersion(QStringLiteral("0.9.0"));
        m_dataDir = QStandardPaths::writableLocation(QStandardPaths::AppDataLocation);
        QVERIFY(!m_dataDir.isEmpty());
        freshDataDir();
        crater::runAllMigrations();
        m_appHighest = userVersion(DbPaths::appDbPath());
        QVERIFY(m_appHighest > 0);
    }

    void cleanupTestCase() { QDir(m_dataDir).removeRecursively(); }

    void markerIsRead()
    {
        QVERIFY(Migrator::readableByOlderVersions(u"-- compat: older-versions-can-read\nALTER TABLE t ADD c;"));
        QVERIFY(Migrator::readableByOlderVersions(u"-- Adds c.\r\n--   compat:  older-versions-can-read  \r\nALTER TABLE t ADD c;"));
        QVERIFY(!Migrator::readableByOlderVersions(u"-- Adds c.\nALTER TABLE t ADD c;"));
        // Only as a line of its own: mentioning it in prose doesn't count.
        QVERIFY(!Migrator::readableByOlderVersions(u"-- not marked compat: older-versions-can-read, see below\n"));
    }

    void oldestReaderIsNewestUnmarked()
    {
        QCOMPARE(Migrator::oldestReader({ { 1, false }, { 2, false }, { 3, true }, { 4, true } }), 2);
        QCOMPARE(Migrator::oldestReader({ { 3, true }, { 1, false }, { 5, false }, { 4, true } }), 5);
        QCOMPARE(Migrator::oldestReader({}), 0);
    }

    void freshDataIsRecorded()
    {
        freshDataDir();
        crater::runAllMigrations();
        // No shipped migration is marked, so only this schema reads it.
        QCOMPARE(meta(DbPaths::appDbPath(), QStringLiteral("oldest_reader")).toLongLong(), m_appHighest);
        QCOMPARE(meta(DbPaths::appDbPath(), QStringLiteral("saved_by")), QStringLiteral("0.9.0"));
        QVERIFY(!meta(DbPaths::songsDbPath(), QStringLiteral("oldest_reader")).isEmpty());
        QVERIFY(!meta(DbPaths::biblesDbPath(), QStringLiteral("oldest_reader")).isEmpty());
    }

    void dataFromBeforeTheRecordGetsOne()
    {
        freshDataDir();
        crater::runAllMigrations();
        { Connection conn(DbPaths::appDbPath()); conn.exec(u"DROP TABLE crater_meta"); }
        crater::runAllMigrations();
        QCOMPARE(meta(DbPaths::appDbPath(), QStringLiteral("saved_by")), QStringLiteral("0.9.0"));
    }

    // A later launch of an older-but-same-schema build doesn't claim to have
    // saved it: the record keeps naming the build that upgraded it.
    void sameSchemaKeepsTheUpgrader()
    {
        freshDataDir();
        crater::runAllMigrations();
        setMeta(DbPaths::appDbPath(), QStringLiteral("saved_by"), QStringLiteral("0.9.4"));
        crater::runAllMigrations();
        QCOMPARE(meta(DbPaths::appDbPath(), QStringLiteral("saved_by")), QStringLiteral("0.9.4"));
    }

    void newerReadableDataOpensUnchanged()
    {
        freshDataDir();
        crater::runAllMigrations();
        const QString app = DbPaths::appDbPath();
        makeNewer(app, m_appHighest + 2, QStringLiteral("1.2.0"), m_appHighest);

        QVERIFY(crater::findNewerData().isEmpty());
        crater::runAllMigrations();   // must not throw
        QCOMPARE(userVersion(app), m_appHighest + 2);
        // The newer build's record is left as it wrote it.
        QCOMPARE(meta(app, QStringLiteral("saved_by")), QStringLiteral("1.2.0"));
        QCOMPARE(meta(app, QStringLiteral("oldest_reader")).toLongLong(), m_appHighest);
    }

    void newerUnreadableDataIsRefusedUntouched()
    {
        freshDataDir();
        crater::runAllMigrations();
        const QString app = DbPaths::appDbPath();
        makeNewer(app, m_appHighest + 1, QStringLiteral("1.2.0"), m_appHighest + 1);

        try {
            crater::runAllMigrations();
            QFAIL("newer data was opened");
        } catch (const crater::NewerDataError& e) {
            QCOMPARE(e.databases().size(), 1);
            const crater::NewerData& d = e.databases().first();
            QCOMPARE(d.name, QStringLiteral("app"));
            QCOMPARE(d.savedBy, QStringLiteral("1.2.0"));
            QCOMPARE(d.dataVersion, m_appHighest + 1);
            QCOMPARE(d.knownVersion, m_appHighest);
            QVERIFY(d.backupPath.isEmpty());
        }
        QCOMPARE(userVersion(app), m_appHighest + 1);
        QCOMPARE(meta(app, QStringLiteral("saved_by")), QStringLiteral("1.2.0"));
    }

    void newerDataWithNoRecordIsRefused()
    {
        freshDataDir();
        crater::runAllMigrations();
        const QString app = DbPaths::appDbPath();
        { Connection conn(app); conn.exec(u"DROP TABLE crater_meta"); conn.setUserVersion(m_appHighest + 1); }
        const auto newer = crater::findNewerData();
        QCOMPARE(newer.size(), 1);
        QVERIFY(newer.first().savedBy.isEmpty());
    }

    // Every refused database is listed at once, and none is migrated first.
    void everyNewerDatabaseIsListed()
    {
        freshDataDir();
        crater::runAllMigrations();
        const qint64 songs = userVersion(DbPaths::songsDbPath());
        makeNewer(DbPaths::songsDbPath(), songs + 1, QStringLiteral("1.2.0"), songs + 1);
        makeNewer(DbPaths::appDbPath(), m_appHighest + 1, QStringLiteral("1.2.0"), m_appHighest + 1);
        QCOMPARE(crater::findNewerData().size(), 2);
    }

    void backupIsFoundAndRestored()
    {
        freshDataDir();
        crater::runAllMigrations();
        const QString app = DbPaths::appDbPath();
        { Connection conn(app); conn.exec(u"CREATE TABLE marker_old (x INTEGER)"); }
        // Two copies an upgrade left: one this build can open, and one from a
        // later upgrade that it can't.
        copyAsBackup(app, app + QStringLiteral(".backup-pre-v%1.sqlite").arg(m_appHighest + 1));
        makeNewer(app, m_appHighest + 1, QStringLiteral("1.2.0"), m_appHighest + 1);
        copyAsBackup(app, app + QStringLiteral(".backup-pre-v%1.sqlite").arg(m_appHighest + 2));
        makeNewer(app, m_appHighest + 2, QStringLiteral("1.3.0"), m_appHighest + 2);
        // Something the newer build wrote after its upgrade. Closed before
        // restoring, as at startup: Windows can't rename an open database.
        { Connection conn(app); conn.exec(u"CREATE TABLE marker_new (x INTEGER)"); }

        const auto newer = crater::findNewerData();
        QCOMPARE(newer.size(), 1);
        QCOMPARE(newer.first().backupPath,
                 app + QStringLiteral(".backup-pre-v%1.sqlite").arg(m_appHighest + 1));
        QVERIFY(newer.first().backupTime.isValid());

        const QStringList asides = crater::restoreBackups(newer);
        QCOMPARE(asides.size(), 1);
        const QString aside = asides.first();
        QVERIFY(QFile::exists(aside));

        crater::runAllMigrations();
        QCOMPARE(userVersion(app), m_appHighest);
        {
            Connection conn(app, crater::db::OpenMode::ReadOnly);
            QVERIFY(conn.prepare(u"SELECT 1 FROM sqlite_master WHERE name = 'marker_old'").step());
            QVERIFY(!conn.prepare(u"SELECT 1 FROM sqlite_master WHERE name = 'marker_new'").step());
        }
        // The set-aside data is whole: its last writes came with it.
        {
            Connection conn(aside, crater::db::OpenMode::ReadOnly);
            QCOMPARE(conn.userVersion(), m_appHighest + 2);
            QVERIFY(conn.prepare(u"SELECT 1 FROM sqlite_master WHERE name = 'marker_new'").step());
        }
    }

    void damagedBackupPutsEverythingBack()
    {
        freshDataDir();
        crater::runAllMigrations();
        const QString app = DbPaths::appDbPath();
        const QString backup = app + QStringLiteral(".backup-pre-v%1.sqlite").arg(m_appHighest + 1);
        copyAsBackup(app, backup);
        makeNewer(app, m_appHighest + 1, QStringLiteral("1.2.0"), m_appHighest + 1);
        { Connection conn(app); conn.exec(u"PRAGMA wal_checkpoint(TRUNCATE)"); }
        // Keep the header, wreck the pages behind it.
        {
            QFile f(backup);
            QVERIFY(f.open(QIODevice::ReadWrite));
            f.seek(4096);
            f.write(QByteArray(int(f.size() - 4096), '\xA5'));
        }

        const auto newer = crater::findNewerData();
        QCOMPARE(newer.size(), 1);
        QVERIFY_THROWS_EXCEPTION(std::runtime_error, crater::restoreBackups(newer));
        QCOMPARE(userVersion(app), m_appHighest + 1);
        QCOMPARE(meta(app, QStringLiteral("saved_by")), QStringLiteral("1.2.0"));
        QCOMPARE(QDir(m_dataDir).entryList({ QStringLiteral("*.newer-v*") }, QDir::Files).size(), 0);
        QCOMPARE(QDir(m_dataDir).entryList({ QStringLiteral("*.restoring*") }, QDir::Files).size(), 0);
    }

    // Two databases newer, one good backup and one damaged: neither is
    // swapped. A half-restored set would look like lost data.
    void restoreIsAllOrNothing()
    {
        freshDataDir();
        crater::runAllMigrations();
        const QString app   = DbPaths::appDbPath();
        const QString songs = DbPaths::songsDbPath();
        const qint64 songsV = userVersion(songs);
        // Databases are restored bibles, songs, app: the good songs copy
        // goes first, so a per-database restore would already have swapped
        // it when the app copy fails.
        const QString appBackup = app + QStringLiteral(".backup-pre-v%1.sqlite").arg(m_appHighest + 1);
        copyAsBackup(app, appBackup);
        copyAsBackup(songs, songs + QStringLiteral(".backup-pre-v%1.sqlite").arg(songsV + 1));
        makeNewer(app, m_appHighest + 1, QStringLiteral("1.2.0"), m_appHighest + 1);
        makeNewer(songs, songsV + 1, QStringLiteral("1.2.0"), songsV + 1);
        {
            QFile f(appBackup);
            QVERIFY(f.open(QIODevice::ReadWrite));
            f.seek(4096);
            f.write(QByteArray(int(f.size() - 4096), '\xA5'));
        }

        const auto newer = crater::findNewerData();
        QCOMPARE(newer.size(), 2);
        QVERIFY_THROWS_EXCEPTION(std::runtime_error, crater::restoreBackups(newer));
        QCOMPARE(userVersion(app), m_appHighest + 1);
        QCOMPARE(userVersion(songs), songsV + 1);
        QCOMPARE(QDir(m_dataDir).entryList({ QStringLiteral("*.newer-v*") }, QDir::Files).size(), 0);
        QCOMPARE(QDir(m_dataDir).entryList({ QStringLiteral("*.restoring*") }, QDir::Files).size(), 0);
    }

    // The copy the person expects back is the most recent one, even when an
    // older backup sits at a higher schema (taken before an earlier rollback).
    void mostRecentBackupWins()
    {
        freshDataDir();
        crater::runAllMigrations();
        const QString app = DbPaths::appDbPath();
        const QString older = app + QStringLiteral(".backup-pre-v%1.sqlite").arg(m_appHighest + 1);
        const QString recent = app + QStringLiteral(".backup-pre-v%1.sqlite").arg(m_appHighest + 2);
        copyAsBackup(app, older);
        copyAsBackup(app, recent);
        // The recent copy is a schema behind (made by a build one step older).
        { Connection conn(recent); conn.setUserVersion(m_appHighest - 1); }
        {
            QFile o(older), r(recent);
            QVERIFY(o.open(QIODevice::ReadWrite));
            QVERIFY(o.setFileTime(QDateTime::currentDateTime().addMonths(-9), QFileDevice::FileModificationTime));
            QVERIFY(r.open(QIODevice::ReadWrite));
            QVERIFY(r.setFileTime(QDateTime::currentDateTime().addDays(-1), QFileDevice::FileModificationTime));
        }
        makeNewer(app, m_appHighest + 2, QStringLiteral("1.3.0"), m_appHighest + 2);

        const auto newer = crater::findNewerData();
        QCOMPARE(newer.size(), 1);
        QCOMPARE(newer.first().backupPath, recent);
    }
};

int main(int argc, char* argv[])
{
    QCoreApplication app(argc, argv);
    TestSchemaCompat tc;
    return QTest::qExec(&tc, argc, argv);
}

#include "test_schema_compat.moc"
