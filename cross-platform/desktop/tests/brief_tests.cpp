// The brief runner's pure parts: the reelbrief-cli arguments, the events.json the app writes for it, the video
// file name, how the CLI's receipt is checked, and where the CLI is looked for. No process is started (but the cancel).
#include "briefrunner.h"
#include "fake_cli.h"
#include "inputlog.h"
#include "process_helpers.h"
#include "subtitlerunner.h"

#include <QDir>
#include <QFile>
#include <QJsonArray>
#include <QJsonDocument>
#include <QJsonObject>
#include <QTemporaryDir>
#include <QSignalSpy>
#include <QtTest>

#include <atomic>
#include <functional>
#include <thread>

#ifndef Q_OS_WIN
#include <unistd.h>
#endif

#ifdef Q_OS_WIN
#ifndef WIN32_LEAN_AND_MEAN
#define WIN32_LEAN_AND_MEAN
#endif
#ifndef NOMINMAX
#define NOMINMAX
#endif
#include <windows.h>
#endif

namespace {
// A real hard link (QFile::link makes a shortcut on Windows).
bool makeHardLink(const QString &existing, const QString &link)
{
#ifdef Q_OS_WIN
    return ::CreateHardLinkW(QDir::toNativeSeparators(link).toStdWString().c_str(),
                             QDir::toNativeSeparators(existing).toStdWString().c_str(), nullptr) != 0;
#else
    return ::link(QFile::encodeName(existing).constData(), QFile::encodeName(link).constData()) == 0;
#endif
}
} // namespace

using namespace Qt::StringLiterals;

class BriefTests : public QObject {
    Q_OBJECT

private slots:
    void cliArgumentsForABrief()
    {
        brief::Job job;
        job.video = u"/rec/a.mp4"_s;
        job.projectDir = u"/docs/ReelBrief"_s;
        job.eventsFile = u"/rec/a.events.json"_s;
        job.receiptFile = u"/tmp/r1/receipt.json"_s;
        job.jobId = u"6f1c2d3e-0a1b-4c5d-8e9f-a0b1c2d3e4f5"_s;
        job.startEpochMs = 1765000000123;
        QCOMPARE(brief::cliArguments(job),
                 (QStringList{u"/rec/a.mp4"_s, u"--project"_s, u"/docs/ReelBrief"_s, u"--start-epoch"_s,
                              u"1765000000.123"_s, u"--events"_s, u"/rec/a.events.json"_s, u"--receipt"_s,
                              u"/tmp/r1/receipt.json"_s, u"--job"_s, u"6f1c2d3e-0a1b-4c5d-8e9f-a0b1c2d3e4f5"_s}));
    }

    void aNewJobIdIsFreshAndWhatTheCliAccepts()
    {
        const QString a = brief::newJobId(), b = brief::newJobId();
        QVERIFY(a != b);
        for (const QString &id : {a, b}) {
            QVERIFY(id.size() >= 1 && id.size() <= 64);
            for (const QChar c : id)
                QVERIFY2((c.isLetterOrNumber() && c.unicode() < 128) || c == u'-', qPrintable(id));
        }
    }

    void keepVideoAsksForTheKeptCopyAndOnlyWhenAsked()
    {
        brief::Job job;
        job.video = u"a.mp4"_s;
        job.projectDir = u"p"_s;
        job.receiptFile = u"r.json"_s;
        QVERIFY(!brief::cliArguments(job).contains(u"--keep-video"));
        QVERIFY(!brief::cliArguments(job).contains(u"--keep-copy"));
        job.keepVideo = true;
        // The CLI copies, it never moves the recording: --keep-copy always goes with --keep-video.
        QCOMPARE(brief::cliArguments(job).mid(brief::cliArguments(job).size() - 2), (QStringList{u"--keep-video"_s, u"--keep-copy"_s}));
    }

    void anUnknownStartAndNoEventsLeaveTheirOptionsOut()
    {
        brief::Job job;
        job.video = u"a.mp4"_s;
        job.projectDir = u"p"_s;
        QCOMPARE(brief::cliArguments(job), (QStringList{u"a.mp4"_s, u"--project"_s, u"p"_s}));
    }

    void aPhoneAndTheSettingsOfTheBriefGoToTheCli()
    {
        brief::Job job;
        job.video = u"/rec/phone.mp4"_s;
        job.projectDir = u"/docs/p"_s;
        job.eventsFile = u"/rec/phone.events.json"_s;
        job.jobId = u"job-1"_s;
        job.audio = u"/rec/phone.mic.wav"_s;
        job.logs = u"/rec/phone.logcat.txt"_s;
        job.logFormat = u"android"_s;
        job.sourceLabel = u"Android \u00b7 Pixel 8"_s;
        job.language = u"de-DE"_s;
        job.sensitivity = u"high"_s;
        job.noSubtitles = true;
        job.keepVideo = true;
        QCOMPARE(brief::cliArguments(job),
                 (QStringList{u"/rec/phone.mp4"_s, u"--project"_s, u"/docs/p"_s, u"--events"_s, u"/rec/phone.events.json"_s,
                              u"--job"_s, u"job-1"_s, u"--audio"_s, u"/rec/phone.mic.wav"_s, u"--logs"_s,
                              u"/rec/phone.logcat.txt"_s, u"--log-format"_s, u"android"_s, u"--source-label"_s,
                              u"Android \u00b7 Pixel 8"_s, u"--language"_s, u"de-DE"_s, u"--sensitivity"_s, u"high"_s,
                              u"--no-subtitles"_s, u"--keep-video"_s, u"--keep-copy"_s}));
    }

    void aDesktopBriefNamesItsSourceAndLeavesTheRestAtTheCliDefaults()
    {
        brief::Job job;
        job.video = u"a.mp4"_s;
        job.projectDir = u"p"_s;
        job.sourceLabel = u"Desktop"_s;
        job.sensitivity = u"medium"_s;
        const QStringList args = brief::cliArguments(job);
        QCOMPARE(args, (QStringList{u"a.mp4"_s, u"--project"_s, u"p"_s, u"--source-label"_s, u"Desktop"_s,
                                    u"--sensitivity"_s, u"medium"_s}));
        // Subtitles are written unless they are switched off; no language means the CLI detects it.
        QVERIFY(!args.contains(u"--no-subtitles"));
        QVERIFY(!args.contains(u"--language"));
    }

    void pathsWithSpacesStayOneArgument()
    {
        brief::Job job;
        job.video = u"/my recordings/a b.mp4"_s;
        job.projectDir = u"/my docs/Reel Brief"_s;
        const QStringList args = brief::cliArguments(job);
        QCOMPARE(args.size(), 3);
        QCOMPARE(args.at(0), job.video);
        QCOMPARE(args.at(2), job.projectDir);
    }

    void eventsJsonHasTheSchemaTheCliReads()
    {
        const QJsonObject log = QJsonDocument::fromJson(brief::eventsJson({{1.5, true}, {12.3456, false}}, 1920, 1080)).object();
        QCOMPARE(log.value(u"version"_s).toInt(), 1);
        QCOMPARE(log.value(u"videoWidth"_s).toInt(), 1920);
        QCOMPARE(log.value(u"videoHeight"_s).toInt(), 1080);
        const QJsonArray events = log.value(u"events"_s).toArray();
        QCOMPARE(events.size(), 2);
        QCOMPARE(events.at(0).toObject(),
                 (QJsonObject{{u"timeSec"_s, 1.5}, {u"kind"_s, u"flag"_s}, {u"flagSource"_s, u"hotkey"_s}}));
        // Milliseconds, a button flag.
        QCOMPARE(events.at(1).toObject(),
                 (QJsonObject{{u"timeSec"_s, 12.346}, {u"kind"_s, u"flag"_s}, {u"flagSource"_s, u"button"_s}}));
    }

