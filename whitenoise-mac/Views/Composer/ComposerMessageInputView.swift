import AppKit
import SwiftUI

struct ComposerMessageInputView: View {
    @Binding var text: String
    let placeholder: String
    let emojiInsertion: ComposerEmojiInsertion?
    var validateInsertion: (ComposerEmojiInsertion, String) -> Bool = { _, _ in true }
    let onEmojiInsertionConsumed: (UUID) -> Void
    let mentionInsertion: ComposerMentionInsertion?
    let onMentionInsertionConsumed: (UUID) -> Void
    @Binding var mentionSelections: [ComposerMentionSelection]
    let mentionContextScope: WorkspaceState.ComposerDraftKey?
    let onMentionContextChange: (ComposerMentionContext?) -> Void
    /// Applies a picker key to the open "@query". Returns whether it was handled, so Tab, Return
    /// and the arrows keep their ordinary meaning when there is nothing to complete.
    let onMentionCommand: (ComposerMentionCommand) -> Bool
    /// Tracks the open leading "/query" for agent slash-command autocomplete.
    var onSlashContextChange: (ComposerSlashCommandContext?) -> Void = { _ in }
    /// Applies a picker key to the open "/query" when no mention picker is handling it.
    var onSlashCommand: (ComposerMentionCommand) -> Bool = { _ in false }
    /// Applies Up in an empty composer or Escape to message editing. Returns whether it was
    /// handled, so the key keeps its ordinary meaning when there is nothing to edit or cancel.
    var onEditCommand: (ComposerEditCommand) -> Bool = { _ in false }
    let onPasteMedia: ([OutgoingMediaPasteboardAttachment]) -> Void
    let onSend: () -> Void
    var focusRequestID: UUID?
    var onFocusRequestConsumed: (UUID) -> Void = { _ in }
    var caret: ComposerCaretTracker?
    /// Receives the draft's scroll position for the field's knob.
    var scroll: ComposerTextScroll?
    /// Expanded with the field's pill, the draft grows to 16 lines before it scrolls, or half the
    /// window in a short one (M-184, M-190).
    var isExpanded = false

    @State private var measuredHeight = ComposerMessageInputMetrics.minHeight

    var body: some View {
        ZStack(alignment: .topLeading) {
            ComposerMessageTextViewRepresentable(
                text: $text,
                measuredHeight: $measuredHeight,
                emojiInsertion: emojiInsertion,
                validateInsertion: validateInsertion,
                onEmojiInsertionConsumed: onEmojiInsertionConsumed,
                mentionInsertion: mentionInsertion,
                onMentionInsertionConsumed: onMentionInsertionConsumed,
                mentionSelections: $mentionSelections,
                mentionContextScope: mentionContextScope,
                onMentionContextChange: onMentionContextChange,
                onMentionCommand: onMentionCommand,
                onSlashContextChange: onSlashContextChange,
                onSlashCommand: onSlashCommand,
                onEditCommand: onEditCommand,
                onPasteMedia: onPasteMedia,
                onSend: onSend,
                focusRequestID: focusRequestID,
                onFocusRequestConsumed: onFocusRequestConsumed,
                caret: caret,
                scroll: scroll,
                maxHeight: isExpanded
                    ? ComposerMessageInputMetrics.expandedMaxHeight : ComposerMessageInputMetrics.maxHeight
            )
            .frame(height: measuredHeight)

            if text.isEmpty {
                Text(placeholder)
                    .font(.body)
                    .foregroundStyle(Color(nsColor: .placeholderTextColor))
                    .padding(.top, 1)
                    .allowsHitTesting(false)
            }
        }
        .frame(minHeight: ComposerMessageInputMetrics.minHeight)
    }
}

#Preview("Message input") {
    @Previewable @State var text = ""
    @Previewable @State var mentions: [ComposerMentionSelection] = []
    ComposerMessageInputView(
        text: $text,
        placeholder: L10n.string("Message"),
        emojiInsertion: nil,
        onEmojiInsertionConsumed: { _ in },
        mentionInsertion: nil,
        onMentionInsertionConsumed: { _ in },
        mentionSelections: $mentions,
        mentionContextScope: nil,
        onMentionContextChange: { _ in },
        onMentionCommand: { _ in false },
        onPasteMedia: { _ in },
        onSend: {}
    )
    .padding(.horizontal, 14)
    .padding(.vertical, 8)
    .background { MessagesComposerFieldBackground() }
    .frame(width: 420)
    .padding()
}

