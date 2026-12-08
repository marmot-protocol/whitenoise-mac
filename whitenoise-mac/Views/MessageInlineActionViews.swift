import SwiftUI

struct MessageInlineActions: View {
    @Environment(WorkspaceState.self) private var workspace
    @Environment(\.composerFocusRequester) private var composerFocusRequester
    /// Owned by the bubble, so an open popover outlives this strip being rebuilt. See
    /// `MessageInlineActionPresentation`.
    @Binding var presentation: MessageInlineActionPresentation
    let message: MessageItem
    /// Receives the picked emoji; the bubble decides whether it reacts, retracts or confirms.
    let onReactionPick: (String) -> Void
    let moderation: MessageModerationActions
    var discardFailedSend: (() -> Void)?
    var customEmoji: CustomEmojiPickerContent?

    var body: some View {
        HStack(spacing: 4) {
            if message.canReact {
                Button {
                    presentation.setPresented(true, .reactionPicker, for: message.id)
                } label: {
                    MessageInlineActionIcon(systemName: "face.smiling", label: L10n.string("React"))
                }
                .buttonStyle(.plain)
                .popover(isPresented: isPresented(.reactionPicker), arrowEdge: .bottom) {
                    MessageEmojiPickerPopover(
                        selectedEmojis: MessageReactionPick.selectedEmojis(in: message.reactions),
                        customEmoji: customEmoji
                    ) { [message] emoji in
                        // Only the message that opened the picker takes its pick.
                        guard presentation.acceptsReactionPick(for: message.id) else { return }
                        presentation.setPresented(false, .reactionPicker, for: message.id)
                        onReactionPick(emoji)
                    }
                }
                .help(L10n.string("React"))
            }

            if message.canReply {
                Button {
                    workspace.startReply(to: message)
                    composerFocusRequester.request()
                } label: {
                    MessageInlineActionIcon(systemName: "arrowshape.turn.up.left", label: L10n.string("Reply"))
                }
                .buttonStyle(.plain)
                .help(L10n.string("Reply"))
            }

            // Sits beside the overflow control rather than inside it: with media on the message
            // this is the action people reach for, and burying it one popover deep is the same
            // mistake the retry affordance made.
            if let download = MessageMediaDownloadAction(message: message, workspace: workspace) {
                Button(action: download.perform) {
                    MessageInlineActionIcon(systemName: "square.and.arrow.down", label: download.title)
                }
                .buttonStyle(.plain)
                .disabled(download.isInFlight)
                .help(download.title)
            }

            if message.supportsChatActions {
                Button {
                    presentation.setPresented(true, .overflow, for: message.id)
                } label: {
                    MessageInlineActionIcon(systemName: "ellipsis", label: L10n.string("More"))
                }
                .buttonStyle(.plain)
                .popover(isPresented: isPresented(.overflow), arrowEdge: .bottom) {
                    MessageOverflowPopover(
                        message: message,
                        moderation: moderation,
                        discardFailedSend: discardFailedSend,
                        dismiss: { [message] in presentation.setPresented(false, .overflow, for: message.id) }
                    )
                }
                .help(L10n.string("More"))
            }
        }
        .fixedSize(horizontal: true, vertical: true)
        // The strip can overhang a short bubble's row; pointing at that part keeps it up too.
        .onHover { presentation.isHoveringStrip = $0 }
        // Only the hover flag: an open popover belongs to the bubble and survives the strip.
        .onDisappear { presentation.isHoveringStrip = false }
    }

    /// A popover's `isPresented`, read from and written to the bubble's presentation for this
    /// message only.
    private func isPresented(_ popover: MessageInlineActionPresentation.Popover) -> Binding<Bool> {
        let presentation = $presentation
        let messageID = message.id
        return Binding(
            get: { presentation.wrappedValue.isPresented(popover, for: messageID) },
            set: { presentation.wrappedValue.setPresented($0, popover, for: messageID) }
        )
    }
}

struct MessageInlineActionIcon: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isHovering = false
    let systemName: String
    let label: String

    var body: some View {
        Image(systemName: systemName)
            .font(.body)
            .symbolRenderingMode(.monochrome)
            .foregroundStyle(
                isHovering ? WNColor.textPrimary : WNColor.messageReceivedSecondaryContent
            )
            .frame(width: 40, height: 40)
            .background {
                Circle()
                    .fill(isHovering ? WNColor.fillTertiaryHover : WNColor.fillTertiary)
                    .frame(width: 28, height: 28)
            }
            .contentShape(Rectangle())
            .accessibilityLabel(label)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.08), value: isHovering)
            .onHover { isHovering = $0 }
    }
}

/// The quick reactions, with the ones the viewing account already holds marked as selected.
/// Picking a selected emoji takes the reaction back (`MessageReactionPick`), so the mark is also
/// what tells the user a second click removes it.
struct QuickReactionButtons<Label: View>: View {
    enum Presentation {
        /// Plain buttons the caller styles; the label draws the selection.
        case palette
        /// Native menu items: a selected emoji carries the menu's own checkmark.
        case menu
    }

    let emojis: [String]
    let selectedEmojis: Set<String>
    let presentation: Presentation
    let onPick: (String) -> Void
    let label: (_ emoji: String, _ isSelected: Bool) -> Label