    void eventsJsonWithoutFlagsOrSizeIsStillValid()
    {
        const QJsonObject log = QJsonDocument::fromJson(brief::eventsJson({})).object();
        QCOMPARE(log.value(u"version"_s).toInt(), 1);
        QVERIFY(log.value(u"events"_s).isArray());
        QVERIFY(log.value(u"events"_s).toArray().isEmpty());
        QVERIFY(!log.contains(u"videoWidth"_s) && !log.contains(u"videoHeight"_s));
    }

    void clicksAndAppSwitchesAreMergedWithTheFlagsInTimeOrder()
    {
        InputEvent switched;
        switched.timeSec = 0;
        switched.kind = u"appSwitch"_s;
        switched.appName = u"Shop"_s;
        InputEvent click;
        click.timeSec = 3.6;
        click.kind = u"click"_s;
        click.x = 900;
        click.y = 460;
        click.button = u"left"_s;
        click.appName = u"Shop"_s;
        click.windowTitle = u"Checkout"_s;
        click.elementLabel = u"\"Pay\" button"_s;
        InputEvent sameTime = click; // a click at the very moment of a flag: the flag stays first
        sameTime.timeSec = 12.4;
        const QByteArray json = brief::eventsJson({{12.4, true}, {1.0, false}}, 2880, 1800,
                                                  inputlog::toJsonArray({click, switched, sameTime}), true);
        const QJsonObject log = QJsonDocument::fromJson(json).object();
        QCOMPARE(log.value(u"videoWidth"_s).toInt(), 2880);
        QCOMPARE(log.value(u"videoHeight"_s).toInt(), 1800);
        QCOMPARE(log.value(u"accessibilityLabels"_s).toBool(), true);
        const QJsonArray events = log.value(u"events"_s).toArray();
        QCOMPARE(events.size(), 5);
        QStringList order;
        QList<double> times;
        for (const QJsonValue &e : events) {
            order << e.toObject().value(u"kind"_s).toString();
            times << e.toObject().value(u"timeSec"_s).toDouble();
        }
        QCOMPARE(order, (QStringList{u"appSwitch"_s, u"flag"_s, u"click"_s, u"flag"_s, u"click"_s}));
        QCOMPARE(times, (QList<double>{0.0, 1.0, 3.6, 12.4, 12.4}));
        // The click keeps everything the engine reads.
        const QJsonObject c = events.at(2).toObject();
        QCOMPARE(c.value(u"x"_s).toInt(), 900);
        QCOMPARE(c.value(u"y"_s).toInt(), 460);
        QCOMPARE(c.value(u"button"_s).toString(), u"left"_s);
        QCOMPARE(c.value(u"appName"_s).toString(), u"Shop"_s);
        QCOMPARE(c.value(u"windowTitle"_s).toString(), u"Checkout"_s);
        QCOMPARE(c.value(u"elementLabel"_s).toString(), u"\"Pay\" button"_s);
        // The flag is the app's own entry, not a copy of the input events.
        QCOMPARE(events.at(1).toObject().value(u"flagSource"_s).toString(), u"button"_s);
        QCOMPARE(events.at(3).toObject().value(u"flagSource"_s).toString(), u"hotkey"_s);
    }

    void clicksThatWereNotNamedDoNotClaimAccessibilityLabels()
    {
        const QJsonObject log = QJsonDocument::fromJson(brief::eventsJson({}, 1920, 1080, {}, false)).object();
        QVERIFY(!log.contains(u"accessibilityLabels"_s));
    }

    void aPhonesMicrophoneIsMuxedIntoItsVideoAsAnAacTrackTitledMicrophone()
    {
        const QStringList args = brief::phoneMuxArguments(u"v.mp4"_s, u"mic.wav"_s, u"out.partial.mp4"_s);
        QCOMPARE(args.last(), u"out.partial.mp4"_s);
        const qsizetype video = args.indexOf(u"v.mp4"_s), mic = args.indexOf(u"mic.wav"_s);
        QVERIFY(video > 0 && mic > video && args.at(video - 1) == u"-i"_s && args.at(mic - 1) == u"-i"_s);
        const auto has = [&](std::initializer_list<QString> sequence) {
            const QStringList wanted(sequence);
            for (qsizetype i = 0; i + wanted.size() <= args.size(); ++i)
                if (args.mid(i, wanted.size()) == wanted)
                    return true;
            return false;
        };
        QVERIFY(has({u"-map"_s, u"0:v"_s, u"-map"_s, u"1:a"_s}));
        QVERIFY(has({u"-c:v"_s, u"copy"_s, u"-c:a"_s, u"aac"_s}));
        QVERIFY(has({u"-metadata:s:a:0"_s, u"title=Microphone"_s}));
        QVERIFY(has({u"-metadata:s:a:0"_s, u"handler_name=Microphone"_s}));
        QVERIFY(args.contains(u"-y"_s));
    }

    void videoFileNameIsTheMacName()
    {
        QCOMPARE(brief::videoFileName(QDateTime(QDate(2026, 12, 8), QTime(9, 5, 7))), u"ReelBrief_2026-12-08_09-05-07.mp4"_s);
    }

    void aTakenVideoNameGetsANumber()
    {
        QTemporaryDir dir;
        QVERIFY(dir.isValid());
        const QString name = u"ReelBrief_2026-12-08_09-05-07.mp4"_s;
        const QString first = brief::uniqueFilePath(dir.path(), name);
        QCOMPARE(first, dir.filePath(name));
        (void)QFile(first).open(QIODevice::WriteOnly);
        const QString second = brief::uniqueFilePath(dir.path(), name);
        QCOMPARE(second, dir.filePath(u"ReelBrief_2026-12-08_09-05-07_2.mp4"_s));
        (void)QFile(second).open(QIODevice::WriteOnly);
        QCOMPARE(brief::uniqueFilePath(dir.path(), name), dir.filePath(u"ReelBrief_2026-12-08_09-05-07_3.mp4"_s));
    }

    void cliPathsComeBackInTheFormTheAppUses()
    {
        QCOMPARE(brief::cliPath(u"/docs/ReelBrief//feedback/./s/FEEDBACK.md"_s), u"/docs/ReelBrief/feedback/s/FEEDBACK.md"_s);
        // Windows canonical paths come with a verbatim prefix.
        QCOMPARE(brief::cliPath(u"//?/C:/Docs/ReelBrief/v.mp4"_s), u"C:/Docs/ReelBrief/v.mp4"_s);
        QCOMPARE(brief::cliPath(QString()), QString());
#ifdef Q_OS_WIN
        QCOMPARE(brief::cliPath(u"\\\\?\\C:\\Docs\\ReelBrief\\feedback\\s\\v.mp4"_s), u"C:/Docs/ReelBrief/feedback/s/v.mp4"_s);
        QCOMPARE(brief::cliPath(u"\\\\?\\UNC\\srv\\share\\v.mp4"_s), u"//srv/share/v.mp4"_s);
#endif
    }

