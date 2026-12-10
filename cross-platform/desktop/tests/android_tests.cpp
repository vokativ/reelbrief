// Phone mode's pure parts: the `adb devices -l` parser, the scrcpy / adb / ffmpeg command lines, what scrcpy's
// complaints turn into, the WAV header of the microphone file, and which adb is picked. No phone, no adb and no
// microphone is touched. One opt-in test (livePhoneRecording) records a real phone: it only runs with
// REELBRIEF_LIVE_PHONE=<adb serial> set.
#include "androidrecorder.h"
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
};

QTEST_GUILESS_MAIN(AndroidTests)
#include "android_tests.moc"
