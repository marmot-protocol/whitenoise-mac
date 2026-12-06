import Foundation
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
    private(set) var presentationID: UUID?
    private var originAccountID: String?
    private var setupAccountID: String?

    /// The one way into Add Profile from a signed-in workspace: the profile switcher, the profile
    /// chooser and Settings all come through here.
    func begin(in workspace: WorkspaceState) {
        // The chooser can still name a signed-out profile. Signing back into it starts setup too.
        originAccountID = workspace.activeAccount?.signedOut == false ? workspace.activeAccountId : nil
        setupAccountID = nil
        presentationID = UUID()
        workspace.showAccountOnboarding()
    }

    func isPresented(in workspace: WorkspaceState) -> Bool {
        presentationID != nil && workspace.canLeaveAccountOnboarding
    }

    func signIn(in workspace: WorkspaceState, session: SessionState, presentationID: UUID) async {
        let unlinked = await workspace.login { accountIdHex in
            guard workspace.activeAccount?.accountIdHex == accountIdHex,
                self.didFinishSignIn(in: workspace, presentationID: presentationID),
                let scope = session.accountScope, scope.account.accountIdHex == accountIdHex
            else { return }
            scope.onboarding.resumeAfterCancelledSignIn()
        }
        if let unlinked { session.deviceUnlinks.present(unlinked) }
    }

    /// Only a successful Sign In can hand its unfinished checkpoint to the sheet. The active
    /// identity can also change before Sign Up finishes, or when a different device signs out.
    @discardableResult
    func didFinishSignIn(in workspace: WorkspaceState, presentationID: UUID) -> Bool {
        guard self.presentationID == presentationID, isPresented(in: workspace),
            workspace.authenticationMode == .landing, workspace.lastError == nil,
            workspace.activeAccount?.signedOut == false
        else { return false }
        setupAccountID = workspace.activeAccountId
        return true
    }

    func showsNewProfileSetup(in workspace: WorkspaceState) -> Bool {
        isPresented(in: workspace) && workspace.activeAccount?.signedOut == false
            && setupAccountID != nil && workspace.activeAccountId == setupAccountID
    }

    func coversOrigin(in workspace: WorkspaceState) -> Bool {
        let signedInID = workspace.activeAccount?.signedOut == false ? workspace.activeAccountId : nil
        return isPresented(in: workspace) && signedInID == originAccountID && !showsNewProfileSetup(in: workspace)
    }

    func synchronize(with workspace: WorkspaceState) {
        if !workspace.canLeaveAccountOnboarding {
            presentationID = nil
            originAccountID = nil
            setupAccountID = nil
        }
    }
}
