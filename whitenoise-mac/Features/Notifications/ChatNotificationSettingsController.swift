import Foundation
import MarmotKit
import Observation

/// Account-scoped controller for per-chat MDK notification mode and mute state.
///
/// Reads and writes go directly to MDK's `chatNotificationSettings`, `setChatNotificationMode`,
/// `setChatMuted`, and `clearChatMuted` — no Mac-local metadata store is maintained. Owned by
/// `AccountScope` so switching accounts or signing out cancels all in-flight operations and drops
/// every cached snapshot automatically.
@MainActor
@Observable
final class ChatNotificationSettingsController {
    enum LoadState: Equatable {
        case idle
        case loading
        case loaded(ChatNotificationSettings)
        case failed(String)
    }

    struct FailedModeMutation: Equatable {
        let mode: ChatNotificationMode
        let clearMuteIfNeeded: Bool
    }

    let accountId: String
    @ObservationIgnored let accountRef: String
    @ObservationIgnored private let runtime: (any MarmotRuntime)?
    @ObservationIgnored private let onMuteChanged: @MainActor () async -> Void
    @ObservationIgnored private let onBackgroundError: @MainActor (String) -> Void

    private(set) var loadStatesByGroupId: [String: LoadState] = [:]
    private(set) var mutatingGroupIds: Set<String> = []
    private(set) var mutationErrorsByGroupId: [String: String] = [:]
    private(set) var failedMutationByGroupId: [String: FailedModeMutation] = [:]

    @ObservationIgnored private var loadTasksByGroupId: [String: Task<Void, Never>] = [:]
    @ObservationIgnored private var mutationTasksByGroupId: [String: Task<Bool, Never>] = [:]
    /// Per-chat monotonic counter bumped whenever a mode or mute mutation begins or commits.
    /// External mute/unmute callers capture this version before awaiting so a delayed response
    /// cannot overwrite a newer notification mode.
    @ObservationIgnored private var mutationVersionByGroupId: [String: UInt64] = [:]
    /// Chats that received a forced refresh or external mute/unmute snapshot while `setMode` was
    /// in flight and need an authoritative MDK reload once the mode mutation finishes.
    @ObservationIgnored private var pendingReconcileGroupIds: Set<String> = []
    @ObservationIgnored private var isStopped = false

    init(
        accountId: String,
        accountRef: String,
        runtime: (any MarmotRuntime)?,
        onMuteChanged: @escaping @MainActor () async -> Void = {},
        onBackgroundError: @escaping @MainActor (String) -> Void = { _ in }
    ) {
        self.accountId = accountId
        self.accountRef = accountRef
        self.runtime = runtime
        self.onMuteChanged = onMuteChanged
        self.onBackgroundError = onBackgroundError
    }

    func loadState(for groupIdHex: String) -> LoadState {
        loadStatesByGroupId[groupIdHex] ?? .idle
    }

    func settings(for groupIdHex: String) -> ChatNotificationSettings? {
        if case .loaded(let settings) = loadStatesByGroupId[groupIdHex] {
            return settings
        }
        return nil
    }

    func mode(for groupIdHex: String) -> ChatNotificationMode? {
        settings(for: groupIdHex)?.mode
    }

    func isMutating(groupIdHex: String) -> Bool {
        mutatingGroupIds.contains(groupIdHex)
    }

    func mutationError(for groupIdHex: String) -> String? {
        mutationErrorsByGroupId[groupIdHex]
    }

    func failedMutation(for groupIdHex: String) -> FailedModeMutation? {
        failedMutationByGroupId[groupIdHex]
    }

    func currentMutationVersion(for groupIdHex: String) -> UInt64 {
        mutationVersionByGroupId[groupIdHex] ?? 0
    }

    /// Loads settings if not yet cached, or forces a fresh MDK read when a cached snapshot's mute
    /// state disagrees with the live chat snapshot (for example, after a timed mute expires).
    func loadIfNeeded(groupIdHex: String, expectedMuted: Bool? = nil) async {
        let needsRefresh: Bool
        if let expectedMuted, let cached = settings(for: groupIdHex) {
            needsRefresh = cached.muted != expectedMuted
        } else {
            needsRefresh = false
        }
        await load(groupIdHex: groupIdHex, force: needsRefresh)
    }

