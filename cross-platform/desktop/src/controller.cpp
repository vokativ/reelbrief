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

// Tests only: REELBRIEF_VERIFY_HOLD=<file> parks the receipt check (after the CLI has exited, before anything is
// read) while <file> exists, so a test can press Stop Making Notes or Quit in exactly that window. It writes
// <file>.reached once it waits. Gives up on its own after 30 s, and the moment `stop` is set.
void holdVerificationForTests(const std::atomic_bool &stop)
{
    const QString hold = qEnvironmentVariable("REELBRIEF_VERIFY_HOLD");
    if (hold.isEmpty() || !QFileInfo::exists(hold))
        return;
    (void)QFile(hold + u".reached"_s).open(QIODevice::WriteOnly);
    for (int i = 0; i < 1500 && QFileInfo::exists(hold) && !stop.load(); ++i)
        QThread::msleep(20);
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
    // The prompt of the last brief survives a restart (as long as that brief's notes are still there).
    if (const QString report = m_settings.value(u"lastPromptReport"_s).toString(); !report.isEmpty() && QFileInfo(report).isFile())
        m_aiPrompt = m_settings.value(u"lastPrompt"_s).toString();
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
    if (m_job.stop) // the verifier thread calls back into this object: stop its comparison, then wait for it
        m_job.stop->store(true);
    if (m_verifier) {
        m_verifier->wait();
        delete m_verifier.data();
    }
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
    m_recorder->releaseRecording(); // nothing here uses the recording's name any more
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

    // The CLI answers with a receipt in a folder of its own, fresh for this run. What it prints is not looked at.
    auto receiptDir = std::make_shared<QTemporaryDir>();
    if (!receiptDir->isValid())
        return fail(u"ReelBrief couldn't make a private folder for its notes tool."_s);
    job.receiptFile = receiptDir->filePath(u"receipt.json"_s);

    m_job = {};
    m_job.video = video;
    m_job.events = events;
    m_job.projectDir = folder;
    m_job.sessionsBefore = brief::sessionFolders(folder);
    m_job.started = QDateTime::currentDateTime();
    m_job.keepVideo = job.keepVideo;
    m_job.receiptDir = std::move(receiptDir);
    m_job.receiptFile = job.receiptFile;
    m_job.id = job.jobId = brief::newJobId(); // a fresh id for this run alone: the receipt and the session folder must carry it
    m_job.stop = std::make_shared<std::atomic_bool>(false);
    setPhase(Phase::Processing);
    m_brief->start(job);
}

void Controller::keepRecording(const QString &what)
{
    const BriefJob job = std::exchange(m_job, {});
    const QString where = QDir::toNativeSeparators(job.video);
    // reelbrief-cli never moves or deletes the recording, so it should be there; the notice says so only if it is.
    if (QFileInfo::exists(job.video)) {
        setNotice(u"%1 Your video is at %2."_s.arg(what, where));
        setLastRecording(job.video);
    } else {
        setNotice(u"%1 ReelBrief can't find your video at %2 any more."_s.arg(what, where));
    }
    finishRecording();
}

void Controller::onBriefFinished(bool ok)
{
    if (m_phase != Phase::Processing)
        return;
    setNotice({}); // "still being created" from a toggle meanwhile is no longer true
    if (m_brief->wasCancelled() || m_job.cancelled())
        return keepRecording(u"Making your notes was stopped."_s);
    if (!ok)
        return keepRecording(u"ReelBrief couldn't make your notes."_s);
    // The CLI exiting with 0 is not enough: the recording goes only once its receipt checks out (see
    // brief::verifyReceipt). That reads the whole kept video, so it happens on a thread of its own.
    brief::ReceiptCheck check;
    check.receiptFile = m_job.receiptFile;
    check.source = m_job.video;
    check.projectDir = m_job.projectDir;
    check.sessionsBefore = m_job.sessionsBefore;
    check.jobStart = m_job.started;
    check.jobId = m_job.id;
    check.wantVideo = m_job.keepVideo;
    // The flag lives as long as the thread needs it, whatever becomes of m_job.
    const std::shared_ptr<std::atomic_bool> stop = m_job.stop;
    check.stop = stop.get();
    m_verifier = QThread::create([this, check, stop] {
        holdVerificationForTests(*stop);
        const brief::Verdict verdict = brief::verifyReceipt(check);
        QMetaObject::invokeMethod(this, [this, verdict] { onVerified(verdict); }, Qt::QueuedConnection);
    });
    m_verifier->start();
}

void Controller::onVerified(const brief::Verdict &verdict)
{
    if (m_verifier) {
        m_verifier->wait(); // the thread is on its way out: it has made its call
        delete m_verifier.data();
    }
    if (m_phase != Phase::Processing || m_job.video.isEmpty())
        return;
    // Stop Making Notes / Quit cover the whole handoff, up to the moment the recording would be deleted: this is
    // that moment, on the thread that takes the cancellation, so nothing can slip in between.
    if (m_job.cancelled())
        return keepRecording(u"Making your notes was stopped."_s);
    if (!verdict.complete)
        qWarning().noquote() << "reelbrief-cli:" << verdict.why;
    if (!verdict.notes)
        return keepRecording(u"ReelBrief couldn't make your notes."_s);
    const BriefJob job = std::exchange(m_job, {});
    const QString where = QDir::toNativeSeparators(job.video);
    m_aiPrompt = verdict.receipt.prompt;
    m_settings.setValue(u"lastPrompt"_s, m_aiPrompt);
    m_settings.setValue(u"lastPromptReport"_s, verdict.receipt.report);
    setLastRecording(verdict.receipt.report);
    // Brief + Video: the recording goes only once the copy kept with the notes is confirmed to be a complete,
    // identical, other file.
    if (!verdict.complete) {
        setNotice(QFileInfo::exists(job.video)
                      ? u"Your notes are ready, but ReelBrief couldn't confirm that the video was kept with them. It is still at %1."_s.arg(where)
                      : u"Your notes are ready, but ReelBrief couldn't find the video that should be kept with them."_s);
        finishRecording();
        return;
    }
    // The notes exist, so the recording is no longer needed. Its name is still claimed by the recorder, so what
    // is removed here is this recording's own file.
    QFile::remove(job.events);
    QFile::remove(job.video);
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
    QGuiApplication::clipboard()->setText(m_aiPrompt.isEmpty() ? kSamplePrompt : m_aiPrompt);
}

void Controller::cancelNotes()
{
    if (m_phase != Phase::Processing)
        return;
    if (m_job.stop)
        m_job.stop->store(true); // reaches the receipt check too, once the CLI has exited
    m_brief->cancel();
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
    // Recording: finish the file first, then leave (but never hang on a stuck recorder). The notes that follow
    // are worth waiting for, but Quit while they are being made stops them: it never waits on the notes tool.
    m_quitWhenIdle = true;
    if (m_phase == Phase::Starting || m_phase == Phase::Recording)
        stop();
    else if (m_phase == Phase::Processing)
        cancelNotes();
    QTimer::singleShot(20000, this, [this] {
        if (m_phase != Phase::Processing || m_job.cancelled())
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
