//
//  MediaAutoDownloadPolicy.swift
//  whitenoise-mac
//
//  Whether a message's media may download (and so be decoded) on its own as it scrolls into view.
//  Accepted chats keep doing that. An invitation the account has not accepted never does, and
//  neither does anything from someone the account has blocked: a stranger must not be able to
//  make this Mac fetch and parse their bytes before anyone chose to look. Their media waits for
//  a click on Download.
//

import Foundation
import MarmotKit

nonisolated struct MediaAutoDownloadPolicy: Hashable, Sendable {
    /// The chat is an invitation still waiting for Accept or Decline.
    var isPendingInvitation = false
    /// Lowercased hex account ids the account has blocked.
    var blockedAccountIDs: Set<String> = []
    /// False until the account's block list has loaded (`BlockedUsersViewModel.knownBlockedAccountIDs`).
    /// Until then anyone may be blocked, and a fetch made meanwhile cannot be taken back.
    var isBlockListKnown = true
    /// Per-category automatic download permission from `AttachmentPolicyController.effectivePermission`.
    /// Defaults to all-allowed for `.unrestricted` contexts (such as an explicit full-screen gallery open).
    var automaticPermission = AttachmentAutomaticPermissionFfi(
        images: true, videos: true, audio: true, files: true
    )
    /// True while macOS Lockdown Mode is active: nothing downloads or decodes automatically until
    /// explicitly tapped/clicked (matching White Noise for iOS, #1313).
    var isLockdownModeEnabled = false

    /// No restriction: what an accepted chat with no blocked members gets.
    static let unrestricted = MediaAutoDownloadPolicy()

    /// Returns a copy with all automatic media categories enabled while preserving pending-invitation
    /// and blocked-sender holds (used for explicit full-screen gallery paging).
    var allowingAllCategories: MediaAutoDownloadPolicy {
        var copy = self
        copy.automaticPermission = AttachmentAutomaticPermissionFfi(
            images: true, videos: true, audio: true, files: true
        )
        return copy
    }

    func allowsAutomaticDownload(senderAccountIdHex: String, isOutgoing: Bool) -> Bool {
        if isLockdownModeEnabled { return false }
        if isPendingInvitation { return false }
        if isOutgoing { return true }
        return !mayBeBlocked(senderAccountIdHex)
    }

    func allowsAutomaticDownload(
        for attachment: MessageMediaAttachment,
        senderAccountIdHex: String,
        isOutgoing: Bool
    ) -> Bool {
        guard allowsAutomaticDownload(senderAccountIdHex: senderAccountIdHex, isOutgoing: isOutgoing) else {
            return false
        }
        switch attachment.kind {
        case .image: return automaticPermission.images
        case .video: return automaticPermission.videos
        case .audio: return automaticPermission.audio
        case .file: return automaticPermission.files
        }
    }

    /// Whether `accountIdHex` is blocked, or may be because the block list has not loaded yet.
    func mayBeBlocked(_ accountIdHex: String) -> Bool {
        !isBlockListKnown || blockedAccountIDs.contains(accountIdHex.lowercased())
    }
}
