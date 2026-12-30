// Phone mode's pure parts: the `adb devices -l` parser, the scrcpy / adb / ffmpeg command lines, what scrcpy's
// complaints turn into, the WAV header of the microphone file, and which adb is picked. No phone, no adb and no
// microphone is touched. One opt-in test (livePhoneRecording) records a real phone: it only runs with
// REELBRIEF_LIVE_PHONE=<adb serial> set.
#include "androidrecorder.h"
#include "androidtoolsdownload.h"
#include "androidwifi.h"
#include "micrecorder.h"
#include "tools.h"

#include <QDir>
#include <QElapsedTimer>
#include <QFile>
#include <QProcess>
#include <QRegularExpression>
#include <QStandardPaths>
#include <QTemporaryDir>
#include <QtTest>

using namespace Qt::StringLiterals;

namespace {
QByteArray hex(const char *text)
{
    return QByteArray::fromHex(QByteArray(text).replace(" ", ""));
}

// What a finished program printed on stdout; empty when it did not finish in time.
QByteArray outputOf(const QString &program, const QStringList &arguments, int timeoutMs = 15000)
{
    QProcess process;
    process.setStandardInputFile(QProcess::nullDevice());
    process.setStandardErrorFile(QProcess::nullDevice());
    process.start(program, arguments);
    if (!process.waitForFinished(timeoutMs)) {
        process.kill();
        process.waitForFinished(2000);
        return {};
    }
    return process.readAllStandardOutput();
}

// An executable file by this platform's rules (a suffix on Windows, the permission bit elsewhere).
QString fakeProgram(const QString &dir, const QString &name)
{
#ifdef Q_OS_WIN
    const QString path = dir + u'/' + name + u".exe"_s;
#else
    const QString path = dir + u'/' + name;
#endif
    QFile file(path);
    if (!file.open(QIODevice::WriteOnly))
        return {};
    file.write("x");
    file.close();
    QFile::setPermissions(path, QFile::permissions(path) | QFileDevice::ExeOwner | QFileDevice::ExeUser);
    return path;
}
} // namespace

class AndroidTests : public QObject {
    Q_OBJECT

private slots:
    void parsesReadyPhone()
    {
        const auto devices = parseAdbDevices(
            "List of devices attached\n"
            "R5CT1234ABC            device usb:1-1 product:shiba model:Pixel_8 device:shiba transport_id:1\n"
            "\n");
        QCOMPARE(devices.size(), 1);
        QCOMPARE(devices.at(0).serial, u"R5CT1234ABC"_s);
        QCOMPARE(devices.at(0).model, u"Pixel 8"_s);
        QCOMPARE(devices.at(0).state, u"device"_s);
        QVERIFY(devices.at(0).ready());
        QCOMPARE(devices.at(0).label(), u"Android \u00b7 Pixel 8"_s);
    }

    void keepsPhonesThatAreNotReadyWithTheirState()
    {
        const auto devices = parseAdbDevices(
            "List of devices attached\n"
            "0123456789ABCDEF       unauthorized usb:1-2 transport_id:2\n"
            "emulator-5554          offline transport_id:3\n");
        QCOMPARE(devices.size(), 2);
        QCOMPARE(devices.at(0).state, u"unauthorized"_s);
        QVERIFY(!devices.at(0).ready());
        QVERIFY(devices.at(0).model.isEmpty());
        QCOMPARE(devices.at(0).label(), u"Android \u00b7 0123456789ABCDEF"_s); // no model: the serial names it
        QCOMPARE(devices.at(1).state, u"offline"_s);
        QVERIFY(!devices.at(1).ready());
    }

    void skipsDaemonAndServerLines()
    {
        const auto devices = parseAdbDevices(
            "* daemon not running; starting now at tcp:5037\n"
            "* daemon started successfully\n"
            "adb server version (41) doesn't match this client (40); killing...\n"
            "List of devices attached\n"
            "emulator-5554 device product:sdk_gphone64_x86_64 model:sdk_gphone64_x86_64 device:emu64xa transport_id:1\n");
        QCOMPARE(devices.size(), 1);
        QCOMPARE(devices.at(0).serial, u"emulator-5554"_s);
        QCOMPARE(devices.at(0).model, u"sdk gphone64 x86 64"_s);
    }

    void readsWindowsLineEndings()
    {
        const auto devices = parseAdbDevices(
            "List of devices attached\r\n"
            "R5CT1234ABC\tdevice usb:1-1 model:Pixel_8 device:shiba\r\n"
            "ZY22\tunauthorized\r\n"
            "\r\n");
        QCOMPARE(devices.size(), 2);
        QCOMPARE(devices.at(0).model, u"Pixel 8"_s);
        QCOMPARE(devices.at(1).serial, u"ZY22"_s);
        QCOMPARE(devices.at(1).state, u"unauthorized"_s); // no \r left on the state
    }

    void nothingConnectedIsAnEmptyList()
    {
        QVERIFY(parseAdbDevices("List of devices attached\n\n").isEmpty());
        QVERIFY(parseAdbDevices("").isEmpty());
    }

    void keepsAdbsOrder()
    {
        const auto devices = parseAdbDevices(
            "List of devices attached\n"
            "bbb device model:B\n"
            "aaa device model:A\n");
        QCOMPARE(devices.size(), 2);
        QCOMPARE(devices.at(0).serial, u"bbb"_s);
        QCOMPARE(devices.at(1).serial, u"aaa"_s);
    }

    void scrcpyRecordsOnePhoneToAnMkvWithoutWindowOrSound()
    {
        const QStringList args = scrcpyArguments(u"R5CT1234ABC"_s, u"C:/Users/me/My Recordings/reelbrief-phone.mkv"_s);
        QCOMPARE(args, (QStringList{u"-s"_s, u"R5CT1234ABC"_s, u"--no-window"_s, u"--no-audio"_s,
                                    u"--record=C:/Users/me/My Recordings/reelbrief-phone.mkv"_s, u"--record-format=mkv"_s}));
    }

