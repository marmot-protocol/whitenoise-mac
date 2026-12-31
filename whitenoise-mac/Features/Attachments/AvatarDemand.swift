//
//  AvatarDemand.swift
//  whitenoise-mac
//
//  Which avatars the app may ask MDK to fetch.
//

import MarmotKit

/// Bulk demand from conversation snapshots. Read retained bytes even under a local
/// hold. Visible remote avatars can separately ask MDK to evaluate automatic policy.
/// Only an individual load button can register explicit demand.
nonisolated struct AvatarDemand: Equatable {
    /// Every avatar on the surface, held or not.
    private(set) var assets: [AvatarAssetFfi] = []
    /// Targets in `assets` the app must not ask MDK to fetch.
    private(set) var heldTargets: Set<String> = []

    /// A pending invitation or Lockdown Mode suppresses demand for the whole snapshot.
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
    private mutating func addChat(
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
    private mutating func addMember(_ asset: AvatarAssetFfi?, accountIdHex: String, blockedAccountIDs: Set<String>?) {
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
}
