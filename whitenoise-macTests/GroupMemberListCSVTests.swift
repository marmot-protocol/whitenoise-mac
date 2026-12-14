//
//  GroupMemberListCSVTests.swift
//  whitenoise-macTests
//

import MarmotKit
import Synchronization
import Testing

@testable import whitenoise_mac

/// The copied member list CSV: a fixed header, then one npub,name,display_name,admin row per member.
/// Cases mirror Android's `GroupMemberListTest`; the two builders must stay byte-identical.
struct GroupMemberListCSVTests {
    private func entry(
        _ npub: String, name: String? = nil, displayName: String? = nil, admin: Bool = false
    ) -> GroupMemberListEntry {
        GroupMemberListEntry(npub: npub, name: name, displayName: displayName, admin: admin)
    }

    @Test func headerThenOneRowPerMember() {
        let csv = GroupMemberListCSV.csv(
            for: [
                entry("npub1alice", name: "alice", displayName: "Alice Liddell", admin: true),
                entry("npub1bob", name: "bob", displayName: "Bob"),
                entry("npub1carol", name: "carol", displayName: nil),
                entry("npub1dave", name: nil, displayName: " "),
            ])

        #expect(
            csv
                == "npub,name,display_name,admin\n"
                + "npub1alice,alice,Alice Liddell,true\n"
                + "npub1bob,bob,Bob,false\n"
                + "npub1carol,carol,,false\n"
                + "npub1dave,,,false\n")
    }

    @Test func emptyGroupIsOnlyTheHeader() {
        #expect(GroupMemberListCSV.csv(for: []) == "npub,name,display_name,admin\n")
    }

    @Test func commasAndQuotesAreQuoted() {
        let csv = GroupMemberListCSV.csv(
            for: [entry("npub1x", name: "Smith, Jo", displayName: "Jo \"JJ\" Smith")])

        #expect(
            csv == "npub,name,display_name,admin\nnpub1x,\"Smith, Jo\",\"Jo \"\"JJ\"\" Smith\",false\n")
    }

    @Test func spreadsheetFormulasAreNeutralized() {
        let csv = GroupMemberListCSV.csv(
            for: [
                entry("npub1a", name: "=HYPERLINK(\"x\")", displayName: "+1"),
                entry("npub1b", name: "-dash", displayName: "\u{202E}@at"),
            ])

        #expect(
            csv
                == "npub,name,display_name,admin\n"
                + "npub1a,\"'=HYPERLINK(\"\"x\"\")\",'+1,false\n"
                + "npub1b,'-dash,'@at,false\n")
    }

    @Test func namesStayOnOneLineWithoutDirectionOverrides() {
        let csv = GroupMemberListCSV.csv(
            for: [
                entry("npub1x", displayName: "two\nlines\tand  tabs"),
                entry("npub1y", displayName: "\u{202E}evil\u{202C} name"),
                entry("npub1z", displayName: "\u{061C}علي\u{2029}حسن"),
                entry("npub1w", name: "\u{061C}", displayName: "a\r\nb"),
            ])

        #expect(
            csv
                == "npub,name,display_name,admin\n"
                + "npub1x,,two lines and tabs,false\n"
                + "npub1y,,evil name,false\n"
                + "npub1z,,علي حسن,false\n"
                + "npub1w,,a b,false\n")
    }

    /// Kotlin's `isWhitespace` covers Unicode space separators and `isISOControl` the C1 range;
    /// a no-break space and a NEL must collapse like any other space, while a zero-width space
    /// (not whitespace there either) is kept.
    @Test func unicodeSpacesAndC1ControlsCollapseLikeAndroid() {
        let csv = GroupMemberListCSV.csv(
            for: [
                entry("npub1a", name: "\u{00A0}a\u{00A0}\u{2003}b\u{0085}c\u{007F}"),
                entry("npub1b", name: "x\u{200B}y"),
            ])

        #expect(
            csv
                == "npub,name,display_name,admin\n"
                + "npub1a,a b c,,false\n"
                + "npub1b,x\u{200B}y,,false\n")
    }

    @Test func bidiCharactersBetweenSpacesStillCollapseToOneSpace() {
        let csv = GroupMemberListCSV.csv(for: [entry("npub1a", name: "a \u{200F} b")])

        #expect(csv == "npub,name,display_name,admin\nnpub1a,a b,,false\n")
    }

    @Test func readsKindZeroNamesOncePerDistinctMember() async throws {
        let loaded = Mutex<[String]>([])
        let profiles: [String: UserProfileMetadataFfi] = [
            "aa": profile(name: " alice ", displayName: "Alice"),
            "bb": profile(name: nil, displayName: "Bob"),
        ]
        let members = [
            member("aa", admin: false), member("bb", admin: true), member("AA", admin: true),
            member("cc", admin: false),
        ]

        let csv = try await GroupMemberListCSV.csv(
            members: members,
            loadProfile: { id in
                loaded.withLock { $0.append(id) }
                return profiles[id]
            })

        #expect(
            csv
                == "npub,name,display_name,admin\nnpub1aa,alice,Alice,false\nnpub1bb,,Bob,true\nnpub1cc,,,false\n"
        )
        #expect(loaded.withLock { $0 } == ["aa", "bb", "cc"])
    }

    @Test func failedProfileReadCopiesNothing() async {
        struct ReadFailed: Error {}
        let loaded = Mutex<[String]>([])
        let members = [member("aa", admin: false), member("bb", admin: false), member("cc", admin: false)]

        await #expect(throws: ReadFailed.self) {
            _ = try await GroupMemberListCSV.csv(
                members: members,
                loadProfile: { id in
                    loaded.withLock { $0.append(id) }
                    if id == "bb" { throw ReadFailed() }
                    return nil
                })
        }
        #expect(loaded.withLock { $0 } == ["aa", "bb"])
    }

    @Test func cancelledCopyStopsReadingProfiles() async {
        let loaded = Mutex<[String]>([])
        let members = [member("aa", admin: false), member("bb", admin: false)]
        let task = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try await GroupMemberListCSV.csv(
                members: members,
                loadProfile: { id in
                    loaded.withLock { $0.append(id) }
                    return nil
                })
        }

        await #expect(throws: CancellationError.self) { try await task.value }
        #expect(loaded.withLock { $0 }.isEmpty)
    }

    private func member(_ id: String, admin: Bool) -> GroupMemberListMember {
        GroupMemberListMember(id: id, npub: "npub1\(id)", isAdmin: admin)
    }

    private func profile(name: String?, displayName: String?) -> UserProfileMetadataFfi {
        UserProfileMetadataFfi(
            name: name, displayName: displayName, about: nil, picture: nil, nip05: nil, lud16: nil)
    }
}
