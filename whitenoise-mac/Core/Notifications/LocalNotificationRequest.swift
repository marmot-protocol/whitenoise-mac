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

    init(
        identifier: String,
        title: String,
        body: String,
        threadIdentifier: String,
        userInfo: [String: String],
        categoryIdentifier: String? = nil
    ) {
        self.identifier = identifier
        self.title = title
        self.body = body
        self.threadIdentifier = threadIdentifier
        self.userInfo = userInfo
        self.categoryIdentifier = categoryIdentifier
    }
}
