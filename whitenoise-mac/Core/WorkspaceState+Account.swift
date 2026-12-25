//
//  WorkspaceState+Account.swift
//  whitenoise-mac
//
//  Account behavior extracted from WorkspaceState.swift (no behavior change).
//

import AVFoundation
import AppKit
import Combine
import Foundation
import MarmotKit
import Observation
import SwiftUI
import UniformTypeIdentifiers
import UserNotifications

@MainActor
extension WorkspaceState {
    func bootstrap() async {
        guard client == nil, case .bootstrapping = phase else { return }
        let splashStartedAt = DispatchTime.now().uptimeNanoseconds
        var performanceRuntime: (any MarmotRuntime)?
        lastError = nil
        // Wipe any decrypted/plaintext media scratch left by a prior session before the
        // UI can surface new media or prepare outgoing attachments.
        try? await FFIExecutor.run {
            MediaPlaybackTempStore.purge()
            OutgoingMediaMetadataTempStore.purge()
            MediaUploadScratch.purge()
        }
        do {
            let runtime = try clientFactory()
            performanceRuntime = runtime
            client = runtime
            storageRootPath = runtime.storageRootPath
            if hiddenMessageStore == nil {
                hiddenMessageStore = HiddenMessageFileStore(storageRootPath: storageRootPath)
            }
            if pinnedChatStore == nil {
                pinnedChatStore = PinnedChatFileStore(storageRootPath: storageRootPath)
            }
            if contactNicknameStore == nil {
                contactNicknameStore = ContactNicknameFileStore(storageRootPath: storageRootPath)
            }
            if directPeerMemoryStore == nil {
                directPeerMemoryStore = DirectPeerMemoryFileStore(storageRootPath: storageRootPath)
            }
            loadHiddenMessages()
            loadContactNicknames()
            loadRememberedDirectPeers()
            try await accountRoster.reload(from: runtime)
            restoreOrSelectFirstAccount()
            await configureObservabilityRuntimeBestEffort()
            // Not `accounts.isEmpty`: a Mac holding nothing but deactivated identities has
            // nothing to show either. It used to bring the runtime online, land in `.ready` with
            // no active account, and offer the stored identities as a list where one click
            // reactivated one without a key. Getting in is Sign In or Sign Up, and the core
            // reactivates a matching signed-out account on login, so that identity's chats come
            // back through the real flow rather than around it.
            if signedInAccounts.isEmpty {
                // The `refreshAccountProfiles()` that ends a ready launch never runs here, so a
                // profile unlinked while the app was quit has its notifications withdrawn now.
                await AccountExit.clearNotificationsForUnlinkedAccounts(in: self)
                authenticationMode = .landing
                phase = .onboarding
                runtime.recordHostPerformance(
                    operation: .splashReady,
                    durationMs: Self.elapsedMilliseconds(since: splashStartedAt),
                    outcome: .success
                )
                return
            }

            try await bringRuntimeOnline(runtime)
            try await accountRoster.reload(from: runtime)
            restoreOrSelectFirstAccount()
            await migrateLegacyPinnedChats(runtime: runtime)
            await activateReadyState()
            runtime.recordHostPerformance(
                operation: .splashReady,
                durationMs: Self.elapsedMilliseconds(since: splashStartedAt),
                outcome: .success
            )
            await refreshAccountProfiles()
        } catch {
            performanceRuntime?.recordHostPerformance(
                operation: .splashReady,
                durationMs: Self.elapsedMilliseconds(since: splashStartedAt),
                outcome: .failure
            )
            phase = .failed(UserFacingError.message(for: error))
            lastError = UserFacingError.message(for: error)
        }
    }

    func selectAccount(_ account: AccountItem) {
        guard !account.signedOut else { return }
        guard account.id != activeAccountId else {
            reselectActiveAccount()
            return
        }
        switchActiveAccount(account, finalSelection: chatSelection(forSwitchTo: account))
    }

    /// Where the rail lands when the identity changes. The remembered conversation is looked up for
    /// the account being switched *to*, so each identity returns to its own last chat instead of
    /// inheriting whatever the outgoing account happened to have open.
    ///
    /// An account that remembers a conversation its cached rows cannot resolve yet lands on nothing:
    /// selecting a substitute would immediately overwrite the memory through `selection`'s `didSet`,
    /// so the decision is deferred to `selectInitialChatIfNeeded()` once the fresh snapshot arrives.
    private func chatSelection(forSwitchTo account: AccountItem) -> WorkspaceSelection? {
        if let remembered = rememberedChat(forAccount: account) {
            return .chat(remembered.id)
        }
        guard !hasRememberedChat(forAccount: account) else { return nil }
        return chatsByAccount[account.id]?.first.map { WorkspaceSelection.chat($0.id) }
    }

    /// Handles a rail tap on the avatar that is *already* active. Running the real switch here
    /// would drop every cached timeline (`pruneMessageCache(keeping: nil)`), stop the chat-list
    /// listener, reset the filter/search, and re-subscribe through `reloadChats()` — so the open
    /// conversation blanks and every row re-enriches, reading as a full window reload for a tap
    /// that changes nothing.
    ///
    /// Doing literally nothing is not enough, though: this avatar is also the only way back to the
    /// chats from Settings. So a same-account tap still leaves a non-chat surface, it just gets
    /// there through the ordinary chat-selection path rather than an account switch.
    private func reselectActiveAccount() {
        // The composer covers the chat list, so a rail tap still dismisses it.
        if isNewChatComposerVisible {
            closeNewChatComposer()
        }
        // Already looking at a conversation: leave every cache, listener, and selection alone.
        guard isShowingSettings || selection == nil else { return }
        // The avatar is also the way back from Settings, which is where a settings-anchored account
        // switch leaves the user — so this is the moment that switch's chat decision finally gets
        // made, and it has to honor the same per-account memory the rail does. It asks without
        // forgetting: a tap can land while the account's rows are still the stale cache, which is no
        // basis for deciding a memory is dead.
        let outcome = rememberedChatOutcomeForActiveAccount()
        guard let chat = outcome.chat ?? mostRecentChat(in: activeChats) else {
            if isShowingSettings {
                selection = nil
            }
            return
        }
        withRememberedChatPreserved(outcome.preservesMemory) { selectChat(chat) }
    }

    /// Choose a signed-in identity when the previous account no longer drives the workspace.
    /// The shell delivers any pending Settings destination to its own window.
    func selectAccountFromSettings(_ account: AccountItem) {
        guard !account.signedOut, account.id != activeAccountId else { return }
        switchActiveAccount(account, finalSelection: nil)
        WorkspaceAccountPresentation.chooserSelectedAccount.post(from: self)
    }

    func switchActiveAccount(_ account: AccountItem, finalSelection: WorkspaceSelection?) {
        prepareForActiveAccountSwitch(to: account, preservingMessageCacheFor: nil)
        selection = finalSelection
        if case .chat(let chatId)? = finalSelection {
            beginTimelineInitialLoadIfNeeded(groupIdHex: chatId)
        }
        Task {
            await reloadChats()
            // That chat came from rows cached when this account was last active, which miss what
            // its other devices did since. A chat left there is filed under Left by the fresh rows,
            // where the Active filter has no row for it, so choose again unless the user has.
            // (A chat archived or gone there already moved the selection during the reload.)
            if case .chat? = finalSelection, selection == finalSelection, activeAccountId == account.id,
                selectedChat?.belongsToLeft == true
            {
                selection = nil
                await selectInitialChatIfNeeded()
                return
            }
        }
    }

