import Foundation
import MarmotKit
import Observation

enum ChatListFeatureError: Equatable {
    case unavailable(String)
}

/// Screen projection for one account's chat list. MarmotKit owns title/avatar/preview
/// selection; the host applies only private, device-local nickname overlays.
@MainActor
@Observable
final class ChatListViewModel {
    let account: AccountItem
    private(set) var presentedRows: [PresentedChatRowFfi] = []
    private(set) var avatarBytesByReference: [String: AvatarBytesFfi] = [:]
    private(set) var windowSnapshot: ChatListWindowSnapshotFfi?
    private(set) var isLoading = false
    private(set) var isPaging = false
    private(set) var error: ChatListFeatureError?

    private struct RequestedAvatarKey: Equatable {
        let availability: AvatarAvailabilityFfi
        let contentRevision: UInt64
    }

    @ObservationIgnored private let runtime: any MarmotRuntime
    private let blockedUsersModel: BlockedUsersViewModel?
    @ObservationIgnored private var subscriptionTask: Task<Void, Never>?
    @ObservationIgnored private var windowTask: Task<Void, Never>?
    @ObservationIgnored private var windowCommandTask: Task<Void, Never>?
    @ObservationIgnored private var windowSubscription: ChatListWindowSubscription?
    @ObservationIgnored private var latestSnapshot: PresentedChatListSnapshotFfi?
    @ObservationIgnored private var snapshotObserver: (@MainActor (PresentedChatListSnapshotFfi) async -> Void)?
    /// Last `(availability, contentRevision)` already demanded via `requestAvatarAssets` per
    /// target, so the full-list and windowed subscriptions do not duplicate requests for the same
    /// missing/stale asset while still re-requesting once a later revision turns stale.
    @ObservationIgnored private var requestedAvatarKeys: [String: RequestedAvatarKey] = [:]
    /// Group id → the peer a direct chat this account left was with. MDK presents such a chat
    /// with no `peerId` and titles it `.unnamedGroup`, so `chatItems(for:nicknames:)` names it from this
    /// instead. Defaults to nobody; the shell (`whitenoise_macApp`) installs a closure reading
    /// `WorkspaceState.rememberedDirectPeersByAccount`, an observed property — a row built through
    /// it re-renders when the backfill or a snapshot records that chat's peer.
    @ObservationIgnored var rememberedDirectPeer: @MainActor (String) -> RememberedDirectPeer? = { _ in nil }
    /// Group id → the roster the workspace has read for it, or nil when none is cached. An unnamed
    /// `.group` row takes its remembered peer only when this shows nobody else left in it — a
    /// direct chat the other person left — so a real unnamed group is never named after one
    /// person. Installed by the shell over `WorkspaceState.groupMemberDetailsCache`, which is
    /// observed: the row re-renders named once that roster lands.
    @ObservationIgnored var cachedRoster: @MainActor (String) -> [GroupMemberDetailsFfi]? = { _ in nil }

    init(
        account: AccountItem,
        runtime: any MarmotRuntime,
        blockedUsersModel: BlockedUsersViewModel? = nil
    ) {
        self.account = account
        self.runtime = runtime
        self.blockedUsersModel = blockedUsersModel
    }

    func start() {
        guard subscriptionTask == nil else { return }
        isLoading = presentedRows.isEmpty
        subscriptionTask = Task { [weak self] in
            await self?.runSubscription()
        }
        windowTask = Task { [weak self] in
            await self?.runWindowSubscription()
        }
    }

    func stop() {
        subscriptionTask?.cancel()
        subscriptionTask = nil
        windowTask?.cancel()
        windowTask = nil
        windowCommandTask?.cancel()
        windowCommandTask = nil
        windowSubscription = nil
        requestedAvatarKeys.removeAll()
    }

    func setSnapshotObserver(
        _ observer: (@MainActor (PresentedChatListSnapshotFfi) async -> Void)?
    ) async {
        snapshotObserver = observer
        if let latestSnapshot, let observer {
            await observer(latestSnapshot)
        }
    }

