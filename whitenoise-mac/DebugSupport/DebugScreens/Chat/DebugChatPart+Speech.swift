// coverage:ignore-file
//
//  DebugChatPart+Speech.swift
//
//  Reading a message and transcribing a voice note without using a system voice or speech model.
//

#if DEBUG
    import Foundation

    extension DebugChatPart {
        private enum Reading { case playing, paused, fallback, missing, deleted }

        static let reading = DebugSection(
            "Reading Messages Aloud",
            [
                read("playing", "The Mac is reading a message aloud.", .playing),
                read("paused", "The reader has paused between sentences.", .paused),
                read("another voice", "The Mac is using a different voice for this language.", .fallback),
                read("no voices", "The Mac has no voices installed.", .missing),
                read("message gone", "The message was removed while it was being read.", .deleted),
            ])

        private static func read(_ title: String, _ note: String, _ state: Reading) -> DebugScreen {
            let text = "The bridge is closed today. Follow the path by the water instead. We’ll meet you at the mill."
            let voices =
                state == .missing
                ? [] : [ReadAloudVoice(identifier: "river", language: state == .fallback ? "fr-FR" : "en-GB")]
            return DebugScreen(
                title, note,
                .chat([DebugMessage(.carol, text, 14)])
                    .preparing { app in
                        app.prepareConversation = { scope, id in
                            _ = scope.conversationModel(
                                groupIdHex: id, makeReadAloudSpeaker: { QuietChatSpeaker() },
                                readAloudVoices: { voices })
                        }
                    }.then { app in
                        guard let item = await app.lastMessage(), let reader = app.chatModel?.readAloud else { return }
                        reader.start(
                            ReadAloudRequest(
                                messageId: item.id, text: text,
                                sourceDigest: MessageTranslationSource.digest(of: item.body), language: "en"))
                        if state == .paused { reader.pause() }
                        if state == .deleted { app.removeLastMessage() }
                    }
            ).shows { app in
                guard let reader = app.chatModel?.readAloud else { return false }
                switch state {
                case .playing: return reader.isPlaying && reader.notice == nil
                case .paused: return reader.canResume
                case .fallback: return reader.isPlaying && reader.notice == .fallbackVoice
                case .missing: return reader.notice == .noVoice
                case .deleted: return reader.notice == .sourceUnavailable
                }
            }
        }

        static let transcripts = DebugSection(
            "Voice Message Transcripts",
            [
                transcript(
                    "shown", "The reader can see the words under a recording.",
                    .transcribed(text: directions, isShown: true)),
                transcript(
                    "hidden", "The reader hid a finished transcript.", .transcribed(text: directions, isShown: false)),
                transcript("transcribing", "The Mac is turning speech into text.", .working),
                transcript("downloading", "The reader has asked for the speech model.", .downloadingModel),
                transcript("download needed", "The Mac needs a speech model first.", .failed(.modelNotInstalled)),
                transcript("try again", "The Mac couldn’t finish the transcript.", .failed(.recognitionFailed)),
                transcript("no speech", "The recording contains no speech.", .failed(.noSpeech)),
            ])
        private static let directions = "I’ve left your book with the neighbours. You can collect it after six."

        private static func transcript(_ title: String, _ note: String, _ phase: AudioTranscriptionPhase) -> DebugScreen
        {
            let voice = DebugMedia.voice(seconds: 8)
            return DebugScreen(
                title, note,
                .chat([DebugMessage(.dan, "", 18).carrying(voice).reacted("👍", by: [.me])])
                    .preparing { app in
                        let gate = app.holdAction()
                        let engine = AudioTranscriptionEngine(isAvailable: true) { _, _ in
                            switch phase {
                            case .working: await gate.passIfArmed()
                            case .downloadingModel: throw AudioTranscriptionFailure.modelNotInstalled
                            case .failed(let error): throw error
                            case .transcribed(let text, _): return text
                            }
                            throw CancellationError()
                        }
                        app.prepareConversation = { scope, id in
                            let model = AudioTranscriptionsViewModel(
                                engine: engine,
                                requestModelDownload: { _ in
                                    await gate.passIfArmed()
                                    return .notInstalled
                                })
                            _ = scope.conversationModel(groupIdHex: id, audioTranscriptions: model)
                        }
                    }.then { app in
                        guard let item = await app.lastMessage(), let attachment = item.mediaAttachments.first,
                            let model = app.chatModel?.audioTranscriptions
                        else { return }
                        let key = AudioTranscriptionKey(messageID: item.id, attachment: attachment)
                        model.transcribe(key, audio: voice.data)
                        if phase == .downloadingModel {
                            await app.wait { model.phase(for: key) == .failed(.modelNotInstalled) }
                            model.downloadModel(for: key, audio: voice.data)
                        } else if case .transcribed(_, false) = phase {
                            await app.wait { !model.isTranscribing(key) }
                            model.setShown(false, for: key)
                        }
                    }
            ).shows { $0.chatModel?.audioTranscriptions.phases.values.contains(phase) == true }
        }
    }

    private final class QuietChatSpeaker: ReadAloudSpeaking {
        var onUtteranceFinished: ((Int) -> Void)?
        func speak(_ text: String, voiceIdentifier: String?, token: Int) {}
        func pause() {}
        func resume() {}
        func stop() {}
    }
#endif
