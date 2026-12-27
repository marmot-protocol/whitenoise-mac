//
//  ProfileKeysAndSignOutTests.swift
//  whitenoise-macTests
//
//  The two surfaces that handle key material and the way out of an account: the Profile Keys
//  page's export rules, and the sign-out sheet's type-to-confirm gate.
//

import Foundation
import MarmotKit
import SwiftUI
import Testing
import UniformTypeIdentifiers

@testable import whitenoise_mac

@Suite
struct AccountWipeConfirmationTests {
    private let hex = "93f7d85ef9279a03e21b7a0f0716db579d45bbab0a664707d0af6c2e2d25aa11"
    private let npub = "npub1" + String(repeating: "q", count: 58)

    @Test func theChallengeIsTheAccountName() {
        // The common shape: the core reports a label, and `AccountItem` uses it as both the ref and
        // the display name. `DisplayText.short` returns a short string unchanged, so this name is
        // equal to its own shortened form — which must not be read as the derived placeholder, or
        // every account named in under 18 characters would be asked for the fallback instead.
        #expect(
            AccountWipeConfirmation.challenge(
                displayName: "Marmota",
                accountRef: "Marmota",
                accountIdHex: hex,
                npub: nil,
                fallback: "WIPE"
            ) == "Marmota")
        #expect(
            AccountWipeConfirmation.challenge(
                displayName: "Marmota",
                accountRef: String(repeating: "a", count: 64),
                accountIdHex: hex,
                npub: nil,
                fallback: "WIPE"
            ) == "Marmota")
    }

    @Test func theChallengeFallsBackWhenTheNameIsTheDerivedPlaceholder() {
        // `AccountItem(summary:)` leaves `displayName` as `DisplayText.short(accountRef)` when the
        // core has no profile metadata and no label — a truncated hex id with an ellipsis in the
        // middle. Asking someone to type that would lock them out of a flow they are entitled to
        // complete, so the gate falls back to a word. Recognised by recomputing the placeholder
        // rather than by guessing at hex-shaped strings.
        let accountRef = String(repeating: "a", count: 64)
        let placeholder = DisplayText.short(accountRef)
        #expect(placeholder.contains("..."))
        #expect(
            AccountWipeConfirmation.challenge(
                displayName: placeholder,
                accountRef: accountRef,
                accountIdHex: hex,
                npub: nil,
                fallback: "WIPE"
            ) == "WIPE")
    }

    @Test func theChallengeFallsBackWhenTheNameIsTheShortenedNpub() {
        // An unnamed account shows as `AccountDisplayName.shortKey` — a shortened npub (or hex id
        // when the npub is unknown) — which nobody can type, so the wipe asks for the word.
        let shortNpub = AccountDisplayName.shortKey(accountIdHex: hex, npub: npub)
        #expect(shortNpub.contains("..."))
        #expect(
            AccountWipeConfirmation.challenge(
                displayName: shortNpub, accountRef: hex, accountIdHex: hex, npub: npub, fallback: "WIPE")
                == "WIPE")
        let shortHex = AccountDisplayName.shortKey(accountIdHex: hex, npub: nil)
        #expect(
            AccountWipeConfirmation.challenge(
                displayName: shortHex, accountRef: hex, accountIdHex: hex, npub: npub, fallback: "WIPE")
                == "WIPE")
        // The account as the roster builds it, end to end.
        let account = AccountItem(
            id: hex,
            accountRef: hex,
            displayName: AccountDisplayName.resolve(candidates: [nil, "", hex], accountIdHex: hex, npub: npub),
            accountIdHex: hex,
            npub: npub
        )
        #expect(AccountWipeConfirmation.challenge(for: account, fallback: "WIPE") == "WIPE")
    }

    /// The fields' placeholder asks for a profile name only when the name is the phrase, so the
    /// views need to know which challenge they got without comparing it to the localized word.
    @Test func theFallbackFlagSaysWhenTheWordIsAskedFor() {
        let unnamed = AccountItem(
            id: hex,
            accountRef: hex,
            displayName: AccountDisplayName.shortKey(accountIdHex: hex, npub: npub),
            accountIdHex: hex,
            npub: npub
        )
        #expect(AccountWipeConfirmation.usesFallback(for: unnamed))
        #expect(AccountWipeConfirmation.challenge(for: unnamed, fallback: "WIPE") == "WIPE")

        let named = AccountItem(id: hex, accountRef: hex, displayName: "Pepi", accountIdHex: hex, npub: npub)
        #expect(!AccountWipeConfirmation.usesFallback(for: named))
        #expect(AccountWipeConfirmation.challenge(for: named, fallback: "WIPE") == "Pepi")

        // A label short enough to equal its own "shortened" form is still a name.
        let labelled = AccountItem(id: hex, accountRef: "Pepi", displayName: "Pepi", accountIdHex: hex, npub: nil)
        #expect(!AccountWipeConfirmation.usesFallback(for: labelled))
    }

    /// A profile actually named "WIPE" is asked for the same text as an unnamed one, but it is a
    /// name: the wording must come from how the phrase was chosen, never from the phrase itself,
    /// or this profile would be asked for a "confirmation phrase" and the unnamed one could slip
    /// back to "profile name".
    @Test func aProfileNamedLikeTheFallbackIsStillAskedForItsName() {
        let unnamed = AccountItem(
            id: hex,
            accountRef: hex,
            displayName: AccountDisplayName.shortKey(accountIdHex: hex, npub: npub),
            accountIdHex: hex,
            npub: npub
        )
        let named = AccountItem(id: hex, accountRef: "WIPE", displayName: "WIPE", accountIdHex: hex, npub: npub)

        let unnamedChallenge = AccountWipeConfirmation.Challenge(for: unnamed, fallback: "WIPE")
        let namedChallenge = AccountWipeConfirmation.Challenge(for: named, fallback: "WIPE")

        #expect(unnamedChallenge.phrase == namedChallenge.phrase)
        #expect(unnamedChallenge.usesFallback)
        #expect(!namedChallenge.usesFallback)
        #expect(unnamedChallenge.fieldPlaceholderKey == "Confirmation phrase")
        #expect(namedChallenge.fieldPlaceholderKey == "Profile name")
        #expect(unnamedChallenge.whitespaceHintKey == "Remove extra spaces before or after the confirmation phrase.")
        #expect(namedChallenge.whitespaceHintKey == "Remove extra spaces before or after the profile name.")
    }

    @Test func theChallengeFallsBackWhenTheNameIsAFullKey() {
        for name in [hex, npub] {
            #expect(
                AccountWipeConfirmation.challenge(
                    displayName: name, accountRef: "label", accountIdHex: hex, npub: npub, fallback: "WIPE")
                    == "WIPE")
        }
    }

    @Test func aNamedAccountStillGetsItsName() {
        let account = AccountItem(
            id: hex, accountRef: hex, displayName: "Marmota", accountIdHex: hex, npub: npub)
        #expect(AccountWipeConfirmation.challenge(for: account, fallback: "WIPE") == "Marmota")
    }

    @Test func theChallengeFallsBackWhenTheNameIsBlank() {
        for name in ["", "   ", "\n"] {
            #expect(
                AccountWipeConfirmation.challenge(
                    displayName: name,
                    accountRef: "label",
                    accountIdHex: hex,
                    npub: nil,
                    fallback: "WIPE"
                ) == "WIPE")
        }
    }

    @Test func aRealNameIsTrimmedButNotOtherwiseTouched() {
        #expect(
            AccountWipeConfirmation.challenge(
                displayName: "  Open Circuit  ",
                accountRef: "label",
                accountIdHex: hex,
                npub: nil,
                fallback: "WIPE"
            ) == "Open Circuit")
    }

    @Test func matchingIgnoresSurroundingWhitespaceAndCase() {
        // The gate is a speed bump, not a password: someone who typed their own display name with
        // the wrong capitalisation has demonstrated exactly the intent it checks for. Rejecting
        // that only teaches people to paste, which defeats the point of typing.
        #expect(AccountWipeConfirmation.matches("  marmota ", challenge: "Marmota"))
        #expect(AccountWipeConfirmation.matches("WIPE", challenge: "WIPE"))
        #expect(AccountWipeConfirmation.matches("wipe", challenge: "WIPE"))
    }

    /// The word is translated, so each language's reader types a word they can read and type. Exact
    /// on purpose: a language falling back to the English token is the regression.
    @Test(arguments: [
        ("en", "WIPE"), ("de", "LÖSCHEN"), ("es", "BORRAR"), ("fi", "TYHJENNÄ"), ("fr", "EFFACER"),
        ("it", "CANCELLA"), ("pt", "APAGAR"), ("ru", "СТЕРЕТЬ"), ("tr", "SİL"), ("zh-Hans", "抹掉"),
        ("zh-Hant", "清除"),
    ])
    func theFallbackWordIsLocalizedAndTypeable(language: String, word: String) {
        let locale = Locale(identifier: language)
        let unnamed = AccountItem(
            id: hex,
            accountRef: hex,
            displayName: AccountDisplayName.shortKey(accountIdHex: hex, npub: npub),
            accountIdHex: hex,
            npub: npub
        )
        let phrase = AccountWipeConfirmation.Challenge(
            for: unnamed, fallback: L10n.string("WIPE", locale: locale)
        ).phrase
        #expect(phrase == word)

        // The sign-out gate takes it in the language's own lowercase; Delete Profile takes it exactly.
        #expect(AccountWipeConfirmation.matches(phrase.lowercased(with: locale), challenge: phrase, locale: locale))
        #expect(ProfileDeletionConfirmation.canDelete(input: word, challenge: phrase, busy: false))
        if language != "en" {
            #expect(!AccountWipeConfirmation.matches("WIPE", challenge: phrase, locale: locale))
            #expect(!ProfileDeletionConfirmation.canDelete(input: "WIPE", challenge: phrase, busy: false))
        }
    }

    /// Turkish case rules are added to the neutral ones, not swapped in: "I" and "i" are different
    /// letters in Turkish, so a name typed in plain lowercase must still match there.
    @Test func matchingKeepsTheNeutralCaseRulesInTurkish() {
        let turkish = Locale(identifier: "tr")
        #expect(AccountWipeConfirmation.matches("sil", challenge: "SİL", locale: turkish))
        #expect(AccountWipeConfirmation.matches("pepi", challenge: "PEPI", locale: turkish))
        #expect(!AccountWipeConfirmation.matches("si", challenge: "SİL", locale: turkish))
    }

    @Test func matchingRejectsAnythingElse() {
        #expect(!AccountWipeConfirmation.matches("", challenge: "Marmota"))
        #expect(!AccountWipeConfirmation.matches("Marmot", challenge: "Marmota"))
        #expect(!AccountWipeConfirmation.matches("Marmota ok", challenge: "Marmota"))
        // An empty challenge must never be clearable, or a `displayName`/`fallback` pair that both
        // came out empty would arm the destructive button with an empty field.
        #expect(!AccountWipeConfirmation.matches("", challenge: ""))
        #expect(!AccountWipeConfirmation.matches("anything", challenge: ""))
    }
}

