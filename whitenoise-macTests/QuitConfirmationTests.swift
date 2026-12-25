//
//  QuitConfirmationTests.swift
//  whitenoise-macTests
//
//  Quitting asks first while the app holds the only copy of a message.
//

import AppKit
import Foundation
import MarmotKit
import Testing

@testable import whitenoise_mac

@MainActor
struct QuitConfirmationTests: WorkspaceTestSupport {
    /// An app delegate whose question is answered with `quits`, counting how often it is asked.
    @MainActor
    private final class Quitting {
        let delegate = AppDelegate()
        var asked = 0

        init(_ workspace: WorkspaceState, quits: Bool) {
            delegate.quitConfirmation = QuitConfirmation(workspace: workspace) { [unowned self] in
                asked += 1
                return quits
            }
        }

        func reply() -> NSApplication.TerminateReply {
            delegate.applicationShouldTerminate(NSApplication.shared)
        }
    }

    /// Send deletes the saved draft as soon as it hands the message off, so quitting during the
    /// upload lost the photo and its caption without a word.
    @Test func quittingAsksUntilAPhotoHasGoneToMarmotKit() async throws {
        let runtime = FakeMarmotRuntime(accounts: [desktopAccount()])
        runtime.installGroup(messageGroup())
        let workspace = WorkspaceState(clientFactory: { runtime })
        await workspace.bootstrap()
        let draftKey = try #require(workspace.selectedComposerDraftKey)
        let quitting = Quitting(workspace, quits: false)
        #expect(quitting.reply() == .terminateNow)
        #expect(quitting.asked == 0)

        await runtime.uploadReleaseGate.hold("photo.png")
        workspace.appendPendingMediaAttachment(
            PendingMediaAttachment(fileName: "photo.png", mediaType: "image/png", data: Data("photo".utf8), dim: nil),
            for: draftKey
        )
        await workspace.sendDraft()

        #expect(quitting.reply() == .terminateCancel)
        #expect(quitting.asked == 1)

        await runtime.uploadReleaseGate.release("photo.png")
        await Self.settlePendingOutgoingMediaSends(workspace)

        // MarmotKit has it now, so quitting loses nothing.
        #expect(quitting.reply() == .terminateNow)
        #expect(quitting.asked == 1)
    }

    @Test func quittingAsksAboutAFailedMessageAndQuitsWhenToldTo() async throws {
        let runtime = FakeMarmotRuntime(accounts: [desktopAccount()])
        runtime.installGroup(messageGroup())
        runtime.sendTextError = MarmotKitError.AccountWorkerResponseTimedOut
        let workspace = WorkspaceState(clientFactory: { runtime })
        await workspace.bootstrap()
        let quitting = Quitting(workspace, quits: true)

        workspace.draftText = "On my way"
        await workspace.sendDraft()
        await Self.settleOutgoingTextSends(workspace)
        try #require(workspace.selectedPendingOutgoingTextMessages.map(\.state) == [.failed])

        #expect(quitting.reply() == .terminateNow)
        #expect(quitting.asked == 1)
    }
}