    /// Performs all account-scoped teardown before any chat or message reloads run.
    /// Keeping listener stops, cache pruning, peer-profile invalidation, and
    /// observability refresh together prevents reloads from seeing stale account state.
    func prepareForActiveAccountSwitch(
        to account: AccountItem,
        preservingMessageCacheFor groupIdHex: String?
    ) {
        invalidateSidebarMessageSearch(clearQuery: true)
        leaveActiveConversation()
        cancelChatListReload()
        cancelChatListEnrichment()
        closeGroupDetails()
        clearEnteredLoginIdentity()
        activeAccountId = account.id
        invalidateNotificationSettingsOperations()
        preferences.savedActiveAccountId = account.id
        chatListFilter = .active
        archivingChatId = nil
        // Destructive-action dialogs name a group id, which is only meaningful for the account that
        // opened them; a confirmation surviving the switch would act on the wrong account's chat.
        clearPendingChatDestructiveActions()
        // Settings → Profile is showing account A's name in an open editor and a seal earned by
        // account A's address. Neither survives the switch: B's settings load writes the new draft,
        // and an edit session left open over it would let A's baseline be restored onto B.
        // The web image picker is shared across profiles too, so close it before B can inherit
        // A's search or selected tile; its search model goes with the sheet.
        closeProfileImagePicker()
        resetProfileEditingState()
        closeNewChatComposer()
        resetComposeContacts()
        clearFollows()
        pruneMessageCache(keeping: groupIdHex)
        clearConversationMetadata()
        clearMediaReferenceResolutionCache()
        // Lookup caches are scoped to the active account's view (directory display names and
        // group membership visibility can differ per account); drop them on switch so the new
        // account does not inherit stale cross-account entries (whitenoise-mac#8/#9).
        peerProfileFFICache.removeAll()
        clearPeerProfileRefreshState()
        clearGroupMemberCache()
        groupImagePayloadCache.removeAll()
        // Read markers are keyed by groupIdHex only; stale entries from the
        // previous account suppress the first legitimate advance for a shared
        // group id under the new identity. See #429.
        lastMarkedReadMarkers.removeAll()
        lastConfirmedReadMarkers.removeAll()
        refreshObservabilityRuntime()
    }

    func activateReadyState() async {
        await configureObservabilityRuntimeBestEffort()
        phase = .ready
        await refreshNotificationAuthorizationStatus()
        await loadNotificationSettings()
        await reloadChats()
        startNotificationListener()
        flushPendingDeepLinkIfReady()
    }

    private static func elapsedMilliseconds(since startedAt: UInt64) -> UInt64 {
        (DispatchTime.now().uptimeNanoseconds - startedAt) / 1_000_000
    }

    func recordForegroundLocalReady(since startedAt: UInt64) {
        guard case .ready = phase, let client else { return }
        client.recordHostPerformance(
            operation: .foregroundLocalReady,
            durationMs: Self.elapsedMilliseconds(since: startedAt),
            outcome: .success
        )
    }

    /// Removes `account`'s expired disappearing messages, which MDK decides, along with this app's
    /// copies of their attachments. MDK names those in this one report, so they go whichever profile
    /// is open. Returns whether any of it failed, so `RetentionSweepScheduler` waits before retrying.
    func sweepExpiredRetention(of account: AccountItem) async -> Bool {
        guard let client else { return false }
        let nowMs = UInt64(max(0, Date().timeIntervalSince1970 * 1_000))
        guard let report = try? await client.sweepExpiredRetention(accountRef: account.accountRef, nowMs: nowMs)
        else { return true }

        let expiredMedia = Set(report.groups.flatMap(\.mediaCiphertextSha256).map { $0.lowercased() })
        if !expiredMedia.isEmpty {
            // One still downloading, or still being written, would put its file back after the purge.
            for (cacheID, download) in mediaAttachmentDownloadTasks
            where download.cacheKey.accountId == account.id
                && expiredMedia.contains(download.cacheKey.ciphertextSha256)
            {
                mediaAttachmentDownloadTasks[cacheID] = nil
                download.task.cancel()
                mediaDiskStoreTasks.removeValue(forKey: cacheID)?.task.cancel()
            }
            await mediaDiskCache.purgeEntries(accountId: account.id, ciphertextSha256s: Array(expiredMedia))
            await refreshMediaCacheFootprint()
        }

        let prunedGroupIds = Set(
            report.groups.filter { $0.status == .pruned && $0.prunedMessages > 0 }.map(\.groupIdHex))
        if !prunedGroupIds.isEmpty, activeAccountId == account.id {
            for groupIdHex in prunedGroupIds {
                clearMediaReferenceResolutionCache(forAccountId: account.id, groupIdHex: groupIdHex)
                // Leave the open chat's timeline store alone: its active ConversationViewModel owns
                // its window replacement and may already have applied the post-sweep snapshot.
                if selectedChat?.id != groupIdHex {
                    messageTimelineStores[groupIdHex]?.clear()
                }
            }
            await reloadChats(forceFreshSnapshot: true)
        }

        return report.groups.contains { $0.status == .failed }
    }

    func showLogin() {
        authenticationMode = .login
        clearEnteredLoginIdentity()
        remoteSignerSignIn.reset()
        lastError = nil
    }

    /// Opens the NIP-46 remote-signer sign-in pane. When a `bunker://` URI was pasted directly
    /// into the Private Key field, scrubs that field and starts at permission review.
    func showRemoteSigner(pastedLink: String? = nil) {
        clearEnteredLoginIdentity()
        lastError = nil
        authenticationMode = .remoteSigner
        if let pastedLink {
            Task { [weak self] in
                guard let self else { return }
                await self.remoteSignerSignIn.beginFromPastedLink(pastedLink) { [weak self] in
                    await self?.clientForAuthentication()
                }
            }
        } else {
            remoteSignerSignIn.reset()
        }
    }

    func cancelRemoteSigner() {
        remoteSignerSignIn.reset()
        authenticationMode = .login
        lastError = nil
    }

    /// Open the onboarding surface to add an identity alongside the ones already on this Mac.
    ///
    /// This is the whole of Settings' `Add Profile` row — the last caller left. Adding an
    /// identity once had two competing answers: a bespoke Settings sheet with its own key field
    /// and its own pair of buttons, and a `Use another account` button on the pane that stood in
    /// for the app when nothing was signed in. The sheet's was a second, worse copy of a flow
    /// that already exists, and that pane is gone — with nothing signed in the app opens this
    /// flow itself rather than listing the deactivated identities on this Mac. What is left is
    /// the panes in `Views/Onboarding`, which is what `wn-ios-prototype`'s `AddProfileFlow` does
    /// too: it presents `WelcomeView` and pushes the *real* `LoginView` and `SignUpView` rather
    /// than reimplementing either.
    ///
    /// The Settings caller is `SettingsAccountSwitcherCard`'s second row, unconditionally. That
    /// row used to read `Add Account` with one identity on this Mac and `Switch Account` with
    /// more, the latter opening a popover instead of calling this — so the same row meant two
    /// different things depending on state the user had not thought about.
    ///
    /// The existing conversation stays selected for Cancel. The Settings window owns the
    /// originating page when the user entered from there.
    func showAccountOnboarding() {
        // Stop any in-progress voice recording or live conversation state before onboarding
        // replaces the messenger chrome (#311).
        leaveActiveConversation()
        authenticationMode = .landing
        clearEnteredLoginIdentity()
        remoteSignerSignIn.reset()
        lastError = nil
        phase = .onboarding
    }

