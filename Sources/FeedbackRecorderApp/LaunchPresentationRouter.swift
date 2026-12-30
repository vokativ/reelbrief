import Foundation

/// Pure, unit-testable snapshot of the state that decides which window or popover to show.
struct LaunchPresentationState: Equatable, Sendable {
    let hasCompletedOnboarding: Bool
    let wasInSetupBeforeQuit: Bool
    let screenRecordingGranted: Bool
    let previewSetupAsNew: Bool
    let statusItemVisible: Bool

    var needsSetupOnLaunch: Bool {
        wasInSetupBeforeQuit
            || !hasCompletedOnboarding
            || !screenRecordingGranted
            || previewSetupAsNew
    }
}

enum LaunchPresentationEvent: Equatable, Sendable {
    case appLaunched
    case appReopened
    case setupClosed(completed: Bool)
}

enum LaunchPresentationAction: Equatable, Sendable {
    case showSetup
    case showMenuPopover(pulseIcon: Bool)
    case showStandaloneMenuWindow
    case doNothing
}

/// Decides what UI ReelBrief should present on launch, reopen, and Setup close.
/// Invariant: `.setupClosed` can NEVER return `.showSetup`, making an infinite Setup loop impossible.
enum LaunchPresentationRouter {
    static func decide(
        event: LaunchPresentationEvent,
        state: LaunchPresentationState
    ) -> LaunchPresentationAction {
        switch event {
        case .appLaunched:
            if state.needsSetupOnLaunch {
                return .showSetup
            }
            return state.statusItemVisible
                ? .showMenuPopover(pulseIcon: true)
                : .showStandaloneMenuWindow

        case .appReopened:
            if state.needsSetupOnLaunch {
                return .showSetup
            }
            return state.statusItemVisible
                ? .showMenuPopover(pulseIcon: false)
                : .showStandaloneMenuWindow

        case .setupClosed(let completed):
            guard completed else {
                return .doNothing
            }
            return state.statusItemVisible
                ? .showMenuPopover(pulseIcon: true)
                : .showStandaloneMenuWindow
        }
    }
}
