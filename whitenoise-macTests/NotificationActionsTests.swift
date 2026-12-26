//
//  NotificationActionsTests.swift
//  whitenoise-macTests
//
//  Native macOS notification Reply and Mark as Read actions: authenticated category
//  registration, preview-privacy eligibility, closed-chat and inactive-account execution,
//  stale/deleted/hidden/blocked/revoked guards, and exact-once deduplication.
//

import Foundation
import MarmotKit
import Testing
import UserNotifications

@testable import whitenoise_mac

@MainActor
struct NotificationActionsTests {
    private static let primaryAccount = AccountSummaryFfi(
        label: "primary-account",
        accountIdHex: "1111111111111111111111111111111111111111111111111111111111111111",
        localSigning: true,
        externalSigning: false,
        signedOut: false,
        running: true,
        unlinked: false
    )
    private static let secondaryAccount = AccountSummaryFfi(
        label: "secondary-account",
        accountIdHex: "2222222222222222222222222222222222222222222222222222222222222222",
        localSigning: true,
        externalSigning: false,
        signedOut: false,
        running: true,
        unlinked: false
    )
    private static let peerAccountIdHex =
        "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
    private static let primaryGroupId = "primary-group"
    private static let secondaryGroupId = "secondary-group"
    private static let targetMessageId = "msg-100"

    private static func makeGroup(groupIdHex: String, name: String) -> AppGroupRecordFfi {
        var group = messageGroup()
        group.groupIdHex = groupIdHex
        group.name = name
        return group
    }

    private static func makeSnapshot(
        groupIdHex: String = secondaryGroupId,
        messageIdHex: String = targetMessageId,
        sender: String = peerAccountIdHex,
        peerId: String? = peerAccountIdHex,
        deleted: Bool = false,
        invalidationStatus: String? = nil,
        archived: Bool = false,
        pendingConfirmation: Bool = false,
        canSend: Bool = true,
        disbanding: Bool = false,
        unrecoverable: Bool = false,
        lifecycle: GroupLifecycleStateFfi = .stable,
        manuallyMarkedUnread: Bool = false,
        includeMessage: Bool = true
    ) -> ConversationWindowSnapshotFfi {
        let record = TimelineMessageRecordFfi(
            messageIdHex: messageIdHex,
            sourceMessageIdHex: messageIdHex,
            direction: "inbound",
            groupIdHex: groupIdHex,
            sender: sender,
            plaintext: "Hello from Alice",
            contentTokens: MarkdownDocumentFfi(blocks: [], truncated: false),
            kind: 9,
            tags: [],
            timelineAt: 1_700_000_100,
            receivedAt: 1_700_000_100,
            replyToMessageIdHex: nil,
            replyPreview: nil,
            mediaJson: nil,
            media: [],
            groupSystem: nil,
            reactions: TimelineReactionSummaryFfi(byEmoji: [], userReactions: []),
            deleted: deleted,
            deletedByMessageIdHex: nil,
            invalidationStatus: invalidationStatus
        )
        let messages: [ConversationMessageFfi] =
            includeMessage
            ? [
                ConversationMessageFfi(
                    timeline: record,
                    references: ConversationMessageReferencesFfi(
                        messageIdHex: record.messageIdHex,
                        sender: record.sender,
                        replyAuthor: nil,
                        mentions: [],
                        mentionsTruncated: false,
                        mentionsViewer: false,
                        replyMentions: [],
                        replyMentionsTruncated: false,
                        system: nil,
                        reactions: ConversationReactionsFfi(
                            totalCount: 0,
                            totalKinds: 0,
                            items: [],
                            omittedKinds: 0
                        )
                    )
                )
            ]
            : []

        let presentation = ConversationPresentationFfi(
            title: .literal(text: "Alice"),
            avatar: .placeholder(stableSeed: groupIdHex, source: .groupFallback),
            titleSource: .group,
            avatarSource: .groupFallback,
            peerId: peerId,
            resolution: .cached
        )

        return ConversationWindowSnapshotFfi(
            revision: ConversationWindowRevisionFfi(generation: "gen-1", sequence: 1),
            header: ConversationHeaderFfi(
                selected: presentation,
                memberCount: 2,
                archived: archived,
                epoch: 3,
                lifecycle: lifecycle,
                disbanding: disbanding,
                unrecoverable: unrecoverable,
                capabilities: ConversationCapabilitiesFfi(
                    participation: .active,
                    isSelfAdmin: false,
                    isLastAdmin: false,
                    canSend: canSend,
                    canInvite: false,
                    canEditGroup: false,
                    canLeave: true,
                    requiresSelfDemoteBeforeLeave: false,
                    canCancelLeave: false,
                    canEnableDisbanding: false,
                    canDisband: false
                ),
                avatarAsset: nil
            ),
            messages: messages,
            identities: [],
            readState: ConversationOpenReadStateFfi(
                initialized: true,
                lastReadMessageIdHex: nil,
                lastReadTimelineAt: nil,
                manuallyMarkedUnread: manuallyMarkedUnread,
                unreadCount: 1,
                unreadMentionCount: 0,
                firstUnreadMessageIdHex: messageIdHex
            ),
            draft: SelectedMessageDraftFfi(
                revision: MessageDraftRevisionFfi(noPointer: .init()),
                draft: nil
            ),
            pendingConfirmation: pendingConfirmation,
            anchor: ConversationAnchorOutcomeFfi(
                kind: includeMessage ? .message : .latest, index: includeMessage ? 0 : nil),
            hasMoreBefore: false,
            hasMoreAfter: false
        )
    }

