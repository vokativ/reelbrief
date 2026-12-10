#include "androidrecorder.h"

#include "tools.h"

#include <QCollator>
#include <QDebug>
#include <QDateTime>
#include <QDir>
#include <QFile>
#include <QFileInfo>
#include <QProcessEnvironment>
#include <QRegularExpression>
#include <QStandardPaths>

#include <algorithm>

#ifdef Q_OS_WIN
#ifndef WIN32_LEAN_AND_MEAN
#define WIN32_LEAN_AND_MEAN
#endif
#ifndef NOMINMAX
#define NOMINMAX
#endif
#include <windows.h>

#include <appmodel.h>

#include <cstdio>
#include <string>
#else
#include <csignal>
#include <sys/types.h>
#endif

using namespace Qt::StringLiterals;

namespace {
constexpr int kMaxOutputBytes = 8192;
constexpr int kStartLimitTicks = 300;  // x100 ms: scrcpy pushes its server to the phone first, which can take a while
constexpr int kStopLimitMs = 6000;     // scrcpy gets this long to finish the file before it is killed
constexpr int kProbeLimitMs = 4000;

void appendCapped(QByteArray &buffer, const QByteArray &more)
{
    buffer += more;
    if (buffer.size() > kMaxOutputBytes)
        buffer.remove(0, buffer.size() - kMaxOutputBytes);
}

QString dataDir()
{
    return QStandardPaths::writableLocation(QStandardPaths::AppLocalDataLocation);
}

#ifdef Q_OS_WIN
// The winget package folder of scrcpy: %LOCALAPPDATA%/Microsoft/WinGet/Packages/Genymobile.scrcpy_*/scrcpy-win64-*/
// (the newest build when several are installed). winget's Links\scrcpy.exe finds it too, but only when Links is on PATH.
QString wingetScrcpy()
{
    const QString local = qEnvironmentVariable("LOCALAPPDATA");
    if (local.isEmpty())
        return {};
    const QDir packages(QDir(local).filePath(u"Microsoft/WinGet/Packages"_s));
    QCollator collator;
    collator.setNumericMode(true);
    for (const QString &package : packages.entryList({u"Genymobile.scrcpy_*"_s}, QDir::Dirs | QDir::NoDotAndDotDot)) {
        const QDir base(packages.filePath(package));
        QStringList builds = base.entryList({u"scrcpy-win64-*"_s}, QDir::Dirs | QDir::NoDotAndDotDot);
        std::sort(builds.begin(), builds.end(), [&collator](const QString &a, const QString &b) { return collator.compare(a, b) > 0; });
        for (const QString &build : builds) {
            const QString hit = QStandardPaths::findExecutable(u"scrcpy"_s, {base.filePath(build)});
            if (!hit.isEmpty())
                return hit;
        }
    }
    return {};
}

// Ends a console program the way Ctrl+Break in its console would: scrcpy finishes the file on it. Windows has no
// way to signal another process directly, so this process joins the child's console for a moment (scrcpy is
// started with its own, hidden console and process group for this reason). It leaves that console again and goes
// back to the one it had (main.cpp attaches the terminal that started the app, so printed command replies keep
// working). Only Ctrl+Break, only to scrcpy's process group: a Ctrl+C to "everything on the console" would reach
// this process too (it is attached to that console for the moment) and, arriving after it detached again, end the app.
void interruptConsoleProcess(DWORD pid)
{
    DWORD scratch[1];
    const bool hadConsole = GetConsoleProcessList(scratch, 1) != 0;
    const auto onConsole = [hadConsole](DWORD id) {
        const HANDLE handle = GetStdHandle(id);
        return hadConsole && handle && handle != INVALID_HANDLE_VALUE && GetFileType(handle) == FILE_TYPE_CHAR;
    };
    const bool outOnConsole = onConsole(STD_OUTPUT_HANDLE);
    const bool errOnConsole = onConsole(STD_ERROR_HANDLE);

    FreeConsole();
    if (AttachConsole(pid)) {
        GenerateConsoleCtrlEvent(CTRL_BREAK_EVENT, pid);
        FreeConsole();
    }
    if (hadConsole && AttachConsole(ATTACH_PARENT_PROCESS)) {
        // Handles to the old console are dead; open the new one for the streams that were pointing at it.
        FILE *reopened = nullptr;
        if (outOnConsole)
            (void)freopen_s(&reopened, "CONOUT$", "w", stdout);
        if (errOnConsole)
            (void)freopen_s(&reopened, "CONOUT$", "w", stderr);
    }
}
#endif
} // namespace

