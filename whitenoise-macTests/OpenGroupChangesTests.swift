//
//  OpenGroupChangesTests.swift
//  whitenoise-macTests
//

import Foundation
import MarmotKit
import Testing

@testable import whitenoise_mac

/// What the app has read about the open chat's group follows the group while the chat is open,
/// whoever changes it.
@MainActor
struct OpenGroupChangesTests {
    private static let carol = GroupMemberDetailsFfi(
        memberIdHex: String(repeating: "c", count: 64), account: nil, local: false, isAdmin: false, isSelf: false,
        npub: "npub1carol", displayName: "Carol")

    /// The desktop account, Alice and Bob.
    private static let team = groupDetailsFixture(selfAccountIdHex: desktopAccount().accountIdHex)
    private static let teamWithCarol = GroupDetailsFfi(group: team.group, members: team.members + [carol])

    /// What MarmotKit shows of the chat: every change to its group raises the header's epoch.
    private static func snapshot(epoch: UInt64) -> ConversationWindowSnapshotFfi {
        var snapshot = ProjectionMigrationTests.conversationSnapshot(sequence: epoch, title: "Team")
        snapshot.header.epoch = epoch
        return snapshot
    }

    /// The team's chat, open in the app's window and read once.
    private static func withOpenTeamChat(
        _ body: @MainActor (HostedConversation, ChatItem) async throws -> Void
    ) async throws {
        let row = chatListRow(
            groupIdHex: team.group.groupIdHex, title: "Team", preview: "", sender: "alice", timelineAt: 1)
        try await HostedConversation.with(row, showing: snapshot(epoch: 3)) { conversation in
            conversation.runtime.installGroupDetails(team)
            let chat = try #require(conversation.workspace.selectedChat)
            await conversation.workspace.refreshConversationMetadata(for: chat)
            try await body(conversation, chat)
        }
    }

    @Test func someoneWhoJoinsTheOpenChatIsCountedAndCanBeMentioned() async throws {
        try await Self.withOpenTeamChat { conversation, chat in
            let workspace = conversation.workspace
            @MainActor func memberCount() -> Int? { workspace.conversationMetadataByChat[chat.id]?.memberCount }
            @MainActor func mentionable() -> [String] { workspace.mentionRoster().map(\.memberIdHex) }
            workspace.ensureMentionRosterLoaded()
            _ = await conversation.host.settle { mentionable().count == 2 }
            #expect(memberCount() == 3)
            #expect(mentionable().count == 2)
            let reads = conversation.runtime.groupDetailsCallCounts[chat.id] ?? 0

            conversation.runtime.installGroupDetails(Self.teamWithCarol)
            await conversation.show(Self.snapshot(epoch: 4))

            _ = await conversation.host.settle { memberCount() == 4 }
            #expect(memberCount() == 4)
            #expect(mentionable().count == 3)
            #expect(mentionable().last == Self.carol.memberIdHex)
            // Once for the header and the "@" list; Chat Info is closed.
            #expect(conversation.runtime.groupDetailsCallCounts[chat.id] == reads + 1)
        }
    }

    @Test func anOpenChatInfoListsSomeoneWhoJoins() async throws {
        try await Self.withOpenTeamChat { conversation, chat in
            let workspace = conversation.workspace
            @MainActor func listed() -> [String]? { workspace.groupDetailsSnapshot?.members.map(\.id) }
            await workspace.showGroupDetails(for: chat)
            #expect(listed()?.count == 3)

            conversation.runtime.installGroupDetails(Self.teamWithCarol)
            await conversation.show(Self.snapshot(epoch: 4))

            _ = await conversation.host.settle { listed()?.count == 4 }
            #expect(listed()?.last == Self.carol.memberIdHex)
        }
    }

