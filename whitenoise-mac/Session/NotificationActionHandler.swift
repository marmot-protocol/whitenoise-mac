import CryptoKit
import Foundation
import MarmotKit

/// Executes authenticated background notification actions (`Reply` and `Mark as Read`) without
/// activating the app, switching the active account, or mutating frozen `WorkspaceState` schema.
///
/// Every action re-validates the exact account, conversation, block list, and target message
/// against MDK before mutating state so stale, deleted, hidden, blocked, archived, unaccepted, or
/// signed-out notifications never reach an unrelated chat or leak content.
@MainActor
final class NotificationActionHandler {
    nonisolated enum Outcome: Equatable, Sendable {
        case succeeded
        case ignoredDuplicate
        case rejectedInvalidPayload
        case rejectedUnavailableAccount
        case rejectedBlocked
        case rejectedUnavailableMessage
        case rejectedCannotSend
        case failed
    }

    private enum ActionKind: Hashable {
        case reply
        case markRead
    }

    private struct DeduplicationKey: Hashable {
        let kind: ActionKind
        let accountIdHex: String
        let groupIdHex: String
        let messageIdHex: String
        let notificationKey: String
    }

    private struct ActionPayload {
        let accountIdHex: String
        let accountRef: String?
        let groupIdHex: String
        let messageIdHex: String
        let notificationKey: String
        let senderAccountIdHex: String?
        let notificationIdentifier: String
    }

    private static let completedKeyLimit = 512
    private static let messageLookupTimeoutMs: UInt32 = 5_000

    private let workspace: WorkspaceState
    private let snapshotReader: any ConversationMessageSnapshotReading
    private var inFlightKeys: Set<DeduplicationKey> = []
    private var completedKeys: Set<DeduplicationKey> = []
    private var completedKeyOrder: [DeduplicationKey] = []

    init(
        workspace: WorkspaceState,
        snapshotReader: (any ConversationMessageSnapshotReading)? = nil
    ) {
        self.workspace = workspace
        self.snapshotReader = snapshotReader ?? ConversationMessageSnapshotReader()
    }