// ---- helpers ----------------------------------------------------------------------------------------------------

QString AndroidDevice::label() const
{
    return u"Android \u00b7 %1"_s.arg(model.isEmpty() ? serial : model);
}

QList<AndroidDevice> parseAdbDevices(const QByteArray &adbDevicesL)
{
    // What follows the serial. "no permissions" (a Linux udev problem) is two words.
    static const QStringList kStates = {u"device"_s,     u"unauthorized"_s, u"offline"_s,   u"authorizing"_s, u"connecting"_s,
                                        u"recovery"_s,   u"sideload"_s,     u"bootloader"_s, u"rescue"_s};
    static const QRegularExpression kSpaces(u"\\s+"_s);

    QList<AndroidDevice> devices;
    for (const QString &raw : QString::fromUtf8(adbDevicesL).split(u'\n')) {
        const QString line = raw.trimmed(); // also drops the \r of Windows
        if (line.isEmpty() || line.startsWith(u'*') || line.startsWith(u"List of devices"))
            continue;
        const QStringList parts = line.split(kSpaces, Qt::SkipEmptyParts);
        if (parts.size() < 2)
            continue;
        AndroidDevice device;
        device.serial = parts.at(0);
        if (kStates.contains(parts.at(1)))
            device.state = parts.at(1);
        else if (parts.at(1) == u"no" && parts.size() > 2 && parts.at(2).startsWith(u"permissions"))
            device.state = u"no permissions"_s;
        else
            continue; // not a device line ("adb server version (41) doesn't match this client ...")
        for (int i = 2; i < parts.size(); ++i) {
            if (parts.at(i).startsWith(u"model:")) {
                device.model = parts.at(i).mid(6).replace(u'_', u' ');
                break;
            }
        }
        devices.append(device);
    }
    return devices;
}

QString findScrcpy()
{
    QString hit = tools::find(u"scrcpy"_s);
#ifdef Q_OS_WIN
    if (hit.isEmpty())
        hit = wingetScrcpy();
#endif
    return hit;
}

QString findAdb()
{
    if (const QString scrcpy = findScrcpy(); !scrcpy.isEmpty()) {
        // The adb that comes with scrcpy: the same version as the one scrcpy starts itself, so they share one adb server.
        QStringList dirs;
        if (const QString real = QFileInfo(scrcpy).canonicalFilePath(); !real.isEmpty())
            dirs << QFileInfo(real).absolutePath();
        dirs << QFileInfo(scrcpy).absolutePath();
        if (const QString beside = QStandardPaths::findExecutable(u"adb"_s, dirs); !beside.isEmpty())
            return beside;
    }
    return tools::find(u"adb"_s);
}

QString packagedDataDir(const QString &dataDir, const QString &localAppData, const QString &packageFamily)
{
    const QString local = QDir::cleanPath(localAppData);
    const QString dir = QDir::cleanPath(dataDir);
    if (packageFamily.isEmpty() || local.isEmpty() || !dir.startsWith(local + u'/', Qt::CaseInsensitive))
        return dataDir;
    return local + u"/Packages/"_s + packageFamily + u"/LocalCache/Local/"_s + dir.mid(local.size() + 1);
}

