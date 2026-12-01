//
//  AccountTests.swift
//  whitenoise-macTests
//
//  Identity lifecycle: onboarding, sign-up and login, adding and removing accounts,
//  switching between them, signing out, deleting all data, and the unread badges.
//
//  Split out of `whitenoise_macTests.swift` verbatim: every test body below is the
//  one that lived in that file, moved rather than rewritten.
//

import AppKit
import Combine
import CryptoKit
import Darwin
import Foundation
import ImageIO
import MarmotKit
import Observation
import SwiftUI
import Testing
import UniformTypeIdentifiers
import UserNotifications

@testable import whitenoise_mac

struct AccountTests: WorkspaceTestSupport {
    /// A third signed-in identity, so that removing or signing out of the active one still leaves
    /// a real choice between two.
    static let thirdAccount = AccountSummaryFfi(
        label: "Third Account",
        accountIdHex: "3333333333333333333333333333333333333333333333333333333333333333",
        localSigning: true,
        externalSigning: false,
        signedOut: false,
        running: true,
        unlinked: false
    )

    @MainActor
    @Test func emptyRuntimeBootstrapsToOnboarding() async throws {
        let runtime = FakeMarmotRuntime(accounts: [])
        let state = WorkspaceState(clientFactory: { runtime })

        await state.bootstrap()

        #expect(state.phase == .onboarding)
        #expect(state.accounts.isEmpty)
        #expect(!state.showsMessengerChrome)
        #expect(!runtime.didStart)
    }

    @MainActor
    @Test func signUpCreatesAccountAndEntersMessengerShell() async throws {
        let created = AccountSummaryFfi(
            label: "Desktop Account",
            accountIdHex: "abcdef1234567890abcdef1234567890abcdef1234567890abcdef1234567890",
            localSigning: true,
            externalSigning: false,
            signedOut: false,
            running: false,
            unlinked: false
        )
        let runtime = FakeMarmotRuntime(accounts: [], createdAccount: created)
        let state = WorkspaceState(clientFactory: { runtime })

        await state.bootstrap()
        await state.signUp()

        #expect(state.phase == .ready)
        #expect(state.showsMessengerChrome)
        #expect(state.accounts.map(\.displayName) == ["Desktop Account"])
        #expect(state.accounts.first?.pictureURL == "https://example.com/avatar.png")
        #expect(state.accounts.first?.isRunning == true)
        #expect(state.activeAccountId == "Desktop Account")
        #expect(runtime.didStart)
        #expect(runtime.startCallCount == 1)
        #expect(runtime.accountRelayArguments == [Self.newAccountRelayArguments])
    }

    /// A new account's NIP-65 list adds general-purpose relays so other Nostr clients can use it,
    /// while its kind-10050 inbox list keeps only the White Noise relays.
    static let newAccountRelayArguments = FakeMarmotRuntime.AccountRelayArguments(
        defaultRelays: [
            "wss://relay.eu.whitenoise.chat", "wss://relay.us.whitenoise.chat",
            "wss://nos.lol", "wss://relay.primal.net", "wss://whitenoise.nostrdev.com",
        ],
        bootstrapRelays: MarmotClient.seedRelays,
        inboxRelays: MarmotClient.seedRelays
    )

    @MainActor
    @Test func loginStartsRuntimeAndEntersMessengerShell() async throws {
        let loggedIn = AccountSummaryFfi(
            label: "Desktop Account",
            accountIdHex: "abcdef1234567890abcdef1234567890abcdef1234567890abcdef1234567890",
            localSigning: true,
            externalSigning: false,
            signedOut: false,
            running: false,
            unlinked: false
        )
        let runtime = FakeMarmotRuntime(accounts: [], createdAccount: loggedIn)
        let state = WorkspaceState(clientFactory: { runtime })

        await state.bootstrap()
        state.showLogin()
        state.loginIdentity = "nsec1desktop"
        await state.login()

        #expect(state.phase == .ready)
        #expect(state.showsMessengerChrome)
        #expect(state.accounts.map(\.displayName) == ["Desktop Account"])
        #expect(state.accounts.first?.isRunning == true)
        #expect(state.activeAccountId == "Desktop Account")
        #expect(runtime.didStart)
        #expect(runtime.startCallCount == 1)
        // Onboarding recommends these lists when an imported identity is missing one.
        #expect(runtime.accountRelayArguments == [Self.newAccountRelayArguments])
    }

    @MainActor
    @Test func loginPersistsCheckpointAndStaysInOnboardingUntilDurablyReady() async throws {
        let loggedIn = AccountSummaryFfi(
            label: "Pending Account",
            accountIdHex: "abcdef1234567890abcdef1234567890abcdef1234567890abcdef1234567890",
            localSigning: true,
            externalSigning: false,
            signedOut: false,
            running: false,
            unlinked: false
        )
        let runtime = FakeMarmotRuntime(accounts: [], createdAccount: loggedIn)
        runtime.onboardingState = OnboardingSnapshotFfi(
            accountIdHex: loggedIn.accountIdHex,
            recoveryEpoch: nil,
            revision: 4,
            ready: false,
            steps: [
                OnboardingStepStateFfi(
                    step: .profile,
                    status: .pending,
                    findings: [],
                    actions: [],
                    checkedAt: nil
                )
            ],
            proposal: nil,
            singleDeviceNotice: nil,
            cancellationPending: false
        )
        let state = WorkspaceState(clientFactory: { runtime })

        await state.bootstrap()
        state.showLogin()
        state.loginIdentity = "nsec1checkpoint"
        await state.login()

        #expect(runtime.begunOnboardingIdentities == ["nsec1checkpoint"])
        #expect(state.loginIdentity.isEmpty)
        #expect(state.phase == .onboarding)
        #expect(state.activeAccountId == loggedIn.label)
        #expect(runtime.didStart)
    }

    /// The way back into a deactivated identity, now that no surface offers to reactivate one
    /// with a click while nothing is signed in.
    ///
    /// The core does the reactivating: `create_or_import_account` looks for a signed-out account
    /// matching the key before creating anything, clears its signed-out flag, and returns that
    /// same account — so the identity's local chats, media, and settings come back with it rather
    /// than a second identity appearing beside it. What this pins is the app's half: one row, not
    /// two, and it is the active one.
    @MainActor
    @Test func loggingInWithADeactivatedIdentitysKeyReactivatesThatSameRow() async throws {
        let previousActiveAccount = UserDefaults.standard.object(forKey: WorkspaceState.activeAccountKey)
        defer { restoreDefault(previousActiveAccount, forKey: WorkspaceState.activeAccountKey) }

        let signedOut = signedOutBackupAccount()
        // What the core hands back: the *same* account id, no longer signed out.
        let reactivated = AccountSummaryFfi(
            label: signedOut.label,
            accountIdHex: signedOut.accountIdHex,
            localSigning: true,
            externalSigning: false,
            signedOut: false,
            running: false,
            unlinked: false
        )
        let runtime = FakeMarmotRuntime(accounts: [signedOut], createdAccount: reactivated)
        UserDefaults.standard.set(signedOut.label, forKey: WorkspaceState.activeAccountKey)
        let state = WorkspaceState(clientFactory: { runtime })

        await state.bootstrap()
        // The premise: nothing is signed in, so the app is on the login surface with no chooser.
        #expect(state.phase == .onboarding)

        state.showLogin()
        state.loginIdentity = "nsec1backup"
        await state.login()

        #expect(state.phase == .ready)
        #expect(state.showsMessengerChrome)
        // One row, not two: the identity was reactivated, not duplicated.
        #expect(state.accounts.map(\.id) == [signedOut.label])
        #expect(state.signedInAccounts.map(\.id) == [signedOut.label])
        #expect(state.activeAccountId == signedOut.label)
        // The key does not outlive the pane it was typed into (#32).
        #expect(state.loginIdentity == "")
    }

    @MainActor
    @Test func signUpMarksOnlyTheSignUpPathAsAuthenticating() async throws {
        // Both authentication buttons used to read a single `isAuthenticating` bool, so creating
        // an identity also put the "Log in" button into its "Logging in..." loading label. Only
        // the running path reports progress; the other is disabled via `isAuthenticating`.
        let created = AccountSummaryFfi(
            label: "Desktop Account",
            accountIdHex: "abcdef1234567890abcdef1234567890abcdef1234567890abcdef1234567890",
            localSigning: true,
            externalSigning: false,
            signedOut: false,
            running: false,
            unlinked: false
        )
        let runtime = FakeMarmotRuntime(accounts: [], createdAccount: created)
        let state = WorkspaceState(clientFactory: { runtime })

        await state.bootstrap()
        #expect(state.authenticationActivity == nil)
        #expect(!state.isAuthenticating)

        runtime.createIdentityGateEnabled = true
        async let pendingSignUp: Void = state.signUp()
        while !runtime.didReachCreateIdentityGate {
            await Task.yield()
        }

        #expect(state.authenticationActivity == .signUp)
        #expect(state.authenticationActivity != .login)
        #expect(state.isAuthenticating)

        runtime.releaseCreateIdentityGate()
        await pendingSignUp

        #expect(state.authenticationActivity == nil)
        #expect(!state.isAuthenticating)
    }

    @MainActor
    @Test func loginMarksOnlyTheLoginPathAsAuthenticating() async throws {
        let loggedIn = AccountSummaryFfi(
            label: "Desktop Account",
            accountIdHex: "abcdef1234567890abcdef1234567890abcdef1234567890abcdef1234567890",
            localSigning: true,
            externalSigning: false,
            signedOut: false,
            running: false,
            unlinked: false
        )
        let runtime = FakeMarmotRuntime(accounts: [], createdAccount: loggedIn)
        let state = WorkspaceState(clientFactory: { runtime })

        await state.bootstrap()
        state.showLogin()
        state.loginIdentity = "nsec1desktop"

        runtime.loginGateEnabled = true
        async let pendingLogin: AccountItem? = state.login()
        while !runtime.didReachLoginGate {
            await Task.yield()
        }

        #expect(state.authenticationActivity == .login)
        #expect(state.authenticationActivity != .signUp)
        #expect(state.isAuthenticating)

        runtime.releaseLoginGate()
        await pendingLogin

        #expect(state.authenticationActivity == nil)
        #expect(!state.isAuthenticating)
    }

    // MARK: - The one-time "Help Improve White Noise" prompt

    /// The prompt's only record is MarmotKit's device-wide usage receipt — the fake starts it at
    /// `.acceptanceRequired`, a Mac that has never answered.
    private static let improvementsPromptAccountIdHex =
        "abcdef1234567890abcdef1234567890abcdef1234567890abcdef1234567890"

    @MainActor
    private static func improvementsPromptWorkspace() -> (WorkspaceState, FakeMarmotRuntime) {
        let created = AccountSummaryFfi(
            label: "Desktop Account",
            accountIdHex: improvementsPromptAccountIdHex,
            localSigning: true,
            externalSigning: false,
            signedOut: false,
            running: false,
            unlinked: false
        )
        let runtime = FakeMarmotRuntime(accounts: [], createdAccount: created)
        let state = WorkspaceState(clientFactory: { runtime })
        return (state, runtime)
    }

    @MainActor
    @Test func signingUpOffersTheImprovementsPromptOverAReadyChatsScreen() async throws {
        let (state, _) = Self.improvementsPromptWorkspace()

        await state.bootstrap()
        await state.signUp()

        // `wn-ios-prototype` presents this over Chats rather than as a step inside the onboarding
        // panes, precisely so the account is already usable if it is dismissed without a decision.
        #expect(state.phase == .ready)
        #expect(state.showsMessengerChrome)
        #expect(state.isImprovementsPromptPresented)
    }

    /// `login()` holds the field's rule itself, so a public key cannot sign in by any route that
    /// skips the disabled button — the core would otherwise add it as a read-only account.
    @MainActor
    @Test func loginRefusesAPublicKey() async throws {
        // An account to create, so the only thing between the key and a sign-in is the guard.
        let watched = AccountSummaryFfi(
            label: "Watched Account",
            accountIdHex: "abcdef1234567890abcdef1234567890abcdef1234567890abcdef1234567890",
            localSigning: false,
            externalSigning: false,
            signedOut: false,
            running: false,
            unlinked: false
        )
        let runtime = FakeMarmotRuntime(accounts: [], createdAccount: watched)
        let state = WorkspaceState(clientFactory: { runtime })

        await state.bootstrap()
        state.showLogin()
        state.loginIdentity = "npub1anotherfakekeyanotherfakekeyanotherfakekeyanotherfake"
        await state.login()

        #expect(runtime.begunOnboardingIdentities.isEmpty)
        #expect(state.phase != .ready)
    }

    /// A refused sign-in is reported in the app's words, never as the core's error dump — which is
    /// what `error.localizedDescription` on a `MarmotKitError` is. Every core refusal reads the same,
    /// a storage fault included: its details mention the "secret key" too, and must not be told
    /// apart from a bad key by text matching.
    @MainActor
    @Test(arguments: [
        MarmotKitError.Runtime(details: "invalid nsec or secret key"),
        MarmotKitError.Runtime(details: "stored account id does not match stored secret key"),
        MarmotKitError.InvalidIdentity(details: "bad checksum"),
    ])
    func aRefusedSignInIsReportedInTheAppsWordsNotTheCores(_ refusal: MarmotKitError) async throws {
        let runtime = FakeMarmotRuntime(accounts: [])
        runtime.beginOnboardingError = refusal
        let state = WorkspaceState(clientFactory: { runtime })

        await state.bootstrap()
        state.showLogin()
        state.loginIdentity = "nsec1notakey"
        await state.login()

        #expect(state.lastError == L10n.string("Couldn't sign in"))
        #expect(state.lastError?.contains("MarmotKit") == false)
    }

    @MainActor
    @Test func signingInOffersTheImprovementsPrompt() async throws {
        let (state, _) = Self.improvementsPromptWorkspace()

        await state.bootstrap()
        state.showLogin()
        state.loginIdentity = "nsec1desktop"
        await state.login()

        #expect(state.phase == .ready)
        #expect(state.isImprovementsPromptPresented)
    }

    /// The defect this exists for: the choice is device-wide, so once this Mac has answered it —
    /// either way — a later sign-in, including a second account, must not be asked again.
    @MainActor
    @Test(arguments: [UsageDiagnosticsDecisionFfi.declined, .granted])
    func aMacThatAlreadyAnsweredIsNotAskedAgain(_ decision: UsageDiagnosticsDecisionFfi) async throws {
        let (state, runtime) = Self.improvementsPromptWorkspace()
        runtime.usageSettings.decision = decision

        await state.bootstrap()
        state.showLogin()
        state.loginIdentity = "nsec1desktop"
        await state.login()

        #expect(state.phase == .ready)
        #expect(!state.isImprovementsPromptPresented)
    }

    /// An unreadable receipt is not a pending one: asking anyway could repeat the prompt on every
    /// sign-in, so the identity enters Chats unasked and Privacy & Security stays the place to choose.
    @MainActor
    @Test func anUnreadableReceiptDoesNotAsk() async throws {
        let (state, runtime) = Self.improvementsPromptWorkspace()
        runtime.usageDiagnosticsSettingsError = MarmotKitError.Io(details: "busy")

        await state.bootstrap()
        await state.signUp()

        #expect(state.phase == .ready)
        #expect(!state.isImprovementsPromptPresented)
    }

    /// "Show only on the first account": the first sign-up is asked, closing the sheet without
    /// touching a switch records a decline, and the second account signed up on this Mac is not
    /// asked again — the same receipt-driven flow as iOS.
    @MainActor
    @Test func closingThePromptRecordsADeclineSoTheNextAccountIsNotAsked() async throws {
        let (state, runtime) = Self.improvementsPromptWorkspace()
        let diagnostics = DiagnosticsSettingsViewModel(runtime: runtime)

        await state.bootstrap()
        await state.signUp()
        #expect(state.isImprovementsPromptPresented)

        await diagnostics.load()
        #expect(diagnostics.isPromptPending)
        #expect(await diagnostics.finishPrompt())
        state.dismissImprovementsPrompt()

        #expect(runtime.usageSettings.decision == .declined)
        #expect(!state.isImprovementsPromptPresented)

        // A second account entering Chats on the same Mac.
        await state.presentImprovementsPromptIfNeeded(
            forEnteredAccountIdHex: state.activeAccount?.accountIdHex
        )
        #expect(!state.isImprovementsPromptPresented)
    }

    /// A choice the user made with a switch is the answer; closing must not overwrite it.
    @MainActor
    @Test func closingThePromptAfterOptingInKeepsTheOptIn() async throws {
        let runtime = FakeMarmotRuntime(accounts: [])
        let diagnostics = DiagnosticsSettingsViewModel(runtime: runtime)

        await diagnostics.load()
        await diagnostics.setEnabled(true)

        #expect(await diagnostics.finishPrompt())
        #expect(runtime.usageSettings.decision == .granted)
    }

    /// The regression that shipped: the hook went on `signUp()`, which **no view calls**. The
    /// sign-up pane's button runs `completeSignUp()`, in a different file, so a real sign-up
    /// reached Chats with no prompt while `signUpOffers…` above passed against a dead path.
    ///
    /// Driven exactly as `OnboardingSignUpView` drives it — set the draft, press the button —
    /// rather than through `signUp()`, so it keeps failing if the pane is ever repointed again.
    @MainActor
    @Test func completingSignUpFromThePaneOffersTheImprovementsPrompt() async throws {
        let (state, runtime) = Self.improvementsPromptWorkspace()

        await state.bootstrap()
        state.showSignUp()
        state.signUpDraft.displayName = "Pepi"
        await state.completeSignUp()

        #expect(state.lastError == nil)
        #expect(state.phase == .ready)
        #expect(runtime.accountRelayArguments == [Self.newAccountRelayArguments])
        // The typed name is identity creation's first kind 0, so nothing publishes after it.
        #expect(runtime.initialProfileArguments.map(\.displayName) == ["Pepi"])
        #expect(runtime.publishUserProfileCallCount == 0)
        #expect(state.isImprovementsPromptPresented)
    }

    /// MarmotKit 0.13: the name and about the user typed are identity creation's first kind 0,
    /// so a sign-up without a photo never publishes the key-derived default first.
    @MainActor
    @Test func signUpWithoutAPhotoCreatesTheIdentityWithTheTypedProfileAndPublishesNothingElse() async throws {
        let (state, runtime) = Self.improvementsPromptWorkspace()

        await state.bootstrap()
        state.showSignUp()
        state.signUpDraft.displayName = "  Pepi  "
        state.signUpDraft.about = "Hola"
        await state.completeSignUp()

        #expect(state.lastError == nil)
        let initial = try #require(runtime.initialProfileArguments.first)
        #expect(initial.name == "Pepi")
        #expect(initial.displayName == "Pepi")
        #expect(initial.about == "Hola")
        #expect(initial.picture == nil)
        #expect(runtime.publishUserProfileCallCount == 0)
        #expect(state.publishedProfile?.displayName == "Pepi")
        #expect(state.publishedProfile?.about == "Hola")
    }