    void logcatStampsEveryLineAndStartsNow()
    {
        QCOMPARE(logcatArguments(u"R5CT1234ABC"_s),
                 (QStringList{u"-s"_s, u"R5CT1234ABC"_s, u"logcat"_s, u"-v"_s, u"epoch,usec"_s, u"-T"_s, u"1"_s}));
    }

    void remuxCopiesEveryStreamAndNeverOverwrites()
    {
        const QStringList args = androidRemuxArguments(u"a.mkv"_s, u"a.partial.mp4"_s);
        QVERIFY(args.contains(u"-n"_s));
        QCOMPARE(args.last(), u"a.partial.mp4"_s);
        const int input = int(args.indexOf(u"-i"_s));
        QVERIFY(input >= 0);
        QCOMPARE(args.at(input + 1), u"a.mkv"_s);
        const int map = int(args.indexOf(u"-map"_s));
        QVERIFY(map >= 0);
        QCOMPARE(args.at(map + 1), u"0"_s);
        const int codec = int(args.indexOf(u"-c"_s));
        QVERIFY(codec >= 0);
        QCOMPARE(args.at(codec + 1), u"copy"_s);
    }

    void scrcpyComplaintsBecomePlainSentences()
    {
        QVERIFY(plainScrcpyError("INFO: scrcpy 3.3.3\nadb: error: device unauthorized.\nERROR: Server connection failed\n")
                    .contains(u"Allow USB debugging"));
        QVERIFY(plainScrcpyError("ERROR: Could not find any ADB device\n").contains(u"isn't connected"));
        QVERIFY(plainScrcpyError("adb: error: device 'ABC' not found\nERROR: Server connection failed\n").contains(u"isn't connected"));
        // Anything else: its first ERROR line (the later ones are fallout), in a sentence.
        QCOMPARE(plainScrcpyError("INFO: Device: Pixel\nERROR: Server connection failed\nINFO: bye\n"),
                 u"Couldn't start recording the phone. scrcpy said: Server connection failed."_s);
        QCOMPARE(plainScrcpyError("ERROR: \"adb start-server\" exited unexpectedly\nERROR: Could not start adb server\nERROR: Server connection failed\n"),
                 u"Couldn't start recording the phone. scrcpy said: \"adb start-server\" exited unexpectedly."_s);
        QCOMPARE(plainScrcpyError(""), u"Couldn't start recording the phone."_s);
    }

    void scrcpyThatCannotCreateItsFileIsNotBlamedOnTheConnection()
    {
        // What the installed (MSIX) app got: scrcpy could not open the file it was given, and the line that came last
        // was only the video stream that never got saved.
        const QByteArray output =
            "[server] INFO: Device: [OPPO] OPPO CPH2179 (Android 11)\n"
            "ERROR: Failed to open output file: C:\\Users\\me\\AppData\\Local\\reelbrief-desktop\\recordings\\x.mkv\n"
            "ERROR: Recording failed to C:\\Users\\me\\AppData\\Local\\reelbrief-desktop\\recordings\\x.mkv\n"
            "ERROR: Recorder error\n"
            "ERROR: Demuxer 'video': stream disabled due to connection error\n";
        QCOMPARE(plainScrcpyError(output), u"Recording couldn't save a file on this computer."_s);
    }

    void packagedAppsRecordWhereEveryProgramSeesTheFolder()
    {
        // In an MSIX package the app's AppData is a private copy; scrcpy cannot create files in a folder that only
        // exists in that copy, so the recordings go to the folder the copy really lives in.
        const QString family = u"NemanjaG.ReelBrief_vwv5xw8p2dtap"_s;
        QCOMPARE(packagedDataDir(u"C:/Users/me/AppData/Local/reelbrief-desktop"_s, u"C:/Users/me/AppData/Local"_s, family),
                 u"C:/Users/me/AppData/Local/Packages/NemanjaG.ReelBrief_vwv5xw8p2dtap/LocalCache/Local/reelbrief-desktop"_s);
        // Deeper folders, a trailing slash and another letter case of the prefix.
        QCOMPARE(packagedDataDir(u"c:/users/ME/appdata/local/ReelBrief/ReelBrief"_s, u"C:/Users/me/AppData/Local/"_s, family),
                 u"C:/Users/me/AppData/Local/Packages/NemanjaG.ReelBrief_vwv5xw8p2dtap/LocalCache/Local/ReelBrief/ReelBrief"_s);
        // Not packaged, or not in AppData: unchanged.
        QCOMPARE(packagedDataDir(u"C:/Users/me/AppData/Local/reelbrief-desktop"_s, u"C:/Users/me/AppData/Local"_s, QString()),
                 u"C:/Users/me/AppData/Local/reelbrief-desktop"_s);
        QCOMPARE(packagedDataDir(u"D:/data/reelbrief"_s, u"C:/Users/me/AppData/Local"_s, family), u"D:/data/reelbrief"_s);
        QCOMPARE(packagedDataDir(u"C:/Users/me/AppData/LocalLow/reelbrief"_s, u"C:/Users/me/AppData/Local"_s, family),
                 u"C:/Users/me/AppData/LocalLow/reelbrief"_s);
    }

    void readsTheVideoSizeFromFfprobe()
    {
        QCOMPARE(parseVideoSize("1080,2400\n"), QSize(1080, 2400));
        QCOMPARE(parseVideoSize("1080,2400,\r\n"), QSize(1080, 2400)); // some ffprobe builds end the line with a comma
        QVERIFY(!parseVideoSize("").isValid());
        QVERIFY(!parseVideoSize("N/A,N/A\n").isValid());
        QVERIFY(!parseVideoSize("0,0\n").isValid());
    }