QString androidRecordingsDir()
{
    QString base = dataDir();
#ifdef Q_OS_WIN
    // The package family name exists only when the app runs from an MSIX package.
    UINT32 length = 0;
    if (GetCurrentPackageFamilyName(&length, nullptr) == ERROR_INSUFFICIENT_BUFFER && length > 1) {
        std::wstring family(length, L'\0');
        if (GetCurrentPackageFamilyName(&length, family.data()) == ERROR_SUCCESS) {
            base = packagedDataDir(base, QStandardPaths::writableLocation(QStandardPaths::GenericDataLocation),
                                   QString::fromWCharArray(family.c_str()));
        }
    }
#endif
    return base + u"/recordings"_s;
}

QString androidToolsMissingReason()
{
#ifdef Q_OS_WIN
    return u"Phone recording needs adb and scrcpy on this computer. Install scrcpy (it includes adb): winget install -e --id Genymobile.scrcpy"_s;
#else
    return u"Phone recording needs adb and scrcpy on this computer. Install scrcpy and adb from your package manager."_s;
#endif
}

QStringList scrcpyArguments(const QString &serial, const QString &mkvPath)
{
    // The phone's sound is not recorded (--no-audio); the voice is this computer's microphone. mkv: the file is
    // readable even when scrcpy does not get to finish it.
    return {u"-s"_s, serial, u"--no-window"_s, u"--no-audio"_s, u"--record=%1"_s.arg(mkvPath), u"--record-format=mkv"_s};
}

QStringList logcatArguments(const QString &serial)
{
    // epoch,usec: "1700000000.123456" in front of every line, what the engine aligns with the video.
    // -T 1: from now on, not the phone's whole buffer.
    return {u"-s"_s, serial, u"logcat"_s, u"-v"_s, u"epoch,usec"_s, u"-T"_s, u"1"_s};
}

QStringList androidRemuxArguments(const QString &mkv, const QString &mp4)
{
    // `-n`: never overwrite; the output is a name this recording owns.
    return {u"-n"_s, u"-hide_banner"_s, u"-loglevel"_s, u"error"_s, u"-i"_s, mkv, u"-map"_s, u"0"_s, u"-c"_s, u"copy"_s, mp4};
}

QString plainScrcpyError(const QByteArray &scrcpyOutput)
{
    const QString text = QString::fromLocal8Bit(scrcpyOutput);
    const QString lower = text.toLower();
    // scrcpy could not create the .mkv (it then also complains about the video stream it never got to save).
    if (lower.contains(u"failed to open output file"))
        return u"Recording couldn't save a file on this computer."_s;
    if (lower.contains(u"unauthorized"))
        return u"Allow USB debugging on the phone, then try again."_s;
    if (lower.contains(u"offline"))
        return u"The phone is offline. Unplug it, plug it in again and unlock it."_s;
    if (lower.contains(u"could not find any adb device") || lower.contains(u"no devices/emulators found")
        || (lower.contains(u"device") && lower.contains(u"not found")))
        return u"The phone isn't connected. Check the USB cable and unlock the phone."_s;
    if (lower.contains(u"unrecognized option") || lower.contains(u"unknown option") || lower.contains(u"could not parse arguments")) {
#ifdef Q_OS_WIN
        return u"This version of scrcpy is too old. Update it: winget upgrade Genymobile.scrcpy"_s;
#else
        return u"This version of scrcpy is too old. Update scrcpy from your package manager."_s;
#endif
    }

    // Else what scrcpy itself complained about: its first ERROR line (what comes after it is mostly the fallout:
    // "Recorder error", "Demuxer 'video': stream disabled due to connection error"), or the last line at all.
    const QStringList lines = text.split(u'\n', Qt::SkipEmptyParts);
    QString line;
    for (const QString &candidate : lines) {
        if (candidate.trimmed().startsWith(u"ERROR")) {
            line = candidate.trimmed();
            break;
        }
    }
    if (line.isEmpty() && !lines.isEmpty())
        line = lines.last().trimmed();
    if (line.startsWith(u"ERROR:"))
        line = line.mid(6).trimmed();
    if (line.isEmpty())
        return u"Couldn't start recording the phone."_s;
    if (line.size() > 200)
        line = line.left(200);
    if (!line.endsWith(u'.'))
        line += u'.';
    return u"Couldn't start recording the phone. scrcpy said: %1"_s.arg(line);
}