    /// Whether the onboarding surface has an app behind it to return to.
    ///
    /// Derived rather than stored, because a flag saying the same thing could fall out of step
    /// with the phase it describes. Every *other* route into `.onboarding` is taken precisely
    /// because there is nothing else to show — a first launch, the last account signed out or
    /// removed, a wipe — and each one leaves `signedInAccounts` empty. So a signed-in identity
    /// in this phase means someone chose to be here and is owed a way out.
    ///
    /// Reads `signedInAccounts`, not `accounts`: the deactivated identities on this Mac stay in
    /// the latter, and counting them here would draw a `Cancel` whose `.ready` destination has no
    /// account to render — the pane the user just came from because nothing was signed in.
    var canLeaveAccountOnboarding: Bool {
        phase == .onboarding && !signedInAccounts.isEmpty
    }

    /// Leave the onboarding surface without adding anything — the prototype's `Cancel`.
    ///
    /// Restores the phase and nothing else: no account changed hands, so there is no state to
    /// rebuild and `activateReadyState()`'s reloads would be work done for a user who pressed
    /// cancel. What it does scrub is the key field, because Cancel is one of the exits #32 is
    /// about: a typed-but-unsubmitted nsec must not outlive the pane it was typed into.
    func leaveAccountOnboarding(returningToSettings: Bool = true) {
        guard canLeaveAccountOnboarding, !isAuthenticating else { return }
        authenticationMode = .landing
        clearEnteredLoginIdentity()
        remoteSignerSignIn.reset()
        lastError = nil
        phase = .ready
        if returningToSettings {
            WorkspaceAccountPresentation.cancelledAddProfile.post(from: self)
        }
    }

    func cancelLogin() {
        authenticationMode = .landing
        clearEnteredLoginIdentity()
        remoteSignerSignIn.reset()
        lastError = nil
    }

    /// Scrubs the entered nsec (private key) from `loginIdentity` so it does not
    /// linger in observable memory longer than necessary. Used on login exit
    /// paths and when navigating away from the login / add-account UI. See #32.
    func clearEnteredLoginIdentity() {
        guard !loginIdentity.isEmpty else { return }
        loginIdentity = ""
    }

    func signUp() async {
        guard !isAuthenticating else { return }
        lastError = nil
        authenticationActivity = .signUp
        defer { authenticationActivity = nil }

        guard let client = await clientForAuthentication() else { return }

        do {
            let existingAccountLabels = Set(accounts.map(\.accountRef))
            let creation = try await client.createIdentityWithProfile(
                defaultRelays: MarmotClient.accountRelays,
                bootstrapRelays: MarmotClient.seedRelays,
                inboxRelays: MarmotClient.seedRelays
            )
            // MDK coalesces generated-identity calls while an earlier account is still
            // publishing. Never activate an existing identity as though this attempt created it.
            guard !existingAccountLabels.contains(creation.account.label) else {
                throw MarmotKitError.AccountSetupRetryRequired
            }
            // `refreshAccounts(preferred:)` commits activeAccountId/UserDefaults
            // and clears selection; wait until start succeeds so a failure keeps
            // the previous ready account intact (#333).
            try await bringRuntimeOnline(client)
            try await refreshAccounts(preferred: creation.account)
            authenticationMode = .landing
            // Read before `activateReadyState()`: it goes `.ready` part-way through, after which a
            // switch from Settings can land on a different identity. See
            // `presentImprovementsPromptIfNeeded(forEnteredAccountIdHex:)`.
            let enteredAccountIdHex = activeAccount?.accountIdHex
            await activateReadyState()
            await presentImprovementsPromptIfNeeded(forEnteredAccountIdHex: enteredAccountIdHex)
        } catch {
            lastError = UserFacingError.message(for: error)
        }
    }

    /// Signs in with the entered private key. Returns the profile on this Mac that key belongs to
    /// when another of its devices unlinked this Mac (`AccountUnlinked`): it can't sign in as it is,
    /// so the shell offers to delete it, after which signing in links this Mac anew.
    /// An Add Profile sheet can follow the new checkpoint once this sign-in has installed it.
    @discardableResult
    func login(onSetupStarted: ((String) -> Void)? = nil) async -> AccountItem? {
        guard !isAuthenticating else { return nil }
        let identity = loginIdentity.trimmingCharacters(in: .whitespacesAndNewlines)
        // Private keys only, whoever calls: the pane already disables Sign In for anything else,
        // and an `npub1…` the core would accept as a read-only account must not get in another way.
        guard LoginIdentityDraft(identity).isSubmittable else { return nil }

        lastError = nil
        authenticationActivity = .login
        // Scrub the entered nsec (private key) on every exit path so it never
        // outlives the login call, including failures. See issue #32.
        defer {
            authenticationActivity = nil
            clearEnteredLoginIdentity()
        }

        guard let client = await clientForAuthentication() else { return nil }

        do {
            let options = OnboardingOptionsFfi(
                defaultRelays: MarmotClient.accountRelays,
                discoveryRelays: MarmotClient.seedRelays,
                inboxRelays: MarmotClient.seedRelays
            )
            let snapshot: OnboardingSnapshotFfi
            do {
                snapshot = try await client.beginOnboarding(nsec: identity, options: options)
            } catch MarmotKitError.OnboardingActionUnavailable {
                // Accounts created by an older release may predate the durable checkpoint.
                // Preserve their established login path; every new import uses onboarding.
                let summary = try await client.login(
                    identity: identity,
                    defaultRelays: MarmotClient.accountRelays,
                    bootstrapRelays: MarmotClient.seedRelays,
                    inboxRelays: MarmotClient.seedRelays
                )
                try await bringRuntimeOnline(client)
                try await refreshAccounts(preferred: summary)
                authenticationMode = .landing
                let enteredAccountIdHex = activeAccount?.accountIdHex
                await activateReadyState()
                await presentImprovementsPromptIfNeeded(forEnteredAccountIdHex: enteredAccountIdHex)
                Task { [weak self] in await self?.refreshAccountProfiles() }
                return nil
            }
            let summaries = try await FFIExecutor.run { try client.listAccounts() }
            guard let summary = summaries.first(where: { $0.accountIdHex == snapshot.accountIdHex }) else {
                throw MarmotKitError.OnboardingRequired
            }
            // `refreshAccounts(preferred:)` commits activeAccountId/UserDefaults
            // and clears selection; wait until start succeeds so a failure keeps
            // the previous ready account intact (#333).
            try await bringRuntimeOnline(client)
            try await refreshAccounts(preferred: summary)
            authenticationMode = .landing
            guard snapshot.ready, !snapshot.cancellationPending else {
                // AccountScope restores this durable snapshot and owns every subsequent
                // command. Keeping the app in onboarding makes termination/relaunch resume
                // the same checkpoint instead of opening a partially prepared account.
                phase = .onboarding
                onSetupStarted?(snapshot.accountIdHex)
                return nil
            }
            // Read before `activateReadyState()`: it goes `.ready` part-way through, after which a
            // switch from Settings can land on a different identity. See
            // `presentImprovementsPromptIfNeeded(forEnteredAccountIdHex:)`.
            let enteredAccountIdHex = activeAccount?.accountIdHex
            await activateReadyState()
            await presentImprovementsPromptIfNeeded(forEnteredAccountIdHex: enteredAccountIdHex)
            Task { [weak self] in await self?.refreshAccountProfiles() }
            return nil
        } catch MarmotKitError.AccountUnlinked(let accountRef) {
            lastError = UserFacingError.message(for: MarmotKitError.AccountUnlinked(accountRef: accountRef))
            if !accounts.contains(where: { $0.accountRef == accountRef }) {
                _ = try? await accountRoster.reload(from: client)
            }
            return accounts.first { $0.accountRef == accountRef }
        } catch {
            lastError = SignInFailure.message
            return nil
        }
    }

