import Foundation
import MarmotKit
import Observation

/// Manages the active account's NIP-46 remote-signer session in Settings → Profile Keys:
/// resumes the MDK-owned session via `nip46Resume`, reports live status, handles `https://`
/// `auth_url` challenges or expanded permission approvals, checks reachability (`ping`),
/// re-pairs via `nip46Register`, and performs deliberate disconnect (`logout` + `nip46Remove`).
@MainActor
@Observable
final class RemoteSignerSettingsViewModel {
    enum ConnectionStatus: Equatable {
        case unknown
        case connected
        case connecting
        case approvalRequired
        case permissionApprovalRequired
        case disconnected
        case loggedOut
        case unavailable

        var labelKey: String {
            switch self {
            case .unknown: "Checking…"
            case .connected: "Connected"
            case .connecting: "Connecting…"
            case .approvalRequired: "Approval required"
            case .permissionApprovalRequired: "Permission review required"
            case .disconnected: "Disconnected"
            case .loggedOut: "Signed out by signer"
            case .unavailable: "Unavailable"
            }
        }
    }

    private(set) var status: ConnectionStatus = .unknown
    private(set) var isLoading = false
    private(set) var isCheckingConnection = false
    private(set) var isApprovingPermissions = false
    private(set) var isDisconnecting = false
    private(set) var statusMessage: String?
    private(set) var error: String?
    private(set) var pendingPermissions: Nip46PermissionsFfi?
    private(set) var authChallenge: RemoteSignerAuthChallenge?
    private(set) var hasAcknowledgedAuth = false
    var isReconnectSheetPresented = false

    let reconnectModel = RemoteSignerSignInModel()
    let accountRef: String
    let isExternalSigner: Bool

    @ObservationIgnored let runtime: (any MarmotRuntime)?
    @ObservationIgnored private var session: (any Nip46SessionHandle)?
    @ObservationIgnored private var statusPollTask: Task<Void, Never>?
    @ObservationIgnored private let statusPollIntervalNanoseconds: UInt64
    /// Set to `false` when the Settings section disappears so an in-flight `load()` or operation
    /// completing later never restarts background polling while hidden.
    @ObservationIgnored private var allowsStatusPolling = true
    /// Tracks whether account-scoped NIP-46 credentials still need removal independently of
    /// transport state, so a failed `nip46Remove` after a successful `logout()` retains a retryable
    /// Disconnect action until credential erasure succeeds.
    private(set) var hasStoredCredentials = false
    /// Monotonic token incremented on every load or reset. Because cancelling a Swift `Task` is
    /// asynchronous, suspended `nip46Resume` and polling completions compare against their captured
    /// generation so stale results cannot overwrite a newer profile or reset state.
    @ObservationIgnored private var loadGeneration: UInt64 = 0

    init(
        accountRef: String,
        isExternalSigner: Bool,
        runtime: (any MarmotRuntime)?,
        statusPollIntervalNanoseconds: UInt64 = 250_000_000
    ) {
        self.accountRef = accountRef
        self.isExternalSigner = isExternalSigner
        self.runtime = runtime
        self.statusPollIntervalNanoseconds = statusPollIntervalNanoseconds
    }

    deinit {
        statusPollTask?.cancel()
    }

    var isBusy: Bool {
        isLoading || isCheckingConnection || isApprovingPermissions || isDisconnecting
    }

    var canDisconnect: Bool {
        isExternalSigner && !isBusy && (hasStoredCredentials || (status != .disconnected && status != .loggedOut))
    }

    /// The currently resumed MDK-owned NIP-46 session, if one is bound on this device.
    var activeSession: (any Nip46SessionHandle)? {
        session
    }

    /// Loads or refreshes the account's MDK-owned NIP-46 session handle and reads local status.
    func load() async {
        guard isExternalSigner, let runtime else { return }
        loadGeneration &+= 1
        let generation = loadGeneration
        stopStatusPolling()
        isLoading = true
        error = nil
        defer {
            if loadGeneration == generation {
                isLoading = false
            }
        }
        do {
            let resumed = try await runtime.nip46Resume(accountRef: accountRef)
            guard loadGeneration == generation else { return }
            session = resumed
            hasStoredCredentials = true
            applyStatus(resumed)
            syncStatusPolling(for: resumed, generation: generation)
        } catch MarmotKitError.ExternalSignerUnavailable(_) {
            guard loadGeneration == generation else { return }
            session = nil
            hasStoredCredentials = false
            pendingPermissions = nil
            authChallenge = nil
            hasAcknowledgedAuth = false
            status = .disconnected
        } catch {
            guard loadGeneration == generation else { return }
            session = nil
            pendingPermissions = nil
            authChallenge = nil
            hasAcknowledgedAuth = false
            status = .unavailable
            self.error = RemoteSignerErrorCopy.message(for: error)
        }
    }

