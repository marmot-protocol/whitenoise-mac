//
//  AccountExit.swift
//  whitenoise-mac
//
//  The app's side of an account leaving: what the shell does once MDK has signed it out. Moved out
//  of `WorkspaceState.signOutAccount` so that MDK's own sign-out (another device unlinked this Mac)
//  takes the same steps without going through the user's account-change gate.
//

import Foundation
import MarmotKit
import OSLog

private let accountExitLogger = Logger(subsystem: "com.whitenoise.storage", category: "AccountExit")

@MainActor
enum AccountExit {
    /// Moves the app off an account MDK signed out by itself, because another of its devices
    /// unlinked this Mac: drops its chats and drafts and, if it was the profile on screen, leaves
    /// it as Sign Out does.
    ///
    /// Not gated by `isAccountMutationInProgress`, and doesn't set it. That gate stops a second
    /// change the user asked for and drops it silently, which is right for a double click and
    /// wrong here: MDK has already signed the account out, so the app has to follow whatever else
    /// is running. A change in flight decides its own recovery from the state after its awaits.
    ///
    /// A change already in flight may have read the account list before MDK signed this account
    /// out. `AccountRoster` installs reads in order, so this one's read lands after that one, and
    /// every recovery decides from the installed list rather than from its own read.
    static func leaveSignedOutAccount(
        accountIdHex: String,
        in workspace: WorkspaceState,
        linkPreviewLoader: LinkPreviewLoader? = nil
    ) async {
        let linkPreviewLoader = linkPreviewLoader ?? .shared
        let normalizedAccountIdHex = accountIdHex.lowercased()
        guard let client = workspace.client,
            let account = workspace.accounts.first(where: { $0.accountIdHex.lowercased() == normalizedAccountIdHex })
        else {
            await linkPreviewLoader.purgeAccount(normalizedAccountIdHex)
            await workspace.localNotificationCenter.removeNotifications(
                forAccountIdHexes: [normalizedAccountIdHex], groupIdHexes: nil, includingIdentifiers: [])
            return
        }
        let wasActive = workspace.activeAccountId == account.id
        let selectedGroupId = wasActive ? workspace.selectedChat?.id : nil
        // MDK has signed it out already, so the app follows even if the next read fails. The event
        // fires once; restoring the old session on a failed read would leave its chats showing.
        workspace.accountRoster.markSignedOut(accountId: account.id, unlinked: true)
        // Before the first await, or a message still waiting could be tried for it.
        workspace.outgoingMessages.remove { chat, _ in chat.accountId == account.id }
        // Off screen before the first await: its chats and transcript go now, and nothing captured
        // here can later stop the work of a profile the user switches to meanwhile. Recovery after
        // the reload picks what to show next.
        workspace.removeChats(forAccountId: account.id)
        if wasActive {
            workspace.cancelChatListReload()
            workspace.resetActiveAccountUIState()
            workspace.activeAccountId = nil
        }
        do {
            await workspace.flushComposerDraftPersistence(forAccountId: account.id)
            try await finishSigningOut(
                accountId: account.id,
                in: workspace,
                client: client,
                postSettingsHandoff: false,
                linkPreviewLoader: linkPreviewLoader
            )
        } catch {
            if wasActive, workspace.activeAccountId == account.id {
                await workspace.restoreReadySessionAfterInterruptedMutation(selectedGroupId: selectedGroupId)
            }
            workspace.lastError = UserFacingError.message(for: error)
        }
        // After signing out, so MDK is not kept waiting on Notification Center, and whether or not
        // that finished: the account is unlinked either way.
        await workspace.localNotificationCenter.removeNotifications(
            forAccountIdHexes: [normalizedAccountIdHex], groupIdHexes: nil, includingIdentifiers: [])
    }

    /// Withdraws the notifications and purges encrypted link previews of every profile marked
    /// unlinked: one unlinked while the app was quit, or whose live event was missed. Runs per
    /// unlinked account without disturbing any other signed-in account's caches.
    static func clearNotificationsForUnlinkedAccounts(
        in workspace: WorkspaceState,
        linkPreviewLoader: LinkPreviewLoader? = nil
    ) async {
        let unlinked = Set(workspace.accounts.filter(\.unlinked).map { $0.accountIdHex.lowercased() })
        let loader = linkPreviewLoader ?? .shared
        await loader.purgeUnlinkedAccounts(unlinked)
        guard !unlinked.isEmpty else { return }
        await workspace.localNotificationCenter.removeNotifications(
            forAccountIdHexes: unlinked, groupIdHexes: nil, includingIdentifiers: [])
    }

