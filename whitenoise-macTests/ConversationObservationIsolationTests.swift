import AppKit
import SwiftUI
import Testing

@testable import whitenoise_mac

@Suite(.serialized)
struct ConversationObservationIsolationTests {
    private final class BodyCounter {
        var count = 0
    }

    private struct BodyCountProbe: View {
        let counter: BodyCounter

        var body: some View {
            let _ = { counter.count += 1 }()
            Color.clear.frame(width: 40, height: 20)
        }
    }

    private struct ParentIsolationHost<Content: View>: View {
        let counter: BodyCounter
        let content: () -> Content

        var body: some View {
            let _ = { counter.count += 1 }()
            content()
        }
    }

    @MainActor
    @Test func conversationMessageRowUsesExplicitIsDirectInsteadOfWorkspaceSelectedChat() async throws {
        let workspace = WorkspaceState.preview()
        let account = try #require(workspace.activeAccount)
        let directChat = ChatItem(
            id: "direct-chat",
            title: "Margaret",
            subtitle: "",
            preview: "",
            updatedAt: nil,
            avatarSeed: "margaret",
            pictureURL: nil,
            unreadCount: 0,
            isDirect: true,
            pendingConfirmation: false,
            selfMembership: .member
        )
        let groupChat = ChatItem(
            id: "group-chat",
            title: "Design",
            subtitle: "",
            preview: "",
            updatedAt: nil,
            avatarSeed: "design",
            pictureURL: nil,
            unreadCount: 0,
            isDirect: false,
            pendingConfirmation: false,
            selfMembership: .member
        )
        workspace.setChats([directChat, groupChat], forAccountId: account.id)

        let incoming = MessageItem(
            id: "incoming-msg",
            senderName: "Margaret",
            body: "Ship the patch",
            sentAt: Date(timeIntervalSince1970: 1_800_000_000),
            isOutgoing: false
        )
        let safetyModel = GroupSafetyViewModel(
            accountRef: account.accountRef,
            groupIdHex: groupChat.id,
            runtime: FakeMarmotRuntime(accounts: [])
        )
        let conversationModel = ConversationViewModel(
            account: account,
            groupIdHex: groupChat.id,
            runtime: FakeMarmotRuntime(accounts: [])
        )

        // Even when workspace.selectedChat is a DM, passing isDirect: false renders group sender chrome.
        workspace.selectChat(directChat)
        let groupRowHost = HostedViewWindow(
            ConversationMessageRow(
                message: incoming,
                safetyModel: safetyModel,
                conversationModel: conversationModel,
                isDirect: false,
                directPeerAccountIdHex: nil,
                showsDebugMetadata: false,
                agentActions: .inert,
                onOpenImageGallery: { _ in },
                onNavigateToMessage: { _ in }
            )
            .frame(width: 520)
            .environment(workspace),
            size: CGSize(width: 560, height: 140)
        )
        defer { groupRowHost.close() }
        let groupRep = try #require(await groupRowHost.steadyDrawing())
        #expect(DrawnText.contains("Margaret", in: groupRep))

        // Conversely, when workspace.selectedChat is a group, passing isDirect: true hides sender chrome.
        workspace.selectChat(groupChat)
        let directRowHost = HostedViewWindow(
            ConversationMessageRow(
                message: incoming,
                safetyModel: safetyModel,
                conversationModel: conversationModel,
                isDirect: true,
                directPeerAccountIdHex: incoming.senderAccountIdHex,
                showsDebugMetadata: false,
                agentActions: .inert,
                onOpenImageGallery: { _ in },
                onNavigateToMessage: { _ in }
            )
            .frame(width: 520)
            .environment(workspace),
            size: CGSize(width: 560, height: 140)
        )
        defer { directRowHost.close() }
        let directRep = try #require(await directRowHost.steadyDrawing())
        #expect(!DrawnText.contains("Margaret", in: directRep))

        // A direct chat that lost its third member still names that person's messages, so they
        // never read as the remaining peer's.
        let formerMemberRowHost = HostedViewWindow(
            ConversationMessageRow(
                message: incoming,
                safetyModel: safetyModel,
                conversationModel: conversationModel,
                isDirect: true,
                directPeerAccountIdHex: "remaining-peer",
                showsDebugMetadata: false,
                agentActions: .inert,
                onOpenImageGallery: { _ in },
                onNavigateToMessage: { _ in }
            )
            .frame(width: 520)
            .environment(workspace),
            size: CGSize(width: 560, height: 140)
        )
        defer { formerMemberRowHost.close() }
        let formerMemberRep = try #require(await formerMemberRowHost.steadyDrawing())
        #expect(DrawnText.contains("Margaret", in: formerMemberRep))
    }