    /// MDK documents that a setup resumed past its first local step ignores the supplied profile
    /// and returns what its bootstrap publishes; the typed profile must still reach relays then.
    @MainActor
    @Test func signUpPublishesTheTypedProfileWhenIdentityCreationIgnoredIt() async throws {
        let (state, runtime) = Self.improvementsPromptWorkspace()
        runtime.ignoresInitialProfile = true

        await state.bootstrap()
        state.showSignUp()
        state.signUpDraft.displayName = "Pepi"
        await state.completeSignUp()

        #expect(state.lastError == nil)
        #expect(runtime.publishUserProfileCallCount == 1)
        #expect(runtime.lastPublishedProfile?.displayName == "Pepi")
        #expect(runtime.lastPublishedProfileDefaultRelays == MarmotClient.accountRelays)
    }

    /// A retry after `start()` failed skips identity creation, so it never sees the profile MDK
    /// returned: it cannot know the typed one went out and must publish it itself.
    @MainActor
    @Test func signUpRetryAfterStartFailurePublishesTheTypedProfile() async throws {
        let (state, runtime) = Self.improvementsPromptWorkspace()

        await state.bootstrap()
        state.showSignUp()
        state.signUpDraft.displayName = "Pepi"
        state.signUpDraft.about = "Hola"
        runtime.startError = FakeMarmotRuntimeError.unused
        await state.completeSignUp()

        #expect(state.lastError != nil)
        #expect(runtime.publishUserProfileCallCount == 0)

        runtime.startError = nil
        await state.completeSignUp()

        #expect(state.lastError == nil)
        #expect(state.phase == .ready)
        // The retry reuses the identity it already minted rather than creating a second one.
        #expect(runtime.initialProfileArguments.count == 1)
        #expect(runtime.publishUserProfileCallCount == 1)
        #expect(runtime.lastPublishedProfile?.displayName == "Pepi")
        #expect(runtime.lastPublishedProfile?.about == "Hola")
    }

    /// Backing out of the sign-up pane *after* the identity was minted goes forward into the app
    /// rather than back to the landing pane — a first entry to Chats like any other, so it is
    /// offered the choice too. Reaching it needs a publish failure to leave the account behind.
    @MainActor
    @Test func leavingTheSignUpPaneWithAMintedIdentityOffersTheImprovementsPrompt() async throws {
        let (state, runtime) = Self.improvementsPromptWorkspace()

        await state.bootstrap()
        state.showSignUp()
        state.signUpDraft.displayName = "Pepi"
        // A resumed setup ignores the initial profile, so the typed one still has to publish.
        runtime.ignoresInitialProfile = true
        runtime.publishUserProfileError = FakeMarmotRuntimeError.profilePublishFailed
        await state.completeSignUp()

        // The identity exists, the profile never published, and the pane is still up.
        #expect(state.lastError != nil)
        #expect(!state.isImprovementsPromptPresented)

        await state.cancelSignUp()

        #expect(state.phase == .ready)
        #expect(state.isImprovementsPromptPresented)
    }

    /// Launch asks while the receipt is pending, as iOS does: a MarmotKit update that widens the
    /// diagnostics scope puts a yes back to pending, and that Mac would otherwise stop sharing
    /// unasked. `bootstrap()` itself never raises the sheet (its account scope isn't installed
    /// yet); the launch task asks for the restored identity afterwards. An answer keeps it silent.
    @MainActor
    @Test(arguments: [UsageDiagnosticsDecisionFfi.acceptanceRequired, .declined, .granted])
    func relaunchingAsksOnlyWhileTheAnswerIsPending(_ decision: UsageDiagnosticsDecisionFfi) async throws {
        let account = AccountSummaryFfi(
            label: "Desktop Account",
            accountIdHex: Self.improvementsPromptAccountIdHex,
            localSigning: true,
            externalSigning: false,
            signedOut: false,
            running: false,
            unlinked: false
        )
        let runtime = FakeMarmotRuntime(accounts: [account])
        runtime.usageSettings.decision = decision
        let state = WorkspaceState(clientFactory: { runtime })

        await state.bootstrap()
        #expect(!state.isImprovementsPromptPresented)
        await state.presentImprovementsPromptIfNeeded(forEnteredAccountIdHex: state.activeAccount?.accountIdHex)

        #expect(state.phase == .ready)
        #expect(state.isImprovementsPromptPresented == (decision == .acceptanceRequired))
        // Asking writes nothing; only the sheet's answer (or closing it) does.
        #expect(runtime.usageSettings.decision == decision)
    }

    /// "Erase App Data" takes down a prompt that is up, and removes the per-identity "offered"
    /// list that shipped releases kept in UserDefaults before MarmotKit's receipt replaced it.
    @MainActor
    @Test func resettingToANewInstallClosesTheImprovementsPrompt() async throws {
        let (state, _) = Self.improvementsPromptWorkspace()
        let legacyKey = "whitenoise.mac.improvementsPromptOfferedAccountIdHexes"
        UserDefaults.standard.set(["abc"], forKey: legacyKey)
        defer { UserDefaults.standard.removeObject(forKey: legacyKey) }

        state.isImprovementsPromptPresented = true
        state.resetToNewInstallState(storageRootPath: TestStorageRoot.isolated.resolvedPath())

        #expect(!state.isImprovementsPromptPresented)
        #expect(UserDefaults.standard.object(forKey: legacyKey) == nil)
    }

    /// The prompt belongs to the identity that *entered* the session, not to whoever is active by
    /// the time it goes up.
    ///
    /// `activateReadyState()` flips `phase` to `.ready` before the rest of its own awaits, leaving
    /// Chats — and the Settings account switcher — reachable for the remainder of the call. A
    /// switch landing in that window used to spend the switched-to account's one lifetime offer on
    /// a moment that is not its first entry, while the identity that actually just signed in went
    /// un-asked. Driven by calling with a mismatched identity rather than by racing the awaits, so
    /// the guard is pinned deterministically.
    @MainActor
    @Test func theImprovementsPromptIsDroppedWhenTheIdentityChangedWhileEntering() async throws {
        let (state, _) = Self.improvementsPromptWorkspace()

        await state.bootstrap()
        state.showLogin()
        state.loginIdentity = "nsec1desktop"
        await state.login()
        // The receipt is still pending, so only the identity guard keeps the prompt down below.
        state.dismissImprovementsPrompt()

        let identityThatEntered = String(repeating: "f", count: 64)
        await state.presentImprovementsPromptIfNeeded(forEnteredAccountIdHex: identityThatEntered)

        #expect(!state.isImprovementsPromptPresented)

        // Positive control: the guard refuses a *mismatch*, not every caller. Without this the
        // test above would still pass if the prompt had simply been broken outright.
        await state.presentImprovementsPromptIfNeeded(
            forEnteredAccountIdHex: Self.improvementsPromptAccountIdHex
        )

        #expect(state.isImprovementsPromptPresented)
    }

    /// Regression: onboarding must trigger an account-profile refresh as soon as the `.profile`
    /// step completes (before the post-setup device-link sheet opens), while Settings → Add Profile
    /// (which reopens `.onboarding` after the account has already entered Chats) must not fire it.
    @MainActor
    @Test func onboardingProfileRefreshTriggerFiresOnceProfileStepCompletesAndSkipsAddProfile() async throws {
        let accountIdHex = String(repeating: "a2", count: 32)
        let summary = AccountSummaryFfi(
            label: "npub1freshsignin",
            accountIdHex: accountIdHex,
            localSigning: true,
            externalSigning: false,
            signedOut: false,
            running: true,
            unlinked: false
        )
        let runtime = FakeMarmotRuntime(accounts: [summary])
        runtime.onboardingState = OnboardingSnapshotFfi(
            accountIdHex: accountIdHex,
            recoveryEpoch: nil,
            revision: 1,
            ready: false,
            steps: [
                OnboardingStepStateFfi(
                    step: .profile, status: .checking, findings: [], actions: [], checkedAt: nil
                )
            ],
            proposal: nil,
            singleDeviceNotice: nil,
            cancellationPending: false
        )
        let scope = AccountScope(account: AccountItem(summary: summary), runtime: runtime)
        scope.onboarding.start()
        defer { scope.onboarding.stop() }

        let restoredChecking = await waitFor { scope.onboarding.snapshot?.revision == 1 }
        #expect(restoredChecking)
        #expect(!OnboardingProfileRefreshTrigger(phase: .onboarding, scope: scope).shouldRefresh)

        runtime.onboardingSubscription?.deliver(
            OnboardingSnapshotFfi(
                accountIdHex: accountIdHex,
                recoveryEpoch: nil,
                revision: 2,
                ready: false,
                steps: [
                    OnboardingStepStateFfi(
                        step: .profile, status: .passed, findings: [], actions: [], checkedAt: nil
                    )
                ],
                proposal: nil,
                singleDeviceNotice: nil,
                cancellationPending: false
            )
        )
        let profilePassed = await waitFor { scope.onboarding.isProfileStepComplete }
        #expect(profilePassed)
        #expect(OnboardingProfileRefreshTrigger(phase: .onboarding, scope: scope).shouldRefresh)
        #expect(!OnboardingProfileRefreshTrigger(phase: .ready, scope: scope).shouldRefresh)

        // Once the account has entered Chats, reopening `.onboarding` for Settings → Add Profile
        // must not trigger a spurious profile refresh for the already-active account.
        scope.onboarding.chatsAreShowing()
        #expect(!OnboardingProfileRefreshTrigger(phase: .onboarding, scope: scope).shouldRefresh)
    }

    /// Regression: when `login()` enters `.ready` immediately, it must refresh the account's
    /// kind:0 from relays asynchronously after returning so the entered `nsec` is scrubbed right
    /// away and a subsequent sign-in started while the first refresh is still pending cannot have
    /// its busy flag or typed key clobbered by the first call's `defer`.
    @MainActor
    @Test func loginRefreshesAccountProfileWithoutBlockingCleanupOrClobberingNextSignIn() async throws {
        let firstIdHex = String(repeating: "b3", count: 32)
        let firstAccount = AccountSummaryFfi(
            label: "npub1readylogin",
            accountIdHex: firstIdHex,
            localSigning: true,
            externalSigning: false,
            signedOut: false,
            running: true,
            unlinked: false
        )
        let secondIdHex = String(repeating: "c4", count: 32)
        let secondAccount = AccountSummaryFfi(
            label: "npub1secondlogin",
            accountIdHex: secondIdHex,
            localSigning: true,
            externalSigning: false,
            signedOut: false,
            running: true,
            unlinked: false
        )
        let runtime = FakeMarmotRuntime(accounts: [], createdAccount: firstAccount)
        runtime.accountIdsMissingProfiles.insert(firstIdHex)
        let refreshGate = AsyncFfiGate()
        refreshGate.isEnabled = true
        defer { refreshGate.release() }
        runtime.onRefreshProfile = { refreshedHex in
            guard refreshedHex == firstIdHex else { return }
            await refreshGate.passIfArmed()
            runtime.accountIdsMissingProfiles.remove(firstIdHex)
            runtime.installProfile(
                accountIdHex: firstIdHex,
                profile: UserProfileMetadataFfi(
                    name: "Bob",
                    displayName: "Bob",
                    about: nil,
                    picture: "https://example.com/bob.png",
                    nip05: nil,
                    lud16: nil
                )
            )
        }
        let state = WorkspaceState(clientFactory: { runtime })

        await state.bootstrap()
        state.showLogin()
        state.loginIdentity = "nsec1ready"
        await state.login()

        // `login()` finishes authentication cleanup immediately, before the relay refresh returns.
        #expect(state.phase == .ready)
        #expect(!state.isAuthenticating)
        #expect(state.loginIdentity.isEmpty)
        let reachedRefresh = await waitFor { refreshGate.didReach }
        #expect(reachedRefresh)

        // Start a second sign-in while the first account's profile refresh is still parked.
        runtime.createdAccount = secondAccount
        runtime.onboardingState = nil
        runtime.loginGateEnabled = true
        defer { runtime.releaseLoginGate() }
        state.showAccountOnboarding()
        state.showLogin()
        state.loginIdentity = "nsec1second"
        let secondLogin = Task { await state.login() }
        let reachedSecondLogin = await waitFor { runtime.didReachLoginGate }
        #expect(reachedSecondLogin)
        #expect(state.isAuthenticating)

        // Completing the first refresh must update Bob's profile without clearing the second
        // sign-in's busy flag.
        refreshGate.release()
        let bobUpdated = await waitFor {
            state.accounts.first(where: { $0.accountIdHex == firstIdHex })?.displayName == "Bob"
        }
        #expect(bobUpdated)
        #expect(
            state.accounts.first(where: { $0.accountIdHex == firstIdHex })?.pictureURL
                == "https://example.com/bob.png"
        )
        #expect(state.isAuthenticating)

