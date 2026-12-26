import AppKit
import Foundation
import MarmotKit
import Observation

/// The account's sticker packs, as the picker, the pack browser and the timeline need them.
///
/// Owned by `AccountScope`, so an account switch discards every pack, image and in-flight read with
/// it instead of checking an account id after each await.
@MainActor
@Observable
final class StickerLibrary {
    private(set) var installed: [StickerPackFfi] = []
    private(set) var installedCoordinates: Set<String> = []
    private(set) var hasLoadedInstalled = false
    private(set) var isSyncing = false
    private(set) var isInstallingDefaults = false

    /// Decoded sticker images for this account.
    let assets: StickerAssetStore

    @ObservationIgnored private let accountRef: String
    /// Nil only for previews: nothing then reaches MDK.
    @ObservationIgnored private let runtime: (any MarmotRuntime)?
    @ObservationIgnored private var loadingInstalled: Task<Void, Never>?
    @ObservationIgnored private var syncing: Task<Void, Error>?
    @ObservationIgnored private var hasSynced = false
    @ObservationIgnored private var isStopped = false
    @ObservationIgnored private let defaultPackLedger: StickerDefaultPackLedger
    @ObservationIgnored private var installingDefaults: Task<Void, Never>?

    init(
        accountRef: String, runtime: (any MarmotRuntime)?,
        defaultPackLedger: StickerDefaultPackLedger = StickerDefaultPackLedger()
    ) {
        self.accountRef = accountRef
        self.runtime = runtime
        self.defaultPackLedger = defaultPackLedger
        self.assets = StickerAssetStore(accountRef: accountRef, runtime: runtime)
    }

    /// A library with fixed installed packs and no runtime, for previews.
    static func preview(installed: [StickerPackFfi] = []) -> StickerLibrary {
        let library = StickerLibrary(accountRef: "preview", runtime: nil)
        library.installed = installed
        library.installedCoordinates = Set(installed.map(\.coordinate))
        library.hasLoadedInstalled = true
        return library
    }

    func isInstalled(_ coordinate: String) -> Bool {
        installedCoordinates.contains(coordinate)
    }

    /// Reads the installed packs once.
    func loadInstalledIfNeeded() async {
        if hasLoadedInstalled { return }
        if let loadingInstalled { return await loadingInstalled.value }
        await reconcileInstalled()
    }

    func reloadInstalled() async {
        guard let packs = try? await readPacks(installedOnly: true, search: nil), !Task.isCancelled else { return }
        installed = packs
        installedCoordinates = Set(packs.map(\.coordinate))
        hasLoadedInstalled = true
    }

    /// Re-reads the installed list on a library-owned task that survives view-navigation
    /// cancellation and is cancelled only when `stop()` tears down the account scope.
    private func reconcileInstalled() async {
        guard !isStopped else { return }
        loadingInstalled?.cancel()
        let task = Task<Void, Never> { [weak self] in
            await self?.reloadInstalled()
        }
        loadingInstalled = task
        await task.value
        if loadingInstalled == task {
            loadingInstalled = nil
        }
    }

    /// Refreshes discovery and the installed list from relays, once per account: one that failed is
    /// tried again by the next request. The installed packs on screen stay usable meanwhile. A
    /// caller arriving while a sync runs waits for that one and gets its outcome.
    func sync() async throws {
        if let syncing { return try await syncing.value }
        guard !hasSynced, let runtime else { return }
        let task = Task { [accountRef] in
            _ = try await runtime.syncStickerPacks(accountRef: accountRef)
        }
        syncing = task
        isSyncing = true
        defer {
            if syncing == task {
                syncing = nil
                isSyncing = false
            }
        }
        try await task.value
        hasSynced = true
        await reloadInstalled()
    }

    /// Installs White Noise's default packs the account hasn't had yet. Waits for a successful
    /// `sync`, so packs already on the account's relay list count as installed. A pack that fails
    /// to install (offline, say) is tried again next time; one that installed is recorded and never
    /// reinstalled, so removing it sticks.
    func installDefaultPacksIfNeeded() async {
        guard hasSynced, let runtime else { return }
        if let installingDefaults { return await installingDefaults.value }
        await loadInstalledIfNeeded()
        guard hasLoadedInstalled, !Task.isCancelled else { return }
        let ledger = defaultPackLedger
        let alreadyInstalled = Set(StickerDefaultPacks.coordinates).intersection(installedCoordinates)
        ledger.record(alreadyInstalled, accountRef: accountRef)
        let pending = StickerDefaultPacks.toInstall(
            installed: installedCoordinates, offered: ledger.offered(accountRef: accountRef))
        guard !pending.isEmpty else { return }

        let task = Task { [accountRef] in
            for coordinate in pending {
                // `stop()` (an account switch) cancels the rest.
                guard !Task.isCancelled else { return }
                // Removed by the person while earlier installs ran.
                guard !ledger.offered(accountRef: accountRef).contains(coordinate) else { continue }
                let input = StickerDefaultPacks.installInput(for: coordinate)
                guard (try? await runtime.installStickerPack(accountRef: accountRef, input: input)) != nil else {
                    continue
                }
                ledger.record([coordinate], accountRef: accountRef)
            }
        }
        installingDefaults = task
        isInstallingDefaults = true
        await task.value
        if installingDefaults == task {
            installingDefaults = nil
            isInstallingDefaults = false
        }
        guard !task.isCancelled else { return }
        await reloadInstalled()
    }

