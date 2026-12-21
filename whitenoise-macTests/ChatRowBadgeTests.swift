//
//  ChatRowBadgeTests.swift
//  whitenoise-macTests
//
//  Which unread signals a chat-list row draws, and when a menu offers Mark as Unread.
//

import Foundation
import Testing

@testable import whitenoise_mac

struct ChatRowBadgeTests {
    /// An ended group's row draws no unread count and no mention badge, even with unread messages
    /// still on it: the row reads "Group ended", and the Unread list already leaves it out.
    @Test func endedGroupWithUnreadMessagesShowsNoUnreadBadge() {
        let chat = groupChat(lifecycle: .ended, unreadCount: 3, unreadMentionCount: 1)

        #expect(chat.hasUnread)
        #expect(!ChatRowBadge.showsUnread(for: chat))
    }

    /// A group still ending keeps its unread count beside the "Ending" capsule.
    @Test func endingGroupWithUnreadMessagesKeepsItsUnreadBadge() {
        let chat = groupChat(lifecycle: .ending, unreadCount: 3)

        #expect(ChatRowBadge.showsUnread(for: chat))
    }

    @Test func activeGroupWithUnreadMessagesShowsItsUnreadBadge() {
        let chat = groupChat(lifecycle: .active, unreadCount: 3)

        #expect(ChatRowBadge.showsUnread(for: chat))
    }

    @Test func activeGroupWithoutUnreadMessagesShowsNoUnreadBadge() {
        let chat = groupChat(lifecycle: .active)

        #expect(!ChatRowBadge.showsUnread(for: chat))
    }

    /// A reminder on an ended group draws no dot either: the row menu offers only Clear Unread.
    @Test func endedGroupMarkedUnreadShowsNoDot() {
        let chat = groupChat(lifecycle: .ended, manuallyMarkedUnread: true)

        #expect(chat.hasUnread)
        #expect(!ChatRowBadge.showsUnread(for: chat))
    }

    /// A group upgraded to a successor keeps its count for now. It also sits under Left, so this
    /// pins today's behavior rather than a decision: only the ended row was changed.
    @Test func reinitializedGroupWithUnreadMessagesKeepsItsUnreadBadge() {
        let chat = groupChat(lifecycle: .reinitialized, unreadCount: 3)

        #expect(ChatRowBadge.showsUnread(for: chat))
    }

    /// An ended group's reminder would show up nowhere (no dot, not in the Unread list), so
    /// neither the row menu nor the Conversation menu offers Mark as Unread on it.
    @Test func endedGroupOffersNoMarkAsUnread() {
        let chat = groupChat(lifecycle: .ended)

        #expect(!ChatRowBadge.offersUnreadToggle(for: chat))
        #expect(
            !ConversationUnreadMenuAction.isEnabled(
                action: ConversationUnreadMenuAction.resolve(for: chat),
                canChangePreferences: true,
                hasConversationSnapshot: true,
                offersUnreadToggle: ChatRowBadge.offersUnreadToggle(for: chat)
            )
        )
    }

    /// A reminder set before the group ended can still be cleared.
    @Test func endedGroupAlreadyMarkedUnreadKeepsClearUnread() {
        let chat = groupChat(lifecycle: .ended, manuallyMarkedUnread: true)

        #expect(ChatRowBadge.offersUnreadToggle(for: chat))
        #expect(ConversationUnreadMenuAction.resolve(for: chat) == .clearUnreadReminder)
    }

    /// Mark as Read on an ended group with unread messages stays available: it clears the count.
    @Test func endedGroupWithUnreadMessagesKeepsMarkAsRead() {
        let chat = groupChat(lifecycle: .ended, unreadCount: 2)

        #expect(ConversationUnreadMenuAction.resolve(for: chat) == .markRead)
        #expect(
            ConversationUnreadMenuAction.isEnabled(
                action: .markRead,
                canChangePreferences: true,
                hasConversationSnapshot: true,
                offersUnreadToggle: ChatRowBadge.offersUnreadToggle(for: chat)
            )
        )
    }

    @Test(arguments: [GroupLifecycle.active, .ending, .reinitialized])
    func groupsNotEndedOfferMarkAsUnread(lifecycle: GroupLifecycle) {
        #expect(ChatRowBadge.offersUnreadToggle(for: groupChat(lifecycle: lifecycle)))
    }

    /// Leaving, or being removed from, a group keeps its unread count, as on iOS: only an ended
    /// group drops it.
    @Test(arguments: [ChatSelfMembership.left, .removed])
    func departedGroupWithUnreadMessagesKeepsItsUnreadBadge(membership: ChatSelfMembership) {
        let chat = groupChat(lifecycle: .active, membership: membership, unreadCount: 3)

        #expect(chat.belongsToLeft)
        #expect(ChatRowBadge.showsUnread(for: chat))
    }

    private func groupChat(
        lifecycle: GroupLifecycle,
        membership: ChatSelfMembership = .member,
        unreadCount: Int = 0,
        unreadMentionCount: Int = 0,
        hasUnread: Bool? = nil,
        manuallyMarkedUnread: Bool = false
    ) -> ChatItem {
        ChatItem(
            id: "group",
            title: "Planning",
            subtitle: "",
            preview: "Alice: hi",
            updatedAt: nil,
            avatarSeed: "seed",
            pictureURL: nil,
            unreadCount: unreadCount,
            // MDK's `hasUnread` covers the manual reminder too (a dot at count 0).
            hasUnread: hasUnread ?? (unreadCount > 0 || manuallyMarkedUnread),
            manuallyMarkedUnread: manuallyMarkedUnread,
            unreadMentionCount: unreadMentionCount,
            isDirect: false,
            pendingConfirmation: false,
            selfMembership: membership,
            lifecycle: lifecycle
        )
    }
}