QSize parseVideoSize(const QByteArray &ffprobeCsv)
{
    const QList<QByteArray> lines = ffprobeCsv.trimmed().split('\n');
    if (lines.isEmpty())
        return {};
    const QList<QByteArray> parts = lines.first().trimmed().split(',');
    if (parts.size() < 2)
        return {};
    bool okWidth = false, okHeight = false;
    const int width = parts.at(0).trimmed().toInt(&okWidth);
    const int height = parts.at(1).trimmed().toInt(&okHeight);
    return okWidth && okHeight && width > 0 && height > 0 ? QSize(width, height) : QSize();
}

// ---- AndroidDeviceScanner ---------------------------------------------------------------------------------------

AndroidDeviceScanner::AndroidDeviceScanner(QObject *parent) : QObject(parent)
{
    m_process.setStandardInputFile(QProcess::nullDevice());
    m_process.setStandardErrorFile(QProcess::nullDevice());
    m_timeout.setSingleShot(true);
    // A hung adb (its server stuck) must not leave the phone list "scanning" for ever.
    connect(&m_timeout, &QTimer::timeout, this, [this] {
        if (m_process.state() != QProcess::NotRunning) {
            m_timedOut = true;
            m_process.kill();
        }
    });
    connect(&m_process, &QProcess::finished, this, [this](int code, QProcess::ExitStatus status) {
        m_timeout.stop();
        const bool good = !m_timedOut && status == QProcess::NormalExit && code == 0;
        publish(good ? parseAdbDevices(m_process.readAllStandardOutput()) : QList<AndroidDevice>());
        emit scanningChanged(false);
    });
    connect(&m_process, &QProcess::errorOccurred, this, [this](QProcess::ProcessError error) {
        if (error != QProcess::FailedToStart)
            return; // a crash or a kill ends in finished()
        m_timeout.stop();
        publish({});
        reportMissing();
        emit scanningChanged(false);
    });
}

AndroidDeviceScanner::~AndroidDeviceScanner()
{
    if (m_process.state() != QProcess::NotRunning) {
        m_process.kill();
        m_process.waitForFinished(1000);
    }
}

QString AndroidDeviceScanner::adbProgram()
{
    if (m_adb.isEmpty())
        m_adb = findAdb();
    return m_adb;
}

void AndroidDeviceScanner::refresh()
{
    if (scanning())
        return;
    m_adb = findAdb();
    if (m_adb.isEmpty()) {
        publish({});
        reportMissing();
        return;
    }
    m_reportedMissing = false;
    m_timedOut = false;
    emit scanningChanged(true);
    m_process.start(m_adb, {u"devices"_s, u"-l"_s});
    m_timeout.start(5000);
}

void AndroidDeviceScanner::publish(const QList<AndroidDevice> &devices)
{
    if (m_published && devices == m_devices)
        return;
    m_published = true;
    m_devices = devices;
    emit devicesChanged(devices);
}

void AndroidDeviceScanner::reportMissing()
{
    if (m_reportedMissing)
        return;
    m_reportedMissing = true;
    emit missingTool(androidToolsMissingReason());
}

// ---- AndroidRecorder --------------------------------------------------------------------------------------------

