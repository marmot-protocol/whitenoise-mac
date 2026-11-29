import Foundation
import MarmotKit
import Observation

/// Breaks down the active chats on this device that cannot yet accept linked devices, so Settings →
/// Devices can show *which* chats didn't sync and let admins turn on every chat that is already
/// ready without hunting through the chat list.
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
        let activation: AccountDevicesActivationFfi

        var id: String { groupIdHex }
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

    /// Active chats where everyone has updated and this account is an admin.
    var eligible: [Entry] {
        entries.filter { $0.activation == .eligible }
    }

    /// Active chats blocked by a member needing an update, device rejoin, or device-limit cleanup.
    var waitingForUpdates: [Entry] {
        entries.filter {
            switch $0.activation {
            case .membersNeedUpdate, .devicesNeedReplacement, .deviceLimitExceeded: true
            case .eligible, .notAdmin, .alreadyEnabled, .legacyGroup: false
            }
        }
    }

    /// Active chats only an admin can turn on.
    var waitingForAdmin: [Entry] {
        entries.filter { $0.activation == .notAdmin }
    }

    /// Older protocol-profile chats that never support linked devices.
    var legacy: [Entry] {
        entries.filter { $0.activation == .legacyGroup }
    }

    var hasClosedChats: Bool { !entries.isEmpty }

    func isEnabling(_ groupIdHex: String) -> Bool {
        enablingGroupIds.contains(groupIdHex.lowercased())
    }

    /// Subscribes to account group events before loading so a member updating while Devices
    /// settings is open moves their chat from "Waiting" to "Ready to turn on" even though the
    /// total closed-chat count does not change.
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

        let rows: [ChatListRowFfi]
        do {
            rows = try await FFIExecutor.run {
                try runtime.chatList(accountRef: self.accountRef, includeArchived: false)
            }
            try Task.checkCancellation()
        } catch {
            // Keep the last snapshot on a transient read failure.
            return
        }

        let activeRows = rows.filter { row in
            !row.pendingConfirmation && row.selfMembership == .member
                && row.lifecycleState != .disbanded && row.lifecycleState != .unrecoverable
        }

        var next: [Entry] = []
        for row in activeRows {
            guard !Task.isCancelled, generation == loadGeneration else { return }
            do {
                let activation: AccountDevicesActivationFfi = try await runtime.accountDevicesActivation(
                    accountRef: accountRef, groupIdHex: row.groupIdHex)
                guard activation != AccountDevicesActivationFfi.alreadyEnabled else { continue }
                let trimmedTitle = row.title.trimmingCharacters(in: .whitespacesAndNewlines)
                let trimmedGroupName = row.groupName.trimmingCharacters(in: .whitespacesAndNewlines)
                let resolvedTitle: String
                if !trimmedTitle.isEmpty {
                    resolvedTitle = trimmedTitle
                } else if !trimmedGroupName.isEmpty {
                    resolvedTitle = trimmedGroupName
                } else {
                    resolvedTitle = L10n.string("Untitled group")
                }
                next.append(
                    Entry(
                        groupIdHex: row.groupIdHex,
                        title: resolvedTitle,
                        isDirect: row.conversationKind == ChatConversationKindFfi.direct,
                        activation: activation
                    )
                )
            } catch {
                // Skip unreadable chats rather than inventing a status.
            }
        }
        guard !Task.isCancelled, generation == loadGeneration else { return }
        entries = next.sorted {
            $0.title.localizedCaseInsensitiveCompare($1.title) == .orderedAscending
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