    /// The listed account a notification is for: by id first, then by reference.
    static func notificationAccount(
        accountIdHex: String,
        accountRef: String,
        in workspace: WorkspaceState
    ) -> AccountItem? {
        let normalized = accountIdHex.lowercased()
        return workspace.accounts.first { $0.accountIdHex.lowercased() == normalized }
            ?? workspace.accounts.first { $0.accountRef == accountRef || $0.id == accountRef }
    }

    /// Whether a notification for `accountIdHex`/`accountRef` must be suppressed because the
    /// account is marked unlinked, or was known when processing started and has since been removed.
    static func shouldSuppressNotification(
        accountIdHex: String,
        accountRef: String,
        wasKnownAtStart: Bool,
        in workspace: WorkspaceState
    ) -> Bool {
        guard let account = notificationAccount(accountIdHex: accountIdHex, accountRef: accountRef, in: workspace)
        else { return wasKnownAtStart }
        return account.unlinked
    }

    /// Deletes an account another device unlinked, once nothing else is changing accounts.
    ///
    /// The alert's Delete Everything can be pressed while another account change runs, and
    /// `removeAccount` drops a call that arrives then. So this waits for the gate to open and
    /// calls it in the same main-actor step, against the account as it stands then.
    static func removeUnlinkedAccount(accountIdHex: String, in workspace: WorkspaceState) async -> UnlinkedRemoval {
        await untilNoAccountChange(in: workspace)
        guard let account = workspace.accounts.first(where: { $0.accountIdHex.lowercased() == accountIdHex })
        else { return UnlinkedRemoval(outcome: nil, leftBehind: nil) }
        let outcome = await workspace.removeAccount(
            account,
            errorTarget: .mainWindow,
            postSettingsHandoff: false
        )
        // A wipe that returned removed the profile, even with cleanup left over (the report says
        // what). Without one, `removeAccount` failed, reported why in `lastError`, and left the
        // profile listed, so Delete Everything can be tried again.
        let stillHere = outcome == nil && workspace.accounts.contains { $0.id == account.id }
        return UnlinkedRemoval(outcome: outcome, leftBehind: stillHere ? account : nil)
    }

    /// Either the profile went, with MDK's wipe report to show, or it is still here to try again.
    struct UnlinkedRemoval {
        let outcome: WipeOutcomeFfi?
        let leftBehind: AccountItem?
    }

