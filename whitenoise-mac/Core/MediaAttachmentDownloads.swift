//
//  MediaAttachmentDownloads.swift
//  whitenoise-mac
//

import Foundation

/// Downloads attachments a few at a time, and each file once however many callers want it.
///
/// A file waits in line only while somebody wants it, so photos that scrolled away don't hold up the
/// ones on screen. Once started it runs to the end, whoever still waits: MDK goes on with the transfer
/// either way, and the file is there when it is wanted again. MDK also decides when a download has
/// taken too long, so there is no time limit here.
@MainActor
final class MediaAttachmentDownloads {
    private struct Download {
        let id: UUID
        let task: Task<MessageMediaDownload, Error>
        var callerCount = 0
        var hasStarted = false
    }

    private let limiter: MediaAttachmentDownloadLimiter
    private var downloads: [MessageMediaDiskCacheKey: Download] = [:]

    init(limiter: MediaAttachmentDownloadLimiter = .shared) {
        self.limiter = limiter
    }

    /// Whether the file is waiting in line, downloading, or being stored.
    func contains(_ key: MessageMediaDiskCacheKey) -> Bool {
        downloads[key] != nil
    }

    /// The file for `key`, from the download already under way or else from `fetch`, whose result
    /// goes to `store` as well.
    ///
    /// Cancelling the calling task gives up a file that still waits in line. One that has started is
    /// returned all the same.
    func file(
        for key: MessageMediaDiskCacheKey,
        fetch: @escaping @Sendable () async throws -> MessageMediaDownload,
        store: @escaping (MessageMediaDownload) async -> Void
    ) async throws -> MessageMediaDownload {
        try Task.checkCancellation()
        let download = downloads[key] ?? enqueue(key, fetch: fetch, store: store)
        downloads[key]?.callerCount += 1
        return try await withTaskCancellationHandler {
            try await download.task.value
        } onCancel: {
            Task { @MainActor in self.callerLeft(key, id: download.id) }
        }
    }

    /// Cancels every download, or those `isDropped` picks, and returns their keys. Their files are
    /// not stored.
    @discardableResult
    func cancel(
        where isDropped: (MessageMediaDiskCacheKey) -> Bool = { _ in true }
    ) -> [MessageMediaDiskCacheKey] {
        let dropped = downloads.filter { isDropped($0.key) }
        for (key, download) in dropped {
            downloads[key] = nil
            download.task.cancel()
        }
        return Array(dropped.keys)
    }

    private func enqueue(
        _ key: MessageMediaDiskCacheKey,
        fetch: @escaping @Sendable () async throws -> MessageMediaDownload,
        store: @escaping (MessageMediaDownload) async -> Void
    ) -> Download {
        let id = UUID()
        let task = Task(priority: .userInitiated) { [limiter] in
            do {
                return try await limiter.withPermit {
                    try await self.start(key, id: id)
                    return try await fetch()
                }
            } catch {
                // Before any caller hears of it, so that one who tries again starts a new download.
                remove(key, id: id)
                throw error
            }
        }
        let download = Download(id: id, task: task)
        downloads[key] = download
        // Kept until it is stored, so a caller that comes meanwhile does not download it again.
        Task {
            guard let file = try? await task.value, downloads[key]?.id == id else { return }
            await store(file)
            remove(key, id: id)
        }
        return download
    }

    private func remove(_ key: MessageMediaDiskCacheKey, id: UUID) {
        if downloads[key]?.id == id { downloads[key] = nil }
    }

    /// The download's turn has come. Throws when nobody wants the file any more.
    private func start(_ key: MessageMediaDiskCacheKey, id: UUID) throws {
        guard downloads[key]?.id == id else { throw CancellationError() }
        downloads[key]?.hasStarted = true
    }

    private func callerLeft(_ key: MessageMediaDiskCacheKey, id: UUID) {
        guard var download = downloads[key], download.id == id else { return }
        download.callerCount -= 1
        guard download.callerCount == 0, !download.hasStarted else {
            downloads[key] = download
            return
        }
        downloads[key] = nil
        download.task.cancel()
    }
}