    void theCliOverrideIsTheOnlyCandidate()
    {
        QTemporaryDir dir;
        const QString fake = dir.filePath(u"my-cli"_s);
        (void)QFile(fake).open(QIODevice::WriteOnly);
        qputenv("REELBRIEF_CLI", fake.toLocal8Bit());
        QCOMPARE(brief::findCli(u"/nonexistent"_s), fake);
        // A wrong override is not silently replaced by another CLI.
        qputenv("REELBRIEF_CLI", dir.filePath(u"missing"_s).toLocal8Bit());
        QVERIFY(brief::findCli(dir.path()).isEmpty());
        qunsetenv("REELBRIEF_CLI");
    }

    void theCliIsFoundNextToTheAppThenOnThePath()
    {
        qunsetenv("REELBRIEF_CLI");
#ifdef Q_OS_WIN
        const QString exe = u"reelbrief-cli.exe"_s;
#else
        const QString exe = u"reelbrief-cli"_s;
#endif
        QTemporaryDir appDir;
        QTemporaryDir pathDir;
        const auto make = [](const QString &path) {
            QFile file(path);
            QVERIFY(file.open(QIODevice::WriteOnly));
            file.write("#!/bin/sh\n");
            file.close();
            QVERIFY(file.setPermissions(file.permissions() | QFileDevice::ExeOwner | QFileDevice::ExeUser));
        };
        const QByteArray oldPath = qgetenv("PATH");
        qputenv("PATH", pathDir.path().toLocal8Bit());
        QVERIFY(brief::findCli(appDir.path()).isEmpty());

        make(pathDir.filePath(exe));
        QCOMPARE(QFileInfo(brief::findCli(appDir.path())).canonicalFilePath(), QFileInfo(pathDir.filePath(exe)).canonicalFilePath());

        make(appDir.filePath(exe));
        QCOMPARE(QFileInfo(brief::findCli(appDir.path())).canonicalFilePath(), QFileInfo(appDir.filePath(exe)).canonicalFilePath());
        qputenv("PATH", oldPath);
    }

    // --- the receipt: what the app believes of a CLI run ------------------------------------------

private:
    // A finished run as the CLI leaves it: the recording, a new session folder with its FEEDBACK.md and a kept copy,
    // and the receipt. Each test breaks one thing.
    struct Run {
        QTemporaryDir root;
        QString project, source, session, report, kept, receipt;
        QString jobId = u"6f1c2d3e-0a1b-4c5d-8e9f-a0b1c2d3e4f5"_s; // what the CLI was given
        QStringList before;
        QDateTime start;
        QByteArray bytes = "twelve bytes";
        QString marker() const { return session + u"/"_s + QLatin1StringView(brief::kJobMarker); }

        void make()
        {
            project = root.filePath(u"docs"_s);
            source = root.filePath(u"tmp/rec.mp4"_s);
            session = project + u"/feedback/2026-12-08_09-05-07"_s;
            report = session + u"/FEEDBACK.md"_s;
            kept = session + u"/rec.mp4"_s;
            receipt = root.filePath(u"private/receipt.json"_s);
            write(source, bytes);
            before = brief::sessionFolders(project);
            start = QDateTime::currentDateTime();
            write(report, "# brief\n");
            write(session + u"/"_s + QLatin1StringView(brief::kJobMarker), jobId.toUtf8());
            write(kept, bytes);
            writeReceipt(object());
        }
        QJsonObject object() const
        {
            return {{u"version"_s, 2},       {u"job"_s, jobId},    {u"input"_s, source}, {u"session"_s, session},
                    {u"report"_s, report},   {u"video"_s, kept},
                    {u"prompt"_s, u"Read %1 and the images in %2/screenshots/."_s.arg(report, session)}};
        }
        void writeReceipt(const QJsonObject &object) const
        {
            write(receipt, QJsonDocument(object).toJson(QJsonDocument::Compact));
        }
        brief::Verdict verdict(bool wantVideo, bool separateAudio = false) const
        {
            brief::ReceiptCheck check;
            check.receiptFile = receipt;
            check.source = source;
            check.projectDir = project;
            check.sessionsBefore = before;
            check.jobStart = start;
            check.jobId = jobId;
            check.wantVideo = wantVideo;
            check.separateAudio = separateAudio;
            return brief::verifyReceipt(check);
        }
    };

private slots:

    void aReceiptOfAFinishedRunIsAccepted()
    {
        Run run;
        QVERIFY(run.root.isValid());
        run.make();
        const brief::Verdict plain = run.verdict(false);
        QVERIFY2(plain.complete, qPrintable(plain.why));
        QVERIFY(plain.notes);
        QCOMPARE(plain.receipt.report, run.report);
        QCOMPARE(plain.receipt.session, run.session);
        QVERIFY(plain.receipt.prompt.contains(run.session + u"/screenshots/"_s)); // the prompt is the receipt's
        const brief::Verdict withVideo = run.verdict(true);
        QVERIFY2(withVideo.complete, qPrintable(withVideo.why));
        QVERIFY(withVideo.notes && withVideo.video);
        QCOMPARE(withVideo.receipt.video, run.kept);
    }