    /// Adopts an already-verified `Ready` NIP-46 remote-signer session into MDK's durable
    /// interactive onboarding flow (`beginNip46Onboarding`), falling back to `nip46Login` when
    /// `OnboardingActionUnavailable` is returned. Mirrors `login(onSetupStarted:)`.
    func completeNip46SignIn(
        session: any Nip46SessionHandle,
        onSetupStarted: ((String) -> Void)? = nil
    ) async -> RemoteSignerSignInModel.AdoptionOutcome {
        guard !isAuthenticating else {
            return .failed(L10n.string("Another sign-in is already in progress."))
        }
        lastError = nil
        authenticationActivity = .remoteSigner
        defer {
            authenticationActivity = nil
            clearEnteredLoginIdentity()
        }

        guard let client = await clientForAuthentication() else {
            return .failed(lastError ?? L10n.string("Couldn’t start White Noise right now. Try again."))
        }

        do {
            let options = OnboardingOptionsFfi(
                defaultRelays: MarmotClient.accountRelays,
                discoveryRelays: MarmotClient.seedRelays,
                inboxRelays: MarmotClient.seedRelays
            )
            let snapshot: OnboardingSnapshotFfi
            do {
                snapshot = try await client.beginNip46Onboarding(session: session, options: options)
            } catch MarmotKitError.OnboardingActionUnavailable {
                let summary = try await client.nip46Login(
                    session: session,
                    defaultRelays: MarmotClient.accountRelays,
                    bootstrapRelays: MarmotClient.seedRelays,
                    inboxRelays: MarmotClient.seedRelays
                )
                try await bringRuntimeOnline(client)
                try await refreshAccounts(preferred: summary)
                authenticationMode = .landing
                let enteredAccountIdHex = activeAccount?.accountIdHex
                await activateReadyState()
                await presentImprovementsPromptIfNeeded(forEnteredAccountIdHex: enteredAccountIdHex)
                Task { [weak self] in await self?.refreshAccountProfiles() }
                return .completed
            }

            let summaries = try await FFIExecutor.run { try client.listAccounts() }
            guard let summary = summaries.first(where: { $0.accountIdHex == snapshot.accountIdHex }) else {
                throw MarmotKitError.OnboardingRequired
            }
            try await bringRuntimeOnline(client)
            try await refreshAccounts(preferred: summary)
            authenticationMode = .landing
            guard snapshot.ready, !snapshot.cancellationPending else {
                phase = .onboarding
                onSetupStarted?(snapshot.accountIdHex)
                return .completed
            }
            let enteredAccountIdHex = activeAccount?.accountIdHex
            await activateReadyState()
            await presentImprovementsPromptIfNeeded(forEnteredAccountIdHex: enteredAccountIdHex)
            Task { [weak self] in await self?.refreshAccountProfiles() }
            return .completed
        } catch MarmotKitError.AccountUnlinked(let accountRef) {
            if !accounts.contains(where: { $0.accountRef == accountRef }) {
                _ = try? await accountRoster.reload(from: client)
            }
            if let account = accounts.first(where: { $0.accountRef == accountRef }) {
                return .accountUnlinked(account)
            }
            return .failed(RemoteSignerErrorCopy.message(for: MarmotKitError.AccountUnlinked(accountRef: accountRef)))
        } catch {
            return .failed(RemoteSignerErrorCopy.message(for: error))
        }
    }

    func removeActiveAccount() async {
        guard let activeAccount else { return }
        await removeAccount(activeAccount)
    }

    /// Reveal the active account's raw private key as an `nsec1…` bech32 string for
    /// in-app backup. SENSITIVE: the core logs this and downgrades the audit data
    /// mode. Returns `nil` (and sets `lastError`) on failure.
    func revealActiveAccountNsec() async -> String? {
        guard let client, let activeAccount else { return nil }
        let accountId = activeAccount.id
        let accountRef = activeAccount.accountRef
        setSettingsError(nil, accountId: accountId)
        do {
            return try await FFIExecutor.run { try client.revealNsec(accountRef: accountRef) }
        } catch {
            setSettingsError(UserFacingError.message(for: error), accountId: accountId)
            return nil
        }
    }

    /// Export the active account's private key as a passphrase-encrypted NIP-49
    /// `ncryptsec1…` string. Returns `nil` (and reports a Settings error) on failure.
    func exportActiveAccountEncryptedKey(passphrase: String) async -> String? {
        guard let client, let activeAccount else { return nil }
        let accountId = activeAccount.id
        let accountRef = activeAccount.accountRef
        setSettingsError(nil, accountId: accountId)
        do {
            return try await FFIExecutor.run {
                try client.exportEncryptedSecretKey(accountRef: accountRef, passphrase: passphrase)
            }
        } catch {
            setSettingsError(UserFacingError.message(for: error), accountId: accountId)
            return nil
        }
    }

    /// Write the active account's private key to a file the reader picks.
    ///
    /// The destination is asked for *before* the key is fetched, and that order is the point:
    /// `revealNsec` is an audited call that downgrades the core's audit data mode for this
    /// account, so a save panel the reader cancels must not have cost them that. Nothing is
    /// fetched, and nothing is logged, until there is somewhere to put it.
    ///
    /// `passphrase` is required for `.encrypted` and ignored for `.raw`. Returns true when a file
    /// was written; false when the reader cancelled, when the account has no local key, or when
    /// the write failed — `lastError` carries the reason in the last case.
    @discardableResult
    func exportActiveAccountPrivateKey(
        _ kind: PrivateKeyExportKind,
        passphrase: String = ""
    ) async -> Bool {
        guard !isExportingPrivateKey, let exportingAccount = activeAccount, exportingAccount.localSigning else {
            return false
        }
        let suggestedFilename = L10n.string(kind.suggestedFilenameKey)
        guard let destinationURL = privateKeyExportDestinationPicker(suggestedFilename, kind.contentType) else {
            return false
        }
        // The identity is pinned across the panel. `NSSavePanel.runModal()` spins a nested run
        // loop, which drains the main queue, so main-actor work queued before the panel opened can
        // resume while it is up — and the key material below is fetched from `activeAccount`, not
        // from whatever was active when the reader asked. Bailing here costs nothing: the panel is
        // answered but nothing has been fetched, so no audited call has happened yet.
        guard activeAccount?.id == exportingAccount.id else { return false }

        isExportingPrivateKey = true
        defer { isExportingPrivateKey = false }

        let keyMaterial: String?
        switch kind {
        case .encrypted:
            keyMaterial = await exportActiveAccountEncryptedKey(passphrase: passphrase)
        case .raw:
            keyMaterial = await revealActiveAccountNsec()
        }
        // Both helpers already set `lastError` on failure, so a nil here is reported.
        guard let keyMaterial else { return false }
        // Checked again after the fetch, because the helpers read `activeAccount` themselves and
        // an `await` is a suspension point. This is the check that keeps the *file* honest: one
        // account's key must never land in a file the reader asked for while another was active.
        guard activeAccount?.id == exportingAccount.id else { return false }

        do {
            // `.atomic` so a failed write cannot leave a truncated key behind under a name that
            // claims to be a backup, and `.completeFileProtection` so the file is not readable
            // while the volume is locked. The sandbox grants write access to exactly the URL the
            // panel returned — see `App Sandbox` in the entitlements.
            try kind.fileContents(forKeyMaterial: keyMaterial).write(
                to: destinationURL,
                options: [.atomic, .completeFileProtection]
            )
            return true
        } catch {
            setSettingsError(UserFacingError.message(for: error), accountId: exportingAccount.id)
            return false
        }
    }

