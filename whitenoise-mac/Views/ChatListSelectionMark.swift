import SwiftUI

/// Select All's mark. Rows show `ChatAvatarSelectionBadge` on the avatar instead, so picking never
/// moves a row's avatar or narrows its title.
struct ChatListSelectionMark: View {
    let isSelected: Bool
    /// Select All's mixed state: some chats selected, not all.
    var isPartial = false

    /// The mark's fixed width, so Select All can center it over the rows' avatar badges.
    static let width: CGFloat = 20

    var body: some View {
        Group {
            if isPartial {
                Image(systemName: "minus.circle.fill")
                    .symbolRenderingMode(.palette)
                    .foregroundStyle(WNColor.fillContentPrimary, WNColor.fillPrimary)
            } else if isSelected {
                Image(systemName: "checkmark.circle.fill")
                    .symbolRenderingMode(.palette)
                    .foregroundStyle(WNColor.fillContentPrimary, WNColor.fillPrimary)
            } else {
                Image(systemName: "circle")
                    .foregroundStyle(WNColor.backgroundContentTertiary)
            }
        }
        .font(.body)
        .frame(width: Self.width)
        .contentTransition(.symbolEffect(.replace))
        .accessibilityHidden(true)
    }
}

#Preview("ChatListSelectionMark") {
    HStack(spacing: 12) {
        ChatListSelectionMark(isSelected: false)
        ChatListSelectionMark(isSelected: true)
        ChatListSelectionMark(isSelected: false, isPartial: true)
    }
    .padding()
}
