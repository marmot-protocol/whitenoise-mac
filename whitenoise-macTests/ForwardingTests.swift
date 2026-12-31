//
//  ForwardingTests.swift
//  whitenoise-macTests
//
//  Forwarding messages that carry attachments: what is fetched, what is re-sent through the
//  destination's attachment send, and how unavailable files are reported before anything goes out.
//

import AppKit
import Foundation
import MarmotKit
import Observation
import Synchronization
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
            accounts: [account], chatsByAccount: [account.id: [chat]], clientFactory: { runtime }
        )
        state.client = runtime
        state.activeAccountId = account.id
        state.selection = .chat(chat.id)
        state.transcript.replace(with: [pending])
        state.startForwarding([pending])
        #expect(state.isForwardPickerPresented)

        state.transcript.replace(with: [message(invalidationStatus: MessageItem.localPublishFailedStatus)])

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
        let named = ChatItem(
            presented: presented("named", groupName: "Book club", kind: .group),
            activeAccountIdHex: "me",
            isBlocked: { $0 == blocked }
        )
        let direct = ChatItem(
            presented: presented("direct", groupName: "", kind: .direct),
            activeAccountIdHex: "me",
            isBlocked: { $0 == blocked }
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
        #expect(state.outgoingMessages.byChat.isEmpty)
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
                send: { _, _ in
                    sends += 1
                    return true
                },
                finish: {}, openChat: { _ in }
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
        dependencies.send = { messages, _ in
            sent += messages.map(\.text)
            return true
        }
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
        dependencies.send = { messages, _ in
            sent += messages.map(\.text)
            return true
        }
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
                fetchAttachment: { _, _ in nil },
                send: { messages, _ in
                    sent += messages.map(\.text)
                    return true
                },
                finish: {}, openChat: { _ in }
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

    /// A photo and a line of text, forwarded together from the chat they came in.
    private func openForwardOfAPhotoAndAText(
        textFirst: Bool = false, otherAccounts: [AccountSummaryFfi] = []
    ) async throws -> (
        model: MessageForwardViewModel, state: WorkspaceState, runtime: FakeMarmotRuntime
    ) {
        let fixture = await mediaDownloadFixture(
            attachments: [(fileName: "photo.jpg", mediaType: "image/jpeg", data: Data([0x01]), isAvailable: true)],
            destination: FakeMediaDownloadDestination(storedURL: nil),
            otherAccounts: otherAccounts
        )
        let text = MessageItem(
            id: "text-message", senderName: "Alice", body: "See you there",
            sentAt: fixture.message.sentAt.addingTimeInterval(textFirst ? -1 : 1), isOutgoing: false)
        let messages = textFirst ? [text, fixture.message] : [fixture.message, text]
        fixture.state.transcript.replace(with: messages)
        fixture.state.beginMessageSelection(text)
        fixture.state.startForwarding(messages)
        let model = try #require(MessageForwardViewModel.live(workspace: fixture.state))
        try #require(model.messages.map(\.id) == messages.map(\.id))
        return (model, fixture.state, fixture.runtime)
    }

    /// Nothing on screen said that part of a forward had been refused, and choosing the chat again
    /// sent the part that did go out a second time.
    @Test(arguments: [true, false])
    func aForwardThatOnlyPartlyWentOutLeavesTheRestInItsChat(photoIsRefused: Bool) async throws {
        let (model, state, runtime) = try await openForwardOfAPhotoAndAText()
        if photoIsRefused {
            runtime.sendMediaAttachmentsError = MarmotKitError.NoUsableRelay
        } else {
            runtime.sendTextError = MarmotKitError.NoUsableRelay
        }

        model.forward(to: target)
        await model.waitUntilIdle()

        let key = WorkspaceState.ComposerDraftKey(accountId: try #require(state.activeAccountId), chatId: target.id)
        let waiting = (state.outgoingMessages.byChat[key] ?? []).filter(\.isFailed)
        #expect(waiting.map(\.attachments.count) == [photoIsRefused ? 1 : 0])
        #expect(waiting.map(\.text) == [photoIsRefused ? "" : "See you there"])
        #expect(model.chatWithUnsentMessages == target)
        let sheetIsOpen = state.isForwardPickerPresented
        #expect(sheetIsOpen)

        // The sheet can only be closed from here: another choice would repeat what went out.
        model.forward(to: target)
        await model.waitUntilIdle()
        model.finishPartlySent(openingChat: photoIsRefused)

        #expect(runtime.tokenizedMediaSubmissions.count == 1)
        #expect(runtime.sentTextClientTokens.count == 1)
        let sheetStaysOpen = state.isForwardPickerPresented
        #expect(!sheetStaysOpen)
        let selectedMessages = state.selectedTimelineMessageIds
        #expect(selectedMessages.isEmpty)
        let openChat = state.selection
        #expect(openChat == .chat(photoIsRefused ? target.id : "group"))
    }

    /// Texts and attachments are queued apart in a chat, so a forward has to keep them in order itself.
    /// The one still waiting is in the chat already.
    @Test func aForwardKeepsTheOrderOfATextAndTheFileAfterIt() async throws {
        let (model, state, runtime) = try await openForwardOfAPhotoAndAText(textFirst: true)
        runtime.messageActionGateEnabled = true

        model.forward(to: target)
        await runtime.messageActionGate.waitUntilReached()
        #expect(runtime.sentTextClientTokens.count == 1)
        let onTheirWay = state.outgoingMessages.byChat.values.joined().map(\.attachments.count)
        #expect(onTheirWay == [0, 1])
        #expect(runtime.tokenizedMediaSubmissions.isEmpty)

        runtime.releaseMessageActionGate()
        await model.waitUntilIdle()
        #expect(runtime.tokenizedMediaSubmissions.count == 1)
    }

    enum Ending: CaseIterable {
        case signedOut, unlinked, removed, chatDeleted
    }

    /// The chat can be deleted while its forward goes out, and Settings, a window of its own, can end the
    /// profile. What is left of the forward must not be tried, nor stay where the user cannot reach it.
    @Test(arguments: Ending.allCases)
    func aForwardStopsWhenItsProfileOrItsChatIsGone(_ ending: Ending) async throws {
        let (model, state, runtime) = try await openForwardOfAPhotoAndAText(textFirst: true)
        let account = try #require(state.activeAccount)
        // Saving it is what an unlinked profile waits for before its messages are cleared.
        state.draftText = "Unfinished"
        runtime.messageActionGateEnabled = true
        defer { runtime.releaseMessageActionGate() }

        model.forward(to: target)
        await runtime.messageActionGate.waitUntilReached()
        model.close()
        // The send that was held returns as soon as the first sign of the ending is there, while the rest
        // of it is still going on.
        withObservationTracking {
            _ = state.outgoingMessages.byChat
            _ = state.accounts
        } onChange: {
            runtime.releaseMessageActionGate()
        }
        switch ending {
        case .signedOut: await state.signOutAccount(account)
        case .unlinked:
            runtime.unlinkFromAnotherDevice(accountRef: account.accountRef)
            await AccountExit.leaveSignedOutAccount(accountIdHex: account.accountIdHex, in: state)
        case .removed: _ = await state.removeAccountResult(account)
        case .chatDeleted: await ChatDeletion.cleanUp(after: target.id, accountId: account.id, in: state)
        }
        await model.waitUntilIdle()

        #expect(runtime.tokenizedMediaSubmissions.isEmpty)
        let parked = state.outgoingMessages.byChat
        #expect(parked.isEmpty)
    }

    /// A forward still fetching its files asks the account list whether it may send.
    @Test func aWipedProfileIsOffTheListBeforeItsMessagesAreCleared() async throws {
        let (model, state, runtime) = try await openForwardOfAPhotoAndAText()
        let account = try #require(state.activeAccount)
        runtime.messageActionGateEnabled = true
        defer { runtime.releaseMessageActionGate() }
        model.forward(to: target)
        await runtime.messageActionGate.waitUntilReached()

        let listed = Mutex<Bool?>(nil)
        withObservationTracking {
            _ = state.outgoingMessages.byChat
        } onChange: {
            let isListed = MainActor.assumeIsolated { state.accounts.contains { $0.id == account.id } }
            listed.withLock { $0 = isListed }
        }
        _ = await state.removeAccountResult(account)

        #expect(listed.withLock { $0 } == false)
    }

    /// A send can be up to 512 MiB, so the sheet must not hold the user until it is through.
    @Test func closingTheSheetDuringASlowUploadLetsTheWholeForwardGoOut() async throws {
        let (model, state, runtime) = try await openForwardOfAPhotoAndAText()
        runtime.messageActionGateEnabled = true
        defer { runtime.releaseMessageActionGate() }

        model.forward(to: target)
        await runtime.messageActionGate.waitUntilReached()
        #expect(model.isSending)
        let forward = try #require(model.activeTask)

        // The conversation closes the model a second time when the presentation state clears.
        model.close()
        model.close()
        let sheetIsOpen = state.isForwardPickerPresented
        #expect(!sheetIsOpen)
        let selected = state.selectedTimelineMessageIds
        #expect(selected.isEmpty)
        #expect(!forward.isCancelled)
        #expect(runtime.sentTextClientTokens.isEmpty)

        // What the user does meanwhile is not undone when the forward ends.
        let next = try #require(state.transcript.messages.last)
        state.beginMessageSelection(next)
        state.startForwarding([next])
        runtime.releaseMessageActionGate()
        await forward.value

        #expect(runtime.tokenizedMediaSubmissions.count == 1)
        #expect(runtime.publishedTexts.map(\.text) == ["See you there"])
        let nextSheetIsOpen = state.isForwardPickerPresented
        #expect(nextSheetIsOpen)
        let nextSelection = state.selectedTimelineMessageIds
        #expect(nextSelection == [next.id])
    }

    @Test func aRefusedUploadAfterTheSheetClosedWaitsInItsChat() async throws {
        let (model, state, runtime) = try await openForwardOfAPhotoAndAText()
        runtime.sendMediaAttachmentsError = MarmotKitError.NoUsableRelay
        runtime.messageActionGateEnabled = true
        defer { runtime.releaseMessageActionGate() }

        model.forward(to: target)
        await runtime.messageActionGate.waitUntilReached()
        model.close()
        runtime.releaseMessageActionGate()
        await model.waitUntilIdle()

        let key = WorkspaceState.ComposerDraftKey(accountId: try #require(state.activeAccountId), chatId: target.id)
        let waiting = (state.outgoingMessages.byChat[key] ?? []).filter(\.isFailed)
        #expect(waiting.map(\.attachments.count) == [1])
        #expect(runtime.publishedTexts.map(\.text) == ["See you there"])
        #expect(model.phase == .choosing)
    }

    /// With the sheet closed the user can switch profiles before the forward is through.
    @Test func aClosedForwardGoesOnAfterSwitchingProfiles() async throws {
        let other = AccountSummaryFfi(
            label: "Other", accountIdHex: String(repeating: "c", count: 64), localSigning: true,
            externalSigning: false, signedOut: false, running: false, unlinked: false)
        let (model, state, runtime) = try await openForwardOfAPhotoAndAText(otherAccounts: [other])
        let sender = try #require(state.activeAccountId)
        let otherAccount = try #require(state.accounts.first { $0.id != sender })
        runtime.messageActionGateEnabled = true
        defer { runtime.releaseMessageActionGate() }

        model.forward(to: target)
        await runtime.messageActionGate.waitUntilReached()
        model.close()
        state.selectAccount(otherAccount)
        let active = state.activeAccountId
        #expect(active == otherAccount.id)
        runtime.releaseMessageActionGate()
        await model.waitUntilIdle()

        #expect(runtime.tokenizedMediaSubmissions.count == 1)
        #expect(runtime.publishedTexts.map(\.text) == ["See you there"])
    }

    /// Settings and notifications switch profiles with the sheet open, which takes the conversation away
    /// without closing the sheet first.
    @Test(arguments: [true, false])
    func aForwardWhoseConversationIsGoneLeavesTheNextOneOpen(fromSettings: Bool) async throws {
        let other = AccountSummaryFfi(
            label: "Other", accountIdHex: String(repeating: "c", count: 64), localSigning: true,
            externalSigning: false, signedOut: false, running: false, unlinked: false)
        var snapshot = ProjectionMigrationTests.conversationSnapshot(sequence: 1, title: "Team")
        snapshot.messages = (1...2).map { number in
            ProjectionMigrationTests.conversationMessage(
                timelineMessage(
                    id: "message-\(number)", groupIdHex: "group", sender: "a", plaintext: "Message \(number)",
                    recordedAt: UInt64(number)))
        }
        try await HostedConversation.with(
            chatListRow(groupIdHex: "group", title: "Team", preview: "", sender: "a", timelineAt: 1),
            showing: snapshot, otherAccounts: [other], listing: [messageGroup()]
        ) { chat in
            let state = chat.workspace
            let runtime = chat.runtime
            let host = chat.host
            try #require(await host.settle { state.transcript.messages.count == 2 })
            let messages = state.transcript.messages
            runtime.messageActionGateEnabled = true
            defer { runtime.releaseMessageActionGate() }

            state.beginMessageSelection(messages[0])
            state.startForwarding(messages)
            // The one row of the sheet, below its search field. It takes no second click once it is sending.
            try #require(
                await host.settle {
                    guard let sheet = host.window.attachedSheet else { return false }
                    host.click(at: CGPoint(x: 210, y: 117), in: sheet)
                    return runtime.messageActionGate.didReach
                })

            // The other profile has no chat to open.
            runtime.installGroups([])
            let otherAccount = try #require(state.accounts.first { $0.id == other.label })
            if fromSettings {
                state.selectAccountFromSettings(otherAccount)
            } else {
                state.selectAccount(otherAccount)
            }
            try #require(await host.settle { host.window.attachedSheet == nil })
            state.beginMessageSelection(messages[1])
            state.startForwarding([messages[1]])
            runtime.releaseMessageActionGate()

            #expect(await waitFor { runtime.publishedTexts.map(\.text) == ["Message 1", "Message 2"] })
            #expect(await waitFor { state.outgoingMessages.byChat.isEmpty })
            _ = await host.steadyDrawing()
            let nextSheetIsOpen = state.isForwardPickerPresented
            #expect(nextSheetIsOpen)
            let nextSelection = state.selectedTimelineMessageIds
            #expect(nextSelection == [messages[1].id])
        }
    }

    /// The chat can be replaced by its successor while a forward is on its way into it.
    @Test func aForwardIntoAChatThatIsReplacedStillSaysWhatWasNotSent() async throws {
        let (model, state, runtime) = try await openForwardOfAPhotoAndAText()
        runtime.sendMediaAttachmentsError = MarmotKitError.NoUsableRelay
        runtime.messageActionGateEnabled = true

        model.forward(to: target)
        await runtime.messageActionGate.waitUntilReached()
        let account = state.activeAccount
        state.migrateHostLocalStateForReinitSuccessor(
            from: target.id, to: "successor", account: try #require(account))
        runtime.releaseMessageActionGate()
        await model.waitUntilIdle()

        #expect(model.chatWithUnsentMessages == target)
    }

    @Test func theSheetSaysThatNotEverythingWasSent() async throws {
        var dependencies = MessageForwardDependencies.inert
        dependencies.send = { _, _ in false }
        var opened: [String] = []
        dependencies.openChat = { opened.append($0.id) }
        let message = MessageItem(id: "one", senderName: "Alice", body: "Hello", sentAt: .now, isOutgoing: false)
        let model = MessageForwardViewModel(messages: [message], dependencies: dependencies)
        let host = HostedViewWindow(
            MessageForwardSheet(model: model, chats: [target], onClose: {}), size: CGSize(width: 420, height: 520))
        defer {
            if let alert = host.window.attachedSheet { host.window.endSheet(alert, returnCode: .cancel) }
            host.close()
        }

        model.forward(to: target)
        try #require(await host.settle { host.window.attachedSheet != nil })
        let alert = try #require(host.window.attachedSheet?.contentView)
        #expect(AlertContent.texts(in: alert).contains { $0.contains(target.title) })
        try #require(AlertContent.button(L10n.string("Open Chat"), in: alert)).performClick(nil)

        #expect(await host.settle { opened == [target.id] && model.phase == .choosing })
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

/// What an alert's window says and offers.
@MainActor
private enum AlertContent {
    static func texts(in view: NSView) -> [String] {
        ((view as? NSTextField).map { [$0.stringValue] } ?? []) + view.subviews.flatMap(texts(in:))
    }

    static func button(_ title: String, in view: NSView) -> NSButton? {
        if let button = view as? NSButton, button.title == title { return button }
        return view.subviews.lazy.compactMap { button(title, in: $0) }.first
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
