import Observation

/// Whether Add Profile, opened from a signed-in workspace, shows as a sheet over the main window
/// instead of replacing it (M-13, M-14).
///
/// Owned by the app shell, which presents the sheet. The onboarding flow underneath is unchanged:
/// `begin(in:)` opens it exactly as before through `WorkspaceState.showAccountOnboarding()`, and
/// the request only decides where it is drawn. A first launch, or the last profile signed out, never
/// makes a request, so those keep the full-window welcome.
@MainActor
@Observable
final class AddProfileSheetModel {
    private(set) var isRequested = false

    /// The one way into Add Profile from a signed-in workspace: the profile switcher, the profile
    /// chooser and Settings all come through here.
    func begin(in workspace: WorkspaceState) {
        isRequested = true
        workspace.showAccountOnboarding()
    }

    /// The sheet shows while the flow can still go back to the workspace behind it. A new profile's
    /// account setup takes the whole window, as a first profile's does.
    func isPresented(in workspace: WorkspaceState, onboarding: OnboardingCoordinator?) -> Bool {
        isRequested && workspace.canLeaveAccountOnboarding && !OnboardingView.showsAccountSetup(onboarding)
    }

    /// Forgets the request once the flow has ended (cancelled, finished, or left with nothing
    /// signed in) or a new profile's account setup has taken the window, so leaving that setup
    /// never brings the sheet back without a new Add Profile.
    func synchronize(with workspace: WorkspaceState, onboarding: OnboardingCoordinator?) {
        if !workspace.canLeaveAccountOnboarding || OnboardingView.showsAccountSetup(onboarding) {
            isRequested = false
        }
    }
}