    void adbBesideScrcpyWins()
    {
        QTemporaryDir other, scrcpyHome;
        QVERIFY(other.isValid() && scrcpyHome.isValid());
        const QString otherAdb = fakeProgram(other.path(), u"adb"_s);
        const QString homeAdb = fakeProgram(scrcpyHome.path(), u"adb"_s);
        const QString scrcpy = fakeProgram(scrcpyHome.path(), u"scrcpy"_s);
        QVERIFY(!otherAdb.isEmpty() && !homeAdb.isEmpty() && !scrcpy.isEmpty());

        // The other adb comes first on PATH; the one in scrcpy's folder is the one that must be used.
        const QByteArray oldPath = qgetenv("PATH");
        qputenv("PATH", (other.path() + QDir::listSeparator() + scrcpyHome.path()).toLocal8Bit());
        const QString foundScrcpy = findScrcpy();
        const QString foundAdb = findAdb();
        qputenv("PATH", oldPath);

        QCOMPARE(QFileInfo(foundScrcpy).canonicalFilePath(), QFileInfo(scrcpy).canonicalFilePath());
        QCOMPARE(QFileInfo(foundAdb).canonicalFilePath(), QFileInfo(homeAdb).canonicalFilePath());
    }

    void wavHeaderOfSpeechFormat()
    {
        // 16 kHz mono Int16, one second of sound.
        const QByteArray expected = hex("52494646 247D0000 57415645 666d7420 10000000 0100 0100 803E0000 007D0000 0200 1000 64617461 007D0000");
        QCOMPARE(wavHeader(16000, 1, QAudioFormat::Int16, 32000), expected);
        QCOMPARE(expected.size(), 44);
    }

    void wavHeaderOfFloatStereo()
    {
        // 48 kHz stereo Float: IEEE float tag, the extension size and the fact chunk the format asks for.
        const QByteArray expected = hex("52494646 32DC0500 57415645 666d7420 12000000 0300 0200 80BB0000 00DC0500 0800 2000 0000"
                                        " 66616374 04000000 80BB0000 64617461 00DC0500");
        QCOMPARE(wavHeader(48000, 2, QAudioFormat::Float, 384000), expected);
        QCOMPARE(expected.size(), 58);
    }

    void wavHeaderWhileRecordingSaysUnknown()
    {
        const QByteArray header = wavHeader(16000, 1, QAudioFormat::Int16, kWavUnknownSize);
        QCOMPARE(header.mid(4, 4), hex("FFFFFFFF"));
        QCOMPARE(header.right(4), hex("FFFFFFFF"));
    }

    void wavHeaderRefusesWhatWavCannotCarry()
    {
        QVERIFY(wavHeader(16000, 1, QAudioFormat::Unknown, 0).isEmpty());
        QVERIFY(wavHeader(0, 1, QAudioFormat::Int16, 0).isEmpty());
        QVERIFY(wavHeader(16000, 0, QAudioFormat::Int16, 0).isEmpty());
    }