@Suite
struct PrivateKeyExportTests {
    @Test func theTwoKindsTakeDifferentFilenames() {
        // A raw and an encrypted export landing in the same folder must not collide, and the reader
        // has to be able to tell them apart afterwards — the encrypted one is useless without the
        // password, the raw one is the account.
        let names = Set(PrivateKeyExportKind.allCases.map(\.suggestedFilenameKey))
        #expect(names.count == PrivateKeyExportKind.allCases.count)
        #expect(PrivateKeyExportKind.encrypted.suggestedFilenameKey == "White Noise Encrypted Private Key")
        #expect(PrivateKeyExportKind.raw.suggestedFilenameKey == "White Noise Private Key")
    }

    @Test func bothKindsWriteTheKeyAsOneLineOfPlainText() {
        // Other Nostr clients' importers read a bech32 string, so the file is the key and a
        // newline — never a wrapper format that only this app can open.
        for kind in PrivateKeyExportKind.allCases {
            #expect(kind.contentType == .plainText)
            let data = kind.fileContents(forKeyMaterial: "nsec1abc")
            #expect(String(decoding: data, as: UTF8.self) == "nsec1abc\n")
        }
    }

    @Test func passwordStrengthLeadsWithLength() {
        // Length is what a scrypt-hardened file actually benefits from, so a long lowercase
        // passphrase outranks a short scramble of four character classes.
        #expect(PrivateKeyExportPasswordStrength.evaluate("") == .low)
        #expect(PrivateKeyExportPasswordStrength.evaluate("Tr0ub4dor&3") == .low)
        #expect(PrivateKeyExportPasswordStrength.evaluate("correcthorsebattery") == .fair)
        #expect(PrivateKeyExportPasswordStrength.evaluate("correct horse battery 9!") == .strong)
    }

