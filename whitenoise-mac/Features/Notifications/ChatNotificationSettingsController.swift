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
        guard !isStopped, !mutatingGroupIds.contains(groupIdHex), let runtime else { return }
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
                self.loadStatesByGroupId[groupIdHex] = .loaded(ChatNotificationSettings(ffi: ffi))
                if hadFailedLoad {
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
        return succeeded
    }

    /// Applies an updated MDK settings snapshot returned by another mute/unmute mutation path.
    func record(_ settings: ChatNotificationSettings) {
        guard !isStopped else { return }
        loadTasksByGroupId[settings.groupIdHex]?.cancel()
        loadTasksByGroupId[settings.groupIdHex] = nil
        loadStatesByGroupId[settings.groupIdHex] = .loaded(settings)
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
    }
}