    private static func makeUserInfo(
        account: AccountSummaryFfi = secondaryAccount,
        accountRefOverride: String? = nil,
        groupIdHex: String = secondaryGroupId,
        messageIdHex: String? = targetMessageId,
        notificationKey: String = "notif-100",
        senderAccountIdHex: String = peerAccountIdHex
    ) -> [String: String] {
        var info: [String: String] = [
            "accountRef": accountRefOverride ?? account.label,
            "accountIdHex": account.accountIdHex,
            "groupIdHex": groupIdHex,
            "conversationKey": "\(account.accountIdHex):\(groupIdHex)",
            "notificationKey": notificationKey,
            "senderAccountIdHex": senderAccountIdHex,
        ]
        if let messageIdHex {
            info["messageIdHex"] = messageIdHex
        }
        return info
    }

    private static func makeDelivered(
        _ identifier: String,
        account: AccountSummaryFfi,
        groupIdHex: String?
    ) -> LocalNotificationRequest {
        var userInfo = ["accountIdHex": account.accountIdHex]
        userInfo["groupIdHex"] = groupIdHex
        return LocalNotificationRequest(
            identifier: identifier,
            title: "Alice",
            body: "Hello",
            threadIdentifier: groupIdHex ?? identifier,
            userInfo: userInfo
        )
    }

    private static func makeWorkspace(
        accounts: [AccountSummaryFfi] = [primaryAccount, secondaryAccount],
        snapshot: ConversationWindowSnapshotFfi? = nil,
        chatIsOnScreen: Bool = false
    ) async -> (FakeMarmotRuntime, WorkspaceState, FakeLocalNotificationCenter, NotificationResponseRouter) {
        let resolvedSnapshot = snapshot ?? makeSnapshot()
        let runtime = FakeMarmotRuntime(accounts: accounts)
        runtime.groups = [
            makeGroup(groupIdHex: primaryGroupId, name: "Primary"),
            makeGroup(groupIdHex: secondaryGroupId, name: "Secondary"),
        ]
        runtime.conversationWindowInitialSnapshotsByAccountRef[secondaryAccount.label] = [
            secondaryGroupId: resolvedSnapshot
        ]
        let center = FakeLocalNotificationCenter(status: .authorized)
        let workspace = WorkspaceState(
            localNotificationCenter: center,
            appActivityProvider: { chatIsOnScreen },
            conversationWindowVisibilityProvider: { chatIsOnScreen },
            clientFactory: { runtime }
        )
        let router = NotificationResponseRouter(workspace: workspace) { nil }
        center.setResponseHandler { response, completion in
            router.route(response, completion: completion)
        }
        await workspace.bootstrap()
        workspace.selection = .chat(primaryGroupId)
        return (runtime, workspace, center, router)
    }

    // MARK: - Category registration & response parsing

    @Test func registeredMessageCategoryRequiresAuthenticationWithoutForegrounding() throws {
        let categories = MacLocalNotificationCenter.notificationCategories(locale: Locale(identifier: "en"))
        let category = try #require(
            categories.first { $0.identifier == LocalNotificationCategory.messageActions }
        )

        #expect(category.actions.count == 2)

        let reply = try #require(category.actions.first as? UNTextInputNotificationAction)
        #expect(reply.identifier == LocalNotificationActionIdentifier.reply)
        #expect(reply.options.contains(.authenticationRequired))
        #expect(!reply.options.contains(.foreground))
        #expect(!reply.options.contains(.destructive))

