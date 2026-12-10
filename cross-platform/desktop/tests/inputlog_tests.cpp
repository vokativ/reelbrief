// The click log's pure parts: screen to video pixels, how a clicked control is described (and what is never
// described), the events.json entries. Plus that the hooks start and stop cleanly (Windows) or do nothing (elsewhere).
// No click is injected and no screen is read.
#include "inputlog.h"

#include <QtTest>

using namespace Qt::StringLiterals;
using namespace inputlog;

class InputLogTests : public QObject {
    Q_OBJECT

private slots:
    void videoPixelsOnPrimaryMonitor()
    {
        const QRect screen(0, 0, 1920, 1080);
        QCOMPARE(toVideoPixels({0, 0}, screen, screen.size()), QPoint(0, 0));
        QCOMPARE(toVideoPixels({1919, 1079}, screen, screen.size()), QPoint(1919, 1079));
        QCOMPARE(toVideoPixels({640, 360}, screen, screen.size()), QPoint(640, 360));
    }

    void videoPixelsOfMonitorLeftOfPrimary()
    {
        // The left monitor sits at negative virtual-desktop coordinates.
        const QRect left(-1920, 0, 1920, 1080);
        QCOMPARE(toVideoPixels({-1920, 0}, left, left.size()), QPoint(0, 0));
        QCOMPARE(toVideoPixels({-1, 1079}, left, left.size()), QPoint(1919, 1079));
        QCOMPARE(toVideoPixels({-960, 540}, left, left.size()), QPoint(960, 540));
        // And one above the primary.
        const QRect above(0, -1080, 1920, 1080);
        QCOMPARE(toVideoPixels({100, -1}, above, above.size()), QPoint(100, 1079));
    }

    void videoPixelsScaleToTheVideoSize()
    {
        const QRect screen(0, 0, 2560, 1440);
        const QSize video(1920, 1080);
        QCOMPARE(toVideoPixels({1280, 720}, screen, video), QPoint(960, 540));
        QCOMPARE(toVideoPixels({2559, 1439}, screen, video), QPoint(1919, 1079)); // 1919.25 and 1079.25
        QCOMPARE(toVideoPixels({1, 1}, screen, video), QPoint(1, 1));             // 0.75 rounds up
        QCOMPARE(toVideoPixels({2, 2}, screen, video), QPoint(2, 2));             // 1.5 rounds up

        // A second monitor, offset and scaled down.
        const QRect second(2560, 0, 1920, 1080);
        QCOMPARE(toVideoPixels({2560 + 960, 540}, second, QSize(960, 540)), QPoint(480, 270));
    }

    void videoPixelsAreClampedIntoThePicture()
    {
        const QRect screen(0, 0, 2560, 1440);
        const QSize video(1920, 1080);
        QCOMPARE(toVideoPixels({3000, -5}, screen, video), QPoint(1919, 0));
        QCOMPARE(toVideoPixels({-40, 5000}, screen, video), QPoint(0, 1079));
        QCOMPARE(toVideoPixels({2560, 1440}, screen, video), QPoint(1919, 1079)); // one past the edge
    }

    void videoPixelsWithoutMappingKeepThePoint()
    {
        QCOMPARE(toVideoPixels({12, 34}, QRect(), QSize(1920, 1080)), QPoint(12, 34));
        QCOMPARE(toVideoPixels({12, 34}, QRect(0, 0, 100, 100), QSize()), QPoint(12, 34));
    }

    void buttonIsNamedWithItsType()
    {
        QCOMPARE(elementLabelFor(u"Pay"_s, u"button"_s, false, false), std::optional<QString>(u"\"Pay\" button"_s));
        QCOMPARE(elementLabelFor(u"Pay"_s, QString(), false, false), std::optional<QString>(u"\"Pay\""_s));
    }

    void nameWhiteSpaceIsCollapsedAndLongNamesAreCut()
    {
        QCOMPARE(elementLabelFor(u"  Save \n as\t"_s, u"button"_s, false, false),
                 std::optional<QString>(u"\"Save as\" button"_s));
        const QString label = *elementLabelFor(QString(100, QLatin1Char('a')), u"link"_s, false, false);
        QCOMPARE(label, u"\""_s + QString(57, QLatin1Char('a')) + QChar(0x2026) + u"\" link"_s);
    }

    void controlWithoutNameHasNoLabel()
    {
        QVERIFY(!elementLabelFor(QString(), u"button"_s, false, false));
        QVERIFY(!elementLabelFor(u" \n "_s, u"button"_s, false, false));
    }

    void passwordFieldIsNeverDescribed()
    {
        QVERIFY(!elementLabelFor(u"Password"_s, u"edit"_s, true, true));
        QVERIFY(!elementLabelFor(u"Password"_s, u"edit"_s, true, false));
    }

