//
//  DoubleClickReactionPreference.swift
//  whitenoise-mac
//
//  Persisted single standard Unicode emoji toggled by double-clicking a confirmed message bubble.
//

import Foundation
import Observation

/// The default emoji toggled when double-clicking a confirmed message bubble.
@MainActor
@Observable
final class DoubleClickReactionPreference {
    static let storageKey = "whitenoise.mac.doubleClickReaction"
    nonisolated static let defaultEmoji = "👍"

    @ObservationIgnored private let defaults: UserDefaults
    private(set) var emoji: String

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        let stored = defaults.string(forKey: Self.storageKey)
        let resolved = Self.resolved(stored)
        self.emoji = resolved
        if defaults.object(forKey: Self.storageKey) != nil, stored != resolved {
            defaults.set(resolved, forKey: Self.storageKey)
        }
    }

    @discardableResult
    func setEmoji(_ candidate: String) -> Bool {
        guard let sanitized = Self.validatedEmoji(candidate) else { return false }
        emoji = sanitized
        defaults.set(sanitized, forKey: Self.storageKey)
        return true
    }

    /// Back to the default `👍`, for Erase App Data.
    func reset() {
        emoji = Self.defaultEmoji
        defaults.removeObject(forKey: Self.storageKey)
    }

    nonisolated static func validatedEmoji(_ candidate: String) -> String? {
        let value = candidate.trimmingCharacters(in: .whitespacesAndNewlines)
        guard value.count == 1 else { return nil }
        let scalars = Array(value.unicodeScalars)
        // Any grapheme carrying an emoji-presentation scalar (pictographs, flags, skin tones, ZWJ
        // sequences) is a standard Unicode emoji.
        if scalars.contains(where: { $0.properties.isEmojiPresentation }) {
            return value
        }
        // Text-default emoji promoted with VS16 (e.g. "❤️", "☀️", "✈️") or ASCII keycaps
        // (e.g. "1️⃣", "#️⃣", "*️⃣") require an actual emoji base scalar — rejecting ordinary text
        // like "a\u{FE0F}", standalone "\u{FE0F}", or bare "1\u{FE0F}".
        guard scalars.contains(where: { $0.value == 0xFE0F }),
            let emojiBase = scalars.first(where: { $0.properties.isEmoji })
        else { return nil }
        if emojiBase.isASCII {
            guard scalars.contains(where: { $0.value == 0x20E3 }) else { return nil }
        }
        return value
    }

    nonisolated static func resolved(_ stored: String?) -> String {
        guard let stored, let sanitized = validatedEmoji(stored) else {
            return defaultEmoji
        }
        return sanitized
    }
}
