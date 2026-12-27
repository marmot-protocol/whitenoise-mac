//
//  AccountAttachmentLibraryViewModel.swift
//  whitenoise-mac
//
//  Account-scoped retained-attachment history across all conversations (`accountAttachmentHistoryPage`
//  and `accountAttachmentHistoryVersion`). Owned by `AccountScope` so account switches, sign-out,
//  and profile deletion cancel loads and per-group transfer streams cleanly.
//

import Foundation
import MarmotKit
import Observation

nonisolated struct RetainedAttachmentTargetKey: Hashable, Sendable {
    let groupIdHex: String
    let target: AttachmentLocalTargetFfi
}

/// Account-wide retained-attachment state consuming MDK's `accountAttachmentHistoryPage` and
/// `accountAttachmentHistoryVersion` projections without adding state to frozen `WorkspaceState`.
@MainActor
@Observable
final class AccountAttachmentLibraryViewModel: RetainedAttachmentProviding {
    private(set) var entries: [AccountAttachmentEntryFfi] = []
    private(set) var query: AccountAttachmentQueryFfi
    private(set) var localAssetsByKey: [RetainedAttachmentTargetKey: AttachmentLocalAssetFfi] = [:]
    private(set) var transfersByKey: [RetainedAttachmentTargetKey: AttachmentTransferStatusFfi] = [:]
    private(set) var hasMore = false
    private(set) var isLoading = false
    private(set) var hasNewerAdditions = false
    private(set) var error: AttachmentFeatureError?

    var items: [RetainedAttachmentItem] {
        entries.map(RetainedAttachmentItem.init(accountEntry:))
    }

    @ObservationIgnored private let accountRef: String
    @ObservationIgnored private let runtime: any MarmotRuntime
    @ObservationIgnored private let historyPollInterval: Duration?
    @ObservationIgnored private let onOpenSourceMessage:
        (@MainActor (_ groupIdHex: String, _ messageIdHex: String) async -> Void)?
    @ObservationIgnored private var cursor: AccountAttachmentCursor?
    @ObservationIgnored private var version: AccountAttachmentVersion?
    @ObservationIgnored private var loadTask: Task<Void, Never>?
    @ObservationIgnored private var assetRefreshTask: Task<Void, Never>?
    @ObservationIgnored private var versionCheckTask: Task<Void, Never>?
    @ObservationIgnored private var isStopped = false
    @ObservationIgnored private var transferObservationOwners: Set<UUID> = []
    @ObservationIgnored private var didRegisterTransferOwner = false
    @ObservationIgnored private var observedTargetsByGroup: [String: [AttachmentLocalTargetFfi]] = [:]
    @ObservationIgnored private var transferSubscriptionsByGroup: [String: AttachmentTransferSubscription] = [:]
    @ObservationIgnored private var transferTasksByGroup: [String: Task<Void, Never>] = [:]
    /// Per-target monotonic read revision coordinating full multi-group refreshes
    /// (`assetRefreshTask`) with concurrent per-group transfer-subscription reloads
    /// (`transferTasksByGroup`). Fencing per target rather than per group lets a full refresh keep
    /// newly paged targets (beyond a group's 64-target transfer subscription cap) while still
    /// skipping any target superseded by a newer per-chat transfer reload.
    @ObservationIgnored private var localAssetRevisionByKey: [RetainedAttachmentTargetKey: UInt64] = [:]

    /// Bounds empty/emoji-only filtered pages walked in a single UI request.
    private static let maxSkippedFilteredPages = 8
    /// Maximum targets observed per `subscribeAttachmentTransfers` subscription.
    private static let maxObservedTargetsPerGroup = 64

    init(
        accountRef: String,
        runtime: any MarmotRuntime,
        query: AccountAttachmentQueryFfi = AccountAttachmentQueryFfi(
            groups: [],
            senders: [],
            minTimelineAt: nil,
            maxTimelineAt: nil
        ),
        historyPollInterval: Duration? = .seconds(2),
        onOpenSourceMessage: (@MainActor (_ groupIdHex: String, _ messageIdHex: String) async -> Void)? = nil
    ) {
        self.accountRef = accountRef
        self.runtime = runtime
        self.query = query
        self.historyPollInterval = historyPollInterval
        self.onOpenSourceMessage = onOpenSourceMessage
    }

