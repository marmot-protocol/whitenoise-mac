//
//  ForwardingTests.swift
//  whitenoise-macTests
//
//  Forwarding messages that carry attachments: what is fetched, what is re-sent through the
//  destination's attachment send, and how unavailable files are reported before anything goes out.
//

import Foundation
import MarmotKit
import Observation
import Testing

@testable import whitenoise_mac

@MainActor
struct ForwardingTests {
    private let target = ChatItem.samples[1]

    /// Opens a forward of the fixture's message and returns the sheet's model.
    private func openForward(
        attachments: [(fileName: String, mediaType: String, data: Data, isAvailable: Bool)],
        body: String = ""
    ) async throws -> (model: MessageForwardViewModel, state: WorkspaceState, runtime: FakeMarmotRuntime) {
        let fixture = await mediaDownloadFixture(
            attachments: attachments,
            body: body,
            destination: FakeMediaDownloadDestination(storedURL: nil)
        )
        fixture.state.startForwarding([fixture.message])
        let model = try #require(MessageForwardViewModel.live(workspace: fixture.state))
        return (model, fixture.state, fixture.runtime)
    }

    @Test func aSendThatFailsBeforeTheForwardSheetOpensLeavesNoEmptyPicker() {
        let account = AccountItem.samples[0]
        let chat = ChatItem.samples[0]
        let runtime = FakeMarmotRuntime(accounts: [])
        let sentAt = Date.now
        func message(invalidationStatus: String? = nil) -> MessageItem {
            MessageItem(
                id: "outgoing", groupIdHex: chat.id, senderAccountIdHex: account.accountIdHex,
                senderName: "Me", body: "In flight", sentAt: sentAt,
                invalidationStatus: invalidationStatus, isOutgoing: true
            )
        }
        let pending = message()
        let state = WorkspaceState(
            accounts: [account], chatsByAccount: [account.id: [chat]], messagesByChat: [chat.id: [pending]],
            clientFactory: { runtime }
        )
        state.client = runtime
        state.activeAccountId = account.id
        state.selection = .chat(chat.id)
        state.startForwarding([pending])
        #expect(state.isForwardPickerPresented)

        _ = state.replaceMessages(
            [message(invalidationStatus: MessageItem.localPublishFailedStatus)], groupIdHex: chat.id)

        #expect(MessageForwardViewModel.live(workspace: state) == nil)
    }

    /// A named two-member conversation is a group, so a blocked member must not drop it from the
    /// picker the way a direct chat with a blocked peer is dropped.
    @Test func aNamedTwoMemberGroupWithABlockedMemberStaysAForwardTarget() {
        let blocked = String(repeating: "b7", count: 32)
        func presented(_ id: String, groupName: String, kind: ChatConversationKindFfi) -> PresentedChatRowFfi {
            var row = chatListRow(groupIdHex: id, title: id, preview: "Hi", sender: blocked, timelineAt: 1)
            row.groupName = groupName
            row.conversationKind = kind
            return PresentedChatRowFfi(
                draftVersion: nil,
                preview: .message,
                actions: ChatListRowActionsFfi(
                    canMarkRead: false, canMarkUnread: true, canPin: true, canUnpin: false, canMute: true,
                    canUnmute: false, canArchive: true, canRestore: false, canStartLeave: true,
                    canDeleteLocal: false
                ),
                row: row,
                presentation: ConversationPresentationFfi(
                    title: .literal(text: groupName.isEmpty ? "Peer" : groupName),
                    avatar: .placeholder(stableSeed: id, source: .group),
                    titleSource: .group,
                    avatarSource: .group,
                    peerId: blocked,
                    resolution: .cached
                ),
                avatarAsset: nil
            )
        }
        // The chat list passes the block-list answer for the row's peer id either way.
        let named = ChatItem(
            presented: presented("named", groupName: "Book club", kind: .group),
            activeAccountIdHex: "me",
            isBlockedDirectPeer: true
        )
        let direct = ChatItem(
            presented: presented("direct", groupName: "", kind: .direct),
            activeAccountIdHex: "me",
            isBlockedDirectPeer: true
        )

        #expect(MessageForwardSheet.targets(in: [named, direct], matching: "").map(\.id) == ["named"])
    }

