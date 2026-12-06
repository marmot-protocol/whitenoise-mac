import Foundation
import Testing

@testable import whitenoise_mac

@MainActor
struct SelectedMessagesDeletionTests {
    private let english = Locale(identifier: "en")

    @Test func mixedSelectionExplainsEachRemovalAndLeavesIneligibleMessagesAlone() {
        let chat = ChatItem.samples[0]
        let sent = message("delivered", in: chat)
        let failed = message("failed", in: chat, failed: true)
        let incoming = message("incoming", in: chat, outgoing: false)
        let workspace = selection(in: chat, messages: [sent, failed, incoming])
        let answer = SelectedMessagesDeletion(workspace: workspace, chat: chat)

        #expect(answer.hasEligibleMessages)
        #expect(answer.title(locale: english) == "Delete 1 Message for Everyone?")
        #expect(answer.actionTitle(locale: english) == "Delete for Everyone")
        let body = answer.message(locale: english)
        #expect(body.contains("removed for everyone in") && body.contains(chat.title))
        #expect(body.contains("1 unsent message will be removed from this device only"))
        #expect(body.contains("1 other selected message will stay"))

        workspace.selectedTimelineMessageIds = [incoming.id]
        #expect(!SelectedMessagesDeletion(workspace: workspace, chat: chat).hasEligibleMessages)
    }

    @Test func directChatNamesThePeerAndCountsOnlyMessagesRemovedForEveryone() {
        let chat = ChatItem.samples[1]
        let first = message("first", in: chat)
        let second = message("second", in: chat)
        let peer = message("peer", in: chat, outgoing: false)
        let workspace = selection(in: chat, messages: [first, second, peer])
        let answer = SelectedMessagesDeletion(workspace: workspace, chat: chat)

        #expect(answer.title(locale: english) == "Delete 2 Messages for Everyone?")
        #expect(answer.message(locale: english).contains("removed for you and"))
        #expect(answer.message(locale: english).contains(chat.title))
        #expect(answer.message(locale: english).contains("1 other selected message will stay"))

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

        #expect(body.contains(direct ? "everyone in this chat" : "everyone in this group"))
        #expect(!body.contains(chat.id))
    }

    @Test func localOnlyRemovalKeepsItsScopeAcrossARename() async {
        let chat = ChatItem.samples[0]
        let first = message("first-failure", in: chat, failed: true)
        let second = message("second-failure", in: chat, failed: true)
        let workspace = selection(in: chat, messages: [first, second])
        let answer = SelectedMessagesDeletion(workspace: workspace, chat: chat)
        #expect(answer.title(locale: english) == "Remove 2 Unsent Messages?")
        #expect(answer.actionTitle(locale: english) == "Remove")
        #expect(answer.message(locale: english) == "Nobody received them, so they’re removed from this device only.")

        var renamed = chat
        renamed.title = "Renamed group"
        #expect(answer == SelectedMessagesDeletion(workspace: workspace, chat: renamed))
        var discarded: [String] = []
        await answer.deleteIfCurrent(in: commands(workspace)) { discarded.append($0.id) }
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

        await pending.deleteIfCurrent(in: commands(workspace)) { _ in Issue.record("discarded an unconfirmed send") }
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

        await answer.deleteIfCurrent(in: commands(workspace)) { _ in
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
        #expect(adminAnswer.title(locale: english) == "Delete 2 Messages for Everyone?")
        await pending.deleteIfCurrent(in: commands(workspace)) { _ in Issue.record("unexpected local removal") }
        #expect(workspace.selectedTimelineMessageIds == [sent.id, incoming.id])

        workspace.messageTimelineStores[chat.id] = .loaded(with: [message(sent.id, in: chat, failed: true), incoming])
        await adminAnswer.deleteIfCurrent(in: commands(workspace)) { _ in Issue.record("discard was not confirmed") }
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
        await answer.deleteIfCurrent(in: oldContext) { _ in Issue.record("discarded from another chat") }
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
        await answer.deleteIfCurrent(in: newContext) { _ in Issue.record("discarded from another account") }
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