    void aReceiptThatIsNotAGoodOneMakesNoNotes()
    {
        struct Case {
            const char *name;
            std::function<void(Run &, QJsonObject &)> spoil;
            bool rewriteReceipt = true; // false: the case writes the receipt file itself
        };
        const QList<Case> cases = {
            {"no receipt at all", [](Run &run, QJsonObject &) { QFile::remove(run.receipt); }, false},
            {"empty receipt", [](Run &run, QJsonObject &) { write(run.receipt, ""); }, false},
            {"not json", [](Run &run, QJsonObject &) { write(run.receipt, "report: yes"); }, false},
            {"not an object", [](Run &run, QJsonObject &) { write(run.receipt, "[1]"); }, false},
            {"an old version 1 receipt", [](Run &, QJsonObject &o) { o.insert(u"version"_s, 1); o.remove(u"job"_s); }},
            {"version 1 even with a job", [](Run &, QJsonObject &o) { o.insert(u"version"_s, 1); }},
            {"a newer version", [](Run &, QJsonObject &o) { o.insert(u"version"_s, 3); }},
            {"no job", [](Run &, QJsonObject &o) { o.remove(u"job"_s); }},
            {"the job is a number", [](Run &, QJsonObject &o) { o.insert(u"job"_s, 7); }},
            {"a blank job", [](Run &, QJsonObject &o) { o.insert(u"job"_s, u""_s); }},
            {"another job's id", [](Run &, QJsonObject &o) { o.insert(u"job"_s, u"another-job-id"_s); }},
            {"the job id with another case", [](Run &run, QJsonObject &o) { o.insert(u"job"_s, run.jobId.toUpper()); }},
            {"the session has no job file", [](Run &run, QJsonObject &) { QFile::remove(run.marker()); }},
            {"the job file is empty", [](Run &run, QJsonObject &) { write(run.marker(), ""); }},
            {"the job file holds another job's id", [](Run &run, QJsonObject &) { write(run.marker(), "another-job-id"); }},
            {"the job file ends in a newline", [](Run &run, QJsonObject &) { write(run.marker(), run.jobId.toUtf8() + "\n"); }},
            {"the job file holds only the start of the id", [](Run &run, QJsonObject &) { write(run.marker(), run.jobId.left(8).toUtf8()); }},
            {"the job file holds more than the id", [](Run &run, QJsonObject &) { write(run.marker(), run.jobId.toUtf8() + "x"); }},
            {"the job file is a folder", [](Run &run, QJsonObject &) {
                 QFile::remove(run.marker());
                 QVERIFY(QDir().mkpath(run.marker()));
             }},
            {"another run's fresh session, with this run's job and recording echoed",
             [](Run &run, QJsonObject &o) {
                 // The other run's own artifacts: a new session folder, its report, its kept copy, stamped with ITS job.
                 const QString other = run.project + u"/feedback/2026-12-08_09-05-08"_s;
                 write(other + u"/FEEDBACK.md"_s, "# someone else's brief\n");
                 write(other + u"/rec.mp4"_s, run.bytes);
                 write(other + u"/"_s + QLatin1StringView(brief::kJobMarker), "another-job-id");
                 o.insert(u"session"_s, other);
                 o.insert(u"report"_s, other + u"/FEEDBACK.md"_s);
                 o.insert(u"video"_s, other + u"/rec.mp4"_s);
             }},
#ifndef Q_OS_WIN
            {"the job file is a link to a file with the right id",
             [](Run &run, QJsonObject &) {
                 write(run.root.filePath(u"elsewhere/job"_s), run.jobId.toUtf8());
                 QFile::remove(run.marker());
                 QVERIFY(QFile::link(run.root.filePath(u"elsewhere/job"_s), run.marker()));
             }},
#endif
            {"version as text", [](Run &, QJsonObject &o) { o.insert(u"version"_s, u"1"_s); }},
            {"no version", [](Run &, QJsonObject &o) { o.remove(u"version"_s); }},
            {"no prompt", [](Run &, QJsonObject &o) { o.remove(u"prompt"_s); }},
            {"a blank prompt", [](Run &, QJsonObject &o) { o.insert(u"prompt"_s, u"  "_s); }},
            {"no report", [](Run &, QJsonObject &o) { o.remove(u"report"_s); }},
            {"the report is a number", [](Run &, QJsonObject &o) { o.insert(u"report"_s, 7); }},
            {"an empty FEEDBACK.md", [](Run &run, QJsonObject &) { write(run.report, ""); }},
            {"the report is gone", [](Run &run, QJsonObject &) { QFile::remove(run.report); }},
            {"for another recording",
             [](Run &run, QJsonObject &o) {
                 write(run.root.filePath(u"tmp/other.mp4"_s), "other");
                 o.insert(u"input"_s, run.root.filePath(u"tmp/other.mp4"_s));
             }},
            {"for a recording that does not exist", [](Run &run, QJsonObject &o) { o.insert(u"input"_s, run.root.filePath(u"tmp/none.mp4"_s)); }},
            {"for a relative recording path", [](Run &, QJsonObject &o) { o.insert(u"input"_s, u"rec.mp4"_s); }},
            {"the report is not named FEEDBACK.md",
             [](Run &run, QJsonObject &o) {
                 write(run.session + u"/OTHER.md"_s, "x");
                 o.insert(u"report"_s, run.session + u"/OTHER.md"_s);
             }},
            {"the report is not in the session", [](Run &run, QJsonObject &o) {
                 write(run.project + u"/feedback/2026-01-01/FEEDBACK.md"_s, "x");
                 o.insert(u"report"_s, run.project + u"/feedback/2026-01-01/FEEDBACK.md"_s);
             }},
            {"the session was there before the job", [](Run &run, QJsonObject &) { run.before << u"2026-12-08_09-05-07"_s; }},
            {"the session is deeper than feedback/",
             [](Run &run, QJsonObject &o) {
                 write(run.project + u"/feedback/a/b/FEEDBACK.md"_s, "x");
                 o.insert(u"session"_s, run.project + u"/feedback/a/b"_s);
                 o.insert(u"report"_s, run.project + u"/feedback/a/b/FEEDBACK.md"_s);
             }},
            {"the session is outside feedback/",
             [](Run &run, QJsonObject &o) {
                 write(run.root.filePath(u"elsewhere/s/FEEDBACK.md"_s), "x");
                 o.insert(u"session"_s, run.root.filePath(u"elsewhere/s"_s));
                 o.insert(u"report"_s, run.root.filePath(u"elsewhere/s/FEEDBACK.md"_s));
             }},
            {"the report was written before the job", [](Run &run, QJsonObject &) { run.start = run.start.addSecs(3600); }},
        };
        for (const Case &c : cases) {
            Run run;
            QVERIFY(run.root.isValid());
            run.make();
            QJsonObject object = run.object();
            c.spoil(run, object);
            if (c.rewriteReceipt)
                run.writeReceipt(object);
            const brief::Verdict v = run.verdict(false);
            QVERIFY2(!v.notes && !v.complete, c.name);
            QVERIFY2(!v.why.isEmpty(), c.name);
            QVERIFY2(!run.verdict(true).complete, c.name);
        }
    }

    void aKeptVideoThatIsNotTheRecordingsCompleteCopyInsideTheSessionIsNotKept()
    {
        struct Case {
            const char *name;
            std::function<void(Run &, QJsonObject &)> spoil;
        };
        const QList<Case> cases = {
            {"no kept video named", [](Run &, QJsonObject &o) { o.insert(u"video"_s, QJsonValue::Null); }},
            {"no kept video key", [](Run &, QJsonObject &o) { o.remove(u"video"_s); }},
            {"the kept video is a number", [](Run &, QJsonObject &o) { o.insert(u"video"_s, 3); }},
            {"the kept video is gone", [](Run &run, QJsonObject &) { QFile::remove(run.kept); }},
            {"the kept video is empty", [](Run &run, QJsonObject &) { write(run.kept, ""); }},
            {"the kept video is the length but other bytes", [](Run &run, QJsonObject &) { write(run.kept, QByteArray(run.bytes.size(), 'X')); }},
            {"the kept video is cut short", [](Run &run, QJsonObject &) { write(run.kept, run.bytes.left(5)); }},
            {"the kept video is longer", [](Run &run, QJsonObject &) { write(run.kept, run.bytes + "!"); }},
            {"the kept video is the recording itself", [](Run &run, QJsonObject &o) { o.insert(u"video"_s, run.source); }},
            {"the kept video is a folder", [](Run &run, QJsonObject &o) {
                 QVERIFY(QDir().mkpath(run.session + u"/folder.mp4"_s));
                 o.insert(u"video"_s, run.session + u"/folder.mp4"_s);
             }},
            {"the kept video is outside the session",
             [](Run &run, QJsonObject &o) {
                 write(run.root.filePath(u"elsewhere/kept.mp4"_s), run.bytes);
                 o.insert(u"video"_s, run.root.filePath(u"elsewhere/kept.mp4"_s));
             }},
            {"the kept video is in a neighbouring session",
             [](Run &run, QJsonObject &o) {
                 write(run.project + u"/feedback/other/kept.mp4"_s, run.bytes);
                 o.insert(u"video"_s, run.project + u"/feedback/other/kept.mp4"_s);
             }},
            {"the kept video climbs out of the session",
             [](Run &run, QJsonObject &o) {
                 write(run.project + u"/feedback/kept.mp4"_s, run.bytes);
                 o.insert(u"video"_s, run.session + u"/../kept.mp4"_s);
             }},
#ifndef Q_OS_WIN
            {"the kept video is a link to the recording",
             [](Run &run, QJsonObject &o) {
                 QVERIFY(QFile::link(run.source, run.session + u"/link.mp4"_s));
                 o.insert(u"video"_s, run.session + u"/link.mp4"_s);
             }},
            {"the kept video is a link to an identical copy elsewhere",
             [](Run &run, QJsonObject &o) {
                 write(run.root.filePath(u"elsewhere/kept.mp4"_s), run.bytes);
                 QVERIFY(QFile::link(run.root.filePath(u"elsewhere/kept.mp4"_s), run.session + u"/link.mp4"_s));
                 o.insert(u"video"_s, run.session + u"/link.mp4"_s);
             }},
#endif
            {"the kept video is a hard link to the recording",
             [](Run &run, QJsonObject &o) {
                 QVERIFY(makeHardLink(run.source, run.session + u"/hard.mp4"_s));
                 o.insert(u"video"_s, run.session + u"/hard.mp4"_s);
             }},
        };
        for (const Case &c : cases) {
            Run run;
            QVERIFY(run.root.isValid());
            run.make();
            QJsonObject object = run.object();
            c.spoil(run, object);
            run.writeReceipt(object);
            const brief::Verdict v = run.verdict(true);
            QVERIFY2(v.notes, c.name); // the notes themselves are fine ...
            QVERIFY2(!v.video && !v.complete && !v.why.isEmpty(), c.name); // ... but the recording must stay
            // Without Brief + Video nobody asks for a kept video.
            QVERIFY2(run.verdict(false).complete, c.name);
        }
    }

