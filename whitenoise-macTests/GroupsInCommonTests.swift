//
//  GroupsInCommonTests.swift
//  whitenoise-macTests
//

import Foundation
import MarmotKit
import SwiftUI
import Testing

@testable import whitenoise_mac

/// What the toolbar and the pages of the inspector share: whether Shared Media is on top.
@MainActor @Observable
final class InspectorPages {
    var showsSharedMedia = false
}

/// Groups in Common and Add to Group answer from who is in each group now. Nothing tells the app that
/// a group has changed whose chat is not open, so what it read about one earlier can be out of date.
@MainActor
struct GroupsInCommonTests {
    private static let alice = member("a", named: "Alice")
    private static let bob = member("b", named: "Bob")
    private static let carol = member("c", named: "Carol")

    private static func member(_ digit: String, named name: String) -> GroupMemberDetailsFfi {
        GroupMemberDetailsFfi(
            memberIdHex: String(repeating: digit, count: 64), account: nil, local: false, isAdmin: false,
            isSelf: false, npub: "npub1\(name.lowercased())", displayName: name)
    }

    /// A group of the desktop account's with these other people in it.
    private static func group(
        _ name: String, youAreAdmin: Bool = false, with others: [GroupMemberDetailsFfi]
    ) -> GroupDetailsFfi {
        let account = desktopAccount()
        var group = messageGroup()
        group.groupIdHex = name.lowercased().replacingOccurrences(of: " ", with: "-")
        group.name = name
        group.admins = youAreAdmin ? [account.accountIdHex] : []
        let you = GroupMemberDetailsFfi(
            memberIdHex: account.accountIdHex, account: account.label, local: true, isAdmin: youAreAdmin,
            isSelf: true, npub: "npub1self", displayName: account.label)
        return GroupDetailsFfi(group: group, members: [you] + others)
    }

    private static func addToGroup(_ person: GroupMemberDetailsFfi, in state: WorkspaceState) -> AddToGroupViewModel {
        let recipient = NewChatRecipient(
            sourceQuery: person.npub, memberRef: person.npub, accountIdHex: person.memberIdHex, npub: person.npub,
            displayName: person.displayName, pictureURL: nil)
        return AddToGroupViewModel(person: recipient, source: .workspace(state))
    }

    private static func workspace(over runtime: FakeMarmotRuntime) async -> WorkspaceState {
        let state = WorkspaceState(clientFactory: { runtime })
        await state.bootstrap()
        return state
    }

    private static func groupsInCommon(withAliceIn state: WorkspaceState) async -> GroupsInCommonViewModel {
        let model = GroupsInCommonViewModel()
        await model.load(contactIdHex: alice.memberIdHex, excludingGroupIdHex: nil, from: .workspace(state))
        return model
    }

    @Test func groupsInCommonAreTheOnesSharedNow() async {
        let runtime = FakeMarmotRuntime(accounts: [desktopAccount()])
        runtime.installGroupDetailsRecord(Self.group("Book Club", with: [Self.alice, Self.bob]))
        runtime.installGroupDetailsRecord(Self.group("Trail Crew", with: [Self.bob]))
        let state = await Self.workspace(over: runtime)
        let before = await Self.groupsInCommon(withAliceIn: state)
        #expect(before.groups.map(\.title) == ["Book Club"])

        // Alice leaves one group and joins the other.
        runtime.installGroupDetailsRecord(Self.group("Book Club", with: [Self.bob]))
        runtime.installGroupDetailsRecord(Self.group("Trail Crew", with: [Self.alice, Self.bob]))

        let after = await Self.groupsInCommon(withAliceIn: state)
        #expect(after.groups.map(\.title) == ["Trail Crew"])
        #expect(!after.hadFailures)
    }

    @Test func addToGroupOffersTheGroupsThatTakeThePersonNow() async {
        let runtime = FakeMarmotRuntime(accounts: [desktopAccount()])
        runtime.installGroupDetailsRecord(Self.group("Book Club", youAreAdmin: true, with: [Self.bob]))
        runtime.installGroupDetailsRecord(Self.group("Trail Crew", with: [Self.bob]))
        let state = await Self.workspace(over: runtime)
        let before = Self.addToGroup(Self.alice, in: state)
        await before.load()
        #expect(before.groups.map(\.chat.title) == ["Book Club"])

        // Somebody else adds Alice to one group, and makes you an admin of the other.
        runtime.installGroupDetailsRecord(Self.group("Book Club", youAreAdmin: true, with: [Self.alice, Self.bob]))
        runtime.installGroupDetailsRecord(Self.group("Trail Crew", youAreAdmin: true, with: [Self.bob, Self.carol]))

        let after = Self.addToGroup(Self.alice, in: state)
        await after.load()
        #expect(after.groups.map(\.chat.title) == ["Trail Crew"])
        #expect(after.groups.map(\.memberCount) == [3])
        #expect(!after.hadFailures)
    }

