import SwiftUI

/// A message's details: a fitted read-only sheet like Edit History (M-9, M-31), with the message
/// text directly on the sheet and scrolling once it is long.
struct MessageInfoSheet: View {
    @Environment(\.dismiss) private var dismiss
    let message: MessageItem

    static let width: CGFloat = 420
    static let maximumScrollHeight: CGFloat = 440

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(L10n.string("Message Info"))
                .font(.title3.weight(.semibold))
                .foregroundStyle(WNColor.textPrimary)
                .accessibilityAddTraits(.isHeader)
                .padding(.horizontal, 20)
                .padding(.top, 20)

            FittedSheetScrollView(maximumHeight: Self.maximumScrollHeight) {
                VStack(alignment: .leading, spacing: 16) {
                    Grid(alignment: .leading, horizontalSpacing: 18, verticalSpacing: 10) {
                        MessageInfoRow(title: L10n.string("From"), value: message.senderName)
                        MessageInfoRow(
                            title: L10n.string("Sent"),
                            value: DisplayText.messageDateTime(for: message.sentAt)
                        )
                        // Message Info gives the absolute expiry behind the footer's countdown.
                        if message.hasFiniteRetentionExpiry, let expiresAt = message.retentionExpiresAt {
                            MessageInfoRow(
                                title: L10n.string("Expires"),
                                value: DisplayText.messageDateTime(
                                    for: Date(timeIntervalSince1970: TimeInterval(expiresAt)))
                            )
                        }
                        if message.isEdited {
                            MessageInfoRow(title: L10n.string("Status"), value: L10n.string("Edited"))
                        }
                        MessageInfoRow(title: L10n.string("Message ID"), value: message.id)
                    }

                    if !message.trimmedBody.isEmpty {
                        Text(message.body)
                            .font(.body)
                            .foregroundStyle(WNColor.textPrimary)
                            .textSelection(.enabled)
                            .fixedSize(horizontal: false, vertical: true)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(20)
            }

            MessageInfoSheetFooter(onDone: { dismiss() })
        }
        .frame(width: Self.width)
        .presentationSizing(.fitted)
        .onExitCommand { dismiss() }
    }
}

/// The sheet's footer: one Done, the large primary capsule and the default action, 20 pt from the
/// content above and from the sheet's edges. Escape closes the sheet through `.onExitCommand`.
private struct MessageInfoSheetFooter: View {
    let onDone: () -> Void

    var body: some View {
        HStack {
            Spacer()
            Button(L10n.string("Done"), action: onDone)
                .wnPrimaryButtonStyle()
                .keyboardShortcut(.defaultAction)
        }
        .buttonBorderShape(.capsule)
        .wnButtonShape(.capsule)
        .controlSize(.large)
        .padding(.horizontal, 20)
        .padding(.bottom, 20)
    }
}

private struct MessageInfoRow: View {
    let title: String
    let value: String

    var body: some View {
        GridRow(alignment: .firstTextBaseline) {
            Text(title)
                .foregroundStyle(WNColor.backgroundContentSecondary)
            Text(value)
                .foregroundStyle(WNColor.textPrimary)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

#Preview("Message info") {
    MessageInfoSheet(
        message: MessageItem(
            id: "9f2c4d7e1a0b3c5d6e7f8091a2b3c4d5e6f708192a3b4c5d6e7f8091a2b3c4d5",
            senderName: "Theo Alder",
            body: "I’ll bring the small tripod for the overlook photo. It fits in the side pocket.",
            sentAt: Date(),
            isEdited: true,
            isOutgoing: false
        )
    )
}
