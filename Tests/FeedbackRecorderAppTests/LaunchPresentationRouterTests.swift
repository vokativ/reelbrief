@testable import FeedbackRecorderApp
import XCTest

final class LaunchPresentationRouterTests: XCTestCase {
    private let bools = [false, true]

    func testSetupClosedNeverReopensSetupAcrossAllStates() {
        for hasCompleted in bools {
            for wasInSetup in bools {
                for screenGranted in bools {
                    for previewNew in bools {
                        for itemVisible in bools {
                            let state = LaunchPresentationState(
                                hasCompletedOnboarding: hasCompleted,
                                wasInSetupBeforeQuit: wasInSetup,
                                screenRecordingGranted: screenGranted,
                                previewSetupAsNew: previewNew,
                                statusItemVisible: itemVisible
                            )

                            let afterCompleted = LaunchPresentationRouter.decide(
                                event: .setupClosed(completed: true),
                                state: state
                            )
                            XCTAssertNotEqual(
                                afterCompleted,
                                .showSetup,
                                "setupClosed(completed: true) must never reopen Setup for \(state)"
                            )
                            XCTAssertEqual(
                                afterCompleted,
                                itemVisible ? .showMenuPopover(pulseIcon: true) : .showStandaloneMenuWindow
                            )

                            let afterDismissed = LaunchPresentationRouter.decide(
                                event: .setupClosed(completed: false),
                                state: state
                            )
                            XCTAssertEqual(
                                afterDismissed,
                                .doNothing,
                                "setupClosed(completed: false) must do nothing for \(state)"
                            )
                        }
                    }
                }
            }
        }
    }

    func testOccludedStatusItemOpensStandaloneMenuInsteadOfLoopingSetup() {
        let occludedReady = LaunchPresentationState(
            hasCompletedOnboarding: true,
            wasInSetupBeforeQuit: false,
            screenRecordingGranted: true,
            previewSetupAsNew: false,
            statusItemVisible: false
        )

        XCTAssertEqual(
            LaunchPresentationRouter.decide(event: .appLaunched, state: occludedReady),
            .showStandaloneMenuWindow
        )
        XCTAssertEqual(
            LaunchPresentationRouter.decide(event: .appReopened, state: occludedReady),
            .showStandaloneMenuWindow
        )
        XCTAssertEqual(
            LaunchPresentationRouter.decide(event: .setupClosed(completed: true), state: occludedReady),
            .showStandaloneMenuWindow
        )
    }

    func testVisibleStatusItemOpensAnchoredPopover() {
        let visibleReady = LaunchPresentationState(
            hasCompletedOnboarding: true,
            wasInSetupBeforeQuit: false,
            screenRecordingGranted: true,
            previewSetupAsNew: false,
            statusItemVisible: true
        )

        XCTAssertEqual(
            LaunchPresentationRouter.decide(event: .appLaunched, state: visibleReady),
            .showMenuPopover(pulseIcon: true)
        )
        XCTAssertEqual(
            LaunchPresentationRouter.decide(event: .appReopened, state: visibleReady),
            .showMenuPopover(pulseIcon: false)
        )
        XCTAssertEqual(
            LaunchPresentationRouter.decide(event: .setupClosed(completed: true), state: visibleReady),
            .showMenuPopover(pulseIcon: true)
        )
    }

    func testIncompleteSetupOrMissingPermissionOpensSetupOnLaunchAndReopen() {
        let cases: [LaunchPresentationState] = [
            LaunchPresentationState(
                hasCompletedOnboarding: false,
                wasInSetupBeforeQuit: false,
                screenRecordingGranted: true,
                previewSetupAsNew: false,
                statusItemVisible: true
            ),
            LaunchPresentationState(
                hasCompletedOnboarding: true,
                wasInSetupBeforeQuit: true,
                screenRecordingGranted: true,
                previewSetupAsNew: false,
                statusItemVisible: true
            ),
            LaunchPresentationState(
                hasCompletedOnboarding: true,
                wasInSetupBeforeQuit: false,
                screenRecordingGranted: false,
                previewSetupAsNew: false,
                statusItemVisible: false
            ),
            LaunchPresentationState(
                hasCompletedOnboarding: true,
                wasInSetupBeforeQuit: false,
                screenRecordingGranted: true,
                previewSetupAsNew: true,
                statusItemVisible: true
            )
        ]

        for state in cases {
            XCTAssertEqual(
                LaunchPresentationRouter.decide(event: .appLaunched, state: state),
                .showSetup,
                "Expected .showSetup on launch for \(state)"
            )
            XCTAssertEqual(
                LaunchPresentationRouter.decide(event: .appReopened, state: state),
                .showSetup,
                "Expected .showSetup on reopen for \(state)"
            )
            XCTAssertEqual(
                LaunchPresentationRouter.decide(event: .setupClosed(completed: false), state: state),
                .doNothing,
                "Expected .doNothing when Setup is dismissed for \(state)"
            )
        }
    }
}