    init(
        emojis: [String],
        selectedEmojis: Set<String>,
        presentation: Presentation = .palette,
        onPick: @escaping (String) -> Void,
        @ViewBuilder label: @escaping (_ emoji: String, _ isSelected: Bool) -> Label
    ) {
        self.emojis = emojis
        self.selectedEmojis = selectedEmojis
        self.presentation = presentation
        self.onPick = onPick
        self.label = label
    }

    var body: some View {
        ForEach(emojis, id: \.self) { emoji in
            let isSelected = selectedEmojis.contains(emoji)
            Group {
                switch presentation {
                case .palette:
                    Button {
                        onPick(emoji)
                    } label: {
                        label(emoji, isSelected)
                    }
                case .menu:
                    Toggle(
                        isOn: Binding(get: { isSelected }, set: { _ in onPick(emoji) })
                    ) {
                        label(emoji, isSelected)
                    }
                }
            }
            // A selected emoji's control takes the reaction back, so it says so before activation.
            .accessibilityLabel(
                String(
                    format: isSelected ? L10n.string("Remove %@ reaction") : L10n.string("React with %@"),
                    emoji
                )
            )
            .accessibilityAddTraits(isSelected ? .isSelected : [])
        }
    }
}

extension MessageReactionPick {
    /// Sends the pick: a new reaction, or the retraction of one the account already holds.
    @MainActor
    func perform(on message: MessageItem, in workspace: WorkspaceState) async {
        switch self {
        case .add(let emoji):
            await workspace.react(to: message, emoji: emoji)
        case .remove(let reaction):
            await workspace.removeReaction(reaction, from: message)
        }
    }
}

struct MessageEmojiPickerPopover: View {
    @Environment(WorkspaceState.self) private var workspace
    /// The emoji the viewing account already reacted with, drawn selected.
    let selectedEmojis: Set<String>
    var customEmoji: CustomEmojiPickerContent?
    let onPick: (String) -> Void

    var body: some View {
        QuickReactionPicker(
            emojis: workspace.quickReactions, selectedEmojis: selectedEmojis,
            customEmoji: customEmoji, emojiRecentsDefaults: workspace.preferences.defaults, onPick: onPick)
    }
}

/// The quick-reaction strip with its "more emoji" control, taking the configured reactions as a
/// value so a view that cannot read the workspace — the reaction details popover — can offer the
/// same picker the hover React control does.
struct QuickReactionPicker: View {
    @State private var isFullPickerPresented = false
    @State private var isMoreHovering = false
    let emojis: [String]
    /// The emoji the viewing account already reacted with, drawn selected. Required, so no caller
    /// can offer the picker without the mark that tells a second click takes the reaction back.
    let selectedEmojis: Set<String>
    /// The conversation's custom emoji, offered in the full picker.
    var customEmoji: CustomEmojiPickerContent?
    var emojiRecentsDefaults: UserDefaults = .standard
    let onPick: (String) -> Void

    var body: some View {
        HStack(spacing: 4) {
            QuickReactionButtons(emojis: emojis, selectedEmojis: selectedEmojis, onPick: onPick) { emoji, isSelected in
                QuickReactionButtonLabel(emoji: emoji, isSelected: isSelected)
            }
            .buttonStyle(.plain)

            Button {
                isFullPickerPresented = true
            } label: {
                Image(systemName: "plus")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(WNColor.fillContentSecondary)
                    .frame(width: 32, height: 32)
                    .background(isMoreHovering ? WNColor.fillSecondaryHover : WNColor.fillSecondary, in: Circle())
                    .frame(width: 36, height: 36)
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .onHover { isMoreHovering = $0 }
            .help(L10n.string("More emoji"))
            .accessibilityLabel(L10n.string("More emoji"))
            .popover(isPresented: $isFullPickerPresented, arrowEdge: .bottom) {
                ChatEmojiPicker(custom: customEmoji, defaults: emojiRecentsDefaults) { emoji in
                    isFullPickerPresented = false
                    onPick(emoji)
                }
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
    }
}

private struct QuickReactionButtonLabel: View {
    @State private var isHovering = false
    let emoji: String
    let isSelected: Bool

    var body: some View {
        Text(emoji)
            .font(.title2)
            .frame(width: 36, height: 36)
            .background {
                if isSelected {
                    // The same selected pair the reaction chip under the bubble uses, so
                    // the menu and the chip agree about which emoji is yours.
                    Circle()
                        .fill(WNColor.fillSecondaryActive)
                        .overlay {
                            Circle().strokeBorder(WNColor.borderPrimary, lineWidth: 1)
                        }
                } else if isHovering {
                    Circle()
                        .fill(WNColor.fillTertiaryHover)
                }
            }
            .contentShape(Circle())
            .onHover { isHovering = $0 }
    }
}

#if DEBUG
    #Preview("Message actions & quick reactions") {
        VStack(spacing: 16) {
            QuickReactionPicker(
                emojis: ChatReactionDefaults.quick,
                selectedEmojis: ["👍"],
                onPick: { _ in }
            )
            MessageOverflowMenu(
                actions: [
                    MessageRowAction(kind: .info, title: "Message Info", systemImage: "info.circle", role: nil) {},
                    MessageRowAction(kind: .copy, title: "Copy Text", systemImage: "doc.on.doc", role: nil) {},
                    MessageRowAction(kind: .delete, title: "Delete", systemImage: "trash", role: .destructive) {},
                ]
            )
        }
        .padding()
    }
#endif