    void sameFileMeansTheSameFileNotTheSameText()
    {
        QTemporaryDir root;
        QVERIFY(root.isValid());
        const QString file = root.filePath(u"a/rec.mp4"_s);
        write(file, "bytes");
        QVERIFY(brief::sameFile(file, file));
        // Another spelling: a detour through a sibling folder, and a relative path.
        QVERIFY(QDir().mkpath(root.filePath(u"b"_s)));
        QVERIFY(brief::sameFile(file, root.filePath(u"b/../a/rec.mp4"_s)));
        QVERIFY(brief::sameFile(file, QDir::toNativeSeparators(file)));
        const QString here = QDir::currentPath();
        QVERIFY(QDir::setCurrent(root.path()));
        const bool relative = brief::sameFile(u"a/rec.mp4"_s, file);
        QDir::setCurrent(here);
        QVERIFY(relative);
#ifdef Q_OS_WIN
        QVERIFY(brief::sameFile(file, file.toUpper()));
        QVERIFY(brief::sameFile(file, QString(file).replace(u'/', u'\\')));
#endif
        // A hard link is the file; an identical copy is not.
        const QString hard = root.filePath(u"b/hard.mp4"_s);
        QVERIFY(makeHardLink(file, hard));
        QVERIFY(brief::sameFile(file, hard));
        const QString copy = root.filePath(u"b/copy.mp4"_s);
        QVERIFY(QFile::copy(file, copy));
        QVERIFY(!brief::sameFile(file, copy));
        // A folder is a folder; something that is not there is no file at all.
        QVERIFY(brief::sameFile(root.filePath(u"a"_s), root.filePath(u"b/../a"_s)));
        QVERIFY(!brief::sameFile(root.filePath(u"a"_s), root.filePath(u"b"_s)));
        QVERIFY(!brief::sameFile(file, root.filePath(u"a/none.mp4"_s)));
        QVERIFY(!brief::sameFile(root.filePath(u"a/none.mp4"_s), root.filePath(u"a/none.mp4"_s)));
        QVERIFY(!brief::sameFile(QString(), QString()));
    }

    // The packaged app names its recording by a virtualized path, the CLI by the real one: another spelling of the
    // same file is the recording, another file is not.
    void aReceiptNamingTheRecordingByAnotherSpellingIsAccepted()
    {
        Run run;
        QVERIFY(run.root.isValid());
        run.make();
        QJsonObject object = run.object();
        object.insert(u"input"_s, run.root.filePath(u"tmp/../tmp/./rec.mp4"_s));
        run.writeReceipt(object);
        const brief::Verdict spelled = run.verdict(true);
        QVERIFY2(spelled.complete, qPrintable(spelled.why));

        // The same bytes under another name are another file.
        write(run.root.filePath(u"tmp/copy.mp4"_s), run.bytes);
        object.insert(u"input"_s, run.root.filePath(u"tmp/copy.mp4"_s));
        run.writeReceipt(object);
        QVERIFY(!run.verdict(false).notes);

        // A hard link is the recording itself: the same file under a second name.
        QVERIFY(makeHardLink(run.source, run.root.filePath(u"tmp/hard.mp4"_s)));
        object.insert(u"input"_s, run.root.filePath(u"tmp/hard.mp4"_s));
        run.writeReceipt(object);
        QVERIFY(run.verdict(false).complete);
    }

    // A phone's microphone file goes to the CLI with --audio: the kept video is then the combined .mov, a new file whose
    // bytes are not the recording's. It still has to be a real file inside the session that is not the recording.
    void aKeptVideoThatCombinesTheSeparateAudioIsAcceptedWithoutByteEquality()
    {
        Run run;
        QVERIFY(run.root.isValid());
        run.make();
        write(run.kept, QByteArray("a different, longer combined movie"));
        QVERIFY(!run.verdict(true).complete); // the plain check wants the recording's own bytes ...
        const brief::Verdict v = run.verdict(true, /*separateAudio*/ true);
        QVERIFY2(v.complete, qPrintable(v.why)); // ... the combined one does not
        QVERIFY(v.notes && v.video);

        struct Case {
            const char *name;
            std::function<void(Run &, QJsonObject &)> spoil;
        };
        const QList<Case> cases = {
            {"no kept video named", [](Run &, QJsonObject &o) { o.insert(u"video"_s, QJsonValue::Null); }},
            {"the kept video is gone", [](Run &run, QJsonObject &) { QFile::remove(run.kept); }},
            {"the kept video is empty", [](Run &run, QJsonObject &) { write(run.kept, ""); }},
            {"the kept video is the recording itself", [](Run &run, QJsonObject &o) { o.insert(u"video"_s, run.source); }},
            {"the kept video is a folder", [](Run &run, QJsonObject &o) {
                 QVERIFY(QDir().mkpath(run.session + u"/folder.mov"_s));
                 o.insert(u"video"_s, run.session + u"/folder.mov"_s);
             }},
            {"the kept video is outside the session",
             [](Run &run, QJsonObject &o) {
                 write(run.root.filePath(u"elsewhere/kept.mov"_s), QByteArray("combined"));
                 o.insert(u"video"_s, run.root.filePath(u"elsewhere/kept.mov"_s));
             }},
#ifndef Q_OS_WIN
            {"the kept video is a link to the recording",
             [](Run &run, QJsonObject &o) {
                 QVERIFY(QFile::link(run.source, run.session + u"/link.mov"_s));
                 o.insert(u"video"_s, run.session + u"/link.mov"_s);
             }},
            {"the kept video is a hard link to the recording",
             [](Run &run, QJsonObject &o) {
                 QVERIFY(::link(QFile::encodeName(run.source).constData(), QFile::encodeName(run.session + u"/hard.mov"_s).constData()) == 0);
                 o.insert(u"video"_s, run.session + u"/hard.mov"_s);
             }},
#endif
        };
        for (const Case &c : cases) {
            Run broken;
            QVERIFY(broken.root.isValid());
            broken.make();
            write(broken.kept, QByteArray("a different, longer combined movie"));
            QJsonObject object = broken.object();
            c.spoil(broken, object);
            broken.writeReceipt(object);
            const brief::Verdict bad = broken.verdict(true, true);
            QVERIFY2(bad.notes, c.name);
            QVERIFY2(!bad.video && !bad.complete && !bad.why.isEmpty(), c.name);
        }
    }