    /// Reading the group again takes over from a change that is still running, whose result and
    /// error are then dropped. So Chat Info waits for the change to end, and reads after it.
    @Test func chatInfoFollowsTheGroupOnlyOnceTheUsersOwnChangeHasEnded() async throws {
        try await Self.withOpenTeamChat { conversation, chat in
            let workspace = conversation.workspace
            let runtime = conversation.runtime
            @MainActor func memberCount() -> Int? { workspace.conversationMetadataByChat[chat.id]?.memberCount }
            @MainActor func listedCount() -> Int? { workspace.groupDetailsSnapshot?.members.count }
            await workspace.showGroupDetails(for: chat)
            let alice = try #require(workspace.groupDetailsSnapshot?.members.first { $0.npub == "npub1alyce" })
            runtime.promoteAdminError = FakeMarmotRuntimeError.unused
            runtime.groupMutationGateEnabled = true
            let promotion = Task { await workspace.promoteGroupMember(alice) }
            await runtime.groupMutationGate.waitUntilReached()

            runtime.installGroupDetails(Self.teamWithCarol)
            await conversation.show(Self.snapshot(epoch: 4))
            _ = await conversation.host.settle { memberCount() == 4 }
            #expect(memberCount() == 4)
            #expect(listedCount() == 3)

            runtime.groupMutationGate.release()
            await promotion.value
            _ = await conversation.host.settle { listedCount() == 4 }
            let error = workspace.lastError
            #expect(error != nil)
            #expect(listedCount() == 4)
        }
    }

    /// What Chat Info offers, and the encryption it names, go with the members it lists, also when the
    /// group changes while it loads. That change then brings a load of its own.
    @Test func chatInfoShowsOneMomentOfTheGroup() async throws {
        var first = Self.team
        first.mlsState.epoch = 3
        var changed = groupDetailsFixture(selfAccountIdHex: desktopAccount().accountIdHex, selfIsAdmin: false)
        changed.mlsState.epoch = 4
        let runtime = FakeMarmotRuntime(accounts: [desktopAccount()])
        runtime.installGroupDetails(first)
        let state = WorkspaceState(clientFactory: { runtime })
        await state.bootstrap()
        let chat = try #require(state.selectedChat)
        let readsBefore = runtime.groupDetailsCallCounts[chat.id] ?? 0
        runtime.groupDetailsGateEnabled = true
        let load = Task { await state.loadGroupDetails(groupIdHex: chat.id) }
        await runtime.groupDetailsGate.waitUntilReached()

        runtime.installGroupDetails(changed)
        runtime.releaseGroupDetailsGate()
        await load.value

        let shown = try #require(state.groupDetailsSnapshot)
        let isListedAsAdmin = shown.members.first { $0.isSelf }?.isAdmin
        #expect(isListedAsAdmin == true)
        #expect(shown.isSelfAdmin)
        #expect(shown.mlsState?.epoch == 3)
        #expect(runtime.groupDetailsCallCounts[chat.id] == readsBefore + 1)
    }

    /// A direct chat's header names no member count, but it does show the timer (M-152).
    @Test func aDirectChatsTimerIsRead() async throws {
        let account = desktopAccount()
        let runtime = FakeMarmotRuntime(accounts: [account])
        var group = directGroup()
        group.disappearingMessageSecs = 86_400
        runtime.installDirectGroup(
            group, selfAccountIdHex: account.accountIdHex, otherAccountIdHex: String(repeating: "a", count: 64),
            otherDisplayName: "Alice",
            otherProfile: UserProfileMetadataFfi(
                name: "alice", displayName: "Alice", about: nil, picture: nil, nip05: nil, lud16: nil))
        let state = WorkspaceState(clientFactory: { runtime })
        await state.bootstrap()
        let chat = try #require(state.selectedChat)
        #expect(chat.isDirect)

        await state.refreshConversationMetadata(for: chat)

        let timer = state.conversationMetadataByChat[chat.id]?.disappearingMessageSecs
        #expect(timer == 86_400)
    }

    /// The next change to the group cancels the read of the one before.
    @Test func aCancelledReadLeavesWhatIsShown() async throws {
        let runtime = FakeMarmotRuntime(accounts: [desktopAccount()])
        runtime.installGroupDetails(Self.team)
        let state = WorkspaceState(clientFactory: { runtime })
        await state.bootstrap()
        let chat = try #require(state.selectedChat)
        await state.refreshConversationMetadata(for: chat)

        runtime.groupDetailsGateEnabled = true
        let read = Task { await state.refreshConversationMetadata(for: chat) }
        await runtime.groupDetailsGate.waitUntilReached()
        read.cancel()
        runtime.releaseGroupDetailsGate()
        await read.value

        let memberCount = state.conversationMetadataByChat[chat.id]?.memberCount
        #expect(memberCount == 3)
    }

