// coverage:ignore-file
//
//  DebugChatPart+WholeChats.swift
//
//  Chats to scroll through, each with many looks of one kind.
//

#if DEBUG
    import MarmotKit
    import SwiftUI

    extension DebugChatPart {
        static let wholeChats = DebugSection(
            "Whole Chats",
            [
                DebugScreen("small group", "A few days of an ordinary group.", smallGroup),
                DebugScreen("one to one", "Two people, so no names or pictures beside the messages.", oneToOne),
                DebugScreen("big group", "Fifty people, some with pictures and long names.", bigGroup),
                DebugScreen("photos and videos", "Every album size and shape, alone and with words.", photos),
                DebugScreen("voice, music and files", "Sounds and documents, from both sides.", files),
                DebugScreen("formatted text", "Everything a message can be written with.", formattedText),
                DebugScreen("other languages", "Scripts that are tall, dense, or read from the right.", languages),
                DebugScreen("reactions", "From one to more than fit.", reactions),
                DebugScreen("what happens to a message", "Sent, edited, deleted, reported, or never sent.", fates),
                DebugScreen("replies", "People reply to photos, deleted messages and each other.", replies),
                DebugScreen("history on this mac", "Earlier messages came from a device or a backup.", imported),
                DebugScreen("more albums", "Larger albums end with a photo, a video or a retry button.", albums),
                DebugScreen("more formatting", "Details unfold and a long code sample reaches the limit.", details),
                DebugScreen("unrecognised messages", "Some messages need a newer app.", unknown),
                DebugScreen("group notices", "The lines about people and settings.", notices),
                DebugScreen("polls", "Open, answered and closed.", polls),
            ].map { $0.shows { $0.hasLoadedChat } })

        private static let replies = DebugScenario.chat([
            DebugMessage(.carol, "I’ve found a spot for the picnic.", 95).called("picnic").edited(),
            DebugMessage(.carol, "Just past the bridge.", 94).reacted("❤️", by: [.dan]),
            DebugMessage(.carol, "There’s a path down to the water.", 93),
            DebugMessage(.me, "On the left?", 90).inThread(under: "picnic").called("left"),
            DebugMessage(.me, "Or the side with the gate?", 89),
            DebugMessage(.dan, "On the left.", 85).inThread(under: "picnic", answering: "left"),
            DebugMessage(.carol, "Here’s the view", 81).carrying(.photo(.sea)).answering("left")
                .reacted("😍", by: [.me, .dan]).called("view"),
            DebugMessage(.me, "Beautiful.", 78).answering("view"),
            DebugMessage(.dan, "", 75).deleted().called("gone"),
            DebugMessage(.erin, "What did I miss?", 74).answering("gone"),
            DebugMessage(.me, "Bring a rug.", 70).called("rug"),
            DebugMessage(.me, "A waterproof one!", 69).answering("rug"),
        ])

        private static let imported = DebugScenario.chat(club).preparing { app in
            app.changeOpenConversation { window in
                let slot = String(repeating: "a2", count: 16)
                window.messages[0].timeline.importedFrom = .init(deviceSlotIdHex: slot, deviceLabel: "Kitchen tablet")
                window.messages[0].timeline.historyImportProvenance = .device(deviceSlotIdHex: slot)
                window.messages[3].timeline.historyImportProvenance = .backup(
                    source: BackupHistorySourceFfi(
                        recoveryPublicKeyHex: String(repeating: "8b", count: 32),
                        backupIdHex: String(repeating: "8c", count: 32),
                        headSha256Hex: String(repeating: "8d", count: 32), writtenAt: DebugFixtures.daysAgo(1)))
            }
        }

        private static let albums = DebugScenario.chat(
            "Photo Walk",
            {
                let five = DebugPictures.Scene.allCases.prefix(5).map { DebugMedia.photo($0) }
                return [
                    DebugMessage(.dan, "Shortlist", 96).carrying(five),
                    DebugMessage(.me, "One more", 74).carrying(five + [.photo(.night)]),
                    DebugMessage(.carol, "Here’s the sunset too", 62).carrying(five + [.video(.sea), .video(.sunset)]),
                    DebugMessage(.erin, "All of mine", 58).carrying(
                        five + [.video(.snow).unavailable, .photo(.night)]),
                    DebugMessage(.dan, "And the last clip", 37).carrying(.video(.forest).unavailable),
                ]
            }())

        private static let details = DebugScenario.chat(
            "Trip Notes",
            [
                DebugMessage(.carol, "The route", 55).formatted(
                    .title("The route", level: 1), .thematicBreak,
                    .lines(
                        "Departure ", .timestamp(unixSeconds: Int64(DebugFixtures.minutesAgo(-75)), style: .shortTime)),
                    .mathBlock(content: "d = v × t")),
                DebugMessage(.dan, "Directions", 49).formatted(
                    .details(
                        summary: ["Directions"], open: false,
                        body: [.lines("Take the second path on the right.")], blankLinesBefore: Data([0]))),
                DebugMessage(.me, "If it rains", 44).formatted(
                    .details(
                        summary: ["If it rains"], open: true,
                        body: [.lines("Meet under the station clock.")], blankLinesBefore: Data([0]))),
                DebugMessage(.erin, "Route file", 35).formatted(
                    [.code("route = [bridge, mill, quay]")], truncated: true),
                DebugMessage(.dan, "The booking reference is " + String(repeating: "KH4V2G", count: 20), 20),
            ])

        private static let unknown = DebugScenario.chat([
            DebugMessage(.dan, "Can you open this?", 45),
            DebugMessage(.dan, "Meet at the quay", 43).ofKind(3456),
            DebugMessage(.carol, "Which day?", 30).ofKind(1068),
            .notice("group_updated", 25, by: .carol, text: "Carol updated the group."),
            DebugMessage(.me, "I’ll try again later.", 17),
        ])

        private static let smallGroup = DebugScenario.chat(DebugChats.all[0].messages)

        private static let oneToOne = DebugScenario.chat(
            "", with: [.priya],
            [
                DebugMessage(.priya, "Are you still up for the market tomorrow?", 1_560),
                DebugMessage(.me, "Yes! What time?", 1_555),
                DebugMessage(.priya, "Early. The bread is gone by nine.", 1_550),
                DebugMessage(.priya, "And bring a bag, last time we carried twelve lemons in our pockets.", 1_549),
                DebugMessage(.me, "I still find lemon seeds in that coat", 1_540).reacted("😂", by: [.priya]),
                DebugMessage(.me, "Eight it is.", 1_539),
                DebugMessage(.priya, "", 70).carrying(.photo(.dawn)),
                DebugMessage(.priya, "Look at the light this morning", 69).called("light"),
                DebugMessage(.me, "Wow. Where is that?", 50).answering("light"),
                DebugMessage(.priya, "Behind the old mill.", 48),
                DebugMessage(.me, "❤️", 12),
            ])

        static let bigGroup = DebugScenario.chat(
            "Harbour Swimmers", with: DebugChats.Person.crowd(49),
            {
                let people = DebugChats.Person.crowd(49)
                let words = [
                    "Water is 14 degrees today.", "I’m in!", "Same", "Who has the big thermos?",
                    "Running five minutes late, start without me.", "Bring a warm hat, the wind is back.",
                    "Can someone take a photo of the board with the tide times? I always forget to look it up.",
                    "Done.",
                ]
                return (0..<40).map { index in
                    let swimmer = people[(index / 2) * 5 % people.count]
                    let speaker: DebugChats.Person = index == 34 ? .longName : index % 7 == 5 ? .me : swimmer
                    return DebugMessage(
                        speaker, words[index % words.count],
                        Double(400 - index * 9))
                }
            }()
        ) {
            $0.picture = .sea
            $0.isMine = false
            $0.admins = [.carol, .priya]
        }

        private static let photos = DebugScenario.chat(
            "Photo Walk",
            [
                DebugMessage(.carol, "", 300).carrying(.photo(.meadow)),
                DebugMessage(.carol, "The one from the hill.", 299),
                DebugMessage(.me, "", 290).carrying(.photo(.forest, 900, 1_200)),
                DebugMessage(.dan, "Two from the beach", 280).carrying(.photo(.sea), .photo(.sunset)),
                DebugMessage(.me, "", 270).carrying(.photo(.desert), .photo(.dawn), .photo(.snow)),
                DebugMessage(.erin, "", 260).carrying(
                    .photo(.city), .photo(.night), .photo(.meadow, 900, 1_200), .photo(.sea)),
                DebugMessage(.me, "All of Saturday", 250).carrying(DebugPictures.Scene.allCases.map { .photo($0) }),
                DebugMessage(.dan, "", 240).carrying(.photo(.sunset, 2_400, 500)),
                DebugMessage(.dan, "", 239).carrying(.photo(.night, 400, 2_000)),
                DebugMessage(.erin, "The sun going down", 200).carrying(.video(.sunset)),
                DebugMessage(.me, "", 190).carrying(.video(.sea, 360, 640)),
                DebugMessage(.carol, "", 180).carrying(.gif()),
                DebugMessage(.carol, "", 90).carrying(DebugMedia.photo(.city).unavailable),
                DebugMessage(.me, "Which one for the wall?", 20).carrying(.photo(.dawn), .video(.dawn)),
            ])

        private static let files = DebugScenario.chat(
            "Open Studio",
            [
                DebugMessage(.dan, "", 200).carrying(.voice(seconds: 4)),
                DebugMessage(.me, "", 190).carrying(.voice(seconds: 17)),
                DebugMessage(.erin, "The tape I was talking about", 180).carrying(.song()),
                DebugMessage(.carol, "", 170).carrying(.pdf()),
                DebugMessage(.me, "Everything for Friday", 160).carrying(.pdf("Floor plan.pdf"), .text(), .zip()),
                DebugMessage(.dan, "", 150).carrying(
                    .pdf("Minutes of the very long meeting about the studio’s shared kettle, final version 7.pdf")),
                DebugMessage(.erin, "", 140).carrying(
                    .file("Installer.app.pdf", "application/pdf", kind: .executable, openClass: .runsCode)),
                DebugMessage(.erin, "", 130).carrying(DebugMedia.pdf("Old invoice.pdf").unavailable),
                DebugMessage(.dan, "", 90).changed {
                    $0.media = [
                        .rejected(
                            attachmentIndex: 0, rejection: .init(kind: .unsupportedFormat, detail: "Unknown format"))
                    ]
                },
                DebugMessage(.carol, "", 30).carrying(DebugMedia.voice(seconds: 6).unavailable),
                DebugMessage(.me, "Everything from the exhibition", 10)
                    .carrying(
                        .photo(.city), .photo(.dawn), .gif(.night), .song("Opening night.wav", seconds: 32),
                        .pdf("Programme.pdf")),
            ])

        private static let formattedText = DebugScenario.chat(
            "Trip Notes",
            [
                DebugMessage(.carol, "Meet at nine, not ten. Really.", 200).formatted(
                    .lines("Meet at ", .bold("nine"), ", not ", .struck("ten"), ". ", .italic("Really."))),
                DebugMessage(.me, "Packing\nRope\nCoffee\nTwo torches", 190).formatted(
                    .title("Packing"), .bullets(["Rope"], ["Coffee"], ["Two torches"])),
                DebugMessage(.dan, "The way there", 180).formatted(
                    .title("The way there", level: 3),
                    .steps(["Train to the last stop"], ["Bus 14"], ["Walk along the river until the red bridge"])),
                DebugMessage(.erin, "To do", 170).formatted(
                    .tasks(("Book the hut", true), ("Buy gas", false), ("Tell Farid", false))),
                DebugMessage(.carol, "Quote", 160).formatted(
                    .quote(.lines("Leave it as you found it.")), .lines("From the sign at the hut.")),
                DebugMessage(.me, "table", 150).formatted(
                    .table(
                        ["Day", "Walk", "Hours"], [["Friday", "To the hut", "3"], ["Saturday", "The ridge", "7"]],
                        [.left, .left, .right])),
                DebugMessage(.dan, "code", 140).formatted(
                    .lines("Run ", .code(content: "make map"), " or paste this:"),
                    .code(
                        "func distance(_ a: Point, _ b: Point) -> Double {\n    hypot(a.x - b.x, a.y - b.y)\n}",
                        language: "swift")),
                DebugMessage(.erin, "The weather and the hut", 130).formatted(
                    .lines("The weather: ", .web("https://weather.example.com/mountains")),
                    .lines("and ", .web("https://huts.example.com/red-bridge", label: "the hut"), ".")),
                DebugMessage(.carol, "@Alice can you bring the map?", 60).formatted(
                    .lines(.mention(.me), " can you bring the map? ", .mention(.dan), " has the compass.")
                ).mentioning(.me, .dan),
                DebugMessage(
                    .me,
                    String(
                        repeating:
                            "It rained all night and the river was high, so we took the long way around by the farm. ",
                        count: 30), 50),
                DebugMessage(.dan, "👍", 40),
                DebugMessage(.me, "🎒🥾⛰️", 30),
            ])

        private static let languages = DebugScenario.chat(
            "World Kitchen", with: [.hana, .layla, .farid, .priya, .longName],
            [
                DebugMessage(.hana, "今日の晩ごはんはカレーです。みんなの分もありますよ！", 90),
                DebugMessage(.layla, "رائع! سأحضر الخبز الطازج من المخبز القريب.", 80),
                DebugMessage(.me, "I’ll bring drinks", 75),
                DebugMessage(.priya, "मैं मिठाई लाऊँगी, और थोड़ी चटनी भी।", 60),
                DebugMessage(.farid, "Привет! Я приду к семи.", 50),
                DebugMessage(.longName, "Ich bringe den Donaudampfschifffahrtsgesellschaftskapitänskuchen mit.", 40),
                DebugMessage(.layla, "שלום לכולם, איזה כיף", 35),
                DebugMessage(.hana, "ทุกคนมากี่โมงคะ", 30),
                DebugMessage(.me, "👩‍👩‍👧‍👦", 5),
            ]
        ) { $0.picture = .sunset }

        private static let reactions = DebugScenario.chat(
            "Book Club", with: DebugChats.Person.crowd(20),
            {
                let people = DebugChats.Person.crowd(20)
                return [
                    DebugMessage(.carol, "One of us finished the whole book.", 90).reacted("🎉", by: [.dan]),
                    DebugMessage(.dan, "It was me", 80).reacted("👏", by: [.me]),
                    DebugMessage(.me, "I knew it", 70).reacted("😂", by: [.carol, .dan, .erin]).reacted("❤️", by: [.me]),
                    DebugMessage(.erin, "Ok", 60).reacted("👍", by: people).reacted("🔥", by: [.dan, .farid])
                        .reacted("😮", by: [.carol]).reacted("🙏", by: [.me, .hana]),
                    DebugMessage(.farid, "Next one is my turn to choose!", 50).reacted("👍", by: people)
                        .reacted("❤️", by: [.dan, .me]).reacted("😂", by: [.erin]).reacted("🎉", by: [.priya])
                        .reacted("📚", by: [.carol]).reacted("🤓", by: [.hana]).reacted("👀", by: [.layla]),
                    DebugMessage(.me, "🥳", 40).reacted("❤️", by: [.carol, .dan]).reacted(":marmot:", by: [.me]),
                    DebugMessage(.carol, "", 30).carrying(.photo(.meadow)).reacted("😍", by: [.me, .dan, .erin]),
                ]
            }())

        private static let fates = DebugScenario.chat(
            [
                DebugMessage(.carol, "Did you see the new shelf?", 200).called("shelf"),
                DebugMessage(.me, "Yes, it’s lovely.", 190).answering("shelf"),
                DebugMessage(.dan, "I built it on Sunday.", 180).edited(),
                DebugMessage(.me, "It took you all of Sunday.", 170).edited(times: 3),
                DebugMessage(.erin, "", 160).deleted(),
                DebugMessage(.me, "", 150).deleted(),
                DebugMessage(.dan, "", 140).deleted(by: .admin),
                DebugMessage(.dan, "Buy my shelves at a very special price", 130).reported,
                DebugMessage(.carol, "This one goes away in a week.", 120).disappearing(after: 604_800),
                DebugMessage(.me, "This one the group never saw.", 60).notInGroupHistory,
                DebugMessage(.me, "Who has the spare key?", 55).sending,
                DebugMessage(.me, "I’ll bring it.", 50).edited().sending,
                DebugMessage(.me, "This one never left.", 40).failed,
                DebugMessage(.me, "On its way", 0.05).sending,
            ])

        private static let notices = DebugScenario.chat(
            [
                .notice("member_added", 300, by: .carol, about: .me),
                .notice("member_added", 290, by: .me, about: .farid),
                .notice("group_renamed", 280, by: .carol, name: "Book Club", oldName: "Readers"),
                .notice("group_avatar_changed", 270, by: .dan),
                DebugMessage(.carol, "New name, new picture!", 265),
                .notice("admin_added", 260, by: .carol, about: .dan),
                .notice("admin_removed", 250, by: .dan, about: .carol),
                .notice("disappearing_timer_changed", 240, by: .me, oldSeconds: 0, seconds: 86_400),
                .notice("disappearing_timer_changed", 230, by: .erin, oldSeconds: 86_400, seconds: 0),
                .notice("member_removed", 220, by: .dan, about: .farid),
                .notice("member_left", 210, about: .longName),
                DebugMessage(.erin, "Oh no, who’s left?", 200),
                .notice("group_reinitialized", 150, by: .dan),
                .notice("group_disbanded", 120, by: .dan),
            ])

        private static let polls = DebugScenario.chat(
            [
                DebugMessage(.carol, "Next week looks good.", 301),
                DebugMessage(.carol, "Which day?", 300).poll([("Thursday", 3), ("Friday", 1), ("Sunday", 0)]),
                DebugMessage(.me, "What shall I bring?", 200)
                    .poll([("Cake", 2), ("Bread", 1), ("Wine", 3)], multiple: true, chosen: [0, 2], participants: 4),
                DebugMessage(.dan, "Same place next week?", 100)
                    .poll(
                        [("Yes", 4), ("No, somewhere with chairs that don’t wobble and a kettle that works", 2)],
                        chosen: [0], endsAt: DebugFixtures.minutesAgo(30), isOpen: false),
                DebugMessage(.me, "Can we move to Tuesday?", 26).poll([("Yes", 1), ("No", 0)]).notInGroupHistory,
                DebugMessage(.me, "Earlier or later?", 19).poll([("Earlier", 0), ("Later", 0)]).failed,
                DebugMessage(.me, "What time?", 0).poll([("Six", 0), ("Seven", 0)]).sending,
            ])
    }
#endif