    @Test func varietyOnlyLiftsAPasswordThatIsAlreadyLongEnough() {
        // Sixteen characters is the floor for `strong`; below it, variety cannot buy the top rung.
        #expect(PrivateKeyExportPasswordStrength.evaluate("aB3$aB3$aB3$aB3") == .fair)
        #expect(PrivateKeyExportPasswordStrength.evaluate("aB3$aB3$aB3$aB3$") == .strong)
        // …and at sixteen, missing any one class holds it at `fair`.
        #expect(PrivateKeyExportPasswordStrength.evaluate("abcdefghijklmnop") == .fair)
        #expect(PrivateKeyExportPasswordStrength.evaluate("abcdefghijklmn12") == .fair)
        #expect(PrivateKeyExportPasswordStrength.evaluate("abcdefghijklmn1!") == .strong)
    }

    @Test func everyRungHasALabelAndFitsTheBar() {
        for strength in PrivateKeyExportPasswordStrength.allCases {
            #expect(!strength.labelKey.isEmpty)
            #expect(Double(strength.rawValue) <= PrivateKeyExportPasswordStrength.scale)
            #expect(strength.rawValue >= 1)
        }
        #expect(PrivateKeyExportPasswordStrength.low < .fair)
        #expect(PrivateKeyExportPasswordStrength.fair < .strong)
    }

