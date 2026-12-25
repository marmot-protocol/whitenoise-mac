import AppKit
import SwiftUI

struct MessageInlineActions: View {
    @Environment(WorkspaceState.self) private var workspace
    @Environment(\.composerFocusRequester) private var composerFocusRequester
    @Environment(\.mediaDownloadNotices) private var mediaDownloadNotices
    @State private var reactAnchor = ComposerControlAnchor(primaryClicksOnly: true)
    /// Owned by the bubble, so an open popover outlives this strip being rebuilt. See
    /// `MessageInlineActionPresentation`.
    @Binding var presentation: MessageInlineActionPresentation
    let message: MessageItem
    /// Receives the picked emoji; the bubble decides whether it reacts, retracts or confirms.
    let onReactionPick: (String) -> Void
    let moderation: MessageModerationActions
    var translation: MessageTranslationViewModel?
    var readAloud: ReadAloudViewModel?
    var discardFailedSend: (() -> Void)?
    /// The room beside the message is too narrow for every control: Download moves into More.
    var foldsDownloadIntoMenu = false
    /// A send nobody received: the strip shows Retry alone, or nothing when the core cannot
    /// re-drive it (the menu still offers Copy Text and Remove).
    var isUndeliveredSend = false
    var onRetry: (() -> Void)?

    static let spacing: CGFloat = 4

    /// The strip's width with `controlCount` controls.
    static func width(controlCount: Int) -> CGFloat {
        CGFloat(controlCount) * MessageInlineActionIcon.size + CGFloat(max(0, controlCount - 1)) * spacing
    }

    var body: some View {
        let download = MessageMediaDownloadAction(
            message: message, workspace: workspace, notices: mediaDownloadNotices)
        HStack(spacing: Self.spacing) {
            if isUndeliveredSend {
                if let onRetry {
                    Button(action: onRetry) {
                        MessageInlineActionIcon(systemName: "arrow.clockwise", label: L10n.string("Retry"))
                    }
                    .buttonStyle(.plain)
                    .help(L10n.string("Retry"))
                }
                // The menu's own Remove (or Delete…, which confirms first) one click away, so a send
                // nobody received can be cleared from the row itself.
                if let removal = MessageRowAction.all(
                    for: message, workspace: workspace, moderation: moderation, discardFailedSend: discardFailedSend
                ).first(where: { $0.kind == .delete }) {
                    Button(action: removal.run) {
                        MessageInlineActionIcon(systemName: "trash", label: removal.title)
                    }
                    .buttonStyle(.plain)
                    .help(removal.title)
                }
            } else {
                if message.canReact {
                    let isPickerOpen = presentation.isPresented(.reactionPicker, for: message.id)
                    Button {
                        presentation.setPresented(!isPickerOpen, .reactionPicker, for: message.id)
                    } label: {
                        // Held in its pressed look while the quick reactions it opened are up, as the
                        // composer's Emoji while its panel is open.
                        MessageInlineActionIcon(
                            systemName: "face.smiling", label: L10n.string("React"), isActive: isPickerOpen)
                    }
                    .buttonStyle(.plain)
                    .help(L10n.string("React"))
                    .background(ComposerControlAnchorView(anchor: reactAnchor))
                    // Centred over the button that opened it, 4 pt above, as one stable bar drawn
                    // over the transcript; below it when the message sits too near the top.
                    .messageGlassPanel(
                        isPresented: isPickerOpen,
                        placement: .aboveCentered,
                        cornerRadius: QuickReactionPicker.capsuleRadius,
                        opener: reactAnchor,
                        onClose: { [message] in
                            presentation.setPresented(false, .reactionPicker, for: message.id)
                        }
                    ) {
                        MessageEmojiPickerPopover(
                            selectedEmojis: MessageReactionPick.selectedEmojis(in: message.reactions),
                            onMoreEmoji: {
                                $presentation.handOffToFullEmojiPicker(from: .reactionPicker, for: message.id)
                            }
                        ) { [message] emoji in
                            // Only the message that opened the picker takes its pick.
                            guard presentation.acceptsReactionPick(for: message.id) else { return }
                            presentation.setPresented(false, .reactionPicker, for: message.id)
                            onReactionPick(emoji)
                        }
                    }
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
                if let download, !foldsDownloadIntoMenu {
                    MessageInlineDownloadButton(download: download)
                }

                if message.supportsChatActions {
                    // A native menu, so the actions read, group and take the keyboard as the
                    // right-click menu does (M-30).
                    Menu {
                        MessageOverflowMenuItems(
                            message: message,
                            moderation: moderation,
                            translation: translation,
                            readAloud: readAloud,
                            discardFailedSend: discardFailedSend,
                            download: foldsDownloadIntoMenu ? download : nil
                        )
                    } label: {
                        MessageInlineActionIcon(systemName: "ellipsis", label: L10n.string("More"))
                    }
                    .menuStyle(.button)
                    .buttonStyle(.plain)
                    .menuIndicator(.hidden)
                    .fixedSize()
                    .help(L10n.string("More"))
                }
            }
        }
        .fixedSize(horizontal: true, vertical: true)
        // The strip can overhang a short bubble's row; pointing at that part keeps it up too.
        .onHover { presentation.isHoveringStrip = $0 }
        // Only the hover flag: an open popover belongs to the bubble and survives the strip.
        .onDisappear { presentation.isHoveringStrip = false }
    }
}

struct MessageInlineActionIcon: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isHovering = false
    let systemName: String
    let label: String
    /// The control's popover is open: drawn as pointed at until it closes.
    var isActive = false

