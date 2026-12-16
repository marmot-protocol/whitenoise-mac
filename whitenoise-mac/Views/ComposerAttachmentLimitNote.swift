import SwiftUI

/// The one line under the staged tiles that says some picked files were left out because the
/// message was already full.
///
/// Reaching the per-message attachment cap is a limit, not a failure: nothing is wrong with the
/// files, and the ones that fit are staged. So it reads as information, not as an error: a neutral
/// `info.circle`, secondary text, no red, and one note for the whole overflow instead of a failed
/// tile per file. The files it stands for are named on hover. Dismissing it forgets them; picking
/// one of them again once there is room takes it out of the count.
struct ComposerAttachmentLimitNote: View {
    @Environment(\.locale) private var locale

    /// The files that were left out, in the order they were picked.
    let rejections: [AttachmentRejection]
    var maxCount = OutgoingMediaDraftProcessor.maxAttachmentCount
    let onDismiss: () -> Void

    var body: some View {
        let notAttached = L10n.plural("%lld files weren’t attached", Int64(rejections.count), locale: locale)
        let limit = String(
            format: L10n.string("You can send up to %lld attachments at once", locale: locale),
            Int64(maxCount)
        )

        HStack(alignment: .center, spacing: 8) {
            Image(systemName: "info.circle")
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 0) {
                Text(notAttached)
                    .foregroundStyle(WNColor.textPrimary)
                Text(limit)
                    .foregroundStyle(.secondary)
            }
            .font(.subheadline)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            .help(rejections.map { $0.displayName(locale: locale) }.formatted(.list(type: .and).locale(locale)))
            .accessibilityElement(children: .combine)
            ComposerDismissDisc(help: L10n.string("Dismiss", locale: locale), action: onDismiss)
        }
        .padding(.horizontal, 4)
        .onAppear { AccessibilityNotification.Announcement(notAttached).post() }
    }
}

#Preview("Attachment limit note") {
    VStack(alignment: .leading, spacing: 12) {
        ComposerAttachmentLimitNote(
            rejections: [AttachmentRejection(source: .file(name: "IMG_0412.HEIC"), reason: .perMessageLimitReached)],
            onDismiss: {}
        )
        ComposerAttachmentLimitNote(
            rejections: ["IMG_0412.HEIC", "IMG_0413.HEIC", "notes.pdf"].map {
                AttachmentRejection(source: .file(name: $0), reason: .perMessageLimitReached)
            },
            onDismiss: {}
        )
    }
    .padding()
    .frame(width: 420)
}