    func stop() {
        isStopped = true
        versionCheckTask?.cancel()
        versionCheckTask = nil
        assetRefreshTask?.cancel()
        assetRefreshTask = nil
        loadTask?.cancel()
        loadTask = nil
        isLoading = false
        transferObservationOwners.removeAll()
        cancelAllTransferTasks()
    }

    func updateQuery(_ newQuery: AccountAttachmentQueryFfi, limit: UInt32 = 50) async {
        guard !isStopped, query != newQuery else { return }
        query = newQuery
        await refreshHistory(limit: limit)
    }

    func refreshHistory(limit: UInt32 = 50) async {
        await performRefresh(limit: limit, cancellingVersionCheck: true)
    }

    private func performRefresh(limit: UInt32, cancellingVersionCheck: Bool) async {
        guard !isStopped else { return }
        if cancellingVersionCheck {
            versionCheckTask?.cancel()
            versionCheckTask = nil
        }
        assetRefreshTask?.cancel()
        assetRefreshTask = nil
        loadTask?.cancel()
        resetHistoryState()
        isLoading = true

        let task = Task { [weak self] in
            _ = await self?.runLoadPage(limit: limit, restarting: true)
        }
        loadTask = task
        await withTaskCancellationHandler {
            await task.value
        } onCancel: {
            task.cancel()
        }
        if loadTask == task {
            loadTask = nil
            if !isStopped {
                isLoading = false
            }
        }
    }

    private func resetHistoryState() {
        cursor = nil
        version = nil
        entries = []
        hasMore = false
        hasNewerAdditions = false
        localAssetsByKey = [:]
        transfersByKey = [:]
        cancelAllTransferTasks()
    }

    func loadMore(limit: UInt32 = 50) async {
        guard !isStopped, hasMore, !isLoading else { return }
        // Reserve loading synchronously before spawning the child task so two back-to-back
        // Load More calls cannot both pass `!isLoading` and read the same continuation cursor.
        isLoading = true
        let task = Task { [weak self] in
            _ = await self?.runLoadPage(limit: limit, restarting: false)
        }
        loadTask = task
        await withTaskCancellationHandler {
            await task.value
        } onCancel: {
            task.cancel()
        }
        if loadTask == task {
            loadTask = nil
            if !isStopped {
                isLoading = false
            }
        }
    }

    /// Compares MDK's cheap history version token against the loaded page's version.
    /// `.restartRequired` discards the stale cursor and reloads from page 1; `.additions` marks
    /// `hasNewerAdditions` (and optionally refreshes) without discarding older-page cursors unless
    /// requested.
    func refreshIfVersionChanged(refreshOnAdditions: Bool = false, limit: UInt32 = 50) async {
        guard !isStopped else { return }
        if version == nil, loadTask != nil || error != nil { return }
        versionCheckTask?.cancel()
        let task = Task { [weak self] in
            _ = await self?.runVersionCheck(refreshOnAdditions: refreshOnAdditions, limit: limit)
        }
        versionCheckTask = task
        await withTaskCancellationHandler {
            await task.value
        } onCancel: {
            task.cancel()
        }
    }

    private func runVersionCheck(refreshOnAdditions: Bool, limit: UInt32) async {
        do {
            let latest = try await runtime.accountAttachmentHistoryVersion(accountRef: accountRef)
            guard !isStopped, !Task.isCancelled else { return }
            guard let currentVersion = version else {
                guard loadTask == nil, error == nil else { return }
                await performRefresh(limit: limit, cancellingVersionCheck: false)
                return
            }
            switch latest.changeSince(previous: currentVersion) {
            case .unchanged:
                return
            case .additions:
                hasNewerAdditions = true
                if refreshOnAdditions {
                    await performRefresh(limit: limit, cancellingVersionCheck: false)
                }
            case .restartRequired:
                await performRefresh(limit: limit, cancellingVersionCheck: false)
            }
        } catch is CancellationError {
            return
        } catch {
            guard !isStopped, !Task.isCancelled else { return }
            self.error = .unavailable(UserFacingError.message(for: error))
        }
    }