    @MainActor
    @Test func transcriptRowContextAndSenderIdentityTrackIsDirectValue() {
        let groupContext = TranscriptRowContext(
            canVoteInPolls: true,
            showsDebugMetadata: false,
            isSelectionMode: false,
            localeIdentifier: "en",
            referenceDay: 0,
            isDirect: false
        )
        let directContext = TranscriptRowContext(
            canVoteInPolls: true,
            showsDebugMetadata: false,
            isSelectionMode: false,
            localeIdentifier: "en",
            referenceDay: 0,
            isDirect: true
        )
        #expect(groupContext != directContext)
        // The peer decides which rows carry a name line, so learning it re-measures them.
        var resolvedContext = directContext
        resolvedContext.directPeerAccountIdHex = "alice"
        #expect(resolvedContext != directContext)

        let incoming = MessageItem(
            id: "incoming",
            senderAccountIdHex: "alice",
            senderName: "Alice",
            body: "Hi",
            sentAt: Date(timeIntervalSince1970: 1_800_000_000),
            isOutgoing: false
        )
        let outgoing = MessageItem(
            id: "outgoing",
            senderName: "Me",
            body: "Hey",
            sentAt: Date(timeIntervalSince1970: 1_800_000_000),
            isOutgoing: true
        )
        #expect(MessageBubble.showsSenderIdentity(for: incoming, isDirect: false, directPeerAccountIdHex: "alice"))
        #expect(!MessageBubble.showsSenderIdentity(for: incoming, isDirect: true, directPeerAccountIdHex: "alice"))
        #expect(!MessageBubble.showsSenderIdentity(for: outgoing, isDirect: false, directPeerAccountIdHex: "alice"))
        #expect(!MessageBubble.showsSenderIdentity(for: outgoing, isDirect: true, directPeerAccountIdHex: "alice"))
    }

