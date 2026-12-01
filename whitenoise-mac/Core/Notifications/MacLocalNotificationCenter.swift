import Foundation
import UserNotifications

@MainActor
final class MacLocalNotificationCenter: NSObject, LocalNotificationCenter, UNUserNotificationCenterDelegate {
    private let center: UNUserNotificationCenter
    private var responseHandler: (@MainActor ([String: String]) -> Void)?

    init(center: UNUserNotificationCenter = .current()) {
        self.center = center
        super.init()
        center.delegate = self
    }

    func authorizationStatus() async -> LocalNotificationAuthorizationStatus {
        await currentSettings().authorizationStatus.localNotificationStatus
    }

    func requestAuthorization() async throws -> LocalNotificationAuthorizationStatus {
        _ = try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Bool, Error>) in
            center.requestAuthorization(options: [.alert, .sound, .badge]) { granted, error in
                if let error {
                    continuation.resume(throwing: error)
                } else {
                    continuation.resume(returning: granted)
                }
            }
        }
        return await authorizationStatus()
    }

    func post(_ notification: LocalNotificationRequest) async throws {
        let content = UNMutableNotificationContent()
        content.title = notification.title
        content.body = notification.body
        content.sound = .default
        content.threadIdentifier = notification.threadIdentifier
        content.userInfo = notification.userInfo

        let request = UNNotificationRequest(
            identifier: notification.identifier,
            content: content,
            trigger: nil
        )

        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            center.add(request) { error in
                if let error {
                    continuation.resume(throwing: error)
                } else {
                    continuation.resume()
                }
            }
        }
    }

    func removeNotifications(forAccountIdHexes accountIdHexes: Set<String>, includingIdentifiers: [String]) async {
        let delivered = await center.deliveredNotifications()
        let identifiers = Self.notificationIdentifiers(
            matchingAccountIdHexes: accountIdHexes,
            in: delivered.map { ($0.request.identifier, $0.request.content.userInfo) },
            includingIdentifiers: includingIdentifiers
        )
        guard !identifiers.isEmpty else { return }
        center.removeDeliveredNotifications(withIdentifiers: identifiers)
        // `add`'s completion means accepted, not shown: a request posted just before the unlink
        // may still be pending, and removing it only as delivered would let it appear afterwards.
        center.removePendingNotificationRequests(withIdentifiers: identifiers)
    }

    nonisolated static func notificationIdentifiers(
        matchingAccountIdHexes accountIdHexes: Set<String>,
        in delivered: [(identifier: String, userInfo: [AnyHashable: Any])],
        includingIdentifiers: [String] = []
    ) -> [String] {
        func normalized(_ id: String) -> String { id.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
        let targets = Set(accountIdHexes.map(normalized)).subtracting([""])
        var matched = delivered.compactMap { entry -> String? in
            guard let deliveredAccountId = entry.userInfo["accountIdHex"] as? String,
                targets.contains(normalized(deliveredAccountId))
            else { return nil }
            return entry.identifier
        }
        var seen = Set(matched)
        for identifier in includingIdentifiers where !identifier.isEmpty && seen.insert(identifier).inserted {
            matched.append(identifier)
        }
        return matched
    }

    func setResponseHandler(_ handler: @escaping @MainActor ([String: String]) -> Void) {
        responseHandler = handler
    }

    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        didReceive response: UNNotificationResponse,
        withCompletionHandler completionHandler: @escaping () -> Void
    ) {
        let userInfo = response.notification.request.content.userInfo.reduce(into: [String: String]()) {
            result, element in
            guard let key = element.key as? String else { return }
            if let value = element.value as? String {
                result[key] = value
            }
        }

        Task { @MainActor [weak self] in
            self?.responseHandler?(userInfo)
            completionHandler()
        }
    }

    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification,
        withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
    ) {
        completionHandler([.banner, .list, .sound])
    }

    private func currentSettings() async -> UNNotificationSettings {
        await withCheckedContinuation { continuation in
            center.getNotificationSettings { settings in
                continuation.resume(returning: settings)
            }
        }
    }
}
