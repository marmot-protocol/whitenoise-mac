// coverage:ignore-file
//
//  DebugChatPart+Media.swift
//
//  Sending, receiving and opening attachments in the transcript.
//

#if DEBUG
    import MarmotKit
    import SwiftUI

    extension DebugChatPart {
        static let sending = DebugSection(
            "Sending Messages",
            [
                send("text on its way", "The sender is waiting for a reply from the network.", []),
                send("sending photos", "Two pictures are being uploaded.", [.photo(.night), .photo(.city)]),
                send("sending files", "Two documents are being uploaded.", [.pdf(), .text()]),
                send("sending a voice message", "The recording is being uploaded.", [.voice()]),
                send("text didn’t send", "The text couldn’t be delivered.", [], failed: true),
                send(
                    "photos didn’t send", "The album couldn’t be uploaded.", [.photo(.night), .photo(.city)],
                    failed: true),
                send("files didn’t send", "Neither document could be sent.", [.pdf(), .text()], failed: true),
                send("voice message didn’t send", "The recording couldn’t be sent.", [.voice()], failed: true),
                send(
                    "sending photos in a reply", "The quoted message and a caption go with the pictures.",
                    [.photo(.night), .photo(.city)], replying: true),
                send(
                    "photos in a reply didn’t send", "The quoted message and the caption stay with the album.",
                    [.photo(.night), .photo(.city)], failed: true, replying: true),
                send(
                    "files in a reply didn’t send", "The quoted message sits above both documents.",
                    [.pdf(), .text()], failed: true, replying: true),
                send(
                    "over text that didn’t send", "Retry and Remove appear beside the message.", [], failed: true,
                    hovering: true),
                send(
                    "over photos that didn’t send", "Retry and Remove appear beside the album.",
                    [.photo(.night), .photo(.city)], failed: true, hovering: true),
            ])

        private static func send(
            _ title: String, _ note: String, _ media: [DebugMedia], failed: Bool = false, hovering: Bool = false,
            replying: Bool = false
        ) -> DebugScreen {
            let scenario = DebugScenario.chat([DebugMessage(.dan, "How did it go last night?", 9)])
                .preparing { app in
                    if failed {
                        app.runtime.sendTextError = MarmotKitError.NoUsableRelay
                        app.runtime.sendMediaAttachmentsError = MarmotKitError.NoUsableRelay
                    } else {
                        app.holdSend()
                    }
                }.then { app in
                    guard let message = await app.lastMessage(), let key = app.workspace.selectedComposerDraftKey else {
                        return
                    }
                    if replying { app.workspace.startReply(to: message) }
                    if media.isEmpty || replying { app.workspace.draftText = "It went well! We stayed until ten." }
                    for file in media {
                        let voice = file.mediaType.hasPrefix("audio/")
                        let attachment = PendingMediaAttachment(
                            fileName: file.fileName, mediaType: file.mediaType,
                            data: file.data, dim: file.reference.dim, durationSeconds: voice ? 8 : nil,
                            waveformSamples: voice ? (0..<48).map { abs(sin(CGFloat($0) * 0.47)) } : [],
                            isVoiceMessage: voice)
                        _ = app.workspace.appendPendingMediaAttachment(attachment, for: key)
                    }
                    _ = await app.workspace.sendDraft()
                    guard hovering else { return }
                    await app.wait {
                        app.workspace.selectedPendingOutgoingMessageRows.last != nil && app.lastChatCell != nil
                    }
                    try? await Task.sleep(for: .milliseconds(300))
                    app.hoverLastBubble()
                }
            return DebugScreen(title, note, scenario).shows { app in
                if !failed && !app.runtime.didReachMessageActionGate { return false }
                if hovering, app.messageControl(named: "Remove") == nil { return false }
                if media.isEmpty {
                    guard let item = app.workspace.selectedPendingOutgoingTextMessages.first else { return false }
                    return (item.state == .failed) == failed
                }
                guard let item = app.workspace.selectedPendingOutgoingMediaMessages.first,
                    (item.replyContext != nil) == replying
                else { return false }
                return (item.state == .failed) == failed
            }
        }

        static let receiving = DebugSection(
            "Receiving Attachments",
            [
                DebugScreen(
                    "invitation", "Pictures, videos, files and voice messages wait for a click.",
                    .chat(
                        "Weekend Walk",
                        [
                            DebugMessage(.carol, "Come along on Saturday!", 50),
                            DebugMessage(.dan, "The coast path", 46).carrying(.photo(.sea), .video(.sea)),
                            DebugMessage(.erin, "", 40).carrying(.voice()),
                            DebugMessage(.carol, "", 33).carrying(.pdf("Coast path.pdf")),
                        ]
                    ) {
                        $0.isInvitation = true
                        $0.isMine = false
                        $0.admins = [.carol]
                    }
                ).shows { $0.chatModel?.snapshot?.pendingConfirmation == true },
                loading("photo", "A picture is still downloading.", .photo(.sunset)),
                loading("video", "A video is still downloading.", .video(.sea)),
                loading("voice message", "A recording is still downloading.", .voice()),
                loading("document", "A document is still downloading.", .pdf()),
                DebugScreen(
                    "damaged picture", "The picture arrived but can’t be drawn.",
                    .chat([DebugMessage(.dan, "", 5).carrying(damaged)])
                ).shows { app in
                    guard let item = app.workspace.transcript.messages.last, let file = item.mediaAttachments.first,
                        case .loaded = app.workspace.mediaDownloadState(for: item, attachment: file)
                    else { return false }
                    return true
                },
            ])

        private static let damaged = DebugMedia.file(
            "Hill.jpg", "image/jpeg", kind: .jpeg, openClass: .media,
            data: Data(DebugMedia.photo(.forest).data.prefix(36)))

        private static func loading(_ title: String, _ note: String, _ media: DebugMedia) -> DebugScreen {
            DebugScreen(
                title, note,
                .chat([DebugMessage(.carol, "", 4).carrying(media)]).preparing { app in
                    app.holdDownload()
                }
            ).shows { $0.hasLoadedChat && $0.runtime.didReachMediaDownloadGate }
        }

        static let downloads = DebugSection(
            "Chat Downloads",
            [
                download("saved", "Both photos were saved.", saved: 2),
                download("partly saved", "Only one photo could be saved.", saved: 1),
                download("couldn’t save", "Neither photo could be saved.", saved: 0),
                DebugScreen(
                    "not saved, and a message refused", "Two notices share the corner of the window.",
                    .chat(club).then { app in
                        _ = await app.openConversation()
                        app.session.accountScope?.mediaDownloadNotices.report(
                            MediaDownloadResult(savedFileURLs: [], failedCount: 1),
                            chatId: DebugFixtures.groupIdHex, chat: .namedGroup("Book Club"))
                        refuse(app)
                    }
                ).shows {
                    $0.session.accountScope?.mediaDownloadNotices.notice != nil
                        && $0.session.accountScope?.refusedIntents.notice != nil
                },
                DebugScreen(
                    "missing chat", "Show in Chat can’t find the conversation.",
                    .chat(club).then { app in
                        _ = await app.openConversation()
                        app.mediaLibrary.openAttachmentSource(
                            groupIdHex: DebugChat.id(44), messageIdHex: DebugChat.id(45))
                    }
                ).shows { $0.workspace.backgroundStatus != nil },
            ])

        private static func download(_ title: String, _ note: String, saved: Int) -> DebugScreen {
            let photos = [DebugMedia.photo(.sea), .photo(.dawn)]
            return DebugScreen(
                title, note,
                .chat("Photo Walk", [DebugMessage(.dan, "", 18).carrying(photos)])
                    .then { app in
                        guard await app.lastMessage() != nil else { return }
                        let root = URL(fileURLWithPath: app.runtime.storageRootPath)
                        let urls = photos.prefix(saved).compactMap { photo -> URL? in
                            let url = root.appendingPathComponent(photo.fileName)
                            do {
                                try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
                                try photo.data.write(to: url)
                                return url
                            } catch { return nil }
                        }
                        app.session.accountScope?.mediaDownloadNotices.report(
                            MediaDownloadResult(savedFileURLs: urls, failedCount: 2 - urls.count),
                            chatId: DebugFixtures.groupIdHex, chat: .namedGroup("Photo Walk"))
                    }
            ).shows { $0.session.accountScope?.mediaDownloadNotices.notice?.savedCount == saved }
        }

        static let viewer = DebugSection(
            "Photos in Chat",
            [
                view("one photo", "A single picture fills the viewer.", [.photo(.forest)]),
                view(
                    "album", "The reader can step through three photos.", [.photo(.sea), .photo(.dawn), .photo(.city)]),
                DebugScreen(
                    "lockdown mode", "The last photo in the album waits for a click.",
                    .chat([
                        DebugMessage(.carol, "A few from the coast", 10).carrying(
                            DebugPictures.Scene.allCases.prefix(7).map { DebugMedia.photo($0) })
                    ]).preparing { app in
                        app.sidebarMediaPolicy = MediaAutoDownloadPolicy(isLockdownModeEnabled: true)
                    }.then { app in
                        await app.pressInMessage("Open image")
                        for _ in 0..<6 {
                            await app.press("Next image")
                            if app.shows("gallery.lockdownDownloadButton") { break }
                        }
                    }
                ).shows { $0.shows("gallery.lockdownDownloadButton") },
                view("animated picture", "The reader opened a moving picture.", [.gif()], gif: true),
                DebugScreen(
                    "loading", "The reader opened a picture before it finished downloading.",
                    .chat([DebugMessage(.dan, "", 8).carrying(.photo(.sea))]).preparing { $0.holdDownload() }.then {
                        app in
                        await app.pressInMessage("Open image")
                    }
                ).shows { $0.shows("Close") && $0.runtime.didReachMediaDownloadGate },
                DebugScreen(
                    "download failed", "The second picture couldn’t be downloaded.",
                    .chat([DebugMessage(.dan, "", 8).carrying(.photo(.dawn), .photo(.city).unavailable)]).then { app in
                        await app.pressInMessage("Open image")
                        await app.press("Next image")
                    }
                ).shows { $0.shows("Close") && $0.shows("Image unavailable") && $0.shows("Retry") },
                DebugScreen(
                    "damaged picture", "The reader opened a picture the Mac can’t display.",
                    .chat([DebugMessage(.dan, "", 8).carrying(damaged)]).then { app in
                        await app.pressInMessage("Open image")
                    }
                ).shows { $0.shows("Close") && $0.shows("Image unavailable") },
            ])

        private static func view(_ title: String, _ note: String, _ files: [DebugMedia], gif: Bool = false)
            -> DebugScreen
        {
            DebugScreen(
                title, note,
                .chat([DebugMessage(.dan, "", 15).carrying(files)]).then { app in
                    await app.pressInMessage(gif ? "Open GIF" : "Open image")
                }
            ).shows { $0.shows("Close") && ($0.shows("Next image") || files.count == 1) }
        }
    }

    extension DebugApp {
        func holdDownload() {
            runtime.mediaDownloadGateEnabled = true
            hold(runtime.mediaDownloadGate)
        }
    }
#endif