    @Test func exportNeedsTwoMatchingNonEmptyPasswords() {
        // An empty password would produce an `ncryptsec1` file anyone can open, which is worse
        // than the plaintext export because it looks protected.
        #expect(!PrivateKeyExportPasswordEntry.isReady(password: "", confirmation: ""))
        #expect(!PrivateKeyExportPasswordEntry.isReady(password: "secret", confirmation: ""))
        #expect(!PrivateKeyExportPasswordEntry.isReady(password: "secret", confirmation: "secrets"))
        #expect(PrivateKeyExportPasswordEntry.isReady(password: "secret", confirmation: "secret"))
    }

    @Test func theMismatchNoteWaitsForTheFirstKeystroke() {
        // Shown in place of the field guidance, so it must not appear while the confirmation is
        // still empty — the reader has not disagreed with anything yet.
        #expect(!PrivateKeyExportPasswordEntry.showsMismatch(password: "secret", confirmation: ""))
        #expect(PrivateKeyExportPasswordEntry.showsMismatch(password: "secret", confirmation: "s"))
        #expect(!PrivateKeyExportPasswordEntry.showsMismatch(password: "secret", confirmation: "secret"))
    }
}

@Suite
struct ProfileKeysSourceContractTests {
    @Test func theProfileKeysPageCarriesNoSubtitleAccountRowOrRemovalGroup() throws {
        // Settings titles this window from the selected page. The form can include a purpose
        // paragraph without changing that title or bringing back the old account controls.
        #expect(SettingsPage.identityKeys.title(in: Locale(identifier: "en")) == "Profile Keys")
        let page = SourceContract.strippingCommentLines(try SourceContract.source(of: .profileKeysSettings))

        // A subtitle is passed as an argument, so its absence is the absence of the argument.
        #expect(!page.contains("subtitle:"))
        #expect(!page.contains("Identity & Keys"))
        // The Account group's two ingredients: the page draws no avatar and reports no signing
        // mode. Which identity the page acts on is the drawer's profile card and the account rail.
        #expect(!page.contains("ProfileImageAvatarView("))
        #expect(!page.contains("accountSigningDescription"))
        // Removal moved to the sign-out sheet, whole.
        #expect(!page.contains("removeAccount("))
        #expect(!page.contains("removeAccountConfirmation"))
        #expect(!page.contains("Account Removal"))

        // And the three groups the iOS client draws are the three that are there.
        for header in ["Public Key", "Private Key", "Back Up Your Private Key"] {
            #expect(page.contains("L10n.string(\"\(header)\")"), "missing the \(header) group")
        }
    }

    /// The privacy contract of the private-key field.
    @Test func thePrivateKeyValueIsNeverSpoken() throws {
        let page = try SourceContract.source(of: .profileKeysSettings)

        // The concealed value must never be spoken, even while it is on screen: a screen reader
        // reading an nsec aloud is the one disclosure the eye control cannot take back.
        #expect(page.contains(".privacySensitive()"))
        #expect(page.contains(".accessibilityHidden(true)"))
    }

