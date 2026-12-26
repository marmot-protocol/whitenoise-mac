// coverage:ignore-file
//
//  DebugComposerPart+Pointer.swift
//
//  The expand control above a long draft and files dragged onto the conversation.
//

#if DEBUG
    import AppKit

    extension DebugComposerPart {
        private static func expand(
            _ title: String, _ note: String, hover: Bool = false, open: Bool = false, long: Bool = false
        ) -> DebugScreen {
            let text =
                long
                ? plan + "\n\n" + """
                    Getting there
                    Take the train to the village and turn left at the station.
                    Walk down the high street, past the bakery and the post office.
                    The mill is at the end of the lane.

                    What to bring
                    A packed lunch
                    Plenty of water
                    A waterproof
                    Boots for the muddy bits
                    A spare pair of socks

                    Getting home
                    There’s a bus back to the station every half hour.
                    The last one leaves at six.
                    """ : plan
            return DebugScreen(
                title, note,
                walk.then { app in
                    _ = await app.openConversation()
                    app.workspace.draftText = text
                    await app.wait { app.shows("Send") }
                    await app.hover("composer.message")
                    if hover { await app.hover("Expand Message Field") }
                    if open { await app.press("Expand Message Field") }
                }
            ).shows {
                $0.shows(open ? "Collapse Message Field" : "Expand Message Field") && $0.workspace.draftText == text
            }
        }

        static let expansion = DebugSection(
            "Long Drafts",
            [
                expand("expand button", "The pointer is over a draft that no longer fits.").council("comp-expand-pill"),
                expand("over the button", "The pointer is on the button above your draft.", hover: true),
                expand("expanded", "You’ve expanded the field to see your whole message.", open: true).council(
                    "comp-expanded"),
                expand("still scrolling", "Your message is longer than the expanded field.", open: true, long: true),
            ])

        private static func files(
            _ title: String, _ note: String, mixed: Bool = false, explain: Bool = false, holding: Bool = false
        ) -> DebugScreen {
            let tile = "Map.dmg, This file wasn’t attached"
            return DebugScreen(
                title, note,
                walk.then { app in
                    _ = await app.openConversation()
                    let root = URL(fileURLWithPath: app.runtime.storageRootPath).appendingPathComponent("Walk")
                    do {
                        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
                        let photo = root.appendingPathComponent("Bridge.jpg")
                        let refused = root.appendingPathComponent("Map.dmg")
                        try DebugPictures.jpeg(.forest, width: 480, height: 360).write(to: photo)
                        try Data("Walking map".utf8).write(to: refused)
                        app.drop(holding ? [photo] : mixed ? [photo, refused] : [refused], holding: holding)
                        if explain { await app.press(tile) }
                    } catch { return }
                }
            ).shows { app in
                if holding { return app.fileDrag != nil && app.workspace.pendingMediaAttachments.isEmpty }
                return app.shows(tile) && app.workspace.pendingMediaAttachments.count == (mixed ? 1 : 0)
                    && (!explain || app.window?.childWindows?.isEmpty == false)
            }
        }

        static let drops = DebugSection(
            "Dropping Files",
            [
                files("over the chat", "You’re holding a picture over the conversation.", holding: true),
                files("one refused", "Only the photo could be attached.", mixed: true),
                files("refused", "The file you dropped can’t be attached."),
                files("why it failed", "You’ve clicked a refused file to see why it wasn’t attached.", explain: true),
            ])
    }
#endif