    func showInChat(_ item: RetainedAttachmentItem) async {
        guard !isStopped, let groupIdHex = item.groupIdHex else { return }
        await onOpenSourceMessage?(groupIdHex, item.messageIdHex)
    }

    // MARK: - RetainedAttachmentProviding

    func localAsset(for item: RetainedAttachmentItem) -> AttachmentLocalAssetFfi? {
        guard let key = targetKey(for: item) else { return nil }
        return localAssetsByKey[key]
    }

    func transferStatus(for item: RetainedAttachmentItem) -> AttachmentTransferStatusFfi? {
        guard let key = targetKey(for: item) else { return nil }
        return transfersByKey[key]
    }

    func assetForViewer(for item: RetainedAttachmentItem) async throws -> AttachmentLocalAssetFfi {
        guard !isStopped, let key = targetKey(for: item) else {
            throw AttachmentFeatureError.assetBecameUnavailable
        }
        return try await RetainedAttachmentOperations.assetForViewer(
            runtime: runtime,
            accountRef: accountRef,
            groupIdHex: key.groupIdHex,
            target: key.target,
            cachedState: transfersByKey[key]?.state
        )
    }

    @discardableResult
    func requestAutomatically(for item: RetainedAttachmentItem) async throws -> AutomaticAttachmentRequestFfi {
        guard !isStopped, let key = targetKey(for: item) else {
            throw AttachmentFeatureError.assetBecameUnavailable
        }
        return try await runtime.requestAutomaticAttachment(
            accountRef: accountRef,
            groupIdHex: key.groupIdHex,
            target: key.target
        )
    }

    @discardableResult
    func downloadExplicitly(for item: RetainedAttachmentItem) async throws -> String? {
        guard !isStopped, let key = targetKey(for: item) else {
            throw AttachmentFeatureError.assetBecameUnavailable
        }
        let reference = try await RetainedAttachmentOperations.requestExplicitDownload(
            runtime: runtime,
            accountRef: accountRef,
            groupIdHex: key.groupIdHex,
            target: key.target,
            cachedState: transfersByKey[key]?.state
        )
        await refreshLocalAssets()
        return reference
    }

    @discardableResult
    func control(
        for item: RetainedAttachmentItem,
        reference: String,
        _ control: AttachmentControlFfi
    ) async throws -> Bool {
        guard !isStopped else { return false }
        let didApply = try await runtime.controlAttachment(
            accountRef: accountRef,
            reference: reference,
            control: control
        )
        if didApply, control == .remove {
            await refreshIfVersionChanged(refreshOnAdditions: false)
            await refreshLocalAssets()
        }
        return didApply
    }

    func openHandoff(
        for item: RetainedAttachmentItem,
        control: MediaFileTransferControlFfi = MediaFileTransferControlFfi()
    ) async throws -> AttachmentHandoffLease? {
        guard !isStopped, let key = targetKey(for: item) else { return nil }
        return try await AttachmentHandoffOpening.openLease(
            runtime: runtime,
            accountRef: accountRef,
            groupIdHex: key.groupIdHex,
            target: key.target,
            control: control,
            releaser: RuntimeHandoffReleaser(runtime: runtime),
            hostHasBytes: false,
            acquire: { _ = try await self.downloadExplicitly(for: item) }
        )
    }

    func readRetainedAsset(reference: String, byteCount: UInt64) async throws -> Data {
        guard !isStopped else { throw CancellationError() }
        return try await RetainedAttachmentOperations.readRetainedAsset(
            runtime: runtime,
            accountRef: accountRef,
            reference: reference,
            byteCount: byteCount
        )
    }

    @discardableResult
    func beginTransferObservation() -> UUID {
        didRegisterTransferOwner = true
        let token = UUID()
        transferObservationOwners.insert(token)
        if transferTasksByGroup.isEmpty, transferSubscriptionsByGroup.isEmpty {
            let grouped = acceptedTargetsByGroup
            if !grouped.isEmpty {
                observeTransfers(groupedByGroup: grouped)
            }
        }
        return token
    }

    func endTransferObservation(_ token: UUID) {
        guard transferObservationOwners.remove(token) != nil else { return }
        if transferObservationOwners.isEmpty {
            cancelAllTransferTasks()
        }
    }

