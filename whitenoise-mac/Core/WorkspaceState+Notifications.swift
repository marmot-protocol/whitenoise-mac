//
//  WorkspaceState+Notifications.swift
//  whitenoise-mac
//
//  Notifications behavior extracted from WorkspaceState.swift (no behavior change).
//

import AVFoundation
import AppKit
import Combine
import Foundation
import MarmotKit
import Observation
import SwiftUI
import UserNotifications

/// What the state of the conversation an incoming notification belongs to allows it to show.
nonisolated enum NotificationChatVerdict: Equatable, Sendable {
    /// Post it as the user's preview setting renders it.
    case ring
    /// Post it, but with the hidden-preview copy: no sender, no group name, no message text.
    case ringWithoutContent
    /// Post nothing: the chat is archived, or it is an unaccepted invite and this is not the invite.
    case silence
}

@MainActor
extension WorkspaceState {
    func handleNotificationUpdate(_ update: NotificationUpdateFfi) async {
        guard !update.isFromSelf else { return }
        guard !deliveredNotificationKeys.contains(update.notificationKey) else { return }
        let startingAccount = AccountExit.notificationAccount(
            accountIdHex: update.accountIdHex,
            accountRef: update.accountRef,
            in: self
        )
        guard startingAccount?.unlinked != true else { return }
        let accountWasKnownAtStart = startingAccount != nil
        let activeNotificationAccountId =
            activeAccount?.accountIdHex == update.accountIdHex ? activeAccount?.id : nil
        // A same-account settings toggle/load that commits while the FFI read is
        // in flight owns the newer published snapshot; do not clobber it on resume.
        let notificationSettingsGenerationAtStart = notificationSettingsGeneration

        // The client-wide account-attention projection owns background-account badge changes;
        // notification delivery must not launch a parallel one-shot summary read.

        // Read the account's notification settings exactly once over the FFI
        // boundary, then reuse the snapshot for both responsibilities below:
        //   1. Keep the published `notificationSettings` snapshot in sync when
        //      the update targets the active account.
        //   2. Gate notification delivery on `localNotificationsEnabled`.
        // A failed read (`nil`) suppresses delivery and leaves the published
        // snapshot untouched, matching the prior early-return-on-error behavior.
        guard let settings = await fetchNotificationSettings(for: update) else { return }

        if let activeNotificationAccountId,
            ownsNotificationSettingsOperation(
                accountId: activeNotificationAccountId,
                generation: notificationSettingsGenerationAtStart
            )
        {
            notificationSettings = NotificationSettingsSnapshot(settings: settings)
        }

        guard settings.localNotificationsEnabled else { return }

        if activeAccount?.accountIdHex == update.accountIdHex,
            selectedChat?.id == update.groupIdHex,
            selectedConversationIsVisible()
        {
            return
        }

        // Archiving a chat is the user's word that it should stop interrupting them, so a filed-away
        // conversation gets no banner however busy it gets. Deliberately below the unread-badge
        // refresh above: that badge is not a banner preference, and the core already leaves archived
        // conversations out of the account totals it reports.
        //
        // An invite the user has not accepted yet rings once, as the invite. The core still raises
        // `.newMessage` for whatever the inviter writes into it, but until the user says yes that
        // is a stranger's text and key on the lock screen. This is a deliberate macOS-side guard:
        // the iOS app does not suppress these yet, so it is not a parity rule.
        let chatVerdict = await notificationChatVerdict(for: update)
        guard chatVerdict != .silence else { return }

        if !notificationAuthorizationStatus.canPostNotifications {
            await refreshNotificationAuthorizationStatus()
        }
        guard notificationAuthorizationStatus.canPostNotifications else { return }
        guard
            !AccountExit.shouldSuppressNotification(
                accountIdHex: update.accountIdHex,
                accountRef: update.accountRef,
                wasKnownAtStart: accountWasKnownAtStart,
                in: self
            )
        else { return }

        do {
            let request = localNotificationRequest(
                for: update,
                withholdingContent: chatVerdict == .ringWithoutContent
            )
            try await localNotificationCenter.post(request)
            if AccountExit.shouldSuppressNotification(
                accountIdHex: update.accountIdHex,
                accountRef: update.accountRef,
                wasKnownAtStart: accountWasKnownAtStart,
                in: self
            ) {
                await localNotificationCenter.removeNotifications(
                    forAccountIdHexes: [update.accountIdHex],
                    includingIdentifiers: [request.identifier]
                )
                return
            }
            rememberDeliveredNotificationKey(update.notificationKey)
        } catch {
            setBackgroundStatus(UserFacingError.message(for: error))
        }
    }

