import SwiftUI

/// Under the chat list header while the account's inbox or any of its chats is still catching up
/// after time offline, so a quiet list does not read as an up-to-date one. Each chat's toolbar
/// subtitle says so too (`ConversationToolbarModifier`).
struct AccountCatchingUpRow: View {
    let model: AccountRecoveryStatusViewModel

    var body: some View {
        if model.isCatchingUp {
            // Centered in the column, with room above and below so it reads as a status line
            // between the notices and the chats rather than as a row.
            HStack(spacing: 6) {
                ProgressView()
                    .controlSize(.small)
                Text(L10n.string("Catching up on messages…"))
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
            .accessibilityElement(children: .combine)
            .frame(maxWidth: .infinity, alignment: .center)
            .padding(.horizontal, MessagesLayout.chatRowSelectionPadding)
            .padding(.vertical, 16)
            .help(L10n.string("White Noise is fetching messages from while this device was offline."))
        }
    }
}

#Preview("Catching up") {
    AccountCatchingUpRow(model: .preview(inboxCatchingUp: true))
        .frame(width: 320)
}
