// coverage:ignore-file
//
//  FakeNip46SessionHandle.swift
//
//  Controllable in-memory `Nip46SessionHandle` for unit tests and SwiftUI previews.
//

#if DEBUG
    import Foundation
    import MarmotKit

    nonisolated final class FakeNip46SessionHandle: Nip46SessionHandle, @unchecked Sendable {
        static let defaultPermissions = Nip46PermissionsFfi(
            version: 2,
            grants: [
                "sign_event:450",
                "sign_event:490",
                "sign_event:30443",
                "sign_event:13",
                "sign_event:22242",
                "sign_event:10002",
                "sign_event:10050",
                "sign_event:5",
                "sign_event:0",
                "sign_event:3",
                "sign_event:10000",
                "sign_event:24242",
                "sign_event:451",
                "sign_event:30078",
                "nip44_encrypt",
                "nip44_decrypt",
            ]
        )

        private let lock = NSLock()
        private var _permissions: Nip46PermissionsFfi
        private var _status: Nip46StatusFfi
        private var _reviewedPermissions: Nip46PermissionsFfi?
        private var _approvedPermissions: Nip46PermissionsFfi?
        private var _connectedPublicKeyHex: String
        private var _approveError: Error?
        private var _connectError: Error?
        private var _pingError: Error?
        private var _logoutError: Error?
        private var _completeAuthError: Error?
        private var _cancelRequestError: Error?
        private var _onConnect: (@Sendable (FakeNip46SessionHandle) async throws -> String)?
        private var _onPing: (@Sendable (FakeNip46SessionHandle) async throws -> Void)?
        private var _connectCallCount = 0
        private var _pingCallCount = 0
        private var _disconnectCallCount = 0
        private var _cancelCallCount = 0
        private var _logoutCallCount = 0
        private var _completedAuthRequestIds: [String] = []
        private var _cancelledRequestIds: [String] = []
        let connectGate = AsyncFfiGate()

        init(
            permissions: Nip46PermissionsFfi = FakeNip46SessionHandle.defaultPermissions,
            status: Nip46StatusFfi = Nip46StatusFfi(
                state: .permissionApproval,
                lastError: .PermissionApprovalRequired,
                authUrl: nil,
                requestId: nil,
                generation: 0
            ),
            connectedPublicKeyHex: String = String(repeating: "a", count: 64)
        ) {
            self._permissions = permissions
            self._status = status
            self._connectedPublicKeyHex = connectedPublicKeyHex
        }

        var currentStatus: Nip46StatusFfi {
            get { lock.withLock { _status } }
            set { lock.withLock { _status = newValue } }
        }

        var requiredPermissions: Nip46PermissionsFfi {
            get { lock.withLock { _permissions } }
            set { lock.withLock { _permissions = newValue } }
        }

        var connectedPublicKeyHex: String {
            get { lock.withLock { _connectedPublicKeyHex } }
            set { lock.withLock { _connectedPublicKeyHex = newValue } }
        }

        var approvedPermissions: Nip46PermissionsFfi? {
            lock.withLock { _approvedPermissions }
        }

        var approveError: Error? {
            get { lock.withLock { _approveError } }
            set { lock.withLock { _approveError = newValue } }
        }

        var connectError: Error? {
            get { lock.withLock { _connectError } }
            set { lock.withLock { _connectError = newValue } }
        }

        var pingError: Error? {
            get { lock.withLock { _pingError } }
            set { lock.withLock { _pingError = newValue } }
        }

        var logoutError: Error? {
            get { lock.withLock { _logoutError } }
            set { lock.withLock { _logoutError = newValue } }
        }

        var completeAuthError: Error? {
            get { lock.withLock { _completeAuthError } }
            set { lock.withLock { _completeAuthError = newValue } }
        }

        var cancelRequestError: Error? {
            get { lock.withLock { _cancelRequestError } }
            set { lock.withLock { _cancelRequestError = newValue } }
        }

        var onConnect: (@Sendable (FakeNip46SessionHandle) async throws -> String)? {
            get { lock.withLock { _onConnect } }
            set { lock.withLock { _onConnect = newValue } }
        }

        var connectCallCount: Int { lock.withLock { _connectCallCount } }
        var pingCallCount: Int { lock.withLock { _pingCallCount } }
        var disconnectCallCount: Int { lock.withLock { _disconnectCallCount } }
        var cancelCallCount: Int { lock.withLock { _cancelCallCount } }
        var logoutCallCount: Int { lock.withLock { _logoutCallCount } }
        var completedAuthRequestIds: [String] { lock.withLock { _completedAuthRequestIds } }
        var cancelledRequestIds: [String] { lock.withLock { _cancelledRequestIds } }

        func permissions() -> Nip46PermissionsFfi {
            lock.withLock { _permissions }
        }

        func reviewPermissions() -> Nip46PermissionsFfi {
            lock.withLock {
                _reviewedPermissions = _permissions
                return _permissions
            }
        }

        func approvePermissions(version: UInt32, grants: [String]) async throws {
            try lock.withLock {
                if let error = _approveError { throw error }
                guard let reviewed = _reviewedPermissions,
                    reviewed.version == version,
                    reviewed.grants == grants,
                    _permissions.version == version,
                    _permissions.grants == grants
                else {
                    throw Nip46ErrorFfi.PermissionApprovalRequired
                }
                _approvedPermissions = Nip46PermissionsFfi(version: version, grants: grants)
                if _status.state == .permissionApproval {
                    _status = Nip46StatusFfi(
                        state: .disconnected,
                        lastError: nil,
                        authUrl: nil,
                        requestId: nil,
                        generation: _status.generation &+ 1
                    )
                }
            }
        }

        func connect() async throws -> String {
            let (approved, handler) = try lock.withLock {
                () -> (Bool, (@Sendable (FakeNip46SessionHandle) async throws -> String)?) in
                _connectCallCount += 1
                if _status.state == .cancelled {
                    throw Nip46ErrorFfi.Cancelled
                }
                let approved = _approvedPermissions == _permissions
                if approved {
                    _status = Nip46StatusFfi(
                        state: .connecting,
                        lastError: nil,
                        authUrl: nil,
                        requestId: nil,
                        generation: _status.generation &+ 1
                    )
                }
                return (approved, _onConnect)
            }
            guard approved else {
                throw Nip46ErrorFfi.PermissionApprovalRequired
            }
            if let handler {
                let pubkey = try await handler(self)
                lock.withLock {
                    _connectedPublicKeyHex = pubkey
                    _status = Nip46StatusFfi(
                        state: .ready,
                        lastError: nil,
                        authUrl: nil,
                        requestId: nil,
                        generation: _status.generation &+ 1
                    )
                }
                return pubkey
            }
            await connectGate.passIfArmed()
            try Task.checkCancellation()
            return try lock.withLock {
                if _status.state == .cancelled {
                    throw Nip46ErrorFfi.Cancelled
                }
                if _status.state == .disconnected {
                    throw Nip46ErrorFfi.Disconnected
                }
                if let error = _connectError {
                    _status = Nip46StatusFfi(
                        state: .unavailable,
                        lastError: error as? Nip46ErrorFfi,
                        authUrl: nil,
                        requestId: nil,
                        generation: _status.generation &+ 1
                    )
                    throw error
                }
                _status = Nip46StatusFfi(
                    state: .ready,
                    lastError: nil,
                    authUrl: nil,
                    requestId: nil,
                    generation: _status.generation &+ 1
                )
                return _connectedPublicKeyHex
            }
        }

        func pairingOffer() async throws -> String {
            throw Nip46ErrorFfi.Unsupported
        }

        func uri() throws -> String {
            throw Nip46ErrorFfi.Unsupported
        }

        func status() -> Nip46StatusFfi {
            lock.withLock { _status }
        }

        var onPing: (@Sendable (FakeNip46SessionHandle) async throws -> Void)? {
            get { lock.withLock { _onPing } }
            set { lock.withLock { _onPing = newValue } }
        }

        func ping() async throws {
            let handler = lock.withLock { () -> (@Sendable (FakeNip46SessionHandle) async throws -> Void)? in
                _pingCallCount += 1
                return _onPing
            }
            if let handler {
                try await handler(self)
                return
            }
            try lock.withLock {
                if let error = _pingError { throw error }
                guard _status.state == .ready else {
                    throw Nip46ErrorFfi.Unavailable
                }
            }
        }

        func disconnect() {
            lock.withLock {
                _disconnectCallCount += 1
                if _status.state != .cancelled && _status.state != .loggedOut {
                    _status = Nip46StatusFfi(
                        state: .disconnected,
                        lastError: nil,
                        authUrl: nil,
                        requestId: nil,
                        generation: _status.generation &+ 1
                    )
                }
            }
            connectGate.release()
        }

        func cancel() {
            lock.withLock {
                _cancelCallCount += 1
                _status = Nip46StatusFfi(
                    state: .cancelled,
                    lastError: .Cancelled,
                    authUrl: nil,
                    requestId: nil,
                    generation: _status.generation &+ 1
                )
            }
            connectGate.release()
        }

        func cancelRequest(requestId: String) throws {
            try lock.withLock {
                if let error = _cancelRequestError { throw error }
                guard _status.requestId == requestId else {
                    throw Nip46ErrorFfi.RequestNotFound
                }
                _cancelledRequestIds.append(requestId)
                _status = Nip46StatusFfi(
                    state: .ready,
                    lastError: .Cancelled,
                    authUrl: nil,
                    requestId: nil,
                    generation: _status.generation &+ 1
                )
            }
        }

        func completeAuth(requestId: String) throws {
            try lock.withLock {
                if let error = _completeAuthError { throw error }
                guard _status.requestId == requestId else {
                    throw Nip46ErrorFfi.RequestNotFound
                }
                _completedAuthRequestIds.append(requestId)
                _status = Nip46StatusFfi(
                    state: .connecting,
                    lastError: nil,
                    authUrl: nil,
                    requestId: requestId,
                    generation: _status.generation &+ 1
                )
            }
        }

        func logout() async throws {
            try lock.withLock {
                _logoutCallCount += 1
                if let error = _logoutError { throw error }
                _status = Nip46StatusFfi(
                    state: .loggedOut,
                    lastError: .LoggedOut,
                    authUrl: nil,
                    requestId: nil,
                    generation: _status.generation &+ 1
                )
            }
            connectGate.release()
        }
    }
#endif
