// coverage:ignore-file
//
//  DebugComposerPart.swift
//
//  Writing a message in the walking group.
//

#if DEBUG
    import AppKit
    import MarmotKit

    enum DebugComposerPart {
        static let part: DebugPart = {
            var sections = [
                writing, expansion, replies, attachments, drops, recording, voice, suggestions, buttons, emojiBrowser,
                emojiDetail,
            ]
            // Earlier systems track a native menu when the plus button is pressed.
            if #available(macOS 26, *) { sections += [dictating, gifs, stickerPicker, packs, pack] }
            sections += [languages, translations, invites, readOnly, leave]
            return DebugPart(title: "Composer", sections: sections)
        }()

        static var walk: DebugScenario {
            .chat(
                "Sunday Walks",
                [
                    DebugMessage(.dan, "Is the footbridge open again?", 32),
                    DebugMessage(.erin, "Yes, I crossed it yesterday.", 27),
                    DebugMessage(.me, "Let’s meet at the mill at ten.", 14),
                    DebugMessage(
                        .carol,
                        "Can you send the route and a few photos? I want to see how steep the last stretch is before I bring the little ones.",
                        3),
                ])
        }

        static let plan = """
            Sunday’s walk
            10.00 Meet at the mill
            10.15 Cross the footbridge
            10.45 Stop at the old oak
            11.15 Take the path to the ridge
            12.00 Picnic by the lake
            13.00 Back through the woods
            14.30 Tea at the mill

            Remember to bring water and a waterproof.
            """

        static func draft(_ title: String, _ note: String, _ text: String) -> DebugScreen {
            DebugScreen(
                title, note,
                walk.then { app in
                    _ = await app.openConversation()
                    app.workspace.draftText = text
                }
            ).shows { $0.hasLoadedChat && $0.workspace.draftText == text && $0.workspace.canSend }
        }

        static let writing = DebugSection(
            "Message Field",
            [
                draft("one line", "You’ve started writing a message.", "I’ll send the map in a moment.").council(
                    "comp-text"),
                draft("several lines", "Your draft is long enough to scroll.", plan).council("comp-multiline"),
                DebugScreen(
                    "sending", "Your message has left the field and is being sent.",
                    walk.then { app in
                        _ = await app.openConversation()
                        app.workspace.draftText = "I’ll send the map in a moment."
                        app.runtime.messageDraftReadGate.isEnabled = true
                        app.runtime.messageActionGateEnabled = true
                        _ = await app.workspace.sendDraft()
                    }
                ).shows {
                    $0.workspace.isSending && $0.runtime.messageDraftReadGate.didReach && $0.workspace.draftText.isEmpty
                },
                DebugScreen("empty", "You’ve opened a chat and can start typing.", walk).shows {
                    $0.hasLoadedChat && $0.workspace.draftText.isEmpty
                        && $0.window?.firstResponder is ComposerPasteInterceptingTextView
                }.council("comp-empty"),
                DebugScreen(
                    "dictation off", "You’ve turned off dictation in Settings.",
                    walk.preparing {
                        $0.workspace.preferences.dictation.setEnabled(false)
                    }
                ).shows {
                    $0.hasLoadedChat && !$0.workspace.preferences.dictation.isEnabled && $0.shows("Voice Message")
                },
            ])

        static func reply(_ app: DebugApp) async {
            _ = await app.openConversation()
            if let message = app.workspace.transcript.messages.last { app.workspace.startReply(to: message) }
        }

        static func edit(_ app: DebugApp) async {
            _ = await app.openConversation()
            if let message = app.workspace.transcript.messages.dropLast().last {
                app.workspace.startEditingMessage(message)
            }
        }

        static let correction = "Let’s meet at the mill at half past ten."

        static let replies = DebugSection(
            "Replies and Edits",
            [
                DebugScreen("reply", "You’re answering Carol’s question.", walk.then(reply))
                    .shows { $0.workspace.replyDraftContext != nil }.council("comp-reply"),
                DebugScreen(
                    "reply with photos", "You’ve added two photos to your reply.",
                    walk.then { app in
                        await reply(app)
                        stage([.photo(.forest), .photo(.meadow)], in: app)
                    }
                ).shows { $0.workspace.replyDraftContext != nil && $0.workspace.pendingMediaAttachments.count == 2 },
                DebugScreen("editing", "You’ve chosen a message to edit.", walk.then(edit))
                    .shows { $0.workspace.editingMessageContext?.originalWireBody == $0.workspace.draftText }
                    .council("comp-edit-unchanged"),
                DebugScreen(
                    "changed", "You’ve corrected the meeting time and can save the change.",
                    walk.then { app in
                        await edit(app)
                        app.workspace.draftText = correction
                    }
                ).shows { $0.workspace.editingMessageContext != nil && $0.workspace.draftText == correction }
                    .council("comp-edit-changed"),
                DebugScreen(
                    "saving", "Your correction is being sent.",
                    walk.preparing {
                        $0.runtime.messageActionGateEnabled = true
                    }.then { app in
                        await edit(app)
                        app.workspace.draftText = correction
                        _ = await app.workspace.sendDraft()
                    }
                ).shows {
                    $0.workspace.isSending && $0.workspace.editingMessageContext != nil
                        && $0.runtime.messageActionGate.didReach
                },
            ])

        static func stage(_ items: [DebugMedia], in app: DebugApp, voice: Bool = false) {
            guard let key = app.workspace.selectedComposerDraftKey else { return }
            for item in items {
                let attachment = PendingMediaAttachment(
                    fileName: item.fileName, mediaType: item.mediaType, data: item.data, dim: nil,
                    durationSeconds: item.kind == .wave ? 8 : nil,
                    waveformSamples: voice ? (0..<80).map { CGFloat(0.15 + 0.7 * abs(sin(Double($0) * 1.7))) } : [],
                    isVoiceMessage: voice)
                _ = app.workspace.appendPendingMediaAttachment(attachment, for: key)
            }
        }

        static let attachments = DebugSection(
            "Draft Attachments",
            [
                DebugScreen(
                    "photos and directions", "You’ve added a map and two pictures to your message.",
                    walk.then { app in
                        _ = await app.openConversation()
                        stage([.photo(.forest), .gif(), .pdf("Sunday walking route.pdf")], in: app)
                        app.workspace.draftText = "The last hill is easier than it looks."
                    }
                ).shows { $0.workspace.pendingMediaAttachments.count == 3 && !$0.workspace.draftText.isEmpty }
                    .council("comp-attach-multi"),
                DebugScreen(
                    "video and audio", "You’re sending a clip and a sound recording without a caption.",
                    walk.then { app in
                        _ = await app.openConversation()
                        stage([.video(), .song("Birdsong.wav", seconds: 8)], in: app)
                    }
                ).shows { $0.workspace.pendingMediaAttachments.count == 2 && $0.workspace.draftText.isEmpty },
                DebugScreen(
                    "ten attachments", "You can scroll along the full set of attachments.",
                    walk.then { app in
                        _ = await app.openConversation()
                        stage(DebugPictures.Scene.allCases.map { .photo($0, 480, 360) } + [.text()], in: app)
                    }
                ).shows { $0.workspace.pendingMediaAttachments.count == 10 },
                DebugScreen(
                    "custom emoji with photo", "A custom emoji can’t go in the same message as a photo.",
                    walk.then { app in
                        guard let model = await app.openConversation() else { return }
                        stage([.photo(.forest)], in: app)
                        app.workspace.draftText = "Found this little fellow :marmot:"
                        _ = await CustomEmojiComposerSend.send(workspace: app.workspace, conversation: model)
                    }
                ).shows { $0.session.accountScope?.selectedConversationModel?.customEmojiSender.errorMessage != nil },
            ])

        static func notice(_ title: String, _ note: String, _ failure: VoiceRecordingStartFailure) -> DebugScreen {
            DebugScreen(
                title, note,
                walk.then { app in
                    guard let model = await app.openConversation() else { return }
                    if failure == .sentAlone { app.workspace.draftText = "I’ll explain in a voice message." }
                    model.showVoiceRecordingNotice(failure)
                }
            ).shows { $0.session.accountScope?.selectedConversationModel?.voiceRecordingNotice == failure }
        }

        static let voice = DebugSection(
            "Voice Drafts",
            [
                DebugScreen(
                    "ready to play", "You’ve stopped recording and can listen before sending.",
                    walk.then { app in
                        _ = await app.openConversation()
                        stage([.voice()], in: app, voice: true)
                    }
                ).shows { $0.workspace.stagedVoiceMessage != nil },
                DebugScreen(
                    "playing", "You’re listening back to a voice message.",
                    walk.then { app in
                        _ = await app.openConversation()
                        // Keep the WAV header and silence the samples so opening the screen is quiet.
                        let clip = DebugMedia.voice()
                        var data = clip.data
                        data.resetBytes(in: 44..<data.count)
                        stage(
                            [
                                DebugMedia(
                                    fileName: clip.fileName, mediaType: clip.mediaType, data: data,
                                    kind: clip.kind, openClass: clip.openClass)
                            ], in: app, voice: true)
                        await app.press("Play")
                    }
                ).shows { $0.workspace.stagedVoiceMessage != nil && $0.shows("Stop") },
                DebugScreen(
                    "voice reply", "You’ve recorded an answer to Carol’s question.",
                    walk.then { app in
                        await reply(app)
                        stage([.voice()], in: app, voice: true)
                    }
                ).shows { $0.workspace.stagedVoiceMessage != nil && $0.workspace.replyDraftContext != nil },
                notice(
                    "microphone access", "The app doesn’t have permission to use the microphone.", .microphoneDenied),
                notice("text in the way", "You tried to record while the field still held a message.", .sentAlone),
                notice("couldn’t record", "The microphone couldn’t start recording.", .couldNotStart),
            ])
    }
#endif
