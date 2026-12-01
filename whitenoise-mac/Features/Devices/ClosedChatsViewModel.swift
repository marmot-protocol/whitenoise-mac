import Foundation
import MarmotKit
import Observation

/// Breaks down the chats on this device that cannot accept linked devices (using MDK's
/// authoritative `chatsClosedToLinkedDevices` list joined with local chat titles), so Settings →
/// Devices can show *which* chats didn't sync, *why*, and offer an optional "Turn On Now" shortcut
/// on chats that are already turning on automatically.
///
/// Loaded lazily and kept current while the Devices page is open by observing group-state events
/// for this account.
@MainActor
@Observable
final class ClosedChatsViewModel {
    struct Entry: Identifiable, Equatable, Sendable {
        let groupIdHex: String
        let title: String
        let isDirect: Bool
        let reason: ChatClosedToLinkedDevicesReasonFfi
        let activation: AccountDevicesActivationFfi

        var id: String { groupIdHex }

        init(
            groupIdHex: String,
            title: String,
            isDirect: Bool,
            reason: ChatClosedToLinkedDevicesReasonFfi = .accountDevicesOff,
            activation: AccountDevicesActivationFfi
        ) {
            self.groupIdHex = groupIdHex
            self.title = title
            self.isDirect = isDirect
            self.reason = reason
            self.activation = activation
        }
    }

    let isAvailable: Bool
    private(set) var entries: [Entry] = []
    private(set) var isLoading = false
    private(set) var enablingGroupIds: Set<String> = []
    private(set) var error: String?

    @ObservationIgnored private let accountRef: String
    @ObservationIgnored private let accountIdHex: String
    @ObservationIgnored private let runtime: (any MarmotRuntime)?
    @ObservationIgnored private let onDidEnable: (@MainActor (String) async -> Void)?
    @ObservationIgnored private var loadGeneration = 0
    @ObservationIgnored private var reloadTask: Task<Void, Never>?
    @ObservationIgnored private var reloadRequested = false

    init(
        accountRef: String,
        accountIdHex: String,
        runtime: (any MarmotRuntime)?,
        isAvailable: Bool? = nil,
        onDidEnable: (@MainActor (String) async -> Void)? = nil
    ) {
        self.accountRef = accountRef
        self.accountIdHex = accountIdHex.lowercased()
        self.runtime = runtime
        self.isAvailable = isAvailable ?? (runtime?.deviceGroupsEnabled == true)
        self.onDidEnable = onDidEnable
    }

    /// Chats where every device is ready and MDK will turn linked devices on automatically
    /// (`eligible` when this account is an admin and can also use the optional shortcut, or
    /// `notAdmin` when waiting on another admin's device to commit).
    var turningOnAutomatically: [Entry] {
        entries.filter {
            $0.reason == .accountDevicesOff && ($0.activation == .eligible || $0.activation == .notAdmin)
        }
    }

    /// Subset of `turningOnAutomatically` where this account is an admin and may use the optional
    /// "Turn On Now" shortcut.
    var eligible: [Entry] {
        entries.filter { $0.reason == .accountDevicesOff && $0.activation == .eligible }
    }

    /// Chats blocked by a member needing an update, device rejoin, or device-limit cleanup.
    var waitingForUpdates: [Entry] {
        entries.filter {
            guard $0.reason == .accountDevicesOff else { return false }
            switch $0.activation {
            case .membersNeedUpdate, .devicesNeedReplacement, .deviceLimitExceeded: return true
            case .eligible, .notAdmin, .alreadyEnabled, .legacyGroup: return false
            }
        }
    }

    /// Subset of `turningOnAutomatically` where every device is ready and another admin's device
    /// will commit activation automatically.
    var waitingForAdmin: [Entry] {
        entries.filter { $0.reason == .accountDevicesOff && $0.activation == .notAdmin }
    }

    /// Older protocol-profile chats that never support linked devices.
    var legacy: [Entry] {
        entries.filter { $0.reason == .accountDevicesOff && $0.activation == .legacyGroup }
    }

    /// Chats that already require linked devices but name no relays a sibling Welcome can carry.
    var missingRelays: [Entry] {
        entries.filter { $0.reason == .chatRelays }
    }

    /// Chats that already hold this account's 20-device limit; removing a device frees a slot.
    var deviceLimitReached: [Entry] {
        entries.filter { $0.reason == .deviceLimitReached }
    }

    var hasClosedChats: Bool { !entries.isEmpty }

    func isEnabling(_ groupIdHex: String) -> Bool {
        enablingGroupIds.contains(groupIdHex.lowercased())
    }