    @Test func attachmentOnlyAndCaptionedMessagesCanBeForwarded() {
        let attachment = MessageMediaAttachment(
            id: "a#0",
            reference: mediaAttachmentReference(
                sourceEpoch: 1,
                mediaType: "image/jpeg",
                fileName: "photo.jpg",
                ciphertextSha256: String(repeating: "a", count: 64),
                plaintextSha256: String(repeating: "b", count: 64)
            )
        )
        let attachmentOnly = MessageItem(
            id: "media",
            senderName: "Alice",
            body: "",
            sentAt: Date(timeIntervalSince1970: 1),
            isOutgoing: false,
            mediaAttachments: [attachment]
        )
        let captioned = MessageItem(
            id: "captioned",
            senderName: "Alice",
            body: "Look",
            sentAt: Date(timeIntervalSince1970: 1),
            isOutgoing: false,
            mediaAttachments: [attachment]
        )
        #expect(attachmentOnly.canForward(at: .now))
        #expect(captioned.canForward(at: .now))
    }

    @Test func forwardingAnAttachmentOnlyMessageSendsEveryFileThroughTheAttachmentSend() async throws {
        let photo = Data([0x01, 0x02, 0x03])
        let document = Data([0x04, 0x05])
        let (model, state, runtime) = try await openForward(attachments: [
            (fileName: "photo.jpg", mediaType: "image/jpeg", data: photo, isAvailable: true),
            (fileName: "notes.pdf", mediaType: "application/pdf", data: document, isAvailable: true),
        ])

        model.forward(to: target)
        await model.waitUntilIdle()

        let submission = try #require(runtime.tokenizedMediaSubmissions.only)
        #expect(submission.groupIdHex == target.id)
        #expect(submission.request.send)
        #expect(submission.request.caption == nil)
        #expect(submission.request.attachments.map(\.fileName) == ["photo.jpg", "notes.pdf"])
        #expect(submission.request.attachments.map(\.mediaType) == ["image/jpeg", "application/pdf"])
        #expect(submission.request.attachments.map(\.plaintext) == [photo, document])
        // An attachment-only message has no text to send on its own.
        #expect(runtime.sentTextClientTokens.isEmpty)
        #expect(!state.isForwardPickerPresented)
        #expect(state.forwardingMessageIds.isEmpty)
        #expect(state.pendingOutgoingMediaMessagesByConversation.isEmpty)
        #expect(state.lastError == nil)
        #expect(model.phase == .choosing)
    }

    @Test func forwardingACaptionedAttachmentKeepsTheCaptionWithTheFile() async throws {
        let audio = Data([0x0A, 0x0B, 0x0C])
        let (model, _, runtime) = try await openForward(
            attachments: [(fileName: "memo.m4a", mediaType: "audio/mp4", data: audio, isAvailable: true)],
            body: "Listen to this"
        )

        model.forward(to: target)
        await model.waitUntilIdle()

        let submission = try #require(runtime.tokenizedMediaSubmissions.only)
        #expect(submission.request.caption == "Listen to this")
        #expect(submission.request.attachments.map(\.fileName) == ["memo.m4a"])
        #expect(submission.request.attachments.map(\.plaintext) == [audio])
        // The caption travels with the file, not as a second message.
        #expect(runtime.sentTextClientTokens.isEmpty)
    }

    @Test func unavailableFilesAreReportedBeforeAnythingIsSent() async throws {
        let video = Data([0x10, 0x11])
        let (model, state, runtime) = try await openForward(
            attachments: [
                (fileName: "clip.mov", mediaType: "video/quicktime", data: video, isAvailable: true),
                (fileName: "missing.pdf", mediaType: "application/pdf", data: Data([0x20]), isAvailable: false),
            ],
            body: "Both files"
        )

        model.forward(to: target)
        await model.waitUntilIdle()

        let files = try #require(model.unavailableFiles)
        #expect(files.plan.unavailableFileNames == ["missing.pdf"])
        #expect(files.canForwardRemainder)
        #expect(files.message.contains("missing.pdf"))
        #expect(runtime.tokenizedMediaSubmissions.isEmpty)
        #expect(runtime.sentTextClientTokens.isEmpty)
        #expect(state.isForwardPickerPresented)

        model.forwardAvailableFiles()
        await model.waitUntilIdle()

        let submission = try #require(runtime.tokenizedMediaSubmissions.only)
        #expect(submission.groupIdHex == target.id)
        #expect(submission.request.caption == "Both files")
        #expect(submission.request.attachments.map(\.fileName) == ["clip.mov"])
        #expect(submission.request.attachments.map(\.plaintext) == [video])
        #expect(!state.isForwardPickerPresented)
    }