    /// The production save panel for a private-key export.
    ///
    /// A panel rather than a fixed location because the sandbox has no other way to grant a write
    /// outside the container: this app holds `files.user-selected.read-write` and nothing wider, so
    /// a path assembled in code fails even when it resolves (see the container-symlink case).
    static func choosePrivateKeyExportDestination(
        suggestedFilename: String,
        contentType: UTType
    ) -> URL? {
        let panel = NSSavePanel()
        panel.title = L10n.string("Export Private Key")
        panel.prompt = L10n.string("Export")
        panel.nameFieldStringValue = suggestedFilename
        panel.allowedContentTypes = [contentType]
        panel.allowsOtherFileTypes = false
        panel.canCreateDirectories = true
        panel.isExtensionHidden = false
        guard panel.runModal() == .OK else { return nil }
        return panel.url
    }

    /// Removes a single identity (any account, not just the active one) from this Mac.
    /// Deletes the account's private key and local Marmot/MLS state via the runtime, then
    /// updates `accounts`/`chatsByAccount`. When the removed account is the active one, the
    /// in-memory message/profile caches are cleared and the user is asked to choose one of the
    /// remaining signed-in accounts — or the app switches straight into the only one left, or
    /// returns to onboarding when none remain.
    /// A signed-in account goes through MDK's sign-out-and-wipe, which with linked devices first
    /// hands this device's removal to them (about 30 seconds) and otherwise leaves its chats and
    /// deletes its KeyPackage slot. One another device unlinked goes through it too, as MDK asks,
    /// which then only clears it here. Either way its report is returned for the shell to show. An
    /// account the user signed out has nothing left to tell the network, so it is removed locally
    /// and returns nil.
    enum AccountRemovalErrorTarget {
        case settings
        case mainWindow
        case none
    }

    @discardableResult
    func removeAccount(
        _ account: AccountItem,
        errorTarget: AccountRemovalErrorTarget = .settings,
        postSettingsHandoff: Bool = true
    ) async
        -> WipeOutcomeFfi?
    {
        await removeAccountResult(
            account,
            errorTarget: errorTarget,
            postSettingsHandoff: postSettingsHandoff
        ).outcome
    }

    /// Removes `account` and returns both its wipe report and any failure message directly to the
    /// caller, so Settings' Delete Profile flow never has to inspect or clear a shared error channel
    /// that another profile may have written to while removal was in flight.
    func removeAccountResult(
        _ account: AccountItem,
        errorTarget: AccountRemovalErrorTarget = .settings,
        postSettingsHandoff: Bool = true
    ) async -> (outcome: WipeOutcomeFfi?, errorMessage: String?) {
        guard let client, !isAccountMutationInProgress else { return (nil, nil) }

        let originAccountId = activeAccountId
        switch errorTarget {
        case .settings:
            setSettingsError(nil, accountId: originAccountId)
        case .mainWindow:
            lastError = nil
        case .none:
            break
        }
        isRemovingAccount = true
        defer { isRemovingAccount = false }

        let removedAccountId = account.id
        let removedAccountIdHex = account.accountIdHex
        let wasActive = activeAccountId == removedAccountId
        let selectedGroupId = wasActive ? selectedChat?.id : nil
        suppressMediaDiskStores(forAccountId: removedAccountId)
        defer { resumeMediaDiskStores(forAccountId: removedAccountId) }
        if account.unlinked {
            // Once removed it is out of the list every later sweep reads.
            await localNotificationCenter.removeNotifications(
                forAccountIdHexes: [removedAccountIdHex.lowercased()], includingIdentifiers: [])
        }
        // Outside the `do`: a wipe that went through is still reported if a later step fails.
        var outcome: WipeOutcomeFfi?
        // MDK answered that it no longer holds the account, so it is gone too.
        var alreadyGone = false
        do {
            if wasActive {
                cancelChatListReload()
                cancelChatListEnrichment()
            }
            // An account another device unlinked is signed out too, but MDK asks for its wipe: for an
            // unlinked device it skips the relay stages and clears what's left here, reporting what
            // didn't finish. One the user signed out has nothing left to tell the network.
            do {
                if account.signedOut, !account.unlinked {
                    try await client.removeAccount(accountRef: account.accountRef)
                } else {
                    outcome = try await client.signOutAndWipe(accountRef: account.accountRef)
                }
            } catch MarmotKitError.UnknownAccount {
                // MDK no longer holds it (an earlier wipe that reported unfinished cleanup still
                // removed it), so it is gone: finish the removal here rather than restore it.
                alreadyGone = true
            }
            removeChatRestorationTarget(forOwnerAccountIdHex: removedAccountIdHex)
            clearComposerDrafts(forAccountId: removedAccountId)
            purgeHiddenMessages(accountId: removedAccountId)
            purgePinnedChats(accountId: removedAccountId)
            purgeContactNicknames(ownerAccountIdHex: removedAccountIdHex)
            purgeRememberedDirectPeers(accountId: removedAccountId)
            MessageTranslationSettingsFileStore.purge(
                accountId: removedAccountId, storageRootPath: client.storageRootPath)
            await mediaDiskCache.purgeAccount(removedAccountId)
            await LinkPreviewLoader.shared.purgeAccount(removedAccountIdHex)
            clearMediaReferenceResolutionCache(forAccountId: removedAccountId)
            // MDK has removed it, so a list that can't be read now mustn't bring the session back.
            // Nothing is reported: the app carries on from the installed list, and the user's
            // delete went through.
            do {
                try await accountRoster.reload(from: client)
            } catch  where !(error is CancellationError) {
                accountRoster.markRemoved(accountId: removedAccountId)
            }
            // Once MDK's wipe returns, the account ref is no longer valid (its documented contract),
            // whatever the cleanup report says: the report tells the user what didn't finish, and the
            // profile goes either way. The same when MDK says it holds no such account. A read that
            // lagged MDK and still lists it doesn't keep it.
            if outcome != nil || alreadyGone { accountRoster.markRemoved(accountId: removedAccountId) }
            removeChats(forAccountId: removedAccountId)

            // `activeAccountId` may have changed during the await above — e.g. the user
            // selected an account from settings while this removal was in flight. Decide
            // recovery from the post-await state, not the pre-await `wasActive` snapshot,
            // so we never leave `activeAccountId`/UserDefaults pointing at a removed
            // account. Reset only when the post-await active account is gone.
            let activeAccountInvalid =
                activeAccountId == nil
                || !accounts.contains(where: { $0.id == activeAccountId })

            if activeAccountInvalid {
                resetActiveAccountUIState()
            } else {
                // Decoded peer/group avatars derive from account contacts' attacker-controlled
                // `picture` URLs. The decoded-image cache is process-lifetime and global rather than
                // account-partitioned, so evict it after every successful background-account removal.
                // Active-account removal clears it through `resetActiveAccountUIState()`. See #177.
                RemoteImageCaches.clearAll()
            }
            // The GIF cache remembers media URLs from the removed account's chats; clear it on
            // either branch (kept out of `resetActiveAccountUIState()`, which is not to grow).
            GiphyPlaybackCache.shared.removeAll()

            // Deliberately `signedInAccounts`, not `accounts`: removing the last signed-in
            // identity while a deactivated one remains on this Mac leaves nothing to render, and
            // the fall-through below would reselect nothing and stay in `.ready`.
            if signedInAccounts.isEmpty {
                activeAccountId = nil
                invalidateNotificationSettingsOperations()
                preferences.savedActiveAccountId = nil
                selection = nil
                authenticationMode = .landing
                clearEnteredLoginIdentity()
                phase = .onboarding
                notificationSettings = .defaults
                return (outcome, nil)
            }

            // Reselecting and reloading is only required when the account currently
            // driving the UI was removed (directly, or via a racing selection of the
            // soon-to-be-removed account). Removing a background identity that leaves a
            // still-valid active account untouched needs no reselection.
            // Deleting the profile the user was in, with others still signed in, asks which one
            // to continue with — iOS's account exit does the same — rather than silently moving
            // into whichever identity `accounts` happens to list first. The shell keeps the
            // Settings destination until the chooser supplies an account.
            // A racing selection of a still-valid account is the user's choice already, and a
            // racing selection of the removed one leaves the old active account to restore.
            if wasActive, activeAccountInvalid {
                // A chooser with a single row is no choice: with exactly one profile left, go
                // straight into it, still on the settings page the deletion left.
                if signedInAccounts.count == 1, let remaining = signedInAccounts.first {
                    switchActiveAccount(remaining, finalSelection: nil)
                    if postSettingsHandoff {
                        WorkspaceAccountPresentation.settingsHandoff.post(from: self)
                    }
                    await configureObservabilityRuntimeBestEffort()
                    await loadSettingsData()
                    return (outcome, nil)
                }
                activeAccountId = nil
                invalidateNotificationSettingsOperations()
                preferences.savedActiveAccountId = nil
                notificationSettings = .defaults
                selection = nil
                if postSettingsHandoff {
                    WorkspaceAccountPresentation.settingsHandoff.post(from: self)
                }
                return (outcome, nil)
            }

            if activeAccountInvalid {
                if postSettingsHandoff {
                    restoreOrSelectFirstAccount()
                    selection = nil
                    WorkspaceAccountPresentation.settingsHandoff.post(from: self)
                    await configureObservabilityRuntimeBestEffort()
                    await loadSettingsData()
                    await reloadChats()
                } else if signedInAccounts.count == 1, let remaining = signedInAccounts.first {
                    switchActiveAccount(remaining, finalSelection: nil)
                    await configureObservabilityRuntimeBestEffort()
                    await loadSettingsData()
                    await reloadChats()
                } else {
                    // With 2+ signed-in profiles after a non-Settings removal (e.g. Delete
                    // Everything from the remote-unlink alert), keep the profile chooser in the
                    // main window without popping Settings open, and clear any stale active id.
                    activeAccountId = nil
                    invalidateNotificationSettingsOperations()
                    preferences.savedActiveAccountId = nil
                    notificationSettings = .defaults
                    selection = nil
                }
            }
            return (outcome, nil)
        } catch {
            if wasActive, activeAccountId == removedAccountId {
                await restoreReadySessionAfterInterruptedMutation(selectedGroupId: selectedGroupId)
            }
            let errorMessage = UserFacingError.message(for: error)
            switch errorTarget {
            case .settings:
                setSettingsError(errorMessage, accountId: originAccountId)
            case .mainWindow:
                lastError = errorMessage
            case .none:
                break
            }
            return (outcome, errorMessage)
        }
    }

