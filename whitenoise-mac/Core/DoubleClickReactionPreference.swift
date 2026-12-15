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
        EmojiPresentation.singleEmoji(in: candidate)
    }

    nonisolated static func resolved(_ stored: String?) -> String {
        guard let stored, let sanitized = validatedEmoji(stored) else {
            return defaultEmoji
        }
        return sanitized
    }
}
