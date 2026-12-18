#pragma once

// Scripted input for recording tutorial videos. Dev builds only.
//
// Compiled in only when CMake is configured with -DCRATER_DEMO_DRIVER=ON, and
// even then it stays dormant unless CRATER_DEMO_PIPE names a local socket at
// launch. Release builds never contain it.
//
// A recording script connects to that socket and sends one JSON object per
// line; each gets one JSON reply line. Input goes through the same entry
// points QtTest uses (qt_handleMouseEvent / qt_handleKeyEvent), so it takes
// the full QGuiApplication path: hover, enter/leave, double-click synthesis
// and shortcuts all behave as they do for a real mouse. Nothing touches the
// OS cursor or keyboard, so the machine stays usable while a take records
// with the console hidden behind other windows.
//
// Coordinates are logical pixels in the target window, the same units QML
// uses. Commands:
//
//   {"cmd":"info"}                          windows, sizes, devicePixelRatio
//   {"cmd":"target","title":"Crater"}       window that input goes to
//   {"cmd":"focus"}                         make Qt treat the target as the
//                                           focused window without raising it
//   {"cmd":"move","x":..,"y":..}
//   {"cmd":"press"|"release","button":"left"|"right"}
//   {"cmd":"wheel","dy":-120}
//   {"cmd":"key","key":"Ctrl+F"}            QKeySequence text, one chord
//   {"cmd":"text","text":"rom 8 28"}        one printable character per call
//                                           is fine; pacing is the caller's
//   {"cmd":"find","text":"Go Live"}         visible items whose text matches
//   {"cmd":"eval","js":"AppState.activeModal"}
//                                           evaluated in Main.qml's context;
//                                           add "scope":"<title>" to run it
//                                           against another window

#include <QObject>
#include <QPointF>
#include <QPointer>

class QLocalServer;
class QLocalSocket;
class QQmlApplicationEngine;
class QQuickWindow;
class QJsonObject;

namespace crater {

class DemoDriver : public QObject {
    Q_OBJECT
public:
    // Returns nullptr when CRATER_DEMO_PIPE is unset, which is every normal
    // launch of a demo-enabled build.
    static DemoDriver* startIfRequested(QQmlApplicationEngine* engine, QObject* parent);

private:
    DemoDriver(QQmlApplicationEngine* engine, const QString& pipeName, QObject* parent);

    void onConnection();
    void onReadyRead(QLocalSocket* socket);
    QJsonObject handle(const QJsonObject& cmd);

    QQuickWindow* target() const;
    void sendMouse(int type, Qt::MouseButton button);

    QQmlApplicationEngine* m_engine = nullptr;
    QLocalServer*          m_server = nullptr;
    QPointer<QQuickWindow> m_target;
    QPointF                m_pos;
    Qt::MouseButtons       m_buttons;
    Qt::KeyboardModifiers  m_mods;
};

}  // namespace crater
