import Foundation
import MarmotKit

/// Schedules account-scoped disappearing-message retention sweeps using MDK's
/// `nextRetentionSweepDue(accountRef:nowMs:)`, with defensive minimum gaps, failure backoff,
/// event-driven rescheduling, and cancellation on account switch.
///
/// Owned by `AccountScope` so its lifetime matches the signed-in account and it never leaks
/// timers across account switches.
@MainActor
final class RetentionSweepScheduler {
    private let accountRef: String
    private let accountIdHex: String
    private let runtime: any MarmotRuntime
    private let minimumGapMs: UInt64
    private let failureBackoffMs: UInt64
    private let fallbackDelayMs: UInt64
    private let onSweep: @MainActor () async -> Bool

    private var scheduledTask: Task<Void, Never>?
    private var eventsTask: Task<Void, Never>?
    private var isStopped = false
    /// Monotonic token incremented on every schedule/stop so an earlier in-flight
    /// `nextRetentionSweepDue` call never overwrites or duplicates a newer wake.
    private var scheduleToken: UInt64 = 0

    init(
        accountRef: String,
        accountIdHex: String,
        runtime: any MarmotRuntime,
        minimumGapMs: UInt64 = 30_000,
        failureBackoffMs: UInt64 = 60_000,
        fallbackDelayMs: UInt64 = 5 * 60_000,
        onSweep: @escaping @MainActor () async -> Bool
    ) {
        self.accountRef = accountRef
        self.accountIdHex = accountIdHex.lowercased()
        self.runtime = runtime
        self.minimumGapMs = minimumGapMs
        self.failureBackoffMs = failureBackoffMs
        self.fallbackDelayMs = fallbackDelayMs
        self.onSweep = onSweep
    }

    var hasScheduledWake: Bool { scheduledTask != nil }

    func start() {
        isStopped = false
        Task { [weak self] in
            await self?.runSweepAndReschedule()
        }
        guard eventsTask == nil else { return }
        eventsTask = Task { [weak self] in
            await self?.runEventsLoop()
        }
    }

    func stop() {
        isStopped = true
        scheduleToken &+= 1
        scheduledTask?.cancel()
        scheduledTask = nil
        eventsTask?.cancel()
        eventsTask = nil
    }

    /// Runs one sweep, then asks MDK when the next sweep is due.
    func runSweepAndReschedule() async {
        guard !isStopped else { return }
        let hadFailure = await onSweep()
        guard !isStopped else { return }
        await scheduleNext(afterFailure: hadFailure)
    }

    /// Queries `nextRetentionSweepDue` and arms at most one cancellable wake.
    func scheduleNext(afterFailure: Bool = false) async {
        guard !isStopped else { return }
        scheduleToken &+= 1
        let token = scheduleToken
        scheduledTask?.cancel()
        scheduledTask = nil

        let nowMs = UInt64(max(0, Date().timeIntervalSince1970 * 1_000))
        let minDelay = afterFailure ? failureBackoffMs : minimumGapMs

        let delayMs: UInt64
        do {
            let due = try await runtime.nextRetentionSweepDue(
                accountRef: accountRef,
                nowMs: nowMs
            )
            guard !isStopped, scheduleToken == token else { return }
            guard let dueAtMs = due.dueAtMs else { return }
            let remainingMs = dueAtMs > nowMs ? dueAtMs - nowMs : 0
            delayMs = max(minDelay, remainingMs)
        } catch {
            guard !isStopped, scheduleToken == token else { return }
            delayMs = fallbackDelayMs
        }

        // Cancel any task that might have raced before installing the new one.
        scheduledTask?.cancel()
        scheduledTask = Task { [weak self] in
            do {
                try await Task.sleep(for: .milliseconds(Int64(min(delayMs, UInt64(Int64.max)))))
            } catch {
                return
            }
            guard !Task.isCancelled, let self, !self.isStopped, self.scheduleToken == token else { return }
            // Clear ownership of the completed wake BEFORE sweeping so `scheduleNext` never
            // cancels this running task while it awaits `nextRetentionSweepDue`.
            self.scheduledTask = nil
            await self.runSweepAndReschedule()
        }
    }

    /// Refreshes the next due time whenever an account event may have added or freed an expiry
    /// (new/sent messages, sync, retention change, read marker, or block-list change).
    private func runEventsLoop() async {
        do {
            let subscription = try runtime.subscribeEvents()
            while !Task.isCancelled && !isStopped {
                guard let event = try await runtime.nextEvent(subscription: subscription) else { return }
                if shouldReschedule(for: event) {
                    await scheduleNext(afterFailure: false)
                }
            }
        } catch {
            // Cancelled or runtime shut down.
        }
    }

    private func shouldReschedule(for event: MarmotEventFfi) -> Bool {
        switch event {
        case .messageReceived(let received):
            return received.accountIdHex.lowercased() == accountIdHex
        case .projectionUpdated(let update):
            return update.accountIdHex.lowercased() == accountIdHex
        case .groupJoined(let id, _, _),
            .groupStateUpdated(let id, _, _),
            .groupEvent(let id, _, _, _),
            .recoveryStatusChanged(let id, _):
            return id.lowercased() == accountIdHex
        default:
            return false
        }
    }
}
