// coverage:ignore-file
//
//  DebugComposerPart+GIFs.swift
//
//  Local search results and the send from the picker.
//

#if DEBUG
    import Foundation
    import MarmotKit

    extension DebugComposerPart {
        private static func search(_ query: String, send: Bool = false, fail: Bool = false) -> DebugScenario {
            walk.then { app in
                await panel("gifs", in: app)
                guard !query.isEmpty else { return }
                await app.wait { app.shows("giphy.search") }
                await typeInBrowser(query, prompt: L10n.string("Search GIPHY"), in: app)
                guard send else { return }
                if fail {
                    app.runtime.sendTextError = MarmotKitError.TransportClosed
                } else {
                    app.runtime.messageActionGateEnabled = true
                }
                await app.wait { app.canPress("Meadow") }
                await app.press("Meadow")
            }
        }

        static let gifs = DebugSection(
            "GIF Search",
            [
                DebugScreen(
                    "attachment choices", "GIF search is available from the plus button.",
                    walk.then {
                        await $0.press("composer.attachments")
                    }
                ).shows { $0.shows("composer.attachments.gifs") && !$0.shows("composer.attachments.translate") }
                    .council("comp-plus-menu"),
                DebugScreen("landscapes", "You’ve searched for landscapes to send.", search("landscapes"))
                    .shows { $0.canPress("Meadow") && $0.canPress("Forest") },
                DebugScreen("sending", "You’ve picked a GIF and it’s being sent.", search("landscapes", send: true))
                    .shows { $0.runtime.messageActionGate.didReach && $0.shows("Meadow") },
                DebugScreen("before searching", "You’ve opened the GIF picker.", search(""))
                    .shows { $0.showsText("Find a GIF to send to this conversation.") },
                DebugScreen("no results", "No GIF matches your search.", search("nothing")).shows {
                    $0.shows("No Results")
                },
                DebugScreen("searching", "You’re waiting for search results.", search("slow"))
                    .shows { $0.shows("slow") && $0.shows("giphy.search") && !$0.shows("Meadow") },
                DebugScreen(
                    "missing previews", "One GIF is loading, one failed to load and another can’t play.",
                    search("weather")
                )
                .shows {
                    $0.shows("This GIF isn't supported.") && $0.shows("Sunset") && !$0.canPress("Sunset")
                        && $0.canPress("Forest")
                },
                DebugScreen("couldn’t search", "The GIF service couldn’t answer.", search("broken"))
                    .shows { $0.showsText("Couldn’t search GIFs") },
                DebugScreen(
                    "too many words", "Your search is too long.",
                    search("a sunny day in the mountains with a very light breeze")
                )
                .shows { $0.showsText(UserFacingError.message(for: GiphySearchError.queryTooLong)) },
                DebugScreen(
                    "couldn’t send", "The GIF couldn’t be sent and the picker stays open.",
                    search("landscapes", send: true, fail: true)
                )
                .shows { $0.shows(UserFacingError.message(for: MarmotKitError.TransportClosed)) && $0.shows("Meadow") },
            ])
    }
#endif
