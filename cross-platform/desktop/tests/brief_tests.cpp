// The brief runner's pure parts: the reelbrief-cli arguments, the events.json the app writes for it, the video
// file name, the CLI's output lines, and where the CLI is looked for. No process is started.
#include "briefrunner.h"

#include <QFile>
#include <QJsonArray>
#include <QJsonDocument>
#include <QJsonObject>
#include <QTemporaryDir>
#include <QtTest>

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