    /// Drives initial load and cheap version observation while the library surface is mounted.
    /// Cancelled automatically when the window closes or the account scope is replaced.
    func observeHistoryUpdates() async {
        guard !isStopped, !Task.isCancelled else { return }
        if items.isEmpty {
            await refreshHistory()
        } else {
            await refreshIfVersionChanged(refreshOnAdditions: false)
            await refreshLocalAssets()
        }
        guard let interval = historyPollInterval else { return }
        while !Task.isCancelled, !isStopped {
            do {
                try await Task.sleep(for: interval)
            } catch {
                return
            }
            guard !Task.isCancelled, !isStopped else { return }
            await refreshIfVersionChanged(refreshOnAdditions: items.isEmpty)
        }
    }

    /// Re-checks the account attachment history version when an account-level mutation (storage
    /// clear, retention sweep, or window refocus) occurs while the library is visible.
    func handleAccountHistoryInvalidation() async {
        guard !isStopped, !transferObservationOwners.isEmpty else { return }
        await refreshIfVersionChanged(refreshOnAdditions: items.isEmpty)
    }

    func refreshLocalAssets() async {
        guard !isStopped else { return }
        assetRefreshTask?.cancel()
        let task = Task { [weak self] in
            guard let self else { return }
            let grouped = await self.reloadLocalAssetsOnly()
            guard let grouped, !self.isStopped, !Task.isCancelled, self.acceptedTargetsByGroup == grouped else {
                return
            }
            if grouped.isEmpty {
                self.observeTransfers(groupedByGroup: [:])
            } else if self.canObserveTransfers {
                self.observeTransfers(groupedByGroup: grouped)
            }
        }
        assetRefreshTask = task
        await withTaskCancellationHandler {
            await task.value
        } onCancel: {
            task.cancel()
        }
    }

    // MARK: - Private helpers

    private var canObserveTransfers: Bool {
        !didRegisterTransferOwner || !transferObservationOwners.isEmpty
    }

    private func targetKey(for item: RetainedAttachmentItem) -> RetainedAttachmentTargetKey? {
        guard let groupIdHex = item.groupIdHex, let target = item.target else { return nil }
        return RetainedAttachmentTargetKey(groupIdHex: groupIdHex, target: target)
    }

    private var acceptedTargetsByGroup: [String: [AttachmentLocalTargetFfi]] {
        var grouped: [String: [AttachmentLocalTargetFfi]] = [:]
        for entry in entries {
            guard case .accepted(let attachmentIndex, _) = entry.entry.attachment else { continue }
            grouped[entry.groupIdHex, default: []].append(
                AttachmentLocalTargetFfi(
                    messageIdHex: entry.entry.messageIdHex,
                    sourceMessageIdHex: entry.entry.sourceMessageIdHex,
                    attachmentIndex: attachmentIndex
                )
            )
        }
        return grouped
    }

    private func runLoadPage(limit: UInt32, restarting: Bool) async {
        guard !isStopped, !Task.isCancelled else { return }
        isLoading = true
        defer {
            if !isStopped, !Task.isCancelled {
                isLoading = false
            }
        }
        do {
            let startedFromBeginning = restarting
            var isRestart = restarting
            var skippedPages = 0
            var read = try await readPage(limit: limit, restarting: isRestart)
            guard !isStopped, !Task.isCancelled else { return }

            // Filtered account-history pages can return `nextCursor != nil` with zero visible
            // non-emoji items; walk bounded continuation pages before pausing.
            while case .page(let page) = read,
                let nextCursor = page.nextCursor,
                !page.entries.contains(where: { $0.entry.role != .inlineEmoji }),
                skippedPages < Self.maxSkippedFilteredPages
            {
                if isRestart {
                    entries = []
                    version = page.version
                    hasNewerAdditions = false
                } else if let baseline = version, page.version.changeSince(previous: baseline) == .additions {
                    hasNewerAdditions = true
                }
                isRestart = false
                cursor = nextCursor
                skippedPages += 1
                read = try await readPage(limit: limit, restarting: false)
                guard !isStopped, !Task.isCancelled else { return }
            }

            switch read {
            case .page(let page):
                let shared = page.entries.filter { $0.entry.role != .inlineEmoji }
                if isRestart {
                    entries = shared
                    version = page.version
                    hasNewerAdditions = false
                } else {
                    entries.append(contentsOf: shared)
                    if version == nil {
                        version = page.version
                    } else if let baseline = version,
                        page.version.changeSince(previous: baseline) == .additions
                    {
                        hasNewerAdditions = true
                    }
                }
                cursor = page.nextCursor
                hasMore = page.nextCursor != nil
                error = nil
                await refreshLocalAssets()
            case .restartRequired, .cursorMismatch:
                if startedFromBeginning {
                    resetHistoryState()
                    error = .invalidPage
                } else {
                    resetHistoryState()
                    await runLoadPage(limit: limit, restarting: true)
                    return
                }
            case .invalidQuery, .invalidLimit:
                error = .invalidPage
            }
        } catch is CancellationError {
            return
        } catch {
            guard !isStopped, !Task.isCancelled else { return }
            self.error = .unavailable(UserFacingError.message(for: error))
        }
    }