    /// Clears all active-account-scoped in-memory UI state (conversation resources,
    /// timelines, caches, drafts, settings snapshots). Shared by account removal and sign-out.
    func resetActiveAccountUIState() {
        leaveActiveConversation()
        cancelChatListReload()
        cancelChatListEnrichment()
        cachedMessageChatIds.removeAll()
        for store in messageTimelineStores.values {
            store.clear()
        }
        messageTimelineStores.removeAll()
        mediaDownloads.removeAll()
        clearMediaReferenceResolutionCache()
        peerProfileFFICache.removeAll()
        clearPeerProfileRefreshState()
        clearGroupMemberCache()
        groupImagePayloadCache.removeAll()
        // Active-account teardown must evict decoded peer/group avatars held in the
        // process-lifetime image cache; profile metadata alone is not enough. See #177/#288.
        RemoteImageCaches.clearAll()
        timelinePagingByChat.removeAll()
        clearConversationMetadata()
        // Read markers are keyed by groupIdHex; leaving them behind both retains a
        // record of which messages the signed-out identity read and lets a recurring
        // group id suppress the first legitimate read-mark advance after re-login. The
        // delivered-notification keys are likewise account-scoped residue. See #241.
        lastMarkedReadMarkers.removeAll()
        lastConfirmedReadMarkers.removeAll()
        deliveredNotificationKeys.removeAll()
        deliveredNotificationKeyOrder.removeAll()
        resetAccountScopedGroupAndNewChatUIState()
        // Sign-out and account removal reach onboarding without going through
        // `prepareForActiveAccountSwitch` when no signed-in account remains, so the destructive
        // -action dialogs have to be dropped here too — they name a group id belonging to the
        // account being torn down.
        clearPendingChatDestructiveActions()
        profileDraft = ProfileDraft()
        resetProfileEditingState()
    }

    private func resetAccountScopedGroupAndNewChatUIState() {
        isNewChatComposerVisible = false
        resetNewChatComposer()
        resetComposeContacts()
        clearFollows()
        isResolvingNewChat = false
        isCreatingChat = false

        isGroupImagePickerPresented = false
        closeProfileImagePicker()
        profileImageUploadGeneration &+= 1
        isUploadingProfileImage = false

        closeGroupDetails()
        groupTranscriptExportTask = nil
    }

    /// Non-destructive sign-out: retains the account's local data but deactivates
    /// it (and cleans up its relay key packages). If it was the active account, the
    /// user is asked to choose one of the remaining signed-in accounts (`ProfileChooserView`),
    /// the app switches straight into the only one left, or it returns to onboarding when none
    /// remain.
    func signOutAccount(_ account: AccountItem) async {
        guard let client, !isAccountMutationInProgress else { return }
        let originAccountId = activeAccountId
        setSettingsError(nil, accountId: originAccountId)
        isSigningOutAccount = true
        defer { isSigningOutAccount = false }

        let wasActive = activeAccountId == account.id
        let selectedGroupId = wasActive ? selectedChat?.id : nil
        do {
            await flushComposerDraftPersistence(forAccountId: account.id)
            if wasActive {
                cancelChatListReload()
                cancelChatListEnrichment()
            }
            // Another device's unlink signs the account out in MDK before the app hears of it, so a
            // Sign Out racing that event has only the app's side left (`AccountExit`). MDK's own
            // summary answers that; names and pictures aren't needed for it.
            let alreadySignedOut =
                (try? await FFIExecutor.run { try client.listAccounts() })?
                .first(where: { $0.accountIdHex.lowercased() == account.accountIdHex.lowercased() })?.signedOut == true
            if !alreadySignedOut {
                _ = try await client.signOut(accountRef: account.accountRef, deleteKeyPackages: true)
            }
            // MDK has signed it out, so a list that can't be read now mustn't bring the session back.
            accountRoster.markSignedOut(accountId: account.id)
            try await AccountExit.finishSigningOut(accountId: account.id, in: self, client: client)
        } catch {
            if wasActive, activeAccountId == account.id {
                await restoreReadySessionAfterInterruptedMutation(selectedGroupId: selectedGroupId)
            }
            setSettingsError(UserFacingError.message(for: error), accountId: originAccountId)
        }
    }