    @discardableResult
    func handle(_ response: LocalNotificationResponse) async -> Outcome {
        let actionKind: ActionKind
        let trimmedReplyText: String?
        switch response.action {
        case .open:
            return .rejectedInvalidPayload
        case .reply(let text):
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { return .rejectedInvalidPayload }
            actionKind = .reply
            trimmedReplyText = trimmed
        case .markRead:
            actionKind = .markRead
            trimmedReplyText = nil
        }

        guard let payload = Self.parsePayload(from: response) else {
            return .rejectedInvalidPayload
        }

        let dedupKey = DeduplicationKey(
            kind: actionKind,
            accountIdHex: payload.accountIdHex.lowercased(),
            groupIdHex: payload.groupIdHex.lowercased(),
            messageIdHex: payload.messageIdHex.lowercased(),
            notificationKey: payload.notificationKey
        )
        guard !completedKeys.contains(dedupKey), inFlightKeys.insert(dedupKey).inserted else {
            return .ignoredDuplicate
        }
        defer { inFlightKeys.remove(dedupKey) }

        guard let (account, client, runtimeId) = validatedAccountAndClient(for: payload) else {
            return .rejectedUnavailableAccount
        }

        if isLocallyHidden(
            accountId: account.id, groupIdHex: payload.groupIdHex, messageIdHex: payload.messageIdHex)
        {
            return .rejectedUnavailableMessage
        }

        // Fail closed when the target account's block list cannot be read, surfacing the
        // operational failure rather than treating an unreadable list as an actual block.
        let blockedAccountIDs: Set<String>
        do {
            let accountRef = account.accountRef
            let blockedUsers = try await FFIExecutor.run {
                try client.getBlockedUsers(accountRef: accountRef)
            }
            blockedAccountIDs = Set(blockedUsers.map { $0.publicKey.lowercased() })
        } catch {
            if !(error is CancellationError), isStillValid(account: account, runtimeId: runtimeId) {
                workspace.setBackgroundStatus(UserFacingError.message(for: error))
            }
            return .failed
        }

        guard isStillValid(account: account, runtimeId: runtimeId) else {
            return .rejectedUnavailableAccount
        }

        if let sender = payload.senderAccountIdHex, blockedAccountIDs.contains(sender.lowercased()) {
            return .rejectedBlocked
        }

        let snapshot: ConversationWindowSnapshotFfi
        do {
            guard
                let loaded = try await snapshotReader.readSnapshot(
                    accountRef: account.accountRef,
                    accountIdHex: account.accountIdHex,
                    groupIdHex: payload.groupIdHex,
                    messageIdHex: payload.messageIdHex,
                    timeoutMs: Self.messageLookupTimeoutMs,
                    client: client
                )
            else {
                return .rejectedUnavailableMessage
            }
            snapshot = loaded
        } catch {
            if Self.isMissingTargetError(error) {
                return .rejectedUnavailableMessage
            }
            if !(error is CancellationError), isStillValid(account: account, runtimeId: runtimeId) {
                workspace.setBackgroundStatus(UserFacingError.message(for: error))
            }
            return .failed
        }

        guard isStillValid(account: account, runtimeId: runtimeId) else {
            return .rejectedUnavailableAccount
        }

        if isLocallyHidden(
            accountId: account.id, groupIdHex: payload.groupIdHex, messageIdHex: payload.messageIdHex)
        {
            return .rejectedUnavailableMessage
        }

        guard !snapshot.pendingConfirmation, !snapshot.header.archived else {
            return .rejectedUnavailableMessage
        }

        guard
            let targetMessage = snapshot.messages.first(where: {
                $0.timeline.messageIdHex.caseInsensitiveCompare(payload.messageIdHex) == .orderedSame
            })?.timeline,
            targetMessage.groupIdHex.caseInsensitiveCompare(payload.groupIdHex) == .orderedSame,
            !targetMessage.deleted,
            targetMessage.invalidationStatus == nil
        else {
            return .rejectedUnavailableMessage
        }

        if blockedAccountIDs.contains(targetMessage.sender.lowercased()) {
            return .rejectedBlocked
        }
        if let directPeer = snapshot.header.selected.peerId, blockedAccountIDs.contains(directPeer.lowercased()) {
            return .rejectedBlocked
        }

        switch actionKind {
        case .markRead:
            return await executeMarkRead(
                targetMessage: targetMessage,
                manuallyMarkedUnread: snapshot.readState.manuallyMarkedUnread,
                payload: payload,
                dedupKey: dedupKey,
                account: account,
                client: client,
                runtimeId: runtimeId
            )
        case .reply:
            guard let text = trimmedReplyText else { return .rejectedInvalidPayload }
            guard
                snapshot.header.capabilities.canSend,
                !snapshot.header.unrecoverable,
                !snapshot.header.disbanding,
                snapshot.header.lifecycle != .disbanded,
                snapshot.header.lifecycle != .unrecoverable
            else {
                return .rejectedCannotSend
            }
            return await executeReply(
                text: text,
                targetMessage: targetMessage,
                manuallyMarkedUnread: snapshot.readState.manuallyMarkedUnread,
                payload: payload,
                dedupKey: dedupKey,
                account: account,
                client: client,
                runtimeId: runtimeId
            )
        }
    }

    static func replyClientToken(
        accountIdHex: String,
        groupIdHex: String,
        messageIdHex: String,
        notificationKey: String,
        text: String
    ) -> String {
        let material = [
            accountIdHex.lowercased(),
            groupIdHex.lowercased(),
            messageIdHex.lowercased(),
            notificationKey,
            text,
        ].joined(separator: "\u{1F}")
        let digest = SHA256.hash(data: Data(material.utf8))
        let hex = digest.map { String(format: "%02x", $0) }.joined()
        return "notif-reply-\(hex)"
    }

    private func executeMarkRead(
        targetMessage: TimelineMessageRecordFfi,
        manuallyMarkedUnread: Bool,
        payload: ActionPayload,
        dedupKey: DeduplicationKey,
        account: AccountItem,
        client: any MarmotRuntime,
        runtimeId: ObjectIdentifier
    ) async -> Outcome {
        guard
            await commitReadAndClearManualUnread(
                targetMessage: targetMessage,
                manuallyMarkedUnread: manuallyMarkedUnread,
                groupIdHex: payload.groupIdHex,
                account: account,
                client: client,
                runtimeId: runtimeId
            )
        else {
            return .failed
        }

        rememberCompletedKey(dedupKey)
        await dismissNotifications(for: payload)
        return .succeeded
    }