    /// Retries the full previously failed mode change (preserving `clearMuteIfNeeded`), or reloads
    /// settings if no failed mutation is recorded.
    @discardableResult
    func retryFailedMutation(for groupIdHex: String) async -> Bool {
        if let failed = failedMutationByGroupId[groupIdHex] {
            return await setMode(
                failed.mode,
                for: groupIdHex,
                clearMuteIfNeeded: failed.clearMuteIfNeeded
            )
        }
        await load(groupIdHex: groupIdHex, force: true)
        return settings(for: groupIdHex) != nil
    }

    /// Loads MDK's current `ChatNotificationSettingsFfi` for `groupIdHex`.
    /// Cancels any previous read for the same chat so only the latest read commits.
    func load(groupIdHex: String, force: Bool = false) async {
        guard !isStopped, let runtime else { return }
        if mutatingGroupIds.contains(groupIdHex) {
            if force {
                pendingReconcileGroupIds.insert(groupIdHex)
            }
            return
        }
        if !force {
            switch loadState(for: groupIdHex) {
            case .loaded, .loading:
                return
            case .idle, .failed:
                break
            }
        }
        let hadFailedLoad: Bool =
            if case .failed = loadState(for: groupIdHex) { true } else { false }
        loadTasksByGroupId[groupIdHex]?.cancel()
        if settings(for: groupIdHex) == nil {
            loadStatesByGroupId[groupIdHex] = .loading
        }
        let accountRef = accountRef
        let task = Task { [weak self] in
            do {
                let ffi = try await FFIExecutor.run {
                    try runtime.chatNotificationSettings(accountRef: accountRef, groupIdHex: groupIdHex)
                }
                guard let self, !Task.isCancelled, !self.isStopped, !self.mutatingGroupIds.contains(groupIdHex) else {
                    return
                }
                let loaded = ChatNotificationSettings(ffi: ffi)
                self.loadStatesByGroupId[groupIdHex] = .loaded(loaded)
                if hadFailedLoad {
                    self.mutationErrorsByGroupId[groupIdHex] = nil
                    self.failedMutationByGroupId[groupIdHex] = nil
                } else if let failed = self.failedMutationByGroupId[groupIdHex],
                    failed.clearMuteIfNeeded, !loaded.muted, loaded.mode == failed.mode
                {
                    // A timed mute expired or was cleared elsewhere while the target mode was
                    // already saved, so the earlier failed unmute is no longer actionable.
                    self.mutationErrorsByGroupId[groupIdHex] = nil
                    self.failedMutationByGroupId[groupIdHex] = nil
                }
            } catch {
                guard let self, !Task.isCancelled, !self.isStopped, !self.mutatingGroupIds.contains(groupIdHex) else {
                    return
                }
                if self.settings(for: groupIdHex) == nil {
                    self.loadStatesByGroupId[groupIdHex] = .failed(UserFacingError.message(for: error))
                }
            }
        }
        loadTasksByGroupId[groupIdHex] = task
        await task.value
        if loadTasksByGroupId[groupIdHex] == task {
            loadTasksByGroupId[groupIdHex] = nil
        }
    }