    /// Subscribes to account group events before loading so a member updating while Devices
    /// settings is open moves their chat from "Waiting" to "Turning on automatically" even though
    /// the total closed-chat count does not change.
    func observe(loadInitially: Bool) async {
        guard isAvailable, let runtime else { return }
        let subscription = runtime.subscribeEvents()
        defer {
            reloadTask?.cancel()
            reloadTask = nil
            reloadRequested = false
        }
        if loadInitially {
            requestReload()
        }
        while !Task.isCancelled {
            let event: MarmotEventFfi?
            do {
                event = try await runtime.nextEvent(subscription: subscription)
            } catch {
                return
            }
            guard let event else { return }
            if shouldRefresh(for: event) {
                requestReload()
            }
        }
    }

    /// Coalesces bursts of group-state events so at most one scan runs at a time, followed by one
    /// trailing scan if newer events arrived while it ran.
    private func requestReload() {
        reloadRequested = true
        guard reloadTask == nil else { return }
        reloadTask = Task { [weak self] in
            while let self, !Task.isCancelled, self.reloadRequested {
                self.reloadRequested = false
                await self.load()
            }
            self?.reloadTask = nil
        }
    }

    func load() async {
        guard isAvailable, let runtime else { return }
        loadGeneration += 1
        let generation = loadGeneration
        isLoading = true
        error = nil
        defer {
            if generation == loadGeneration {
                isLoading = false
            }
        }

        let closed: [ChatClosedToLinkedDevicesFfi]
        do {
            closed = try await runtime.chatsClosedToLinkedDevices(accountRef: accountRef)
            try Task.checkCancellation()
        } catch {
            // Keep the last snapshot on a transient read failure.
            return
        }
        guard !Task.isCancelled, generation == loadGeneration else { return }

        if closed.isEmpty {
            entries = []
            return
        }

        let rowsByGroupId: [String: ChatListRowFfi]
        do {
            let rows = try await FFIExecutor.run {
                try runtime.chatList(accountRef: self.accountRef, includeArchived: true)
            }
            try Task.checkCancellation()
            rowsByGroupId = Dictionary(
                rows.map { ($0.groupIdHex.lowercased(), $0) },
                uniquingKeysWith: { first, _ in first }
            )
        } catch {
            rowsByGroupId = [:]
        }
        guard !Task.isCancelled, generation == loadGeneration else { return }

        let next: [Entry] = closed.map { item in
            let row = rowsByGroupId[item.groupIdHex.lowercased()]
            let trimmedTitle = row?.title.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let trimmedGroupName = row?.groupName.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let resolvedTitle: String
            if !trimmedTitle.isEmpty {
                resolvedTitle = trimmedTitle
            } else if !trimmedGroupName.isEmpty {
                resolvedTitle = trimmedGroupName
            } else {
                resolvedTitle = L10n.string("Untitled group")
            }
            return Entry(
                groupIdHex: item.groupIdHex,
                title: resolvedTitle,
                isDirect: row?.conversationKind == ChatConversationKindFfi.direct,
                reason: item.reason,
                activation: item.activation
            )
        }
        entries = next.sorted {
            let order = $0.title.localizedCaseInsensitiveCompare($1.title)
            if order != .orderedSame { return order == .orderedAscending }
            return $0.groupIdHex < $1.groupIdHex
        }
    }

    @discardableResult
    func enable(groupIdHex: String, advisory: GroupChangeAdvisoryPrompter?) async -> Bool {
        let normalized = groupIdHex.lowercased()
        guard isAvailable, let runtime, !enablingGroupIds.contains(normalized) else { return false }
        enablingGroupIds.insert(normalized)
        error = nil
        defer { enablingGroupIds.remove(normalized) }
        switch await AccountDevicesEnable.perform(
            runtime: runtime,
            accountRef: accountRef,
            groupIdHex: groupIdHex,
            advisory: advisory
        ) {
        case .enabled:
            // Invalidate any in-flight scan so it cannot restore the chat we just enabled.
            loadGeneration += 1
            entries.removeAll { $0.groupIdHex.lowercased() == normalized }
            await onDidEnable?(groupIdHex)
            return true
        case .declined, .cancelled:
            return false
        case .refused(let reason):
            loadGeneration += 1
            if let index = entries.firstIndex(where: { $0.groupIdHex.lowercased() == normalized }) {
                let existing = entries[index]
                if reason == .alreadyEnabled {
                    entries.remove(at: index)
                } else {
                    entries[index] = Entry(
                        groupIdHex: existing.groupIdHex,
                        title: existing.title,
                        isDirect: existing.isDirect,
                        reason: existing.reason,
                        activation: reason
                    )
                }
            }
            return false
        case .failed(let message):
            self.error = message
            return false
        }
    }

    private func shouldRefresh(for event: MarmotEventFfi) -> Bool {
        switch event {
        case .groupJoined(let id, _, _),
            .groupStateUpdated(let id, _, _),
            .linkedDevicesChanged(let id, _):
            id.lowercased() == accountIdHex
        default:
            false
        }
    }

    static func preview(entries: [Entry] = []) -> ClosedChatsViewModel {
        let model = ClosedChatsViewModel(
            accountRef: "preview", accountIdHex: "preview", runtime: nil, isAvailable: true)
        model.entries = entries
        return model
    }
}