    private func executeReply(
        text: String,
        targetMessage: TimelineMessageRecordFfi,
        manuallyMarkedUnread: Bool,
        payload: ActionPayload,
        dedupKey: DeduplicationKey,
        account: AccountItem,
        client: any MarmotRuntime,
        runtimeId: ObjectIdentifier
    ) async -> Outcome {
        let clientToken = Self.replyClientToken(
            accountIdHex: account.accountIdHex,
            groupIdHex: payload.groupIdHex,
            messageIdHex: targetMessage.messageIdHex,
            notificationKey: payload.notificationKey,
            text: text
        )

        if await hasDurableAdmission(
            accountRef: account.accountRef,
            groupIdHex: payload.groupIdHex,
            clientToken: clientToken,
            client: client
        ) {
            guard
                await commitReadAndClearManualUnread(
                    targetMessage: targetMessage,
                    manuallyMarkedUnread: manuallyMarkedUnread,
                    groupIdHex: payload.groupIdHex,
                    account: account,
                    client: client,
                    runtimeId: runtimeId
                )
            else {
                return .failed
            }
            rememberCompletedKey(dedupKey)
            await dismissNotifications(for: payload)
            return .ignoredDuplicate
        }

        guard isStillValid(account: account, runtimeId: runtimeId) else {
            return .rejectedUnavailableAccount
        }

        if isLocallyHidden(
            accountId: account.id, groupIdHex: payload.groupIdHex, messageIdHex: payload.messageIdHex)
        {
            return .rejectedUnavailableMessage
        }

        do {
            _ = try await client.replyToMessageWithClientToken(
                accountRef: account.accountRef,
                groupIdHex: payload.groupIdHex,
                targetMessageId: targetMessage.messageIdHex,
                text: text,
                clientToken: clientToken
            )
        } catch {
            // Mirror `WorkspaceState+PendingOutgoingText`: an interrupted await can race durable
            // local admission; resolve ambiguity with the deterministic token before failing.
            let admitted = await hasDurableAdmission(
                accountRef: account.accountRef,
                groupIdHex: payload.groupIdHex,
                clientToken: clientToken,
                client: client
            )
            guard admitted else {
                if !(error is CancellationError), isStillValid(account: account, runtimeId: runtimeId) {
                    workspace.setBackgroundStatus(UserFacingError.message(for: error))
                }
                return .failed
            }
        }

        guard
            await commitReadAndClearManualUnread(
                targetMessage: targetMessage,
                manuallyMarkedUnread: manuallyMarkedUnread,
                groupIdHex: payload.groupIdHex,
                account: account,
                client: client,
                runtimeId: runtimeId
            )
        else {
            return .failed
        }
        rememberCompletedKey(dedupKey)
        await dismissNotifications(for: payload)
        return .succeeded
    }

    private func commitReadAndClearManualUnread(
        targetMessage: TimelineMessageRecordFfi,
        manuallyMarkedUnread: Bool,
        groupIdHex: String,
        account: AccountItem,
        client: any MarmotRuntime,
        runtimeId: ObjectIdentifier
    ) async -> Bool {
        guard isStillValid(account: account, runtimeId: runtimeId) else { return false }
        do {
            _ = try await workspace.commitReadMarker(
                ReadMarker(
                    sentAt: Date(timeIntervalSince1970: TimeInterval(targetMessage.timelineAt)),
                    messageId: targetMessage.messageIdHex
                ),
                groupIdHex: groupIdHex,
                account: account,
                client: client
            )
            if manuallyMarkedUnread {
                let accountRef = account.accountRef
                _ = try await FFIExecutor.run {
                    try client.setChatManuallyUnread(
                        accountRef: accountRef,
                        groupIdHex: groupIdHex,
                        manuallyUnread: false
                    )
                }
            }
            return true
        } catch {
            if !(error is CancellationError), isStillValid(account: account, runtimeId: runtimeId) {
                workspace.setBackgroundStatus(UserFacingError.message(for: error))
            }
            return false
        }
    }

