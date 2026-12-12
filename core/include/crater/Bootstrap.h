// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2024-2026 Eyetu Kingsley. Part of Crater, see LICENSE and NOTICE.

#pragma once

#include <QDateTime>
#include <QList>
#include <QString>
#include <QStringList>

#include <stdexcept>

namespace crater {

// A database upgraded by a newer Crater than this one, that this one can't
// safely open (see Migrator's "Older builds").
struct NewerData {
    QString   name;              // "app" | "songs" | "bibles"
    QString   path;
    qint64    dataVersion  = 0;  // its schema version
    qint64    knownVersion = 0;  // the newest this build knows
    QString   savedBy;           // the Crater version that upgraded it; may be empty
    // The newest pre-upgrade copy this build can open (the Migrator keeps one
    // before every upgrade), and when it was taken. Empty when there is none.
    QString   backupPath;
    QDateTime backupTime;
};

class NewerDataError : public std::runtime_error
{
public:
    explicit NewerDataError(QList<NewerData> databases);
    const QList<NewerData>& databases() const noexcept { return m_databases; }

private:
    QList<NewerData> m_databases;
};

// Runs all DB migrations for bibles.sqlite, songs.sqlite, app.sqlite. Creates
// any missing DB files via Connection's ReadWriteCreate mode. Idempotent —
// safe to call on every app start.
//
// Throws NewerDataError, before changing anything, when any database is newer
// than this build can open; it lists every such database, so one prompt can
// cover them all. Throws crater::db::Error on any other failure (caller should
// log + abort).
//
// This is the public entry point for main.cpp so it doesn't need to include
// the private db/ headers.
void runAllMigrations();

// The databases runAllMigrations() would refuse. Reads only.
QList<NewerData> findNewerData();

// Puts each database's backup in its place, so this build can open them.
// All or nothing: every backup is copied and checked before any database is
// swapped, and a failed swap undoes the earlier ones. The newer databases are
// not deleted: each is renamed aside, write-ahead log and all, to
// `<path>.newer-v<N>-<time>.sqlite` (returned, in order). On any failure
// everything is as it was and a std::runtime_error says why.
QStringList restoreBackups(const QList<NewerData>& databases);

}  // namespace crater
