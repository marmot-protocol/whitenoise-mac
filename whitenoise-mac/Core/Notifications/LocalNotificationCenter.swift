import Foundation

/// The app's seam onto local notifications. `MacLocalNotificationCenter` is the production
/// implementation; the tests substitute their own so no suite has to touch the real
/// `UNUserNotificationCenter` (which would prompt for permission).
@MainActor
protocol LocalNotificationCenter: AnyObject {
    func authorizationStatus() async -> LocalNotificationAuthorizationStatus
    func requestAuthorization() async throws -> LocalNotificationAuthorizationStatus
    func post(_ notification: LocalNotificationRequest) async throws
    /// Withdraws this Mac's notifications for `accountIdHexes`, delivered or still pending, plus
    /// `includingIdentifiers` (a request just posted may not have been delivered yet). `groupIdHexes`
    /// limits it to those chats.
    func removeNotifications(
        forAccountIdHexes accountIdHexes: Set<String>, groupIdHexes: Set<String>?, includingIdentifiers: [String]
    ) async
    /// Withdraws all of this Mac's notifications, delivered or still pending.
    func removeAllNotifications()
    /// Dismisses specific delivered notifications (for example after an inline action succeeds).
    func removeDeliveredNotifications(withIdentifiers identifiers: [String]) async
    func setResponseHandler(
        _ handler: @escaping @MainActor (LocalNotificationResponse, @escaping @MainActor () -> Void) -> Void
    )
}
