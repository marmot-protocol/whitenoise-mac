// coverage:ignore-file
//
//  DebugChatPart+Speech.swift
//
//  Reading a message and transcribing a voice note without using a system voice or speech model.
//

#if DEBUG
    import Foundation
    import MarmotKit

    extension DebugChatPart {
        private enum Reading { case playing, assistant, paused, recording, selecting, left, fallback, missing, deleted }

        static let reading = DebugSection(
            "Reading Messages Aloud",
            [
                read("playing", "The Mac is reading a message aloud.", .playing),
                read("beside an assistant", "The voice controls sit above the assistant’s own bar.", .assistant),
                read("paused", "The reader has paused between sentences.", .paused),
                read("while recording", "Reading waits while the reader records a voice message.", .recording),
                read("selecting messages", "The voice controls stay above the selection bar.", .selecting),
                read("after leaving", "You can still listen to messages after leaving a group.", .left),
                read("another voice", "The Mac is using a different voice for this language.", .fallback),
                read("no voices", "The Mac has no voices installed.", .missing),
                read("message gone", "The message was removed while it was being read.", .deleted),
            ])

        private static func read(_ title: String, _ note: String, _ state: Reading) -> DebugScreen {
            let text = "The bridge is closed today. Follow the path by the water instead. We’ll meet you at the mill."
            let voices =
                state == .missing
                ? [] : [ReadAloudVoice(identifier: "river", language: state == .fallback ? "fr-FR" : "en-GB")]
            let chat =
                state == .assistant
                ? DebugAgentsPart.chat([
                    DebugAgentsPart.session(), DebugAgentsPart.prompt, DebugMessage(DebugAgentsPart.guide, text, 6),
                    DebugAgentsPart.running,
                ])
                : .chat([DebugMessage(.carol, text, 14)]) {
                    if state == .left {
                        $0.membership = .left
                        $0.isMine = false
                        $0.admins = [.carol]
                    }
                }
            return DebugScreen(
                title, note,
                chat.preparing { app in
                    app.prepareConversation = { scope, id in
                        _ = scope.conversationModel(
                            groupIdHex: id, makeReadAloudSpeaker: { QuietChatSpeaker() },
                            readAloudVoices: { voices })
                    }
                }.then { app in
                    guard await app.lastMessage() != nil,
                        let item = app.workspace.transcript.messages.last(where: { $0.body.contains("The bridge is") }),
                        let reader = app.chatModel?.readAloud
                    else { return }
                    reader.start(
                        ReadAloudRequest(
                            messageId: item.id, text: text,
                            sourceDigest: MessageTranslationSource.digest(of: item.body), language: "en"))
                    if state == .selecting { app.workspace.beginMessageSelection(item) }
                    if state == .paused || state == .recording { reader.pause() }
                    if state == .recording {
                        app.workspace.isRecordingVoiceMessage = true
                        for step in 1...40 {
                            let time = Double(step) * VoiceRecordingLevelMeter.sampleIntervalSeconds
                            let power = Float(-33 + 10 * sin(time * 9) + 7 * sin(time * 16))
                            app.workspace.appendVoiceRecordingLevels(
                                averagePower: power, peakPower: power + 7, recordedSeconds: time)
                            app.workspace.voiceRecordingDurationSeconds = time
                        }
                    }
                    if state == .deleted { app.removeLastMessage() }
                }
            ).shows { app in
                guard let reader = app.chatModel?.readAloud else { return false }
                switch state {
                case .playing: return reader.isPlaying && reader.notice == nil
                case .assistant: return reader.isPlaying && app.canPress("Stop") && app.shows("Summit")
                case .selecting: return reader.isPlaying && app.workspace.isTimelineSelectionMode
                case .left: return reader.isPlaying && app.workspace.selectedChat?.isNoLongerMember == true
                case .paused: return reader.canResume
                case .recording:
                    return reader.isActive && !reader.isPlaying && !reader.canResume && app.shows("Resume Reading")
                        && app.shows("composer.voiceRecording.send")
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
