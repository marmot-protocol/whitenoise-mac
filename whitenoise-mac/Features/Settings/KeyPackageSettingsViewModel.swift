import Foundation
import MarmotKit
import Observation

enum KeyPackageSettingsError: Equatable {
    case unavailable(String)

    var message: String {
        switch self {
        case .unavailable(let message): message
        }
    }
}

@MainActor
@Observable
final class KeyPackageSettingsViewModel {
    private(set) var inventory: [AccountKeyPackageInventoryEntryFfi] = []
    private(set) var relayEvents: [AccountKeyPackageRelayEventFfi] = []
    private(set) var securityStatus: DeviceSecurityStatusFfi?
    /// Whether a refresh has read the relays for this account. `relayEvents` is only filled by a
    /// refresh, so an empty list means "not read yet" until one succeeds and "none" after. It
    /// lives here, beside the events, so leaving the page and coming back keeps the answer.
    private(set) var hasReadRelays = false
    private(set) var hasLoadedInventory = false
    private(set) var isLoading = false
    private(set) var isRefreshing = false
    private(set) var error: KeyPackageSettingsError?

    @ObservationIgnored private let accountRef: String
    @ObservationIgnored private let runtime: (any MarmotRuntime)?

    init(accountRef: String, runtime: (any MarmotRuntime)?) {
        self.accountRef = accountRef
        self.runtime = runtime
    }

    func loadLocalInventory() async {
        guard let runtime, !isLoading else { return }
        isLoading = true
        defer { isLoading = false }
        do {
            async let loadedInventory = FFIExecutor.run { [runtime, accountRef] in
                try runtime.localAccountKeyPackages(accountRef: accountRef)
            }
            async let loadedStatus: DeviceSecurityStatusFfi? = try? runtime.deviceSecurityStatus(accountRef: accountRef)
            let (loaded, status) = try await (loadedInventory, loadedStatus)
            guard !Task.isCancelled else { return }
            inventory = loaded
            if let status {
                securityStatus = status
            }
            hasLoadedInventory = true
            error = nil
        } catch is CancellationError {
            return
        } catch {
            self.error = .unavailable(UserFacingError.message(for: error))
        }
    }

    func refresh() async {
        guard let runtime, !isRefreshing else { return }
        isRefreshing = true
        defer { isRefreshing = false }
        do {
            let bootstrapRelays = try await FFIExecutor.run { [runtime, accountRef] in
                RelaySettingsSnapshot(lists: try runtime.accountRelayLists(accountRef: accountRef))
                    .networkBootstrapRelays
            }
            guard !Task.isCancelled else { return }
            async let inventory = runtime.refreshAccountKeyPackages(
                accountRef: accountRef,
                bootstrapRelays: bootstrapRelays
            )
            async let relayEvents = runtime.accountKeyPackageRelayEvents(
                accountRef: accountRef,
                bootstrapRelays: bootstrapRelays
            )
            async let status: DeviceSecurityStatusFfi? = try? runtime.deviceSecurityStatus(accountRef: accountRef)
            let (loadedInventory, loadedEvents, loadedStatus) = try await (inventory, relayEvents, status)
            guard !Task.isCancelled else { return }
            hasLoadedInventory = true
            self.inventory = loadedInventory
            self.relayEvents = loadedEvents
            if let loadedStatus {
                self.securityStatus = loadedStatus
            }
            hasReadRelays = true
            error = nil
        } catch is CancellationError {
            return
        } catch {
            self.error = .unavailable(UserFacingError.message(for: error))
        }
    }

    /// Active KeyPackage slots on this device, ordered Post-Quantum first, then Classical.
    var activeSlots: [KeyPackageSlotStatusFfi] {
        guard let slots = securityStatus?.keyPackageSlots else { return [] }
        let pqSlots = slots.filter { PostQuantumPresentation.isPostQuantumCiphersuite($0.ciphersuite) }
        let classicalSlots = slots.filter { !PostQuantumPresentation.isPostQuantumCiphersuite($0.ciphersuite) }
        return pqSlots + classicalSlots
    }

    var activeSlotEventIDs: Set<String> {
        Set(
            activeSlots.compactMap { slot in
                let id = slot.eventIdHex?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() ?? ""
                return id.isEmpty ? nil : id
            }
        )
    }

    /// Relay inventory entries excluding all active device slot event IDs.
    var otherRelayInventory: [AccountKeyPackageInventoryEntryFfi] {
        let excluded = activeSlotEventIDs
        guard !excluded.isEmpty else { return inventory }
        return inventory.filter { entry in
            let eventId = entry.record.eventIdHex.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            return eventId.isEmpty || !excluded.contains(eventId)
        }
    }

    func matchingInventoryEntry(for slot: KeyPackageSlotStatusFfi) -> AccountKeyPackageInventoryEntryFfi? {
        let slotEvent = slot.eventIdHex?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() ?? ""
        if !slotEvent.isEmpty,
            let match = inventory.first(where: {
                $0.record.eventIdHex.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == slotEvent
            })
        {
            return match
        }
        let slotId = slot.slotIdHex?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() ?? ""
        if !slotId.isEmpty,
            let match = inventory.first(where: {
                $0.record.keyPackageId.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == slotId
            })
        {
            return match
        }
        return nil
    }

    func matchingSlot(eventIdHex: String, keyPackageId: String) -> KeyPackageSlotStatusFfi? {
        let normalizedEvent = eventIdHex.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let normalizedSlot = keyPackageId.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard let slots = securityStatus?.keyPackageSlots else { return nil }
        if !normalizedEvent.isEmpty,
            let match = slots.first(where: {
                ($0.eventIdHex?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() ?? "") == normalizedEvent
            })
        {
            return match
        }
        if !normalizedSlot.isEmpty,
            let match = slots.first(where: {
                ($0.slotIdHex?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() ?? "") == normalizedSlot
            })
        {
            return match
        }
        return nil
    }

    func isPostQuantum(eventIdHex: String, keyPackageId: String, keyPackageBytes: UInt64) -> Bool {
        if let slot = matchingSlot(eventIdHex: eventIdHex, keyPackageId: keyPackageId) {
            return PostQuantumPresentation.isPostQuantumCiphersuite(slot.ciphersuite)
        }
        return keyPackageBytes >= PostQuantumPresentation.keyPackageByteThreshold
    }

    static func preview() -> KeyPackageSettingsViewModel {
        let model = KeyPackageSettingsViewModel(accountRef: "preview", runtime: nil)
        model.hasLoadedInventory = true
        return model
    }
}
