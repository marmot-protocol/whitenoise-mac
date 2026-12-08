import Foundation
import Observation
import SwiftUI

/// What the download gestures finished so far have to show for themselves, rendered by
/// `MediaDownloadToast` in the window's bottom-leading corner.
///
/// It carries the saved files and a failure count rather than a rendered sentence: the toast
/// localizes through the injected `\.locale`, so a language switch while it is up re-renders it,
/// and its Show in Finder button reveals the files themselves.
nonisolated struct MediaDownloadNotice: Identifiable, Equatable {
    let id: UUID
    let savedFileURLs: [URL]
    let failedCount: Int
    /// Every chat a failure in this notice came from, in the order they failed.
    let failedChatIds: [String]
    /// How to name the chat the failures came from, when they all came from one chat that has a
    /// name to give. A download can fail after the user has moved to another chat, so the notice
    /// says which one it was.
    let failedChat: ChatConfirmationSubject?

    var savedCount: Int { savedFileURLs.count }
    var hasFailures: Bool { failedCount > 0 }
}

/// The transient outcome of attachment downloads: what was saved, with Show in Finder, and what
/// could not be, naming the chat.
///
/// Every download entry point — the hover strip, the right-click menu and the image gallery —
/// reports here, whatever chat is selected by the time the gesture finishes. Owned by
/// `AccountScope`, so an account switch discards a notice about the previous account's chats.
@MainActor
@Observable
final class MediaDownloadNoticesViewModel {
    static let displayDuration: Duration = .seconds(4)

    private(set) var notice: MediaDownloadNotice?

    /// Report one finished gesture, folding it into a notice that is still up.
    ///
    /// Downloads on different messages run concurrently, so a second gesture can finish while the
    /// first one's notice is still on screen. Replacing what is there would report one file when
    /// two were saved, and Show in Finder would reveal only one, so the files and failures add —
    /// the notice describes everything it has had time to tell the user about. The toast owns its
    /// own dismissal timer, which restarts because the value changed.
    ///
    /// - Parameters:
    ///   - chatId: The chat the downloaded message belongs to.
    ///   - chat: How to name that chat, or `nil` when it has no name to give.
    func report(_ result: MediaDownloadResult, chatId: String, chat: ChatConfirmationSubject?) {
        guard result.savedCount > 0 || result.hasFailures else { return }
        let showing = notice
        var failedChatIds = showing?.failedChatIds ?? []
        var failedChat = showing?.failedChat
        if result.hasFailures, !failedChatIds.contains(chatId) {
            failedChatIds.append(chatId)
            failedChat = failedChatIds.count == 1 ? chat : nil
        }
        notice = MediaDownloadNotice(
            id: UUID(),
            savedFileURLs: (showing?.savedFileURLs ?? []) + result.savedFileURLs,
            failedCount: (showing?.failedCount ?? 0) + result.failedCount,
            failedChatIds: failedChatIds,
            failedChat: failedChat
        )
    }

    func dismissNotice(_ id: MediaDownloadNotice.ID) {
        guard notice?.id == id else { return }
        notice = nil
    }
}

nonisolated extension ChatConfirmationSubject {
    /// The line a download notice uses to say which chat a failure came from, or `nil` when the
    /// chat has no name to give: a stand-in reads as noise in a sentence, so the line is dropped.
    func downloadFailureLocation(locale: Locale) -> String? {
        switch self {
        case .namedGroup(let name):
            String(format: L10n.string("In “%@”", locale: locale), PeerDisplayText.templateFragment(name))
        case .directChat(let peerName):
            String(
                format: L10n.string("In your chat with %@", locale: locale),
                PeerDisplayText.templateFragment(peerName))
        case .unnamedGroup, .unnamedChat:
            nil
        }
    }
}

extension EnvironmentValues {
    /// The signed-in account's download notices, so every download entry point in the window
    /// reports to the one toast. `nil` with no account, and in previews.
    @Entry var mediaDownloadNotices: MediaDownloadNoticesViewModel?
}