    // The real thing, opt-in: REELBRIEF_LIVE_PHONE=<serial of an unlocked phone that trusts this computer>. Records
    // that phone twice with the same recorder (the app keeps one) for a few seconds each, microphone on, stops it the
    // way the app does and checks every file.
    void livePhoneRecording()
    {
        const QString serial = qEnvironmentVariable("REELBRIEF_LIVE_PHONE");
        if (serial.isEmpty())
            QSKIP("set REELBRIEF_LIVE_PHONE=<adb serial of an unlocked, authorized phone> to record a real phone");

        // The recordings of this test go to their own folder, not the app's.
        QStandardPaths::setTestModeEnabled(true);
        const QString recordings = androidRecordingsDir();
        QDir(recordings).removeRecursively();
        struct Cleanup {
            QString dir;
            ~Cleanup()
            {
                QDir(dir).removeRecursively();
                QStandardPaths::setTestModeEnabled(false);
            }
        } cleanup{recordings};

        const QString ffprobe = tools::find(u"ffprobe"_s);
        QVERIFY2(!ffprobe.isEmpty(), "ffprobe is needed to check the recording");

        // The phone list the app shows: adb sees the phone, ready.
        AndroidDeviceScanner scanner;
        QSignalSpy scanned(&scanner, &AndroidDeviceScanner::devicesChanged);
        scanner.refresh();
        QTRY_VERIFY_WITH_TIMEOUT(!scanned.isEmpty(), 15000);
        AndroidDevice phone;
        for (const AndroidDevice &device : scanner.devices()) {
            if (device.serial == serial)
                phone = device;
        }
        QVERIFY2(phone.ready(), qPrintable(u"phone %1 is not listed as ready by %2"_s.arg(serial, scanner.adbProgram())));

        AndroidRecorder rec(phone);
        QVERIFY2(rec.unavailableReason().isEmpty(), qPrintable(rec.unavailableReason()));
        for (int round = 1; round <= 2; ++round) {
            qInfo().noquote() << "recording" << round;
            checkOnePhoneRecording(rec, scanner.adbProgram(), recordings, ffprobe);
            if (QTest::currentTestFailed())
                return;
        }
    }

private:
    // One recording of `rec`'s phone: starts, runs six seconds with the screen moving, stops, checks what is left.
    void checkOnePhoneRecording(AndroidRecorder &rec, const QString &adb, const QString &recordings, const QString &ffprobe)
    {
        const AndroidDevice phone = rec.device();
        QDir(recordings).removeRecursively();

        // A sleeping phone sends no new picture, and the video of a sleeping phone is a few frames long: wake it
        // (a phone that asks for a PIN stays locked, and this test then fails on the video's length).
        outputOf(adb, {u"-s"_s, phone.serial, u"shell"_s, u"input"_s, u"keyevent"_s, u"KEYCODE_WAKEUP"_s}, 8000);
        outputOf(adb, {u"-s"_s, phone.serial, u"shell"_s, u"wm"_s, u"dismiss-keyguard"_s}, 8000);
        QTest::qWait(1000);

        qint64 startedAt = 0;
        bool done = false;
        RecordingResult result;
        QString failure;
        const QMetaObject::Connection started = connect(&rec, &Recorder::started, this, [&](qint64 ms) { startedAt = ms; });
        const QMetaObject::Connection finished = connect(&rec, &Recorder::finished, this, [&](const RecordingResult &r) {
            result = r;
            done = true;
        });
        const QMetaObject::Connection failed = connect(&rec, &Recorder::failed, this, [&](const QString &message) { failure = message; });
        struct Disconnect {
            QMetaObject::Connection a, b, c;
            ~Disconnect()
            {
                QObject::disconnect(a);
                QObject::disconnect(b);
                QObject::disconnect(c);
            }
        } disconnecter{started, finished, failed};

        RecordingOptions options;
        options.microphone = true;
        options.computerSound = false;
        rec.start(options);
        QTRY_VERIFY2_WITH_TIMEOUT(startedAt != 0 || !failure.isEmpty(), "neither started() nor failed()", 40000);
        if (!failure.isEmpty())
            qWarning().noquote() << "scrcpy said:\n" + QString::fromLocal8Bit(rec.scrcpyOutput());
        QVERIFY2(failure.isEmpty(), qPrintable(failure));
        QVERIFY(!done);

        // scrcpy sends a picture when the screen changes, so a still phone gives a video that stops early: open and
        // close the notification shade once a second to keep the screen moving for the whole recording.
        for (int i = 0; i < 6; ++i) {
            auto *shade = new QProcess(this);
            shade->setStandardInputFile(QProcess::nullDevice());
            shade->setStandardOutputFile(QProcess::nullDevice());
            shade->setStandardErrorFile(QProcess::nullDevice());
            connect(shade, &QProcess::finished, shade, &QObject::deleteLater);
            shade->start(adb, {u"-s"_s, phone.serial, u"shell"_s, u"cmd"_s, u"statusbar"_s,
                               i % 2 == 0 ? u"expand-notifications"_s : u"collapse"_s});
            QTest::qWait(1000);
        }
        QVERIFY2(failure.isEmpty(), qPrintable(failure));
        QVERIFY2(!done, "the recording ended by itself");

        QElapsedTimer stopTimer;
        stopTimer.start();
        const qint64 stoppedAt = QDateTime::currentMSecsSinceEpoch();
        rec.stop();
        QTRY_VERIFY_WITH_TIMEOUT(done, 30000);
        const qint64 stopMs = stopTimer.elapsed();
        qInfo().noquote() << "stop() to finished():" << stopMs << "ms; recorded" << (stoppedAt - startedAt) << "ms";
        QVERIFY2(failure.isEmpty(), qPrintable(failure));
        QVERIFY2(result.ok, qPrintable(result.error));
        QVERIFY2(result.error.isEmpty(), qPrintable(result.error));
        const QString scrcpyText = QString::fromLocal8Bit(rec.scrcpyOutput());
        qInfo().noquote() << "scrcpy said:\n" + scrcpyText;
        // scrcpy finished the file itself ("Recording complete"); it was not killed in the middle of it.
        QVERIFY2(scrcpyText.contains(u"Recording complete"_s), qPrintable(scrcpyText));
        // ... and well before the 6 second grace after which it would be killed.
        QVERIFY2(stopMs < 5500, qPrintable(u"stopping took %1 ms"_s.arg(stopMs)));
        QCOMPARE(result.startEpochMs, startedAt);
        QCOMPARE(result.sourceLabel, phone.label());

        // The picture: an .mp4 with a video stream, as long as the recording.
        QVERIFY(result.filePath.endsWith(u".mp4"_s));
        QVERIFY(QFileInfo(result.filePath).size() > 0);
        const QByteArray streams = outputOf(ffprobe, {u"-v"_s, u"error"_s, u"-show_entries"_s, u"stream=codec_type"_s, u"-of"_s,
                                                      u"csv=p=0"_s, result.filePath});
        QVERIFY2(streams.contains("video"), streams.constData());
        const double seconds = outputOf(ffprobe, {u"-v"_s, u"error"_s, u"-show_entries"_s, u"format=duration"_s, u"-of"_s,
                                                  u"csv=p=0"_s, result.filePath}).trimmed().toDouble();
        const double recordedSeconds = double(stoppedAt - startedAt) / 1000.0;
        qInfo().noquote() << "video duration" << seconds << "s of" << recordedSeconds << "s;" << result.videoWidth << "x"
                          << result.videoHeight;
        QVERIFY2(seconds > recordedSeconds - 2.5 && seconds < recordedSeconds + 2.0,
                 qPrintable(u"the video is %1 s long, recorded %2 s"_s.arg(seconds).arg(recordedSeconds)));
        QVERIFY(result.videoWidth > 0 && result.videoHeight > 0);

        // The voice: this computer's microphone, a WAV.
        QVERIFY(!result.audioPath.isEmpty());
        QFile wav(result.audioPath);
        QVERIFY(wav.open(QIODevice::ReadOnly));
        QVERIFY(wav.size() > 44);
        QCOMPARE(wav.read(4), QByteArray("RIFF"));
        wav.close();

        // The app log: every line stamped "<epoch seconds>.<microseconds>" (buffer markers apart).
        QCOMPARE(result.logFormat, u"android"_s);
        QVERIFY(!result.logPath.isEmpty());
        QFile log(result.logPath);
        QVERIFY(log.open(QIODevice::ReadOnly));
        QVERIFY(log.size() > 0);
        static const QRegularExpression stamp(u"^\\s*(\\d{9,}\\.\\d{6})\\s"_s);
        int stamped = 0;
        double firstStamp = 0, lastStamp = 0;
        while (!log.atEnd()) {
            const QString line = QString::fromUtf8(log.readLine()).trimmed();
            if (line.isEmpty() || line.startsWith(u"--------- "))
                continue;
            const QRegularExpressionMatch match = stamp.match(line);
            QVERIFY2(match.hasMatch(), qPrintable(u"not an epoch.usec line: "_s + line));
            if (stamped++ == 0)
                firstStamp = match.captured(1).toDouble();
            lastStamp = match.captured(1).toDouble();
        }
        log.close();
        QVERIFY(stamped > 0);
        qInfo().noquote() << stamped << "log lines; last stamp minus this computer's clock at stop():"
                          << (lastStamp - double(stoppedAt) / 1000.0) << "s; first stamp minus start:"
                          << (firstStamp - double(startedAt) / 1000.0) << "s";

        // Nothing but the three outputs is left (the claim on the name goes with releaseRecording()).
        rec.releaseRecording();
        const QString base = QFileInfo(result.filePath).completeBaseName();
        const QStringList left = QDir(recordings).entryList(QDir::Files | QDir::NoDotAndDotDot, QDir::Name);
        const QStringList expected{base + u".logcat.txt"_s, base + u".mic.wav"_s, base + u".mp4"_s};
        QCOMPARE(left, expected);
    }

private slots:
    void parsesWirelessMdnsSerialWithSpacesAndTransportKinds()
    {
        const auto devices = parseAdbDevices(
            "List of devices attached\n"
            "R5CT1234ABC            device usb:1-1 product:shiba model:Pixel_8 device:shiba transport_id:1\n"
            "adb-33061FDH2002BQ-jRU1a9 (2)._adb-tls-connect._tcp device product:panther model:Pixel_7 device:panther transport_id:6\n"
            "192.168.1.42:41234     device product:cheetah model:Pixel_7_Pro device:cheetah transport_id:7\n"
            "[fe80::1]:41235        device model:Pixel_9 transport_id:8\n"
            "emulator-5588          device product:sdk model:sdk_gphone64 transport_id:9\n"
            "01234567               no permissions (missing udev rules?) usb:2-1 transport_id:10\n"
            "adb: error: device 'ABC' not found\n");
        QCOMPARE(devices.size(), 6);
        QCOMPARE(devices.at(0).transport, AndroidTransport::Usb);
        QCOMPARE(devices.at(0).transportId, u"1"_s);
        QCOMPARE(devices.at(0).pillLabel(), u"Pixel 8 \u00b7 USB"_s);

        QCOMPARE(devices.at(1).serial, u"adb-33061FDH2002BQ-jRU1a9 (2)._adb-tls-connect._tcp"_s);
        QCOMPARE(devices.at(1).model, u"Pixel 7"_s);
        QCOMPARE(devices.at(1).transport, AndroidTransport::Wifi);
        QCOMPARE(devices.at(1).transportId, u"6"_s);
        QCOMPARE(devices.at(1).displayTitle(), u"Android \u00b7 Pixel 7 \u00b7 Wi-Fi"_s);

        QCOMPARE(devices.at(2).serial, u"192.168.1.42:41234"_s);
        QCOMPARE(devices.at(2).transport, AndroidTransport::Wifi);
        QCOMPARE(devices.at(3).serial, u"[fe80::1]:41235"_s);
        QCOMPARE(devices.at(3).transport, AndroidTransport::Wifi);
        QCOMPARE(devices.at(4).transport, AndroidTransport::Emulator);
        QCOMPARE(devices.at(5).state, u"no permissions"_s);
        QCOMPARE(devices.at(5).transport, AndroidTransport::Usb);
        QVERIFY(!devices.at(5).ready());
    }

