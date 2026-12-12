// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2024-2026 Eyetu Kingsley. Part of Crater, see LICENSE and NOTICE.
#pragma once

#include "crater/value/Screen.h"

#include <QList>
#include <QString>

namespace crater {

// Telling displays apart when several are the same model.
//
// QScreen::name() is the monitor's friendly name on Windows since Qt 6.4
// ("SAMSUNG", "DELL P2422H"), not the old unique "\\.\DISPLAY2". Two
// identical TVs on a dock therefore report the same name, and matching a
// remembered output by name alone put every such output on the first one.
// (macOS already appends " (1)" / " (2)" to duplicate names, so it rarely
// hits this, but nothing here assumes it.)
//
// A screen's key is what OutputService stores to find the display again:
//
//   name                   a unique model on this desk (the common case,
//                          and exactly what older Crater stored)
//   name#serial            when the display reports an EDID serial
//   ...@x,y                appended only while two screens would otherwise
//                          share a key: same model with no serial, or the
//                          same serial (cheap TVs often report 0)
//
// The position part is a last resort. It identifies "the TV on the left"
// and stops identifying anything once the displays are rearranged, so
// matchScreen() treats it as a tiebreak, never as the identity.

// Fills `key` and `label` on every screen. Labels number same-named screens
// left to right, then top to bottom: "SAMSUNG (1)", "SAMSUNG (2)".
void assignScreenKeys(QList<Screen>& screens);

// Finds the screen a stored key refers to, or -1 if it is gone or cannot be
// told apart from another screen. In order:
//   1. a screen whose key is exactly `stored`;
//   2. screens with the same name and serial (or, for a key stored by an
//      older Crater or with no serial, the same name). If the key carries a
//      position, only the one at that position will do. Otherwise one such
//      screen is the answer, and several are settled by `hintIndex` (the
//      index saved alongside the key) if it is one of them.
int matchScreen(const QList<Screen>& screens, const QString& stored, int hintIndex);

}  // namespace crater
