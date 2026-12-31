import Foundation
import MarmotKit
import Observation

/// Account-scoped projection of MDK's durable avatar cache. Only MDK records approvals.
@MainActor
@Observable
final class AvatarAssetStore {
    private(set) var assetsByTarget: [String: AvatarAssetFfi] = [:]
    private(set) var bytesByReference: [String: AvatarBytesFfi] = [:]
    private(set) var error: String?

    /// Presentation only. Encrypted group pictures in pending invitations need a
    /// session reveal even if MDK already has bytes. Remote owner approval stays in MDK.
    var revealedInvitationImages: Set<String> = []

    @ObservationIgnored private let accountRef: String
    /// Identity sidecars and DM rows are the only sources of opaque profile targets.
    @ObservationIgnored var profileAsset: @MainActor (String) -> AvatarAssetFfi? = { _ in nil }
    @ObservationIgnored var chatBytes: @MainActor (String) -> AvatarBytesFfi? = { _ in nil }
    @ObservationIgnored private var explicitLoads: [String: Task<Void, Never>] = [:]
    /// A request can cover several targets. A subscription or click supersedes only
    /// its own target, so cancelling the whole batch would lose unrelated results.
    @ObservationIgnored private var pendingRequests: [String: UUID] = [:]
    @ObservationIgnored private var retired = false
    @ObservationIgnored private let runtime: any MarmotRuntime
    /// Bumped each time `clear()` completes a cache wipe. `load(assets:)` and `request(targets:)`
    /// run in caller-owned tasks that `clear()` cannot cancel, so checking this epoch across every
    /// suspension prevents pre-wipe work from repopulating `assetsByTarget`/`bytesByReference` or
    /// issuing follow-up acquisition requests after a wipe.
    @ObservationIgnored private var clearEpoch: UInt64 = 0

    init(accountRef: String, runtime: any MarmotRuntime) {
        self.accountRef = accountRef
        self.runtime = runtime
    }

    /// Registers visible demand for `targets` and reads whichever of them the core already holds.
    /// Acquisition itself completes later, through a projection update that calls `load` again.
    func request(targets: [String]) async {
        guard !targets.isEmpty else { return }
        await request(targets: targets, epoch: clearEpoch)
    }

    /// Chat rows normally have background demand. A visible idle target (including one in
    /// a pending DM) still needs a normal request so MDK can evaluate its current policy.
    func show(_ projected: AvatarAssetFfi, allowRequest: Bool, hasImage: Bool) async {
        let asset = current(projected)
        guard !retired, !Task.isCancelled, !hasImage, payload(for: asset) == nil,
            explicitLoads[asset.target] == nil, pendingRequests[asset.target] == nil
        else { return }
        if AvatarAssetReads.isReadable(asset.availability) {
            await load(assets: [asset], holding: allowRequest ? [] : [asset.target])
        } else if allowRequest, asset.availability == .missing,
            asset.acquisition == nil || asset.acquisition == .idle
        {
            if assetsByTarget[asset.target] == nil { mergeAssets([asset]) }
            await request(targets: [asset.target])
        }
    }

    /// Only the load button calls this. Keep the task alive when its view disappears, but
    /// cancel it on account exit or cache wipe. Never expand one click into a roster request.
    func loadExplicitly(_ asset: AvatarAssetFfi, locallyHeld: Bool) {
        let target = asset.target
        guard !retired, explicitLoads[target] == nil, current(asset).needsClick(locallyHeld: locallyHeld) else {
            return
        }
        let epoch = clearEpoch
        if assetsByTarget[target] == nil { mergeAssets([asset]) }
        explicitLoads[target] = Task { [weak self] in
            guard let self, !Task.isCancelled else { return }
            await request(targets: [target], epoch: epoch, explicit: true)
            guard !Task.isCancelled else { return }
            explicitLoads[target] = nil
        }
    }

    func retire() {
        retired = true
        clearEpoch &+= 1
        cancelExplicitLoads()
    }

    private func cancelExplicitLoads() {
        for load in explicitLoads.values { load.cancel() }
        explicitLoads.removeAll()
    }

    /// Requests can return new metadata before the subscription catches up. A newer
    /// readable projection or a block always takes precedence over a pending request.
    func current(_ projected: AvatarAssetFfi) -> AvatarAssetFfi {
        guard projected.availability == .missing, projected.acquisition != .heldForBlockedAccount,
            projected.acquisition != .blocked,
            let latest = assetsByTarget[projected.target]
        else { return projected }
        return latest
    }

    /// The list already reads its own bytes. Forward metadata for targets a view has
    /// requested so an open sheet also follows transitions back to held or on to ready.
    func updateChatAvatars(_ rows: [PresentedChatRowFfi]) {
        guard !retired, !assetsByTarget.isEmpty || !pendingRequests.isEmpty else { return }
        let tracked = rows.compactMap(\.avatarAsset).filter {
            assetsByTarget[$0.target] != nil || pendingRequests[$0.target] != nil
        }
        mergeAssets(tracked)
    }

    func payload(for current: AvatarAssetFfi) -> DownloadedMediaPayload? {
        guard AvatarAssetReads.isReadable(current.availability),
            let reference = current.reference
        else { return nil }
        let bytes = [bytesByReference[reference], chatBytes(reference)].compactMap { $0 }
            .max { $0.contentRevision < $1.contentRevision }
        guard let bytes, bytes.contentRevision >= current.contentRevision else { return nil }
        return AvatarAssetReads.drawablePayload(bytes)
    }

