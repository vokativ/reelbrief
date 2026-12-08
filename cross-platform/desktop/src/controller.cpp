#include "controller.h"
#include "fonts.h"
#include "platform.h"
#include "recorder.h"

#include <QClipboard>
#include <QCoreApplication>
#include <QDateTime>
#include <QDir>
#include <QFile>
#include <QFileInfo>
#include <QGuiApplication>
#include <QQmlComponent>
#include <QQmlEngine>
#include <QQuickWindow>
#include <QTextStream>

#include <utility>

using namespace Qt::StringLiterals;

namespace {
// The panel's modes (PanelWindow.qml `modes`, same order).
constexpr int kModeBrief = 0;
constexpr int kModeBriefAndVideo = 1;
constexpr int kModeVideo = 2;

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
    : QObject(parent), m_platform(platform), m_recorder(createRecorder(this)), m_settings(makeSettings()), m_brief(new BriefRunner(this))
{
    s_instance = this;
    m_captureMic = m_settings.value(u"captureMic"_s, true).toBool();
    m_captureSystemAudio = m_settings.value(u"captureSystemAudio"_s, true).toBool();
    if (const int mode = m_settings.value(u"mode"_s, kModeBrief).toInt(); mode >= kModeBrief && mode <= kModeVideo)
        m_mode = mode;
    connect(m_recorder, &Recorder::started, this, &Controller::onStarted);
    connect(m_recorder, &Recorder::finished, this, &Controller::onFinished);
    connect(m_recorder, &Recorder::failed, this, &Controller::onFailed);
    connect(m_brief, &BriefRunner::finished, this, &Controller::onBriefFinished);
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
    if (locked() || mode == m_mode || mode < kModeBrief || mode > kModeVideo)
        return;
    m_mode = mode;
    m_settings.setValue(u"mode"_s, mode);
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

QString Controller::saveFolder() const
{
    const QString folder = m_settings.value(u"saveFolder"_s).toString();
    return folder.isEmpty() ? brief::defaultSaveFolder() : folder;
}

void Controller::setSaveFolder(const QString &folder)
{
    m_settings.setValue(u"saveFolder"_s, folder);
}

QString Controller::videosFolder() const
{
    const QString folder = m_settings.value(u"videosFolder"_s).toString();
    return folder.isEmpty() ? brief::defaultVideosFolder() : folder;
}

void Controller::setVideosFolder(const QString &folder)
{
    m_settings.setValue(u"videosFolder"_s, folder);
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
        case Phase::Processing:
            return before == m_phase ? u"error: %1"_s.arg(m_notice) : u"ok stopped"_s;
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
        case Phase::Processing:
            return u"ok processing"_s;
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
    case Phase::Processing:
        setNotice(u"Your notes are still being created. Please wait a moment."_s);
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
    m_flagLog.clear();
    m_startEpochMs = 0;
    m_startOffsetSec = 0;
    m_recordedMode = m_mode;
    setPhase(Phase::Starting);
    emit elapsedChanged();
    emit flagsChanged();
    // Returns at once; the recorder answers with started() (the pill and the clock begin there) or failed().
    m_recorder->start({m_captureMic, m_captureSystemAudio});
}

void Controller::onStarted(qint64 startEpochMs)
{
    if (m_phase != Phase::Starting)
        return;
    m_clock.start();
    // Flags count from the first frame; the clock starts a moment after it (the recorder noticed it late).
    m_startEpochMs = startEpochMs;
    m_startOffsetSec = startEpochMs > 0 ? qMax<qint64>(0, QDateTime::currentMSecsSinceEpoch() - startEpochMs) / 1000.0 : 0.0;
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

void Controller::setLastRecording(const QString &path)
{
    if (path == m_lastRecording)
        return;
    m_lastRecording = path;
    emit lastRecordingChanged();
}

void Controller::finishRecording()
{
    setPhase(Phase::Idle);
    if (m_quitWhenIdle)
        QGuiApplication::quit();
}

void Controller::onFinished(const RecordingResult &result)
{
    if (m_phase != Phase::Saving)
        return;
    if (!result.filePath.isEmpty() && (result.ok || QFileInfo::exists(result.filePath)))
        setLastRecording(result.filePath);
    setNotice(result.error);
    // Only a recording that finished cleanly goes on. After a failed remux the audio tracks carry no titles,
    // and without them nobody can tell which one is the microphone, so nothing is made from it.
    if (!result.ok || result.filePath.isEmpty()) {
        finishRecording();
        return;
    }
    if (m_recordedMode == kModeVideo) {
        saveVideo(result.filePath);
        finishRecording();
        return;
    }
    startBrief(result);
}

// Video mode: the recording moves to the videos folder under its Mac name.
void Controller::saveVideo(const QString &recording)
{
    const QString folder = videosFolder();
    if (!QDir().mkpath(folder)) {
        setNotice(u"ReelBrief couldn't create the folder %1. Your video is at %2."_s.arg(
            QDir::toNativeSeparators(folder), QDir::toNativeSeparators(recording)));
        return;
    }
    const QString target = brief::uniqueFilePath(folder, brief::videoFileName(QDateTime::currentDateTime()));
    if (!QFile::rename(recording, target)) {
        setNotice(u"ReelBrief couldn't move your video into %1. It is still at %2."_s.arg(
            QDir::toNativeSeparators(folder), QDir::toNativeSeparators(recording)));
        return;
    }
    setLastRecording(target);
}

// Brief modes: reelbrief-cli makes the notes in the background. The recording is never deleted before that
// succeeded; whatever goes wrong, it stays where it is and the notice says where.
void Controller::startBrief(const RecordingResult &result)
{
    const QString &video = result.filePath;
    const QString where = QDir::toNativeSeparators(video);
    const auto fail = [&](const QString &why) {
        setNotice(why + u" Your video is at %1."_s.arg(where));
        finishRecording();
    };
    if (!QFileInfo::exists(video)) {
        setNotice(u"ReelBrief couldn't find the recording at %1, so no notes were made."_s.arg(where));
        finishRecording();
        return;
    }
    const QString cli = brief::findCli(QCoreApplication::applicationDirPath());
    if (cli.isEmpty())
        return fail(u"ReelBrief can't make notes because its notes tool (reelbrief-cli) is missing."_s);
    const QString folder = saveFolder();
    if (!QDir().mkpath(folder))
        return fail(u"ReelBrief couldn't create the folder %1 for your notes."_s.arg(QDir::toNativeSeparators(folder)));
    const QFileInfo info(video);
    const QString events = info.dir().filePath(info.completeBaseName() + u".events.json"_s);
    QFile file(events);
    if (!file.open(QIODevice::WriteOnly | QIODevice::Truncate) || file.write(brief::eventsJson(m_flagLog)) < 0 || !file.flush())
        return fail(u"ReelBrief couldn't save your flags next to the recording."_s);
    file.close();

    brief::Job job;
    job.cli = cli;
    job.video = video;
    job.projectDir = folder;
    job.eventsFile = events;
    job.startEpochMs = result.startEpochMs > 0 ? result.startEpochMs : m_startEpochMs;
    job.keepVideo = m_recordedMode == kModeBriefAndVideo;
    m_briefVideo = video;
    m_briefEvents = events;
    setPhase(Phase::Processing);
    m_brief->start(job);
}

void Controller::onBriefFinished(bool ok, const brief::Output &output)
{
    if (m_phase != Phase::Processing)
        return;
    const QString video = std::exchange(m_briefVideo, {});
    const QString events = std::exchange(m_briefEvents, {});
    setNotice({}); // "still being created" from a toggle meanwhile is no longer true
    if (!ok) {
        setNotice(u"ReelBrief couldn't make your notes. Your video is at %1."_s.arg(QDir::toNativeSeparators(video)));
        finishRecording();
        return;
    }
    QFile::remove(events);
    // The notes exist, so the recording is no longer needed. With "Brief + Video" reelbrief-cli moved it into the
    // notes folder (copied it when that is another drive); the original goes only once the kept copy is confirmed.
    if (m_recordedMode != kModeBriefAndVideo || (!output.videoPath.isEmpty() && QFileInfo::exists(output.videoPath))) {
        QFile::remove(video);
    } else if (QFileInfo::exists(video)) {
        setNotice(u"Your notes are ready, but ReelBrief couldn't confirm that the video was kept with them. It is still at %1."_s.arg(
            QDir::toNativeSeparators(video)));
    }
    setLastRecording(output.reportPath.isEmpty() ? QDir(saveFolder()).filePath(u"feedback/latest/FEEDBACK.md"_s) : output.reportPath);
    finishRecording();
}

void Controller::onFailed(const QString &message)
{
    m_ticker.stop();
    if (m_pill)
        m_pill->hide();
    setNotice(message);
    finishRecording();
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
    m_flagLog.append({(m_clock.isValid() ? m_clock.elapsed() / 1000.0 : 0.0) + m_startOffsetSec, viaKeys});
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
    // Recording: finish the file first, then leave (but never hang on a stuck recorder). Making the notes
    // may take minutes and is worth waiting for: leaving now would lose them.
    m_quitWhenIdle = true;
    if (m_phase == Phase::Starting || m_phase == Phase::Recording)
        stop();
    QTimer::singleShot(20000, this, [this] {
        if (m_phase != Phase::Processing)
            QCoreApplication::quit();
    });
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