    private func readPage(limit: UInt32, restarting: Bool) async throws -> AccountAttachmentPageReadFfi {
        try await runtime.accountAttachmentHistoryPage(
            accountRef: accountRef,
            query: query,
            limit: limit,
            cursor: restarting ? nil : cursor
        )
    }

    @discardableResult
    private func reloadLocalAssetsOnly() async -> [String: [AttachmentLocalTargetFfi]]? {
        let grouped = acceptedTargetsByGroup
        guard !grouped.isEmpty else {
            localAssetsByKey = [:]
            return [:]
        }
        do {
            var fetchedByGroup:
                [(
                    stampedKeys: [(key: RetainedAttachmentTargetKey, revision: UInt64)],
                    assets: [AttachmentLocalAssetFfi]
                )] = []
            fetchedByGroup.reserveCapacity(grouped.count)
            for groupIdHex in grouped.keys.sorted() {
                guard let targets = grouped[groupIdHex] else { continue }
                var stampedKeys: [(key: RetainedAttachmentTargetKey, revision: UInt64)] = []
                stampedKeys.reserveCapacity(targets.count)
                for target in targets {
                    let key = RetainedAttachmentTargetKey(groupIdHex: groupIdHex, target: target)
                    let revision = (localAssetRevisionByKey[key] ?? 0) &+ 1
                    localAssetRevisionByKey[key] = revision
                    stampedKeys.append((key, revision))
                }
                let assets = try await fetchLocalAssets(groupIdHex: groupIdHex, targets: targets)
                fetchedByGroup.append((stampedKeys, assets))
            }
            try Task.checkCancellation()
            guard !isStopped, !Task.isCancelled, acceptedTargetsByGroup == grouped else { return nil }
            var validKeys = Set<RetainedAttachmentTargetKey>()
            for (groupIdHex, targets) in grouped {
                for target in targets {
                    validKeys.insert(RetainedAttachmentTargetKey(groupIdHex: groupIdHex, target: target))
                }
            }
            localAssetsByKey = localAssetsByKey.filter { validKeys.contains($0.key) }
            for groupFetch in fetchedByGroup {
                for (stamped, asset) in zip(groupFetch.stampedKeys, groupFetch.assets) {
                    guard localAssetRevisionByKey[stamped.key] == stamped.revision else { continue }
                    localAssetsByKey[stamped.key] = asset
                }
            }
            error = nil
            return grouped
        } catch is CancellationError {
            return nil
        } catch let featureError as AttachmentFeatureError {
            guard !isStopped, !Task.isCancelled else { return nil }
            error = featureError
            return nil
        } catch {
            guard !isStopped, !Task.isCancelled else { return nil }
            self.error = .unavailable(UserFacingError.message(for: error))
            return nil
        }
    }