    /// `mentionNames` maps a group id to the names its preview's `@npub1…` mentions resolve to.
    /// It is asked only for rows that mention someone, so a list with no mentions reads no roster.
    func chats(
        view: ChatListViewFfi,
        nicknames: ContactNicknames,
        useWindow: Bool = true,
        mentionNames: (String) -> MarkdownMentionNames = { _ in [:] }
    ) -> [ChatItem] {
        let sourceRows =
            view == .chats && useWindow
            ? windowSnapshot?.rows ?? presentedRows
            : presentedRows
        return
            sourceRows
            .filter { presented in
                switch view {
                case .chats, .unread:
                    !presented.row.archived
                case .archived:
                    presented.row.archived
                case .left:
                    true
                }
            }
            .map { presented in
                chatItem(
                    for: presented,
                    nicknames: nicknames,
                    mentionNames: presented.previewMentionsAnyone ? mentionNames(presented.row.groupIdHex) : [:]
                )
            }
            .filter { chat in
                // Each tab draws exactly what MDK's view of the same name holds (and iOS's tab of
                // the same name shows): Select All and every bulk action read MDK's view, so a row
                // drawn here but missing there would be selectable and then dropped. A chat that
                // is both archived and left is filed under Left only, and Unread leaves out
                // pending invites.
                switch view {
                case .chats:
                    !chat.belongsToLeft
                case .unread:
                    !chat.belongsToLeft && !chat.pendingConfirmation && (chat.hasUnread || chat.manuallyMarkedUnread)
                case .archived:
                    !chat.belongsToLeft
                case .left:
                    chat.belongsToLeft
                }
            }
    }

    /// The Invites tab: what MDK's `.chats` view narrowed to `PendingInvite` holds, the query that
    /// tab's Select All and bulk actions read. Drawn from the whole list, not the inbox window, so
    /// an invite paged out of the inbox is still listed.
    func pendingInvites(
        nicknames: ContactNicknames,
        mentionNames: (String) -> MarkdownMentionNames = { _ in [:] }
    ) -> [ChatItem] {
        chats(view: .chats, nicknames: nicknames, useWindow: false, mentionNames: mentionNames)
            .filter(\.pendingConfirmation)
    }

    /// Every chat this account has archived, left ones included. The Left tab lists archived chats
    /// beside active ones and offers Unarchive for them, so it cannot read the flag off the
    /// Archived tab, which leaves left chats out.
    var archivedGroupIds: Set<String> {
        Set(presentedRows.lazy.filter(\.row.archived).map(\.row.groupIdHex))
    }

    /// Rows another window drew (search results), as the sidebar draws them. MDK already applied
    /// the view, so nothing is filtered here.
    func chatItems(
        for rows: [PresentedChatRowFfi],
        nicknames: ContactNicknames,
        mentionNames: (String) -> MarkdownMentionNames = { _ in [:] }
    ) -> [ChatItem] {
        rows.map { presented in
            chatItem(
                for: presented,
                nicknames: nicknames,
                mentionNames: presented.previewMentionsAnyone ? mentionNames(presented.row.groupIdHex) : [:]
            )
        }
    }

    /// The presented row for one chat, archived or not, when this account's list carries it.
    func presentedRow(groupIdHex: String) -> PresentedChatRowFfi? {
        presentedRows.first { $0.row.groupIdHex == groupIdHex }
    }

    /// One chat as the sidebar draws it, wherever it sits in the list — for surfaces outside the
    /// list that name a chat (Manage Storage), so they pick up renames, nicknames and avatars as
    /// the list does.
    func chatItem(groupIdHex: String, nicknames: ContactNicknames) -> ChatItem? {
        presentedRow(groupIdHex: groupIdHex).map { chatItem(for: $0, nicknames: nicknames) }
    }

    private func chatItem(
        for presented: PresentedChatRowFfi,
        nicknames: ContactNicknames,
        mentionNames: MarkdownMentionNames = [:]
    ) -> ChatItem {
        let departedPeer = ChatItem.departedDirectPeer(
            of: presented,
            remembered: rememberedDirectPeer,
            cachedRoster: cachedRoster
        )
        let peerId = presented.presentation.peerId?.nilIfBlank ?? departedPeer?.accountIdHex
        let peerNickname = peerId.flatMap {
            nicknames.nickname(forContactAccountIdHex: $0)
        }
        let senderNickname: String?
        if let sender = presented.row.lastMessage?.sender {
            senderNickname = nicknames.nickname(forContactAccountIdHex: sender)
        } else {
            senderNickname = nil
        }
        return ChatItem(
            presented: presented,
            activeAccountIdHex: account.accountIdHex,
            nickname: peerNickname,
            lastSenderNickname: senderNickname,
            avatarBytes: presented.avatarAsset?.reference.flatMap { avatarBytesByReference[$0] },
            isBlockedDirectPeer: peerId.map {
                blockedUsersModel?.isBlocked(accountID: $0) == true
            } ?? false,
            mentionNames: mentionNames,
            departedPeer: departedPeer
        )
    }

