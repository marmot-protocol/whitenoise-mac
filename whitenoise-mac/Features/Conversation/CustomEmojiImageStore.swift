import AppKit
import Foundation
import MarmotKit
import Observation

/// The decoded images behind one conversation's NIP-30 custom emoji, for message text and for
/// reactions alike.
///
/// A message's emoji image is one of its own attachments, so its reference is in hand. A
/// reaction's is the attachment of the kind-7 that `ConversationReactionFfi.reactionMessageIdHex`
/// names, which MarmotKit 0.15's `reactionAttachment` resolves with one bounded local read. Either
/// way the bytes come through `downloadMedia` under the shared attachment-download cap, and keep
/// their media epoch secret, so they stay decryptable after the group advances.
///
/// The media disk cache is read, never written: an emoji image is small and lives in memory for
/// as long as the conversation does. Writing would need the purge fencing `WorkspaceState` keeps
/// for ordinary attachments, without which a download finishing after Settings cleared the cache
/// (or the account was removed) would put the bytes back.
@MainActor
@Observable
final class CustomEmojiImageStore {
    /// Decoded images, keyed by `key(for:)`.
    private(set) var images: [String: NSImage] = [:]
    /// Keys with no image to draw right now: the bytes are not an image (final), or a download
    /// failed and is waiting to be retried. Their shortcode shows as the literal `:shortcode:`.
    private(set) var unavailable: Set<String> = []
    /// Reaction kind-7 id → the image attachment `reactionAttachment` resolved for it.
    private(set) var reactionReferences: [String: MediaAttachmentReferenceFfi] = [:]
    /// Reaction kind-7 ids MDK holds no image for. A built-in shortcode among them draws the
    /// bundled image, as on iOS; any other stays its literal `:shortcode:`.
    private(set) var reactionsWithoutArtwork: Set<String> = []

    /// Large enough for the bubble-free single-emoji treatment (`CustomEmojiSticker`, 112 pt) at
    /// 2x; inline text uses far less.
    static let maxPixelSize: CGFloat = 224
    /// How long a reaction id MDK had no artwork for is left alone before it is looked up again.
    /// The kind-7 and its media can project a moment apart, so a miss is not final, but a
    /// transcript full of them must not re-read on every scroll.
    static let unresolvedReactionRetryInterval: TimeInterval = 30
    /// Waits before each retry of a failed download; once they are spent the image is given up.
    /// The attachment has no tile or Download action of its own (it draws as text), so this is
    /// its only way back from a timeout or a relay hiccup.
    nonisolated static let defaultRetryDelays: [Duration] = [.seconds(15), .seconds(60), .seconds(240)]