AndroidRecorder::AndroidRecorder(const AndroidDevice &device, QObject *parent) : Recorder(parent), m_device(device)
{
#ifdef Q_OS_WIN
    // scrcpy needs a console of its own for the stop signal (see interruptConsoleProcess): hidden, and in a new
    // process group so Ctrl+Break reaches it and nothing else.
    m_scrcpy.setCreateProcessArgumentsModifier([](QProcess::CreateProcessArguments *args) {
        args->flags |= CREATE_NEW_PROCESS_GROUP | CREATE_NO_WINDOW;
    });
#endif
    // scrcpy writes to one pipe for both streams (the recording itself goes to the file).
    m_scrcpy.setProcessChannelMode(QProcess::MergedChannels);
    m_scrcpy.setStandardInputFile(QProcess::nullDevice());
    connect(&m_scrcpy, &QProcess::readyReadStandardOutput, this, [this] { onScrcpyOutput(); });
    connect(&m_scrcpy, &QProcess::finished, this, [this] { onScrcpyFinished(); });
    connect(&m_scrcpy, &QProcess::errorOccurred, this, [this](QProcess::ProcessError error) {
        if (error == QProcess::FailedToStart && (m_state == State::Starting || m_state == State::Stopping))
            fail(androidToolsMissingReason());
    });

    // Not a pipe: adb writes the log straight into the file, nobody has to read it.
    m_logcat.setStandardInputFile(QProcess::nullDevice());
    m_logcat.setStandardErrorFile(QProcess::nullDevice());

    m_ffmpeg.setStandardOutputFile(QProcess::nullDevice());
    connect(&m_ffmpeg, &QProcess::readyReadStandardError, this, [this] { appendCapped(m_ffmpegErr, m_ffmpeg.readAllStandardError()); });
    connect(&m_ffmpeg, &QProcess::finished, this, [this](int code, QProcess::ExitStatus status) { onRemuxFinished(code, status); });
    connect(&m_ffmpeg, &QProcess::errorOccurred, this, [this](QProcess::ProcessError error) {
        if (error != QProcess::FailedToStart || m_state != State::Remuxing)
            return;
        RecordingResult result;
        result.error = recorder::kNeedsFfmpeg;
        result.filePath = m_mkv;
        finishWithSideFiles(result);
    });

    m_probe.setStandardInputFile(QProcess::nullDevice());
    m_probe.setStandardErrorFile(QProcess::nullDevice());
    connect(&m_probe, &QProcess::finished, this, [this] {
        if (m_state != State::Probing)
            return;
        m_limit.stop();
        const QSize size = parseVideoSize(m_probe.readAllStandardOutput());
        m_width = size.width();
        m_height = size.height();
        finishOk();
    });
    connect(&m_probe, &QProcess::errorOccurred, this, [this](QProcess::ProcessError error) {
        if (error != QProcess::FailedToStart || m_state != State::Probing)
            return;
        m_limit.stop();
        finishOk(); // no size: the picture's own size is used
    });

    // While starting, the video file appearing counts as the start too: a scrcpy that does not flush its log into
    // a pipe never prints "Recording started" in time.
    m_poll.setInterval(100);
    connect(&m_poll, &QTimer::timeout, this, &AndroidRecorder::pollForStart);

    m_limit.setSingleShot(true);
    connect(&m_limit, &QTimer::timeout, this, [this] {
        if (m_state == State::Stopping && m_scrcpy.state() != QProcess::NotRunning)
            m_scrcpy.kill();
        else if (m_state == State::Probing && m_probe.state() != QProcess::NotRunning)
            m_probe.kill();
    });

    connect(&m_mic, &MicRecorder::failed, this, [](const QString &message) {
        // The picture and the log go on; the voice up to here is kept.
        qWarning().noquote() << "microphone:" << message;
    });
}

