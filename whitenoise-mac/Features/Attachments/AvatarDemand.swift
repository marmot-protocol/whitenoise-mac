//
//  AvatarDemand.swift
//  whitenoise-mac
//
//  Which avatars the app may ask MDK to fetch.
//

import MarmotKit

/// The avatars a surface shows, and which of them the app must not ask MDK to fetch.
///
/// Asking is what fetches: MDK leaves a pending invitation's avatars, a blocked peer's picture and
/// a blocked member's own picture alone until the host passes their target to
/// `requestAvatarAssets`, and from then on treats that source as approved and keeps it fresh. Whoever
/// chose those pictures would learn this Mac's address from the fetch, so the app asks only for
/// what the user chose to see. A held avatar is still read: MDK may already hold its bytes.
nonisolated struct AvatarDemand: Equatable {
    /// Every avatar on the surface, held or not.
    private(set) var assets: [AvatarAssetFfi] = []
    /// Targets in `assets` the app must not ask MDK to fetch.
    private(set) var heldTargets: Set<String> = []

    /// The avatars of an open conversation: its header and the people in its transcript. A pending
    /// invitation whose pictures the user has not loaded holds all of them.
    ///
    /// `blockedAccountIDs` is nil until the block list has loaded
    /// (`BlockedUsersViewModel.knownBlockedAccountIDs`); until then every person's picture is held.
    static func conversation(
        _ snapshot: ConversationWindowSnapshotFfi,
        isHeldInvitation: Bool,
        blockedAccountIDs: Set<String>?
    ) -> AvatarDemand {
        var demand = AvatarDemand()
        for identity in snapshot.identities {
            demand.addMember(
                identity.avatarAsset, accountIdHex: identity.accountIdHex, blockedAccountIDs: blockedAccountIDs)
        }
        demand.addChat(
            snapshot.header.avatarAsset, presentation: snapshot.header.selected, blockedAccountIDs: blockedAccountIDs)
        if isHeldInvitation {
            demand.heldTargets.formUnion(demand.assets.map(\.target))
        }
        return demand
    }

    /// A chat's own avatar (its chat-list row or conversation header), held while it is the
    /// picture of a peer the account blocked, or may have (`blockedAccountIDs` nil).
    mutating func addChat(
        _ asset: AvatarAssetFfi?, presentation: ConversationPresentationFfi, blockedAccountIDs: Set<String>?
    ) {
        guard let asset else { return }
        assets.append(asset)
        let isPeerPicture = presentation.avatarSource == .peerProfile || presentation.avatarSource == .peerFallback
        if isPeerPicture, Self.mayBeBlocked(presentation.peerId, among: blockedAccountIDs) {
            heldTargets.insert(asset.target)
        }
    }

    /// A member's own avatar, held while the account has blocked them, or may have
    /// (`blockedAccountIDs` nil).
    mutating func addMember(_ asset: AvatarAssetFfi?, accountIdHex: String, blockedAccountIDs: Set<String>?) {
        guard let asset else { return }
        assets.append(asset)
        if Self.mayBeBlocked(accountIdHex, among: blockedAccountIDs) {
            heldTargets.insert(asset.target)
        }
    }

    private static func mayBeBlocked(_ accountIdHex: String?, among blockedAccountIDs: Set<String>?) -> Bool {
        guard let blockedAccountIDs else { return true }
        return accountIdHex.map { blockedAccountIDs.contains($0.lowercased()) } ?? false
    }

    mutating func append(_ other: AvatarDemand) {
        assets += other.assets
        heldTargets.formUnion(other.heldTargets)
    }
}
