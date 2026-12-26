// coverage:ignore-file
//
//  DebugComposerPart+Speech.swift
//
//  The live recording meter and dictation without a microphone.
//

#if DEBUG
    import Foundation

    extension DebugComposerPart {
        private static func take(_ title: String, _ note: String, seconds: Double, replying: Bool = false)
            -> DebugScreen
        {
            DebugScreen(
                title, note,
                walk.then { app in
                    if replying { await reply(app) } else { _ = await app.openConversation() }
                    let workspace = app.workspace
                    workspace.isRecordingVoiceMessage = true
                    let interval = VoiceRecordingLevelMeter.sampleIntervalSeconds
                    var elapsed = 0.0
                    @MainActor func sample() {
                        elapsed += interval
                        let power = Float(-33 + 10 * sin(elapsed * 9) + 7 * sin(elapsed * 16))
                        workspace.appendVoiceRecordingLevels(
                            averagePower: power, peakPower: power + 7, recordedSeconds: elapsed)
                    }
                    while elapsed < seconds { sample() }
                    while workspace.isRecordingVoiceMessage && !Task.isCancelled {
                        sample()
                        workspace.voiceRecordingDurationSeconds = elapsed
                        try? await Task.sleep(for: VoiceRecordingLevelMeter.sampleInterval)
                    }
                }
            ).shows {
                $0.workspace.isRecordingVoiceMessage && !$0.workspace.voiceRecordingSamples.isEmpty
                    && $0.workspace.voiceRecordingDurationSeconds >= seconds
                    && ($0.workspace.replyDraftContext != nil) == replying
            }
        }

        static let recording = DebugSection(
            "Voice Recording",
            [
                take("just started", "You’ve started recording a voice message.", seconds: 0),
                take("long take", "You’ve been recording for over a minute.", seconds: 83).council("comp-voice"),
                take("reply", "You’re answering Carol with a voice message.", seconds: 8, replying: true),
                DebugScreen(
                    "sending", "Your recording is being prepared to send.",
                    walk.then { app in
                        let model = await app.openConversation()
                        model?.isSendingRecordedTake = true
                    }
                ).shows { $0.shows("Sending…") },
                DebugScreen(
                    "getting ready", "The microphone is getting ready to record.",
                    walk.then { app in
                        _ = await app.openConversation()
                        app.workspace.isPreparingVoiceRecording = true
                    }
                ).shows {
                    $0.hasLoadedChat && $0.workspace.isPreparingVoiceRecording && !$0.workspace.isRecordingVoiceMessage
                        && $0.shows("Voice Message")
                },
            ])

        private enum Speech {
            case starting, empty, speaking, finishing, interrupted
            case failure(DictationFailure)

            func script(_ gate: AsyncFfiGate) -> DictationEngine {
                DictationEngine { _, update, _ in
                    if case .failure(let error) = self { throw error }
                    if case .starting = self { await gate.passIfArmed() }
                    var words = DictationTranscript()
                    switch self {
                    case .empty: break
                    default:
                        words.apply("I’ll meet you at the mill", isFinal: true)
                        words.apply(" just before", isFinal: false)
                        update(words)
                    }
                    return DictationSession(
                        finish: {
                            if case .finishing = self { await gate.passIfArmed() }
                            if case .interrupted = self { return DictationResult(text: words.text, isComplete: false) }
                            return DictationResult(text: words.text, isComplete: true)
                        }, cancel: { gate.release() })
                }
            }
        }

        private static func dictate(_ title: String, _ note: String, _ speech: Speech) -> DebugScreen {
            DebugScreen(
                title, note,
                walk.preparing { app in
                    let gate = app.runtime.composerActionGate
                    gate.isEnabled = true
                    app.dictationEngine = speech.script(gate)
                    app.workspace.preferences.dictation.setEnabled(true)
                }.then { app in
                    guard let model = await app.openConversation() else { return }
                    await app.press("Dictate")
                    switch speech {
                    case .interrupted, .finishing:
                        await app.wait { model.dictation.state == .listening && !app.workspace.draftText.isEmpty }
                        model.dictation.stop()
                    default: break
                    }
                }
            ).shows { app in
                guard let dictation = app.session.accountScope?.selectedConversationModel?.dictation else {
                    return false
                }
                switch speech {
                case .starting: return dictation.state == .starting && app.runtime.composerActionGate.didReach
                case .empty: return dictation.state == .listening && app.workspace.draftText.isEmpty
                case .speaking: return dictation.state == .listening && app.workspace.draftText.contains("mill")
                case .finishing: return dictation.state == .finishing && app.runtime.composerActionGate.didReach
                case .interrupted: return dictation.notice == .stoppedEarly && !app.workspace.draftText.isEmpty
                case .failure(let error): return dictation.notice == DictationNotice(startError: error)
                }
            }
        }

        static let dictating = DebugSection(
            "Message Dictation",
            [
                dictate("listening", "Dictation is listening for your first words.", .empty),
                dictate("mid-sentence", "You’re still speaking as the words appear.", .speaking).council(
                    "comp-dictating"),
                dictate("getting ready", "Dictation is starting up.", .starting),
                dictate("finishing", "You’ve stopped speaking and the last words are settling.", .finishing),
                dictate("microphone access", "Dictation can’t use the microphone.", .failure(.permissionDenied)),
                dictate("downloading", "Your Mac is downloading the speech model.", .failure(.modelDownloading)),
                dictate("stopped early", "Dictation stopped before you finished speaking.", .interrupted),
                dictate(
                    "unsupported language", "Dictation isn’t available for your language.",
                    .failure(.unsupportedLanguage)),
                dictate("couldn’t start", "The speech recogniser couldn’t start.", .failure(.startFailed)),
            ])
    }
#endif
