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
    @ObservationIgnored private var loadGeneration: UInt64 = 0

    init(
        accountRef: String,
        isExternalSigner: Bool,
        runtime: (any MarmotRuntime)?
    ) {
        self.accountRef = accountRef
        self.isExternalSigner = isExternalSigner
        self.runtime = runtime
    }

    var isBusy: Bool {
        isLoading || isCheckingConnection || isApprovingPermissions || isDisconnecting
    }

    var canDisconnect: Bool {
        isExternalSigner && !isBusy && status != .disconnected && status != .loggedOut
    }

    /// Loads or refreshes the account's MDK-owned NIP-46 session handle and reads local status.
    func load() async {
        guard isExternalSigner, let runtime else { return }
        loadGeneration &+= 1
        let generation = loadGeneration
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
            applyStatus(resumed)
        } catch MarmotKitError.ExternalSignerUnavailable(_) {
            guard loadGeneration == generation else { return }
            session = nil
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
        isCheckingConnection = true
        statusMessage = nil
        error = nil
        defer { isCheckingConnection = false }
        do {
            try await session.ping()
            applyStatus(session)
            status = .connected
            statusMessage = L10n.string("Remote signer is connected.")
        } catch {
            applyStatus(session)
            self.error = RemoteSignerErrorCopy.message(for: error)
        }
    }

    /// Approves an expanded required permission set after user review.
    func approvePendingPermissions() async {
        guard let session, let pending = pendingPermissions, !isBusy else { return }
        isApprovingPermissions = true
        statusMessage = nil
        error = nil
        defer { isApprovingPermissions = false }
        do {
            try await session.approvePermissions(version: pending.version, grants: pending.grants)
            pendingPermissions = nil
            applyStatus(session)
            statusMessage = L10n.string("Signer permissions approved.")
        } catch {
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
        } catch {
            applyStatus(session)
        }
    }

    /// Deliberately disconnects the remote signer: attempts MDK's bounded remote courtesy
    /// logout and removes account-scoped NIP-46 credentials via `nip46Remove`.
    /// Vault-deletion failures stay visible and retryable per MDK's contract.
    func disconnectRemoteSigner() async {
        guard isExternalSigner, let runtime, !isBusy else { return }
        isDisconnecting = true
        statusMessage = nil
        error = nil
        defer { isDisconnecting = false }

        var logoutFailure: Error?
        if let activeSession = session {
            do {
                try await activeSession.logout()
            } catch {
                logoutFailure = error
            }
        }

        do {
            try await runtime.nip46Remove(accountRef: accountRef)
            session = nil
            pendingPermissions = nil
            authChallenge = nil
            hasAcknowledgedAuth = false
            status = .disconnected
            statusMessage = L10n.string("Remote signer disconnected. Reconnect to sign events from this Mac.")
        } catch {
            // Retain retryable state if credential erasure failed.
            self.error = RemoteSignerErrorCopy.message(for: logoutFailure ?? error)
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
        session = nil
        pendingPermissions = nil
        authChallenge = nil
        hasAcknowledgedAuth = false
        statusMessage = nil
        error = nil
        reconnectModel.reset()
        isReconnectSheetPresented = false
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
    }
}