AndroidRecorder::~AndroidRecorder()
{
    if (m_scrcpy.state() != QProcess::NotRunning) {
        // Quitting while recording: end the capture the clean way so the .mkv is complete.
        interruptScrcpy();
        if (!m_scrcpy.waitForFinished(5000)) {
            m_scrcpy.kill();
            m_scrcpy.waitForFinished(2000);
        }
    }
    m_mic.stop();
    if (m_logcat.state() != QProcess::NotRunning) {
        m_logcat.kill();
        m_logcat.waitForFinished(1000);
    }
    if (m_probe.state() != QProcess::NotRunning) {
        m_probe.kill();
        m_probe.waitForFinished(1000);
    }
    if (m_ffmpeg.state() != QProcess::NotRunning) {
        m_ffmpeg.kill();
        m_ffmpeg.waitForFinished(2000);
        QFile::remove(m_part); // never leave a half-written .mp4 behind
    }
    releaseStem();
}

void AndroidRecorder::setDevice(const AndroidDevice &device)
{
    if (m_state == State::Idle)
        m_device = device;
}

QString AndroidRecorder::unavailableReason() const
{
    if (findAdb().isEmpty() || findScrcpy().isEmpty())
        return androidToolsMissingReason();
    if (tools::find(u"ffmpeg"_s).isEmpty())
        return recorder::kNeedsFfmpeg;
    if (!m_device.ready())
        return u"Unlock the phone and allow USB debugging."_s;
    return {};
}

void AndroidRecorder::start(const RecordingOptions &options)
{
    if (m_state != State::Idle) {
        emit failed(u"Recording is already running."_s);
        return;
    }
    if (const QString reason = unavailableReason(); !reason.isEmpty()) {
        emit failed(reason);
        return;
    }
    const QString adb = findAdb();
    const QString scrcpy = findScrcpy();

    releaseStem(); // the caller forgot the last recording: its name is free now
    const QString dir = androidRecordingsDir();
    QDir().mkpath(dir);
    const QString stem = recorder::reserveRecordingStem(
        dir, u"reelbrief-phone-"_s + QDateTime::currentDateTime().toString(u"yyyyMMdd-HHmmss"_s));
    if (stem.isEmpty()) {
        emit failed(u"Recording couldn't save a file on this computer."_s);
        return;
    }
    m_stem = stem;
    m_mkv = stem + u".mkv"_s;
    m_part = stem + u".partial.mp4"_s;
    m_mp4 = stem + u".mp4"_s;
    m_log = stem + u".logcat.txt"_s;
    m_wav = stem + u".mic.wav"_s;
    m_microphone = options.microphone;
    m_startSeen = false;
    m_disconnected = false;
    m_startEpochMs = 0;
    m_width = m_height = 0;
    m_pollTicks = 0;
    m_scrcpyOut.clear();
    m_ffmpegErr.clear();

    // The microphone first: a refused one is known at once and costs nothing to undo. Its sound is held back
    // until the first video frame.
    if (m_microphone) {
        QString error;
        if (!m_mic.start(m_wav, &error, true)) {
            removeTemporaries();
            emit failed(error);
            return;
        }
    }

    // The log is a bonus: a logcat that does not start leaves the recording without one, nothing more.
    m_logcat.setProgram(adb);
    m_logcat.setArguments(logcatArguments(m_device.serial));
    m_logcat.setStandardOutputFile(m_log);
    m_logcat.start();

    QProcessEnvironment env = QProcessEnvironment::systemEnvironment();
    env.insert(u"ADB"_s, adb); // scrcpy uses the adb found here, the one that shares the server with the log
    m_scrcpy.setProcessEnvironment(env);
    m_scrcpy.setProgram(scrcpy);
    m_scrcpy.setArguments(scrcpyArguments(m_device.serial, m_mkv));

    m_state = State::Starting;
    m_scrcpy.start();
    m_poll.start();
}

void AndroidRecorder::onScrcpyOutput()
{
    appendCapped(m_scrcpyOut, m_scrcpy.readAllStandardOutput());
    if (!m_startSeen && m_scrcpyOut.contains("Recording started"))
        noteStart();
}

