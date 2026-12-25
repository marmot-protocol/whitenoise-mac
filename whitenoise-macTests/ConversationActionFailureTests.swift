import Foundation
import MarmotKit
import SwiftUI
import Testing

@testable import whitenoise_mac

/// Something the user asked for in a conversation that did not happen says why above the composer.
/// These failures went to `WorkspaceState.lastError`, which the conversation never draws, so a
/// refused reaction, edit or invitation answer looked like a click that did nothing.
@MainActor
struct ConversationActionFailureTests {
    enum Action: CaseIterable {
        case react, removeReaction, deleteForEveryone, deleteSelection, saveEdit, retryDelivery
        case acceptInvitation, declineInvitation
    }

    @Test(arguments: Action.allCases)
    func aRefusedActionSaysWhyInItsConversation(_ action: Action) async throws {
        let open = try await OpenConversation()
        open.refuseEverything(with: MarmotKitError.NoUsableRelay)

        try await open.run(action)

        #expect(open.conversation.actionFailure == UserFacingError.message(for: MarmotKitError.NoUsableRelay))
    }

    @Test func askingForSomethingElseTakesTheLastFailureDown() async throws {
        let open = try await OpenConversation()
        open.refuseEverything(with: MarmotKitError.NoUsableRelay)
        try await open.run(.react)
        #expect(open.conversation.actionFailure != nil)

        open.refuseEverything(with: nil)
        try await open.run(.retryDelivery)

        #expect(open.conversation.actionFailure == nil)
    }

    /// Two actions can overlap. The one that works must not hide that the other did not.
    @Test func anActionThatSucceedsLeavesTheFailureOfOneBesideIt() async throws {
        let open = try await OpenConversation()
        open.runtime.messageActionGateEnabled = true
        let working = Task { try await open.run(.retryDelivery) }
        while !open.runtime.didReachMessageActionGate { await Task.yield() }

        await open.conversation.attempt { "The other one failed" }
        open.runtime.releaseMessageActionGate()
        try await working.value

        #expect(open.conversation.actionFailure == "The other one failed")
    }

    /// A staged recording is sent on its own. Files dropped or pasted beside it were turned away
    /// without a word.
    @Test func filesAddedBesideAStagedRecordingAreTurnedAwayWithAReason() async throws {
        let open = try await OpenConversation()
        let recording = try open.stageRecording()
        let notes = FileManager.default.temporaryDirectory
            .appendingPathComponent("beside-a-recording-\(UUID().uuidString).txt")
        try Data("notes".utf8).write(to: notes)
        defer { try? FileManager.default.removeItem(at: notes) }

        let result = await open.state.addMediaAttachments(from: [notes])

        #expect(result.failure == L10n.string("A voice message is sent on its own"))
        #expect(open.state.pendingMediaAttachments.map(\.id) == [recording.id])
    }

    /// A drop or paste that holds no file is not turned away, because there was nothing to add.
    @Test func aDropWithoutFilesBesideAStagedRecordingSaysNothing() async throws {
        let open = try await OpenConversation()
        try open.stageRecording()

        let dropped = await open.state.addMediaAttachments(from: [URL(string: "https://example.com")!])
        let pasted = await open.state.addPastedMediaAttachments([])

        #expect(dropped.failure == nil)
        #expect(pasted.failure == nil)
    }
}

/// One open group conversation whose MarmotKit can be made to refuse everything asked of it.
@MainActor
private struct OpenConversation {
    let runtime: FakeMarmotRuntime
    let state: WorkspaceState
    let conversation: ConversationViewModel
    let chat: ChatItem

    init() async throws {
        let account = desktopAccount()
        runtime = FakeMarmotRuntime(accounts: [account])
        runtime.installGroup(messageGroup())
        let runtime = runtime
        state = WorkspaceState(clientFactory: { runtime })
        await state.bootstrap()
        chat = try #require(state.selectedChat)
        conversation = ConversationViewModel(
            account: try #require(state.activeAccount), groupIdHex: chat.id, runtime: runtime)
    }

    func refuseEverything(with error: Error?) {
        runtime.messageActionError = error
        runtime.unreactFromMessageError = error
        runtime.retryGroupConvergenceError = error
        runtime.groupInviteAnswerError = error
    }

    /// Leaves a finished recording in the composer, as Stop does.
    @discardableResult
    func stageRecording() throws -> PendingMediaAttachment {
        let draftKey = try #require(state.selectedComposerDraftKey)
        let recording = PendingMediaAttachment(
            fileName: "voice-note.m4a", mediaType: "audio/mp4", data: Data("voice".utf8), dim: nil,
            durationSeconds: 4, waveformSamples: [0.2, 0.7], isVoiceMessage: true)
        state.appendPendingMediaAttachment(recording, for: draftKey)
        try #require(state.stagedVoiceMessage != nil)
        return recording
    }

    /// Runs `action` the way the conversation's views do.
    func run(_ action: ConversationActionFailureTests.Action) async throws {
        let thumbsUp = MessageReaction(emoji: "👍", count: 1, isOwn: true)
        let delivered = message("delivered", sentAt: Date(timeIntervalSince1970: 1_700_000_000), delivered: true)
        switch action {
        case .react:
            await conversation.attempt { await MessageReactionPick.add("👍").perform(on: delivered, in: state) }
        case .removeReaction:
            await conversation.attempt { await MessageReactionPick.remove(thumbsUp).perform(on: delivered, in: state) }
        case .deleteForEveryone:
            let target = try #require(state.messageDeletionTarget(for: delivered))
            await conversation.attempt { await target.confirmDeletionForEveryone(in: state) }
        case .deleteSelection:
            state.messageTimelineStores[chat.id] = .loaded(with: [delivered])
            state.beginMessageSelection(delivered)
            await conversation.attempt {
                await state.deleteSelectedMessages(scope: .forEveryone) { _ in Issue.record("nothing to discard") }
            }
        case .saveEdit:
            state.startEditingMessage(delivered)
            state.draftText = "Reworded"
            await conversation.attempt { await state.sendDraft() }
        case .retryDelivery:
            let stuck = message(
                "stuck", sentAt: .now.addingTimeInterval(-(MessageItem.pendingDeliveryGrace + 1)), delivered: false)
            await conversation.attempt { await state.retryDelivery(of: stuck) }
        case .acceptInvitation:
            await conversation.attempt { await state.acceptGroupInvite(for: chat) }
        case .declineInvitation:
            await conversation.attempt {
                await state.declineGroupInvite(for: chat, confirmAdminStepDown: { true })
            }
        }
    }

    private func message(_ id: String, sentAt: Date, delivered: Bool) -> MessageItem {
        MessageItem(
            id: id, groupIdHex: chat.id, sourceMessageIdHex: delivered ? "source-\(id)" : nil,
            senderAccountIdHex: conversation.account.accountIdHex, senderName: "Desktop Account",
            body: "Meet at seven", sentAt: sentAt, isOutgoing: true)
    }
}
