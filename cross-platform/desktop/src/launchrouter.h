#pragma once

// Pure, zero-UI launch and Setup presentation state machine (mirrors macOS LaunchPresentationRouter).
// Guarantees closing Setup never loops back into Setup, and tray-less desktops (e.g. stock GNOME) or
// hidden tray icons always reveal the main panel as an ordinary window rather than stranding the user.
namespace launchrouter {

struct State {
    bool hasCompletedSetup = false;
    bool toolsReady = false;
    bool micAllowed = true;
    bool trayAvailable = true;
    bool trayIconVisible = true;
    bool panelIsWindow = false;

    bool needsSetupOnLaunch() const
    {
        return !hasCompletedSetup || !toolsReady;
    }
};

enum class Event {
    AppLaunched,
    SecondInstanceLaunch,
    SetupClosedCompleted,
    SetupClosedDismissed,
};

enum class Action {
    ShowSetup,
    ShowPanelPopup,
    ShowPanelWindow,
    DoNothing,
};

inline Action decide(Event event, const State &state)
{
    const auto showMainPanel = [&]() -> Action {
        if (state.panelIsWindow || !state.trayAvailable || !state.trayIconVisible)
            return Action::ShowPanelWindow;
        return Action::ShowPanelPopup;
    };

    switch (event) {
    case Event::AppLaunched:
    case Event::SecondInstanceLaunch:
        if (state.needsSetupOnLaunch())
            return Action::ShowSetup;
        return showMainPanel();

    case Event::SetupClosedCompleted:
        // Invariant: completing Setup never loops back into Setup.
        return showMainPanel();

    case Event::SetupClosedDismissed:
        // Invariant: closing Setup via X / Esc never re-opens Setup.
        return Action::DoNothing;
    }
    return Action::DoNothing;
}

} // namespace launchrouter