    /// The steps after MDK's sign-out, shared by Sign Out and `leaveSignedOutAccount`.
    /// The caller has already marked the account signed out in the roster (MDK has signed it out),
    /// so a reload that fails carries on with the installed list. That isn't reported: the sign-out
    /// went through, and the next reload reads the list again.
    static func finishSigningOut(
        accountId: String,
        in workspace: WorkspaceState,
        client: any MarmotRuntime,
        postSettingsHandoff: Bool = true,
        linkPreviewLoader: LinkPreviewLoader? = nil
    ) async throws {
        let linkPreviewLoader = linkPreviewLoader ?? .shared
        let departingAccountIdHex =
            workspace.accounts.first(where: { $0.id == accountId })?.accountIdHex ?? accountId
        workspace.clearComposerDrafts(forAccountId: accountId)
        await linkPreviewLoader.purgeAccount(departingAccountIdHex)
        do {
            try await workspace.accountRoster.reload(from: client)
        } catch  where !(error is CancellationError) {
            accountExitLogger.error(
                "Failed to reload account roster while finishing sign-out: \(StorageErrorDiagnostics.publicSummary(for: error), privacy: .public)"
            )
        }
        workspace.removeChats(forAccountId: accountId)

        // Process-global caches hold media from the departing account's chats (avatars and GIF
        // URLs). Link previews are already purged per-account above via `linkPreviewLoader
        // .purgeAccount(departingAccountIdHex)`. Evict global caches on every sign-out or remote
        // unlink, even when another still-signed-in profile stays active on screen.
        GiphyPlaybackCache.shared.removeAll()

        // `activeAccountId` may have changed during the awaits above — e.g. the user
        // selected another account while this sign-out was in flight (account switching
        // is not gated by `isSigningOutAccount`). Decide recovery from post-await state,
        // not the pre-await `wasActive` snapshot: if a still-signed-in account is active
        // (an untouched background account, or the one the user just raced to), leave its
        // freshly loaded session intact rather than tearing it down and reselecting.
        let currentActiveAccount = workspace.activeAccountId.flatMap { id in
            workspace.accounts.first { $0.id == id && !$0.signedOut }
        }
        guard currentActiveAccount == nil else {
            // Active-account sign-out clears decoded remote/profile images via
            // `resetActiveAccountUIState()`; clear them here for background sign-out/unlink too.
            RemoteImageCaches.clearAll()
            return
        }

        workspace.resetActiveAccountUIState()
        let signedInAccounts = workspace.signedInAccounts
        if signedInAccounts.count == 1, let remaining = signedInAccounts.first {
            // Exactly one profile left: a chooser with a single row is no choice, so continue
            // straight into it, still on the settings page the sign-out left — as deleting
            // the active profile does (`removeAccount`).
            workspace.switchActiveAccount(remaining, finalSelection: nil)
            if postSettingsHandoff {
                WorkspaceAccountPresentation.settingsHandoff.post(from: workspace)
            }
            await workspace.configureObservabilityRuntimeBestEffort()
            await workspace.loadSettingsData()
        } else if !signedInAccounts.isEmpty {
            // Signing out of the profile the user was in, with two or more others still
            // signed in, asks which one to continue with — exactly as deleting it does
            // (`removeAccount`) — rather than silently moving into whichever identity
            // `accounts` lists first. The shell retains the Settings destination for the chooser.
            workspace.activeAccountId = nil
            workspace.invalidateNotificationSettingsOperations()
            workspace.preferences.savedActiveAccountId = nil
            workspace.notificationSettings = .defaults
            workspace.selection = nil
            if postSettingsHandoff {
                WorkspaceAccountPresentation.settingsHandoff.post(from: workspace)
            }
        } else {
            // Signing out the last identity is a way out of the app, so it lands where a
            // first launch does. It used to stay in `.ready` with no active account, which
            // drew a list of this Mac's deactivated identities offering to reactivate one
            // with a click — undoing the sign-out that had just been confirmed. Coming back
            // is Sign In or Sign Up now; the core reactivates a matching signed-out account
            // on login, so this identity's chats are still waiting behind its key.
            workspace.activeAccountId = nil
            workspace.invalidateNotificationSettingsOperations()
            workspace.preferences.savedActiveAccountId = nil
            workspace.selection = nil
            workspace.authenticationMode = .landing
            workspace.clearEnteredLoginIdentity()
            workspace.phase = .onboarding
            workspace.notificationSettings = .defaults
        }
    }

    /// Returns once no account change holds `isAccountMutationInProgress`. The caller acts in the
    /// same main-actor step, so nothing can take the gate in between.
    private static func untilNoAccountChange(in workspace: WorkspaceState) async {
        while workspace.isAccountMutationInProgress {
            await withCheckedContinuation { (resume: CheckedContinuation<Void, Never>) in
                withObservationTracking {
                    _ = workspace.isAccountMutationInProgress
                } onChange: {
                    resume.resume()
                }
            }
        }
    }
}

/// Presentation intents from completed account transitions. The shell handles them for its
/// workspace without making window state part of the account mutation or its recovery policy.
enum WorkspaceAccountPresentation {
    case settingsHandoff
    case chooserSelectedAccount
    case cancelledAddProfile
    case focusMainWindow
    case settingsError(String?, accountId: String?)
    case clearSettingsErrorIfEquals(String)

    static let eventKey = "event"

    @MainActor
    func post(from workspace: WorkspaceState) {
        NotificationCenter.default.post(
            name: .workspaceAccountPresentation, object: workspace, userInfo: [Self.eventKey: self]
        )
    }
}

extension Notification.Name {
    static let workspaceAccountPresentation = Notification.Name("workspaceAccountPresentation")
}