    void parsesMdnsServicesAndIgnoresLegacyTcp()
    {
        const QByteArray raw =
            "* daemon started successfully\r\n"
            "List of discovered mdns services\r\n"
            "adb-33061FDH2002BQ-jRU1a9 (2)\t_adb-tls-pairing._tcp.\t192.168.86.145:37123\r\n"
            "adb-33061FDH2002BQ-jRU1a9\t_adb-tls-connect._tcp\t[fe80::abcd:1234]:41234 extra=1\r\n"
            "adb-legacy\t_adb._tcp\t192.168.86.145:5555\r\n"
            "adb-bad\t_adb-tls-connect._tcp\tnot-an-endpoint\r\n";
        const auto services = parseMdnsServices(raw);
        QCOMPARE(services.size(), 2);
        QCOMPARE(services.at(0).instance, u"adb-33061FDH2002BQ-jRU1a9 (2)"_s);
        QCOMPARE(services.at(0).serviceType, u"_adb-tls-pairing._tcp"_s);
        QCOMPARE(services.at(0).endpoint, u"192.168.86.145:37123"_s);
        QVERIFY(services.at(0).isPairing());
        QCOMPARE(services.at(1).endpoint, u"[fe80::abcd:1234]:41234"_s);
        QVERIFY(services.at(1).isConnect());
    }

    void validatesEndpointsAndPairingCodes()
    {
        QVERIFY(validateAndroidEndpoint(u"192.168.1.25:37123"_s).ok);
        QVERIFY(validateAndroidEndpoint(u"[fe80::1]:41234"_s).ok);
        QVERIFY(!validateAndroidEndpoint(u""_s).ok);
        QVERIFY(!validateAndroidEndpoint(u"192.168.1.25:0"_s).ok);
        QVERIFY(!validateAndroidEndpoint(u"192.168.1.25:65536"_s).ok);
        QVERIFY(!validateAndroidEndpoint(u"192.168.1.25:abc"_s).ok);
        QVERIFY(!validateAndroidEndpoint(u"-s 192.168.1.25:37123"_s).ok);
        QVERIFY(!validateAndroidEndpoint(u"http://192.168.1.25:37123"_s).ok);
        QVERIFY(!validateAndroidEndpoint(u"192.168.1.25:37123\nextra"_s).ok);
        QVERIFY(!validateAndroidEndpoint(u"999.1.1.1:37123"_s).ok);

        const auto leadingZero = validatePairingCode(u" 004819 "_s);
        QVERIFY(leadingZero.ok);
        QCOMPARE(leadingZero.code, u"004819"_s);
        QVERIFY(!validatePairingCode(u"12345"_s).ok);
        QVERIFY(!validatePairingCode(u"1234567"_s).ok);
        QVERIFY(!validatePairingCode(u"12a456"_s).ok);
    }

