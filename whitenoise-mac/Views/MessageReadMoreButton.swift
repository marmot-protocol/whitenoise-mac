import SwiftUI

/// The last line of a collapsed long message (`MessageBodyCollapse`): opens the message in place,
/// as White Noise for iOS does. It points down because the message grows downward from where it is.
struct MessageReadMoreButton: View {
    let polarity: MessageBubblePolarity
    /// A transparent copy of the bubble's footer, so the pinned time and delivery marker share this
    /// line instead of covering the label (`MessageBubble.inlineMetadataSpacer`).
    var trailingMetadata: Text?
    let action: () -> Void

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 0) {
            Button(action: action) {
                HStack(alignment: .firstTextBaseline, spacing: 4) {
                    Text(L10n.string("Read more"))
                    Image(systemName: "chevron.down")
                        .imageScale(.small)
                        .accessibilityHidden(true)
                }
                .font(MessageTypography.bodySemibold)
                .foregroundStyle(polarity.content)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .pointerStyle(.link)
            .accessibilityIdentifier("message.readMore")
            if let trailingMetadata {
                trailingMetadata
                    .lineLimit(1)
                    .accessibilityHidden(true)
            }
        }
    }
}

#Preview("Read more") {
    VStack(alignment: .leading, spacing: 16) {
        MessageReadMoreButton(polarity: .received, trailingMetadata: Text(verbatim: "  12:34")) {}
            .padding(12)
            .background(MessageBubblePolarity.received.fill, in: .rect(cornerRadius: 14))
        MessageReadMoreButton(polarity: .sent) {}
            .padding(12)
            .background(MessageBubblePolarity.sent.fill, in: .rect(cornerRadius: 14))
    }
    .padding()
}