    @ObservationIgnored private let accountId: String
    @ObservationIgnored private let accountRef: String
    @ObservationIgnored private let groupIdHex: String
    @ObservationIgnored private let runtime: any MarmotRuntime
    @ObservationIgnored private let diskCache: MessageMediaDiskCache
    @ObservationIgnored private let limiter: MediaAttachmentDownloadLimiter
    @ObservationIgnored private let retryDelays: [Duration]
    @ObservationIgnored private let now: () -> Date
    /// Monotonic ownership tokens for `loading`, `downloads`, `retries`, and `reactionLookup`.
    /// Cancelling a task in `cancelAll()` or `adopt(_:plaintextSha256:)` is asynchronous: the
    /// store drops the dictionary entry immediately so a subsequent `load` or `loadReactions` can
    /// register a replacement before the cancelled task unwinds its `defer` block or resumes past
    /// an `await`. Checking `Task.isCancelled` alone cannot stop an unwinding task from clearing
    /// or overwriting the replacement's state; each task compares its token before mutating or
    /// cleaning up.
    @ObservationIgnored private var nextTaskToken: UInt64 = 0
    @ObservationIgnored private var loading: [String: (token: UInt64, task: Task<Void, Never>)] = [:]
    @ObservationIgnored private var downloads: [String: (token: UInt64, task: Task<MediaDownloadResultFfi, Error>)] =
        [:]
    @ObservationIgnored private var retries: [String: (token: UInt64, task: Task<Void, Never>)] = [:]
    @ObservationIgnored private var attempts: [String: Int] = [:]
    @ObservationIgnored private var permanentlyFailed: Set<String> = []
    /// `(key, messageIdHex)` pairs MDK refused with `HeldForBlockedAccount`. Kept separate from
    /// `permanentlyFailed` so the blocked message does not retry in the background while another
    /// unblocked message carrying the same emoji digest can still load it, and unblocking recovers.
    @ObservationIgnored private var heldLoads: Set<String> = []
    @ObservationIgnored private var heldKeys: Set<String> = []
    /// In-flight message id per digest key, plus alternate `(reference, messageIdHex)` candidates
    /// that requested the same digest while a load (possibly for a blocked message) was in flight.
    @ObservationIgnored private var inFlightMessageIdByKey: [String: String] = [:]
    @ObservationIgnored private var pendingCandidatesByKey:
        [String: [(reference: MediaAttachmentReferenceFfi, messageIdHex: String)]] = [:]
    @ObservationIgnored private var pendingReactionIds: Set<String> = []
    @ObservationIgnored private var inFlightReactionId: String?
    @ObservationIgnored private var unresolvedReactionIds: [String: Date] = [:]
    @ObservationIgnored private var reactionLookup: (token: UInt64, task: Task<Void, Never>)?
    /// Reaction kind-7 id → who sent it, from the attachment MDK resolved. This device's own
    /// sends record no sender: their image is always drawn.
    @ObservationIgnored private var reactionSenders: [String: String] = [:]
    /// Whose reaction images may download on their own, as of the latest `loadReactions`.
    @ObservationIgnored private var reactionPolicy = MediaAutoDownloadPolicy.unrestricted
    /// Image key → the reaction it was loaded for, so a retry asks the current policy again.
    @ObservationIgnored private var reactionIdsByKey: [String: String] = [:]

    init(
        accountId: String,
        accountRef: String,
        groupIdHex: String,
        runtime: any MarmotRuntime,
        diskCache: MessageMediaDiskCache = .shared,
        limiter: MediaAttachmentDownloadLimiter = .shared,
        retryDelays: [Duration] = defaultRetryDelays,
        now: @escaping () -> Date = Date.init
    ) {
        self.accountId = accountId
        self.accountRef = accountRef
        self.groupIdHex = groupIdHex
        self.runtime = runtime
        self.diskCache = diskCache
        self.limiter = limiter
        self.retryDelays = retryDelays
        self.now = now
    }

    nonisolated static func key(for reference: MediaAttachmentReferenceFfi) -> String {
        reference.plaintextSha256.lowercased()
    }

    func image(for reference: MediaAttachmentReferenceFfi) -> NSImage? {
        images[Self.key(for: reference)]
    }

    /// No image to draw now, nor one loading: show the literal `:shortcode:`.
    func isUnavailable(_ reference: MediaAttachmentReferenceFfi) -> Bool {
        unavailable.contains(Self.key(for: reference))
    }

    /// The image for a reaction, once its kind-7's attachment has been resolved and loaded, or
    /// the built-in of that name when the reaction carries no image.
    func reactionImage(for reaction: MessageReaction) -> NSImage? {
        guard let shortcode = reaction.customEmojiShortcode, let messageIdHex = reaction.reactionMessageIdHex
        else { return nil }
        // Until its own image decodes, a built-in shortcode keeps the bundled glyph rather than
        // flipping back to text while a late-found image downloads.
        if let reference = reactionReferences[messageIdHex] {
            return image(for: reference) ?? CustomEmojiBuiltinImages.image(for: shortcode)
        }
        guard reactionsWithoutArtwork.contains(messageIdHex) else { return nil }
        return CustomEmojiBuiltinImages.image(for: shortcode)
    }

    /// The image for a reaction this device is still sending: the one it is uploading, when this
    /// chat already drew it, else the built-in it is. Nothing is fetched for it.
    func pendingReactionImage(for emoji: CustomEmojiSendable) -> NSImage? {
        if let image = images[emoji.plaintextSha256] { return image }
        guard case .builtin(let builtin) = emoji.artwork else { return nil }
        return CustomEmojiBuiltinImages.image(for: builtin.shortcode)
    }