    void classifiesPairConnectAndDisconnectWithoutLeakingRawOutput()
    {
        const auto zeroExitFail = classifyPairResult(0, QProcess::NormalExit, false, "Failed: wrong code 987654\n");
        QVERIFY(!zeroExitFail.ok);
        QVERIFY(!zeroExitFail.message.contains(u"987654"));

        const auto pairOk = classifyPairResult(0, QProcess::NormalExit, false, "Successfully paired to 192.168.1.2:37123 [guid=adb-x]\n");
        QVERIFY(pairOk.ok);

        const auto already = classifyConnectResult(0, QProcess::NormalExit, false, "already connected to 192.168.1.2:41234\n");
        QVERIFY(already.ok);
        QVERIFY(already.alreadyConnected);

        const auto connectFail = classifyConnectResult(0, QProcess::NormalExit, false, "failed to connect to 192.168.1.2:41234\n");
        QVERIFY(!connectFail.ok);

        const auto discOk = classifyDisconnectResult(0, QProcess::NormalExit, false, "disconnected 192.168.1.2:41234\n");
        QVERIFY(discOk.ok);

        AndroidDevice usb{u"R5CT123"_s, u"Pixel 8"_s, u"device"_s, AndroidTransport::Usb};
        QVERIFY(disconnectTargetForDevice(usb, {}).isEmpty());

        // Modern adb matches the exact transport serial, including mDNS names.
        AndroidDevice wifi{u"adb-abc._adb-tls-connect._tcp"_s, u"Pixel 7"_s, u"device"_s, AndroidTransport::Wifi};
        const QList<AndroidMdnsService> unique{{u"adb-abc"_s, u"_adb-tls-connect._tcp"_s, u"192.168.1.2:41234"_s}};
        QCOMPARE(disconnectTargetForDevice(wifi, unique), wifi.serial);

        const QList<AndroidMdnsService> ambiguous{
            {u"adb-abc"_s, u"_adb-tls-connect._tcp"_s, u"192.168.1.2:41234"_s},
            {u"adb-abc"_s, u"_adb-tls-connect._tcp"_s, u"192.168.1.3:41235"_s},
        };
        QCOMPARE(disconnectTargetForDevice(wifi, ambiguous), wifi.serial);
    }

#ifndef Q_OS_WIN
    void wifiManagerPairsViaStdinOnlyAndStripsAdbTrace()
    {
        QTemporaryDir dir;
        QVERIFY(dir.isValid());
        const QString logFile = dir.filePath(u"adb-call.log"_s);
        const QString modeFile = dir.filePath(u"adb-mode"_s);
        const QString script = dir.filePath(u"fake-adb"_s);
        {
            QFile f(script);
            QVERIFY(f.open(QIODevice::WriteOnly));
            f.write("#!/bin/sh\n"
                    "printf 'ARGS=%s\\n' \"$*\" > \"" + logFile.toUtf8() + "\"\n"
                    "printf 'TRACE=%s\\n' \"$ADB_TRACE\" >> \"" + logFile.toUtf8() + "\"\n"
                    "printf 'SRV=%s\\n' \"$ANDROID_ADB_SERVER_ADDRESS\" >> \"" + logFile.toUtf8() + "\"\n"
                    "printf 'SOCK=%s\\n' \"$ADB_SERVER_SOCKET\" >> \"" + logFile.toUtf8() + "\"\n"
                    "IFS= read -r CODE\n"
                    "printf 'STDIN=%s\\n' \"$CODE\" >> \"" + logFile.toUtf8() + "\"\n"
                    "MODE=$(cat \"" + modeFile.toUtf8() + "\" 2>/dev/null || echo ok)\n"
                    "if [ \"$MODE\" = fail ]; then\n"
                    "  echo \"Failed: bad code $CODE\"\n"
                    "  exit 0\n"
                    "fi\n"
                    "echo \"Successfully paired to $2 [guid=adb-test]\"\n"
                    "exit 0\n");
            f.close();
            QVERIFY(QFile::setPermissions(script, QFile::permissions(script) | QFileDevice::ExeOwner | QFileDevice::ExeUser));
        }

        const QByteArray oldTrace = qgetenv("ADB_TRACE");
        const QByteArray oldSrv = qgetenv("ANDROID_ADB_SERVER_ADDRESS");
        const QByteArray oldSock = qgetenv("ADB_SERVER_SOCKET");
        qputenv("ADB_TRACE", "all");
        qputenv("ANDROID_ADB_SERVER_ADDRESS", "10.0.0.9");
        qputenv("ADB_SERVER_SOCKET", "tcp:10.0.0.9:5037");
        struct RestoreEnv {
            QByteArray trace, srv, sock;
            ~RestoreEnv()
            {
                if (trace.isEmpty()) qunsetenv("ADB_TRACE"); else qputenv("ADB_TRACE", trace);
                if (srv.isEmpty()) qunsetenv("ANDROID_ADB_SERVER_ADDRESS"); else qputenv("ANDROID_ADB_SERVER_ADDRESS", srv);
                if (sock.isEmpty()) qunsetenv("ADB_SERVER_SOCKET"); else qputenv("ADB_SERVER_SOCKET", sock);
            }
        } restore{oldTrace, oldSrv, oldSock};

        AndroidWifiManager wifi;
        wifi.setAdbProgramOverride(script);
        QSignalSpy finished(&wifi, &AndroidWifiManager::actionFinished);
        wifi.pair(u"192.168.1.25:37123"_s, u"042719"_s);
        QTRY_COMPARE_WITH_TIMEOUT(finished.size(), 1, 5000);
        QCOMPARE(finished.at(0).at(0).toString(), u"pair"_s);
        QVERIFY(finished.at(0).at(1).toBool());
        QVERIFY(!finished.at(0).at(2).toString().contains(u"042719"_s));

        QFile log(logFile);
        QVERIFY(log.open(QIODevice::ReadOnly));
        const QString text = QString::fromUtf8(log.readAll());
        QVERIFY2(text.contains(u"ARGS=pair 192.168.1.25:37123\n"_s), qPrintable(text));
        QVERIFY2(!text.contains(u"042719\n"_s) || text.contains(u"STDIN=042719\n"_s), qPrintable(text));
        QVERIFY2(text.contains(u"TRACE=\n"_s), qPrintable(text));
        QVERIFY2(text.contains(u"SRV=\n"_s), qPrintable(text));
        QVERIFY2(text.contains(u"SOCK=\n"_s), qPrintable(text));
        QVERIFY2(text.contains(u"STDIN=042719\n"_s), qPrintable(text));

        // Zero-exit failure must still be classified as failure and never leak the code.
        QFile mf(modeFile);
        QVERIFY(mf.open(QIODevice::WriteOnly));
        mf.write("fail");
        mf.close();
        wifi.pair(u"192.168.1.25:37123"_s, u"042719"_s);
        QTRY_COMPARE_WITH_TIMEOUT(finished.size(), 2, 5000);
        QVERIFY(!finished.at(1).at(1).toBool());
        QVERIFY(!finished.at(1).at(2).toString().contains(u"042719"_s));
    }

