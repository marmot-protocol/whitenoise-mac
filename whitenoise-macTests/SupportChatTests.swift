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

    /// An existing support chat is the one the page opens, and leaving the page puts back the
    /// conversation that was open before.
    @Test func existingSupportChatIsFoundOpenedAndLeftAsFound() async throws {
        let (state, runtime, accountId) = try await Self.workspace()
        for chat in [
            Self.groupChat("project"),
            Self.directChat("someone-else", peer: String(repeating: "c", count: 64)),
            Self.directChat("support-dm"),
        ] {
            state.upsertChat(chat, forAccountId: accountId)
        }
        state.selectChat(try #require(state.chatItem(accountId: accountId, chatId: "project")))
        let source = SupportChatSource.workspace(state)
        let model = SupportChatViewModel(pubkey: Self.supportKey, runtime: runtime)

        await model.resolveContact()
        let chatId = try #require(model.supportChatId(from: source))
        #expect(chatId == "support-dm")
        #expect(model.shouldOpenAutomatically)
        model.open(chatId, from: source)

        #expect(state.selection == .chat("support-dm"))
        #expect(!model.shouldOpenAutomatically)
        #expect(runtime.startDirectConversationPeers.isEmpty)

        model.leave(from: source)
        #expect(state.selection == .chat("project"))
    }

    @Test(arguments: [false, true])
    func activityInAnotherSupportChatPreservesTheSelection(navigatesAway: Bool) async throws {
        let (state, runtime, accountId) = try await Self.workspace()
        let project = Self.groupChat("project")
        let first = Self.directChat("first-support", updatedAt: Date(timeIntervalSince1970: 100))
        state.upsertChat(project, forAccountId: accountId)
        state.upsertChat(first, forAccountId: accountId)
        state.selectChat(first)
        let source = SupportChatSource.workspace(state)
        let model = SupportChatViewModel(pubkey: Self.supportKey, runtime: runtime)
        await model.resolveContact()
        model.didShow(first.id)

        if navigatesAway { state.selectChat(project) }
        let second = Self.directChat("second-support", updatedAt: Date(timeIntervalSince1970: 200))
        state.upsertChat(second, forAccountId: accountId)
        let preferred = try #require(model.supportChatId(from: source))
        #expect(preferred == (navigatesAway ? second.id : first.id))
        #expect(!model.shouldOpenAutomatically)
        guard navigatesAway else { return }
        model.open(preferred, from: source)
        #expect(state.selection == .chat(preferred))
    }

    /// Start Chat is the consent to create it, through the app's ordinary direct-chat start. The
    /// new chat's row names no peer yet, and the page must still treat it as the support chat.
    @Test func startChatCreatesTheSupportChatThroughTheDirectChatStart() async throws {
        let (state, runtime, _) = try await Self.workspace()
        let source = SupportChatSource.workspace(state)
        let model = SupportChatViewModel(pubkey: Self.supportKey, runtime: runtime)
        await model.resolveContact()

        await model.start(from: source)

        #expect(runtime.startDirectConversationPeers == [Self.supportKey])
        #expect(state.selection == .chat("created-group"))
        #expect(model.supportChatId(from: source) == "created-group")
        #expect(!model.showsFailure)

        // The embedded transcript is the account scope's conversation for the started chat. Its
        // window must open, or the page sits on "Loading messages…" instead of the empty chat.
        let scope = AccountScope(account: try #require(state.activeAccount), runtime: runtime)
        let conversation = scope.selectConversation(groupIdHex: "created-group")
        #expect(await waitFor { conversation.snapshot != nil || conversation.error != nil })
        #expect(conversation.error == nil)
        #expect(conversation.snapshot?.messages.isEmpty == true)
        conversation.stop()

        let account = try #require(state.activeAccount)
        _ = state.removeChatFromList(chatId: "created-group", forAccountId: account.id)
        #expect(model.supportChatId(from: source) == nil)

        // An explicitly classified group must never become Support even if its ID was cached.
        state.upsertChat(Self.groupChat("created-group"), forAccountId: account.id)
        #expect(model.supportChatId(from: source) == nil)
    }

    @Test(arguments: [false, true])
    func aSelectionChangeDuringAFailedStartNeverMakesThatConversationSupport(leavesSupport: Bool) async throws {
        let (state, runtime, accountId) = try await Self.workspace()
        let project = Self.groupChat("project")
        state.upsertChat(project, forAccountId: accountId)
        let workspace = SupportChatSource.workspace(state)
        let model = SupportChatViewModel(pubkey: Self.supportKey, runtime: runtime)
        await model.resolveContact()
        let source = SupportChatSource(
            activeAccountId: workspace.activeAccountId, conversations: workspace.conversations,
            selectedChatId: workspace.selectedChatId, selectChat: workspace.selectChat,
            startDirectChat: { _, _ in
                if leavesSupport { model.leave(from: workspace) }
                state.selectChat(project)
                return nil
            })

        await model.start(from: source)

        #expect(state.selection == .chat(project.id))
        #expect(model.supportChatId(from: source) == nil)
        #expect(model.showsFailure == !leavesSupport)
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