    /// Updates MDK's per-chat notification mode (`All` or `Only Direct Mentions`).
    /// When `clearMuteIfNeeded` is true (action menu selecting a live mode on a muted chat),
    /// clears any active mute after persisting the mode so the chosen mode takes effect immediately.
    @discardableResult
    func setMode(
        _ mode: ChatNotificationMode,
        for groupIdHex: String,
        clearMuteIfNeeded: Bool = false
    ) async -> Bool {
        guard !isStopped, !mutatingGroupIds.contains(groupIdHex), let runtime else { return false }
        loadTasksByGroupId[groupIdHex]?.cancel()
        loadTasksByGroupId[groupIdHex] = nil
        pendingReconcileGroupIds.remove(groupIdHex)
        mutationVersionByGroupId[groupIdHex, default: 0] &+= 1
        mutatingGroupIds.insert(groupIdHex)
        mutationErrorsByGroupId[groupIdHex] = nil
        failedMutationByGroupId[groupIdHex] = nil

        let accountRef = accountRef
        let task = Task<Bool, Never> { [weak self] in
            do {
                let updatedModeFfi = try await FFIExecutor.run {
                    try runtime.setChatNotificationMode(
                        accountRef: accountRef,
                        groupIdHex: groupIdHex,
                        mode: mode.ffi
                    )
                }
                guard let self, !Task.isCancelled, !self.isStopped else { return false }
                let updatedModeSettings = ChatNotificationSettings(ffi: updatedModeFfi)
                self.loadStatesByGroupId[groupIdHex] = .loaded(updatedModeSettings)

                if clearMuteIfNeeded, updatedModeSettings.muted {
                    let unmutedFfi = try await FFIExecutor.run {
                        try runtime.clearChatMuted(accountRef: accountRef, groupIdHex: groupIdHex)
                    }
                    guard !Task.isCancelled, !self.isStopped else { return false }
                    self.loadStatesByGroupId[groupIdHex] = .loaded(ChatNotificationSettings(ffi: unmutedFfi))
                    await self.onMuteChanged()
                }
                return true
            } catch {
                guard let self, !Task.isCancelled, !self.isStopped else { return false }
                let message = UserFacingError.message(for: error)
                self.mutationErrorsByGroupId[groupIdHex] = message
                self.failedMutationByGroupId[groupIdHex] = FailedModeMutation(
                    mode: mode,
                    clearMuteIfNeeded: clearMuteIfNeeded
                )
                if self.settings(for: groupIdHex) == nil {
                    self.loadStatesByGroupId[groupIdHex] = .failed(message)
                }
                self.onBackgroundError(message)
                return false
            }
        }
        mutationTasksByGroupId[groupIdHex] = task
        let succeeded = await task.value
        if mutationTasksByGroupId[groupIdHex] == task {
            mutationTasksByGroupId[groupIdHex] = nil
        }
        mutatingGroupIds.remove(groupIdHex)
        if pendingReconcileGroupIds.remove(groupIdHex) != nil, !isStopped {
            await load(groupIdHex: groupIdHex, force: true)
        }
        return succeeded
    }

    /// Applies an updated MDK settings snapshot returned by another mute/unmute mutation path.
    ///
    /// - Parameter expectedVersion: Version captured via `currentMutationVersion(for:)` before the
    ///   external mute/unmute awaited. When a newer mode or mute mutation ran in the meantime, the
    ///   stale snapshot is rejected rather than overwriting the newer mode, and a fresh MDK read
    ///   reconciles state once no mode mutation is in flight.
    func record(_ settings: ChatNotificationSettings, expectedVersion: UInt64? = nil) {
        guard !isStopped else { return }
        let groupIdHex = settings.groupIdHex
        if mutatingGroupIds.contains(groupIdHex) {
            // Do not apply a potentially stale external snapshot while `setMode` is in flight;
            // reconcile from authoritative MDK state once the mutation finishes.
            pendingReconcileGroupIds.insert(groupIdHex)
            return
        }
        if let expectedVersion, currentMutationVersion(for: groupIdHex) != expectedVersion {
            Task { [weak self] in
                await self?.load(groupIdHex: groupIdHex, force: true)
            }
            return
        }
        mutationVersionByGroupId[groupIdHex, default: 0] &+= 1
        loadTasksByGroupId[groupIdHex]?.cancel()
        loadTasksByGroupId[groupIdHex] = nil
        loadStatesByGroupId[groupIdHex] = .loaded(settings)
        // A newer explicit mute/unmute supersedes any earlier failed unmute intent so Retry can
        // never undo the user's later mute preference.
        if let failed = failedMutationByGroupId[groupIdHex] {
            if settings.mode == failed.mode {
                failedMutationByGroupId[groupIdHex] = nil
                mutationErrorsByGroupId[groupIdHex] = nil
            } else if failed.clearMuteIfNeeded {
                failedMutationByGroupId[groupIdHex] = FailedModeMutation(
                    mode: failed.mode,
                    clearMuteIfNeeded: false
                )
            }
        }
    }

    func stop() {
        isStopped = true
        for task in loadTasksByGroupId.values { task.cancel() }
        loadTasksByGroupId.removeAll()
        for task in mutationTasksByGroupId.values { task.cancel() }
        mutationTasksByGroupId.removeAll()
        mutatingGroupIds.removeAll()
        loadStatesByGroupId.removeAll()
        mutationErrorsByGroupId.removeAll()
        failedMutationByGroupId.removeAll()
        mutationVersionByGroupId.removeAll()
        pendingReconcileGroupIds.removeAll()
    }
}
