// The brief runner's pure parts: the reelbrief-cli arguments, the events.json the app writes for it, the video
// file name, the CLI's output lines, and where the CLI is looked for. No process is started.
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
        job.startEpochMs = 1765000000123;
        QCOMPARE(brief::cliArguments(job),
                 (QStringList{u"/rec/a.mp4"_s, u"--project"_s, u"/docs/ReelBrief"_s, u"--start-epoch"_s,
                              u"1765000000.123"_s, u"--events"_s, u"/rec/a.events.json"_s}));
    }

    void keepVideoIsOnlyAddedWhenAsked()
    {
        brief::Job job;
        job.video = u"a.mp4"_s;
        job.projectDir = u"p"_s;
        QVERIFY(!brief::cliArguments(job).contains(u"--keep-video"));
        job.keepVideo = true;
        QCOMPARE(brief::cliArguments(job).last(), u"--keep-video"_s);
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

    void cliOutputGivesTheReportAndTheKeptVideo()
    {
        const brief::Output out = brief::parseCliOutput(
            u"Session ID: 2026-12-08_09-05-07\nNotes: 3 (1 flagged) · Images: 4\nReport: /docs/ReelBrief/feedback/s/FEEDBACK.md\n"
            "Latest: /docs/ReelBrief/feedback/latest\nVideo:  /docs/ReelBrief/feedback/s/ReelBrief_s.mp4\n\nAI Prompt:\nReport: not this one\n"_s);
        QCOMPARE(out.videoPath, u"/docs/ReelBrief/feedback/s/ReelBrief_s.mp4"_s);
        // The first one counts: the AI prompt that follows is free text.
        QCOMPARE(out.reportPath, u"/docs/ReelBrief/feedback/s/FEEDBACK.md"_s);
    }

    void cliOutputWithoutLinesIsEmpty()
    {
        const brief::Output out = brief::parseCliOutput(u"Session ID: x\n"_s);
        QVERIFY(out.reportPath.isEmpty() && out.videoPath.isEmpty());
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

    void cliOutputGivesTheAiPrompt()
    {
        const brief::Output out = brief::parseCliOutput(
            u"Session ID: s\nReport: /docs/feedback/s/FEEDBACK.md\n\nAI Prompt:\nRead /docs/feedback/s/FEEDBACK.md.\n"
            "Video: /not/a/video.mp4\nSecond paragraph.\n"_s);
        QCOMPARE(out.prompt, u"Read /docs/feedback/s/FEEDBACK.md.\nVideo: /not/a/video.mp4\nSecond paragraph."_s);
        // What the prompt says is no path: there is no kept video here.
        QVERIFY(out.videoPath.isEmpty());
        QVERIFY(brief::parseCliOutput(u"Report: /x/FEEDBACK.md\n"_s).prompt.isEmpty());
    }

    void cliPathsComeBackWithForwardSlashes()
    {
        // Windows prints native separators; the app compares and shows the same slashes everywhere.
        const brief::Output out = brief::parseCliOutput(
            u"Report: C:/Docs/ReelBrief//feedback/./s/FEEDBACK.md\nVideo:  C:\\Docs\\ReelBrief\\feedback\\s\\v.mp4\n"_s);
        QCOMPARE(out.reportPath, u"C:/Docs/ReelBrief/feedback/s/FEEDBACK.md"_s);
#ifdef Q_OS_WIN
        QCOMPARE(out.videoPath, u"C:/Docs/ReelBrief/feedback/s/v.mp4"_s);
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

    void aKeptVideoIsAnotherCompleteFile()
    {
        QTemporaryDir dir;
        QVERIFY(dir.isValid());
        const QString source = dir.filePath(u"rec.mp4"_s);
        const QString kept = dir.filePath(u"kept.mp4"_s);
        write(source, "twelve bytes");
        write(kept, "twelve bytes");
        QVERIFY(brief::keptVideoIsValid(kept, source));
        QVERIFY(!brief::keptVideoIsValid(QString(), source));
        QVERIFY(!brief::keptVideoIsValid(dir.filePath(u"none.mp4"_s), source));
        QVERIFY(!brief::keptVideoIsValid(source, source));              // the recording itself
        QVERIFY(!brief::keptVideoIsValid(dir.path() + u"/./rec.mp4"_s, source));
        write(dir.filePath(u"short.mp4"_s), "12");
        QVERIFY(!brief::keptVideoIsValid(dir.filePath(u"short.mp4"_s), source)); // cut short
        write(dir.filePath(u"empty.mp4"_s), "");
        QVERIFY(!brief::keptVideoIsValid(dir.filePath(u"empty.mp4"_s), source));
        QVERIFY(!brief::keptVideoIsValid(dir.path(), source));          // a folder
#ifndef Q_OS_WIN
        QVERIFY(QFile::link(source, dir.filePath(u"symlink.mp4"_s)));
        QVERIFY(!brief::keptVideoIsValid(dir.filePath(u"symlink.mp4"_s), source));
        QCOMPARE(::link(QFile::encodeName(source).constData(), QFile::encodeName(dir.filePath(u"hard.mp4"_s)).constData()), 0);
        QVERIFY(!brief::keptVideoIsValid(dir.filePath(u"hard.mp4"_s), source)); // same file under another name
#endif
        // Moved away by the CLI: the kept file is all there is.
        QVERIFY(QFile::remove(source));
        QVERIFY(brief::keptVideoIsValid(kept, source));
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
