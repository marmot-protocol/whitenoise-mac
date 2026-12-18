import Foundation
import MarmotKit

/// Thread-safe abstraction over MDK's `Nip46SessionFfi` so pairing, status inspection,
/// permission approval, and disconnect can run off the main thread and be faked in tests.
nonisolated protocol Nip46SessionHandle: AnyObject, Sendable {
    func permissions() -> Nip46PermissionsFfi
    func reviewPermissions() -> Nip46PermissionsFfi
    func approvePermissions(version: UInt32, grants: [String]) async throws
    func connect() async throws -> String
    func pairingOffer() async throws -> String
    func uri() throws -> String
    func status() -> Nip46StatusFfi
    func ping() async throws
    func disconnect()
    func cancel()
    func cancelRequest(requestId: String) throws
    func completeAuth(requestId: String) throws
    func logout() async throws
}

/// Live `Nip46SessionHandle` backed by MDK's UniFFI `Nip46SessionFfi`.
nonisolated final class LiveNip46SessionHandle: Nip46SessionHandle, @unchecked Sendable {
    let rawSession: Nip46SessionFfi

    init(rawSession: Nip46SessionFfi) {
        self.rawSession = rawSession
    }

    func permissions() -> Nip46PermissionsFfi {
        rawSession.permissions()
    }

    func reviewPermissions() -> Nip46PermissionsFfi {
        rawSession.reviewPermissions()
    }

    func approvePermissions(version: UInt32, grants: [String]) async throws {
        try await rawSession.approvePermissions(version: version, grants: grants)
    }

    func connect() async throws -> String {
        try await rawSession.connect()
    }

    func pairingOffer() async throws -> String {
        try await rawSession.pairingOffer()
    }

    func uri() throws -> String {
        try rawSession.uri()
    }

    func status() -> Nip46StatusFfi {
        rawSession.status()
    }

    func ping() async throws {
        try await rawSession.ping()
    }

    func disconnect() {
        rawSession.disconnect()
    }

    func cancel() {
        rawSession.cancel()
    }

    func cancelRequest(requestId: String) throws {
        try rawSession.cancelRequest(requestId: requestId)
    }

    func completeAuth(requestId: String) throws {
        try rawSession.completeAuth(requestId: requestId)
    }

    func logout() async throws {
        try await rawSession.logout()
    }
}

/// JSON payload accepted by `Marmot.nip46New(configJson:)`.
/// MDK deserializes this with `#[serde(deny_unknown_fields)]`, so only documented fields are encoded.
nonisolated struct Nip46SessionConfig: Encodable, Equatable, Sendable {
    let uri: String?
    let name: String?

    init(bunkerURI: String, clientName: String = "White Noise") {
        self.uri = bunkerURI
        self.name = clientName
    }

    func encodedJSON() throws -> String {
        let data = try JSONEncoder().encode(self)
        guard let json = String(data: data, encoding: .utf8) else {
            throw Nip46ErrorFfi.Invalid
        }
        return json
    }
}
