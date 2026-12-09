import Foundation
import MarmotKit
import Observation

enum AttachmentFeatureError: Error, Equatable {
    case unavailable(String)
    case invalidPage
    case assetBecameUnavailable
    case truncatedAsset
}

nonisolated struct RetainedAttachmentItem: Identifiable, Hashable, Sendable {
    let id: String
    let messageIdHex: String
    let sourceMessageIdHex: String
    /// The account that sent the owning message, as hex.
    let sender: String
    /// When the owning message landed in the timeline, in seconds; zero when the core has none.
    let timelineAt: UInt64
    let category: AttachmentCategoryFfi
    let attachmentIndex: UInt32
    let reference: MediaAttachmentReferenceFfi?
    let rejection: MediaAttachmentRejectionFfi?

    init(entry: AttachmentEntryFfi) {
        messageIdHex = entry.messageIdHex
        sourceMessageIdHex = entry.sourceMessageIdHex
        sender = entry.sender
        timelineAt = entry.timelineAt
        category = entry.category
        switch entry.attachment {
        case .accepted(let attachmentIndex, let reference):
            self.attachmentIndex = attachmentIndex
            self.reference = reference
            rejection = nil
        case .rejected(let attachmentIndex, let rejection):
            self.attachmentIndex = attachmentIndex
            reference = nil
            self.rejection = rejection
        }
        id = "\(entry.messageIdHex)|\(entry.sourceMessageIdHex)|\(attachmentIndex)"
    }

    var target: AttachmentLocalTargetFfi? {
        guard reference != nil else { return nil }
        return AttachmentLocalTargetFfi(
            messageIdHex: messageIdHex,
            sourceMessageIdHex: sourceMessageIdHex,
            attachmentIndex: attachmentIndex
        )
    }

    var isVisualMedia: Bool {
        category == .image || category == .video
    }
}

/// Conversation-scoped retained-attachment state. History pages and transfer snapshots are
/// consumed as MarmotKit projections; the host never invents transfer state from cache files.
@MainActor
@Observable
final class AttachmentViewModel {
    let groupIdHex: String
    private(set) var entries: [AttachmentEntryFfi] = []
    private(set) var transfers = AttachmentTransferSnapshotFfi(items: [])
    private(set) var localAssetsByTarget: [AttachmentLocalTargetFfi: AttachmentLocalAssetFfi] = [:]
    private(set) var transfersByTarget: [AttachmentLocalTargetFfi: AttachmentTransferStatusFfi] = [:]
    private(set) var hasMore = false
    private(set) var isLoading = false
    private(set) var error: AttachmentFeatureError?

    var items: [RetainedAttachmentItem] {
        entries.map(RetainedAttachmentItem.init)
    }

    @ObservationIgnored private let accountRef: String
    @ObservationIgnored private let runtime: any MarmotRuntime
    @ObservationIgnored private var cursor: AttachmentHistoryCursor?
    @ObservationIgnored private var version: AttachmentHistoryVersion?
    @ObservationIgnored private var transferSubscription: AttachmentTransferSubscription?
    @ObservationIgnored private var transferTask: Task<Void, Never>?
    @ObservationIgnored private var transferObservationOwners: Set<UUID> = []
    @ObservationIgnored private var didRegisterTransferOwner = false
    @ObservationIgnored private var observedTransferTargets: [AttachmentLocalTargetFfi] = []

    init(accountRef: String, groupIdHex: String, runtime: any MarmotRuntime) {
        self.accountRef = accountRef
        self.groupIdHex = groupIdHex
        self.runtime = runtime
    }

    /// Reads the newest page again and puts it in place of everything loaded so far.
    ///
    /// What is on screen stays until the new page lands, so a refresh while the strip is up does
    /// not flash back to a spinner, and the cursor moves only with that page: a refresh that fails
    /// leaves the old cursor behind, so a later `loadMore()` cannot append the first page again.
    func refreshHistory(limit: UInt32 = 50) async {
        guard !isLoading else { return }
        await loadPage(limit: limit, restarting: true)
    }

    func loadMore(limit: UInt32 = 50) async {
        guard hasMore, !isLoading else { return }
        await loadPage(limit: limit, restarting: false)
    }

    func observeTransfers(for targets: [AttachmentLocalTargetFfi]) {
        let observedTargets = Array(targets.prefix(64))
        guard !observedTargets.isEmpty else {
            cancelTransferTask()
            transfers = AttachmentTransferSnapshotFfi(items: [])
            transfersByTarget = [:]
            return
        }
        if transferTask != nil, observedTransferTargets == observedTargets {
            return
        }
        cancelTransferTask()
        observedTransferTargets = observedTargets
        transferTask = Task { [weak self] in
            await self?.runTransferSubscription(targets: observedTargets)
        }
    }

