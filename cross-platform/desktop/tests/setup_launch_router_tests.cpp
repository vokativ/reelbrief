#include <QtTest/QtTest>
#include "launchrouter.h"

using namespace launchrouter;

class SetupLaunchRouterTests : public QObject {
    Q_OBJECT

private slots:
    void setupClosedNeverLoopsBackToSetup()
    {
        for (bool done : {false, true}) {
            for (bool tools : {false, true}) {
                for (bool mic : {false, true}) {
                    for (bool tray : {false, true}) {
                        for (bool visible : {false, true}) {
                            for (bool asWindow : {false, true}) {
                                const State s{done, tools, mic, tray, visible, asWindow};

                                const Action afterComplete = decide(Event::SetupClosedCompleted, s);
                                QVERIFY(afterComplete != Action::ShowSetup);
                                if (asWindow || !tray || !visible)
                                    QCOMPARE(afterComplete, Action::ShowPanelWindow);
                                else
                                    QCOMPARE(afterComplete, Action::ShowPanelPopup);

                                const Action afterDismiss = decide(Event::SetupClosedDismissed, s);
                                QCOMPARE(afterDismiss, Action::DoNothing);
                            }
                        }
                    }
                }
            }
        }
    }

    void missingTrayOnGnomeOrHiddenOverflowUsesWindow()
    {
        const State noTray{true, true, true, /*trayAvailable=*/false, /*trayIconVisible=*/false, false};
        QCOMPARE(decide(Event::AppLaunched, noTray), Action::ShowPanelWindow);
        QCOMPARE(decide(Event::SecondInstanceLaunch, noTray), Action::ShowPanelWindow);
        QCOMPARE(decide(Event::SetupClosedCompleted, noTray), Action::ShowPanelWindow);

        const State hiddenOverflow{true, true, true, /*trayAvailable=*/true, /*trayIconVisible=*/false, false};
        QCOMPARE(decide(Event::AppLaunched, hiddenOverflow), Action::ShowPanelWindow);
        QCOMPARE(decide(Event::SecondInstanceLaunch, hiddenOverflow), Action::ShowPanelWindow);
        QCOMPARE(decide(Event::SetupClosedCompleted, hiddenOverflow), Action::ShowPanelWindow);
    }

    void visibleTrayUsesPopupUnlessWindowMode()
    {
        const State popup{true, true, true, true, true, false};
        QCOMPARE(decide(Event::AppLaunched, popup), Action::ShowPanelPopup);
        QCOMPARE(decide(Event::SecondInstanceLaunch, popup), Action::ShowPanelPopup);
        QCOMPARE(decide(Event::SetupClosedCompleted, popup), Action::ShowPanelPopup);

        const State windowMode{true, true, true, true, true, true};
        QCOMPARE(decide(Event::AppLaunched, windowMode), Action::ShowPanelWindow);
        QCOMPARE(decide(Event::SecondInstanceLaunch, windowMode), Action::ShowPanelWindow);
        QCOMPARE(decide(Event::SetupClosedCompleted, windowMode), Action::ShowPanelWindow);
    }

    void incompleteSetupOpensSetupOnLaunch()
    {
        const State firstRun{false, true, true, true, true, false};
        QCOMPARE(decide(Event::AppLaunched, firstRun), Action::ShowSetup);
        QCOMPARE(decide(Event::SecondInstanceLaunch, firstRun), Action::ShowSetup);
        QCOMPARE(decide(Event::SetupClosedDismissed, firstRun), Action::DoNothing);

        const State missingTools{true, false, true, true, true, false};
        QCOMPARE(decide(Event::AppLaunched, missingTools), Action::ShowSetup);
        QCOMPARE(decide(Event::SecondInstanceLaunch, missingTools), Action::ShowSetup);
        QCOMPARE(decide(Event::SetupClosedCompleted, missingTools), Action::ShowPanelPopup);

        const State missingToolsNoTray{true, false, true, false, false, false};
        QCOMPARE(decide(Event::SetupClosedCompleted, missingToolsNoTray), Action::ShowPanelWindow);
    }
};

QTEST_MAIN(SetupLaunchRouterTests)
#include "setup_launch_router_tests.moc"