    /// Names the image this device attached to its own reaction, under the ids MDK returned for
    /// it. Right after the send MDK may not link the kind-7 to its image yet, and a miss is only
    /// looked up again after `unresolvedReactionRetryInterval`.
    func recordOwnReaction(messageIds: [String], reference: MediaAttachmentReferenceFfi) {
        let validIds = messageIds.filter { !$0.isEmpty }
        for messageIdHex in validIds {
            reactionReferences[messageIdHex] = reference
            reactionsWithoutArtwork.remove(messageIdHex)
            unresolvedReactionIds[messageIdHex] = nil
            pendingReactionIds.remove(messageIdHex)
        }
        guard let messageIdHex = validIds.first else { return }
        load(reference, messageIdHex: messageIdHex)
    }

    /// Starts loading `reference` unless it is loaded, loading, waiting to retry, or given up.
    func load(_ reference: MediaAttachmentReferenceFfi, messageIdHex: String) {
        let key = Self.key(for: reference)
        let loadID = Self.heldLoadID(key: key, messageIdHex: messageIdHex)
        guard images[key] == nil, !heldLoads.contains(loadID) else { return }
        if loading[key] != nil {
            // If another message with the same digest requests a load while an earlier one
            // (which may belong to a blocked sender) is in flight, queue it as a fallback so a
            // `HeldForBlockedAccount` refusal on the first message does not stall this one.
            let normalized = messageIdHex.lowercased()
            if inFlightMessageIdByKey[key] != normalized {
                var queue = pendingCandidatesByKey[key] ?? []
                if !queue.contains(where: { $0.messageIdHex.lowercased() == normalized }) {
                    queue.append((reference: reference, messageIdHex: messageIdHex))
                    pendingCandidatesByKey[key] = queue
                }
            }
            return
        }
        if unavailable.contains(key) {
            // A different message sharing this digest can still load if the previous block was only
            // because another message's sender was blocked.
            guard heldKeys.contains(key), !permanentlyFailed.contains(key) else { return }
            unavailable.remove(key)
            heldKeys.remove(key)
        }
        // A built-in's bytes ship in the bundle, and the digest proves the attachment is exactly
        // them: draw it now rather than after a disk read and a Blossom round trip.
        if let builtin = CustomEmojiBuiltinImages.image(plaintextSha256: key) {
            images[key] = builtin
            return
        }
        let token = issueTaskToken()
        inFlightMessageIdByKey[key] = messageIdHex.lowercased()
        loading[key] = (
            token: token,
            task: Task { [weak self] in
                await self?.fetch(reference, messageIdHex: messageIdHex, key: key, token: token)
            }
        )
    }

    /// Releases any `HeldForBlockedAccount` hold recorded for `messageIdHex` (for example after the
    /// user unblocks its sender) so body emoji and picker entries recover without restarting the chat.
    func releaseHold(forMessageIdHex messageIdHex: String) {
        let suffix = "|\(messageIdHex.lowercased())"
        var releasedKeys: Set<String> = []
        for loadID in heldLoads where loadID.hasSuffix(suffix) {
            if let separator = loadID.firstIndex(of: "|") {
                releasedKeys.insert(String(loadID[..<separator]))
            }
        }
        guard !releasedKeys.isEmpty else { return }
        heldLoads = heldLoads.filter { !$0.hasSuffix(suffix) }
        for key in releasedKeys {
            let prefix = "\(key)|"
            if !heldLoads.contains(where: { $0.hasPrefix(prefix) }) {
                heldKeys.remove(key)
            }
            if !permanentlyFailed.contains(key) {
                unavailable.remove(key)
            }
        }
    }

    /// Clears all `HeldForBlockedAccount` holds (for example when the account's block list shrinks).
    func clearBlockedHolds() {
        guard !heldLoads.isEmpty || !heldKeys.isEmpty else { return }
        let keysToRelease = heldKeys
        heldLoads.removeAll()
        heldKeys.removeAll()
        for key in keysToRelease where !permanentlyFailed.contains(key) {
            unavailable.remove(key)
        }
    }

    private nonisolated static func heldLoadID(key: String, messageIdHex: String) -> String {
        "\(key)|\(messageIdHex.lowercased())"
    }

