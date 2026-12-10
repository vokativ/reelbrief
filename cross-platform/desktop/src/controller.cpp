#include "controller.h"
#include "fonts.h"
#include "hotkeys.h"
#include "platform.h"
#include "prefs.h"
#include "recorder.h"
#include "sounds.h"
#include "setupcheck.h"
#include "tools.h"

#include <QClipboard>
#include <QCoreApplication>
#include <QDateTime>
#include <QDesktopServices>
#include <QDir>
#include <QFile>
#include <QFileInfo>
#include <QGuiApplication>
#include <QJsonArray>
#include <QJSValue>
#include <QQmlComponent>
#include <QQmlEngine>
#include <QtQml/qqml.h>
#include <QQuickWindow>
#include <QRegularExpression>
#include <QScreen>
#include <QTextStream>
#ifdef Q_OS_WIN
#  include <QtGui/qscreen_platform.h>
#  ifndef NOMINMAX
#    define NOMINMAX
#  endif
#  include <windows.h>
#endif

#include <utility>
#include <vector>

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

QString native(const QString &path)
{
    return QDir::toNativeSeparators(path);
}

// A phone recording's separate files, as a sentence for a notice (only those that still exist).
QString extraFilesSentence(const QString &audio, const QString &log)
{
    QStringList parts;
    if (!audio.isEmpty() && QFileInfo::exists(audio))
        parts << u"The microphone recording is at %1."_s.arg(native(audio));
    if (!log.isEmpty() && QFileInfo::exists(log))
        parts << u"The phone's log is at %1."_s.arg(native(log));
    return parts.join(u' ');
}

// Shows `path` in the file manager (Windows: selected in Explorer; elsewhere its folder is opened).
void revealInFolder(const QString &path)
{
#ifdef Q_OS_WIN
    QProcess explorer;
    explorer.setProgram(u"explorer.exe"_s);
    explorer.setNativeArguments(u"/select,\"%1\""_s.arg(native(path)));
    (void)explorer.startDetached();
#else
    QDesktopServices::openUrl(QUrl::fromLocalFile(QFileInfo(path).absolutePath()));
#endif
}

#ifdef Q_OS_WIN
// The monitor Qt's `screen` is, nullptr when it cannot be told.
HMONITOR monitorOf(const QScreen *screen)
{
#if QT_VERSION >= QT_VERSION_CHECK(6, 7, 0)
    if (auto *native = screen->nativeInterface<QNativeInterface::QWindowsScreen>())
        return native->handle();
    return nullptr;
#else
    // Older Qt: the monitor whose top-left corner is the screen's (Qt positions screens in physical pixels).
    struct Search {
        QPoint topLeft;
        HMONITOR found = nullptr;
    } search{screen->geometry().topLeft()};
    EnumDisplayMonitors(
        nullptr, nullptr,
        [](HMONITOR m, HDC, LPRECT rect, LPARAM data) -> BOOL {
            auto *s = reinterpret_cast<Search *>(data);
            if (rect->left != s->topLeft.x() || rect->top != s->topLeft.y())
                return TRUE;
            s->found = m;
            return FALSE;
        },
        reinterpret_cast<LPARAM>(&search));
    return search.found;
#endif
}

// The name the Windows recorder matches against the DXGI output: the GDI device name ("\\.\DISPLAY1"). On Windows Qt 6
// QScreen::name() is the monitor's friendly name instead, so ask the screen's monitor for its device name.
QString screenDeviceName(const QScreen *screen)
{
    MONITORINFOEXW info = {};
    info.cbSize = sizeof(info);
    if (HMONITOR monitor = monitorOf(screen); monitor && GetMonitorInfoW(monitor, &info))
        return QString::fromWCharArray(info.szDevice);
    return screen->name(); // unknown: the backend reports "not connected" rather than recording the wrong screen
}

// The screen's own size in pixels (not Qt's scaled one: 150% would round to something that is not on the box).
QSize screenPixels(const QScreen *screen)
{
    MONITORINFOEXW info = {};
    info.cbSize = sizeof(info);
    if (HMONITOR monitor = monitorOf(screen); monitor && GetMonitorInfoW(monitor, &info))
        return QSize(info.rcMonitor.right - info.rcMonitor.left, info.rcMonitor.bottom - info.rcMonitor.top);
    return screen->size() * screen->devicePixelRatio();
}

// The screen is the panel of a laptop (DisplayConfig says "internal" or "embedded"). False for anything else and for a
// screen DisplayConfig knows nothing about (`gdiName` is "\\.\DISPLAY1").
bool isInternalDisplay(const QString &gdiName)
{
    UINT32 pathCount = 0, modeCount = 0;
    if (GetDisplayConfigBufferSizes(QDC_ONLY_ACTIVE_PATHS, &pathCount, &modeCount) != ERROR_SUCCESS)
        return false;
    std::vector<DISPLAYCONFIG_PATH_INFO> paths(pathCount);
    std::vector<DISPLAYCONFIG_MODE_INFO> modes(modeCount);
    if (QueryDisplayConfig(QDC_ONLY_ACTIVE_PATHS, &pathCount, paths.data(), &modeCount, modes.data(), nullptr)
        != ERROR_SUCCESS)
        return false;
    for (UINT32 i = 0; i < pathCount; ++i) {
        const DISPLAYCONFIG_PATH_INFO &path = paths[i];
        DISPLAYCONFIG_SOURCE_DEVICE_NAME source = {};
        source.header.type = DISPLAYCONFIG_DEVICE_INFO_GET_SOURCE_NAME;
        source.header.size = sizeof(source);
        source.header.adapterId = path.sourceInfo.adapterId;
        source.header.id = path.sourceInfo.id;
        if (DisplayConfigGetDeviceInfo(&source.header) != ERROR_SUCCESS
            || QString::fromWCharArray(source.viewGdiDeviceName).compare(gdiName, Qt::CaseInsensitive) != 0)
            continue;
        switch (path.targetInfo.outputTechnology) {
        case DISPLAYCONFIG_OUTPUT_TECHNOLOGY_INTERNAL:
        case DISPLAYCONFIG_OUTPUT_TECHNOLOGY_DISPLAYPORT_EMBEDDED:
        case DISPLAYCONFIG_OUTPUT_TECHNOLOGY_UDI_EMBEDDED:
            return true;
        default:
            return false;
        }
    }
    return false;
}

// What a screen is called in the list, by its role and not by its hardware: "Laptop screen" for a laptop's own panel,
// "External screen" (numbered when there are several) for the others; on a computer without such a panel "Main
// screen", "Second screen", "Third screen". `index` counts the screens (main first), `externalIndex` the external
// ones among them up to this one.
QString screenRole(bool internal, bool anyInternal, int index, int externalCount, int externalIndex)
{
    if (internal)
        return u"Laptop screen"_s;
    if (anyInternal)
        return externalCount > 1 ? u"External screen %1"_s.arg(externalIndex) : u"External screen"_s;
    switch (index) {
    case 0:
        return u"Main screen"_s;
    case 1:
        return u"Second screen"_s;
    case 2:
        return u"Third screen"_s;
    default:
        return u"Screen %1"_s.arg(index + 1);
    }
}
#endif

constexpr int kPanelMargin = 8;       // between the panel and the screen's edge
constexpr int kDockGap = 8;           // between the panel and the side window beside it
constexpr int kParkedWindow = -30000; // where Windows parks a minimized window: not a place anyone put it

// `size` as near `at` as the screen's usable area allows (its top-left corner wins when it is too big).
QPoint clampedInto(const QRect &area, const QPoint &at, const QSize &size)
{
    return QPoint(qMax(area.left(), qMin(at.x(), area.right() + 1 - size.width())),
                  qMax(area.top(), qMin(at.y(), area.bottom() + 1 - size.height())));
}

// A window with its title bar and borders.
QSize frameSizeOf(const QWindow *window)
{
    const QMargins margins = window->frameMargins();
    return QSize(window->width() + margins.left() + margins.right(), window->height() + margins.top() + margins.bottom());
}

