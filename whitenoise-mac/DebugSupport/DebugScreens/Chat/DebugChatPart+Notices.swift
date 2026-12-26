// coverage:ignore-file
//
//  DebugChatPart+Notices.swift
//
//  Changes to a group, and links to public posts and pages.
//

#if DEBUG
    import MarmotKit
    import SwiftUI

    extension DebugChatPart {
        static let noticesInChat = DebugSection(
            "Notices in Chat",
            [
                DebugScreen(
                    "catching up", "The group is catching up after a change.",
                    .chat(club).preparing { $0.runtime.catchingUpGroupIds = [DebugFixtures.groupIdHex] }
                ).shows {
                    $0.session.accountScope?.recoveryStatus.isCatchingUp(groupIdHex: DebugFixtures.groupIdHex) == true
                },
                DebugScreen(
                    "earlier messages", "A linked device is sending older messages to this Mac.",
                    .chat(club).preparing(importHistory)
                ).shows {
                    $0.session.accountScope?.deviceLinking.historyImportState(groupIdHex: DebugFixtures.groupIdHex)
                        != nil
                },
                DebugScreen(
                    "changed keys", "One member has a new security key and another has none.",
                    .chat(club).preparing(changeKeys)
                ).shows {
                    hasChangedKeys($0)
                },
                DebugScreen(
                    "message refused", "The group changed while a message was waiting to send.",
                    .chat(club).then { app in
                        _ = await app.openConversation()
                        refuse(app)
                    }
                ).shows { $0.session.accountScope?.refusedIntents.notice != nil },
                DebugScreen(
                    "changed keys and earlier messages", "Both notices sit above the message field.",
                    .chat(club).preparing { app in
                        changeKeys(app)
                        importHistory(app)
                    }
                ).shows {
                    hasChangedKeys($0)
                        && $0.session.accountScope?.deviceLinking.historyImportState(
                            groupIdHex: DebugFixtures.groupIdHex) != nil
                },
                DebugScreen(
                    "changed keys while selecting", "The notice stays above the selection bar.",
                    .chat(club).preparing(changeKeys).then { app in
                        guard let item = await app.lastMessage() else { return }
                        app.workspace.beginMessageSelection(item)
                    }
                ).shows { hasChangedKeys($0) && $0.workspace.isTimelineSelectionMode },
            ])

        /// One member has a new security key and another has none.
        private static func changeKeys(_ app: DebugApp) {
            app.runtime.peerPqKeyAlertsList = [DebugChats.Person.carol, .dan].enumerated().map { index, member in
                PeerPqKeyAlertFfi(
                    accountIdHex: member.id,
                    observedPqKeyHashHex: index == 0 ? String(repeating: "e1", count: 32) : nil,
                    pinnedPqKeyHashHex: String(repeating: "a4", count: 32),
                    groupIdHex: DebugFixtures.groupIdHex, leafIndex: UInt32(index + 1), source: .welcome,
                    firstSeenAt: DebugFixtures.minutesAgo(5))
            }
        }

        private static func hasChangedKeys(_ app: DebugApp) -> Bool {
            app.session.accountScope?.peerPqKeyAlerts.alerts(forGroupIdHex: DebugFixtures.groupIdHex).count == 2
        }

        private static func importHistory(_ app: DebugApp) {
            app.runtime.deviceLinking.historyImports = [
                ChatHistoryImportFfi(groupIdHex: DebugFixtures.groupIdHex, state: .receiving(retrying: false))
            ]
        }

        static func refuse(_ app: DebugApp) {
            app.session.accountScope?.refusedIntents.announce(
                intentIdHex: DebugChat.id(60), title: RefusedIntentPresentation.title(intentKind: "app_message"),
                message: RefusedIntentPresentation.message(reason: "new_members"))
        }

        static let previews = DebugSection(
            "Links in Chat",
            [
                DebugScreen("web pages", "Two pictures have arrived and a third is still loading.", pages)
                    .shows { $0.messageShows("Sunday bus timetable") && $0.messageShows("A day in the valley") },
                DebugScreen("public posts", "People share a short note, an article and an event.", posts)
                    .shows { $0.messageShows("At the old mill") && $0.messageShows("The lake path") },
                DebugScreen(
                    "unanswered invitation", "A link in an invitation stays plain until the reader accepts.",
                    .chat([
                        DebugMessage(.carol, "Come along on Thursday", 8)
                            .formatted(.lines("Come along on Thursday ", .web("https://walks.invalid/meet")))
                    ]) {
                        $0.isInvitation = true
                        $0.isMine = false
                        $0.admins = [.carol]
                    }
                    .preparing { $0.workspace.preferences.linkPreview.setShowsPreviews(true) }
                ).shows { $0.chatModel?.snapshot?.pendingConfirmation == true },
                DebugScreen(
                    "reply to a blocked member", "The reply stays visible without the blocked person’s words.",
                    .chat([
                        DebugMessage(.dan, "Can we start at six?", 45).called("time"),
                        DebugMessage(.carol, "Six is a bit early for me.", 30).answering("time"),
                        DebugMessage(.me, "How about seven?", 15),
                    ])
                    .preparing { app in
                        app.runtime.blockedUsers = [
                            BlockedUserFfi(
                                publicKey: DebugChats.Person.dan.id, isPrivate: true,
                                createdAtMs: Int64(DebugFixtures.minutesAgo(20)) * 1_000)
                        ]
                    }
                ).shows { app in
                    let isHidden = !app.messageShows("Can we start at six?")
                    return app.messageShows("Six is a bit early for me.") && isHidden
                },
            ])

        private static var pages: DebugScenario {
            let links: [(String, String, DebugPictures.Scene?)] = [
                ("https://walks.invalid/coast", "The coast path in early spring", .sea),
                ("https://walks.invalid/debug-screens/lake", "Walking around the lake", nil),
                ("https://walks.invalid/buses", "Sunday bus timetable", nil),
                ("https://walks.invalid/valley", "A day in the valley", .meadow),
            ]
            var scenario = DebugScenario.chat(
                "Weekend Walk",
                links.enumerated().map { index, link in
                    DebugMessage(index == 2 ? .me : .carol, link.0, Double(34 - index * 7)).formatted(
                        .lines(.web(link.0)))
                }
            ).preparing { $0.workspace.preferences.linkPreview.setShowsPreviews(true) }
            scenario.arrange = { app in
                for (address, title, scene) in links {
                    guard !address.contains("debug-screens"), let url = URL(string: address) else { continue }
                    await LinkPreviewDiskCache.shared.storePagePreview(
                        for: url, accountIdHex: app.owner.accountIdHex,
                        title: title, imageData: scene.map { DebugPictures.jpeg($0, width: 960, height: 504) },
                        hasPreview: true)
                }
                await app.selectChat()
            }
            return scenario
        }

        private static var posts: DebugScenario {
            let kinds = [1, 30023, 31922, 30023, 30023]
            let cover = "https://walks.invalid/mill.jpg"
            let references = ["q", "p", "r", "s", "t"].map { "note1" + String(repeating: $0, count: 58) }
            var scenario = DebugScenario.chat(
                "Weekend Walk",
                references.enumerated().map { index, ref in
                    DebugMessage(index == 1 ? .me : .dan, "nostr:" + ref, Double(47 - index * 9))
                        .formatted(.lines(.nostrMention(entity: MarkdownNostrEntityFfi(hrp: .note, bech32: ref))))
                }
            ).preparing { app in
                app.workspace.preferences.linkPreview.setShowsPreviews(true)
                for (index, ref) in references.enumerated() {
                    let json: [String: Any] = [
                        "id": DebugChat.id(75 + index), "pubkey": DebugChats.Person.carol.id,
                        "created_at": DebugFixtures.daysAgo(2), "kind": kinds[index],
                        "tags": index == 4
                            ? [["title", "The lake path"], ["image", "https://walks.invalid/debug-screens/lake.jpg"]]
                            : index == 3
                                ? [["title", "At the old mill"], ["image", cover]]
                                : [
                                    ["title", "Walking the old railway"], ["summary", "A new path through the hills."],
                                ],
                        "content": "The new footbridge is open. You can walk all the way to the mill now.",
                        "sig": String(repeating: "8c", count: 64),
                    ]
                    guard let data = try? JSONSerialization.data(withJSONObject: json) else { continue }
                    let event = PublicEventPreviewFfi(
                        reference: ref, state: .present,
                        eventJson: String(decoding: data, as: UTF8.self), fetchedAt: DebugFixtures.minutesAgo(60))
                    app.runtime.cachedPublicEvents[ref] = event
                    app.runtime.resolvablePublicEvents[ref] = event
                }
            }
            scenario.arrange = { app in
                if let url = URL(string: cover) {
                    await LinkPreviewDiskCache.shared.storeImageData(
                        DebugPictures.jpeg(.forest, width: 960, height: 504), for: url,
                        accountIdHex: app.owner.accountIdHex)
                }
                await app.selectChat()
            }
            return scenario
        }
    }
#endif
