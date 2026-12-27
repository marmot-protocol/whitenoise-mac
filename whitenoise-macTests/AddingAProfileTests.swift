//
//  AddingAProfileTests.swift
//  whitenoise-macTests
//

import Foundation
import MarmotKit
import Testing

@testable import whitenoise_mac

/// Signing in to another profile switches to it as the profile switcher does: what the one before it
/// was doing goes on, and nothing read for that one comes along.
@MainActor
struct AddingAProfileTests {
    private static let added = AccountSummaryFfi(
        label: "Second Account", accountIdHex: String(repeating: "2", count: 64), localSigning: true,
        externalSigning: false, signedOut: false, running: true, unlinked: false)

    /// The desktop account's workspace, with a group open that the added profile is in as well.
    private static func workspace(over runtime: FakeMarmotRuntime) async -> WorkspaceState {
        runtime.installGroups([messageGroup()])
        let state = WorkspaceState(
            appActivityProvider: { true }, conversationWindowVisibilityProvider: { true }, clientFactory: { runtime })
        await state.bootstrap()
        return state
    }

    private static func addProfile(in state: WorkspaceState) async {
        state.showAccountOnboarding()
        state.showLogin()
        state.loginIdentity = "nsec1second"
        await state.login()
        let active = state.activeAccountId
        #expect(active == added.label)
    }

    @Test func messagesOfTheProfileBeforeItStillGoOut() async throws {
        let runtime = FakeMarmotRuntime(accounts: [desktopAccount()], createdAccount: Self.added)
        let state = await Self.workspace(over: runtime)
        runtime.messageActionGateEnabled = true
        for text in ["On my way", "Save me a seat"] {
            state.draftText = text
            await state.sendDraft()
        }
        await runtime.messageActionGate.waitUntilReached()

        await Self.addProfile(in: state)
        runtime.releaseMessageActionGate()

        _ = await waitFor { runtime.publishedTexts.count == 2 }
        let published = runtime.publishedTexts.map(\.text)
        #expect(published == ["On my way", "Save me a seat"])
    }

    @Test func nothingReadForTheProfileBeforeItComesAlong() async throws {
        let runtime = FakeMarmotRuntime(accounts: [desktopAccount()], createdAccount: Self.added)
        let state = await Self.workspace(over: runtime)
        let team = groupDetailsFixture(selfAccountIdHex: desktopAccount().accountIdHex)
        var shared = messageGroup()
        shared.name = team.group.name
        runtime.installGroupDetailsRecord(GroupDetailsFfi(group: shared, members: team.members))
        runtime.groupDetailsByAccountRef = [
            Self.added.label: [
                shared.groupIdHex: GroupDetailsFfi(group: shared, members: Array(team.members.prefix(2)))
            ]
        ]
        /// Reads the shared group's newest message and its members as whichever profile is open.
        func openSharedGroup() async throws -> Int? {
            let account = try #require(state.activeAccount)
            state.selection = .chat(shared.groupIdHex)
            state.transcript.replace(with: [
                MessageItem(
                    id: "latest", groupIdHex: shared.groupIdHex, senderName: "Alice", body: "Latest message",
                    sentAt: Date(timeIntervalSince1970: 1_700_000_010), isOutgoing: false)
            ])
            await state.markLatestVisibleMessageRead(
                groupIdHex: shared.groupIdHex, account: account, client: runtime)
            return await state.cachedGroupMembers(
                groupIdHex: shared.groupIdHex, account: account, client: runtime)?.count
        }
        #expect(try await openSharedGroup() == 3)

        await Self.addProfile(in: state)

        #expect(try await openSharedGroup() == 2)
        let markedRead = [desktopAccount().label, Self.added.label].map {
            RecordedMarkReadCall(accountRef: $0, groupIdHex: shared.groupIdHex, messageIdHex: "latest")
        }
        #expect(runtime.recordedMarkReadCalls == markedRead)
    }

    @Test func aDraftOfTheProfileBeforeItIsStillThere() async throws {
        let runtime = FakeMarmotRuntime(accounts: [desktopAccount()], createdAccount: Self.added)
        let state = await Self.workspace(over: runtime)
        let first = try #require(state.activeAccount)
        let chat = try #require(state.selectedChat)
        state.draftText = "Not finished yet"

        await Self.addProfile(in: state)
        state.selectAccount(first)
        state.selectChat(chat)

        let draft = state.draftText
        #expect(draft == "Not finished yet")
        // Quitting now saves it for the next launch.
        state.flushComposerDraftPersistenceSynchronouslyForTermination()
        let stored = runtime.storedMessageDraft(accountRef: first.accountRef, groupIdHex: chat.id)?.content
        #expect(stored == "Not finished yet")
    }
}
