import Foundation
import MarmotKit
import Observation

/// Identifies one peer post-quantum key-change alert for busy/selection tracking.
nonisolated struct PeerPqKeyAlertKey: Hashable, Sendable {
    let accountIdHex: String
    let observedPqKeyHashHex: String?
    let groupIdHex: String?
    let leafIndex: UInt32?
    let source: PeerPqKeyAlertSourceFfi

    init(_ alert: PeerPqKeyAlertFfi) {
        self.accountIdHex = alert.accountIdHex.lowercased()
        self.observedPqKeyHashHex = alert.observedPqKeyHashHex?.lowercased()
        self.groupIdHex = alert.groupIdHex?.lowercased()
        self.leafIndex = alert.leafIndex
        self.source = alert.source
    }
}

/// Owns the active account's peer post-quantum key-change alerts (`Marmot.peerPqKeyAlerts`).
///
/// MDK pins each peer account to the first post-quantum (`ML-DSA-44`) key it verifies for it and
/// raises an alert whenever that peer is later seen with another key, or with none while pinned
/// (in a KeyPackage, a pending Welcome, or a group Commit — including same-index re-adds).
/// Refreshes on `MarmotEventFfi.peerPqKeyAlertsChanged` and exposes MDK's `confirmPeerPqKey` and
/// `dismissPeerPqKeyAlert` commands without inventing any host-side key policy.
@MainActor
@Observable
final class PeerPqKeyAlertsViewModel {
    private(set) var alerts: [PeerPqKeyAlertFfi] = []
    private(set) var busyKeys: Set<PeerPqKeyAlertKey> = []
    private(set) var lastError: String?

    @ObservationIgnored private let accountRef: String
    @ObservationIgnored private let accountIdHex: String
    @ObservationIgnored private let runtime: (any MarmotRuntime)?
    @ObservationIgnored private var eventsTask: Task<Void, Never>?
    @ObservationIgnored private var readTask: Task<Void, Never>?
    @ObservationIgnored private var readRequested = false
    @ObservationIgnored private var readGeneration: UInt64 = 0

    init(accountRef: String, accountIdHex: String, runtime: (any MarmotRuntime)?) {
        self.accountRef = accountRef
        self.accountIdHex = accountIdHex.lowercased()
        self.runtime = runtime
    }

    static func preview(alerts: [PeerPqKeyAlertFfi] = []) -> PeerPqKeyAlertsViewModel {
        let model = PeerPqKeyAlertsViewModel(accountRef: "preview", accountIdHex: "preview", runtime: nil)
        model.alerts = alerts
        return model
    }

    func start() {
        guard runtime != nil else { return }
        refresh()
        guard eventsTask == nil else { return }
        eventsTask = Task { [weak self] in
            await self?.runEventsLoop()
        }
    }

    func stop() {
        readGeneration &+= 1
        readRequested = false
        eventsTask?.cancel()
        eventsTask = nil
        readTask?.cancel()
        readTask = nil
    }

    func refresh() {
        guard runtime != nil else { return }
        if readTask != nil {
            readRequested = true
            return
        }
        let generation = readGeneration
        readTask = Task { [weak self] in
            await self?.drainReads(generation: generation)
        }
    }

    /// Alerts relevant to a chat: every alert scoped to `groupIdHex` (Welcome or Commit), plus any
    /// KeyPackage alert for one of the chat's members (such as a direct-chat peer).
    func alerts(forGroupIdHex groupIdHex: String, memberAccountIds: Set<String> = []) -> [PeerPqKeyAlertFfi] {
        let normalizedGroupId = groupIdHex.lowercased()
        let normalizedMembers = Set(memberAccountIds.map { $0.lowercased() })
        return alerts.filter { alert in
            if let alertGroupId = alert.groupIdHex?.lowercased(), alertGroupId == normalizedGroupId {
                return true
            }
            if alert.source == .keyPackage, normalizedMembers.contains(alert.accountIdHex.lowercased()) {
                return true
            }
            return false
        }
    }

    /// Pending-invitation alerts that block `acceptGroupInvite` with `PeerPqKeyUnconfirmed`.
    func welcomeAlerts(forGroupIdHex groupIdHex: String) -> [PeerPqKeyAlertFfi] {
        let normalizedGroupId = groupIdHex.lowercased()
        return alerts.filter { alert in
            alert.source == .welcome && alert.groupIdHex?.lowercased() == normalizedGroupId
        }
    }

    /// All alerts for a specific contact, shown on that contact's profile.
    func alerts(forAccountIdHex peerAccountIdHex: String) -> [PeerPqKeyAlertFfi] {
        let normalized = peerAccountIdHex.lowercased()
        return alerts.filter { $0.accountIdHex.lowercased() == normalized }
    }

    func isBusy(_ alert: PeerPqKeyAlertFfi) -> Bool {
        busyKeys.contains(PeerPqKeyAlertKey(alert))
    }

    /// Accepts the observed key (or clears the pin when `observedPqKeyHashHex == nil`), dropping
    /// matching alerts and unblocking held invites / KeyPackage invites once MDK accepts the pin.
    func confirm(_ alert: PeerPqKeyAlertFfi) async {
        guard let runtime else { return }
        let key = PeerPqKeyAlertKey(alert)
        guard !busyKeys.contains(key) else { return }
        busyKeys.insert(key)
        lastError = nil
        defer { busyKeys.remove(key) }
        do {
            try await runtime.confirmPeerPqKey(
                accountRef: accountRef,
                peerAccountIdHex: alert.accountIdHex,
                observedPqKeyHashHex: alert.observedPqKeyHashHex
            )
            await readNow()
        } catch {
            lastError = UserFacingError.message(for: error)
        }
    }

    /// Hides the alert without accepting the new key; the old pin stays in place.
    func dismiss(_ alert: PeerPqKeyAlertFfi) async {
        guard let runtime else { return }
        let key = PeerPqKeyAlertKey(alert)
        guard !busyKeys.contains(key) else { return }
        busyKeys.insert(key)
        lastError = nil
        defer { busyKeys.remove(key) }
        do {
            try await runtime.dismissPeerPqKeyAlert(
                accountRef: accountRef,
                peerAccountIdHex: alert.accountIdHex,
                observedPqKeyHashHex: alert.observedPqKeyHashHex
            )
            await readNow()
        } catch {
            lastError = UserFacingError.message(for: error)
        }
    }

    private func drainReads(generation: UInt64) async {
        defer {
            if readGeneration == generation {
                readTask = nil
            }
        }
        repeat {
            readRequested = false
            await readNow()
        } while readRequested && !Task.isCancelled && readGeneration == generation
    }

    private func readNow() async {
        guard let runtime else { return }
        do {
            let latest = try await runtime.peerPqKeyAlerts(accountRef: accountRef)
            guard !Task.isCancelled else { return }
            alerts = latest
        } catch {
            // Keep the last known list on transient read failure; the next event retries.
        }
    }

    private func runEventsLoop() async {
        guard let runtime else { return }
        do {
            let subscription = try runtime.subscribeEvents()
            while !Task.isCancelled {
                guard let event = try await runtime.nextEvent(subscription: subscription) else { return }
                if case .peerPqKeyAlertsChanged(let eventAccountIdHex, _) = event,
                    eventAccountIdHex.lowercased() == accountIdHex
                {
                    refresh()
                }
            }
        } catch {
            // Cancelled or runtime shut down.
        }
    }
}
