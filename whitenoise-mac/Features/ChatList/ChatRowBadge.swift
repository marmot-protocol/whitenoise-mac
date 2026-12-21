import Foundation

/// Which unread signals a chat-list row draws in its trailing badge slot.
nonisolated enum ChatRowBadge {
    /// Whether the row draws its unread count (and the mention badge beside it).
    ///
    /// An ended group draws neither: the row already reads "Group ended" where the last message
    /// would go, nothing in it can be answered, and the app's Unread filter leaves it out
    /// (`ChatItem.belongsToLeft`). Whether MDK also drops its unread from the account and Dock
    /// badges is not verified here. A group that is still `.ending` keeps its count, beside its
    /// "Ending" capsule. A row you left or were removed from keeps its count on purpose, as on iOS:
    /// its messages up to then are still yours to read, even though it also sits under Left.
    static func showsUnread(for chat: ChatItem) -> Bool {
        chat.hasUnread && chat.lifecycle != .ended
    }

    /// Whether a menu offers Mark as Unread / Clear Unread for the chat.
    ///
    /// Not on an ended group: `showsUnread` hides its dot and the Unread list leaves it out, so a
    /// mark would show up nowhere and the action would look broken. A reminder set before the group
    /// ended still gets Clear Unread, so it can be taken off.
    static func offersUnreadToggle(for chat: ChatItem) -> Bool {
        chat.lifecycle != .ended || chat.manuallyMarkedUnread
    }
}
