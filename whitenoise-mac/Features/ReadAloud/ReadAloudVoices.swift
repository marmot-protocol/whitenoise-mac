import AVFoundation
import Foundation

/// A voice installed on this Mac. Read Aloud only ever uses installed voices, so it works offline
/// and no message text leaves the device.
nonisolated struct ReadAloudVoice: Equatable, Sendable {
    let identifier: String
    /// BCP 47, as `AVSpeechSynthesisVoice.language` reports it (`en-US`).
    let language: String
    /// Higher is better: default, enhanced, premium.
    var quality: Int = 0

    var languageCode: String { Self.languageCode(of: language) }

    static func languageCode(of identifier: String) -> String {
        String(identifier.split(whereSeparator: { $0 == "-" || $0 == "_" }).first ?? "").lowercased()
    }
}

/// Which voice reads a passage.
nonisolated enum ReadAloudVoiceChoice: Equatable, Sendable {
    /// A voice for the passage's language (or for the reader's, when the language is unknown).
    case matched(identifier: String)
    /// No voice for the passage's language is installed; another voice reads it.
    case fallback(identifier: String)
    /// No voice is installed at all.
    case unavailable
}

nonisolated enum ReadAloudVoiceResolver {
    /// Picks the best installed voice for `language`: one in that language, in the reader's
    /// region where there is one, highest quality first. Without one, a voice in the reader's
    /// first language, or failing that any voice, as a fallback.
    static func choose(
        for language: String?,
        preferredLanguages: [String],
        voices: [ReadAloudVoice]
    ) -> ReadAloudVoiceChoice {
        guard !voices.isEmpty else { return .unavailable }
        if let language,
            let voice = best(
                forLanguageCode: ReadAloudVoice.languageCode(of: language),
                preferredLanguages: preferredLanguages, voices: voices)
        {
            return .matched(identifier: voice.identifier)
        }
        let readerVoice = preferredLanguages.lazy.compactMap { preferred in
            best(
                forLanguageCode: ReadAloudVoice.languageCode(of: preferred),
                preferredLanguages: preferredLanguages, voices: voices)
        }.first
        let voice = readerVoice ?? voices[0]
        return language == nil ? .matched(identifier: voice.identifier) : .fallback(identifier: voice.identifier)
    }

    private static func best(
        forLanguageCode code: String,
        preferredLanguages: [String],
        voices: [ReadAloudVoice]
    ) -> ReadAloudVoice? {
        let candidates = voices.filter { $0.languageCode == code }
        guard !candidates.isEmpty else { return nil }
        let preferredRegions = preferredLanguages.filter { ReadAloudVoice.languageCode(of: $0) == code }
            .map { $0.replacingOccurrences(of: "_", with: "-").lowercased() }
        func regionRank(_ voice: ReadAloudVoice) -> Int {
            preferredRegions.firstIndex(of: voice.language.lowercased()) ?? preferredRegions.count
        }
        return candidates.enumerated().min { lhs, rhs in
            let (left, right) = (lhs.element, rhs.element)
            if regionRank(left) != regionRank(right) { return regionRank(left) < regionRank(right) }
            if left.quality != right.quality { return left.quality > right.quality }
            return lhs.offset < rhs.offset
        }?.element
    }
}

extension ReadAloudVoice {
    /// The voices installed on this Mac, less the novelty ones (Bells, Bubbles, …) and personal
    /// voices, which need a permission Read Aloud does not ask for.
    static func installed() -> [ReadAloudVoice] {
        AVSpeechSynthesisVoice.speechVoices()
            .filter { voice in
                !voice.voiceTraits.contains(.isNoveltyVoice) && !voice.voiceTraits.contains(.isPersonalVoice)
            }
            .map { ReadAloudVoice(identifier: $0.identifier, language: $0.language, quality: $0.quality.rawValue) }
    }
}

/// Where a voice is added: System Settings › Accessibility › Spoken Content › System Voice.
nonisolated enum ReadAloudSettings {
    static let spokenContentURL = URL(
        string: "x-apple.systempreferences:com.apple.Accessibility-Settings.extension?SpokenContent")
}
