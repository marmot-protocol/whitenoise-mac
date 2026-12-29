import Foundation
import UserNotifications

@MainActor
final class MacLocalNotificationCenter: NSObject, LocalNotificationCenter, UNUserNotificationCenterDelegate {
    private let center: UNUserNotificationCenter
    private let soundThrottle: NotificationSoundThrottle
    private let addRequest: @MainActor (UNNotificationRequest) async throws -> Void
    private var responseHandler: (@MainActor (LocalNotificationResponse, @escaping @MainActor () -> Void) -> Void)?

    /// `addRequest` hands a finished request to the system; `nil` adds it to `center`.
    init(
        center: UNUserNotificationCenter = .current(),
        soundThrottle: NotificationSoundThrottle? = nil,
        addRequest: (@MainActor (UNNotificationRequest) async throws -> Void)? = nil
    ) {
        self.center = center
        self.soundThrottle = soundThrottle ?? NotificationSoundThrottle()
        self.addRequest = addRequest ?? { try await center.add($0) }
        super.init()
        center.delegate = self
        center.setNotificationCategories(Self.notificationCategories())
    }

    /// Categories registered with `UNUserNotificationCenter`. Both inline actions require
    /// authentication so locked screens cannot reply or mutate read state without unlocking, and
    /// neither forces the app to the foreground.
    nonisolated static func notificationCategories(locale: Locale? = nil) -> Set<UNNotificationCategory> {
        let replyTitle = locale.map { L10n.string("Reply", locale: $0) } ?? L10n.string("Reply")
        let sendTitle = locale.map { L10n.string("Send", locale: $0) } ?? L10n.string("Send")
        let placeholder = locale.map { L10n.string("Message", locale: $0) } ?? L10n.string("Message")
        let markReadTitle = locale.map { L10n.string("Mark as Read", locale: $0) } ?? L10n.string("Mark as Read")

        let replyAction = UNTextInputNotificationAction(
            identifier: LocalNotificationActionIdentifier.reply,
            title: replyTitle,
            options: [.authenticationRequired],
            textInputButtonTitle: sendTitle,
            textInputPlaceholder: placeholder
        )
        let markReadAction = UNNotificationAction(
            identifier: LocalNotificationActionIdentifier.markRead,
            title: markReadTitle,
            options: [.authenticationRequired]
        )
        let messageCategory = UNNotificationCategory(
            identifier: LocalNotificationCategory.messageActions,
            actions: [replyAction, markReadAction],
            intentIdentifiers: [],
            options: []
        )
        return [messageCategory]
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
        if notification.alwaysSounds {
            try await post(notification, isAudible: true)
        } else {
            try await soundThrottle.withSoundDecision { isAudible in
                try await post(notification, isAudible: isAudible)
            }
        }
    }

    private func post(_ notification: LocalNotificationRequest, isAudible: Bool) async throws {
        let content = UNMutableNotificationContent()
        content.title = notification.title
        content.body = notification.body
        content.sound = isAudible ? .default : nil
        content.threadIdentifier = notification.threadIdentifier
        content.userInfo = notification.userInfo
        if let categoryIdentifier = notification.categoryIdentifier {
            center.setNotificationCategories(Self.notificationCategories())
            content.categoryIdentifier = categoryIdentifier
        }

        let request = UNNotificationRequest(
            identifier: notification.identifier,
            content: content,
            trigger: nil
        )

        try await addRequest(request)
    }

    func removeNotifications(
        forAccountIdHexes accountIdHexes: Set<String>, groupIdHexes: Set<String>?, includingIdentifiers: [String]
    ) async {
        // `add`'s completion means accepted, not shown: a request posted just before the unlink may
        // still be pending, so match the pending queue too. Pending is read first, so a request
        // delivered between the two reads is still caught by the second.
        let pending = await center.pendingNotificationRequests()
        let delivered = await center.deliveredNotifications()
        let identifiers = Self.notificationIdentifiers(
            matchingAccountIdHexes: accountIdHexes,
            groupIdHexes: groupIdHexes,
            in: pending.map { ($0.identifier, $0.content.userInfo) }
                + delivered.map { ($0.request.identifier, $0.request.content.userInfo) },
            includingIdentifiers: includingIdentifiers
        )
        guard !identifiers.isEmpty else { return }
        center.removePendingNotificationRequests(withIdentifiers: identifiers)
        center.removeDeliveredNotifications(withIdentifiers: identifiers)
    }

    func removeAllNotifications() {
        // A unit test that injects no center runs on White Noise Dev's real one.
        guard !AppLaunchConfiguration.isRunningUnderTest else { return }
        center.removeAllPendingNotificationRequests()
        center.removeAllDeliveredNotifications()
    }

    nonisolated static func notificationIdentifiers(
        matchingAccountIdHexes accountIdHexes: Set<String>,
        groupIdHexes: Set<String>?,
        in notifications: [(identifier: String, userInfo: [AnyHashable: Any])],
        includingIdentifiers: [String] = []
    ) -> [String] {
        func normalized(_ id: String) -> String { id.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
        let targets = Set(accountIdHexes.map(normalized)).subtracting([""])
        let accountMatches = notifications.compactMap { entry -> String? in
            guard let accountIdHex = entry.userInfo["accountIdHex"] as? String,
                targets.contains(normalized(accountIdHex))
            else { return nil }
            if let groupIdHexes {
                guard let groupIdHex = entry.userInfo["groupIdHex"] as? String, groupIdHexes.contains(groupIdHex)
                else { return nil }
            }
            return entry.identifier
        }
        // One request can be read both pending and delivered.
        var seen = Set<String>()
        return (accountMatches + includingIdentifiers).filter { !$0.isEmpty && seen.insert($0).inserted }
    }

    func removeDeliveredNotifications(withIdentifiers identifiers: [String]) async {
        var seen = Set<String>()
        let unique = identifiers.filter { !$0.isEmpty && seen.insert($0).inserted }
        guard !unique.isEmpty else { return }
        center.removePendingNotificationRequests(withIdentifiers: unique)
        center.removeDeliveredNotifications(withIdentifiers: unique)
    }

    func setResponseHandler(
        _ handler: @escaping @MainActor (LocalNotificationResponse, @escaping @MainActor () -> Void) -> Void
    ) {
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
        let userText = (response as? UNTextInputNotificationResponse)?.userText
        guard
            let parsed = LocalNotificationResponse.parse(
                actionIdentifier: response.actionIdentifier,
                userText: userText,
                notificationIdentifier: response.notification.request.identifier,
                userInfo: userInfo
            )
        else {
            completionHandler()
            return
        }

        Task { @MainActor [weak self] in
            guard let handler = self?.responseHandler else {
                completionHandler()
                return
            }
            handler(parsed) {
                completionHandler()
            }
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