    /// Draws `plaintext` for every attachment with this digest, with no download: the bytes of an
    /// emoji this device just uploaded. MDK serves a sender's own attachment locally only once the
    /// message is confirmed, and `downloadMedia` would fetch it back from the server, so without
    /// this the sent message shows its literal `:shortcode:` until a retry.
    func adopt(_ plaintext: Data, plaintextSha256: String) async {
        let key = plaintextSha256.lowercased()
        guard images[key] == nil else { return }
        let payload = DownloadedMediaPayload(id: "custom-emoji-\(UUID().uuidString)", data: plaintext)
        guard let loaded = await RemoteImageLoader.shared.image(for: payload, maxPixelSize: Self.maxPixelSize),
            !Task.isCancelled,
            images[key] == nil
        else { return }
        loading.removeValue(forKey: key)?.task.cancel()
        inFlightMessageIdByKey[key] = nil
        pendingCandidatesByKey[key] = nil
        downloads.removeValue(forKey: key)?.task.cancel()
        retries.removeValue(forKey: key)?.task.cancel()
        attempts[key] = nil
        permanentlyFailed.remove(key)
        heldKeys.remove(key)
        unavailable.remove(key)
        images[key] = loaded.nsImage
    }

    /// Stops every download, retry and lookup. The conversation is going away, or its account is.
    func cancelAll() {
        for entry in loading.values { entry.task.cancel() }
        for entry in downloads.values { entry.task.cancel() }
        for entry in retries.values { entry.task.cancel() }
        reactionLookup?.task.cancel()
        loading.removeAll()
        inFlightMessageIdByKey.removeAll()
        pendingCandidatesByKey.removeAll()
        downloads.removeAll()
        retries.removeAll()
        reactionLookup = nil
        pendingReactionIds.removeAll()
        inFlightReactionId = nil
        heldLoads.removeAll()
        heldKeys.removeAll()
        // A download cut short is not a failure: let the next `load` start over.
        unavailable.formIntersection(permanentlyFailed)
    }

    /// Resolves each custom-emoji reaction's image through `reactionAttachment`, then loads it
    /// unless `policy` holds its sender's media back (a blocked sender's, a pending invitation's).
    func loadReactions(_ reactions: [MessageReaction], policy: MediaAutoDownloadPolicy) {
        reactionPolicy = policy
        guard !policy.isLockdownModeEnabled else { return }
        for reaction in reactions {
            guard reaction.customEmojiShortcode != nil, let messageIdHex = reaction.reactionMessageIdHex else {
                continue
            }
            if let reference = reactionReferences[messageIdHex] {
                loadReactionImage(reference, reactionMessageIdHex: messageIdHex)
            } else if let missedAt = unresolvedReactionIds[messageIdHex],
                now().timeIntervalSince(missedAt) < Self.unresolvedReactionRetryInterval
            {
                continue
            } else if messageIdHex == inFlightReactionId {
                continue
            } else {
                pendingReactionIds.insert(messageIdHex)
            }
        }
        guard !pendingReactionIds.isEmpty, reactionLookup == nil else { return }
        let token = issueTaskToken()
        reactionLookup = (
            token: token,
            task: Task { [weak self] in
                await self?.resolvePendingReactions(token: token)
            }
        )
    }

    private func loadReactionImage(_ reference: MediaAttachmentReferenceFfi, reactionMessageIdHex: String) {
        guard reactionMayDownload(reactionMessageIdHex) else { return }
        let key = Self.key(for: reference)
        reactionIdsByKey[key] = reactionMessageIdHex
        // If this reaction was previously held during a block race and the policy now allows its
        // sender (e.g. after unblocking), let it load.
        let loadID = Self.heldLoadID(key: key, messageIdHex: reactionMessageIdHex)
        if heldLoads.remove(loadID) != nil, heldKeys.remove(key) != nil, !permanentlyFailed.contains(key) {
            unavailable.remove(key)
        }
        load(reference, messageIdHex: reactionMessageIdHex)
    }

    /// Whether the reaction's sender is one whose images may download on their own now.
    private func reactionMayDownload(_ reactionMessageIdHex: String) -> Bool {
        guard !reactionPolicy.isLockdownModeEnabled else { return false }
        guard let sender = reactionSenders[reactionMessageIdHex] else { return true }
        return reactionPolicy.allowsAutomaticDownload(senderAccountIdHex: sender, isOutgoing: false)
    }