    /// The encrypted-export sheet reads the shared `lastError`, so it has to start from a clean
    /// one. Nothing else clears it on the way in, and a failure from minutes earlier — a profile
    /// save, a relay write — would render under the password fields as though this sheet had
    /// produced it. Only a source contract can guard the absence of a stale read.
    @Test func theEncryptedExportSheetClearsTheSharedErrorBeforeShowingOne() throws {
        let sheet = try SourceContract.source(of: .encryptedPrivateKeyExportSheet)

        #expect(sheet.contains("workspace.setSettingsError(nil)"))
        // It still shows one: the export flow sets its own, and the sheet is where it is read.
        #expect(sheet.contains("SettingsErrorView(error: error)"))
        // Dismiss stays gated on a written file, which is why an error has somewhere to be read.
        #expect(sheet.contains("if await workspace.exportActiveAccountPrivateKey(.encrypted, passphrase: password) {"))
    }

    /// The sheet is the whole confirmation task. A second alert on top of it would ask the same
    /// question twice and give the reader two places to look for what is about to happen.
    @Test func theSignOutSheetOwnsBothExitsAndStacksNoAlert() throws {
        let sheet = try SourceContract.source(of: .signOutSheet)

        #expect(sheet.contains("workspace.signOutAccount(account)"))
        #expect(sheet.contains("session.erase(account, in: workspace)"))
        #expect(!sheet.contains(".confirmationDialog"))
        #expect(!sheet.contains(".alert("))
        // Off by default: the promise Sign Out has always made on this app is that the account's
        // local data stays. Arming the wipe on open would quietly invert it.
        #expect(sheet.contains("@State private var wipesLocalData = false"))
        // And it says so, while the wipe is off.
        #expect(sheet.contains("The account and its local data will stay on this Mac so you can sign in again later."))
        // Neither exit takes Return. Signing back in needs the nsec, so one keypress as the sheet
        // opens must not sign out a user without a backup; Escape closes it through the header ✕.
        #expect(!sheet.contains(".keyboardShortcut(.defaultAction)"))
        // Drawn as `WNToggle`, not a bare `Toggle`. A sheet is its own presentation and inherits
        // none of `ContentView`'s tint, so an untinted checkbox here falls back to the blue system
        // accent — the exact defect that component exists to remove, and the reason the app has
        // no bare toggle left. A checkbox, because it is an option of this one sign-out.
        #expect(sheet.contains("WNToggle(isOn: $wipesLocalData, presentation: .checkbox)"))
        // An armed wipe never survives a change of account: the host re-renders an open sheet for
        // whichever account is active, and the typed confirmation was given for the old one.
        #expect(sheet.contains(".onChange(of: account.id)"))
        // One confirm button in one place, armed or not; only its style follows the wipe.
        #expect(sheet.contains(".wnDestructiveButtonStyle()"))
        #expect(sheet.contains("AccountWipeConfirmation.matches"))
        // The teardown's progress is drawn inside that button, not in a view swapped in for the
        // form: the sheet keeps its shape while the sign-out runs.
        // The label's text never follows the stage; the stage's wording is VoiceOver's value only.
        #expect(!sheet.contains("stage?.labelKey ?? \"Sign Out\""))
        #expect(sheet.contains("busyLabel: stage.map { L10n.string($0.labelKey) }"))
        #expect(!sheet.contains("progress(stage)"))
        // A failed teardown has to stay on screen, and a successful one has to close the sheet.
        // Dismissal is decided from the account list, not `lastError`: after a sign-out that
        // switches straight into the only profile left, the survivor's settings load can set
        // `lastError`, and gating on it would leave the sheet up — re-rendered for the survivor.
        // `SignOutSheetExitTests` pins what the helper decides.
        #expect(sheet.contains("Self.exitSucceeded(for: account, wipedLocalData: wipes, in: workspace.accounts)"))
        #expect(!sheet.contains("guard workspace.lastError == nil"))
        // Settings' error channel is cleared on the way in, so an earlier profile or relay failure
        // does not render here as if this sheet had produced it.
        #expect(sheet.contains("workspace.setSettingsError(nil)"))

        // And the two confirmations it replaced are gone rather than merely unreferenced.
        // These two have no `ViewUnit` entry precisely because they must not exist; a deleted file
        // is the one filename a test still has to spell out.
        for removed in ["Settings/SignOutConfirmation.swift", "Settings/RemoveAccountConfirmation.swift"] {
            #expect(!SourceContract.viewFileExists(removed), "\(removed) is back")
        }
    }