    @Test(arguments: [false, true])
    func aDeliveryFailureBeforeTheForwardStartsReturnsToThePicker(whileConfirming: Bool) async throws {
        let attachment = MessageMediaAttachment(
            id: "photo",
            reference: mediaAttachmentReference(
                sourceEpoch: 1, mediaType: "image/png", fileName: "photo.png",
                ciphertextSha256: String(repeating: "a", count: 64), plaintextSha256: String(repeating: "b", count: 64)
            )
        )
        let sentAt = Date.now
        func outgoing(failed: Bool, confirmed: Bool = false) -> MessageItem {
            MessageItem(
                id: "outgoing", recipientConfirmed: confirmed, senderName: "Me", body: "Caption", sentAt: sentAt,
                invalidationStatus: failed ? MessageItem.localPublishFailedStatus : nil,
                isOutgoing: true, mediaAttachments: [attachment]
            )
        }
        let selected = ForwardSourceMessage(outgoing(failed: false))
        var firstFetch = true
        var sends = 0
        let model = MessageForwardViewModel(
            messages: [selected.message], currentSelection: { [selected.message] },
            dependencies: MessageForwardDependencies(
                fetchAttachment: { _, _ in
                    if firstFetch {
                        firstFetch = false
                        if whileConfirming { return nil }
                        selected.message = outgoing(failed: true)
                    }
                    return MessageMediaDownload(
                        data: Data([1]), fileName: "photo.png", mediaType: "image/png", sizeBytes: 1
                    )
                },
                sendText: { _, _ in sends += 1 }, sendMedia: { _, _ in sends += 1 },
                reportError: { _ in }, finish: {}
            )
        )
        let host = HostedViewWindow(
            MessageForwardSheet(model: model, chats: [target], onClose: {}), size: CGSize(width: 420, height: 520))
        defer { host.close() }
        model.forward(to: target)
        await model.waitUntilIdle()
        if whileConfirming {
            let files = try #require(model.unavailableFiles)
            #expect(files.canForwardRemainder)
            try #require(await host.steadyDrawing() != nil)
            selected.message = outgoing(failed: true)
            try #require(await host.settle { model.unavailableFiles == nil && model.messages.isEmpty })
            model.forwardAvailableFiles()
            await model.waitUntilIdle()
        }
        #expect(sends == 0)
        #expect(model.phase == .choosing)
        #expect(model.skippedMessages.map(\.id) == ["outgoing"])
        #expect(model.messages.isEmpty)
        try #require(await host.steadyDrawing() != nil)

        // A later confirmation updates the open picker. It still takes another destination
        // choice before the first forward is sent.
        selected.message = outgoing(failed: false, confirmed: true)
        #expect(selected.message.deliveryIndicator(at: .now) == .delivered)
        try #require(await host.settle { model.messages.map(\.id) == ["outgoing"] && model.skippedMessages.isEmpty })
        #expect(sends == 0 && model.phase == .choosing)
        model.forward(to: target)
        await model.waitUntilIdle()
        #expect(sends == 1)
    }

    @Test func anIdleForwardPickerMovesAnUnconfirmedMessageToSkippedAtItsDeadline() async throws {
        let sentAt = Date.now.addingTimeInterval(2 - MessageItem.pendingDeliveryGrace)
        let message = MessageItem(
            id: "pending", senderName: "Me", body: "Still sending", sentAt: sentAt, isOutgoing: true)
        let model = MessageForwardViewModel(messages: [message], dependencies: .inert)
        try #require(model.messages.map(\.id) == [message.id])
        let host = HostedViewWindow(
            MessageForwardSheet(model: model, chats: [target], onClose: {}), size: CGSize(width: 420, height: 520))
        defer { host.close() }

        // Neither a source mutation nor a click wakes this sheet.
        #expect(await host.settle { model.messages.isEmpty && model.skippedMessages.map(\.id) == [message.id] })
    }

