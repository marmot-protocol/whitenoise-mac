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
    @ObservationIgnored private var isStopped = false
    @ObservationIgnored private var startedReads = 0
    @ObservationIgnored private var shownRead = 0

    init(accountRef: String, accountIdHex: String, runtime: (any MarmotRuntime)?) {
        self.accountRef = accountRef
        self.accountIdHex = accountIdHex.lowercased()
        self.runtime = runtime
    }

    static func preview(health: AccountRelayHealthFfi) -> RelayHealthViewModel {
        let model = RelayHealthViewModel(accountRef: "preview", accountIdHex: "preview", runtime: nil)
        model.health = health
        return model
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
        isStopped = false
        let subscription = runtime.subscribeEvents()
        eventsTask = Task { [weak self] in
            await self?.refresh()
            await self?.observe(subscription)
        }
    }

    func stop() {
        eventsTask?.cancel()
        eventsTask = nil
        isStopped = true
    }

    /// Re-reads MDK's answer. Reads may overlap, so one that started before the answer on screen is
    /// dropped. A failed read keeps the last answer: it is no evidence that a problem went away.
    func refresh() async {
        guard let runtime, !isStopped else { return }
        startedReads += 1
        let read = startedReads
        guard let next = try? await runtime.accountRelayHealth(accountRef: accountRef) else { return }
        // Worked out on this Mac from what MDK already holds: nothing is sent or published.
        var repair = inboxRepair
        if next.warnings.isEmpty {
            repair = nil
        } else if let proposal = try? await runtime.proposeRelayRepair(accountRef: accountRef, scope: .inboxOnly) {
            repair = proposal.mode == .applicable ? proposal : nil
        }
        guard !isStopped, read > shownRead else { return }
        shownRead = read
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

    private func observe(_ subscription: EventsSubscription) async {
        guard let runtime else { return }
        while !Task.isCancelled {
            guard let event = try? await runtime.nextEvent(subscription: subscription) else { return }
            if case .relayHealthChanged(let changedAccountIdHex, _) = event,
                changedAccountIdHex.lowercased() == accountIdHex
            {
                await refresh()
            }
        }
    }
}
