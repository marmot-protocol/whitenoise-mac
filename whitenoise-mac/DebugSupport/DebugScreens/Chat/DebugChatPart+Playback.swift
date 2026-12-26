// coverage:ignore-file
//
// DebugChatPart+Playback.swift
//
// Interacting with a message in the transcript.
//
#if DEBUG
    import AppKit
    import AVKit
    import MarmotKit
    import SwiftUI

    extension DebugChatPart {
        private static func warning(_ title: String, _ note: String, _ media: DebugMedia) -> DebugScreen {
            DebugScreen(
                title, note,
                .chat([DebugMessage(.dan, "", 10).carrying(media)]).then { app in
                    guard let item = await app.lastMessage(), let file = item.mediaAttachments.first else { return }
                    await app.wait {
                        if case .loaded = app.workspace.mediaDownloadState(for: item, attachment: file) { return true }
                        return false
                    }
                    try? await Task.sleep(for: .milliseconds(250))
                    await app.pressInMessage(media.fileName, includingDetail: true)
                }
            ).shows(in: .sheet) { $0.shows("Open Anyway") }
        }

        static let playback = DebugSection(
            "Playback in Chat",
            [
                DebugScreen(
                    "playing a voice message", "A voice message is playing.",
                    .chat([DebugMessage(.dan, "", 10).carrying(.silence(seconds: 30))]).then { app in
                        await app.pressInMessage("Play")
                    }
                ).shows { $0.chatModel?.voicePlayback.isPlaying == true },
                DebugScreen(
                    "playing a video", "The clip is playing in the chat.",
                    .chat([DebugMessage(.dan, "", 10).carrying(.video(.sea, seconds: 30))]).then { app in
                        guard await app.lastMessage() != nil else { return }
                        app.hoverLastBubble()
                        await app.pressInMessage("Play video")
                    }
                ).shows { $0.videoPlaying },
                DebugScreen(
                    "unreadable video", "There is no still picture and the video won’t play.",
                    .chat([
                        DebugMessage(.dan, "", 10).carrying(
                            .file("Swim.mp4", "video/mp4", kind: .mp4, openClass: .media))
                    ]).then { app in
                        await app.pressInMessage("Play video")
                    }
                ).shows { $0.messageControl(named: "Retry video") != nil },
                warning(
                    "file warning", "A file called a PDF could run a program.",
                    .file("Installer.app.pdf", "application/pdf", kind: .executable, openClass: .runsCode)),
                warning("archive warning", "Opening the archive would extract its contents.", .zip()),
                warning(
                    "wrong file type", "A document sent as plain text turns out to be a PDF.",
                    DebugMedia(
                        fileName: "Notes.pdf", mediaType: "text/plain", data: DebugMedia.pdf().data,
                        kind: .pdf, openClass: .document, declaredMatch: .differs)),
                DebugScreen(
                    "waiting for the next recording", "The next voice message is still downloading.",
                    .chat([
                        DebugMessage(.dan, "", 12).carrying(.silence(seconds: 1)),
                        DebugMessage(.dan, "", 10).carrying(.voice(seconds: 8)),
                    ]).preparing { $0.holdDownload() }.then { app in
                        guard await app.lastMessage() != nil, let item = app.workspace.transcript.messages.first,
                            let audio = item.mediaAttachments.first
                        else { return }
                        await app.wait { app.runtime.didReachMediaDownloadGate }
                        let entries = VoiceNoteAutoplayPolicy.entries(from: app.workspace.transcript.messages)
                        let gate = app.holdAction()
                        app.chatModel?.voicePlayback.configure(
                            entriesProvider: { entries },
                            payloadLoader: { _ in
                                await gate.passIfArmed()
                                return nil
                            })
                        app.chatModel?.voicePlayback.play(
                            itemID: VoicePlaybackItemID(messageId: item.id, attachmentId: audio.id),
                            payload: VoicePlaybackPayload(
                                payloadID: audio.id, data: DebugMedia.silence(seconds: 1).data))
                    }
                ).shows { app in
                    guard let playback = app.chatModel?.voicePlayback else { return false }
                    return playback.isPreparing
                        && playback.activeItemID?.messageId == app.workspace.transcript.messages.last?.id
                },
                DebugScreen(
                    "zoomed in", "The reader double-clicked the first picture in an album.",
                    .chat([DebugMessage(.dan, "", 10).carrying(.photo(.sea), .photo(.forest))]).preparing { app in
                        var zoom = ImageZoomState()
                        zoom.zoom(
                            to: ImageZoomState.doubleClickScale, focus: .zero,
                            viewport: CGSize(width: 800, height: 600), fitted: CGSize(width: 800, height: 600))
                        app.initialImageZoom = zoom
                    }.then { app in
                        await app.pressInMessage("Open image")
                    }
                ).shows { $0.shows("Next image") && !$0.canPress("Next image") },
                save("saving a photo", "A photo is still being saved.", .saving, viewer: true),
                save("saved a photo", "The photo has been saved.", .saved, viewer: true),
            ])
        private enum Save { case saving, saved, failed }
        private static func save(_ title: String, _ note: String, _ state: Save, viewer: Bool = false) -> DebugScreen {
            let picture = DebugMedia.photo(.sea)
            let scene = DebugScenario.chat([
                DebugMessage(.dan, "", 10).carrying(state == .failed ? picture.unavailable : picture)
            ])
            return DebugScreen(
                title, note,
                scene.preparing { app in
                    if state == .saving { app.holdDownload() }
                }.then { app in
                    if viewer {
                        await app.pressInMessage("Open image")
                        await app.press("Download")
                    } else {
                        guard await app.lastMessage() != nil else { return }
                        app.hoverLastBubble()
                        await app.pressInMessage("Download")
                    }
                }
            ).shows { app in
                if viewer && !app.shows("Close") { return false }
                if state == .saving { return !app.workspace.mediaDownloadingMessageIds.isEmpty }
                return app.session.accountScope?.mediaDownloadNotices.notice?.savedCount == (state == .saved ? 1 : 0)
            }
        }
        static let hovering = DebugSection(
            "Hovering in Chat",
            [
                hover("received message", "The pointer is over a friend’s message.", .received),
                hover("own message", "The pointer is over a sent message.", .own),
                hover("message that didn’t send", "Retry and Delete appear beside it.", .undelivered),
                hover("message that never left", "The Mac can only remove it.", .unsent),
                hover("quick reactions", "The reader can pick a quick reaction.", .quick),
                hover(
                    "reacted already", "The heart was the reader’s own pick.", .quick,
                    on: DebugMessage(.dan, "See you at the lake!", 10).reacted("❤️", by: [.me, .carol])),
                hover(
                    "reacting to own message", "The bubble stays marked while the reactions are open.", .quick,
                    on: DebugMessage(.me, "See you at the lake!", 10)),
                hover(
                    "reacting to a lone emoji", "Without a bubble, the space around it is marked.", .quick,
                    on: DebugMessage(.dan, "🎉", 10)),
                hover("all emoji", "The reader can choose any reaction.", .full),
                hover("selecting", "The pointer is over the next message to select.", .selecting),
                hover("poll choice", "The reader is considering Thursday.", .poll),
                save("saving", "The photo is being saved.", .saving),
                save("saved", "The photo was saved.", .saved),
                save("failed", "The photo couldn’t be saved.", .failed),
            ])
        private enum Hover { case own, received, undelivered, unsent, quick, full, selecting, poll }
        private static func hover(_ title: String, _ note: String, _ state: Hover, on message: DebugMessage? = nil)
            -> DebugScreen
        {
            let item =
                message
                ?? (state == .poll
                    ? DebugMessage(.carol, "Which day?", 10).poll([("Thursday", 0), ("Friday", 0)])
                    : DebugMessage(
                        [.own, .undelivered, .unsent].contains(state) ? .me : .dan, "See you at the lake!", 10))
            let shown = state == .undelivered ? item.sending : state == .unsent ? item.failed : item
            return DebugScreen(
                title, note,
                .chat([DebugMessage(.carol, "I’ll bring a picnic.", 15), shown]).then { app in
                    guard await app.lastMessage() != nil else { return }
                    if state == .selecting, let first = app.workspace.transcript.messages.first {
                        app.workspace.beginMessageSelection(first)
                    }
                    try? await Task.sleep(for: .milliseconds(300))
                    app.hoverLastBubble(state == .poll ? "Thursday" : "")
                    if state == .quick || state == .full { await app.pressInMessage("React") }
                    if state == .full { await app.press("More Emoji") }
                }
            ).shows { app in
                if state == .selecting { return app.workspace.isTimelineSelectionMode }
                if state == .undelivered || state == .unsent {
                    return (app.messageControl(named: "Retry") != nil) == (state == .undelivered)
                        && app.messageControl(named: state == .unsent ? "Remove" : "Delete…") != nil
                        && app.messageControl(named: "React") == nil
                }
                if state == .poll { return app.messageControl(named: "Thursday") != nil }
                if state == .quick { return app.shows("More Emoji") }
                if state == .full { return app.shows("Smileys & People") || app.shows("Custom Emoji") }
                return app.messageControl(named: "React") != nil
            }
        }
    }
    extension DebugApp {
        fileprivate var videoPlaying: Bool {
            var stack = [window?.contentView].compactMap(\.self)
            while let view = stack.popLast() {
                if let player = (view as? AVPlayerView)?.player, player.rate > 0 { return true }
                stack += view.subviews
            }
            return false
        }
        func hoverLastBubble(_ option: String = "") {
            guard let cell = lastChatCell else { return }
            cell.host.rootView = AnyView(cell.host.rootView.environment(\.initialRowHover, option))
        }

    }
#endif