    void aVerificationThatIsStoppedIsNeverComplete()
    {
        Run run;
        QVERIFY(run.root.isValid());
        run.make();
        std::atomic_bool stop(false);
        const auto verdict = [&](bool wantVideo) {
            brief::ReceiptCheck check;
            check.receiptFile = run.receipt;
            check.source = run.source;
            check.projectDir = run.project;
            check.sessionsBefore = run.before;
            check.jobStart = run.start;
            check.jobId = run.jobId;
            check.wantVideo = wantVideo;
            check.stop = &stop;
            return brief::verifyReceipt(check);
        };
        QVERIFY(verdict(true).complete);
        stop = true;
        for (const bool wantVideo : {false, true}) {
            const brief::Verdict v = verdict(wantVideo);
            QVERIFY(!v.complete);
            QVERIFY(!v.notes);
        }
    }

    void stoppingTheByteComparisonReturnsPromptlyAndKeepsNothingComplete()
    {
#ifdef Q_OS_WIN
        QSKIP("needs sparse files");
#else
        // Two identical 2 GiB sparse files: reading them takes seconds, so the verdict can only come early if the
        // comparison looks at the flag between chunks.
        Run run;
        QVERIFY(run.root.isValid());
        run.make();
        constexpr qint64 kSize = qint64(2) << 30;
        for (const QString &path : {run.source, run.kept}) {
            QFile file(path);
            QVERIFY(file.open(QIODevice::WriteOnly | QIODevice::Truncate));
            if (!file.resize(kSize))
                QSKIP("this file system cannot make big sparse files");
        }
        std::atomic_bool stop(false);
        std::atomic_bool started(false);
        brief::Verdict v;
        QElapsedTimer timer;
        std::thread worker([&] {
            brief::ReceiptCheck check;
            check.receiptFile = run.receipt;
            check.source = run.source;
            check.projectDir = run.project;
            check.sessionsBefore = run.before;
            check.jobStart = run.start;
            check.jobId = run.jobId;
            check.wantVideo = true;
            check.stop = &stop;
            started = true;
            v = brief::verifyReceipt(check);
        });
        while (!started)
            QThread::msleep(1);
        QThread::msleep(30);
        timer.start();
        stop = true;
        worker.join();
        QVERIFY2(timer.elapsed() < 1500, qPrintable(QString::number(timer.elapsed())));
        QVERIFY(!v.complete);
        QVERIFY(!v.video);
#endif
    }

    void aKeptVideoIsComparedToTheLastByte()
    {
        // Longer than the chunks the comparison reads in; the only difference is in the last byte.
        Run run;
        QVERIFY(run.root.isValid());
        run.bytes = QByteArray(3 * (1 << 20) + 5, 'a');
        run.make();
        QVERIFY2(run.verdict(true).complete, qPrintable(run.verdict(true).why));
        QByteArray other = run.bytes;
        other[other.size() - 1] = 'b';
        write(run.kept, other);
        QVERIFY(!run.verdict(true).complete);
        other = run.bytes;
        other[1 << 20] = 'b'; // first byte of the second chunk
        write(run.kept, other);
        QVERIFY(!run.verdict(true).complete);
        // A whole number of chunks, too.
        run.bytes = QByteArray(2 * (1 << 20), 'a');
        write(run.source, run.bytes);
        write(run.kept, run.bytes);
        QVERIFY(run.verdict(true).complete);
    }

    void aReceiptThatIsALinkIsNotRead()
    {
#ifdef Q_OS_WIN
        QSKIP("links are Unix");
#else
        Run run;
        QVERIFY(run.root.isValid());
        run.make();
        const QString real = run.root.filePath(u"private/real.json"_s);
        QVERIFY(QFile::rename(run.receipt, real));
        QVERIFY(QFile::link(real, run.receipt));
        QVERIFY(!run.verdict(false).notes);
#endif
    }

    // --- is the report the one this job made? ---------------------------------------------------

    static void write(const QString &path, const QByteArray &data = "x")
    {
        QVERIFY(QDir().mkpath(QFileInfo(path).absolutePath()));
        QFile file(path);
        QVERIFY(file.open(QIODevice::WriteOnly));
        file.write(data);
    }

    void aNewSessionReportCounts()
    {
        QTemporaryDir project;
        QVERIFY(project.isValid());
        write(project.filePath(u"feedback/old/FEEDBACK.md"_s));
        const QStringList before = brief::sessionFolders(project.path());
        QCOMPARE(before, QStringList{u"old"_s});
        const QDateTime start = QDateTime::currentDateTime();
        const QString report = project.filePath(u"feedback/new/FEEDBACK.md"_s);
        write(report);
        QVERIFY(brief::reportIsFromThisJob(project.path(), report, before, start));
    }

    void aReportThatIsNotThisJobsDoesNotCount()
    {
        QTemporaryDir project;
        QVERIFY(project.isValid());
        const QString old = project.filePath(u"feedback/old/FEEDBACK.md"_s);
        write(old);
        const QStringList before = brief::sessionFolders(project.path());
        const QDateTime start = QDateTime::currentDateTime();
        write(project.filePath(u"feedback/new/FEEDBACK.md"_s));
        const auto counts = [&](const QString &report, const QStringList &seen = {}, const QDateTime &from = {}) {
            return brief::reportIsFromThisJob(project.path(), report, seen.isEmpty() ? before : seen, from.isNull() ? start : from);
        };
        QVERIFY(counts(project.filePath(u"feedback/new/FEEDBACK.md"_s)));

        QVERIFY(!counts(QString()));                                            // nothing reported
        QVERIFY(!counts(project.filePath(u"feedback/missing/FEEDBACK.md"_s)));  // not there
        QVERIFY(!counts(old));                                                  // a session from before the job
        QVERIFY(!counts(project.filePath(u"feedback/new/OTHER.md"_s)));         // not the report
        write(project.filePath(u"elsewhere/s/FEEDBACK.md"_s));
        QVERIFY(!counts(project.filePath(u"elsewhere/s/FEEDBACK.md"_s)));       // not under feedback/
        write(project.filePath(u"feedback/deep/er/FEEDBACK.md"_s));
        QVERIFY(!counts(project.filePath(u"feedback/deep/er/FEEDBACK.md"_s)));  // not directly under it
        // Written before the job began (clock slack is 2 s).
        QVERIFY(!counts(project.filePath(u"feedback/new/FEEDBACK.md"_s), {}, start.addSecs(3600)));
        QVERIFY(counts(project.filePath(u"feedback/new/FEEDBACK.md"_s), {}, start.addSecs(-3600)));

#ifndef Q_OS_WIN
        // `latest` is a way to the newest session, never a session of its own, even when that one is new.
        QVERIFY(QFile::link(project.filePath(u"feedback/new"_s), project.filePath(u"feedback/latest"_s)));
        QVERIFY(!counts(project.filePath(u"feedback/latest/FEEDBACK.md"_s)));
        // A session folder that is only a link, and a report that is only a link.
        QVERIFY(QFile::link(project.filePath(u"feedback/new"_s), project.filePath(u"feedback/linked"_s)));
        QVERIFY(!counts(project.filePath(u"feedback/linked/FEEDBACK.md"_s)));
        QVERIFY(QDir().mkpath(project.filePath(u"feedback/third"_s)));
        QVERIFY(QFile::link(old, project.filePath(u"feedback/third/FEEDBACK.md"_s)));
        QVERIFY(!counts(project.filePath(u"feedback/third/FEEDBACK.md"_s)));
#endif
    }