void AndroidRecorder::pollForStart()
{
    if (m_state != State::Starting) {
        m_poll.stop();
        return;
    }
    if (QFileInfo::exists(m_mkv)) {
        noteStart();
        return;
    }
    if (++m_pollTicks >= kStartLimitTicks)
        fail(plainScrcpyError(m_scrcpyOut) + u" Make sure the phone is unlocked and try again."_s);
}

// The first video packet is being written: this is the moment all the other timestamps are measured from.
void AndroidRecorder::noteStart()
{
    if (m_startSeen)
        return;
    m_startSeen = true;
    m_startEpochMs = QDateTime::currentMSecsSinceEpoch();
    m_mic.beginWriting();
    if (m_state == State::Starting) {
        m_poll.stop();
        m_state = State::Recording;
        emit started(m_startEpochMs);
    }
}

void AndroidRecorder::stop()
{
    if (m_state != State::Starting && m_state != State::Recording)
        return;
    m_state = State::Stopping; // also a recording that has not shown its first frame yet
    m_poll.stop();
    stopSideRecorders();
    m_limit.start(kStopLimitMs);
    interruptScrcpy();
}

void AndroidRecorder::interruptScrcpy()
{
    const qint64 pid = m_scrcpy.processId();
    if (pid <= 0)
        return;
#ifdef Q_OS_WIN
    interruptConsoleProcess(DWORD(pid));
#else
    // SIGINT is scrcpy's "finish the file".
    ::kill(pid_t(pid), SIGINT);
#endif
}

void AndroidRecorder::stopSideRecorders()
{
    m_mic.stop();
    if (m_logcat.state() != QProcess::NotRunning)
        m_logcat.kill(); // adb has no file to finish: what it wrote is in the log
}

void AndroidRecorder::onScrcpyFinished()
{
    m_poll.stop();
    switch (m_state) {
    case State::Starting:
        // What scrcpy printed is the only trace of why: keep it for whoever looks at the app's log.
        qWarning().noquote() << "scrcpy:" << QString::fromLocal8Bit(m_scrcpyOut).trimmed();
        fail(plainScrcpyError(m_scrcpyOut));
        break;
    case State::Recording:
        // Nobody asked for the end: the phone was unplugged (or locked away, or scrcpy died). What exists is kept.
        qWarning().noquote() << "scrcpy:" << QString::fromLocal8Bit(m_scrcpyOut.right(300)).trimmed();
        m_disconnected = true;
        m_state = State::Stopping;
        stopSideRecorders();
        afterScrcpyExit();
        break;
    case State::Stopping:
        m_limit.stop();
        afterScrcpyExit();
        break;
    default:
        break;
    }
}

void AndroidRecorder::afterScrcpyExit()
{
    if (m_logcat.state() != QProcess::NotRunning)
        m_logcat.waitForFinished(1000); // killed already: this only lets the file go
    // Stopped before the first frame: the file scrcpy had just created counts as footage, nothing at all does not.
    if (!m_startSeen && QFileInfo(m_mkv).size() > 0)
        m_startSeen = true;
    if (!m_startSeen) {
        removeTemporaries();
        finish({});
        return;
    }
    if (QFileInfo(m_mkv).size() <= 0) {
        RecordingResult result;
        result.error = u"Couldn't save the phone recording. Make sure the phone stayed unlocked and connected."_s;
        removeTemporaries();
        finish(result);
        return;
    }
    remux();
}

void AndroidRecorder::remux()
{
    const QString ffmpeg = tools::find(u"ffmpeg"_s);
    if (ffmpeg.isEmpty()) {
        RecordingResult result;
        result.error = recorder::kNeedsFfmpeg;
        result.filePath = m_mkv;
        finishWithSideFiles(result);
        return;
    }
    m_state = State::Remuxing;
    m_ffmpegErr.clear();
    QFile::remove(m_part);
    m_ffmpeg.start(ffmpeg, androidRemuxArguments(m_mkv, m_part));
}

