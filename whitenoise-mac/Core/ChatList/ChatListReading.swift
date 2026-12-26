import Foundation
import MarmotKit

/// One complete chat list from MDK, and what tells the older of two. A re-read takes its time, so it can land
/// after a live list that MDK read later.
nonisolated struct ChatListReading {
    let snapshot: PresentedChatListSnapshotFfi
    let account: AccountItem
    /// When a re-read was asked for, or a live list arrived.
    let askedAt: ContinuousClock.Instant

    /// MDK's revision rises whenever a chat comes, goes or is renamed, so an older list never takes a chat
    /// away. What it does not count, such as previews, unread counts and pins, goes by time. That can be the
    /// wrong way round when a re-read and a live list cross, until the next live list, which MDK then sends.
    /// The last live list can be handed over again, and is no newer than itself.
    func isNewer(than other: ChatListReading) -> Bool {
        let version = snapshot.presentationVersion
        let otherVersion = other.snapshot.presentationVersion
        if version.accountStoreEpoch == otherVersion.accountStoreEpoch, version.revision != otherVersion.revision {
            return version.revision > otherVersion.revision
        }
        return askedAt > other.askedAt
    }
}