// The message of a recorder that failed because the microphone may not be used: the notice offers Windows Settings.
bool isMicrophoneAccessMessage(const QString &message)
{
    return message.contains(u"microphone access"_s, Qt::CaseInsensitive);
}
} // namespace

Controller::Controller(Platform *platform, QObject *parent)
    : QObject(parent), m_platform(platform), m_desktop(createRecorder(this)), m_recorder(m_desktop),
      m_settings(Prefs::openSettings()), m_brief(new BriefRunner(this))
{
    s_instance = this;
    m_captureMic = m_settings.value(u"captureMic"_s, true).toBool();
    m_captureSystemAudio = m_settings.value(u"captureSystemAudio"_s, true).toBool();
    if (const int mode = m_settings.value(u"mode"_s, kModeBrief).toInt(); mode >= kModeBrief && mode <= kModeVideo)
        m_mode = mode;
    // The prompt of the last brief survives a restart (as long as that brief's notes are still there).
    if (const QString report = m_settings.value(u"lastPromptReport"_s).toString(); !report.isEmpty() && QFileInfo(report).isFile()) {
        m_aiPrompt = m_settings.value(u"lastPrompt"_s).toString();
        m_lastSession = QFileInfo(report).absolutePath();
    }
    connectRecorder(m_desktop);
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

    // A phone video and its microphone are put together by ffmpeg (Video mode); a hung one is given up on.
    connect(&m_mux, &QProcess::finished, this, &Controller::onMuxFinished);
    connect(&m_mux, &QProcess::errorOccurred, this, [this](QProcess::ProcessError error) {
        if (error == QProcess::FailedToStart)
            onMuxFinished(-1, QProcess::CrashExit);
    });
    m_muxLimit.setSingleShot(true);
    m_muxLimit.setInterval(120000);
    connect(&m_muxLimit, &QTimer::timeout, this, [this] { m_mux.kill(); });

    // "Screen or Device": the screens now, the phones once the panel is opened.
    m_sources = buildSources();
    connect(qGuiApp, &QGuiApplication::screenAdded, this, &Controller::rebuildSources);
    connect(qGuiApp, &QGuiApplication::screenRemoved, this, &Controller::rebuildSources);
    connect(Prefs::instance(), &Prefs::onlyAppChanged, this, &Controller::sourceLabelChanged);

    // Windows' answer about the microphone: told when it changes, asked now and then while recording, and when a
    // request ends.
    MicrophoneGate *gate = MicrophoneGate::instance();
    connect(gate, &MicrophoneGate::accessChanged, this, &Controller::onMicrophoneChanged);
    connect(gate, &MicrophoneGate::askingChanged, this, &Controller::updateMicrophoneState);
    connect(gate, &MicrophoneGate::requestFinished, this, &Controller::onMicrophoneRequestFinished);
    connect(&m_micPoll, &QTimer::timeout, this, [] { MicrophoneGate::instance()->check(); });
}

