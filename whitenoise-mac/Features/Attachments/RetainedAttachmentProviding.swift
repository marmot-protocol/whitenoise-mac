//
//  RetainedAttachmentProviding.swift
//  whitenoise-mac
//
//  Shared retained-attachment interface and stateless FFI operations consumed by both
//  conversation-scoped (`AttachmentViewModel`) and account-wide (`AccountAttachmentLibraryViewModel`)
//  media libraries and the full-pane viewer (`SharedMediaViewerOverlay`).
//

import Foundation
import MarmotKit

/// Common observable contract implemented by both per-chat (`AttachmentViewModel`) and account-wide
/// (`AccountAttachmentLibraryViewModel`) retained-attachment stores.
@MainActor
protocol RetainedAttachmentProviding: AnyObject {
    var isLoading: Bool { get }
    var hasMore: Bool { get }
    var error: AttachmentFeatureError? { get }
    var items: [RetainedAttachmentItem] { get }

    func localAsset(for item: RetainedAttachmentItem) -> AttachmentLocalAssetFfi?
    func transferStatus(for item: RetainedAttachmentItem) -> AttachmentTransferStatusFfi?
    func assetForViewer(for item: RetainedAttachmentItem) async throws -> AttachmentLocalAssetFfi
    @discardableResult
    func requestAutomatically(for item: RetainedAttachmentItem) async throws -> AutomaticAttachmentRequestFfi
    @discardableResult
    func downloadExplicitly(for item: RetainedAttachmentItem) async throws -> String?
    @discardableResult
    func control(for item: RetainedAttachmentItem, reference: String, _ control: AttachmentControlFfi) async throws
        -> Bool
    func openHandoff(
        for item: RetainedAttachmentItem,
        control: MediaFileTransferControlFfi
    ) async throws -> AttachmentHandoffLease?
    func readRetainedAsset(reference: String, byteCount: UInt64) async throws -> Data
    func refreshHistory(limit: UInt32) async
    func loadMore(limit: UInt32) async
    @discardableResult
    func beginTransferObservation() -> UUID
    func endTransferObservation(_ token: UUID)
    func refreshLocalAssets() async
}

extension RetainedAttachmentProviding {
    func refreshHistory() async {
        await refreshHistory(limit: 50)
    }

    func loadMore() async {
        await loadMore(limit: 50)
    }

    func openHandoff(for item: RetainedAttachmentItem) async throws -> AttachmentHandoffLease? {
        try await openHandoff(for: item, control: MediaFileTransferControlFfi())
    }
}

/// Stateless FFI helpers shared between single-chat and account-wide attachment view models so
/// viewer acquisition, explicit rearming, and bounded 1 MiB chunked reads never drift apart.
@MainActor
enum RetainedAttachmentOperations {
    private static let readChunkSize: UInt32 = 1_048_576

    static func currentTransferState(
        runtime: any MarmotRuntime,
        accountRef: String,
        groupIdHex: String,
        target: AttachmentLocalTargetFfi,
        cachedState: AttachmentTransferStateFfi?
    ) async -> AttachmentTransferStateFfi? {
        if let snapshot = try? await runtime.attachmentTransferSnapshot(
            accountRef: accountRef, groupIdHex: groupIdHex, targets: [target]),
            snapshot.items.count == 1
        {
            return snapshot.items[0].state
        }
        return cachedState
    }

    static func requestExplicitDownload(
        runtime: any MarmotRuntime,
        accountRef: String,
        groupIdHex: String,
        target: AttachmentLocalTargetFfi,
        cachedState: AttachmentTransferStateFfi?
    ) async throws -> String? {
        let state = await currentTransferState(
            runtime: runtime,
            accountRef: accountRef,
            groupIdHex: groupIdHex,
            target: target,
            cachedState: cachedState
        )
        if state?.needsRearmToDownload ?? true {
            return try await runtime.downloadAttachmentAgain(
                accountRef: accountRef, groupIdHex: groupIdHex, target: target)
        }
        return try await runtime.requestExplicitAttachment(
            accountRef: accountRef, groupIdHex: groupIdHex, target: target)
    }

    static func assetForViewer(
        runtime: any MarmotRuntime,
        accountRef: String,
        groupIdHex: String,
        target: AttachmentLocalTargetFfi,
        cachedState: AttachmentTransferStateFfi?
    ) async throws -> AttachmentLocalAssetFfi {
        let assets = try await runtime.attachmentLocalAssets(
            accountRef: accountRef, groupIdHex: groupIdHex, targets: [target])
        try Task.checkCancellation()
        if let asset = assets.first, asset.reference != nil { return asset }
        guard
            try await requestExplicitDownload(
                runtime: runtime,
                accountRef: accountRef,
                groupIdHex: groupIdHex,
                target: target,
                cachedState: cachedState
            ) != nil
        else {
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
                let assets = try await runtime.attachmentLocalAssets(
                    accountRef: accountRef, groupIdHex: groupIdHex, targets: [target])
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

    static func readRetainedAsset(
        runtime: any MarmotRuntime,
        accountRef: String,
        reference: String,
        byteCount: UInt64
    ) async throws -> Data {
        var result = Data()
        if byteCount <= UInt64(Int.max) {
            result.reserveCapacity(Int(byteCount))
        }
        var offset: UInt64 = 0
        repeat {
            try Task.checkCancellation()
            let remaining = byteCount - offset
            let requested = UInt32(min(UInt64(readChunkSize), max(remaining, 1)))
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
}
