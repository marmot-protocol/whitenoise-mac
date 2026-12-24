import MarmotKit
import Testing

@testable import whitenoise_mac

@MainActor
struct NewChatOwnAccountTests {
    nonisolated private static let ownHex = String(repeating: "a", count: 64)
    nonisolated private static let ownNpub = "npub1own"

    private static func signedInWorkspace() async -> (WorkspaceState, FakeMarmotRuntime) {
        let account = AccountSummaryFfi(
            label: "Desktop Account",
            accountIdHex: ownHex,
            localSigning: true,
            externalSigning: false,
            signedOut: false,
            running: true,
            unlinked: false
        )
        let runtime = FakeMarmotRuntime(accounts: [account])
        runtime.normalizedMembersByRef[ownNpub] = MemberRefFfi(
            memberRef: ownNpub,
            accountIdHex: ownHex.uppercased(),
            npub: ownNpub
        )
        runtime.normalizedMembersByRef["nostr:\(ownNpub)"] = runtime.normalizedMembersByRef[ownNpub]
        let state = WorkspaceState(clientFactory: { runtime })
        await state.bootstrap()
        return (state, runtime)
    }

    private static func ownRecipient() -> NewChatRecipient {
        NewChatRecipient(
            sourceQuery: ownNpub,
            memberRef: ownNpub,
            accountIdHex: ownHex,
            npub: ownNpub,
            displayName: "Me",
            pictureURL: nil
        )
    }

    @Test func pastingOwnKeyIsRefusedAtLookup() async {
        let (state, _) = await Self.signedInWorkspace()
        state.showNewChat()
        state.newChatQuery = Self.ownNpub

        let resolution = await state.resolveNewChatQuery()

        #expect(resolution == .invalid(ChatCreationFailure.ownAccountMessage))
        #expect(state.resolvedNewChatRecipient == nil)
        #expect(!state.isResolvingNewChat)
    }

    @Test func anotherPersonsKeyStillResolves() async {
        let (state, _) = await Self.signedInWorkspace()
        state.showNewChat()
        state.newChatQuery = "npub1alyce"

        let resolution = await state.resolveNewChatQuery()

        #expect(resolution.recipient?.npub == "npub1alyce")
        #expect(state.resolvedNewChatRecipient != nil)
    }

    @Test func creatingAChatFromOwnKeyReachesNoCoreCall() async {
        let (state, runtime) = await Self.signedInWorkspace()
        state.showNewChat()
        state.newChatQuery = Self.ownNpub

        await state.createNewChat()

        #expect(state.lastError == ChatCreationFailure.ownAccountMessage)
        #expect(runtime.createdGroupName == nil)
        #expect(runtime.startDirectConversationPeers.isEmpty)
    }

    @Test func startingADirectChatWithOwnAccountReachesNoCoreCall() async {
        let (state, runtime) = await Self.signedInWorkspace()

        let chatId = await state.startDirectChat(with: Self.ownRecipient())

        #expect(chatId == nil)
        #expect(state.lastError == ChatCreationFailure.ownAccountMessage)
        #expect(runtime.startDirectConversationPeers.isEmpty)
    }

    @Test func openingOwnProfileLinkDoesNotJoinAGroupDraft() async {
        let (state, _) = await Self.signedInWorkspace()
        state.showNewChat()
        state.newChatName = "Team"

        await state.openProfileReference(Self.ownNpub)

        #expect(state.newChatRecipients.isEmpty)
        #expect(state.lastError == ChatCreationFailure.ownAccountMessage)
    }
}