    func setVisibleWindowAnchor(groupIdHex: String) {
        guard let snapshot = windowSnapshot,
            snapshot.rows.contains(where: { $0.row.groupIdHex == groupIdHex }),
            let windowSubscription
        else { return }
        if case .retained(let current, _) = snapshot.anchor, current == groupIdHex { return }
        enqueueWindowCommand { subscription, sequence in
            try await subscription.setVisibleAnchor(
                sequence: sequence,
                groupIdHex: groupIdHex
            )
        }
    }

    func pageWindow(_ direction: ChatListPageDirectionFfi, count: UInt32 = 50) async {
        guard !isPaging, let snapshot = windowSnapshot else { return }
        if direction == .forward, !snapshot.hasMoreAfter { return }
        if direction == .backward, !snapshot.hasMoreBefore { return }
        isPaging = true
        defer { isPaging = false }
        let command = enqueueWindowCommand { subscription, sequence in
            try await subscription.page(
                sequence: sequence,
                direction: direction,
                count: count
            )
        }
        await command?.value
    }

    @discardableResult
    private func enqueueWindowCommand(
        _ operation:
            @escaping @Sendable (ChatListWindowSubscription, UInt64) async throws
            -> ChatListWindowSnapshotFfi
    ) -> Task<Void, Never>? {
        guard let subscription = windowSubscription else { return nil }
        let previous = windowCommandTask
        let command = Task { [weak self] in
            await previous?.value
            guard let self, !Task.isCancelled, self.windowSubscription === subscription,
                let sequence = self.windowSnapshot?.sequence
            else { return }
            do {
                let replacement = try await operation(subscription, sequence)
                guard !Task.isCancelled, self.windowSubscription === subscription else { return }
                await self.installWindow(replacement)
            } catch is CancellationError {
                return
            } catch MarmotKitError.ChatWindowStale {
                return
            } catch {
                self.error = .unavailable(UserFacingError.message(for: error))
            }
        }
        windowCommandTask = command
        return command
    }

    private func runSubscription() async {
        defer {
            if Task.isCancelled {
                subscriptionTask = nil
            }
        }

        var retryNanoseconds: UInt64 = 250_000_000
        while !Task.isCancelled {
            do {
                let subscription = try await runtime.openPresentedChatList(
                    accountRef: account.accountRef,
                    includeArchived: true
                )
                try Task.checkCancellation()
                let initialSnapshot = try await FFIExecutor.run { [runtime] in
                    runtime.presentedChatListSubscriptionSnapshot(subscription: subscription)
                }
                guard let initial = initialSnapshot else {
                    throw CancellationError()
                }
                await install(initial.snapshot)
                var generation = initial.subscriptionGeneration
                var sequence = initial.sequence
                var storeEpoch = initial.snapshot.presentationVersion.accountStoreEpoch
                retryNanoseconds = 250_000_000

                while let update = try await runtime.nextPresentedChatListUpdate(subscription: subscription) {
                    try Task.checkCancellation()
                    guard update.subscriptionGeneration == generation,
                        update.snapshot.presentationVersion.accountStoreEpoch == storeEpoch
                    else {
                        generation = update.subscriptionGeneration
                        storeEpoch = update.snapshot.presentationVersion.accountStoreEpoch
                        break
                    }
                    guard update.sequence > sequence else { continue }
                    sequence = update.sequence
                    await install(update.snapshot)
                }
            } catch is CancellationError {
                return
            } catch {
                if presentedRows.isEmpty {
                    self.error = .unavailable(UserFacingError.message(for: error))
                }
                isLoading = false
            }

            guard !Task.isCancelled else { return }
            do {
                try await Task.sleep(nanoseconds: retryNanoseconds)
            } catch {
                return
            }
            retryNanoseconds = min(retryNanoseconds * 2, 4_000_000_000)
        }
    }

    private func runWindowSubscription() async {
        var retryNanoseconds: UInt64 = 250_000_000
        while !Task.isCancelled {
            do {
                let subscription = try await runtime.openChatListWindow(
                    accountRef: account.accountRef,
                    view: .chats,
                    initialRows: 50
                )
                try Task.checkCancellation()
                windowSubscription = subscription
                guard let initial = runtime.chatListWindowSnapshot(subscription: subscription) else {
                    throw CancellationError()
                }
                await installWindow(initial, reopening: true)
                retryNanoseconds = 250_000_000
                let generation = initial.subscriptionGeneration
                while let replacement = try await runtime.nextChatListWindowSnapshot(subscription: subscription) {
                    try Task.checkCancellation()
                    guard replacement.subscriptionGeneration == generation else { break }
                    await installWindow(replacement)
                }
            } catch is CancellationError {
                return
            } catch {
                // The complete presented list remains an authoritative fallback while a bounded
                // handle is reopening, so a window transport failure does not blank the inbox.
            }
            windowSubscription = nil
            guard !Task.isCancelled else { return }
            do {
                try await Task.sleep(nanoseconds: retryNanoseconds)
            } catch {
                return
            }
            retryNanoseconds = min(retryNanoseconds * 2, 4_000_000_000)
        }
    }

