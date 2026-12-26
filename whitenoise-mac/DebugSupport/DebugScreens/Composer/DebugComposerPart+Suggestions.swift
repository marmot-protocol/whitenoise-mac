// coverage:ignore-file
//
//  DebugComposerPart+Suggestions.swift
//
//  People and commands above the field, and the buttons at either end.
//

#if DEBUG
    import AppKit
    import MarmotKit

    extension DebugComposerPart {
        static func typeInField(_ text: String, in app: DebugApp) async {
            await app.wait { app.hasLoadedChat && app.window?.firstResponder is ComposerPasteInterceptingTextView }
            app.type(text)
        }

        static let suggestions = DebugSection(
            "Mentions and Commands",
            [
                DebugScreen(
                    "one match", "Only one name begins with these letters.",
                    walk.then {
                        await typeInField("Thanks @Ca", in: $0)
                    }
                ).shows { $0.shows("composer.mentionPicker") && $0.workspace.draftText == "Thanks @Ca" },
                DebugScreen(
                    "many matches", "You’ve typed @ in a large group.",
                    .chat(
                        "Sunday Walks", with: DebugChats.Person.named,
                        [DebugMessage(.erin, "Who has the route for Sunday?", 4)]
                    ).then {
                        await typeInField("@", in: $0)
                    }
                ).shows { $0.shows("composer.mentionPicker") }.council("comp-mention"),
                DebugScreen(
                    "shared nickname", "Two people have the same nickname but different profile names.",
                    walk.then { app in
                        _ = await app.openConversation()
                        for person in [DebugChats.Person.carol, .erin] {
                            app.workspace.setContactNickname("Scout", forContactAccountIdHex: person.id)
                        }
                        await typeInField("@Sco", in: app)
                    }
                ).shows { app in
                    let matches = app.workspace.mentionCandidates(matching: "Sco")
                    return app.shows("composer.mentionPicker") && matches.count == 2
                        && matches.allSatisfy { $0.displayName == "Scout" }
                        && Set(matches.map(\.publishedDisplayName)).count == 2
                },
                DebugScreen(
                    "identical names", "Two people share a name, so their account numbers tell them apart.",
                    .chat(
                        "Sunday Walks", with: [.carol, .dan, .init(id: DebugChats.Person.nameless.id, name: "Carol")],
                        [DebugMessage(.dan, "Which Carol has the map?", 3)]
                    ).then {
                        await typeInField("@Ca", in: $0)
                    }
                ).shows { app in
                    let matches = app.workspace.mentionCandidates(matching: "Ca")
                    return app.shows("composer.mentionPicker") && matches.count == 2
                        && matches.allSatisfy { $0.displayName == "Carol" }
                        && Set(matches.map(\.publishedDisplayName)).count == 1
                },
                DebugScreen(
                    "name in a message", "You’ve picked a person to mention in your message.",
                    walk.then { app in
                        await typeInField("Thanks @Ca", in: app)
                        await app.wait { app.shows("composer.mentionPicker") }
                        (app.window?.firstResponder as? NSTextView)?.doCommand(by: #selector(NSResponder.insertTab(_:)))
                    }
                ).shows { !$0.workspace.composerMentionSelections.isEmpty && !$0.shows("composer.mentionPicker") },
                commands("one assistant", "One assistant offers commands in this chat.", pair: false),
                commands("two assistants", "You can scroll through commands from two assistants.", pair: true),
            ])

        static func commands(_ title: String, _ note: String, pair: Bool) -> DebugScreen {
            let route = DebugChats.Person(id: DebugChat.id(101), name: "Trail Guide")
            let weather = DebugChats.Person(id: DebugChat.id(102), name: "Hill Weather")
            func session(_ person: DebugChats.Person, _ commands: [(String, String)], _ minutes: Double) -> DebugMessage
            {
                DebugMessage(person, "", minutes).ofKind(1201).changed { row in
                    row.agentItem =
                        AgentPreviewFixtures.record(
                            id: row.messageIdHex,
                            event: [
                                "type": "session", "state": "running", "title": person.name, "harness": "guide",
                                "body": [
                                    "commands": commands.map { ["name": $0.0, "description": $0.1, "hint": "<place>"] }
                                ],
                            ], sender: person.id
                        ).agentItem
                }
            }
            var messages = [
                session(
                    route,
                    [
                        ("map", "Show a walking map"), ("route", "Find a path"),
                        ("distance", "Measure the walk"), ("water", "Find drinking water"),
                    ], 9)
            ]
            if pair {
                messages.append(
                    session(
                        weather,
                        [
                            ("rain", "Check for showers"), ("wind", "Check wind speed"),
                            ("sunset", "Find the last light"), ("forecast", "Show tomorrow’s weather"),
                        ], 8))
            }
            messages.append(DebugMessage(.carol, "Do we need waterproofs on Sunday?", 2))
            return DebugScreen(
                title, note,
                .chat("Walk Planning", with: pair ? [.carol, route, weather] : [.carol, route], messages)
                    .then { await typeInField("/", in: $0) }
            ).shows { $0.shows("composer.slashCommandPicker") }
        }

        // These options live in a SwiftUI overlay, with no native menu tracking loop.
        static func panel(_ option: String, in app: DebugApp) async {
            await app.press("composer.attachments")
            await app.press("composer.attachments." + option)
        }

        static let buttons: DebugSection = {
            var screens: [DebugScreen] = [
                DebugScreen(
                    "emoji", "You’ve opened the emoji picker beside your message.",
                    walk.then {
                        await $0.press("Emoji")
                    }
                ).shows { $0.shows("emojiPicker.emojiSets") && $0.shows("Quick Reactions") }.council("comp-emoji"),
                DebugScreen(
                    "emoji while editing", "Only standard emoji are available while you edit.",
                    walk.then { app in
                        await edit(app)
                        await app.press("Emoji")
                    }
                ).shows {
                    $0.workspace.editingMessageContext != nil && $0.shows("Quick Reactions")
                        && !$0.shows("emojiPicker.emojiSets")
                },
                DebugScreen(
                    "matching emoji", "You’re looking for a heart.",
                    walk.then { app in
                        await app.press("Emoji")
                        await typeInBrowser("heart", prompt: L10n.string("Search emoji"), in: app)
                    }
                ).shows { $0.shows("Search Results") },
                DebugScreen(
                    "no matching emoji", "There are no emoji for these search words.",
                    walk.then { app in
                        await app.press("Emoji")
                        await typeInBrowser("walking itinerary", prompt: L10n.string("Search emoji"), in: app)
                    }
                ).shows { $0.shows("No Results") },
            ]
            if #available(macOS 26, *) {
                screens += [
                    DebugScreen(
                        "attachment choices", "You’ve pressed the plus button in an empty field.",
                        walk.preparing { $0.gifKey = nil }.then {
                            await $0.press("composer.attachments")
                        }
                    ).shows {
                        $0.shows("composer.attachments.stickers") && !$0.shows("composer.attachments.gifs")
                            && !$0.shows("composer.attachments.translate")
                    },
                    DebugScreen(
                        "translate available", "The plus button offers translation when your draft has words.",
                        walk.then { app in
                            _ = await app.openConversation()
                            app.workspace.draftText = "Are you joining us on Sunday?"
                            await app.wait { app.workspace.canSend && app.shows("Send") }
                            await app.press("composer.attachments")
                        }
                    ).shows { $0.shows("composer.attachments.translate") },
                    DebugScreen(
                        "custom emoji", "You’ve opened the picker at your custom emoji.",
                        walk.then {
                            await panel("customEmoji", in: $0)
                        }
                    ).shows { $0.shows("emojiPicker.emojiSets") && $0.shows("Custom Emoji") }.council(
                        "comp-emoji-custom"),
                    DebugScreen(
                        "missing custom picture", "The picker shows a name while its picture is unavailable.",
                        sets(installed: true).preparing { $0.runtime.emojiSetAssetBytes["wink"] = nil }.then {
                            await panel("customEmoji", in: $0)
                        }
                    ).shows { app in
                        guard let library = app.session.accountScope?.selectedConversationModel?.emojiSets,
                            let emoji = library.installedEmoji.first(where: { $0.shortcode == "wink" })
                        else { return false }
                        return app.shows("Pocket Faces") && library.images.hasFailed(.installed(emoji))
                    },
                ]
            }
            return DebugSection("Composer Buttons", screens)
        }()
    }
#endif