    void cancelStopsTheCliAndItsChildren()
    {
#ifdef Q_OS_WIN
        QSKIP("process groups are Unix");
#else
        if (QStandardPaths::findExecutable(u"sh"_s).isEmpty())
            QSKIP("needs sh");
        QTemporaryDir dir;
        QVERIFY(dir.isValid());
        // A CLI that starts a child and ignores SIGTERM, like a wedged one.
        const QString script = dir.filePath(u"cli.sh"_s);
        write(script, "#!/bin/sh\ntrap '' TERM\nsh -c 'echo $$ > \"$1\"; trap \"\" TERM; exec sleep 60' sh \"$0.child\" &\nwhile :; do sleep 1; done\n");
        QVERIFY(QFile::setPermissions(script, QFile::ReadOwner | QFile::WriteOwner | QFile::ExeOwner));
        BriefRunner runner;
        QSignalSpy finished(&runner, &BriefRunner::finished);
        brief::Job job;
        job.cli = script;
        job.video = dir.filePath(u"v.mp4"_s);
        job.projectDir = dir.path();
        runner.start(job);
        QTRY_VERIFY_WITH_TIMEOUT(QFileInfo::exists(script + u".child"_s) && QFileInfo(script + u".child"_s).size() > 0, 10000);
        QFile childFile(script + u".child"_s);
        QVERIFY(childFile.open(QIODevice::ReadOnly));
        const qint64 child = childFile.readAll().trimmed().toLongLong();
        QVERIFY(child > 1);
        QVERIFY(runner.running());

        QElapsedTimer timer;
        timer.start();
        runner.cancel();
        QTRY_COMPARE_WITH_TIMEOUT(finished.count(), 1, 15000);
        QVERIFY(timer.elapsed() < BriefRunner::kGraceMs + 5000);
        QVERIFY(!finished.first().at(0).toBool()); // not a success
        QVERIFY(runner.wasCancelled());
        QVERIFY(!runner.running());
        // The child that ignored SIGTERM went with the group.
        QTRY_VERIFY_WITH_TIMEOUT(processIsGone(child), 5000);
#endif
    }

    void aSessionKnowsItsNotesFlagsAndPictures()
    {
        QTemporaryDir dir;
        QVERIFY(dir.isValid());
        QVERIFY(!brief::sessionStats(dir.path()).valid); // no session.json
        const QJsonObject shotA{{u"imagePath"_s, u"screenshots/a.png"_s}, {u"beforeImagePath"_s, u"screenshots/a-before.png"_s}};
        const QJsonObject shotB{{u"imagePath"_s, u"screenshots/a.png"_s}}; // the same picture, reused by another note
        const QJsonArray notes{
            QJsonObject{{u"index"_s, 1}, {u"isFlagged"_s, true}, {u"shots"_s, QJsonArray{shotA}}},
            QJsonObject{{u"index"_s, 2}, {u"shots"_s, QJsonArray{shotB}}},
            QJsonObject{{u"index"_s, 3}, {u"isRemoved"_s, true}, {u"isFlagged"_s, true},
                        {u"shots"_s, QJsonArray{QJsonObject{{u"imagePath"_s, u"screenshots/gone.png"_s}}}}},
        };
        write(dir.filePath(u"session.json"_s), QJsonDocument(QJsonObject{{u"notes"_s, notes}}).toJson());
        const brief::SessionStats stats = brief::sessionStats(dir.path());
        QVERIFY(stats.valid);
        QCOMPARE(stats.notes, 2);     // the removed one does not count
        QCOMPARE(stats.flagged, 1);
        QCOMPARE(stats.images, 2);    // a.png and a-before.png, once each
        write(dir.filePath(u"session.json"_s), "not json");
        QVERIFY(!brief::sessionStats(dir.path()).valid);
    }

    void folderDefaultsAreReelBriefFoldersInTheUsersDirectories()
    {
        QStandardPaths::setTestModeEnabled(true);
        QVERIFY(brief::defaultSaveFolder().endsWith(u"/ReelBrief"));
        QVERIFY(brief::defaultVideosFolder().endsWith(u"/ReelBrief"));
        QVERIFY(brief::defaultSaveFolder() != brief::defaultVideosFolder());
        QStandardPaths::setTestModeEnabled(false);
    }

    void progressJsonFlagAndParser()
    {
        brief::Job job;
        job.video = u"/rec/a.mp4"_s;
        job.projectDir = u"/docs/p"_s;
        job.progressJson = true;
        job.keepVideo = true;
        const QStringList args = brief::cliArguments(job);
        QVERIFY(args.contains(u"--progress-json"_s));
        QCOMPARE(args.mid(args.size() - 2), (QStringList{u"--keep-video"_s, u"--keep-copy"_s}));

        const auto parsed = brief::parseProgressLine(
            R"(REELBRIEF_PROGRESS:{"step":2,"total":4,"title":"Scanning recording","detail":"Looking for screen changes..."})");
        QVERIFY(parsed.has_value());
        QCOMPARE(parsed->step, 2);
        QCOMPARE(parsed->total, 4);
        QCOMPARE(parsed->title, u"Scanning recording"_s);
        QCOMPARE(parsed->detail, u"Looking for screen changes..."_s);

        QVERIFY(!brief::parseProgressLine("[reelbrief-cli] Scanning...").has_value());
        QVERIFY(!brief::parseProgressLine("REELBRIEF_PROGRESS:not json").has_value());
        QVERIFY(!brief::parseProgressLine(R"(REELBRIEF_PROGRESS:{"step":0,"total":4,"title":"X"})").has_value());
    }

    void uniqueVideoFilePathAvoidsSrtCollisions()
    {
        QTemporaryDir dir;
        QVERIFY(dir.isValid());
        write(dir.filePath(u"ReelBrief_2026-12-30_10-00-00.srt"_s), "old subs");
        const QString picked = brief::uniqueVideoFilePath(dir.path(), u"ReelBrief_2026-12-30_10-00-00.mp4"_s);
        QCOMPARE(QFileInfo(picked).fileName(), u"ReelBrief_2026-12-30_10-00-00_2.mp4"_s);
    }

