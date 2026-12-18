#include "DemoDriver.h"

#include <QElapsedTimer>
#include <QGuiApplication>
#include <QImage>
#include <QJsonArray>
#include <QJsonDocument>
#include <QJsonObject>
#include <QKeySequence>
#include <QLocalServer>
#include <QLocalSocket>
#include <QQmlContext>
#include <QQmlApplicationEngine>
#include <QQmlError>
#include <QQmlExpression>
#include <QQuickItem>
#include <QQuickWindow>
#include <QTimer>
#include <qpa/qwindowsysteminterface.h>

// QtTest's injection hooks. Exported from QtGui for exactly this purpose; see
// qtestmouse.h / qtestkeyboard.h. Declared here so the app does not link
// QtTest just to reach two functions.
Q_GUI_EXPORT void qt_handleMouseEvent(QWindow* window, const QPointF& local, const QPointF& global,
                                      Qt::MouseButtons state, Qt::MouseButton button,
                                      QEvent::Type type, Qt::KeyboardModifiers mods, int timestamp);
Q_GUI_EXPORT void qt_handleKeyEvent(QWindow* w, QEvent::Type t, int k, Qt::KeyboardModifiers mods,
                                    const QString& text, bool autorep, ushort count);

namespace crater {

namespace {

// Double-click synthesis compares event timestamps, so they must be real
// milliseconds on one monotonic clock.
int eventTime()
{
    static QElapsedTimer clock;
    if (!clock.isValid()) clock.start();
    return int(clock.elapsed());
}

Qt::MouseButton parseButton(const QString& name)
{
    return name == QLatin1String("right") ? Qt::RightButton : Qt::LeftButton;
}

// Text a real keyboard would attach to a key press. Shortcuts carry none;
// QML TextInput relies on it to insert characters.
QString keyText(int key, Qt::KeyboardModifiers mods)
{
    if (mods & (Qt::ControlModifier | Qt::AltModifier | Qt::MetaModifier)) return {};
    switch (key) {
    case Qt::Key_Return:
    case Qt::Key_Enter:     return QStringLiteral("\r");
    case Qt::Key_Tab:       return QStringLiteral("\t");
    case Qt::Key_Backspace: return QStringLiteral("\b");
    case Qt::Key_Escape:    return QStringLiteral("\x1b");
    case Qt::Key_Space:     return QStringLiteral(" ");
    default: break;
    }
    if (key >= 0x20 && key < 0x7f) {
        const QChar c(key);
        return (mods & Qt::ShiftModifier) ? QString(c) : QString(c.toLower());
    }
    return {};
}

bool effectivelyShown(const QQuickItem* item)
{
    for (const QQuickItem* p = item; p; p = p->parentItem())
        if (p->opacity() <= 0.0) return false;
    return item->isVisible();
}

void collectText(QQuickItem* item, const QString& want, bool contains, QJsonArray& out)
{
    if (!item || !item->isVisible()) return;
    const QVariant v = item->property("text");
    if (v.isValid() && effectivelyShown(item)) {
        const QString text = v.toString().trimmed();
        const bool hit = contains ? text.contains(want, Qt::CaseInsensitive)
                                  : text.compare(want, Qt::CaseInsensitive) == 0;
        if (hit && item->width() > 0 && item->height() > 0) {
            const QRectF r = item->mapRectToScene(item->boundingRect());
            out.append(QJsonObject{
                {QStringLiteral("x"), r.x()}, {QStringLiteral("y"), r.y()},
                {QStringLiteral("w"), r.width()}, {QStringLiteral("h"), r.height()},
                {QStringLiteral("cx"), r.center().x()}, {QStringLiteral("cy"), r.center().y()},
                {QStringLiteral("text"), text},
                {QStringLiteral("type"), QString::fromLatin1(item->metaObject()->className())},
            });
        }
    }
    const auto kids = item->childItems();
    for (QQuickItem* child : kids) collectText(child, want, contains, out);
}

QJsonObject fail(const QString& why)
{
    return {{QStringLiteral("ok"), false}, {QStringLiteral("error"), why}};
}

}  // namespace

DemoDriver* DemoDriver::startIfRequested(QQmlApplicationEngine* engine, QObject* parent)
{
    const QString pipe = qEnvironmentVariable("CRATER_DEMO_PIPE");
    if (pipe.isEmpty()) return nullptr;
    // CRATER_DEMO_BACKGROUND=1 keeps the console behind whatever the person
    // at the machine is using, for QA runs on their own computer. Main.qml
    // raises and activates the console one tick after load, which Windows
    // blocks for a background launch but macOS honours, so the window lands
    // on top of their work. Two halves, both demo-only:
    //  - QT_MAC_SET_RAISE_PROCESS=0: the Cocoa plugin reads it on the first
    //    raise() (still ahead of us, in that callLater) and then only orders
    //    the window instead of also activating the app, so focus stays put.
    //  - lower() now and just after that raise: orderBack on macOS,
    //    HWND_BOTTOM on Windows. Both land before the event loop's first
    //    pass ends, so the window server never draws Crater in front.
    if (qEnvironmentVariableIntValue("CRATER_DEMO_BACKGROUND")) {
        qputenv("QT_MAC_SET_RAISE_PROCESS", "0");
        const auto sendBack = [] {
            for (QWindow* w : QGuiApplication::topLevelWindows())
                if (w->isVisible()) w->lower();
        };
        sendBack();
        QTimer::singleShot(0, parent, sendBack);
        QTimer::singleShot(500, parent, sendBack);
    }
    return new DemoDriver(engine, pipe, parent);
}

DemoDriver::DemoDriver(QQmlApplicationEngine* engine, const QString& pipeName, QObject* parent)
    : QObject(parent), m_engine(engine), m_server(new QLocalServer(this))
{
    QLocalServer::removeServer(pipeName);
    if (!m_server->listen(pipeName)) {
        qWarning().noquote() << "DemoDriver: cannot listen on" << pipeName << m_server->errorString();
        return;
    }
    connect(m_server, &QLocalServer::newConnection, this, &DemoDriver::onConnection);
    qInfo().noquote() << "DemoDriver: listening on" << pipeName;
}

void DemoDriver::onConnection()
{
    while (QLocalSocket* socket = m_server->nextPendingConnection()) {
        connect(socket, &QLocalSocket::readyRead, this, [this, socket] { onReadyRead(socket); });
        connect(socket, &QLocalSocket::disconnected, socket, &QObject::deleteLater);
    }
}

void DemoDriver::onReadyRead(QLocalSocket* socket)
{
    while (socket->canReadLine()) {
        const QByteArray line = socket->readLine().trimmed();
        if (line.isEmpty()) continue;
        QJsonParseError err;
        const QJsonDocument doc = QJsonDocument::fromJson(line, &err);
        const QJsonObject reply = doc.isObject() ? handle(doc.object())
                                                 : fail(QStringLiteral("bad json: ") + err.errorString());
        socket->write(QJsonDocument(reply).toJson(QJsonDocument::Compact) + '\n');
        socket->flush();
    }
}

QQuickWindow* DemoDriver::target() const
{
    if (m_target) return m_target;
    const auto windows = QGuiApplication::topLevelWindows();
    for (QWindow* w : windows)
        if (auto* qw = qobject_cast<QQuickWindow*>(w); qw && qw->title() == QLatin1String("Crater"))
            return qw;
    return nullptr;
}

void DemoDriver::sendMouse(int type, Qt::MouseButton button)
{
    QQuickWindow* w = target();
    if (!w) return;
    qt_handleMouseEvent(w, m_pos, w->mapToGlobal(m_pos), m_buttons, button,
                        QEvent::Type(type), m_mods, eventTime());
}

QJsonObject DemoDriver::handle(const QJsonObject& cmd)
{
    const QString name = cmd.value(QStringLiteral("cmd")).toString();
    QJsonObject ok{{QStringLiteral("ok"), true}};

    if (name == QLatin1String("info")) {
        QJsonArray list;
        const auto windows = QGuiApplication::topLevelWindows();
        for (QWindow* w : windows) {
            if (!qobject_cast<QQuickWindow*>(w)) continue;
            list.append(QJsonObject{
                {QStringLiteral("title"), w->title()},
                {QStringLiteral("visible"), w->isVisible()},
                {QStringLiteral("x"), w->x()}, {QStringLiteral("y"), w->y()},
                {QStringLiteral("w"), w->width()}, {QStringLiteral("h"), w->height()},
                {QStringLiteral("dpr"), w->devicePixelRatio()},
                {QStringLiteral("winId"), QString::number(quintptr(w->winId()))},
            });
        }
        ok.insert(QStringLiteral("windows"), list);
        return ok;
    }

    if (name == QLatin1String("target")) {
        const QString title = cmd.value(QStringLiteral("title")).toString();
        m_target = nullptr;
        const auto windows = QGuiApplication::topLevelWindows();
        for (QWindow* w : windows)
            if (auto* qw = qobject_cast<QQuickWindow*>(w); qw && qw->title() == title) m_target = qw;
        return m_target ? ok : fail(QStringLiteral("no window titled ") + title);
    }

    QQuickWindow* w = target();
    if (!w) return fail(QStringLiteral("no target window"));

    if (name == QLatin1String("focus")) {
        // Qt's idea of the focused window only. The OS foreground window is
        // left alone, which is the point: keys reach the console's
        // activeFocusItem while someone else is using the desktop.
        QWindowSystemInterface::handleFocusWindowChanged(w, Qt::ActiveWindowFocusReason);
        QWindowSystemInterface::flushWindowSystemEvents();
        return ok;
    }
    if (name == QLatin1String("resize")) {
        w->resize(cmd.value(QStringLiteral("w")).toInt(1920),
                  cmd.value(QStringLiteral("h")).toInt(1080));
        return ok;
    }
    if (name == QLatin1String("move")) {
        m_pos = QPointF(cmd.value(QStringLiteral("x")).toDouble(),
                        cmd.value(QStringLiteral("y")).toDouble());
        sendMouse(QEvent::MouseMove, Qt::NoButton);
        return ok;
    }
    if (name == QLatin1String("press")) {
        const Qt::MouseButton b = parseButton(cmd.value(QStringLiteral("button")).toString());
        // QA: optional "mods":"Ctrl+Shift" held for this click (Ctrl = Command on macOS).
        const QString mm = cmd.value(QStringLiteral("mods")).toString();
        m_mods = Qt::NoModifier;
        if (mm.contains(QLatin1String("Ctrl")))  m_mods |= Qt::ControlModifier;
        if (mm.contains(QLatin1String("Shift"))) m_mods |= Qt::ShiftModifier;
        if (mm.contains(QLatin1String("Alt")))   m_mods |= Qt::AltModifier;
        if (mm.contains(QLatin1String("Meta")))  m_mods |= Qt::MetaModifier;
        m_buttons |= b;
        sendMouse(QEvent::MouseButtonPress, b);
        return ok;
    }
    if (name == QLatin1String("release")) {
        const Qt::MouseButton b = parseButton(cmd.value(QStringLiteral("button")).toString());
        m_buttons &= ~b;
        sendMouse(QEvent::MouseButtonRelease, b);
        m_mods = Qt::NoModifier;
        return ok;
    }
    if (name == QLatin1String("wheel")) {
        const int dy = cmd.value(QStringLiteral("dy")).toInt(-120);
        QWindowSystemInterface::handleWheelEvent(w, m_pos, w->mapToGlobal(m_pos),
                                                 QPoint(), QPoint(0, dy), m_mods);
        QWindowSystemInterface::flushWindowSystemEvents();
        return ok;
    }
    if (name == QLatin1String("keypress") || name == QLatin1String("keyrelease")) {
        // QA: one half of a chord, e.g. press "Ctrl+Down" now and release "Ctrl" later.
        const QKeySequence seq(cmd.value(QStringLiteral("key")).toString());
        if (seq.isEmpty()) return fail(QStringLiteral("unparsed key"));
        const QKeyCombination kc = seq[0];
        int key = int(kc.key());
        Qt::KeyboardModifiers mods = kc.keyboardModifiers();
        if (key == 0 || key == Qt::Key_unknown) {          // bare modifier: "Ctrl"
            const QString t = cmd.value(QStringLiteral("key")).toString();
            key = t == QLatin1String("Ctrl") ? Qt::Key_Control : t == QLatin1String("Shift") ? Qt::Key_Shift
                : t == QLatin1String("Alt") ? Qt::Key_Alt : Qt::Key_Meta;
        }
        const bool press = name == QLatin1String("keypress");
        if (!press && (key == Qt::Key_Control || key == Qt::Key_Shift || key == Qt::Key_Alt || key == Qt::Key_Meta))
            mods = Qt::NoModifier;
        qt_handleKeyEvent(w, press ? QEvent::KeyPress : QEvent::KeyRelease, key, mods,
                          keyText(key, mods), false, 1);
        return ok;
    }
    if (name == QLatin1String("key")) {
        const QKeySequence seq(cmd.value(QStringLiteral("key")).toString());
        if (seq.isEmpty()) return fail(QStringLiteral("unparsed key"));
        const QKeyCombination kc = seq[0];
        const int key = int(kc.key());
        const Qt::KeyboardModifiers mods = kc.keyboardModifiers();
        const QString text = keyText(key, mods);
        m_mods = mods;
        qt_handleKeyEvent(w, QEvent::KeyPress, key, mods, text, false, 1);
        qt_handleKeyEvent(w, QEvent::KeyRelease, key, mods, text, false, 1);
        m_mods = Qt::NoModifier;
        return ok;
    }
    if (name == QLatin1String("text")) {
        const QString text = cmd.value(QStringLiteral("text")).toString();
        for (const QChar c : text) {
            const Qt::KeyboardModifiers mods = c.isUpper() ? Qt::ShiftModifier : Qt::NoModifier;
            const int key = c == QLatin1Char(' ') ? int(Qt::Key_Space) : int(c.toUpper().unicode());
            qt_handleKeyEvent(w, QEvent::KeyPress, key, mods, QString(c), false, 1);
            qt_handleKeyEvent(w, QEvent::KeyRelease, key, mods, QString(c), false, 1);
        }
        return ok;
    }
    if (name == QLatin1String("find")) {
        QJsonArray hits;
        collectText(w->contentItem(), cmd.value(QStringLiteral("text")).toString(),
                    cmd.value(QStringLiteral("contains")).toBool(), hits);
        ok.insert(QStringLiteral("items"), hits);
        return ok;
    }
    if (name == QLatin1String("shot")) {
        auto* qw = qobject_cast<QQuickWindow*>(w);
        if (!qw) return fail(QStringLiteral("not a quick window"));
        const QString path = cmd.value(QStringLiteral("path")).toString();
        if (!qw->grabWindow().save(path)) return fail(QStringLiteral("save failed ") + path);
        return ok;
    }
    if (name == QLatin1String("eval")) {
        const auto roots = m_engine->rootObjects();
        if (roots.isEmpty()) return fail(QStringLiteral("no QML root"));
        QObject* root = roots.constFirst();
        // "scope" names another window (the projection output, say) whose
        // properties the expression should see unqualified. Imports still
        // come from Main.qml, so the Crater singletons resolve either way.
        QObject* scope = root;
        const QString scopeTitle = cmd.value(QStringLiteral("scope")).toString();
        if (!scopeTitle.isEmpty()) {
            scope = nullptr;
            const auto windows = QGuiApplication::topLevelWindows();
            for (QWindow* win : windows)
                if (win->title() == scopeTitle) scope = win;
            if (!scope) return fail(QStringLiteral("no window titled ") + scopeTitle);
        }
        QQmlExpression expr(qmlContext(root), scope, cmd.value(QStringLiteral("js")).toString());
        const QVariant v = expr.evaluate();
        if (expr.hasError()) return fail(expr.error().toString());
        ok.insert(QStringLiteral("value"), QJsonValue::fromVariant(v));
        return ok;
    }
    return fail(QStringLiteral("unknown cmd ") + name);
}

}  // namespace crater
