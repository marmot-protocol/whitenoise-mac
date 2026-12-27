//
//  DirectChatChooserTests.swift
//  whitenoise-macTests
//
//  The New chat chooser that offers an existing direct chat or another one.
//

import Foundation
import MarmotKit
import Testing

@testable import whitenoise_mac

@MainActor
struct DirectChatChooserTests {
    nonisolated private static let peer = String(repeating: "b", count: 64)
    private static let other = String(repeating: "c", count: 64)

    private static func chat(
        _ id: String,
        peer: String? = DirectChatChooserTests.peer,
        isDirect: Bool = true,
        updatedAt: Date? = .now,
        theyLeft: Bool = false,
        youAreLeaving: Bool = false,
        selfMembership: ChatSelfMembership = .member,
        lifecycle: GroupLifecycle = .active
    ) -> ChatItem {
        ChatItem(
            id: id,
            title: "Bob",
            subtitle: "",
            preview: "",
            updatedAt: updatedAt,
            avatarSeed: id,
            directPeerAccountIdHex: peer,
            pictureURL: nil,
            unreadCount: 0,
            isDirect: isDirect,
            // How MarmotKit classifies an unnamed chat with only one person left in it.
            isAuthoritativeGroup: theyLeft,
            leaveRequestPending: youAreLeaving,
            selfMembership: selfMembership,
            lifecycle: lifecycle
        )
    }

    private static func recipient(accountIdHex: String = peer) -> NewChatRecipient {
        NewChatRecipient(
            sourceQuery: "",
            memberRef: "npub1bob",
            accountIdHex: accountIdHex,
            npub: "npub1bob",
            displayName: "Bob",
            pictureURL: nil
        )
    }

    /// Records what the chooser asked the workspace to do.
    private final class Recorder {
        var opened: [String] = []
        var startedFirst: [String] = []
        var started: [String] = []
        /// The account each start was bound to, in call order.
        var startedUnder: [String?] = []
        /// What the source reports as the active account; a test changes it to simulate a switch.
        var activeAccountId: String? = "account-a"
        /// Every call in order, so a test can assert that unarchiving happened before opening.
        var events: [String] = []
    }

    private static func source(
        active: [ChatItem],
        archived: [ChatItem] = [],
        recorder: Recorder
    ) -> DirectChatChooserSource {
        DirectChatChooserSource(
            activeAccountId: { recorder.activeAccountId },
            conversations: { (active, archived) },
            open: { choice in
                if choice.isArchived { recorder.events.append("unarchived \(choice.id)") }
                recorder.opened.append(choice.id)
                recorder.events.append("opened \(choice.id)")
            },
            startFirst: { recipient, accountId in
                recorder.startedFirst.append(recipient.accountIdHex)
                recorder.startedUnder.append(accountId)
            },
            startNew: { recipient, accountId in
                recorder.started.append(recipient.accountIdHex)
                recorder.startedUnder.append(accountId)
            }
        )
    }

    /// The chats MarmotKit itself would go on with (`select_reusable_direct_conversation`).
    @Test func offersOnlyDirectChatsYouCanGoOnWithThatPersonIn() {
        let now = Date.now
        let choices = DirectChatChoices.existing(
            withPeer: Self.peer.uppercased(),
            active: [
                Self.chat("older", updatedAt: now.addingTimeInterval(-60)),
                Self.chat("group", peer: nil, isDirect: false),
                Self.chat("someone-else", peer: Self.other),
                Self.chat("left", selfMembership: .left),
                Self.chat("leaving", youAreLeaving: true),
                Self.chat("they-left", theyLeft: true),
                Self.chat("ended", lifecycle: .ended),
                Self.chat("newest", updatedAt: now),
            ],
            archived: [Self.chat("archived", updatedAt: now.addingTimeInterval(-3_600))]
        )

        #expect(choices.map(\.id) == ["newest", "older", "archived"])
        #expect(choices.map(\.isArchived) == [false, false, true])
    }

