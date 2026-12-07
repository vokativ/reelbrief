#include "controller.h"
#include "fonts.h"
#include "platform.h"

#include <QClipboard>
#include <QGuiApplication>
#include <QQmlComponent>
#include <QQmlEngine>
#include <QQuickWindow>
#include <QTextStream>

using namespace Qt::StringLiterals;

namespace {
const QString kSamplePrompt = QStringLiteral(
    "You are reviewing a ReelBrief recording. The user narrated a bug while using their screen. "
    "Read the transcript and the flagged moments, then list the problems, the likely cause of each, "
    "and the smallest fix.");
} // namespace

Controller::Controller(Platform *platform, QObject *parent) : QObject(parent), m_platform(platform)
{
    s_instance = this;
    m_ticker.setSingleShot(true);
    m_ticker.setTimerType(Qt::PreciseTimer);
    connect(&m_ticker, &QTimer::timeout, this, &Controller::tick);

    m_pulseTimer.setSingleShot(true);
    m_pulseTimer.setInterval(420);
    connect(&m_pulseTimer, &QTimer::timeout, this, [this] {
        m_flagPulse = false;
        emit flagPulseChanged();
    });
    m_keysTimer.setSingleShot(true);
    m_keysTimer.setInterval(520);
    connect(&m_keysTimer, &QTimer::timeout, this, [this] {
        m_keysLit = false;
        emit keysLitChanged();
    });
}

Controller::~Controller()
{
    // Windows first, then the engine: bindings must not outlive the singletons they read.
    delete m_pill;
    delete m_panel;
    delete m_engine;
    if (s_instance == this)
        s_instance = nullptr;
}

Controller *Controller::create(QQmlEngine *, QJSEngine *)
{
    QJSEngine::setObjectOwnership(s_instance, QJSEngine::CppOwnership);
    return s_instance;
}

QString Controller::formatElapsed(int seconds)
{
    seconds = qMax(0, seconds);
    const int h = seconds / 3600;
    const int m = seconds / 60 % 60;
    const int s = seconds % 60;
    if (h > 0)
        return u"%1:%2:%3"_s.arg(h).arg(m, 2, 10, QLatin1Char('0')).arg(s, 2, 10, QLatin1Char('0'));
    return u"%1:%2"_s.arg(m, 2, 10, QLatin1Char('0')).arg(s, 2, 10, QLatin1Char('0'));
}

void Controller::setMode(int mode)
{
    if (m_recording || mode == m_mode || mode < 0 || mode > 2)
        return;
    m_mode = mode;
    emit modeChanged();
}

QString Controller::handleCommand(const QString &command)
{
    if (command == u"toggle") {
        toggle();
        return m_recording ? u"ok recording"_s : u"ok stopped"_s;
    }
    if (command == u"flag") {
        if (!m_recording)
            return u"error: not recording"_s;
        flag();
        return u"ok flags=%1"_s.arg(m_flags);
    }
    if (command == u"status") {
        return m_recording ? u"ok recording %1 flags=%2"_s.arg(elapsed()).arg(m_flags) : u"ok idle"_s;
    }
    if (command == u"copy") {
        copyPrompt();
        return u"ok"_s;
    }
    if (command == u"panel") {
        QTimer::singleShot(0, this, &Controller::togglePanel); // reply first, build the window after
        return u"ok"_s;
    }
    if (command == u"quit") {
        QTimer::singleShot(0, this, &Controller::quit);
        return u"ok"_s;
    }
    return u"error: unknown command '%1'"_s.arg(command);
}

void Controller::toggle()
{
    m_recording ? stop() : start();
}

void Controller::start()
{
    m_recording = true;
    m_seconds = 0;
    m_flags = 0;
    m_clock.start();
    m_ticker.start(1000);
    emit recordingChanged();
    emit elapsedChanged();
    emit flagsChanged();
    // The state is already recording; building the QML window (slow on a cold start) happens after the
    // caller, e.g. the control socket, has had its answer.
    QTimer::singleShot(0, this, [this] {
        if (!m_recording)
            return;
        pillWindow()->show();
        announcePillSurface();
    });
}

