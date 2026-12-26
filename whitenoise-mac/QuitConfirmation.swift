//
//  QuitConfirmation.swift
//  whitenoise-mac
//
//  Asks before the app quits with a message that MarmotKit does not have. Send empties the composer and
//  deletes its saved draft, so until MarmotKit takes the message, after an upload or behind the send ahead
//  of it, and once a send has failed, the app holds the only copy.
//

import AppKit

/// SwiftUI has no modifier that can refuse a quit, so the app keeps a delegate for it.
@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    var quitConfirmation: QuitConfirmation?

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        quitConfirmation?.mayQuit() == false ? .terminateCancel : .terminateNow
    }
}

@MainActor
struct QuitConfirmation {
    let workspace: WorkspaceState
    /// Asks whether to quit all the same.
    var ask: @MainActor () -> Bool = Self.showAlert

    func mayQuit() -> Bool {
        !holdsOnlyCopyOfAMessage || ask()
    }

    private var holdsOnlyCopyOfAMessage: Bool {
        workspace.pendingOutgoingTextMessagesByConversation.values.joined().contains { $0.state != .admitted }
            || workspace.pendingOutgoingMediaMessagesByConversation.values.joined().contains { $0.state != .publishing }
    }

    private static func showAlert() -> Bool {
        var quits = false
        // Quitting from the Dock does not bring the app forward.
        NSApp.activate()
        question { quits = true }.runModal()
        return quits
    }

    static func question(quit: @escaping () -> Void) -> NoDefaultConfirmationContent {
        NoDefaultConfirmationContent(
            title: L10n.string("Quit with Unsent Messages?"),
            message: L10n.string("Messages that haven’t been sent yet will be lost if you quit now."),
            choices: [.init(title: L10n.string("Quit"), action: quit)],
            cancelTitle: L10n.string("Cancel")
        )
    }
}