    func handleNotificationResponse(_ userInfo: [String: String]) {
        guard let groupIdHex = userInfo["groupIdHex"] else { return }

        let account = notificationAccount(from: userInfo)
        let switchedAccounts: Bool
        if let account, !account.signedOut, activeAccountId != account.id {
            prepareForActiveAccountSwitch(to: account, preservingMessageCacheFor: groupIdHex)
            switchedAccounts = true
        } else if account == nil || account?.signedOut == true {
            guard activeAccountHasChat(groupIdHex: groupIdHex) else {
                setBackgroundStatus(
                    L10n.string("This notification is for an account or chat that is no longer available.")
                )
                NSApplication.shared.activate(ignoringOtherApps: true)
                return
            }
            switchedAccounts = false
        } else {
            switchedAccounts = false
        }

        if !switchedAccounts {
            leaveActiveConversation()
        }
        selection = .chat(groupIdHex)
        isChatListVisible = true
        if !switchedAccounts {
            closeNewChatComposer()
            pruneMessageCache(keeping: groupIdHex)
        }
        NSApplication.shared.activate(ignoringOtherApps: true)
        WorkspaceAccountPresentation.focusMainWindow.post(from: self)
        beginTimelineInitialLoadIfNeeded(groupIdHex: groupIdHex)

        Task {
            await reloadChats()
            await loadMessages(groupIdHex: groupIdHex)
        }
    }

    func activeAccountHasChat(groupIdHex: String) -> Bool {
        guard let activeAccountId else { return false }
        return chatItem(accountId: activeAccountId, chatId: groupIdHex) != nil
    }

    func startNotificationListener() {
        guard notificationTask == nil, client != nil else { return }
        notificationTask = Task { [weak self] in
            await self?.runNotificationListener()
        }
    }

    func stopNotificationListener() {
        notificationTask?.cancel()
        notificationTask = nil
    }

    func runNotificationListener() async {
        guard let client else { return }
        var reconnectAttempt = 0

        while !Task.isCancelled {
            do {
                let subscription = try await client.subscribeNotifications()
                while !Task.isCancelled {
                    guard let update = await subscription.next() else { break }
                    reconnectAttempt = 0
                    await handleNotificationUpdate(update)
                }
            } catch is CancellationError {
                return
            } catch {
                setBackgroundStatus(UserFacingError.message(for: error))
            }

            guard !Task.isCancelled else { break }
            do {
                try await waitBeforeListenerReconnect(attempt: reconnectAttempt)
            } catch is CancellationError {
                return
            } catch {
                setBackgroundStatus(UserFacingError.message(for: error))
            }
            reconnectAttempt += 1
        }

    }

    func rememberDeliveredNotificationKey(_ key: String) {
        guard deliveredNotificationKeys.insert(key).inserted else { return }
        deliveredNotificationKeyOrder.append(key)

        while deliveredNotificationKeyOrder.count > Self.deliveredNotificationKeyLimit {
            let expiredKey = deliveredNotificationKeyOrder.removeFirst()
            deliveredNotificationKeys.remove(expiredKey)
        }
    }

    /// Reads the notification settings for the account targeted by `update` over
    /// the off-main FFI boundary. Returns `nil` when there is no client or the
    /// read fails, so callers can suppress delivery without mutating UI state.
    ///
    /// This is intentionally side-effect free: refreshing the published
    /// `notificationSettings` snapshot for the active account is the caller's
    /// responsibility (see `handleNotificationUpdate(_:)`), which lets a single
    /// fetch serve both the active-account sync and the delivery gate.
    func fetchNotificationSettings(for update: NotificationUpdateFfi) async -> NotificationSettingsFfi? {
        guard let client else { return nil }
        let accountRef = update.accountRef
        return try? await FFIExecutor.run({
            try client.notificationSettings(accountRef: accountRef)
        })
    }

