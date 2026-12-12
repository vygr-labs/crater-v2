// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2024-2026 Eyetu Kingsley. Part of Crater, see LICENSE and NOTICE.
//
// ScreenMatch: finding a remembered display again when several are the same
// model (Windows reports the model as QScreen::name() since Qt 6.4).

#include "crater/ScreenMatch.h"

#include <QtTest/QtTest>

using crater::Screen;

namespace {

Screen scr(const QString& name, int x, int y = 0, const QString& serial = {})
{
    Screen s;
    s.name = name;
    s.serialNumber = serial;
    s.geometry = QRect(x, y, 1920, 1080);
    return s;
}

QList<Screen> keyed(QList<Screen> list)
{
    crater::assignScreenKeys(list);
    return list;
}

}  // namespace

class TestScreenMatch : public QObject
{
    Q_OBJECT
private slots:
    void uniqueModelsKeepTheirPlainName()
    {
        const auto s = keyed({scr("Built-in", 0), scr("SAMSUNG", 1920)});
        QCOMPARE(s[0].key, QStringLiteral("Built-in"));
        QCOMPARE(s[1].key, QStringLiteral("SAMSUNG"));
        QCOMPARE(s[1].label, QStringLiteral("SAMSUNG"));
    }

    void identicalModelsGetDistinctKeysAndNumberedLabels()
    {
        // Listed right one first, to prove labels follow position, not order.
        const auto s = keyed({scr("Laptop", 0), scr("SAMSUNG", 3840), scr("SAMSUNG", 1920)});
        QVERIFY(s[1].key != s[2].key);
        QCOMPARE(s[2].label, QStringLiteral("SAMSUNG (1)"));
        QCOMPARE(s[1].label, QStringLiteral("SAMSUNG (2)"));
        QCOMPARE(crater::matchScreen(s, s[1].key, -1), 1);
        QCOMPARE(crater::matchScreen(s, s[2].key, -1), 2);
    }

    void serialsSeparateIdenticalModelsWithoutPosition()
    {
        const auto s = keyed({scr("DELL", 0, 0, "AB12"), scr("DELL", 1920, 0, "CD34")});
        QCOMPARE(s[0].key, QStringLiteral("DELL#AB12"));
        QCOMPARE(s[1].key, QStringLiteral("DELL#CD34"));
        // Swapped ports and rearranged: the serial still finds each one.
        const auto moved = keyed({scr("DELL", 0, 0, "CD34"), scr("DELL", 1920, 0, "AB12")});
        QCOMPARE(crater::matchScreen(moved, s[0].key, 0), 1);
        QCOMPARE(crater::matchScreen(moved, s[1].key, 1), 0);
    }

    void zeroSerialCountsAsNone()
    {
        const auto s = keyed({scr("TV", 0, 0, "0"), scr("TV", 1920, 0, "00000000")});
        QCOMPARE(s[0].key, QStringLiteral("TV@0,0"));
        QCOMPARE(s[1].key, QStringLiteral("TV@1920,0"));
    }

    void restartWithSameLayoutFindsEachTv()
    {
        const auto before = keyed({scr("Laptop", 0), scr("TV", 1920), scr("TV", 3840)});
        const auto after  = keyed({scr("TV", 3840), scr("Laptop", 0), scr("TV", 1920)});
        QCOMPARE(crater::matchScreen(after, before[1].key, 1), 2);
        QCOMPARE(crater::matchScreen(after, before[2].key, 2), 0);
    }

    void oneTvUnpluggedTheOtherStillMatches()
    {
        const auto before = keyed({scr("TV", 1920), scr("TV", 3840)});
        const auto after  = keyed({scr("Laptop", 0), scr("TV", 1920)});
        QCOMPARE(after[1].key, QStringLiteral("TV"));   // unique again
        QCOMPARE(crater::matchScreen(after, before[0].key, 0), 1);
        // The unplugged one sat at 3840: it is gone, it must not take the
        // remaining TV (a stage monitor would land on the wrong screen).
        // Same model, wrong position, hint out of the candidates: none.
        QCOMPARE(crater::matchScreen(after, before[1].key, 0), -1);
    }

    void storedPlainNameFromOlderCrater()
    {
        // One TV: the bare name still matches, even now it reports a serial.
        const auto one = keyed({scr("Laptop", 0), scr("TV", 1920, 0, "S1")});
        QCOMPARE(crater::matchScreen(one, QStringLiteral("TV"), -1), 1);
        // Two TVs: the bare name is ambiguous, so the saved index decides...
        const auto two = keyed({scr("Laptop", 0), scr("TV", 1920), scr("TV", 3840)});
        QCOMPARE(crater::matchScreen(two, QStringLiteral("TV"), 2), 2);
        // ...and with no usable index there is no answer rather than a guess.
        QCOMPARE(crater::matchScreen(two, QStringLiteral("TV"), 0), -1);
    }

    void goneDisplayIsMinusOne()
    {
        const auto s = keyed({scr("Laptop", 0)});
        QCOMPARE(crater::matchScreen(s, QStringLiteral("Projector"), 0), -1);
        QCOMPARE(crater::matchScreen(s, QString(), 0), -1);
    }
};

QTEST_GUILESS_MAIN(TestScreenMatch)
#include "test_screen_match.moc"