    private func issueTaskToken() -> UInt64 {
        nextTaskToken &+= 1
        return nextTaskToken
    }

    /// Reads each requested reaction's artwork, one at a time, until none is left waiting. Ids
    /// requested while a read is in flight are picked up by the next pass.
    private func resolvePendingReactions(token: UInt64) async {
        defer {
            if reactionLookup?.token == token {
                reactionLookup = nil
                inFlightReactionId = nil
            }
        }
        while !Task.isCancelled, reactionLookup?.token == token, let reactionMessageIdHex = pendingReactionIds.first {
            pendingReactionIds.remove(reactionMessageIdHex)
            guard reactionReferences[reactionMessageIdHex] == nil else { continue }
            inFlightReactionId = reactionMessageIdHex
            let entry: AttachmentEntryFfi?
            do {
                entry = try await runtime.reactionAttachment(
                    accountRef: accountRef, groupIdHex: groupIdHex, reactionMessageIdHex: reactionMessageIdHex)
            } catch {
                guard !Task.isCancelled, reactionLookup?.token == token else { return }
                inFlightReactionId = nil
                unresolvedReactionIds[reactionMessageIdHex] = now()
                continue
            }
            guard !Task.isCancelled, reactionLookup?.token == token else { return }
            inFlightReactionId = nil
            // Recorded by this device's own send while the read was in flight.
            guard reactionReferences[reactionMessageIdHex] == nil else { continue }
            if let reference = Self.reactionReference(entry, reactionMessageIdHex: reactionMessageIdHex) {
                unresolvedReactionIds[reactionMessageIdHex] = nil
                reactionsWithoutArtwork.remove(reactionMessageIdHex)
                reactionReferences[reactionMessageIdHex] = reference
                reactionSenders[reactionMessageIdHex] = entry?.sender
                loadReactionImage(reference, reactionMessageIdHex: reactionMessageIdHex)
            } else {
                unresolvedReactionIds[reactionMessageIdHex] = now()
                reactionsWithoutArtwork.insert(reactionMessageIdHex)
            }
        }
    }

    /// The loadable image MDK resolved for a reaction: an accepted image attachment of that same
    /// kind-7. Anything else (no entry, another event's slot, a rejected or non-image attachment)
    /// counts as no artwork: the built-in of that name, or else the literal shortcode.
    nonisolated static func reactionReference(
        _ entry: AttachmentEntryFfi?, reactionMessageIdHex: String
    ) -> MediaAttachmentReferenceFfi? {
        guard let entry, entry.messageIdHex.caseInsensitiveCompare(reactionMessageIdHex) == .orderedSame,
            entry.category == .image,
            case .accepted(_, let reference) = entry.attachment,
            reference.mediaType.lowercased().hasPrefix("image/")
        else { return nil }
        return reference
    }