    @Test func withNoExistingChatThePersonGetsANewOneWithoutAsking() async {
        let recorder = Recorder()
        let model = DirectChatChooserViewModel()

        model.choose(Self.recipient(), from: Self.source(active: [], recorder: recorder))

        #expect(model.presentation == nil)
        #expect(await waitFor { !recorder.startedFirst.isEmpty })
        #expect(recorder.startedFirst == [Self.peer])
        #expect(recorder.started.isEmpty)
    }

    /// MarmotKit can hold a direct chat the list does not show: one from an attempt that timed out,
    /// or any chat before the list has loaded. Founding a group instead gave the person a second chat.
    @Test func aFirstDirectChatOpensTheOneMarmotKitAlreadyHolds() async {
        let runtime = FakeMarmotRuntime(accounts: [desktopAccount()])
        runtime.startDirectConversationReusedGroupId = "held-by-marmotkit"
        let state = WorkspaceState(clientFactory: { runtime })
        await state.bootstrap()

        DirectChatChooserViewModel().choose(Self.recipient(), from: .workspace(state))

        #expect(await waitFor { state.selection == .chat("held-by-marmotkit") })
        #expect(runtime.createGroupAttempts.isEmpty)
    }

    /// Their old chat keeps their name and picture, but nobody there reads what you write.
    @Test func messagingSomeoneWhoLeftTheirDirectChatStartsANewOne() async throws {
        let account = desktopAccount()
        let runtime = FakeMarmotRuntime(accounts: [account])
        runtime.installDirectGroup(
            directGroup(), selfAccountIdHex: account.accountIdHex, otherAccountIdHex: Self.peer,
            otherDisplayName: "Bob",
            otherProfile: UserProfileMetadataFfi(
                name: "bob", displayName: "Bob", about: nil, picture: nil, nip05: nil, lud16: nil))
        await WorkspaceState(clientFactory: { runtime }).bootstrap()
        // Bob leaves, and the app is opened again.
        runtime.installGroupDetailsRecord(
            GroupDetailsFfi(
                group: directGroup(), members: [soleRemainingSelfMember(accountIdHex: account.accountIdHex)]))
        let state = WorkspaceState(clientFactory: { runtime })
        await state.bootstrap()
        #expect(await waitFor { state.activeChats.first?.title == "Bob" })

        await state.messageContact(Self.recipient())

        #expect(runtime.startDirectConversationPeers == ["npub1bob"])
        #expect(state.selection == .chat("created-group"))
    }

    @Test func anExistingChatIsOfferedAlongsideANewOne() async throws {
        let recorder = Recorder()
        let model = DirectChatChooserViewModel()
        let source = Self.source(active: [Self.chat("dm")], recorder: recorder)

        model.choose(Self.recipient(), from: source)
        let presentation = try #require(model.presentation)
        #expect(presentation.choices.map(\.id) == ["dm"])
        #expect(recorder.started.isEmpty)

        await model.startNew(from: source)
        #expect(model.presentation == nil)
        #expect(recorder.started == [Self.peer])
        #expect(recorder.opened.isEmpty)
    }

    @Test func pickingAnExistingChatOpensItInsteadOfCreatingOne() async throws {
        let recorder = Recorder()
        let model = DirectChatChooserViewModel()
        let source = Self.source(active: [Self.chat("dm")], recorder: recorder)

        model.choose(Self.recipient(), from: source)
        let choice = try #require(model.presentation?.choices.first)
        await model.open(choice, from: source)

        #expect(model.presentation == nil)
        #expect(recorder.opened == ["dm"])
        #expect(recorder.events == ["opened dm"])
        #expect(recorder.started.isEmpty)
    }

    @Test func pickingAnArchivedChatUnarchivesItBeforeOpeningIt() async throws {
        let recorder = Recorder()
        let model = DirectChatChooserViewModel()
        let source = Self.source(active: [], archived: [Self.chat("archived")], recorder: recorder)

        model.choose(Self.recipient(), from: source)
        let choice = try #require(model.presentation?.choices.first)
        #expect(choice.isArchived)
        await model.open(choice, from: source)

        #expect(recorder.events == ["unarchived archived", "opened archived"])
        #expect(recorder.started.isEmpty)
    }

