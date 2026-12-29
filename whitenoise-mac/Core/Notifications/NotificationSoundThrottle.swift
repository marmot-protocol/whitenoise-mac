import Foundation

/// Decides which notifications make a sound. After a wake or a reconnect the missed messages are
/// posted one right after another; the first of them sounds and the rest arrive silently.
///
/// The window runs from the last sound and silent posts do not extend it, so a chat that never
/// goes quiet still sounds once per window instead of falling silent for good.
@MainActor
final class NotificationSoundThrottle {
    static let window: Duration = .seconds(5)

    private let now: () -> ContinuousClock.Instant
    private var lastSoundAt: ContinuousClock.Instant?

    /// `ContinuousClock` keeps counting while the Mac sleeps, so a sound from before sleep does not
    /// silence the first message after waking.
    init(now: @escaping () -> ContinuousClock.Instant = { ContinuousClock.now }) {
        self.now = now
    }

    /// Posts with a sound if none was played within the window. The sound is claimed before the
    /// post, so two posts in flight together cannot both take it, and is given back if the post fails.
    func withSoundDecision(_ post: (_ isAudible: Bool) async throws -> Void) async throws {
        let time = now()
        if let lastSoundAt, lastSoundAt.duration(to: time) < Self.window {
            try await post(false)
            return
        }
        let previousSoundAt = lastSoundAt
        lastSoundAt = time
        do {
            try await post(true)
        } catch {
            if lastSoundAt == time { lastSoundAt = previousSoundAt }
            throw error
        }
    }
}
