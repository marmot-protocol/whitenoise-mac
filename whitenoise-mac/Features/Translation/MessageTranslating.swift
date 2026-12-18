import Foundation
import NaturalLanguage
import Translation

/// Whether the Mac can translate a text into a language, as Apple's `LanguageAvailability`
/// reports it, without prompting for anything.
nonisolated enum MessageTranslationAvailability: Equatable, Sendable {
    /// Both languages are on this Mac.
    case installed
    /// The pair is supported but a language still has to be downloaded; translating prompts for it.
    case supported
    /// The pair cannot be translated here.
    case unsupported
}

/// Why a translator call failed, independent of the framework's own error type, so the model and
/// its tests never depend on `TranslationError`.
nonisolated enum MessageTranslatorError: Error, Equatable {
    case unsupportedLanguagePairing
    case unableToIdentifyLanguage
    case nothingToTranslate
    /// Anything else, including a download the person declined.
    case other
}

nonisolated struct MessageTranslatorOutput: Equatable, Sendable {
    let text: String
    /// The language the framework detected the source as.
    let sourceLanguage: Locale.Language?
}

/// What `MessageTranslationViewModel.drain(using:)` translates with. Production wraps the
/// `TranslationSession` a `.translationTask` closure is handed (`SessionMessageTranslator`), which
/// must never escape that closure; tests inject a fake.
protocol MessageTranslating {
    /// The language the session translates into, or nil when it does not say (the drain then
    /// takes the model's target at the moment it starts).
    var target: Locale.Language? { get }
    /// The dominant language of `text`, or nil when it cannot be told.
    func dominantLanguage(of text: String) -> Locale.Language?
    func availability(for text: String, to target: Locale.Language) async throws -> MessageTranslationAvailability
    /// Translates `text` into the session's target. Prompts for a missing language download first.
    func translate(_ text: String) async throws -> MessageTranslatorOutput
}

/// Wraps the session `.translationTask` hands its closure. Built inside the closure and dropped
/// when it returns: a session used after its closure or its view has gone traps.
struct SessionMessageTranslator: MessageTranslating {
    let session: TranslationSession

    var target: Locale.Language? { session.targetLanguage }

    func dominantLanguage(of text: String) -> Locale.Language? {
        MessageLanguageDetection.dominantLanguage(of: text)
    }

    func availability(for text: String, to target: Locale.Language) async throws -> MessageTranslationAvailability {
        do {
            switch try await LanguageAvailability().status(for: text, to: target) {
            case .installed: return .installed
            case .supported: return .supported
            case .unsupported: return .unsupported
            @unknown default: return .unsupported
            }
        } catch {
            throw MessageTranslatorError(error)
        }
    }

    func translate(_ text: String) async throws -> MessageTranslatorOutput {
        do {
            let response = try await session.translate(text)
            return MessageTranslatorOutput(text: response.targetText, sourceLanguage: response.sourceLanguage)
        } catch {
            throw MessageTranslatorError(error)
        }
    }
}

extension MessageTranslatorError {
    nonisolated init(_ error: any Error) {
        if let error = error as? MessageTranslatorError {
            self = error
        } else if TranslationError.unsupportedLanguagePairing ~= error
            || TranslationError.unsupportedSourceLanguage ~= error
            || TranslationError.unsupportedTargetLanguage ~= error
        {
            self = .unsupportedLanguagePairing
        } else if TranslationError.unableToIdentifyLanguage ~= error {
            self = .unableToIdentifyLanguage
        } else if TranslationError.nothingToTranslate ~= error {
            self = .nothingToTranslate
        } else {
            self = .other
        }
    }
}

nonisolated enum MessageLanguageDetection {
    /// NaturalLanguage's best guess, on this Mac, for short chat text. Nil below a confident guess,
    /// so a two-word message is not declared to be in the wrong language.
    static func dominantLanguage(of text: String) -> Locale.Language? {
        let recognizer = NLLanguageRecognizer()
        recognizer.processString(text)
        guard let language = recognizer.dominantLanguage, language != .undetermined else { return nil }
        let confidence = recognizer.languageHypotheses(withMaximum: 1)[language] ?? 0
        guard confidence >= 0.6 else { return nil }
        return Locale.Language(identifier: language.rawValue)
    }

    /// Whether two languages are the same for translation purposes: the language code, and the
    /// script (Simplified and Traditional Chinese are different targets). A side that states no
    /// script takes its likely one, so a plain `zh` is Simplified and never matches `zh-Hant`.
    static func isSameLanguage(_ lhs: Locale.Language, _ rhs: Locale.Language) -> Bool {
        guard let left = lhs.languageCode, let right = rhs.languageCode, left == right else { return false }
        if let leftScript = likelyScript(of: lhs), let rightScript = likelyScript(of: rhs) {
            return leftScript == rightScript
        }
        return true
    }

    private static func likelyScript(of language: Locale.Language) -> Locale.Script? {
        language.script ?? Locale.Language(identifier: language.maximalIdentifier).script
    }
}
