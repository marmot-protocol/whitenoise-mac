// coverage:ignore-file
//
//  DebugChatPart+Translation.swift
//
//  The conversation’s translation queue, answered locally without a language download.
//

#if DEBUG
    import Foundation
    import MarmotKit

    extension DebugChatPart {
        static let translating = DebugSection(
            "Translating Messages",
            [
                translation("translated", "The reader translated a message into English.", .translated),
                translation("original", "The reader switched back to the original wording.", .original),
                translation("translating", "The translation is still in progress.", .working),
                translation("download cancelled", "The reader cancelled the language download.", .cancelled),
                translation(
                    "unsupported language", "The Mac can’t translate this language into English.", .unsupported),
                translation("already in english", "The original message is already in English.", .same),
            ])

        private static func translation(_ title: String, _ note: String, _ answer: ChatTranslator.Answer) -> DebugScreen
        {
            let text =
                switch answer {
                case .same: "See you by the old bridge at seven."
                case .unsupported: "Vidimo se kod starog mosta u sedam."
                default: "Nos vemos junto al puente viejo a las siete."
                }
            let scenario = DebugScenario.chat(
                "Weekend Walk",
                [
                    DebugMessage(.me, "Where are we meeting?", 15), DebugMessage(.carol, text, 8),
                ]
            ).then { app in
                guard let model = await app.openConversation(), let message = model.snapshot?.messages.last else {
                    return
                }
                let id = message.timeline.messageIdHex
                let translator = ChatTranslator(answer: answer, gate: answer == .working ? app.holdAction() : nil)
                let translation = model.translation
                translation.setTarget(Locale.Language(identifier: "en"))
                translation.request(
                    MessageTranslationRequest(
                        messageId: id, text: text,
                        sourceDigest: MessageTranslationSource.digest(of: text)))
                // Take this request before SwiftUI’s translation host wakes up.
                await translation.drain(using: translator)
                if answer == .original { translation.showOriginal(messageId: id) }
            }
            return DebugScreen(title, note, scenario).shows { app in
                guard let model = app.chatModel, let id = model.snapshot?.messages.last?.timeline.messageIdHex,
                    let phase = model.translation.phase(for: id)
                else { return false }
                switch (answer, phase) {
                case (.translated, .translated), (.original, .showingOriginal), (.working, .translating),
                    (.cancelled, .failed(.downloadCancelled)), (.unsupported, .failed(.unsupportedPair)),
                    (.same, .failed(.alreadyInTarget)):
                    return true
                default: return false
                }
            }
        }
    }

    private struct ChatTranslator: MessageTranslating {
        enum Answer { case translated, original, working, cancelled, unsupported, same }
        let answer: Answer
        let gate: AsyncFfiGate?
        var target: Locale.Language? { Locale.Language(identifier: "en") }

        func dominantLanguage(of text: String) -> Locale.Language? {
            Locale.Language(identifier: answer == .same ? "en" : answer == .unsupported ? "sr" : "es")
        }

        func availability(for text: String, to target: Locale.Language) async throws -> MessageTranslationAvailability {
            switch answer {
            case .unsupported: .unsupported
            case .cancelled: .supported
            default: .installed
            }
        }

        func translate(_ text: String) async throws -> MessageTranslatorOutput {
            await gate?.passIfArmed()
            if answer == .cancelled { throw MessageTranslatorError.other }
            return MessageTranslatorOutput(
                text: "See you by the old bridge at seven.", sourceLanguage: dominantLanguage(of: text))
        }
    }
#endif
