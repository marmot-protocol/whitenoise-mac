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
    /// hand it `L10n.string("WIPE")`, which is translated: the reader types their own language's
    /// word, the verb the sign-out button uses for erasing, not an English token.
    static func challenge(
        displayName: String,
        accountRef: String,
        accountIdHex: String,
        npub: String?,
        fallback: String
    ) -> String {
        let usesFallback = usesFallback(
            displayName: displayName, accountRef: accountRef, accountIdHex: accountIdHex, npub: npub)
        return usesFallback ? fallback : displayName.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Whether the challenge is the fallback word rather than the account's name: the display name
    /// is blank, a key-shaped placeholder, or a full key. The checks `challenge` makes, answered
    /// without a localized fallback, so a caller never has to compare the challenge against
    /// `L10n.string("WIPE")` to tell which one it got.
    static func usesFallback(
        displayName: String,
        accountRef: String,
        accountIdHex: String,
        npub: String?
    ) -> Bool {
        let trimmed = displayName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return true }

        let shortenedRef = DisplayText.short(accountRef)
        let isRefPlaceholder = shortenedRef != accountRef && trimmed == shortenedRef
        let isKeyPlaceholder =
            trimmed == AccountDisplayName.shortKey(accountIdHex: accountIdHex, npub: npub)
            || (!accountIdHex.isEmpty && trimmed == AccountDisplayName.shortKey(accountIdHex: accountIdHex, npub: nil))
        let isKey = AccountDisplayName.isAccountKey(trimmed, accountIdHex: accountIdHex, npub: npub)
        return isRefPlaceholder || isKeyPlaceholder || isKey
    }

    /// `usesFallback(displayName:accountRef:accountIdHex:npub:)` for one of this Mac's accounts.
    static func usesFallback(for account: AccountItem) -> Bool {
        usesFallback(
            displayName: account.displayName,
            accountRef: account.accountRef,
            accountIdHex: account.accountIdHex,
            npub: account.npub
        )
    }

    /// The phrase one account is asked for, together with which kind of phrase it is. Built from
    /// the account in one step, so a view can never pair an account's name with the fallback's
    /// wording (or the reverse); the views word their placeholder and notes from `usesFallback`,
    /// never by comparing `phrase` with the localized fallback, which a profile named "WIPE" equals.
    nonisolated struct Challenge: Equatable, Sendable {
        /// What the reader must type.
        let phrase: String
        /// `phrase` is the fallback word, not the account's name.
        let usesFallback: Bool

        init(phrase: String, usesFallback: Bool) {
            self.phrase = phrase
            self.usesFallback = usesFallback
        }

        /// The challenge for one of this Mac's accounts; callers hand it `L10n.string("WIPE")`.
        init(for account: AccountItem, fallback: String) {
            self.init(
                phrase: AccountWipeConfirmation.challenge(for: account, fallback: fallback),
                usesFallback: AccountWipeConfirmation.usesFallback(for: account)
            )
        }

        /// The catalog key for the type-to-confirm field's placeholder. It stays neutral either
        /// way (design decision M-146, `docs/macos-ui-patterns.md` S07): the phrase itself is named
        /// in the note by the field, never in the placeholder, which would make an empty field look
        /// already typed. "Profile name" when the account's name is asked for; "Confirmation
        /// phrase" when the fallback word is, since that is no name.
        var fieldPlaceholderKey: String {
            usesFallback ? "Confirmation phrase" : "Profile name"
        }

        /// The catalog key for the note under the field when the typed text has spaces around the
        /// phrase. It names the phrase the same way the placeholder does, so an unnamed profile's
        /// reader is never told about a profile name they were not asked for.
        var whitespaceHintKey: String {
            usesFallback
                ? "Remove extra spaces before or after the confirmation phrase."
                : "Remove extra spaces before or after the profile name."
        }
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
    ///
    /// Case is ignored by the app language's rules as well as the neutral ones. Turkish pairs "i"
    /// with "İ", so "sil" matches the Turkish word "SİL" only by Turkish rules; a name such as
    /// "WIPE" typed "wipe" matches only by the neutral ones.
    static func matches(
        _ input: String, challenge: String, locale: Locale = AppLanguage.currentLocale
    ) -> Bool {
        guard !challenge.isEmpty else { return false }
        let typed = input.trimmingCharacters(in: .whitespacesAndNewlines)
        return typed.caseInsensitiveCompare(challenge) == .orderedSame
            || typed.compare(challenge, options: .caseInsensitive, range: nil, locale: locale) == .orderedSame
    }
}
