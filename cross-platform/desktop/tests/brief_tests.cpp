// The brief runner's pure parts: the reelbrief-cli arguments, the events.json the app writes for it, the video
// file name, how the CLI's receipt is checked, and where the CLI is looked for. No process is started (but the cancel).
#include "briefrunner.h"
#include "process_helpers.h"

#include <QDir>
#include <QFile>
#include <QJsonArray>
#include <QJsonDocument>
#include <QJsonObject>
#include <QTemporaryDir>
#include <QSignalSpy>
#include <QtTest>

#include <functional>

#ifndef Q_OS_WIN
#include <unistd.h>
#endif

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
        job.startEpochMs = 1765000000123;
        QCOMPARE(brief::cliArguments(job),
                 (QStringList{u"/rec/a.mp4"_s, u"--project"_s, u"/docs/ReelBrief"_s, u"--start-epoch"_s,
                              u"1765000000.123"_s, u"--events"_s, u"/rec/a.events.json"_s, u"--receipt"_s,
                              u"/tmp/r1/receipt.json"_s}));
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
        QStringList before;
        QDateTime start;
        QByteArray bytes = "twelve bytes";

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
            write(kept, bytes);
            writeReceipt(object());
        }
        QJsonObject object() const
        {
            return {{u"version"_s, 1},       {u"input"_s, source}, {u"session"_s, session}, {u"report"_s, report},
                    {u"video"_s, kept},      {u"prompt"_s, u"Read %1 and the images in %2/screenshots/."_s.arg(report, session)}};
        }
        void writeReceipt(const QJsonObject &object) const
        {
            write(receipt, QJsonDocument(object).toJson(QJsonDocument::Compact));
        }
        brief::Verdict verdict(bool wantVideo) const
        {
            brief::ReceiptCheck check;
            check.receiptFile = receipt;
            check.source = source;
            check.projectDir = project;
            check.sessionsBefore = before;
            check.jobStart = start;
            check.wantVideo = wantVideo;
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
            {"another version", [](Run &, QJsonObject &o) { o.insert(u"version"_s, 2); }},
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
            {"the kept video is a hard link to the recording",
             [](Run &run, QJsonObject &o) {
                 QVERIFY(::link(QFile::encodeName(run.source).constData(), QFile::encodeName(run.session + u"/hard.mp4"_s).constData()) == 0);
                 o.insert(u"video"_s, run.session + u"/hard.mp4"_s);
             }},
#endif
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

    void folderDefaultsAreReelBriefFoldersInTheUsersDirectories()
    {
        QStandardPaths::setTestModeEnabled(true);
        QVERIFY(brief::defaultSaveFolder().endsWith(u"/ReelBrief"));
        QVERIFY(brief::defaultVideosFolder().endsWith(u"/ReelBrief"));
        QVERIFY(brief::defaultSaveFolder() != brief::defaultVideosFolder());
        QStandardPaths::setTestModeEnabled(false);
    }
};

QTEST_GUILESS_MAIN(BriefTests)
#include "brief_tests.moc"
