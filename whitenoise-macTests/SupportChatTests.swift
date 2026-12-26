//
//  SupportChatTests.swift
//  whitenoise-macTests
//
//  Settings → Support: finding, opening and starting the chat with White Noise Support.
//

import Foundation
import MarmotKit
import Testing

@testable import whitenoise_mac

@MainActor
struct SupportChatTests {
    private static let supportKey = "npub1support"
    /// What `FakeMarmotRuntime.normalizeMemberRef` answers for a reference it was not taught.
    nonisolated private static let supportAccountIdHex = "alice1234567890alice1234567890alice1234567890alice1234567890"

    private static func directChat(
        _ id: String,
        peer: String = supportAccountIdHex,
        updatedAt: Date = .now
    ) -> ChatItem {
        ChatItem(
            id: id,
            title: "White Noise Support",
            subtitle: "",
            preview: "",
            updatedAt: updatedAt,
            avatarSeed: peer,
            directPeerAccountIdHex: peer,
            pictureURL: nil,
            unreadCount: 0,
            isDirect: true
        )
    }

    private static func groupChat(_ id: String) -> ChatItem {
        ChatItem(
            id: id,
            title: "Project Room",
            subtitle: "",
            preview: "",
            updatedAt: .now,
            avatarSeed: id,
            pictureURL: nil,
            unreadCount: 0,
            isDirect: false,
            hasAuthoritativeConversationKind: true,
            isAuthoritativeGroup: true
        )
    }

