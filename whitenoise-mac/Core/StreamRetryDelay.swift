import Foundation

/// How long to wait before opening a MarmotKit stream again: 250 ms, doubling to 4 s while it keeps
/// failing. MarmotKit ends a stream for good when it replaces the worker behind it, so whoever
/// follows one has to open another.
nonisolated struct StreamRetryDelay {
    private var next: Duration = .milliseconds(250)

    /// The stream opened, so the next wait is short again.
    mutating func reset() {
        self = StreamRetryDelay()
    }

    /// Throws when the calling task is cancelled.
    mutating func wait() async throws {
        try await Task.sleep(for: next)
        next = min(next * 2, .seconds(4))
    }
}