    /// How the conversation an incoming notification belongs to shapes it: off the screen when it
    /// has been archived, or when it is an invite the user has not accepted and the update is
    /// anything but the invite itself. That covers `.newMessage` and also the group-state triggers
    /// (`.removedFromGroup`, `.madeAdmin`, `.removedAsAdmin`): before the user says yes it is a
    /// stranger's group, and its membership changes are no more theirs to announce than its text.
    ///
    /// The chat list is the app's only in-memory record of either state, and it is maintained for
    /// the active account alone — while the notification listener is client-wide. An update for a
    /// background account, for a chat the list has not caught up with yet (an invite's first
    /// message lands right behind its welcome), or for a row still marked pending (which lags an
    /// Accept until the chat list reloads) therefore asks the core directly; otherwise archiving
    /// would only silence chats on whichever account happens to be open.
    ///
    /// An unreadable chat state still rings — a notification the user wanted is worth more than one
    /// they had already filed away — but a `.newMessage` rings without its sender or text, since it
    /// may be an unaccepted invite's. Group-state notices carry neither, and `UnknownGroup` is
    /// exactly when the core reports them for a group it cannot read back, so they ring as usual.
    func notificationChatVerdict(for update: NotificationUpdateFfi) async -> NotificationChatVerdict {
        let silencesPendingInvite = update.trigger != .groupInvite
        if let activeAccount, activeAccount.accountIdHex == update.accountIdHex {
            if archivedChatItem(accountId: activeAccount.id, chatId: update.groupIdHex) != nil {
                return .silence
            }
            // `chatItem(accountId:chatId:)` spans both lists, so a hit once the archived lookup has
            // missed is a live row — no FFI read needed to know it is not archived. A row still
            // marked pending is the exception: right after Accept it stays pending until the
            // chat-list reload lands, so it is confirmed against the core before anything is
            // silenced. Only that path pays the round trip; an accepted row answers locally.
            if let chat = chatItem(accountId: activeAccount.id, chatId: update.groupIdHex),
                !(silencesPendingInvite && chat.pendingConfirmation)
            {
                return .ring
            }
        }

        guard
            let client,
            let group = try? await client.groupDetails(
                accountRef: update.accountRef,
                groupIdHex: update.groupIdHex
            ).group
        else { return update.trigger == .newMessage ? .ringWithoutContent : .ring }
        if group.archived || (silencesPendingInvite && group.pendingConfirmation) {
            return .silence
        }
        return .ring
    }

    func handleNotificationPermissionError(
        _ error: Error,
        accountId: String? = nil,
        shouldApply: @MainActor () -> Bool = { true }
    ) async {
        let status = await localNotificationCenter.authorizationStatus()
        guard shouldApply() else { return }

        notificationAuthorizationStatus = status
        if isNotificationsNotAllowedError(error) {
            if !notificationAuthorizationStatus.canPostNotifications {
                notificationAuthorizationStatus = .denied
            }
            setSettingsError(Self.notificationPermissionGuidance, accountId: accountId)
            return
        }

        setSettingsError(UserFacingError.message(for: error), accountId: accountId)
    }

    func isNotificationsNotAllowedError(_ error: Error) -> Bool {
        let nsError = error as NSError
        if nsError.domain == UNErrorDomain,
            nsError.code == UNError.Code.notificationsNotAllowed.rawValue
        {
            return true
        }

        let message = error.localizedDescription.lowercased()
        return message.contains("notification")
            && message.contains("not allowed")
    }

