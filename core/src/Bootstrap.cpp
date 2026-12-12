// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2024-2026 Eyetu Kingsley. Part of Crater, see LICENSE and NOTICE.

#include "crater/Bootstrap.h"

#include "db/BibleExtras.h"
#include "db/Connection.h"
#include "db/DbPaths.h"
#include "db/Error.h"
#include "db/Migrator.h"
#include "db/Statement.h"
#include "profile/ProfileArchive.h"

#include <QDebug>
#include <QDir>
#include <QFile>
#include <QFileInfo>
#include <QtEndian>

#include <QString>
#include <QStringLiteral>

namespace crater {

namespace {

struct DbFile {
    const char* name;
    QString     path;
};

QList<DbFile> databases()
{
    return {
        { "bibles", db::DbPaths::biblesDbPath() },
        { "songs",  db::DbPaths::songsDbPath()  },
        { "app",    db::DbPaths::appDbPath()    },
    };
}

// user_version straight from the file header (bytes 60..63, big-endian), so
// looking over backups opens no connection and leaves no -wal or -shm files
// beside them. -1 when the file isn't an SQLite database. A backup is a plain
// copy of the main file, so its header is the whole truth.
qint64 headerUserVersion(const QString& path)
{
    QFile f(path);
    if (!f.open(QIODevice::ReadOnly)) return -1;
    const QByteArray head = f.read(100);
    if (head.size() < 100 || !head.startsWith(QByteArrayLiteral("SQLite format 3\0"))) return -1;
    return qFromBigEndian<qint32>(head.constData() + 60);
}

// The newest backup Migrator left beside `path` that a build knowing up to
// `knownVersion` can open: the highest schema at or under it, the most recent
// file on a tie.
void findBackup(NewerData& d)
{
    const QFileInfo info(d.path);
    const QStringList names = info.dir().entryList(
        { info.fileName() + QStringLiteral(".backup-pre-v*.sqlite") }, QDir::Files);
    qint64 bestVersion = 0;
    for (const QString& name : names) {
        const QString candidate = info.dir().filePath(name);
        const qint64 v = headerUserVersion(candidate);
        if (v <= 0 || v > d.knownVersion) continue;
        const QDateTime when = QFileInfo(candidate).lastModified();
        if (v > bestVersion || (v == bestVersion && when > d.backupTime)) {
            bestVersion  = v;
            d.backupPath = candidate;
            d.backupTime = when;
        }
    }
}

const char* const kSidecars[] = { "", "-wal", "-shm" };

}  // namespace

NewerDataError::NewerDataError(QList<NewerData> databases)
    : std::runtime_error("Crater data was upgraded by a newer version")
    , m_databases(std::move(databases))
{}

QList<NewerData> findNewerData()
{
    QList<NewerData> out;
    for (const DbFile& f : databases()) {
        if (!QFile::exists(f.path)) continue;
        db::Connection conn(f.path, db::OpenMode::ReadOnly,
                            QStringLiteral("Compat-%1").arg(QLatin1String(f.name)));
        const auto newer = db::Migrator::checkNewer(conn, QString::fromLatin1(f.name));
        if (!newer) continue;
        NewerData d;
        d.name         = newer->dbName;
        d.path         = newer->path;
        d.dataVersion  = newer->dataVersion;
        d.knownVersion = newer->knownVersion;
        d.savedBy      = newer->savedBy;
        findBackup(d);
        out.append(d);
    }
    return out;
}

QString restoreBackup(const NewerData& d)
{
    if (d.backupPath.isEmpty())
        throw std::runtime_error("no backup to restore");
    const qint64 backupVersion = headerUserVersion(d.backupPath);
    if (backupVersion <= 0 || backupVersion > d.knownVersion)
        throw std::runtime_error("the backup can't be opened by this version");

    const QString stamp = QDateTime::currentDateTime().toString(QStringLiteral("yyyyMMdd-HHmmss"));
    const QString aside = QStringLiteral("%1.newer-v%2-%3.sqlite").arg(d.path).arg(d.dataVersion).arg(stamp);

    // Rename the database with its write-ahead log and shared-memory file,
    // keeping their suffixes, so the set-aside copy still opens as a whole.
    // A -wal left at the old name would be replayed into the backup.
    QStringList moved;
    auto putBack = [&] {
        for (const char* sfx : kSidecars) QFile::remove(d.path + QLatin1String(sfx));
        for (const QString& sfx : moved) QFile::rename(aside + sfx, d.path + sfx);
    };
    for (const char* sfx : kSidecars) {
        const QString s = QLatin1String(sfx);
        if (!QFile::exists(d.path + s)) continue;
        if (!QFile::rename(d.path + s, aside + s)) {
            putBack();
            throw std::runtime_error(QStringLiteral("could not move %1 aside").arg(d.path + s).toStdString());
        }
        moved.append(s);
    }

    if (!QFile::copy(d.backupPath, d.path)) {
        putBack();
        throw std::runtime_error(QStringLiteral("could not copy %1").arg(d.backupPath).toStdString());
    }
    QFile(d.path).setPermissions(QFile::ReadOwner | QFile::WriteOwner | QFile::ReadUser | QFile::WriteUser);

    try {
        db::Connection conn(d.path, db::OpenMode::ReadWrite, QStringLiteral("Restore"));
        auto check = conn.prepare(u"PRAGMA quick_check");
        const QString verdict = check.step() ? check.columnText(0) : QString();
        if (verdict != QLatin1String("ok"))
            throw db::Error(QStringLiteral("the backup is damaged (%1)").arg(verdict));
    } catch (const db::Error& e) {
        putBack();
        throw std::runtime_error(e.message().toStdString());
    }

    qInfo().noquote() << "Restored" << d.name << "from" << d.backupPath
                      << "(v" << backupVersion << "); the newer data is kept at" << aside;
    return aside;
}

void runAllMigrations()
{
    // Look before touching anything, and at every database at once, so a
    // rollback is one decision rather than one per database, and refusing
    // the second database can't leave the first one already migrated.
    if (QList<NewerData> newer = findNewerData(); !newer.isEmpty())
        throw NewerDataError(std::move(newer));

    // Each DB gets a scoped connection so it closes before services open
    // their own. Migrator throws on failure; we let it propagate.
    // Labels show up in the COMMIT/ROLLBACK trace + the BUSY diagnostic
    // so a migration-time write contention has a distinct identity from
    // the steady-state service connections that open later.
    {
        db::Connection conn(db::DbPaths::biblesDbPath(),
                            db::OpenMode::ReadWriteCreate,
                            QStringLiteral("Migrator-bibles"));
        db::Migrator::run(conn, QStringLiteral("bibles"));
        db::ensureBibleExtras(conn);
    }
    {
        db::Connection conn(db::DbPaths::songsDbPath(),
                            db::OpenMode::ReadWriteCreate,
                            QStringLiteral("Migrator-songs"));
        db::Migrator::run(conn, QStringLiteral("songs"));
    }
    {
        db::Connection conn(db::DbPaths::appDbPath(),
                            db::OpenMode::ReadWriteCreate,
                            QStringLiteral("Migrator-app"));
        db::Migrator::run(conn, QStringLiteral("app"));
    }

    // One shared Bible library. Profiles made before it kept their own
    // bibles.sqlite; fold any translation only a profile has into the shared
    // one. A no-op once every profile has been merged. A failure here must
    // not stop startup: the shared library still works without the extras.
    try {
        profile::consolidateProfileBibles();
    } catch (const db::Error& e) {
        qWarning().noquote() << "Shared Bibles: consolidation failed:" << e.message();
    }
}

}  // namespace crater