    /// Pings the remote signer through MDK's shared transport.
    func checkConnection() async {
        guard isExternalSigner, !isBusy else { return }
        if session == nil {
            await load()
        }
        guard let session else { return }
        let generation = loadGeneration
        isCheckingConnection = true
        statusMessage = nil
        error = nil
        startStatusPolling(for: session, generation: generation, keepRunningWhileBusy: true)
        defer {
            isCheckingConnection = false
            if loadGeneration == generation, let activeSession = self.session {
                syncStatusPolling(for: activeSession, generation: generation)
            } else {
                stopStatusPolling()
            }
        }
        do {
            try await session.ping()
            guard loadGeneration == generation else { return }
            applyStatus(session)
            if status != .permissionApprovalRequired && status != .approvalRequired {
                status = .connected
                statusMessage = L10n.string("Remote signer is connected.")
            }
        } catch {
            guard loadGeneration == generation else { return }
            applyStatus(session)
            self.error = RemoteSignerErrorCopy.message(for: error)
        }
    }

    /// Approves an expanded required permission set after user review.
    func approvePendingPermissions() async {
        guard let session, let pending = pendingPermissions, !isBusy else { return }
        let generation = loadGeneration
        isApprovingPermissions = true
        statusMessage = nil
        error = nil
        startStatusPolling(for: session, generation: generation, keepRunningWhileBusy: true)
        defer {
            isApprovingPermissions = false
            if loadGeneration == generation, let activeSession = self.session {
                syncStatusPolling(for: activeSession, generation: generation)
            } else {
                stopStatusPolling()
            }
        }
        do {
            try await session.approvePermissions(version: pending.version, grants: pending.grants)
            guard loadGeneration == generation else { return }
            pendingPermissions = nil
            applyStatus(session)
            statusMessage = L10n.string("Signer permissions approved.")
        } catch {
            guard loadGeneration == generation else { return }
            applyStatus(session)
            self.error = RemoteSignerErrorCopy.message(for: error)
        }
    }

    /// Acknowledges an active `https://` `auth_url` challenge after browser approval.
    func acknowledgeAuthChallenge() {
        guard let session, let challenge = authChallenge else { return }
        do {
            try session.completeAuth(requestId: challenge.requestId)
            hasAcknowledgedAuth = true
            startStatusPolling(for: session, generation: loadGeneration, keepRunningWhileBusy: false)
        } catch {
            applyStatus(session)
        }
    }

    func cancelAuthChallenge() {
        guard let session, let challenge = authChallenge else { return }
        do {
            try session.cancelRequest(requestId: challenge.requestId)
            authChallenge = nil
            hasAcknowledgedAuth = false
            applyStatus(session)
            syncStatusPolling(for: session, generation: loadGeneration)
        } catch {
            applyStatus(session)
        }
    }

    /// Deliberately disconnects the remote signer: attempts MDK's bounded remote courtesy
    /// logout and removes account-scoped NIP-46 credentials via `nip46Remove`.
    /// Vault-deletion failures stay visible and retryable per MDK's contract.
    func disconnectRemoteSigner() async {
        guard isExternalSigner, let runtime, !isBusy else { return }
        let generation = loadGeneration
        isDisconnecting = true
        statusMessage = nil
        error = nil
        if let activeSession = session {
            startStatusPolling(for: activeSession, generation: generation, keepRunningWhileBusy: true)
        }
        defer {
            isDisconnecting = false
            if loadGeneration == generation, let activeSession = self.session {
                syncStatusPolling(for: activeSession, generation: generation)
            } else {
                stopStatusPolling()
            }
        }

        if let activeSession = session {
            do {
                try await activeSession.logout()
            } catch {
                // Best-effort courtesy logout; credential erasure below is authoritative.
            }
        }

        do {
            try await runtime.nip46Remove(accountRef: accountRef)
            guard loadGeneration == generation else { return }
            session = nil
            hasStoredCredentials = false
            pendingPermissions = nil
            authChallenge = nil
            hasAcknowledgedAuth = false
            status = .disconnected
            statusMessage = L10n.string("Remote signer disconnected. Reconnect to sign events from this Mac.")
        } catch {
            guard loadGeneration == generation else { return }
            // Retain retryable credential-removal ownership if vault erasure failed, even if
            // remote courtesy logout already moved transport state to `.loggedOut`.
            hasStoredCredentials = true
            self.error = RemoteSignerErrorCopy.message(for: error)
            if let activeSession = session {
                applyStatus(activeSession)
            }
        }
    }