    /// Builds the banner for `update` under the user's preview-privacy choice. `withholdingContent`
    /// forces the hidden-preview copy regardless of that choice, for a conversation whose state
    /// could not be read (see `notificationChatVerdict(for:)`).
    func localNotificationRequest(
        for update: NotificationUpdateFfi,
        withholdingContent: Bool = false
    ) -> LocalNotificationRequest {
        let nickname = contactNicknames(forOwnerAccountIdHex: update.accountIdHex)
            .nickname(forContactAccountIdHex: update.sender.accountIdHex)
        // The profile cache belongs to the account on screen, so it only names senders of
        // notifications addressed to that account.
        let cachedProfile: NotificationSenderName.CachedNames? =
            if activeAccount?.accountIdHex.caseInsensitiveCompare(update.accountIdHex) == .orderedSame,
                let resolved = peerProfileFFICache[update.sender.accountIdHex]?.resolved
            {
                NotificationSenderName.CachedNames(
                    profileDisplayName: resolved.profileDisplayName,
                    profileName: resolved.profileName,
                    directoryDisplayName: resolved.directoryDisplayName
                )
            } else {
                nil
            }
        let senderName = NotificationSenderName.resolve(
            nickname: nickname,
            publishedName: update.sender.displayName,
            cachedProfile: cachedProfile,
            senderAccountIdHex: update.sender.accountIdHex,
            npub: { client?.npub(accountIdHex: update.sender.accountIdHex) }
        )
        let senderTemplateName = PeerDisplayText.templateFragment(senderName)
        let groupName = PeerDisplayText.sanitize(update.groupName)
        // A GIF's envelope would otherwise put a GIPHY CDN URL on the banner and the lock screen.
        let previewText =
            PeerDisplayText.sanitize(
                update.previewText.map { RemoteGiphyMedia.envelopePreviewText(for: $0) ?? $0 }
            ) ?? (update.sticker != nil ? L10n.string("Sticker") : L10n.string("New message"))
        let previewTemplateText = PeerDisplayText.templateFragment(previewText)

        // For an E2EE messenger, notification content is rendered as banners,
        // persisted in Notification Center, and shown on the lock screen — i.e.
        // it leaves the app's control. Honor the user's preview-privacy choice:
        // `.hidden` reveals nothing, `.senderOnly` keeps who-it's-from but never
        // the decrypted message text, `.full` is the legacy behavior. See #30.
        let previewMode = withholdingContent ? .hidden : notificationPreviewMode
        let genericBody = L10n.string("New message")

        let title: String
        let body: String
        switch update.trigger {
        case .groupInvite:
            if previewMode == .hidden {
                title = L10n.string("White Noise")
                body = L10n.string("New group invite")
            } else {
                // Matches iOS: the invite names the group it is for, never who sent it. A direct
                // invite has no name, and its inviter is usually a bare key nobody has accepted
                // yet, so it says what arrived — the chat list's own copy for an unnamed invite —
                // rather than printing an npub on the lock screen. It does not tell the reader to
                // open the app: the banner usually arrives while White Noise is already open.
                title = L10n.string("Group invite")
                body =
                    groupName.map {
                        String(format: L10n.string("Invitation to %@"), PeerDisplayText.templateFragment($0))
                    } ?? L10n.string("You have been invited to a secure chat")
            }
        case .newMessage:
            switch previewMode {
            case .full:
                if update.isDm {
                    title = senderName
                    body = previewText
                } else {
                    title = groupName ?? L10n.string("New message")
                    body = "\(senderTemplateName): \(previewTemplateText)"
                }
            case .senderOnly:
                if update.isDm {
                    title = senderName
                    body = genericBody
                } else {
                    title = groupName ?? L10n.string("New message")
                    body = senderName
                }
            case .hidden:
                title = L10n.string("White Noise")
                body = genericBody
            }
        // The core raises these three only when the local account is the subject, and
        // never with a `previewText`: the event *is* the whole content, so there is no
        // decrypted message text to withhold and `.senderOnly` reads the same as
        // `.full`. Copy matches the timeline's own system rows (`MarmotMapping`) so the
        // banner and the row behind it say the same thing.
        case .removedFromGroup:
            (title, body) = groupStateNotificationText(
                notice: L10n.string("You were removed from this group"),
                groupName: groupName,
                previewMode: previewMode
            )
        case .madeAdmin:
            (title, body) = groupStateNotificationText(
                notice: L10n.string("You were made an admin"),
                groupName: groupName,
                previewMode: previewMode
            )
        case .removedAsAdmin:
            (title, body) = groupStateNotificationText(
                notice: L10n.string("You are no longer an admin"),
                groupName: groupName,
                previewMode: previewMode
            )
        }

        return LocalNotificationRequest(
            identifier: update.notificationKey,
            title: title,
            body: body,
            threadIdentifier: update.groupIdHex,
            userInfo: localNotificationUserInfo(for: update)
        )
    }

    /// Title and body for a group-state notice. The notice itself is the body — it is the
    /// only content such an update carries — and the group it happened in is the title. An
    /// unknown group (the core reports no name) degrades to the generic title rather than
    /// inventing a placeholder.
    ///
    /// `.hidden` withholds the notice as well as the group name: unlike a `.groupInvite`,
    /// which only names a category, "You were made an admin" would put this account's
    /// membership and admin status on the lock screen by itself. So a hidden group-state
    /// banner reads exactly like a withheld message — which is all Settings promises hidden
    /// previews will ever say.
    func groupStateNotificationText(
        notice: String,
        groupName: String?,
        previewMode: NotificationPreviewMode
    ) -> (title: String, body: String) {
        guard previewMode != .hidden else {
            return (L10n.string("White Noise"), L10n.string("New message"))
        }
        return (groupName ?? L10n.string("White Noise"), notice)
    }

    func localNotificationUserInfo(for update: NotificationUpdateFfi) -> [String: String] {
        var userInfo = [
            "accountRef": update.accountRef,
            "accountIdHex": update.accountIdHex,
            "groupIdHex": update.groupIdHex,
            "conversationKey": update.conversationKey,
            "notificationKey": update.notificationKey,
        ]
        if let messageIdHex = update.messageIdHex {
            userInfo["messageIdHex"] = messageIdHex
        }
        return userInfo
    }

    func notificationAccount(from userInfo: [String: String]) -> AccountItem? {
        if let accountIdHex = userInfo["accountIdHex"],
            let account = accounts.first(where: { $0.accountIdHex == accountIdHex })
        {
            return account
        }

        guard let accountRef = userInfo["accountRef"] else { return nil }
        return accounts.first { account in
            account.accountRef == accountRef || account.id == accountRef
        }
    }
}