    /// Stored packs not yet installed, optionally matching `search`.
    func discover(search: String?) async throws -> [StickerPackFfi] {
        let query = search?.trimmingCharacters(in: .whitespacesAndNewlines)
        let found = try await readPacks(installedOnly: false, search: query?.isEmpty == false ? query : nil)
        return StickerPackPresentation.discoverable(found, installed: installedCoordinates)
    }

    func lookUp(_ input: String) async throws -> StickerPackFfi {
        try await requireRuntime().fetchStickerPack(accountRef: accountRef, input: input)
    }

    func install(_ pack: StickerPackFfi) async throws {
        _ = try await requireRuntime().installStickerPack(accountRef: accountRef, input: pack.coordinate)
        await reconcileInstalled()
    }

    func uninstall(_ pack: StickerPackFfi) async throws {
        try await requireRuntime().uninstallStickerPack(accountRef: accountRef, input: pack.coordinate)
        // A default removed before it was recorded must not be installed again.
        if StickerDefaultPacks.coordinates.contains(pack.coordinate) {
            defaultPackLedger.record([pack.coordinate], accountRef: accountRef)
        }
        await reconcileInstalled()
    }

    /// Sends `sticker` to the group as its own kind-9 message.
    /// Sends a sticker, as a reply to `replyingTo` when one is open (MarmotKit 0.17.0).
    func send(_ sticker: StickerFfi, groupIdHex: String, replyingTo targetMessageId: String? = nil) async throws {
        _ = try await requireRuntime().sendTaggedSticker(
            accountRef: accountRef,
            groupIdHex: groupIdHex,
            stickerRef: StickerKey(sticker).ref,
            messageTags: MessageReplyTags.tags(replyingTo: targetMessageId)
        )
    }

    /// The pack's Sonar share link. MDK builds it locally with the relay hints it kept for the
    /// pack, so this contacts no server.
    func shareLink(for pack: StickerPackFfi) throws -> String {
        try requireRuntime().stickerPackShareLink(accountRef: accountRef, coordinate: pack.coordinate)
    }

    /// The pack author as an abbreviated `npub`, or the abbreviated hex when it has none.
    func authorLabel(_ pack: StickerPackFfi) -> String {
        DisplayText.short(runtime?.npub(accountIdHex: pack.authorPubkeyHex) ?? pack.authorPubkeyHex)
    }

    private func requireRuntime() throws -> any MarmotRuntime {
        guard let runtime else { throw CancellationError() }
        return runtime
    }

    func stop() {
        isStopped = true
        loadingInstalled?.cancel()
        loadingInstalled = nil
        syncing?.cancel()
        syncing = nil
        isSyncing = false
        installingDefaults?.cancel()
        installingDefaults = nil
        isInstallingDefaults = false
        assets.cancelAll()
    }

    /// `stickerPacks` is a synchronous storage read, so it runs off the main actor.
    private func readPacks(installedOnly: Bool, search: String?) async throws -> [StickerPackFfi] {
        let runtime = try requireRuntime()
        let accountRef = accountRef
        return try await FFIExecutor.run {
            try runtime.stickerPacks(accountRef: accountRef, installedOnly: installedOnly, search: search, limit: 100)
        }
    }
}

/// A decoded sticker image and what its pack says about it.
struct LoadedSticker {
    let image: NSImage
    let sticker: StickerFfi
}

/// One account's decoded stickers. MDK keeps no copy of a sticker image, so nothing else caches it.
typealias StickerAssetStore = OnDemandImageStore<StickerKey, LoadedSticker>

extension OnDemandImageStore where Key == StickerKey, Image == LoadedSticker {
    convenience init(accountRef: String, runtime: (any MarmotRuntime)?) {
        guard let runtime else {
            self.init(limit: 0, fetch: nil)
            return
        }
        self.init(limit: 96) { sticker in
            let asset = try await runtime.fetchStickerAsset(accountRef: accountRef, stickerRef: sticker.ref)
            try Task.checkCancellation()
            // Large enough for a timeline sticker at 2x.
            return await RemoteImageLoader.shared.image(
                for: DownloadedMediaPayload(id: "sticker-\(UUID().uuidString)", data: asset.bytes),
                maxPixelSize: 320
            ).map { LoadedSticker(image: $0.nsImage, sticker: asset.sticker) }
        }
    }
}