    /// Registers a surface (such as the inspector strip or the shared-media library) that depends
    /// on live transfer snapshots. Closing one surface only stops observation once the last owner
    /// ends.
    @discardableResult
    func beginTransferObservation() -> UUID {
        didRegisterTransferOwner = true
        let token = UUID()
        transferObservationOwners.insert(token)
        if transferTask == nil, transferSubscription == nil {
            let targets = acceptedTargets
            if !targets.isEmpty {
                observeTransfers(for: targets)
            }
        }
        return token
    }

    func endTransferObservation(_ token: UUID) {
        guard transferObservationOwners.remove(token) != nil else { return }
        if transferObservationOwners.isEmpty {
            cancelTransferTask()
        }
    }

    func stopTransferObservation() {
        transferObservationOwners.removeAll()
        cancelTransferTask()
    }

    private var canObserveTransfers: Bool {
        !didRegisterTransferOwner || !transferObservationOwners.isEmpty
    }

    private func cancelTransferTask() {
        transferTask?.cancel()
        transferTask = nil
        observedTransferTargets = []
        if let transferSubscription {
            self.transferSubscription = nil
            runtime.cancelAttachmentTransfers(subscription: transferSubscription)
        }
    }

    /// Explicit user acquisition is intentionally independent of the automatic-download fence.
    /// A tap promotes live or not-yet-requested work without resetting its retry budget or
    /// backoff; only a source whose work has ended is rearmed with download-again, because the
    /// explicit request deliberately leaves that work alone and the tap would otherwise do nothing.
    @discardableResult
    func downloadExplicitly(_ target: AttachmentLocalTargetFfi) async throws -> String? {
        let reference = try await requestExplicitDownload(target)
        await refreshLocalAssets()
        return reference
    }

    private func requestExplicitDownload(_ target: AttachmentLocalTargetFfi) async throws -> String? {
        if await currentTransferState(of: target)?.needsRearmToDownload ?? true {
            return try await runtime.downloadAttachmentAgain(
                accountRef: accountRef, groupIdHex: groupIdHex, target: target)
        }
        return try await runtime.requestExplicitAttachment(
            accountRef: accountRef, groupIdHex: groupIdHex, target: target)
    }

    /// The viewer can outlive Chat Info. Follow only the item the person opened, for the
    /// lifetime of its page task. A successful request acknowledges demand before bytes exist.
    func assetForViewer(_ target: AttachmentLocalTargetFfi) async throws -> AttachmentLocalAssetFfi {
        let assets = try await localAssets(for: [target])
        try Task.checkCancellation()
        if let asset = assets.first, asset.reference != nil { return asset }
        guard try await requestExplicitDownload(target) != nil else {
            throw AttachmentFeatureError.assetBecameUnavailable
        }
        try Task.checkCancellation()
        let subscription = try await runtime.subscribeAttachmentTransfers(
            accountRef: accountRef, groupIdHex: groupIdHex, targets: [target])
        defer { runtime.cancelAttachmentTransfers(subscription: subscription) }
        while let snapshot = try await runtime.nextAttachmentTransferSnapshot(subscription: subscription) {
            try Task.checkCancellation()
            guard snapshot.items.count == 1, let state = snapshot.items.first?.state else {
                throw AttachmentFeatureError.invalidPage
            }
            if state == .ready {
                let assets = try await localAssets(for: [target])
                guard let asset = assets.first, asset.reference != nil else {
                    throw AttachmentFeatureError.assetBecameUnavailable
                }
                return asset
            }
            if state.needsRearmToDownload || state == .unavailable || state == .notRequested {
                throw AttachmentFeatureError.assetBecameUnavailable
            }
        }
        throw AttachmentFeatureError.assetBecameUnavailable
    }

    /// The target's state read from the core at tap time. The observed `transfersByTarget` cannot
    /// answer this: it covers only the first 64 loaded targets and is empty until the first
    /// snapshot arrives, and an absent row says nothing about terminal work. Falls back to the
    /// observed row when the read fails; `nil` (unknown) is treated as needing a rearm, the
    /// behavior every tap had before explicit requests existed.
    private func currentTransferState(of target: AttachmentLocalTargetFfi) async -> AttachmentTransferStateFfi? {
        if let snapshot = try? await runtime.attachmentTransferSnapshot(
            accountRef: accountRef, groupIdHex: groupIdHex, targets: [target]),
            snapshot.items.count == 1
        {
            return snapshot.items[0].state
        }
        return transfersByTarget[target]?.state
    }