    @Test func aSkippedPreviewTracksDeletionAndRemovalWithoutChangingTheDestinationChoice() async throws {
        let source = ForwardSourceRows()
        let eligible = MessageItem(
            id: "eligible", senderName: "Alice", body: "Keep me", sentAt: .now, isOutgoing: false)
        let sentAt = Date.now
        func failed(deleted: Bool) -> MessageItem {
            MessageItem(
                id: "failed", senderName: "Me", body: "Old text", sentAt: sentAt, isDeleted: deleted,
                invalidationStatus: MessageItem.localPublishFailedStatus, isOutgoing: true)
        }
        source.rows = [eligible, failed(deleted: false)]
        var sent: [String] = []
        var dependencies = MessageForwardDependencies.inert
        dependencies.sendText = { text, _ in sent.append(text) }
        let model = MessageForwardViewModel(
            messages: source.rows, currentSelection: { source.rows }, dependencies: dependencies)
        let host = HostedViewWindow(
            MessageForwardSheet(model: model, chats: [target], onClose: {}), size: CGSize(width: 420, height: 520))
        defer { host.close() }
        try #require(await host.steadyDrawing() != nil)
        #expect(model.skippedMessages.only?.preview == .text("Old text"))

        source.rows = [eligible, failed(deleted: true)]
        try #require(await host.settle { model.skippedMessages.only?.preview == .deleted })
        source.rows = [eligible]
        try #require(
            await host.settle {
                model.skippedMessages.only?.id == "failed" && model.skippedMessages.only?.preview == nil
            })
        #expect(sent.isEmpty)
        model.forward(to: target)
        await model.waitUntilIdle()
        #expect(sent == ["Keep me"])
    }

    @Test func aSecondDeliveryUpdateDuringPickerRefreshStillReenablesForwarding() async throws {
        let sentAt = Date.now
        func message(failed: Bool = false, confirmed: Bool = false) -> MessageItem {
            MessageItem(
                id: "outgoing", recipientConfirmed: confirmed, senderName: "Me", body: "For the group", sentAt: sentAt,
                invalidationStatus: failed ? MessageItem.localPublishFailedStatus : nil, isOutgoing: true)
        }
        let selected = ForwardSourceMessage(message())
        var sent: [String] = []
        var dependencies = MessageForwardDependencies.inert
        dependencies.sendText = { text, _ in sent.append(text) }
        let model = MessageForwardViewModel(
            messages: [selected.message], currentSelection: { [selected.message] }, dependencies: dependencies)
        let host = HostedViewWindow(
            MessageForwardSheet(model: model, chats: [target], onClose: {}), size: CGSize(width: 420, height: 520))
        defer { host.close() }
        try #require(await host.steadyDrawing() != nil)

        // Deliver the confirmation while the main-actor picker applies the failure, before it
        // can draw the empty selection. Both updates arrive without a destination click.
        let confirmed = message(confirmed: true)
        withObservationTracking {
            _ = model.messages
        } onChange: {
            MainActor.assumeIsolated { selected.message = confirmed }
        }
        selected.message = message(failed: true)

        try #require(
            await host.settle { model.messages.first?.recipientConfirmed == true && model.skippedMessages.isEmpty })
        #expect(model.phase == .choosing && sent.isEmpty)
        model.forward(to: target)
        await model.waitUntilIdle()
        #expect(sent == ["For the group"])
    }

    @Test func aMessageLostWhileChoosingAForwardDestinationStaysListedAsSkipped() async throws {
        let expired = MessageItem(
            id: "expired", senderName: "Alice", body: "Expired text", sentAt: .now, isOutgoing: false)
        let remaining = MessageItem(
            id: "remaining", senderName: "Bob", body: "Kept text", sentAt: .now, isOutgoing: false)
        var current = [expired, remaining]
        var sent: [String] = []
        let model = MessageForwardViewModel(
            messages: current, currentSelection: { current },
            dependencies: MessageForwardDependencies(
                fetchAttachment: { _, _ in nil }, sendText: { text, _ in sent.append(text) },
                sendMedia: { _, _ in }, reportError: { _ in }, finish: {}
            )
        )

        current = [remaining]
        model.forward(to: target)
        await model.waitUntilIdle()
        #expect(sent.isEmpty)
        let skipped = try #require(model.skippedMessages.only)
        #expect(skipped.senderName == expired.senderName && skipped.sentAt == expired.sentAt)
        #expect(skipped.preview == nil)
        #expect(model.messages.map(\.id) == [remaining.id])

        model.forward(to: target)
        await model.waitUntilIdle()
        #expect(sent == [remaining.body])
    }

    @Test func decliningTheUnavailableFilesPromptSendsNothing() async throws {
        let (model, state, runtime) = try await openForward(attachments: [
            (fileName: "photo.jpg", mediaType: "image/jpeg", data: Data([0x01]), isAvailable: true),
            (fileName: "gone.png", mediaType: "image/png", data: Data([0x02]), isAvailable: false),
        ])

        model.forward(to: target)
        await model.waitUntilIdle()
        #expect(model.unavailableFiles != nil)

        model.dismissUnavailableFiles()

        #expect(model.phase == .choosing)
        #expect(runtime.tokenizedMediaSubmissions.isEmpty)
        #expect(state.isForwardPickerPresented)
    }

    @Test func aMessageWhoseOnlyFileIsUnavailableHasNothingLeftToForward() async throws {
        let (model, _, runtime) = try await openForward(attachments: [
            (fileName: "gone.pdf", mediaType: "application/pdf", data: Data([0x01]), isAvailable: false)
        ])

        model.forward(to: target)
        await model.waitUntilIdle()

        let files = try #require(model.unavailableFiles)
        #expect(!files.canForwardRemainder)
        #expect(files.message.contains("gone.pdf"))

        // Offered only OK; accepting cannot send anything.
        model.forwardAvailableFiles()
        await model.waitUntilIdle()
        #expect(model.phase == .choosing)
        #expect(runtime.tokenizedMediaSubmissions.isEmpty)
        #expect(runtime.sentTextClientTokens.isEmpty)
    }

    @Test func aCaptionWhoseFilesAreAllUnavailableStillForwardsAsText() async throws {
        let attachment = MessageMediaAttachment(
            id: "m#0",
            reference: mediaAttachmentReference(
                sourceEpoch: 1,
                mediaType: "image/jpeg",
                fileName: "photo.jpg",
                ciphertextSha256: String(repeating: "a", count: 64),
                plaintextSha256: String(repeating: "b", count: 64)
            )
        )
        let message = MessageItem(
            id: "m",
            senderName: "Alice",
            body: "  Caption  ",
            sentAt: Date(timeIntervalSince1970: 1),
            isOutgoing: false,
            mediaAttachments: [attachment]
        )

        let plan = await MessageForwardPlan.make(messages: [message]) { _, _ in nil }

        #expect(plan.messages == [ForwardedMessage(text: "Caption", attachments: [])])
        #expect(plan.unavailableFileNames == ["photo.jpg"])
        #expect(plan.hasContent)
        #expect(!plan.isComplete)
    }

    @Test func forwardedAttachmentPrefersTheCoreNameAndKeepsTheReferenceLayoutHints() {
        let reference = MediaAttachmentReferenceFfi(
            locators: [],
            ciphertextSha256: String(repeating: "a", count: 64),
            plaintextSha256: String(repeating: "b", count: 64),
            nonceHex: String(repeating: "0", count: 24),
            fileName: "timeline-name.jpg",
            mediaType: "image/jpeg",
            version: .v2,
            sourceEpoch: 1,
            dim: "640x480",
            thumbhash: "thumb"
        )
        let attachment = MessageMediaAttachment(id: "a", reference: reference)
        let data = Data([0x01, 0x02])
        let download = MessageMediaDownload(
            payload: DownloadedMediaPayload(data: data),
            fileName: "core-name.jpg",
            mediaType: "image/png",
            sizeBytes: UInt64(data.count)
        )

        let forwarded = MessageForwardPlan.forwardedAttachment(attachment, download: download)

        #expect(forwarded.fileName == "core-name.jpg")
        #expect(forwarded.mediaType == "image/png")
        #expect(forwarded.data == data)
        #expect(forwarded.dim == "640x480")
        #expect(forwarded.thumbhash == "thumb")
        #expect(!forwarded.isVoiceMessage)
    }
}

extension Array {
    fileprivate var only: Element? {
        count == 1 ? first : nil
    }
}

/// The forward sheet's live selection as a list of rows, so a test can delete or remove one.
/// File scope: the `@Observable` macro cannot attach to a type declared inside a function.
@MainActor
@Observable
private final class ForwardSourceRows {
    var rows: [MessageItem] = []
}

@MainActor
@Observable
private final class ForwardSourceMessage {
    var message: MessageItem

    init(_ message: MessageItem) {
        self.message = message
    }
}
