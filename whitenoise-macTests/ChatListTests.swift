//
//  ChatListTests.swift
//  whitenoise-macTests
//
//  The sidebar: chat-row projection and enrichment, ordering, pinning, archiving,
//  filters, chat restoration and message search.
//
//  Split out of `whitenoise_macTests.swift` verbatim: every test body below is the
//  one that lived in that file, moved rather than rewritten.
//

import AppKit
import Combine
import CryptoKit
import Darwin
import Foundation
import ImageIO
import MarmotKit
import Observation
import SwiftUI
import Testing
import UniformTypeIdentifiers
import UserNotifications
import os

@testable import whitenoise_mac

struct ChatListTests: WorkspaceTestSupport {
    @MainActor
    @Test func settingANicknameRelabelsChatRowsAndTheLiveTimelineWithoutTouchingOtherRows() async throws {
        let account = desktopAccount()
        let contact = String(repeating: "2", count: 64)
        let other = String(repeating: "3", count: 64)
        let directMessage = ChatItem(
            id: "dm",
            title: "Alice",
            subtitle: "Direct message",
            preview: "Hello",
            updatedAt: Date(timeIntervalSince1970: 1_700_000_000),
            avatarSeed: contact,
            pictureURL: nil,
            unreadCount: 0,
            isDirect: true
        )
        let otherDirectMessage = ChatItem(
            id: "dm-other",
            title: "Bob",
            subtitle: "Direct message",
            preview: "Hi",
            updatedAt: Date(timeIntervalSince1970: 1_700_000_001),
            avatarSeed: other,
            pictureURL: nil,
            unreadCount: 0,
            isDirect: true
        )
        let group = ChatItem(
            id: "group",
            title: "Book club",
            subtitle: "Group message",
            preview: "Hey",
            updatedAt: Date(timeIntervalSince1970: 1_700_000_002),
            avatarSeed: "group",
            pictureURL: nil,
            unreadCount: 0
        )
        let fromContact = MessageItem(
            id: "m1",
            groupIdHex: "dm",
            senderAccountIdHex: contact,
            senderName: "Alice",
            body: "Hello",
            sentAt: Date(timeIntervalSince1970: 1_700_000_000),
            timelineAt: 1_700_000_000,
            isOutgoing: false
        )
        let fromOther = MessageItem(
            id: "m2",
            groupIdHex: "dm",
            senderAccountIdHex: other,
            senderName: "Bob",
            body: "Hi",
            sentAt: Date(timeIntervalSince1970: 1_700_000_001),
            timelineAt: 1_700_000_001,
            isOutgoing: false,
            replyContext: MessageReplyContext(targetMessageId: "m1", senderName: "Alice", body: "Hello")
        )
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("whitenoise-nickname-projection-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        let state = WorkspaceState(
            accounts: [AccountItem(summary: account)],
            chatsByAccount: [account.label: [group, otherDirectMessage, directMessage]],
            messagesByChat: ["dm": [fromContact, fromOther]],
            contactNicknameStore: ContactNicknameFileStore(directoryURL: directory),
            clientFactory: { FakeMarmotRuntime(accounts: [account]) }
        )
        state.activeAccountId = account.label
        state.selection = .chat("dm")

        state.setContactNickname("Mum", forContactAccountIdHex: contact)

        let renamed = try #require(state.chatItem(accountId: account.label, chatId: "dm"))
        #expect(renamed.title == "Mum")
        #expect(renamed.publishedTitle == "Alice")
        #expect(state.chatItem(accountId: account.label, chatId: "dm-other") == otherDirectMessage)
        #expect(state.chatItem(accountId: account.label, chatId: "group") == group)
        #expect(state.timelineMessage(groupIdHex: "dm", messageId: "m1")?.senderName == "Mum")
        #expect(state.timelineMessage(groupIdHex: "dm", messageId: "m1")?.publishedSenderName == "Alice")
        #expect(state.timelineMessage(groupIdHex: "dm", messageId: "m2")?.senderName == "Bob")
        #expect(state.timelineMessage(groupIdHex: "dm", messageId: "m2")?.publishedSenderName == nil)
        // The quote of the relabeled sender follows without waiting for a reprojection.
        #expect(state.timelineMessage(groupIdHex: "dm", messageId: "m2")?.replyContext?.senderName == "Mum")

        state.setContactNickname("   ", forContactAccountIdHex: contact)

        let restored = try #require(state.chatItem(accountId: account.label, chatId: "dm"))
        #expect(restored.title == "Alice")
        #expect(restored.publishedTitle == nil)
        #expect(state.timelineMessage(groupIdHex: "dm", messageId: "m1")?.senderName == "Alice")
        #expect(state.timelineMessage(groupIdHex: "dm", messageId: "m2")?.replyContext?.senderName == "Alice")
        #expect(state.contactNickname(forContactAccountIdHex: contact) == nil)
    }

    /// MarmotKit seeds a prepared row's avatar with a presentation cache key — a SHA-256, never the
    /// peer's id. Chat info keys its nickname row off `directPeerAccountIdHex`, so a seed-derived
    /// peer stored the nickname against that hash and it labelled nobody, anywhere.
    @MainActor
    @Test func aPreparedDirectRowNamesItsPeerByIdNotByAvatarCacheKey() throws {
        let account = desktopAccount()
        let aliceIdHex = String(repeating: "a1", count: 32)
        let cacheKey = String(repeating: "9f", count: 32)
        let presented = PresentedChatRowFfi(
            draftVersion: nil,
            preview: .message,
            actions: ChatListRowActionsFfi(
                canMarkRead: false, canMarkUnread: true, canPin: true, canUnpin: false,
                canMute: true, canUnmute: false, canArchive: true, canRestore: false,
                canStartLeave: true, canDeleteLocal: false
            ),
            row: chatListRow(groupIdHex: "dm", title: "Alice", preview: "Hi", sender: aliceIdHex, timelineAt: 1),
            presentation: ConversationPresentationFfi(
                title: .literal(text: "Alice"),
                avatar: .remoteImage(url: "https://example.com/alice.png", cacheKey: cacheKey),
                titleSource: .peerProfile,
                avatarSource: .peerProfile,
                peerId: aliceIdHex,
                resolution: .cached
            ),
            avatarAsset: nil
        )
        let chat = ChatItem(presented: presented, activeAccountIdHex: account.accountIdHex)
        #expect(chat.avatarSeed == aliceIdHex)
        #expect(chat.directPeerAccountIdHex == aliceIdHex)
        // Carried through the row rebuild that keeps resolved metadata across a delta — and so is
        // the published name behind a nickname, or clearing the nickname could never restore it.
        let nicknamed = chat.applyingNickname("Ali")
        let merged = ChatListOrdering.preservingResolvedMetadata(in: chat, from: nicknamed)
        #expect(merged.directPeerAccountIdHex == aliceIdHex)
        #expect(merged.title == "Ali")
        #expect(merged.applyingNickname(nil).title == "Alice")

        let state = WorkspaceState(
            accounts: [AccountItem(summary: account)],
            chatsByAccount: [account.label: [chat]],
            clientFactory: { FakeMarmotRuntime(accounts: [account]) }
        )
        state.activeAccountId = account.label

        state.setContactNickname("Ali", forContactAccountIdHex: try #require(chat.directPeerAccountIdHex))

        #expect(state.contactNickname(forContactAccountIdHex: aliceIdHex) == "Ali")
        #expect(state.contactNickname(forContactAccountIdHex: cacheKey) == nil)
        #expect(state.chatItem(accountId: account.label, chatId: "dm")?.title == "Ali")
        #expect(state.existingDirectChat(peerAccountIdHex: aliceIdHex)?.id == "dm")
    }

    /// The reported bug: a two-person conversation someone named is a group, but MDK still hands
    /// its row the other member's id, so a nickname for that member replaced the group's name.
    @MainActor
    @Test func aNicknameNeverRetitlesANamedTwoMemberGroup() {
        let aliceIdHex = String(repeating: "a1", count: 32)
        var row = chatListRow(groupIdHex: "club", title: "Book club", preview: "Hi", sender: aliceIdHex, timelineAt: 1)
        row.groupName = "Book club"
        row.conversationKind = .group
        var presented = Self.presentedChatRow(row)
        presented.presentation.titleSource = .group
        presented.presentation.avatarSource = .peerProfile
        presented.presentation.peerId = aliceIdHex

        let chat = ChatItem(presented: presented, activeAccountIdHex: "me", nickname: "Ali")

        #expect(chat.title == "Book club")
        #expect(chat.publishedTitle == nil)
        #expect(chat.directPeerAccountIdHex == nil)
        #expect(!chat.isDirect)
    }

    /// A rename has to reach the "Name: message" line of every chat that person last spoke in —
    /// including groups, which carry no nicknamed title to relabel — and it has to land on the
    /// gesture rather than waiting for that chat's next message.
    @MainActor
    @Test func settingANicknameReattributesChatRowPreviews() async throws {
        let account = desktopAccount()
        let contact = String(repeating: "2", count: 64)
        let other = String(repeating: "3", count: 64)
        func row(id: String, title: String, sender: String, senderName: String, body: String) -> ChatItem {
            ChatItem(
                id: id,
                title: title,
                subtitle: "Group message",
                preview: "\(isolated(senderName)): \(body)",
                previewAttribution: ChatPreviewAttribution(
                    senderAccountIdHex: sender,
                    publishedSenderName: senderName,
                    body: body
                ),
                updatedAt: Date(timeIntervalSince1970: 1_700_000_000),
                avatarSeed: id,
                pictureURL: nil,
                unreadCount: 0
            )
        }
        let group = row(id: "group", title: "Book club", sender: contact, senderName: "Alice", body: "Hey")
        let otherGroup = row(id: "other-group", title: "Climbing", sender: other, senderName: "Bob", body: "Yo")
        let archived = row(id: "archived", title: "Old crew", sender: contact, senderName: "Alice", body: "Bye")
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("whitenoise-nickname-preview-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        let state = WorkspaceState(
            accounts: [AccountItem(summary: account)],
            chatsByAccount: [account.label: [group, otherGroup]],
            contactNicknameStore: ContactNicknameFileStore(directoryURL: directory),
            clientFactory: { FakeMarmotRuntime(accounts: [account]) }
        )
        state.activeAccountId = account.label
        state.setArchivedChats([archived], forAccountId: account.label)

        state.setContactNickname("Mum", forContactAccountIdHex: contact)

        #expect(state.chatItem(accountId: account.label, chatId: "group")?.preview == "\(isolated("Mum")): Hey")
        let relabeledArchive = state.archivedChatItem(accountId: account.label, chatId: "archived")
        #expect(relabeledArchive?.preview == "\(isolated("Mum")): Bye")
        // Another contact's row must not churn — the chat-list generation and the memoized
        // sidebar filter both key off these values.
        #expect(state.chatItem(accountId: account.label, chatId: "other-group") == otherGroup)

        state.setContactNickname(nil, forContactAccountIdHex: contact)

        #expect(state.chatItem(accountId: account.label, chatId: "group") == group)
        #expect(state.archivedChatItem(accountId: account.label, chatId: "archived") == archived)
    }

    /// The nickname also has to be folded in when the row is *projected*, not just patched onto
    /// rows already on screen — otherwise the next message in that chat brings the published name
    /// back.
    @MainActor
    @Test func projectedChatRowAttributesItsLastSenderByNickname() async throws {
        let account = desktopAccount()
        let contact = String(repeating: "2", count: 64)
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("whitenoise-nickname-projection-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        let store = ContactNicknameFileStore(directoryURL: directory)
        let state = WorkspaceState(
            accounts: [AccountItem(summary: account)],
            contactNicknameStore: store,
            clientFactory: { FakeMarmotRuntime(accounts: [account]) }
        )
        state.activeAccountId = account.label
        let activeAccount = try #require(state.activeAccount)

        let peerRow = ChatListRowFfi(
            groupIdHex: "group",
            archived: false,
            pendingConfirmation: false,
            title: "Book club",
            groupName: "Book club",
            avatarUrl: nil,
            avatar: nil,
            lastMessage: ChatListMessagePreviewFfi(
                messageIdHex: "message-1",
                sender: contact,
                senderDisplayName: "Alice",
                plaintext: "Hey",
                contentTokens: emptyMarkdownDocument(),
                kind: 9,
                timelineAt: 1_700_000_000,
                deleted: false
            ),
            unreadCount: 0,
            hasUnread: false,
            unreadMentionCount: 0,
            unreadMention: false,
            firstUnreadMessageIdHex: nil,
            lastReadMessageIdHex: nil,
            lastReadTimelineAt: nil,
            updatedAt: 1_700_000_000,
            selfMembership: .member
        )

        #expect(state.baseChatItem(from: peerRow, account: activeAccount).preview == "\(isolated("Alice")): Hey")

        state.setContactNickname("Mum", forContactAccountIdHex: contact)

        let projected = state.baseChatItem(from: peerRow, account: activeAccount)
        #expect(projected.preview == "\(isolated("Mum")): Hey")
        #expect(projected.previewAttribution?.publishedSenderName == "Alice")
        // An account added *after* someone nicknamed it still has that entry on file. It must
        // never surface as your own name: the row still reads "You".
        try store.write([contact: "Mum", account.accountIdHex: "Me"], forOwnerAccountIdHex: account.accountIdHex)
        state.loadContactNicknames()
        let ownRow = ChatListRowFfi(
            groupIdHex: "group",
            archived: false,
            pendingConfirmation: false,
            title: "Book club",
            groupName: "Book club",
            avatarUrl: nil,
            avatar: nil,
            lastMessage: ChatListMessagePreviewFfi(
                messageIdHex: "message-2",
                sender: account.accountIdHex,
                senderDisplayName: "Desktop",
                plaintext: "On my way",
                contentTokens: emptyMarkdownDocument(),
                kind: 9,
                timelineAt: 1_700_000_001,
                deleted: false
            ),
            unreadCount: 0,
            hasUnread: false,
            unreadMentionCount: 0,
            unreadMention: false,
            firstUnreadMessageIdHex: nil,
            lastReadMessageIdHex: nil,
            lastReadTimelineAt: nil,
            updatedAt: 1_700_000_001,
            selfMembership: .member
        )

        #expect(
            state.baseChatItem(from: ownRow, account: activeAccount).preview
                == String(format: L10n.string("You: %@"), "On my way")
        )
        #expect(state.baseChatItem(from: peerRow, account: activeAccount).preview == "\(isolated("Mum")): Hey")
    }

    /// Every row's preview attribution resolves against the nickname map, and a chat-list snapshot
    /// projects hundreds of rows at once. The snapshot behind that lookup must be built once per
    /// nickname revision, not once per row.
    @MainActor
    @Test func projectingManyChatRowsBuildsTheNicknameSnapshotOnce() async throws {
        let account = desktopAccount()
        let contact = String(repeating: "2", count: 64)
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("whitenoise-nickname-cost-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        let state = WorkspaceState(
            accounts: [AccountItem(summary: account)],
            contactNicknameStore: ContactNicknameFileStore(directoryURL: directory),
            clientFactory: { FakeMarmotRuntime(accounts: [account]) }
        )
        state.activeAccountId = account.label
        let activeAccount = try #require(state.activeAccount)
        state.setContactNickname("Mum", forContactAccountIdHex: contact)

        let rows = (0..<200).map { index in
            ChatListRowFfi(
                groupIdHex: "group-\(index)",
                archived: false,
                pendingConfirmation: false,
                title: "Book club \(index)",
                groupName: "Book club \(index)",
                avatarUrl: nil,
                avatar: nil,
                lastMessage: ChatListMessagePreviewFfi(
                    messageIdHex: "message-\(index)",
                    sender: contact,
                    senderDisplayName: "Alice",
                    plaintext: "Hey",
                    contentTokens: emptyMarkdownDocument(),
                    kind: 9,
                    timelineAt: 1_700_000_000,
                    deleted: false
                ),
                unreadCount: 0,
                hasUnread: false,
                unreadMentionCount: 0,
                unreadMention: false,
                firstUnreadMessageIdHex: nil,
                lastReadMessageIdHex: nil,
                lastReadTimelineAt: nil,
                updatedAt: 1_700_000_000,
                selfMembership: .member
            )
        }

        let baseline = state.contactNicknameSnapshotBuildCount
        let projected = rows.map { state.baseChatItem(from: $0, account: activeAccount) }

        #expect(projected.allSatisfy { $0.preview == "\(isolated("Mum")): Hey" })
        #expect(state.contactNicknameSnapshotBuildCount == baseline)
    }

    @MainActor
    @Test func ownAccountsCannotBeNicknamed() async throws {
        let account = desktopAccount()
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("whitenoise-nickname-self-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = ContactNicknameFileStore(directoryURL: directory)

        let state = WorkspaceState(
            accounts: [AccountItem(summary: account)],
            contactNicknameStore: store,
            clientFactory: { FakeMarmotRuntime(accounts: [account]) }
        )
        state.activeAccountId = account.label

        #expect(!state.canSetContactNickname(forContactAccountIdHex: account.accountIdHex))
        state.setContactNickname("Me", forContactAccountIdHex: account.accountIdHex)

        #expect(state.contactNickname(forContactAccountIdHex: account.accountIdHex) == nil)
        #expect(try store.loadAll().isEmpty)
    }

    @MainActor
    @Test func projectedChatRowTimestampUsesLastMessageTime() async throws {
        let lastMessageAt: UInt64 = 1_700_000_000
        let projectionRefreshedAt: UInt64 = 1_800_000_000
        let row = ChatListRowFfi(
            groupIdHex: "direct-group",
            archived: false,
            pendingConfirmation: false,
            title: "Alice",
            groupName: "",
            avatarUrl: nil,
            avatar: nil,
            lastMessage: ChatListMessagePreviewFfi(
                messageIdHex: "message-1",
                sender: "alice1234567890alice1234567890alice1234567890alice1234567890",
                senderDisplayName: "Alice",
                plaintext: "A prior message",
                contentTokens: emptyMarkdownDocument(),
                kind: 9,
                timelineAt: lastMessageAt,
                deleted: false
            ),
            unreadCount: 0,
            hasUnread: false,
            unreadMentionCount: 0,
            unreadMention: false,
            firstUnreadMessageIdHex: nil,
            lastReadMessageIdHex: nil,
            lastReadTimelineAt: nil,
            updatedAt: projectionRefreshedAt,
            selfMembership: .member
        )

        let chat = ChatItem(row: row, activeAccountIdHex: "self")

        #expect(chat.updatedAt == Date(timeIntervalSince1970: TimeInterval(lastMessageAt)))
    }

    /// Device linking imports a chat's history, which moves MDK's activity time to the moment it
    /// arrived. The row keeps sorting by that, but it prints when the last message was sent —
    /// otherwise every imported chat reads as active at the minute of the link.
    @MainActor
    @Test func importedChatRowPrintsItsLastMessageTimeNotItsActivityTime() {
        let sentAt: UInt64 = 1_700_000_000
        let importedAt: UInt64 = sentAt + 3_600
        var row = chatListRow(
            groupIdHex: "imported", title: "XTest", preview: "hello", sender: "peer", timelineAt: sentAt)
        row.activitySortAt = importedAt

        let chat = ChatItem(row: row, activeAccountIdHex: "self")
        let now = Date(timeIntervalSince1970: TimeInterval(importedAt))

        #expect(chat.updatedAt == Date(timeIntervalSince1970: TimeInterval(importedAt)))
        #expect(chat.displayedAt == Date(timeIntervalSince1970: TimeInterval(sentAt)))
        #expect(
            chat.timestampLabel(at: now)
                == DisplayText.relativeTimestamp(
                    for: Date(timeIntervalSince1970: TimeInterval(sentAt)), now: now))
    }

    /// M-21: a chat row names yesterday and the weekdays of the week before in words, and dates
    /// anything older numerically, so a row a week old never reads as today's weekday.
    @Test func chatRowTimestampUsesDayWordsWithinAWeekAndANumericDateAfter() throws {
        let calendar = Calendar.autoupdatingCurrent
        let locale = Locale(identifier: "en_US")
        let now = try #require(calendar.date(byAdding: .hour, value: 12, to: calendar.startOfDay(for: Date())))
        func daysAgo(_ days: Int) throws -> Date {
            try #require(calendar.date(byAdding: .day, value: -days, to: now))
        }

        #expect(DisplayText.relativeTimestamp(for: try daysAgo(1), now: now, locale: locale) == "Yesterday")
        let sixDaysAgo = try daysAgo(6)
        #expect(
            DisplayText.relativeTimestamp(for: sixDaysAgo, now: now, locale: locale)
                == sixDaysAgo.formatted(Date.FormatStyle.dateTime.weekday(.wide).locale(locale)))
        let aWeekAgo = try daysAgo(7)
        #expect(
            DisplayText.relativeTimestamp(for: aWeekAgo, now: now, locale: locale)
                == aWeekAgo.formatted(Date.FormatStyle(date: .numeric, time: .omitted).locale(locale)))

