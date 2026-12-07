//
//  GroupMemberListViewModelTests.swift
//  whitenoise-macTests
//

import Testing

@testable import whitenoise_mac

/// Group info's Copy Member List: the pasteboard gets the CSV once the profiles load, and never
/// after group info closed or moved to another group.
@MainActor
struct GroupMemberListViewModelTests {
    private let members = [GroupMemberListMember(id: "aa", npub: "npub1aa", isAdmin: true)]

    @Test func copiesTheListOnceProfilesLoad() async {
        let runtime = FakeMarmotRuntime(accounts: [])
        let model = GroupMemberListViewModel()
        var copied: [String] = []

        model.copy(members: members, client: runtime, copyText: { copied.append($0); return true })
        #expect(model.isCopying)
        while model.isCopying { await Task.yield() }

        #expect(copied.count == 1)
        #expect(copied.first?.hasPrefix("npub,name,display_name,admin\nnpub1aa,") == true)
        #expect(copied.first?.hasSuffix(",true\n") == true)
        #expect(model.didCopy)
        #expect(model.errorMessage == nil)
    }

    @Test func resetDuringACopyLeavesThePasteboardAlone() async throws {
        let runtime = FakeMarmotRuntime(accounts: [])
        runtime.userProfileGateEnabled = true
        let model = GroupMemberListViewModel()
        var copied: [String] = []

        model.copy(members: members, client: runtime, copyText: { copied.append($0); return true })
        while !runtime.didReachUserProfileGate { await Task.yield() }
        model.reset()
        runtime.releaseUserProfileGate()
        // Time for the held read to return and the cancelled copy to finish.
        try await Task.sleep(for: .milliseconds(100))

        #expect(copied.isEmpty)
        #expect(!model.isCopying)
        #expect(!model.didCopy)
        #expect(model.errorMessage == nil)
    }

    @Test func aRefusedWriteIsNotReportedAsCopied() async {
        let model = GroupMemberListViewModel()

        model.copy(members: members, client: FakeMarmotRuntime(accounts: []), copyText: { _ in false })
        while model.isCopying { await Task.yield() }

        #expect(!model.didCopy)
        #expect(model.errorMessage == nil)
    }

    @Test func anEmptyRosterIsNotCopied() {
        let model = GroupMemberListViewModel()
        var copied: [String] = []

        model.copy(members: [], client: FakeMarmotRuntime(accounts: []), copyText: { copied.append($0); return true })

        #expect(!model.isCopying)
        #expect(copied.isEmpty)
    }
}