        runtime.releaseLoginGate()
        await secondLogin.value
    }

    @MainActor
    @Test func bootstrapRunsSynchronousRuntimeReadsOffMainThread() async throws {
        // Regression for #17: WorkspaceState is @MainActor, but blocking sync FFI reads
        // (account listing/profile/name/npub plus settings probes) must not execute on
        // the main thread during launch.
        let account = AccountSummaryFfi(
            label: "Desktop Account",
            accountIdHex: "abcdef1234567890abcdef1234567890abcdef1234567890abcdef1234567890",
            localSigning: true,
            externalSigning: false,
            signedOut: false,
            running: false,
            unlinked: false
        )
        let runtime = FakeMarmotRuntime(accounts: [account])
        let state = WorkspaceState(clientFactory: { runtime })

        runtime.clearSyncCallThreadRecords()
        await state.bootstrap()

        #expect(state.phase == .ready)
        #expect(runtime.syncCallThreadRecord("listAccounts").count >= 2)
        #expect(runtime.syncCallThreadRecord("listAccounts").allSatisfy { !$0 })
        #expect(runtime.syncCallThreadRecord("userProfile").contains(false))
        #expect(runtime.syncCallThreadRecord("userProfile").allSatisfy { !$0 })
        #expect(runtime.syncCallThreadRecord("displayName").contains(false))
        #expect(runtime.syncCallThreadRecord("displayName").allSatisfy { !$0 })
        #expect(runtime.syncCallThreadRecord("npub").contains(false))
        #expect(runtime.syncCallThreadRecord("npub").allSatisfy { !$0 })
        #expect(runtime.syncCallThreadRecord("notificationSettings").contains(false))
        #expect(runtime.syncCallThreadRecord("notificationSettings").allSatisfy { !$0 })
        #expect(runtime.syncCallThreadRecord("setProductAnalyticsRuntimeConfig").contains(false))
        #expect(runtime.syncCallThreadRecord("setProductAnalyticsRuntimeConfig").allSatisfy { !$0 })
        #expect(runtime.syncCallThreadRecord("setAuditLogSource").contains(false))
        #expect(runtime.syncCallThreadRecord("setAuditLogSource").allSatisfy { !$0 })
        #expect(runtime.syncCallThreadRecord("setAuditOtlpConfigV5").contains(false))
        #expect(runtime.syncCallThreadRecord("setAuditOtlpConfigV5").allSatisfy { !$0 })
    }

    @MainActor
    @Test func loadSettingsDataRunsSynchronousRuntimeReadsOffMainThread() async throws {
        // The legacy aggregate pulls profile, relay, and notification
        // snapshots. Those are synchronous FFI reads and must not block the run loop.
        let account = AccountSummaryFfi(
            label: "Desktop Account",
            accountIdHex: "abcdef1234567890abcdef1234567890abcdef1234567890abcdef1234567890",
            localSigning: true,
            externalSigning: false,
            signedOut: false,
            running: true,
            unlinked: false
        )
        let runtime = FakeMarmotRuntime(accounts: [account])
        let state = WorkspaceState(clientFactory: { runtime })

        await state.bootstrap()
        runtime.clearSyncCallThreadRecords()
        await state.loadSettingsData()

        #expect(runtime.syncCallThreadRecord("userProfile").contains(false))
        #expect(runtime.syncCallThreadRecord("userProfile").allSatisfy { !$0 })
        #expect(runtime.syncCallThreadRecord("accountRelayLists").contains(false))
        #expect(runtime.syncCallThreadRecord("accountRelayLists").allSatisfy { !$0 })
        #expect(runtime.syncCallThreadRecord("notificationSettings").contains(false))
        #expect(runtime.syncCallThreadRecord("notificationSettings").allSatisfy { !$0 })
    }

    @MainActor
    @Test func addingSecondAccountViaLoginBringsItOnlineWithoutRelaunch() async throws {
        // Regression for #74: the Settings → Add Account flow reuses login()/
        // signUp() while the runtime is already running. The new account must be
        // brought online immediately (its worker started, transport subscribed)
        // rather than staying offline until the next app launch.
        let primary = AccountSummaryFfi(
            label: "Primary Account",
            accountIdHex: "abcdef1234567890abcdef1234567890abcdef1234567890abcdef1234567890",
            localSigning: true,
            externalSigning: false,
            signedOut: false,
            running: false,
            unlinked: false
        )
        let runtime = FakeMarmotRuntime(accounts: [primary])
        let state = WorkspaceState(clientFactory: { runtime })

        // First launch brings the runtime online once for the existing account.
        await state.bootstrap()
        #expect(state.phase == .ready)
        #expect(runtime.startCallCount == 1)
        #expect(state.accounts.map(\.isRunning) == [true])

        // Add a second account via the Settings → Add Account login path.
        let secondary = AccountSummaryFfi(
            label: "Backup Account",
            accountIdHex: "1111111111111111111111111111111111111111111111111111111111111111",
            localSigning: true,
            externalSigning: false,
            signedOut: false,
            running: false,
            unlinked: false
        )
        runtime.createdAccount = secondary
        state.composeContacts = [
            ComposeContact(
                accountIdHex: String(repeating: "2", count: 64),
                npub: "npub1primarycontact",
                displayName: "Primary contact",
                pictureURL: "https://example.com/primary-contact.png",
                lastActivity: Date()
            )
        ]
        state.isLoadingComposeContacts = true
        state.composeContactsGeneration = 41
        state.showLogin()
        state.loginIdentity = "nsec1backup"
        await state.login()

        // The runtime must have been brought online again so the newly added
        // account's worker/transport sync starts now — not after a relaunch.
        #expect(runtime.startCallCount == 2)
        #expect(state.accounts.count == 2)
        let backup = try #require(state.accounts.first { $0.accountIdHex == secondary.accountIdHex })
        #expect(backup.isRunning == true)
        let allAccountsRunning = state.accounts.allSatisfy { $0.isRunning }
        #expect(allAccountsRunning)
        #expect(state.activeAccountId == "Backup Account")
        #expect(state.composeContacts.isEmpty)
        #expect(!state.isLoadingComposeContacts)
        #expect(state.composeContactsGeneration == 42)
    }

    @MainActor
    @Test func addingSecondAccountViaSignUpBringsItOnlineWithoutRelaunch() async throws {
        // Companion to the login case above: the Create Identity button in
        // Settings → Add Account must also bring the new account online. See #74.
        let primary = AccountSummaryFfi(
            label: "Primary Account",
            accountIdHex: "abcdef1234567890abcdef1234567890abcdef1234567890abcdef1234567890",
            localSigning: true,
            externalSigning: false,
            signedOut: false,
            running: false,
            unlinked: false
        )
        let runtime = FakeMarmotRuntime(accounts: [primary])
        let state = WorkspaceState(clientFactory: { runtime })

        await state.bootstrap()
        #expect(runtime.startCallCount == 1)

        let secondary = AccountSummaryFfi(
            label: "Second Identity",
            accountIdHex: "2222222222222222222222222222222222222222222222222222222222222222",
            localSigning: true,
            externalSigning: false,
            signedOut: false,
            running: false,
            unlinked: false
        )
        runtime.createdAccount = secondary
        await state.signUp()

        #expect(runtime.startCallCount == 2)
        #expect(state.accounts.count == 2)
        let added = try #require(state.accounts.first { $0.accountIdHex == secondary.accountIdHex })
        #expect(added.isRunning == true)
        let allAccountsRunning = state.accounts.allSatisfy { $0.isRunning }
        #expect(allAccountsRunning)
    }

    @MainActor
    @Test func addingSecondAccountViaLoginWhenRuntimeStartFailsKeepsPriorActiveAccount() async throws {
        // Regression for #333: the Settings → Add Account login path used to commit the
        // active-account switch (activeAccountId, UserDefaults, cleared selection) *before*
        // bringing the runtime online. If start() then threw, the app was left pointed at the
        // new, offline account with no rollback. The switch must not be committed until the
        // runtime is online.
        let previousActiveAccount = UserDefaults.standard.object(forKey: WorkspaceState.activeAccountKey)
        defer { restoreDefault(previousActiveAccount, forKey: WorkspaceState.activeAccountKey) }

        let primary = AccountSummaryFfi(
            label: "Primary Account",
            accountIdHex: "abcdef1234567890abcdef1234567890abcdef1234567890abcdef1234567890",
            localSigning: true,
            externalSigning: false,
            signedOut: false,
            running: false,
            unlinked: false
        )
        let runtime = FakeMarmotRuntime(accounts: [primary])
        let state = WorkspaceState(clientFactory: { runtime })

        await state.bootstrap()
        #expect(state.phase == .ready)
        #expect(state.activeAccountId == "Primary Account")
        #expect(UserDefaults.standard.string(forKey: WorkspaceState.activeAccountKey) == "Primary Account")

        // Simulate the user sitting on a Settings page for the current account.
        state.selection = .settings(.overview)

        // Add a second account, but make the runtime fail to come online.
        let secondary = AccountSummaryFfi(
            label: "Backup Account",
            accountIdHex: "1111111111111111111111111111111111111111111111111111111111111111",
            localSigning: true,
            externalSigning: false,
            signedOut: false,
            running: false,
            unlinked: false
        )
        runtime.createdAccount = secondary
        runtime.startError = FakeMarmotRuntimeError.unused
        state.showLogin()
        state.loginIdentity = "nsec1backup"
        await state.login()

        // The switch must have been rolled forward *only* on success: because start() threw,
        // the active account, its persisted value, and the settings selection stay on Primary.
        #expect(state.lastError != nil)
        #expect(runtime.startCallCount == 2)
        #expect(state.activeAccountId == "Primary Account")
        #expect(UserDefaults.standard.string(forKey: WorkspaceState.activeAccountKey) == "Primary Account")
        #expect(state.selection == .settings(.overview))
        #expect(state.phase == .ready)
    }

    @MainActor
    @Test func addingSecondAccountViaSignUpWhenRuntimeStartFailsKeepsPriorActiveAccount() async throws {
        // Companion to the login case: the Create Identity add-account path must also defer the
        // active-account switch until the runtime is online. See #333.
        let previousActiveAccount = UserDefaults.standard.object(forKey: WorkspaceState.activeAccountKey)
        defer { restoreDefault(previousActiveAccount, forKey: WorkspaceState.activeAccountKey) }

        let primary = AccountSummaryFfi(
            label: "Primary Account",
            accountIdHex: "abcdef1234567890abcdef1234567890abcdef1234567890abcdef1234567890",
            localSigning: true,
            externalSigning: false,
            signedOut: false,
            running: false,
            unlinked: false
        )
        let runtime = FakeMarmotRuntime(accounts: [primary])
        let state = WorkspaceState(clientFactory: { runtime })

        await state.bootstrap()
        #expect(state.phase == .ready)
        #expect(state.activeAccountId == "Primary Account")
        state.selection = .settings(.overview)

        let secondary = AccountSummaryFfi(
            label: "Second Identity",
            accountIdHex: "2222222222222222222222222222222222222222222222222222222222222222",
            localSigning: true,
            externalSigning: false,
            signedOut: false,
            running: false,
            unlinked: false
        )
        runtime.createdAccount = secondary
        runtime.startError = FakeMarmotRuntimeError.unused
        await state.signUp()

        #expect(state.lastError != nil)
        #expect(runtime.startCallCount == 2)
        #expect(state.activeAccountId == "Primary Account")
        #expect(UserDefaults.standard.string(forKey: WorkspaceState.activeAccountKey) == "Primary Account")
        #expect(state.selection == .settings(.overview))
        #expect(state.phase == .ready)
    }

    @MainActor
    @Test func failedLoginScrubsEnteredNsecFromMemory() async throws {
        // No createdAccount => FakeMarmotRuntime.login throws, exercising the failure path.
        let runtime = FakeMarmotRuntime(accounts: [])
        let state = WorkspaceState(clientFactory: { runtime })

        await state.bootstrap()
        state.showLogin()
        state.loginIdentity = "nsec1faketestkeyfaketestkeyfaketestkeyfaketestkeyfaketest"

        await state.login()

        // Login failed (no account materialised) but the private key must not linger.
        #expect(state.loginIdentity == "")
        #expect(state.accounts.isEmpty)
        #expect(state.lastError != nil)
    }

    /// The sign-in pane must not show a failed attempt's error under the key entered to replace it.
    ///
    /// Both halves that produce that are real state, so both are driven here rather than assumed:
    /// the scrub above empties the field on failure, and `lastError` is not cleared until the
    /// *next* attempt starts. Between those two every keystroke inherits the rejected key's
    /// complaint, and `LoginIdentityDraft.showsLastAttemptError` is the only thing that ends it.
    @MainActor
    @Test func aReplacementKeyIsNotShownThePreviousAttemptsError() async throws {
        // No createdAccount => FakeMarmotRuntime.login throws, exercising the failure path.
        let runtime = FakeMarmotRuntime(accounts: [])
        let state = WorkspaceState(clientFactory: { runtime })

        await state.bootstrap()
        state.showLogin()
        state.loginIdentity = "nsec1faketestkeyfaketestkeyfaketestkeyfaketestkeyfaketest"

        await state.login()

        // What the failure leaves behind: an emptied field, and a complaint about the key that is
        // no longer in it. The pane still shows it here — there is nothing else to show.
        let failure = try #require(state.lastError)
        #expect(state.loginIdentity == "")
        #expect(LoginIdentityDraft(state.loginIdentity).showsLastAttemptError)

        // The user pastes a different key. `lastError` deliberately still stands, so the draft is
        // what has to stop carrying it.
        state.loginIdentity = "nsec1anotherfakekeyanotherfakekeyanotherfakekeyanotherfake"
        #expect(state.lastError == failure)
        #expect(LoginIdentityDraft(state.loginIdentity).showsLastAttemptError == false)

        // And a wrong one keeps the field's own complaint in front, unchanged.
        state.loginIdentity = "hello"
        #expect(LoginIdentityDraft(state.loginIdentity) == .invalid)
        #expect(LoginIdentityDraft(state.loginIdentity).showsLastAttemptError == false)
    }

    @MainActor
    @Test func successfulLoginScrubsEnteredNsecFromMemory() async throws {
        let summary = AccountSummaryFfi(
            label: "Desktop Account",
            accountIdHex: "abcdef1234567890abcdef1234567890abcdef1234567890abcdef1234567890",
            localSigning: true,
            externalSigning: false,
            signedOut: false,
            running: true,
            unlinked: false
        )
        let runtime = FakeMarmotRuntime(accounts: [], createdAccount: summary)
        let state = WorkspaceState(clientFactory: { runtime })

        await state.bootstrap()
        state.showLogin()
        state.loginIdentity = "nsec1faketestkeyfaketestkeyfaketestkeyfaketestkeyfaketest"

        await state.login()

        #expect(state.phase == .ready)
        #expect(state.loginIdentity == "")
    }

    @MainActor
    @Test func navigatingAwayFromAddAccountScrubsEnteredNsec() async throws {
        let summary = AccountSummaryFfi(
            label: "Desktop Account",
            accountIdHex: "abcdef1234567890abcdef1234567890abcdef1234567890abcdef1234567890",
            localSigning: true,
            externalSigning: false,
            signedOut: false,
            running: true,
            unlinked: false
        )
        let runtime = FakeMarmotRuntime(accounts: [summary])
        let state = WorkspaceState(clientFactory: { runtime })

        await state.bootstrap()
        // Simulate a typed-but-unsubmitted key in the Add Account field.
        state.loginIdentity = "nsec1faketestkeyfaketestkeyfaketestkeyfaketestkeyfaketest"

        state.showSettings(.overview)
        #expect(state.loginIdentity == "")

        // And again when leaving for a chat.
        state.loginIdentity = "nsec1anotherfakekeyanotherfakekeyanotherfakekeyanotherfake"
        if let chat = state.activeChats.first {
            state.selectChat(chat)
            #expect(state.loginIdentity == "")
        }
    }

    /// Adding an account is the onboarding flow, not a sheet of its own. Settings' switcher used
    /// to raise `AddAccountSheet` — a second key field and a second pair of buttons for the two
    /// things `Views/Onboarding` already does — then its `Add Account` button routed here instead,
    /// and now that button is gone too: a dropdown for choosing among existing identities is not
    /// where a new one gets created. And the signed-out pane that used to offer `Use another
    /// account` is gone too — with nothing signed in the app opens this flow itself rather than
    /// listing the deactivated identities on this Mac. Settings' switcher *card* is the remaining
    /// caller, so this and the four tests below drive `showAccountOnboarding()` directly. They
    /// still pin the routing, which is what a caller added later would depend on; the tests keep
    /// their `addAccount` names because the flow's regressions (#74, #333, #32) are filed under
    /// it.
    @MainActor
    @Test func addAccountOpensTheOnboardingFlowOnItsLandingPane() async throws {
        let state = WorkspaceState(clientFactory: { Self.addAccountRuntime() })
        await state.bootstrap()
        #expect(state.phase == .ready)

        state.showAccountOnboarding()

        #expect(state.phase == .onboarding)
        #expect(state.authenticationMode == .landing)
    }

    /// The welcome pane is the root of the flow, so its way out is a `Cancel` back to the app —
    /// but only where there is an app behind it. A first launch has none, and a control that
    /// returned to a blank window would be offering something it cannot do.
    @MainActor
    @Test func onlyAnOnboardingFlowWithAccountsBehindItOffersAWayOut() async throws {
        let previousActiveAccount = UserDefaults.standard.object(forKey: WorkspaceState.activeAccountKey)
        defer { restoreDefault(previousActiveAccount, forKey: WorkspaceState.activeAccountKey) }

        let empty = WorkspaceState(clientFactory: { FakeMarmotRuntime(accounts: []) })
        await empty.bootstrap()
        #expect(empty.phase == .onboarding)
        #expect(empty.canLeaveAccountOnboarding == false)

        // A Mac holding nothing but deactivated identities is the same dead end. This reads
        // `signedInAccounts`, not `accounts`: counting the signed-out ones drew a `Cancel` whose
        // `.ready` destination had no account to render — the very reason the user is on this
        // pane. The account list stays non-empty throughout, so only the filter can tell them
        // apart.
        let deactivatedOnly = WorkspaceState(
            clientFactory: {
                FakeMarmotRuntime(accounts: [signedOutBackupAccount()])
            })
        await deactivatedOnly.bootstrap()
        #expect(deactivatedOnly.accounts.isEmpty == false)
        #expect(deactivatedOnly.phase == .onboarding)
        #expect(deactivatedOnly.canLeaveAccountOnboarding == false)

        let state = WorkspaceState(clientFactory: { Self.addAccountRuntime() })
        await state.bootstrap()
        // Ready, with an account: in the app, so there is nothing to leave.
        #expect(state.canLeaveAccountOnboarding == false)

        state.showAccountOnboarding()
        #expect(state.canLeaveAccountOnboarding)
    }

    /// Launching with every identity on this Mac deactivated is a login, not a menu.
    ///
    /// It used to bring the runtime online and land in `.ready` with no active account, where
    /// `SignedOutAccountsView` listed the stored identities and one click reactivated one —
    /// a sign-in that asked for no key. The core reactivates a matching signed-out account on
    /// `login`, so the real flow returns that identity's chats; going around it was the only
    /// thing lost.
    @MainActor
    @Test func bootstrapWithOnlyDeactivatedIdentitiesOpensTheLoginSurface() async throws {
        let previousActiveAccount = UserDefaults.standard.object(forKey: WorkspaceState.activeAccountKey)
        defer { restoreDefault(previousActiveAccount, forKey: WorkspaceState.activeAccountKey) }

        let signedOut = signedOutBackupAccount()
        let runtime = FakeMarmotRuntime(accounts: [signedOut])
        UserDefaults.standard.set(signedOut.label, forKey: WorkspaceState.activeAccountKey)
        let state = WorkspaceState(clientFactory: { runtime })

        await state.bootstrap()

        #expect(state.phase == .onboarding)
        #expect(state.authenticationMode == .landing)
        #expect(state.activeAccountId == nil)
        // The identity itself is still on this Mac — it is reachable through Sign In, and
        // Settings' switcher still lists it once something is signed in.
        #expect(state.accounts.map(\.id) == [signedOut.label])
        #expect(state.signedInAccounts.isEmpty)
        // The stale active-account pointer must not survive: it named an account that cannot
        // drive the UI, and a later launch would restore it.
        #expect(UserDefaults.standard.string(forKey: WorkspaceState.activeAccountKey) == nil)
    }

    /// Signing out the last identity lands where a first launch does.
    ///
    /// It used to stay in `.ready` with no active account and draw the chooser, which offered to
    /// reactivate the identity whose sign-out the user had just confirmed in Settings.
    @MainActor
    @Test func signingOutTheLastIdentityOpensTheLoginSurface() async throws {
        let previousActiveAccount = UserDefaults.standard.object(forKey: WorkspaceState.activeAccountKey)
        defer { restoreDefault(previousActiveAccount, forKey: WorkspaceState.activeAccountKey) }

        let primary = desktopAccount()
        let runtime = FakeMarmotRuntime(accounts: [primary])
        UserDefaults.standard.set(primary.label, forKey: WorkspaceState.activeAccountKey)
        let state = WorkspaceState(clientFactory: { runtime })
        await state.bootstrap()
        let account = try #require(state.accounts.first { $0.id == primary.label })

        await state.signOutAccount(account)

        #expect(runtime.signedOutAccountRefs == [primary.label])
        #expect(state.phase == .onboarding)
        #expect(state.authenticationMode == .landing)
        #expect(state.activeAccountId == nil)
        #expect(state.selection == nil)
        // No way back out of the pane: `.ready` has no account to render.
        #expect(state.canLeaveAccountOnboarding == false)
    }

    /// Removing the last *signed-in* identity while a deactivated one remains is the same dead
    /// end as removing the last identity outright — the account list is still non-empty, so the
    /// `accounts.isEmpty` guard this replaced fell through, reselected nothing, and stayed in
    /// `.ready` with no active account.
    @MainActor
    @Test func removingTheLastSignedInIdentityOpensTheLoginSurface() async throws {
        let previousActiveAccount = UserDefaults.standard.object(forKey: WorkspaceState.activeAccountKey)
        defer { restoreDefault(previousActiveAccount, forKey: WorkspaceState.activeAccountKey) }

        let primary = desktopAccount()
        let signedOut = signedOutBackupAccount()
        let runtime = FakeMarmotRuntime(accounts: [primary, signedOut])
        UserDefaults.standard.set(primary.label, forKey: WorkspaceState.activeAccountKey)
        let state = WorkspaceState(clientFactory: { runtime })
        await state.bootstrap()
        let account = try #require(state.accounts.first { $0.id == primary.label })

        await state.removeAccount(account)

        #expect(runtime.removedAccountRefs == [primary.label])
        #expect(state.accounts.map(\.id) == [signedOut.label])
        #expect(state.signedInAccounts.isEmpty)
        #expect(state.phase == .onboarding)
        #expect(state.authenticationMode == .landing)
        #expect(state.activeAccountId == nil)
        #expect(state.canLeaveAccountOnboarding == false)
    }

    /// Cancel returns the user to the page they opened the flow from, which is why
    /// `showAccountOnboarding()` leaves `selection` alone: restoring the phase is the whole of
    /// the way back, and nothing else moved while the panes were up.
    @MainActor
    @Test func cancellingAddAccountReturnsToThePageItWasOpenedFrom() async throws {
        let state = WorkspaceState(clientFactory: { Self.addAccountRuntime() })
        await state.bootstrap()
        state.showSettings(.overview)
        let selectionBeforehand = state.selection

        state.showAccountOnboarding()
        state.leaveAccountOnboarding()

        #expect(state.phase == .ready)
        #expect(state.authenticationMode == .landing)
        #expect(state.selection == selectionBeforehand)
    }

    /// #32 on the exit the sheet's `.onDisappear` used to cover. A key typed into the flow and
    /// then abandoned must not outlive it — cancelling is exactly the case where the user has
    /// decided not to submit what they pasted.
    @MainActor
    @Test func cancellingAddAccountScrubsTheEnteredNsec() async throws {
        let state = WorkspaceState(clientFactory: { Self.addAccountRuntime() })
        await state.bootstrap()

        state.showAccountOnboarding()
        state.showLogin()
        state.loginIdentity = "nsec1faketestkeyfaketestkeyfaketestkeyfaketestkeyfaketest"

        // Back out of the key pane first, the way the panes are actually stacked.
        state.cancelLogin()
        #expect(state.loginIdentity == "")

        // And again for a key that survived as far as the landing pane.
        state.loginIdentity = "nsec1anotherfakekeyanotherfakekeyanotherfakekeyanotherfake"
        state.leaveAccountOnboarding()

        #expect(state.loginIdentity == "")
        #expect(state.phase == .ready)
    }

    /// Entering the flow must not carry a failure in from wherever it was opened, and leaving it
    /// must not carry one back out: `lastError` renders on the landing pane and on every settings
    /// pane, so a stale one would be read as a complaint about the screen it followed the user to.
    @MainActor
    @Test func theAddAccountFlowClearsErrorsOnTheWayInAndOnTheWayOut() async throws {
        let state = WorkspaceState(clientFactory: { Self.addAccountRuntime() })
        await state.bootstrap()

        state.lastError = "Something failed in Settings"
        state.showAccountOnboarding()
        #expect(state.lastError == nil)

        state.lastError = "Couldn't sign in"
        state.leaveAccountOnboarding()
        #expect(state.lastError == nil)
    }

    /// The exit control's two cases are not interchangeable: `wn-ios-prototype` draws the pushed
    /// panes' way back as a nav-bar chevron and the root pane's as `Cancel`, and conflating them
    /// would put a "go back" arrow on a pane with nothing behind it.
    @MainActor
    @Test func theOnboardingExitControlDrawsBackAndCancelDifferently() {
        let back = OnboardingExitControl.back {}
        let cancel = OnboardingExitControl.cancel {}

        #expect(back.symbol == "chevron.left")
        #expect(cancel.symbol == "xmark")
        #expect(back.helpKey != cancel.helpKey)
        #expect(back.accessibilityIdentifier != cancel.accessibilityIdentifier)
    }

    /// One signed-in account on a fake runtime, for the add-account flow's tests.
    private static func addAccountRuntime() -> FakeMarmotRuntime {
        FakeMarmotRuntime(accounts: [
            AccountSummaryFfi(
                label: "Desktop Account",
                accountIdHex: "abcdef1234567890abcdef1234567890abcdef1234567890abcdef1234567890",
                localSigning: true,
                externalSigning: false,
                signedOut: false,
                running: true,
                unlinked: false
            )
        ])
    }

    /// The avatar's selection ring and drop shadow are both drawn outside the frame they are
    /// applied to, so every clipping container has to be told how far they reach. Pinned to the
    /// effects that produce it: a hand-written literal that stopped tracking `selectedScale`
    /// would hand those containers a slack that no longer covers the ring.
    @MainActor
    @Test func avatarChromeOverhangCoversTheSelectionRingAndTheShadow() {
        let size: CGFloat = 32
        // `scaleEffect` grows about the center, so each side moves out by half the added width.
        let ringReach = size * (AvatarChromeModifier.selectedScale - 1) / 2

        #expect(ringReach > 0)
        #expect(
            AvatarChromeModifier.overhang(forAvatarSize: size)
                == ringReach + AvatarChromeModifier.shadowRadius)
        // The shadow's blur is on top of the ring, not inside it.
        #expect(AvatarChromeModifier.overhang(forAvatarSize: size) > ringReach)
        // A bigger avatar's ring reaches further, so the slack it needs has to scale with it.
        #expect(
            AvatarChromeModifier.overhang(forAvatarSize: 64)
                > AvatarChromeModifier.overhang(forAvatarSize: 32))
    }

    @MainActor
    @Test func removeActiveAccountCallsRuntimeAndSwitchesToTheOnlyOneLeft() async throws {
        let primary = AccountSummaryFfi(
            label: "Desktop Account",
            accountIdHex: "abcdef1234567890abcdef1234567890abcdef1234567890abcdef1234567890",
            localSigning: true,
            externalSigning: false,
            signedOut: false,
            running: true,
            unlinked: false
        )
        let secondary = AccountSummaryFfi(
            label: "Backup Account",
            accountIdHex: "1111111111111111111111111111111111111111111111111111111111111111",
            localSigning: true,
            externalSigning: false,
            signedOut: false,
            running: true,
            unlinked: false
        )
        let runtime = FakeMarmotRuntime(accounts: [primary, secondary])
        UserDefaults.standard.set("Desktop Account", forKey: "whitenoise.mac.activeAccountId")
        let state = WorkspaceState(clientFactory: { runtime })

        await state.bootstrap()
        await state.removeActiveAccount()

        #expect(runtime.removedAccountRefs == ["Desktop Account"])
        #expect(state.accounts.map(\.id) == ["Backup Account"])
        // One profile left is no choice: the app continues straight into it instead of showing a
        // chooser with a single row.
        #expect(state.activeAccountId == "Backup Account")
        #expect(state.selection == nil)
    }

    @MainActor
    @Test func removeNonActiveAccountLeavesActiveSessionUntouched() async throws {
        let primary = AccountSummaryFfi(
            label: "Desktop Account",
            accountIdHex: "abcdef1234567890abcdef1234567890abcdef1234567890abcdef1234567890",
            localSigning: true,
            externalSigning: false,
            signedOut: false,
            running: true,
            unlinked: false
        )
        let secondary = AccountSummaryFfi(
            label: "Backup Account",
            accountIdHex: "1111111111111111111111111111111111111111111111111111111111111111",
            localSigning: true,
            externalSigning: false,
            signedOut: false,
            running: true,
            unlinked: false
        )
        let runtime = FakeMarmotRuntime(accounts: [primary, secondary])
        UserDefaults.standard.set("Desktop Account", forKey: "whitenoise.mac.activeAccountId")
        let state = WorkspaceState(clientFactory: { runtime })

        await state.bootstrap()

        RemoteImageLoader.shared.clearCache()
        defer { RemoteImageLoader.shared.clearCache() }
        let cacheKey = "removed-background-account-avatar"
        let imageData = try Self.testPNGData(width: 64, height: 64)
        let decoded = try #require(
            await RemoteImageLoader.shared.image(
                for: imageData,
                cacheKey: cacheKey,
                maxPixelSize: 32
            )
        )
        let cachedBeforeRemoval = try #require(
            await RemoteImageLoader.shared.image(
                for: Data([0x00]),
                cacheKey: cacheKey,
                maxPixelSize: 32
            )
        )
        #expect(cachedBeforeRemoval.nsImage === decoded.nsImage)

        let backupAccount = try #require(state.accounts.first { $0.id == "Backup Account" })
        await state.removeAccount(backupAccount)

        #expect(runtime.removedAccountRefs == ["Backup Account"])
        #expect(state.accounts.map(\.id) == ["Desktop Account"])
        // Removing a background identity must not switch the active account.
        #expect(state.activeAccountId == "Desktop Account")
        #expect(state.chatsByAccount["Backup Account"] == nil)
        #expect(
            await RemoteImageLoader.shared.image(
                for: Data([0x00]),
                cacheKey: cacheKey,
                maxPixelSize: 32
            ) == nil
        )
    }

    @MainActor
    @Test func signOutActiveAccountClearsDecodedImageCache() async throws {
        let primary = AccountSummaryFfi(
            label: "Desktop Account",
            accountIdHex: "abcdef1234567890abcdef1234567890abcdef1234567890abcdef1234567890",
            localSigning: true,
            externalSigning: false,
            signedOut: false,
            running: true,
            unlinked: false
        )
        let secondary = AccountSummaryFfi(
            label: "Backup Account",
            accountIdHex: "1111111111111111111111111111111111111111111111111111111111111111",
            localSigning: true,
            externalSigning: false,
            signedOut: false,
            running: true,
            unlinked: false
        )
        let runtime = FakeMarmotRuntime(accounts: [primary, secondary])
        UserDefaults.standard.set("Desktop Account", forKey: "whitenoise.mac.activeAccountId")
        let state = WorkspaceState(clientFactory: { runtime })

        await state.bootstrap()

        RemoteImageLoader.shared.clearCache()
        defer { RemoteImageLoader.shared.clearCache() }
        let cacheKey = "signed-out-active-account-avatar"
        let imageData = try Self.testPNGData(width: 64, height: 64)
        let decoded = try #require(
            await RemoteImageLoader.shared.image(
                for: imageData,
                cacheKey: cacheKey,
                maxPixelSize: 32
            )
        )
        let cachedBeforeSignOut = try #require(
            await RemoteImageLoader.shared.image(
                for: Data([0x00]),
                cacheKey: cacheKey,
                maxPixelSize: 32
            )
        )
        #expect(cachedBeforeSignOut.nsImage === decoded.nsImage)

        let desktopAccount = try #require(state.accounts.first { $0.id == "Desktop Account" })
        await state.signOutAccount(desktopAccount)

        #expect(runtime.signedOutAccountRefs == ["Desktop Account"])
        #expect(state.accounts.first { $0.id == "Desktop Account" }?.signedOut == true)
        // The only profile left is activated directly; there is nothing to choose between.
        #expect(state.activeAccountId == "Backup Account")
        #expect(
            await RemoteImageLoader.shared.image(
                for: Data([0x00]),
                cacheKey: cacheKey,
                maxPixelSize: 32
            ) == nil
        )
    }

    /// The GIF cache remembers media URLs seen in the account's chats, so removing an account
    /// clears it whichever branch the removal takes; the active account's goes through
    /// `resetActiveAccountUIState()`, which does not clear it.
    @MainActor
    @Test func removingTheActiveAccountClearsTheGIFCache() async throws {
        let previousActiveAccount = UserDefaults.standard.object(forKey: WorkspaceState.activeAccountKey)
        defer { restoreDefault(previousActiveAccount, forKey: WorkspaceState.activeAccountKey) }

        let secondary = AccountSummaryFfi(
            label: "Backup Account",
            accountIdHex: "1111111111111111111111111111111111111111111111111111111111111111",
            localSigning: true,
            externalSigning: false,
            signedOut: false,
            running: true,
            unlinked: false
        )
        let runtime = FakeMarmotRuntime(accounts: [desktopAccount(), secondary])
        UserDefaults.standard.set("Desktop Account", forKey: WorkspaceState.activeAccountKey)
        let state = WorkspaceState(clientFactory: { runtime })
        await state.bootstrap()
        let active = try #require(state.activeAccount)
        let gifURL = try #require(URL(string: "https://media1.giphy.com/media/removed-account/giphy.gif"))
        GiphyPlaybackCache.shared.markUnsupported(gifURL)
        defer { GiphyPlaybackCache.shared.removeAll() }

        await state.removeAccount(active)

        #expect(runtime.removedAccountRefs == ["Desktop Account"])
        #expect(!GiphyPlaybackCache.shared.isUnsupported(gifURL))
    }

    /// Settings → Delete Profile removes the active profile. When exactly one identity survives,
    /// the app continues straight into it — a chooser with one row is no choice — and lands on the
    /// overview, never on the next profile's deletion page.
    @MainActor
    @Test func deletingTheActiveProfileFromItsPageLeavesThePage() async throws {
        let previousActiveAccount = UserDefaults.standard.object(forKey: WorkspaceState.activeAccountKey)
        defer { restoreDefault(previousActiveAccount, forKey: WorkspaceState.activeAccountKey) }

        let secondary = AccountSummaryFfi(
            label: "Backup Account",
            accountIdHex: "1111111111111111111111111111111111111111111111111111111111111111",
            localSigning: true,
            externalSigning: false,
            signedOut: false,
            running: true,
            unlinked: false
        )
        let runtime = FakeMarmotRuntime(accounts: [desktopAccount(), secondary])
        UserDefaults.standard.set("Desktop Account", forKey: WorkspaceState.activeAccountKey)
        let state = WorkspaceState(clientFactory: { runtime })
        await state.bootstrap()
        let active = try #require(state.activeAccount)
        #expect(active.id == "Desktop Account")

        state.showSettingsPage(.deleteProfile)
        await state.removeAccount(active)

        #expect(runtime.removedAccountRefs == ["Desktop Account"])
        #expect(state.phase == .ready)
        #expect(state.activeAccountId == "Backup Account")
        #expect(UserDefaults.standard.string(forKey: WorkspaceState.activeAccountKey) == "Backup Account")
        #expect(state.selection == nil)
        #expect(state.lastError == nil)
    }

    /// With two or more profiles left, deleting the active one asks which to continue with, like
    /// iOS. Picking one activates it and lands on the settings the deletion left, not on a chat.
    @MainActor
    @Test func choosingAProfileAfterDeletionActivatesItOnSettings() async throws {
        let previousActiveAccount = UserDefaults.standard.object(forKey: WorkspaceState.activeAccountKey)
        defer { restoreDefault(previousActiveAccount, forKey: WorkspaceState.activeAccountKey) }

        let secondary = AccountSummaryFfi(
            label: "Backup Account",
            accountIdHex: "1111111111111111111111111111111111111111111111111111111111111111",
            localSigning: true,
            externalSigning: false,
            signedOut: false,
            running: true,
            unlinked: false
        )
        let runtime = FakeMarmotRuntime(accounts: [desktopAccount(), secondary, Self.thirdAccount])
        UserDefaults.standard.set("Desktop Account", forKey: WorkspaceState.activeAccountKey)
        let state = WorkspaceState(clientFactory: { runtime })
        await state.bootstrap()
        let active = try #require(state.activeAccount)

        let router = SettingsWindowCoordinator(workspace: state)
        router.open(at: .deleteProfile)
        await state.removeAccount(active)

        #expect(state.activeAccountId == nil)
        #expect(state.signedInAccounts.map(\.id) == ["Backup Account", "Third Account"])
        #expect(UserDefaults.standard.string(forKey: WorkspaceState.activeAccountKey) == nil)
        #expect(state.selection == nil)
        #expect(router.accountID == nil)
        #expect(router.pendingPage == .overview)
        let next = try #require(state.signedInAccounts.first)

        state.selectAccountFromSettings(next)

        #expect(state.activeAccountId == "Backup Account")
        #expect(router.accountID == "Backup Account")
        #expect(router.page == .overview)
        #expect(router.pendingPage == nil)
        #expect(UserDefaults.standard.string(forKey: WorkspaceState.activeAccountKey) == "Backup Account")
        #expect(state.selection == nil)
    }

    /// Add Profile from the chooser opens onboarding with a way back, and Cancel returns to the
    /// chooser rather than to an account nobody picked.
    @MainActor
    @Test func cancellingAddProfileFromTheChooserReturnsToIt() async throws {
        let previousActiveAccount = UserDefaults.standard.object(forKey: WorkspaceState.activeAccountKey)
        defer { restoreDefault(previousActiveAccount, forKey: WorkspaceState.activeAccountKey) }

        let secondary = AccountSummaryFfi(
            label: "Backup Account",
            accountIdHex: "1111111111111111111111111111111111111111111111111111111111111111",
            localSigning: true,
            externalSigning: false,
            signedOut: false,
            running: true,
            unlinked: false
        )
        let runtime = FakeMarmotRuntime(accounts: [desktopAccount(), secondary, Self.thirdAccount])
        UserDefaults.standard.set("Desktop Account", forKey: WorkspaceState.activeAccountKey)
        let state = WorkspaceState(clientFactory: { runtime })
        await state.bootstrap()
        let active = try #require(state.activeAccount)
        await state.removeAccount(active)

        state.showAccountOnboarding()
        #expect(state.canLeaveAccountOnboarding)
        state.leaveAccountOnboarding()

        #expect(state.phase == .ready)
        #expect(state.activeAccountId == nil)
    }

    /// Signing out of the active profile while two or more others are still signed in asks which
    /// profile to continue with, as deleting it does, instead of moving into the first one listed.
    /// The signed-out identity stays on this Mac but is not offered in the chooser.
    @MainActor
    @Test func signingOutTheActiveProfileAsksForTheNextOne() async throws {
        let previousActiveAccount = UserDefaults.standard.object(forKey: WorkspaceState.activeAccountKey)
        defer { restoreDefault(previousActiveAccount, forKey: WorkspaceState.activeAccountKey) }

        let secondary = AccountSummaryFfi(
            label: "Backup Account",
            accountIdHex: "1111111111111111111111111111111111111111111111111111111111111111",
            localSigning: true,
            externalSigning: false,
            signedOut: false,
            running: true,
            unlinked: false
        )
        let runtime = FakeMarmotRuntime(accounts: [desktopAccount(), secondary, Self.thirdAccount])
        UserDefaults.standard.set("Desktop Account", forKey: WorkspaceState.activeAccountKey)
        let state = WorkspaceState(clientFactory: { runtime })
        await state.bootstrap()
        let active = try #require(state.activeAccount)

        state.showSettingsPage(.overview)
        await state.signOutAccount(active)

        #expect(runtime.signedOutAccountRefs == ["Desktop Account"])
        #expect(state.phase == .ready)
        #expect(state.activeAccountId == nil)
        #expect(state.activeAccount == nil)
        #expect(state.signedInAccounts.map(\.id) == ["Backup Account", "Third Account"])
        #expect(state.accounts.first { $0.id == "Desktop Account" }?.signedOut == true)
        #expect(UserDefaults.standard.string(forKey: WorkspaceState.activeAccountKey) == nil)
        #expect(state.selection == nil)
        #expect(state.lastError == nil)

        let next = try #require(state.signedInAccounts.first)
        state.selectAccountFromSettings(next)

        #expect(state.activeAccountId == "Backup Account")
        #expect(UserDefaults.standard.string(forKey: WorkspaceState.activeAccountKey) == "Backup Account")
        #expect(state.selection == nil)
    }

    /// Signing out of the active profile with exactly one other still signed in continues straight
    /// into it: a chooser offering a single profile is no choice. It stays on the settings page the
    /// sign-out left.
    @MainActor
    @Test func signingOutTheActiveProfileWithOneLeftSwitchesToIt() async throws {
        let previousActiveAccount = UserDefaults.standard.object(forKey: WorkspaceState.activeAccountKey)
        defer { restoreDefault(previousActiveAccount, forKey: WorkspaceState.activeAccountKey) }

        let secondary = AccountSummaryFfi(
            label: "Backup Account",
            accountIdHex: "1111111111111111111111111111111111111111111111111111111111111111",
            localSigning: true,
            externalSigning: false,
            signedOut: false,
            running: true,
            unlinked: false
        )
        let runtime = FakeMarmotRuntime(accounts: [desktopAccount(), secondary])
        UserDefaults.standard.set("Desktop Account", forKey: WorkspaceState.activeAccountKey)
        let state = WorkspaceState(clientFactory: { runtime })
        await state.bootstrap()
        let active = try #require(state.activeAccount)

        state.showSettingsPage(.overview)
        await state.signOutAccount(active)

        #expect(runtime.signedOutAccountRefs == ["Desktop Account"])
        #expect(state.phase == .ready)
        #expect(state.activeAccountId == "Backup Account")
        #expect(state.activeAccount?.id == "Backup Account")
        #expect(state.accounts.first { $0.id == "Desktop Account" }?.signedOut == true)
        #expect(UserDefaults.standard.string(forKey: WorkspaceState.activeAccountKey) == "Backup Account")
        #expect(state.selection == nil)
        #expect(state.lastError == nil)
    }

    /// "Exactly one left" counts signed-in profiles, not every identity on this Mac. A signed-out
    /// one is not offered anywhere, so with one signed-in and one signed-out profile surviving,
    /// removing or signing out of the active profile still goes straight into the signed-in one.
    @MainActor
    @Test(arguments: [true, false])
    func aSignedOutSurvivorDoesNotTurnTheOnlyProfileLeftIntoAChoice(removes: Bool) async throws {
        let previousActiveAccount = UserDefaults.standard.object(forKey: WorkspaceState.activeAccountKey)
        defer { restoreDefault(previousActiveAccount, forKey: WorkspaceState.activeAccountKey) }

        let secondary = AccountSummaryFfi(
            label: "Backup Account",
            accountIdHex: "1111111111111111111111111111111111111111111111111111111111111111",
            localSigning: true,
            externalSigning: false,
            signedOut: false,
            running: true,
            unlinked: false
        )
        var signedOutThird = Self.thirdAccount
        signedOutThird.signedOut = true
        signedOutThird.running = false
        let runtime = FakeMarmotRuntime(accounts: [desktopAccount(), secondary, signedOutThird])
        UserDefaults.standard.set("Desktop Account", forKey: WorkspaceState.activeAccountKey)
        let state = WorkspaceState(clientFactory: { runtime })
        await state.bootstrap()
        let active = try #require(state.activeAccount)
        try #require(active.id == "Desktop Account")

        state.showSettingsPage(.overview)
        if removes {
            await state.removeAccount(active)
            #expect(runtime.removedAccountRefs == ["Desktop Account"])
        } else {
            await state.signOutAccount(active)
            #expect(runtime.signedOutAccountRefs == ["Desktop Account"])
        }

        #expect(state.phase == .ready)
        #expect(state.signedInAccounts.map(\.id) == ["Backup Account"])
        #expect(state.accounts.contains { $0.id == "Third Account" && $0.signedOut })
        #expect(state.activeAccountId == "Backup Account")
        #expect(UserDefaults.standard.string(forKey: WorkspaceState.activeAccountKey) == "Backup Account")
        #expect(state.selection == nil)
        #expect(state.lastError == nil)
    }

    @MainActor
    @Test func failedActiveAccountMutationsRestartChatAndTimelineListeners() async throws {
        let account = desktopAccount()
        let runtime = FakeMarmotRuntime(accounts: [account])
        runtime.installGroup(messageGroup())
        let state = WorkspaceState(clientFactory: { runtime })
        await state.bootstrap()

        let activeAccount = try #require(state.activeAccount)
        let chat = try #require(state.activeChats.first { $0.id == "group" })
        state.selectChat(chat)
        #expect(await waitFor { runtime.timelineSubscriptionCount == 1 })

        runtime.signOutError = FakeMarmotRuntimeError.unused
        var chatListBaseline = runtime.chatListSubscriptionCount
        var timelineBaseline = runtime.timelineSubscriptionCount
        await state.signOutAccount(activeAccount)
        #expect(
            await waitFor {
                runtime.chatListSubscriptionCount >= chatListBaseline + 1
                    && runtime.timelineSubscriptionCount >= timelineBaseline + 1
            })
        #expect(state.activeAccountId == account.label)
        #expect(state.selection == .chat("group"))

        runtime.signOutError = nil
        runtime.removeAccountError = FakeMarmotRuntimeError.unused
        let settings = SettingsWindowCoordinator(workspace: state)
        chatListBaseline = runtime.chatListSubscriptionCount
        timelineBaseline = runtime.timelineSubscriptionCount
        await state.removeAccount(activeAccount)
        #expect(
            await waitFor {
                runtime.chatListSubscriptionCount >= chatListBaseline + 1
                    && runtime.timelineSubscriptionCount >= timelineBaseline + 1
            })
        #expect(state.activeAccountId == account.label)
        #expect(state.selection == .chat("group"))
        #expect(settings.lastError == "Unused fake runtime error.")
    }

    @MainActor
    @Test func signOutLastActiveAccountStopsInProgressVoiceRecording() async throws {
        // #386: the account-rail sign-out path can send the last signed-in account
        // straight to onboarding, removing the composer that owns the Stop control.
        // It must still run active-conversation teardown so the mic is not left hot
        // and the plaintext scratch recording does not survive sign-out.
        let previousActiveAccount = UserDefaults.standard.object(forKey: WorkspaceState.activeAccountKey)
        defer { restoreDefault(previousActiveAccount, forKey: WorkspaceState.activeAccountKey) }

        let primary = desktopAccount()
        let runtime = FakeMarmotRuntime(accounts: [primary])
        UserDefaults.standard.set(primary.label, forKey: WorkspaceState.activeAccountKey)
        let state = WorkspaceState(clientFactory: { runtime })

        await state.bootstrap()
        let url = try armInProgressVoiceRecording(on: state)
        let desktopAccount = try #require(state.accounts.first { $0.id == primary.label })

        await state.signOutAccount(desktopAccount)

        #expect(runtime.signedOutAccountRefs == [primary.label])
        #expect(state.phase == .onboarding)
        #expect(state.activeAccountId == nil)
        #expect(!state.isRecordingVoiceMessage)
        #expect(state.voiceRecorder == nil)
        #expect(state.voiceRecordingURL == nil)
        #expect(state.voiceRecordingMeterTask == nil)
        #expect(state.voiceRecordingSamples.isEmpty)
        #expect(state.voiceRecordingDurationSeconds == 0)
        #expect(!FileManager.default.fileExists(atPath: url.path))
    }

    @MainActor
    @Test func removingBackgroundAccountSelectedMidFlightRecoversActiveAccount() async throws {
        // Regression for the account-switch/remove race: if the user selects the
        // background account that is currently being removed while removal is in flight,
        // `activeAccountId` transiently points at the soon-to-be-removed id. The pre-await
        // `wasActive` snapshot is false, so naive code would skip recovery and leave
        // `activeAccountId`/UserDefaults dangling at a deleted account. Removal must
        // recompute against post-await state and reselect a surviving account.
        let primary = AccountSummaryFfi(
            label: "Desktop Account",
            accountIdHex: "abcdef1234567890abcdef1234567890abcdef1234567890abcdef1234567890",
            localSigning: true,
            externalSigning: false,
            signedOut: false,
            running: true,
            unlinked: false
        )
        let secondary = AccountSummaryFfi(
            label: "Backup Account",
            accountIdHex: "1111111111111111111111111111111111111111111111111111111111111111",
            localSigning: true,
            externalSigning: false,
            signedOut: false,
            running: true,
            unlinked: false
        )
        let runtime = FakeMarmotRuntime(accounts: [primary, secondary])
        UserDefaults.standard.set("Desktop Account", forKey: "whitenoise.mac.activeAccountId")
        let state = WorkspaceState(clientFactory: { runtime })

        await state.bootstrap()
        let backupAccount = try #require(state.accounts.first { $0.id == "Backup Account" })

        // Simulate the racing UI selection of the account being removed, mid-await.
        runtime.onRemoveAccountMidFlight = { _ in
            await MainActor.run {
                state.selectAccountFromSettings(backupAccount)
            }
        }

        await state.removeAccount(backupAccount)

        #expect(runtime.removedAccountRefs == ["Backup Account"])
        #expect(state.accounts.map(\.id) == ["Desktop Account"])
        // The active account must never point at the removed identity; recovery must
        // reselect the surviving account.
        #expect(state.activeAccountId == "Desktop Account")
        #expect(UserDefaults.standard.string(forKey: "whitenoise.mac.activeAccountId") == "Desktop Account")
        #expect(state.chatsByAccount["Backup Account"] == nil)
    }

    @MainActor
    @Test func signingOutActiveAccountSelectedMidFlightKeepsRacedSelection() async throws {
        // Regression for the sign-out/account-switch race (whitenoise-mac#329): if the user
        // selects another account while the active account's sign-out is in flight,
        // `activeAccountId` now points at the newly-selected account. The pre-await
        // `wasActive` snapshot is true, so naive code would still reset the active-account UI
        // state (tearing down the just-loaded session) and reselect
        // `accounts.first(where: { !$0.signedOut })`, discarding the user's explicit choice.
        // Sign-out must recompute against post-await state and leave a valid raced selection
        // untouched.
        let primary = AccountSummaryFfi(
            label: "Desktop Account",
            accountIdHex: "abcdef1234567890abcdef1234567890abcdef1234567890abcdef1234567890",
            localSigning: true,
            externalSigning: false,
            signedOut: false,
            running: true,
            unlinked: false
        )
        // Ordered before "Backup Account" so the old `accounts.first(where:)` recovery would
        // pick this account rather than the one the user raced to.
        let other = AccountSummaryFfi(
            label: "Other Account",
            accountIdHex: "2222222222222222222222222222222222222222222222222222222222222222",
            localSigning: true,
            externalSigning: false,
            signedOut: false,
            running: true,
            unlinked: false
        )
        let backup = AccountSummaryFfi(
            label: "Backup Account",
            accountIdHex: "1111111111111111111111111111111111111111111111111111111111111111",
            localSigning: true,
            externalSigning: false,
            signedOut: false,
            running: true,
            unlinked: false
        )
        let runtime = FakeMarmotRuntime(accounts: [primary, other, backup])
        UserDefaults.standard.set("Desktop Account", forKey: "whitenoise.mac.activeAccountId")
        let state = WorkspaceState(clientFactory: { runtime })

        await state.bootstrap()
        let backupAccount = try #require(state.accounts.first { $0.id == "Backup Account" })

        // Simulate the racing UI selection of another account, mid-await.
        runtime.onSignOutAccountMidFlight = { _ in
            await MainActor.run {
                state.selectAccountFromSettings(backupAccount)
            }
        }

        let desktopAccount = try #require(state.accounts.first { $0.id == "Desktop Account" })
        await state.signOutAccount(desktopAccount)

        #expect(runtime.signedOutAccountRefs == ["Desktop Account"])
        #expect(state.accounts.first { $0.id == "Desktop Account" }?.signedOut == true)
        // The user's explicit mid-flight selection must survive: sign-out must not reselect
        // the first signed-in account ("Other Account") over the raced-to "Backup Account".
        #expect(state.activeAccountId == "Backup Account")
        #expect(UserDefaults.standard.string(forKey: "whitenoise.mac.activeAccountId") == "Backup Account")
    }

    @MainActor
    @Test func signingInAccountSelectedMidFlightKeepsRacedSelection() async throws {
        // Regression for the sign-in/account-switch race (whitenoise-mac#393): if the user
        // selects another account while a signed-out account's sign-in is in flight,
        // `activeAccountId` now points at the newly-selected account. Naive code would still
        // unconditionally `switchActiveAccount` to the just-signed-in account, tearing down the
        // raced-to session. Sign-in must recompute against post-await state and leave a valid
        // raced selection untouched.
        let primary = AccountSummaryFfi(
            label: "Desktop Account",
            accountIdHex: "abcdef1234567890abcdef1234567890abcdef1234567890abcdef1234567890",
            localSigning: true,
            externalSigning: false,
            signedOut: false,
            running: true,
            unlinked: false
        )
        // Naive code would unconditionally activate the just-signed-in "Backup Account",
        // discarding the user's explicit mid-flight selection of "Other Account".
        let other = AccountSummaryFfi(
            label: "Other Account",
            accountIdHex: "2222222222222222222222222222222222222222222222222222222222222222",
            localSigning: true,
            externalSigning: false,
            signedOut: false,
            running: true,
            unlinked: false
        )
        let signedOut = AccountSummaryFfi(
            label: "Backup Account",
            accountIdHex: "1111111111111111111111111111111111111111111111111111111111111111",
            localSigning: true,
            externalSigning: false,
            signedOut: true,
            running: false,
            unlinked: false
        )
        let runtime = FakeMarmotRuntime(accounts: [primary, other, signedOut])
        UserDefaults.standard.set("Desktop Account", forKey: "whitenoise.mac.activeAccountId")
        let state = WorkspaceState(clientFactory: { runtime })

        await state.bootstrap()
        let signedOutAccount = try #require(state.accounts.first { $0.id == "Backup Account" })
        let otherAccount = try #require(state.accounts.first { $0.id == "Other Account" })

        // Simulate the racing UI selection from the account rail, mid-await.
        runtime.onSignInAccountMidFlight = { _ in
            await MainActor.run {
                state.selectAccount(otherAccount)
            }
        }

        await state.signInAccount(signedOutAccount)

        #expect(runtime.signInAccountCallCount == 1)
        #expect(state.accounts.first { $0.id == "Backup Account" }?.signedOut == false)
        // The user's explicit mid-flight selection must survive: sign-in must not activate
        // the just-signed-in "Backup Account" over the raced-to "Other Account".
        #expect(state.activeAccountId == "Other Account")
        #expect(UserDefaults.standard.string(forKey: "whitenoise.mac.activeAccountId") == "Other Account")
    }

    @MainActor
    @Test func signedInAccountsOmitsDeactivatedIdentitiesFromTheRail() async throws {
        // What the account rail draws — and, until the Settings switcher popover was deleted,
        // that list too. A signed-out identity used to sit in both, dimmed to 0.4 behind a pause
        // glyph, and tapping it signed the identity back in. Neither control can be *switched*
        // to a deactivated identity (`selectAccount` and `selectAccountFromSettings` both refuse
        // one), so those rows were a sign-in button wearing a destination's clothes.
        //
        // `accounts` must keep every identity on this Mac regardless. No surface lists the
        // deactivated ones any more — the pane that used to stand in for the app when nothing was
        // signed in is gone too, and getting back into one is Sign In with its key — but the app
        // still has to know they are there: whether this filter is empty is what decides between
        // the app and the login surface.
        let primary = AccountSummaryFfi(
            label: "Desktop Account",
            accountIdHex: "abcdef1234567890abcdef1234567890abcdef1234567890abcdef1234567890",
            localSigning: true,
            externalSigning: false,
            signedOut: false,
            running: true,
            unlinked: false
        )
        let signedOut = AccountSummaryFfi(
            label: "Backup Account",
            accountIdHex: "1111111111111111111111111111111111111111111111111111111111111111",
            localSigning: true,
            externalSigning: false,
            signedOut: true,
            running: false,
            unlinked: false
        )
        let runtime = FakeMarmotRuntime(accounts: [primary, signedOut])
        UserDefaults.standard.set("Desktop Account", forKey: "whitenoise.mac.activeAccountId")
        let state = WorkspaceState(clientFactory: { runtime })

        await state.bootstrap()

        #expect(state.accounts.map(\.id) == ["Desktop Account", "Backup Account"])
        #expect(state.signedInAccounts.map(\.id) == ["Desktop Account"])
        // And with the deactivated identity out of the list, there is nothing to switch to: the
        // management row offers `Add Account` rather than a switcher holding one row.
        #expect(!state.hasOtherSignedInAccount)

        // Signing it back in puts it back in both lists — the filter is derived from the account
        // list, not a separate copy that could fall out of step with it.
        let backup = try #require(state.accounts.first { $0.id == "Backup Account" })
        await state.signInAccount(backup)

        #expect(state.signedInAccounts.map(\.id) == ["Desktop Account", "Backup Account"])
        #expect(state.hasOtherSignedInAccount)
    }

    /// Signing a background identity out drops it from `signedInAccounts` — so from the rail —
    /// instead of turning its row into a dimmed `Signed out` entry, and leaves the active
    /// session alone.
    @MainActor
    @Test func signingOutABackgroundAccountRemovesItFromTheRail() async throws {
        let primary = AccountSummaryFfi(
            label: "Desktop Account",
            accountIdHex: "abcdef1234567890abcdef1234567890abcdef1234567890abcdef1234567890",
            localSigning: true,
            externalSigning: false,
            signedOut: false,
            running: true,
            unlinked: false
        )
        let other = AccountSummaryFfi(
            label: "Other Account",
            accountIdHex: "2222222222222222222222222222222222222222222222222222222222222222",
            localSigning: true,
            externalSigning: false,
            signedOut: false,
            running: true,
            unlinked: false
        )
        let runtime = FakeMarmotRuntime(accounts: [primary, other])
        UserDefaults.standard.set("Desktop Account", forKey: "whitenoise.mac.activeAccountId")
        let state = WorkspaceState(clientFactory: { runtime })

        await state.bootstrap()
        #expect(state.hasOtherSignedInAccount)
        let background = try #require(state.accounts.first { $0.id == "Other Account" })

        await state.signOutAccount(background)

        #expect(state.activeAccountId == "Desktop Account")
        #expect(state.signedInAccounts.map(\.id) == ["Desktop Account"])
        #expect(!state.hasOtherSignedInAccount)
        // Still stored, so signing in with its key reactivates this identity rather than
        // creating a second one beside it.
        #expect(state.accounts.first { $0.id == "Other Account" }?.signedOut == true)
    }

    @MainActor
    @Test func removingAccountBlocksSignOutMidFlight() async throws {
        // Regression for whitenoise-mac#531: remove and sign-out must be mutually exclusive.
        let primary = AccountSummaryFfi(
            label: "Desktop Account",
            accountIdHex: "abcdef1234567890abcdef1234567890abcdef1234567890abcdef1234567890",
            localSigning: true,
            externalSigning: false,
            signedOut: false,
            running: true,
            unlinked: false
        )
        let secondary = AccountSummaryFfi(
            label: "Backup Account",
            accountIdHex: "1111111111111111111111111111111111111111111111111111111111111111",
            localSigning: true,
            externalSigning: false,
            signedOut: false,
            running: true,
            unlinked: false
        )
        let runtime = FakeMarmotRuntime(accounts: [primary, secondary])
        UserDefaults.standard.set("Desktop Account", forKey: "whitenoise.mac.activeAccountId")
        let state = WorkspaceState(clientFactory: { runtime })

        await state.bootstrap()
        let backupAccount = try #require(state.accounts.first { $0.id == "Backup Account" })
        let desktopAccount = try #require(state.accounts.first { $0.id == "Desktop Account" })

        runtime.onRemoveAccountMidFlight = { _ in
            await state.signOutAccount(desktopAccount)
        }

        await state.removeAccount(backupAccount)

        #expect(runtime.removedAccountRefs == ["Backup Account"])
        #expect(runtime.signOutCallCount == 0)
        #expect(runtime.signedOutAccountRefs.isEmpty)
    }

    @MainActor
    @Test func removingAccountBlocksSignInMidFlight() async throws {
        // Regression for whitenoise-mac#531: remove and sign-in must be mutually exclusive.
        let primary = AccountSummaryFfi(
            label: "Desktop Account",
            accountIdHex: "abcdef1234567890abcdef1234567890abcdef1234567890abcdef1234567890",
            localSigning: true,
            externalSigning: false,
            signedOut: false,
            running: true,
            unlinked: false
        )
        let other = AccountSummaryFfi(
            label: "Other Account",
            accountIdHex: "2222222222222222222222222222222222222222222222222222222222222222",
            localSigning: true,
            externalSigning: false,
            signedOut: false,
            running: true,
            unlinked: false
        )
        let signedOut = AccountSummaryFfi(
            label: "Backup Account",
            accountIdHex: "1111111111111111111111111111111111111111111111111111111111111111",
            localSigning: true,
            externalSigning: false,
            signedOut: true,
            running: false,
            unlinked: false
        )
        let runtime = FakeMarmotRuntime(accounts: [primary, other, signedOut])
        UserDefaults.standard.set("Desktop Account", forKey: "whitenoise.mac.activeAccountId")
        let state = WorkspaceState(clientFactory: { runtime })

        await state.bootstrap()
        let otherAccount = try #require(state.accounts.first { $0.id == "Other Account" })
        let signedOutAccount = try #require(state.accounts.first { $0.id == "Backup Account" })

        runtime.onRemoveAccountMidFlight = { _ in
            await state.signInAccount(signedOutAccount)
        }

        await state.removeAccount(otherAccount)

        #expect(runtime.removedAccountRefs == ["Other Account"])
        #expect(runtime.signInAccountCallCount == 0)
        #expect(state.accounts.first { $0.id == "Backup Account" }?.signedOut == true)
    }

    @MainActor
    @Test func signingOutAccountBlocksRemoveMidFlight() async throws {
        // Regression for whitenoise-mac#531: sign-out and remove must be mutually exclusive.
        let primary = AccountSummaryFfi(
            label: "Desktop Account",
            accountIdHex: "abcdef1234567890abcdef1234567890abcdef1234567890abcdef1234567890",
            localSigning: true,
            externalSigning: false,
            signedOut: false,
            running: true,
            unlinked: false
        )
        let secondary = AccountSummaryFfi(
            label: "Backup Account",
            accountIdHex: "1111111111111111111111111111111111111111111111111111111111111111",
            localSigning: true,
            externalSigning: false,
            signedOut: false,
            running: true,
            unlinked: false
        )
        let runtime = FakeMarmotRuntime(accounts: [primary, secondary])
        UserDefaults.standard.set("Desktop Account", forKey: "whitenoise.mac.activeAccountId")
        let state = WorkspaceState(clientFactory: { runtime })

        await state.bootstrap()
        let backupAccount = try #require(state.accounts.first { $0.id == "Backup Account" })
        let desktopAccount = try #require(state.accounts.first { $0.id == "Desktop Account" })

        runtime.onSignOutAccountMidFlight = { _ in
            await state.removeAccount(backupAccount)
        }

        await state.signOutAccount(desktopAccount)

        #expect(runtime.signedOutAccountRefs == ["Desktop Account"])
        #expect(runtime.removedAccountRefs.isEmpty)
        #expect(state.accounts.map(\.id) == ["Desktop Account", "Backup Account"])
    }

    @MainActor
    @Test func signingInAccountBlocksRemoveMidFlight() async throws {
        // Regression for whitenoise-mac#531: sign-in and remove must be mutually exclusive.
        let primary = AccountSummaryFfi(
            label: "Desktop Account",
            accountIdHex: "abcdef1234567890abcdef1234567890abcdef1234567890abcdef1234567890",
            localSigning: true,
            externalSigning: false,
            signedOut: false,
            running: true,
            unlinked: false
        )
        let signedOut = AccountSummaryFfi(
            label: "Backup Account",
            accountIdHex: "1111111111111111111111111111111111111111111111111111111111111111",
            localSigning: true,
            externalSigning: false,
            signedOut: true,
            running: false,
            unlinked: false
        )
        let runtime = FakeMarmotRuntime(accounts: [primary, signedOut])
        UserDefaults.standard.set("Desktop Account", forKey: "whitenoise.mac.activeAccountId")
        let state = WorkspaceState(clientFactory: { runtime })

        await state.bootstrap()
        let signedOutAccount = try #require(state.accounts.first { $0.id == "Backup Account" })
        let desktopAccount = try #require(state.accounts.first { $0.id == "Desktop Account" })

        runtime.onSignInAccountMidFlight = { _ in
            await state.removeAccount(desktopAccount)
        }

        await state.signInAccount(signedOutAccount)

        #expect(runtime.signInAccountCallCount == 1)
        #expect(runtime.removedAccountRefs.isEmpty)
        #expect(state.accounts.map(\.id) == ["Desktop Account", "Backup Account"])
        #expect(state.accounts.first { $0.id == "Backup Account" }?.signedOut == false)
    }

    @MainActor
    @Test func deletingAllDataBlocksAccountMutationsMidFlight() async throws {
        // Regression for whitenoise-mac#590: a full wipe and every account mutation must
        // share one mutual-exclusion guard.
        let primary = AccountSummaryFfi(
            label: "Desktop Account",
            accountIdHex: "abcdef1234567890abcdef1234567890abcdef1234567890abcdef1234567890",
            localSigning: true,
            externalSigning: false,
            signedOut: false,
            running: true,
            unlinked: false
        )
        let secondary = AccountSummaryFfi(
            label: "Backup Account",
            accountIdHex: "1111111111111111111111111111111111111111111111111111111111111111",
            localSigning: true,
            externalSigning: false,
            signedOut: false,
            running: true,
            unlinked: false
        )
        let signedOut = AccountSummaryFfi(
            label: "Signed Out Account",
            accountIdHex: "2222222222222222222222222222222222222222222222222222222222222222",
            localSigning: true,
            externalSigning: false,
            signedOut: true,
            running: false,
            unlinked: false
        )
        let runtime = FakeMarmotRuntime(accounts: [primary, secondary, signedOut])
        UserDefaults.standard.set("Desktop Account", forKey: "whitenoise.mac.activeAccountId")
        let state = WorkspaceState(clientFactory: { runtime })

        await state.bootstrap()
        let desktopAccount = try #require(state.accounts.first { $0.id == "Desktop Account" })
        let backupAccount = try #require(state.accounts.first { $0.id == "Backup Account" })
        let signedOutAccount = try #require(state.accounts.first { $0.id == "Signed Out Account" })

        runtime.onDeleteAllLocalDataMidFlight = {
            await state.removeAccount(backupAccount)
            await state.signOutAccount(desktopAccount)
            await state.signInAccount(signedOutAccount)
        }

        await state.deleteAllData()

        #expect(runtime.didDeleteAllLocalData)
        #expect(runtime.removedAccountRefs.isEmpty)
        #expect(runtime.signOutCallCount == 0)
        #expect(runtime.signInAccountCallCount == 0)
        #expect(state.phase == .onboarding)
    }

    @MainActor
    @Test func signingOutAccountBlocksDeleteAllDataMidFlight() async throws {
        // Regression for whitenoise-mac#590: mutual exclusion must also prevent a wipe
        // from starting after an account mutation has entered its first await.
        let primary = AccountSummaryFfi(
            label: "Desktop Account",
            accountIdHex: "abcdef1234567890abcdef1234567890abcdef1234567890abcdef1234567890",
            localSigning: true,
            externalSigning: false,
            signedOut: false,
            running: true,
            unlinked: false
        )
        let secondary = AccountSummaryFfi(
            label: "Backup Account",
            accountIdHex: "1111111111111111111111111111111111111111111111111111111111111111",
            localSigning: true,
            externalSigning: false,
            signedOut: false,
            running: true,
            unlinked: false
        )
        let runtime = FakeMarmotRuntime(accounts: [primary, secondary])
        UserDefaults.standard.set("Desktop Account", forKey: "whitenoise.mac.activeAccountId")
        let state = WorkspaceState(clientFactory: { runtime })

        await state.bootstrap()
        let desktopAccount = try #require(state.accounts.first { $0.id == "Desktop Account" })

        runtime.onSignOutAccountMidFlight = { _ in
            await state.deleteAllData()
        }

        await state.signOutAccount(desktopAccount)

        #expect(runtime.signOutCallCount == 1)
        #expect(!runtime.didDeleteAllLocalData)
        #expect(state.accounts.first { $0.id == "Desktop Account" }?.signedOut == true)
        #expect(state.phase == .ready)
    }

    @MainActor
    @Test func deleteAllDataResetsToNewInstallState() async throws {
        let primary = AccountSummaryFfi(
            label: "Desktop Account",
            accountIdHex: "abcdef1234567890abcdef1234567890abcdef1234567890abcdef1234567890",
            localSigning: true,
            externalSigning: false,
            signedOut: false,
            running: true,
            unlinked: false
        )
        let runtime = FakeMarmotRuntime(accounts: [primary])
        UserDefaults.standard.set("Desktop Account", forKey: "whitenoise.mac.activeAccountId")
        let state = WorkspaceState(clientFactory: { runtime })

        await state.bootstrap()
        state.showSettings(.privacySecurity)
        await state.deleteAllData()

        #expect(runtime.didDeleteAllLocalData)
        let accounts = try runtime.listAccounts()
        #expect(accounts.isEmpty)
        #expect(state.phase == .onboarding)
        #expect(state.accounts.isEmpty)
        #expect(state.activeAccountId == nil)
        #expect(state.selection == nil)
        #expect(!state.showsMessengerChrome)
        #expect(UserDefaults.standard.string(forKey: "whitenoise.mac.activeAccountId") == nil)
    }

    @MainActor
    @Test func launchHandsLegacyHostPinsToMarmotKitOnce() async throws {
        let primary = desktopAccount()
        let secondary = AccountSummaryFfi(
            label: "Backup Account",
            accountIdHex: String(repeating: "1", count: 64),
            localSigning: true,
            externalSigning: false,
            signedOut: false,
            running: true,
            unlinked: false
        )
        let runtime = FakeMarmotRuntime(accounts: [primary, secondary])
        runtime.installGroups([messageGroup()])
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("whitenoise-pinned-migration-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = PinnedChatFileStore(directoryURL: directory)
        try store.write(["group"], forAccountId: primary.label)
        try store.write(["other-group"], forAccountId: secondary.label)

        let previousActiveAccount = UserDefaults.standard.object(forKey: "whitenoise.mac.activeAccountId")
        defer { restoreDefault(previousActiveAccount, forKey: "whitenoise.mac.activeAccountId") }
        UserDefaults.standard.set(primary.label, forKey: "whitenoise.mac.activeAccountId")

        let state = WorkspaceState(pinnedChatStore: store, clientFactory: { runtime })
        await state.bootstrap()

        let accountRefs = Dictionary(uniqueKeysWithValues: state.accounts.map { ($0.id, $0.accountRef) })
        let migrated = runtime.setChatPinnedCalls.map { "\($0.accountRef)/\($0.groupIdHex)/\($0.pinned)" }
        #expect(
            Set(migrated) == [
                "\(try #require(accountRefs[primary.label]))/group/true",
                "\(try #require(accountRefs[secondary.label]))/other-group/true",
            ]
        )
        #expect(try store.loadAll().isEmpty)
        // The first snapshot after launch already carries the migrated pin.
        #expect(state.isChatPinned(accountId: primary.label, groupIdHex: "group"))
        #expect(state.activeChats.first?.id == "group")

        let callsAfterLaunch = runtime.setChatPinnedCalls.count
        let relaunched = WorkspaceState(pinnedChatStore: store, clientFactory: { runtime })
        await relaunched.bootstrap()
        #expect(runtime.setChatPinnedCalls.count == callsAfterLaunch)

        await relaunched.deleteAllData()
        #expect(relaunched.pinnedChatIdsByAccount.isEmpty)
    }

    @MainActor
    @Test func contactNicknamesAreOwnerScopedAndSurviveSignOutButNotRemovalOrLocalWipe() async throws {
        let primary = desktopAccount()
        let secondary = AccountSummaryFfi(
            label: "Backup Account",
            accountIdHex: String(repeating: "1", count: 64),
            localSigning: true,
            externalSigning: false,
            signedOut: false,
            running: true,
            unlinked: false
        )
        let contact = String(repeating: "2", count: 64)
        let runtime = FakeMarmotRuntime(accounts: [primary, secondary])
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("whitenoise-nickname-cleanup-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = ContactNicknameFileStore(directoryURL: directory)
        try store.write([contact: "Mum"], forOwnerAccountIdHex: primary.accountIdHex)
        try store.write([contact: "Landlord"], forOwnerAccountIdHex: secondary.accountIdHex)

        let previousActiveAccount = UserDefaults.standard.object(forKey: "whitenoise.mac.activeAccountId")
        defer { restoreDefault(previousActiveAccount, forKey: "whitenoise.mac.activeAccountId") }
        UserDefaults.standard.set(primary.label, forKey: "whitenoise.mac.activeAccountId")

        let state = WorkspaceState(contactNicknameStore: store, clientFactory: { runtime })
        await state.bootstrap()

        #expect(state.contactNickname(forContactAccountIdHex: contact) == "Mum")
        #expect(
            state.contactNicknames(forOwnerAccountIdHex: secondary.accountIdHex)
                .nickname(forContactAccountIdHex: contact) == "Landlord"
        )

        let backupAccount = try #require(state.accounts.first { $0.id == secondary.label })
        await state.signOutAccount(backupAccount)
        #expect(try store.loadAll().count == 2)

        let signedOutBackup = try #require(state.accounts.first { $0.id == secondary.label })
        await state.removeAccount(signedOutBackup)
        #expect(try store.loadAll() == [primary.accountIdHex: [contact: "Mum"]])
        #expect(state.contactNickname(forContactAccountIdHex: contact) == "Mum")
        #expect(
            state.contactNicknames(forOwnerAccountIdHex: secondary.accountIdHex)
                .nickname(forContactAccountIdHex: contact) == nil
        )

        await state.deleteAllData()

        #expect(try store.loadAll().isEmpty)
        #expect(state.contactNicknamesByOwner.isEmpty)
    }

    @MainActor
    @Test func failedDeleteAllDataRestartsReadySessionListenersAndReloadsSelectedChat() async throws {
        let previousActiveAccount = UserDefaults.standard.object(forKey: "whitenoise.mac.activeAccountId")
        defer { restoreDefault(previousActiveAccount, forKey: "whitenoise.mac.activeAccountId") }
        UserDefaults.standard.set("Desktop Account", forKey: "whitenoise.mac.activeAccountId")

        let account = AccountSummaryFfi(
            label: "Desktop Account",
            accountIdHex: "abcdef1234567890abcdef1234567890abcdef1234567890abcdef1234567890",
            localSigning: true,
            externalSigning: false,
            signedOut: false,
            running: true,
            unlinked: false
        )
        let runtime = FakeMarmotRuntime(accounts: [account])
        runtime.installGroup(messageGroup())
        let state = WorkspaceState(clientFactory: { runtime })

        await state.bootstrap()
        let didStartNotifications = await waitFor {
            runtime.notificationSubscriptionCount == 1
        }
        #expect(didStartNotifications)
        let chat = try #require(state.activeChats.first { $0.id == "group" })
        state.selectChat(chat)
        let didStartTimeline = await waitFor {
            runtime.timelineSubscriptionCount == 1
        }
        #expect(didStartTimeline)

        let notificationSubscriptionBaseline = runtime.notificationSubscriptionCount
        let chatListSubscriptionBaseline = runtime.chatListSubscriptionCount
        let timelineSubscriptionBaseline = runtime.timelineSubscriptionCount
        let settings = SettingsWindowCoordinator(workspace: state)
        runtime.deleteAllLocalDataError = FakeMarmotRuntimeError.unused

        await state.deleteAllData()
        let didRestartNotifications = await waitFor {
            runtime.notificationSubscriptionCount >= notificationSubscriptionBaseline + 1
        }

        #expect(didRestartNotifications)
        #expect(runtime.didDeleteAllLocalData)
        #expect(state.phase == .ready)
        #expect(state.selection == .chat("group"))
        #expect(state.activeChats.contains { $0.id == "group" })
        #expect(runtime.chatListSubscriptionCount >= chatListSubscriptionBaseline + 1)
        #expect(runtime.timelineSubscriptionCount >= timelineSubscriptionBaseline + 1)
        #expect(settings.lastError == "Unused fake runtime error.")
    }

    @MainActor
    @Test func runtimeInvalidatingDeleteFailureTransitionsToFreshOnboardingClient() async throws {
        let account = desktopAccount()
        let invalidatedRuntime = FakeMarmotRuntime(accounts: [account])
        invalidatedRuntime.installGroup(messageGroup())
        let freshRuntime = FakeMarmotRuntime(accounts: [])
        var factoryCalls = 0
        let state = WorkspaceState(
            clientFactory: {
                factoryCalls += 1
                return factoryCalls == 1 ? invalidatedRuntime : freshRuntime
            })

        await state.bootstrap()
        let chat = try #require(state.activeChats.first { $0.id == "group" })
        state.selectChat(chat)
        _ = await waitFor { invalidatedRuntime.timelineSubscriptionCount == 1 }
        invalidatedRuntime.deleteAllLocalDataError = MarmotLocalDataDeletionError.runtimeInvalidated(
            underlying: FakeMarmotRuntimeError.unused
        )

        await state.deleteAllData()

        #expect(state.phase == .onboarding)
        #expect(state.accounts.isEmpty)
        #expect((state.client as? FakeMarmotRuntime) === freshRuntime)
        #expect(state.notificationTask == nil)
        #expect(state.reloadChatsTask == nil)
        #expect(state.timelineTask == nil)
        #expect(state.lastError == "Unused fake runtime error.")
    }

    @MainActor
    @Test func onboardingAuthenticationRetriesClientFactoryAfterPostWipeFailure() async throws {
        let account = desktopAccount()
        let oldRuntime = FakeMarmotRuntime(accounts: [account])
        let freshRuntime = FakeMarmotRuntime(accounts: [], createdAccount: account)
        var factoryCalls = 0
        let state = WorkspaceState(
            clientFactory: {
                factoryCalls += 1
                switch factoryCalls {
                case 1: return oldRuntime
                case 2: throw FakeMarmotRuntimeError.unused
                default: return freshRuntime
                }
            })

        await state.bootstrap()
        await state.deleteAllData()
        #expect(state.phase == .onboarding)
        #expect(state.client == nil)
        #expect(state.lastError == "Unused fake runtime error.")

        await state.signUp()

        #expect((state.client as? FakeMarmotRuntime) === freshRuntime)
        #expect(state.phase == .ready)
        #expect(state.activeAccountId == account.label)
        #expect(factoryCalls == 3)
    }

    @MainActor
    @Test func observabilityFailureDoesNotAbortReadyStateActivation() async throws {
        let account = desktopAccount()
        let runtime = FakeMarmotRuntime(accounts: [], createdAccount: account)
        runtime.productAnalyticsRuntimeConfigError = FakeMarmotRuntimeError.observabilityConfigurationFailed
        let state = WorkspaceState(
            telemetryBuildConfigProvider: { telemetryBuildConfig(environment: "production") },
            clientFactory: { runtime }
        )

        await state.bootstrap()
        #expect(state.phase == .onboarding)
        await state.signUp()

        #expect(state.phase == .ready)
        #expect(state.activeAccountId == account.label)
        #expect(await waitFor { runtime.chatListSubscriptionCount >= 1 })
        #expect(await waitFor { runtime.notificationSubscriptionCount >= 1 })
        #expect(state.backgroundStatus == "Observability configuration failed.")
    }

    @MainActor
    @Test func resetActiveAccountUIStateClearsReadMarkersAndDeliveredNotificationKeys() async throws {
        let primary = AccountSummaryFfi(
            label: "Desktop Account",
            accountIdHex: "abcdef1234567890abcdef1234567890abcdef1234567890abcdef1234567890",
            localSigning: true,
            externalSigning: false,
            signedOut: false,
            running: true,
            unlinked: false
        )
        let runtime = FakeMarmotRuntime(accounts: [primary])
        let state = WorkspaceState(clientFactory: { runtime })

        await state.bootstrap()

        let marker = ReadMarker(
            sentAt: Date(timeIntervalSince1970: 1_700_000_000),
            messageId: "m0"
        )
        state.lastMarkedReadMarkers["group-a"] = marker
        state.lastConfirmedReadMarkers["group-a"] = marker
        state.deliveredNotificationKeys.insert("notif-1")
        state.deliveredNotificationKeyOrder.append("notif-1")

        state.resetActiveAccountUIState()

        // Sign-out and active-account removal share this reset path; per-group read
        // markers and delivered-notification keys must not survive it. See #241.
        #expect(state.lastMarkedReadMarkers.isEmpty)
        #expect(state.lastConfirmedReadMarkers.isEmpty)
        #expect(state.deliveredNotificationKeys.isEmpty)
        #expect(state.deliveredNotificationKeyOrder.isEmpty)
    }

    @MainActor
    @Test func prepareForActiveAccountSwitchClearsReadMarkers() async throws {
        let primary = AccountSummaryFfi(
            label: "Desktop Account",
            accountIdHex: "abcdef1234567890abcdef1234567890abcdef1234567890abcdef1234567890",
            localSigning: true,
            externalSigning: false,
            signedOut: false,
            running: true,
            unlinked: false
        )
        let backup = AccountSummaryFfi(
            label: "Backup Account",
            accountIdHex: "1111111111111111111111111111111111111111111111111111111111111111",
            localSigning: true,
            externalSigning: false,
            signedOut: false,
            running: true,
            unlinked: false
        )
        let primaryAccount = AccountItem(summary: primary)
        let backupAccount = AccountItem(summary: backup)
        let runtime = FakeMarmotRuntime(accounts: [primary, backup])
        let state = WorkspaceState(
            accounts: [primaryAccount, backupAccount],
            clientFactory: { runtime }
        )
        state.activeAccountId = primaryAccount.id

        let marker = ReadMarker(
            sentAt: Date(timeIntervalSince1970: 1_700_000_000),
            messageId: "m10"
        )
        state.lastMarkedReadMarkers["shared-group"] = marker
        state.lastConfirmedReadMarkers["shared-group"] = marker
        state.composeContacts = [
            ComposeContact(
                accountIdHex: String(repeating: "2", count: 64),
                npub: "npub1accountacontact",
                displayName: "Account A contact",
                pictureURL: "https://example.com/account-a.png",
                lastActivity: Date()
            )
        ]
        state.isLoadingComposeContacts = true
        state.composeContactsGeneration = 41

        state.prepareForActiveAccountSwitch(to: backupAccount, preservingMessageCacheFor: nil)

        // Live account switches must not inherit groupIdHex-keyed read markers or the
        // previous identity's compose-flow contact directory. See #429/#588.
        #expect(state.lastMarkedReadMarkers.isEmpty)
        #expect(state.lastConfirmedReadMarkers.isEmpty)
        #expect(state.composeContacts.isEmpty)
        #expect(!state.isLoadingComposeContacts)
        #expect(state.composeContactsGeneration == 42)
        #expect(state.activeAccountId == backupAccount.id)
    }

    @MainActor
    @Test func resetActiveAccountUIStateClearsConversationMetadata() {
        let state = WorkspaceState.preview()
        state.conversationMetadataByChat["shared-group"] = ConversationMetadata(
            memberCount: 3,
            disappearingMessageSecs: 60,
            isSelfAdmin: true
        )
        state.conversationMetadataGenerationByChat["shared-group"] = 41

        state.resetActiveAccountUIState()

        // Sign-out and active-account removal share this reset path; metadata keyed only by
        // group id must not leak the previous identity's role or group details. See #628.
        #expect(state.conversationMetadataByChat.isEmpty)
        #expect(state.conversationMetadataGenerationByChat.isEmpty)
    }

    @MainActor
    @Test func prepareForActiveAccountSwitchClosesGroupDetails() async throws {
        let primary = desktopAccount()
        let backup = AccountSummaryFfi(
            label: "Backup Account",
            accountIdHex: "1111111111111111111111111111111111111111111111111111111111111111",
            localSigning: true,
            externalSigning: false,
            signedOut: false,
            running: true,
            unlinked: false
        )
        let runtime = FakeMarmotRuntime(accounts: [primary, backup])
        runtime.installGroupDetails(groupDetailsFixture(selfAccountIdHex: primary.accountIdHex))
        let state = WorkspaceState(clientFactory: { runtime })

        await state.bootstrap()
        let primaryAccount = try #require(state.accounts.first { $0.id == "Desktop Account" })
        state.prepareForActiveAccountSwitch(to: primaryAccount, preservingMessageCacheFor: nil)
        await state.reloadChats(forceFreshSnapshot: true)
        let groupChat = try #require(state.activeChats.first { $0.id == "group" })
        await state.showGroupDetails(for: groupChat)
        #expect(state.isGroupDetailsPresented)
        #expect(state.groupDetailsSnapshot?.members.count == 3)

        state.groupProfileDraftName = "Private group name"
        state.groupProfileDraftDescription = "Private group description"
        state.groupInviteMemberQuery = "npub1pryvateynvyte"
        state.groupTranscriptExportStatus = "Exported 1 transcript event to /tmp/transcript.json."
        let backupAccount = try #require(state.accounts.first { $0.id == "Backup Account" })

        state.prepareForActiveAccountSwitch(to: backupAccount, preservingMessageCacheFor: nil)

        // Live switches are account-boundary teardown: account A's details/transcript-export UI
        // must not stay visible under account B. See #420.
        #expect(state.activeAccountId == backupAccount.id)
        #expect(!state.isGroupDetailsPresented)
        #expect(state.groupDetailsSnapshot == nil)
        #expect(state.groupProfileDraftName.isEmpty)
        #expect(state.groupProfileDraftDescription.isEmpty)
        #expect(state.groupInviteMemberQuery.isEmpty)
        #expect(state.groupTranscriptExportStatus == nil)
    }

    @MainActor
    @Test func groupTranscriptExportDoesNotPublishAfterAccountSwitch() async throws {
        let files = try transcriptExportTestFiles()
        defer { try? FileManager.default.removeItem(at: files.root) }
        let primary = desktopAccount()
        let backup = AccountSummaryFfi(
            label: "Backup Account",
            accountIdHex: "1111111111111111111111111111111111111111111111111111111111111111",
            localSigning: true,
            externalSigning: false,
            signedOut: false,
            running: true,
            unlinked: false
        )
        let runtime = FakeMarmotRuntime(accounts: [primary, backup])
        runtime.installGroupDetails(groupDetailsFixture(selfAccountIdHex: primary.accountIdHex))

        let exportEntered = DispatchSemaphore(value: 0)
        let releaseExport = DispatchSemaphore(value: 0)
        let messageId = String(repeating: "1", count: 64)
        runtime.timelineMessagesHandler = { query in
            if query.before == nil {
                exportEntered.signal()
                _ = releaseExport.wait(timeout: .now() + 5)
                return TimelinePageFfi(
                    messages: [
                        timelineMessage(
                            id: messageId,
                            groupIdHex: "group",
                            sender: primary.accountIdHex,
                            plaintext: "account A decrypted transcript",
                            recordedAt: 1_700_000_000
                        )
                    ],
                    hasMoreBefore: false,
                    hasMoreAfter: false
                )
            }
            return TimelinePageFfi(messages: [], hasMoreBefore: false, hasMoreAfter: false)
        }

        let state = WorkspaceState(
            transcriptExportDestinationPicker: { _ in files.destination },
            clientFactory: { runtime }
        )

        await state.bootstrap()
        let primaryAccount = try #require(state.accounts.first { $0.id == "Desktop Account" })
        state.prepareForActiveAccountSwitch(to: primaryAccount, preservingMessageCacheFor: nil)
        await state.reloadChats(forceFreshSnapshot: true)
        let groupChat = try #require(state.activeChats.first { $0.id == "group" })
        await state.showGroupDetails(for: groupChat)

        state.startExportSelectedGroupTranscript()
        let exportTask = try #require(state.groupTranscriptExportTask)
        #expect(await waitForSemaphore(exportEntered, timeout: .now() + 2) == .success)

        let backupAccount = try #require(state.accounts.first { $0.id == "Backup Account" })
        state.prepareForActiveAccountSwitch(to: backupAccount, preservingMessageCacheFor: nil)
        releaseExport.signal()
        await exportTask.value

        #expect(state.activeAccountId == backupAccount.id)
        #expect(!FileManager.default.fileExists(atPath: files.destination.path))
        #expect(state.groupTranscriptExportStatus == nil)
    }

    @MainActor
    @Test func resetActiveAccountUIStateClearsGroupAndNewChatPII() async throws {
        let primary = desktopAccount()
        let runtime = FakeMarmotRuntime(accounts: [primary])
        runtime.installGroup(messageGroup())
        runtime.installGroupDetails(groupDetailsFixture(selfAccountIdHex: primary.accountIdHex))
        let state = WorkspaceState(clientFactory: { runtime })

        await state.bootstrap()
        let groupChat = try #require(state.activeChats.first)
        await state.showGroupDetails(for: groupChat)
        #expect(state.groupDetailsSnapshot?.members.count == 3)

        state.groupProfileDraftName = "Private group name"
        state.groupProfileDraftDescription = "Private group description"
        state.groupInviteMemberQuery = "npub1pryvateynvyte"
        state.isGroupImagePickerPresented = true
        state.groupImageSearchQuery = "private avatar"
        state.groupImageResults = [
            GroupImageSearchResult(
                id: "image-1",
                title: "Private Avatar",
                imageURL: "https://example.com/private-avatar.jpg",
                thumbnailURL: "https://example.com/private-avatar-thumb.jpg",
                creator: "Private Creator",
                license: "cc0",
                attribution: nil,
                sourceURL: nil,
                width: 128,
                height: 128
            )
        ]
        let recipient = NewChatRecipient(
            sourceQuery: "npub1recypyent",
            memberRef: "npub1recypyent",
            accountIdHex: "recipient1234567890recipient1234567890recipient1234567890recip1",
            npub: "npub1recypyent",
            displayName: "Private Recipient",
            pictureURL: "https://example.com/recipient.png"
        )
        state.newChatQuery = "npub1recypyent"
        state.newChatName = "Private chat"
        state.newChatDescription = "Private chat description"
        state.newChatRecipient = recipient
        state.newChatRecipients = [recipient]
        state.composeContacts = [
            ComposeContact(
                accountIdHex: recipient.accountIdHex,
                npub: recipient.npub,
                displayName: recipient.displayName,
                pictureURL: recipient.pictureURL,
                lastActivity: Date()
            )
        ]
        state.isLoadingComposeContacts = true
        state.composeContactsGeneration = 41

        state.resetActiveAccountUIState()

        // Sign-out and active-account removal share this reset path; group-scoped
        // roster/details, invite queries, image-picker results, new-chat recipients,
        // and the compose contact directory must not survive account teardown. See #398/#588.
        #expect(!state.isGroupDetailsPresented)
        #expect(state.groupDetailsSnapshot == nil)
        #expect(state.groupProfileDraftName.isEmpty)
        #expect(state.groupProfileDraftDescription.isEmpty)
        #expect(state.groupInviteMemberQuery.isEmpty)
        #expect(!state.isGroupImagePickerPresented)
        #expect(state.groupImageSearchQuery.isEmpty)
        #expect(state.groupImageResults.isEmpty)
        #expect(state.newChatQuery.isEmpty)
        #expect(state.newChatName.isEmpty)
        #expect(state.newChatDescription.isEmpty)
        #expect(state.newChatRecipient == nil)
        #expect(state.newChatRecipients.isEmpty)
        #expect(state.composeContacts.isEmpty)
        #expect(!state.isLoadingComposeContacts)
        #expect(state.composeContactsGeneration == 42)
    }

    @Test func deleteAllLocalDataThrowsAndPreservesStorageWhenAccountKeychainPurgeFails() async throws {
        let fileManager = FileManager.default
        let root = fileManager.temporaryDirectory
            .appendingPathComponent("whitenoise-delete-all-data-\(UUID().uuidString)", isDirectory: true)
        let secretFile = root.appendingPathComponent("private-identity.sqlite")
        try fileManager.createDirectory(at: root, withIntermediateDirectories: true)
        try Data("private key material".utf8).write(to: secretFile)
        defer { try? fileManager.removeItem(at: root) }

        var didShutdown = false
        let purgeError = MarmotAccountKeychainPurgeError.deleteFailed(-50)

        await #expect(throws: MarmotAccountKeychainPurgeError.deleteFailed(-50)) {
            try await MarmotClient.deleteAllLocalData(
                purgeAccountKeychain: { throw purgeError },
                shutdown: { didShutdown = true },
                rootPath: root.path,
                fileManager: fileManager
            )
        }

        #expect(!didShutdown)
        #expect(fileManager.fileExists(atPath: root.path))
        #expect(fileManager.fileExists(atPath: secretFile.path))
    }

    @Test func deleteAllLocalDataPurgesKeychainBeforeShutdownAndStorageWipe() async throws {
        let fileManager = FileManager.default
        let root = fileManager.temporaryDirectory
            .appendingPathComponent("whitenoise-delete-all-data-\(UUID().uuidString)", isDirectory: true)
        let secretFile = root.appendingPathComponent("mls-state.sqlite")
        try fileManager.createDirectory(at: root, withIntermediateDirectories: true)
        try Data("mls group state".utf8).write(to: secretFile)
        defer { try? fileManager.removeItem(at: root) }

        var operationOrder: [String] = []

        try await MarmotClient.deleteAllLocalData(
            purgeAccountKeychain: { operationOrder.append("purge") },
            shutdown: { operationOrder.append("shutdown") },
            rootPath: root.path,
            fileManager: fileManager
        )

        #expect(operationOrder == ["purge", "shutdown"])
        #expect(fileManager.fileExists(atPath: root.path))
        #expect(!fileManager.fileExists(atPath: secretFile.path))
    }

    @Test func deleteAllLocalDataMarksPostShutdownFilesystemFailureAsRuntimeInvalidating() async throws {
        let fileManager = FileManager.default
        let parentFile = fileManager.temporaryDirectory
            .appendingPathComponent("whitenoise-delete-parent-\(UUID().uuidString)")
        let root = parentFile.appendingPathComponent("storage", isDirectory: true)
        try Data("not a directory".utf8).write(to: parentFile)
        defer { try? fileManager.removeItem(at: parentFile) }

        var didPurgeKeychain = false
        var didShutdown = false
        do {
            try await MarmotClient.deleteAllLocalData(
                purgeAccountKeychain: { didPurgeKeychain = true },
                shutdown: { didShutdown = true },
                rootPath: root.path,
                fileManager: fileManager
            )
            Issue.record("Expected storage recreation to fail below a regular file")
        } catch let error as MarmotLocalDataDeletionError {
            guard case .runtimeInvalidated = error else {
                Issue.record("Expected a runtime-invalidating deletion error")
                return
            }
        }

        #expect(didPurgeKeychain)
        #expect(didShutdown)
    }

    @Test func deleteAllLocalDataSucceedsWhenOrphanedKeychainCredentialRemainsAfterTombstone() async throws {
        // MDK remove_account tombstones before Keychain deletion; a failed removal leaves an
        // orphaned credential that later enumeration cannot retry. Service purge must clear it
        // without listing accounts.
        let fileManager = FileManager.default
        let root = fileManager.temporaryDirectory
            .appendingPathComponent("whitenoise-delete-all-data-\(UUID().uuidString)", isDirectory: true)
        let secretFile = root.appendingPathComponent("orphaned-keychain-credential")
        try fileManager.createDirectory(at: root, withIntermediateDirectories: true)
        try Data("disk state survives tombstone".utf8).write(to: secretFile)
        defer { try? fileManager.removeItem(at: root) }

        var didPurgeOrphanedCredential = false

        try await MarmotClient.deleteAllLocalData(
            purgeAccountKeychain: { didPurgeOrphanedCredential = true },
            shutdown: {},
            rootPath: root.path,
            fileManager: fileManager
        )

        #expect(didPurgeOrphanedCredential)
        #expect(fileManager.fileExists(atPath: root.path))
        #expect(!fileManager.fileExists(atPath: secretFile.path))
    }

    @Test func deleteAllLocalDataSucceedsWhenHiddenKeychainCredentialWouldBeSkippedByEnumeration() async throws {
        // MDK AccountHome::accounts() silently skips unreadable records. Service purge must
        // remove hidden credentials without depending on a complete account list.
        let fileManager = FileManager.default
        let root = fileManager.temporaryDirectory
            .appendingPathComponent("whitenoise-delete-all-data-\(UUID().uuidString)", isDirectory: true)
        let secretFile = root.appendingPathComponent("partial-enumeration-disk-state")
        try fileManager.createDirectory(at: root, withIntermediateDirectories: true)
        try Data("visible account disk state".utf8).write(to: secretFile)
        defer { try? fileManager.removeItem(at: root) }

        var didPurgeHiddenCredential = false

        try await MarmotClient.deleteAllLocalData(
            purgeAccountKeychain: { didPurgeHiddenCredential = true },
            shutdown: {},
            rootPath: root.path,
            fileManager: fileManager
        )

        #expect(didPurgeHiddenCredential)
        #expect(fileManager.fileExists(atPath: root.path))
        #expect(!fileManager.fileExists(atPath: secretFile.path))
    }

    @MainActor
    @Test func bootstrappingStateDoesNotShowMessengerChrome() async throws {
        let state = WorkspaceState(clientFactory: {
            FakeMarmotRuntime(accounts: [])
        })

        #expect(state.phase == .bootstrapping)
        #expect(!state.showsMessengerChrome)
    }

    @Test func marmotStorageRootRejectsUnavailableApplicationSupportDirectory() throws {
        let underlying = NSError(
            domain: "MarmotStorageRootTests",
            code: 1,
            userInfo: [NSLocalizedDescriptionKey: "blocked Application Support"]
        )

        do {
            _ = try MarmotStorageRoot.resolve(applicationSupportDirectory: { _ in throw underlying })
            Issue.record("Expected storage root resolution to fail")
        } catch let error as MarmotStorageRootError {
            let message = error.localizedDescription
            #expect(message.contains("Unable to resolve a durable Application Support directory"))
            #expect(message.contains("blocked Application Support"))
            #expect(!message.contains(NSTemporaryDirectory()))
        } catch {
            Issue.record("Expected MarmotStorageRootError, got \(error)")
        }
    }

    @MainActor
    @Test func bootstrapSurfacesStorageRootResolutionFailures() async throws {
        let underlying = NSError(
            domain: "MarmotStorageRootTests",
            code: 2,
            userInfo: [NSLocalizedDescriptionKey: "blocked Application Support"]
        )
        let state = WorkspaceState(clientFactory: {
            throw MarmotStorageRootError.applicationSupportUnavailable(underlying)
        })

        await state.bootstrap()

        guard case .failed(let message) = state.phase else {
            Issue.record("Expected bootstrap to fail when storage root resolution fails")
            return
        }
        #expect(message.contains("Unable to resolve a durable Application Support directory"))
        #expect(state.lastError == message)
        #expect(!state.showsMessengerChrome)
    }

    /// MDK keeps device-bound account databases under the Marmot root, so a restored backup of it
    /// is unreadable. An install from before the exclusion existed already has the directory, which
    /// is why resolving an existing root has to mark it too.
    @Test(arguments: [false, true])
    func marmotStorageRootIsExcludedFromBackup(rootAlreadyExists: Bool) throws {
        let fileManager = FileManager.default
        let sandbox = fileManager.temporaryDirectory
            .appendingPathComponent("whitenoise-storage-root-tests-\(UUID().uuidString)", isDirectory: true)
        try fileManager.createDirectory(at: sandbox, withIntermediateDirectories: true)
        defer { try? fileManager.removeItem(at: sandbox) }
        let expectedRoot =
            sandbox
            .appendingPathComponent(AppFlavor.current.applicationSupportDirectoryName, isDirectory: true)
            .appendingPathComponent("Marmot", isDirectory: true)
        if rootAlreadyExists {
            try fileManager.createDirectory(at: expectedRoot, withIntermediateDirectories: true)
        }

        let path = try MarmotStorageRoot.resolve(baseURL: sandbox, fileManager: fileManager)

        #expect(path == expectedRoot.path)
        let values = try URL(fileURLWithPath: path).resourceValues(forKeys: [.isExcludedFromBackupKey])
        #expect(values.isExcludedFromBackup == true)
    }

    @Test func marmotStorageRootPropagatesDirectoryCreationFailures() throws {
        let fileManager = FileManager.default
        let sandbox = fileManager.temporaryDirectory
            .appendingPathComponent("whitenoise-storage-root-tests-\(UUID().uuidString)", isDirectory: true)
        try fileManager.createDirectory(at: sandbox, withIntermediateDirectories: true)
        defer { try? fileManager.removeItem(at: sandbox) }

        let blockedParent = sandbox.appendingPathComponent(
            AppFlavor.current.applicationSupportDirectoryName, isDirectory: false)
        try Data().write(to: blockedParent)

        let expectedRoot =
            sandbox
            .appendingPathComponent(AppFlavor.current.applicationSupportDirectoryName, isDirectory: true)
            .appendingPathComponent("Marmot", isDirectory: true)
            .path

        do {
            _ = try MarmotStorageRoot.resolve(baseURL: sandbox, fileManager: fileManager)
            Issue.record("Expected storage root creation to fail")
        } catch let error as MarmotStorageRootError {
            let message = error.localizedDescription
            #expect(message.contains("Unable to create durable Marmot storage directory"))
            #expect(message.contains(expectedRoot))
        } catch {
            Issue.record("Expected MarmotStorageRootError, got \(error)")
        }

        #expect(!fileManager.fileExists(atPath: expectedRoot))
    }

    @Test func marmotStorageRootRejectsFileAtExpectedRoot() throws {
        let fileManager = FileManager.default
        let sandbox = fileManager.temporaryDirectory
            .appendingPathComponent("whitenoise-storage-root-tests-\(UUID().uuidString)", isDirectory: true)
        try fileManager.createDirectory(at: sandbox, withIntermediateDirectories: true)
        defer { try? fileManager.removeItem(at: sandbox) }

        let whiteNoiseDirectory = sandbox.appendingPathComponent(
            AppFlavor.current.applicationSupportDirectoryName, isDirectory: true)
        try fileManager.createDirectory(at: whiteNoiseDirectory, withIntermediateDirectories: true)

        let marmotRoot = whiteNoiseDirectory.appendingPathComponent("Marmot", isDirectory: false)
        try Data().write(to: marmotRoot)

        do {
            _ = try MarmotStorageRoot.resolve(baseURL: sandbox, fileManager: fileManager)
            Issue.record("Expected storage root resolution to reject a file at the Marmot root")
        } catch let error as MarmotStorageRootError {
            guard case .rootIsNotDirectory(let path) = error else {
                Issue.record("Expected rootIsNotDirectory, got \(error)")
                return
            }
            #expect(path == marmotRoot.path)
        } catch {
            Issue.record("Expected MarmotStorageRootError, got \(error)")
        }
    }

    @Test func theDetailPaneOffersNoChooserOfDeactivatedIdentities() throws {
        // With nothing signed in, the pane used to be a `SignedOutAccountsView`: the deactivated
        // identities on this Mac, each row a click from `signInAccount` — a sign-in that asked
        // for no key — under a `Use another account` button. Getting into an identity is Sign In
        // or Sign Up now, and `OnboardingView` already owns both. The core reactivates a matching
        // signed-out account on `login`, so that identity's chats come back through the real flow
        // rather than around it.
        //
        // Only a source contract can guard an absent surface: the state paths that could reach
        // this branch now route to `.onboarding` themselves, so no behavior test can observe a
        // view that is never built. Asserting on the pane's own declaration rather than on the
        // file keeps the offline band and the transcript chrome above it out of scope.
        let shellSource = try SourceContract.source(of: .messengerShell)

        #expect(!shellSource.contains("struct SignedOutAccountsView"))

        let paneSource = try SourceContract.declaration("DetailPaneView")

        #expect(!paneSource.contains("signInAccount"), "reactivating an identity belongs to Settings' switcher")
        #expect(!paneSource.contains("ForEach"), "the pane lists no identities to choose between")
        // The one chooser the pane does show — after the active profile is deleted — is fed the
        // signed-in identities only, so a deactivated one is never a click away from it.
        #expect(paneSource.contains("ProfileChooserView("))
        #expect(paneSource.contains("accounts: workspace.signedInAccounts"))

        // Comments stripped and whitespace-normalized, so the assertion pins the branch rather
        // than an indentation level or the prose above it: with nothing signed in the pane renders
        // the login surface, the same one the `.onboarding` phase above it draws.
        let normalized =
            paneSource
            .split(separator: "\n", omittingEmptySubsequences: false)
            .map { $0.trimmingCharacters(in: .whitespaces).hasPrefix("//") ? "" : String($0) }
            .joined(separator: "\n")
            .components(separatedBy: .whitespacesAndNewlines).joined()
        #expect(
            normalized.contains(
                "if!workspace.showsMessengerChrome{OnboardingView(model:session.accountScope?.onboarding)}else{"
            )
        )
    }

    @MainActor
    @Test func tappingTheActiveAccountAvatarWhileReadingChatsChangesNothing() async throws {
        // Tapping the rail avatar that is already selected used to run the full account switch:
        // every cached timeline was dropped, the chat-list listener was torn down and re-subscribed,
        // and the filter/search were reset — so the window blanked and reloaded for a tap that
        // could not change anything. It must now be inert.
        let state = WorkspaceState.preview()
        let active = try #require(state.activeAccount)
        let openChat = try #require(state.selectedChat)
        state.chatListFilter = .archived
        state.searchText = "invoice"
        let cachedChatIdsBefore = state.cachedMessageChatIds
        let reloadGenerationBefore = state.reloadChatsGeneration
        #expect(!cachedChatIdsBefore.isEmpty)

        state.selectAccount(active)

        #expect(state.activeAccountId == active.id)
        #expect(state.selection == .chat(openChat.id))
        #expect(state.cachedMessageChatIds == cachedChatIdsBefore)
        #expect(state.chatListFilter == .archived)
        #expect(state.searchText == "invoice")
        // The teardown cancels any in-flight chat-list reload and starts a new one; the generation
        // counter is the synchronous witness that neither happened.
        #expect(state.reloadChatsGeneration == reloadGenerationBefore)
    }

    @MainActor
    @Test func tappingTheActiveAccountAvatarStillLeavesSettings() async throws {
        // The rail avatar is the only way back to the chats from Settings, so the same-account tap
        // cannot be a plain no-op: it still has to leave a non-chat surface, just without the
        // account-switch teardown.
        let state = WorkspaceState.preview()
        let active = try #require(state.activeAccount)
        state.showSettings(.overview)
        #expect(state.isShowingSettings)

        state.selectAccount(active)

        #expect(!state.isShowingSettings)
        #expect(state.activeAccountId == active.id)
        let landedOn = try #require(state.selectedChat)
        #expect(state.activeChats.contains { $0.id == landedOn.id })
    }

    @MainActor
    @Test func tappingTheActiveAccountAvatarClosesTheNewChatComposer() async throws {
        // The composer covers the chat list, so the rail avatar still dismisses it — but the
        // conversation behind it stays selected.
        let state = WorkspaceState.preview()
        let active = try #require(state.activeAccount)
        let openChat = try #require(state.selectedChat)
        state.showNewChat()
        #expect(state.isNewChatComposerVisible)

        state.selectAccount(active)

        #expect(!state.isNewChatComposerVisible)
        #expect(state.selection == .chat(openChat.id))
    }

    @MainActor
    @Test func reselectingTheActiveAccountRowInSettingsKeepsTheSessionLoaded() async throws {
        // `selectAccountFromSettings` guards the already-active identity: a switch anchored to the
        // settings page on screen would tear the session down and rebuild it only to land back
        // there. No view reaches it since the switcher popover went, but the guard is the landing
        // rule any in-Settings switch wants, so it stays exercised.
        let state = WorkspaceState.preview()
        let active = try #require(state.activeAccount)
        state.showSettings(.relays)
        let cachedChatIdsBefore = state.cachedMessageChatIds
        let reloadGenerationBefore = state.reloadChatsGeneration

        state.selectAccountFromSettings(active)

        #expect(state.selection == .settings(.relays))
        #expect(state.activeAccountId == active.id)
        #expect(state.cachedMessageChatIds == cachedChatIdsBefore)
        #expect(state.reloadChatsGeneration == reloadGenerationBefore)
    }

    @MainActor
    @Test func tappingTheActiveAccountAvatarKeepsTheLoadedSessionAndItsProjection() async throws {
        UserDefaults.standard.set("Desktop Account", forKey: "whitenoise.mac.activeAccountId")
        let runtime = FakeMarmotRuntime(accounts: [desktopAccount()])
        runtime.installGroup(messageGroup())
        let state = WorkspaceState(clientFactory: { runtime })

        await state.bootstrap()
        let chat = try #require(state.activeChats.first { $0.id == "group" })
        state.selectChat(chat)
        #expect(await waitFor { state.cachedMessageChatIds.contains("group") })
        let chatListReadsBefore = runtime.chatListSubscriptionCount

        let reloadGenerationBefore = state.reloadChatsGeneration
        let active = try #require(state.activeAccount)

        state.selectAccount(active)

        // A same-account tap must not restart the bounded compatibility read. The app shell's
        // AccountScope owns the only live prepared-list subscription.
        #expect(runtime.chatListSubscriptionCount == chatListReadsBefore)
        #expect(state.reloadChatsGeneration == reloadGenerationBefore)
        #expect(state.selection == .chat("group"))
        #expect(state.cachedMessageChatIds.contains("group"))
    }

    @MainActor
    @Test func notificationResponseAccountSwitchClearsPeerProfileFFICache() async throws {
        let previousActiveAccount = UserDefaults.standard.object(forKey: "whitenoise.mac.activeAccountId")
        defer { restoreDefault(previousActiveAccount, forKey: "whitenoise.mac.activeAccountId") }
        UserDefaults.standard.removeObject(forKey: "whitenoise.mac.activeAccountId")

        let primary = AccountSummaryFfi(
            label: "primary-account",
            accountIdHex: "1111111111111111111111111111111111111111111111111111111111111111",
            localSigning: true,
            externalSigning: false,
            signedOut: false,
            running: true,
            unlinked: false
        )
        let secondary = AccountSummaryFfi(
            label: "secondary-account",
            accountIdHex: "2222222222222222222222222222222222222222222222222222222222222222",
            localSigning: true,
            externalSigning: false,
            signedOut: false,
            running: true,
            unlinked: false
        )
        let senderId = "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
        let runtime = FakeMarmotRuntime(accounts: [primary, secondary])
        runtime.installProfile(
            accountIdHex: primary.accountIdHex,
            profile: UserProfileMetadataFfi(
                name: "primary",
                displayName: "Primary Account",
                about: nil,
                picture: nil,
                nip05: nil,
                lud16: nil
            )
        )
        runtime.installProfile(
            accountIdHex: secondary.accountIdHex,
            profile: UserProfileMetadataFfi(
                name: "secondary",
                displayName: "Secondary Account",
                about: nil,
                picture: nil,
                nip05: nil,
                lud16: nil
            )
        )
        runtime.installDirectGroup(
            directGroup(),
            selfAccountIdHex: primary.accountIdHex,
            otherAccountIdHex: senderId,
            otherDisplayName: "Group Alias",
            otherProfile: UserProfileMetadataFfi(
                name: "sender-primary",
                displayName: "Primary Alias",
                about: nil,
                picture: nil,
                nip05: nil,
                lud16: nil
            )
        )
        runtime.installMessages(
            [
                appMessage(
                    id: "initial",
                    groupIdHex: "direct-group",
                    sender: senderId,
                    plaintext: "Initial message",
                    kind: 9,
                    recordedAt: 1_700_000_000
                )
            ], groupIdHex: "direct-group")
        let state = WorkspaceState(clientFactory: { runtime })

        await state.bootstrap()
        #expect(state.messagesByChat["direct-group"]?.first?.senderName == "Primary Alias")
        let baselineProfileCalls = runtime.userProfileCallCount

        runtime.installProfile(
            accountIdHex: senderId,
            profile: UserProfileMetadataFfi(
                name: "sender-secondary",
                displayName: "Secondary Alias",
                about: nil,
                picture: nil,
                nip05: nil,
                lud16: nil
            )
        )

        state.handleNotificationResponse([
            "groupIdHex": "direct-group",
            "accountIdHex": secondary.accountIdHex,
            "accountRef": secondary.label,
        ])
        let didResolveWithSecondaryProfile = await waitFor {
            state.messagesByChat["direct-group"]?.first?.senderName == "Secondary Alias"
        }

        #expect(didResolveWithSecondaryProfile)
        #expect(runtime.userProfileCallCount > baselineProfileCalls)
    }

    @MainActor
    @Test func notificationResponseForActiveAccountAllowsUnsyncedGroupBeforeReload() async throws {
        let previousActiveAccount = UserDefaults.standard.object(forKey: "whitenoise.mac.activeAccountId")
        defer { restoreDefault(previousActiveAccount, forKey: "whitenoise.mac.activeAccountId") }
        UserDefaults.standard.removeObject(forKey: "whitenoise.mac.activeAccountId")

        let account = AccountSummaryFfi(
            label: "primary-account",
            accountIdHex: "1111111111111111111111111111111111111111111111111111111111111111",
            localSigning: true,
            externalSigning: false,
            signedOut: false,
            running: true,
            unlinked: false
        )
        let runtime = FakeMarmotRuntime(accounts: [account])
        runtime.installDirectGroup(
            directGroup(),
            selfAccountIdHex: account.accountIdHex,
            otherAccountIdHex: "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa",
            otherDisplayName: "Alice",
            otherProfile: UserProfileMetadataFfi(
                name: "alice",
                displayName: "Alice",
                about: nil,
                picture: nil,
                nip05: nil,
                lud16: nil
            )
        )
        let state = WorkspaceState(clientFactory: { runtime })

        await state.bootstrap()
        #expect(state.activeAccountId == account.label)

        // Simulate a notification for an active-account chat that the runtime can return,
        // but the current chat-list snapshot has not learned about yet. The tap path must
        // select first and let the reload discover it, not reject it as unavailable.
        state.setChats([], forAccountId: account.label)
        state.selection = .settings(.overview)
        runtime.clearTimelineMessageQueries()

        state.handleNotificationResponse([
            "groupIdHex": "direct-group",
            "accountIdHex": account.accountIdHex,
            "accountRef": account.label,
        ])

        #expect(state.selection == .chat("direct-group"))
        #expect(
            state.backgroundStatus
                != "This notification is for an account or chat that is no longer available."
        )
    }

    @MainActor
    @Test func notificationResponseForUnresolvableAccountDoesNotSelectForeignGroup() async throws {
        let previousActiveAccount = UserDefaults.standard.object(forKey: "whitenoise.mac.activeAccountId")
        defer { restoreDefault(previousActiveAccount, forKey: "whitenoise.mac.activeAccountId") }
        UserDefaults.standard.removeObject(forKey: "whitenoise.mac.activeAccountId")

        let account = AccountSummaryFfi(
            label: "primary-account",
            accountIdHex: "1111111111111111111111111111111111111111111111111111111111111111",
            localSigning: true,
            externalSigning: false,
            signedOut: false,
            running: true,
            unlinked: false
        )
        let runtime = FakeMarmotRuntime(accounts: [account])
        runtime.installDirectGroup(
            directGroup(),
            selfAccountIdHex: account.accountIdHex,
            otherAccountIdHex: "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa",
            otherDisplayName: "Alice",
            otherProfile: UserProfileMetadataFfi(
                name: "alice",
                displayName: "Alice",
                about: nil,
                picture: nil,
                nip05: nil,
                lud16: nil
            )
        )
        let state = WorkspaceState(clientFactory: { runtime })

        await state.bootstrap()
        #expect(state.activeAccountId == account.label)
        #expect(state.selection == .chat("direct-group"))

        runtime.clearTimelineMessageQueries()
        state.handleNotificationResponse([
            "groupIdHex": "foreign-group",
            "accountIdHex": "ffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffff",
            "accountRef": "removed-account",
        ])

        #expect(state.activeAccountId == account.label)
        #expect(state.selection == .chat("direct-group"))
        #expect(
            state.backgroundStatus
                == "This notification is for an account or chat that is no longer available."
        )
        #expect(runtime.timelineMessageQueries.isEmpty)
    }

    @MainActor
    @Test func notificationResponseForSignedOutAccountDoesNotSwitchOrSelectForeignGroup() async throws {
        let previousActiveAccount = UserDefaults.standard.object(forKey: "whitenoise.mac.activeAccountId")
        defer { restoreDefault(previousActiveAccount, forKey: "whitenoise.mac.activeAccountId") }
        UserDefaults.standard.removeObject(forKey: "whitenoise.mac.activeAccountId")

        let primary = AccountSummaryFfi(
            label: "primary-account",
            accountIdHex: "1111111111111111111111111111111111111111111111111111111111111111",
            localSigning: true,
            externalSigning: false,
            signedOut: false,
            running: true,
            unlinked: false
        )
        let signedOut = AccountSummaryFfi(
            label: "signed-out-account",
            accountIdHex: "2222222222222222222222222222222222222222222222222222222222222222",
            localSigning: true,
            externalSigning: false,
            signedOut: true,
            running: false,
            unlinked: false
        )
        let runtime = FakeMarmotRuntime(accounts: [primary, signedOut])
        runtime.installDirectGroup(
            directGroup(),
            selfAccountIdHex: primary.accountIdHex,
            otherAccountIdHex: "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa",
            otherDisplayName: "Alice",
            otherProfile: UserProfileMetadataFfi(
                name: "alice",
                displayName: "Alice",
                about: nil,
                picture: nil,
                nip05: nil,
                lud16: nil
            )
        )
        let state = WorkspaceState(clientFactory: { runtime })

        await state.bootstrap()
        #expect(state.activeAccountId == primary.label)
        #expect(state.selection == .chat("direct-group"))

        runtime.clearTimelineMessageQueries()
        state.handleNotificationResponse([
            "groupIdHex": "foreign-group",
            "accountIdHex": signedOut.accountIdHex,
            "accountRef": signedOut.label,
        ])

        #expect(state.activeAccountId == primary.label)
        #expect(state.selection == .chat("direct-group"))
        #expect(
            state.backgroundStatus
                == "This notification is for an account or chat that is no longer available."
        )
        #expect(runtime.timelineMessageQueries.isEmpty)
    }
}