    private static func workspace() async throws -> (WorkspaceState, FakeMarmotRuntime, String) {
        let runtime = FakeMarmotRuntime(accounts: [desktopAccount()])
        let state = WorkspaceState(clientFactory: { runtime })
        await state.bootstrap()
        return (state, runtime, try #require(state.activeAccountId))
    }

    /// Opening the page must not create the support chat or send anything: iOS creates it only on
    /// Start Chat. An archived support chat is opened where it is, not unarchived.
    @Test func openingSupportSelectsAnArchivedChatWithoutCreatingOrUnarchivingIt() async throws {
        let (state, runtime, accountId) = try await Self.workspace()
        let source = SupportChatSource.workspace(state)
        let model = SupportChatViewModel(pubkey: Self.supportKey, runtime: runtime)

        await model.resolveContact()
        #expect(model.contact?.accountIdHex == Self.supportAccountIdHex)
        #expect(model.supportChatId(from: source) == nil)
        #expect(runtime.startDirectConversationPeers.isEmpty)
        #expect(runtime.createdGroupMemberRefs.isEmpty)

        state.upsertArchivedChat(Self.directChat("archived-support"), forAccountId: accountId)
        let chatId = try #require(model.supportChatId(from: source))
        #expect(chatId == "archived-support")
        model.open(chatId, from: source)

        #expect(state.selection == .chat("archived-support"))
        #expect(runtime.archivedGroup == nil)
        #expect(runtime.startDirectConversationPeers.isEmpty)
        #expect(runtime.createdGroupMemberRefs.isEmpty)
    }

    @Test func startingAnUncachedArchivedSupportChatKeepsItOpenAfterTheNextSnapshot() async throws {
        let (state, runtime, accountId) = try await Self.workspace()
        let account = try #require(state.activeAccount)
        var direct = groupDetailsFixture(selfAccountIdHex: account.accountIdHex)
        direct.group.name = ""
        direct.group.archived = true
        direct.members.removeAll { !$0.isSelf && $0.memberIdHex != Self.supportAccountIdHex }
        runtime.installGroupDetails(direct)
        let chatId = direct.group.groupIdHex
        runtime.startDirectConversationReusedGroupId = chatId
        let source = SupportChatSource.workspace(state)
        let model = SupportChatViewModel(pubkey: Self.supportKey, runtime: runtime)
        await model.resolveContact()
        #expect(state.chatItem(accountId: accountId, chatId: chatId) == nil)

        await model.start(from: source)
        #expect(model.supportChatId(from: source) == chatId)
        #expect(state.archivedChatItem(accountId: accountId, chatId: chatId) != nil)
        #expect(state.selection == .chat(chatId))

        let snapshot = try await runtime.presentedChatList(accountRef: account.accountRef, includeArchived: true)
        await state.applyPresentedChatListSnapshot(snapshot, account: account)
        #expect(state.selection == .chat(chatId))
        let updated = try #require(state.archivedChatItem(accountId: accountId, chatId: chatId))
        #expect(updated.isDirect)
        #expect(updated.directPeerAccountIdHex == Self.supportAccountIdHex)
        #expect(model.supportChatId(from: source) == chatId)
        #expect(runtime.setGroupArchivedCallCount == 0)
    }

    @Test func visitingSupportLeavesTheChatDraftAndRecordingAloneUntilOpenChat() async throws {
        let (state, runtime, accountId) = try await Self.workspace()
        let project = Self.groupChat("project")
        state.upsertChat(project, forAccountId: accountId)
        state.selectChat(project)
        state.draftText = "Unsent message"
        state.isRecordingVoiceMessage = true
        state.upsertChat(Self.directChat("support-dm"), forAccountId: accountId)
        var mainWindowOpened = false
        let source = SupportChatSource.workspace(state, showMain: { mainWindowOpened = true })
        let model = SupportChatViewModel(pubkey: Self.supportKey, runtime: runtime)

        await model.resolveContact()
        let chatId = try #require(model.supportChatId(from: source))
        #expect(chatId == "support-dm")
        model.leave()
        #expect(state.selection == .chat(project.id))
        #expect(state.draftText == "Unsent message")
        #expect(state.isRecordingVoiceMessage)
        #expect(!mainWindowOpened)
        #expect(runtime.startDirectConversationPeers.isEmpty)

        model.open(chatId, from: source)
        #expect(mainWindowOpened)
        #expect(state.selection == .chat(chatId))
        #expect(runtime.startDirectConversationPeers.isEmpty)
    }

    enum NavigationDuringStart: CaseIterable {
        case leftSupport, selectedChat, openedGroupDraft, selectedMessage
    }

    @Test(arguments: NavigationDuringStart.allCases)
    func lateStartKeepsTheCreatedChatAndPreservesNewerNavigation(_ navigation: NavigationDuringStart) async throws {
        let (state, runtime, accountId) = try await Self.workspace()
        if navigation == .selectedChat || navigation == .selectedMessage {
            var initialChat = messageGroup()
            initialChat.groupIdHex = "initial"
            initialChat.name = "Initial conversation"
            runtime.installGroups([initialChat, messageGroup()])
            await state.reloadChats(forceFreshSnapshot: true)
            state.selectChat(try #require(state.chatItem(accountId: accountId, chatId: "initial")))
        } else {
            try #require(state.selection == nil)
        }
        var mainWindowOpened = false
        let source = SupportChatSource.workspace(state, showMain: { mainWindowOpened = true })
        let model = SupportChatViewModel(pubkey: Self.supportKey, runtime: runtime)
        await model.resolveContact()
        runtime.createGroupGateEnabled = true
        let pending = Task { await model.start(from: source) }
        defer { runtime.releaseCreateGroupGate() }
        try #require(await waitFor { runtime.didReachCreateGroupGate })
        switch navigation {
        case .leftSupport:
            model.leave()
        case .selectedChat:
            let project = try #require(state.chatItem(accountId: accountId, chatId: "group"))
            state.selectChat(project)
            try #require(state.selection == .chat(project.id))
        case .selectedMessage:
            let message = try #require(performanceMessageItems(count: 1, groupIdHex: "initial").first)
            state.beginMessageSelection(message)
            try #require(state.selectedTimelineMessageIds == [message.id])
        case .openedGroupDraft:
            state.showNewChat()
            let member = SupportChatViewModel.recipient(for: try #require(model.contact))
            state.newChatRecipients = [member]
            state.composeShowNameGroup()
            state.newChatName = "Project room"
        }

        let selection = state.selection
        runtime.releaseCreateGroupGate()
        await pending.value

        #expect(!mainWindowOpened)
        #expect(state.selection == selection)
        #expect(model.supportChatId(from: source) == "created-group")
        #expect(runtime.startDirectConversationPeers == [Self.supportKey])
        if navigation == .openedGroupDraft {
            #expect(state.isNewChatComposerVisible)
            #expect(state.composePane == .nameGroup)
            #expect(state.newChatRecipients.map(\.accountIdHex) == [Self.supportAccountIdHex])
            #expect(state.newChatName == "Project room")
        }
    }

    @Test func aLateSupportStartLeavesAnOngoingSidebarReloadToSelectItsInitialChat() async throws {
        let (state, runtime, _) = try await Self.workspace()
        runtime.installGroups([messageGroup()])
        let source = SupportChatSource.workspace(state)
        let model = SupportChatViewModel(pubkey: Self.supportKey, runtime: runtime)
        await model.resolveContact()

        runtime.createGroupGateEnabled = true
        let start = Task { await model.start(from: source) }
        defer { runtime.releaseCreateGroupGate() }
        try #require(await waitFor { runtime.didReachCreateGroupGate })
        model.leave()

        let reads = runtime.chatListSubscriptionCount
        runtime.presentedChatListGate.isEnabled = true
        let reload = Task { await state.reloadChats(forceFreshSnapshot: true) }
        defer { runtime.presentedChatListGate.release() }
        try #require(await waitFor { runtime.presentedChatListGate.didReach })
        // Only park this particular reload. A second read must be able to finish and fail the assertions.
        runtime.presentedChatListGate.isEnabled = false

        runtime.releaseCreateGroupGate()
        #expect(await waitFor { !model.isStarting })
        #expect(model.supportChatId(from: source) == "created-group")
        #expect(state.selection == nil)
        #expect(runtime.chatListSubscriptionCount == reads + 1)

        runtime.presentedChatListGate.release()
        await reload.value
        await start.value
        #expect(state.selection != nil)
    }

    /// Start Chat is the consent to create it, through the app's ordinary direct-chat start. The
    /// new chat's row names no peer yet, and the page must still treat it as the support chat.
    @Test func startChatCreatesTheSupportChatThroughTheDirectChatStart() async throws {
        let (state, runtime, _) = try await Self.workspace()
        var mainWindowOpened = false
        let source = SupportChatSource.workspace(state, showMain: { mainWindowOpened = true })
        let model = SupportChatViewModel(pubkey: Self.supportKey, runtime: runtime)
        await model.resolveContact()

        await model.start(from: source)

        #expect(runtime.startDirectConversationPeers == [Self.supportKey])
        #expect(mainWindowOpened)
        #expect(state.selection == .chat("created-group"))
        #expect(model.supportChatId(from: source) == "created-group")
        #expect(!model.showsFailure)

        // The newly selected chat can load its empty conversation in the main window.
        let scope = AccountScope(account: try #require(state.activeAccount), runtime: runtime)
        let conversation = scope.selectConversation(groupIdHex: "created-group")
        #expect(await waitFor { conversation.snapshot != nil || conversation.error != nil })
        #expect(conversation.error == nil)
        #expect(conversation.snapshot?.messages.isEmpty == true)
        conversation.stop()

        let account = try #require(state.activeAccount)
        state.setChats(state.activeChats.filter { $0.id != "created-group" }, forAccountId: account.id)
        #expect(model.supportChatId(from: source) == nil)

        // An explicitly classified group must never become Support even if its ID was cached.
        state.upsertChat(Self.groupChat("created-group"), forAccountId: account.id)
        #expect(model.supportChatId(from: source) == nil)
    }

    /// Until its row names the support account, the page knows the new chat by its id alone. That must not
    /// bring back one that is being left or has ended, which Start Chat then replaces.
    @Test(arguments: [(isBeingLeft: true, lifecycle: GroupLifecycle.active), (isBeingLeft: false, lifecycle: .ended)])
    func aNewChatThatCannotGoOnIsNotTheSupportChat(isBeingLeft: Bool, lifecycle: GroupLifecycle) async throws {
        let (state, runtime, accountId) = try await Self.workspace()
        let source = SupportChatSource.workspace(state)
        let model = SupportChatViewModel(pubkey: Self.supportKey, runtime: runtime)
        await model.resolveContact()
        await model.start(from: source)
        #expect(model.supportChatId(from: source) == "created-group")

        state.upsertChat(
            ChatItem(
                id: "created-group", title: "Unnamed group", subtitle: "", preview: "", updatedAt: .now,
                avatarSeed: "created-group", pictureURL: nil, unreadCount: 0, isDirect: true,
                leaveRequestPending: isBeingLeft, lifecycle: lifecycle),
            forAccountId: accountId)

        #expect(model.supportChatId(from: source) == nil)
    }

    @Test func aFailedStartFromAnEarlierVisitDoesNotShowAnAlertAfterReturning() async throws {
        let (state, runtime, _) = try await Self.workspace()
        let source = SupportChatSource.workspace(state)
        let model = SupportChatViewModel(pubkey: Self.supportKey, runtime: runtime)
        await model.resolveContact()
        runtime.missingKeyPackageAccountIdHexByMemberRef = [Self.supportKey: Self.supportAccountIdHex]
        runtime.createGroupGateEnabled = true
        let pending = Task { await model.start(from: source) }
        defer { runtime.releaseCreateGroupGate() }
        try #require(await waitFor { runtime.didReachCreateGroupGate })

        model.leave()
        runtime.releaseCreateGroupGate()
        await pending.value

        #expect(!model.showsFailure)
        #expect(model.supportChatId(from: source) == nil)
    }

    @Test func aFailedSupportStartKeepsItsInviteAndErrorOutOfNewChat() async throws {
        let (state, runtime, _) = try await Self.workspace()
        let model = SupportChatViewModel(pubkey: Self.supportKey, runtime: runtime)
        runtime.missingKeyPackageAccountIdHexByMemberRef = [Self.supportKey: Self.supportAccountIdHex]
        await model.resolveContact()
        state.showNewChat()
        state.newChatQuery = "another person"
        state.lastError = "Earlier lookup failed"

        await model.start(from: .workspace(state))

        #expect(model.showsFailure)
        #expect(state.newChatQuery == "another person")
        #expect(state.lastError == "Earlier lookup failed")
        #expect(state.visibleStartChatInvitePrompt == nil)
    }

    /// A build without a support account shows the links alone instead of a chat that cannot start.
    @Test func aBuildWithoutASupportKeyHasNoSupportChat() async throws {
        #expect(SupportContactBuildConfig.current(infoDictionary: [:]) == nil)
        #expect(
            SupportContactBuildConfig.current(
                infoDictionary: [SupportContactBuildConfig.infoDictionaryKey: "$(WN_SUPPORT_PUBKEY)"]) == nil)

        let runtime = FakeMarmotRuntime(accounts: [desktopAccount()])
        let model = SupportChatViewModel(pubkey: nil, runtime: runtime)
        await model.resolveContact()

        #expect(model.isUnavailable)
        #expect(model.contact == nil)
    }
}
