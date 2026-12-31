// coverage:ignore-file
//
//  FakeMarmotRuntime+MediaAndRichContent.swift
//
//  Attachments, avatars, storage management, handoffs, media uploads/downloads, stickers, custom emoji and public event previews on `FakeMarmotRuntime`.
//

#if DEBUG
    import CryptoKit
    import Foundation
    import MarmotKit

    private nonisolated final class FakeRetainedAttachmentsCursor: RetainedAttachmentsCursor, @unchecked Sendable {
        let offset: Int

        init(offset: Int) {
            self.offset = offset
            super.init(noPointer: .init())
        }

        @available(*, unavailable)
        required init(unsafeFromRawPointer pointer: UnsafeMutableRawPointer) {
            fatalError("FakeRetainedAttachmentsCursor is test-only")
        }
    }

    /// The fake's default history version: nothing changed since any page. A bare
    /// `AccountAttachmentVersion(noPointer:)` has no Rust object behind it, so the `changeSince` a
    /// mounted media library calls on it kills the process.
    nonisolated final class UnchangedAccountAttachmentVersion: AccountAttachmentVersion, @unchecked Sendable {
        init() {
            super.init(noPointer: .init())
        }

        @available(*, unavailable)
        required init(unsafeFromRawPointer pointer: UnsafeMutableRawPointer) {
            fatalError("UnchangedAccountAttachmentVersion is test-only")
        }

        override func changeSince(previous: AccountAttachmentVersion) -> AttachmentHistoryChangeFfi {
            .unchanged
        }
    }

    nonisolated extension FakeMarmotRuntime {
        /// What `downloadMedia` returns for `reference`; it fails for one without a download here.
        func installMediaDownload(_ download: MediaDownloadResultFfi, for reference: MediaAttachmentReferenceFfi) {
            mediaDownloadsByPlaintextSha256[reference.plaintextSha256] = download
        }
        func attachmentDownloadPolicy(accountRef: String) async throws -> AttachmentDownloadPolicyFfi {
            if let error = attachmentDownloadPolicyError { throw error }
            let policy = attachmentPolicy
            await settingsReadGate.passIfArmed()
            try Task.checkCancellation()
            return policy
        }
        func setAttachmentDownloadPolicy(accountRef: String, policy: AttachmentDownloadPolicyFfi) async throws {
            try await beforeStorageSave?()
            attachmentPolicy = policy
        }
        func beginAttachmentPermissionUpdate(accountRef: String) async throws -> String {
            attachmentPermissionGeneration
        }
        func setAttachmentAutomaticPermission(
            accountRef: String, generation: String, permission: AttachmentAutomaticPermissionFfi
        ) async throws -> Bool {
            guard generation == attachmentPermissionGeneration else { return false }
            attachmentPermissionUpdates.append(permission)
            return true
        }
        func accountAttachmentHistoryPage(
            accountRef: String, query: AccountAttachmentQueryFfi, limit: UInt32, cursor: AccountAttachmentCursor?
        ) async throws -> AccountAttachmentPageReadFfi {
            accountAttachmentHistoryPageCalls.append((accountRef, query, limit, cursor))
            if let hook = accountAttachmentHistoryPageHook {
                await hook()
            }
            try Task.checkCancellation()
            if let error = accountAttachmentHistoryPageError { throw error }
            if !accountAttachmentHistoryPageQueue.isEmpty {
                return accountAttachmentHistoryPageQueue.removeFirst()
            }
            return accountAttachmentHistoryPageResult
        }
        func accountAttachmentHistoryVersion(accountRef: String) async throws -> AccountAttachmentVersion {
            accountAttachmentHistoryVersionCallCount += 1
            if let error = accountAttachmentHistoryVersionError { throw error }
            if !accountAttachmentHistoryVersionQueue.isEmpty {
                return accountAttachmentHistoryVersionQueue.removeFirst()
            }
            return accountAttachmentHistoryVersionResult
        }
        func attachmentHistoryPage(
            accountRef: String, groupIdHex: String, limit: UInt32, cursor: AttachmentHistoryCursor?
        ) async throws -> AttachmentPageReadFfi {
            attachmentHistoryPageReadCount += 1
            if let hook = attachmentHistoryPageHook {
                await hook()
            }
            if let attachmentHistoryPageError { throw attachmentHistoryPageError }
            if !attachmentHistoryPageQueue.isEmpty { return attachmentHistoryPageQueue.removeFirst() }
            return attachmentHistoryPageResult
        }
        func attachmentLocalAssets(
            accountRef: String, groupIdHex: String, targets: [AttachmentLocalTargetFfi]
        ) async throws -> [AttachmentLocalAssetFfi] {
            attachmentLocalAssetGroupCalls.append(groupIdHex)
            if let hook = attachmentLocalAssetsHook {
                await hook()
            }
            if let groupResults = attachmentLocalAssetsByGroupIdHex[groupIdHex] {
                return groupResults
            }
            if attachmentLocalAssetResults.isEmpty {
                return targets.map { _ in AttachmentLocalAssetFfi(reference: nil, byteCount: 0, verification: nil) }
            }
            return attachmentLocalAssetResults
        }
        func attachmentTransferSnapshot(
            accountRef: String, groupIdHex: String, targets: [AttachmentLocalTargetFfi]
        ) async throws -> AttachmentTransferSnapshotFfi {
            let snapshots = attachmentTransferSnapshotsByGroupIdHex[groupIdHex] ?? attachmentTransferSnapshots
            return snapshots.first ?? AttachmentTransferSnapshotFfi(items: [])
        }
        func subscribeAttachmentTransfers(
            accountRef: String, groupIdHex: String, targets: [AttachmentLocalTargetFfi]
        ) async throws -> AttachmentTransferSubscription {
            attachmentTransferSubscriptionCount += 1
            attachmentTransferSubscriptionCalls.append((accountRef, groupIdHex, targets))
            let snapshots = attachmentTransferSnapshotsByGroupIdHex[groupIdHex] ?? attachmentTransferSnapshots
            return FakeAttachmentTransferSubscription(
                snapshots: snapshots,
                updateDelayNanoseconds: attachmentTransferDelayNanoseconds
            )
        }
        func nextAttachmentTransferSnapshot(subscription: AttachmentTransferSubscription) async throws
            -> AttachmentTransferSnapshotFfi?
        {
            let snapshot = try await subscription.next()
            if snapshot?.items.contains(where: { $0.state == .ready }) == true {
                await attachmentReadyGate.passIfArmed()
            }
            return snapshot
        }
        func cancelAttachmentTransfers(subscription: AttachmentTransferSubscription) {
            attachmentTransferCancellationCount += 1
            subscription.cancel()
        }
        func requestAutomaticAttachment(
            accountRef: String, groupIdHex: String, target: AttachmentLocalTargetFfi
        ) async throws -> AutomaticAttachmentRequestFfi {
            automaticAttachmentResult
        }
        func requestExplicitAttachment(
            accountRef: String, groupIdHex: String, target: AttachmentLocalTargetFfi
        ) async throws -> String? {
            explicitAttachmentRequestTargets.append(target)
            return explicitAttachmentRequestResult
        }
        func downloadAttachmentAgain(
            accountRef: String, groupIdHex: String, target: AttachmentLocalTargetFfi
        ) async throws -> String? {
            explicitAttachmentDownloadTargets.append(target)
            return downloadAttachmentAgainResult
        }
        func controlAttachment(accountRef: String, reference: String, control: AttachmentControlFfi) async throws
            -> Bool
        {
            controlledAttachments.append((reference, control))
            return attachmentControlResult
        }
        func readAttachmentAsset(accountRef: String, reference: String, offset: UInt64, limit: UInt32) async throws
            -> AttachmentLocalBytesFfi
        {
            await attachmentAssetReadHook?(reference)
            guard let bytes = attachmentBytesByReference[reference], offset <= UInt64(bytes.count) else {
                return AttachmentLocalBytesFfi(available: false, bytes: Data())
            }
            let start = Int(offset)
            let end = min(bytes.count, start + Int(limit))
            return AttachmentLocalBytesFfi(available: true, bytes: bytes.subdata(in: start..<end))
        }
        /// Mirrors the core's hard limits (mdk `MAX_AVATAR_BATCH_ITEMS` / `MAX_AVATAR_BATCH_BYTES`):
        /// an over-limit call is rejected whole. Accepting it here is how a 32 MiB budget passed every
        /// test while no real read ever succeeded.
        func requestAvatarAssets(accountRef: String, targets: [String]) async throws -> [AvatarAssetFfi] {
            guard targets.count <= 16 else {
                throw MarmotKitError.InvalidMediaReference(details: "avatar batch exceeds 16 items")
            }
            recordedStateLock.withLock { recordedAvatarTargetBatches.append(targets) }
            if let requestAvatarAssetsHandler {
                return try await requestAvatarAssetsHandler(targets)
            }
            return avatarAssets.filter { targets.contains($0.target) }
        }
        func requestExplicitAvatarAssets(accountRef: String, targets: [String]) async throws -> [AvatarAssetFfi] {
            guard targets.count <= 16 else {
                throw MarmotKitError.InvalidMediaReference(details: "avatar batch exceeds 16 items")
            }
            recordedStateLock.withLock { recordedExplicitAvatarRequests.append((accountRef, targets)) }
            if let requestExplicitAvatarAssetsHandler {
                return try await requestExplicitAvatarAssetsHandler(accountRef, targets)
            }
            return avatarAssets.filter { targets.contains($0.target) }
        }
        func readAvatarAssets(accountRef: String, references: [String], maxBytes: UInt64) async throws
            -> [AvatarBytesFfi]
        {
            guard references.count <= 16 else {
                throw MarmotKitError.InvalidMediaReference(details: "avatar batch exceeds 16 items")
            }
            guard maxBytes > 0, maxBytes <= 16 * 1_024 * 1_024 else {
                throw MarmotKitError.InvalidMediaReference(details: "invalid avatar byte budget")
            }
            recordedStateLock.withLock { recordedAvatarReferenceBatches.append(references) }
            if let handler = readAvatarAssetsHandler {
                return try await handler(references)
            }
            await readAvatarAssetsGate.passIfArmed()
            return avatarBytes.filter { references.contains($0.reference) }
        }
        func clearAvatarCache(accountRef: String) async throws {
            await clearAvatarCacheGate.passIfArmed()
            if let clearAvatarCacheError {
                throw clearAvatarCacheError
            }
            didClearAvatarCache = true
            avatarAssets.removeAll()
            avatarBytes.removeAll()
        }
        func downloadProfileImage(
            accountRef: String,
            profileAccountIdHex: String,
            url: String,
            maxBytes: UInt64
        ) async throws -> Data {
            recordedStateLock.withLock {
                downloadedProfileImageRequests.append(url)
                downloadedProfileImageCalls.append(
                    (accountRef: accountRef, profileAccountIdHex: profileAccountIdHex, url: url, maxBytes: maxBytes)
                )
            }
            if blockedProfileImageAccountIds.contains(profileAccountIdHex.lowercased()) {
                throw MarmotKitError.HeldForBlockedAccount
            }
            guard let data = profileImageBytesByURL[url] else {
                throw MarmotKitError.MediaDownloadFailed(details: "no profile image at \(url)")
            }
            guard UInt64(data.count) <= maxBytes else {
                throw MarmotKitError.MediaDownloadFailed(details: "profile image exceeds \(maxBytes) bytes")
            }
            return data
        }
        func attachmentStorageUsage(accountRef: String) async throws -> AttachmentStorageUsageFfi {
            await beforeUsageRead?()
            attachmentStorageUsageReadCount += 1
            if let attachmentStorageUsageError { throw attachmentStorageUsageError }
            return attachmentStorageUsageResult
        }
        func attachmentStorageByChat(accountRef: String, limit: UInt32, cursor: ChatStorageCursor?) async throws
            -> ChatStoragePageFfi
        {
            try await beforeChatSizes?(cursor != nil)
            if let length = chatSizePageLength, length < chatStorageUsage.count {
                if cursor == nil {
                    return ChatStoragePageFfi(
                        chats: Array(chatStorageUsage.prefix(length)), nextCursor: ChatStorageCursor(noPointer: .init())
                    )
                }
                return ChatStoragePageFfi(chats: Array(chatStorageUsage.dropFirst(length)), nextCursor: nil)
            }
            chatStoragePageReadCount += 1
            return ChatStoragePageFfi(chats: Array(chatStorageUsage.prefix(Int(limit))), nextCursor: nil)
        }
        func largestRetainedAttachments(
            accountRef: String, groupIdHex: String?, limit: UInt32, cursor: RetainedAttachmentsCursor?
        ) async throws -> RetainedAttachmentsPageFfi {
            try await beforeLargestFiles?(cursor != nil)
            largestRetainedAttachmentReads.append(groupIdHex)
            let matching = retainedAttachmentSummaries.filter { groupIdHex == nil || $0.groupIdHex == groupIdHex }
            let start = min((cursor as? FakeRetainedAttachmentsCursor)?.offset ?? 0, matching.count)
            let end = min(start + Int(limit), matching.count)
            let next: RetainedAttachmentsCursor? =
                end < matching.count ? FakeRetainedAttachmentsCursor(offset: end) : nil
            return RetainedAttachmentsPageFfi(attachments: Array(matching[start..<end]), nextCursor: next)
        }
        func removeChatAttachments(accountRef: String, groupIdHex: String) async throws -> UInt64 {
            await beforeBulkRemoval?()
            removedChatAttachmentGroups.append(groupIdHex)
            if let bulkAttachmentRemovalError { throw bulkAttachmentRemovalError }
            let removed = retainedAttachmentSummaries.filter { $0.groupIdHex == groupIdHex }
            retainedAttachmentSummaries.removeAll { $0.groupIdHex == groupIdHex }
            chatStorageUsage.removeAll { $0.groupIdHex == groupIdHex }
            return UInt64(removed.count)
        }
        func removeAttachmentsOlderThan(accountRef: String, receivedBefore: UInt64, groupIdHex: String?) async throws
            -> UInt64
        {
            await beforeBulkRemoval?()
            removedAttachmentsOlderThan.append((receivedBefore, groupIdHex))
            if let bulkAttachmentRemovalError { throw bulkAttachmentRemovalError }
            let isRemoved = { (item: RetainedAttachmentSummaryFfi) in
                item.receivedAt < receivedBefore && (groupIdHex == nil || item.groupIdHex == groupIdHex)
            }
            let removed = retainedAttachmentSummaries.filter(isRemoved).count
            retainedAttachmentSummaries.removeAll(where: isRemoved)
            return UInt64(removed)
        }
        func openAttachmentHandoff(
            accountRef: String, groupIdHex: String, target: AttachmentLocalTargetFfi,
            control: MediaFileTransferControlFfi
        ) async throws -> AttachmentHandoffFfi? {
            openedAttachmentHandoffTargets.append(target)
            guard !attachmentHandoffResults.isEmpty else { return nil }
            return try attachmentHandoffResults.removeFirst().get()
        }
        func releaseAttachmentHandoff(lease: String) async throws {
            recordedStateLock.withLock {
                _releasedAttachmentHandoffLeases.append(lease)
            }
        }
        func reactionAttachment(
            accountRef: String, groupIdHex: String, reactionMessageIdHex: String
        ) async throws -> AttachmentEntryFfi? {
            reactionAttachmentRequests.append(reactionMessageIdHex)
            await reactionAttachmentGate.passIfArmed()
            return reactionAttachments[reactionMessageIdHex]
        }
        func cachedPublicEventPreviews(accountRef: String, references: [String]) throws
            -> [PublicEventPreviewFfi]
        {
            references.map { reference in
                cachedPublicEvents[reference]
                    ?? PublicEventPreviewFfi(reference: reference, state: .missing, eventJson: nil, fetchedAt: nil)
            }
        }
        func resolvePublicEventPreview(accountRef: String, reference: String) async throws -> PublicEventPreviewFfi {
            recordedStateLock.withLock { _resolvedPublicEventReferences.append(reference) }
            await resolvePublicEventGate.passIfArmed()
            if let resolvePublicEventError { throw resolvePublicEventError }
            let found =
                resolvablePublicEvents[reference]
                ?? PublicEventPreviewFfi(reference: reference, state: .missing, eventJson: nil, fetchedAt: nil)
            // One lock for the read-modify-write, so concurrent lookups cannot drop each other's entry.
            recordedStateLock.withLock { _cachedPublicEvents[reference] = found.state == .present ? found : nil }
            return found
        }
        func stickerPacks(accountRef: String, installedOnly: Bool, search: String?, limit: UInt32?) throws
            -> [StickerPackFfi]
        {
            if let stickerPacksError { throw stickerPacksError }
            let needle = search?.lowercased()
            let packs = stickerPackStore.filter { pack in
                (!installedOnly || pack.installed)
                    && (needle.map { pack.title.lowercased().contains($0) } ?? true)
            }
            return limit.map { Array(packs.prefix(Int($0))) } ?? packs
        }
        func syncStickerPacks(accountRef: String) async throws -> StickerSyncResultFfi {
            await stickerSyncGate.passIfArmed()
            syncStickerPacksCallCount += 1
            if let syncStickerPacksError { throw syncStickerPacksError }
            return StickerSyncResultFfi(
                discovered: UInt32(stickerPackStore.count), updated: 0,
                installed: UInt32(stickerPackStore.filter(\.installed).count), pendingOperations: 0)
        }
        func fetchStickerPack(accountRef: String, input: String) async throws -> StickerPackFfi {
            if let onFetchStickerPack {
                await onFetchStickerPack(input)
            }
            if let stickerPackActionError { throw stickerPackActionError }
            guard let pack = fetchableStickerPacks[input] ?? stickerPackStore.first(where: { $0.coordinate == input })
            else { throw MarmotKitError.StickerNotFound }
            if !stickerPackStore.contains(where: { $0.coordinate == pack.coordinate }) {
                stickerPackStore.append(pack)
            }
            return pack
        }
        func installStickerPack(accountRef: String, input: String) async throws -> StickerPackFfi {
            installStickerPackInputs.append(input)
            await installStickerPackGate.passIfArmed()
            if let stickerPackActionError { throw stickerPackActionError }
            // A Sonar link names its pack in `a`; anything else is the coordinate itself.
            let coordinate =
                URLComponents(string: input)?.queryItems?.first { $0.name == "a" }?.value ?? input
            if failingStickerInstalls.contains(coordinate) { throw MarmotKitError.StickerNotFound }
            guard let index = stickerPackStore.firstIndex(where: { $0.coordinate == coordinate }) else {
                throw MarmotKitError.StickerNotFound
            }
            stickerPackStore[index].installed = true
            return stickerPackStore[index]
        }
        func uninstallStickerPack(accountRef: String, input: String) async throws {
            if let stickerPackActionError { throw stickerPackActionError }
            guard let index = stickerPackStore.firstIndex(where: { $0.coordinate == input }) else {
                throw MarmotKitError.StickerNotFound
            }
            stickerPackStore[index].installed = false
        }
        func fetchStickerAsset(accountRef: String, stickerRef: StickerRefFfi) async throws -> StickerAssetFfi {
            fetchStickerAssetRequests.append(stickerRef)
            await fetchStickerAssetGate.passIfArmed()
            if let fetchStickerAssetError { throw fetchStickerAssetError }
            guard let bytes = stickerAssets[stickerRef.plaintextSha256],
                let sticker = stickerPackStore.lazy.flatMap(\.stickers).first(where: {
                    $0.packCoordinate == stickerRef.packCoordinate && $0.shortcode == stickerRef.shortcode
                })
            else { throw MarmotKitError.StickerNotFound }
            return StickerAssetFfi(sticker: sticker, bytes: bytes)
        }
        func sendTaggedSticker(
            accountRef: String, groupIdHex: String, stickerRef: StickerRefFfi, messageTags: [[String]]
        ) async throws -> SendSummaryFfi {
            await composerActionGate.passIfArmed()
            if let sendStickerError { throw sendStickerError }
            sentStickers.append((groupIdHex, stickerRef, messageTags))
            return SendSummaryFfi(published: 1, messageIds: ["sticker-\(sentStickers.count)"])
        }
        func stickerPackShareLink(accountRef: String, coordinate: String) throws -> String {
            if let stickerPackShareLinkError { throw stickerPackShareLinkError }
            return "https://sonar.example/pack/\(coordinate)"
        }
        func emojiSet(accountRef: String, coordinate: String) async throws -> EmojiSetFfi? {
            emojiSetStore.first { $0.coordinate == coordinate }
        }
        func emojiSets(accountRef: String, installedOnly: Bool, search: String?, limit: UInt32?) async throws
            -> [EmojiSetFfi]
        {
            let needle = search?.lowercased()
            let sets = emojiSetStore.filter { set in
                (!installedOnly || set.installed != nil)
                    && (needle.map { (set.title ?? set.identifier).lowercased().contains($0) } ?? true)
            }
            return limit.map { Array(sets.prefix(Int($0))) } ?? sets
        }
        func syncEmojiSets(accountRef: String, search: String?) async throws -> EmojiSetSyncResultFfi {
            syncEmojiSetsCallCount += 1
            await syncEmojiSetsGate.passIfArmed()
            if let emojiSetActionError { throw emojiSetActionError }
            return EmojiSetSyncResultFfi(discovered: UInt32(emojiSetStore.count), updated: 0, complete: true)
        }
        func fetchEmojiSet(accountRef: String, input: String) async throws -> EmojiSetFfi {
            if let emojiSetActionError { throw emojiSetActionError }
            await composerActionGate.passIfArmed()
            guard let set = fetchableEmojiSets[input] ?? emojiSetStore.first(where: { $0.coordinate == input }) else {
                throw MarmotKitError.EmojiSetNotFound
            }
            if !emojiSetStore.contains(where: { $0.coordinate == set.coordinate }) { emojiSetStore.append(set) }
            return set
        }
        func fetchEmojiSetAsset(
            accountRef: String, coordinate: String, expectedEventIdHex: String, shortcode: String
        ) async throws -> EmojiSetAssetFfi {
            recordedStateLock.withLock { _fetchEmojiSetAssetRequests.append(shortcode) }
            await fetchEmojiSetAssetGate.passIfArmed()
            guard let set = emojiSetStore.first(where: { $0.coordinate == coordinate }) else {
                throw MarmotKitError.EmojiSetNotFound
            }
            guard set.eventIdHex == expectedEventIdHex else {
                throw MarmotKitError.EmojiSetChanged(currentEventIdHex: set.eventIdHex)
            }
            guard let bytes = emojiSetAssetBytes[shortcode] else { throw MarmotKitError.EmojiSetNetwork(details: "x") }
            return EmojiSetAssetFfi(
                setCoordinate: coordinate, shortcode: shortcode, mime: "image/png", width: 8, height: 8, frames: 1,
                sha256: hexSHA256Fake(bytes), bytes: bytes)
        }
        func fetchEmojiSetCover(accountRef: String, coordinate: String, expectedEventIdHex: String) async throws
            -> EmojiSetCoverFfi
        {
            throw MarmotKitError.EmojiSetNotFound
        }
        func installEmojiSet(
            accountRef: String, coordinate: String, expectedEventIdHex: String, control: EmojiSetInstallControlFfi
        ) async throws -> EmojiSetInstallResultFfi {
            installEmojiSetControls.append(control)
            await installEmojiSetGate.passIfArmed()
            if control.isCancelled() { throw MarmotKitError.EmojiSetInstallCancelled }
            if let emojiSetActionError { throw emojiSetActionError }
            guard let index = emojiSetStore.firstIndex(where: { $0.coordinate == coordinate }) else {
                throw MarmotKitError.EmojiSetNotFound
            }
            guard emojiSetStore[index].eventIdHex == expectedEventIdHex else {
                throw MarmotKitError.EmojiSetChanged(currentEventIdHex: emojiSetStore[index].eventIdHex)
            }
            let set = emojiSetStore[index]
            emojiSetStore[index].installed = InstalledEmojiSetStateFfi(
                eventIdHex: set.eventIdHex, createdAt: set.createdAt, installedAt: 1,
                emojiCount: UInt32(set.emoji.count), byteLen: 0, updateAvailable: false)
            return EmojiSetInstallResultFfi(
                set: emojiSetStore[index], installedCount: UInt32(set.emoji.count), skipped: [])
        }
        func uninstallEmojiSet(accountRef: String, coordinate: String) async throws -> Bool {
            if let emojiSetActionError { throw emojiSetActionError }
            await composerActionGate.passIfArmed()
            guard let index = emojiSetStore.firstIndex(where: { $0.coordinate == coordinate }) else { return false }
            let wasInstalled = emojiSetStore[index].installed != nil
            emojiSetStore[index].installed = nil
            return wasInstalled
        }
        func userEmojiList(accountRef: String) async throws -> UserEmojiListFfi {
            UserEmojiListFfi(
                eventIdHex: nil, createdAt: nil, ownEmoji: nil, sets: userEmojiListSets, missingSetCoordinates: [],
                complete: true)
        }
        func installedCustomEmoji(accountRef: String) async throws -> [InstalledCustomEmojiFfi] {
            emojiSetStore.filter { $0.installed != nil }.flatMap { set in
                set.emoji.map { emoji in
                    let bytes = emojiSetAssetBytes[emoji.shortcode] ?? Data()
                    return InstalledCustomEmojiFfi(
                        setCoordinate: set.coordinate, setTitle: set.title, authorPubkeyHex: set.authorPubkeyHex,
                        shortcode: emoji.shortcode, mime: "image/png", width: 8, height: 8, frames: 1,
                        sha256: hexSHA256Fake(bytes), byteLen: UInt64(bytes.count), shortcodeCollision: false)
                }
            }
        }
        func readInstalledCustomEmoji(accountRef: String, coordinate: String, shortcode: String) async throws
            -> InstalledCustomEmojiAssetFfi
        {
            guard
                let emoji = try await installedCustomEmoji(accountRef: accountRef).first(where: {
                    $0.setCoordinate == coordinate && $0.shortcode == shortcode
                }), let bytes = emojiSetAssetBytes[shortcode]
            else { throw MarmotKitError.EmojiSetNotFound }
            return InstalledCustomEmojiAssetFfi(emoji: emoji, bytes: bytes)
        }
        func sendTaggedMedia(
            accountRef: String, groupIdHex: String, attachments: [MediaAttachmentReferenceFfi], caption: String?,
            tags: [[String]]
        ) async throws -> SendSummaryFfi {
            if !sendTaggedMediaErrors.isEmpty { throw sendTaggedMediaErrors.removeFirst() }
            taggedMediaSends.append((groupIdHex, caption, attachments, tags))
            return SendSummaryFfi(published: 1, messageIds: ["tagged-\(taggedMediaSends.count)"])
        }
        func reactWithMedia(
            accountRef: String, groupIdHex: String, targetMessageId: String, emoji: String, tags: [[String]],
            attachments: [MediaAttachmentReferenceFfi]
        ) async throws -> SendSummaryFfi {
            if let reactWithMediaError { throw reactWithMediaError }
            mediaReactions.append((groupIdHex, targetMessageId, emoji, attachments, tags))
            return SendSummaryFfi(published: 1, messageIds: ["media-reaction-\(mediaReactions.count)"])
        }
        private func hexSHA256Fake(_ data: Data) -> String {
            SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        }
        func downloadMedia(
            accountRef: String,
            groupIdHex: String,
            messageIdHex: String,
            reference: MediaAttachmentReferenceFfi
        ) async throws -> MediaDownloadResultFfi {
            recordedStateLock.withLock {
                _downloadMediaCallCount += 1
                _downloadedMediaReferences.append(reference)
                _downloadedMediaMessageIds.append(messageIdHex)
            }
            if heldDownloadMessageId == nil || heldDownloadMessageId == messageIdHex {
                await mediaDownloadGate.passIfArmed()
            }
            try Task.checkCancellation()
            if blockedMediaMessageIds.contains(messageIdHex.lowercased()) {
                throw MarmotKitError.HeldForBlockedAccount
            }
            guard let download = mediaDownloadsByPlaintextSha256[reference.plaintextSha256] else {
                throw FakeMarmotRuntimeError.unused
            }
            return download
        }
        func uploadMedia(accountRef: String, groupIdHex: String, request: MediaUploadRequestFfi) async throws
            -> MediaUploadResultFfi
        {
            recordedStateLock.withLock {
                _uploadMediaCallCount += 1
                _uploadedMedia = UploadedMedia(groupIdHex: groupIdHex, request: request)
                _uploadedMediaRequests.append(UploadedMedia(groupIdHex: groupIdHex, request: request))
            }
            for attachment in request.attachments {
                await uploadReleaseGate.waitIfHeld(attachment.fileName)
            }
            let attachments = request.attachments.map { attachment in
                let sequence = recordedStateLock.withLock { () -> Int in
                    _uploadedAttachmentSequence += 1
                    return _uploadedAttachmentSequence
                }
                return MediaUploadAttachmentResultFfi(
                    // Real digests, like the core produces: the media disk cache verifies
                    // `plaintextSha256` against the bytes it reads back, so a placeholder here would
                    // make every cached outgoing attachment silently unreadable.
                    reference: MediaAttachmentReferenceFfi(
                        locators: [MediaLocatorFfi(kind: "blossom", value: "https://example.com/media-\(sequence)")],
                        ciphertextSha256: hexSHA256(Data("ciphertext-\(sequence)".utf8)),
                        plaintextSha256: hexSHA256(attachment.plaintext),
                        nonceHex: String(format: "%024x", sequence),
                        fileName: attachment.fileName,
                        mediaType: attachment.mediaType,
                        version: .v1,
                        sourceEpoch: 1,
                        dim: attachment.dim,
                        thumbhash: attachment.thumbhash
                    ),
                    encryptedSizeBytes: UInt64(attachment.plaintext.count + 16)
                )
            }
            return MediaUploadResultFfi(
                attachments: attachments,
                sent: request.send ? SendSummaryFfi(published: 1, messageIds: ["media"]) : nil
            )
        }
        func uploadMediaWithClientToken(
            accountRef: String,
            groupIdHex: String,
            request: MediaUploadRequestFfi,
            clientToken: String
        ) async throws -> MediaUploadSubmissionFfi {
            recordedStateLock.withLock {
                _tokenizedMediaSubmissions.append(
                    TokenizedMediaSubmission(
                        groupIdHex: groupIdHex,
                        request: request,
                        clientToken: clientToken
                    )
                )
                _sendMediaAttachmentsCallCount += request.send ? 1 : 0
            }
            let upload = try await uploadMedia(
                accountRef: accountRef,
                groupIdHex: groupIdHex,
                request: request
            )
            let references = upload.attachments.compactMap(\.reference)
            guard request.send else {
                return MediaUploadSubmissionFfi(upload: upload, acceptance: nil)
            }

            recordedStateLock.withLock {
                _sentMediaAttachments.append(
                    SentMediaAttachments(
                        groupIdHex: groupIdHex,
                        attachments: references,
                        caption: request.caption
                    )
                )
            }
            await messageActionGate.passIfArmed()
            if let sendMediaAttachmentsError {
                throw sendMediaAttachmentsError
            }
            let acceptance =
                localSendAcceptance
                ?? LocalSendAcceptanceFfi(clientToken: clientToken, messageIdHex: "media-\(clientToken)")
            let projected = timelineMessage(
                id: acceptance.messageIdHex,
                clientToken: acceptance.clientToken,
                direction: "outbound",
                groupIdHex: groupIdHex,
                sender: createdAccount?.accountIdHex ?? storedAccounts.first?.accountIdHex
                    ?? desktopAccount().accountIdHex,
                plaintext: request.caption ?? "",
                recordedAt: UInt64(max(0, messageDraftTimestamp)),
                media: references
            )
            recordedStateLock.withLock {
                var page =
                    timelinePagesByGroupId[groupIdHex]
                    ?? TimelinePageFfi(messages: [], hasMoreBefore: false, hasMoreAfter: false)
                page.messages.removeAll { $0.clientToken == acceptance.clientToken }
                page.messages.append(projected)
                timelinePagesByGroupId[groupIdHex] = page
            }
            return MediaUploadSubmissionFfi(upload: upload, acceptance: acceptance)
        }
        func uploadMediaFilesWithClientToken(
            accountRef: String,
            groupIdHex: String,
            request: MediaFileUploadRequestFfi,
            control: MediaFileTransferControlFfi,
            clientToken: String
        ) async throws -> MediaUploadSubmissionFfi {
            // Read now: the caller removes the source files once this returns, as with MDK.
            let attachments = try request.attachments.map { attachment in
                let plaintext = try Data(contentsOf: URL(fileURLWithPath: attachment.sourcePath))
                if let expectedSize = attachment.expectedSize, expectedSize != UInt64(plaintext.count) {
                    throw FakeMarmotRuntimeError.mediaUploadFailed
                }
                return MediaUploadAttachmentRequestFfi(
                    fileName: attachment.fileName,
                    mediaType: attachment.mediaType,
                    plaintext: plaintext,
                    dim: attachment.dim,
                    thumbhash: attachment.thumbhash
                )
            }
            recordedStateLock.withLock {
                _fileBackedMediaSubmissions.append(
                    FileBackedMediaSubmission(
                        groupIdHex: groupIdHex,
                        request: request,
                        plaintexts: attachments.map(\.plaintext),
                        clientToken: clientToken
                    )
                )
            }
            return try await uploadMediaWithClientToken(
                accountRef: accountRef,
                groupIdHex: groupIdHex,
                request: MediaUploadRequestFfi(
                    attachments: attachments,
                    caption: request.caption,
                    send: request.send,
                    blossomServer: request.blossomServer,
                    messageTags: request.messageTags
                ),
                clientToken: clientToken
            )
        }
        func releaseMediaDownloadGate() {
            mediaDownloadGate.release()
        }
    }

    struct UploadedMedia: Equatable {
        let groupIdHex: String
        let request: MediaUploadRequestFfi
    }
    struct TokenizedMediaSubmission: Equatable {
        let groupIdHex: String
        let request: MediaUploadRequestFfi
        let clientToken: String
    }
    struct StagedDraftAttachmentFile: Equatable {
        let groupIdHex: String
        let request: MessageDraftAttachmentFileRequestFfi
        /// What the source file held when the call read it.
        let plaintext: Data
    }
    struct FileBackedMediaSubmission: Equatable {
        let groupIdHex: String
        let request: MediaFileUploadRequestFfi
        /// What each source file held when the call read it.
        let plaintexts: [Data]
        let clientToken: String
    }
    struct SentMediaAttachments: Equatable {
        let groupIdHex: String
        let attachments: [MediaAttachmentReferenceFfi]
        let caption: String?

        var fileNames: [String] { attachments.map(\.fileName) }
    }
    /// Non-blocking release gate keyed by attachment file name, so a test can let uploads finish in a
    /// chosen order (the composer must still publish them in composer order). Unlike `BlockingFfiGate`
    /// this suspends rather than parking a cooperative thread, which matters when several stage-time
    /// uploads are in flight at once.
    actor UploadReleaseGate {
        private var waiters: [String: [CheckedContinuation<Void, Never>]] = [:]
        private var held: Set<String> = []

        func hold(_ fileNames: String...) {
            held.formUnion(fileNames)
        }

        func waitIfHeld(_ fileName: String) async {
            guard held.contains(fileName) else { return }
            await withCheckedContinuation { waiters[fileName, default: []].append($0) }
        }

        func release(_ fileName: String) {
            held.remove(fileName)
            for waiter in waiters.removeValue(forKey: fileName) ?? [] {
                waiter.resume()
            }
        }
    }
#endif
