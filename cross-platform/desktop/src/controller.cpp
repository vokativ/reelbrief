#include "controller.h"
#include "fonts.h"
#include "platform.h"
#include "recorder.h"

#include <QClipboard>
#include <QDir>
#include <QFileInfo>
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

// Settings live in an .ini file under the user's config directory (org ReelBrief, app ReelBrief) on every
// platform. REELBRIEF_CONFIG_DIR replaces that directory (tests, screenshots): the user's own settings must
// not leak into either, and on Windows the native format would be the registry.
QSettings makeSettings()
{
    if (const QString dir = qEnvironmentVariable("REELBRIEF_CONFIG_DIR"); !dir.isEmpty())
        QSettings::setPath(QSettings::IniFormat, QSettings::UserScope, dir);
    return QSettings(QSettings::IniFormat, QSettings::UserScope, u"ReelBrief"_s, u"ReelBrief"_s);
}
} // namespace

Controller::Controller(Platform *platform, QObject *parent)
    : QObject(parent), m_platform(platform), m_recorder(createRecorder(this)), m_settings(makeSettings())
{
    s_instance = this;
    m_captureMic = m_settings.value(u"captureMic"_s, true).toBool();
    m_captureSystemAudio = m_settings.value(u"captureSystemAudio"_s, true).toBool();
    connect(m_recorder, &Recorder::started, this, &Controller::onStarted);
    connect(m_recorder, &Recorder::finished, this, &Controller::onFinished);
    connect(m_recorder, &Recorder::failed, this, &Controller::onFailed);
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
    if (locked() || mode == m_mode || mode < 0 || mode > 2)
        return;
    m_mode = mode;
    emit modeChanged();
}

void Controller::setCaptureMic(bool on)
{
    if (locked() || on == m_captureMic)
        return;
    m_captureMic = on;
    m_settings.setValue(u"captureMic"_s, on);
    emit captureMicChanged();
}

void Controller::setCaptureSystemAudio(bool on)
{
    if (locked() || on == m_captureSystemAudio)
        return;
    m_captureSystemAudio = on;
    m_settings.setValue(u"captureSystemAudio"_s, on);
    emit captureSystemAudioChanged();
}

void Controller::setNotice(const QString &notice)
{
    if (notice == m_notice)
        return;
    m_notice = notice;
    emit noticeChanged();
}

void Controller::setPhase(Phase phase)
{
    if (phase == m_phase)
        return;
    const bool wasRecording = recording();
    m_phase = phase;
    if (wasRecording != recording())
        emit recordingChanged();
    emit phaseChanged();
}

QString Controller::handleCommand(const QString &command)
{
    if (command == u"toggle") {
        const Phase before = m_phase;
        toggle();
        switch (m_phase) {
        case Phase::Recording:
            return u"ok recording"_s;
        case Phase::Starting:
            return u"ok starting"_s; // the pill shows when the first frame exists; --status tells
        case Phase::Saving:
            return before == Phase::Saving ? u"error: %1"_s.arg(m_notice) : u"ok stopped"_s;
        case Phase::Idle:
            return before == Phase::Idle ? u"error: %1"_s.arg(m_notice) : u"ok stopped"_s;
        }
    }
    if (command == u"flag") {
        if (!recording())
            return u"error: not recording"_s;
        flag();
        return u"ok flags=%1"_s.arg(m_flags);
    }
    if (command == u"status") {
        switch (m_phase) {
        case Phase::Recording:
            return u"ok recording %1 flags=%2"_s.arg(elapsed()).arg(m_flags);
        case Phase::Starting:
            return u"ok starting"_s;
        case Phase::Saving:
            return u"ok saving"_s;
        case Phase::Idle:
            return u"ok idle"_s;
        }
    }
    if (command == u"last") {
        return m_lastRecording.isEmpty() ? u"error: no recording yet"_s : u"ok %1"_s.arg(m_lastRecording);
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
    switch (m_phase) {
    case Phase::Idle:
        start();
        break;
    case Phase::Starting:
    case Phase::Recording:
        stop();
        break;
    case Phase::Saving:
        setNotice(u"The last recording is still being saved."_s);
        break;
    }
}

void Controller::start()
{
    setNotice({});
    if (const QString reason = m_recorder->unavailableReason(); !reason.isEmpty()) {
        setNotice(reason);
        return;
    }
    m_seconds = 0;
    m_flags = 0;
    setPhase(Phase::Starting);
    emit elapsedChanged();
    emit flagsChanged();
    // Returns at once; the recorder answers with started() (the pill and the clock begin there) or failed().
    m_recorder->start({m_captureMic, m_captureSystemAudio});
}

void Controller::onStarted()
{
    if (m_phase != Phase::Starting)
        return;
    m_clock.start();
    m_ticker.start(1000);
    setPhase(Phase::Recording);
    // The state is already recording; building the QML window (slow on a cold start) happens after the
    // caller, e.g. the control socket, has had its answer.
    QTimer::singleShot(0, this, [this] {
        if (!recording())
            return;
        pillWindow()->show();
        announcePillSurface();
    });
}

void Controller::stop()
{
    m_ticker.stop();
    if (m_pill)
        m_pill->hide();
    setPhase(Phase::Saving);
    m_recorder->stop();
}

void Controller::onFinished(const RecordingResult &result)
{
    if (m_phase != Phase::Saving)
        return;
    if (!result.filePath.isEmpty() && (result.ok || QFileInfo::exists(result.filePath))) {
        m_lastRecording = result.filePath;
        emit lastRecordingChanged();
    }
    setNotice(result.error);
    setPhase(Phase::Idle);
    if (m_quitWhenIdle)
        QGuiApplication::quit();
}

void Controller::onFailed(const QString &message)
{
    m_ticker.stop();
    if (m_pill)
        m_pill->hide();
    setNotice(message);
    setPhase(Phase::Idle);
    if (m_quitWhenIdle)
        QGuiApplication::quit();
}

void Controller::preview(bool recording, int seconds, int flags, bool keysLit)
{
    m_ticker.stop();
    m_pulseTimer.stop();
    m_keysTimer.stop();
    setPhase(recording ? Phase::Recording : Phase::Idle);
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
    if (!recording())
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
    if (m_phase == Phase::Idle) {
        QGuiApplication::quit();
        return;
    }
    // Recording: finish the file first, then leave (but never hang on a stuck recorder).
    m_quitWhenIdle = true;
    if (m_phase != Phase::Saving)
        stop();
    QTimer::singleShot(20000, qApp, &QCoreApplication::quit);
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