    private func hasDurableAdmission(
        accountRef: String,
        groupIdHex: String,
        clientToken: String,
        client: any MarmotRuntime
    ) async -> Bool {
        let status = try? await FFIExecutor.run {
            try client.localSendStatus(
                accountRef: accountRef,
                groupIdHex: groupIdHex,
                clientToken: clientToken
            )
        }
        switch status {
        case .queued, .engineOwned, .completed:
            return true
        case .rejected, .refusedNewMembers, nil:
            return false
        }
    }

    private static func isMissingTargetError(_ error: Error) -> Bool {
        guard let coreError = error as? MarmotKitError else { return false }
        switch coreError {
        case .UnknownGroup, .GroupRemoved, .UnknownAccount, .AccountUnlinked:
            return true
        default:
            return false
        }
    }

    private func dismissNotifications(for payload: ActionPayload) async {
        await workspace.localNotificationCenter.removeDeliveredNotifications(
            withIdentifiers: [payload.notificationIdentifier, payload.notificationKey]
        )
    }

    private func isLocallyHidden(accountId: String, groupIdHex: String, messageIdHex: String) -> Bool {
        let hidden = workspace.hiddenMessageIds(accountId: accountId, groupIdHex: groupIdHex)
        return hidden.contains { $0.caseInsensitiveCompare(messageIdHex) == .orderedSame }
    }

    private func validatedAccountAndClient(
        for payload: ActionPayload
    ) -> (AccountItem, any MarmotRuntime, ObjectIdentifier)? {
        guard let client = workspace.client else { return nil }
        guard
            let account = workspace.accounts.first(where: {
                $0.accountIdHex.caseInsensitiveCompare(payload.accountIdHex) == .orderedSame
            })
        else { return nil }
        if let accountRef = payload.accountRef,
            account.accountRef != accountRef,
            account.id != accountRef
        {
            return nil
        }
        guard
            !account.signedOut,
            !account.unlinked,
            !AccountExit.shouldSuppressNotification(
                accountIdHex: account.accountIdHex,
                accountRef: account.accountRef,
                wasKnownAtStart: true,
                in: workspace
            )
        else {
            return nil
        }
        return (account, client, ObjectIdentifier(client as AnyObject))
    }

    private func isStillValid(account: AccountItem, runtimeId: ObjectIdentifier) -> Bool {
        guard let currentClient = workspace.client,
            ObjectIdentifier(currentClient as AnyObject) == runtimeId
        else { return false }
        guard
            let current = workspace.accounts.first(where: {
                $0.id == account.id && $0.accountIdHex.caseInsensitiveCompare(account.accountIdHex) == .orderedSame
            })
        else { return false }
        return !current.signedOut && !current.unlinked
            && !AccountExit.shouldSuppressNotification(
                accountIdHex: current.accountIdHex,
                accountRef: current.accountRef,
                wasKnownAtStart: true,
                in: workspace
            )
    }

    private func rememberCompletedKey(_ key: DeduplicationKey) {
        guard completedKeys.insert(key).inserted else { return }
        completedKeyOrder.append(key)
        while completedKeyOrder.count > Self.completedKeyLimit {
            let expired = completedKeyOrder.removeFirst()
            completedKeys.remove(expired)
        }
    }

    private static func parsePayload(from response: LocalNotificationResponse) -> ActionPayload? {
        func trimmed(_ key: String) -> String? {
            guard let raw = response.userInfo[key] else { return nil }
            let value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            return value.isEmpty ? nil : value
        }

        guard
            let accountIdHex = trimmed("accountIdHex"),
            let groupIdHex = trimmed("groupIdHex"),
            let messageIdHex = trimmed("messageIdHex")
        else { return nil }

        let notificationIdentifier = response.notificationIdentifier.trimmingCharacters(in: .whitespacesAndNewlines)
        let notificationKey = trimmed("notificationKey") ?? notificationIdentifier
        guard !notificationKey.isEmpty else { return nil }

        return ActionPayload(
            accountIdHex: accountIdHex,
            accountRef: trimmed("accountRef"),
            groupIdHex: groupIdHex,
            messageIdHex: messageIdHex,
            notificationKey: notificationKey,
            senderAccountIdHex: trimmed("senderAccountIdHex"),
            notificationIdentifier: notificationIdentifier
        )
    }
}