void Controller::stop()
{
    m_recording = false;
    m_ticker.stop();
    if (m_pill)
        m_pill->hide();
    emit recordingChanged();
}

void Controller::preview(bool recording, int seconds, int flags, bool keysLit)
{
    m_ticker.stop();
    m_pulseTimer.stop();
    m_keysTimer.stop();
    const bool wasRecording = m_recording;
    m_recording = recording;
    m_seconds = seconds;
    m_flags = flags;
    m_keysLit = keysLit;
    m_flagPulse = false;
    if (recording) {
        pillWindow()->show();
        announcePillSurface();
    } else if (m_pill) {
        m_pill->hide();
    }
    if (wasRecording != recording)
        emit recordingChanged();
    emit elapsedChanged();
    emit flagsChanged();
    emit keysLitChanged();
    emit flagPulseChanged();
}

void Controller::tick()
{
    const qint64 ms = m_clock.elapsed();
    const int seconds = int(ms / 1000);
    if (seconds != m_seconds) {
        m_seconds = seconds;
        emit elapsedChanged();
    }
    // Wake exactly at the next second boundary: no polling, no drift.
    m_ticker.start(int(1000 - ms % 1000) + 2);
}

void Controller::flag()
{
    addFlag(true);
}

void Controller::flagClick()
{
    addFlag(false);
}

void Controller::addFlag(bool viaKeys)
{
    if (!m_recording)
        return;
    ++m_flags;
    m_flagPulse = true;
    m_pulseTimer.start();
    if (viaKeys) {
        m_keysLit = true;
        m_keysTimer.start();
        emit keysLitChanged();
    }
    emit flagPulseChanged();
    emit flagsChanged();
}

void Controller::copyPrompt()
{
    QGuiApplication::clipboard()->setText(kSamplePrompt);
}

void Controller::showPanel()
{
    QQuickWindow *panel = panelWindow();
    panel->show();
    panel->requestActivate();
}

void Controller::hidePanel()
{
    if (m_panel)
        m_panel->hide();
}

void Controller::togglePanel()
{
    (m_panel && m_panel->isVisible()) ? hidePanel() : showPanel();
}

void Controller::quit()
{
    QGuiApplication::quit();
}

QQuickWindow *Controller::pillWindow()
{
    if (!m_pill) {
        m_pill = createWindow(u"PillWindow"_s);
        m_platform->configurePill(m_pill);
    }
    return m_pill;
}

QQuickWindow *Controller::panelWindow()
{
    if (!m_panel) {
        m_panel = createWindow(u"PanelWindow"_s);
        m_platform->configurePanel(m_panel);
    }
    return m_panel;
}

void Controller::announcePillSurface()
{
    // One line for scripts and tests: which kind of surface the pill got.
    if (m_surfaceAnnounced)
        return;
    m_surfaceAnnounced = true;
    QTextStream(stderr) << "pill-surface: " << m_platform->pillSurface() << Qt::endl;
}

void Controller::ensureEngine()
{
    if (m_engine)
        return;
    // The QML engine, the fonts and the scene graph only exist once a surface is first needed,
    // so the tray-only idle state stays small.
    loadEmbeddedFonts();
    m_engine = new QQmlEngine(this);
}

QQuickWindow *Controller::createWindow(const QString &type)
{
    ensureEngine();
    // By URL: the (engine, uri, typeName) constructor is Qt 6.5+. Prefix /qt/qml is set in CMakeLists.txt.
    QQmlComponent component(m_engine, QUrl(u"qrc:/qt/qml/ReelBrief/%1.qml"_s.arg(type)));
    QObject *obj = component.create();
    if (!obj)
        qFatal("cannot create %s: %s", qPrintable(type), qPrintable(component.errorString()));
    obj->setParent(this);
    return qobject_cast<QQuickWindow *>(obj);
}