    private func installWindow(
        _ replacement: ChatListWindowSnapshotFfi,
        reopening: Bool = false
    ) async {
        if let current = windowSnapshot {
            guard
                reopening
                    || (current.subscriptionGeneration == replacement.subscriptionGeneration
                        && replacement.sequence >= current.sequence)
            else { return }
        }
        // Re-read when the core's content revision moves, not only when the reference is new: a
        // `.stale` picture and its refreshed replacement share one reference.
        let missingReferences = AvatarAssetReads.readableReferences(
            replacement.rows.map(\.avatarAsset).filter { asset in
                guard let reference = asset?.reference else { return false }
                return avatarBytesByReference[reference]?.contentRevision != asset?.contentRevision
            }
        )
        if !missingReferences.isEmpty {
            do {
                let payloads = try await AvatarAssetReads.read(
                    runtime: runtime,
                    accountRef: account.accountRef,
                    references: missingReferences
                )
                avatarBytesByReference.merge(payloads) { _, latest in latest }
            } catch is CancellationError {
                return
            } catch {
                // Remote URL/placeholder presentation remains available for this replacement.
            }
        }
        windowSnapshot = replacement
        isLoading = false
        error = nil
        await requestUnrequestedAvatars(in: replacement.rows)
    }

    private func install(_ snapshot: PresentedChatListSnapshotFfi) async {
        let readyReferences = AvatarAssetReads.readableReferences(snapshot.rows.map(\.avatarAsset))
        if readyReferences.isEmpty {
            avatarBytesByReference = [:]
        } else {
            do {
                avatarBytesByReference = try await AvatarAssetReads.read(
                    runtime: runtime,
                    accountRef: account.accountRef,
                    references: readyReferences
                )
            } catch is CancellationError {
                return
            } catch {
                avatarBytesByReference = [:]
            }
        }
        latestSnapshot = snapshot
        presentedRows = snapshot.rows
        error = nil
        isLoading = false
        if let snapshotObserver {
            await snapshotObserver(snapshot)
        }
        await requestUnrequestedAvatars(in: snapshot.rows)
    }

    /// Registers visible demand for row avatars the core has not acquired yet so newly linked
    /// chats fetch their pictures without waiting for the user to open each conversation.
    private func requestUnrequestedAvatars(in rows: [PresentedChatRowFfi]) async {
        var targetsByKey: [String: RequestedAvatarKey] = [:]
        for asset in rows.compactMap(\.avatarAsset) where AvatarAssetReads.needsRequest(asset) {
            let key = RequestedAvatarKey(
                availability: asset.availability,
                contentRevision: asset.contentRevision
            )
            guard requestedAvatarKeys[asset.target] != key else { continue }
            requestedAvatarKeys[asset.target] = key
            targetsByKey[asset.target] = key
        }
        guard !targetsByKey.isEmpty else { return }

        var returnedAssets: [AvatarAssetFfi] = []
        let batches = AvatarAssetReads.batches(targetsByKey.keys.sorted())
        for (index, batch) in batches.enumerated() {
            do {
                returnedAssets += try await runtime.requestAvatarAssets(
                    accountRef: account.accountRef,
                    targets: batch
                )
                try Task.checkCancellation()
            } catch is CancellationError {
                for remaining in batches[index...] {
                    for target in remaining { requestedAvatarKeys[target] = nil }
                }
                return
            } catch {
                for target in batch { requestedAvatarKeys[target] = nil }
            }
        }

        let readable = AvatarAssetReads.readableReferences(
            returnedAssets.filter { asset in
                guard let reference = asset.reference else { return false }
                return avatarBytesByReference[reference]?.contentRevision != asset.contentRevision
            }
        )
        guard !readable.isEmpty else { return }
        do {
            let payloads = try await AvatarAssetReads.read(
                runtime: runtime,
                accountRef: account.accountRef,
                references: readable
            )
            avatarBytesByReference.merge(payloads) { _, latest in latest }
        } catch is CancellationError {
            return
        } catch {
            // Remote URL/placeholder presentation remains available until the next snapshot.
        }
    }
}
