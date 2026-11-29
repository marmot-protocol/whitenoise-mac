import SwiftUI

/// A small spinner and a line of text, for history MDK is still fetching.
struct CatchingUpLabel: View {
    let text: String

    var body: some View {
        HStack(spacing: 5) {
            ProgressView()
                .controlSize(.mini)
            Text(text)
        }
        .foregroundStyle(.secondary)
        .accessibilityElement(children: .combine)
    }
}

/// Under the chat list header while the account's inbox or any of its chats is still catching up
/// after time offline, so a quiet list does not read as an up-to-date one. Each chat's toolbar
/// subtitle says so too (`ConversationToolbarIdentity`).
struct AccountCatchingUpRow: View {
    let model: AccountRecoveryStatusViewModel

    var body: some View {
        if model.isCatchingUp {
            // On the chat rows' grid: the spinner centered in their avatar column, the text in
            // their text column.
            HStack(spacing: MessagesLayout.chatRowAvatarTextSpacing) {
                ProgressView()
                    .controlSize(.small)
                    .frame(width: MessagesLayout.chatRowAvatarSize)
                Text(L10n.string("Catching up on messages…"))
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
            .accessibilityElement(children: .combine)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, MessagesLayout.chatRowSelectionPadding)
            .padding(.vertical, 8)
            .help(L10n.string("White Noise is fetching messages from while this device was offline."))
        }
    }
}

#Preview("Catching up") {
    AccountCatchingUpRow(model: .preview(inboxCatchingUp: true))
        .frame(width: 320)
}

#Preview("Header label") {
    CatchingUpLabel(text: L10n.string("Catching up…"))
        .font(.caption)
        .padding()
}