Controller::~Controller()
{
    if (m_job.stop) // the verifier thread calls back into this object: stop its comparison, then wait for it
        m_job.stop->store(true);
    if (m_verifier) {
        m_verifier->wait();
        delete m_verifier.data();
    }
    if (m_mux.state() != QProcess::NotRunning) {
        m_mux.kill();
        m_mux.waitForFinished(2000);
    }
    // Windows first, then the engine: bindings must not outlive the singletons they read.
    delete m_pill;
    delete m_panel;
    delete m_settingsWindow.data();
    delete m_setupWindow.data();
    delete m_reviewWindow.data();
    delete m_promptWindow.data();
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

void Controller::connectRecorder(Recorder *recorder)
{
    connect(recorder, &Recorder::started, this, &Controller::onStarted);
    connect(recorder, &Recorder::finished, this, &Controller::onFinished);
    connect(recorder, &Recorder::failed, this, &Controller::onFailed);
}

void Controller::setMode(int mode)
{
    if (locked() || mode == m_mode || mode < kModeBrief || mode > kModeVideo)
        return;
    m_mode = mode;
    m_settings.setValue(u"mode"_s, mode);
    emit modeChanged();
    emit phaseChanged(); // flagsAvailable follows the mode
}

bool Controller::flagsAvailable() const
{
    return (locked() ? m_recordedMode : m_mode) != kModeVideo;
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
    const bool changed = (folder.isEmpty() ? brief::defaultSaveFolder() : folder) != saveFolder();
    m_settings.setValue(u"saveFolder"_s, folder);
    if (!folder.isEmpty())
        Prefs::instance()->rememberProject(folder);
    if (changed)
        emit saveFolderChanged();
}

void Controller::useSaveFolder(const QUrl &folder)
{
    if (folder.isLocalFile())
        setSaveFolder(folder.toLocalFile());
}

void Controller::useVideosFolder(const QUrl &folder)
{
    if (folder.isLocalFile())
        setVideosFolder(folder.toLocalFile());
}

QString Controller::videosFolder() const
{
    const QString folder = m_settings.value(u"videosFolder"_s).toString();
    return folder.isEmpty() ? brief::defaultVideosFolder() : folder;
}

void Controller::setVideosFolder(const QString &folder)
{
    const bool changed = (folder.isEmpty() ? brief::defaultVideosFolder() : folder) != videosFolder();
    m_settings.setValue(u"videosFolder"_s, folder);
    if (changed)
        emit videosFolderChanged();
}

// A failure is shown where the user is: the panel comes back when the user started from it (or was away while a
// recording ran); a start from a shortcut with the panel closed gets the tray message (Tray, on noticeChanged).
void Controller::reportProblem(const QString &message)
{
    if (message.isEmpty())
        return;
    if (m_problemShowsPanel && !panelShowing())
        showPanel(); // before the notice, so the tray does not repeat it in a balloon
    setNotice(message, true, isMicrophoneAccessMessage(message) ? NoticeAction::Microphone : NoticeAction::None);
}

void Controller::setNotice(const QString &notice, bool problem, NoticeAction action)
{
    if (notice.isEmpty())
        action = NoticeAction::None;
    if (notice == m_notice && action == m_noticeAction)
        return;
    m_notice = notice;
    m_noticeAction = action;
    emit noticeChanged();
    if (problem && !notice.isEmpty())
        sounds::play(sounds::Cue::Problem);
}

QString Controller::noticeAction() const
{
    return m_noticeAction == NoticeAction::Microphone ? u"microphone"_s : QString();
}

// ---- The microphone -------------------------------------------------------------------------------------------

// Windows' answer now, remembered. Where Windows does not gate the microphone (Linux) it is always Allowed. Tests
// (REELBRIEF_FAKE_RECORDER) choose the answer with REELBRIEF_FAKE_MICROPHONE, see MicrophoneGate.
setupcheck::MicAccess Controller::readMicrophone()
{
    MicrophoneGate *gate = MicrophoneGate::instance();
    m_micAccess = gate->applies() ? gate->check() : setupcheck::MicAccess::Allowed;
    m_micRead = true;
    return m_micAccess;
}

QString Controller::microphoneState() const
{
    using setupcheck::MicAccess;
    switch (m_micAccess) {
    case MicAccess::Allowed:
        break;
    case MicAccess::NoDevice:
        return u"nodevice"_s;
    case MicAccess::BlockedForApp:
    case MicAccess::BlockedForAll:
        return u"denied"_s;
    case MicAccess::PromptRequired:
        return MicrophoneGate::instance()->asking() ? u"asking"_s : u"prompt"_s;
    }
    return u"allowed"_s;
}

QString Controller::microphoneWarning() const
{
    const QString state = microphoneState();
    if (state == u"allowed")
        return {};
    if (state == u"asking")
        return u"Waiting for Windows\u2026 Answer its question about the microphone."_s;
    return setupcheck::microphoneProblem(m_micAccess);
}

// The panel's warning (and the chip, the Record key) follow microphoneState().
void Controller::updateMicrophoneState()
{
    const QString state = microphoneState();
    if (state == m_micShownState)
        return;
    m_micShownState = state;
    emit microphoneWarningChanged();
}

void Controller::refreshMicrophone()
{
    readMicrophone();
    updateMicrophoneState();
}

void Controller::openMicrophoneSettings()
{
    MicrophoneGate::instance()->openSettingsAndWatch();
}

// Windows says the setting changed (the user used Settings, or answered Windows' question, or a policy arrived).
void Controller::onMicrophoneChanged(setupcheck::MicAccess now, setupcheck::MicAccess before)
{
    using setupcheck::MicAccess;
    m_micAccess = now;
    updateMicrophoneState();
    if (locked()) {
        // Recording goes on (the screen and the computer's sound are still worth having); the rest has no voice.
        if (m_recordedMic && before == MicAccess::Allowed && now != MicAccess::Allowed)
            microphoneLost(now);
        return;
    }
    if (m_phase != Phase::Idle || !m_captureMic)
        return;
    if (now == MicAccess::Allowed) {
        // Never starts a recording by itself: the user is probably in Settings, and would record Settings.
        if (before != MicAccess::Allowed && (m_notice.isEmpty() || m_noticeAction == NoticeAction::MicrophoneState))
            setNotice(u"Microphone is ready."_s);
    } else if (m_noticeAction == NoticeAction::MicrophoneState) {
        setNotice(setupcheck::microphoneProblem(now), false, NoticeAction::MicrophoneState); // what is true now
    }
}

void Controller::microphoneLost(setupcheck::MicAccess now)
{
    if (m_micLostAt >= 0)
        return;
    m_micLostAt = m_seconds;
    m_micLostTo = now;
    emit microphoneLostChanged();
    setNotice(microphoneLostNote(), true, NoticeAction::Microphone); // the tray says it too (its message opens Settings)
}

QString Controller::microphoneLostNote() const
{
    if (m_micLostAt < 0)
        return {};
    const QString at = formatElapsed(m_micLostAt);
    return m_micLostTo == setupcheck::MicAccess::NoDevice
               ? u"The microphone was disconnected at %1; the rest has no voice."_s.arg(at)
               : u"Windows turned the microphone off at %1; the rest has no voice."_s.arg(at);
}

// A request (Allow microphone, or a Record that asked) ended. A Record that asked goes on when the answer was yes;
// otherwise the panel says what is the matter, with the buttons to deal with it.
void Controller::onMicrophoneRequestFinished(setupcheck::MicAccess access)
{
    m_micAccess = access;
    updateMicrophoneState();
    if (!m_pendingStart)
        return;
    m_pendingStart = false;
    if (m_phase != Phase::Idle)
        return;
    if (access == setupcheck::MicAccess::Allowed)
        start(true);
    else
        reportMicrophoneProblem(access, true);
}

// Says what is the matter with the microphone in the panel (which is always shown for it: a tray message has no button
// to fix it), and as the notice, which the control socket answers with. `asked`: the user clicked Record.
void Controller::reportMicrophoneProblem(setupcheck::MicAccess access, bool asked)
{
    QString sentence;
    if (MicrophoneGate::instance()->asking()) {
        sentence = u"Windows is asking whether ReelBrief may use the microphone. Answer it first."_s;
    } else {
        sentence = setupcheck::microphoneProblem(access);
        if (access == setupcheck::MicAccess::PromptRequired && !asked)
            sentence += u" Open ReelBrief and press Allow microphone."_s;
    }
    if (sentence.isEmpty())
        return;
    showPanel();
    setNotice(sentence, true, NoticeAction::MicrophoneState);
}

// Record with the microphone on while it is not allowed (or there is none). A click on Record asks Windows when it has
// not been asked yet and goes on by itself on a yes; the hotkey, the socket and the tray never ask.
bool Controller::microphoneBlocksStart(bool fromClick)
{
    MicrophoneGate *gate = MicrophoneGate::instance();
    if (!m_captureMic || !gate->applies())
        return false;
    const setupcheck::MicAccess access = readMicrophone();
    updateMicrophoneState();
    if (access == setupcheck::MicAccess::Allowed)
        return false;
    if (access == setupcheck::MicAccess::PromptRequired && fromClick && !gate->asking()) {
        m_pendingStart = true;
        gate->request(); // start(true) follows from onMicrophoneRequestFinished on a yes
        return true;
    }
    reportMicrophoneProblem(access, fromClick);
    return true;
}

// The Microphone chip. Allowed: it switches the microphone off. Off: it switches it on (and fixes what is not allowed).
// On but not allowed (the chip is orange): it fixes it, never turns it off; "Record without microphone" is the way out.
void Controller::micChipClicked()
{
    if (locked())
        return;
    if (!m_captureMic) {
        setCaptureMic(true);
        fixMicrophone();
        return;
    }
    if (readMicrophone() == setupcheck::MicAccess::Allowed) {
        setCaptureMic(false);
        updateMicrophoneState();
    } else {
        fixMicrophone();
    }
}

void Controller::fixMicrophone()
{
    MicrophoneGate *gate = MicrophoneGate::instance();
    if (!gate->applies())
        return;
    const setupcheck::MicAccess access = readMicrophone();
    updateMicrophoneState();
    if (gate->asking() || access == setupcheck::MicAccess::Allowed)
        return;
    if (access == setupcheck::MicAccess::NoDevice) {
        setNotice(setupcheck::microphoneProblem(access), false, NoticeAction::MicrophoneState);
        return;
    }
    gate->request(); // not asked: the ladder; off in Settings: opens it and watches
}

void Controller::recordWithoutMicrophone()
{
    if (m_phase != Phase::Idle)
        return;
    setCaptureMic(false);
    start(true);
}

void Controller::cancelMicrophoneRequest()
{
    m_pendingStart = false;
    MicrophoneGate::instance()->cancel();
}

void Controller::runNoticeAction()
{
    if (m_noticeAction == NoticeAction::Microphone)
        openMicrophoneSettings();
}

void Controller::setPhase(Phase phase)
{
    if (phase == m_phase)
        return;
    const bool wasRecording = recording();
    const bool wasLocked = locked();
    m_phase = phase;
    if (wasRecording != recording())
        emit recordingChanged();
    emit phaseChanged();
    if (wasLocked != locked()) { // the source is frozen while locked
        emit sourcesChanged();
        emit sourceLabelChanged();
    }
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
            if (before == Phase::Idle && m_promptWindow && m_promptWindow->isVisible())
                return u"ok asking"_s; // "Before you record" is open: the answer starts the recording
            return before == Phase::Idle ? u"error: %1"_s.arg(m_notice) : u"ok stopped"_s;
        }
    }
    if (command == u"flag") {
        if (!recording())
            return u"error: not recording"_s;
        if (m_recordedMode == kModeVideo)
            return u"error: flags are not used in Video mode"_s;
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
    if (command == u"launch") {
        // A plain second launch: an ordinary window comes forward; the popup panel opens and closes as it always did.
        QTimer::singleShot(0, this, [this] { panelIsWindow() ? showPanel() : togglePanel(); });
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
    // Debugging commands of the microphone flow (--mic-status, --mic-request; see the README): the state as last read
    // (--mic-request reads it, and asks like a click on Allow microphone), and what was done about it: "rungs" are the
    // requests of the ladder, "settings" how often Settings was opened, "told" how often Windows said by itself that the
    // setting changed.
    if (command == u"mic-status" || command == u"mic-request") {
        if (command == u"mic-request")
            fixMicrophone();
        else if (!m_micRead)
            refreshMicrophone();
        const MicrophoneGate *gate = MicrophoneGate::instance();
        return u"ok %1 rungs=%2,%3 settings=%4 told=%5"_s.arg(microphoneState()).arg(gate->requestsMade(1))
            .arg(gate->requestsMade(2)).arg(gate->settingsOpened()).arg(gate->notifications());
    }
    return u"error: unknown command '%1'"_s.arg(command);
}

void Controller::toggle()
{
    switch (m_phase) {
    case Phase::Idle:
        start(false);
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

void Controller::recordClicked()
{
    if (m_phase != Phase::Idle) {
        toggle();
        return;
    }
    if (m_captureMic && MicrophoneGate::instance()->asking())
        return; // the Record key says "Waiting for Windows"
    start(true);
}

// Record (button, tray, hotkey, socket): the same on every way in, like the Mac's startRecording. `fromClick`: the
// user clicked Record in the panel (only that may ask Windows about the microphone).
void Controller::start(bool fromClick)
{
    m_problemShowsPanel = panelShowing();
    setNotice({});
    if (const QString reason = recorderForSelection()->unavailableReason(); !reason.isEmpty()) {
        reportProblem(reason);
        return;
    }
    if (microphoneBlocksStart(fromClick))
        return;
    if (Prefs::instance()->askBeforeRecording()) {
        // "Before you record": the answer comes back through onPromptConfirmed(); cancelling does nothing.
        if (!m_promptWindow) {
            m_promptWindow = createWindow(u"RecordingPromptWindow"_s);
            connect(m_promptWindow.data(), SIGNAL(confirmed(int,bool)), this, SLOT(onPromptConfirmed(int,bool)));
        }
        m_promptWindow->setProperty("initialMode", m_mode);
        showWindow(m_promptWindow, u"RecordingPromptWindow"_s);
        return;
    }
    beginRecording();
}

void Controller::onPromptConfirmed(int mode, bool dontAskAgain)
{
    setMode(mode);
    if (dontAskAgain)
        Prefs::instance()->setAskBeforeRecording(false);
    beginRecording();
}

void Controller::beginRecording()
{
    if (m_phase != Phase::Idle)
        return;
    setNotice({});
    Recorder *recorder = recorderForSelection();
    if (const QString reason = recorder->unavailableReason(); !reason.isEmpty()) {
        reportProblem(reason);
        return;
    }
    if (m_captureMic && MicrophoneGate::instance()->applies()) {
        // Windows may have changed its mind since Record (or the question before the recording was answered).
        const setupcheck::MicAccess access = readMicrophone();
        updateMicrophoneState();
        if (access != setupcheck::MicAccess::Allowed) {
            reportMicrophoneProblem(access, true);
            return;
        }
    }
    const Source *source = effectiveSource();
    m_recordedSource = source ? *source : Source{};
    m_recordedLabel = computeSourceLabel();
    m_recorder = recorder;
    m_seconds = 0;
    m_flags = 0;
    m_flagLog.clear();
    m_inputEvents.clear();
    m_inputVideo = {};
    m_inputNamed = false;
    m_resultNotice.clear();
    m_resultAction = NoticeAction::None;
    m_recordedMic = m_captureMic;
    if (m_micLostAt >= 0) {
        m_micLostAt = -1;
        emit microphoneLostChanged();
    }
    m_startEpochMs = 0;
    m_startOffsetSec = 0;
    m_recordedMode = m_mode;
    setPhase(Phase::Starting);
    emit elapsedChanged();
    emit flagsChanged();

    RecordingOptions options;
    options.microphone = m_captureMic;
    // A phone records no sound of its own (the Mac does not either): its voice is this computer's microphone.
    options.computerSound = !m_recordedSource.phone && m_captureSystemAudio;
    if (!m_recordedSource.phone) {
        options.screen = m_recordedSource.screenName;
        options.onlyAppPath = Prefs::instance()->onlyAppId();
    }
    // Returns at once; the recorder answers with started() (the pill and the clock begin there) or failed().
    m_recorder->start(options);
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
    m_problemShowsPanel = true; // away while it runs: a failure brings the panel back
    setPhase(Phase::Recording);
    // Windows tells when the microphone is switched off; the poll is the net under that.
    if (m_recordedMic && MicrophoneGate::instance()->applies())
        m_micPoll.start(MicrophoneGate::instance()->pollIntervalMs());
    sounds::play(sounds::Cue::RecStart);
    // Flags only make sense when the recording makes notes (the Mac registers its flag key the same way).
    if (m_recordedMode != kModeVideo) {
        setFlagHotkey(true);
        startInputLog(startEpochMs);
    }
    // The state is already recording; building the QML window (slow on a cold start) happens after the
    // caller, e.g. the control socket, has had its answer.
    QTimer::singleShot(0, this, [this] {
        if (!recording())
            return;
        pillWindow()->show();
        announcePillSurface();
    });
}

void Controller::startInputLog(qint64 startEpochMs)
{
    const Prefs *prefs = Prefs::instance();
    if (!prefs->logClicks() || !InputLog::available() || m_recordedSource.phone)
        return;
    // WinRecorder's video is the capture rectangle 1:1; when the final size differs, the clicks are scaled at write time.
    const QRect rect = m_recorder->captureRect();
    if (rect.isEmpty())
        return; // nothing to map clicks to
    if (!m_inputLog)
        m_inputLog = new InputLog(this);
    m_inputNamed = prefs->nameClicks();
    m_inputVideo = rect.size();
    m_inputLog->start(startEpochMs > 0 ? startEpochMs : QDateTime::currentMSecsSinceEpoch(), rect, rect.size(), m_inputNamed);
    if (!m_inputLog->running()) {
        qWarning("ReelBrief could not start logging clicks");
        m_inputVideo = {};
        m_inputNamed = false;
    }
}

void Controller::endCapture()
{
    m_ticker.stop();
    m_micPoll.stop();
    if (m_pill)
        m_pill->hide();
    setFlagHotkey(false);
    if (m_inputLog && m_inputLog->running()) {
        m_inputLog->stop();
        m_inputEvents = m_inputLog->events();
    }
}

void Controller::stop()
{
    if (recording())
        sounds::play(sounds::Cue::RecStop);
    endCapture();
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

void Controller::setLastSession(const QString &session)
{
    if (session == m_lastSession)
        return;
    m_lastSession = session;
    emit lastSessionChanged();
    emit latestChanged();
}

// What the panel's latest row is about: the newest brief or the newest Video-only recording.
void Controller::setLatest(bool brief)
{
    m_latestIsVideo = !brief;
    emit latestChanged();
}

QString Controller::latestKind() const
{
    if (m_latestIsVideo && !m_lastVideo.isEmpty())
        return u"video"_s;
    return m_lastSession.isEmpty() ? QString() : u"brief"_s;
}

QString Controller::latestName() const
{
    if (latestKind() == u"video")
        return QFileInfo(m_lastVideo).fileName();
    if (m_lastSession.isEmpty())
        return {};
    QDir project(m_lastSession); // <project>/feedback/<session>
    if (project.cdUp() && project.cdUp() && !project.dirName().isEmpty())
        return project.dirName();
    return QFileInfo(m_lastSession).fileName();
}

void Controller::finishRecording()
{
    m_recorder->releaseRecording(); // nothing here uses the recording's name any more
    setFlagHotkey(false);
    setPhase(Phase::Idle);
    if (m_quitWhenIdle)
        QGuiApplication::quit();
}

void Controller::onFinished(const RecordingResult &result)
{
    // A recorder that ends on its own (a phone that was unplugged) did not wait for Stop: wind the capture up here.
    if (locked()) {
        endCapture();
        setPhase(Phase::Saving);
    }
    if (m_phase != Phase::Saving)
        return;
    if (!result.filePath.isEmpty() && (result.ok || QFileInfo::exists(result.filePath)))
        setLastRecording(result.filePath);
    // ok with an error is a recording that was kept but needs a word ("The phone was disconnected. ...").
    // The recording is kept in any case; a microphone that went away in the middle is told with it.
    QString text = result.error;
    NoticeAction action = isMicrophoneAccessMessage(text) ? NoticeAction::Microphone : NoticeAction::None;
    if (m_micLostAt >= 0 && result.ok) {
        text = (text + u" "_s + microphoneLostNote()).trimmed();
        action = NoticeAction::Microphone;
    }
    if (!result.error.isEmpty() && !result.ok)
        reportProblem(result.error);
    else
        setNotice(text, false, action);
    m_resultNotice = result.ok ? text : QString();
    m_resultAction = result.ok ? action : NoticeAction::None;
    // Only a recording that finished cleanly goes on. After a failed remux the audio tracks carry no titles,
    // and without them nobody can tell which one is the microphone, so nothing is made from it.
    if (!result.ok || result.filePath.isEmpty()) {
        finishRecording();
        return;
    }
    if (m_recordedMode == kModeVideo) {
        if (!saveVideo(result))
            finishRecording();
        return;
    }
    startBrief(result);
}

// Video mode: the recording moves to the videos folder under its Mac name. A phone's microphone recording is put
// into the video first. Returns true while ffmpeg is doing that (finishRecording() follows by itself).
bool Controller::saveVideo(const RecordingResult &result)
{
    const QString &recording = result.filePath;
    const bool haveMic = !result.audioPath.isEmpty() && QFileInfo::exists(result.audioPath);
    const QString mic = haveMic ? result.audioPath : QString();
    const QString folder = videosFolder();
    if (!QDir().mkpath(folder)) {
        setNotice(u"ReelBrief couldn't create the folder %1. Your video is at %2. %3"_s
                      .arg(native(folder), native(recording), extraFilesSentence(mic, result.logPath)).trimmed(), true);
        return false;
    }
    if (haveMic) {
        const QString ffmpeg = tools::find(u"ffmpeg"_s);
        if (!ffmpeg.isEmpty()) {
            m_save.recording = recording;
            m_save.mic = mic;
            m_save.log = result.logPath;
            m_save.target = brief::uniqueFilePath(folder, brief::videoFileName(QDateTime::currentDateTime()));
            m_save.partial = m_save.target.chopped(4) + u".partial.mp4"_s; // the name ends in .mp4
            QFile::remove(m_save.partial);
            m_mux.start(ffmpeg, brief::phoneMuxArguments(recording, mic, m_save.partial));
            m_muxLimit.start();
            return true;
        }
    }
    moveVideo(recording, mic, result.logPath,
              haveMic ? u"ReelBrief can't find ffmpeg to add the microphone sound to the video."_s : QString());
    return false;
}

void Controller::onMuxFinished(int exitCode, QProcess::ExitStatus status)
{
    m_muxLimit.stop();
    if (m_phase != Phase::Saving || m_save.recording.isEmpty())
        return;
    const VideoSave save = std::exchange(m_save, {});
    const bool good = status == QProcess::NormalExit && exitCode == 0 && QFileInfo(save.partial).size() > 0
                      && QFile::rename(save.partial, save.target);
    if (good) {
        // The video has the sound now: the pieces are no longer needed.
        QFile::remove(save.recording);
        QFile::remove(save.mic);
        if (!save.log.isEmpty())
            QFile::remove(save.log);
        m_lastVideo = save.target;
        setLastRecording(save.target);
        setLatest(false);
    } else {
        QFile::remove(save.partial); // never leave a half-written file behind
        moveVideo(save.recording, save.mic, save.log, u"The microphone sound could not be added to the video."_s);
    }
    finishRecording();
}

// The video goes into the videos folder as it is. When its microphone recording could not be put into it
// (`noSoundReason`), that file is kept beside it. Whatever cannot be moved stays where it is, and the notice says so.
void Controller::moveVideo(const QString &recording, const QString &mic, const QString &log, const QString &noSoundReason)
{
    const QString folder = videosFolder();
    if (!QDir().mkpath(folder)) {
        setNotice(u"ReelBrief couldn't create the folder %1. Your video is at %2. %3"_s
                      .arg(native(folder), native(recording), extraFilesSentence(mic, log)).trimmed(), true);
        return;
    }
    const QString target = brief::uniqueFilePath(folder, brief::videoFileName(QDateTime::currentDateTime()));
    if (!QFile::rename(recording, target)) {
        setNotice(u"ReelBrief couldn't move your video into %1. It is still at %2. %3"_s
                      .arg(native(folder), native(recording), extraFilesSentence(mic, log)).trimmed(), true);
        return;
    }
    m_lastVideo = target;
    setLastRecording(target);
    setLatest(false);
    if (!log.isEmpty())
        QFile::remove(log);
    if (mic.isEmpty())
        return;
    const QString beside = brief::uniqueFilePath(folder, QFileInfo(target).completeBaseName() + u"-microphone.wav"_s);
    QString sentence = noSoundReason + u" The video has no sound; "_s;
    if (QFile::rename(mic, beside))
        sentence += u"the microphone recording is kept beside it as %1."_s.arg(QFileInfo(beside).fileName());
    else
        sentence += u"the microphone recording could not be moved and is still at %1."_s.arg(native(mic));
    setNotice(sentence.trimmed(), true);
}

QJsonArray Controller::inputEventsJson(const RecordingResult &result) const
{
    QList<InputEvent> events = m_inputEvents;
    const QSize video(result.videoWidth, result.videoHeight);
    // The clicks were mapped to the capture rectangle; when the finished video is another size, scale them.
    if (video.isValid() && m_inputVideo.isValid() && video != m_inputVideo) {
        const double sx = double(video.width()) / m_inputVideo.width();
        const double sy = double(video.height()) / m_inputVideo.height();
        for (InputEvent &event : events) {
            if (event.kind != u"click")
                continue;
            event.x = qBound(0, qRound(event.x * sx), video.width() - 1);
            event.y = qBound(0, qRound(event.y * sy), video.height() - 1);
        }
    }
    return inputlog::toJsonArray(events);
}

// Brief modes: reelbrief-cli makes the notes in the background. The recording is never deleted before that
// succeeded; whatever goes wrong, it stays where it is and the notice says where.
void Controller::startBrief(const RecordingResult &result)
{
    const QString &video = result.filePath;
    const QString where = native(video);
    const QString audio = !result.audioPath.isEmpty() && QFileInfo::exists(result.audioPath) ? result.audioPath : QString();
    const QString log = !result.logPath.isEmpty() && QFileInfo::exists(result.logPath) ? result.logPath : QString();
    const auto fail = [&](const QString &why) {
        setNotice((why + u" Your video is at %1. %2"_s.arg(where, extraFilesSentence(audio, log))).trimmed(), true);
        finishRecording();
    };
    if (!QFileInfo::exists(video)) {
        setNotice(u"ReelBrief couldn't find the recording at %1, so no notes were made."_s.arg(where), true);
        finishRecording();
        return;
    }
    const QString cli = brief::findCli(QCoreApplication::applicationDirPath());
    if (cli.isEmpty())
        return fail(u"ReelBrief can't make notes because its notes tool (reelbrief-cli) is missing."_s);
    const QString folder = saveFolder();
    if (!QDir().mkpath(folder))
        return fail(u"ReelBrief couldn't create the folder %1 for your notes."_s.arg(native(folder)));
    const QFileInfo info(video);
    const QString events = info.dir().filePath(info.completeBaseName() + u".events.json"_s);
    QFile file(events);
    const int videoWidth = result.videoWidth > 0 ? result.videoWidth : m_inputVideo.width();
    const int videoHeight = result.videoHeight > 0 ? result.videoHeight : m_inputVideo.height();
    if (!file.open(QIODevice::WriteOnly | QIODevice::Truncate)
        || file.write(brief::eventsJson(m_flagLog, videoWidth, videoHeight, inputEventsJson(result), m_inputNamed)) < 0
        || !file.flush())
        return fail(u"ReelBrief couldn't save your flags next to the recording."_s);
    file.close();

    const Prefs *prefs = Prefs::instance();
    brief::Job job;
    job.cli = cli;
    job.video = video;
    job.projectDir = folder;
    job.eventsFile = events;
    job.startEpochMs = result.startEpochMs > 0 ? result.startEpochMs : m_startEpochMs;
    job.keepVideo = m_recordedMode == kModeBriefAndVideo;
    job.audio = audio;
    job.logs = log;
    job.logFormat = log.isEmpty() ? QString() : result.logFormat;
    job.sourceLabel = result.sourceLabel.isEmpty() ? u"Desktop"_s : result.sourceLabel;
    job.language = prefs->speechLanguage();
    job.sensitivity = prefs->sensitivity();
    job.noSubtitles = !prefs->saveSubtitles();

    // The CLI answers with a receipt in a folder of its own, fresh for this run. What it prints is not looked at.
    auto receiptDir = std::make_shared<QTemporaryDir>();
    if (!receiptDir->isValid())
        return fail(u"ReelBrief couldn't make a private folder for its notes tool."_s);
    job.receiptFile = receiptDir->filePath(u"receipt.json"_s);

    m_job = {};
    m_job.video = video;
    m_job.events = events;
    m_job.audio = audio;
    m_job.log = log;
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

void Controller::keepRecording(const QString &what, bool problem)
{
    const BriefJob job = std::exchange(m_job, {});
    const QString where = native(job.video);
    const QString extras = extraFilesSentence(job.audio, job.log);
    // reelbrief-cli never moves or deletes the recording, so it should be there; the notice says so only if it is.
    if (QFileInfo::exists(job.video)) {
        setNotice((u"%1 Your video is at %2. %3"_s.arg(what, where, extras)).trimmed(), problem);
        setLastRecording(job.video);
    } else {
        setNotice((u"%1 ReelBrief can't find your video at %2 any more. %3"_s.arg(what, where, extras)).trimmed(), problem);
    }
    finishRecording();
}

void Controller::onBriefFinished(bool ok)
{
    if (m_phase != Phase::Processing)
        return;
    setNotice(m_resultNotice, false, m_resultAction); // "still being created" from a toggle meanwhile is no longer true; a word about the recording stays
    if (m_brief->wasCancelled() || m_job.cancelled())
        return keepRecording(u"Making your notes was stopped."_s, false);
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
    check.separateAudio = !m_job.audio.isEmpty(); // the kept video is then the CLI's combined .mov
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
        return keepRecording(u"Making your notes was stopped."_s, false);
    if (!verdict.complete)
        qWarning().noquote() << "reelbrief-cli:" << verdict.why;
    if (!verdict.notes)
        return keepRecording(u"ReelBrief couldn't make your notes."_s);
    const BriefJob job = std::exchange(m_job, {});
    const QString where = native(job.video);
    m_aiPrompt = verdict.receipt.prompt;
    m_settings.setValue(u"lastPrompt"_s, m_aiPrompt);
    m_settings.setValue(u"lastPromptReport"_s, verdict.receipt.report);
    setLastRecording(verdict.receipt.report);
    setLastSession(verdict.receipt.session);
    setLatest(true);
    // Brief + Video: the recording goes only once the copy kept with the notes is confirmed to be a complete,
    // identical (a phone's: combined) other file. On any doubt everything stays, and the notice names it.
    if (!verdict.complete) {
        const QString extras = extraFilesSentence(job.audio, job.log);
        setNotice((QFileInfo::exists(job.video)
                       ? u"Your notes are ready, but ReelBrief couldn't confirm that the video was kept with them. It is still at %1. %2"_s.arg(where, extras)
                       : u"Your notes are ready, but ReelBrief couldn't find the video that should be kept with them."_s).trimmed(), true);
        finishRecording();
        return;
    }
    // The notes exist, so the recording is no longer needed. Its name is still claimed by the recorder, so what
    // is removed here is this recording's own file, its flags and a phone's microphone and log files.
    QFile::remove(job.events);
    QFile::remove(job.video);
    if (!job.audio.isEmpty())
        QFile::remove(job.audio);
    if (!job.log.isEmpty())
        QFile::remove(job.log);
    finishRecording();
    if (m_quitWhenIdle)
        return;

    // "Brief Ready", worded like the Mac's notification; its own sound follows a moment after the message.
    const brief::SessionStats stats = brief::sessionStats(verdict.receipt.session);
    const QString project = QFileInfo(job.projectDir).fileName();
    const QString projectName = project.isEmpty() ? native(job.projectDir) : project;
    const QString body = stats.valid
        ? u"%1 note%2%3 and %4 screenshots saved in %5."_s.arg(stats.notes).arg(stats.notes == 1 ? u""_s : u"s"_s)
              .arg(stats.flagged > 0 ? u" (%1 flagged)"_s.arg(stats.flagged) : QString()).arg(stats.images).arg(projectName)
        : u"Your notes and screenshots are saved in %1."_s.arg(projectName);
    emit briefReady(u"Brief Ready"_s, body);
    QTimer::singleShot(1000, this, [] { sounds::play(sounds::Cue::BriefReady); });
    if (Prefs::instance()->reviewAfterRecording())
        showReview(verdict.receipt.session);
}

void Controller::onFailed(const QString &message)
{
    endCapture();
    // The microphone could not be opened: when Windows says it is not allowed, that is the reason (whatever the
    // recorder's own words were), and the panel has the buttons for it.
    if (m_recordedMic && message.contains(u"microphone"_s, Qt::CaseInsensitive) && MicrophoneGate::instance()->applies()
        && readMicrophone() != setupcheck::MicAccess::Allowed) {
        updateMicrophoneState();
        reportMicrophoneProblem(m_micAccess, true);
    } else {
        reportProblem(message);
    }
    finishRecording();
}

void Controller::preview(bool recording, int seconds, int flags, bool keysLit)
{
    m_ticker.stop();
    m_pulseTimer.stop();
    m_keysTimer.stop();
    if (recording && !locked()) {
        const Source *source = effectiveSource();
        m_recordedSource = source ? *source : Source{};
        m_recordedLabel = computeSourceLabel();
        m_recordedMode = m_mode;
    }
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
    // Flags belong to the notes: a Video-only recording has none (the Mac's flagMoment ignores them too).
    if (!recording() || m_recordedMode == kModeVideo)
        return;
    ++m_flags;
    m_flagLog.append({(m_clock.isValid() ? m_clock.elapsed() / 1000.0 : 0.0) + m_startOffsetSec, viaKeys});
    m_flagPulse = true;
    m_pulseTimer.start();
    sounds::play(sounds::Cue::Flag);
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

bool Controller::panelIsWindow() const
{
    return m_platform->panelFramed();
}

bool Controller::panelShowing() const
{
    return m_panel && m_panel->isVisible() && m_panel->visibility() != QWindow::Minimized;
}

void Controller::showPanel()
{
    QQuickWindow *panel = panelWindow();
    if (!panelIsWindow()) {
        panel->show();
        panel->requestActivate();
        return;
    }
    // An ordinary window: where the user left it (or bottom-right above the tray the first time), kept on screen;
    // a minimized one comes back; whatever side window is open follows it.
    if (!panel->isVisible())
        placePanel(panel);
    if (panel->visibility() == QWindow::Minimized)
        panel->showNormal();
    else
        panel->show();
    redockSideWindows();
    panel->raise();
    panel->requestActivate();
}

void Controller::hidePanel()
{
    if (!m_panel)
        return;
    if (panelIsWindow()) { // where it was is where it opens next time
        m_panelSaveTimer.stop();
        savePanelPosition();
    }
    m_panel->hide();
}

void Controller::togglePanel()
{
    // An ordinary window that is minimized (or hidden) comes forward; one that is up goes to the tray.
    panelShowing() ? hidePanel() : showPanel();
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

// ---- Windows --------------------------------------------------------------------------------------------------

QQuickWindow *Controller::showWindow(QPointer<QQuickWindow> &slot, const QString &type)
{
    if (!slot)
        slot = createWindow(type);
    connect(slot.data(), &QWindow::widthChanged, this, &Controller::onSideWindowResized, Qt::UniqueConnection);
    connect(slot.data(), &QWindow::heightChanged, this, &Controller::onSideWindowResized, Qt::UniqueConnection);
    // One side window at a time, like the Mac's.
    for (QQuickWindow *other : sideWindows())
        if (other != slot.data() && other->isVisible())
            other->hide();
    if (panelIsWindow()) {
        if (!panelShowing())
            showPanel(); // opened from the tray or a shortcut: the panel comes first, the window docks beside it
        dockSideWindow(slot);
    } else {
        hidePanel(); // the popup closes when it loses focus anyway; this is the same without the flicker
    }
    slot->show();
    slot->raise();
    slot->requestActivate();
    return slot;
}

QList<QQuickWindow *> Controller::sideWindows() const
{
    QList<QQuickWindow *> windows;
    for (const QPointer<QQuickWindow> &window : {m_settingsWindow, m_setupWindow, m_reviewWindow, m_promptWindow})
        if (window)
            windows.append(window.data());
    return windows;
}

// Directly left of the panel with the top edges level, like the Mac's side panel. No room on the left: right of it. No
// room on either side: over the panel, top-left corner on top-left corner. Always inside the screen the panel is on.
// (Goes by m_panelFrame: the window's own geometry only follows a move once the platform has reported it.)
void Controller::dockSideWindow(QQuickWindow *window)
{
    if (!window || !panelIsWindow() || !panelShowing() || !m_panelPlaced)
        return;
    const QRect panel = m_panelFrame;
    QScreen *screen = QGuiApplication::screenAt(panel.center());
    if (!screen)
        screen = m_panel->screen();
    if (!screen)
        return;
    window->create(); // the frame (title bar, borders) is only known once the native window exists
    const QRect area = screen->availableGeometry();
    const QSize size = frameSizeOf(window);
    int x = panel.left() - kDockGap - size.width();
    if (x < area.left()) {
        x = panel.right() + 1 + kDockGap;
        if (x + size.width() > area.right() + 1)
            x = panel.left();
    }
    window->setFramePosition(clampedInto(area, QPoint(x, panel.top()), size));
}

void Controller::redockSideWindows()
{
    for (QQuickWindow *window : sideWindows())
        if (window->isVisible())
            dockSideWindow(window);
}

void Controller::onSideWindowResized()
{
    if (auto *window = qobject_cast<QQuickWindow *>(sender()); window && window->isVisible())
        dockSideWindow(window);
}

// The panel opens where the user left it, or in the bottom-right corner of the main screen's usable area (above the
// taskbar and the tray) the first time; never off screen, also when the screens changed since.
void Controller::placePanel(QQuickWindow *panel)
{
    panel->create();
    const QSize size = frameSizeOf(panel);
    QPoint at;
    QScreen *screen = nullptr;
    if (m_settings.contains(u"panelX"_s) && m_settings.contains(u"panelY"_s)) {
        at = QPoint(m_settings.value(u"panelX"_s).toInt(), m_settings.value(u"panelY"_s).toInt());
        screen = QGuiApplication::screenAt(at + QPoint(size.width() / 2, 12)); // the middle of the title bar
    }
    if (!screen) {
        screen = QGuiApplication::primaryScreen();
        if (!screen)
            return;
        const QRect area = screen->availableGeometry();
        at = QPoint(area.right() + 1 - size.width() - kPanelMargin, area.bottom() + 1 - size.height() - kPanelMargin);
    }
    m_panelPlaced = true;
    m_panelFrame = QRect(clampedInto(screen->availableGeometry(), at, size), size);
    panel->setFramePosition(m_panelFrame.topLeft());
}

// The panel grew (a warning row appeared) or a screen went away: still all on the screen.
void Controller::keepPanelOnScreen()
{
    if (!panelIsWindow() || !panelShowing())
        return;
    const QRect frame = m_panel->frameGeometry(); // the platform just reported it (the height changed)
    QScreen *screen = m_panel->screen();
    if (!screen || frame.x() < kParkedWindow || frame.y() < kParkedWindow)
        return;
    const QPoint at = clampedInto(screen->availableGeometry(), frame.topLeft(), frame.size());
    m_panelFrame = QRect(at, frame.size());
    if (at != frame.topLeft())
        m_panel->setFramePosition(at);
}

void Controller::savePanelPosition()
{
    if (!m_panel || !m_panelPlaced || m_panel->visibility() == QWindow::Minimized)
        return;
    m_settings.setValue(u"panelX"_s, m_panelFrame.x());
    m_settings.setValue(u"panelY"_s, m_panelFrame.y());
}

// The panel was moved: the side window follows, and the place is remembered once the move has settled.
void Controller::onPanelMoved()
{
    if (!panelShowing())
        return;
    const QRect frame = m_panel->frameGeometry(); // the platform just reported it
    if (frame.x() < kParkedWindow || frame.y() < kParkedWindow)
        return; // minimized: Windows parks the window out of sight
    m_panelFrame = frame;
    redockSideWindows();
    m_panelSaveTimer.start();
}

void Controller::showSettings()
{
    showWindow(m_settingsWindow, u"SettingsWindow"_s);
}

void Controller::showSetup()
{
    showWindow(m_setupWindow, u"SetupWindow"_s);
}

void Controller::setupIfEngineMissing()
{
    Prefs *prefs = Prefs::instance();
    if (prefs->hasCompletedOnboarding())
        return;
    ensureEngine();
    const int id = qmlTypeId("ReelBrief", 1, 0, "SetupCheck");
    const QJSValue instance = id < 0 ? QJSValue() : m_engine->singletonInstance<QJSValue>(id);
    auto *check = qobject_cast<SetupCheck *>(instance.toQObject());
    if (!check)
        return;
    // refresh() emits changed() when it starts (checking) and when it ends; only the ending one decides.
    auto *conn = new QMetaObject::Connection;
    *conn = connect(check, &SetupCheck::changed, this, [this, check, prefs, conn]() {
        if (check->checking())
            return;
        QObject::disconnect(*conn);
        delete conn;
        if (check->ready() && check->error().isEmpty())
            prefs->setHasCompletedOnboarding(true);
        else
            showSetup();
    });
    check->refresh();
}

void Controller::showReview(const QString &sessionDir)
{
    if (sessionDir.isEmpty())
        return;
    if (!m_reviewWindow)
        m_reviewWindow = createWindow(u"ReviewWindow"_s);
    m_reviewWindow->setProperty("sessionDir", sessionDir);
    showWindow(m_reviewWindow, u"ReviewWindow"_s);
}

// The review window saved: its FEEDBACK.md and prompt are now the latest, like a brief that just finished.
void Controller::briefReviewed(const QString &reportPath, const QString &prompt)
{
    m_aiPrompt = prompt;
    m_settings.setValue(u"lastPrompt"_s, prompt);
    m_settings.setValue(u"lastPromptReport"_s, reportPath);
    setLastRecording(reportPath);
    setLastSession(QFileInfo(reportPath).absolutePath());
    setLatest(true);
}

void Controller::openNotes()
{
    const QString report = m_lastSession.isEmpty() ? QString() : m_lastSession + u"/FEEDBACK.md"_s;
    if (report.isEmpty() || !QFileInfo::exists(report)) {
        setNotice(report.isEmpty() ? u"There are no notes yet."_s
                                   : u"ReelBrief can't find your notes at %1 any more."_s.arg(native(report)), true);
        return;
    }
    QDesktopServices::openUrl(QUrl::fromLocalFile(report));
}

void Controller::showInFolder()
{
    const bool video = latestKind() == u"video";
    const QString path = video ? m_lastVideo : (m_lastSession.isEmpty() ? QString() : m_lastSession + u"/FEEDBACK.md"_s);
    if (path.isEmpty() || !QFileInfo::exists(path)) {
        setNotice(path.isEmpty() ? u"There is nothing to show yet."_s
                                 : u"ReelBrief can't find %1 any more."_s.arg(native(path)), true);
        return;
    }
    revealInFolder(path);
}

void Controller::reviewLatest()
{
    showReview(m_lastSession);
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
        if (panelIsWindow()) {
            m_panelSaveTimer.setSingleShot(true);
            m_panelSaveTimer.setInterval(500);
            connect(&m_panelSaveTimer, &QTimer::timeout, this, &Controller::savePanelPosition);
            connect(m_panel, &QWindow::xChanged, this, &Controller::onPanelMoved);
            connect(m_panel, &QWindow::yChanged, this, &Controller::onPanelMoved);
            connect(m_panel, &QWindow::heightChanged, this, &Controller::keepPanelOnScreen);
        }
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

// ---- Shortcuts ------------------------------------------------------------------------------------------------

void Controller::attachHotkeys(GlobalHotkeys *hotkeys)
{
    m_hotkeys = hotkeys;
    if (!hotkeys)
        return;
    connect(hotkeys, &GlobalHotkeys::toggleRequested, this, &Controller::toggle);
    connect(hotkeys, &GlobalHotkeys::flagRequested, this, &Controller::flag);
    connect(hotkeys, &GlobalHotkeys::problemChanged, this, &Controller::onHotkeyProblemChanged);
    onHotkeyProblemChanged();
}

QString Controller::hotkeyProblem() const
{
    return m_hotkeys ? m_hotkeys->problem() : QString();
}

void Controller::onHotkeyProblemChanged()
{
    emit hotkeyProblemChanged();
    // Said once as a notice (the panel and the settings keep saying it): a taken key stays taken at every recording.
    const QString problem = hotkeyProblem();
    if (!problem.isEmpty() && problem != m_shownHotkeyProblem) {
        m_shownHotkeyProblem = problem;
        setNotice(problem);
    }
}

void Controller::setFlagHotkey(bool on)
{
    if (m_hotkeys)
        m_hotkeys->setFlagEnabled(on);
}

// ---- "Screen or Device" ----------------------------------------------------------------------------------------

QList<Controller::Source> Controller::buildSources() const
{
    QList<Source> list;
#ifdef Q_OS_WIN
    // One row per screen, the main one first. Named by its role and not its hardware; its size is in its own pixels.
    QScreen *primary = QGuiApplication::primaryScreen();
    QList<QScreen *> screens = QGuiApplication::screens();
    if (primary && screens.removeOne(primary))
        screens.prepend(primary);
    QList<bool> internal;
    for (const QScreen *screen : std::as_const(screens))
        internal.append(isInternalDisplay(screenDeviceName(screen)));
    const int internalCount = int(internal.count(true));
    const int externalCount = int(screens.size()) - internalCount;
    int externalIndex = 0;
    for (int i = 0; i < screens.size(); ++i) {
        const QScreen *screen = screens.at(i);
        Source s;
        s.screenName = screenDeviceName(screen);
        s.id = u"screen:"_s + screen->name();
        if (!internal.at(i))
            ++externalIndex;
        s.title = screenRole(internal.at(i), internalCount > 0, i, externalCount, externalIndex);
        const QSize pixels = screenPixels(screen);
        s.detail = u"%1\u00d7%2"_s.arg(pixels.width()).arg(pixels.height());
        if (screen == primary)
            s.detail += u" \u00b7 main"_s;
        list.append(s);
    }
#endif
    if (list.isEmpty()) {
        // The system picks (the Linux portal's share picker): one row, no screen name to hand over.
        Source s;
        s.id = u"screen:"_s;
        s.title = u"Screen"_s;
        list.append(s);
    }
    for (const AndroidDevice &device : m_phones) {
        Source s;
        s.id = u"phone:"_s + device.serial;
        s.device = device;
        s.phone = true;
        s.ready = device.ready();
        s.title = device.label();
        s.hint = s.ready ? QString() : u"Allow USB debugging on the phone"_s;
        list.append(s);
    }
    return list;
}

const Controller::Source *Controller::effectiveSource() const
{
    if (locked())
        return &m_recordedSource; // frozen: what is being recorded, whatever the list says now
    for (const Source &s : m_sources)
        if (s.id == m_sourceId && s.ready)
            return &s;
    return m_sources.isEmpty() ? nullptr : &m_sources.first();
}

QString Controller::selectedSource() const
{
    const Source *s = effectiveSource();
    return s ? s->id : QString();
}

bool Controller::phoneSelected() const
{
    const Source *s = effectiveSource();
    return s && s->phone;
}

QVariantList Controller::sources() const
{
    QVariantList list;
    for (const Source &s : m_sources) {
        list.append(QVariantMap{
            {u"id"_s, s.id},
            {u"kind"_s, s.phone ? u"phone"_s : u"screen"_s},
            {u"title"_s, s.title},
            {u"ready"_s, s.ready},
            {u"hint"_s, s.hint},
            {u"detail"_s, s.detail},
        });
    }
    return list;
}

QString Controller::phoneHint() const
{
    if (!m_phones.isEmpty())
        return {};
    return m_phoneMissing.isEmpty() ? u"Connect an Android phone with USB debugging on."_s : m_phoneMissing;
}

QString Controller::computeSourceLabel() const
{
    const Source *s = effectiveSource();
    if (s && s->phone)
        return s->device.model.isEmpty() ? s->device.serial : s->device.model;
    const Prefs *prefs = Prefs::instance();
    if (!prefs->onlyAppId().isEmpty() && !prefs->onlyAppName().isEmpty())
        return prefs->onlyAppName();
    return u"Desktop"_s;
}

QString Controller::sourceLabel() const
{
    return locked() ? m_recordedLabel : computeSourceLabel();
}

void Controller::rebuildSources()
{
    m_sources = buildSources();
    if (!locked()) {
        // A chosen phone that went away (or is not ready any more) means the main screen again, like the Mac.
        bool found = m_sourceId.isEmpty();
        for (const Source &s : std::as_const(m_sources))
            found = found || (s.id == m_sourceId && s.ready);
        if (!found)
            m_sourceId.clear();
    }
    emit sourcesChanged();
    emit sourceLabelChanged();
}

void Controller::selectSource(const QString &id)
{
    if (locked())
        return;
    for (const Source &s : std::as_const(m_sources)) {
        if (s.id == id && s.ready) {
            m_sourceId = id;
            emit sourcesChanged();
            emit sourceLabelChanged();
            return;
        }
    }
}

void Controller::setScanning(bool scanning)
{
    if (scanning == m_scanning)
        return;
    m_scanning = scanning;
    emit scanningChanged();
}

void Controller::refreshSources()
{
    rebuildSources(); // the screens may have changed
    // Tests and screenshots run with the fake recorder: they never look for phones (previewSources fills the list).
    if (qEnvironmentVariableIsSet("REELBRIEF_FAKE_RECORDER"))
        return;
    if (!m_scanner) {
        m_scanner = new AndroidDeviceScanner(this);
        connect(m_scanner, &AndroidDeviceScanner::devicesChanged, this, [this](const QList<AndroidDevice> &devices) {
            m_phones = devices;
            if (!devices.isEmpty() || !m_scanner->adbProgram().isEmpty())
                m_phoneMissing.clear();
            rebuildSources();
        });
        connect(m_scanner, &AndroidDeviceScanner::scanningChanged, this, &Controller::setScanning);
        connect(m_scanner, &AndroidDeviceScanner::missingTool, this, [this](const QString &sentence) {
            m_phoneMissing = sentence;
            emit sourcesChanged();
        });
    }
    m_scanner->refresh();
}

void Controller::previewSources(const QList<AndroidDevice> &phones)
{
    m_phones = phones;
    rebuildSources();
}

// The recorder of the chosen source: this computer's screen, or the phone (made when first needed).
Recorder *Controller::recorderForSelection()
{
    const Source *source = effectiveSource();
    if (!source || !source->phone)
        return m_desktop;
    if (!m_phone) {
        m_phone = new AndroidRecorder(source->device, this);
        connectRecorder(m_phone);
    } else {
        m_phone->setDevice(source->device);
    }
    return m_phone;
}