    void scannerPreservesDevicesOnTimeoutOrError()
    {
        QTemporaryDir dir;
        QVERIFY(dir.isValid());
        const QString modeFile = dir.filePath(u"mode"_s);
        const QString script = dir.filePath(u"fake-adb-scan"_s);
        {
            QFile f(script);
            QVERIFY(f.open(QIODevice::WriteOnly));
            f.write("#!/bin/sh\n"
                    "MODE=$(cat \"" + modeFile.toUtf8() + "\" 2>/dev/null || echo ok)\n"
                    "if [ \"$MODE\" = fail ]; then exit 1; fi\n"
                    "echo 'List of devices attached'\n"
                    "echo 'R5CT123 device usb:1-1 model:Pixel_8 transport_id:1'\n");
            f.close();
            QVERIFY(QFile::setPermissions(script, QFile::permissions(script) | QFileDevice::ExeOwner | QFileDevice::ExeUser));
        }

        AndroidDeviceScanner scanner;
        scanner.setAdbProgramOverride(script);
        QSignalSpy changed(&scanner, &AndroidDeviceScanner::devicesChanged);
        QSignalSpy failed(&scanner, &AndroidDeviceScanner::scanFailed);

        scanner.refresh();
        QTRY_COMPARE_WITH_TIMEOUT(changed.size(), 1, 5000);
        QCOMPARE(scanner.devices().size(), 1);
        QCOMPARE(scanner.devices().at(0).serial, u"R5CT123"_s);

        QFile mf(modeFile);
        QVERIFY(mf.open(QIODevice::WriteOnly));
        mf.write("fail");
        mf.close();
        scanner.refresh();
        QTRY_COMPARE_WITH_TIMEOUT(failed.size(), 1, 5000);
        QCOMPARE(changed.size(), 1); // preserved, NOT cleared!
        QCOMPARE(scanner.devices().size(), 1);
        QCOMPARE(scanner.devices().at(0).serial, u"R5CT123"_s);
    }
#endif

    void toolDiscoveryHonorsAndroidHomeAndIgnoreSystemTools()
    {
        QTemporaryDir sdk, sdkRoot, pathDir;
        QVERIFY(sdk.isValid() && sdkRoot.isValid() && pathDir.isValid());
        fakeProgram(pathDir.path(), u"scrcpy"_s);
        fakeProgram(pathDir.path(), u"adb"_s);

        const QByteArray oldHome = qgetenv("ANDROID_HOME");
        const QByteArray oldRoot = qgetenv("ANDROID_SDK_ROOT");
        const QByteArray oldIgnore = qgetenv("REELBRIEF_IGNORE_SYSTEM_ANDROID_TOOLS");
        const QByteArray oldPath = qgetenv("PATH");
        struct RestoreEnv {
            QByteArray h, r, i, p;
            ~RestoreEnv()
            {
                if (h.isEmpty()) qunsetenv("ANDROID_HOME"); else qputenv("ANDROID_HOME", h);
                if (r.isEmpty()) qunsetenv("ANDROID_SDK_ROOT"); else qputenv("ANDROID_SDK_ROOT", r);
                if (i.isEmpty()) qunsetenv("REELBRIEF_IGNORE_SYSTEM_ANDROID_TOOLS"); else qputenv("REELBRIEF_IGNORE_SYSTEM_ANDROID_TOOLS", i);
                qputenv("PATH", p);
            }
        } restore{oldHome, oldRoot, oldIgnore, oldPath};

        qputenv("ANDROID_HOME", sdk.path().toLocal8Bit());
        qputenv("ANDROID_SDK_ROOT", sdkRoot.path().toLocal8Bit());
        const QStringList dirs = tools::extraDirs();
        QVERIFY(dirs.contains(QDir(sdk.path()).filePath(u"platform-tools"_s)));
        QVERIFY(dirs.contains(QDir(sdkRoot.path()).filePath(u"platform-tools"_s)));

        qputenv("PATH", pathDir.path().toLocal8Bit());
        qputenv("REELBRIEF_IGNORE_SYSTEM_ANDROID_TOOLS", "1");
        QVERIFY(findScrcpy().isEmpty());
        QVERIFY(findAdb().isEmpty());
    }

    void remuxFailureMessageNamesAllKeptFiles()
    {
        const QString msg = androidKeptFilesNotice(
            u"The phone recording was made but could not be finished. The raw file is kept."_s,
            u"/tmp/phone.mkv"_s,
            u"/tmp/phone.mic.wav"_s,
            u"/tmp/phone.logcat.txt"_s);
        QVERIFY(msg.contains(QDir::toNativeSeparators(u"/tmp/phone.mkv"_s)));
        QVERIFY(msg.contains(QDir::toNativeSeparators(u"/tmp/phone.mic.wav"_s)));
        QVERIFY(msg.contains(QDir::toNativeSeparators(u"/tmp/phone.logcat.txt"_s)));
    }

