//
//  LocalNotificationContentTests.swift
//  whitenoise-macTests
//
//  The banner copy for each notification trigger under each preview mode, built straight from
//  `LocalNotificationContent`. The preview mode is an argument here, so none of these touch the
//  process-global preference and they run in parallel; the tests that do drive it through
//  `WorkspaceState` stay serialised in `whitenoise_macTests`.
//

import Foundation
import MarmotKit
import Testing

@testable import whitenoise_mac

@MainActor
struct LocalNotificationContentTests {
    static let alice = "npub1qqqsyqcyq5rqwzqfpg9scrgwpugpzysnzs23v9ccrydpk8qarc0sqdms0z"
    static let stranger = "npub1zyg3zyg3zyg3zyg3zyg3zyg3zyg3zyg3zyg3zyg3zyg3zyg3zygs4hd7sz"

    let account = desktopAccount()

    // MARK: Message previews

    @Test func previewSanitizesAndIsolatesPeerControlledMessageText() {
        let maliciousPreview = "Pay\u{202E} 123\u{2066}\nnow"
        let dm = LocalNotificationContent.request(
            for: notificationUpdate(
                account: account,
                notificationKey: "dm-notice",
                senderName: "Alice",
                previewText: maliciousPreview
            ),
            previewMode: .full,
            senderName: "Alice"
        )
        let group = LocalNotificationContent.request(
            for: notificationUpdate(
                account: account,
                notificationKey: "group-notice",
                groupIdHex: "team-group",
                senderName: "Alice",
                previewText: maliciousPreview,
                isDm: false,
                groupName: "Engineering"
            ),
            previewMode: .full,
            senderName: "Alice"
        )

        #expect(dm.body == "Pay 123now")
        #expect(group.body == "\u{2068}Alice\u{2069}: \u{2068}Pay 123now\u{2069}")
        #expect(!dm.body.unicodeScalars.contains { $0.value == 0x202E || $0.value == 0x2066 })
    }

    @Test func previewNamesTheGIFInsteadOfItsURL() throws {
        let url = try #require(URL(string: "https://media1.giphy.com/media/abc123/giphy.gif?cid=client&rid=giphy.gif"))
        let media = RemoteGiphyMedia(url: url, width: 2, height: 1, attribution: "Creator")

        let request = LocalNotificationContent.request(
            for: notificationUpdate(
                account: account,
                notificationKey: "gif-notice",
                senderName: "Alice",
                previewText: media.wireText
            ),
            previewMode: .full,
            senderName: "Alice"
        )

        #expect(request.body == L10n.string("GIF via GIPHY"))
    }

    @Test func previewNamesMentionedPeopleAndNeverPrintsAWholeKey() {
        let request = LocalNotificationContent.request(
            for: notificationUpdate(
                account: account,
                notificationKey: "mention-notice",
                senderName: "Bob",
                previewText: "hey @\(Self.alice) and nostr:\(Self.stranger), look"
            ),
            previewMode: .full,
            senderName: "Bob",
            mentionNames: [Self.alice: "Alice"]
        )

        #expect(
            request.body
                == "hey @Alice and \(MarkdownMentionText.label(forBech32: Self.stranger, name: nil)), look")
        #expect(!request.body.contains(Self.alice))
        #expect(!request.body.contains(Self.stranger))
    }

    @Test func mentionResolverLeavesTextWithoutAMentionAlone() {
        #expect(NotificationMentionText.resolve("mail me@npub1", mentionNames: [:]) == "mail me@npub1")
        let address = "mail me@\(Self.alice)"
        #expect(NotificationMentionText.resolve(address, mentionNames: [Self.alice: "Alice"]) == address)
        #expect(NotificationMentionText.resolve("(@\(Self.alice))", mentionNames: [Self.alice: "Alice"]) == "(@Alice)")
        #expect(NotificationMentionText.resolve("plain text", mentionNames: [:]) == "plain text")
    }

    // MARK: Group-state notices

    @Test func groupStateNoticesAnnounceTheEventAndNameTheGroup() {
        // MarmotKit 0.9.15 added `removedFromGroup`, `madeAdmin`, and `removedAsAdmin`. The core
        // raises them only when the local account is the subject and sends no `previewText`, so
        // the body has to be the event itself — never the "New message" placeholder an absent
        // preview otherwise falls back to. There is no decrypted text in one of these, so
        // `.senderOnly` withholds nothing and must read exactly like `.full`.
        //
        // Compared through `L10n.string` rather than against English literals: the assertion
        // is which catalog entry the trigger maps to, and the test host runs in whatever app
        // language is persisted on the machine.
        for mode in [NotificationPreviewMode.full, .senderOnly] {
            for notice in Self.groupStateNotices {
                let request = LocalNotificationContent.request(
                    for: notificationUpdate(
                        account: account,
                        notificationKey: "group-state-\(notice.trigger)-\(mode.rawValue)",
                        groupIdHex: "team-group",
                        senderName: "Alice",
                        isDm: false,
                        groupName: "Engineering",
                        trigger: notice.trigger
                    ),
                    previewMode: mode,
                    senderName: "Alice"
                )
                #expect(request.title == "Engineering")
                #expect(request.body == notice.body)
            }
        }
    }

    @Test func hiddenPreviewWithholdsTheGroupStateNoticeItself() {
        // Hidden mode drops the sender and the group from a message banner, and a group-state
        // notice has to lose more than the group name: "You were made an admin" on a lock screen
        // discloses membership and admin status on its own. Settings promises hidden previews
        // "only say a new message arrived", so these read exactly like a withheld message —
        // the same generic body, with nothing of the event left in it.
        for notice in Self.groupStateNotices {
            let request = LocalNotificationContent.request(
                for: notificationUpdate(
                    account: account,
                    notificationKey: "hidden-group-state-\(notice.trigger)",
                    groupIdHex: "team-group",
                    senderName: "Alice",
                    isDm: false,
                    groupName: "Engineering",
                    trigger: notice.trigger
                ),
                previewMode: .hidden,
                senderName: "Alice"
            )
            #expect(request.title == L10n.string("White Noise"))
            #expect(request.body == L10n.string("New message"))
            #expect(request.body != notice.body)
            #expect(!request.body.contains("Engineering"))
            #expect(!request.body.contains("Alice"))
        }
    }

    // MARK: Invites

    @Test func hiddenPreviewKeepsInvitesToTheCategory() {
        // The invite copy no longer names a sender in any mode; hidden mode goes further and drops
        // the group name too, saying only that an invite arrived.
        for groupName in ["Engineering", nil] {
            let request = LocalNotificationContent.request(
                for: notificationUpdate(
                    account: account,
                    notificationKey: "hidden-invite-\(groupName ?? "unnamed")",
                    groupIdHex: "team-group",
                    senderName: "Alice",
                    isDm: false,
                    groupName: groupName,
                    trigger: .groupInvite
                ),
                previewMode: .hidden,
                senderName: "Alice"
            )
            #expect(request.title == L10n.string("White Noise"))
            #expect(request.body == L10n.string("New group invite"))
        }
    }

    private static let groupStateNotices: [(trigger: NotificationTriggerFfi, body: String)] = [
        (.removedFromGroup, L10n.string("You were removed from this group")),
        (.madeAdmin, L10n.string("You were made an admin")),
        (.removedAsAdmin, L10n.string("You are no longer an admin")),
    ]
}
