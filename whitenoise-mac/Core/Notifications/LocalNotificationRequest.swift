import Foundation

/// A local alert the app asks the system to post. Deliberately a plain value type with no
/// `UserNotifications` types in it, so callers (and the test fake) never touch `UNNotificationRequest`.
struct LocalNotificationRequest: Equatable {
    let identifier: String
    let title: String
    let body: String
    let threadIdentifier: String
    let userInfo: [String: String]
    let categoryIdentifier: String?
    /// For security alerts, which must be heard even in the middle of a burst of messages.
    let alwaysSounds: Bool

    init(
        identifier: String,
        title: String,
        body: String,
        threadIdentifier: String,
        userInfo: [String: String],
        categoryIdentifier: String? = nil,
        alwaysSounds: Bool = false
    ) {
        self.identifier = identifier
        self.title = title
        self.body = body
        self.threadIdentifier = threadIdentifier
        self.userInfo = userInfo
        self.categoryIdentifier = categoryIdentifier
        self.alwaysSounds = alwaysSounds
    }
}