    private func fetch(
        _ reference: MediaAttachmentReferenceFfi,
        messageIdHex: String,
        key: String,
        token: UInt64
    ) async {
        var nextCandidate: (reference: MediaAttachmentReferenceFfi, messageIdHex: String)?
        defer {
            if loading[key]?.token == token {
                loading[key] = nil
                inFlightMessageIdByKey[key] = nil
            }
            if let nextCandidate {
                load(nextCandidate.reference, messageIdHex: nextCandidate.messageIdHex)
            }
        }
        guard !Task.isCancelled, loading[key]?.token == token else { return }
        let cacheKey = MessageMediaDiskCacheKey(accountId: accountId, groupIdHex: groupIdHex, reference: reference)
        let cached = await diskCache.cachedDownload(for: cacheKey)
        guard !Task.isCancelled, loading[key]?.token == token else { return }
        let payload: DownloadedMediaPayload
        if let cached {
            payload = cached.payload
        } else {
            let download = startDownload(reference, messageIdHex: messageIdHex, key: key)
            do {
                // The timeout waits on the download rather than holding its permit, so a timed-out
                // FFI call keeps its slot until it actually returns.
                let result = try await withMediaAttachmentDownloadTimeout { try await download.task.value }
                if downloads[key]?.token == download.token { downloads[key] = nil }
                guard !Task.isCancelled, loading[key]?.token == token else { return }
                payload = DownloadedMediaPayload(id: "custom-emoji-\(UUID().uuidString)", data: result.plaintext)
            } catch is CancellationError {
                if downloads[key]?.token == download.token { downloads[key] = nil }
                return
            } catch MarmotKitError.HeldForBlockedAccount {
                if downloads[key]?.token == download.token { downloads[key] = nil }
                guard !Task.isCancelled, loading[key]?.token == token else { return }
                // MDK refused the fetch because this message's sender is blocked. Record this
                // message as held without scheduling retries; if an unblocked message queued for
                // the same digest while this fetch was in flight, try it next.
                if images[key] == nil {
                    heldLoads.insert(Self.heldLoadID(key: key, messageIdHex: messageIdHex))
                    if var queue = pendingCandidatesByKey[key], !queue.isEmpty {
                        nextCandidate = queue.removeFirst()
                        pendingCandidatesByKey[key] = queue.isEmpty ? nil : queue
                    } else {
                        heldKeys.insert(key)
                        unavailable.insert(key)
                    }
                }
                return
            } catch {
                if downloads[key]?.token == download.token { downloads[key] = nil }
                guard !Task.isCancelled, loading[key]?.token == token else { return }
                scheduleRetry(reference, messageIdHex: messageIdHex, key: key)
                return
            }
        }
        guard !Task.isCancelled, loading[key]?.token == token else { return }
        guard
            let loaded = await RemoteImageLoader.shared.image(for: payload, maxPixelSize: Self.maxPixelSize)
        else {
            // `RemoteImageLoader` returns nil on cancellation too; never permanently fail a valid
            // custom emoji just because the conversation stopped mid-decode.
            guard !Task.isCancelled, loading[key]?.token == token, images[key] == nil else { return }
            pendingCandidatesByKey[key] = nil
            permanentlyFailed.insert(key)
            unavailable.insert(key)
            return
        }
        guard !Task.isCancelled, loading[key]?.token == token else { return }
        pendingCandidatesByKey[key] = nil
        attempts[key] = nil
        images[key] = loaded.nsImage
    }

    private func startDownload(
        _ reference: MediaAttachmentReferenceFfi,
        messageIdHex: String,
        key: String
    ) -> (token: UInt64, task: Task<MediaDownloadResultFfi, Error>) {
        if let existing = downloads[key], !existing.task.isCancelled { return existing }
        let token = issueTaskToken()
        let task = Task.detached(priority: .userInitiated) {
            [runtime, accountRef, groupIdHex, messageIdHex, limiter] in
            try await limiter.withPermit {
                try await runtime.downloadMedia(
                    accountRef: accountRef,
                    groupIdHex: groupIdHex,
                    messageIdHex: messageIdHex,
                    reference: reference
                )
            }
        }
        let entry = (token: token, task: task)
        downloads[key] = entry
        return entry
    }

    /// Shows the literal shortcode while the next attempt waits, then tries again; gives up once
    /// `retryDelays` is spent.
    private func scheduleRetry(
        _ reference: MediaAttachmentReferenceFfi,
        messageIdHex: String,
        key: String
    ) {
        // Adopted while this download was failing: there is an image to draw.
        guard images[key] == nil else { return }
        unavailable.insert(key)
        let attempt = attempts[key, default: 0]
        guard attempt < retryDelays.count else {
            permanentlyFailed.insert(key)
            return
        }
        attempts[key] = attempt + 1
        let delay = retryDelays[attempt]
        let token = issueTaskToken()
        retries[key]?.task.cancel()
        retries[key] = (
            token: token,
            task: Task { [weak self] in
                try? await Task.sleep(for: delay)
                guard !Task.isCancelled, let self, self.retries[key]?.token == token else { return }
                self.retries[key] = nil
                self.unavailable.remove(key)
                // Blocked (or the chat turned into a held one) while the retry waited: no fetch.
                if let reactionID = self.reactionIdsByKey[key], !self.reactionMayDownload(reactionID) { return }
                self.load(reference, messageIdHex: messageIdHex)
            }
        )
    }
}
