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

nonisolated struct MediaAutoDownloadPolicy: Hashable, Sendable {
    /// The chat is an invitation still waiting for Accept or Decline.
    var isPendingInvitation = false
    /// Lowercased hex account ids the account has blocked.
    var blockedAccountIDs: Set<String> = []
    /// False until the account's block list has loaded (`BlockedUsersViewModel.knownBlockedAccountIDs`).
    /// Until then anyone may be blocked, and a fetch made meanwhile cannot be taken back.
    var isBlockListKnown = true

    /// No restriction: what an accepted chat with no blocked members gets.
    static let unrestricted = MediaAutoDownloadPolicy()

    func allowsAutomaticDownload(senderAccountIdHex: String, isOutgoing: Bool) -> Bool {
        if isPendingInvitation { return false }
        if isOutgoing { return true }
        return !mayBeBlocked(senderAccountIdHex)
    }

    /// Whether `accountIdHex` is blocked, or may be because the block list has not loaded yet.
    func mayBeBlocked(_ accountIdHex: String) -> Bool {
        !isBlockListKnown || blockedAccountIDs.contains(accountIdHex.lowercased())
    }
}