    /// A group that cannot be read is reported and does not hide the others.
    @Test func aGroupThatCannotBeReadIsReported() async {
        let runtime = FakeMarmotRuntime(accounts: [desktopAccount()])
        runtime.installGroupDetailsRecord(Self.group("Book Club", youAreAdmin: true, with: [Self.alice]))
        runtime.installGroupDetailsRecord(Self.group("Trail Crew", youAreAdmin: true, with: [Self.alice]))
        let state = await Self.workspace(over: runtime)
        runtime.groupDetailsFailureGroupIds = ["trail-crew"]

        let shared = await Self.groupsInCommon(withAliceIn: state)
        #expect(shared.groups.map(\.title) == ["Book Club"])
        #expect(shared.hadFailures)
        let addable = Self.addToGroup(Self.bob, in: state)
        await addable.load()
        #expect(addable.groups.map(\.chat.title) == ["Book Club"])
        #expect(addable.hadFailures)
    }

    /// The account's groups are asked for a hundred at a time, MarmotKit's limit. A group it cannot read
    /// fails its page, and then only that group is missing.
    @Test func manyGroupsAreReadInPages() async {
        let runtime = FakeMarmotRuntime(accounts: [desktopAccount()])
        let groups = (1...205).map { Self.group("Group \($0)", with: [Self.alice]) }
        for group in groups { runtime.installGroupDetailsRecord(group) }
        runtime.groupDetailsFailureGroupIds = ["group-203"]

        let found = await GroupMemberIds.read(
            runtime: runtime, accountRef: "desktop", groupIdsHex: groups.map(\.group.groupIdHex))

        #expect(Set(groups.map(\.group.groupIdHex)).subtracting(found.keys) == ["group-203"])
        #expect(found["group-1"]?.memberIdsHex.last == Self.alice.memberIdHex)
        #expect(runtime.groupMemberIdsPages.map(\.count) == [100, 100, 5, 1, 1, 1, 1, 1])
    }

    /// Nobody waits for a read whose list is gone, so it asks for nothing more.
    @Test func aCancelledReadAsksForNoGroups() async {
        let runtime = FakeMarmotRuntime(accounts: [desktopAccount()])
        let read = Task {
            await GroupMemberIds.read(runtime: runtime, accountRef: "desktop", groupIdsHex: ["book-club"])
        }
        read.cancel()
        _ = await read.value

        #expect(runtime.groupMemberIdsPages.isEmpty)
    }

    /// The Book Club and the Trail Crew, with Alice in the ones named.
    private static func source(
        sharing shared: Set<String>, after gate: AsyncFfiGate? = nil
    ) -> GroupsInCommonSource {
        let chats = ["Book Club", "Trail Crew"].map { title in
            ChatItem(
                id: title, title: title, subtitle: "", preview: "", updatedAt: nil, avatarSeed: title,
                pictureURL: nil, unreadCount: 0)
        }
        return GroupsInCommonSource(
            conversations: { chats },
            members: { groups in
                await gate?.passIfArmed()
                return Dictionary(
                    uniqueKeysWithValues: groups.map {
                        (
                            $0,
                            AppGroupMemberIdsFfi(
                                groupIdHex: $0, memberIdsHex: shared.contains($0) ? ["ALICE"] : [], adminIdsHex: [])
                        )
                    })
            })
    }

    private static func armedGate() -> AsyncFfiGate {
        let gate = AsyncFfiGate()
        gate.isEnabled = true
        return gate
    }

    /// The rows of the same person stay on screen while they are read again; another person's go at once.
    @Test func theListStaysWhileItIsReadAgain() async {
        let model = GroupsInCommonViewModel()
        await model.load(contactIdHex: "alice", excludingGroupIdHex: nil, from: Self.source(sharing: ["Book Club"]))
        #expect(model.groups.map(\.title) == ["Book Club"])

        for (person, rowsMeanwhile) in [("alice", ["Book Club"]), ("bob", [])] {
            let gate = Self.armedGate()
            let next = Self.source(sharing: ["Trail Crew"], after: gate)
            let load = Task { await model.load(contactIdHex: person, excludingGroupIdHex: nil, from: next) }
            await gate.waitUntilReached()
            #expect(model.groups.map(\.title) == rowsMeanwhile)
            #expect(model.isLoading == rowsMeanwhile.isEmpty)
            gate.release()
            await load.value
            #expect(!model.isLoading)
        }
    }

    /// Opening another profile cancels the read for the one before.
    @Test func aCancelledReadListsNothing() async {
        let gate = Self.armedGate()
        let alices = Self.source(sharing: ["Book Club"], after: gate)
        let model = GroupsInCommonViewModel()
        let load = Task { await model.load(contactIdHex: "alice", excludingGroupIdHex: nil, from: alices) }
        await gate.waitUntilReached()
        load.cancel()
        await model.load(contactIdHex: "bob", excludingGroupIdHex: nil, from: Self.source(sharing: []))

        gate.release()
        await load.value

        #expect(model.groups.isEmpty)
    }

