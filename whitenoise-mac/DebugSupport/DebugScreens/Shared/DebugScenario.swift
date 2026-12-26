// coverage:ignore-file
//
//  DebugScenario.swift
//
//  One state of the app: where it opens, what is made up behind it, and what is pressed once it is
//  on screen.
//

#if DEBUG
    import MarmotKit
    import SwiftUI

    struct DebugScenario {
        /// What the app window opens on.
        enum Start {
            /// Signed in, with the made-up chats and one of them open.
            case chats
            /// Signed in, with no chats on this Mac.
            case noChats
            /// Nobody signed in: the Welcome card.
            case signedOut
            /// Signed in, with account setup still to finish.
            case setup
            /// The app still opening, or stopped by `failure`.
            case launching(failure: MarmotKitError?)
        }

        var start: Start = .chats
        var imageLoader: (() -> any GroupImageSourceLoading)?
        /// The app's language, instead of the one chosen last. It goes back for the next state.
        var language: AppLanguage?
        /// The profiles on this Mac, the open one first. The usual one, or none when signed out.
        var profiles: [AccountSummaryFfi]?
        var isOffline = false
        /// Opens the Settings window on this page, over the chats.
        var settingsPage: SettingsPage?
        /// Answers the Mac’s Touch ID question.
        var ownerAuthenticator = DebugOwnerAuthenticator(.approve)
        /// Gives the main window's content a starting value it reads from its environment, for what the app
        /// keeps to one view.
        var surround: (@MainActor (DebugApp, ContentView) -> AnyView)?
        /// Fills in what stands behind the state, before the app reads any of it. When signed out, on
        /// Welcome or in setup, it runs once the app is there instead, and can go on to another card.
        var prepare: @MainActor (DebugApp) -> Void = { _ in }
        /// Runs once the app has read it, before the window shows.
        var arrange: @MainActor (DebugApp) async -> Void = { _ in }
        /// Does what the user would, once the window shows. Runs until another state is chosen.
        var act: @MainActor (DebugApp) async -> Void = { _ in }
    }

    /// Answers the Touch ID question without asking it.
    nonisolated final class DebugOwnerAuthenticator: DeviceOwnerAuthenticating {
        nonisolated enum Answer: Sendable { case approve, cancel, fail, wait, unavailable }
        private let answer: Answer

        init(_ answer: Answer) { self.answer = answer }

        func canAuthenticate() -> DeviceOwnerAuthenticationAvailability {
            answer == .unavailable
                ? .unavailable(message: L10n.string("Authentication isn’t available on this Mac.")) : .available
        }

        func authenticate(localizedReason: String) async -> DeviceOwnerAuthenticationResult {
            switch answer {
            case .approve:
                try? await Task.sleep(for: .milliseconds(500))
                return .authenticated
            case .cancel:
                try? await Task.sleep(for: .milliseconds(500))
                return .cancelled
            case .fail, .unavailable:
                return .failed(message: L10n.string("Authentication isn’t available on this Mac."))
            case .wait:
                try? await Task.sleep(for: .seconds(3_600))
                return .cancelled
            }
        }
    }
#endif
