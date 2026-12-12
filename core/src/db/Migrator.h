// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2024-2026 Eyetu Kingsley. Part of Crater, see LICENSE and NOTICE.

#pragma once

#include "db/Error.h"

#include <QList>
#include <QString>
#include <QStringView>

#include <optional>
#include <utility>

namespace crater::db {

class Connection;

// Migration runner.
//
// Reads SQL migration files from Qt resources at :/migrations/<dbName>/. Files
// must be named V<NNN>__<description>.sql (e.g. V001__init.sql,
// V002__add_ccli.sql). Versions are integers; ordering is numeric, not
// lexicographic.
//
// Behavior:
//   1. Compare each file's version against PRAGMA user_version on `conn`.
//   2. If current == highest available  — no-op.
//   3. If current  > highest available  — the data was upgraded by a newer
//      Crater (a rollback, two installs side by side). Open it unchanged when
//      its compatibility record says this build can read it; otherwise throw
//      NewerSchemaError rather than corrupt it. See "Older builds" below.
//   4. Otherwise, before applying anything, copy the DB to
//      `<path>.backup-pre-v<N>.sqlite` where N is the highest target version.
//   5. For each missing version (ascending), open a transaction, exec() the
//      SQL, setUserVersion(version), commit. Failure rolls back atomically.
//
// Forward-only: no down migrations. Reasons in ARCHITECTURE.md §7.
//
// Older builds
//   A migration that only adds things an older build never looks at (a new
//   table, a nullable column, rows of a kind it skips) can say so with this
//   line anywhere in its file:
//
//       -- compat: older-versions-can-read
//
//   Every database keeps a record in its `crater_meta` table: the oldest
//   schema version that can still read it (the newest migration WITHOUT the
//   line) and the Crater version that last upgraded it. A build that meets a
//   newer database opens it unchanged when it knows that oldest version, and
//   otherwise refuses with the upgrading version in hand, so the person can
//   be told what to install. A database with no record is refused: nothing
//   says it is safe.
//
//   Marking is a promise about every build from the previous migration on,
//   so when in doubt, leave it out. An unmarked migration costs a rollback
//   the convenience; a wrong mark costs someone their data.

// A database this build must not open: it was upgraded past what this build
// knows, and its record doesn't say this build can read it.
struct NewerSchema {
    QString dbName;          // "app" | "songs" | "bibles"
    QString path;
    qint64  dataVersion  = 0;   // the database's user_version
    qint64  knownVersion = 0;   // the newest migration this build has
    QString savedBy;            // Crater version that upgraded it; may be empty
};

class NewerSchemaError : public Error
{
public:
    explicit NewerSchemaError(NewerSchema info);
    const NewerSchema& info() const noexcept { return m_info; }

private:
    NewerSchema m_info;
};

class Migrator
{
public:
    // Runs all pending migrations. `dbName` selects the resource directory:
    // dbName "bibles" -> :/migrations/bibles/V*.sql.
    // Throws NewerSchemaError for a newer database this build can't read.
    static void run(Connection& conn, QStringView dbName);

    // Whether `conn` holds data newer than this build can read. Reads only;
    // safe to call before deciding whether to run().
    static std::optional<NewerSchema> checkNewer(Connection& conn, QStringView dbName);

    // True when a migration's SQL carries the older-versions-can-read line.
    static bool readableByOlderVersions(QStringView sql);

    // The oldest schema version that can read a database migrated through
    // `migrations` (version, readable-by-older pairs, any order): the newest
    // unmarked version, or 0 when none is.
    static qint64 oldestReader(const QList<std::pair<qint64, bool>>& migrations);
};

}  // namespace crater::db