    /// The sidebar's Sign Out row is the only way out of an account, and it opens the sheet rather
    /// than the dialog it used to raise.
    @Test func theDrawerSignOutRowOpensTheSheet() throws {
        // The sheet is hosted on the sidebar rather than the row, so opening it never scrolls the list.
        let sidebar = try SourceContract.declaration("SettingsSidebarView")

        #expect(sidebar.contains("SignOutSheet(account: account)"))
        #expect(!sidebar.contains("signOutConfirmation"))
        #expect(!sidebar.contains("workspace.signOutAccount"), "the sheet decides which teardown runs")
    }

    /// Destructive push buttons use native `.borderedProminent` tinted `statusError` through
    /// `WNButtonMetrics` rather than custom button chrome.
    @Test func theDestructiveTierUsesNativeProminentDestructiveChrome() throws {
        let chrome = try SourceContract.declaration("WNDestructiveButtonChrome", in: .buttonMetrics)
        #expect(chrome.contains("WNPushButtonStyle(tier: .destructive)"))
        #expect(chrome.contains("WNButtonMetrics.borderShape("))
        #expect(!chrome.contains("cornerRadius:"))
        let body = try SourceContract.declaration("WNPushButtonBody", in: .buttonMetrics)
        #expect(body.contains(".tint(WNColor.statusError)"))
        #expect(body.contains(".buttonStyle(.borderedProminent)"))
        for removed in ["WNSecondaryButtonStyle.swift", "WNDestructiveButtonStyle.swift"] {
            #expect(!SourceContract.viewFileExists(removed), "\(removed) is back")
        }
    }
}

/// The private-key row's consent step, ported from the iOS client: nothing is read from the core
/// until the reader agrees, and nothing read for one visit outlives it.
@Suite
@MainActor
struct ProfileKeysViewModelTests {
    private struct RevealFailure: LocalizedError {
        var errorDescription: String? { "keystore offline" }
    }

    private func makeModel(
        runtime: FakeMarmotRuntime,
        copied: @escaping @MainActor (String) -> Void = { _ in }
    ) -> ProfileKeysViewModel {
        ProfileKeysViewModel(
            accountRef: "Desktop Account",
            runtime: runtime,
            copyConcealed: copied
        )
    }

    @Test func askingToRevealReadsNothingUntilConfirmed() async {
        let runtime = FakeMarmotRuntime(accounts: [desktopAccount()])
        let model = makeModel(runtime: runtime)

        model.request(.reveal)
        #expect(model.pendingConfirmation == .reveal)
        #expect(runtime.revealNsecCallCount == 0)

        model.confirm(.reveal)
        #expect(model.pendingConfirmation == nil)
        #expect(model.actionInFlight == .reveal)
        await model.actionTask?.value

        #expect(runtime.revealNsecCallCount == 1)
        #expect(model.revealedNsec == "nsec1fake")
        #expect(model.actionInFlight == nil)
    }

    @Test func decliningLeavesTheKeyUnread() {
        let runtime = FakeMarmotRuntime(accounts: [desktopAccount()])
        let model = makeModel(runtime: runtime)

        model.request(.copy)
        model.cancelRequest()

        #expect(model.pendingConfirmation == nil)
        #expect(model.actionTask == nil)
        #expect(runtime.revealNsecCallCount == 0)
    }

    @Test func hidingARevealedKeyNeedsNoConsent() async {
        let runtime = FakeMarmotRuntime(accounts: [desktopAccount()])
        let model = makeModel(runtime: runtime)
        model.confirm(.reveal)
        await model.actionTask?.value
        #expect(model.isRevealed)

        model.request(.reveal)

        #expect(!model.isRevealed)
        #expect(model.pendingConfirmation == nil)
        #expect(runtime.revealNsecCallCount == 1)
    }