    /// The workspace side of the same choice: the chat really leaves the archive, the way the
    /// group composer's reuse path does, before it is selected.
    @Test func theWorkspaceSourceUnarchivesAnArchivedChatBeforeSelectingIt() async throws {
        let account = desktopAccount()
        let runtime = FakeMarmotRuntime(accounts: [account])
        var archived = directGroup()
        archived.archived = true
        runtime.installGroups([archived])
        let state = WorkspaceState(clientFactory: { runtime })

        await state.bootstrap()
        let chat = try #require(state.archivedChats.first { $0.id == "direct-group" })
        await DirectChatChooserSource.workspace(state).open(DirectChatChoice(chat: chat, isArchived: true))

        #expect(runtime.archivedGroup == ArchivedGroup(groupIdHex: "direct-group", archived: false))
        #expect(state.archivedChats.isEmpty)
        #expect(state.activeChats.contains { $0.id == "direct-group" })
        #expect(state.selection == .chat("direct-group"))
    }

    /// Start New runs in a task the view launches after the sheet is up. An account switch in
    /// between must not move the new chat to the account switched to.
    @Test func startNewIsBoundToTheAccountTheChooserOpenedUnder() async throws {
        let recorder = Recorder()
        let model = DirectChatChooserViewModel()
        let source = Self.source(active: [Self.chat("dm")], recorder: recorder)

        model.choose(Self.recipient(), from: source)
        #expect(model.presentation?.accountId == "account-a")
        recorder.activeAccountId = "account-b"
        await model.startNew(from: source)

        #expect(recorder.startedUnder == ["account-a"])
    }

    /// The chat is started in a task. An account switch already on its way when the person is chosen
    /// must not move the chat to the account switched to.
    @Test func aFirstDirectChatIsBoundToTheAccountItWasChosenUnder() async {
        let recorder = Recorder()
        let source = Self.source(active: [], recorder: recorder)

        DirectChatChooserViewModel().choose(Self.recipient(), from: source)
        recorder.activeAccountId = "account-b"

        #expect(await waitFor { !recorder.startedUnder.isEmpty })
        #expect(recorder.startedUnder == ["account-a"])
    }

    /// The workspace side: a start bound to an account that is no longer active opens nothing, creates
    /// nothing and reports nothing under the account that is.
    @Test func theWorkspaceSourceDoesNotStartAChatUnderAnotherAccount() async throws {
        let runtime = FakeMarmotRuntime(accounts: [desktopAccount()])
        let state = WorkspaceState(clientFactory: { runtime })
        await state.bootstrap()
        let account = try #require(state.activeAccount)
        state.chatsByAccount[account.id, default: []].append(Self.chat("dm"))
        let selection = state.selection
        let source = DirectChatChooserSource.workspace(state)
        #expect(source.activeAccountId() == account.id)

        await source.startFirst(Self.recipient(), "Another Account")
        await source.startNew(Self.recipient(), "Another Account")
        // The person chosen can be the account switched to.
        await source.startFirst(Self.recipient(accountIdHex: account.accountIdHex), "Another Account")

        #expect(state.selection == selection)
        #expect(runtime.startDirectConversationPeers.isEmpty)
        #expect(runtime.createGroupAttempts.isEmpty)
        #expect(state.lastError == nil)

        await source.startNew(Self.recipient(), account.id)

        #expect(runtime.createdGroupMemberRefs == ["npub1bob"])
        #expect(state.selection == .chat("created-group"))
    }

    @Test func cancellingDoesNothing() async {
        let recorder = Recorder()
        let model = DirectChatChooserViewModel()
        let source = Self.source(active: [Self.chat("dm")], recorder: recorder)

        model.choose(Self.recipient(), from: source)
        model.cancel()
        await model.startNew(from: source)

        #expect(model.presentation == nil)
        #expect(recorder.opened.isEmpty)
        #expect(recorder.started.isEmpty)
    }
}
