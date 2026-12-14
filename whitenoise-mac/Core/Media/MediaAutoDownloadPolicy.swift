//
//  MediaAutoDownloadPolicy.swift
//  whitenoise-mac
//
//  Whether a message's media may download (and so be decoded) on its own as it scrolls into view.
//  Accepted chats keep doing that. An invitation the account has not accepted never does, and
//  neither does anything from someone the account has blocked: a stranger must not be able to
//  make this Mac fetch and parse their bytes before anyone chose to look. Their media waits for
//  a click on Download. On top of that, each attachment category (images, videos, audio, files)
//  loads on its own only while the account's automatic-download permission allows it
//  (`AttachmentPolicyController.effectivePermission`), so turning automatic downloads off stops
//  the on-screen start too.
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
    /// The attachment categories that may start downloading on their own as they scroll into view:
    /// the account's effective automatic permission. Everything else waits for a click on Download.
    var automaticCategories = AttachmentAutomaticPermissionFfi(images: true, videos: true, audio: true, files: true)

    /// No restriction: what an accepted chat with no blocked members gets.
    static let unrestricted = MediaAutoDownloadPolicy()

    func allowsAutomaticDownload(senderAccountIdHex: String, isOutgoing: Bool) -> Bool {
        if isPendingInvitation { return false }
        if isOutgoing { return true }
        return !mayBeBlocked(senderAccountIdHex)
    }

    /// Whether an attachment of `kind` may start downloading without a click. A GIF is an image.
    func allowsAutomaticDownload(of kind: MessageMediaKind) -> Bool {
        switch kind {
        case .image: automaticCategories.images
        case .video: automaticCategories.videos
        case .audio: automaticCategories.audio
        case .file: automaticCategories.files
        }
    }

    /// This policy, with automatic downloads limited to the categories `permission` allows.
    func restrictingAutomaticCategories(to permission: AttachmentAutomaticPermissionFfi) -> MediaAutoDownloadPolicy {
        var policy = self
        policy.automaticCategories = permission
        return policy
    }

    /// Whether `accountIdHex` is blocked, or may be because the block list has not loaded yet.
    func mayBeBlocked(_ accountIdHex: String) -> Bool {
        !isBlockListKnown || blockedAccountIDs.contains(accountIdHex.lowercased())
    }
}
