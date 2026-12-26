// coverage:ignore-file
//
//  DebugChatPart+Windows.swift
//
//  Conversation sizes, dragging files and received animations.
//

#if DEBUG
    import AppKit

    extension DebugChatPart {
        static let sizes = DebugSection(
            "Chat Window",
            [
                resize("narrowest", "The window is as narrow as it goes.", ChatInfoWindowMinimum.fullWidth),
                resize(
                    "narrow with chat info", "Chat Info is open at the smallest window size.",
                    ChatInfoWindowMinimum.fullWidth, info: true),
                resize("very wide", "The chat stretches across a large display.", 2040),
                dragOverEdit,
            ])
        private static func resize(_ title: String, _ note: String, _ width: CGFloat, info: Bool = false) -> DebugScreen
        {
            DebugScreen(
                title, note,
                .chat(club).then { app in
                    if info { await app.openChatInfo() }
                    // A pane that is still sliding in can hold the window wider for a moment.
                    var steadyLooks = 0
                    for _ in 0..<80 where !Task.isCancelled && steadyLooks < 6 {
                        if info && !app.workspace.isGroupDetailsPresented { await app.openChatInfo() }
                        if app.window?.contentView?.bounds.width == width {
                            steadyLooks += 1
                        } else {
                            steadyLooks = 0
                            app.resizeWindow(width: width, height: width > 1200 ? 900 : 620)
                        }
                        try? await Task.sleep(for: .milliseconds(150))
                    }
                }
            ).shows {
                $0.hasLoadedChat && $0.window?.contentView?.bounds.width == width
                    && $0.workspace.isGroupDetailsPresented == info
            }
        }
        private static var dragOverEdit: DebugScreen {
            DebugScreen(
                "over an edit", "A file can’t be added while editing a message.",
                .chat(club + [DebugMessage(.me, "I’ll bring the map.", 2)]).then { app in
                    guard let item = await app.lastMessage() else { return }
                    app.workspace.startEditingMessage(item)
                    await app.wait { app.workspace.editingMessageContext != nil }
                    try? await Task.sleep(for: .milliseconds(300))
                    let root = URL(fileURLWithPath: app.runtime.storageRootPath)
                    let photo = root.appendingPathComponent("Walk.jpg")
                    do {
                        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
                        try DebugMedia.photo(.forest).data.write(to: photo)
                        app.drop([photo], holding: true)
                    } catch { return }
                }
            ).shows {
                $0.hasLoadedChat && $0.workspace.editingMessageContext != nil
                    && $0.fileDrag != nil && $0.workspace.pendingMediaAttachments.isEmpty
            }
        }

        static let animations = DebugSection(
            "GIFs in Chat",
            [
                gif("playing", "A friend sent a moving picture.", "sea"),
                gif("click to load", "Automatic loading is off.", "night", held: true),
                gif("loading", "The picture is downloading.", "waiting"),
                gif("couldn’t load", "The download failed.", "failed"),
                gif("unsupported", "The picture arrived in a format the app can’t play.", "unsupported"),
            ])
        private static func gif(_ title: String, _ note: String, _ name: String, held: Bool = false) -> DebugScreen {
            let address = "https://media.giphy.com/media/debug-screens/\(name).gif"
            return DebugScreen(
                title, note,
                .chat([DebugMessage(.dan, "Look at this!", 12), DebugMessage(.dan, address + "\nvia GIPHY", 11)])
                    .preparing { app in
                        app.workspace.preferences.remoteGIFLoading.setAutomaticallyLoads(!held)
                    }
            ).shows { app in
                guard app.hasLoadedChat, let url = URL(string: address),
                    app.messageControl(named: "GIF via GIPHY") != nil
                else { return false }
                if name == "sea" { return GiphyPlaybackCache.shared.playback(for: url) != nil }
                if name == "unsupported" { return GiphyPlaybackCache.shared.isUnsupported(url) }
                // Whatever its state, the message goes by one name.
                return GiphyPlaybackCache.shared.playback(for: url) == nil
                    && !GiphyPlaybackCache.shared.isUnsupported(url)
                    && app.workspace.preferences.remoteGIFLoading.automaticallyLoads != held
            }
        }
    }
#endif
