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

    @ObservationIgnored private let runtime: any MarmotRuntime
    private let blockedUsersModel: BlockedUsersViewModel?
    var blockedAccountIDs: Set<String> { blockedUsersModel?.blockedAccountIDs ?? [] }
    var hasKnownBlockList: Bool { blockedUsersModel?.isKnown ?? true }
    @ObservationIgnored private var subscriptionTask: Task<Void, Never>?
    @ObservationIgnored private var windowTask: Task<Void, Never>?
    @ObservationIgnored private var windowCommandTask: Task<Void, Never>?
    @ObservationIgnored private var activeWindowCommands: [UUID: Task<Void, Never>] = [:]
    @ObservationIgnored private var activePagingCommandID: UUID?
    @ObservationIgnored private var windowSubscription: ChatListWindowSubscription?
    @ObservationIgnored private var latestSnapshot: PresentedChatListSnapshotFfi?
    /// Bumped when Settings clears the account's avatar cache. Live chat-list subscriptions keep
    /// running across a cache wipe, so cancelling `subscriptionTask`/`windowTask` cannot fence an
    /// in-flight `AvatarAssetReads.read` started before the wipe from returning stale bytes into
    /// `avatarBytesByReference`.
    @ObservationIgnored private var avatarCacheClearEpoch: UInt64 = 0
    @ObservationIgnored private var snapshotObserver: (@MainActor (PresentedChatListSnapshotFfi) async -> Void)?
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
        guard subscriptionTask == nil, windowTask == nil else { return }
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
        cancelWindowCommands()
        windowSubscription = nil
    }

    private func cancelWindowCommands() {
        for task in activeWindowCommands.values {
            task.cancel()
        }
        activeWindowCommands.removeAll()
        windowCommandTask?.cancel()
        windowCommandTask = nil
        activePagingCommandID = nil
        isPaging = false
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

    /// Use the search window's own flags for rows it displays and the account projection for
    /// selected results outside that window. Both projections are already in memory.
    func archivedGroupIds(in window: [PresentedChatRowFfi], selectedIds: Set<String>) -> Set<String> {
        var archived = Set(window.lazy.filter(\.row.archived).map(\.row.groupIdHex))
        guard !selectedIds.isEmpty else { return archived }
        let offPage = selectedIds.subtracting(window.map(\.row.groupIdHex))
        if !offPage.isEmpty {
            for row in presentedRows where offPage.contains(row.row.groupIdHex) && row.row.archived {
                archived.insert(row.row.groupIdHex)
            }
        }
        return archived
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
        return ChatItem(
            presented: presented,
            activeAccountIdHex: account.accountIdHex,
            nickname: peerNickname,
            nicknames: nicknames,
            avatarPayload: AvatarAssetReads.drawablePayload(
                presented.avatarAsset?.reference.flatMap { avatarBytesByReference[$0] }),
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
            windowSubscription != nil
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
        guard
            let enqueued = enqueueWindowCommand({ subscription, sequence in
                try await subscription.page(
                    sequence: sequence,
                    direction: direction,
                    count: count
                )
            })
        else { return }
        isPaging = true
        activePagingCommandID = enqueued.id
        defer {
            if activePagingCommandID == enqueued.id {
                activePagingCommandID = nil
                isPaging = false
            }
        }
        await enqueued.task.value
    }

    @discardableResult
    private func enqueueWindowCommand(
        _ operation:
            @escaping @Sendable (ChatListWindowSubscription, UInt64) async throws
            -> ChatListWindowSnapshotFfi
    ) -> (id: UUID, task: Task<Void, Never>)? {
        guard let subscription = windowSubscription else { return nil }
        let commandID = UUID()
        let previous = windowCommandTask
        let command = Task { [weak self] in
            defer {
                if let self, let finished = self.activeWindowCommands.removeValue(forKey: commandID),
                    self.windowCommandTask == finished
                {
                    self.windowCommandTask = nil
                }
            }
            await previous?.value
            guard let self, !Task.isCancelled, self.windowSubscription === subscription,
                let sequence = self.windowSnapshot?.sequence
            else { return }
            do {
                let replacement = try await operation(subscription, sequence)
                guard !Task.isCancelled, self.windowSubscription === subscription else { return }
                await self.installWindow(replacement, for: subscription)
            } catch is CancellationError {
                return
            } catch MarmotKitError.ChatWindowStale {
                return
            } catch {
                guard !Task.isCancelled, self.windowSubscription === subscription else { return }
                self.error = .unavailable(UserFacingError.message(for: error))
            }
        }
        activeWindowCommands[commandID] = command
        windowCommandTask = command
        return (commandID, command)
    }

    private func runSubscription() async {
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
                try Task.checkCancellation()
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
                guard !Task.isCancelled else { return }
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
            var activeSubscription: ChatListWindowSubscription?
            do {
                let subscription = try await runtime.openChatListWindow(
                    accountRef: account.accountRef,
                    view: .chats,
                    initialRows: 50
                )
                try Task.checkCancellation()
                activeSubscription = subscription
                guard let initial = runtime.chatListWindowSnapshot(subscription: subscription) else {
                    throw CancellationError()
                }
                await installWindow(initial, for: subscription, reopening: true)
                try Task.checkCancellation()
                retryNanoseconds = 250_000_000
                let generation = initial.subscriptionGeneration
                while let replacement = try await runtime.nextChatListWindowSnapshot(subscription: subscription) {
                    try Task.checkCancellation()
                    guard replacement.subscriptionGeneration == generation else { break }
                    await installWindow(replacement, for: subscription)
                }
            } catch is CancellationError {
                if let activeSubscription, windowSubscription === activeSubscription {
                    cancelWindowCommands()
                    windowSubscription = nil
                }
                return
            } catch {
                // The complete presented list remains an authoritative fallback while a bounded
                // handle is reopening, so a window transport failure does not blank the inbox.
            }
            if let activeSubscription, windowSubscription === activeSubscription {
                cancelWindowCommands()
                windowSubscription = nil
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

    private func canInstallWindow(
        _ replacement: ChatListWindowSnapshotFfi,
        reopening: Bool
    ) -> Bool {
        if reopening {
            return true
        }
        guard let current = windowSnapshot else { return true }
        return current.subscriptionGeneration == replacement.subscriptionGeneration
            && replacement.sequence > current.sequence
    }

    private func missingAvatarReferences(for rows: [PresentedChatRowFfi]) -> [String] {
        AvatarAssetReads.readableReferences(
            rows.map(\.avatarAsset).filter { asset in
                guard let asset, let reference = asset.reference else { return false }
                guard let cached = avatarBytesByReference[reference] else { return true }
                return cached.contentRevision < asset.contentRevision
            }
        )
    }

    private func mergeAndPruneAvatarBytes(_ payloads: [String: AvatarBytesFfi]) {
        if !payloads.isEmpty {
            avatarBytesByReference.merge(payloads) { existing, candidate in
                candidate.contentRevision > existing.contentRevision ? candidate : existing
            }
        }
        var liveReferences = Set(AvatarAssetReads.readableReferences(presentedRows.map(\.avatarAsset)))
        if let windowRows = windowSnapshot?.rows {
            liveReferences.formUnion(AvatarAssetReads.readableReferences(windowRows.map(\.avatarAsset)))
        }
        // Every row reads this, so it is only written when a picture goes.
        if avatarBytesByReference.contains(where: { !liveReferences.contains($0.key) }) {
            avatarBytesByReference = avatarBytesByReference.filter { liveReferences.contains($0.key) }
        }
    }

    /// Drops cached avatar bytes after Settings clears MDK's durable avatar cache and fences any
    /// in-flight avatar reads that started before the wipe.
    func clearAvatarCacheBytes() {
        avatarCacheClearEpoch &+= 1
        avatarBytesByReference.removeAll()
    }

    private func installWindow(
        _ replacement: ChatListWindowSnapshotFfi,
        for subscription: ChatListWindowSubscription,
        reopening: Bool = false
    ) async {
        guard !Task.isCancelled,
            reopening || windowSubscription === subscription,
            canInstallWindow(replacement, reopening: reopening)
        else { return }
        // Re-read when the core's content revision moves, not only when the reference is new: a
        // `.stale` picture and its refreshed replacement share one reference.
        let missingReferences = missingAvatarReferences(for: replacement.rows)
        var fetchedPayloads: [String: AvatarBytesFfi] = [:]
        if !missingReferences.isEmpty {
            let cacheEpoch = avatarCacheClearEpoch
            do {
                let readPayloads = try await AvatarAssetReads.read(
                    runtime: runtime,
                    accountRef: account.accountRef,
                    references: missingReferences
                )
                if avatarCacheClearEpoch == cacheEpoch {
                    fetchedPayloads = readPayloads
                }
            } catch is CancellationError {
                return
            } catch {
                // Remote URL/placeholder presentation remains available for this replacement.
            }
        }
        guard !Task.isCancelled,
            reopening || windowSubscription === subscription,
            canInstallWindow(replacement, reopening: reopening)
        else { return }
        if reopening {
            windowSubscription = subscription
        }
        windowSnapshot = replacement
        mergeAndPruneAvatarBytes(fetchedPayloads)
        isLoading = false
        error = nil
    }

    private func install(_ snapshot: PresentedChatListSnapshotFfi) async {
        guard !Task.isCancelled else { return }
        let missingReferences = missingAvatarReferences(for: snapshot.rows)
        let payloads: [String: AvatarBytesFfi]
        if missingReferences.isEmpty {
            payloads = [:]
        } else {
            let cacheEpoch = avatarCacheClearEpoch
            do {
                let readPayloads = try await AvatarAssetReads.read(
                    runtime: runtime,
                    accountRef: account.accountRef,
                    references: missingReferences
                )
                payloads = avatarCacheClearEpoch == cacheEpoch ? readPayloads : [:]
            } catch is CancellationError {
                return
            } catch {
                payloads = [:]
            }
        }
        guard !Task.isCancelled else { return }
        latestSnapshot = snapshot
        presentedRows = snapshot.rows
        mergeAndPruneAvatarBytes(payloads)
        error = nil
        isLoading = false
        if let snapshotObserver {
            await snapshotObserver(snapshot)
        }
    }
}
