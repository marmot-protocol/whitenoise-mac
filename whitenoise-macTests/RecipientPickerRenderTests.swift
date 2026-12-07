import AppKit
import MarmotKit
import SwiftUI
import Testing

@testable import whitenoise_mac

@Suite(.serialized) @MainActor struct RecipientPickerRenderTests {
    @Test func choosingAContactInNewGroupCarriesOnlyThatContactIntoSetup() async throws {
        let account = desktopAccount()
        let runtime = FakeMarmotRuntime(accounts: [account])
        let cedar = String(repeating: "c", count: 64)
        runtime.installProfile(
            accountIdHex: cedar,
            profile: UserProfileMetadataFfi(
                name: "cedar", displayName: "Cedar", about: nil, picture: nil, nip05: nil, lud16: nil))
        runtime.installFollows(accountRef: account.label, follows: [cedar])
        let state = WorkspaceState(clientFactory: { runtime })
        await state.bootstrap()
        state.showNewChat()

        let size = CGSize(width: 360, height: 540)
        let host = HostedViewWindow(
            ChatListDrawerView()
                .environment(state)
                .environment(SessionState())
                .environment(\.hasWindowTopNoticeBand, true)
                .frame(width: size.width, height: size.height),
            size: size)
        defer { host.close() }
        try #require(await host.clickLabel(L10n.string("New Group")))
        try #require(await host.settle { state.composePane == .chooseMembers })

        // A search result must stage its recipient in this draft. Selecting it in the
        // sibling New Chat pane would start a conversation instead.
        state.newChatQuery = "Ced"
        try #require(await host.clickLabel("Cedar"))
        try #require(await host.settle { state.newChatRecipients.map(\.accountIdHex) == [cedar] })
        #expect(state.newChatQuery.isEmpty)
        try #require(await host.clickLabel(L10n.string("Continue")))
        #expect(await host.settle { state.composePane == .nameGroup })
        #expect(state.newChatRecipients.map(\.accountIdHex) == [cedar])
        #expect(runtime.startDirectConversationPeers.isEmpty)
    }

    @Test func addMembersRejectsAnExistingMemberThenInvitesTheReplacementOnce() async throws {
        let account = desktopAccount()
        let runtime = FakeMarmotRuntime(accounts: [account])
        let group = groupDetailsFixture(selfAccountIdHex: account.accountIdHex)
        runtime.installGroupDetails(group)
        let member = try #require(group.members.first { !$0.isSelf })
        let candidate = String(repeating: "c", count: 64)
        runtime.installNormalizedMemberRef(
            query: "npub1existing", accountIdHex: member.memberIdHex, npub: "npub1existing")
        runtime.installNormalizedMemberRef(query: candidate, accountIdHex: candidate, npub: "npub1candidate")
        let state = WorkspaceState(clientFactory: { runtime })
        await state.bootstrap()
        let chat = try #require(state.activeChats.first { $0.id == group.group.groupIdHex })
        await state.showGroupDetails(for: chat)
        let roster = try #require(state.groupDetailsSnapshot).members
        state.newChatQuery = "previous search"
        let host = HostedViewWindow(
            GroupAddMembersSheet(existingMemberIds: Set(roster.map(\.id)), isBlocked: { _ in false })
                .environment(state)
                .environment(SessionState()),
            size: CGSize(width: 420, height: 460))
        defer { host.close() }

        // Wait for the sheet's opening task to clear the previous search before entering a key.
        try #require(await host.settle { state.newChatQuery.isEmpty })
        state.newChatQuery = "npub1existing"
        try #require(await host.settle { state.resolvedNewChatRecipient?.accountIdHex == member.memberIdHex })
        try #require(await host.clickLabel(L10n.string("Invite")))
        let alreadyMember = L10n.string("That person is already in this group.")
        try #require(await host.settleDrawing { DrawnText.contains(alreadyMember, in: $0) } != nil)
        #expect(runtime.inviteMemberRefAttempts.isEmpty)

        state.newChatQuery = candidate
        try #require(await host.settle { state.resolvedNewChatRecipient?.accountIdHex == candidate })
        let submit = try #require(
            NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
                windowNumber: host.window.windowNumber, context: nil, characters: "\r",
                charactersIgnoringModifiers: "\r", isARepeat: false, keyCode: 36))
        // Return activates the sheet's default Invite action. A second press while the first
        // request is pending must not submit the staged recipient again.
        runtime.groupMutationGateEnabled = true
        defer { runtime.releaseGroupMutationGate() }
        try #require(host.window.performKeyEquivalent(with: submit))
        try #require(await host.settle { runtime.didReachGroupMutationGate && state.isInvitingGroupMember })
        _ = host.window.performKeyEquivalent(with: submit)
        runtime.releaseGroupMutationGate()
        try #require(
            await host.settle {
                !state.isInvitingGroupMember
                    && state.groupDetailsSnapshot?.members.contains { $0.id == candidate } == true
            })
        #expect(runtime.inviteMembersDetailedCallCount == 1)
        #expect(runtime.inviteMemberRefAttempts == [[candidate]])
    }
}
