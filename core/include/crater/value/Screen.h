// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2024-2026 Eyetu Kingsley. Part of Crater, see LICENSE and NOTICE.

#pragma once

#include <QObject>
#include <QRect>
#include <QString>
#include <QtQmlIntegration>

namespace crater {

// Value-type snapshot of a QScreen. We intentionally don't hold a QScreen* —
// QScreens are Qt-managed singletons whose lifetime would muddy our value-
// semantics for QML.
struct Screen
{
    Q_GADGET
    QML_VALUE_TYPE(screen)
    Q_PROPERTY(QString name             MEMBER name)
    Q_PROPERTY(QRect   geometry         MEMBER geometry)
    Q_PROPERTY(bool    isPrimary        MEMBER isPrimary)
    Q_PROPERTY(double  devicePixelRatio MEMBER devicePixelRatio)
    // Set by assignScreenKeys() (ScreenMatch.h). key is what a remembered
    // output stores; label is what Settings shows, numbered when two
    // displays share a model name.
    Q_PROPERTY(QString serialNumber     MEMBER serialNumber)
    Q_PROPERTY(QString key              MEMBER key)
    Q_PROPERTY(QString label            MEMBER label)

public:
    QString name;
    QRect   geometry;
    bool    isPrimary        = false;
    double  devicePixelRatio = 1.0;
    QString serialNumber;
    QString key;
    QString label;
};

}  // namespace crater
