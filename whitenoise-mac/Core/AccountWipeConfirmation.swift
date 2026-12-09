//
//  AccountWipeConfirmation.swift
//  whitenoise-mac
//
//  The type-to-confirm gate in front of wiping an account off this Mac: which phrase the
//  reader is asked for, and when what they typed counts as a match.
//

import Foundation

/// The gate in front of the irreversible half of the sign-out sheet.
///
/// Signing out and wiping share one button, so the *only* thing standing between a reader who
/// wanted to sign out and a permanent removal is this challenge. Pure so both halves — which
/// phrase is asked for, and what matches it — are assertable without a sheet.
nonisolated enum AccountWipeConfirmation {
    /// The phrase to ask for: the account's own name when it has one, and `fallback` when it
    /// does not.
    ///
    /// `AccountItem.displayName` is not always a name. An account nobody has named shows as a
    /// key-shaped placeholder: `AccountDisplayName.shortKey` — a shortened npub, or a shortened hex
    /// id when the npub is unknown — and, from older summaries, `DisplayText.short(accountRef)`.
    /// Each has an ellipsis in the middle. Nobody can type that, and asking for it would lock
    /// someone out of a flow they are entitled to complete, so the challenge is the fallback word.
    ///
    /// The placeholders are *derived*, so this recognises them by recomputing them rather than by
    /// guessing at key-shaped strings — and `DisplayText.short(accountRef)` only counts when the
    /// ref was actually truncated. `DisplayText.short` returns short input unchanged, so a
    /// legitimate account label of "Pepi" equals its own "shortened" form; without that second
    /// half, every account whose label is its name and is under 18 characters would be asked for
    /// the fallback. A full key (hex id or npub) is never a name either.
    ///
    /// The `fallback` is passed in rather than localized here so this stays a pure value; callers
    /// hand it `L10n.string("WIPE")`.
    static func challenge(
        displayName: String,
        accountRef: String,
        accountIdHex: String,
        npub: String?,
        fallback: String
    ) -> String {
        let trimmed = displayName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return fallback }

        let shortenedRef = DisplayText.short(accountRef)
        let isRefPlaceholder = shortenedRef != accountRef && trimmed == shortenedRef
        let isKeyPlaceholder =
            trimmed == AccountDisplayName.shortKey(accountIdHex: accountIdHex, npub: npub)
            || (!accountIdHex.isEmpty && trimmed == AccountDisplayName.shortKey(accountIdHex: accountIdHex, npub: nil))
        let isKey = AccountDisplayName.isAccountKey(trimmed, accountIdHex: accountIdHex, npub: npub)
        return isRefPlaceholder || isKeyPlaceholder || isKey ? fallback : trimmed
    }

    /// `challenge(displayName:accountRef:accountIdHex:npub:fallback:)` for one of this Mac's
    /// accounts.
    static func challenge(for account: AccountItem, fallback: String) -> String {
        challenge(
            displayName: account.displayName,
            accountRef: account.accountRef,
            accountIdHex: account.accountIdHex,
            npub: account.npub,
            fallback: fallback
        )
    }

    /// Whether `input` clears the gate.
    ///
    /// Trimmed and case-insensitive, matching the iOS client's `WipeConfirmation`. The challenge
    /// is a deliberate speed bump, not a password: someone who typed their own display name with
    /// the wrong capitalisation has demonstrated exactly the intent the gate is checking for, and
    /// rejecting it only teaches people to paste.
    static func matches(_ input: String, challenge: String) -> Bool {
        guard !challenge.isEmpty else { return false }
        return input.trimmingCharacters(in: .whitespacesAndNewlines)
            .caseInsensitiveCompare(challenge) == .orderedSame
    }
}