    void subtitleRunnerHandlesAllOutcomesAndCancel()
    {
        subtitles::Job job;
        job.video = u"/v/clip.mp4"_s;
        job.audio = u"/v/mic.wav"_s;
        job.language = u"en"_s;
        QCOMPARE(subtitles::cliArguments(job),
                 (QStringList{u"subtitles"_s, u"/v/clip.mp4"_s, u"--audio"_s, u"/v/mic.wav"_s, u"--language"_s, u"en"_s}));

        QCOMPARE(subtitles::parseResult(R"({"version":1,"outcome":"written","path":"/v/clip.srt"})", {}, 0, false, false).outcome,
                 subtitles::Outcome::Written);
        QCOMPARE(subtitles::parseResult(R"({"version":1,"outcome":"noSpeech"})", {}, 0, false, false).outcome,
                 subtitles::Outcome::NoSpeech);
        QCOMPARE(subtitles::parseResult(R"({"version":1,"outcome":"noMicrophone"})", {}, 0, false, false).outcome,
                 subtitles::Outcome::NoMicrophone);
        const auto missing = subtitles::parseResult(R"({"version":1,"outcome":"toolsMissing","tool":"whisper-cli"})", {}, 0, false, false);
        QCOMPARE(missing.outcome, subtitles::Outcome::ToolsMissing);
        QCOMPARE(missing.tool, u"whisper-cli"_s);
        QCOMPARE(subtitles::parseResult(R"({"version":1,"outcome":"alreadyExists","path":"/v/clip.srt"})", {}, 0, false, false).outcome,
                 subtitles::Outcome::AlreadyExists);
        QCOMPARE(subtitles::parseResult({}, "boom\n", 1, false, false).outcome, subtitles::Outcome::Failed);
        QCOMPARE(subtitles::parseResult({}, {}, 0, false, true).outcome, subtitles::Outcome::Cancelled);

        // End-to-end against fake_cli.h
        QTemporaryDir dir;
        QVERIFY(dir.isValid());
        qputenv("REELBRIEF_FAKE_CLI_DIR", dir.path().toLocal8Bit());
        const auto cleanup = qScopeGuard([] { qunsetenv("REELBRIEF_FAKE_CLI_DIR"); });
        const QString video = dir.filePath(u"clip.mp4"_s);
        write(video, "mp4");
        subtitles::Job runJob{QCoreApplication::applicationFilePath(), video, {}, {}};

        for (const auto &entry : QList<QPair<QString, subtitles::Outcome>>{
                 {u"written"_s, subtitles::Outcome::Written},
                 {u"noSpeech"_s, subtitles::Outcome::NoSpeech},
                 {u"noMicrophone"_s, subtitles::Outcome::NoMicrophone},
                 {u"toolsMissing"_s, subtitles::Outcome::ToolsMissing},
                 {u"alreadyExists"_s, subtitles::Outcome::AlreadyExists},
                 {u"fail"_s, subtitles::Outcome::Failed}}) {
            write(dir.filePath(u"subtitles-outcome"_s), entry.first.toUtf8());
            SubtitleRunner runner;
            QSignalSpy done(&runner, &SubtitleRunner::finished);
            runner.start(runJob);
            QTRY_COMPARE_WITH_TIMEOUT(done.count(), 1, 10000);
            const auto res = done.first().at(1).value<subtitles::Result>();
            QCOMPARE(res.outcome, entry.second);
        }
        QVERIFY(QFileInfo::exists(dir.filePath(u"clip.srt"_s)));

        // Verify private per-job temp dir is passed and removed after cancel (plus grandchild killed).
        write(dir.filePath(u"subtitles-outcome"_s), "hang");
        QFile::remove(dir.filePath(u"subtitles-tmpdir.txt"_s));
        QFile::remove(dir.filePath(u"subtitles-child.pid"_s));
        SubtitleRunner runner;
        QSignalSpy done(&runner, &SubtitleRunner::finished);
        runner.start(runJob);
        QTRY_VERIFY_WITH_TIMEOUT(QFileInfo::exists(dir.filePath(u"subtitles-child.pid"_s)), 10000);
        QFile tmpFile(dir.filePath(u"subtitles-tmpdir.txt"_s));
        QVERIFY(tmpFile.open(QIODevice::ReadOnly));
        const QString privateTmp = QString::fromUtf8(tmpFile.readAll()).trimmed();
        QVERIFY(!privateTmp.isEmpty());
        QVERIFY(QFileInfo(privateTmp).isDir());
        QFile pidFile(dir.filePath(u"subtitles-child.pid"_s));
        QVERIFY(pidFile.open(QIODevice::ReadOnly));
        const qint64 childPid = pidFile.readAll().trimmed().toLongLong();
        QVERIFY(childPid > 0);
        runner.cancel();
        QTRY_COMPARE_WITH_TIMEOUT(done.count(), 1, 15000);
        QCOMPARE(done.first().at(1).value<subtitles::Result>().outcome, subtitles::Outcome::Cancelled);
        QTRY_VERIFY_WITH_TIMEOUT(processIsGone(childPid), 5000);
        QVERIFY(!QFileInfo::exists(privateTmp));
    }

#ifdef Q_OS_WIN
    void cancelBriefKillsGrandchildAndRemovesTempDirOnWindows()
    {
        QTemporaryDir dir;
        QVERIFY(dir.isValid());
        qputenv("REELBRIEF_FAKE_CLI_DIR", dir.path().toLocal8Bit());
        const auto cleanup = qScopeGuard([] { qunsetenv("REELBRIEF_FAKE_CLI_DIR"); });
        write(dir.filePath(u"mode"_s), "hang");
        brief::Job job;
        job.cli = QCoreApplication::applicationFilePath();
        job.video = dir.filePath(u"v.mp4"_s);
        job.projectDir = dir.path();

        BriefRunner runner;
        QSignalSpy finished(&runner, &BriefRunner::finished);
        runner.start(job);
        QTRY_VERIFY_WITH_TIMEOUT(QFileInfo::exists(dir.filePath(u"child.pid"_s)), 10000);
        QFile tmpFile(dir.filePath(u"brief-tmpdir.txt"_s));
        QVERIFY(tmpFile.open(QIODevice::ReadOnly));
        const QString privateTmp = QString::fromUtf8(tmpFile.readAll()).trimmed();
        QVERIFY(!privateTmp.isEmpty());
        QVERIFY(QFileInfo(privateTmp).isDir());
        QFile pidFile(dir.filePath(u"child.pid"_s));
        QVERIFY(pidFile.open(QIODevice::ReadOnly));
        const qint64 childPid = pidFile.readAll().trimmed().toLongLong();
        QVERIFY(childPid > 0);

        runner.cancel();
        QTRY_COMPARE_WITH_TIMEOUT(finished.count(), 1, 15000);
        QVERIFY(!finished.first().at(0).toBool());
        QVERIFY(runner.wasCancelled());
        QTRY_VERIFY_WITH_TIMEOUT(processIsGone(childPid), 5000);
        QVERIFY(!QFileInfo::exists(privateTmp));
    }
#else
    void crashedCliKillsLingeringWorkerGroup()
    {
        QTemporaryDir dir;
        QVERIFY(dir.isValid());
        const QString pidPath = dir.filePath(u"worker.pid"_s);
        const QString script = dir.filePath(u"crash-cli.sh"_s);
        write(script, QByteArray("#!/bin/sh\nsleep 30 &\necho $! > \"") + pidPath.toUtf8() + "\"\nexit 2\n");
        QVERIFY(QFile::setPermissions(script, QFile::permissions(script) | QFileDevice::ExeOwner | QFileDevice::ExeUser));

        brief::Job job;
        job.cli = script;
        job.video = dir.filePath(u"v.mp4"_s);
        job.projectDir = dir.filePath(u"p"_s);
        BriefRunner runner;
        QSignalSpy done(&runner, &BriefRunner::finished);
        runner.start(job);
        QTRY_COMPARE_WITH_TIMEOUT(done.count(), 1, 10000);
        QVERIFY(!done.first().at(0).toBool());
        QTRY_VERIFY_WITH_TIMEOUT(QFileInfo::exists(pidPath), 5000);
        QFile pidFile(pidPath);
        QVERIFY(pidFile.open(QIODevice::ReadOnly));
        const qint64 workerPid = pidFile.readAll().trimmed().toLongLong();
        QVERIFY(workerPid > 0);
        QTRY_VERIFY_WITH_TIMEOUT(processIsGone(workerPid), 5000);
    }
#endif
};

int main(int argc, char *argv[])
{
    if (fakecli::active())
        return fakecli::run(argc, argv);
    QCoreApplication app(argc, argv);
    BriefTests tests;
    return QTest::qExec(&tests, argc, argv);
}
#include "brief_tests.moc"