    @MainActor
    @Test func conversationSearchCommandModifierIsolatesSelectionNotificationsFromWrappedView() async throws {
        let account = AccountItem.samples[0]
        let searchModel = ConversationSearchViewModel(
            runtime: FakeMarmotRuntime(accounts: []),
            accountRef: account.accountRef,
            groupIdHex: "group-1"
        )
        let counter = BodyCounter()
        let host = HostedViewWindow(
            BodyCountProbe(counter: counter)
                .modifier(
                    ConversationSearchCommandModifier(
                        accountID: account.id,
                        chatID: "group-1",
                        model: searchModel,
                        open: {},
                        useSelectionForFind: { _ in }
                    )
                ),
            size: CGSize(width: 200, height: 80)
        )
        defer { host.close() }
        #expect(await host.settle { counter.count == 1 })

        let textView = NSTextView()
        NotificationCenter.default.post(name: NSTextView.didChangeSelectionNotification, object: textView)
        NotificationCenter.default.post(name: NSText.didBeginEditingNotification, object: textView)
        NotificationCenter.default.post(name: NSText.didEndEditingNotification, object: textView)
        NotificationCenter.default.post(name: NSWindow.didBecomeKeyNotification, object: host.window)

        await Self.flushLayout(in: host)

        #expect(
            counter.count == 1,
            "AppKit selection/focus notifications must update the modifier alone, never its wrapped content view"
        )
    }

    @MainActor
    @Test func conversationComposerControlsIsolatesTypingAndVoiceRecordingFromParentView() async throws {
        let workspace = WorkspaceState.preview()
        let account = try #require(workspace.activeAccount)
        let chat = try #require(workspace.activeChats.first)
        workspace.selectChat(chat)

        let runtime = FakeMarmotRuntime(accounts: [])
        let model = ConversationViewModel(account: account, groupIdHex: chat.id, runtime: runtime)
        let avatarAssets = AvatarAssetStore(accountRef: account.accountRef, runtime: runtime)
        let focusRequester = ComposerFocusRequester()
        let counter = BodyCounter()

        let host = HostedViewWindow(
            ParentIsolationHost(counter: counter) {
                ConversationComposerControls(
                    workspace: workspace,
                    chat: chat,
                    model: model,
                    avatarAssets: avatarAssets,
                    canUseComposer: true,
                    isBlockedDirectPeer: false,
                    composerFocusRequester: focusRequester,
                    attachmentRejections: .constant(nil),
                    onAttachFiles: {},
                    onCreatePoll: {},
                    onStageMediaAttachments: { _ in },
                    onJumpToNewest: {}
                )
                .frame(width: 520)
            }
            .environment(workspace),
            size: CGSize(width: 560, height: 140)
        )
        defer { host.close() }
        #expect(await host.settle { counter.count == 1 })

        workspace.draftText = "Typing check"
        let renderedDraft = await host.settleDrawing { DrawnText.contains("Typing check", in: $0) }
        #expect(renderedDraft != nil, "ConversationComposerControls must re-render to display updated draft text")
        #expect(
            counter.count == 1,
            "Draft edits must not invalidate the parent of ConversationComposerControls"
        )

        workspace.voiceRecordingSamples = [0.2, 0.6, 0.9]
        workspace.voiceRecordingDurationSeconds = 3
        focusRequester.request()
        await Self.flushLayout(in: host)

        #expect(
            counter.count == 1,
            "Voice meter ticks and focus requests must not invalidate the parent of ConversationComposerControls"
        )
    }

    @MainActor
    @Test func globalSearchVisibleChatsObserverSyncsActiveSearchWithoutInvalidatingParentView() async throws {
        let workspace = WorkspaceState.preview()
        let account = try #require(workspace.activeAccount)
        let firstChat = try #require(workspace.activeChats.first)
        let secondChat = try #require(workspace.activeChats.first { $0.id != firstChat.id })

        let hit = GlobalMessageSearchResult(
            messageId: "m1",
            groupId: firstChat.id,
            chatTitle: firstChat.title,
            senderName: "Alice",
            timelineAt: 1_700_000_000,
            snippet: GlobalMessageSearchSnippet(leading: "", match: "release", trailing: "")
        )
        var runnerCalls = 0
        let search = SidebarGlobalSearchViewModel(
            debounce: .zero,
            resultsRunner: { _, _ in
                runnerCalls += 1
                return [hit]
            }
        )
        let counter = BodyCounter()

        let host = HostedViewWindow(
            ParentIsolationHost(counter: counter) {
                GlobalSearchVisibleChatsObserver(workspace: workspace, globalSearch: search)
            },
            size: CGSize(width: 120, height: 60)
        )
        defer { host.close() }
        #expect(await host.settle { counter.count == 1 })

        // Mutating an active chat while global search is inactive must neither run search nor invalidate the parent.
        let bumpedSecond = ChatItem(
            id: secondChat.id,
            title: secondChat.title,
            subtitle: secondChat.subtitle,
            preview: "Fresh preview",
            updatedAt: Date(timeIntervalSince1970: 1_800_000_500),
            avatarSeed: secondChat.avatarSeed,
            pictureURL: secondChat.pictureURL,
            unreadCount: secondChat.unreadCount + 1,
            isDirect: secondChat.isDirect,
            pendingConfirmation: secondChat.pendingConfirmation,
            selfMembership: secondChat.selfMembership
        )
        workspace.setChat(bumpedSecond, forAccountId: account.id)
        await Self.flushLayout(in: host)
        #expect(counter.count == 1)
        #expect(runnerCalls == 0)

        // Activate search and verify initial run.
        search.activate(initialQuery: "release")
        #expect(await host.settle { !search.isSearching && runnerCalls == 1 })
        #expect(counter.count == 1)

        // Updating a chat row without changing active chat membership keeps search results untouched.
        let reorderedSecond = ChatItem(
            id: secondChat.id,
            title: secondChat.title,
            subtitle: secondChat.subtitle,
            preview: "Another preview",
            updatedAt: Date(timeIntervalSince1970: 1_800_000_600),
            avatarSeed: secondChat.avatarSeed,
            pictureURL: secondChat.pictureURL,
            unreadCount: secondChat.unreadCount + 2,
            isDirect: secondChat.isDirect,
            pendingConfirmation: secondChat.pendingConfirmation,
            selfMembership: secondChat.selfMembership
        )
        workspace.setChat(reorderedSecond, forAccountId: account.id)
        await Self.flushLayout(in: host)
        #expect(runnerCalls == 1)
        #expect(counter.count == 1)

        // Removing an active chat invalidates and re-runs active search without invalidating the parent.
        workspace.setChats(workspace.activeChats.filter { $0.id != secondChat.id }, forAccountId: account.id)
        #expect(await host.settle { !search.isSearching && runnerCalls == 2 })
        #expect(counter.count == 1)

        // Dismiss, restore the chat while inactive, reopen search, and remove it again: must re-run.
        search.dismiss()
        #expect(await host.settle { !search.isActive })
        workspace.setChat(secondChat, forAccountId: account.id)
        await Self.flushLayout(in: host)

        search.activate(initialQuery: "release")
        #expect(await host.settle { !search.isSearching && runnerCalls == 3 })

        workspace.setChats(workspace.activeChats.filter { $0.id != secondChat.id }, forAccountId: account.id)
        #expect(await host.settle { !search.isSearching && runnerCalls == 4 })
        #expect(counter.count == 1)
    }

    /// The open conversation is drawn from `selectedChat`, so another chat's message must not reach it.
    @MainActor
    @Test func selectedChatChangesOnlyWithThatChat() throws {
        let workspace = WorkspaceState.preview()
        let accountId = try #require(workspace.activeAccountId)
        let chats = workspace.activeChats
        let open = try #require(workspace.selectedChat)
        var other = try #require(chats.first { $0.id != open.id })
        other.title = "Renamed elsewhere"
        var renamed = open
        renamed.title = "Renamed"

        #expect(!Self.changes(workspace.selectedChat) { workspace.setChat(other, forAccountId: accountId) })
        #expect(!Self.changes(workspace.selectedChat) { workspace.setChats(chats, forAccountId: accountId) })
        #expect(Self.changes(workspace.selectedChat) { workspace.setChat(renamed, forAccountId: accountId) })
        #expect(workspace.selectedChat?.title == "Renamed")
        #expect(Self.changes(workspace.selectedChat) { workspace.removeChats(forAccountId: accountId) })
        #expect(workspace.selectedChat == nil)
        #expect(Self.changes(workspace.selectedChat) { workspace.setArchivedChats([renamed], forAccountId: accountId) })
        #expect(workspace.selectedChat == renamed)
    }

    /// Every name that arrives draws all chats again, mostly with nothing to change.
    @MainActor
    @Test func chatsDrawnAgainWithoutAChangeTellNobody() throws {
        let workspace = WorkspaceState.preview()
        let accountId = try #require(workspace.activeAccountId)
        let chats = workspace.activeChats

        #expect(!Self.changes(workspace.activeChats) { workspace.setChats(chats, forAccountId: accountId) })
        #expect(Self.changes(workspace.activeChats) { workspace.setChats([], forAccountId: accountId) })
    }

    /// Archiving changes nothing about the chat itself, so the menu has to follow the archive.
    @MainActor
    @Test func conversationMenuFollowsAChatOutOfTheArchive() throws {
        let workspace = WorkspaceState.preview()
        let accountId = try #require(workspace.activeAccountId)
        let chat = try #require(workspace.selectedChat)
        workspace.setArchivedChats([chat], forAccountId: accountId)
        let menu = ConversationMenuItems(
            messenger: MessengerCommandContext(
                workspace: workspace, accountID: accountId, isMessengerWindowTarget: { true }),
            conversation: nil, chat: chat, locale: Locale(identifier: "en"), endingGroupIDs: []
        )

        #expect(!Self.changes(menu.body) { workspace.setArchivedChats([chat], forAccountId: accountId) })
        #expect(Self.changes(menu.body) { workspace.setArchivedChats([], forAccountId: accountId) })
    }

    /// Whether whoever reads `value` is told about `change`.
    @MainActor
    private static func changes<Value>(_ value: @autoclosure () -> Value, when change: () -> Void) -> Bool {
        let told = ObservationInvalidationFlag()
        withObservationTracking {
            _ = value()
        } onChange: {
            told.markInvalidated()
        }
        change()
        return told.value
    }

    @MainActor
    @Test func productScreenAnalyticsObserverIsolatesSelectedChatUpdatesFromParentView() async throws {
        let workspace = WorkspaceState.preview()
        let account = try #require(workspace.activeAccount)
        let chat = try #require(workspace.activeChats.first)
        workspace.selectChat(chat)

        let session = SessionState()
        let counter = BodyCounter()
        let host = HostedViewWindow(
            ParentIsolationHost(counter: counter) {
                ProductScreenAnalyticsObserver(
                    workspace: workspace,
                    session: session,
                    isShowingSettings: false
                )
            },
            size: CGSize(width: 120, height: 60)
        )
        defer { host.close() }
        #expect(await host.settle { counter.count == 1 })

        var updated = chat
        updated.title = "Renamed"
        workspace.setChat(updated, forAccountId: account.id)
        #expect(workspace.selectedChat == updated)
        await Self.flushLayout(in: host)

        #expect(
            counter.count == 1,
            "ProductScreenAnalyticsObserver must isolate selectedChat updates from its parent view"
        )
    }

    @MainActor
    private static func flushLayout(in host: HostedViewWindow) async {
        for _ in 0..<3 {
            await Task.yield()
            host.window.contentView?.layoutSubtreeIfNeeded()
        }
    }

    @Test func messengerShellBodyDoesNotObserveActiveChatsOrSelectedChat() throws {
        let shell = SourceContract.strippingCommentLines(try SourceContract.declaration("MessengerShellView"))
        #expect(!shell.contains("workspace.activeChats"))
        #expect(!shell.contains("workspace.selectedChat"))
    }

    @Test func conversationViewBodyIsolatesComposerAndFindSelectionState() throws {
        let conversation = SourceContract.strippingCommentLines(try SourceContract.declaration("ConversationView"))
        #expect(!conversation.contains("var composerControls"))
        #expect(!conversation.contains("draftText"))
        #expect(!conversation.contains("voiceRecordingSamples"))
        #expect(!conversation.contains("voiceRecordingDurationSeconds"))
        #expect(!conversation.contains("findSelectionRevision"))
        #expect(!conversation.contains("didChangeSelectionNotification"))
        #expect(!conversation.contains("didBeginEditingNotification"))
        #expect(!conversation.contains("didEndEditingNotification"))
        #expect(!conversation.contains("didBecomeKeyNotification"))
    }

    @Test func messageRowAndBubbleDoNotReadWorkspaceSelectedChat() throws {
        for typeName in [
            "ConversationMessageRow",
            "MessageBubble",
        ] {
            let declaration = SourceContract.strippingCommentLines(try SourceContract.declaration(typeName))
            #expect(!declaration.contains("workspace.selectedChat"), "\(typeName) must not read workspace.selectedChat")
        }
    }
}