    void androidToolsDownloadHelpersVerifyChecksumExtractAndSwap()
    {
        const androidtools::Archive pinned = androidtools::pinnedArchive();
        QCOMPARE(pinned.version, QString::fromLatin1(androidtools::kPinnedVersion));
        QCOMPARE(pinned.url.scheme(), u"https"_s);
        QCOMPARE(pinned.sha256.size(), 32);
        QVERIFY(pinned.bytes > 0);
        QVERIFY(pinned.approxMB > 0);

        QCOMPARE(androidToolsDirFor(u"C:/Users/a/AppData/Local/ReelBrief"_s,
                                    u"C:/Users/a/AppData/Local"_s,
                                    u"NemanjaG.ReelBrief_vwv5xw8p2dtap"_s),
                 u"C:/Users/a/AppData/Local/Packages/NemanjaG.ReelBrief_vwv5xw8p2dtap/LocalCache/Local/ReelBrief/tools/android"_s);
        QCOMPARE(androidToolsDirFor(u"C:/Users/a/AppData/Local/ReelBrief"_s,
                                    u"C:/Users/a/AppData/Local"_s,
                                    QString()),
                 u"C:/Users/a/AppData/Local/ReelBrief/tools/android"_s);

        QTemporaryDir dir;
        QVERIFY(dir.isValid());
        const QByteArray payload("reelbrief-android-helper-test");
        const QString archiveFile = dir.filePath(u"test.zip"_s);
        {
            QFile f(archiveFile);
            QVERIFY(f.open(QIODevice::WriteOnly));
            f.write(payload);
        }
        const QByteArray goodHash = QCryptographicHash::hash(payload, QCryptographicHash::Sha256);
        androidtools::Archive testArc{u"v5.2"_s, QUrl::fromLocalFile(archiveFile), goodHash, payload.size(), 1};
        QVERIFY(androidtools::verifyArchive(archiveFile, testArc).isEmpty());

        androidtools::Archive wrongSize = testArc;
        wrongSize.bytes = payload.size() + 1;
        QVERIFY(!androidtools::verifyArchive(archiveFile, wrongSize).isEmpty());

        androidtools::Archive wrongHash = testArc;
        wrongHash.sha256 = QCryptographicHash::hash("different", QCryptographicHash::Sha256);
        QVERIFY(!androidtools::verifyArchive(archiveFile, wrongHash).isEmpty());

        // verifyExtractedDir rejects missing scrcpy-server and accepts complete helper folder.
        const QString staging = dir.filePath(u"staging"_s);
        const QString target = dir.filePath(u"target"_s);
        QVERIFY(QDir().mkpath(staging));
        QVERIFY(!androidtools::verifyExtractedDir(staging).isEmpty());
        fakeProgram(staging, u"adb"_s);
        fakeProgram(staging, u"scrcpy"_s);
        QVERIFY(!androidtools::verifyExtractedDir(staging).isEmpty());
        {
            QFile s(QDir(staging).filePath(u"scrcpy-server"_s));
            QVERIFY(s.open(QIODevice::WriteOnly));
            s.write("jar-bytes");
        }
        QVERIFY(androidtools::verifyExtractedDir(staging).isEmpty());
        QVERIFY(androidtools::isInstalled(staging));

        // Seed an old target, swap staging into place, and verify new marker replaces old cleanly.
        QVERIFY(QDir().mkpath(target));
        {
            QFile old(QDir(target).filePath(u"old.txt"_s));
            QVERIFY(old.open(QIODevice::WriteOnly));
            old.write("old");
        }
        QVERIFY(androidtools::swapIntoPlace(staging, target).isEmpty());
        QVERIFY(androidtools::isInstalled(target));
        QVERIFY(!QFileInfo::exists(QDir(target).filePath(u"old.txt"_s)));
        QVERIFY(!QFileInfo::exists(staging));

        QCOMPARE(androidtools::tarExtractArguments(u"a.zip"_s, u"out"_s),
                 (QStringList{u"-xf"_s, u"a.zip"_s, u"--strip-components=1"_s, u"-C"_s, u"out"_s}));
    }

    // Opt-in real cold-install download test: REELBRIEF_LIVE_ANDROID_DOWNLOAD=1 REELBRIEF_IGNORE_SYSTEM_ANDROID_TOOLS=1.
    void liveAndroidToolsDownload()
    {
        if (qEnvironmentVariable("REELBRIEF_LIVE_ANDROID_DOWNLOAD") != u"1")
            QSKIP("set REELBRIEF_LIVE_ANDROID_DOWNLOAD=1 to test live scrcpy-win64-v5.2.zip download from GitHub");

        QTemporaryDir dir;
        QVERIFY(dir.isValid());
        const QString target = dir.filePath(u"tools/android"_s);
        AndroidToolsDownload dl(androidtools::pinnedArchive(), target);
        QSignalSpy done(&dl, &AndroidToolsDownload::finished);
        dl.start();
        QTRY_COMPARE_WITH_TIMEOUT(done.count(), 1, 120000);
        const QString err = done.first().at(0).toString();
        QVERIFY2(err.isEmpty(), qPrintable(err));
        QVERIFY(androidtools::isInstalled(target));

        QProcess adb;
        adb.start(QDir(target).filePath(u"adb.exe"_s), {u"version"_s});
        QVERIFY(adb.waitForFinished(10000));
        QCOMPARE(adb.exitCode(), 0);
        QVERIFY(adb.readAllStandardOutput().contains("Android Debug Bridge"));

        QProcess scrcpy;
        scrcpy.start(QDir(target).filePath(u"scrcpy.exe"_s), {u"--version"_s});
        QVERIFY(scrcpy.waitForFinished(10000));
        QCOMPARE(scrcpy.exitCode(), 0);
        QVERIFY(scrcpy.readAllStandardOutput().contains("scrcpy 5.2"));
    }
};

QTEST_GUILESS_MAIN(AndroidTests)
#include "android_tests.moc"
