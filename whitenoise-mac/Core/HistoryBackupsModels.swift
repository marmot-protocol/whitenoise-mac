//
//  HistoryBackupsModels.swift
//  whitenoise-mac
//
//  Value types, error classification, recovery-phrase normalization, and redacted setup state
//  for encrypted chat-history backups and history-only restoration (#1339).
//

import Foundation
import MarmotKit

/// Confirmed backup state for the active account, as last reported by MDK.
nonisolated enum HistoryBackupStatus: Equatable, Sendable {
    case loading
    /// MarmotKit refused backups (`roster_unsupported`).
    case unavailable
    case off
    /// Backups are enabled; `thisDeviceWrites` indicates whether this Mac writes archives.
    case on(thisDeviceWrites: Bool)
    case loadFailed
}

nonisolated enum DeviceGroupRefusal {
    static let prefix = "device group refused: "
}

/// Typed recovery guidance mapped from MarmotKit refusal codes and transport errors.
nonisolated enum HistoryBackupProblem: Equatable, Sendable {
    case unavailable
    case wrongWords
    case setupExpired
    case busy
    case rosterUnavailable
    case invalidRestoreWords
    case restoreBusy
    case offline
    case failed(String?)

    static func classify(_ error: Error) -> HistoryBackupProblem {
        if case MarmotKitError.Runtime(let details) = error,
            details.hasPrefix(DeviceGroupRefusal.prefix)
        {
            let reason = String(details.dropFirst(DeviceGroupRefusal.prefix.count))
                .trimmingCharacters(in: .whitespacesAndNewlines)
            switch reason {
            case "roster_unsupported":
                return .unavailable
            case "recovery_words_mismatch":
                return .wrongWords
            case "recovery_words_not_started":
                return .setupExpired
            case "device_group_busy":
                return .busy
            case "roster_unavailable":
                return .rosterUnavailable
            case "backup_recovery_words", "backup_recovery_key":
                return .invalidRestoreWords
            case "backup_restore_busy":
                return .restoreBusy
            default:
                break
            }
        }
        if case MarmotKitError.NoUsableRelay = error {
            return .offline
        }
        if case MarmotKitError.TransportClosed = error {
            return .offline
        }
        return .failed(UserFacingError.message(for: error))
    }

    func message(in locale: Locale = .current) -> String {
        switch self {
        case .unavailable:
            L10n.string("History backups aren’t available in this build.", locale: locale)
        case .wrongWords:
            L10n.string(
                "Those words don’t match the recovery words generated for this setup. Check your saved copy and try again.",
                locale: locale
            )
        case .setupExpired:
            L10n.string(
                "These recovery words expired before confirmation. Start setup again for new words.", locale: locale)
        case .busy:
            L10n.string("Your devices are still syncing an earlier change. Try again in a moment.", locale: locale)
        case .rosterUnavailable:
            L10n.string("Your device list couldn’t be read right now. Try again.", locale: locale)
        case .invalidRestoreWords:
            L10n.string("Enter a valid 12- or 24-word recovery phrase.", locale: locale)
        case .restoreBusy:
            L10n.string("A history restore is already running for this account.", locale: locale)
        case .offline:
            L10n.string("You appear to be offline. Reconnect to relays and try again.", locale: locale)
        case .failed(let message):
            message ?? L10n.string("History backup couldn’t be completed. Try again.", locale: locale)
        }
    }
}

/// In-memory state for one recovery-word setup flow.
///
/// Words are held only while the setup flow is open and never written to preferences, logs,
/// analytics, or string dumps (`description` and `debugDescription` are strictly redacted).
/// Calling `confirming()` drops the full word list before presenting the two confirmation fields.
nonisolated struct RecoveryWordsSetup: Equatable, Sendable, CustomStringConvertible, CustomDebugStringConvertible {
    let words: [String]
    /// The two 1-based positions requested by MDK, in ascending order.
    let confirmPositions: [Int]
    let isConfirming: Bool
    private let expectedAnswers: [String]

    init(words: [String], confirmPositions: [Int]) {
        self.words = words
        self.confirmPositions = confirmPositions
        self.isConfirming = false
        self.expectedAnswers = []
    }

    private init(words: [String], confirmPositions: [Int], isConfirming: Bool, expectedAnswers: [String]) {
        self.words = words
        self.confirmPositions = confirmPositions
        self.isConfirming = isConfirming
        self.expectedAnswers = expectedAnswers
    }

    /// Drops the displayed 24-word list and retains only the two expected confirmation words for
    /// inline field feedback; MDK remains the authority that accepts or rejects confirmation.
    func confirming() -> RecoveryWordsSetup {
        let answers = confirmPositions.compactMap { position -> String? in
            let index = position - 1
            guard words.indices.contains(index) else { return nil }
            return words[index].lowercased()
        }
        return RecoveryWordsSetup(
            words: [],
            confirmPositions: confirmPositions,
            isConfirming: true,
            expectedAnswers: answers
        )
    }

    /// Inline feedback while typing confirmation words: `nil` for empty or valid prefix,
    /// `true` for exact match, `false` for mismatch or non-ASCII characters.
    func matchesAnswer(at index: Int, typed: String) -> Bool? {
        guard expectedAnswers.indices.contains(index) else { return nil }
        let trimmed = typed.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        guard trimmed.unicodeScalars.allSatisfy({ ($0 >= "a" && $0 <= "z") || ($0 >= "A" && $0 <= "Z") }) else {
            return false
        }
        let normalized = trimmed.lowercased()
        let expected = expectedAnswers[index]
        if normalized == expected { return true }
        if expected.hasPrefix(normalized) { return nil }
        return false
    }

    var description: String {
        "RecoveryWordsSetup(words=[\(words.count) redacted], positions=\(confirmPositions), isConfirming=\(isConfirming))"
    }

    var debugDescription: String { description }
}

/// Aggregate progress of an account's history-only restore, projected from MDK's `BackupRestoreStatusFfi`.
nonisolated struct HistoryRestoreProgress: Equatable, Sendable {
    let phase: BackupRestorePhaseFfi
    /// Opaque operation token MDK uses to cancel this restore.
    let operation: String?
    let importedMessages: UInt64
    let failedParts: UInt64
    let revision: UInt64

    var isRunning: Bool {
        phase == .discovering || phase == .restoring
    }

    init(from status: BackupRestoreStatusFfi) {
        self.phase = status.phase
        self.operation = status.operation
        self.importedMessages = status.importedEvents
        self.failedParts = status.failedArchives + status.failedBundles
        self.revision = status.revision
    }
}

/// Outcome of an explicit foreground or scheduled due-backup pass check.
/// Reflects MDK's contract honestly: `finishedAttempt` is completion of a pass, not a publication receipt.
nonisolated enum HistoryBackupPassState: Equatable, Sendable {
    case idle
    case running
    case finishedAttempt
    case notDue
}

/// Pure helper for validating and normalizing recovery phrases entered for history-only restore.
nonisolated enum RecoveryPhraseInput {
    static let supportedWordCounts: Set<Int> = [12, 24]

    static func normalizedWords(from input: String) -> [String] {
        input
            .split(whereSeparator: \.isWhitespace)
            .map { $0.lowercased() }
    }

    static func normalizedPhrase(from input: String) -> String {
        normalizedWords(from: input).joined(separator: " ")
    }

    static func hasSupportedWordCount(_ input: String) -> Bool {
        supportedWordCounts.contains(normalizedWords(from: input).count)
    }
}