    void textInputIsOnlyItsKindNeverItsName()
    {
        // The accessible name of a field can be the text typed into it (some apps do that).
        const auto label = elementLabelFor(u"hunter2 is my bank pin"_s, u"edit"_s, false, true);
        QCOMPARE(label, std::optional<QString>(u"text field"_s));
        QVERIFY(!label->contains(u"hunter2"_s));
        QCOMPARE(elementLabelFor(QString(), u"edit"_s, false, true), std::optional<QString>(u"text field"_s));
    }

    void clickJsonUsesTheEngineFieldNames()
    {
        InputEvent click;
        click.timeSec = 1.23456;
        click.kind = u"click"_s;
        click.x = 640;
        click.y = 360;
        click.button = u"right"_s;
        click.appName = u"Notepad"_s;
        click.windowTitle = u"Untitled - Notepad"_s;
        click.elementLabel = u"\"Save\" button"_s;
        const QJsonObject expected{
            {u"timeSec"_s, 1.235},
            {u"kind"_s, u"click"_s},
            {u"x"_s, 640},
            {u"y"_s, 360},
            {u"button"_s, u"right"_s},
            {u"appName"_s, u"Notepad"_s},
            {u"windowTitle"_s, u"Untitled - Notepad"_s},
            {u"elementLabel"_s, u"\"Save\" button"_s},
        };
        QCOMPARE(toJson(click), expected);
    }

    void emptyStringsAreLeftOutOfJson()
    {
        InputEvent click;
        click.timeSec = 2;
        click.kind = u"click"_s;
        click.x = 5;
        click.button = u"left"_s;
        click.appName = u"Chrome"_s;
        const QJsonObject json = toJson(click);
        QVERIFY(!json.contains(u"windowTitle"_s));
        QVERIFY(!json.contains(u"elementLabel"_s));
        QCOMPARE(json.value(u"y"_s).toInt(-1), 0); // a coordinate of 0 is a value, not an absent one
        QCOMPARE(json.size(), 6);                  // timeSec kind x y button appName
    }

    void appSwitchJsonHasNoPointOrButton()
    {
        InputEvent change;
        change.timeSec = 3;
        change.kind = u"appSwitch"_s;
        change.appName = u"Notes"_s;
        const QJsonObject expected{{u"timeSec"_s, 3.0}, {u"kind"_s, u"appSwitch"_s}, {u"appName"_s, u"Notes"_s}};
        QCOMPARE(toJson(change), expected);

        change.windowTitle = u"Shopping list"_s;
        QCOMPARE(toJson(change).value(u"windowTitle"_s).toString(), u"Shopping list"_s);
        QVERIFY(!toJson(change).contains(u"x"_s));
        QVERIFY(!toJson(change).contains(u"button"_s));
    }

    void jsonArrayIsInTimeOrder()
    {
        InputEvent late, early;
        late.timeSec = 9.5;
        late.kind = u"appSwitch"_s;
        late.appName = u"B"_s;
        early.timeSec = 0;
        early.kind = u"appSwitch"_s;
        early.appName = u"A"_s;
        const QJsonArray array = toJsonArray({late, early});
        QCOMPARE(array.size(), 2);
        QCOMPARE(array.at(0).toObject().value(u"appName"_s).toString(), u"A"_s);
        QCOMPARE(array.at(1).toObject().value(u"appName"_s).toString(), u"B"_s);
    }

    void unsupportedPlatformDoesNothing()
    {
#ifdef Q_OS_WIN
        QVERIFY(InputLog::available());
#else
        QVERIFY(!InputLog::available());
        InputLog log;
        log.start(QDateTime::currentMSecsSinceEpoch(), QRect(0, 0, 100, 100), QSize(100, 100), true);
        QVERIFY(!log.running());
        QVERIFY(!log.namesClicks());
        QVERIFY(log.events().isEmpty());
        log.stop();
#endif
    }

    void hooksStartAndStopRepeatedly()
    {
#ifndef Q_OS_WIN
        QSKIP("Clicks are only logged on Windows.");
#else
        // Real hooks: the threads must end every time, and a new start drops what the last one collected.
        InputLog log;
        for (int round = 0; round < 3; ++round) {
            log.start(QDateTime::currentMSecsSinceEpoch(), QRect(0, 0, 1920, 1080), QSize(1920, 1080), false);
            if (!log.running())
                QSKIP("This session does not allow input hooks.");
            QVERIFY(!log.namesClicks());
            log.stop();
            QVERIFY(!log.running());
            for (const InputEvent &event : log.events())
                QCOMPARE(event.kind, u"appSwitch"_s); // no click was made; at most the app in front at the start
        }
        log.start(QDateTime::currentMSecsSinceEpoch(), QRect(), QSize(), true);
        QVERIFY(log.running());
        QVERIFY(log.namesClicks());
        // Destroying it while running ends the threads too.
#endif
    }
};

QTEST_GUILESS_MAIN(InputLogTests)
#include "inputlog_tests.moc"