    /// Re-activate a previously signed-out account and make it the active one.
    func signInAccount(_ account: AccountItem) async {
        guard let client, !isAccountMutationInProgress else { return }
        let originAccountId = activeAccountId
        setSettingsError(nil, accountId: originAccountId)
        isSigningOutAccount = true
        defer { isSigningOutAccount = false }

        let preAwaitActiveAccountId = activeAccountId
        do {
            _ = try await client.signInAccount(accountRef: account.accountRef)
            try await accountRoster.reload(from: client)
            if let refreshed = accounts.first(where: { $0.id == account.id }) {
                let currentActiveAccount = activeAccountId.flatMap { id in
                    accounts.first { $0.id == id && !$0.signedOut }
                }
                // `activeAccountId` may have changed during the awaits above — e.g. the user
                // selected another account while this sign-in was in flight (account switching
                // is not gated by `isSigningOutAccount`). Only activate the just-signed-in
                // account when no other valid signed-in account was raced to mid-flight.
                let userRacedToDifferentAccount =
                    currentActiveAccount != nil
                    && activeAccountId != preAwaitActiveAccountId
                    && currentActiveAccount?.id != account.id
                if !userRacedToDifferentAccount {
                    switchActiveAccount(refreshed, finalSelection: nil)
                    WorkspaceAccountPresentation.settingsHandoff.post(from: self)
                    await configureObservabilityRuntimeBestEffort()
                    await loadSettingsData()
                }
            }
        } catch {
            setSettingsError(UserFacingError.message(for: error), accountId: originAccountId)
        }
    }

    func deleteAllData() async {
        guard let client, !isAccountMutationInProgress else { return }

        let originAccountId = activeAccountId
        isDeletingAllData = true
        setSettingsError(nil, accountId: originAccountId)
        suppressAllMediaDiskStores()
        defer { resumeAllMediaDiskStores() }
        defer { isDeletingAllData = false }

        let selectedGroupId = selectedChat?.id

        // Stop any in-progress voice recording before the wipe so the mic is not left hot
        // (and no plaintext audio keeps being written) while local data is deleted (#311).
        leaveActiveConversation()
        stopNotificationListener()
        cancelChatListReload()
        cancelChatListEnrichment()

        // Marmot only owns its storage root; plaintext media scratch directories live
        // outside it, so purge those before the potentially throwing Marmot deletion.
        // The encrypted media cache stays until the delete succeeds — on a pre-shutdown failure
        // the recovered session must keep its cached media intact and decryptable.
        try? await FFIExecutor.run {
            MediaPlaybackTempStore.purge()
            OutgoingMediaMetadataTempStore.purge()
            MediaUploadScratch.purge()
        }

        do {
            try await client.deleteAllLocalData()
        } catch {
            let errorMessage = UserFacingError.message(for: error)
            if let deletionError = error as? MarmotLocalDataDeletionError,
                case .runtimeInvalidated = deletionError
            {
                await mediaDiskCache.purgeAll(removeEncryptionKey: true)
                await LinkPreviewLoader.shared.purgeAll(removeEncryptionKey: true)
                transitionToPostDeletionOnboarding(storageRootPath: client.storageRootPath)
                if let recreationError = await recreateClientForOnboarding() {
                    setBackgroundStatus(recreationError.localizedDescription)
                }
                lastError = errorMessage
            } else {
                await restoreReadySessionAfterInterruptedMutation(selectedGroupId: selectedGroupId)
                setSettingsError(errorMessage, accountId: originAccountId)
            }
            return
        }

        await mediaDiskCache.purgeAll(removeEncryptionKey: true)
        await LinkPreviewLoader.shared.purgeAll(removeEncryptionKey: true)
        transitionToPostDeletionOnboarding(storageRootPath: client.storageRootPath)
        if let recreationError = await recreateClientForOnboarding() {
            lastError = recreationError.localizedDescription
        }
    }

    func restoreReadySessionAfterInterruptedMutation(selectedGroupId: String?) async {
        guard client != nil, activeAccount != nil, case .ready = phase else { return }

        startNotificationListener()
        await reloadChats(forceFreshSnapshot: true)
    }

    private func transitionToPostDeletionOnboarding(storageRootPath: String) {
        client = nil
        observabilityRuntimeGeneration &+= 1
        observabilityRuntimeConfiguration = nil
        resetToNewInstallState(storageRootPath: storageRootPath)
    }

    private func recreateClientForOnboarding() async -> Error? {
        guard client == nil else { return nil }
        do {
            let runtime = try clientFactory()
            client = runtime
            storageRootPath = runtime.storageRootPath
            await configureObservabilityRuntimeBestEffort()
            return nil
        } catch {
            client = nil
            return error
        }
    }

    /// The runtime an authentication path runs against, recreating it if onboarding tore it down.
    ///
    /// Not `private`: `completeSignUp()` lives in `WorkspaceState+SignUp.swift` and is the same
    /// kind of caller as `signUp()` and `login()` right here.
    func clientForAuthentication() async -> (any MarmotRuntime)? {
        if let client { return client }
        if let error = await recreateClientForOnboarding() {
            lastError = UserFacingError.message(for: error)
            return nil
        }
        return client
    }