    @discardableResult
    func requestAutomatically(_ target: AttachmentLocalTargetFfi) async throws -> AutomaticAttachmentRequestFfi {
        try await runtime.requestAutomaticAttachment(accountRef: accountRef, groupIdHex: groupIdHex, target: target)
    }

    @discardableResult
    func control(reference: String, _ control: AttachmentControlFfi) async throws -> Bool {
        let didApply = try await runtime.controlAttachment(
            accountRef: accountRef, reference: reference, control: control)
        if didApply, control == .remove {
            await refreshLocalAssets()
        }
        return didApply
    }

    /// MDK's leased plaintext copy of `target`, for a surface outside the app (Save As). Nil when
    /// MDK holds no copy. Cancel only through `control`; release the lease once the copy is used.
    func openHandoff(
        _ target: AttachmentLocalTargetFfi,
        control: MediaFileTransferControlFfi = MediaFileTransferControlFfi()
    ) async throws -> AttachmentHandoffLease? {
        try await AttachmentHandoffOpening.openLease(
            runtime: runtime,
            accountRef: accountRef,
            groupIdHex: groupIdHex,
            target: target,
            control: control,
            releaser: RuntimeHandoffReleaser(runtime: runtime),
            hostHasBytes: false,
            acquire: { _ = try await self.downloadExplicitly(target) }
        )
    }

    func localAssets(for targets: [AttachmentLocalTargetFfi]) async throws -> [AttachmentLocalAssetFfi] {
        try await runtime.attachmentLocalAssets(accountRef: accountRef, groupIdHex: groupIdHex, targets: targets)
    }

    func refreshLocalAssets() async {
        let targets = await reloadLocalAssetsOnly()
        guard let targets, !Task.isCancelled else { return }
        if targets.isEmpty {
            observeTransfers(for: [])
        } else if canObserveTransfers {
            observeTransfers(for: targets)
        }
    }

    @discardableResult
    private func reloadLocalAssetsOnly() async -> [AttachmentLocalTargetFfi]? {
        let targets = acceptedTargets
        guard !targets.isEmpty else {
            localAssetsByTarget = [:]
            return []
        }
        do {
            var replacements: [AttachmentLocalTargetFfi: AttachmentLocalAssetFfi] = [:]
            for start in stride(from: 0, to: targets.count, by: 64) {
                let end = min(start + 64, targets.count)
                let chunk = Array(targets[start..<end])
                let assets = try await localAssets(for: chunk)
                guard assets.count == chunk.count else { throw AttachmentFeatureError.invalidPage }
                for (target, asset) in zip(chunk, assets) {
                    replacements[target] = asset
                }
            }
            try Task.checkCancellation()
            localAssetsByTarget = replacements
            error = nil
            return targets
        } catch is CancellationError {
            return nil
        } catch let featureError as AttachmentFeatureError {
            error = featureError
            return nil
        } catch {
            self.error = .unavailable(UserFacingError.message(for: error))
            return nil
        }
    }

    /// Reads one retained plaintext asset without allowing an unbounded FFI allocation.
    /// If the locator becomes unavailable mid-read, all partially assembled bytes are discarded.
    func readRetainedAsset(reference: String, byteCount: UInt64) async throws -> Data {
        let chunkSize: UInt32 = 1_048_576
        var result = Data()
        if byteCount <= UInt64(Int.max) {
            result.reserveCapacity(Int(byteCount))
        }
        var offset: UInt64 = 0
        repeat {
            try Task.checkCancellation()
            let remaining = byteCount - offset
            let requested = UInt32(min(UInt64(chunkSize), max(remaining, 1)))
            let chunk = try await runtime.readAttachmentAsset(
                accountRef: accountRef, reference: reference, offset: offset, limit: requested
            )
            guard chunk.available else { throw AttachmentFeatureError.assetBecameUnavailable }
            if chunk.bytes.isEmpty {
                guard offset == byteCount else { throw AttachmentFeatureError.truncatedAsset }
                break
            }
            guard UInt64(chunk.bytes.count) <= remaining else { throw AttachmentFeatureError.truncatedAsset }
            result.append(chunk.bytes)
            offset += UInt64(chunk.bytes.count)
        } while offset < byteCount
        guard offset == byteCount else { throw AttachmentFeatureError.truncatedAsset }
        return result
    }

