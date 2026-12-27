import SwiftUI

struct ReplyComposerContextView: View {
    let context: MessageReplyContext
    /// Inside the composer's field the card sits inset in the field's glass; standing on its own
    /// above a dictation or recording bar it keeps the same card with no field around it.
    var isEmbedded = false
    /// Binds Escape to the ✕ (see `ComposerDraftContextView.replyClaimsEscape`).
    var claimsEscape = false
    let cancel: () -> Void

    var body: some View {
        ComposerContextCard(
            isEmbedded: isEmbedded,
            cancelTitle: L10n.string("Cancel reply"),
            cancelShortcut: nil,
            cancel: cancel
        ) {
            // The quote bar of iOS's reply card: the muted ink of a received message's quote, so
            // the card reads as the quote it will become.
            Capsule()
                .fill(MessageBubblePolarity.received.secondaryContent)
                .frame(width: 3)
                .frame(maxHeight: .infinity)
        } content: {
            VStack(alignment: .leading, spacing: 2) {
                Text(ComposerReplyTitle.text(senderName: context.senderName))
                    .font(.subheadline)
                    .foregroundStyle(WNColor.textPrimary)
                    .lineLimit(1)

                Text(context.body)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)
            }
        }
        .background {
            WindowEscapeKeyMonitor(isActive: claimsEscape, onEscape: cancel)
                .frame(width: 0, height: 0)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
    }
}

/// "Replying to *name*" (M-28): only the name is emphasized, at the weight "Editing message" uses.
/// The whole sentence stays one localized key, so translations keep their own word order; the
/// emphasis goes on the substituted name itself, never on text that merely matches it.
enum ComposerReplyTitle {
    static func text(senderName: String) -> AttributedString {
        let template = L10n.string("Replying to %@")
        guard let placeholder = template.range(of: "%1$@") ?? template.range(of: "%@") else {
            return AttributedString(String(format: template, senderName))
        }
        var name = AttributedString(senderName)
        name[AttributeScopes.SwiftUIAttributes.FontAttribute.self] = .subheadline.weight(.semibold)
        return AttributedString(String(template[..<placeholder.lowerBound])) + name
            + AttributedString(String(template[placeholder.upperBound...]))
    }
}

/// The edit card names the mode and uses the same inset surface as a reply (T08). The
/// field's trailing controls own Save and Cancel (M-189).
struct EditComposerContextView: View {
    let context: MessageEditContext
    var isEmbedded = false

    var body: some View {
        ComposerContextCard(
            isEmbedded: isEmbedded,
            cancelTitle: L10n.string("Cancel edit"),
            cancel: nil
        ) {
            Image(systemName: "pencil")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
        } content: {
            Text(L10n.string("Editing message"))
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(WNColor.textPrimary)
                .lineLimit(1)
        }
    }
}

/// The reply or the edit being composed, or nothing. One view, so the field container and the
/// stacked layout above a dictation or recording bar show the same thing.
struct ComposerDraftContextView: View {
    let editing: MessageEditContext?
    let reply: MessageReplyContext?
    var isEmbedded = false
    /// Escape cancels the reply, for the recording bar, which has no text field to run the
    /// composer's Escape order: the reply ends first, then the next Escape finishes the take.
    var replyClaimsEscape = false
    let onCancelReply: () -> Void

    var body: some View {
        if let editing {
            // The field's trailing ✕ ends the edit (M-189). Stacked above a dictation or recording
            // bar the card stays read-only, as before: cancelling there would also discard the
            // dictation.
            EditComposerContextView(context: editing, isEmbedded: isEmbedded)
        } else if let reply {
            ReplyComposerContextView(
                context: reply, isEmbedded: isEmbedded, claimsEscape: replyClaimsEscape, cancel: onCancelReply)
        }
    }
}