    /// Alice's profile, opened from the member list of the Book Club: the group she is known to share.
    @Test func aProfileListsTheOtherGroupsSharedNow() async throws {
        let runtime = FakeMarmotRuntime(accounts: [desktopAccount()])
        runtime.installGroupDetailsRecord(Self.group("Book Club", with: [Self.alice, Self.bob]))
        runtime.installGroupDetailsRecord(Self.group("Trail Crew", with: [Self.bob]))
        let state = await Self.workspace(over: runtime)
        let bookClub = try #require(state.activeChats.first { $0.title == "Book Club" })
        state.selectChat(bookClub)
        await state.showGroupDetails(for: bookClub)
        _ = await Self.groupsInCommon(withAliceIn: state)
        runtime.installGroupDetailsRecord(Self.group("Trail Crew", with: [Self.alice, Self.bob]))

        let alice = try #require(state.groupDetailsSnapshot?.members.first { $0.id == Self.alice.memberIdHex })
        await state.showContactDetails(for: alice)
        let contact = try #require(state.contactDetailsTarget)
        let host = HostedViewWindow(
            ContactDetailsView(
                contact: contact, blockedUsersModel: BlockedUsersViewModel(accountRef: "desktop", runtime: runtime)
            )
            .environment(state)
            .environment(SessionState()),
            size: CGSize(width: 340, height: 700))
        defer { host.close() }

        let drawing = await host.settleDrawing(timeout: .seconds(20)) { DrawnText.contains("Trail Crew", in: $0) }
        let page = try #require(drawing)
        #expect(!DrawnText.contains("Book Club", in: page))
    }

    /// The list is read again once the page over it is gone: groups may have changed meanwhile.
    @Test func aDirectChatsInfoListsTheGroupsSharedNow() async throws {
        let account = desktopAccount()
        let runtime = FakeMarmotRuntime(accounts: [account])
        runtime.installDirectGroup(
            directGroup(), selfAccountIdHex: account.accountIdHex, otherAccountIdHex: Self.alice.memberIdHex,
            otherDisplayName: "Alice",
            otherProfile: UserProfileMetadataFfi(
                name: "alice", displayName: "Alice", about: nil, picture: nil, nip05: nil, lud16: nil))
        runtime.installGroupDetailsRecord(Self.group("Book Club", with: [Self.alice, Self.bob]))
        runtime.installGroupDetailsRecord(Self.group("Trail Crew", with: [Self.bob]))
        let state = await Self.workspace(over: runtime)
        let chat = try #require(state.activeChats.first { $0.isDirect })
        state.selectChat(chat)
        await state.showGroupDetails(for: chat)
        let session = SessionState()
        let active = try #require(state.activeAccount)
        await session.activate(account: active, runtime: runtime, connectivityAvailable: true)
        let scope = try #require(session.accountScope)
        let inspector = InspectorPages()
        let host = HostedViewWindow(
            GroupDetailsPane(
                chat: chat, conversationModel: scope.selectConversation(groupIdHex: chat.id),
                attachmentModel: scope.attachmentModel(groupIdHex: chat.id),
                safetyModel: scope.safetyModel(groupIdHex: chat.id),
                disbandModel: scope.disbandModel(groupIdHex: chat.id),
                accountDevicesModel: scope.accountDevicesModel(groupIdHex: chat.id),
                blockedUsersModel: scope.blockedUsers,
                isSharedMediaLibraryPresented: Binding(
                    get: { inspector.showsSharedMedia }, set: { inspector.showsSharedMedia = $0 }),
                libraryEscapeAction: nil, viewerOrigin: nil, allowsEntryFocus: false,
                sharedMediaCategory: .constant(.media), onOpenSharedMediaViewer: { _ in }
            )
            .environment(state)
            .environment(session),
            size: CGSize(width: 340, height: 1100))
        defer { host.close() }
        func drawing(with shown: String, without hidden: String) async -> Bool {
            await host.settleDrawing(timeout: .seconds(20)) {
                DrawnText.contains(shown, in: $0) && !DrawnText.contains(hidden, in: $0)
            } != nil
        }
        #expect(await drawing(with: "Book Club", without: "Trail Crew"))

        // Alice moves to the other group while a member's profile covers the list, ...
        let alice = try #require(state.groupDetailsSnapshot?.members.first { !$0.isSelf })
        await state.showContactDetails(for: alice)
        runtime.installGroupDetailsRecord(Self.group("Book Club", with: [Self.bob]))
        runtime.installGroupDetailsRecord(Self.group("Trail Crew", with: [Self.alice, Self.bob]))
        state.closeContactDetails()
        #expect(await drawing(with: "Trail Crew", without: "Book Club"))

        // ... and back while Shared Media does.
        inspector.showsSharedMedia = true
        #expect(await host.settleDrawing(timeout: .seconds(20)) { !DrawnText.contains("Trail Crew", in: $0) } != nil)
        runtime.installGroupDetailsRecord(Self.group("Book Club", with: [Self.alice, Self.bob]))
        runtime.installGroupDetailsRecord(Self.group("Trail Crew", with: [Self.bob]))
        inspector.showsSharedMedia = false
        #expect(await drawing(with: "Book Club", without: "Trail Crew"))
        await session.deactivate()
    }
}