    /// The bech32 `npub` form of a hex public key — the canonical, user-facing way to show
    /// a Nostr public key. Falls back to the hex until the account cache has been hydrated
    /// off the main thread.
    func npub(forAccountIdHex accountIdHex: String) -> String {
        let trimmed = accountIdHex.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return trimmed }
        return accounts.first(where: { $0.accountIdHex == trimmed })?.npub ?? trimmed
    }

    func restoreOrSelectFirstAccount() {
        if let activeAccountId,
            accounts.contains(where: { $0.id == activeAccountId && !$0.signedOut })
        {
            return
        }
        activeAccountId = accounts.first(where: { !$0.signedOut })?.id
        invalidateNotificationSettingsOperations()
        preferences.savedActiveAccountId = activeAccountId
    }

    /// Refresh public profile metadata after the local account snapshot is usable.
    /// This keeps launch fast while replacing stale fallback identifiers as soon as
    /// relay-backed profile data arrives.
    ///
    /// Names and pictures only: it never picks the profile on screen. It runs whenever the app
    /// comes to the front, and choosing there closed the profile chooser a sign-out or an unlink
    /// had just opened, moving into whichever profile was listed first. Sign-in, sign-out and
    /// removal choose.
    func refreshAccountProfiles() async {
        guard let client, !accounts.isEmpty else { return }
        // An unlink whose event the app missed (the event stream ended, say) shows up in MDK's list as
        // the profile on screen unlinked; leave it as the event would have. Only an unlink: a profile
        // merely signed out is a Sign Out still finishing, which decides for itself. Checked after
        // every read here, the local one first on every call (outside the relay refresh's guard, as
        // an earlier refresh may still be waiting on a relay) and again after the relay refresh.
        func reloadLeavingAMissedUnlink() async {
            guard (try? await accountRoster.reload(from: client)) != nil else { return }
            if let active = activeAccount, active.unlinked {
                await AccountExit.leaveSignedOutAccount(accountIdHex: active.accountIdHex, in: self)
            }
            await AccountExit.clearNotificationsForUnlinkedAccounts(in: self)
        }
        await reloadLeavingAMissedUnlink()

        guard !isRefreshingAccountProfiles else { return }
        isRefreshingAccountProfiles = true
        defer { isRefreshingAccountProfiles = false }

        let accountIds = accounts.map(\.accountIdHex)
        // Seed relays alone miss an identity published only to its own NIP-65 write relays,
        // so use the same union every peer refresh uses.
        let relays = await peerProfileLookupRelaysForActiveAccount()
        for accountIdHex in accountIds {
            try? await client.refreshProfile(accountIdHex: accountIdHex, relays: relays)
        }

        await reloadLeavingAMissedUnlink()
    }

    func refreshAccounts(preferred summary: AccountSummaryFfi) async throws {
        guard let client else { return }
        await flushComposerDraftPersistence()
        let preferredItems = try await AccountRoster.items(from: [summary], client: client)
        let preferredAccount = preferredItems.first ?? Self.accountItem(from: summary, resolved: nil)
        try await accountRoster.reload(from: client, including: preferredAccount)
        resetComposeContacts()
        clearFollows()
        let switchedAccounts = activeAccountId != preferredAccount.id
        activeAccountId = preferredAccount.id
        invalidateNotificationSettingsOperations()
        if switchedAccounts {
            // Peer names are scoped to the active account's directory view, like every other
            // switch path clears them; a sign-in or added profile must not inherit the last one's.
            peerProfileFFICache.removeAll()
            clearPeerProfileRefreshState()
            // Nor its published profile, which Save would otherwise publish under the new one.
            resetProfileEditingState()
        }
        preferences.savedActiveAccountId = preferredAccount.id
        invalidateSidebarMessageSearch(clearQuery: true)
        clearAllComposerDrafts()
        selection = nil
    }

    /// Returns once MDK's local account/runtime state is ready. Relay
    /// activation and catch-up continue asynchronously, so UI readiness no longer
    /// waits on network I/O. `start()` remains idempotent and must be called after
    /// every login/sign-up so newly added accounts get workers and subscriptions.
    func bringRuntimeOnline(_ runtime: any MarmotRuntime) async throws {
        try await runtime.start()
    }

    func resetToNewInstallState(storageRootPath: String) {
        leaveActiveConversation()
        stopNotificationListener()
        cancelChatListReload()
        cancelChatListEnrichment()
        accountRoster.clear()
        resetChats()
        clearPendingChatDestructiveActions()
        cachedMessageChatIds = []
        for store in messageTimelineStores.values {
            store.clear()
        }
        messageTimelineStores = [:]
        resetMediaDownloadStateStores()
        mediaCacheFootprintRefreshGeneration &+= 1
        mediaCacheFootprint = .zero
        isLoadingMediaCacheFootprint = false
        isClearingMediaCache = false
        mediaCacheReclaimedByteCount = nil
        mediaCacheGeneration &+= 1
        peerProfileFFICache.removeAll()
        clearPeerProfileRefreshState()
        clearGroupMemberCache()
        clearConversationMetadata()
        // "Delete All Local Data" must also evict decoded peer/group avatars held in the
        // process-lifetime decoded-image cache; those images derive from attacker-controlled
        // peer `picture` URLs and would otherwise survive the wipe in memory. See #177.
        RemoteImageCaches.clearAll()
        GiphyPlaybackCache.shared.removeAll()
        preferences.resetFeaturePreferences()
        LinkPreviewLoader.shared.clearCache()
        settingsLoadTask?.cancel()
        settingsLoadTask = nil
        settingsLoadAccountId = nil
        observabilityRuntimeGeneration &+= 1
        observabilityRuntimeConfiguration = nil
        activeAccountId = nil
        invalidateNotificationSettingsOperations()
        selection = nil
        invalidateSidebarMessageSearch(clearQuery: true)
        clearAllComposerDrafts()
        clearAllHiddenMessages()
        clearAllPinnedChats()
        clearAllContactNicknames()
        clearAllRememberedDirectPeers()
        clearChatRestorationTargets()
        dismissImprovementsPrompt()
        // Keys shipped releases wrote and nothing reads any more (the per-identity improvements
        // "offered" list, the pre-redesign sidebar width). An erased Mac keeps none of them.
        preferences.removeRetiredPreferences()
        isRefreshing = false
        isSending = false
        authenticationMode = .landing
        loginIdentity = ""
        remoteSignerSignIn.reset()
        authenticationActivity = nil
        profileDraft = ProfileDraft()
        resetProfileEditingState()
        notificationSettings = .defaults
        notificationAuthorizationStatus = .notDetermined
        isLoadingSettings = false
        isSavingProfile = false
        isRemovingAccount = false
        isSavingNotifications = false
        resetAccountScopedGroupAndNewChatUIState()
        self.storageRootPath = storageRootPath
        timelinePagingByChat = [:]
        timelineInitialLoadGroupId = nil
        lastMarkedReadMarkers = [:]
        lastConfirmedReadMarkers = [:]
        deliveredNotificationKeys = []
        deliveredNotificationKeyOrder = []
        preferences.savedActiveAccountId = nil
        phase = .onboarding
    }

    nonisolated static func resolvedAccountFFI(
        from summary: AccountSummaryFfi,
        client: any MarmotRuntime
    ) -> ResolvedAccountFFI {
        let profile = try? client.userProfile(accountIdHex: summary.accountIdHex)
        return ResolvedAccountFFI(
            profileDisplayName: profile?.displayName,
            profileName: profile?.name,
            profilePicture: profile?.picture,
            directoryDisplayName: client.displayName(accountIdHex: summary.accountIdHex),
            npub: client.npub(accountIdHex: summary.accountIdHex)
        )
    }

    nonisolated static func accountItem(
        from summary: AccountSummaryFfi,
        resolved: ResolvedAccountFFI?
    ) -> AccountItem {
        let base = AccountItem(summary: summary)
        // Never the account's raw key: an unnamed account's label (and the directory name MDK
        // falls back to it) is its hex id, which shows as a shortened npub instead.
        let displayName =
            AccountDisplayName.resolve(
                candidates: [
                    resolved?.profileDisplayName,
                    resolved?.profileName,
                    resolved?.directoryDisplayName,
                    summary.label,
                ],
                accountIdHex: summary.accountIdHex,
                npub: resolved?.npub
            )

        return AccountItem(
            id: base.id,
            accountRef: base.accountRef,
            displayName: displayName,
            accountIdHex: base.accountIdHex,
            npub: resolved?.npub,
            pictureURL: resolved?.profilePicture,
            localSigning: base.localSigning,
            externalSigning: base.externalSigning,
            isRunning: base.isRunning,
            signedOut: base.signedOut,
            unlinked: base.unlinked
        )
    }

    /// `confirmed` when the user just saved this profile, so MDK holds it (see `AccountRoster`).
    func updateActiveAccountProfile(displayName: String, pictureURL: String?, confirmed: Bool = false) {
        guard let activeAccountId else { return }
        accountRoster.updateProfile(
            accountId: activeAccountId, displayName: displayName, pictureURL: pictureURL, confirmed: confirmed)
    }
}
