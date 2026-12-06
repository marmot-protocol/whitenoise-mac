import SwiftUI

/// Inline, persistent explanation above the message field of something the composer couldn't do
/// — a custom emoji message that was not sent, a dictation that couldn't start — with an optional
/// way out and a dismiss.
struct ComposerNotice: View {
    /// A button that resolves what the notice reports, such as opening System Settings.
    struct Action {
        let title: String
        let perform: () -> Void
    }

    let message: String
    var action: Action?
    let onDismiss: () -> Void

    var body: some View {
        // On the field's own columns: the symbol in the + column, the text on the text column and
        // the ✕ in the trailing control column, with the notice's edges on the field's.
        HStack(alignment: .center, spacing: ComposerFieldLayout.columnSpacing) {
            Image(systemName: "exclamationmark.circle.fill")
                .foregroundStyle(WNColor.intentionErrorContent)
                .frame(width: MessagesLayout.composerInlineControlSize)
                .accessibilityHidden(true)
            Text(message)
                .font(.subheadline)
                .foregroundStyle(WNColor.textPrimary)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
            if let action {
                Button(action.title, action: action.perform)
                    .wnSecondaryButtonStyle()
                    .controlSize(.small)
                    .fixedSize()
            }
            Button(action: onDismiss) {
                Image(systemName: "xmark")
                    .composerInlineControlLabel()
            }
            .buttonStyle(.plain)
            .help(L10n.string("Dismiss"))
            .accessibilityLabel(L10n.string("Dismiss"))
        }
        .padding(.horizontal, ComposerFieldLayout.edgeInset)
        .padding(.vertical, 4)
        // The notice floats over the transcript in the composer's footer, so its text sits on a
        // quiet material backing of its own to stay readable over scrolled messages. No border; a
        // capsule as tall as the field on one line, keeping its corners when a long message wraps.
        .background(
            .regularMaterial,
            in: RoundedRectangle(cornerRadius: MessagesLayout.composerFieldCornerRadius, style: .continuous)
        )
        .padding(.vertical, 2)
        .onAppear { AccessibilityNotification.Announcement(message).post() }
        .onChange(of: message) { _, message in AccessibilityNotification.Announcement(message).post() }
    }
}

#Preview("Composer notice") {
    VStack(spacing: 12) {
        ComposerNotice(message: CustomEmojiSendError.mixedWithAttachments.message, onDismiss: {})
        ComposerNotice(
            message: DictationFailure.permissionDenied.errorDescription ?? "",
            action: ComposerNotice.Action(title: L10n.string("Open System Settings"), perform: {}),
            onDismiss: {}
        )
    }
    .frame(width: 420)
}
