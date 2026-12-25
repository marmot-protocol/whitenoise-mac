import Foundation
import MarmotKit
import Observation

@MainActor
@Observable
final class BlockedUsersViewModel {
    private(set) var revision: UInt64?
    private(set) var users: [BlockedUserFfi] = []
    private(set) var isLoaded = false
    private(set) var mutatingUserIDs: Set<String> = []
    private(set) var uncertainIntent: BlockedUserMutationIntent?
    private(set) var error: String?

    @ObservationIgnored private let accountRef: String
    @ObservationIgnored private let runtime: any MarmotRuntime
    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private var changeObserver: (@MainActor (Set<String>) async -> Void)?

    init(accountRef: String, runtime: any MarmotRuntime) {
        self.accountRef = accountRef
        self.runtime = runtime
    }

    func start() {
        stop()
        task = Task { [weak self] in await self?.observe() }
    }

    func stop() {
        task?.cancel()
        task = nil
    }

    func setChangeObserver(
        _ observer: (@MainActor (Set<String>) async -> Void)?
    ) async {
        changeObserver = observer
    }

    var blockedAccountIDs: Set<String> {
        Set(users.map { $0.publicKey.lowercased() })
    }

    /// Whether a block list has been read at all. Stays true across a later stream failure: the
    /// last confirmed list still stands.
    var isKnown: Bool { isLoaded || revision != nil }

    /// `blockedAccountIDs`, or nil before the first read, when anyone may be blocked. Whatever
    /// would fetch from a server a person chose waits for this (`MediaAutoDownloadPolicy`,
    /// `AvatarDemand`).
    var knownBlockedAccountIDs: Set<String>? { isKnown ? blockedAccountIDs : nil }

    /// What a window outside any one conversation sets for its avatars (`ContentView`, the
    /// Settings window): this account's blocked people, everyone while the list is unknown,
    /// and macOS Lockdown Mode when active.
    var mediaPolicy: MediaAutoDownloadPolicy {
        MediaAutoDownloadPolicy(
            blockedAccountIDs: blockedAccountIDs,
            isBlockListKnown: isKnown,
            isLockdownModeEnabled: LockdownModeMonitor.shared.isEnabled
        )
    }

    func isBlocked(accountID: String) -> Bool {
        // Preserve the last confirmed privacy decision if the live stream is temporarily
        // unavailable. Unknown state starts empty, but a transient read failure must not reveal
        // content from somebody already known to be blocked.
        blockedAccountIDs.contains(accountID.lowercased())
    }

    /// Whether `accountID`'s messages stay out of lists that gather text across chats (message
    /// search). Until the block list has been read anyone may be blocked, so everyone but the
    /// account itself is held, as `MediaAutoDownloadPolicy` holds their media; an unread list is
    /// never read as empty.
    func hidesMessageText(from accountID: String, selfAccountID: String) -> Bool {
        let normalized = accountID.lowercased()
        guard normalized != selfAccountID.lowercased() else { return false }
        return !isKnown || blockedAccountIDs.contains(normalized)
    }

    func canMutate(accountID: String) -> Bool {
        let normalized = accountID.lowercased()
        guard isLoaded, !mutatingUserIDs.contains(normalized) else { return false }
        guard let uncertainIntent else { return true }
        return uncertainIntent.accountID == normalized
    }

    func setBlocked(_ blocked: Bool, accountID: String) async {
        let normalized = accountID.lowercased()
        guard canMutate(accountID: normalized) else { return }
        if let uncertainIntent,
            uncertainIntent != BlockedUserMutationIntent(accountID: normalized, blocked: blocked)
        {
            return
        }
        mutatingUserIDs.insert(normalized)
        defer { mutatingUserIDs.remove(normalized) }
        do {
            if blocked {
                try await runtime.blockUser(accountRef: accountRef, userAccountIdHex: normalized)
            } else {
                try await runtime.unblockUser(accountRef: accountRef, userAccountIdHex: normalized)
            }
            users = try await FFIExecutor.run { [runtime, accountRef] in
                try runtime.getBlockedUsers(accountRef: accountRef)
            }
            isLoaded = true
            uncertainIntent = nil
            error = nil
            await changeObserver?(blockedAccountIDs)
        } catch is CancellationError {
            return
        } catch MarmotKitError.BlockPublicationUncertain {
            uncertainIntent = BlockedUserMutationIntent(accountID: normalized, blocked: blocked)
            error = L10n.string(
                "The block-list update could not be confirmed. Retry the same change to check its status."
            )
        } catch {
            self.error = UserFacingError.message(for: error)
        }
    }

    /// Follows the block list until `stop()`. MarmotKit ends a stream for good when it replaces the
    /// worker behind it, and a read can fail, so this keeps opening another.
    private func observe() async {
        var retry = StreamRetryDelay()
        while !Task.isCancelled {
            do {
                let subscription = try await FFIExecutor.run { [runtime, accountRef] in
                    try runtime.subscribeBlockedUsers(accountRef: accountRef)
                }
                try Task.checkCancellation()
                if let initial = runtime.blockedUsersSnapshot(subscription: subscription) {
                    await install(initial, reopening: true)
                    retry.reset()
                }
                while let replacement = try await runtime.nextBlockedUsersSnapshot(subscription: subscription) {
                    try Task.checkCancellation()
                    await install(replacement)
                }
            } catch {
                guard !Task.isCancelled else { return }
                if uncertainIntent == nil {
                    self.error = UserFacingError.message(for: error)
                }
            }
            guard !Task.isCancelled else { return }
            isLoaded = false
            try? await retry.wait()
        }
    }

    /// `reopening` accepts a stream's first snapshot whatever its revision: an unchanged list comes
    /// back with the revision already installed.
    private func install(_ snapshot: BlockListSnapshotFfi, reopening: Bool = false) async {
        guard reopening || revision == nil || snapshot.revision > revision! else { return }
        revision = snapshot.revision
        users = snapshot.users
        isLoaded = true
        if uncertainIntent == nil {
            error = nil
        }
        await changeObserver?(blockedAccountIDs)
    }
}

nonisolated struct BlockedUserMutationIntent: Equatable, Sendable {
    let accountID: String
    let blocked: Bool
}
