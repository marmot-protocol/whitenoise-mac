import Foundation
import Testing

@testable import whitenoise_mac

@MainActor
struct SelectedMessagesDeletionTests {
    private let english = Locale(identifier: "en")

    @Test func ownMessagesOfferBothScopesAndNoteTheUnsentOnes() {
        let chat = ChatItem.samples[0]
        let sent = message("delivered", in: chat)
        let another = message("another", in: chat)
        let failed = message("failed", in: chat, failed: true)
        let workspace = selection(in: chat, messages: [sent, another, failed])
        let answer = SelectedMessagesDeletion(workspace: workspace, chat: chat)

        #expect(answer.canDelete)
        #expect(answer.canDeleteForEveryone)
        // The title counts the delivered messages the scopes act on; the body counts the unsent one.
        #expect(answer.title(locale: english) == "Delete 2 Messages?")
        #expect(answer.choices.map(\.scope) == [.forMe, .forEveryone])
        #expect(answer.choices.map { $0.title(locale: english) } == ["Delete From This Device", "Delete for Everyone"])
        #expect(answer.choices.map(\.isDestructive) == [false, true])
        #expect(
            answer.message(locale: english)
                == "Delete From This Device hides them only on this Mac. Delete for Everyone removes them for everyone in "
                + "“\(PeerDisplayText.templateFragment(chat.title))”. "
                + "1 unsent message will be removed from this device only.")
    }

    @Test func oneDeliveredAndOneUnsentMessageAgreeInTitleAndBody() {
        let chat = ChatItem.samples[0]
        let workspace = selection(
            in: chat, messages: [message("sent", in: chat), message("failed", in: chat, failed: true)])
        let answer = SelectedMessagesDeletion(workspace: workspace, chat: chat)

        #expect(answer.title(locale: english) == "Delete 1 Message?")
        #expect(
            answer.message(locale: english)
                == "Delete From This Device hides it only on this Mac. Delete for Everyone removes it for everyone in "
                + "“\(PeerDisplayText.templateFragment(chat.title))”. "
                + "1 unsent message will be removed from this device only.")
    }

    @Test func directChatNamesThePeerWhoLosesTheMessages() {
        let chat = ChatItem.samples[1]
        let workspace = selection(in: chat, messages: [message("first", in: chat), message("second", in: chat)])
        let answer = SelectedMessagesDeletion(workspace: workspace, chat: chat)

        #expect(answer.title(locale: english) == "Delete 2 Messages?")
        #expect(
            answer.message(locale: english)
                == "Delete From This Device hides them only on this Mac. Delete for Everyone removes them for you and "
                + "\(PeerDisplayText.templateFragment(chat.title)).")

        // The alert quotes the peer's name, so a rename closes it.
        var renamed = chat
        renamed.title = "New peer name"
        #expect(answer != SelectedMessagesDeletion(workspace: workspace, chat: renamed))
    }

    @Test(arguments: [false, true])
    func unnamedConversationsExplainWhoLosesTheMessageWithoutQuotingARawIdentifier(direct: Bool) {
        var chat = ChatItem.samples[direct ? 1 : 0]
        chat.title = chat.id
        let workspace = selection(in: chat, messages: [message("sent", in: chat)])
        let body = SelectedMessagesDeletion(workspace: workspace, chat: chat).message(locale: english)

        #expect(
            body
                == "Delete From This Device hides it only on this Mac. Delete for Everyone removes it for everyone in "
                + (direct ? "this chat." : "this group."))
        #expect(!body.contains(chat.id))
    }

    @Test func someoneElsesMessageLeavesOnlyDeleteForMe() {
        // In a group where the user is not an admin, a message from another member can only be
        // hidden here, so the whole selection is offered Delete From This Device and nothing else.
        let chat = ChatItem.samples[0]
        let first = message("first", in: chat)
        let second = message("second", in: chat)
        let incoming = message("incoming", in: chat, outgoing: false)
        let workspace = selection(in: chat, messages: [first, second, incoming])
        let answer = SelectedMessagesDeletion(workspace: workspace, chat: chat)

        #expect(answer.canDelete)
        #expect(!answer.canDeleteForEveryone)
        #expect(answer.title(locale: english) == "Delete 3 Messages?")
        #expect(answer.choices.map(\.scope) == [.forMe])
        #expect(answer.choices.map { $0.title(locale: english) } == ["Delete From This Device"])
        #expect(answer.message(locale: english) == "These messages will be hidden on this Mac only.")

        // Delete From This Device never names the chat, so a rename must not close its alert.
        var renamed = chat
        renamed.title = "Renamed group"
        #expect(answer == SelectedMessagesDeletion(workspace: workspace, chat: renamed))

        workspace.selectedTimelineMessageIds = [incoming.id]
        let single = SelectedMessagesDeletion(workspace: workspace, chat: chat)
        #expect(single.canDelete && single.choices.map(\.scope) == [.forMe])
        #expect(single.title(locale: english) == "Delete 1 Message?")
        #expect(single.message(locale: english) == "This message will be hidden on this Mac only.")
    }

    @Test func groupAdminGetsDeleteForEveryoneOnOthersMessages() {
        let chat = ChatItem.samples[0]
        let incoming = message("incoming", in: chat, outgoing: false)
        let workspace = selection(in: chat, messages: [incoming])
        workspace.conversationMetadataByChat[chat.id] =
            ConversationMetadata(memberCount: 3, disappearingMessageSecs: 0, isSelfAdmin: true)
        let answer = SelectedMessagesDeletion(workspace: workspace, chat: chat)

        #expect(answer.choices.map(\.scope) == [.forMe, .forEveryone])
        #expect(
            answer.message(locale: english)
                == "Delete From This Device hides it only on this Mac. Delete for Everyone removes it for everyone in "
                + "“\(PeerDisplayText.templateFragment(chat.title))”.")
    }

    @Test func aSelectedRowOutsideTheLoadedWindowTurnsDeleteOff() {
        let chat = ChatItem.samples[0]
        let workspace = selection(in: chat, messages: [message("loaded", in: chat)])
        workspace.selectedTimelineMessageIds.insert("scrolled-away")

        #expect(!SelectedMessagesDeletion(workspace: workspace, chat: chat).canDelete)
    }

    @Test func deleteForMeHidesTheWholeMixedSelection() async {
        let chat = ChatItem.samples[0]
        let mine = message("mine", in: chat)
        let incoming = message("incoming", in: chat, outgoing: false)
        let failed = message("failed", in: chat, failed: true)
        let workspace = selection(in: chat, messages: [mine, incoming, failed])
        let answer = SelectedMessagesDeletion(workspace: workspace, chat: chat)
        var discarded: [String] = []

        await answer.deleteIfCurrent(scope: .forMe, in: commands(workspace)) { discarded.append($0.id) }

        #expect(discarded == [failed.id])
        let accountId = workspace.activeAccountId ?? ""
        #expect(workspace.hiddenMessageIds(accountId: accountId, groupIdHex: chat.id) == [mine.id, incoming.id])
        #expect(workspace.selectedTimelineMessageIds.isEmpty)
    }

    @Test func deleteForMeHidesASelectionInOneBatch() async {
        let chat = ChatItem.samples[0]
        let kept = message("kept", in: chat)
        let hidden = ["one", "two", "three"].map { message($0, in: chat, outgoing: $0 != "two") }
        let workspace = selection(in: chat, messages: hidden + [kept])
        workspace.selectedTimelineMessageIds = Set(hidden.map(\.id))
        let revision = workspace.selectedChatRevision

        await workspace.deleteSelectedMessages(scope: .forMe) { _ in Issue.record("unexpected discard") }

        let accountId = workspace.activeAccountId ?? ""
        #expect(workspace.hiddenMessageIds(accountId: accountId, groupIdHex: chat.id) == Set(hidden.map(\.id)))
        #expect(workspace.messageTimelineStores[chat.id]?.messageIDs == [kept.id])
        // One projection for the whole selection, not one per message: the `+1` is the single
        // `applyProjection` in `hideMessageLocally`.
        #expect(workspace.selectedChatRevision == revision &+ 1)
        #expect(workspace.selectedTimelineMessageIds.isEmpty)
    }

    @Test func aMessageSelectedDuringTheBatchStaysSelected() async {
        let chat = ChatItem.samples[0]
        let deleted = [message("first", in: chat), message("second", in: chat)]
        let added = message("added", in: chat)
        let runtime = FakeMarmotRuntime(accounts: [])
        runtime.messageActionGate.isEnabled = true
        let workspace = selection(in: chat, messages: deleted + [added])
        workspace.client = runtime
        workspace.selectedTimelineMessageIds = Set(deleted.map(\.id))
        let answer = SelectedMessagesDeletion(workspace: workspace, chat: chat)
        let context = commands(workspace)

        let batch = Task { @MainActor in
            await answer.deleteIfCurrent(scope: .forEveryone, in: context) { _ in
                Issue.record("unexpected discard")
            }
        }
        await runtime.messageActionGate.waitUntilReached()
        workspace.toggleMessageSelection(added)
        runtime.releaseMessageActionGate()
        await batch.value

        #expect(runtime.deleteMessageCallCount == 2)
        #expect(workspace.selectedTimelineMessageIds == [added.id])
        #expect(workspace.isTimelineSelectionMode)
    }

    @Test func aBatchFinishingAfterAnAccountSwitchLeavesTheNewSelectionAlone() async {
        // Both accounts are in the group, so the second one can select the very ids being deleted.
        let chat = ChatItem.samples[0]
        let failed = message("failed", in: chat, failed: true)
        let workspace = selection(in: chat, messages: [failed])

        await workspace.deleteSelectedMessages(scope: .forMe) { _ in
            workspace.activeAccountId = AccountItem.samples[1].id
            workspace.selectedTimelineMessageIds = [failed.id]
        }

        #expect(workspace.selectedTimelineMessageIds == [failed.id])
    }

    @Test func deleteForMeAfterAnAccountSwitchKeepsTheHideButLeavesTheNewTranscript() async {
        // The hide lands after the discard is awaited. If another account with the same group
        // open is active by then, the first account still keeps its hide, but the transcript
        // on screen is the second account's and must not lose rows it never hid.
        let chat = ChatItem.samples[0]
        let delivered = message("delivered", in: chat)
        let failed = message("failed", in: chat, failed: true)
        let workspace = selection(in: chat, messages: [delivered, failed])
        let firstAccountId = workspace.activeAccountId ?? ""
        let secondAccountId = AccountItem.samples[1].id

        await workspace.deleteSelectedMessages(scope: .forMe) { _ in
            workspace.activeAccountId = secondAccountId
            workspace.messageTimelineStores[chat.id] = .loaded(with: [delivered, failed])
        }

        #expect(workspace.hiddenMessageIds(accountId: firstAccountId, groupIdHex: chat.id) == [delivered.id])
        #expect(workspace.hiddenMessageIds(accountId: secondAccountId, groupIdHex: chat.id).isEmpty)
        #expect(Set(workspace.messageTimelineStores[chat.id]?.messageIDs ?? []) == [delivered.id, failed.id])
    }

    @Test func directChatNeverOffersDeleteForEveryoneOnThePeersMessage() async {
        // An admin flag never lets the user retract the peer's message in a direct chat.
        let chat = ChatItem.samples[1]
        let mine = message("mine", in: chat)
        let peer = message("peer", in: chat, outgoing: false)
        let runtime = FakeMarmotRuntime(accounts: [])
        let workspace = selection(in: chat, messages: [mine, peer])
        workspace.client = runtime
        workspace.conversationMetadataByChat[chat.id] =
            ConversationMetadata(memberCount: 2, disappearingMessageSecs: 0, isSelfAdmin: true)
        let answer = SelectedMessagesDeletion(workspace: workspace, chat: chat)

        #expect(answer.choices.map(\.scope) == [.forMe])
        #expect(!answer.canDeleteForEveryone)
        await answer.deleteIfCurrent(scope: .forEveryone, in: commands(workspace)) { _ in
            Issue.record("acted on a scope the alert never offered")
        }
        #expect(workspace.selectedTimelineMessageIds == [mine.id, peer.id])
        #expect(runtime.deletedMessage == nil)
    }

    @Test func deleteForEveryoneRefusesASelectionThatDoesNotAllowIt() async {
        let chat = ChatItem.samples[0]
        let mine = message("mine", in: chat)
        let incoming = message("incoming", in: chat, outgoing: false)
        let workspace = selection(in: chat, messages: [mine, incoming])
        let answer = SelectedMessagesDeletion(workspace: workspace, chat: chat)

        await answer.deleteIfCurrent(scope: .forEveryone, in: commands(workspace)) { _ in
            Issue.record("acted on a scope the alert never offered")
        }
        await workspace.deleteSelectedMessages(scope: .forEveryone) { _ in Issue.record("unexpected discard") }

        #expect(workspace.selectedTimelineMessageIds == [mine.id, incoming.id])
        let accountId = workspace.activeAccountId ?? ""
        #expect(workspace.hiddenMessageIds(accountId: accountId, groupIdHex: chat.id).isEmpty)
    }

    @Test func localOnlyRemovalKeepsItsScopeAcrossARename() async {
        let chat = ChatItem.samples[0]
        let first = message("first-failure", in: chat, failed: true)
        let second = message("second-failure", in: chat, failed: true)
        let workspace = selection(in: chat, messages: [first, second])
        let answer = SelectedMessagesDeletion(workspace: workspace, chat: chat)
        #expect(answer.title(locale: english) == "Remove 2 Unsent Messages?")
        #expect(answer.choices.map { $0.title(locale: english) } == ["Remove"])
        #expect(answer.message(locale: english) == "Nobody received them, so they’re removed from this device only.")

        var renamed = chat
        renamed.title = "Renamed group"
        #expect(answer == SelectedMessagesDeletion(workspace: workspace, chat: renamed))
        var discarded: [String] = []
        await answer.deleteIfCurrent(scope: .forMe, in: commands(workspace)) { discarded.append($0.id) }
        #expect(Set(discarded) == [first.id, second.id])
        #expect(workspace.selectedTimelineMessageIds.isEmpty)
    }

    @Test func staleAnswerCannotDiscardAReplacementSelectionOfTheSameSize() async {
        let chat = ChatItem.samples[0]
        let initial = message("original", in: chat, failed: true)
        let replacement = message("replacement", in: chat, failed: true)
        let workspace = selection(in: chat, messages: [initial, replacement])
        workspace.selectedTimelineMessageIds = [initial.id]
        let pending = SelectedMessagesDeletion(workspace: workspace, chat: chat)
        workspace.selectedTimelineMessageIds = [replacement.id]

        await pending.deleteIfCurrent(scope: .forMe, in: commands(workspace)) { _ in
            Issue.record("discarded an unconfirmed send")
        }
        #expect(workspace.selectedTimelineMessageIds == [replacement.id])
    }

    @Test func exchangingSkippedRowsRequiresANewDestructiveAnswer() async {
        let chat = ChatItem.samples[0]
        let failed = message("failed-send", in: chat, failed: true)
        let first = message("first-peer-message", in: chat, outgoing: false)
        let replacement = message("other-peer-message", in: chat, outgoing: false)
        let workspace = selection(in: chat, messages: [failed, first, replacement])
        workspace.selectedTimelineMessageIds = [failed.id, first.id]
        let answer = SelectedMessagesDeletion(workspace: workspace, chat: chat)
        workspace.selectedTimelineMessageIds = [failed.id, replacement.id]

        await answer.deleteIfCurrent(scope: .forMe, in: commands(workspace)) { _ in
            Issue.record("discarded against a changed selection")
        }
        #expect(workspace.selectedTimelineMessageIds == [failed.id, replacement.id])
    }

    @Test func deliveryAndPermissionChangesInvalidateAPendingAnswer() async {
        let chat = ChatItem.samples[0]
        let sent = message("mine", in: chat)
        let incoming = message("peer", in: chat, outgoing: false)
        let workspace = selection(in: chat, messages: [sent, incoming])
        let pending = SelectedMessagesDeletion(workspace: workspace, chat: chat)

        workspace.conversationMetadataByChat[chat.id] =
            ConversationMetadata(memberCount: 3, disappearingMessageSecs: 0, isSelfAdmin: true)
        let adminAnswer = SelectedMessagesDeletion(workspace: workspace, chat: chat)
        #expect(adminAnswer.canDeleteForEveryone && !pending.canDeleteForEveryone)
        await pending.deleteIfCurrent(scope: .forMe, in: commands(workspace)) { _ in
            Issue.record("unexpected local removal")
        }
        #expect(workspace.selectedTimelineMessageIds == [sent.id, incoming.id])

        workspace.messageTimelineStores[chat.id] = .loaded(with: [message(sent.id, in: chat, failed: true), incoming])
        await adminAnswer.deleteIfCurrent(scope: .forEveryone, in: commands(workspace)) { _ in
            Issue.record("discard was not confirmed")
        }
        #expect(workspace.selectedTimelineMessageIds == [sent.id, incoming.id])
    }

    @Test func changingChatOrAccountInvalidatesTheOldAnswerEvenForIdenticalMessageIDs() async {
        let original = ChatItem.samples[1]
        let other = ChatItem.samples[2]
        let workspace = selection(in: original, messages: [message("same-id", in: original, failed: true)])
        let oldContext = commands(workspace)
        let answer = SelectedMessagesDeletion(workspace: workspace, chat: original)

        workspace.selectChat(other)
        workspace.messageTimelineStores[other.id] = .loaded(with: [message("same-id", in: other, failed: true)])
        workspace.selectedTimelineMessageIds = ["same-id"]
        await answer.deleteIfCurrent(scope: .forMe, in: oldContext) { _ in Issue.record("discarded from another chat") }
        #expect(workspace.selectedTimelineMessageIds == ["same-id"])

        workspace.activeAccountId = AccountItem.samples[1].id
        workspace.selectChat(original)
        workspace.messageTimelineStores[original.id] = .loaded(with: [message("same-id", in: original, failed: true)])
        workspace.selectedTimelineMessageIds = ["same-id"]
        let newContext = commands(workspace)
        #expect(newContext.activeChat(matching: original.id) != nil)
        let newAnswer = SelectedMessagesDeletion(workspace: workspace, chat: original)
        #expect(newAnswer.unsentIds == answer.unsentIds && newAnswer.selectedIds == answer.selectedIds)
        #expect(newAnswer.accountId != answer.accountId)
        await answer.deleteIfCurrent(scope: .forMe, in: newContext) { _ in
            Issue.record("discarded from another account")
        }
        #expect(workspace.selectedTimelineMessageIds == ["same-id"])
    }

    private func commands(_ workspace: WorkspaceState) -> MessengerCommandContext {
        MessengerCommandContext(
            workspace: workspace, accountID: workspace.activeAccountId ?? "", isMessengerWindowTarget: { true })
    }

    private func selection(in chat: ChatItem, messages: [MessageItem]) -> WorkspaceState {
        let workspace = WorkspaceState.preview()
        workspace.selectChat(chat)
        workspace.messageTimelineStores[chat.id] = .loaded(with: messages)
        workspace.selectedTimelineMessageIds = Set(messages.map(\.id))
        return workspace
    }

    private func message(_ id: String, in chat: ChatItem, outgoing: Bool = true, failed: Bool = false) -> MessageItem {
        MessageItem(
            id: id, groupIdHex: chat.id, sourceMessageIdHex: nil,
            senderAccountIdHex: outgoing ? AccountItem.samples[0].accountIdHex : "peer",
            senderName: outgoing ? "Me" : "Peer", body: id, sentAt: .now,
            invalidationStatus: failed ? "local_publish_failed" : nil, isOutgoing: outgoing)
    }
}
