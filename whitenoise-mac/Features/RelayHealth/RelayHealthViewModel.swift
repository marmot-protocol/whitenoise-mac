import Foundation
import MarmotKit
import Observation

/// MDK's warnings about the signed-in account's relays: event limits too small for White Noise,
/// inbox relays that turn senders away, relays that are unreachable or refused.
///
/// MDK owns the checks, thresholds, severities and the 14-day dismissal (mdk,
/// `docs/marmot-architecture/account-relay-health.md`). This mirrors its answer and never judges a
/// relay itself. Owned by `AccountScope`, so an account switch discards it.
@MainActor
@Observable
final class RelayHealthViewModel {
    private(set) var health: AccountRelayHealthFfi?
    /// The fix MDK proposes for the inbox list, nil when it has none it can make safely. It changes
    /// nothing until the reader confirms it (`RelaySettingsViewModel.applyRepair`).
    ///
    /// Inbox only: for the other list MDK would remove two working relays every new account starts
    /// with (mdk#4947).
    private(set) var inboxRepair: RelayRepairProposalFfi?
    private(set) var isDismissing = false

    @ObservationIgnored private let accountRef: String
    @ObservationIgnored private let accountIdHex: String
    @ObservationIgnored private let runtime: (any MarmotRuntime)?
    @ObservationIgnored private var eventsTask: Task<Void, Never>?
    @ObservationIgnored private var readTask: Task<Void, Never>?
    @ObservationIgnored private var isActive = true

    init(accountRef: String, accountIdHex: String, runtime: (any MarmotRuntime)?) {
        self.accountRef = accountRef
        self.accountIdHex = accountIdHex.lowercased()
        self.runtime = runtime
    }

    /// Every warning, dismissed ones included, in MDK's order: the most severe first.
    var warnings: [AccountRelayWarningFfi] { health?.warnings ?? [] }

    /// The one warning the sidebar shows. Notices stay in Settings → Relays, and so does a size limit
    /// on relays outside the inbox list: MDK warns about two of the relays every new account starts
    /// with, though it sends neither invitations nor group updates there.
    /// shortcut: a relay too small even for key packages is not shown here either, drop the size rule
    /// once mdk#4947 is fixed.
    var sidebarWarning: AccountRelayWarningFfi? {
        warnings.first {
            !$0.dismissed && $0.severity != .notice
                && ($0.kind != .relayEventLimitTooSmall || affectsInbox($0))
        }
    }

    func affectsInbox(_ warning: AccountRelayWarningFfi) -> Bool {
        health?.rows.contains { $0.roles.contains(.inbox) && warning.relays.contains($0.url) } == true
    }

    /// Subscribes before the first read, so a change between the two still arrives.
    func start() {
        guard eventsTask == nil, let runtime else { return }
        let events = runtime.events()
        eventsTask = Task { [weak self] in
            await self?.refresh()
            await self?.observe(events)
        }
    }

    func stop() {
        isActive = false
        eventsTask?.cancel()
        eventsTask = nil
        readTask?.cancel()
    }

    /// Re-reads MDK's answer. A newer read cancels an older one, whose answer could land last. Every
    /// caller waits for the newest, so none goes on with the answer from before it asked.
    func refresh() async {
        guard isActive else { return }
        readTask?.cancel()
        readTask = Task { await read() }
        var awaited: Task<Void, Never>?
        while let newest = readTask, newest != awaited {
            await newest.value
            awaited = newest
        }
    }

    /// A failed read keeps the last answer: it is no evidence that a problem went away.
    private func read() async {
        guard let runtime, let next = try? await runtime.accountRelayHealth(accountRef: accountRef) else { return }
        // Worked out on this Mac from what MDK already holds: nothing is sent or published.
        // An older fix is kept only while the health it was worked out from still holds.
        var repair = next == health ? inboxRepair : nil
        if !next.warnings.isEmpty,
            let proposal = try? await runtime.proposeRelayRepair(accountRef: accountRef, scope: .inboxOnly)
        {
            repair = proposal.mode == .applicable ? proposal : nil
        }
        guard !Task.isCancelled else { return }
        health = next
        inboxRepair = repair
    }

    /// Hides the warning from the sidebar until MDK raises it again. If MDK refuses, it stays shown.
    func dismiss(_ warning: AccountRelayWarningFfi) async {
        guard let runtime, !isDismissing else { return }
        isDismissing = true
        defer { isDismissing = false }
        _ = try? await runtime.dismissRelayWarning(
            accountRef: accountRef,
            kind: warning.kind,
            affectedRelaysFingerprint: warning.affectedRelaysFingerprint
        )
        await refresh()
    }

    private func observe(_ events: RuntimeEvents) async {
        for await event in events {
            if case .relayHealthChanged(let changedAccountIdHex, _) = event,
                changedAccountIdHex.lowercased() == accountIdHex
            {
                await refresh()
            }
        }
    }
}
