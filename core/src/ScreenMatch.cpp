// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2024-2026 Eyetu Kingsley. Part of Crater, see LICENSE and NOTICE.
#include "crater/ScreenMatch.h"

#include <QHash>
#include <QRegularExpression>

#include <algorithm>

namespace crater {

namespace {

// Name plus serial: what a display is, wherever it sits. A serial of only
// zeros is what EDID carries when the maker filled nothing in, so it says
// no more than an empty one.
QString identityOf(const Screen& s)
{
    const QString serial = s.serialNumber.trimmed();
    const bool blank = serial.isEmpty()
        || std::all_of(serial.cbegin(), serial.cend(), [](QChar c) { return c == u'0'; });
    return blank ? s.name : s.name + u'#' + serial;
}

QString positionOf(const Screen& s)
{
    return QStringLiteral("@%1,%2").arg(s.geometry.x()).arg(s.geometry.y());
}

bool leftThenTop(const Screen* a, const Screen* b)
{
    if (a->geometry.x() != b->geometry.x()) return a->geometry.x() < b->geometry.x();
    return a->geometry.y() < b->geometry.y();
}

}  // namespace

void assignScreenKeys(QList<Screen>& screens)
{
    QHash<QString, int> perIdentity;
    QHash<QString, QList<Screen*>> perName;
    for (Screen& s : screens) {
        ++perIdentity[identityOf(s)];
        perName[s.name].append(&s);
    }
    for (Screen& s : screens) {
        const QString id = identityOf(s);
        s.key = perIdentity.value(id) > 1 ? id + positionOf(s) : id;
    }
    for (auto it = perName.begin(); it != perName.end(); ++it) {
        QList<Screen*>& group = it.value();
        if (group.size() == 1) { group.first()->label = group.first()->name; continue; }
        std::sort(group.begin(), group.end(), leftThenTop);
        for (int i = 0; i < group.size(); ++i)
            group[i]->label = QStringLiteral("%1 (%2)").arg(group[i]->name).arg(i + 1);
    }
}

int matchScreen(const QList<Screen>& screens, const QString& stored, int hintIndex)
{
    if (stored.isEmpty() || screens.isEmpty()) return -1;

    for (int i = 0; i < screens.size(); ++i)
        if (screens[i].key == stored) return i;

    // Split off the position tiebreak, if the key carried one.
    static const QRegularExpression posRe(QStringLiteral("@(-?\\d+),(-?\\d+)$"));
    const QRegularExpressionMatch pos = posRe.match(stored);
    const QString identity = pos.hasMatch() ? stored.left(pos.capturedStart()) : stored;

    QList<int> candidates;
    for (int i = 0; i < screens.size(); ++i)
        if (identityOf(screens[i]) == identity) candidates.append(i);
    // A key from an older Crater, or one saved before the display reported
    // a serial, is the bare name.
    if (candidates.isEmpty())
        for (int i = 0; i < screens.size(); ++i)
            if (screens[i].name == identity) candidates.append(i);

    // A key with a position was saved for one of several identical displays,
    // so the position is the only thing that told it apart. If no candidate
    // sits there, the one it meant may be the one that was unplugged, and
    // handing its output to the identical display that is left would put a
    // stage monitor on the lobby TV. Unassigned is the safe answer.
    if (pos.hasMatch()) {
        const int x = pos.captured(1).toInt();
        const int y = pos.captured(2).toInt();
        for (int i : candidates)
            if (screens[i].geometry.x() == x && screens[i].geometry.y() == y) return i;
        return -1;
    }
    if (candidates.size() == 1) return candidates.first();
    if (candidates.contains(hintIndex)) return hintIndex;
    return -1;
}

}  // namespace crater