    @Test func copyingPutsTheKeyOnThePasteboardWithoutRevealingIt() async {
        let runtime = FakeMarmotRuntime(accounts: [desktopAccount()])
        var copied: [String] = []
        let model = makeModel(runtime: runtime) { copied.append($0) }

        model.request(.copy)
        model.confirm(.copy)
        await model.actionTask?.value

        #expect(copied == ["nsec1fake"])
        #expect(!model.isRevealed)
        #expect(model.copyConfirmation.isConfirming)
    }

    @Test func aFailedReadIsReportedInPlace() async {
        let runtime = FakeMarmotRuntime(accounts: [desktopAccount()])
        runtime.revealNsecError = RevealFailure()
        let model = makeModel(runtime: runtime)

        model.confirm(.reveal)
        await model.actionTask?.value

        #expect(model.error == "keystore offline")
        #expect(!model.isRevealed)
        #expect(model.actionInFlight == nil)

        // Asking again starts from a clean slate rather than leaving the old failure up.
        model.request(.reveal)
        #expect(model.error == nil)
    }

    @Test func leavingThePageDropsAReadStillInFlight() async {
        let runtime = FakeMarmotRuntime(accounts: [desktopAccount()])
        var copied: [String] = []
        let model = makeModel(runtime: runtime) { copied.append($0) }

        model.confirm(.copy)
        let task = model.actionTask
        model.reset()
        await task?.value

        #expect(copied.isEmpty)
        #expect(model.actionInFlight == nil)
        #expect(model.actionTask == nil)
    }

    @Test func hidingDropsARevealStillInFlight() async {
        let runtime = FakeMarmotRuntime(accounts: [desktopAccount()])
        let model = makeModel(runtime: runtime)

        model.confirm(.reveal)
        let task = model.actionTask
        model.hidePrivateKey()
        await task?.value

        #expect(!model.isRevealed)
        #expect(model.actionInFlight == nil)
        #expect(model.actionTask == nil)
    }

    @Test func hidingLeavesACopyInFlightAlone() async {
        let runtime = FakeMarmotRuntime(accounts: [desktopAccount()])
        var copied: [String] = []
        let model = makeModel(runtime: runtime) { copied.append($0) }

        model.confirm(.copy)
        let task = model.actionTask
        model.hidePrivateKey()
        #expect(model.actionInFlight == .copy)
        await task?.value

        #expect(copied == ["nsec1fake"])
        #expect(!model.isRevealed)
    }

    @Test func leavingThePageConcealsARevealedKey() async {
        let runtime = FakeMarmotRuntime(accounts: [desktopAccount()])
        let model = makeModel(runtime: runtime)
        var isShowingKeys = false
        let page = ProfileKeysSettingsView(model: model)
            .environment(WorkspaceState.preview())
            .onAppear { isShowingKeys = true }
        let host = HostedViewWindow(EmptyView(), size: CGSize(width: 600, height: 640))
        defer { host.close() }
        let content = NSHostingView(rootView: AnyView(page))
        host.window.contentView = content
        #expect(await host.settle { isShowingKeys })

        model.request(.reveal)
        model.confirm(.reveal)
        await model.actionTask?.value
        #expect(model.isRevealed)

        // Leaving Settings removes this page while its account-scoped model stays alive.
        content.rootView = AnyView(EmptyView())
        #expect(await host.settle { !model.isRevealed })
    }
}

/// Whether the sign-out sheet closes is read off the account list the exit leaves behind, never off
/// `lastError`, which also carries failures from whatever ran after a successful exit.
@Suite
@MainActor
struct SignOutSheetExitTests: WorkspaceTestSupport {
    @Observable fileprivate final class Presentation {
        var isPresented = true
    }

    private struct SettingsReadFailed: LocalizedError {
        var errorDescription: String? { "Notification settings could not be read." }
    }

    private static let backup = AccountSummaryFfi(
        label: "Backup Account",
        accountIdHex: "1111111111111111111111111111111111111111111111111111111111111111",
        localSigning: true,
        externalSigning: false,
        signedOut: false,
        running: true,
        unlinked: false
    )

    private func account(_ summary: AccountSummaryFfi, signedOut: Bool) -> AccountItem {
        var summary = summary
        summary.signedOut = signedOut
        return AccountItem(summary: summary)
    }