enum ComposerMessageInputMetrics {
    static let minHeight: CGFloat = 20
    static let maxHeight: CGFloat = 96
    /// Sixteen lines of the typing font, plus the text container's insets (M-190).
    @MainActor static var expandedMaxHeight: CGFloat {
        ceil(NSLayoutManager().defaultLineHeight(for: ComposerMessageTextViewRepresentable.typingFont) * 16) + 2
    }
}

/// The composer field's columns. `+` is a glass circle of its own beside the field (M-179); inside
/// the field the text, and everything stacked above it (attachments, the mention picker), starts on
/// one text column, and Emoji, Voice or Send and Dictate sit in the trailing control column.
enum ComposerFieldLayout {
    /// From the field's trailing edge to the control column.
    static let edgeInset: CGFloat = 4
    /// Between the text and the trailing controls, and between the controls.
    static let columnSpacing: CGFloat = 4
    /// Above and below the text inside its line, so one line centres on the 28-pt controls and a
    /// taller draft keeps the same clearance from the field's edge.
    static let textVerticalInset: CGFloat =
        (MessagesLayout.composerInlineControlSize - ComposerMessageInputMetrics.minHeight) / 2
    /// From the field's leading edge to the text column: inside the capsule's round end.
    static let textColumn: CGFloat = 14
    /// Between the `+` circle and the field.
    static let attachmentButtonSpacing: CGFloat = 8
    /// From the field's edges to every block inside it (attachments, the reply and edit cards):
    /// the Send disc's own clearance, so all of them sit alike (M-188).
    static let innerInset: CGFloat = 4
    /// Corners of the blocks inside the field: concentric with the field's.
    static let innerCornerRadius: CGFloat = MessagesLayout.composerFieldCornerRadius - innerInset
    /// Above and below the text line inside the field.
    static let textLineInset: CGFloat = 4
    /// From the composer's leading edge to the field's, while the `+` circle is beside it.
    static let fieldLeadingWithAttachmentButton: CGFloat = MessagesLayout.composerControlSize + attachmentButtonSpacing
}

/// The tab above the composer field that expands an overflowing draft and folds it back
/// (M-184, M-190), after Signal's: a small flat pill of translucent gray with a chevron, centred
/// over the field and clear of it. Flat, because glass over the field's glass reads as mud.
struct ComposerExpandPill: View {
    /// Between the pill and the field's top edge.
    static let fieldGap: CGFloat = 4
    /// The click area's margin around the drawn pill.
    static let hitPadding: CGFloat = 4

    let isExpanded: Bool
    /// The pointer on the pill's click area, which keeps it up once the pointer leaves the field.
    var onHoverChange: (Bool) -> Void = { _ in }
    let action: () -> Void

    @State private var isHovering = false

    var body: some View {
        let title = isExpanded ? L10n.string("Collapse Message Field") : L10n.string("Expand Message Field")
        Button(action: action) {
            Image(systemName: isExpanded ? "chevron.down" : "chevron.up")
                .font(.system(size: 9, weight: .bold))
                .foregroundStyle(.secondary)
                .frame(width: 28, height: 14)
                .background(Color(nsColor: .secondarySystemFill), in: Capsule())
                // The composer controls' hover wash, laid over the pill's own fill.
                .background(Color.primary.opacity(isHovering ? 0.07 : 0), in: Capsule())
                // A larger target than the drawn pill, as the composer's ✕ has.
                .padding(Self.hitPadding)
                .contentShape(Capsule())
                // AppKit's tracking, not `onHover`, which never fires here: the pill stands over
                // the transcript's table view.
                .background {
                    ComposerHoverTracker { hovering in
                        withAnimation(.easeOut(duration: 0.15)) { isHovering = hovering }
                        onHoverChange(hovering)
                    }
                }
        }
        .buttonStyle(.plain)
        .help(title)
        .accessibilityLabel(title)
        .accessibilityIdentifier("composer.expand")
    }
}

#Preview("Composer expand pill") {
    HStack(spacing: 12) {
        ComposerExpandPill(isExpanded: false) {}
        ComposerExpandPill(isExpanded: true) {}
    }
    .padding()
}