    /// Keeping a chat's members looks up everyone's profile on the relays, so a group is not asked
    /// for them just because it was opened.
    @Test func openingAGroupLooksUpNobodysProfile() async throws {
        let runtime = FakeMarmotRuntime(accounts: [desktopAccount()])
        runtime.accountIdsMissingProfiles = [Self.carol.memberIdHex]
        runtime.installGroupDetails(Self.team)
        let state = WorkspaceState(clientFactory: { runtime })
        await state.bootstrap()
        let chat = try #require(state.selectedChat)
        state.invalidateGroupMembers(for: chat.id)
        runtime.installGroupDetails(Self.teamWithCarol)

        await state.refreshConversationMetadata(for: chat)
        await state.settlePeerProfileRefreshQueue()

        let carolWasLookedUp = runtime.refreshedProfileIds.contains(Self.carol.memberIdHex)
        #expect(!carolWasLookedUp)
    }

    /// A draft that mentions someone asks for the members, and the group changes before the answer is
    /// there: both the draft and everything after it get the members read after the change.
    @Test func membersReadBeforeAChangeDoNotReplaceTheNewerOnes() async throws {
        let runtime = FakeMarmotRuntime(accounts: [desktopAccount()])
        runtime.installGroupDetails(Self.team)
        let state = WorkspaceState(clientFactory: { runtime })
        await state.bootstrap()
        let chat = try #require(state.selectedChat)
        let account = try #require(state.activeAccount)
        state.invalidateGroupMembers(for: chat.id)
        runtime.groupDetailsGateEnabled = true
        let draft = Task {
            await state.cachedGroupMembers(groupIdHex: chat.id, account: account, client: runtime)?.last?.memberIdHex
        }
        await runtime.groupDetailsGate.waitUntilReached()

        runtime.installGroupDetails(Self.teamWithCarol)
        await state.refreshConversationMetadata(for: chat)
        runtime.releaseGroupDetailsGate()
        let answered = await draft.value

        let kept = state.groupMemberDetailsCache[chat.id]?.last?.memberIdHex
        #expect(answered == Self.carol.memberIdHex)
        #expect(kept == Self.carol.memberIdHex)
    }

    /// Two of your accounts can be in the same group. A draft of the one you have just left can still ask
    /// for the members: neither account gets, or keeps, what was read for the other.
    @Test func membersAreReadForTheAccountThatAsks() async throws {
        let backup = AccountSummaryFfi(
            label: "Backup Account", accountIdHex: String(repeating: "1", count: 64), localSigning: true,
            externalSigning: false, signedOut: false, running: true, unlinked: false)
        let runtime = FakeMarmotRuntime(accounts: [desktopAccount(), backup])
        runtime.installGroupDetails(Self.team)
        let group = Self.team.group.groupIdHex
        runtime.groupDetailsByAccountRef = [backup.label: [group: Self.teamWithCarol]]
        let state = WorkspaceState(clientFactory: { runtime })
        await state.bootstrap()
        let left = try #require(state.accounts.first { $0.id == desktopAccount().label })
        let active = try #require(state.accounts.first { $0.id == backup.label })
        state.prepareForActiveAccountSwitch(to: active)

        runtime.groupDetailsGateEnabled = true
        let draft = Task {
            await state.cachedGroupMembers(groupIdHex: group, account: left, client: runtime)?.count
        }
        await runtime.groupDetailsGate.waitUntilReached()
        let mentions = Task {
            await state.cachedGroupMembers(groupIdHex: group, account: active, client: runtime)?.count
        }
        await Task.yield()
        runtime.releaseGroupDetailsGate()

        #expect(await draft.value == 3)
        #expect(await mentions.value == 4)
        let kept = state.groupMemberDetailsCache[group]?.count
        #expect(kept == 4)
    }
}