    @Test func aSignOutSucceededOnceTheAccountIsSignedOutOrGone() {
        let active = account(desktopAccount(), signedOut: false)
        let backup = account(Self.backup, signedOut: false)

        #expect(
            SignOutSheet.exitSucceeded(
                for: active, wipedLocalData: false, in: [account(desktopAccount(), signedOut: true), backup]))
        #expect(SignOutSheet.exitSucceeded(for: active, wipedLocalData: false, in: [backup]))
        #expect(!SignOutSheet.exitSucceeded(for: active, wipedLocalData: false, in: [active, backup]))
    }

    @Test func aWipeSucceededOnlyOnceTheAccountIsGone() {
        let active = account(desktopAccount(), signedOut: false)
        let backup = account(Self.backup, signedOut: false)

        #expect(SignOutSheet.exitSucceeded(for: active, wipedLocalData: true, in: [backup]))
        #expect(SignOutSheet.exitSucceeded(for: active, wipedLocalData: true, in: []))
        #expect(!SignOutSheet.exitSucceeded(for: active, wipedLocalData: true, in: [active, backup]))
        #expect(
            !SignOutSheet.exitSucceeded(
                for: active, wipedLocalData: true, in: [account(desktopAccount(), signedOut: true), backup]))
    }

    /// The regression the helper exists for: signing out with exactly one other profile left
    /// switches straight into it, and that profile's settings load fails. `lastError` is set, yet
    /// the exit went through and the sheet must close.
    @Test func aFailedLoadForTheOnlyProfileLeftStillClosesTheSheet() async throws {

        let runtime = FakeMarmotRuntime(accounts: [desktopAccount(), Self.backup])
        runtime.notificationSettingsErrorByAccountRef = ["Backup Account": SettingsReadFailed()]
        let state = WorkspaceState(clientFactory: { runtime })
        let settings = SettingsWindowCoordinator(workspace: state)
        await state.bootstrap()
        let active = try #require(state.activeAccount)
        try #require(active.id == "Desktop Account")

        await state.signOutAccount(active)

        #expect(runtime.signedOutAccountRefs == ["Desktop Account"])
        #expect(state.activeAccountId == "Backup Account")
        #expect(settings.lastError == SettingsReadFailed().errorDescription)
        #expect(SignOutSheet.exitSucceeded(for: active, wipedLocalData: false, in: state.accounts))
    }

    /// A refused sign-out leaves the account signed in, so the sheet stays to show why.
    @Test func aRefusedSignOutKeepsTheSheet() async throws {

        let runtime = FakeMarmotRuntime(accounts: [desktopAccount(), Self.backup])
        runtime.signOutError = SettingsReadFailed()
        let state = WorkspaceState(clientFactory: { runtime })
        let settings = SettingsWindowCoordinator(workspace: state)
        await state.bootstrap()
        let active = try #require(state.activeAccount)

        @Bindable var presentation = Presentation()
        let host = HostedViewWindow(
            Color.clear.sheet(isPresented: $presentation.isPresented) {
                SignOutSheet(account: active)
                    .environment(state)
                    .environment(SessionState())
                    .environment(settings)
            },
            size: CGSize(width: 600, height: 540))
        defer { host.close() }
        try #require(await host.settle { host.window.attachedSheet != nil })
        let sheet = try #require(host.window.attachedSheet)
        let submit = try #require(
            NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
                windowNumber: sheet.windowNumber, context: nil, characters: "\r",
                charactersIgnoringModifiers: "\r", isARepeat: false, keyCode: 36))

        // Return signs nobody out: getting back in takes the nsec, so the sheet's action has no
        // default key.
        _ = sheet.performKeyEquivalent(with: submit)
        #expect(!(await host.settle(timeout: .milliseconds(500)) { !runtime.signedOutAccountRefs.isEmpty }))
        #expect(runtime.signedOutAccountRefs.isEmpty)

        // The button, the sheet's last row under its 20pt padding, is the way to sign out.
        let content = try #require(sheet.contentView)
        host.click(at: CGPoint(x: content.bounds.midX, y: content.bounds.height - 20 - 12), in: sheet)
        #expect(await host.settle { settings.lastError == SettingsReadFailed().errorDescription })
        #expect(presentation.isPresented)
        #expect(host.window.attachedSheet === sheet)
        #expect(runtime.signedOutAccountRefs == [active.accountRef])
        #expect(runtime.removedAccountRefs.isEmpty)
        #expect(state.activeAccountId == "Desktop Account")
        #expect(!SignOutSheet.exitSucceeded(for: active, wipedLocalData: false, in: state.accounts))
    }
}
