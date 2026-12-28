import Foundation

/// What came of translating a message nobody asked about. Unlike a manual request it never prompts:
/// a language that would have to be downloaded, or chosen by the reader, leaves the message alone.
nonisolated enum AutomaticTranslationOutcome: Equatable, Sendable {
    case translated(text: String, sourceLanguage: Locale.Language?)
    /// Already in the target language, in no language that can be told, or not translatable here.
    case leftAsIs
    case languageMissing
    case cancelled

    @MainActor
    static func of(
        _ text: String,
        into target: Locale.Language,
        using translator: some MessageTranslating
    ) async -> AutomaticTranslationOutcome {
        guard let detected = translator.dominantLanguage(of: text),
            !MessageLanguageDetection.isSameLanguage(detected, target)
        else { return .leftAsIs }
        do {
            let availability = try await translator.availability(for: text, to: target)
            if Task.isCancelled { return .cancelled }
            switch availability {
            case .installed: break
            case .supported: return .languageMissing
            case .unsupported: return .leftAsIs
            }
            let output = try await translator.translate(text)
            if Task.isCancelled { return .cancelled }
            if let source = output.sourceLanguage, MessageLanguageDetection.isSameLanguage(source, target) {
                return .leftAsIs
            }
            // A name or "OK" comes back as it went in; a footnote on it would say nothing.
            guard output.text.trimmingCharacters(in: .whitespacesAndNewlines) != text else { return .leftAsIs }
            return .translated(text: output.text, sourceLanguage: output.sourceLanguage ?? detected)
        } catch {
            return Task.isCancelled ? .cancelled : .leftAsIs
        }
    }
}