    /// About a one-line bubble's height, so the strip centres on it (M-198); the reaction bar's More
    /// circle is the same size.
    static let size: CGFloat = 32

    var body: some View {
        Image(systemName: systemName)
            .font(.title3)
            .symbolRenderingMode(.monochrome)
            .foregroundStyle(
                isHovering || isActive ? WNColor.textPrimary : WNColor.messageReceivedSecondaryContent
            )
            // The disc is the whole target, so the strip sits tight against the bubble and centres
            // on a single-line one.
            .frame(width: Self.size, height: Self.size)
            .background {
                Circle()
                    .fill(isHovering || isActive ? WNColor.fillTertiaryHover : WNColor.fillTertiary)
            }
            .contentShape(Circle())
            .accessibilityLabel(label)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.08), value: isHovering)
            .onHover { isHovering = $0 }
    }
}

/// The hover strip's Download, which reports in place (E06): a spinner while the files are
/// fetched and written, then a checkmark — or a cross when any failed — for two seconds before it
/// is Download again. Once the pointer leaves the row the strip goes, and with it any outcome
/// still showing; the download toast (`MediaDownloadToast`) reports the same gesture, with Show in
/// Finder, for as long as it takes the user to reach it.
struct MessageInlineDownloadButton: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let download: MessageMediaDownloadAction
    /// The finished gesture's outcome while it shows: true saved, false failed.
    @State private var outcome: Bool?
    @State private var isRunning = false
    @State private var feedbackTask: Task<Void, Never>?

    static let outcomeDuration: Duration = .seconds(2)

    var body: some View {
        let inFlight = isRunning || download.isInFlight
        Button(action: start) {
            Group {
                if inFlight {
                    ProgressView()
                        .controlSize(.small)
                        .frame(width: MessageInlineActionIcon.size, height: MessageInlineActionIcon.size)
                        .background(Circle().fill(WNColor.fillTertiary))
                        .accessibilityLabel(L10n.string("Downloading…"))
                } else {
                    // One icon whose symbol changes, so it keeps its hover fill and the symbol
                    // morphs rather than a new disc replacing the old.
                    MessageInlineActionIcon(systemName: symbolName, label: label)
                        .contentTransition(.symbolEffect(.replace))
                }
            }
            .animation(reduceMotion ? nil : .easeOut(duration: 0.15), value: inFlight)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.15), value: outcome)
        }
        .buttonStyle(.plain)
        // A checkmark is a report, not a second Download: clicking it would save another copy.
        .disabled(inFlight || outcome == true)
        .help(label)
        // Only the feedback timer: the save itself runs to the end even when the strip goes.
        .onDisappear {
            feedbackTask?.cancel()
            outcome = nil
        }
    }

    private var symbolName: String {
        switch outcome {
        case true?: "checkmark"
        case false?: "xmark"
        case nil: "square.and.arrow.down"
        }
    }

    private var label: String {
        outcome == false ? L10n.string("Couldn't download") : download.title
    }

    private func start() {
        feedbackTask?.cancel()
        outcome = nil
        isRunning = true
        // Unstructured and never cancelled: leaving the row, or moving to a Save panel, takes the
        // strip away, and that must not abandon a download the user started.
        let save = Task { @MainActor [run = download.run] in await run() }
        feedbackTask = Task { @MainActor in
            let result = await save.value
            isRunning = false
            guard let result, !Task.isCancelled else { return }
            outcome = result
            try? await Task.sleep(for: Self.outcomeDuration)
            guard !Task.isCancelled else { return }
            outcome = nil
        }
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
    /// Sends the pick: a new reaction, or the retraction of one the account already holds. Returns
    /// the message to show when it failed, or `nil`.
    @MainActor
    @discardableResult
    func perform(on message: MessageItem, in workspace: WorkspaceState) async -> String? {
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
    /// Hands More Emoji to the message's own full picker (`QuickReactionPicker.onMoreEmoji`).
    let onMoreEmoji: () -> Void
    let onPick: (String) -> Void

    var body: some View {
        QuickReactionPicker(
            emojis: workspace.quickReactions, selectedEmojis: selectedEmojis,
            onMoreEmoji: onMoreEmoji, onPick: onPick)
    }
}

extension Binding where Value == MessageInlineActionPresentation {
    /// More Emoji in a message's quick reactions: closes `popover` and, on the next turn so it has
    /// gone, opens the full picker the message itself anchors, which opens sideways from the
    /// message rather than stacked on the quick reactions.
    @MainActor
    func handOffToFullEmojiPicker(from popover: MessageInlineActionPresentation.Popover, for messageID: String) {
        wrappedValue.setPresented(false, popover, for: messageID)
        let presentation = self
        Task { @MainActor in
            presentation.wrappedValue.setPresented(true, .fullEmojiPicker, for: messageID)
        }
    }
}

/// Press and hold on a bubble shows the quick-reaction bar above it, as in Messages (M-29, T06).
///
/// The hold starts on the bubble's own background and padding, from a clear layer behind the
/// content, and on its text, which carries `MessageReactionHoldGesture` alongside its own
/// gestures. A hold that moves is not a hold, so dragging across the text still selects it, and a
/// right-click still opens the menu. The reply quote, preview cards and media tiles act on a click
/// of their own, which a hold would also fire on release, so they keep their mouse-downs. A message
/// whose visible content is only a media tile or a sticker has no background to hold, so it gets
/// no bar; it keeps the hover React control and the right-click palette.
///
/// Apply it after the bubble's padding and before its fill, so the layer covers the whole bubble
/// and sits in front of the fill. The bar is the hover strip's picker in a popover anchored on the
/// bubble, sharing the strip's presentation, so only one of the two is open and a pick reaches only
/// the message that opened it.
struct MessageReactionHoldModifier: ViewModifier {
    @Binding var presentation: MessageInlineActionPresentation
    let message: MessageItem
    /// Off in selection mode, and for a message that cannot take a reaction.
    let isEnabled: Bool
    /// Whether double-clicking the bubble's background/padding toggles the default reaction.
    var isDoubleClickEnabled: Bool = false
    /// How far the bar rises over the sender's name drawn above the bubble.
    var pickerLift: CGFloat = 0
    /// Receives the picked emoji; the bubble decides whether it reacts, retracts or confirms.
    let onReactionPick: (String) -> Void
    /// Invoked on a double-click of the bubble surface when `isDoubleClickEnabled` is true.
    var onDoubleClick: (() -> Void)? = nil

    func body(content: Content) -> some View {
        content
            .background {
                Color.clear
                    .contentShape(MessageBubbleShape())
                    .gesture(
                        MessageReactionHoldGesture.gesture(presentation: $presentation, messageID: message.id),
                        including: isEnabled ? .all : []
                    )
                    .simultaneousGesture(
                        TapGesture(count: 2).onEnded { onDoubleClick?() },
                        including: isDoubleClickEnabled && onDoubleClick != nil ? .all : []
                    )
            }
            // Above the bubble, flush with its open side, as the hover strip's bar opens; below when
            // the bubble sits too near the top of the transcript.
            .messageGlassPanel(
                isPresented: presentation.isPresented(.reactionBar, for: message.id),
                placement: .aboveAligned(message.isOutgoing ? .leading : .trailing, lift: pickerLift),
                isDense: false,
                cornerRadius: QuickReactionPicker.capsuleRadius,
                onClose: { [message] in presentation.setPresented(false, .reactionBar, for: message.id) },
                content: {
                    MessageEmojiPickerPopover(
                        selectedEmojis: MessageReactionPick.selectedEmojis(in: message.reactions),
                        onMoreEmoji: {
                            $presentation.handOffToFullEmojiPicker(from: .reactionBar, for: message.id)
                        }
                    ) { [message] emoji in
                        // Only the message that opened the bar takes its pick.
                        guard presentation.isPresented(.reactionBar, for: message.id) else { return }
                        presentation.setPresented(false, .reactionBar, for: message.id)
                        onReactionPick(emoji)
                    }
                }
            )
    }
}

/// The press-and-hold that opens the quick-reaction bar, recognised beside the gestures of the
/// content it is attached to (text selection, links) rather than instead of them. It fails as soon
/// as the pointer moves a few points, so a drag stays a text selection.
struct MessageReactionHoldGesture: ViewModifier {
    @Binding var presentation: MessageInlineActionPresentation
    let messageID: String
    let isEnabled: Bool

    /// Further than a hand resting on a trackpad drifts, nearer than any deliberate drag.
    static let maximumDistance: CGFloat = 3

    static func gesture(
        presentation: Binding<MessageInlineActionPresentation>, messageID: String
    ) -> some Gesture {
        LongPressGesture(minimumDuration: 0.5, maximumDistance: maximumDistance).onEnded { _ in
            presentation.wrappedValue.setPresented(true, .reactionBar, for: messageID)
        }
    }

    func body(content: Content) -> some View {
        content.simultaneousGesture(
            Self.gesture(presentation: $presentation, messageID: messageID),
            including: isEnabled ? .all : .subviews
        )
    }
}

/// A message's configured quick reactions and its More Emoji control.
struct QuickReactionPicker: View {
    @State private var isMoreHovering = false
    let emojis: [String]
    /// The emoji the viewing account already reacted with, drawn selected. Required, so no caller
    /// can offer the picker without the mark that tells a second click takes the reaction back.
    let selectedEmojis: Set<String>
    /// Opens the full picker beside the message.
    let onMoreEmoji: () -> Void
    let onPick: (String) -> Void

    /// Every control's target: an emoji, its selection circle, and More Emoji.
    static let targetSize: CGFloat = 36
    /// The same on all four sides, between the bar's rim and its controls.
    static let inset: CGFloat = 6
    /// Half the bar's height: the glass window it opens in is a true capsule.
    static let capsuleRadius: CGFloat = (targetSize + 2 * inset) / 2

    var body: some View {
        HStack(spacing: 4) {
            QuickReactionButtons(emojis: emojis, selectedEmojis: selectedEmojis, onPick: onPick) { emoji, isSelected in
                QuickReactionButtonLabel(emoji: emoji, isSelected: isSelected)
            }
            .buttonStyle(QuickReactionStillButtonStyle())

            Button(action: onMoreEmoji) {
                Image(systemName: "plus")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(WNColor.fillContentSecondary)
                    // The whole 36 pt target, as an emoji's selection circle, so the rim is 6 pt
                    // from every control on all four sides.
                    .frame(width: Self.targetSize, height: Self.targetSize)
                    .background(isMoreHovering ? WNColor.fillSecondaryHover : WNColor.fillSecondary, in: Circle())
                    .contentShape(Circle())
            }
            .buttonStyle(QuickReactionStillButtonStyle())
            .onHover { isMoreHovering = $0 }
            .help(L10n.string("More Emoji"))
            .accessibilityLabel(L10n.string("More Emoji"))
        }
        .padding(Self.inset)
    }
}

private struct QuickReactionButtonLabel: View {
    @State private var isHovering = false
    let emoji: String
    let isSelected: Bool

    var body: some View {
        Text(emoji)
            .font(.title2)
            .frame(width: QuickReactionPicker.targetSize, height: QuickReactionPicker.targetSize)
            .background {
                if isSelected {
                    // The quiet fill your own reaction chip under the bubble takes, with no
                    // outline, so the strip and the chip agree about which emoji is yours.
                    Circle()
                        .fill(WNColor.reactionChipOwnFill)
                } else if isHovering {
                    // The emoji panel's hover, so an emoji reads the same wherever it is picked.
                    Circle()
                        .fill(WNColor.fillSecondaryHover)
                }
            }
            .contentShape(Circle())
            .onHover { isHovering = $0 }
    }
}

/// A plain button that does not dim while pressed: a pick closes the bar, so a dim would only
/// flash on the way out.
private struct QuickReactionStillButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
    }
}
