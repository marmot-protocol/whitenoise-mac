import Foundation
import MarmotKit

/// Delivers account-scoped security notifications (unknown sign-ins and compromise warnings) using
/// the originating account's authoritative notification preferences and revocation state.
///
/// Always reads `client.notificationSettings(accountRef:)` instead of `workspace.notificationSettings`,
/// because during an active-account switch `workspace.activeAccountId` updates immediately while
/// `workspace.notificationSettings` still holds the previous account's snapshot until async reload.
@MainActor
final class DeviceSecurityNotificationDelivery {
    /// Prevents a restarted `ProfileLinkRequestsMonitor` observer (triggered when another profile
    /// signs in or out) from double-posting the same identifier while an earlier un-cancellable
    /// `UNUserNotificationCenter.add` continuation is still in flight.
    private var inFlightIdentifiers: Set<String> = []

    func post(
        _ request: LocalNotificationRequest,
        for account: AccountItem,
        in workspace: WorkspaceState,
        client: any MarmotRuntime
    ) async -> Bool {
        guard !account.signedOut, !account.unlinked else { return false }
        guard !Self.isRevokedOrUnavailable(account: account, in: workspace) else { return false }
        guard inFlightIdentifiers.insert(request.identifier).inserted else { return false }
        defer { inFlightIdentifiers.remove(request.identifier) }

        let accountRef = account.accountRef
        let localNotificationsEnabled =
            (try? await FFIExecutor.run {
                try client.notificationSettings(accountRef: accountRef)
            })?.localNotificationsEnabled ?? false
        guard !Task.isCancelled, localNotificationsEnabled else { return false }
        guard !Self.isRevokedOrUnavailable(account: account, in: workspace) else { return false }

        if !workspace.notificationAuthorizationStatus.canPostNotifications {
            await workspace.refreshNotificationAuthorizationStatus()
        }
        guard !Task.isCancelled, workspace.notificationAuthorizationStatus.canPostNotifications else {
            return false
        }
        guard !Self.isRevokedOrUnavailable(account: account, in: workspace) else { return false }

        do {
            try await workspace.localNotificationCenter.post(request)
            if Self.isRevokedOrUnavailable(account: account, in: workspace) {
                await workspace.localNotificationCenter.removeNotifications(
                    forAccountIdHexes: [account.accountIdHex.lowercased()],
                    groupIdHexes: nil,
                    includingIdentifiers: [request.identifier]
                )
                return false
            }
            return true
        } catch {
            return false
        }
    }

    static func isRevokedOrUnavailable(account: AccountItem, in workspace: WorkspaceState) -> Bool {
        if AccountExit.shouldSuppressNotification(
            accountIdHex: account.accountIdHex,
            accountRef: account.accountRef,
            wasKnownAtStart: true,
            in: workspace
        ) {
            return true
        }
        guard
            let current = AccountExit.notificationAccount(
                accountIdHex: account.accountIdHex,
                accountRef: account.accountRef,
                in: workspace
            )
        else {
            return true
        }
        return current.signedOut || current.unlinked
    }
}
