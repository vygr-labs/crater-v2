// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2024-2026 Eyetu Kingsley. Part of Crater, see LICENSE and NOTICE.

#include "db/Migrator.h"

#include "db/Connection.h"
#include "db/Error.h"
#include "db/Statement.h"
#include "db/Transaction.h"

#include <QCoreApplication>
#include <QDebug>
#include <QDir>
#include <QDirIterator>
#include <QFile>
#include <QFileInfo>
#include <QRegularExpression>

#include <algorithm>
#include <optional>
#include <utility>

namespace crater::db {

namespace {

struct MigrationFile {
    qint64  version;
    QString resourcePath;   // ":/migrations/<dbName>/V001__init.sql"
    QString description;    // "init"
};

// ── Compatibility record ────────────────────────────────────────────────
// Kept in a table of its own rather than in a migration, so writing it never
// moves user_version, and an older build that predates it just sees one
// table it doesn't use.
constexpr auto kMetaTable    = "crater_meta";
constexpr auto kOldestReader = "oldest_reader";
constexpr auto kSavedBy      = "saved_by";

struct Meta {
    qint64  oldestReader = 0;   // 0: no record
    QString savedBy;
};

bool hasMetaTable(Connection& conn)
{
    auto q = conn.prepare(u"SELECT 1 FROM sqlite_master WHERE type = 'table' AND name = ?");
    q.bind(1, QString::fromLatin1(kMetaTable));
    return q.step();
}

Meta readMeta(Connection& conn)
{
    Meta m;
    if (!hasMetaTable(conn)) return m;
    auto q = conn.prepare(QStringLiteral("SELECT key, value FROM %1").arg(QLatin1String(kMetaTable)));
    while (q.step()) {
        const QString key = q.columnText(0);
        if (key == QLatin1String(kOldestReader))  m.oldestReader = q.columnText(1).toLongLong();
        else if (key == QLatin1String(kSavedBy))  m.savedBy      = q.columnText(1);
    }
    return m;
}

std::optional<std::pair<qint64, QString>> parseMigrationName(const QString& fileName)
{
    // V<digits>__<description>.sql
    static const QRegularExpression re(QStringLiteral("^V(\\d+)__(.+)\\.sql$"));
    const auto m = re.match(fileName);
    if (!m.hasMatch()) return std::nullopt;
    return std::pair{ m.captured(1).toLongLong(), m.captured(2) };
}

QList<MigrationFile> enumerateMigrations(QStringView dbName)
{
    QList<MigrationFile> out;
    const QString dir = QStringLiteral(":/migrations/%1").arg(dbName);

    QDirIterator it(dir,
                    QStringList{ QStringLiteral("V*.sql") },
                    QDir::Files);
    while (it.hasNext()) {
        const QString file = it.next();
        const auto parsed = parseMigrationName(QFileInfo(file).fileName());
        if (parsed) {
            out.append({ parsed->first, file, parsed->second });
        } else {
            qWarning().noquote() << "Migrator: ignoring malformed migration filename:" << file;
        }
    }

    std::sort(out.begin(), out.end(),
              [](const MigrationFile& a, const MigrationFile& b) {
                  return a.version < b.version;
              });

    // Reject duplicate versions — likely a copy-paste error in the migrations folder.
    for (int i = 1; i < out.size(); ++i) {
        if (out[i].version == out[i - 1].version) {
            throw Error(QStringLiteral(
                "Migrator(%1): duplicate migration version v%2 (%3 vs %4)")
                .arg(dbName.toString())
                .arg(out[i].version)
                .arg(out[i - 1].resourcePath, out[i].resourcePath));
        }
    }

    return out;
}

QString readResource(const QString& path)
{
    QFile f(path);
    if (!f.open(QIODevice::ReadOnly)) {
        throw Error(QStringLiteral("Migrator: could not open migration resource: %1").arg(path));
    }
    return QString::fromUtf8(f.readAll());
}

void backupIfPossible(const QString& dbPath, qint64 targetVersion)
{
    if (dbPath == QStringLiteral(":memory:")) return;
    if (!QFile::exists(dbPath)) return;  // first creation; nothing to back up

    QFileInfo info(dbPath);
    if (info.size() == 0) return;  // freshly opened empty file (Connection creates it)

    const QString backupPath = QStringLiteral("%1.backup-pre-v%2.sqlite")
                                   .arg(dbPath).arg(targetVersion);
    if (QFile::exists(backupPath)) QFile::remove(backupPath);

    if (QFile::copy(dbPath, backupPath)) {
        qInfo().noquote() << "Migrator: pre-migration backup written ->" << backupPath;
    } else {
        // Don't fail the migration on a backup failure; log loudly and proceed.
        qWarning().noquote() << "Migrator: could not back up" << dbPath
                             << "to" << backupPath << "— proceeding anyway";
    }
}

// Writes the record. No transaction of its own: the caller's, so a
// migration and the record describing it commit together.
void putMeta(Connection& conn, qint64 oldestReader, const QString& savedBy)
{
    conn.exec(QStringLiteral("CREATE TABLE IF NOT EXISTS %1 (key TEXT PRIMARY KEY, value TEXT NOT NULL) WITHOUT ROWID")
                  .arg(QLatin1String(kMetaTable)));
    auto put = conn.prepare(QStringLiteral("INSERT OR REPLACE INTO %1 (key, value) VALUES (?, ?)")
                                .arg(QLatin1String(kMetaTable)));
    put.bind(1, QString::fromLatin1(kOldestReader)).bind(2, QString::number(oldestReader));
    put.step();
    if (!savedBy.isEmpty()) {
        put.reset(true);
        put.bind(1, QString::fromLatin1(kSavedBy)).bind(2, savedBy);
        put.step();
    }
}

// An up-to-date database: fill in a missing record (data from before it
// existed) or correct one. Names this build only when nothing is named yet;
// a later launch of the same schema doesn't claim the upgrade.
void refreshMeta(Connection& conn, qint64 oldestReader)
{
    const Meta had = readMeta(conn);
    const QString version = QCoreApplication::applicationVersion();
    const QString stamp = had.savedBy.isEmpty() ? version : QString();
    if (had.oldestReader == oldestReader && stamp.isEmpty()) return;   // no disk touch
    Transaction tx(conn, Transaction::Begin::Immediate);
    putMeta(conn, oldestReader, stamp);
    tx.commit();
}

// The oldest reader of a database migrated through `upTo` (all of them by
// default).
qint64 oldestReaderOf(const QList<MigrationFile>& migrations, qint64 upTo = -1)
{
    QList<std::pair<qint64, bool>> marks;
    marks.reserve(migrations.size());
    for (const auto& mig : migrations) {
        if (upTo >= 0 && mig.version > upTo) break;
        marks.append({ mig.version, Migrator::readableByOlderVersions(readResource(mig.resourcePath)) });
    }
    return Migrator::oldestReader(marks);
}

}  // namespace

NewerSchemaError::NewerSchemaError(NewerSchema info)
    : Error(QStringLiteral(
          "Migrator(%1): data is at schema v%2, newer than this build's v%3 (saved by %4), "
          "and isn't marked readable by this build; refusing to open.")
          .arg(info.dbName).arg(info.dataVersion).arg(info.knownVersion)
          .arg(info.savedBy.isEmpty() ? QStringLiteral("an unrecorded version") : info.savedBy))
    , m_info(std::move(info))
{}

bool Migrator::readableByOlderVersions(QStringView sql)
{
    static const QRegularExpression marker(
        // \r: a checkout with Windows line endings still matches.
        QStringLiteral("^[ \\t]*--[ \\t]*compat:[ \\t]*older-versions-can-read[ \\t\\r]*$"),
        QRegularExpression::MultilineOption);
    return marker.matchView(sql).hasMatch();
}

qint64 Migrator::oldestReader(const QList<std::pair<qint64, bool>>& migrations)
{
    qint64 oldest = 0;
    for (const auto& [version, readable] : migrations)
        if (!readable) oldest = std::max(oldest, version);
    return oldest;
}

std::optional<NewerSchema> Migrator::checkNewer(Connection& conn, QStringView dbName)
{
    const auto migrations = enumerateMigrations(dbName);
    if (migrations.isEmpty()) return std::nullopt;
    const qint64 current = conn.userVersion();
    const qint64 highest = migrations.last().version;
    if (current <= highest) return std::nullopt;

    const Meta meta = readMeta(conn);
    if (meta.oldestReader > 0 && meta.oldestReader <= highest) return std::nullopt;
    return NewerSchema{ dbName.toString(), conn.path(), current, highest, meta.savedBy };
}

void Migrator::run(Connection& conn, QStringView dbName)
{
    const auto migrations = enumerateMigrations(dbName);
    if (migrations.isEmpty()) {
        qInfo().noquote() << "Migrator(" << dbName.toString() << "): no migrations found";
        return;
    }

    const qint64 current = conn.userVersion();
    const qint64 highest = migrations.last().version;

    if (current > highest) {
        if (auto newer = checkNewer(conn, dbName)) throw NewerSchemaError(*newer);
        // Its record says this build can read it. Leave it exactly as it
        // is: no migrations, and no rewrite of a record this build didn't
        // make (it doesn't know the migrations past its own).
        qInfo().noquote() << "Migrator(" << dbName.toString() << "): data at v" << current
                          << "is newer than this build's v" << highest
                          << "but marked readable by it; opening unchanged";
        return;
    }

    if (current == highest) {
        qInfo().noquote() << "Migrator(" << dbName.toString()
                          << "): up to date at v" << current;
        refreshMeta(conn, oldestReaderOf(migrations));
        return;
    }

    backupIfPossible(conn.path(), highest);

    for (const auto& mig : migrations) {
        if (mig.version <= current) continue;

        qInfo().noquote() << "Migrator(" << dbName.toString() << "): applying v"
                          << mig.version << "(" << mig.description << ")";

        const QString sql = readResource(mig.resourcePath);
        Transaction tx(conn);
        conn.exec(sql);
        conn.setUserVersion(mig.version);
        // The record moves with the schema, in the same commit: an upgrade
        // that stops partway (a failed migration, a crash) must never leave
        // a record saying older builds can read what is now on disk.
        putMeta(conn, oldestReaderOf(migrations, mig.version), QCoreApplication::applicationVersion());
        tx.commit();
    }

    qInfo().noquote() << "Migrator(" << dbName.toString() << "): migrated to v" << highest;
}

}  // namespace crater::db
