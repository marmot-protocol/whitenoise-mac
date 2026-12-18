import Foundation

/// Which unread signals a chat-list row draws in its trailing badge slot.
nonisolated enum ChatRowBadge {
    /// Whether the row draws its unread count (and the mention badge beside it).
    ///
    /// An ended group draws neither: the row already reads "Group ended" where the last message
    /// would go, nothing in it can be answered, and MDK leaves it out of the Unread list and the
    /// account and Dock badges, so a count here would be the only place still asking for it. A
    /// group that is still `.ending` keeps its count, beside its "Ending" capsule.
    static func showsUnread(for chat: ChatItem) -> Bool {
        chat.hasUnread && chat.lifecycle != .ended
    }
}
