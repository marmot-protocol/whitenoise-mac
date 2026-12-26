// coverage:ignore-file
//
//  DebugComposerPart+EmojiSets.swift
//
//  Finding emoji sets and changing which ones appear in the picker.
//

#if DEBUG
    import Foundation
    import MarmotKit

    extension DebugComposerPart {
        static func sets(
            installed: Bool = false, update: Bool = false, suggestions: Bool = false,
            warnings: Bool = false
        ) -> DebugScenario {
            walk.preparing { app in
                let now = UInt64(Date.now.timeIntervalSince1970)
                for (index, title) in ["Pocket Faces", "Afternoon Moods", "Night Owls"].enumerated() {
                    let author = DebugChats.Person.named[index].id
                    let slug = title.lowercased().replacingOccurrences(of: " ", with: "_")
                    let event = String(repeating: "e\(index)", count: 32)
                    let entries = (0..<6).map { number in
                        let name = ["sunny", "wink", "mint", "calm", "lilac", "blush"][number]
                        var code = index == 0 ? name : "\(slug)_\(name)"
                        if warnings && number == 5 { code += String(repeating: "_sleepy", count: 9) }
                        app.runtime.emojiSetAssetBytes[code] = DebugPictures.sticker(number + index * 5, side: 96)
                        return EmojiSetEmojiFfi(shortcode: code, url: "https://pictures.invalid/\(code).png")
                    }
                    let set = EmojiSetFfi(
                        coordinate: "30030:\(author):\(slug)", kind: 30030, authorPubkeyHex: author,
                        identifier: slug, eventIdHex: event, createdAt: now - 3600, title: title,
                        description: "Little faces for everyday conversations.", imageUrl: nil, emoji: entries,
                        skipped: [], skippedCount: warnings ? 2 : 0,
                        installed: installed && index == 0
                            ? InstalledEmojiSetStateFfi(
                                eventIdHex: update ? String(repeating: "ed", count: 32) : event,
                                createdAt: now - (update ? 7200 : 3600), installedAt: now - (update ? 5400 : 1800),
                                emojiCount: 6,
                                byteLen: UInt64(
                                    entries.reduce(0) {
                                        $0 + (app.runtime.emojiSetAssetBytes[$1.shortcode]?.count ?? 0)
                                    }),
                                updateAvailable: update) : nil)
                    app.runtime.emojiSetStore.append(set)
                    if suggestions && index == 1 { app.runtime.userEmojiListSets = [set] }
                }
            }
        }

        private static func browseSets(_ scenario: DebugScenario, action: @escaping (DebugApp) async -> Void = { _ in })
            -> DebugScenario
        {
            scenario.then { app in
                await app.wait { app.hasLoadedChat && app.shows("Emoji") }
                await app.press("Emoji")
                await app.wait { app.shows("Quick Reactions") && app.shows("emojiPicker.emojiSets") }
                await app.press("emojiPicker.emojiSets")
                await app.wait { app.shows("emojiSets.link") }
                await action(app)
            }
        }

        static let emojiBrowser = DebugSection(
            "Browse Emoji Sets",
            [
                DebugScreen("discover", "You’re looking for your first set of emoji.", browseSets(sets()))
                    .shows { $0.shows("Pocket Faces, 6 emoji") && !$0.shows("Installed") },
                DebugScreen(
                    "installed and suggested", "An installed set has an update and your list suggests another.",
                    browseSets(sets(installed: true, update: true, suggestions: true))
                )
                .shows {
                    $0.shows("From Your Emoji List") && $0.shows("Pocket Faces, 6 emoji, Update available")
                        && $0.shows("Discover")
                },
                DebugScreen("nothing published", "Your relays have no emoji sets.", browseSets(walk))
                    .shows {
                        $0.shows("Your relays don’t have any emoji sets yet. Paste a set’s address above to add one.")
                    },
                DebugScreen(
                    "no matches", "No emoji set matches your search.",
                    browseSets(sets()) { app in
                        await typeInBrowser("rabbits", prompt: "Search emoji sets or paste an npub", in: app)
                    }
                ).shows { $0.shows("No emoji sets match your search.") },
                DebugScreen(
                    "checking for sets", "The app is looking for new emoji sets.",
                    browseSets(
                        walk.preparing {
                            $0.runtime.syncEmojiSetsGate.isEnabled = true
                        })
                ).shows { $0.shows("emojiSets.link") && $0.runtime.syncEmojiSetsGate.didReach },
                DebugScreen(
                    "installing from the list", "A set is still installing when you return to the list.",
                    browseSets(
                        sets().preparing {
                            $0.runtime.installEmojiSetGate.isEnabled = true
                        }
                    ) { app in
                        guard let set = app.runtime.emojiSetStore.first,
                            let library = app.session.accountScope?.selectedConversationModel?.emojiSets
                        else { return }
                        _ = try? await library.install(set)
                    }
                ).shows {
                    $0.runtime.installEmojiSetGate.didReach && $0.shows("emojiSets.link")
                        && $0.shows("Pocket Faces, 6 emoji, Installing")
                },
                DebugScreen(
                    "opening an address", "You’ve pasted the address of a set to look up.",
                    browseSets(
                        sets().preparing {
                            $0.runtime.composerActionGate.isEnabled = true
                        }
                    ) { app in
                        if let set = app.runtime.emojiSetStore.first {
                            await enterLink("emojiSets.link", set.coordinate, in: app)
                        }
                    }
                ).shows { $0.runtime.composerActionGate.didReach && $0.shows("emojiSets.link") },
                DebugScreen(
                    "couldn’t check", "The relays didn’t answer and there are no saved sets.",
                    browseSets(
                        walk.preparing {
                            $0.runtime.emojiSetActionError = MarmotKitError.TransportClosed
                        })
                ).shows { $0.shows("Couldn’t check your relays for emoji sets.") },
                DebugScreen(
                    "unknown address", "The address you pasted doesn’t lead to a set.",
                    browseSets(sets()) { app in
                        await enterLink("emojiSets.link", "30030:\(DebugChats.Person.dan.id):otters", in: app)
                    }
                ).shows { $0.shows(UserFacingError.message(for: MarmotKitError.EmojiSetNotFound)) },
            ])

        private static func detail(
            _ scenario: DebugScenario, update: Bool = false,
            action: @escaping (DebugApp) async -> Void = { _ in }
        ) -> DebugScenario {
            browseSets(scenario) { app in
                await app.press("Pocket Faces, 6 emoji" + (update ? ", Update available" : ""))
                await app.wait { app.shows("Little faces for everyday conversations.") }
                await action(app)
            }
        }

        static let emojiDetail = DebugSection(
            "Emoji Set Details",
            [
                DebugScreen("available", "You’re previewing a set before installing it.", detail(sets()))
                    .shows { $0.shows("emojiSets.install") && $0.shows("sunny") },
                DebugScreen("installed", "The set is already in your picker.", detail(sets(installed: true)))
                    .shows { $0.shows("Remove") && $0.shows("sunny") },
                DebugScreen(
                    "update available", "The author has published a newer version.",
                    detail(sets(installed: true, update: true), update: true)
                )
                .shows { $0.shows("Update") && $0.shows("Remove Set") },
                DebugScreen(
                    "confirm removal", "You’ve chosen to remove a set from the picker.",
                    detail(sets(installed: true)) {
                        await $0.press("Remove")
                    }
                ).shows(in: .window) { $0.shows("Its emoji leave your picker. Messages you already sent keep them.") },
                DebugScreen(
                    "loading pictures", "The preview pictures are downloading.",
                    detail(
                        sets().preparing {
                            $0.runtime.fetchEmojiSetAssetGate.isEnabled = true
                        })
                ).shows { $0.shows("emojiSets.install") && $0.runtime.fetchEmojiSetAssetGate.didReach },
                DebugScreen(
                    "installing", "You’re adding this set to your picker.",
                    detail(
                        sets().preparing {
                            $0.runtime.installEmojiSetGate.isEnabled = true
                        }
                    ) { await $0.press("emojiSets.install") }
                ).shows { $0.runtime.installEmojiSetGate.didReach && $0.shows("Cancel") },
                DebugScreen(
                    "updating", "The newer version is being downloaded.",
                    detail(
                        sets(installed: true, update: true).preparing {
                            $0.runtime.installEmojiSetGate.isEnabled = true
                        }, update: true
                    ) { await $0.press("Update") }
                ).shows {
                    $0.runtime.installEmojiSetGate.didReach && $0.shows("Remove Set") && $0.shows("Cancel")
                },
                DebugScreen(
                    "removing", "You’ve confirmed that the set should be removed.",
                    detail(
                        sets(installed: true).preparing {
                            $0.runtime.composerActionGate.isEnabled = true
                        }
                    ) { app in
                        await app.press("Remove")
                        await app.wait {
                            app.shows("Its emoji leave your picker. Messages you already sent keep them.")
                        }
                        await app.press("Remove")
                    }
                ).shows { $0.runtime.composerActionGate.didReach && $0.shows("sunny") },
                DebugScreen(
                    "some emoji unavailable", "Some entries were skipped and one name is too long to send.",
                    detail(sets(warnings: true))
                )
                .shows { app in
                    guard let set = app.runtime.emojiSetStore.first, let note = EmojiSetPresentation.skippedNote(set)
                    else { return false }
                    return app.shows(note) && EmojiSetPresentation.unsendableCount(set) == 1
                },
                DebugScreen(
                    "missing pictures", "Some preview pictures couldn’t be downloaded.",
                    detail(
                        sets().preparing {
                            $0.runtime.emojiSetAssetBytes["mint"] = nil
                            $0.runtime.emojiSetAssetBytes["lilac"] = nil
                        })
                ).shows {
                    $0.shows("emojiSets.install")
                        && $0.session.accountScope?.selectedConversationModel?.emojiSets?.images.failures.count == 2
                },
                DebugScreen(
                    "couldn’t install", "The set couldn’t be added to your picker.",
                    detail(sets()) { app in
                        app.runtime.emojiSetActionError = MarmotKitError.TransportClosed
                        await app.press("emojiSets.install")
                    }
                ).shows {
                    $0.shows(UserFacingError.message(for: MarmotKitError.TransportClosed))
                        && $0.shows("emojiSets.install")
                },
            ])
    }
#endif