void AndroidRecorder::onRemuxFinished(int code, QProcess::ExitStatus status)
{
    if (m_state != State::Remuxing)
        return;
    // The .mp4 appears only now, complete. The rename never replaces a file that is already there.
    if (status == QProcess::NormalExit && code == 0 && QFileInfo(m_part).size() > 0 && QFile::rename(m_part, m_mp4)) {
        QFile::remove(m_mkv);
        probeSize();
        return;
    }
    qWarning().noquote() << "ffmpeg:" << QString::fromLocal8Bit(m_ffmpegErr).trimmed();
    QFile::remove(m_part);
    RecordingResult result;
    result.error = u"The phone recording was made but could not be finished. The raw file is kept. It is at %1."_s.arg(
        QDir::toNativeSeparators(m_mkv));
    result.filePath = m_mkv;
    finishWithSideFiles(result);
}

// The picture's size, for click positions. Optional: no ffprobe (or one that fails) just leaves it unknown.
void AndroidRecorder::probeSize()
{
    const QString ffprobe = tools::find(u"ffprobe"_s);
    if (ffprobe.isEmpty()) {
        finishOk();
        return;
    }
    m_state = State::Probing;
    m_limit.start(kProbeLimitMs);
    m_probe.start(ffprobe, {u"-v"_s, u"error"_s, u"-select_streams"_s, u"v:0"_s, u"-show_entries"_s,
                            u"stream=width,height"_s, u"-of"_s, u"csv=p=0"_s, m_mp4});
}

void AndroidRecorder::finishOk()
{
    RecordingResult result;
    result.ok = true;
    result.filePath = m_mp4;
    if (m_disconnected)
        result.error = u"The phone was disconnected. The recording up to that point was kept."_s;
    finishWithSideFiles(result);
}

// Adds what the recording has besides the picture, and drops what is empty.
void AndroidRecorder::finishWithSideFiles(RecordingResult result)
{
    result.startEpochMs = m_startEpochMs;
    result.sourceLabel = m_device.label();
    result.microphone = false; // the .mp4 has no audio track; the microphone is the WAV
    result.computerSound = false;
    result.videoWidth = m_width;
    result.videoHeight = m_height;
    if (m_microphone && m_mic.bytesWritten() > 0)
        result.audioPath = m_wav;
    else
        QFile::remove(m_wav);
    if (QFileInfo(m_log).size() > 0) {
        result.logPath = m_log;
        result.logFormat = u"android"_s;
    } else {
        QFile::remove(m_log);
    }
    finish(result);
}

void AndroidRecorder::finish(const RecordingResult &result)
{
    m_limit.stop();
    m_state = State::Idle; // the name stays claimed until releaseRecording()
    emit finished(result);
}

void AndroidRecorder::fail(const QString &message)
{
    m_poll.stop();
    m_limit.stop();
    m_state = State::Idle; // before anything can call back into the state machine
    m_mic.stop();
    if (m_logcat.state() != QProcess::NotRunning) {
        m_logcat.kill();
        m_logcat.waitForFinished(1000);
    }
    if (m_scrcpy.state() != QProcess::NotRunning) {
        m_scrcpy.kill();
        m_scrcpy.waitForFinished(1000); // so the files can be deleted (Windows refuses while they are open)
    }
    removeTemporaries();
    emit failed(message);
}

void AndroidRecorder::removeTemporaries()
{
    QFile::remove(m_mkv);
    QFile::remove(m_part);
    QFile::remove(m_log);
    QFile::remove(m_wav);
}

void AndroidRecorder::releaseRecording()
{
    if (m_state == State::Idle)
        releaseStem();
}

void AndroidRecorder::releaseStem()
{
    if (m_stem.isEmpty())
        return;
    QFile::remove(m_stem + recorder::kReservationSuffix);
    m_stem.clear();
}
