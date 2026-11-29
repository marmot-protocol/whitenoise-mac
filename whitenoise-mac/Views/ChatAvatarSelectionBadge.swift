import SwiftUI

extension MessagesLayout {
    /// How far the selection badge hangs outside the avatar's leading edge, as the pin badge does on
    /// the trailing edge. The badge's center sits this far inside the avatar's leading edge.
    static let chatAvatarSelectionBadgeOffset: CGFloat = 4
    /// The selection badge's center, measured from the avatar's leading edge. Select All's mark is
    /// centered on the same x.
    static var chatAvatarSelectionBadgeCenter: CGFloat {
        chatAvatarPinBadgeSize / 2 - chatAvatarSelectionBadgeOffset
    }
}

/// The selection check as a corner badge on a row's avatar, bottom-leading, mirroring
/// `ChatAvatarPinBadge` on the bottom-trailing corner. Rows keep their normal geometry while picking
/// (no leading check column); the picked fill carries the state, the badge confirms it.
struct ChatAvatarSelectionBadge: View {
    let isSelected: Bool

    var body: some View {
        Group {
            if isSelected {
                Image(systemName: "checkmark.circle.fill")
                    .resizable()
                    .symbolRenderingMode(.palette)
                    .foregroundStyle(WNColor.fillContentPrimary, WNColor.fillPrimary)
            } else {
                Circle()
                    .strokeBorder(WNColor.backgroundContentTertiary, lineWidth: 1)
            }
        }
        .frame(width: MessagesLayout.chatAvatarPinBadgeSize, height: MessagesLayout.chatAvatarPinBadgeSize)
        .background {
            Circle().fill(WNColor.backgroundPrimary)
        }
        .offset(x: -MessagesLayout.chatAvatarSelectionBadgeOffset, y: MessagesLayout.chatAvatarSelectionBadgeOffset)
        .contentTransition(.symbolEffect(.replace))
        .accessibilityHidden(true)
    }
}

/// The badge for one chat, observing the picked set on its own so toggling one chat re-renders only
/// these badges, not the rows around them.
struct ChatAvatarSelectionIndicator: View {
    let model: ChatListSelectionViewModel
    let groupIdHex: String

    var body: some View {
        ChatAvatarSelectionBadge(isSelected: model.isSelected(groupIdHex))
    }
}

#Preview("ChatAvatarSelectionBadge") {
    HStack(spacing: 24) {
        ForEach([false, true], id: \.self) { selected in
            Circle()
                .fill(.quaternary)
                .frame(width: MessagesLayout.chatRowAvatarSize, height: MessagesLayout.chatRowAvatarSize)
                .overlay(alignment: .bottomLeading) {
                    ChatAvatarSelectionBadge(isSelected: selected)
                }
        }
    }
    .padding()
}
