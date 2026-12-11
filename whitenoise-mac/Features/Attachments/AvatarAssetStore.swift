import Foundation
import MarmotKit
import Observation

/// Account-scoped durable avatar bytes. When a target has no ready retained asset or the bounded
/// read is deferred, a view falls back to the profile URL — fetched through MDK's
/// `downloadProfileImage` (`ProfileImageLoader`), never by the app itself — and then to initials.
@MainActor
@Observable
final class AvatarAssetStore {
    private(set) var assetsByTarget: [String: AvatarAssetFfi] = [:]
    private(set) var bytesByReference: [String: AvatarBytesFfi] = [:]
    private(set) var error: String?

    @ObservationIgnored private let accountRef: String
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

    private func request(targets: [String], epoch: UInt64) async {
        guard !targets.isEmpty, !Task.isCancelled else { return }
        do {
            var assets: [AvatarAssetFfi] = []
            for batch in AvatarAssetReads.batches(Array(Set(targets)).sorted()) {
                assets += try await runtime.requestAvatarAssets(accountRef: accountRef, targets: batch)
                try Task.checkCancellation()
                guard clearEpoch == epoch else { return }
            }
            mergeAssets(assets)
            try await readMissingBytes(for: assets, epoch: epoch)
            guard !Task.isCancelled, clearEpoch == epoch else { return }
            error = nil
        } catch is CancellationError {
            return
        } catch {
            guard !Task.isCancelled, clearEpoch == epoch else { return }
            self.error = UserFacingError.message(for: error)
        }
    }

    /// Installs the assets a snapshot carries. Readable ones are read; the rest are requested,
    /// because the core only acquires an identity avatar something on screen has asked for — the
    /// chat list's own rows get background demand, message senders do not. Targets in
    /// `heldTargets` are read but never requested (`AvatarDemand`): asking MDK is what fetches them.
    func load(assets: [AvatarAssetFfi], holding heldTargets: Set<String> = []) async {
        guard !assets.isEmpty, !Task.isCancelled else { return }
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
            assetsByTarget[asset.target] = asset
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
        clearEpoch &+= 1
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
