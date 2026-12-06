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
    private var setupAccountID: String?

    /// The one way into Add Profile from a signed-in workspace: the profile switcher, the profile
    /// chooser and Settings all come through here.
    func begin(in workspace: WorkspaceState) {
        // The chooser can still name a signed-out profile. Signing back into it starts setup too.
        originAccountID = workspace.activeAccount?.signedOut == false ? workspace.activeAccountId : nil
        setupAccountID = nil
        isRequested = true
        workspace.showAccountOnboarding()
    }

    func isPresented(in workspace: WorkspaceState) -> Bool {
        isRequested && workspace.canLeaveAccountOnboarding
    }

    /// Only a successful Sign In can hand its unfinished checkpoint to the sheet. The active
    /// identity can also change before Sign Up finishes, or when a different device signs out.
    func didFinishSignIn(in workspace: WorkspaceState) {
        guard isPresented(in: workspace), workspace.authenticationMode == .landing, workspace.lastError == nil,
            workspace.activeAccount?.signedOut == false
        else { return }
        setupAccountID = workspace.activeAccountId
    }

    func showsNewProfileSetup(in workspace: WorkspaceState) -> Bool {
        isPresented(in: workspace) && setupAccountID != nil && workspace.activeAccountId == setupAccountID
    }

    func coversOrigin(in workspace: WorkspaceState) -> Bool {
        let signedInID = workspace.activeAccount?.signedOut == false ? workspace.activeAccountId : nil
        return isPresented(in: workspace) && signedInID == originAccountID && !showsNewProfileSetup(in: workspace)
    }

    func synchronize(with workspace: WorkspaceState) {
        if !workspace.canLeaveAccountOnboarding {
            isRequested = false
            originAccountID = nil
            setupAccountID = nil
        }
    }
}
