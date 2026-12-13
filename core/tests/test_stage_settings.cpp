// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2024-2026 Eyetu Kingsley. Part of Crater, see LICENSE and NOTICE.

// The stage display's options and the audience overlay's look: defaults,
// what the setters refuse, and that both survive a restart.

#include "crater/SettingsService.h"

#include <QDir>
#include <QSignalSpy>
#include <QStandardPaths>
#include <QTest>

using crater::SettingsService;

class TestStageSettings : public QObject
{
    Q_OBJECT

private slots:
    void init()
    {
        QStandardPaths::setTestModeEnabled(true);
        const QString root = QStandardPaths::writableLocation(QStandardPaths::AppDataLocation);
        QDir(root).removeRecursively();
        QDir().mkpath(root);
    }

    void stageDefaults()
    {
        SettingsService s;
        const QVariantMap m = s.stageDisplay();
        QCOMPARE(m.value("showAudience").toBool(), true);
        QCOMPARE(m.value("clockFormat").toString(), QStringLiteral("auto"));
        QCOMPARE(m.value("warnMinutes").toInt(), 2);
        QCOMPARE(m.value("textScale").toInt(), 100);
    }

    void stageRefusesBadValues()
    {
        SettingsService s;
        QSignalSpy changed(&s, &SettingsService::stageDisplayChanged);
        s.setStageDisplayValue("clockFormat", "25h");
        s.setStageDisplayValue("clockFormat", 12);
        s.setStageDisplayValue("warnMinutes", "two");
        s.setStageDisplayValue("showAudience", "yes");
        s.setStageDisplayValue("nonsense", true);
        QCOMPARE(changed.count(), 0);

        s.setStageDisplayValue("warnMinutes", 99);       // clamped
        QCOMPARE(s.stageDisplay().value("warnMinutes").toInt(), 15);
        s.setStageDisplayValue("warnMinutes", 0);        // never warn
        QCOMPARE(s.stageDisplay().value("warnMinutes").toInt(), 0);
    }

    void stageSurvivesARestart()
    {
        {
            SettingsService s;
            s.setStageDisplayValue("clockFormat", "12h");
            s.setStageDisplayValue("warnMinutes", 5);
            s.setStageDisplayValue("showAudience", false);
        }
        SettingsService s;
        QCOMPARE(s.stageDisplay().value("clockFormat").toString(), QStringLiteral("12h"));
        QCOMPARE(s.stageDisplay().value("warnMinutes").toInt(), 5);
        QCOMPARE(s.stageDisplay().value("showAudience").toBool(), false);
    }

    void overlayDefaultsAndRefusals()
    {
        SettingsService s;
        QVariantMap m = s.overlayStyle();
        QCOMPARE(m.size(), 2);
        QCOMPARE(m.value("clock24h").toBool(), false);
        QCOMPARE(m.value("clockShowSeconds").toBool(), false);

        QSignalSpy changed(&s, &SettingsService::overlayStyleChanged);
        s.setOverlayStyleValue("position", "bottom");  // the theme's job now
        s.setOverlayStyleValue("clock24h", 1);
        s.setOverlayStyleValue("size", "big");
        s.setOverlayStyleValue("clock24h", false);     // unchanged
        QCOMPARE(changed.count(), 0);
    }

    void overlaySurvivesARestart()
    {
        {
            SettingsService s;
            s.setOverlayStyleValue("clock24h", true);
        }
        SettingsService s;
        QCOMPARE(s.overlayStyle().value("clock24h").toBool(), true);
        QCOMPARE(s.overlayStyle().value("clockShowSeconds").toBool(), false);
    }
};

QTEST_GUILESS_MAIN(TestStageSettings)
#include "test_stage_settings.moc"
