import Foundation
import UserNotifications

nonisolated enum LocalNotificationCategory {
    /// Interactive message actions (`Reply` and `Mark as Read`) attached only to eligible
    /// non-hidden chat message banners.
    static let messageActions = "dev.ipf.whitenoise.notification.message-actions"
}

nonisolated enum LocalNotificationActionIdentifier {
    static let reply = "dev.ipf.whitenoise.notification.action.reply"
    static let markRead = "dev.ipf.whitenoise.notification.action.mark-read"
}

nonisolated enum LocalNotificationAction: Equatable, Sendable {
    case open
    case reply(text: String)
    case markRead
}

/// Plain value representation of a `UNNotificationResponse` so routing and action handling stay
/// independent of `UserNotifications` object construction in tests.
nonisolated struct LocalNotificationResponse: Equatable, Sendable {
    let notificationIdentifier: String
    let action: LocalNotificationAction
    let userInfo: [String: String]

    static func parse(
        actionIdentifier: String,
        userText: String?,
        notificationIdentifier: String,
        userInfo: [String: String]
    ) -> LocalNotificationResponse? {
        let action: LocalNotificationAction
        switch actionIdentifier {
        case UNNotificationDefaultActionIdentifier:
            action = .open
        case LocalNotificationActionIdentifier.reply:
            action = .reply(text: userText ?? "")
        case LocalNotificationActionIdentifier.markRead:
            action = .markRead
        default:
            return nil
        }

        return LocalNotificationResponse(
            notificationIdentifier: notificationIdentifier,
            action: action,
            userInfo: userInfo
        )
    }
}
