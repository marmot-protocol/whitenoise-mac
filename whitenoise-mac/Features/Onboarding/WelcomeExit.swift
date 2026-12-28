//
//  WelcomeExit.swift
//  whitenoise-mac
//
//  Leaving Welcome for Sign In or Sign Up, with the proxy choice saved and the runtime open first.
//

import Foundation

/// Where Welcome's two buttons go.
///
/// On a launch that deferred the runtime (`LaunchRoute.deferredUntilSignIn`), the tap saves the
/// proxy choice made on Welcome, Off included, and opens the runtime before the pane changes, as
/// the iOS app does. Everything behind Welcome then runs on the chosen route: sign-up's web image
/// search included, which has no route to use before one is installed. When the save or the open
/// fails, Welcome stays and shows why.
@MainActor
enum WelcomeExit {
    enum Destination: Equatable {
        case signIn
        case signUp
    }

    /// Whether the tap must open the runtime first, so the button shows it working.
    static func opensRuntime(in workspace: WorkspaceState) -> Bool {
        workspace.client == nil
    }

    /// Saves and opens what the tap needs, then shows the pane. `false` when Welcome stays.
    @discardableResult
    static func leave(for destination: Destination, in workspace: WorkspaceState) async -> Bool {
        if opensRuntime(in: workspace) {
            guard await workspace.clientForAuthentication() != nil else { return false }
            // The window may have moved on while the runtime opened.
            guard case .onboarding = workspace.phase, workspace.authenticationMode == .landing else {
                return false
            }
        }
        enter(destination, in: workspace)
        return true
    }

    /// Shows the pane at once, for a tap with the runtime already open (Add Profile).
    static func enter(_ destination: Destination, in workspace: WorkspaceState) {
        switch destination {
        case .signIn: workspace.showLogin()
        case .signUp: workspace.showSignUp()
        }
    }
}