    private func reloadLocalAssets(
        forGroupIdHex groupIdHex: String,
        targets: [AttachmentLocalTargetFfi]
    ) async {
        guard !isStopped, !Task.isCancelled, !targets.isEmpty else { return }
        var stampedKeys: [(key: RetainedAttachmentTargetKey, revision: UInt64)] = []
        stampedKeys.reserveCapacity(targets.count)
        for target in targets {
            let key = RetainedAttachmentTargetKey(groupIdHex: groupIdHex, target: target)
            let revision = (localAssetRevisionByKey[key] ?? 0) &+ 1
            localAssetRevisionByKey[key] = revision
            stampedKeys.append((key, revision))
        }
        do {
            let assets = try await fetchLocalAssets(groupIdHex: groupIdHex, targets: targets)
            try Task.checkCancellation()
            guard !isStopped,
                !Task.isCancelled,
                observedTargetsByGroup[groupIdHex] == targets
            else { return }
            for (stamped, asset) in zip(stampedKeys, assets) {
                guard localAssetRevisionByKey[stamped.key] == stamped.revision else { continue }
                localAssetsByKey[stamped.key] = asset
            }
            error = nil
        } catch is CancellationError {
            return
        } catch let featureError as AttachmentFeatureError {
            guard !isStopped, !Task.isCancelled else { return }
            error = featureError
        } catch {
            guard !isStopped, !Task.isCancelled else { return }
            self.error = .unavailable(UserFacingError.message(for: error))
        }
    }

    private func fetchLocalAssets(
        groupIdHex: String,
        targets: [AttachmentLocalTargetFfi]
    ) async throws -> [AttachmentLocalAssetFfi] {
        var collected: [AttachmentLocalAssetFfi] = []
        collected.reserveCapacity(targets.count)
        for start in stride(from: 0, to: targets.count, by: 64) {
            let end = min(start + 64, targets.count)
            let chunk = Array(targets[start..<end])
            let assets = try await runtime.attachmentLocalAssets(
                accountRef: accountRef, groupIdHex: groupIdHex, targets: chunk)
            guard assets.count == chunk.count else { throw AttachmentFeatureError.invalidPage }
            collected.append(contentsOf: assets)
        }
        return collected
    }

    private func observeTransfers(groupedByGroup: [String: [AttachmentLocalTargetFfi]]) {
        guard !isStopped else { return }
        let boundedGroups = groupedByGroup.mapValues { Array($0.prefix(Self.maxObservedTargetsPerGroup)) }
            .filter { !$0.value.isEmpty }
        if boundedGroups.isEmpty {
            cancelAllTransferTasks()
            transfersByKey = [:]
            return
        }
        if observedTargetsByGroup == boundedGroups, !transferTasksByGroup.isEmpty {
            return
        }
        cancelAllTransferTasks()
        observedTargetsByGroup = boundedGroups
        for (groupIdHex, targets) in boundedGroups {
            transferTasksByGroup[groupIdHex] = Task { [weak self] in
                await self?.runTransferSubscription(
                    groupIdHex: groupIdHex,
                    targets: targets
                )
            }
        }
    }

    private func runTransferSubscription(
        groupIdHex: String,
        targets: [AttachmentLocalTargetFfi]
    ) async {
        do {
            let subscription = try await runtime.subscribeAttachmentTransfers(
                accountRef: accountRef,
                groupIdHex: groupIdHex,
                targets: targets
            )
            if isStopped || Task.isCancelled {
                runtime.cancelAttachmentTransfers(subscription: subscription)
                return
            }
            transferSubscriptionsByGroup[groupIdHex] = subscription
            while let replacement = try await runtime.nextAttachmentTransferSnapshot(subscription: subscription) {
                try Task.checkCancellation()
                guard !isStopped, observedTargetsByGroup[groupIdHex] == targets else { return }
                guard replacement.items.count == targets.count else {
                    error = .invalidPage
                    continue
                }
                for (target, status) in zip(targets, replacement.items) {
                    transfersByKey[RetainedAttachmentTargetKey(groupIdHex: groupIdHex, target: target)] = status
                }
                await reloadLocalAssets(forGroupIdHex: groupIdHex, targets: targets)
            }
        } catch is CancellationError {
            return
        } catch {
            guard !isStopped, !Task.isCancelled else { return }
            self.error = .unavailable(UserFacingError.message(for: error))
        }
    }

    private func cancelAllTransferTasks() {
        for task in transferTasksByGroup.values {
            task.cancel()
        }
        transferTasksByGroup.removeAll()
        observedTargetsByGroup.removeAll()
        for subscription in transferSubscriptionsByGroup.values {
            runtime.cancelAttachmentTransfers(subscription: subscription)
        }
        transferSubscriptionsByGroup.removeAll()
    }
}
