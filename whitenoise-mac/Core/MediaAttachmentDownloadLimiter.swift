//
//  MediaAttachmentDownloadLimiter.swift
//  whitenoise-mac
//

import Foundation

/// Bounds concurrent attachment downloads so opening a media-heavy chat cannot spawn
/// unbounded FFI `downloadMedia` calls.
nonisolated enum MediaAttachmentDownloadConcurrency {
    static let maxConcurrentDownloads = 4
}

actor MediaAttachmentDownloadLimiter {
    static let shared = MediaAttachmentDownloadLimiter(
        maxConcurrent: MediaAttachmentDownloadConcurrency.maxConcurrentDownloads
    )

    private struct QueuedWaiter {
        let id: UUID
        let continuation: CheckedContinuation<Void, Error>
    }

    private let maxConcurrent: Int
    private var inFlight = 0
    private var waiters: [QueuedWaiter] = []

    init(maxConcurrent: Int) {
        self.maxConcurrent = max(1, maxConcurrent)
    }

    func acquire() async throws {
        try Task.checkCancellation()
        if inFlight < maxConcurrent {
            inFlight += 1
            return
        }

        let waiterID = UUID()
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                if Task.isCancelled {
                    continuation.resume(throwing: CancellationError())
                } else {
                    waiters.append(QueuedWaiter(id: waiterID, continuation: continuation))
                }
            }
        } onCancel: {
            Task { await self.cancelQueuedWaiter(id: waiterID) }
        }
        if Task.isCancelled {
            release()
            throw CancellationError()
        }
    }

    func release() {
        if let waiter = waiters.first {
            waiters.removeFirst()
            waiter.continuation.resume()
        } else {
            inFlight -= 1
        }
    }

    /// Owns a permit for the lifetime of the actual operation, not merely for the lifetime of a
    /// caller waiting on it: a photo may have scrolled away long before its download returns.
    func withPermit<T: Sendable>(
        _ operation: @escaping @Sendable () async throws -> T
    ) async throws -> T {
        try await acquire()
        do {
            try Task.checkCancellation()
            let value = try await operation()
            release()
            return value
        } catch {
            release()
            throw error
        }
    }

    #if DEBUG
        func queuedWaiterCount() -> Int {
            waiters.count
        }
    #endif

    private func cancelQueuedWaiter(id: UUID) {
        guard let index = waiters.firstIndex(where: { $0.id == id }) else { return }
        let waiter = waiters.remove(at: index)
        waiter.continuation.resume(throwing: CancellationError())
    }
}