    /// Bounds how many custom-emoji-only pages one load skips past before handing control back,
    /// so a conversation full of inline emoji cannot turn a single load into an unbounded walk.
    private static let maxSkippedEmojiOnlyPages = 8

    private func loadPage(limit: UInt32, restarting: Bool) async {
        guard !isLoading else { return }
        isLoading = true
        defer { isLoading = false }
        do {
            var restarting = restarting
            var skippedPages = 0
            var read = try await readPage(limit: limit, restarting: restarting)
            // Custom-emoji artwork (MarmotKit 0.13 `AttachmentRoleFfi.inlineEmoji`) is not shared
            // media; a page holding only emoji would otherwise look like the end of the gallery.
            while case .page(let page) = read,
                page.hasMore,
                !page.entries.contains(where: { $0.role != .inlineEmoji }),
                skippedPages < Self.maxSkippedEmojiOnlyPages
            {
                if restarting { entries = [] }
                restarting = false
                version = page.version
                cursor = page.nextCursor
                skippedPages += 1
                read = try await readPage(limit: limit, restarting: false)
            }
            switch read {
            case .page(let page):
                let shared = page.entries.filter { $0.role != .inlineEmoji }
                if restarting {
                    entries = shared
                } else {
                    entries.append(contentsOf: shared)
                }
                version = page.version
                cursor = page.nextCursor
                hasMore = page.hasMore
                error = nil
                await refreshLocalAssets()
            case .restartRequired, .cursorMismatch:
                if restarting {
                    error = .invalidPage
                } else {
                    cursor = nil
                    version = nil
                    entries = []
                    hasMore = false
                    isLoading = false
                    await loadPage(limit: limit, restarting: true)
                    return
                }
            case .invalidLimit:
                error = .invalidPage
            }
        } catch is CancellationError {
            return
        } catch {
            self.error = .unavailable(UserFacingError.message(for: error))
        }
    }

    private func readPage(limit: UInt32, restarting: Bool) async throws -> AttachmentPageReadFfi {
        try await runtime.attachmentHistoryPage(
            accountRef: accountRef,
            groupIdHex: groupIdHex,
            limit: limit,
            cursor: restarting ? nil : cursor
        )
    }

    private func runTransferSubscription(targets: [AttachmentLocalTargetFfi]) async {
        do {
            let subscription = try await runtime.subscribeAttachmentTransfers(
                accountRef: accountRef, groupIdHex: groupIdHex, targets: targets
            )
            try Task.checkCancellation()
            transferSubscription = subscription
            while let replacement = try await runtime.nextAttachmentTransferSnapshot(subscription: subscription) {
                try Task.checkCancellation()
                guard replacement.items.count == targets.count else {
                    error = .invalidPage
                    continue
                }
                transfers = replacement
                var indexed: [AttachmentLocalTargetFfi: AttachmentTransferStatusFfi] = [:]
                for (target, status) in zip(targets, replacement.items) {
                    indexed[target] = status
                }
                transfersByTarget = indexed
                await reloadLocalAssetsOnly()
            }
        } catch is CancellationError {
            return
        } catch {
            self.error = .unavailable(UserFacingError.message(for: error))
        }
    }

    private var acceptedTargets: [AttachmentLocalTargetFfi] {
        entries.compactMap { entry in
            guard case .accepted(let attachmentIndex, _) = entry.attachment else { return nil }
            return AttachmentLocalTargetFfi(
                messageIdHex: entry.messageIdHex,
                sourceMessageIdHex: entry.sourceMessageIdHex,
                attachmentIndex: attachmentIndex
            )
        }
    }
}

extension AttachmentTransferStateFfi {
    /// Work an explicit request will not restart. MDK's attachment-access contract leaves
    /// cancelled, removed (by hand or by the "Keep media" setting), failed and exhausted sources
    /// to a deliberate download-again, and a source whose bytes are gone or were blocked by
    /// policy gets no reacquisition without one.
    /// `storageBlocked` is still live work parked for free space with its checkpoints kept: the
    /// explicit request readmits it, and a download-again would throw that progress away.
    var needsRearmToDownload: Bool {
        switch self {
        case .failed, .cancelled, .removed, .cleanedBySetting, .retryExhausted, .policyBlocked,
            .previouslyAcquiredUnavailable, .completedUnretained:
            true
        case .unavailable, .notRequested, .queued, .downloading, .verifyingCiphertext, .decrypting,
            .verifyingPlaintext, .ready, .retryScheduled, .paused, .storageBlocked:
            false
        }
    }
}
