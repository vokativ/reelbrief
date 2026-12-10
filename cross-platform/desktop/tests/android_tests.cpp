// Phone mode's pure parts: the `adb devices -l` parser, the scrcpy / adb / ffmpeg command lines, what scrcpy's
// complaints turn into, the WAV header of the microphone file, and which adb is picked. No phone, no adb and no
// microphone is touched.
#include "androidrecorder.h"
#include "micrecorder.h"

#include <QDir>
#include <QFile>
#include <QTemporaryDir>
#include <QtTest>

using namespace Qt::StringLiterals;

namespace {
QByteArray hex(const char *text)
{
    return QByteArray::fromHex(QByteArray(text).replace(" ", ""));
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
        // Anything else: its last ERROR line, in a sentence.
        QCOMPARE(plainScrcpyError("INFO: Device: Pixel\nERROR: Server connection failed\nINFO: bye\n"),
                 u"Couldn't start recording the phone. scrcpy said: Server connection failed."_s);
        QCOMPARE(plainScrcpyError(""), u"Couldn't start recording the phone."_s);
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
};

QTEST_GUILESS_MAIN(AndroidTests)
#include "android_tests.moc"
