import Foundation

nonisolated enum ChatListOrdering {
    static func sorted(_ chatItems: [ChatItem], pinnedChatIds: Set<String> = []) -> [ChatItem] {
        chatItems.sorted { lhs, rhs in
            areInDisplayOrder(lhs, rhs, pinnedChatIds: pinnedChatIds)
        }
    }

    static func mostRecent(in chatItems: [ChatItem]) -> ChatItem? {
        chatItems.min { lhs, rhs in
            areInDisplayOrder(lhs, rhs)
        }
    }

    private static func areInDisplayOrder(
        _ lhs: ChatItem,
        _ rhs: ChatItem,
        pinnedChatIds: Set<String> = []
    ) -> Bool {
        let lhsPinned = pinnedChatIds.contains(lhs.id)
        let rhsPinned = pinnedChatIds.contains(rhs.id)
        if lhsPinned != rhsPinned { return lhsPinned }

        switch (lhs.updatedAt, rhs.updatedAt) {
        case (let left?, let right?) where left != right:
            return left > right
        case (_?, nil):
            return true
        case (nil, _?):
            return false
        default:
            return lhs.title.localizedCaseInsensitiveCompare(rhs.title) == .orderedAscending
        }
    }
}
