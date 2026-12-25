import Foundation
import MarmotKit

/// Removes expired disappearing messages for every signed-in profile, whichever one is open.
///
/// MDK decides what has expired and when to look next (`nextRetentionSweepDue`). Each profile is swept
/// once at the start and then at the time MDK gave, which is asked for again after anything that can
/// add or free an expiry. Owned by `SessionState`, which replaces it when the runtime or the set of
/// signed-in profiles changes.
@MainActor
final class RetentionSweepScheduler {
    private struct Wake {
        let at: ContinuousClock.Instant
        let task: Task<Void, Never>
    }

    /// The profiles to sweep, by lowercased account id, which is what events name them by.
    private let accounts: [String: AccountItem]
    private let runtime: any MarmotRuntime
    private let minimumGap: Duration
    private let failureBackoff: Duration
    private let fallbackDelay: Duration
    private let onSweep: @MainActor (AccountItem) async -> Bool

    private var wakes: [AccountItem.ID: Wake] = [:]
    /// The earliest each profile may be swept again, so messages MDK cannot remove yet never spin.
    private var earliestSweeps: [AccountItem.ID: ContinuousClock.Instant] = [:]
    private var eventsTask: Task<Void, Never>?
    private var isStopped = false

    /// `onSweep` sweeps one profile and returns whether any of it failed.
    init(
        accounts: [AccountItem],
        runtime: any MarmotRuntime,
        minimumGap: Duration = .seconds(5),
        failureBackoff: Duration = .seconds(60),
        fallbackDelay: Duration = .seconds(5 * 60),
        onSweep: @escaping @MainActor (AccountItem) async -> Bool
    ) {
        self.accounts = Dictionary(
            accounts.map { ($0.accountIdHex.lowercased(), $0) }, uniquingKeysWith: { first, _ in first })
        self.runtime = runtime
        self.minimumGap = minimumGap
        self.failureBackoff = failureBackoff
        self.fallbackDelay = fallbackDelay
        self.onSweep = onSweep
    }

    func start() {
        for account in accounts.values {
            Task { [weak self] in await self?.sweep(account) }
        }
        eventsTask = Task { [weak self] in await self?.followEvents() }
    }

    func stop() {
        isStopped = true
        eventsTask?.cancel()
        wakes.values.forEach { $0.task.cancel() }
        wakes = [:]
    }

    private func sweep(_ account: AccountItem) async {
        guard !isStopped else { return }
        wakes[account.id] = nil
        earliestSweeps[account.id] = .now + minimumGap
        if await onSweep(account) {
            earliestSweeps[account.id] = .now + failureBackoff
        }
        await scheduleNext(for: account)
    }

    /// Asks MDK when `account` next has something to remove and arms a wake for then.
    private func scheduleNext(for account: AccountItem) async {
        guard !isStopped else { return }
        let nowMs = UInt64(max(0, Date().timeIntervalSince1970 * 1_000))
        let delay: Duration
        do {
            let due = try await runtime.nextRetentionSweepDue(accountRef: account.accountRef, nowMs: nowMs)
            guard let dueAtMs = due.dueAtMs else { return }
            delay = .milliseconds(Int64(clamping: dueAtMs > nowMs ? dueAtMs - nowMs : 0))
        } catch {
            delay = fallbackDelay
        }
        guard !isStopped else { return }

        let now = ContinuousClock.now
        let next = max(now + delay, earliestSweeps[account.id] ?? now)
        // An armed wake only ever moves earlier. Moving it back on each event let a busy profile put
        // its sweep off for good, and a sweep that finds nothing due costs little.
        if let armed = wakes[account.id], armed.at <= next { return }
        wakes[account.id]?.task.cancel()
        wakes[account.id] = Wake(
            at: next,
            task: Task { [weak self] in
                try? await Task.sleep(until: next, clock: .continuous)
                guard !Task.isCancelled else { return }
                await self?.sweep(account)
            })
    }

    /// Asks again whenever an event may have added or freed an expiry: a new or sent message, a sync,
    /// a retention change, a read marker or a block-list change.
    private func followEvents() async {
        let subscription = runtime.subscribeEvents()
        while !Task.isCancelled, let event = try? await runtime.nextEvent(subscription: subscription) {
            guard let accountIdHex = Self.accountId(changedBy: event),
                let account = accounts[accountIdHex.lowercased()]
            else { continue }
            await scheduleNext(for: account)
        }
    }

    private static func accountId(changedBy event: MarmotEventFfi) -> String? {
        switch event {
        case .messageReceived(let received): received.accountIdHex
        case .projectionUpdated(let update): update.accountIdHex
        case .groupJoined(let id, _, _), .groupStateUpdated(let id, _, _), .groupEvent(let id, _, _, _),
            .recoveryStatusChanged(let id, _):
            id
        default: nil
        }
    }
}
