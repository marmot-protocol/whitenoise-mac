// coverage:ignore-file
//
//  DebugSidebarPart+Previews.swift
//
//  What appears in place of the most recent message.
//

#if DEBUG
    import MarmotKit
    import SwiftUI

    extension DebugSidebarPart {
        static let previews = DebugSection(
            "Chat List Previews",
            [
                messages(
                    "shared files", "The last messages include photos, video, sound and documents.",
                    [
                        ("Camera Club", DebugMessage(.dan, "", 8).carrying(.photo(.forest), .photo(.sea))),
                        ("Film Night", DebugMessage(.erin, "", 20).carrying(.video())),
                        ("Rehearsal", DebugMessage(.dan, "", 42).carrying(.voice())),
                        ("Reading Circle", DebugMessage(.me, "", 77).carrying(.pdf())),
                        ("Print Shop", DebugMessage(.erin, "", 95).carrying(.photo(.dawn), .pdf())),
                        ("Hiking", DebugMessage(.dan, "The view at the top", 112).carrying(.photo(.snow))),
                    ]),
                messages(
                    "events and replies", "The most recent activity isn’t a plain text message.",
                    [
                        ("Lunch", DebugMessage(.dan, "Which day?", 12).poll([("Friday", 1), ("Saturday", 2)])),
                        (
                            "Friday Fun",
                            DebugMessage(.erin, "https://media.giphy.com/media/debug-screens/sunset.gif\nvia GIPHY", 22)
                        ),
                        (
                            "Family",
                            DebugMessage(.dan, "", 35).sticker(
                                .init(
                                    packCoordinate: "30031:\(DebugChats.Person.dan.id):faces", shortcode: "smile",
                                    plaintextSha256: MessageMediaDiskCacheKey.plaintextDigest(
                                        for: DebugPictures.sticker(1))))
                        ),
                        ("Neighbours", .notice("member_added", 45, by: .erin, about: .dan)),
                        ("School Run", DebugMessage(.me, "At four", 58).deleted()),
                        ("Community Hall", DebugMessage(.dan, "", 61).ofKind(3456)),
                    ]),
                DebugScreen(
                    "drafts and delivery", "Three drafts sit beside a message still sending and one that failed.",
                    rows([
                        DebugChats.all[1].with { $0.draft = "Did you leave the tin here?" }, DebugChats.all[2],
                        DebugChats.all[3],
                        DebugChat(4, "", [.priya], [DebugMessage(.me, "I’m outside", 1).sending]),
                        DebugChat(5, "", [.dan], [DebugMessage(.me, "On my way", 4).failed]),
                    ]).preparing { app in
                        for (number, text) in [(2, ""), (3, "Photos from Sunday")] {
                            app.runtime.presentedChatRowChanges[DebugChat.id(number)] = {
                                $0.preview = .draft(
                                    draft: .init(
                                        text: text, textTruncated: false, attachmentCount: 2, attachmentKind: .photo))
                            }
                        }
                    }
                ).shows { $0.sidebarRows.count == 5 },
            ])

        private static func messages(_ title: String, _ note: String, _ messages: [(String, DebugMessage)])
            -> DebugScreen
        {
            let chats = messages.enumerated().map { DebugChat($0.offset, $0.element.0, [.dan, .erin], [$0.element.1]) }
            return DebugScreen(title, note, rows(chats)).shows { $0.sidebarRows.count == chats.count }
        }
    }
#endif