        // Calendar days, not 24-hour spans: twenty minutes across midnight is already yesterday.
        let justAfterMidnight = try #require(
            calendar.date(byAdding: .minute, value: 10, to: calendar.startOfDay(for: now)))
        let justBeforeMidnight = try #require(calendar.date(byAdding: .minute, value: -20, to: justAfterMidnight))
        #expect(
            DisplayText.relativeTimestamp(for: justBeforeMidnight, now: justAfterMidnight, locale: locale)
                == "Yesterday")

        // A day that starts at 01:00 (Chile's clocks went forward at midnight on 2026-09-06) is
        // still the day after the one before it.
        var santiago = Calendar(identifier: .gregorian)
        santiago.timeZone = try #require(TimeZone(identifier: "America/Santiago"))
        let lateOnSaturday = try #require(
            santiago.date(from: DateComponents(year: 2026, month: 9, day: 5, hour: 23, minute: 50)))
        let earlyOnSunday = try #require(
            santiago.date(from: DateComponents(year: 2026, month: 9, day: 6, hour: 1, minute: 10)))
        #expect(
            DisplayText.relativeTimestamp(for: lateOnSaturday, now: earlyOnSunday, calendar: santiago, locale: locale)
                == "Yesterday")

        // The Chinese calendar's leap sixth month began on July 25, 2025, immediately after the
        // regular sixth month. Both months have number six.
        var chinese = Calendar(identifier: .chinese)
        chinese.timeZone = .gmt
        var gregorian = Calendar(identifier: .gregorian)
        gregorian.timeZone = .gmt
        let july24 = try #require(gregorian.date(from: DateComponents(year: 2025, month: 7, day: 24, hour: 12)))
        let july25 = try #require(gregorian.date(from: DateComponents(year: 2025, month: 7, day: 25, hour: 12)))
        #expect(
            DisplayText.relativeTimestamp(for: july24, now: july25, calendar: chinese, locale: locale) == "Yesterday")

        // A later day (a skewed clock) is dated, never named as a weekday.
        let twoDaysAhead = try daysAgo(-2)
        #expect(
            DisplayText.relativeTimestamp(for: twoDaysAhead, now: now, locale: locale)
                == twoDaysAhead.formatted(Date.FormatStyle(date: .numeric, time: .omitted).locale(locale)))
    }

    /// Membership rows count as unread activity only in a chat MarmotKit classifies as `.group`.
    /// An unnamed chat the other person left is reclassified `.group` while the app still
    /// remembers that peer and calls it direct, so the read marker must follow MarmotKit's kind,
    /// not `isDirect`, or the `member_left` row stays unread for good.
    @MainActor
    @Test func authoritativeGroupFollowsMarmotKitsKindNotTheRememberedPeer() {
        let peer = ChatPeerProfile(
            accountIdHex: String(repeating: "b", count: 64), publishedName: "Bob", pictureURL: nil)
        var row = chatListRow(groupIdHex: "left-chat", title: "", preview: "Bob left", sender: "", timelineAt: 1)

        row.conversationKind = .group
        let departed = ChatItem(row: row, activeAccountIdHex: "self", directPeer: peer)
        #expect(departed.isDirect)
        #expect(departed.isAuthoritativeGroup)

        row.conversationKind = .direct
        #expect(!ChatItem(row: row, activeAccountIdHex: "self", directPeer: peer).isAuthoritativeGroup)
        row.conversationKind = .unknown
        #expect(!ChatItem(row: row, activeAccountIdHex: "self").isAuthoritativeGroup)
    }

    @MainActor
    @Test func pendingInviteChatRowKeepsConversationSubtitle() async throws {
        let row = ChatListRowFfi(
            groupIdHex: "invited-group",
            archived: false,
            pendingConfirmation: true,
            title: "Planning",
            groupName: "Planning",
            avatarUrl: nil,
            avatar: nil,
            lastMessage: ChatListMessagePreviewFfi(
                messageIdHex: "message-1",
                sender: "alice1234567890alice1234567890alice1234567890alice1234567890",
                senderDisplayName: "Alice",
                plaintext: "Welcome in",
                contentTokens: emptyMarkdownDocument(),
                kind: 9,
                timelineAt: 1_700_000_000,
                deleted: false
            ),
            unreadCount: 0,
            hasUnread: false,
            unreadMentionCount: 0,
            unreadMention: false,
            firstUnreadMessageIdHex: nil,
            lastReadMessageIdHex: nil,
            lastReadTimelineAt: nil,
            updatedAt: 1_700_000_000,
            selfMembership: .member
        )

        let chat = ChatItem(row: row, activeAccountIdHex: "self")

        #expect(chat.pendingConfirmation)
        #expect(chat.subtitle == "Planning")
        #expect(chat.preview == "\(isolated("Alice")): Welcome in")
        #expect(chat.selfMembership == .member)
        #expect(!chat.isNoLongerMember)
    }

    /// A chat with no last message maps to an *empty* preview rather than a baked-in placeholder,
    /// which is the signal `ChatItem.previewPlaceholder(locale:)` reads to decide whether the row
    /// says "No messages yet" or explains an unanswered invite.
    @Test func chatRowWithoutMessagesMapsToAnEmptyPreview() async throws {
        let row = ChatListRowFfi(
            groupIdHex: "invited-group",
            archived: false,
            pendingConfirmation: true,
            title: "Planning",
            groupName: "Planning",
            avatarUrl: nil,
            avatar: nil,
            lastMessage: nil,
            unreadCount: 0,
            hasUnread: false,
            unreadMentionCount: 0,
            unreadMention: false,
            firstUnreadMessageIdHex: nil,
            lastReadMessageIdHex: nil,
            lastReadTimelineAt: nil,
            updatedAt: 1_700_000_000,
            selfMembership: .member
        )

        let chat = ChatItem(row: row, activeAccountIdHex: "self")

        #expect(chat.preview.isEmpty)
        #expect(
            chat.previewPlaceholder(locale: Locale(identifier: "en"))
                == "You have been invited to a secure chat"
        )
    }

    @Test func pendingInviteChatCannotUseComposerUntilConfirmed() {
        let activeChat = ChatItem(
            id: "active-group",
            title: "Planning",
            subtitle: "Planning",
            preview: "No messages yet",
            updatedAt: nil,
            avatarSeed: "active-group",
            pictureURL: nil,
            unreadCount: 0,
            pendingConfirmation: false,
            selfMembership: .member
        )
        let pendingInvite = ChatItem(
            id: "pending-group",
            title: "Planning",
            subtitle: "Planning",
            preview: "Alice: Welcome in",
            updatedAt: nil,
            avatarSeed: "pending-group",
            pictureURL: nil,
            unreadCount: 0,
            pendingConfirmation: true,
            selfMembership: .member
        )
        let removedChat = ChatItem(
            id: "removed-group",
            title: "Planning",
            subtitle: "Planning",
            preview: "No messages yet",
            updatedAt: nil,
            avatarSeed: "removed-group",
            pictureURL: nil,
            unreadCount: 0,
            pendingConfirmation: false,
            selfMembership: .removed
        )

        #expect(activeChat.canUseComposer)
        #expect(!pendingInvite.canUseComposer)
        #expect(!removedChat.canUseComposer)
    }

    @MainActor
    @Test func chatRowMapsSelfMembershipVariantsIntoChatItem() async throws {
        let sender = "alice1234567890alice1234567890alice1234567890alice1234567890"
        let variants: [(SelfMembershipFfi, ChatSelfMembership)] = [
            (.member, .member),
            (.left, .left),
            (.removed, .removed),
        ]

        for (ffiMembership, expected) in variants {
            let row = chatListRow(
                groupIdHex: "group",
                title: "Planning",
                preview: "hello",
                sender: sender,
                timelineAt: 1_700_000_000,
                selfMembership: ffiMembership
            )
            let chat = ChatItem(row: row, activeAccountIdHex: "self")

            #expect(chat.selfMembership == expected)
            #expect(chat.isNoLongerMember == (expected != .member))
        }
    }

    @MainActor
    @Test func selfMembershipPresentationLabelsDescribeEndedStates() async throws {
        #expect(ChatSelfMembership.member.statusLabel == nil)
        #expect(ChatSelfMembership.member.endedDescription == nil)
        #expect(ChatSelfMembership.left.statusLabel == "Left")
        #expect(ChatSelfMembership.left.endedDescription == "You left this group")
        #expect(ChatSelfMembership.removed.statusLabel == "Removed")
        #expect(ChatSelfMembership.removed.endedDescription == "You were removed from this group")
    }

    @MainActor
    @Test func chatListPreviewUsesSystemMessageText() async throws {
        let row = chatListRow(
            groupIdHex: "group",
            title: "Planning",
            preview: #"{"v":1,"system_type":"member_added","text":"Member added"}"#,
            sender: "",
            timelineAt: 1_700_000_000,
            kind: 1210
        )

        let chat = ChatItem(row: row, activeAccountIdHex: "self")

        #expect(chat.preview == "Member added")
    }

    @MainActor
    @Test func chatListUsesSubscriptionSnapshotAndTypedDeltas() async throws {
        let account = AccountSummaryFfi(
            label: "Desktop Account",
            accountIdHex: "abcdef1234567890abcdef1234567890abcdef1234567890abcdef1234567890",
            localSigning: true,
            externalSigning: false,
            signedOut: false,
            running: true,
            unlinked: false
        )
        let runtime = FakeMarmotRuntime(accounts: [account])
        runtime.installGroups([messageGroup(), directGroup()])
        runtime.installChatListUpdates([
            .removeRow(trigger: .removed, groupIdHex: "group")
        ])
        let model = ChatListViewModel(account: AccountItem(summary: account), runtime: runtime)
        model.start()
        defer { model.stop() }
        let didApplyRemoval = await waitFor {
            model.presentedRows.map(\.row.groupIdHex) == ["direct-group"]
        }

        #expect(didApplyRemoval)
        #expect(runtime.chatListSubscriptionCount == 1)
    }

    @MainActor
    @Test func bootstrapEnrichesNonSelectedDirectChatWithBlockingListener() async throws {
        // Issue #281: the full-snapshot enrichment started by `applyChatRows` during
        // bootstrap/reload must survive listener startup. The listener reuses the snapshot's
        // subscription, so `nextUpdate()` blocks forever (no forced reconnect to run its own
        // snapshot/enrichment). A non-selected direct chat must still resolve to its peer
        // display name / avatar / isDirect instead of staying on its raw group-id fallback.
        let account = AccountSummaryFfi(
            label: "Desktop Account",
            accountIdHex: "abcdef1234567890abcdef1234567890abcdef1234567890abcdef1234567890",
            localSigning: true,
            externalSigning: false,
            signedOut: false,
            running: true,
            unlinked: false
        )
        let aliceId = "alice1234567890alice1234567890alice1234567890alice1234567890"
        let runtime = FakeMarmotRuntime(accounts: [account])
        // A more-recent message group is auto-selected on bootstrap, leaving the direct chat
        // non-selected so its enrichment is driven only by the full-snapshot pass.
        runtime.installDirectGroup(
            directGroup(),
            alongside: [messageGroup()],
            selfAccountIdHex: account.accountIdHex,
            otherAccountIdHex: aliceId,
            otherDisplayName: "Alice Cached",
            otherProfile: UserProfileMetadataFfi(
                name: "alice",
                displayName: "Alice Actual",
                about: nil,
                picture: "https://example.com/alice.png",
                nip05: nil,
                lud16: nil
            )
        )
        runtime.installMessages(
            [
                appMessage(
                    id: "group-latest",
                    groupIdHex: "group",
                    sender: aliceId,
                    plaintext: "Most recent group message.",
                    kind: 9,
                    recordedAt: 1_700_000_900
                )
            ], groupIdHex: "group")
        let state = WorkspaceState(clientFactory: { runtime })

        await state.bootstrap()

        let didEnrichDirectChat = await waitFor(attempts: 300) {
            state.activeChats.first { $0.id == "direct-group" }?.title == "Alice Actual"
        }

        let directChat = state.activeChats.first { $0.id == "direct-group" }
        if !didEnrichDirectChat {
            Issue.record(
                """
                Expected non-selected direct chat to be enriched by the full-snapshot pass. \
                title=\(directChat?.title ?? "nil") isDirect=\(directChat?.isDirect ?? false) \
                pictureURL=\(directChat?.pictureURL ?? "nil") selection=\(String(describing: state.selection))
                """
            )
        }
        #expect(didEnrichDirectChat)
        #expect(directChat?.isDirect == true)
        #expect(directChat?.pictureURL == "https://example.com/alice.png")
        // The listener reuses the snapshot's subscription; no forced reconnect masks the bug.
        #expect(runtime.chatListSubscriptionCount == 1)
        // The direct chat must not have been auto-selected (older than the group chat).
        #expect(state.selection == .chat("group"))
    }

    @MainActor
    @Test func concurrentReloadChatsForSameAccountCoalesces() async throws {
        // Issue #210: reloadChats() is reachable from independently-spawned Tasks. Two overlapping
        // same-account reloads must share one in-flight subscription/snapshot pass instead of
        // duplicating FFI work and churn-cancelling the chat-list listener the first reload started.
        let account = AccountSummaryFfi(
            label: "Desktop Account",
            accountIdHex: "abcdef1234567890abcdef1234567890abcdef1234567890abcdef1234567890",
            localSigning: true,
            externalSigning: false,
            signedOut: false,
            running: true,
            unlinked: false
        )
        let runtime = FakeMarmotRuntime(accounts: [account])
        runtime.installGroups([messageGroup(), directGroup()])
        let state = WorkspaceState(clientFactory: { runtime })

        await state.bootstrap()
        let didHydrateChats = await waitFor {
            state.activeChats.count == 2
        }
        #expect(didHydrateChats)

        let subscriptionBaseline = runtime.chatListSubscriptionCount
        runtime.chatListSubscriptionDelayNanoseconds = 100_000_000

        async let firstReload: Void = state.reloadChats()
        let didStartFirstReload = await waitFor {
            runtime.chatListSubscriptionCount == subscriptionBaseline + 1
        }
        #expect(didStartFirstReload)

        async let secondReload: Void = state.reloadChats()
        _ = await (firstReload, secondReload)

        #expect(runtime.chatListSubscriptionCount == subscriptionBaseline + 1)
        #expect(state.isRefreshing == false)
        #expect(state.activeChats.count == 2)
    }

    @MainActor
    @Test func forcedReloadChatsStartsFreshSnapshotInsteadOfCoalescing() async throws {
        // Post-mutation reloads must not await a same-account reload whose snapshot may have been
        // started before the mutation. They force a new generation while ordinary overlapping
        // reloads still coalesce.
        let account = AccountSummaryFfi(
            label: "Desktop Account",
            accountIdHex: "abcdef1234567890abcdef1234567890abcdef1234567890abcdef1234567890",
            localSigning: true,
            externalSigning: false,
            signedOut: false,
            running: true,
            unlinked: false
        )
        let runtime = FakeMarmotRuntime(accounts: [account])
        runtime.installGroups([messageGroup(), directGroup()])
        let state = WorkspaceState(clientFactory: { runtime })

        await state.bootstrap()
        let didHydrateChats = await waitFor {
            state.activeChats.count == 2
        }
        #expect(didHydrateChats)

        let subscriptionBaseline = runtime.chatListSubscriptionCount
        runtime.chatListSubscriptionDelayNanoseconds = 100_000_000

        async let firstReload: Void = state.reloadChats()
        let didStartFirstReload = await waitFor {
            runtime.chatListSubscriptionCount == subscriptionBaseline + 1
        }
        #expect(didStartFirstReload)

        async let forcedReload: Void = state.reloadChats(forceFreshSnapshot: true)
        let didStartForcedReload = await waitFor {
            runtime.chatListSubscriptionCount == subscriptionBaseline + 2
        }
        #expect(didStartForcedReload)

        _ = await (firstReload, forcedReload)

        #expect(runtime.chatListSubscriptionCount == subscriptionBaseline + 2)
        #expect(state.isRefreshing == false)
        #expect(state.activeChats.count == 2)
    }

    @MainActor
    @Test func cancellingSuspendedChatReloadClearsSpinnerOwnership() async throws {
        // Teardown paths cancel reload ownership while the task may be suspended in FFI. The stale
        // task must not re-own the spinner when it unwinds after cancellation.
        let account = AccountSummaryFfi(
            label: "Desktop Account",
            accountIdHex: "abcdef1234567890abcdef1234567890abcdef1234567890abcdef1234567890",
            localSigning: true,
            externalSigning: false,
            signedOut: false,
            running: true,
            unlinked: false
        )
        let runtime = FakeMarmotRuntime(accounts: [account])
        runtime.installGroups([messageGroup(), directGroup()])
        let state = WorkspaceState(clientFactory: { runtime })

        await state.bootstrap()
        let didHydrateChats = await waitFor {
            state.activeChats.count == 2
        }
        #expect(didHydrateChats)

        let subscriptionBaseline = runtime.chatListSubscriptionCount
        runtime.chatListSubscriptionDelayNanoseconds = 100_000_000

        async let reload: Void = state.reloadChats()
        let didSuspendReload = await waitFor {
            state.isRefreshing && runtime.chatListSubscriptionCount == subscriptionBaseline + 1
        }
        #expect(didSuspendReload)

        state.cancelChatListReload()
        #expect(state.isRefreshing == false)
        _ = await reload

        #expect(runtime.chatListSubscriptionCount == subscriptionBaseline + 1)
        #expect(state.isRefreshing == false)
    }

    @MainActor
    @Test func projectionSnapshotsRunOffMainThread() async throws {
        let account = AccountSummaryFfi(
            label: "Desktop Account",
            accountIdHex: "abcdef1234567890abcdef1234567890abcdef1234567890abcdef1234567890",
            localSigning: true,
            externalSigning: false,
            signedOut: false,
            running: true,
            unlinked: false
        )
        let runtime = FakeMarmotRuntime(accounts: [account])
        runtime.installGroups([messageGroup(), directGroup()])
        let state = WorkspaceState(clientFactory: { runtime })

        await state.bootstrap()
        let didHydrateChats = await waitFor {
            state.activeChats.count == 2
        }
        #expect(didHydrateChats)
        runtime.clearSyncCallThreadRecords()

        runtime.chatListStreamEndsAfterUpdates = true
        let chatListSubscriptionBaseline = runtime.chatListSubscriptionCount
        let chatListModel = ChatListViewModel(account: AccountItem(summary: account), runtime: runtime)
        chatListModel.start()
        defer { chatListModel.stop() }
        let didReconnectChatList = await waitFor {
            runtime.chatListSubscriptionCount >= chatListSubscriptionBaseline + 2
        }
        #expect(didReconnectChatList)
        let didRecordChatListSnapshots = await waitFor {
            runtime.syncCallThreadRecord("chatListSubscription.snapshot").count >= 2
        }
        #expect(didRecordChatListSnapshots)
        runtime.chatListStreamEndsAfterUpdates = false

        let chatListSnapshotThreads = runtime.syncCallThreadRecord("chatListSubscription.snapshot")
        #expect(chatListSnapshotThreads.count >= 2)
        #expect(chatListSnapshotThreads.allSatisfy { !$0 })
    }

    @MainActor
    @Test func chatRestorationPreferenceDefaultsOffAndClearsLocalTargets() throws {
        let suiteName = "whitenoise-macTests.chat-restoration.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defaults.removePersistentDomain(forName: suiteName)
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let persistedStore = UserDefaultsChatRestorationStore(defaults: defaults)
        #expect(!persistedStore.isEnabled)
        persistedStore.setTarget(groupIdHex: "GROUP", forOwnerAccountIdHex: "ACCOUNT")
        #expect(persistedStore.targetGroupId(forOwnerAccountIdHex: "account") == nil)

        persistedStore.setEnabled(true)
        persistedStore.setTarget(groupIdHex: " GROUP ", forOwnerAccountIdHex: " ACCOUNT ")
        #expect(persistedStore.targetGroupId(forOwnerAccountIdHex: "account") == "group")

        let account = AccountItem(
            id: "Desktop Account",
            accountRef: "Desktop Account",
            displayName: "Desktop Account",
            accountIdHex: "account"
        )
        let chat = chatListOrderingTestItem(id: "group", title: "General", updatedAt: 100)
        let store = InMemoryChatRestorationStore()
        let state = WorkspaceState(
            accounts: [account],
            chatsByAccount: [account.id: [chat]],
            chatRestorationStore: store
        )
        state.activeAccountId = account.id
        state.selection = .chat(chat.id)

        #expect(!state.restoreLastSelectedChat)
        #expect(store.targetsByAccount.isEmpty)

        state.setRestoreLastSelectedChat(true)
        #expect(state.restoreLastSelectedChat)
        #expect(store.targetsByAccount[account.accountIdHex] == chat.id)

        state.setRestoreLastSelectedChat(false)
        #expect(!state.restoreLastSelectedChat)
        #expect(store.targetsByAccount.isEmpty)

        state.setRestoreLastSelectedChat(true)
        #expect(store.targetsByAccount[account.accountIdHex] == chat.id)
        state.resetToNewInstallState(storageRootPath: TestStorageRoot.isolated.resolvedPath())
        #expect(store.targetsByAccount.isEmpty)
    }

    @MainActor
    @Test func bootstrapRestoresSavedChatOnlyAfterChatSnapshotIsReady() async throws {
        let account = AccountSummaryFfi(
            label: "Desktop Account",
            accountIdHex: "abcdef1234567890abcdef1234567890abcdef1234567890abcdef1234567890",
            localSigning: true,
            externalSigning: false,
            signedOut: false,
            running: true,
            unlinked: false
        )
        let runtime = FakeMarmotRuntime(accounts: [account])
        runtime.installGroups([messageGroup(), directGroup()])
        runtime.installMessages(
            [
                appMessage(
                    id: "group-old",
                    groupIdHex: "group",
                    sender: account.accountIdHex,
                    plaintext: "Saved group message",
                    kind: 9,
                    recordedAt: 1_700_000_000
                )
            ],
            groupIdHex: "group"
        )
        runtime.installMessages(
            [
                appMessage(
                    id: "direct-new",
                    groupIdHex: "direct-group",
                    sender: account.accountIdHex,
                    plaintext: "Newer direct message",
                    kind: 9,
                    recordedAt: 1_700_000_100
                )
            ],
            groupIdHex: "direct-group"
        )
        runtime.chatListSubscriptionDelayNanoseconds = 100_000_000
        let store = InMemoryChatRestorationStore(
            isEnabled: true,
            targetsByAccount: [account.accountIdHex: "group"]
        )
        let state = WorkspaceState(
            chatRestorationStore: store,
            clientFactory: { runtime }
        )

        async let bootstrap: Void = state.bootstrap()
        let didStartChatListLoad = await waitFor {
            runtime.chatListSubscriptionCount == 1
        }
        #expect(didStartChatListLoad)
        #expect(state.selection == nil)
        #expect(state.activeChats.isEmpty)

        await bootstrap
        #expect(state.selection == .chat("group"))
    }

    @MainActor
    @Test func bootstrapFallsBackWhenSavedChatMembershipEnded() async throws {
        let account = AccountSummaryFfi(
            label: "Desktop Account",
            accountIdHex: "abcdef1234567890abcdef1234567890abcdef1234567890abcdef1234567890",
            localSigning: true,
            externalSigning: false,
            signedOut: false,
            running: true,
            unlinked: false
        )
        let runtime = FakeMarmotRuntime(accounts: [account])
        runtime.installGroups([messageGroup(selfMembership: .removed), directGroup()])
        runtime.installMessages(
            [
                appMessage(
                    id: "removed-old",
                    groupIdHex: "group",
                    sender: account.accountIdHex,
                    plaintext: "Removed group message",
                    kind: 9,
                    recordedAt: 1_700_000_000
                )
            ],
            groupIdHex: "group"
        )
        runtime.installMessages(
            [
                appMessage(
                    id: "direct-new",
                    groupIdHex: "direct-group",
                    sender: account.accountIdHex,
                    plaintext: "Newest direct message",
                    kind: 9,
                    recordedAt: 1_700_000_100
                )
            ],
            groupIdHex: "direct-group"
        )
        let store = InMemoryChatRestorationStore(
            isEnabled: true,
            targetsByAccount: [account.accountIdHex: "group"]
        )
        let state = WorkspaceState(
            chatRestorationStore: store,
            clientFactory: { runtime }
        )

        await state.bootstrap()

        #expect(state.selection == .chat("direct-group"))
        #expect(store.targetsByAccount[account.accountIdHex] == "direct-group")
    }

    @MainActor
    @Test func unavailableSavedChatFallsBackToMostRecentChat() async {
        let account = AccountItem(
            id: "Desktop Account",
            accountRef: "Desktop Account",
            displayName: "Desktop Account",
            accountIdHex: "abcdef1234567890abcdef1234567890abcdef1234567890abcdef1234567890"
        )
        let mostRecentChat = chatListOrderingTestItem(
            id: "direct-group",
            title: "Direct Chat",
            updatedAt: 200
        )
        let store = InMemoryChatRestorationStore(
            isEnabled: true,
            targetsByAccount: [account.accountIdHex: "unavailable-group"]
        )
        let state = WorkspaceState(
            accounts: [account],
            chatsByAccount: [account.id: [mostRecentChat]],
            chatRestorationStore: store
        )
        state.activeAccountId = account.id
        state.selection = nil

        await state.selectInitialChatIfNeeded()

        #expect(state.selection == .chat(mostRecentChat.id))
        #expect(store.targetsByAccount[account.accountIdHex] == mostRecentChat.id)
    }

    @MainActor
    @Test func bootstrapNeverRestoresAnotherAccountsSavedChat() async throws {
        let account = AccountSummaryFfi(
            label: "Desktop Account",
            accountIdHex: "abcdef1234567890abcdef1234567890abcdef1234567890abcdef1234567890",
            localSigning: true,
            externalSigning: false,
            signedOut: false,
            running: true,
            unlinked: false
        )
        let otherAccountIdHex = "1111111111111111111111111111111111111111111111111111111111111111"
        let runtime = FakeMarmotRuntime(accounts: [account])
        runtime.installGroups([messageGroup(), directGroup()])
        runtime.installMessages(
            [
                appMessage(
                    id: "group-old",
                    groupIdHex: "group",
                    sender: account.accountIdHex,
                    plaintext: "Older group message",
                    kind: 9,
                    recordedAt: 1_700_000_000
                )
            ],
            groupIdHex: "group"
        )
        runtime.installMessages(
            [
                appMessage(
                    id: "direct-new",
                    groupIdHex: "direct-group",
                    sender: account.accountIdHex,
                    plaintext: "Newest direct message",
                    kind: 9,
                    recordedAt: 1_700_000_100
                )
            ],
            groupIdHex: "direct-group"
        )
        let store = InMemoryChatRestorationStore(
            isEnabled: true,
            targetsByAccount: [otherAccountIdHex: "group"]
        )
        let state = WorkspaceState(
            chatRestorationStore: store,
            clientFactory: { runtime }
        )

        await state.bootstrap()

        #expect(state.selection == .chat("direct-group"))
        #expect(store.targetsByAccount[account.accountIdHex] == "direct-group")
        #expect(store.targetsByAccount[otherAccountIdHex] == "group")
    }

    @MainActor
    @Test func accountSwitchOpensTheChatRememberedForTheAccountBeingSwitchedTo() async throws {
        // The memory was per account in storage but only ever read at launch, so a switch fell back
        // to the new account's newest row — and then persisted *that* as the account's last chat,
        // erasing the real one. One hop was enough to make the whole setting look account-blind.

        let first = AccountItem(
            id: "First Account",
            accountRef: "First Account",
            displayName: "First Account",
            accountIdHex: "1111111111111111111111111111111111111111111111111111111111111111"
        )
        let second = AccountItem(
            id: "Second Account",
            accountRef: "Second Account",
            displayName: "Second Account",
            accountIdHex: "2222222222222222222222222222222222222222222222222222222222222222"
        )
        let firstRemembered = chatListOrderingTestItem(id: "first-older", title: "First Older", updatedAt: 100)
        let firstNewest = chatListOrderingTestItem(id: "first-newer", title: "First Newer", updatedAt: 300)
        let secondRemembered = chatListOrderingTestItem(id: "second-older", title: "Second Older", updatedAt: 150)
        let secondNewest = chatListOrderingTestItem(id: "second-newer", title: "Second Newer", updatedAt: 350)
        let store = InMemoryChatRestorationStore(
            isEnabled: true,
            targetsByAccount: [
                first.accountIdHex: firstRemembered.id,
                second.accountIdHex: secondRemembered.id,
            ]
        )
        let state = WorkspaceState(accounts: [first, second], chatRestorationStore: store)
        // Loaded after init: a fixture whose rows are already cached lets the initializer select one,
        // which would persist it and overwrite the very memory under test.
        state.setChats([firstNewest, firstRemembered], forAccountId: first.id)
        state.setChats([secondNewest, secondRemembered], forAccountId: second.id)
        state.activeAccountId = first.id
        state.selection = .chat(firstRemembered.id)

        state.selectAccount(second)

        #expect(state.activeAccountId == second.id)
        #expect(state.selection == .chat(secondRemembered.id))
        #expect(store.targetsByAccount[first.accountIdHex] == firstRemembered.id)

        state.selectAccount(first)

        #expect(state.selection == .chat(firstRemembered.id))
        #expect(store.targetsByAccount[second.accountIdHex] == secondRemembered.id)
    }

    @MainActor
    @Test func accountSwitchWithoutCachedRowsDefersRestorationToTheFreshSnapshot() async throws {

        let first = AccountItem(
            id: "First Account",
            accountRef: "First Account",
            displayName: "First Account",
            accountIdHex: "1111111111111111111111111111111111111111111111111111111111111111"
        )
        let second = AccountItem(
            id: "Second Account",
            accountRef: "Second Account",
            displayName: "Second Account",
            accountIdHex: "2222222222222222222222222222222222222222222222222222222222222222"
        )
        let firstChat = chatListOrderingTestItem(id: "first-chat", title: "First Chat", updatedAt: 100)
        let secondRemembered = chatListOrderingTestItem(id: "second-older", title: "Second Older", updatedAt: 150)
        let secondNewest = chatListOrderingTestItem(id: "second-newer", title: "Second Newer", updatedAt: 350)
        let store = InMemoryChatRestorationStore(
            isEnabled: true,
            targetsByAccount: [second.accountIdHex: secondRemembered.id]
        )
        let state = WorkspaceState(accounts: [first, second], chatRestorationStore: store)
        state.setChats([firstChat], forAccountId: first.id)
        state.activeAccountId = first.id
        state.selection = .chat(firstChat.id)

        state.selectAccount(second)

        // The second account's rows have never been loaded in this process, so the switch lands on
        // nothing rather than on a stand-in row: selecting one would persist through `selection` and
        // destroy the memory before the snapshot could honor it.
        #expect(state.selection == nil)
        #expect(store.targetsByAccount[second.accountIdHex] == secondRemembered.id)

        state.setChats([secondNewest, secondRemembered], forAccountId: second.id)
        await state.selectInitialChatIfNeeded()

        #expect(state.selection == .chat(secondRemembered.id))
    }

    @MainActor
    @Test func accountSwitchNeverAdoptsAnotherAccountsRememberedChat() async throws {

        let first = AccountItem(
            id: "First Account",
            accountRef: "First Account",
            displayName: "First Account",
            accountIdHex: "1111111111111111111111111111111111111111111111111111111111111111"
        )
        let second = AccountItem(
            id: "Second Account",
            accountRef: "Second Account",
            displayName: "Second Account",
            accountIdHex: "2222222222222222222222222222222222222222222222222222222222222222"
        )
        // Both accounts are members of the same group, which is the only way a global last-chat
        // memory could ever resolve for the wrong identity.
        let shared = chatListOrderingTestItem(id: "shared-group", title: "Shared", updatedAt: 100)
        let secondOwn = chatListOrderingTestItem(id: "second-own", title: "Second Own", updatedAt: 350)
        let store = InMemoryChatRestorationStore(
            isEnabled: true,
            targetsByAccount: [first.accountIdHex: shared.id]
        )
        let state = WorkspaceState(accounts: [first, second], chatRestorationStore: store)
        state.setChats([shared], forAccountId: first.id)
        state.setChats([secondOwn, shared], forAccountId: second.id)
        state.activeAccountId = first.id
        state.selection = .chat(shared.id)

        state.selectAccount(second)

        #expect(state.selection == .chat(secondOwn.id))
        #expect(store.targetsByAccount[first.accountIdHex] == shared.id)
        #expect(store.targetsByAccount[second.accountIdHex] == secondOwn.id)
    }

    @MainActor
    @Test func accountSwitchLeavesARememberedChatTheFreshSnapshotShowsAsLeft() async throws {
        // A switch picks its chat from the rows cached when that account was last active. Leaving
        // the group from another device meanwhile never reaches that cache, so the switch reopened
        // the group; the fresh snapshot then filed it under Left, and nothing chose again. The user
        // sat in a departed group's transcript with no row beside it in the Active filter.

        let primary = desktopAccount()
        let secondary = AccountSummaryFfi(
            label: "Second Identity",
            accountIdHex: String(repeating: "2", count: 64),
            localSigning: true,
            externalSigning: false,
            signedOut: false,
            running: true,
            unlinked: false
        )
        let runtime = FakeMarmotRuntime(accounts: [primary, secondary])
        runtime.installGroups([messageGroup(selfMembership: .removed), directGroup()])
        // The removal is the departed group's newest event, so it outranks the chat to fall back to.
        runtime.installMessages(
            [
                appMessage(
                    id: "removed", groupIdHex: "group", sender: secondary.accountIdHex, plaintext: "bye", kind: 9,
                    recordedAt: 1_700_000_100)
            ],
            groupIdHex: "group"
        )
        runtime.installMessages(
            [
                appMessage(
                    id: "older", groupIdHex: "direct-group", sender: primary.accountIdHex, plaintext: "hi", kind: 9,
                    recordedAt: 1_700_000_000)
            ],
            groupIdHex: "direct-group"
        )
        let store = InMemoryChatRestorationStore(isEnabled: true)
        let state = WorkspaceState(chatRestorationStore: store, clientFactory: { runtime })
        await state.bootstrap()
        let primaryItem = try #require(state.accounts.first { $0.accountIdHex == primary.accountIdHex })
        let secondaryItem = try #require(state.accounts.first { $0.accountIdHex == secondary.accountIdHex })
        state.selectAccount(secondaryItem)
        #expect(await waitFor { state.activeAccountId == secondaryItem.id && !state.isRefreshing })

        // The primary account's cache predates the removal, and it still remembers the group.
        let staleGroup = chatListOrderingTestItem(id: "group", title: "Test Group", updatedAt: 300)
        let direct = chatListOrderingTestItem(id: "direct-group", title: "Direct", updatedAt: 100)
        state.setChats([staleGroup, direct], forAccountId: primaryItem.id)
        store.setTarget(groupIdHex: staleGroup.id, forOwnerAccountIdHex: primaryItem.accountIdHex)

        state.selectAccount(primaryItem)
        #expect(state.selection == .chat(staleGroup.id))

        #expect(await waitFor { state.selection == .chat(direct.id) })
        #expect(state.selectedChat?.belongsToLeft == false)
        #expect(store.targetsByAccount[primaryItem.accountIdHex] == direct.id)
    }

    @MainActor
    @Test func archivingTheRememberedChatStopsRestoringItWithoutForgettingIt() async throws {
        let account = AccountItem(
            id: "Desktop Account",
            accountRef: "Desktop Account",
            displayName: "Desktop Account",
            accountIdHex: "abcdef1234567890abcdef1234567890abcdef1234567890abcdef1234567890"
        )
        let remembered = chatListOrderingTestItem(id: "archived-group", title: "Archived", updatedAt: 100)
        let newest = chatListOrderingTestItem(id: "active-group", title: "Active", updatedAt: 300)
        let store = InMemoryChatRestorationStore(
            isEnabled: true,
            targetsByAccount: [account.accountIdHex: remembered.id]
        )
        let state = WorkspaceState(accounts: [account], chatRestorationStore: store)
        state.activeAccountId = account.id
        state.setChats([newest], forAccountId: account.id)
        state.setArchivedChats([remembered], forAccountId: account.id)
        state.selection = nil

        // Every switch resets the sidebar to the active filter, so reopening an archived
        // conversation would show a transcript with no row beside it.
        #expect(state.rememberedChat(forAccount: account) == nil)

        await state.selectInitialChatIfNeeded()

        // The stand-in gets selected, but must not be written over the memory: unarchiving has to
        // bring the conversation back, unlike one that has genuinely left the account's list.
        #expect(state.selection == .chat(newest.id))
        #expect(store.targetsByAccount[account.accountIdHex] == remembered.id)
        // The suspension lasts exactly as long as that one automatic selection.
        #expect(!state.isPreservingRememberedChat)
        state.selectChat(newest)
        #expect(store.targetsByAccount[account.accountIdHex] == newest.id)
    }

    @MainActor
    @Test func returningToTheChatsFromSettingsKeepsAnArchivedRememberedChat() async throws {
        // The rail avatar is the way back from Settings, and it picks a conversation for the user —
        // so it needs the same protection as the post-snapshot pass, or a settings-anchored account
        // switch would quietly forget an archived memory on the way out.

        let account = AccountItem(
            id: "Desktop Account",
            accountRef: "Desktop Account",
            displayName: "Desktop Account",
            accountIdHex: "abcdef1234567890abcdef1234567890abcdef1234567890abcdef1234567890"
        )
        let remembered = chatListOrderingTestItem(id: "archived-group", title: "Archived", updatedAt: 100)
        let newest = chatListOrderingTestItem(id: "active-group", title: "Active", updatedAt: 300)
        let store = InMemoryChatRestorationStore(
            isEnabled: true,
            targetsByAccount: [account.accountIdHex: remembered.id]
        )
        let state = WorkspaceState(accounts: [account], chatRestorationStore: store)
        state.activeAccountId = account.id
        state.setChats([newest], forAccountId: account.id)
        state.setArchivedChats([remembered], forAccountId: account.id)
        state.showSettings(.overview)

        state.selectAccount(account)

        #expect(state.selection == .chat(newest.id))
        #expect(store.targetsByAccount[account.accountIdHex] == remembered.id)
    }

    @MainActor
    @Test func completedSnapshotWithNoChatsForgetsTheRememberedChat() async throws {
        // Emptiness used to stand in for "the list has not loaded", which let a dead memory outlive
        // the snapshot that disproved it. What makes a list authoritative is the caller — this one
        // runs directly after `applyChatRows` — not whether it happens to have rows.
        let account = AccountItem(
            id: "Desktop Account",
            accountRef: "Desktop Account",
            displayName: "Desktop Account",
            accountIdHex: "abcdef1234567890abcdef1234567890abcdef1234567890abcdef1234567890"
        )
        let store = InMemoryChatRestorationStore(
            isEnabled: true,
            targetsByAccount: [account.accountIdHex: "deleted-group"]
        )
        let state = WorkspaceState(accounts: [account], chatRestorationStore: store)
        state.activeAccountId = account.id
        state.setChats([], forAccountId: account.id)
        state.selection = nil

        await state.selectInitialChatIfNeeded()

        #expect(state.selection == nil)
        #expect(store.targetsByAccount[account.accountIdHex] == nil)
    }

    @MainActor
    @Test func railTapBeforeTheSnapshotLandsNeverForgetsTheRememberedChat() async throws {
        // The rail can be tapped while the account's rows are still whatever was cached earlier in
        // the process. Deciding a memory is dead from that list would destroy it just before the
        // fresh snapshot arrives to honor it.

        let account = AccountItem(
            id: "Desktop Account",
            accountRef: "Desktop Account",
            displayName: "Desktop Account",
            accountIdHex: "abcdef1234567890abcdef1234567890abcdef1234567890abcdef1234567890"
        )
        let store = InMemoryChatRestorationStore(
            isEnabled: true,
            targetsByAccount: [account.accountIdHex: "not-loaded-yet"]
        )
        let state = WorkspaceState(accounts: [account], chatRestorationStore: store)
        state.activeAccountId = account.id
        state.showSettings(.overview)

        state.selectAccount(account)

        // Nothing to land on yet, so the tap leaves Settings without a conversation — and, crucially,
        // with the memory intact for `selectInitialChatIfNeeded()` to honor.
        #expect(state.selection == nil)
        #expect(store.targetsByAccount[account.accountIdHex] == "not-loaded-yet")

        state.setChats(
            [chatListOrderingTestItem(id: "not-loaded-yet", title: "Late", updatedAt: 100)], forAccountId: account.id)
        await state.selectInitialChatIfNeeded()

        #expect(state.selection == .chat("not-loaded-yet"))
    }

    @Test func globalMessageSearchTextNormalizesOrderedTokensAndBoundsSnippets() {
        let tokens = GlobalMessageSearchText.tokens(in: "  CAFÉ…shipped!  ")

        #expect(GlobalMessageSearchText.matches("The Café package shipped today", tokens: tokens))
        #expect(!GlobalMessageSearchText.matches("Shipped from the café", tokens: tokens))
        #expect(
            GlobalMessageSearchText.matches(
                "The Café package shipped today",
                tokens: GlobalMessageSearchText.tokens(in: "cafe\u{0301} shipped")
            )
        )
        #expect(GlobalMessageSearchText.tokens(in: " …!? ").isEmpty)

        let snippet = GlobalMessageSearchText.snippet(
            from: String(repeating: "prefix ", count: 80) + "Café shipped\nwith tracking",
            tokens: tokens
        )
        #expect(snippet.leading.hasPrefix("…"))
        #expect(snippet.match == "Café")
        #expect(!snippet.trailing.contains("\n"))
        #expect((snippet.leading + snippet.match + snippet.trailing).count <= 195)

        let longToken = String(repeating: "x", count: 500)
        let longSnippet = GlobalMessageSearchText.snippet(
            from: "before \(longToken) after",
            tokens: [longToken]
        )
        #expect(longSnippet.match.count == 96)
        #expect(longSnippet.trailing.hasPrefix("…"))
        #expect((longSnippet.leading + longSnippet.match + longSnippet.trailing).count <= 291)
    }

    @Test func globalMessageSearchProjectsResolvedVisibleTimelineHistory() throws {
        let runtime = FakeMarmotRuntime(accounts: [desktopAccount()])
        let sender = String(repeating: "a", count: 64)
        var olderRows: [TimelineMessageRecordFfi] = []
        olderRows.reserveCapacity(420)
        for index in 0..<420 {
            let record = timelineMessage(
                id: String(format: "%064x", index + 1),
                groupIdHex: "group",
                sender: sender,
                plaintext: index == 3 ? "The Café package shipped today" : "unrelated \(index)",
                recordedAt: UInt64(index + 1)
            )
            olderRows.append(record)
        }
        let resolvedEdit = timelineMessage(
            id: String(repeating: "e", count: 64),
            groupIdHex: "group",
            sender: sender,
            plaintext: "The café edit shipped successfully",
            recordedAt: 500
        )
        let deleted = timelineMessage(
            id: String(repeating: "d", count: 64),
            groupIdHex: "group",
            sender: sender,
            plaintext: "The café deletion shipped",
            recordedAt: 501,
            deleted: true
        )
        let invalidated = timelineMessage(
            id: String(repeating: "c", count: 64),
            groupIdHex: "group",
            sender: sender,
            plaintext: "The café invalidation shipped",
            recordedAt: 502,
            invalidationStatus: "LosingBranch"
        )
        let systemRow = timelineMessage(
            id: String(repeating: "b", count: 64),
            groupIdHex: "group",
            sender: sender,
            plaintext: "The café system event shipped",
            kind: 1210,
            recordedAt: 503
        )
        let comment = timelineMessage(
            id: String(repeating: "9", count: 64),
            groupIdHex: "group",
            sender: sender,
            plaintext: "The café comment shipped",
            kind: 1111,
            tags: [MessageTagFfi(values: ["e", olderRows[0].messageIdHex]), MessageTagFfi(values: ["k", "9"])],
            recordedAt: 504,
            thread: TimelineThreadRefFfi(
                rootMessageIdHex: olderRows[0].messageIdHex, parentMessageIdHex: olderRows[0].messageIdHex)
        )
        runtime.installTimelinePage(
            TimelinePageFfi(
                messages: olderRows + [resolvedEdit, deleted, invalidated, systemRow, comment],
                hasMoreBefore: false,
                hasMoreAfter: false
            ),
            groupIdHex: "group"
        )
        runtime.installTimelinePage(
            TimelinePageFfi(
                messages: [
                    timelineMessage(
                        id: String(repeating: "f", count: 64),
                        groupIdHex: "hidden-group",
                        sender: sender,
                        plaintext: "The café hidden chat shipped",
                        recordedAt: 600
                    )
                ],
                hasMoreBefore: false,
                hasMoreAfter: false
            ),
            groupIdHex: "hidden-group"
        )

        let page = try GlobalMessageSearchEngine.searchPage(
            client: runtime,
            accountRef: "Desktop Account",
            localAccountId: desktopAccount().accountIdHex,
            localDisplayName: "Desktop Account",
            scopes: [GlobalMessageSearchScope(groupId: "group", title: "Test Group")],
            query: " cafe\u{0301} ",
            checkCancellation: {}
        )
        let results = page.results

        #expect(
            results.map(\.messageId) == [comment.messageIdHex, resolvedEdit.messageIdHex, olderRows[3].messageIdHex])
        #expect(results.allSatisfy { $0.groupId == "group" && $0.chatTitle == "Test Group" })
        #expect(results.first?.snippet.match.lowercased() == "café")
        #expect(page.nextCursor == nil)
        // One account-wide MDK query, with the text trimmed and composed; MDK matches, the host
        // drops deleted, invalidated, non-text and out-of-scope rows.
        #expect(runtime.timelineMessageQueries.count == 1)
        let sent = try #require(runtime.timelineMessageQueries.first)
        #expect(sent.groupIdHex == nil)
        // Scalars, not `String ==`, which treats the decomposed form as equal.
        #expect(sent.search.map { Array($0.unicodeScalars) } == Array("caf\u{00E9}".unicodeScalars))
        #expect(sent.searchWallClock)
        #expect(sent.limit == MessageSearchQuery.pageLimit)
    }

    @MainActor
    @Test func globalMessageSearchDebouncesAndCancelsSupersededQueriesOffMain() async throws {
        let state = WorkspaceState.preview()
        let runtime = FakeMarmotRuntime(accounts: [desktopAccount()])
        state.client = runtime
        let account = try #require(state.activeAccount)
        let chat = try #require(state.activeChats.first)
        let sender = account.accountIdHex
        runtime.timelineMessagesHandler = { query in
            TimelinePageFfi(
                messages: [
                    timelineMessage(
                        id: String(repeating: "a", count: 64),
                        groupIdHex: query.groupIdHex ?? chat.id,
                        sender: sender,
                        plaintext: "fresh result",
                        recordedAt: 10
                    )
                ],
                hasMoreBefore: false,
                hasMoreAfter: false
            )
        }

        let scope = AccountScope(
            account: account,
            runtime: runtime,
            globalMessageSearchScopes: {
                state.activeChats.map { GlobalMessageSearchScope(groupId: $0.id, title: $0.title) }
            },
            globalMessageSearchNicknames: { state.activeContactNicknames }
        )
        let search = scope.globalMessageSearch
        search.activate(initialQuery: "superseded")
        search.query = "fresh"

        #expect(await waitFor { !search.isSearching && !search.results.isEmpty })
        #expect(search.results.allSatisfy { $0.snippet.match == "fresh" })
        #expect(runtime.timelineMessageQueries.count == 1)
        #expect(runtime.timelineMessageQueries.first?.search == "fresh")
        #expect(runtime.syncCallThreadRecord("timelineMessages").allSatisfy { !$0 })
        search.dismiss()
    }

    @Test func sidebarMessageSearchKeepsTheNewestMatchFromEveryChat() throws {
        let runtime = FakeMarmotRuntime(accounts: [desktopAccount()])
        let sender = desktopAccount().accountIdHex
        runtime.timelineMessagesHandler = { query in
            let groupId = query.groupIdHex ?? "group"
            let messages = (0..<75).map { index in
                // The second chat's newest match is a NIP-22 comment, which search covers too.
                let isComment = groupId == "second" && index == 74
                return timelineMessage(
                    id: String(format: "%064x", index + (groupId == "first" ? 1 : 1_000)),
                    groupIdHex: groupId,
                    sender: sender,
                    plaintext: "shared needle \(index)",
                    kind: isComment ? 1111 : 9,
                    tags: isComment ? [MessageTagFfi(values: ["k", "9"])] : [],
                    recordedAt: UInt64(index + (groupId == "first" ? 1 : 1_000)),
                    thread: isComment
                        ? TimelineThreadRefFfi(rootMessageIdHex: "root", parentMessageIdHex: "root") : nil
                )
            }
            return TimelinePageFfi(messages: messages, hasMoreBefore: false, hasMoreAfter: false)
        }

        let results = try GlobalMessageSearchEngine.searchLatestByChat(
            client: runtime,
            accountRef: "Desktop Account",
            localAccountId: sender,
            localDisplayName: "Desktop Account",
            scopes: [
                GlobalMessageSearchScope(groupId: "first", title: "First"),
                GlobalMessageSearchScope(groupId: "second", title: "Second"),
            ],
            query: "shared needle",
            checkCancellation: {}
        )

        #expect(results.map(\.groupId) == ["second", "first"])
        #expect(results.map(\.timelineAt) == [1_074, 75])
        #expect(runtime.timelineMessageQueries.count == 2)
    }

    @MainActor
    @Test func sidebarSearchFiltersToAHistoryOnlyMatchWithoutPresentingASheet() async throws {
        let state = WorkspaceState.preview()
        let runtime = FakeMarmotRuntime(accounts: [desktopAccount()])
        state.client = runtime
        let query = "fullhistoryneedle616"
        let account = try #require(state.activeAccount)
        let sender = account.accountIdHex
        let visibleId = String(repeating: "6", count: 64)
        let hiddenId = String(repeating: "7", count: 64)
        let target = try #require(state.activeChats.last)
        #expect(
            !state.activeChats.contains {
                $0.title.localizedCaseInsensitiveContains(query)
                    || $0.preview.localizedCaseInsensitiveContains(query)
            })
        runtime.timelineMessagesHandler = { timelineQuery in
            let groupId = timelineQuery.groupIdHex ?? "group"
            return TimelinePageFfi(
                messages: [
                    timelineMessage(
                        id: visibleId,
                        groupIdHex: groupId,
                        sender: sender,
                        plaintext: groupId == target.id
                            ? "A buried message contains \(query)"
                            : "An unrelated message",
                        recordedAt: 10
                    ),
                    timelineMessage(
                        id: hiddenId, groupIdHex: groupId, sender: sender,
                        plaintext: groupId == target.id ? "Hidden \(query)" : "Unrelated", recordedAt: 20),
                ],
                hasMoreBefore: false,
                hasMoreAfter: false
            )
        }

        state.hideMessageLocally(accountId: account.id, groupIdHex: target.id, messageIds: [hiddenId])
        state.searchText = query
        state.scheduleSidebarMessageSearch(scopes: [.init(groupId: target.id, title: target.title)])

        #expect(
            await waitFor {
                !state.isSearchingSidebarMessages && !state.sidebarMessageSearchResultsByGroupId.isEmpty
            })
        #expect(state.sidebarMessageSearchResult(for: target)?.snippet.match == query)
        #expect(state.sidebarMessageSearchResult(for: target)?.messageId == visibleId)
        state.hideMessageLocally(accountId: account.id, groupIdHex: target.id, messageIds: [visibleId])
        #expect(state.sidebarMessageSearchResult(for: target) == nil)
    }

    @MainActor
    @Test func globalMessageSearchDropsStaleInFlightGenerationAndAccountResults() async throws {
        let state = WorkspaceState.preview()
        let runtime = FakeMarmotRuntime(accounts: [desktopAccount()])
        state.client = runtime
        let firstQueryEntered = DispatchSemaphore(value: 0)
        let releaseFirstQuery = DispatchSemaphore(value: 0)
        let calls = AtomicCounter()
        let account = try #require(state.activeAccount)
        let sender = account.accountIdHex
        let searchedChatId = try #require(state.activeChats.first).id
        runtime.timelineMessagesHandler = { query in
            let call = calls.increment()
            if call == 1 {
                firstQueryEntered.signal()
                _ = releaseFirstQuery.wait(timeout: .now() + 5)
            }
            return TimelinePageFfi(
                messages: [
                    timelineMessage(
                        id: String(format: "%064x", call),
                        groupIdHex: query.groupIdHex ?? searchedChatId,
                        sender: sender,
                        plaintext: call == 1 ? "stale result" : "current result",
                        recordedAt: UInt64(call)
                    )
                ],
                hasMoreBefore: false,
                hasMoreAfter: false
            )
        }

        let session = SessionState()
        await session.activate(
            account: account,
            runtime: runtime,
            connectivityAvailable: true,
            globalMessageSearchScopes: {
                state.activeChats.map { GlobalMessageSearchScope(groupId: $0.id, title: $0.title) }
            },
            globalMessageSearchNicknames: { state.activeContactNicknames }
        )
        let search = try #require(session.accountScope?.globalMessageSearch)
        search.activate(initialQuery: "stale")
        #expect(await waitForSemaphore(firstQueryEntered, timeout: .now() + 2) == .success)

        search.query = "current"
        releaseFirstQuery.signal()

        #expect(
            await waitFor(attempts: 300) {
                !search.isSearching && !search.results.isEmpty
            })
        #expect(search.results.allSatisfy { $0.snippet.match == "current" })
        #expect(!search.results.contains { $0.snippet.leading.contains("stale") })

        let nextAccount = try #require(state.accounts.dropFirst().first)
        await session.activate(account: nextAccount, runtime: runtime, connectivityAvailable: true)
        #expect(!search.isActive)
        #expect(search.query.isEmpty)
        #expect(search.results.isEmpty)
        #expect(!search.isSearching)
        #expect(session.accountScope?.globalMessageSearch !== search)
    }

    /// Opening a global search result selects the chat and records the pending navigation target,
    /// leaving the conversation projection to jump to the target when it reveals.
    @MainActor
    @Test func globalMessageSearchNavigatesInsideAProjectionOwnedChat() async throws {
        let state = WorkspaceState.preview()
        let runtime = FakeMarmotRuntime(accounts: [desktopAccount()])
        state.client = runtime
        let targetChat = try #require(state.activeChats.last)
        let result = GlobalMessageSearchResult(
            messageId: String(repeating: "f", count: 64),
            groupId: targetChat.id,
            chatTitle: targetChat.title,
            senderName: "Desktop Account",
            timelineAt: 1,
            snippet: GlobalMessageSearchSnippet(leading: "", match: "message", trailing: "")
        )

        await state.openGlobalMessageSearchResult(result)

        #expect(state.selectedChat?.id == targetChat.id)
        #expect(state.lastError == nil)
        #expect(state.pendingMessageNavigation?.messageId == result.messageId)
    }

    @MainActor
    @Test func globalMessageSearchInvalidatesResultsWhenAVisibleChatIsDeleted() async throws {
        let state = WorkspaceState.preview()
        let account = try #require(state.activeAccount)
        let deletedChat = try #require(state.activeChats.last)
        let remainingChat = try #require(state.activeChats.first)
        let search = SidebarGlobalSearchViewModel(
            debounce: .zero,
            resultsRunner: { _, _ in
                state.activeChats.map { chat in
                    GlobalMessageSearchResult(
                        messageId: String(repeating: "a", count: 64),
                        groupId: chat.id,
                        chatTitle: chat.title,
                        senderName: account.displayName,
                        timelineAt: 10,
                        snippet: GlobalMessageSearchSnippet(leading: "", match: "message", trailing: "")
                    )
                }
            }
        )
        search.activate(initialQuery: "message")
        #expect(await waitFor { !search.isSearching && !search.results.isEmpty })
        #expect(search.results.contains { $0.groupId == deletedChat.id })

        state.removeChatFromList(chatId: deletedChat.id, forAccountId: account.id)
        search.handleVisibleChatsChanged(visibleGroupIds: Set(state.activeChats.map(\.id)))

        #expect(!state.activeChats.contains { $0.id == deletedChat.id })
        #expect(await waitFor { !search.isSearching })
        #expect(!search.results.contains { $0.groupId == deletedChat.id })
        #expect(search.results.contains { $0.groupId == remainingChat.id })
        #expect(search.query == "message")
        search.dismiss()
    }

    @Test func globalMessageSearchStopsWhenHistoryCursorDoesNotAdvance() throws {
        let runtime = FakeMarmotRuntime(accounts: [desktopAccount()])
        let sender = desktopAccount().accountIdHex
        let record = timelineMessage(
            id: String(repeating: "a", count: 64),
            groupIdHex: "group",
            sender: sender,
            plaintext: "matching message",
            recordedAt: 10
        )
        runtime.timelineMessagesHandler = { _ in
            TimelinePageFfi(messages: [record], hasMoreBefore: true, hasMoreAfter: false)
        }

        let first = try GlobalMessageSearchEngine.searchPage(
            client: runtime,
            accountRef: "Desktop Account",
            localAccountId: sender,
            localDisplayName: "Desktop Account",
            scopes: [GlobalMessageSearchScope(groupId: "group", title: "Test Group")],
            query: "matching",
            checkCancellation: {}
        )
        #expect(first.results.map(\.messageId) == [record.messageIdHex])
        let cursor = try #require(first.nextCursor)
        #expect(cursor == MessageSearchCursor(record: record))

        // MDK answering the same row below its own cursor ends paging instead of looping.
        let second = try GlobalMessageSearchEngine.searchPage(
            client: runtime,
            accountRef: "Desktop Account",
            localAccountId: sender,
            localDisplayName: "Desktop Account",
            scopes: [GlobalMessageSearchScope(groupId: "group", title: "Test Group")],
            query: "matching",
            cursor: cursor,
            checkCancellation: {}
        )
        #expect(second.nextCursor == nil)
        #expect(runtime.timelineMessageQueries.count == 2)
        #expect(runtime.timelineMessageQueries.last?.before == record.timelineAt)
        #expect(runtime.timelineMessageQueries.last?.beforeMessageId == record.messageIdHex)
        #expect(runtime.timelineMessageQueries.last?.cursorGroupId == "group")
    }

    @Test func globalMessageSearchLargeHistoryKeepsWorkAndResultsBounded() throws {
        let runtime = FakeMarmotRuntime(accounts: [desktopAccount()])
        let sender = desktopAccount().accountIdHex
        var records: [TimelineMessageRecordFfi] = []
        records.reserveCapacity(10_000)
        for index in 0..<10_000 {
            let record = timelineMessage(
                id: String(format: "%064x", index + 1),
                groupIdHex: "group",
                sender: sender,
                plaintext: "common searchable message \(index)",
                recordedAt: UInt64(index + 1)
            )
            records.append(record)
        }
        runtime.installTimelinePage(
            TimelinePageFfi(messages: records, hasMoreBefore: false, hasMoreAfter: false),
            groupIdHex: "group"
        )

        func page(after cursor: MessageSearchCursor?) throws -> GlobalMessageSearchPage {
            try GlobalMessageSearchEngine.searchPage(
                client: runtime,
                accountRef: "Desktop Account",
                localAccountId: sender,
                localDisplayName: "Desktop Account",
                scopes: [GlobalMessageSearchScope(groupId: "group", title: "Large Group")],
                query: "common searchable",
                cursor: cursor,
                checkCancellation: {}
            )
        }

        let first = try page(after: nil)
        #expect(first.results.count == Int(MessageSearchQuery.pageLimit))
        #expect(first.results.first?.timelineAt == 10_000)
        #expect(first.results.last?.timelineAt == 9_951)
        #expect(runtime.timelineMessageQueries.count == 1)

        // The next page continues below the first with no gap and no repeat.
        let second = try page(after: try #require(first.nextCursor))
        #expect(second.results.first?.timelineAt == 9_950)
        #expect(second.results.last?.timelineAt == 9_901)
        #expect(Set(first.results.map(\.id)).isDisjoint(with: second.results.map(\.id)))
        #expect(second.nextCursor != nil)
        #expect(runtime.timelineMessageQueries.count == 2)
    }

    @MainActor
    @Test func directChatUsesOtherMemberProfileForTitleAndAvatar() async throws {
        let account = AccountSummaryFfi(
            label: "Desktop Account",
            accountIdHex: "abcdef1234567890abcdef1234567890abcdef1234567890abcdef1234567890",
            localSigning: true,
            externalSigning: false,
            signedOut: false,
            running: true,
            unlinked: false
        )
        let runtime = FakeMarmotRuntime(accounts: [account])
        let group = AppGroupRecordFfi(
            groupIdHex: "direct-group",
            endpoint: "",
            name: "",
            description: "",
            admins: [],
            relays: ["wss://relay.example"],
            nostrGroupIdHex: "",
            avatarUrl: nil,
            avatarDim: nil,
            avatarThumbhash: nil,
            imageHashHex: nil,
            encryptedMedia: encryptedMediaComponent(),
            disappearingMessageSecs: 0,
            archived: false,
            pendingConfirmation: false,
            selfMembership: .member,
            welcomerAccountIdHex: nil,
            viaWelcomeMessageIdHex: nil
        )
        runtime.installDirectGroup(
            group,
            selfAccountIdHex: account.accountIdHex,
            otherAccountIdHex: "alice1234567890alice1234567890alice1234567890alice1234567890",
            otherDisplayName: "Alice Cached",
            otherProfile: UserProfileMetadataFfi(
                name: "alice",
                displayName: "Alice Actual",
                about: nil,
                picture: "https://example.com/alice.png",
                nip05: nil,
                lud16: nil
            )
        )
        let state = WorkspaceState(clientFactory: { runtime })

        await state.bootstrap()
        let didHydrateDirectPeer = await waitFor {
            state.activeChats.first?.title == "Alice Actual"
        }

        #expect(didHydrateDirectPeer)
        #expect(state.activeChats.first?.title == "Alice Actual")
        #expect(state.activeChats.first?.subtitle == "Direct message")
        #expect(state.activeChats.first?.avatarSeed == "alice1234567890alice1234567890alice1234567890alice1234567890")
        #expect(state.activeChats.first?.pictureURL == "https://example.com/alice.png")
        #expect(state.activeChats.first?.isDirect == true)
        #expect(runtime.refreshedProfileIds == [account.accountIdHex])
    }

    @MainActor
    @Test func namedGroupWithOneOtherMemberKeepsItsNameThroughEnrichment() async throws {
        // Regression: naming a chat with a single other member left it titled with that member's
        // name. Chat-list enrichment resolves a direct peer for any two-person roster, and the peer
        // projection outranked the group name — so "Book club" came back as "Alice Actual". mdk
        // classifies a named conversation as a group whatever its member count, and the name the
        // user typed is what the row has to say.
        let account = desktopAccount()
        let aliceId = "alice1234567890alice1234567890alice1234567890alice1234567890"
        let fileManager = FileManager.default
        let directory = fileManager.temporaryDirectory
            .appendingPathComponent("whitenoise-named-group-\(UUID().uuidString)", isDirectory: true)
        defer { try? fileManager.removeItem(at: directory) }
        let store = DirectPeerMemoryFileStore(fileManager: fileManager, directoryURL: directory)

        // A record left from an era when this conversation was a nameless two-person chat. Naming it
        // makes the record wrong, so enrichment has to drop it — otherwise clearing the name later
        // would put Alice back in the title.
        try store.write(
            ["book-club": RememberedDirectPeer(accountIdHex: aliceId, displayName: "Alice Actual", pictureURL: nil)],
            forAccountId: account.label
        )

        var namedGroup = messageGroup()
        namedGroup.groupIdHex = "book-club"
        namedGroup.name = "Book club"
        let runtime = FakeMarmotRuntime(accounts: [account])
        runtime.installDirectGroup(
            namedGroup,
            selfAccountIdHex: account.accountIdHex,
            otherAccountIdHex: aliceId,
            otherDisplayName: "Alice Cached",
            otherProfile: UserProfileMetadataFfi(
                name: "alice",
                displayName: "Alice Actual",
                about: nil,
                picture: "https://example.com/alice.png",
                nip05: nil,
                lud16: nil
            )
        )
        let state = WorkspaceState(directPeerMemoryStore: store, clientFactory: { runtime })

        await state.bootstrap()
        let activeAccount = try #require(state.activeAccount)
        let namedRow = try #require(
            try await runtime.presentedChatList(accountRef: activeAccount.accountRef, includeArchived: true).rows
                .first { $0.row.groupIdHex == "book-club" }?.row
        )
        // Also run the enrichment pass directly: even with a two-person roster, a named group
        // must keep its explicit name and never record or keep a direct peer.
        await state.enrichChatRows([namedRow], account: activeAccount)
        #expect((runtime.groupDetailsCallCounts["book-club"] ?? 0) >= 1)

        let chat = try #require(state.activeChats.first)
        #expect(chat.title == "Book club")
        #expect(chat.isDirect == false)
        #expect(chat.subtitle == "Book club")
        #expect(chat.avatarSeed == "book-club")
        #expect(chat.pictureURL == nil)
        // No peer was recorded either: a remembered peer for a named group would resurface as its
        // title the moment the roster emptied out.
        let accountId = try #require(state.activeAccountId)
        #expect(try store.loadAll()[accountId]?["book-club"] == nil)
        #expect(!runtime.refreshedProfileIds.contains(aliceId))
    }

    @MainActor
    @Test func newLastMessageChatRowPreservesDirectChatMetadataWithoutReenrichment() async throws {
        // Regression for #40/#251: a `.newLastMessage` single-row delta is metadata-invariant,
        // so it takes the `shouldEnrich: false` fast path (no per-row FFI fan-out). The
        // already-resolved direct-chat metadata (title/avatar/isDirect) must be preserved while
        // the fresh last-message preview is applied — verify the row still shows the resolved
        // peer profile without re-querying group details.
        let account = AccountSummaryFfi(
            label: "Desktop Account",
            accountIdHex: "abcdef1234567890abcdef1234567890abcdef1234567890abcdef1234567890",
            localSigning: true,
            externalSigning: false,
            signedOut: false,
            running: true,
            unlinked: false
        )
        let aliceId = "alice1234567890alice1234567890alice1234567890alice1234567890"
        let runtime = FakeMarmotRuntime(accounts: [account])
        runtime.installDirectGroup(
            directGroup(),
            selfAccountIdHex: account.accountIdHex,
            otherAccountIdHex: aliceId,
            otherDisplayName: "Alice Cached",
            otherProfile: UserProfileMetadataFfi(
                name: "alice",
                displayName: "Alice Actual",
                about: nil,
                picture: "https://example.com/alice.png",
                nip05: nil,
                lud16: nil
            )
        )
        // Deliver an incremental row update (the buggy path) carrying a fresh last message.
        let updatedRow = chatListRow(
            groupIdHex: "direct-group",
            title: "",
            preview: "See you soon.",
            sender: aliceId,
            timelineAt: 1_700_000_500
        )
        runtime.installChatListUpdates([
            .row(trigger: .newLastMessage, row: updatedRow)
        ])
        let model = ChatListViewModel(account: AccountItem(summary: account), runtime: runtime)
        model.start()
        defer { model.stop() }
        let didPreserveMetadata = await waitFor(attempts: 300) {
            let chat = model.chats(view: .chats, nicknames: .none).first
            return chat?.title == "Alice Actual" && chat?.preview == "See you soon."
        }

        if !didPreserveMetadata {
            let chat = model.chats(view: .chats, nicknames: .none).first
            Issue.record(
                """
                Expected direct-chat metadata preservation. \
                title=\(chat?.title ?? "nil") preview=\(chat?.preview ?? "nil") \
                pictureURL=\(chat?.pictureURL ?? "nil") \
                detailsCalls=\(runtime.groupDetailsCallCounts["direct-group"] ?? 0)
                """
            )
        }
        #expect(didPreserveMetadata)
        let chat = model.chats(view: .chats, nicknames: .none).first
        #expect(chat?.isDirect == true)
        #expect(chat?.pictureURL == "https://example.com/alice.png")
        // Prepared presentation carries the peer identity and avatar in both complete snapshots;
        // neither the initial list nor its replacement may fan out to group details (#9).
        #expect((runtime.groupDetailsCallCounts["direct-group"] ?? 0) == 0)
    }

    @MainActor
    @Test func directChatKeepsDepartedPeerNameAfterTheOnlyOtherMemberLeaves() async throws {
        // MDK's roster only reports *current* members, so once the only other side of a DM leaves
        // there is nobody left to name the conversation and MDK projects the shortened group id as
        // its title. The chat must keep naming the peer it was a DM with — even on a fresh launch
        // whose runtime no longer knows that peer at all.
        let account = desktopAccount()
        let aliceId = "alice1234567890alice1234567890alice1234567890alice1234567890"
        let aliceProfile = UserProfileMetadataFfi(
            name: "alice",
            displayName: "Alice Actual",
            about: nil,
            picture: "https://example.com/alice.png",
            nip05: nil,
            lud16: nil
        )
        let fileManager = FileManager.default
        let directory = fileManager.temporaryDirectory
            .appendingPathComponent("whitenoise-direct-peer-\(UUID().uuidString)", isDirectory: true)
        defer { try? fileManager.removeItem(at: directory) }
        let store = DirectPeerMemoryFileStore(fileManager: fileManager, directoryURL: directory)

        let runtime = FakeMarmotRuntime(accounts: [account])
        runtime.installDirectGroup(
            directGroup(),
            selfAccountIdHex: account.accountIdHex,
            otherAccountIdHex: aliceId,
            otherDisplayName: "Alice Cached",
            otherProfile: aliceProfile
        )
        let state = WorkspaceState(directPeerMemoryStore: store, clientFactory: { runtime })

        await state.bootstrap()
        let didResolvePeer = await waitFor { state.activeChats.first?.title == "Alice Actual" }
        #expect(didResolvePeer)
        let accountId = try #require(state.activeAccountId)
        #expect(try store.loadAll()[accountId]?["direct-group"]?.accountIdHex == aliceId)

        // Alice leaves. A fresh launch sees a roster holding only this account, and this runtime
        // cannot resolve her profile either — the recorded copy is the only thing left.
        let departedRuntime = FakeMarmotRuntime(accounts: [account])
        departedRuntime.installGroupDetails(
            GroupDetailsFfi(
                group: directGroup(),
                members: [soleRemainingSelfMember(accountIdHex: account.accountIdHex)]
            )
        )
        departedRuntime.accountIdsMissingProfiles.insert(aliceId)
        let relaunched = WorkspaceState(directPeerMemoryStore: store, clientFactory: { departedRuntime })

        await relaunched.bootstrap()
        let didKeepDepartedPeer = await waitFor { relaunched.activeChats.first?.title == "Alice Actual" }

        if !didKeepDepartedPeer {
            Issue.record("Expected the departed peer's name. title=\(relaunched.activeChats.first?.title ?? "nil")")
        }
        #expect(didKeepDepartedPeer)
        #expect(relaunched.activeChats.first?.avatarSeed == aliceId)
        #expect(relaunched.activeChats.first?.pictureURL == "https://example.com/alice.png")
        #expect(relaunched.activeChats.first?.isDirect == true)
    }

    @MainActor
    @Test func departedDirectPeerIsRecoveredFromTheTranscriptWhenNothingWasRecorded() async throws {
        // Every DM whose peer left before this device ever recorded them — including all of them
        // on the build that introduces the record — has nothing stored. Their messages outlive
        // their membership, so the transcript still says who this chat was with.
        let account = desktopAccount()
        let aliceId = "alice1234567890alice1234567890alice1234567890alice1234567890"
        let runtime = FakeMarmotRuntime(accounts: [account])
        runtime.installGroupDetails(
            GroupDetailsFfi(
                group: directGroup(),
                members: [soleRemainingSelfMember(accountIdHex: account.accountIdHex)]
            )
        )
        runtime.installMessages(
            [
                appMessage(
                    id: "from-alice",
                    groupIdHex: "direct-group",
                    sender: aliceId,
                    plaintext: "See you around.",
                    kind: 9,
                    recordedAt: 1_700_000_100
                ),
                appMessage(
                    id: "from-self",
                    direction: "sent",
                    groupIdHex: "direct-group",
                    sender: account.accountIdHex,
                    plaintext: "Bye!",
                    kind: 9,
                    recordedAt: 1_700_000_200
                ),
            ],
            groupIdHex: "direct-group"
        )
        runtime.installProfile(
            accountIdHex: aliceId,
            profile: UserProfileMetadataFfi(
                name: "alice",
                displayName: "Alice Actual",
                about: nil,
                picture: nil,
                nip05: nil,
                lud16: nil
            )
        )
        // `FakeMarmotRuntime.storageRootPath` is already isolated per test, so this injection is
        // about naming the directory the assertions below reason over, not about isolation.
        let fileManager = FileManager.default
        let directory = fileManager.temporaryDirectory
            .appendingPathComponent("whitenoise-direct-peer-\(UUID().uuidString)", isDirectory: true)
        defer { try? fileManager.removeItem(at: directory) }
        let state = WorkspaceState(
            directPeerMemoryStore: DirectPeerMemoryFileStore(fileManager: fileManager, directoryURL: directory),
            clientFactory: { runtime }
        )

        await state.bootstrap()
        // The newest message is this account's own, so this only passes by paging back for the
        // newest message that is not.
        let didRecoverPeer = await waitFor { state.activeChats.first?.title == "Alice Actual" }

        if !didRecoverPeer {
            Issue.record(
                "Expected the peer recovered from the transcript. title=\(state.activeChats.first?.title ?? "nil")"
            )
        }
        #expect(didRecoverPeer)
        #expect(state.activeChats.first?.avatarSeed == aliceId)
        #expect(state.activeChats.first?.isDirect == true)
    }

    @MainActor
    @Test func noteToSelfChatRecoversNoPeerAndScansItsTranscriptOnlyOnce() async throws {
        // A note-to-self chat legitimately has no other member and no other sender. It must keep
        // its own identity, and the fruitless scan must not repeat on every chat-list delta.
        let account = desktopAccount()
        let runtime = FakeMarmotRuntime(accounts: [account])
        runtime.installGroupDetails(
            GroupDetailsFfi(
                group: directGroup(),
                members: [soleRemainingSelfMember(accountIdHex: account.accountIdHex)]
            )
        )
        runtime.installMessages(
            [
                appMessage(
                    id: "self-note",
                    direction: "sent",
                    groupIdHex: "direct-group",
                    sender: account.accountIdHex,
                    plaintext: "Remember the milk.",
                    kind: 9,
                    recordedAt: 1_700_000_100
                )
            ],
            groupIdHex: "direct-group"
        )
        let fileManager = FileManager.default
        let directory = fileManager.temporaryDirectory
            .appendingPathComponent("whitenoise-direct-peer-\(UUID().uuidString)", isDirectory: true)
        defer { try? fileManager.removeItem(at: directory) }
        let state = WorkspaceState(
            directPeerMemoryStore: DirectPeerMemoryFileStore(fileManager: fileManager, directoryURL: directory),
            clientFactory: { runtime }
        )

        await state.bootstrap()
        let didEnrich = await waitFor { (runtime.groupDetailsCallCounts["direct-group"] ?? 0) >= 1 }
        let didScan = await waitFor { state.unrecoverableDirectPeerGroupIds.contains("direct-group") }

        #expect(didEnrich)
        #expect(didScan)
        #expect(state.activeChats.first?.avatarSeed == "direct-group")
        let accountId = try #require(state.activeAccountId)
        #expect(state.rememberedDirectPeer(groupIdHex: "direct-group", accountId: accountId) == nil)
    }

    @MainActor
    @Test func departedDirectPeerPrefersTheirCurrentProfileOverTheRecordedCopy() async throws {
        // A departed peer's profile outlives their membership, so a fresh lookup must still win;
        // the recorded name is only the offline fallback.
        let account = desktopAccount()
        let aliceId = "alice1234567890alice1234567890alice1234567890alice1234567890"
        let fileManager = FileManager.default
        let directory = fileManager.temporaryDirectory
            .appendingPathComponent("whitenoise-direct-peer-\(UUID().uuidString)", isDirectory: true)
        defer { try? fileManager.removeItem(at: directory) }
        let store = DirectPeerMemoryFileStore(fileManager: fileManager, directoryURL: directory)

        let runtime = FakeMarmotRuntime(accounts: [account])
        runtime.installDirectGroup(
            directGroup(),
            selfAccountIdHex: account.accountIdHex,
            otherAccountIdHex: aliceId,
            otherDisplayName: "Alice Cached",
            otherProfile: UserProfileMetadataFfi(
                name: "alice",
                displayName: "Alice Actual",
                about: nil,
                picture: nil,
                nip05: nil,
                lud16: nil
            )
        )
        let state = WorkspaceState(directPeerMemoryStore: store, clientFactory: { runtime })
        await state.bootstrap()
        let didResolvePeer = await waitFor { state.activeChats.first?.title == "Alice Actual" }
        #expect(didResolvePeer)

        let departedRuntime = FakeMarmotRuntime(accounts: [account])
        departedRuntime.installGroupDetails(
            GroupDetailsFfi(
                group: directGroup(),
                members: [soleRemainingSelfMember(accountIdHex: account.accountIdHex)]
            )
        )
        departedRuntime.installProfile(
            accountIdHex: aliceId,
            profile: UserProfileMetadataFfi(
                name: "alice",
                displayName: "Alice Renamed",
                about: nil,
                picture: nil,
                nip05: nil,
                lud16: nil
            )
        )
        let relaunched = WorkspaceState(directPeerMemoryStore: store, clientFactory: { departedRuntime })

        await relaunched.bootstrap()
        let didUseCurrentProfile = await waitFor { relaunched.activeChats.first?.title == "Alice Renamed" }

        #expect(didUseCurrentProfile)
    }

    @MainActor
    @Test func namedGroupKeepsItsOwnNameAfterEveryOtherMemberLeaves() async throws {
        // A named group is not a DM. Its name is still the right title once it empties out, so the
        // peer remembered from when it happened to hold two people must not hijack it.
        let account = desktopAccount()
        let aliceId = "alice1234567890alice1234567890alice1234567890alice1234567890"
        let fileManager = FileManager.default
        let directory = fileManager.temporaryDirectory
            .appendingPathComponent("whitenoise-direct-peer-\(UUID().uuidString)", isDirectory: true)
        defer { try? fileManager.removeItem(at: directory) }
        let store = DirectPeerMemoryFileStore(fileManager: fileManager, directoryURL: directory)

        let runtime = FakeMarmotRuntime(accounts: [account])
        // The conversation is nameless while it holds two people — that is the only shape that is
        // titled from a peer, and so the only one that records one. It is named in the second phase
        // below, which is the sequence a real group takes to get here.
        var namelessGroup = messageGroup()
        namelessGroup.name = ""
        runtime.installDirectGroup(
            namelessGroup,
            selfAccountIdHex: account.accountIdHex,
            otherAccountIdHex: aliceId,
            otherDisplayName: "Alice Cached",
            otherProfile: UserProfileMetadataFfi(
                name: "alice",
                displayName: "Alice Actual",
                about: nil,
                picture: nil,
                nip05: nil,
                lud16: nil
            )
        )
        let state = WorkspaceState(directPeerMemoryStore: store, clientFactory: { runtime })
        await state.bootstrap()
        let didResolvePeer = await waitFor { state.activeChats.first?.title == "Alice Actual" }
        #expect(didResolvePeer)

        let departedRuntime = FakeMarmotRuntime(accounts: [account])
        departedRuntime.installGroupDetails(
            GroupDetailsFfi(
                group: messageGroup(),
                members: [soleRemainingSelfMember(accountIdHex: account.accountIdHex)]
            )
        )
        let relaunched = WorkspaceState(directPeerMemoryStore: store, clientFactory: { departedRuntime })

        await relaunched.bootstrap()
        let active = try #require(relaunched.activeAccount)
        let row = try #require(
            try await departedRuntime.presentedChatList(
                accountRef: active.accountRef,
                includeArchived: true
            ).rows.first?.row
        )
        // A named group's prepared row needs no backfill, and running enrichment directly must
        // still keep the group's own name instead of hijacking it from the remembered peer.
        await relaunched.enrichChatRows([row], account: active)

        #expect(relaunched.activeChats.first?.title == "Test Group")
        #expect(relaunched.activeChats.first?.subtitle == "Test Group")
    }

    @MainActor
    @Test func directPeerMemoryIsDroppedOnceTheConversationHoldsSeveralOtherMembers() async throws {
        // Growing past two people makes a single peer the wrong description of the conversation,
        // so the record must go — otherwise it would resurface as the title when the group empties.
        let account = desktopAccount()
        let aliceId = "alice1234567890alice1234567890alice1234567890alice1234567890"
        let fileManager = FileManager.default
        let directory = fileManager.temporaryDirectory
            .appendingPathComponent("whitenoise-direct-peer-\(UUID().uuidString)", isDirectory: true)
        defer { try? fileManager.removeItem(at: directory) }
        let store = DirectPeerMemoryFileStore(fileManager: fileManager, directoryURL: directory)

        let runtime = FakeMarmotRuntime(accounts: [account])
        // Nameless while it is a two-person chat: only that shape is titled from a peer, and so only
        // that shape records one for the growth below to drop.
        var namelessGroup = messageGroup()
        namelessGroup.name = ""
        runtime.installDirectGroup(
            namelessGroup,
            selfAccountIdHex: account.accountIdHex,
            otherAccountIdHex: aliceId,
            otherDisplayName: "Alice Cached",
            otherProfile: UserProfileMetadataFfi(
                name: "alice",
                displayName: "Alice Actual",
                about: nil,
                picture: nil,
                nip05: nil,
                lud16: nil
            )
        )
        let state = WorkspaceState(directPeerMemoryStore: store, clientFactory: { runtime })
        await state.bootstrap()
        let didResolvePeer = await waitFor { state.activeChats.first?.title == "Alice Actual" }
        #expect(didResolvePeer)
        let accountId = try #require(state.activeAccountId)
        #expect(try store.loadAll()[accountId]?["group"]?.accountIdHex == aliceId)

        let grownRuntime = FakeMarmotRuntime(accounts: [account])
        grownRuntime.installGroupDetails(groupDetailsFixture(selfAccountIdHex: account.accountIdHex))
        let regrouped = WorkspaceState(directPeerMemoryStore: store, clientFactory: { grownRuntime })

        await regrouped.bootstrap()
        let didForgetPeer = await waitFor { ((try? store.loadAll())?[accountId]?["group"]) == nil }

        #expect(didForgetPeer)
        #expect(regrouped.activeChats.first?.title == "Test Group")
    }

    @Test func directPeerMemoryStoreUsesOpaqueProtectedBackupExcludedPerAccountFiles() throws {
        let fileManager = FileManager.default
        let directory = fileManager.temporaryDirectory
            .appendingPathComponent("whitenoise-direct-peer-store-\(UUID().uuidString)", isDirectory: true)
        defer { try? fileManager.removeItem(at: directory) }
        let store = DirectPeerMemoryFileStore(fileManager: fileManager, directoryURL: directory)
        let alice = RememberedDirectPeer(
            accountIdHex: "alice",
            displayName: "Alice",
            pictureURL: "https://example.com/alice.png"
        )
        let bob = RememberedDirectPeer(accountIdHex: "bob", displayName: nil, pictureURL: nil)

        try store.write(["direct-group": alice], forAccountId: "account-one")
        try store.write(["other-group": bob], forAccountId: "account-two")

        #expect(
            try store.loadAll()
                == [
                    "account-one": ["direct-group": alice],
                    "account-two": ["other-group": bob],
                ]
        )
        let directoryValues = try directory.resourceValues(forKeys: [.isExcludedFromBackupKey])
        #expect(directoryValues.isExcludedFromBackup == true)
        let files = try fileManager.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: [.isExcludedFromBackupKey],
            options: [.skipsHiddenFiles]
        )
        #expect(files.count == 2)
        for file in files {
            #expect(file.pathExtension == "json")
            #expect(file.deletingPathExtension().lastPathComponent.count == 64)
            #expect(!file.lastPathComponent.contains("account-one"))
            #expect(try file.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup == true)
        }

        try store.remove(forAccountId: "account-one")
        #expect(try store.loadAll() == ["account-two": ["other-group": bob]])

        try store.removeAll()
        #expect(try store.loadAll().isEmpty)
    }

    @MainActor
    @Test func mentionRosterWarmUpFiresForDirectChatsWithAColdMemberCache() async throws {
        let summary = AccountSummaryFfi(
            label: "Desktop Account",
            accountIdHex: "abcdef1234567890abcdef1234567890abcdef1234567890abcdef1234567890",
            localSigning: true,
            externalSigning: false,
            signedOut: false,
            running: true,
            unlinked: false
        )
        let aliceId = "alice1234567890alice1234567890alice1234567890alice1234567890"
        let runtime = FakeMarmotRuntime(accounts: [summary])
        runtime.installDirectGroup(
            directGroup(),
            selfAccountIdHex: summary.accountIdHex,
            otherAccountIdHex: aliceId,
            otherDisplayName: "Alice",
            otherProfile: UserProfileMetadataFfi(
                name: "alice",
                displayName: "Alice",
                about: nil,
                picture: nil,
                nip05: nil,
                lud16: nil
            )
        )
        let account = AccountItem(
            id: summary.label,
            accountRef: summary.label,
            displayName: summary.label,
            accountIdHex: summary.accountIdHex
        )
        // Seed the chat in memory rather than via `bootstrap()`, so the member cache starts cold
        // and the warm-up is the only thing that can fill it.
        let direct = ChatItem(
            id: "direct-group",
            title: "Alice",
            subtitle: "Direct message",
            preview: "",
            updatedAt: nil,
            avatarSeed: aliceId,
            pictureURL: nil,
            unreadCount: 0,
            isDirect: true,
            hasAuthoritativeConversationKind: true
        )
        let state = WorkspaceState(
            accounts: [account],
            chatsByAccount: [account.id: [direct]],
            clientFactory: { runtime }
        )
        state.activeAccountId = account.id
        state.selection = .chat(direct.id)
        state.client = runtime

        #expect(state.mentionRoster().isEmpty)
        state.ensureMentionRosterLoaded()
        let didWarmRoster = await waitFor { !state.mentionRoster().isEmpty }

        #expect(didWarmRoster)
        #expect(state.mentionRoster().map(\.displayName) == ["Alice"])
        #expect((runtime.groupDetailsCallCounts["direct-group"] ?? 0) == 1)
    }

    @Test func chatListOrderingUpdatesSingleRowWithoutResortingWholeList() {
        let newest = chatListOrderingTestItem(id: "newest", title: "Newest", updatedAt: 300)
        let middle = chatListOrderingTestItem(id: "middle", title: "Middle", preview: "old", updatedAt: 200)
        let oldest = chatListOrderingTestItem(id: "oldest", title: "Oldest", updatedAt: 100)

        let updatedMiddle = chatListOrderingTestItem(
            id: "middle",
            title: "Middle",
            preview: "new read-state preview",
            updatedAt: 200,
            unreadCount: 0
        )
        let updated = ChatListOrdering.upserting(updatedMiddle, into: [newest, middle, oldest])

        #expect(updated.map(\.id) == ["newest", "middle", "oldest"])
        #expect(updated[1].preview == "new read-state preview")
        #expect(updated[1].unreadCount == 0)
    }

    @Test func chatListOrderingMovesSingleRowWithBinaryInsertionWhenSortKeyChanges() {
        let newest = chatListOrderingTestItem(id: "newest", title: "Newest", updatedAt: 300)
        let middle = chatListOrderingTestItem(id: "middle", title: "Middle", updatedAt: 200)
        let oldest = chatListOrderingTestItem(id: "oldest", title: "Oldest", updatedAt: 100)

        let promotedOldest = chatListOrderingTestItem(id: "oldest", title: "Oldest", updatedAt: 400)
        let promoted = ChatListOrdering.upserting(promotedOldest, into: [newest, middle, oldest])
        #expect(promoted.map(\.id) == ["oldest", "newest", "middle"])

        let inserted = chatListOrderingTestItem(id: "inserted", title: "Inserted", updatedAt: 250)
        let withInserted = ChatListOrdering.upserting(inserted, into: [newest, middle, oldest])
        #expect(withInserted.map(\.id) == ["newest", "inserted", "middle", "oldest"])
    }

    @Test func chatListOrderingInsertsNilUpdatedAtRowsAfterDatedChats() {
        let newest = chatListOrderingTestItem(id: "newest", title: "Newest", updatedAt: 300)
        let oldest = chatListOrderingTestItem(id: "oldest", title: "Oldest", updatedAt: 100)
        let optimistic = chatListOrderingTestItem(id: "optimistic", title: "Alice", date: nil)

        let withOptimistic = ChatListOrdering.upserting(optimistic, into: [newest, oldest])

        #expect(withOptimistic.map(\.id) == ["newest", "oldest", "optimistic"])
    }

    @Test func chatListOrderingMovesSingleRowWhenTitleTieBreakerChanges() {
        let timestamp = Date(timeIntervalSince1970: 100)
        let alpha = chatListOrderingTestItem(id: "alpha", title: "Alpha", date: timestamp)
        let bravo = chatListOrderingTestItem(id: "bravo", title: "Bravo", date: timestamp)
        let zulu = chatListOrderingTestItem(id: "zulu", title: "Zulu", date: timestamp)

        let renamedZulu = chatListOrderingTestItem(id: "zulu", title: "Beta", date: timestamp)
        let renamed = ChatListOrdering.upserting(renamedZulu, into: [alpha, bravo, zulu])

        #expect(renamed.map(\.id) == ["alpha", "zulu", "bravo"])
        #expect(renamed.map(\.title) == ["Alpha", "Beta", "Bravo"])
    }

    @Test func chatListOrderingStablyPartitionsPinnedChatsAcrossLiveUpserts() {
        let unpinnedNewest = chatListOrderingTestItem(id: "unpinned-newest", title: "Newest", updatedAt: 400)
        let pinnedNewest = chatListOrderingTestItem(id: "pinned-newest", title: "Pinned Newest", updatedAt: 300)
        let unpinnedOlder = chatListOrderingTestItem(id: "unpinned-older", title: "Older", updatedAt: 200)
        let pinnedOlder = chatListOrderingTestItem(id: "pinned-older", title: "Pinned Older", updatedAt: 100)
        let pinnedIds: Set<String> = [pinnedNewest.id, pinnedOlder.id]

        let sorted = ChatListOrdering.sorted(
            [unpinnedOlder, pinnedOlder, unpinnedNewest, pinnedNewest],
            pinnedChatIds: pinnedIds
        )
        #expect(sorted.map(\.id) == [pinnedNewest.id, pinnedOlder.id, unpinnedNewest.id, unpinnedOlder.id])

        let incomingUnpinned = chatListOrderingTestItem(
            id: unpinnedOlder.id,
            title: unpinnedOlder.title,
            preview: "new incoming message",
            updatedAt: 500
        )
        let afterUnpinnedUpdate = ChatListOrdering.upserting(
            incomingUnpinned,
            into: sorted,
            pinnedChatIds: pinnedIds
        )
        #expect(
            afterUnpinnedUpdate.map(\.id)
                == [pinnedNewest.id, pinnedOlder.id, unpinnedOlder.id, unpinnedNewest.id]
        )

        let incomingPinned = chatListOrderingTestItem(
            id: pinnedOlder.id,
            title: pinnedOlder.title,
            preview: "new pinned message",
            updatedAt: 600
        )
        let afterPinnedUpdate = ChatListOrdering.upserting(
            incomingPinned,
            into: afterUnpinnedUpdate,
            pinnedChatIds: pinnedIds
        )
        #expect(
            afterPinnedUpdate.map(\.id)
                == [pinnedOlder.id, pinnedNewest.id, unpinnedOlder.id, unpinnedNewest.id]
        )
    }

    @MainActor
    @Test func pinnedChatStateIsAccountScopedForSharedGroupIds() async throws {
        let accounts = Array(AccountItem.samples.prefix(2))
        let firstAccount = try #require(accounts.first)
        let secondAccount = try #require(accounts.last)
        let state = WorkspaceState(
            accounts: accounts,
            chatsByAccount: [:],
            clientFactory: { FakeMarmotRuntime(accounts: []) }
        )
        let sharedRow = { (pinned: Bool) in
            chatListRow(
                groupIdHex: "shared-group",
                title: "Shared",
                preview: "hello",
                sender: "alice",
                timelineAt: 100,
                pinned: pinned,
                pinnedPosition: pinned ? 0 : nil
            )
        }

        state.activeAccountId = firstAccount.id
        await state.applyChatRows([sharedRow(true)], account: firstAccount)
        state.activeAccountId = secondAccount.id
        await state.applyChatRows([sharedRow(false)], account: secondAccount)

        #expect(state.isChatPinned(accountId: firstAccount.id, groupIdHex: "shared-group"))
        #expect(!state.isChatPinned(accountId: secondAccount.id, groupIdHex: "shared-group"))
    }

    /// Regression: pins were written only to a host-side file the core never read, so the
    /// prepared chat list the sidebar renders kept the chat where it was. The pin has to reach
    /// MarmotKit, which owns the pinned section's order.
    ///
    /// The `setChatPinnedCalls` assertions and the `ChatListViewModel` order are what guard the
    /// regression. `activeChats` is only the legacy mirror, which the host-only pins also
    /// reordered, so its order would have passed before the fix too.
    @MainActor
    @Test func pinningRoutesThroughMarmotKitAndMovesTheChatToTheTop() async throws {
        let account = desktopAccount()
        let runtime = FakeMarmotRuntime(accounts: [account])
        runtime.installGroups([messageGroup(), directGroup()])
        let state = WorkspaceState(clientFactory: { runtime })
        await state.bootstrap()
        let accountItem = try #require(state.activeAccount)
        let sidebarBefore = await sidebarChatIds(account: accountItem, runtime: runtime)
        #expect(sidebarBefore.count == 2)
        let lastId = try #require(sidebarBefore.last)
        #expect(sidebarBefore.first != lastId)
        let last = try #require(state.activeChats.first { $0.id == lastId })

        await state.setChatPinned(last, pinned: true)

        #expect(runtime.setChatPinnedCalls.map(\.accountRef) == [accountItem.accountRef])
        #expect(runtime.setChatPinnedCalls.map(\.groupIdHex) == [last.id])
        #expect(runtime.setChatPinnedCalls.map(\.pinned) == [true])
        #expect(state.isChatPinned(last))
        #expect(state.activeChats.first?.id == last.id)
        #expect(await sidebarChatIds(account: accountItem, runtime: runtime).first == last.id)

        await state.setChatPinned(last, pinned: false)

        #expect(runtime.setChatPinnedCalls.map(\.pinned) == [true, false])
        #expect(!state.isChatPinned(last))
        #expect(await sidebarChatIds(account: accountItem, runtime: runtime) == sidebarBefore)
    }

    /// The chat ids a freshly subscribed `ChatListViewModel` hands the sidebar, in its order.
    @MainActor
    private func sidebarChatIds(account: AccountItem, runtime: FakeMarmotRuntime) async -> [String] {
        let model = ChatListViewModel(account: account, runtime: runtime)
        model.start()
        defer { model.stop() }
        _ = await waitFor { model.windowSnapshot != nil && !model.presentedRows.isEmpty }
        return model.chats(view: .chats, nicknames: .none).map(\.id)
    }

    @MainActor
    @Test func aRefusedPinLeavesThePinnedSetAlone() async throws {
        let account = desktopAccount()
        let runtime = FakeMarmotRuntime(accounts: [account])
        runtime.installGroups([messageGroup(), directGroup()])
        runtime.setChatPinnedError = FakeMarmotRuntimeError.unused
        let state = WorkspaceState(clientFactory: { runtime })
        await state.bootstrap()
        let chat = try #require(state.activeChats.last)

        await state.setChatPinned(chat, pinned: true)

        #expect(!state.isChatPinned(chat))
        // The row menu it came from is gone, so the window's banner says it, as for Mute.
        #expect(state.backgroundStatus == UserFacingError.message(for: FakeMarmotRuntimeError.unused))
    }

    @MainActor
    @Test func pinnedChatStateSurvivesProjectionRefreshAndLiveRowUpdate() async throws {
        let account = AccountItem.samples[0]
        let pinned = chatListOrderingTestItem(id: "pinned", title: "Pinned", updatedAt: 100)
        let unpinned = chatListOrderingTestItem(id: "unpinned", title: "Unpinned", updatedAt: 200)
        let state = WorkspaceState(
            accounts: [account],
            chatsByAccount: [account.id: [unpinned, pinned]],
            clientFactory: { FakeMarmotRuntime(accounts: []) }
        )
        state.activeAccountId = account.id

        await state.applyChatRows(
            [
                chatListRow(
                    groupIdHex: unpinned.id,
                    title: unpinned.title,
                    preview: "newer unpinned snapshot",
                    sender: "alice",
                    timelineAt: 500
                ),
                chatListRow(
                    groupIdHex: pinned.id,
                    title: pinned.title,
                    preview: "older pinned snapshot",
                    sender: "bob",
                    timelineAt: 300,
                    pinned: true,
                    pinnedPosition: 0
                ),
            ],
            account: account
        )

        #expect(state.activeChats.map(\.id) == [pinned.id, unpinned.id])
        #expect(state.isChatPinned(pinned))

        await state.applyChatRow(
            chatListRow(
                groupIdHex: unpinned.id,
                title: unpinned.title,
                preview: "newest live message",
                sender: "alice",
                timelineAt: 700
            ),
            account: account,
            shouldEnrich: false
        )

        #expect(state.activeChats.map(\.id) == [pinned.id, unpinned.id])
        #expect(state.activeChats.last?.preview == "newest live message")
        #expect(state.isChatPinned(pinned))
    }

    @MainActor
    @Test func selectedChatObservationInvalidatesOnSelectedChatMetadataDelta() async throws {
        // Regression for #388: `selectedChat` resolves through ignored O(1) indexes, so it must
        // still read an observed token that live chat-list deltas bump. Otherwise the open
        // conversation keeps rendering a frozen ChatItem after renames/membership-ended flips.
        let account = AccountItem.samples[0]
        let selected = ChatItem(
            id: "selected-chat",
            title: "Original group",
            subtitle: "Group message",
            preview: "before",
            updatedAt: Date(timeIntervalSince1970: 100),
            avatarSeed: "selected-chat",
            pictureURL: nil,
            unreadCount: 0
        )
        let background = ChatItem(
            id: "background-chat",
            title: "Background group",
            subtitle: "Group message",
            preview: "background",
            updatedAt: Date(timeIntervalSince1970: 90),
            avatarSeed: "background-chat",
            pictureURL: nil,
            unreadCount: 0
        )
        let state = WorkspaceState(
            accounts: [account],
            chatsByAccount: [account.id: [selected, background]],
            clientFactory: { FakeMarmotRuntime(accounts: []) }
        )
        state.activeAccountId = account.id
        state.selection = .chat(selected.id)

        #expect(state.selectedChat?.title == "Original group")
        #expect(state.selectedChat?.isNoLongerMember == false)

        let invalidated = ObservationInvalidationFlag()
        withObservationTracking {
            _ = state.selectedChat?.title
            _ = state.selectedChat?.isNoLongerMember
        } onChange: {
            invalidated.markInvalidated()
        }

        state.upsertChat(
            ChatItem(
                id: selected.id,
                title: "Renamed group",
                subtitle: selected.subtitle,
                preview: "after",
                updatedAt: selected.updatedAt,
                avatarSeed: "renamed-avatar",
                pictureURL: selected.pictureURL,
                unreadCount: selected.unreadCount,
                unreadMentionCount: selected.unreadMentionCount,
                isDirect: selected.isDirect,
                pendingConfirmation: selected.pendingConfirmation,
                selfMembership: .removed
            ),
            forAccountId: account.id
        )

        #expect(invalidated.value)
        #expect(state.selectedChat?.title == "Renamed group")
        #expect(state.selectedChat?.avatarSeed == "renamed-avatar")
        #expect(state.selectedChat?.isNoLongerMember == true)
    }

    @MainActor
    @Test func workspaceChatIndexesPerformanceGuard() async throws {
        let account = AccountItem.samples[0]
        let chats = performanceChatItems(count: 5_000)
        let state = WorkspaceState(
            accounts: [account],
            chatsByAccount: [account.id: chats],
            clientFactory: { FakeMarmotRuntime(accounts: []) }
        )
        state.activeAccountId = account.id
        state.selection = .chat("perf-chat-4999")

        #expect(state.selectedChat?.id == "perf-chat-4999")
        #expect(state.chatIndex(accountId: account.id, chatId: "perf-chat-4999") == 4_999)

        let selectedLookupMilliseconds = measuredMilliseconds {
            for _ in 0..<50_000 {
                _ = state.selectedChat?.id
            }
        }

        let indexedUpsertMilliseconds = measuredMilliseconds {
            for offset in 0..<1_000 {
                let id = "perf-chat-\((offset * 37) % chats.count)"
                guard let current = state.chatItem(accountId: account.id, chatId: id) else {
                    Issue.record("Missing chat \(id)")
                    return
                }
                state.upsertChat(
                    ChatItem(
                        id: current.id,
                        title: current.title,
                        subtitle: current.subtitle,
                        preview: "updated preview \(offset)",
                        updatedAt: current.updatedAt,
                        avatarSeed: current.avatarSeed,
                        pictureURL: current.pictureURL,
                        unreadCount: current.unreadCount,
                        unreadMentionCount: current.unreadMentionCount,
                        isDirect: current.isDirect,
                        pendingConfirmation: current.pendingConfirmation
                    ),
                    forAccountId: account.id
                )
            }
        }

        print(
            "PERF chat_selected_lookup_ms=\(formatMilliseconds(selectedLookupMilliseconds)) lookups=50000 chats=5000"
        )
        print("PERF chat_indexed_upsert_ms=\(formatMilliseconds(indexedUpsertMilliseconds)) updates=1000 chats=5000")

        #expect(selectedLookupMilliseconds < 60 * performanceSlack)
        #expect(indexedUpsertMilliseconds < 500 * performanceSlack)
        #expect(state.selectedChat?.id == "perf-chat-4999")
    }

    @Test func readStateChatRowsPreserveResolvedMetadataWhenSkippingEnrichment() {
        let current = ChatItem(
            id: "direct-group",
            title: "Alice Actual",
            subtitle: "Direct message",
            preview: "old preview",
            updatedAt: Date(timeIntervalSince1970: 100),
            avatarSeed: "alice-id",
            pictureURL: "https://example.com/alice.png",
            unreadCount: 4,
            isDirect: true,
            pendingConfirmation: false
        )
        let readState = ChatItem(
            id: "direct-group",
            title: "direct-group",
            subtitle: "Group message",
            preview: "new read marker preview",
            updatedAt: Date(timeIntervalSince1970: 200),
            avatarSeed: "direct-group",
            pictureURL: nil,
            unreadCount: 0,
            isDirect: false,
            pendingConfirmation: true,
            selfMembership: .removed
        )

        let merged = ChatListOrdering.preservingResolvedMetadata(in: readState, from: current)

        #expect(merged.title == "Alice Actual")
        #expect(merged.subtitle == "Direct message")
        #expect(merged.avatarSeed == "alice-id")
        #expect(merged.pictureURL == "https://example.com/alice.png")
        #expect(merged.isDirect)
        #expect(merged.preview == "new read marker preview")
        #expect(merged.updatedAt == Date(timeIntervalSince1970: 200))
        #expect(merged.unreadCount == 0)
        #expect(merged.pendingConfirmation)
        // Membership state rides the incoming row, like pendingConfirmation — it
        // is not part of the enrichment-resolved metadata being preserved.
        #expect(merged.selfMembership == .removed)
    }

    @MainActor
    @Test func readMarkerChatRowPreservesResolvedDirectMetadataWhenSkippingEnrichment() async throws {
        let account = AccountSummaryFfi(
            label: "Desktop Account",
            accountIdHex: "abcdef1234567890abcdef1234567890abcdef1234567890abcdef1234567890",
            localSigning: true,
            externalSigning: false,
            signedOut: false,
            running: true,
            unlinked: false
        )
        let aliceId = "alice1234567890alice1234567890alice1234567890alice1234567890"
        let runtime = FakeMarmotRuntime(accounts: [account])
        runtime.installDirectGroup(
            directGroup(),
            selfAccountIdHex: account.accountIdHex,
            otherAccountIdHex: aliceId,
            otherDisplayName: "Alice Cached",
            otherProfile: UserProfileMetadataFfi(
                name: "alice",
                displayName: "Alice Actual",
                about: nil,
                picture: "https://example.com/alice.png",
                nip05: nil,
                lud16: nil
            )
        )
        runtime.installMessages(
            [
                appMessage(
                    id: "latest",
                    groupIdHex: "direct-group",
                    sender: aliceId,
                    plaintext: "Latest message",
                    kind: 9,
                    recordedAt: 1_700_000_010
                )
            ], groupIdHex: "direct-group")
        let isActive = MutableFlag(false)
        let state = WorkspaceState(
            appActivityProvider: { isActive.value },
            conversationWindowVisibilityProvider: { true },
            clientFactory: { runtime }
        )

        await state.bootstrap()
        let activeAccount = try #require(state.activeAccount)
        await state.applyTimelineWindow(
            TimelinePageFfi(
                messages: [
                    timelineMessage(
                        id: "latest",
                        groupIdHex: "direct-group",
                        sender: aliceId,
                        plaintext: "Latest message",
                        recordedAt: 1_700_000_010
                    )
                ],
                hasMoreBefore: false,
                hasMoreAfter: false
            ),
            groupIdHex: "direct-group",
            account: activeAccount,
            client: runtime
        )
        let didResolveDirectMetadata = await waitFor(attempts: 300) {
            state.activeChats.first?.title == "Alice Actual"
                && state.activeChats.first?.pictureURL == "https://example.com/alice.png"
                && state.activeChats.first?.isDirect == true
        }
        #expect(didResolveDirectMetadata)
        #expect(runtime.markedReadMessageIds.isEmpty)

        isActive.value = true
        await state.handleConversationVisibilityChange()

        #expect(runtime.markedReadMessageIds == ["latest"])
        #expect(state.activeChats.first?.title == "Alice Actual")
        #expect(state.activeChats.first?.subtitle == "Direct message")
        #expect(state.activeChats.first?.avatarSeed == aliceId)
        #expect(state.activeChats.first?.pictureURL == "https://example.com/alice.png")
        #expect(state.activeChats.first?.isDirect == true)
        #expect(state.activeChats.first?.preview == "\(isolated("Alice Actual")): Latest message")
    }

    @MainActor
    @Test func repeatedReadMarkerRowsWithMissingMetadataDoNotRepeatGroupDetailsLookups() async throws {
        let account = AccountSummaryFfi(
            label: "Desktop Account",
            accountIdHex: "abcdef1234567890abcdef1234567890abcdef1234567890abcdef1234567890",
            localSigning: true,
            externalSigning: false,
            signedOut: false,
            running: true,
            unlinked: false
        )
        let aliceId = "alice1234567890alice1234567890alice1234567890alice1234567890"
        let runtime = FakeMarmotRuntime(accounts: [account])
        runtime.installDirectGroup(
            directGroup(),
            selfAccountIdHex: account.accountIdHex,
            otherAccountIdHex: aliceId,
            otherDisplayName: "Alice Cached",
            otherProfile: UserProfileMetadataFfi(
                name: "alice",
                displayName: "Alice Actual",
                about: nil,
                picture: "https://example.com/alice.png",
                nip05: nil,
                lud16: nil
            )
        )
        runtime.groupDetailsFailureGroupIds.insert("direct-group")
        let state = WorkspaceState(
            appActivityProvider: { true },
            conversationWindowVisibilityProvider: { true },
            clientFactory: { runtime }
        )

        await state.bootstrap()
        let activeAccount = try #require(state.activeAccount)
        let records = [
            timelineMessage(
                id: "m1",
                groupIdHex: "direct-group",
                sender: account.accountIdHex,
                plaintext: "first",
                recordedAt: 1_700_000_010
            ),
            timelineMessage(
                id: "m2",
                groupIdHex: "direct-group",
                sender: account.accountIdHex,
                plaintext: "second",
                recordedAt: 1_700_000_020
            ),
            timelineMessage(
                id: "m3",
                groupIdHex: "direct-group",
                sender: account.accountIdHex,
                plaintext: "third",
                recordedAt: 1_700_000_030
            ),
        ]
        for index in 1...records.count {
            await state.applyTimelineWindow(
                TimelinePageFfi(
                    messages: Array(records.prefix(index)),
                    hasMoreBefore: false,
                    hasMoreAfter: false
                ),
                groupIdHex: "direct-group",
                account: activeAccount,
                client: runtime
            )
        }

        #expect(runtime.markedReadMessageIds == ["m1", "m2", "m3"])
        #expect((runtime.groupDetailsCallCounts["direct-group"] ?? 0) <= 2)
    }

    // MARK: - Workspace generation counters (issue #182)

    @MainActor
    @Test func workspaceStaleResultGenerationCountersWrapAndRetainOwnership() {
        let state = WorkspaceState(clientFactory: { FakeMarmotRuntime(accounts: []) })
        state.newChatQuery = "alice@example.com"

        state.seedStaleResultGenerationsForTesting(UInt64.max)
        let wrappedGenerations = state.bumpStaleResultGenerationsForTesting()

        #expect(wrappedGenerations.newChatLookup == 0)
        #expect(wrappedGenerations.groupDetailsLoad == 0)

        let currentOwnership = state.ownsStaleResultGenerationsForTesting(
            generation: 0
        )
        #expect(currentOwnership.newChatLookup)
        #expect(currentOwnership.groupDetailsLoad)

        let staleOwnership = state.ownsStaleResultGenerationsForTesting(
            generation: UInt64.max
        )
        #expect(!staleOwnership.newChatLookup)
        #expect(!staleOwnership.groupDetailsLoad)

        state.newChatQuery = "bob@example.com"
        let editedQueryOwnership = state.ownsStaleResultGenerationsForTesting(
            generation: 0
        )
        #expect(editedQueryOwnership.newChatLookup)
    }

    // MARK: - ChatListRowEnrichmentTracker (issue #40 ownership invariants)

    @Test func enrichmentTrackerStaleTaskAfterReloadDoesNotDropNewerTask() {
        // Regression for the adversarial review on PR #62: a per-group generation counter that
        // reset on `cancelAll()` (reload / account switch) reused token `1`, so an old canceled
        // task finishing afterwards matched the *new* task's reused token and dropped its slot.
        // Tokens are now process-monotonic and never reused, so this must not happen.
        var tracker = ChatListRowEnrichmentTracker()
        let group = "direct-group"

        // 1. Incremental update starts task A for the group.
        let tokenA = tracker.beginTask(forGroup: group)
        tracker.register(task: Task {}, forGroup: group, token: tokenA)
        #expect(tracker.currentToken(forGroup: group) == tokenA)

        // 2. A full snapshot / reload (or listener stop) cancels everything and clears state.
        tracker.cancelAll()
        #expect(tracker.trackedTaskCount == 0)
        #expect(tracker.currentToken(forGroup: group) == nil)

        // 3. A later incremental update starts task B for the same group. Its token must differ
        //    from A's — the sequence is not reset by `cancelAll()`.
        let tokenB = tracker.beginTask(forGroup: group)
        tracker.register(task: Task {}, forGroup: group, token: tokenB)
        #expect(tokenB != tokenA)
        #expect(tracker.currentToken(forGroup: group) == tokenB)

        // 4. The old canceled task A finally unwinds and runs its cleanup with its stale token.
        //    It must be a no-op: B still owns the slot.
        tracker.finishTask(forGroup: group, token: tokenA)
        #expect(tracker.currentToken(forGroup: group) == tokenB)
        #expect(tracker.trackedTaskCount == 1)

        // 5. When B itself finishes with its own token, the slot is released cleanly.
        tracker.finishTask(forGroup: group, token: tokenB)
        #expect(tracker.currentToken(forGroup: group) == nil)
        #expect(tracker.trackedTaskCount == 0)
    }

    @Test func enrichmentTrackerNewerUpdateSupersedesInFlightTask() {
        // A newer row update for the same group supersedes (coalesces) the in-flight one: the
        // older task's later cleanup must not drop the newer task's slot.
        var tracker = ChatListRowEnrichmentTracker()
        let group = "g"

        let first = tracker.beginTask(forGroup: group)
        tracker.register(task: Task {}, forGroup: group, token: first)
        let second = tracker.beginTask(forGroup: group)
        tracker.register(task: Task {}, forGroup: group, token: second)
        #expect(second != first)
        #expect(tracker.currentToken(forGroup: group) == second)

        // Stale older task cleanup is ignored; the newer task keeps the slot.
        tracker.finishTask(forGroup: group, token: first)
        #expect(tracker.currentToken(forGroup: group) == second)
        #expect(tracker.trackedTaskCount == 1)
    }

    @Test func enrichmentTrackerLateRegistrationForStaleTokenIsRejected() {
        // If a task's `register` lands after a newer `beginTask` for the same group (interleaving
        // on the main actor), the stale registration must not clobber the newer owner.
        var tracker = ChatListRowEnrichmentTracker()
        let group = "g"

        let stale = tracker.beginTask(forGroup: group)
        let current = tracker.beginTask(forGroup: group)
        // Late registration for the stale token is dropped.
        tracker.register(task: Task {}, forGroup: group, token: stale)
        tracker.register(task: Task {}, forGroup: group, token: current)
        #expect(tracker.currentToken(forGroup: group) == current)
        #expect(tracker.trackedTaskCount == 1)
    }

    @MainActor
    @Test func sidebarArchiveMovesChatToArchivedSection() async throws {
        let account = desktopAccount()
        let runtime = FakeMarmotRuntime(accounts: [account])
        runtime.installGroups([messageGroup(), directGroup()])
        let state = WorkspaceState(clientFactory: { runtime })

        await state.bootstrap()
        let chat = try #require(state.activeChats.first { $0.id == "group" })
        let accountId = try #require(state.activeAccountId)
        await state.setChatPinned(chat, pinned: true)
        #expect(state.activeChats.first?.id == chat.id)

        await state.setChatArchived(chat, archived: true)

        #expect(runtime.archivedGroup == ArchivedGroup(groupIdHex: "group", archived: true))
        #expect(state.activeChats.map(\.id) == ["direct-group"])
        #expect(state.archivedChats.count == 1)
        #expect(state.archivedChats.first?.id == chat.id)
        #expect(state.archivedChats.first?.subtitle == L10n.string("Archived"))
        // MarmotKit drops the pin of an archived chat (`unpin_chat_when_archived`), so the
        // archive round-trip does not keep it, unlike the host-only pins it replaced.
        #expect(!state.isChatPinned(accountId: accountId, groupIdHex: chat.id))
        #expect(runtime.pinnedGroupIdsByAccountRef.values.flatMap { $0 }.isEmpty)

        let archivedChat = try #require(state.archivedChats.first)
        await state.setChatArchived(archivedChat, archived: false)

        #expect(runtime.archivedGroup == ArchivedGroup(groupIdHex: "group", archived: false))
        #expect(state.archivedChats.isEmpty)
        #expect(state.activeChats.count == 2)
        #expect(!state.isChatPinned(chat))
        #expect(state.activeChats.map(\.id) == ChatListOrdering.sorted(state.activeChats).map(\.id))
    }

    @MainActor
    @Test func anArchivedChatCannotBePinned() async throws {
        let account = desktopAccount()
        let runtime = FakeMarmotRuntime(accounts: [account])
        runtime.installGroups([messageGroup(), directGroup()])
        let state = WorkspaceState(clientFactory: { runtime })
        await state.bootstrap()
        let chat = try #require(state.activeChats.first { $0.id == "group" })
        await state.setChatArchived(chat, archived: true)
        let archivedChat = try #require(state.archivedChats.first)

        await state.setChatPinned(archivedChat, pinned: true)

        #expect(runtime.setChatPinnedCalls.map(\.groupIdHex) == ["group"])
        #expect(!state.isChatPinned(archivedChat))
        #expect(state.backgroundStatus != nil)
    }

    /// Archive from a chat's row or the Conversation menu has no page to put its failure on.
    @MainActor
    @Test func aRefusedArchiveFromAMenuIsSaidOnTheBanner() async throws {
        let runtime = FakeMarmotRuntime(accounts: [desktopAccount()])
        runtime.installGroup(messageGroup())
        runtime.setGroupArchivedError = FakeMarmotRuntimeError.unused
        let state = WorkspaceState(clientFactory: { runtime })
        await state.bootstrap()
        let chat = try #require(state.activeChats.first)

        await ChatMenuActions(workspace: state, chat: chat).setArchived(true)

        #expect(state.backgroundStatus == L10n.string("Couldn't archive chat"))
    }

    /// An account whose only chats are archived still has something to select, which keeps the empty
    /// detail pane on "No Chat Selected" instead of inviting a first conversation it has already had.
    @MainActor
    @Test(arguments: [true, false])
    func anAccountHasNoChatsOnlyWhenNotEvenAnArchivedOneIsLeft(hasArchivedChat: Bool) async {
        let account = desktopAccount()
        let runtime = FakeMarmotRuntime(accounts: [account])
        if hasArchivedChat {
            var archived = messageGroup()
            archived.archived = true
            runtime.installGroups([archived])
        }
        let model = ChatListViewModel(account: AccountItem(summary: account), runtime: runtime)
        #expect(!model.hasNoChats)

        model.start()
        defer { model.stop() }
        #expect(await waitFor { model.hasLoaded })
        #expect(model.hasNoChats == !hasArchivedChat)
    }

    @MainActor
    @Test func chatListFilterShowsArchivedChatsOnlyWhenSelected() async throws {
        let account = desktopAccount()
        let runtime = FakeMarmotRuntime(accounts: [account])
        runtime.installGroupDetails(groupDetailsFixture(selfAccountIdHex: account.accountIdHex))
        let state = WorkspaceState(clientFactory: { runtime })

        await state.bootstrap()
        guard let chat = state.activeChats.first else {
            Issue.record("Expected a group chat")
            return
        }

        #expect(state.chatListFilter == .active)
        #expect(state.activeChats.count == 1)
        #expect(state.archivedChats.isEmpty)

        await state.setChatArchived(chat, archived: true)

        #expect(state.activeChats.isEmpty)
        #expect(state.archivedChats.count == 1)

        state.chatListFilter = .archived
        #expect(state.archivedChats.count == 1)
        #expect(state.activeChats.isEmpty)

        state.chatListFilter = .active
        #expect(state.activeChats.isEmpty)
        #expect(state.archivedChats.count == 1)
    }

    @MainActor
    @Test func accountSwitchResetsSearchAndSelectsFirstChatForAccount() async throws {
        let state = WorkspaceState.preview()
        state.searchText = "relay"

        state.selectAccount(AccountItem.samples[1])

        #expect(state.searchText.isEmpty)
        #expect(state.activeAccountId == AccountItem.samples[1].id)
        #expect(state.selection == .chat("chat-nvk"))
    }

    // MARK: - Mentions in prepared previews

    @MainActor
    @Test func preparedMessagePreviewNamesItsCanonicalMentions() {
        let row = chatListRow(
            groupIdHex: "group-1",
            title: "Book club",
            preview: "ping @npub1alyce about the relay",
            sender: "bob",
            timelineAt: 10
        )
        let presented = Self.presentedChatRow(row)
        #expect(presented.previewMentionsAnyone)

        let named = ChatItem(
            presented: presented,
            activeAccountIdHex: "self",
            mentionNames: ["npub1alyce": "Alice"]
        )
        let unnamed = ChatItem(presented: presented, activeAccountIdHex: "self")

        #expect(named.preview.contains("ping @Alice about the relay"))
        #expect(!named.preview.contains("npub1"))
        #expect(named.previewAttribution?.body == "ping @Alice about the relay")
        // With nobody to name it, the reference keeps its wire form rather than vanishing.
        #expect(unnamed.preview.contains("@npub1alyce"))
    }

    @MainActor
    @Test func preparedDraftPreviewNamesItsCanonicalMentions() {
        let row = chatListRow(groupIdHex: "group-1", title: "Book club", preview: "", sender: "bob", timelineAt: 10)
        let presented = Self.presentedChatRow(
            row,
            preview: .draft(
                draft: ChatListDraftPreviewFfi(
                    text: "@npub1alyce can you check",
                    textTruncated: false,
                    attachmentCount: 0,
                    attachmentKind: nil
                ))
        )
        #expect(presented.previewMentionsAnyone)

        let chat = ChatItem(
            presented: presented,
            activeAccountIdHex: "self",
            mentionNames: ["npub1alyce": "Alice"]
        )

        #expect(chat.preview == "@Alice can you check")
    }

    @MainActor
    @Test func preparedRowsWarmTheRosterOnlyForPreviewsThatMentionSomeone() async throws {
        let summary = AccountSummaryFfi(
            label: "Desktop Account",
            accountIdHex: "abcdef1234567890abcdef1234567890abcdef1234567890abcdef1234567890",
            localSigning: true,
            externalSigning: false,
            signedOut: false,
            running: true,
            unlinked: false
        )
        let aliceId = "alice1234567890alice1234567890alice1234567890alice1234567890"
        let runtime = FakeMarmotRuntime(accounts: [summary])
        runtime.installDirectGroup(
            directGroup(),
            selfAccountIdHex: summary.accountIdHex,
            otherAccountIdHex: aliceId,
            otherDisplayName: "Alice",
            otherProfile: UserProfileMetadataFfi(
                name: "alice",
                displayName: "Alice",
                about: nil,
                picture: nil,
                nip05: nil,
                lud16: nil
            )
        )
        let account = AccountItem(
            id: summary.label,
            accountRef: summary.label,
            displayName: summary.label,
            accountIdHex: summary.accountIdHex
        )
        let state = WorkspaceState(accounts: [account], clientFactory: { runtime })
        state.activeAccountId = account.id
        state.client = runtime

        let mentioning = chatListRow(
            groupIdHex: "direct-group",
            title: "Alice",
            preview: "@npub1alyce see you there",
            sender: aliceId,
            timelineAt: 20
        )
        let plain = chatListRow(
            groupIdHex: "other-group",
            title: "Other",
            preview: "no mentions here",
            sender: aliceId,
            timelineAt: 10
        )
        await state.applyChatRows(
            [mentioning, plain],
            account: account,
            preparedRows: [
                mentioning.groupIdHex: Self.presentedChatRow(mentioning),
                plain.groupIdHex: Self.presentedChatRow(plain),
            ],
            preparedAvatarBytes: [:]
        )

        // Nothing but the warm-up can fill this cache here: the rows are prepared, so no
        // enrichment ran.
        let didWarm = await waitFor { state.groupMemberDetailsCache["direct-group"] != nil }
        #expect(didWarm)
        #expect(runtime.groupDetailsCallCounts["direct-group"] == 1)
        #expect(runtime.groupDetailsCallCounts["other-group"] == nil)

        let chat = ChatItem(
            presented: Self.presentedChatRow(mentioning),
            activeAccountIdHex: account.accountIdHex,
            mentionNames: state.cachedMentionNames(groupIdHex: "direct-group")
        )
        #expect(chat.preview.contains("@Alice see you there"))
        #expect(!chat.preview.contains("npub1"))
    }

    @MainActor
    @Test func mentionNamesMemoHitStillObservesTheRosterArriving() {
        let state = WorkspaceState.preview()
        // Prime the memo against a cold roster, so the next read is a memo hit.
        #expect(state.cachedMentionNames(groupIdHex: "group-1").isEmpty)

        let changed = OSAllocatedUnfairLock(initialState: false)
        withObservationTracking {
            _ = state.cachedMentionNames(groupIdHex: "group-1")
        } onChange: {
            changed.withLock { $0 = true }
        }
        state.storeGroupMembers(
            [
                GroupMemberDetailsFfi(
                    memberIdHex: "alice",
                    account: nil,
                    local: false,
                    isAdmin: false,
                    isSelf: false,
                    npub: "npub1alyce",
                    displayName: "Alice"
                )
            ],
            welcomerAccountIdHex: nil,
            for: "group-1"
        )

        #expect(changed.withLock { $0 })
        #expect(state.cachedMentionNames(groupIdHex: "group-1") == ["npub1alyce": "Alice"])
    }

    /// MDK presents a peer only while this account is a member, so a direct chat it left keeps
    /// `conversationKind == .direct` but comes back titled `.unnamedGroup` with no peer.
    private static func leftDirectChatRow(groupIdHex: String, peerIdHex: String) -> PresentedChatRowFfi {
        var row = chatListRow(
            groupIdHex: groupIdHex,
            title: groupIdHex,
            preview: "Bye",
            sender: peerIdHex,
            timelineAt: 1,
            selfMembership: .left
        )
        row.conversationKind = .direct
        var presented = presentedChatRow(row)
        presented.presentation = ConversationPresentationFfi(
            title: .unnamedGroup(memberCount: 2),
            avatar: .placeholder(stableSeed: "seed", source: .groupFallback),
            titleSource: .groupFallback,
            avatarSource: .groupFallback,
            peerId: nil,
            resolution: .cached
        )
        return presented
    }

    @MainActor
    @Test func aDirectChatThisAccountLeftIsTitledAfterItsRememberedPeer() throws {
        let alice = String(repeating: "a1", count: 32)
        let presented = Self.leftDirectChatRow(groupIdHex: "dm", peerIdHex: alice)
        let remembered = RememberedDirectPeer(
            accountIdHex: alice,
            displayName: "Alice",
            pictureURL: "https://example.com/alice.png"
        )
        let departed = try #require(ChatItem.departedDirectPeer(of: presented) { _ in remembered })

        let chat = ChatItem(presented: presented, activeAccountIdHex: "me", departedPeer: departed)
        #expect(chat.title == "Alice")
        #expect(chat.isDirect)
        #expect(chat.directPeerAccountIdHex == alice)
        #expect(chat.avatarSeed == alice)
        #expect(chat.pictureURL == "https://example.com/alice.png")

        let nicknamed = ChatItem(
            presented: presented,
            activeAccountIdHex: "me",
            nickname: "Ali",
            departedPeer: departed
        )
        #expect(nicknamed.title == "Ali")
        #expect(nicknamed.publishedTitle == "Alice")

        // With nothing remembered the row keeps MDK's placeholder rather than inventing a name.
        let unknown = ChatItem(presented: presented, activeAccountIdHex: "me")
        #expect(unknown.title == L10n.string("Unnamed group"))
    }

    /// The sidebar's Leave and Delete questions are built from these rows. A list may show the
    /// placeholder of a chat nobody named, but quoted in a question it reads as a name:
    /// `Leave “Unnamed group”?`.
    @MainActor
    @Test func aQuestionAboutAChatNeverQuotesItsPlaceholder() {
        let alice = String(repeating: "a1", count: 32)
        let left = Self.leftDirectChatRow(groupIdHex: String(repeating: "c3", count: 32), peerIdHex: alice)

        var group = left
        group.row.conversationKind = .group
        group.presentation.title = .unnamedGroup(memberCount: 3)
        let unnamed = ChatItem(presented: group, activeAccountIdHex: "me")
        #expect(unnamed.title == L10n.string("Unnamed group"))
        #expect(unnamed.confirmationSubject == .unnamedGroup)

        // MarmotKit could not read who is in it. Its raw id is no title either.
        group.presentation.title = .unavailableConversation
        let unavailable = ChatItem(presented: group, activeAccountIdHex: "me")
        #expect(unavailable.title == L10n.string("Conversation unavailable"))
        #expect(unavailable.confirmationSubject == .unnamedGroup)

        // The person in a direct chat is remembered, but nobody knows what they are called.
        let nameless = RememberedDirectPeer(accountIdHex: alice, displayName: nil, pictureURL: nil)
        let direct = ChatItem(presented: left, activeAccountIdHex: "me", departedPeer: nameless)
        #expect(direct.title == DisplayText.short(alice))
        #expect(direct.confirmationSubject == .unnamedChat)

        // A nickname is a name, for as long as it is set.
        let nicknamed = direct.applyingNickname("Ali")
        #expect(nicknamed.confirmationSubject == .directChat(peerName: "Ali"))
        #expect(nicknamed.applyingNickname(nil).confirmationSubject == .unnamedChat)
    }

    /// Add to Group lists groups by name, so one that has none is left out.
    @MainActor
    @Test func addToGroupLeavesOutGroupsNobodyNamed() {
        var unnamed = Self.leftDirectChatRow(groupIdHex: "unnamed", peerIdHex: String(repeating: "a1", count: 32))
        unnamed.row.conversationKind = .group
        unnamed.row.selfMembership = .member
        unnamed.presentation.title = .unnamedGroup(memberCount: 3)
        var named = unnamed
        named.row.groupIdHex = "named"
        named.row.groupName = "Book club"
        named.presentation.title = .literal(text: "Book club")

        let chats = [unnamed, named].map { ChatItem(presented: $0, activeAccountIdHex: "me") }

        #expect(AddToGroup.candidates(from: chats).map(\.title) == ["Book club"])
    }

    /// Nobody else is in it and nobody is remembered, so a pass looks for whoever it was with, and
    /// finds someone who published no name. Your nickname for them titles the chat. Without one it
    /// keeps its placeholder, where the pass used to leave the chat's raw id.
    @MainActor
    @Test(arguments: [nil, "Ali"])
    func aChatWithSomeoneNamelessWhoLeftIsUnderTheirNicknameOrItsPlaceholder(_ nickname: String?) async throws {
        let account = desktopAccount()
        let accountItem = AccountItem(summary: account)
        let runtime = FakeMarmotRuntime(accounts: [account])
        runtime.installGroupDetails(
            GroupDetailsFfi(
                group: directGroup(),
                members: [soleRemainingSelfMember(accountIdHex: account.accountIdHex)]
            )
        )
        let state = WorkspaceState(accounts: [accountItem], clientFactory: { runtime })
        state.activeAccountId = accountItem.id
        state.client = runtime
        let alice = String(repeating: "a1", count: 32)
        runtime.accountIdsMissingProfiles.insert(alice)
        state.setContactNickname(nickname, forContactAccountIdHex: alice)
        let alone = Self.peerLeftDirectChatRow(groupIdHex: "direct-group", peerIdHex: alice)

        await state.applyPresentedChatListSnapshot(
            PresentedChatListSnapshotFfi(
                rows: [alone],
                presentationVersion: PresentationVersionFfi(
                    accountStoreEpoch: Data(repeating: 1, count: 16), revision: 1)
            ),
            account: accountItem
        )
        let pass = try #require(state.chatListRowEnrichment.task(forGroup: "direct-group"))
        await pass.value

        let title = state.chatItem(accountId: accountItem.id, chatId: "direct-group")?.title
        #expect(title == nickname ?? L10n.string("Unnamed group"))

        state.setContactNickname(nil, forContactAccountIdHex: alice)
        let cleared = state.chatItem(accountId: accountItem.id, chatId: "direct-group")?.title
        #expect(cleared == L10n.string("Unnamed group"))
    }

    /// A pass over several chats looks their people up one after the other and lands once. What you
    /// call someone by then counts, not what you called them when the pass came past their chat.
    @MainActor
    @Test(arguments: [nil, "Ali"])
    func aNicknameChangedDuringAPassSurvivesIt(_ nickname: String?) async throws {
        let account = desktopAccount()
        let accountItem = AccountItem(summary: account)
        let alice = String(repeating: "a1", count: 32)
        let bob = String(repeating: "b2", count: 32)
        let runtime = FakeMarmotRuntime(accounts: [account])
        runtime.accountIdsMissingProfiles = [alice, bob]
        let state = WorkspaceState(accounts: [accountItem], clientFactory: { runtime })
        state.activeAccountId = accountItem.id
        state.client = runtime
        let rows = [("with-alice", alice), ("with-bob", bob)].map { groupIdHex, peer in
            var group = directGroup()
            group.groupIdHex = groupIdHex
            runtime.installGroupDetails(
                GroupDetailsFfi(
                    group: group,
                    members: [soleRemainingSelfMember(accountIdHex: account.accountIdHex), Self.otherMember(peer)]
                )
            )
            return Self.leftDirectChatRow(groupIdHex: groupIdHex, peerIdHex: peer).row
        }
        state.setChats(rows.map { state.baseChatItem(from: $0, account: accountItem) }, forAccountId: accountItem.id)
        await state.enrichChatRows(rows, account: accountItem)
        let ownTitle = try #require(state.chatItem(accountId: accountItem.id, chatId: "with-alice")?.title)
        state.setContactNickname(nickname == nil ? "Ali" : nil, forContactAccountIdHex: alice)

        // The second pass has been past Alice's chat once it waits for who is in Bob's.
        state.invalidateGroupMembers(for: "with-bob")
        runtime.groupDetailsGateEnabled = true
        let pass = Task { await state.enrichChatRows(rows, account: accountItem) }
        await runtime.groupDetailsGate.waitUntilReached()
        state.setContactNickname(nickname, forContactAccountIdHex: alice)
        runtime.releaseGroupDetailsGate()
        await pass.value

        let title = state.chatItem(accountId: accountItem.id, chatId: "with-alice")?.title
        #expect(title == nickname ?? ownTitle)
    }

    @MainActor
    @Test func aRememberedPeerNeverTitlesAnUnnamedGroupOrARowMDKAlreadyNames() {
        let alice = String(repeating: "a1", count: 32)
        let remembered = RememberedDirectPeer(accountIdHex: alice, displayName: "Alice", pictureURL: nil)

        // Three people and no name: a group, which one remembered person would mislabel. The row
        // alone cannot tell it from a direct chat the peer left, so without a roster showing
        // nobody else left it takes no peer — neither unread nor with others still in it.
        var group = Self.leftDirectChatRow(groupIdHex: "group", peerIdHex: alice)
        group.row.conversationKind = .group
        group.row.selfMembership = .member
        group.presentation.title = .unnamedGroup(memberCount: 3)
        #expect(ChatItem.departedDirectPeer(of: group) { _ in remembered } == nil)
        let others = [
            soleRemainingSelfMember(accountIdHex: "me"),
            Self.otherMember(String(repeating: "b2", count: 32)),
            Self.otherMember(String(repeating: "c3", count: 32)),
        ]
        #expect(
            ChatItem.departedDirectPeer(of: group, remembered: { _ in remembered }, cachedRoster: { _ in others })
                == nil
        )

        // A named two-person conversation is a group by name, even handed a remembered peer.
        var named = Self.leftDirectChatRow(groupIdHex: "named", peerIdHex: alice)
        named.row.groupName = "Book club"
        #expect(ChatItem.departedDirectPeer(of: named) { _ in remembered } == nil)
        let namedChat = ChatItem(presented: named, activeAccountIdHex: "me", departedPeer: remembered)
        #expect(namedChat.directPeerAccountIdHex == nil)

        // A live direct chat MDK already names keeps MDK's title.
        var live = Self.leftDirectChatRow(groupIdHex: "live", peerIdHex: alice)
        live.presentation.title = .literal(text: "Alice Now")
        live.presentation.peerId = alice
        #expect(ChatItem.departedDirectPeer(of: live) { _ in remembered } == nil)
    }

    /// MDK hands a named two-member conversation its other member's id as `peerId`, but a name
    /// makes it a group: a blocked member must not turn it into "You blocked this user". An
    /// unnamed direct chat with the same blocked peer keeps the notice.
    @MainActor
    @Test func aNamedTwoMemberGroupIsNotABlockedDirectChat() async throws {
        let blocked = String(repeating: "b7", count: 32)
        let runtime = FakeMarmotRuntime(accounts: [])
        runtime.blockedUsers = [BlockedUserFfi(publicKey: blocked, isPrivate: true, createdAtMs: 1)]
        let blockedUsers = BlockedUsersViewModel(accountRef: "account", runtime: runtime)

        var namedRow = chatListRow(
            groupIdHex: "named", title: "Book club", preview: "See you Thursday", sender: blocked, timelineAt: 2)
        namedRow.groupName = "Book club"
        namedRow.conversationKind = .group
        var named = Self.presentedChatRow(namedRow)
        named.presentation.peerId = blocked

        var directRow = chatListRow(
            groupIdHex: "direct", title: "Peer", preview: "hidden", sender: blocked, timelineAt: 1)
        directRow.conversationKind = .direct
        var direct = Self.presentedChatRow(directRow)
        direct.presentation.peerId = blocked

        runtime.presentedChatListSnapshot = PresentedChatListSnapshotFfi(
            rows: [named, direct],
            presentationVersion: PresentationVersionFfi(
                accountStoreEpoch: Data(repeating: 1, count: 16),
                revision: 1
            )
        )
        let model = ChatListViewModel(
            account: AccountItem.samples[0],
            runtime: runtime,
            blockedUsersModel: blockedUsers
        )
        defer {
            blockedUsers.stop()
            model.stop()
        }

        blockedUsers.start()
        model.start()
        for _ in 0..<100 where !blockedUsers.isLoaded || model.presentedRows.count < 2 {
            await Task.yield()
        }
        try #require(blockedUsers.isLoaded)

        let chats = model.chats(view: .chats, nicknames: .none)
        let english = Locale(identifier: "en")
        let namedChat = try #require(chats.first { $0.id == "named" })
        #expect(namedChat.directPeerAccountIdHex == nil)
        #expect(namedChat.isBlockedDirectPeer == false)
        #expect(namedChat.preview == "See you Thursday")
        #expect(namedChat.previewNotice(locale: english) == nil)

        let directChat = try #require(chats.first { $0.id == "direct" })
        #expect(directChat.directPeerAccountIdHex == blocked)
        #expect(directChat.isBlockedDirectPeer)
        #expect(directChat.previewNotice(locale: english) == "You blocked this user")
    }

    /// The reported bug: the open chat's header named the peer (enrichment reads the roster MDK
    /// kept) while the sidebar row — built from MDK's prepared presentation — said "Unnamed group".
    @MainActor
    @Test func leavingADirectChatKeepsItsPeerAsTheChatListTitle() async throws {
        let account = desktopAccount()
        let accountItem = AccountItem(summary: account)
        let alice = String(repeating: "a1", count: 32)
        let state = WorkspaceState(accounts: [accountItem], clientFactory: { FakeMarmotRuntime(accounts: [account]) })
        state.activeAccountId = accountItem.id

        var liveRow = chatListRow(groupIdHex: "dm", title: "dm", preview: "Hi", sender: alice, timelineAt: 1)
        liveRow.conversationKind = .direct
        var live = Self.presentedChatRow(liveRow)
        live.presentation = ConversationPresentationFfi(
            title: .literal(text: "Alice"),
            avatar: .remoteImage(url: "https://example.com/alice.png", cacheKey: "k"),
            titleSource: .peerProfile,
            avatarSource: .peerProfile,
            peerId: alice,
            resolution: .cached
        )
        let version = PresentationVersionFfi(accountStoreEpoch: Data(repeating: 1, count: 16), revision: 1)
        await state.applyPresentedChatListSnapshot(
            PresentedChatListSnapshotFfi(rows: [live], presentationVersion: version),
            account: accountItem
        )
        let recorded = state.rememberedDirectPeer(groupIdHex: "dm", accountId: accountItem.id)
        #expect(recorded?.accountIdHex == alice)
        #expect(recorded?.displayName == "Alice")

        let left = Self.leftDirectChatRow(groupIdHex: "dm", peerIdHex: alice)
        await state.applyPresentedChatListSnapshot(
            PresentedChatListSnapshotFfi(rows: [left], presentationVersion: version),
            account: accountItem
        )
        #expect(state.chatItem(accountId: accountItem.id, chatId: "dm")?.title == "Alice")

        // The sidebar draws the same row through the chat-list model, with the shell's lookup.
        let model = ChatListViewModel(account: accountItem, runtime: FakeMarmotRuntime(accounts: [account]))
        #expect(model.chatItems(for: [left], nicknames: .none).first?.title == L10n.string("Unnamed group"))
        model.rememberedDirectPeer = { state.rememberedDirectPeer(groupIdHex: $0, accountId: accountItem.id) }
        let row = try #require(model.chatItems(for: [left], nicknames: .none).first)
        #expect(row.title == "Alice")
        #expect(row.directPeerAccountIdHex == alice)
    }

    /// The row's `senderDisplayName` is the newest message's sender's. When that is this account,
    /// the peer comes from paging back, and the name must not be ours.
    @MainActor
    @Test func aPeerRecoveredByPagingBackIsNotNamedAfterOurOwnLastMessage() async throws {
        let account = desktopAccount()
        let accountItem = AccountItem(summary: account)
        let alice = String(repeating: "a1", count: 32)
        let runtime = FakeMarmotRuntime(accounts: [account])
        runtime.accountIdsMissingProfiles.insert(alice)
        runtime.installMessages(
            [
                appMessage(
                    id: "from-alice",
                    groupIdHex: "dm",
                    sender: alice,
                    plaintext: "Hi",
                    kind: 9,
                    recordedAt: 1_700_000_100
                ),
                appMessage(
                    id: "from-self",
                    direction: "sent",
                    groupIdHex: "dm",
                    sender: account.accountIdHex,
                    plaintext: "Bye",
                    kind: 9,
                    recordedAt: 1_700_000_200
                ),
            ],
            groupIdHex: "dm"
        )
        let state = WorkspaceState(accounts: [accountItem], clientFactory: { runtime })
        state.activeAccountId = accountItem.id
        var row = chatListRow(
            groupIdHex: "dm", title: "dm", preview: "Bye", sender: account.accountIdHex, timelineAt: 2)
        row.lastMessage?.senderDisplayName = "Desktop Me"

        let peer = await state.recoveredDirectPeerProfile(from: row, activeAccount: accountItem, client: runtime)

        #expect(peer?.accountIdHex == alice)
        #expect(peer?.displayName != "Desktop Me")
        #expect(state.rememberedDirectPeer(groupIdHex: "dm", accountId: accountItem.id)?.displayName == nil)
    }

    /// A transcript read that throws says nothing about who spoke, so it must leave the chat
    /// eligible for another attempt instead of marking it a note-to-self.
    @MainActor
    @Test func aFailedTranscriptReadDoesNotMarkTheChatUnrecoverable() async {
        let account = desktopAccount()
        let accountItem = AccountItem(summary: account)
        let runtime = FakeMarmotRuntime(accounts: [account])
        runtime.timelineMessagesHandler = { _ in throw FakeMarmotRuntimeError.unused }
        let state = WorkspaceState(accounts: [accountItem], clientFactory: { runtime })
        state.activeAccountId = accountItem.id
        let row = chatListRow(
            groupIdHex: "dm", title: "dm", preview: "Bye", sender: account.accountIdHex, timelineAt: 2)

        let failed = await state.recoveredDirectPeerProfile(from: row, activeAccount: accountItem, client: runtime)
        #expect(failed == nil)
        #expect(!state.unrecoverableDirectPeerGroupIds.contains("dm"))

        // The same chat read successfully with nobody else in it is the note-to-self case.
        runtime.timelineMessagesHandler = nil
        let empty = await state.recoveredDirectPeerProfile(from: row, activeAccount: accountItem, client: runtime)
        #expect(empty == nil)
        #expect(state.unrecoverableDirectPeerGroupIds.contains("dm"))
    }

    /// The snapshot records the peer from their profile; roster enrichment that cannot resolve that
    /// profile must not overwrite it with the roster's name and no picture, or the two flap.
    @MainActor
    @Test func rosterEnrichmentWithoutAProfileKeepsThePeerTheSnapshotRecorded() async {
        let account = desktopAccount()
        let accountItem = AccountItem(summary: account)
        let alice = String(repeating: "a1", count: 32)
        let runtime = FakeMarmotRuntime(accounts: [account])
        runtime.accountIdsMissingProfiles.insert(alice)
        let state = WorkspaceState(accounts: [accountItem], clientFactory: { runtime })
        state.activeAccountId = accountItem.id
        let fromProfile = RememberedDirectPeer(
            accountIdHex: alice,
            displayName: "Alice Profile",
            pictureURL: "https://example.com/alice.png"
        )
        state.rememberDirectPeer(fromProfile, groupIdHex: "dm", accountId: accountItem.id)
        let members = [
            soleRemainingSelfMember(accountIdHex: account.accountIdHex),
            GroupMemberDetailsFfi(
                memberIdHex: alice,
                account: "",
                local: false,
                isAdmin: false,
                isSelf: false,
                npub: "npub1alice",
                displayName: "alice-roster"
            ),
        ]

        let peer = await state.directPeerProfile(
            from: members,
            groupIdHex: "dm",
            activeAccount: accountItem,
            client: runtime
        )

        #expect(peer?.accountIdHex == alice)
        #expect(state.rememberedDirectPeer(groupIdHex: "dm", accountId: accountItem.id) == fromProfile)
    }

    /// A peer with no profile name is titled by MDK's fallback. Recording it is what keeps a left
    /// chat with them from falling back to truncated hex — but it must never displace a real name.
    @MainActor
    @Test func mdksFallbackTitleIsRecordedOnlyWhenNothingBetterIsKnown() throws {
        let alice = String(repeating: "a1", count: 32)
        var row = chatListRow(groupIdHex: "dm", title: "dm", preview: "Hi", sender: alice, timelineAt: 1)
        row.conversationKind = .direct
        func presented(title: String, source: PresentationSourceFfi) -> PresentedChatRowFfi {
            var presented = Self.presentedChatRow(row)
            presented.presentation = ConversationPresentationFfi(
                title: .literal(text: title),
                avatar: .placeholder(stableSeed: "seed", source: .peerFallback),
                titleSource: source,
                avatarSource: .peerFallback,
                peerId: alice,
                resolution: .cached
            )
            return presented
        }

        let fallback = try #require(
            RememberedDirectPeer(presented: presented(title: "Quiet Marmot", source: .peerFallback), recorded: nil)
        )
        #expect(fallback.displayName == "Quiet Marmot")

        let named = try #require(
            RememberedDirectPeer(presented: presented(title: "Alice", source: .peerProfile), recorded: fallback)
        )
        #expect(named.displayName == "Alice")

        let kept = try #require(
            RememberedDirectPeer(presented: presented(title: "Quiet Marmot", source: .peerFallback), recorded: named)
        )
        #expect(kept.displayName == "Alice")

        // Once the account leaves, the recorded fallback names the row instead of the peer's hex.
        let left = Self.leftDirectChatRow(groupIdHex: "dm", peerIdHex: alice)
        let chat = ChatItem(presented: left, activeAccountIdHex: "me", departedPeer: fallback)
        #expect(chat.title == "Quiet Marmot")
    }

    /// A live direct chat presented with its peer's profile, as MDK sends it while this account
    /// is a member.
    private static func liveDirectChatRow(groupIdHex: String, peerIdHex: String, name: String) -> PresentedChatRowFfi {
        var row = chatListRow(
            groupIdHex: groupIdHex, title: groupIdHex, preview: "Hi", sender: peerIdHex, timelineAt: 1)
        row.conversationKind = .direct
        var presented = presentedChatRow(row)
        presented.presentation = ConversationPresentationFfi(
            title: .literal(text: name),
            avatar: .placeholder(stableSeed: "seed", source: .peerProfile),
            titleSource: .peerProfile,
            avatarSource: .peerFallback,
            peerId: peerIdHex,
            resolution: .cached
        )
        return presented
    }

    /// Every direct chat in a snapshot is recorded, but the record is one encrypted file per
    /// account: one write for the snapshot, and none when nothing changed.
    @MainActor
    @Test func aSnapshotRecordsEveryDirectPeerWithOneWrite() async {
        let account = desktopAccount()
        let accountItem = AccountItem(summary: account)
        let store = CountingDirectPeerMemoryStore()
        let state = WorkspaceState(
            accounts: [accountItem],
            directPeerMemoryStore: store,
            clientFactory: { FakeMarmotRuntime(accounts: [account]) }
        )
        state.activeAccountId = accountItem.id
        let rows = ["alice", "bob", "carol"].map { name in
            Self.liveDirectChatRow(
                groupIdHex: "dm-\(name)",
                peerIdHex: String(repeating: String(name.prefix(2)), count: 32),
                name: name.capitalized
            )
        }
        let snapshot = PresentedChatListSnapshotFfi(
            rows: rows,
            presentationVersion: PresentationVersionFfi(accountStoreEpoch: Data(repeating: 1, count: 16), revision: 1)
        )

        await state.applyPresentedChatListSnapshot(snapshot, account: accountItem)
        #expect(store.writeCount == 1)
        #expect(store.peersByAccount[accountItem.id]?.count == 3)
        #expect(state.rememberedDirectPeer(groupIdHex: "dm-bob", accountId: accountItem.id)?.displayName == "Bob")

        await state.applyPresentedChatListSnapshot(snapshot, account: accountItem)
        #expect(store.writeCount == 1)
    }

    /// A backfill whose roster read throws records nothing, so only a delay keeps every snapshot
    /// from re-running it; once the delay passes it is retried.
    @MainActor
    @Test func aFailedPeerBackfillWaitsOutItsDelayBeforeRetrying() async throws {
        let account = desktopAccount()
        let accountItem = AccountItem(summary: account)
        let alice = String(repeating: "a1", count: 32)
        let runtime = FakeMarmotRuntime(accounts: [account])
        runtime.groupDetailsFailureGroupIds.insert("dm")
        let clock = MutableClock(now: Date(timeIntervalSince1970: 1_700_000_000))
        let state = WorkspaceState(
            accounts: [accountItem],
            nowProvider: { clock.now },
            clientFactory: { runtime }
        )
        state.activeAccountId = accountItem.id
        state.client = runtime
        let snapshot = PresentedChatListSnapshotFfi(
            rows: [Self.leftDirectChatRow(groupIdHex: "dm", peerIdHex: alice)],
            presentationVersion: PresentationVersionFfi(accountStoreEpoch: Data(repeating: 1, count: 16), revision: 1)
        )
        func applyAndSettle() async {
            await state.applyPresentedChatListSnapshot(snapshot, account: accountItem)
            await state.chatListRowEnrichment.task(forGroup: "dm")?.value
        }

        await applyAndSettle()
        #expect(runtime.groupDetailsCallCounts["dm"] == 1)
        #expect(state.rememberedDirectPeer(groupIdHex: "dm", accountId: accountItem.id) == nil)

        await applyAndSettle()
        #expect(runtime.groupDetailsCallCounts["dm"] == 1)

        clock.now = clock.now.addingTimeInterval(ChatListRowEnrichmentTracker.backfillRetryDelay)
        await applyAndSettle()
        #expect(runtime.groupDetailsCallCounts["dm"] == 2)
    }

    /// A direct chat left before its peer was ever recorded: the backfill reads the roster MDK
    /// kept, records the peer, and the sidebar row — which reads that record through the shell's
    /// closure — is invalidated and re-renders named.
    @MainActor
    @Test func theBackfillRecordsALeftChatsPeerAndReRendersTheSidebarRow() async throws {
        let account = desktopAccount()
        let accountItem = AccountItem(summary: account)
        let aliceId = "alice1234567890alice1234567890alice1234567890alice1234567890"
        let runtime = FakeMarmotRuntime(accounts: [account])
        runtime.installDirectGroup(
            directGroup(),
            selfAccountIdHex: account.accountIdHex,
            otherAccountIdHex: aliceId,
            otherDisplayName: "Alice Cached",
            otherProfile: UserProfileMetadataFfi(
                name: "alice",
                displayName: "Alice Actual",
                about: nil,
                picture: nil,
                nip05: nil,
                lud16: nil
            )
        )
        let state = WorkspaceState(accounts: [accountItem], clientFactory: { runtime })
        state.activeAccountId = accountItem.id
        state.client = runtime
        let left = Self.leftDirectChatRow(groupIdHex: "direct-group", peerIdHex: aliceId)
        let model = ChatListViewModel(account: accountItem, runtime: FakeMarmotRuntime(accounts: [account]))
        model.rememberedDirectPeer = { state.rememberedDirectPeer(groupIdHex: $0, accountId: accountItem.id) }

        let rowInvalidated = OSAllocatedUnfairLock(initialState: false)
        withObservationTracking {
            _ = model.chatItems(for: [left], nicknames: .none)
        } onChange: {
            rowInvalidated.withLock { $0 = true }
        }
        #expect(model.chatItems(for: [left], nicknames: .none).first?.title == L10n.string("Unnamed group"))

        await state.applyPresentedChatListSnapshot(
            PresentedChatListSnapshotFfi(
                rows: [left],
                presentationVersion: PresentationVersionFfi(
                    accountStoreEpoch: Data(repeating: 1, count: 16), revision: 1)
            ),
            account: accountItem
        )
        let backfill = try #require(state.chatListRowEnrichment.task(forGroup: "direct-group"))
        await backfill.value

        let recorded = state.rememberedDirectPeer(groupIdHex: "direct-group", accountId: accountItem.id)
        #expect(recorded?.accountIdHex == aliceId)
        #expect(rowInvalidated.withLock { $0 })
        let row = try #require(model.chatItems(for: [left], nicknames: .none).first)
        #expect(row.title == "Alice Actual")
        #expect(row.directPeerAccountIdHex == aliceId)
    }

    private static func otherMember(_ memberIdHex: String) -> GroupMemberDetailsFfi {
        GroupMemberDetailsFfi(
            memberIdHex: memberIdHex,
            account: "",
            local: false,
            isAdmin: false,
            isSelf: false,
            npub: "npub1\(memberIdHex.prefix(8))",
            displayName: nil
        )
    }

    /// A direct chat the *other* person left. The roster is down to this account, so MDK's
    /// `conversation_kind` reports `.group` — exactly what a real unnamed group reports too.
    private static func peerLeftDirectChatRow(groupIdHex: String, peerIdHex: String) -> PresentedChatRowFfi {
        var presented = leftDirectChatRow(groupIdHex: groupIdHex, peerIdHex: peerIdHex)
        presented.row.selfMembership = .member
        presented.row.conversationKind = .group
        presented.presentation.title = .unnamedGroup(memberCount: 1)
        return presented
    }

    @MainActor
    @Test func aDirectChatThePeerLeftTakesItsRememberedPeerOnlyOnceTheRosterIsEmpty() throws {
        let alice = String(repeating: "a1", count: 32)
        let remembered = RememberedDirectPeer(accountIdHex: alice, displayName: "Alice", pictureURL: nil)
        let presented = Self.peerLeftDirectChatRow(groupIdHex: "dm", peerIdHex: alice)

        // No roster read yet: it could still be a real unnamed group.
        #expect(ChatItem.departedDirectPeer(of: presented) { _ in remembered } == nil)

        let departed = try #require(
            ChatItem.departedDirectPeer(
                of: presented,
                remembered: { _ in remembered },
                cachedRoster: { _ in [soleRemainingSelfMember(accountIdHex: "me")] }
            )
        )
        let chat = ChatItem(presented: presented, activeAccountIdHex: "me", departedPeer: departed)
        #expect(chat.title == "Alice")
        #expect(chat.isDirect)
        #expect(chat.directPeerAccountIdHex == alice)
        #expect(chat.rememberedDirectPeerTitle == "Alice")
    }

    /// The reported bug: once the *other* person left a direct chat, the chat list, the open chat
    /// and its info all said "Unnamed group" instead of their name.
    @MainActor
    @Test func aDirectChatThePeerLeftKeepsTheirNameInTheChatListAndHeader() async throws {
        let account = desktopAccount()
        let accountItem = AccountItem(summary: account)
        let alice = String(repeating: "a1", count: 32)
        let runtime = FakeMarmotRuntime(accounts: [account])
        runtime.accountIdsMissingProfiles.insert(alice)
        runtime.installGroupDetails(
            GroupDetailsFfi(
                group: directGroup(),
                members: [soleRemainingSelfMember(accountIdHex: account.accountIdHex)]
            )
        )
        let state = WorkspaceState(accounts: [accountItem], clientFactory: { runtime })
        state.activeAccountId = accountItem.id
        state.client = runtime
        let version = PresentationVersionFfi(accountStoreEpoch: Data(repeating: 1, count: 16), revision: 1)

        // While Alice is in it, the snapshot records her.
        await state.applyPresentedChatListSnapshot(
            PresentedChatListSnapshotFfi(
                rows: [Self.liveDirectChatRow(groupIdHex: "direct-group", peerIdHex: alice, name: "Alice")],
                presentationVersion: version
            ),
            account: accountItem
        )
        let recorded = state.rememberedDirectPeer(groupIdHex: "direct-group", accountId: accountItem.id)
        #expect(recorded?.displayName == "Alice")

        // She leaves: MDK now presents an unnamed `.group` with nobody to name it after.
        let peerLeft = Self.peerLeftDirectChatRow(groupIdHex: "direct-group", peerIdHex: alice)
        let snapshot = PresentedChatListSnapshotFfi(rows: [peerLeft], presentationVersion: version)
        await state.applyPresentedChatListSnapshot(snapshot, account: accountItem)
        let rosterRead = try #require(state.chatListRowEnrichment.task(forGroup: "direct-group"))
        await rosterRead.value

        // The open chat's header and its info read the workspace's item.
        let chat = try #require(state.chatItem(accountId: accountItem.id, chatId: "direct-group"))
        #expect(chat.title == "Alice")
        #expect(chat.rememberedDirectPeerTitle == "Alice")

        // A later snapshot rebuilds the item from MDK's presentation and still names her.
        await state.applyPresentedChatListSnapshot(snapshot, account: accountItem)
        #expect(state.chatItem(accountId: accountItem.id, chatId: "direct-group")?.title == "Alice")

        // The sidebar draws the row through the chat-list model with the shell's lookups.
        let model = ChatListViewModel(account: accountItem, runtime: FakeMarmotRuntime(accounts: [account]))
        model.rememberedDirectPeer = { state.rememberedDirectPeer(groupIdHex: $0, accountId: accountItem.id) }
        #expect(model.chatItems(for: [peerLeft], nicknames: .none).first?.title == L10n.string("Unnamed group"))
        model.cachedRoster = { state.groupMemberDetailsCache[$0] }
        let row = try #require(model.chatItems(for: [peerLeft], nicknames: .none).first)
        #expect(row.title == "Alice")
        #expect(row.directPeerAccountIdHex == alice)
    }

    /// A direct chat that grew into a real unnamed group is the same row shape as one the peer
    /// left. Its roster says otherwise, so it keeps the placeholder and the stale peer is dropped.
    @MainActor
    @Test func anUnnamedGroupWithOthersInItIsNotNamedAfterARememberedPeer() async throws {
        let account = desktopAccount()
        let accountItem = AccountItem(summary: account)
        let alice = String(repeating: "a1", count: 32)
        let runtime = FakeMarmotRuntime(accounts: [account])
        runtime.installGroupDetails(
            GroupDetailsFfi(
                group: directGroup(),
                members: [
                    soleRemainingSelfMember(accountIdHex: account.accountIdHex),
                    Self.otherMember(alice),
                    Self.otherMember(String(repeating: "b2", count: 32)),
                ]
            )
        )
        let state = WorkspaceState(accounts: [accountItem], clientFactory: { runtime })
        state.activeAccountId = accountItem.id
        state.client = runtime
        state.rememberDirectPeer(
            RememberedDirectPeer(accountIdHex: alice, displayName: "Alice", pictureURL: nil),
            groupIdHex: "direct-group",
            accountId: accountItem.id
        )
        var grown = Self.peerLeftDirectChatRow(groupIdHex: "direct-group", peerIdHex: alice)
        grown.presentation.title = .unnamedGroup(memberCount: 3)
        let snapshot = PresentedChatListSnapshotFfi(
            rows: [grown],
            presentationVersion: PresentationVersionFfi(accountStoreEpoch: Data(repeating: 1, count: 16), revision: 1)
        )

        await state.applyPresentedChatListSnapshot(snapshot, account: accountItem)
        let rosterRead = try #require(state.chatListRowEnrichment.task(forGroup: "direct-group"))
        await rosterRead.value
        #expect(state.rememberedDirectPeer(groupIdHex: "direct-group", accountId: accountItem.id) == nil)

        await state.applyPresentedChatListSnapshot(snapshot, account: accountItem)
        let chat = try #require(state.chatItem(accountId: accountItem.id, chatId: "direct-group"))
        #expect(chat.title == L10n.string("Unnamed group"))
        #expect(chat.directPeerAccountIdHex == nil)
    }

    /// Regression: on a newly linked device, chats arrive through the prepared chat-list snapshot
    /// while their peers' kind:0 profiles are still missing from MDK's directory. The prepared
    /// path must queue `refreshProfile` for unresolved DM peers and unnamed group senders right
    /// away — without waiting for the user to open each chat — while skipping already-resolved DMs
    /// and named two-member groups.
    @MainActor
    @Test func preparedChatListRefreshesUnresolvedPeersWithoutOpeningChats() async throws {
        let account = desktopAccount()
        let accountItem = AccountItem(summary: account)
        let unresolvedPeer = String(repeating: "a1", count: 32)
        let resolvedPeer = String(repeating: "b2", count: 32)
        let namedGroupPeer = String(repeating: "c3", count: 32)
        let unnamedGroupSender = String(repeating: "d4", count: 32)
        let runtime = FakeMarmotRuntime(accounts: [account])
        runtime.accountIdsMissingProfiles = [unresolvedPeer, resolvedPeer, namedGroupPeer, unnamedGroupSender]
        let state = WorkspaceState(accounts: [accountItem], clientFactory: { runtime })
        state.activeAccountId = accountItem.id
        state.client = runtime

        var unresolvedDM = Self.liveDirectChatRow(
            groupIdHex: "dm-unresolved", peerIdHex: unresolvedPeer, name: "npub1unres…"
        )
        unresolvedDM.presentation.titleSource = .peerFallback
        unresolvedDM.presentation.avatar = .placeholder(stableSeed: unresolvedPeer, source: .peerFallback)
        unresolvedDM.presentation.avatarSource = .peerFallback
        unresolvedDM.presentation.resolution = .fallback

        let resolvedDM = Self.liveDirectChatRow(
            groupIdHex: "dm-resolved", peerIdHex: resolvedPeer, name: "Bob"
        )

        var namedGroupRow = chatListRow(
            groupIdHex: "named-group", title: "Book club", preview: "hi",
            sender: namedGroupPeer, timelineAt: 2
        )
        namedGroupRow.groupName = "Book club"
        namedGroupRow.conversationKind = .group
        namedGroupRow.lastMessage?.senderDisplayName = "Carol"
        var namedGroup = Self.presentedChatRow(namedGroupRow)
        namedGroup.presentation.peerId = namedGroupPeer
        namedGroup.presentation.avatar = .placeholder(stableSeed: namedGroupPeer, source: .peerFallback)
        namedGroup.presentation.avatarSource = .peerFallback

        var groupRowWithUnnamedSender = chatListRow(
            groupIdHex: "team-group", title: "Team", preview: "hello",
            sender: unnamedGroupSender, timelineAt: 3
        )
        groupRowWithUnnamedSender.groupName = "Team"
        groupRowWithUnnamedSender.conversationKind = .group
        groupRowWithUnnamedSender.lastMessage?.senderDisplayName = nil
        let groupWithUnnamedSender = Self.presentedChatRow(groupRowWithUnnamedSender)

        let snapshot = PresentedChatListSnapshotFfi(
            rows: [unresolvedDM, resolvedDM, namedGroup, groupWithUnnamedSender],
            presentationVersion: PresentationVersionFfi(accountStoreEpoch: Data(repeating: 1, count: 16), revision: 1)
        )

        await state.applyPresentedChatListSnapshot(snapshot, account: accountItem)
        await state.settlePeerProfileRefreshQueue()

        #expect(runtime.refreshedProfileIds.contains(unresolvedPeer))
        #expect(runtime.refreshedProfileIds.contains(unnamedGroupSender))
        #expect(!runtime.refreshedProfileIds.contains(resolvedPeer))
        #expect(!runtime.refreshedProfileIds.contains(namedGroupPeer))
    }

    /// The sidebar draws `ChatListViewModel.chats(view:nicknames:)`, so a nickname for the person a
    /// group-system event is about has to reach the line there, not only through `ChatItem(row:)`.
    @MainActor
    @Test func sidebarSystemEventPreviewTakesTheSubjectsNickname() async throws {
        let account = desktopAccount()
        let bobId = String(repeating: "b", count: 64)
        let runtime = FakeMarmotRuntime(accounts: [account])
        runtime.installGroups([messageGroup()])
        var row = chatListRow(
            groupIdHex: "group",
            title: "Test Group",
            preview: "Admin added",
            sender: account.accountIdHex,
            timelineAt: 1_700_000_500,
            kind: 1210
        )
        var event = groupSystemEvent(
            systemType: "admin_added",
            text: "Admin added",
            actorAccountIdHex: account.accountIdHex,
            subjectAccountIdHex: bobId
        )
        event.subjectDisplayName = "Bob"
        row.lastMessage?.groupSystem = event
        runtime.installChatListUpdates([.row(trigger: .newLastMessage, row: row)])
        let model = ChatListViewModel(account: AccountItem(summary: account), runtime: runtime)
        model.start()
        defer { model.stop() }

        let template = L10n.string("You made %@ an admin")
        let published = String(format: template, PeerDisplayText.templateFragment("Bob"))
        let didProject = await waitFor(attempts: 300) {
            model.chats(view: .chats, nicknames: .none).first { $0.id == "group" }?.preview == published
        }
        #expect(didProject)

        let nicknames = ContactNicknames(ownerAccountIdHex: account.accountIdHex, byContactIdHex: [bobId: "Bobby"])
        let nicknamed = model.chats(view: .chats, nicknames: nicknames).first { $0.id == "group" }
        #expect(nicknamed?.preview == String(format: template, PeerDisplayText.templateFragment("Bobby")))
    }

    @MainActor
    @Test func chatPreferenceMutationsSurfaceErrorsAndReleaseInFlightLock() async throws {
        let account = desktopAccount()
        let runtime = FakeMarmotRuntime(accounts: [account])
        runtime.installGroups([messageGroup()])
        runtime.setChatManuallyUnreadError = FakeMarmotRuntimeError.unused
        runtime.setChatMutedError = FakeMarmotRuntimeError.unused
        runtime.clearChatMutedError = FakeMarmotRuntimeError.unused
        let expectedError = UserFacingError.message(for: FakeMarmotRuntimeError.unused)
        let state = WorkspaceState(clientFactory: { runtime })
        await state.bootstrap()
        let chat = try #require(state.activeChats.first)

        await state.setChatManuallyUnread(chat, manuallyUnread: true)
        #expect(state.lastError == expectedError)
        #expect(state.backgroundStatus == expectedError)
        #expect(!state.isMutatingChatPreferences(chat))

        state.lastError = nil
        state.backgroundStatus = nil
        await state.setChatMuted(chat, duration: 3_600)
        #expect(state.lastError == expectedError)
        #expect(state.backgroundStatus == expectedError)
        #expect(runtime.lastMutedUntilMs != nil)
        #expect(!state.isMutatingChatPreferences(chat))

        state.lastError = nil
        state.backgroundStatus = nil
        await state.clearChatMuted(chat)
        #expect(state.lastError == expectedError)
        #expect(state.backgroundStatus == expectedError)
        #expect(!state.isMutatingChatPreferences(chat))
    }

    @MainActor
    @Test func enrichmentDownloadsAndCachesDecryptedGroupImagePayload() async throws {
        let account = desktopAccount()
        let runtime = FakeMarmotRuntime(accounts: [account])
        var group = messageGroup()
        group.name = "Photo Group"
        runtime.installGroups([group])
        let imageBytes = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A])
        runtime.downloadedGroupImage = imageBytes
        let state = WorkspaceState(clientFactory: { runtime })
        await state.bootstrap()
        let activeAccount = try #require(state.activeAccount)

        var row = chatListRow(
            groupIdHex: group.groupIdHex,
            title: "Photo Group",
            preview: "hi",
            sender: account.accountIdHex,
            timelineAt: 1_700_000_000
        )
        row.groupName = "Photo Group"
        row.avatar = ChatListAvatarFfi(
            imageHashHex: String(repeating: "a", count: 64),
            imageKeyHex: String(repeating: "b", count: 64),
            imageNonceHex: String(repeating: "c", count: 24),
            imageUploadKeyHex: String(repeating: "d", count: 64),
            mediaType: "image/png"
        )

        let first = await state.decryptedGroupImagePayload(from: row, account: activeAccount, client: runtime)
        let second = await state.decryptedGroupImagePayload(from: row, account: activeAccount, client: runtime)

        #expect(first?.data == imageBytes)
        #expect(second == first)
        #expect(runtime.downloadGroupImageCallCount == 1)
    }

    @MainActor
    @Test func enrichmentUpdatesArchivedChatTitleFromGroupMembers() async throws {
        let account = desktopAccount()
        let peerId = String(repeating: "d", count: 64)
        let runtime = FakeMarmotRuntime(accounts: [account])
        var archivedGroup = messageGroup()
        archivedGroup.groupIdHex = "archived-1"
        archivedGroup.name = ""
        archivedGroup.archived = true
        runtime.installGroupDetailsRecord(
            GroupDetailsFfi(
                group: archivedGroup,
                members: [
                    GroupMemberDetailsFfi(
                        memberIdHex: account.accountIdHex,
                        account: account.accountIdHex,
                        local: true,
                        isAdmin: true,
                        isSelf: true,
                        npub: "npub1me",
                        displayName: "Me",
                        deviceCount: 1
                    ),
                    GroupMemberDetailsFfi(
                        memberIdHex: peerId,
                        account: peerId,
                        local: false,
                        isAdmin: false,
                        isSelf: false,
                        npub: "npub1dana",
                        displayName: "Dana",
                        deviceCount: 1
                    ),
                ]
            )
        )
        let state = WorkspaceState(clientFactory: { runtime })
        await state.bootstrap()
        let activeAccount = try #require(state.activeAccount)

        var row = chatListRow(
            groupIdHex: "archived-1",
            title: "Raw Title",
            preview: "old",
            sender: peerId,
            timelineAt: 1_700_000_000
        )
        row.archived = true
        row.groupName = ""

        state.startChatListEnrichment(rows: [row], account: activeAccount, replacingCurrent: false)
        let enriched = await waitFor(attempts: 200) {
            state.archivedChats.first(where: { $0.id == "archived-1" })?.title == "Dana"
        }
        #expect(enriched)
    }

    @MainActor
    @Test func readStateRowEnrichesUncachedGroupAtMostOnce() async throws {
        let account = desktopAccount()
        let runtime = FakeMarmotRuntime(accounts: [account])
        runtime.installGroups([messageGroup()])
        let state = WorkspaceState(clientFactory: { runtime })
        await state.bootstrap()
        let activeAccount = try #require(state.activeAccount)

        // Install a brand-new group after bootstrap so its roster is not yet cached.
        var lateGroup = messageGroup()
        lateGroup.groupIdHex = "read-state-new"
        lateGroup.name = ""
        runtime.installGroup(lateGroup)

        var row = chatListRow(
            groupIdHex: "read-state-new",
            title: "Raw Title",
            preview: "hello",
            sender: account.accountIdHex,
            timelineAt: 1_700_000_000
        )
        row.groupName = ""

        #expect(runtime.groupDetailsCallCounts["read-state-new", default: 0] == 0)
        await state.applyChatRow(row, account: activeAccount, shouldEnrich: false)
        let detailsCallsAfterFirst = runtime.groupDetailsCallCounts["read-state-new", default: 0]
        #expect(detailsCallsAfterFirst == 1)

        // A second read-state-only row for the same group stays on the hot path without re-fetching.
        await state.applyChatRow(row, account: activeAccount, shouldEnrich: false)
        #expect(runtime.groupDetailsCallCounts["read-state-new", default: 0] == detailsCallsAfterFirst)
    }

    @MainActor
    @Test func batchEnrichmentUpdatesMultipleArchivedChatsAndPreservesSorting() async throws {
        let account = desktopAccount()
        let peerA = String(repeating: "c", count: 64)
        let peerB = String(repeating: "d", count: 64)
        let runtime = FakeMarmotRuntime(accounts: [account])
        runtime.accountIdsMissingProfiles = [peerA, peerB]
        var groupA = messageGroup()
        groupA.groupIdHex = "arch-a"
        groupA.name = ""
        groupA.archived = true
        var groupB = messageGroup()
        groupB.groupIdHex = "arch-b"
        groupB.name = ""
        groupB.archived = true
        runtime.installGroupDetailsRecord(
            GroupDetailsFfi(
                group: groupA,
                members: [
                    GroupMemberDetailsFfi(
                        memberIdHex: account.accountIdHex,
                        account: account.accountIdHex,
                        local: true,
                        isAdmin: true,
                        isSelf: true,
                        npub: "npub1me",
                        displayName: "Me",
                        deviceCount: 1
                    ),
                    GroupMemberDetailsFfi(
                        memberIdHex: peerA,
                        account: peerA,
                        local: false,
                        isAdmin: false,
                        isSelf: false,
                        npub: "npub1anna",
                        displayName: "Anna",
                        deviceCount: 1
                    ),
                ]
            )
        )
        runtime.installGroupDetailsRecord(
            GroupDetailsFfi(
                group: groupB,
                members: [
                    GroupMemberDetailsFfi(
                        memberIdHex: account.accountIdHex,
                        account: account.accountIdHex,
                        local: true,
                        isAdmin: true,
                        isSelf: true,
                        npub: "npub1me",
                        displayName: "Me",
                        deviceCount: 1
                    ),
                    GroupMemberDetailsFfi(
                        memberIdHex: peerB,
                        account: peerB,
                        local: false,
                        isAdmin: false,
                        isSelf: false,
                        npub: "npub1ben",
                        displayName: "Ben",
                        deviceCount: 1
                    ),
                ]
            )
        )
        let state = WorkspaceState(clientFactory: { runtime })
        await state.bootstrap()
        let activeAccount = try #require(state.activeAccount)

        var rowA = chatListRow(
            groupIdHex: "arch-a",
            title: "Raw A",
            preview: "old a",
            sender: peerA,
            timelineAt: 1_700_000_100
        )
        rowA.archived = true
        rowA.groupName = ""
        rowA.conversationKind = .direct
        var rowB = chatListRow(
            groupIdHex: "arch-b",
            title: "Raw B",
            preview: "old b",
            sender: peerB,
            timelineAt: 1_700_000_200
        )
        rowB.archived = true
        rowB.groupName = ""
        rowB.conversationKind = .direct

        state.setArchivedChats(
            [
                state.baseChatItem(from: rowA, account: activeAccount),
                state.baseChatItem(from: rowB, account: activeAccount),
            ],
            forAccountId: activeAccount.id
        )

        await state.enrichChatRows([rowA, rowB], account: activeAccount)
        #expect(state.archivedChats.map(\.id) == ["arch-b", "arch-a"])
        #expect(state.archivedChats.map(\.title) == ["Ben", "Anna"])
    }

    @MainActor
    @Test func filteredComposeContactsRanksPrefixMatchesAheadOfSubstringMatches() {
        let state = WorkspaceState.preview()
        let alice = ComposeContact(
            accountIdHex: String(repeating: "1", count: 64),
            npub: "npub1alice",
            displayName: "Alice",
            pictureURL: nil,
            lastActivity: nil
        )
        let malice = ComposeContact(
            accountIdHex: String(repeating: "2", count: 64),
            npub: "npub1malice",
            displayName: "Malice",
            pictureURL: nil,
            lastActivity: nil
        )
        let bob = ComposeContact(
            accountIdHex: String(repeating: "3", count: 64),
            npub: "npub1bob",
            displayName: "Bob",
            pictureURL: nil,
            lastActivity: nil
        )
        state.composeContacts = [malice, bob, alice]

        #expect(state.filteredComposeContacts(matching: "   ").map(\.displayName) == ["Malice", "Bob", "Alice"])
        #expect(state.filteredComposeContacts(matching: "ali").map(\.displayName) == ["Alice", "Malice"])
        #expect(state.filteredComposeContacts(matching: "zzz").isEmpty)
    }

    @MainActor
    @Test func insertCreatedChatIfNeededAddsDirectOrGroupPlaceholderWithoutOverwritingExisting() throws {
        let state = WorkspaceState.preview()
        let existing = try #require(state.activeChats.first)

        // Existing chats are not overwritten.
        state.insertCreatedChatIfNeeded(
            groupIdHex: existing.id,
            title: "Overwrite Attempt",
            avatarSeed: "seed",
            pictureURL: nil,
            isDirect: true
        )
        #expect(state.activeChats.first(where: { $0.id == existing.id })?.title == existing.title)

        // Missing direct and group chats get their respective placeholder subtitles.
        state.insertCreatedChatIfNeeded(
            groupIdHex: "new-dm",
            title: "Dana",
            avatarSeed: "dana-seed",
            pictureURL: nil,
            isDirect: true
        )
        state.insertCreatedChatIfNeeded(
            groupIdHex: "new-group",
            title: "Design",
            avatarSeed: "design-seed",
            pictureURL: "https://example.com/design.png",
            isDirect: false
        )
        let dm = try #require(state.activeChats.first(where: { $0.id == "new-dm" }))
        let group = try #require(state.activeChats.first(where: { $0.id == "new-group" }))
        #expect(dm.isDirect)
        #expect(dm.subtitle == L10n.string("Direct message"))
        #expect(!group.isDirect)
        #expect(group.subtitle == L10n.string("Group chat"))
    }

    @MainActor
    @Test func fullSnapshotEnrichmentReplacesPerRowWorkAndAppliesEnrichedTitle() async throws {
        let account = desktopAccount()
        let peerId = String(repeating: "f", count: 64)
        let runtime = FakeMarmotRuntime(accounts: [account])
        runtime.accountIdsMissingProfiles = [peerId]
        var group = messageGroup()
        group.groupIdHex = "snap-enrich"
        group.name = ""
        runtime.installGroupDetailsRecord(
            GroupDetailsFfi(
                group: group,
                members: [
                    GroupMemberDetailsFfi(
                        memberIdHex: account.accountIdHex,
                        account: account.accountIdHex,
                        local: true,
                        isAdmin: true,
                        isSelf: true,
                        npub: "npub1me",
                        displayName: "Me",
                        deviceCount: 1
                    ),
                    GroupMemberDetailsFfi(
                        memberIdHex: peerId,
                        account: peerId,
                        local: false,
                        isAdmin: false,
                        isSelf: false,
                        npub: "npub1fiona",
                        displayName: "Fiona",
                        deviceCount: 1
                    ),
                ]
            )
        )
        let state = WorkspaceState(clientFactory: { runtime })
        await state.bootstrap()
        let activeAccount = try #require(state.activeAccount)

        var row = chatListRow(
            groupIdHex: "snap-enrich",
            title: "Raw Snapshot",
            preview: "hey",
            sender: peerId,
            timelineAt: 1_700_000_000
        )
        row.groupName = ""
        row.conversationKind = .direct
        state.setChats([state.baseChatItem(from: row, account: activeAccount)], forAccountId: activeAccount.id)

        state.startChatListEnrichment(rows: [row], account: activeAccount, replacingCurrent: true)
        let didEnrich = await waitFor(attempts: 200) {
            state.activeChats.first(where: { $0.id == "snap-enrich" })?.title == "Fiona"
        }
        #expect(didEnrich)
    }

    @MainActor
    @Test func removingArchivedChatReindexesRemainingArchivedChats() throws {
        let state = WorkspaceState.preview()
        let accountId = try #require(state.activeAccountId)
        let first = ChatItem(
            id: "arch-1",
            title: "First",
            subtitle: "",
            preview: "",
            updatedAt: Date(timeIntervalSince1970: 300),
            avatarSeed: "arch-1",
            pictureURL: nil,
            unreadCount: 0
        )
        let second = ChatItem(
            id: "arch-2",
            title: "Second",
            subtitle: "",
            preview: "",
            updatedAt: Date(timeIntervalSince1970: 200),
            avatarSeed: "arch-2",
            pictureURL: nil,
            unreadCount: 0
        )
        let third = ChatItem(
            id: "arch-3",
            title: "Third",
            subtitle: "",
            preview: "",
            updatedAt: Date(timeIntervalSince1970: 100),
            avatarSeed: "arch-3",
            pictureURL: nil,
            unreadCount: 0
        )
        state.setArchivedChats([first, second, third], forAccountId: accountId)

        let remaining = state.removeArchivedChatFromList(chatId: "arch-1", forAccountId: accountId)
        #expect(remaining.map(\.id) == ["arch-2", "arch-3"])
        let afterSecond = state.removeArchivedChatFromList(chatId: "arch-3", forAccountId: accountId)
        #expect(afterSecond.map(\.id) == ["arch-2"])
    }

    @MainActor
    @Test func restoringAnEmptyPersistedDraftDeletesItFromStorage() async throws {
        let account = desktopAccount()
        let runtime = FakeMarmotRuntime(accounts: [account])
        var g1 = messageGroup()
        g1.groupIdHex = "g1"
        runtime.installGroups([g1])
        runtime.installMessageDraft(
            MessageDraftFfi(
                groupIdHex: "g1",
                content: "",
                replyToMessageIdHex: nil,
                mediaAttachments: [],
                createdAtMs: 1,
                updatedAtMs: 1
            ),
            accountRef: account.label
        )
        let state = WorkspaceState(clientFactory: { runtime })
        await state.bootstrap()
        let activeAccount = try #require(state.activeAccount)

        await state.restoreComposerDraftIfNeeded(accountId: activeAccount.id, groupIdHex: "g1")
        #expect(try runtime.messageDraft(accountRef: account.label, groupIdHex: "g1") == nil)
    }

    @MainActor
    @Test func composerDraftPersistenceSurfacesSpecificStatusMessagesOnFailure() async throws {
        let account = desktopAccount()
        let runtime = FakeMarmotRuntime(accounts: [account])
        var g1 = messageGroup()
        g1.groupIdHex = "g1"
        var g2 = messageGroup()
        g2.groupIdHex = "g2"
        runtime.installGroups([g1, g2])
        let detail = UserFacingError.message(for: FakeMarmotRuntimeError.unused)

        // Restore failure surfaces the restore-specific status message.
        runtime.selectedMessageDraftError = FakeMarmotRuntimeError.unused
        let state = WorkspaceState(clientFactory: { runtime })
        await state.bootstrap()
        let activeAccount = try #require(state.activeAccount)
        let chat1 = try #require(state.activeChats.first(where: { $0.id == "g1" }))
        let chat2 = try #require(state.activeChats.first(where: { $0.id == "g2" }))
        #expect(
            state.backgroundStatus
                == String(format: L10n.string("A saved draft could not be restored: %@"), detail)
        )

        // Save failure triggered via public draft editing + flush surfaces the save-specific message.
        runtime.selectedMessageDraftError = nil
        runtime.saveMessageDraftError = FakeMarmotRuntimeError.unused
        state.selectChat(chat1)
        state.draftText = "unsaved 1"
        state.selectChat(chat2)
        state.draftText = "unsaved 2"
        state.backgroundStatus = nil
        await state.flushComposerDraftPersistence()
        #expect(
            state.backgroundStatus
                == String(format: L10n.string("A draft could not be saved: %@"), detail)
        )

        // Delete failure surfaces the remove-specific status message.
        state.backgroundStatus = nil
        runtime.selectedMessageDraftError = FakeMarmotRuntimeError.unused
        let key1 = WorkspaceState.ComposerDraftKey(accountId: activeAccount.id, chatId: "g1")
        await state.deletePersistedComposerDraft(for: key1, accountRef: activeAccount.accountRef, client: runtime)
        #expect(
            state.backgroundStatus
                == String(format: L10n.string("A sent draft could not be removed: %@"), detail)
        )
    }

    private static func presentedChatRow(
        _ row: ChatListRowFfi,
        preview: SelectedChatPreviewFfi = .message
    ) -> PresentedChatRowFfi {
        PresentedChatRowFfi(
            draftVersion: nil,
            preview: preview,
            actions: ChatListRowActionsFfi(
                canMarkRead: row.hasUnread,
                canMarkUnread: !row.hasUnread,
                canPin: true,
                canUnpin: false,
                canMute: true,
                canUnmute: false,
                canArchive: !row.archived,
                canRestore: row.archived,
                canStartLeave: row.selfMembership == .member,
                canDeleteLocal: row.selfMembership != .member
            ),
            row: row,
            presentation: ConversationPresentationFfi(
                title: .literal(text: row.title),
                avatar: .placeholder(stableSeed: row.groupIdHex, source: .group),
                titleSource: .group,
                avatarSource: .group,
                peerId: nil,
                resolution: .cached
            ),
            avatarAsset: nil
        )
    }
}

/// Counts writes so a test can tell one batched write from one write per peer.
nonisolated private final class CountingDirectPeerMemoryStore: DirectPeerMemoryStoring {
    private(set) var writeCount = 0
    private(set) var peersByAccount: [String: [String: RememberedDirectPeer]] = [:]

    func loadAll() throws -> [String: [String: RememberedDirectPeer]] { peersByAccount }

    func write(_ peers: [String: RememberedDirectPeer], forAccountId accountId: String) throws {
        writeCount += 1
        peersByAccount[accountId] = peers
    }

    func remove(forAccountId accountId: String) throws { peersByAccount[accountId] = nil }

    func removeAll() throws { peersByAccount = [:] }
}