    private func request(targets: [String], epoch: UInt64, explicit: Bool = false) async {
        guard !retired, !targets.isEmpty, !Task.isCancelled, epoch == clearEpoch else { return }
        do {
            for batch in AvatarAssetReads.batches(Array(Set(targets)).sorted()) {
                let targets = batch.filter { explicit || (pendingRequests[$0] == nil && explicitLoads[$0] == nil) }
                guard !targets.isEmpty else { continue }
                // A later click or a subscription update supersedes an outstanding reply.
                let id = UUID()
                for target in targets { pendingRequests[target] = id }
                defer {
                    for target in targets where pendingRequests[target] == id { pendingRequests[target] = nil }
                }
                let response: [AvatarAssetFfi]
                if explicit {
                    response = try await runtime.requestExplicitAvatarAssets(accountRef: accountRef, targets: targets)
                } else {
                    response = try await runtime.requestAvatarAssets(accountRef: accountRef, targets: targets)
                }
                try Task.checkCancellation()
                guard clearEpoch == epoch else { return }
                let assets = response.filter { pendingRequests[$0.target] == id }
                mergeAssets(assets)
                try await readMissingBytes(for: assets, epoch: epoch)
                guard !Task.isCancelled, clearEpoch == epoch else { return }
            }
            guard !Task.isCancelled, clearEpoch == epoch else { return }
            error = nil
        } catch is CancellationError {
            return
        } catch {
            guard !Task.isCancelled, clearEpoch == epoch else { return }
            self.error = UserFacingError.message(for: error)
        }
    }

    /// Install a live snapshot, including transitions from queued back to held after a
    /// failed attempt. Only idle, unheld targets get normal background demand.
    func load(assets: [AvatarAssetFfi], holding heldTargets: Set<String> = []) async {
        guard !retired, !assets.isEmpty, !Task.isCancelled else { return }
        let epoch = clearEpoch
        mergeAssets(assets)
        let unrequested = assets.filter { asset in
            !heldTargets.contains(asset.target)
                && (asset.availability == .missing || asset.availability == .stale)
                && (asset.acquisition == nil || asset.acquisition == .idle)
        }
        do {
            try await readMissingBytes(for: assets, epoch: epoch)
            guard !Task.isCancelled, clearEpoch == epoch else { return }
            error = nil
        } catch is CancellationError {
            return
        } catch {
            guard !Task.isCancelled, clearEpoch == epoch else { return }
            self.error = UserFacingError.message(for: error)
        }
        guard !Task.isCancelled, clearEpoch == epoch else { return }
        if !unrequested.isEmpty {
            await request(targets: unrequested.map(\.target), epoch: epoch)
        }
    }

    /// Installs a surface's avatars, requesting the missing ones `demand` does not hold.
    func load(_ demand: AvatarDemand) async {
        await load(assets: demand.assets, holding: demand.heldTargets)
    }

    private func mergeAssets(_ assets: [AvatarAssetFfi]) {
        for asset in assets {
            if let existing = assetsByTarget[asset.target],
                existing.reference == asset.reference,
                existing.contentRevision > asset.contentRevision
            {
                continue
            }
            if assetsByTarget[asset.target] != asset {
                pendingRequests[asset.target] = nil
                assetsByTarget[asset.target] = asset
            }
        }
    }

    private func readMissingBytes(for assets: [AvatarAssetFfi], epoch: UInt64) async throws {
        let references = AvatarAssetReads.readableReferences(
            assets.filter { asset in
                guard let reference = asset.reference else { return false }
                guard let cached = bytesByReference[reference] else { return true }
                return cached.contentRevision < asset.contentRevision
            }
        )
        guard !references.isEmpty else { return }
        let payloads = try await AvatarAssetReads.read(
            runtime: runtime, accountRef: accountRef, references: references
        )
        guard !Task.isCancelled, clearEpoch == epoch else { return }
        bytesByReference.merge(payloads) { existing, candidate in
            candidate.contentRevision > existing.contentRevision ? candidate : existing
        }
    }

    /// Clears the account's MDK avatar cache and drops this store's in-memory state. Rethrows
    /// runtime failures without bumping `clearEpoch` or clearing cached entries so callers (such
    /// as Settings) can surface the error while preserving existing avatars.
    func clearCache() async throws {
        try await runtime.clearAvatarCache(accountRef: accountRef)
        cancelExplicitLoads()
        clearEpoch &+= 1
        revealedInvitationImages.removeAll()
        pendingRequests.removeAll()
        assetsByTarget.removeAll()
        bytesByReference.removeAll()
        error = nil
    }

    func clear() async {
        do {
            try await clearCache()
        } catch is CancellationError {
            return
        } catch {
            guard !Task.isCancelled else { return }
            self.error = UserFacingError.message(for: error)
        }
    }
}

nonisolated extension AvatarAssetFfi {
    /// An idle image may also be held by the host (Lockdown Mode or an invitation).
    func needsClick(locallyHeld: Bool) -> Bool {
        guard availability == .missing else { return false }
        return acquisition == .heldForPolicy || (locallyHeld && (acquisition == nil || acquisition == .idle))
    }
}
