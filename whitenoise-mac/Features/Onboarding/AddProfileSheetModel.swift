import Observation

/// Whether Add Profile, opened from a signed-in workspace, shows as a sheet over the main window
/// including the newly added profile’s setup (S08, M-108).
///
/// Owned by the app shell, which presents the sheet. The onboarding flow underneath is unchanged:
/// `begin(in:)` opens it exactly as before through `WorkspaceState.showAccountOnboarding()`, and
/// the request only decides where it is drawn. A first launch, or the last profile signed out, never
/// makes a request, so those keep the full-window welcome.
@MainActor
@Observable
final class AddProfileSheetModel {
    private var isRequested = false
    private var originAccountID: String?

    /// The one way into Add Profile from a signed-in workspace: the profile switcher, the profile
    /// chooser and Settings all come through here.
    func begin(in workspace: WorkspaceState) {
        // The chooser can still name a signed-out profile. Signing back into it starts setup too.
        originAccountID = workspace.activeAccount?.signedOut == false ? workspace.activeAccountId : nil
        isRequested = true
        workspace.showAccountOnboarding()
    }

    func isPresented(in workspace: WorkspaceState) -> Bool {
        isRequested && workspace.canLeaveAccountOnboarding
    }

    /// After sign-in changes the active identity, setup belongs to that identity. The source
    /// account's chats and the pre-sign-in Welcome/Cancel controls no longer apply.
    func showsNewProfileSetup(in workspace: WorkspaceState) -> Bool {
        isPresented(in: workspace) && workspace.activeAccount?.signedOut == false
            && workspace.activeAccountId != originAccountID
    }

    func synchronize(with workspace: WorkspaceState) {
        if !workspace.canLeaveAccountOnboarding {
            isRequested = false
            originAccountID = nil
        }
    }
}
