import Foundation
import Testing
import UserNotifications

@testable import whitenoise_mac

/// One sound per burst of notifications, checked on the requests handed to the system.
@MainActor
struct NotificationSoundTests {
    @MainActor
    private final class Harness {
        private struct AddFailure: Error {}

        var now = ContinuousClock.now
        var failsNextAdd = false
        private(set) var added: [UNNotificationRequest] = []
        private(set) lazy var center = MacLocalNotificationCenter(
            soundThrottle: NotificationSoundThrottle(now: { [unowned self] in now }),
            addRequest: { [unowned self] request in
                if failsNextAdd {
                    failsNextAdd = false
                    throw AddFailure()
                }
                added.append(request)
            }
        )

        var audible: [Bool] { added.map { $0.content.sound != nil } }

        func post(_ identifier: String, alwaysSounds: Bool = false) async throws {
            try await center.post(
                LocalNotificationRequest(
                    identifier: identifier,
                    title: "Alice",
                    body: identifier,
                    threadIdentifier: "chat",
                    userInfo: [:],
                    alwaysSounds: alwaysSounds
                )
            )
        }
    }

    @Test func aBurstSoundsOnceAndStillPostsEveryMessage() async throws {
        let harness = Harness()
        for index in 0..<5 {
            try await harness.post("message-\(index)")
            harness.now += .milliseconds(100)
        }

        #expect(harness.audible == [true, false, false, false, false])
        #expect(harness.added.map(\.content.body) == (0..<5).map { "message-\($0)" })
    }

    @Test func silentPostsDoNotExtendTheWindow() async throws {
        let harness = Harness()
        try await harness.post("first")
        harness.now += NotificationSoundThrottle.window - .milliseconds(1)
        try await harness.post("inside")
        harness.now += .milliseconds(1)
        try await harness.post("after")

        #expect(harness.audible == [true, false, true])
    }

    @Test func aFailedPostGivesItsSoundToTheNextOne() async throws {
        let harness = Harness()
        harness.failsNextAdd = true
        await #expect(throws: (any Error).self) { try await harness.post("failed") }
        try await harness.post("next")

        #expect(harness.audible == [true])
    }

    @Test func aSecurityAlertSoundsInsideABurst() async throws {
        let harness = Harness()
        try await harness.post("message")
        try await harness.post("security", alwaysSounds: true)
        try await harness.post("another message")

        #expect(harness.audible == [true, true, false])
    }

    @Test func deviceSecurityAlertsAlwaysSound() {
        let account = String(repeating: "a", count: 64)
        #expect(DeviceSecurityAlertNotifications.signInRequest(accountIdHex: account, signIns: []).alwaysSounds)
        #expect(DeviceSecurityAlertNotifications.compromiseRequest(accountIdHex: account, items: []).alwaysSounds)
    }
}