        let markRead = try #require(category.actions.last)
        #expect(markRead.identifier == LocalNotificationActionIdentifier.markRead)
        #expect(markRead.options.contains(.authenticationRequired))
        #expect(!markRead.options.contains(.foreground))
        #expect(!markRead.options.contains(.destructive))
    }

    @Test func responseParserRoutesKnownActionsAndIgnoresDismissOrUnknown() {
        let info = Self.makeUserInfo()

        let open = LocalNotificationResponse.parse(
            actionIdentifier: UNNotificationDefaultActionIdentifier,
            userText: nil,
            notificationIdentifier: "notif-1",
            userInfo: info
        )
        #expect(open == LocalNotificationResponse(notificationIdentifier: "notif-1", action: .open, userInfo: info))

        let reply = LocalNotificationResponse.parse(
            actionIdentifier: LocalNotificationActionIdentifier.reply,
            userText: "Sounds good",
            notificationIdentifier: "notif-1",
            userInfo: info
        )
        #expect(
            reply
                == LocalNotificationResponse(
                    notificationIdentifier: "notif-1",
                    action: .reply(text: "Sounds good"),
                    userInfo: info
                )
        )

        let markRead = LocalNotificationResponse.parse(
            actionIdentifier: LocalNotificationActionIdentifier.markRead,
            userText: nil,
            notificationIdentifier: "notif-1",
            userInfo: info
        )
        #expect(
            markRead
                == LocalNotificationResponse(
                    notificationIdentifier: "notif-1",
                    action: .markRead,
                    userInfo: info
                )
        )

        #expect(
            LocalNotificationResponse.parse(
                actionIdentifier: UNNotificationDismissActionIdentifier,
                userText: nil,
                notificationIdentifier: "notif-1",
                userInfo: info
            ) == nil
        )
        #expect(
            LocalNotificationResponse.parse(
                actionIdentifier: "com.example.unexpected",
                userText: "ignored",
                notificationIdentifier: "notif-1",
                userInfo: info
            ) == nil
        )
    }

    // MARK: - Preview privacy & eligibility

    @Test func categoryAttachedOnlyToNonHiddenNewMessageBannersWithMessageId() {
        let messageUpdate = notificationUpdate(
            account: Self.secondaryAccount,
            notificationKey: "n-1",
            groupIdHex: Self.secondaryGroupId,
            senderName: "Alice",
            senderAccountIdHex: Self.peerAccountIdHex,
            previewText: "Secret text",
            messageIdHex: Self.targetMessageId,
            trigger: .newMessage
        )

        let full = LocalNotificationContent.request(for: messageUpdate, previewMode: .full, senderName: "Alice")
        #expect(full.categoryIdentifier == LocalNotificationCategory.messageActions)
        #expect(full.userInfo["senderAccountIdHex"] == Self.peerAccountIdHex)

        let senderOnly = LocalNotificationContent.request(
            for: messageUpdate,
            previewMode: .senderOnly,
            senderName: "Alice"
        )
        #expect(senderOnly.categoryIdentifier == LocalNotificationCategory.messageActions)
        #expect(!senderOnly.body.contains("Secret text"))

        let hidden = LocalNotificationContent.request(for: messageUpdate, previewMode: .hidden, senderName: "Alice")
        #expect(hidden.categoryIdentifier == nil)
        #expect(hidden.title == L10n.string("White Noise"))
        #expect(hidden.body == L10n.string("New message"))

        var missingIdUpdate = messageUpdate
        missingIdUpdate.notificationKey = "n-2"
        missingIdUpdate.messageIdHex = nil
        let missingMessageId = LocalNotificationContent.request(
            for: missingIdUpdate,
            previewMode: .full,
            senderName: "Alice"
        )
        #expect(missingMessageId.categoryIdentifier == nil)

        for nonMessageTrigger in [
            NotificationTriggerFfi.groupInvite, .removedFromGroup, .madeAdmin, .removedAsAdmin,
        ] {
            let request = LocalNotificationContent.request(
                for: notificationUpdate(
                    account: Self.secondaryAccount,
                    notificationKey: "n-\(nonMessageTrigger)",
                    groupIdHex: Self.secondaryGroupId,
                    senderName: "Alice",
                    senderAccountIdHex: Self.peerAccountIdHex,
                    messageIdHex: Self.targetMessageId,
                    trigger: nonMessageTrigger
                ),
                previewMode: .full,
                senderName: "Alice"
            )
            #expect(request.categoryIdentifier == nil)
        }
    }

    // MARK: - Reply and Mark as Read on closed / inactive-account chats

    @Test func markReadTargetsExactInactiveAccountAndClosedChatWithoutSwitchingUI() async {
        let (runtime, workspace, center, _) = await Self.makeWorkspace()
        let info = Self.makeUserInfo()
        center.seedDelivered(
            LocalNotificationRequest(
                identifier: "notif-100",
                title: "Alice",
                body: "Hello",
                threadIdentifier: Self.secondaryGroupId,
                userInfo: info,
                categoryIdentifier: LocalNotificationCategory.messageActions
            )
        )

        await center.simulateResponse(
            LocalNotificationResponse(
                notificationIdentifier: "notif-100",
                action: .markRead,
                userInfo: info
            )
        )

        #expect(
            runtime.recordedMarkReadCalls
                == [
                    RecordedMarkReadCall(
                        accountRef: Self.secondaryAccount.label,
                        groupIdHex: Self.secondaryGroupId,
                        messageIdHex: Self.targetMessageId
                    )
                ]
        )
        #expect(workspace.activeAccountId == Self.primaryAccount.label)
        #expect(workspace.selection == .chat(Self.primaryGroupId))
        #expect(center.deliveredRequests.isEmpty)
        #expect(center.removedDeliveredIdentifiers.contains("notif-100"))
    }

    @Test(arguments: [false, true])
    func markReadClearsTheChatsOtherNotificationsUnlessSomethingIsStillUnread(stillUnread: Bool) async {
        let (runtime, _, center, _) = await Self.makeWorkspace()
        runtime.unreadGroupIds = stillUnread ? [Self.secondaryGroupId] : []
        center.seedDelivered(
            Self.makeDelivered("earlier", account: Self.secondaryAccount, groupIdHex: Self.secondaryGroupId))

        await center.simulateResponse(
            LocalNotificationResponse(
                notificationIdentifier: "notif-100",
                action: .markRead,
                userInfo: Self.makeUserInfo()
            )
        )

        #expect(center.deliveredRequests.map(\.identifier) == (stillUnread ? ["earlier"] : []))
    }

    @Test func markReadInAReplacedChatClearsTheNotificationsOfBothChats() async {
        let (runtime, _, center, _) = await Self.makeWorkspace()
        runtime.reinitSuccessorIds = [Self.secondaryGroupId: Self.primaryGroupId]
        center.seedDelivered(
            Self.makeDelivered("replaced", account: Self.secondaryAccount, groupIdHex: Self.secondaryGroupId))
        center.seedDelivered(
            Self.makeDelivered("successor", account: Self.secondaryAccount, groupIdHex: Self.primaryGroupId))

        await center.simulateResponse(
            LocalNotificationResponse(
                notificationIdentifier: "notif-100",
                action: .markRead,
                userInfo: Self.makeUserInfo()
            )
        )

        #expect(center.deliveredRequests.isEmpty)
    }

    @Test func readingTheOpenChatClearsItsNotificationsAndNoOthers() async throws {
        let (runtime, workspace, center, _) = await Self.makeWorkspace(chatIsOnScreen: true)
        for delivered in [
            Self.makeDelivered("this-chat", account: Self.primaryAccount, groupIdHex: Self.primaryGroupId),
            Self.makeDelivered("other-chat", account: Self.primaryAccount, groupIdHex: Self.secondaryGroupId),
            Self.makeDelivered("other-profile", account: Self.secondaryAccount, groupIdHex: Self.primaryGroupId),
            Self.makeDelivered("device-alert", account: Self.primaryAccount, groupIdHex: nil),
        ] {
            center.seedDelivered(delivered)
        }
        workspace.transcript.replace(with: [
            MessageItem(
                id: Self.targetMessageId,
                groupIdHex: Self.primaryGroupId,
                senderName: "Alice",
                body: "Hello",
                sentAt: Date(timeIntervalSince1970: 1_700_000_100),
                isOutgoing: false
            )
        ])
        let account = try #require(workspace.activeAccount)

        await workspace.markLatestVisibleMessageRead(
            groupIdHex: Self.primaryGroupId, account: account, client: runtime)

        #expect(center.deliveredRequests.map(\.identifier) == ["other-chat", "other-profile", "device-alert"])
    }

    /// A preview would go on showing what was said in the chat. Its profile need not be the open one.
    @Test func deletingAChatClearsItsNotificationsAndNoOthers() async throws {
        let (_, workspace, center, _) = await Self.makeWorkspace()
        for delivered in [
            Self.makeDelivered("this-chat", account: Self.secondaryAccount, groupIdHex: Self.secondaryGroupId),
            Self.makeDelivered("other-chat", account: Self.secondaryAccount, groupIdHex: Self.primaryGroupId),
            Self.makeDelivered("other-profile", account: Self.primaryAccount, groupIdHex: Self.secondaryGroupId),
        ] {
            center.seedDelivered(delivered)
        }
        let account = try #require(
            workspace.accounts.first { $0.accountIdHex == Self.secondaryAccount.accountIdHex })

        await ChatDeletion.cleanUp(after: Self.secondaryGroupId, accountId: account.id, in: workspace)

        #expect(center.deliveredRequests.map(\.identifier) == ["other-chat", "other-profile"])
    }

    /// Also one that came in while MarmotKit was still removing it.
    @Test(arguments: [false, true])
    func deletingAProfileClearsItsNotificationsAndNoOthers(signedOutBefore: Bool) async throws {
        var deleted = Self.secondaryAccount
        deleted.signedOut = signedOutBefore
        let (runtime, workspace, center, _) = await Self.makeWorkspace(accounts: [Self.primaryAccount, deleted])
        center.seedDelivered(
            Self.makeDelivered("this-profile", account: Self.secondaryAccount, groupIdHex: Self.secondaryGroupId))
        center.seedDelivered(
            Self.makeDelivered("other-profile", account: Self.primaryAccount, groupIdHex: Self.secondaryGroupId))
        runtime.onRemoveAccountMidFlight = { _ in
            await center.seedDelivered(
                Self.makeDelivered("during-the-removal", account: Self.secondaryAccount, groupIdHex: nil))
        }
        let account = try #require(
            workspace.accounts.first { $0.accountIdHex == Self.secondaryAccount.accountIdHex })

        await workspace.removeAccount(account)

        #expect(center.deliveredRequests.map(\.identifier) == ["other-profile"])
    }

    /// Also one of a profile that is no longer listed, and also when some files could not be deleted.
    @Test(arguments: [false, true])
    func deletingAllDataClearsEveryNotification(someFilesStay: Bool) async {
        let (runtime, workspace, center, _) = await Self.makeWorkspace(accounts: [Self.primaryAccount])
        center.seedDelivered(
            Self.makeDelivered("open-profile", account: Self.primaryAccount, groupIdHex: Self.primaryGroupId))
        center.seedDelivered(
            Self.makeDelivered("deleted-before", account: Self.secondaryAccount, groupIdHex: Self.secondaryGroupId))
        if someFilesStay {
            runtime.deleteAllLocalDataError = MarmotLocalDataDeletionError.runtimeInvalidated(
                underlying: FakeMarmotRuntimeError.unused)
        }

        await workspace.deleteAllData()

        #expect(center.deliveredRequests.isEmpty)
    }

    /// The profile and its chats are still there then.
    @Test func aDeletionThatFailsKeepsTheNotifications() async throws {
        let (runtime, workspace, center, _) = await Self.makeWorkspace()
        center.seedDelivered(
            Self.makeDelivered("kept", account: Self.secondaryAccount, groupIdHex: Self.secondaryGroupId))
        runtime.removeAccountError = FakeMarmotRuntimeError.unused
        runtime.deleteAllLocalDataError = FakeMarmotRuntimeError.unused
        let account = try #require(
            workspace.accounts.first { $0.accountIdHex == Self.secondaryAccount.accountIdHex })

        await workspace.removeAccount(account)
        await workspace.deleteAllData()

        #expect(center.deliveredRequests.map(\.identifier) == ["kept"])
    }

    @Test func replySendsToExactInactiveAccountMarksReadAndKeepsOpenTapWorking() async {
        let (runtime, workspace, center, _) = await Self.makeWorkspace()
        let info = Self.makeUserInfo()
        let expectedToken = NotificationActionHandler.replyClientToken(
            accountIdHex: Self.secondaryAccount.accountIdHex,
            groupIdHex: Self.secondaryGroupId,
            messageIdHex: Self.targetMessageId,
            notificationKey: "notif-100",
            text: "On my way"
        )

        await center.simulateResponse(
            LocalNotificationResponse(
                notificationIdentifier: "notif-100",
                action: .reply(text: "  On my way \n"),
                userInfo: info
            )
        )

        #expect(
            runtime.recordedReplySubmissions
                == [
                    RecordedReplySubmission(
                        accountRef: Self.secondaryAccount.label,
                        groupIdHex: Self.secondaryGroupId,
                        targetMessageId: Self.targetMessageId,
                        text: "On my way",
                        clientToken: expectedToken
                    )
                ]
        )
        #expect(
            runtime.recordedMarkReadCalls
                == [
                    RecordedMarkReadCall(
                        accountRef: Self.secondaryAccount.label,
                        groupIdHex: Self.secondaryGroupId,
                        messageIdHex: Self.targetMessageId
                    )
                ]
        )
        #expect(workspace.activeAccountId == Self.primaryAccount.label)
        #expect(workspace.selection == .chat(Self.primaryGroupId))

        // Tapping the notification still opens the chat as before.
        await center.simulateResponse(
            LocalNotificationResponse(
                notificationIdentifier: "notif-100",
                action: .open,
                userInfo: info
            )
        )
        #expect(workspace.activeAccountId == Self.secondaryAccount.label)
        #expect(workspace.selection == .chat(Self.secondaryGroupId))
    }

    // MARK: - Stale, deleted, hidden, blocked, and revoked guards

    @Test func deletedMissingAndLocallyHiddenMessagesAreRejected() async throws {
        // Deleted message
        do {
            let (runtime, workspace, _, _) = await Self.makeWorkspace(
                snapshot: Self.makeSnapshot(deleted: true)
            )
            let handler = NotificationActionHandler(workspace: workspace)
            let replyOutcome = await handler.handle(
                LocalNotificationResponse(
                    notificationIdentifier: "n-del",
                    action: .reply(text: "hi"),
                    userInfo: Self.makeUserInfo(notificationKey: "n-del")
                )
            )
            let readOutcome = await handler.handle(
                LocalNotificationResponse(
                    notificationIdentifier: "n-del",
                    action: .markRead,
                    userInfo: Self.makeUserInfo(notificationKey: "n-del")
                )
            )
            #expect(replyOutcome == .rejectedUnavailableMessage)
            #expect(readOutcome == .rejectedUnavailableMessage)
            #expect(runtime.recordedReplySubmissions.isEmpty)
            #expect(runtime.recordedMarkReadCalls.isEmpty)
        }

        // Missing / expired message
        do {
            let (runtime, workspace, _, _) = await Self.makeWorkspace(
                snapshot: Self.makeSnapshot(includeMessage: false)
            )
            let handler = NotificationActionHandler(workspace: workspace)
            let outcome = await handler.handle(
                LocalNotificationResponse(
                    notificationIdentifier: "n-miss",
                    action: .reply(text: "hi"),
                    userInfo: Self.makeUserInfo(notificationKey: "n-miss")
                )
            )
            #expect(outcome == .rejectedUnavailableMessage)
            #expect(runtime.recordedReplySubmissions.isEmpty)
        }

        // Locally hidden ("Delete From This Device")
        do {
            let (runtime, workspace, _, _) = await Self.makeWorkspace()
            workspace.hideMessageLocally(
                accountId: Self.secondaryAccount.label,
                groupIdHex: Self.secondaryGroupId,
                messageIds: [Self.targetMessageId]
            )
            let handler = NotificationActionHandler(workspace: workspace)
            let outcome = await handler.handle(
                LocalNotificationResponse(
                    notificationIdentifier: "n-hidden",
                    action: .markRead,
                    userInfo: Self.makeUserInfo(notificationKey: "n-hidden")
                )
            )
            #expect(outcome == .rejectedUnavailableMessage)
            #expect(runtime.recordedMarkReadCalls.isEmpty)
        }
    }

    @Test func blockedSenderBlockedPeerAndUnreadableBlockListAreRejected() async {
        // Blocked sender on the target account (not the active account)
        do {
            let (runtime, workspace, _, _) = await Self.makeWorkspace()
            runtime.blockedUsersByAccountRef[Self.secondaryAccount.label] = [
                BlockedUserFfi(publicKey: Self.peerAccountIdHex, isPrivate: false, createdAtMs: 1)
            ]
            let handler = NotificationActionHandler(workspace: workspace)
            let outcome = await handler.handle(
                LocalNotificationResponse(
                    notificationIdentifier: "n-block",
                    action: .reply(text: "nope"),
                    userInfo: Self.makeUserInfo(notificationKey: "n-block")
                )
            )
            #expect(outcome == .rejectedBlocked)
            #expect(runtime.recordedReplySubmissions.isEmpty)
        }

        // Unreadable block list fails closed and surfaces the operational error.
        do {
            let (runtime, workspace, _, _) = await Self.makeWorkspace()
            runtime.getBlockedUsersError = MarmotKitError.BlockListUnavailable
            let handler = NotificationActionHandler(workspace: workspace)
            let outcome = await handler.handle(
                LocalNotificationResponse(
                    notificationIdentifier: "n-block-err",
                    action: .reply(text: "Hello?"),
                    userInfo: Self.makeUserInfo(notificationKey: "n-block-err")
                )
            )
            #expect(outcome == .failed)
            #expect(workspace.backgroundStatus == UserFacingError.message(for: MarmotKitError.BlockListUnavailable))
            #expect(runtime.recordedReplySubmissions.isEmpty)
            #expect(runtime.recordedMarkReadCalls.isEmpty)
        }
    }

    @Test func archivedPendingReadOnlyAndSignedOutTargetsAreRejected() async {
        // Pending invite
        do {
            let (runtime, workspace, _, _) = await Self.makeWorkspace(
                snapshot: Self.makeSnapshot(pendingConfirmation: true)
            )
            let handler = NotificationActionHandler(workspace: workspace)
            #expect(
                await handler.handle(
                    LocalNotificationResponse(
                        notificationIdentifier: "n-pending",
                        action: .reply(text: "hi"),
                        userInfo: Self.makeUserInfo(notificationKey: "n-pending")
                    )
                ) == .rejectedUnavailableMessage
            )
            #expect(runtime.recordedReplySubmissions.isEmpty)
        }

        // Archived chat
        do {
            let (runtime, workspace, _, _) = await Self.makeWorkspace(
                snapshot: Self.makeSnapshot(archived: true)
            )
            let handler = NotificationActionHandler(workspace: workspace)
            #expect(
                await handler.handle(
                    LocalNotificationResponse(
                        notificationIdentifier: "n-archived",
                        action: .reply(text: "hi"),
                        userInfo: Self.makeUserInfo(notificationKey: "n-archived")
                    )
                ) == .rejectedUnavailableMessage
            )
            #expect(runtime.recordedReplySubmissions.isEmpty)
        }

        // Read-only / cannot send
        do {
            let (runtime, workspace, _, _) = await Self.makeWorkspace(
                snapshot: Self.makeSnapshot(canSend: false)
            )
            let handler = NotificationActionHandler(workspace: workspace)
            #expect(
                await handler.handle(
                    LocalNotificationResponse(
                        notificationIdentifier: "n-ro",
                        action: .reply(text: "hi"),
                        userInfo: Self.makeUserInfo(notificationKey: "n-ro")
                    )
                ) == .rejectedCannotSend
            )
            #expect(runtime.recordedReplySubmissions.isEmpty)
        }

        // Signed-out account + mismatched accountRef
        do {
            let signedOut = AccountSummaryFfi(
                label: Self.secondaryAccount.label,
                accountIdHex: Self.secondaryAccount.accountIdHex,
                localSigning: true,
                externalSigning: false,
                signedOut: true,
                running: false,
                unlinked: false
            )
            let (runtime, workspace, _, _) = await Self.makeWorkspace(
                accounts: [Self.primaryAccount, signedOut]
            )
            let handler = NotificationActionHandler(workspace: workspace)
            #expect(
                await handler.handle(
                    LocalNotificationResponse(
                        notificationIdentifier: "n-out",
                        action: .reply(text: "hi"),
                        userInfo: Self.makeUserInfo(notificationKey: "n-out")
                    )
                ) == .rejectedUnavailableAccount
            )
            #expect(
                await handler.handle(
                    LocalNotificationResponse(
                        notificationIdentifier: "n-mismatch",
                        action: .reply(text: "hi"),
                        userInfo: Self.makeUserInfo(
                            account: Self.primaryAccount,
                            accountRefOverride: Self.secondaryAccount.label,
                            notificationKey: "n-mismatch"
                        )
                    )
                ) == .rejectedUnavailableAccount
            )
            #expect(runtime.recordedReplySubmissions.isEmpty)
        }
    }

    // MARK: - Exact-once deduplication, cold launch, and error privacy

    @Test func repeatedAndOverlappingActionsExecuteExactlyOnce() async {
        let (runtime, workspace, _, _) = await Self.makeWorkspace()
        runtime.messageActionGateEnabled = true
        let handler = NotificationActionHandler(workspace: workspace)
        let response = LocalNotificationResponse(
            notificationIdentifier: "n-dup",
            action: .reply(text: "Got it"),
            userInfo: Self.makeUserInfo(notificationKey: "n-dup")
        )

        let first = Task { await handler.handle(response) }
        await runtime.messageActionGate.waitUntilReached()

        // Second overlapping delivery while the first is in flight is ignored immediately.
        let overlapping = await handler.handle(response)
        #expect(overlapping == .ignoredDuplicate)

        runtime.releaseMessageActionGate()
        let firstOutcome = await first.value
        #expect(firstOutcome == .succeeded)

        // Third delivery after completion is also ignored.
        let repeated = await handler.handle(response)
        #expect(repeated == .ignoredDuplicate)
        #expect(runtime.recordedReplySubmissions.count == 1)
    }

    @Test func preAdmittedClientTokenPreventsDuplicateSendAcrossRestart() async {
        let (runtime, workspace, center, _) = await Self.makeWorkspace()
        let token = NotificationActionHandler.replyClientToken(
            accountIdHex: Self.secondaryAccount.accountIdHex,
            groupIdHex: Self.secondaryGroupId,
            messageIdHex: Self.targetMessageId,
            notificationKey: "n-restart",
            text: "Already sent"
        )
        runtime.localSendStatuses[token] = .engineOwned(messageIdHex: "existing-reply")

        let handler = NotificationActionHandler(workspace: workspace)
        let outcome = await handler.handle(
            LocalNotificationResponse(
                notificationIdentifier: "n-restart",
                action: .reply(text: "Already sent"),
                userInfo: Self.makeUserInfo(notificationKey: "n-restart")
            )
        )
        #expect(outcome == .ignoredDuplicate)
        #expect(runtime.recordedReplySubmissions.isEmpty)
        #expect(
            runtime.recordedMarkReadCalls
                == [
                    RecordedMarkReadCall(
                        accountRef: Self.secondaryAccount.label,
                        groupIdHex: Self.secondaryGroupId,
                        messageIdHex: Self.targetMessageId
                    )
                ]
        )
        #expect(center.removedDeliveredIdentifiers.contains("n-restart"))

        // Whitespace-only reply is rejected without touching the runtime.
        let blankOutcome = await handler.handle(
            LocalNotificationResponse(
                notificationIdentifier: "n-blank",
                action: .reply(text: "   \n\t "),
                userInfo: Self.makeUserInfo(notificationKey: "n-blank")
            )
        )
        #expect(blankOutcome == .rejectedInvalidPayload)
        #expect(runtime.recordedReplySubmissions.isEmpty)
    }

    @Test func coldLaunchBootstrapQueuesBackgroundActionUntilReady() async {
        let runtime = FakeMarmotRuntime(accounts: [Self.primaryAccount, Self.secondaryAccount])
        runtime.groups = [
            Self.makeGroup(groupIdHex: Self.primaryGroupId, name: "Primary"),
            Self.makeGroup(groupIdHex: Self.secondaryGroupId, name: "Secondary"),
        ]
        runtime.conversationWindowInitialSnapshotsByAccountRef[Self.secondaryAccount.label] = [
            Self.secondaryGroupId: Self.makeSnapshot()
        ]
        let center = FakeLocalNotificationCenter(status: .authorized)
        let workspace = WorkspaceState(localNotificationCenter: center, clientFactory: { runtime })
        let router = NotificationResponseRouter(workspace: workspace) { nil }
        #expect(workspace.phase == .bootstrapping)

        let response = LocalNotificationResponse(
            notificationIdentifier: "n-boot",
            action: .markRead,
            userInfo: Self.makeUserInfo(notificationKey: "n-boot")
        )
        let routed = Task { await router.route(response) }
        await Task.yield()
        #expect(router.pendingActionCount == 1)
        #expect(runtime.recordedMarkReadCalls.isEmpty)

        await workspace.bootstrap()
        router.phaseDidChange()
        await routed.value

        #expect(router.pendingActionCount == 0)
        #expect(
            runtime.recordedMarkReadCalls
                == [
                    RecordedMarkReadCall(
                        accountRef: Self.secondaryAccount.label,
                        groupIdHex: Self.secondaryGroupId,
                        messageIdHex: Self.targetMessageId
                    )
                ]
        )
    }

    @Test func replyFailureSurfacesSanitizedErrorWithoutLeakingReplyText() async {
        let (runtime, workspace, _, _) = await Self.makeWorkspace()
        runtime.replyToMessageError = NSError(
            domain: "test.reply",
            code: 2,
            userInfo: [NSLocalizedDescriptionKey: "relay offline"]
        )
        let secretReply = "super-secret-reply-token-999"
        let handler = NotificationActionHandler(workspace: workspace)
        let outcome = await handler.handle(
            LocalNotificationResponse(
                notificationIdentifier: "n-fail",
                action: .reply(text: secretReply),
                userInfo: Self.makeUserInfo(notificationKey: "n-fail")
            )
        )

        #expect(outcome == .failed)
        #expect(workspace.backgroundStatus == "relay offline")
        #expect(workspace.backgroundStatus?.contains(secretReply) != true)
        #expect(workspace.lastError == nil)
    }

    @Test func accountUnlinkedWhileLookupSuspendedAbortsBeforeMutation() async {
        let (runtime, workspace, _, _) = await Self.makeWorkspace()
        let snapshotGate = AsyncFfiGate()
        snapshotGate.isEnabled = true
        let snapshot = Self.makeSnapshot()
        runtime.openConversationWindowHandler = { _, _, _, _ in
            await snapshotGate.passIfArmed()
            return FakeConversationWindowSubscription(initial: snapshot, updates: [])
        }

        let handler = NotificationActionHandler(workspace: workspace)
        let task = Task {
            await handler.handle(
                LocalNotificationResponse(
                    notificationIdentifier: "n-unlink",
                    action: .reply(text: "Still here?"),
                    userInfo: Self.makeUserInfo(notificationKey: "n-unlink")
                )
            )
        }

        await snapshotGate.waitUntilReached()
        workspace.accountRoster.markSignedOut(accountId: Self.secondaryAccount.label, unlinked: true)
        snapshotGate.release()

        let outcome = await task.value
        #expect(outcome == .rejectedUnavailableAccount)
        #expect(runtime.recordedReplySubmissions.isEmpty)
        #expect(runtime.recordedMarkReadCalls.isEmpty)
    }

    @Test func operationalLookupErrorSurfacesBackgroundStatusWhileMissingGroupRejectsSilently() async {
        // Operational timeout error during lookup must surface UserFacingError on backgroundStatus.
        do {
            let (runtime, workspace, _, _) = await Self.makeWorkspace()
            let timeoutError = MarmotKitError.AccountWorkerResponseTimedOut
            runtime.openConversationWindowHandler = { _, _, _, _ in
                throw timeoutError
            }
            let handler = NotificationActionHandler(workspace: workspace)
            let outcome = await handler.handle(
                LocalNotificationResponse(
                    notificationIdentifier: "n-timeout",
                    action: .reply(text: "Hello?"),
                    userInfo: Self.makeUserInfo(notificationKey: "n-timeout")
                )
            )
            #expect(outcome == .failed)
            #expect(workspace.backgroundStatus == UserFacingError.message(for: timeoutError))
            #expect(runtime.recordedReplySubmissions.isEmpty)
            #expect(runtime.recordedMarkReadCalls.isEmpty)
        }

        // Genuine missing group returns `.rejectedUnavailableMessage` without reporting an operational error.
        do {
            let (runtime, workspace, _, _) = await Self.makeWorkspace()
            runtime.openConversationWindowHandler = { _, _, _, _ in
                throw MarmotKitError.UnknownGroup(groupIdHex: Self.secondaryGroupId)
            }
            let handler = NotificationActionHandler(workspace: workspace)
            let outcome = await handler.handle(
                LocalNotificationResponse(
                    notificationIdentifier: "n-missing-group",
                    action: .reply(text: "Hello?"),
                    userInfo: Self.makeUserInfo(notificationKey: "n-missing-group")
                )
            )
            #expect(outcome == .rejectedUnavailableMessage)
            #expect(workspace.backgroundStatus == nil)
            #expect(runtime.recordedReplySubmissions.isEmpty)
        }
    }

    @Test func locallyHidingMessageWhileLookupSuspendedBlocksReplyBeforeSend() async {
        let (runtime, workspace, _, _) = await Self.makeWorkspace()
        let snapshotGate = AsyncFfiGate()
        snapshotGate.isEnabled = true
        let snapshot = Self.makeSnapshot()
        runtime.openConversationWindowHandler = { _, _, _, _ in
            await snapshotGate.passIfArmed()
            return FakeConversationWindowSubscription(initial: snapshot, updates: [])
        }

        let handler = NotificationActionHandler(workspace: workspace)
        let task = Task {
            await handler.handle(
                LocalNotificationResponse(
                    notificationIdentifier: "n-hide-race",
                    action: .reply(text: "Should not send"),
                    userInfo: Self.makeUserInfo(notificationKey: "n-hide-race")
                )
            )
        }

        await snapshotGate.waitUntilReached()
        workspace.hideMessageLocally(
            accountId: Self.secondaryAccount.label,
            groupIdHex: Self.secondaryGroupId,
            messageIds: [Self.targetMessageId]
        )
        snapshotGate.release()

        let outcome = await task.value
        #expect(outcome == .rejectedUnavailableMessage)
        #expect(runtime.recordedReplySubmissions.isEmpty)
        #expect(runtime.recordedMarkReadCalls.isEmpty)
    }

    @Test func markReadClearsManualUnreadReminderForTargetAccount() async {
        let (runtime, workspace, center, _) = await Self.makeWorkspace(
            snapshot: Self.makeSnapshot(manuallyMarkedUnread: true)
        )
        let handler = NotificationActionHandler(workspace: workspace)
        let outcome = await handler.handle(
            LocalNotificationResponse(
                notificationIdentifier: "n-manual-unread",
                action: .markRead,
                userInfo: Self.makeUserInfo(notificationKey: "n-manual-unread")
            )
        )
        #expect(outcome == .succeeded)
        #expect(runtime.recordedMarkReadCalls.count == 1)
        #expect(runtime.setChatManuallyUnreadCallCount == 1)
        #expect(runtime.lastManuallyUnreadValue == false)
        #expect(center.removedDeliveredIdentifiers.contains("n-manual-unread"))
    }

    @Test func failedReplyReadReconciliationSurfacesErrorAndRemainsRetryableWithoutDuplicateSend() async {
        let (runtime, workspace, center, _) = await Self.makeWorkspace()
        let transientError = MarmotKitError.Io(details: "disk busy")
        runtime.markTimelineMessageReadError = transientError

        let response = LocalNotificationResponse(
            notificationIdentifier: "n-read-retry",
            action: .reply(text: "On it"),
            userInfo: Self.makeUserInfo(notificationKey: "n-read-retry")
        )
        let handler = NotificationActionHandler(workspace: workspace)

        // First attempt sends the reply, fails read reconciliation, surfaces UserFacingError, and
        // does not dismiss the notification or mark the action completed.
        let firstOutcome = await handler.handle(response)
        #expect(firstOutcome == .failed)
        #expect(runtime.recordedReplySubmissions.count == 1)
        #expect(workspace.backgroundStatus == UserFacingError.message(for: transientError))
        #expect(!center.removedDeliveredIdentifiers.contains("n-read-retry"))

        // Simulate MDK durable admission on retry after transient storage error clears.
        let token = NotificationActionHandler.replyClientToken(
            accountIdHex: Self.secondaryAccount.accountIdHex,
            groupIdHex: Self.secondaryGroupId,
            messageIdHex: Self.targetMessageId,
            notificationKey: "n-read-retry",
            text: "On it"
        )
        runtime.localSendStatuses[token] = .engineOwned(messageIdHex: "reply-1")
        runtime.markTimelineMessageReadError = nil

        let retryOutcome = await handler.handle(response)
        #expect(retryOutcome == .ignoredDuplicate)
        #expect(runtime.recordedReplySubmissions.count == 1)
        #expect(runtime.recordedMarkReadCalls.count == 2)
        #expect(center.removedDeliveredIdentifiers.contains("n-read-retry"))
    }

    @Test func cancelledLookupCancelsSubscriptionWithoutSurfacingError() async {
        let (runtime, workspace, _, _) = await Self.makeWorkspace()
        let snapshotGate = AsyncFfiGate()
        snapshotGate.isEnabled = true
        let snapshot = Self.makeSnapshot()
        let subscription = FakeConversationWindowSubscription(initial: snapshot, updates: [])
        runtime.openConversationWindowHandler = { _, _, _, _ in
            await snapshotGate.passIfArmed()
            return subscription
        }

        let handler = NotificationActionHandler(workspace: workspace)
        let task = Task {
            await handler.handle(
                LocalNotificationResponse(
                    notificationIdentifier: "n-cancel",
                    action: .reply(text: "Cancelled reply"),
                    userInfo: Self.makeUserInfo(notificationKey: "n-cancel")
                )
            )
        }

        await snapshotGate.waitUntilReached()
        task.cancel()
        snapshotGate.release()

        let outcome = await task.value
        #expect(outcome == .failed)
        #expect(subscription.cancelled)
        #expect(workspace.backgroundStatus == nil)
        #expect(runtime.recordedReplySubmissions.isEmpty)
        #expect(runtime.recordedMarkReadCalls.isEmpty)
    }
}
