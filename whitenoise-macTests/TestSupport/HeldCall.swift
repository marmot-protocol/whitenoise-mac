import Synchronization

/// Holds one call until the test lets it finish.
final class HeldCall: Sendable {
    private let state = Mutex<(started: Bool, continuation: CheckedContinuation<Void, Never>?)>((false, nil))

    var started: Bool { state.withLock { $0.started } }

    func wait() async {
        await withCheckedContinuation { continuation in
            state.withLock {
                $0.continuation = continuation
                $0.started = true
            }
        }
    }

    func release() {
        let continuation = state.withLock { held in
            defer { held.continuation = nil }
            return held.continuation
        }
        continuation?.resume()
    }
}