/// iOS's reply card (M-182): a filled rounded box holding the quote bar, the text, and the
/// composer's ✕ disc in the top trailing corner. Inside the field it sits 4 pt from the field's
/// edges, as the Send disc does, with corners concentric to the field's (M-188); the bar stands as
/// far from the text as from the card's edge, and the ✕ 4 pt in from its corner.
private struct ComposerContextCard<Mark: View, Content: View>: View {
    let isEmbedded: Bool
    let cancelTitle: String
    var cancelShortcut: KeyboardShortcut?
    let cancel: (() -> Void)?
    @ViewBuilder let mark: Mark
    @ViewBuilder let content: Content

    var body: some View {
        // The mark stands as far from the text as from the card's edge.
        HStack(alignment: .center, spacing: ComposerContextCardMetrics.markInset) {
            mark
                .fixedSize(horizontal: true, vertical: false)
            content
            Spacer(minLength: 8)
        }
        .fixedSize(horizontal: false, vertical: true)
        .padding(.leading, ComposerContextCardMetrics.markInset)
        .padding(.trailing, cancel == nil ? 10 : ComposerContextCardMetrics.cancelHitSize)
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            Color(nsColor: .secondarySystemFill),
            in: RoundedRectangle(cornerRadius: ComposerFieldLayout.innerCornerRadius, style: .continuous)
        )
        .overlay(alignment: .topTrailing) {
            if let cancel {
                ComposerDismissDisc(
                    help: cancelTitle,
                    hitSize: ComposerContextCardMetrics.cancelHitSize,
                    keyboardShortcut: cancelShortcut,
                    action: cancel
                )
            }
        }
        .padding(.horizontal, isEmbedded ? ComposerFieldLayout.innerInset : 0)
        .padding(.top, isEmbedded ? ComposerFieldLayout.innerInset : 0)
    }
}

private enum ComposerContextCardMetrics {
    /// The ✕'s click area, laid flush in the card's corner so the 16 pt disc sits 4 pt from the
    /// card's top and trailing edges, as the card sits in the field.
    static let cancelHitSize: CGFloat = ComposerDismissDisc.discSize + 2 * ComposerFieldLayout.innerInset
    /// The card's edge to the quote bar, and the bar to the text.
    static let markInset: CGFloat = ComposerFieldLayout.textColumn - ComposerFieldLayout.innerInset
}

#Preview("Reply and edit context") {
    VStack(spacing: 10) {
        ReplyComposerContextView(
            context: MessageReplyContext(
                targetMessageId: "msg-1",
                senderName: "Alice",
                body: "See you at the station around six!"
            ),
            cancel: {}
        )
        EditComposerContextView(
            context: MessageEditContext(
                targetMessageId: "msg-2",
                senderName: "You",
                originalWireBody: "Typo in the earlier note",
                preservedDraft: "",
                preservedMentionSelections: [],
                preservedReplyContext: nil,
                preservedMediaAttachments: []
            )
        )
    }
    .padding()
    .frame(width: 440)
}

#Preview("Context inside the field") {
    VStack(spacing: 12) {
        VStack(alignment: .leading, spacing: 0) {
            ComposerDraftContextView(
                editing: nil,
                reply: MessageReplyContext(
                    targetMessageId: "msg-1",
                    senderName: "Alice",
                    body: "See you at the station around six! Bring the tickets, I left mine at home."
                ),
                isEmbedded: true,
                onCancelReply: {}
            )
            Text("Message")
                .foregroundStyle(.secondary)
                .padding(.leading, ComposerFieldLayout.textColumn)
                .padding(.vertical, 8)
        }
        .background { MessagesComposerFieldBackground() }

        VStack(alignment: .leading, spacing: 0) {
            ComposerDraftContextView(
                editing: MessageEditContext(
                    targetMessageId: "msg-2",
                    senderName: "You",
                    originalWireBody: "Typo in the earlier note",
                    preservedDraft: "",
                    preservedMentionSelections: [],
                    preservedReplyContext: nil,
                    preservedMediaAttachments: []
                ),
                reply: nil,
                isEmbedded: true,
                onCancelReply: {}
            )
            Text("Typo in the earlier note, fixed")
                .padding(.leading, ComposerFieldLayout.textColumn)
                .padding(.vertical, 8)
        }
        .background { MessagesComposerFieldBackground() }
    }
    .padding()
    .frame(width: 440)
}
