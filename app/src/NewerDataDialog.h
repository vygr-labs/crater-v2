// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2024-2026 Eyetu Kingsley. Part of Crater, see LICENSE and NOTICE.

#pragma once

#include "crater/Bootstrap.h"

#include <QList>

namespace crater {

// Shown at startup when Crater's data was upgraded by a newer Crater than
// this one and can't be opened safely: after rolling back an update, with
// two versions installed side by side, or after trying a test build.
//
// It names the version that saved the data and offers what can be done:
// download that version, or open the copy Crater kept just before the
// upgrade (Migrator writes one before every upgrade). The newer data is
// never deleted, only set aside.
//
// Widgets, not QML: it runs before the QML engine exists, while the startup
// splash is the only thing on screen.
enum class NewerDataChoice {
    Quit,       // or downloading the newer version, which also quits
    Restored,   // the backups are in place; carry on starting up
};

NewerDataChoice showNewerDataDialog(const QList<NewerData>& databases);

}  // namespace crater