    func presentReconnectSheet() {
        reconnectModel.reset()
        isReconnectSheetPresented = true
    }

    func dismissReconnectSheet() {
        reconnectModel.reset()
        isReconnectSheetPresented = false
    }

    func handleReconnectCompleted() async {
        isReconnectSheetPresented = false
        reconnectModel.reset()
        statusMessage = L10n.string("Remote signer connected.")
        await load()
    }

    func reset() {
        loadGeneration &+= 1
        stopStatusPolling()
        session = nil
        hasStoredCredentials = false
        pendingPermissions = nil
        authChallenge = nil
        hasAcknowledgedAuth = false
        statusMessage = nil
        error = nil
        reconnectModel.reset()
        isReconnectSheetPresented = false
    }

    /// Observes session status while the Settings section is visible so challenges or status
    /// transitions that arrive asynchronously update the UI without requiring a manual reload.
    func observeStatus() async {
        guard isExternalSigner else { return }
        let interval = statusPollIntervalNanoseconds
        while !Task.isCancelled {
            if let activeSession = session {
                applyStatus(activeSession)
            }
            do {
                try await Task.sleep(nanoseconds: interval)
            } catch {
                return
            }
        }
    }

    func setVisible(_ isVisible: Bool) {
        allowsStatusPolling = isVisible
        if isVisible {
            if let activeSession = session {
                syncStatusPolling(for: activeSession, generation: loadGeneration)
            }
        } else {
            stopStatusPolling()
        }
    }

    func stopStatusPolling() {
        statusPollTask?.cancel()
        statusPollTask = nil
    }

    private func syncStatusPolling(for handle: any Nip46SessionHandle, generation: UInt64) {
        guard allowsStatusPolling else {
            stopStatusPolling()
            return
        }
        if status == .approvalRequired || authChallenge != nil || status == .connecting {
            startStatusPolling(for: handle, generation: generation, keepRunningWhileBusy: false)
        } else {
            stopStatusPolling()
        }
    }

    private func startStatusPolling(
        for handle: any Nip46SessionHandle,
        generation: UInt64,
        keepRunningWhileBusy: Bool
    ) {
        stopStatusPolling()
        guard allowsStatusPolling else { return }
        let interval = statusPollIntervalNanoseconds
        statusPollTask = Task { [weak self] in
            while !Task.isCancelled {
                guard let self, self.loadGeneration == generation else { return }
                self.applyStatus(handle)
                if !keepRunningWhileBusy && !self.isBusy && self.status != .approvalRequired
                    && self.status != .connecting && self.authChallenge == nil
                {
                    return
                }
                do {
                    try await Task.sleep(nanoseconds: interval)
                } catch {
                    return
                }
            }
        }
    }

    static func preview(
        status: ConnectionStatus = .connected,
        isExternalSigner: Bool = true
    ) -> RemoteSignerSettingsViewModel {
        let model = RemoteSignerSettingsViewModel(
            accountRef: "preview",
            isExternalSigner: isExternalSigner,
            runtime: nil
        )
        model.status = status
        return model
    }

    private func applyStatus(_ handle: any Nip46SessionHandle) {
        let previousStatus = status
        let raw = handle.status()
        if let challenge = RemoteSignerAuthChallenge(status: raw) {
            if authChallenge?.requestId != challenge.requestId {
                authChallenge = challenge
                hasAcknowledgedAuth = false
            }
        } else if raw.state != .approval {
            authChallenge = nil
            hasAcknowledgedAuth = false
        }

        switch raw.state {
        case .ready:
            status = .connected
            pendingPermissions = nil
        case .connecting, .reconnecting, .listening:
            status = .connecting
            pendingPermissions = nil
        case .approval:
            status = .approvalRequired
            pendingPermissions = nil
        case .permissionApproval:
            status = .permissionApprovalRequired
            pendingPermissions = handle.reviewPermissions()
        case .disconnected, .cancelled:
            status = .disconnected
            pendingPermissions = nil
        case .loggedOut:
            status = .loggedOut
            pendingPermissions = nil
        case .unavailable:
            status = .unavailable
            pendingPermissions = nil
        }
        if status != previousStatus, status != .connected {
            statusMessage = nil
        }
    }
}
