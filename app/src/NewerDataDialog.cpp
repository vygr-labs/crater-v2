// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2024-2026 Eyetu Kingsley. Part of Crater, see LICENSE and NOTICE.

#include "NewerDataDialog.h"

#include <QCoreApplication>
#include <QDebug>
#include <QDesktopServices>
#include <QLocale>
#include <QMessageBox>
#include <QPushButton>
#include <QUrl>
#include <QVersionNumber>

namespace crater {

namespace {

QString tr(const char* text)
{
    return QCoreApplication::translate("NewerDataDialog", text);
}

// The newest version named across the databases. They are normally upgraded
// together, so this is the version to install.
QString newestSaver(const QList<NewerData>& dbs)
{
    QString best;
    for (const NewerData& d : dbs) {
        if (d.savedBy.isEmpty()) continue;
        if (best.isEmpty()
            || QVersionNumber::fromString(d.savedBy) > QVersionNumber::fromString(best))
            best = d.savedBy;
    }
    return best;
}

}  // namespace

NewerDataChoice showNewerDataDialog(const QList<NewerData>& dbs)
{
    const QString saver   = newestSaver(dbs);
    const QString running = QCoreApplication::applicationVersion();

    // A way back exists only when every refused database has a copy this
    // version can open; restoring some of them would still leave Crater shut.
    bool canRestore = !dbs.isEmpty();
    QDateTime copyTime;
    for (const NewerData& d : dbs) {
        if (d.backupPath.isEmpty()) canRestore = false;
        else if (!copyTime.isValid() || d.backupTime < copyTime) copyTime = d.backupTime;
    }
    const QString copyDate = QLocale().toString(copyTime.date(), QLocale::LongFormat);

    QMessageBox box;
    box.setIcon(QMessageBox::Warning);
    box.setWindowTitle(tr("Crater can't open your data"));
    box.setText(saver.isEmpty()
        ? tr("Your songs, schedules and settings were saved by a newer version of "
             "Crater than this one (%1).").arg(running)
        : tr("Your songs, schedules and settings were saved by Crater %1, which is "
             "newer than this one (%2).").arg(saver, running));
    box.setInformativeText(canRestore
        ? (saver.isEmpty()
              ? tr("Install the latest Crater to carry on with them. Or open the copy "
                   "Crater kept from %1, before that update. Anything changed since is "
                   "set aside in a separate file, not deleted.").arg(copyDate)
              : tr("Install Crater %1 or later to carry on with them. Or open the copy "
                   "Crater kept from %2, before that update. Anything changed since is "
                   "set aside in a separate file, not deleted.").arg(saver, copyDate))
        : (saver.isEmpty()
              ? tr("Install the latest Crater to open them. Nothing has been changed.")
              : tr("Install Crater %1 or later to open them. Nothing has been changed.")
                    .arg(saver)));

    QPushButton* download = box.addButton(
        saver.isEmpty() ? tr("Download Crater") : tr("Download Crater %1").arg(saver),
        QMessageBox::ActionRole);
    QPushButton* restore = canRestore
        ? box.addButton(tr("Open Copy from %1")
                            .arg(QLocale().toString(copyTime.date(), QLocale::ShortFormat)),
                        QMessageBox::AcceptRole)
        : nullptr;
    QPushButton* quit = box.addButton(tr("Quit"), QMessageBox::RejectRole);
    box.setDefaultButton(restore ? restore : download);
    box.setEscapeButton(quit);

    for (;;) {
        box.exec();
        if (box.clickedButton() == download) {
            QDesktopServices::openUrl(QUrl(QStringLiteral("https://getcrater.org/download")));
            return NewerDataChoice::Quit;
        }
        if (!restore || box.clickedButton() != restore) return NewerDataChoice::Quit;

        try {
            for (const NewerData& d : dbs) restoreBackup(d);
            return NewerDataChoice::Restored;
        } catch (const std::exception& e) {
            qCritical().noquote() << "Restoring the pre-upgrade copy failed:" << e.what();
            QMessageBox::critical(nullptr, tr("Crater can't open your data"),
                tr("The copy from %1 couldn't be opened (%2). Your data hasn't been "
                   "changed. Install Crater %3 or later to open it.")
                    .arg(copyDate, QString::fromLocal8Bit(e.what()),
                         saver.isEmpty() ? tr("the latest") : saver));
            // Back to the choices, without the one that just failed.
            box.removeButton(restore);
            restore = nullptr;
            box.setDefaultButton(download);
        }
    }
}

}  // namespace crater
