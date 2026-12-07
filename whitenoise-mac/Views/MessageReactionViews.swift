//
//  MessageReactionViews.swift
//  whitenoise-mac
//
//  Compact reaction chips shown under a bubble, and the reaction viewer popover that lists who
//  reacted (grouped by emoji), matching the sibling clients' reaction detail panel.
//

import MarmotKit
import SwiftUI

/// A tight row of reaction chips — **one pill per emoji**, each carrying that emoji's own count.
/// Tapping a pill opens the viewer filtered to that emoji; the trailing overflow pill opens it on
/// "All". Chips are view-only — adding/removing is done from the hover React control.
///
struct MessageReactionChips: View {
    let reactions: [MessageReaction]
    /// Emoji kinds the conversation window left out, counted into the overflow pill.
    var omittedKinds: Int = 0
    /// Loaded images for custom-emoji reactions, keyed by the reaction's emoji text.
    var emojiImages: [String: NSImage] = [:]
    /// emoji to focus the viewer on, or nil for the "All" tab.
    let onOpenViewer: (String?) -> Void

    var body: some View {
        let row = MessageReactionChipRow.value(reactions: reactions, omittedKinds: omittedKinds)
        HStack(spacing: Self.pillSpacing) {
            ForEach(row.visible) { reaction in
                MessageReactionChipPill(isSelected: reaction.isOwn) {
                    onOpenViewer(reaction.emoji)
                } label: {
                    ReactionEmojiGlyph(
                        emoji: reaction.emoji, image: emojiImages[reaction.emoji], size: Self.customEmojiSize)
                    if reaction.count > 1 {
                        Text(verbatim: MessageReactionChipRow.countLabel(for: reaction.count))
                            .font(Self.countFont)
                            .foregroundStyle(WNColor.textPrimary)
                    }
                }
            }
            if row.hiddenGroupCount > 0 {
                MessageReactionChipPill(isSelected: false) {
                    onOpenViewer(nil)
                } label: {
                    Text(verbatim: "+\(row.hiddenGroupCount)")
                        .font(Self.countFont)
                        .foregroundStyle(WNColor.textPrimary)
                }
                // "+2" alone says nothing out loud, and the pill's job is to open the full list.
                // The catalog's existing "More" — the message overflow control's label — rather
                // than a reactions-specific string: it is the same plain adjective in all nine
                // translations, and it is what this pill means.
                .accessibilityLabel(L10n.string("More"))
                .help(L10n.string("More"))
            }
        }
    }
}

extension MessageReactionChips {
    /// The visible pill, sized as iOS sizes it.
    static let pillHeight: CGFloat = 22
    /// A lone emoji's pill stays round-ended rather than shrinking to a circle (iOS: 34).
    static let pillMinWidth: CGFloat = 34
    static let horizontalInset: CGFloat = 7
    /// The guide specifies 14 pt emoji and bold monospaced counts (T06).
    static let emojiSize: CGFloat = 14
    static let countFont = Font.caption.bold().monospacedDigit()
    /// A custom emoji's image, a little larger than the text emoji, as iOS caps it (20).
    static let customEmojiSize: CGFloat = 18
    /// Gap between adjacent pills. Tight enough that the row still reads as one attachment to the
    /// bubble rather than as separate buttons.
    static let pillSpacing: CGFloat = 3
}

/// One reaction pill: emoji (+ its count, or the overflow marker) on the shared capsule.
///
/// Generic over its label rather than taking an emoji and a count, because the overflow pill is
/// the same capsule with different contents — duplicating the background would let the two drift
/// apart, and the palette tests assert the capsule's two states, not the pill's contents.
private struct MessageReactionChipPill<Label: View>: View {
    let isSelected: Bool
    let action: () -> Void
    @ViewBuilder let label: Label

    var body: some View {
        Button(action: action) {
            HStack(spacing: 2) {
                label
            }
            .font(.system(size: MessageReactionChips.emojiSize))
            .padding(.horizontal, MessageReactionChips.horizontalInset)
            .frame(
                minWidth: MessageReactionChips.pillMinWidth, minHeight: MessageReactionChips.pillHeight,
                maxHeight: MessageReactionChips.pillHeight
            )
            .background {
                // iOS's pill: your own reaction is the deeper fill, both keep the system hairline.
                GlassCapsuleBackground(
                    fill: isSelected ? WNColor.reactionChipOwnFill : WNColor.reactionChipFill,
                    borderColor: WNColor.reactionChipBorder
                )
            }
        }
        .buttonStyle(.plain)
        .contentShape(Capsule(style: .continuous))
        .pointerStyle(.link)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

/// How a reaction tally is split into the pills a chips row actually draws.
///
/// Pure, so the cap and the count clamp are testable without rendering: the row itself only maps
/// this onto pills. The tally arrives from the core already grouped by emoji (the conversation
/// window's `references.reactions`), so this neither groups nor sorts — it keeps the core's
/// deterministic order so a pill does not move under the pointer when someone else reacts.
nonisolated struct MessageReactionChipRow: Equatable {
    /// Emoji groups drawn as their own pill, in the core's order.
    let visible: [MessageReaction]
    /// Emoji groups past the cap, folded into the trailing overflow pill.
    let hiddenGroupCount: Int

    /// How many distinct emojis get a pill before the rest collapse into `+N`.
    static let maxVisibleGroups = 4

    /// `omittedKinds` are emoji groups the core never sent (past the conversation window's cap);
    /// they have no pill of their own, so they always land in the overflow count.
    static func value(
        reactions: [MessageReaction],
        omittedKinds: Int = 0,
        maxVisibleGroups: Int = Self.maxVisibleGroups
    ) -> Self {
        let omitted = max(0, omittedKinds)
        guard reactions.count > maxVisibleGroups else {
            return Self(visible: reactions, hiddenGroupCount: omitted)
        }
        return Self(
            visible: Array(reactions.prefix(maxVisibleGroups)),
            hiddenGroupCount: reactions.count - maxVisibleGroups + omitted
        )
    }

    static func countLabel(for count: Int) -> String {
        count > 99 ? "99+" : "\(count)"
    }
}

/// The stacked parts of a message row (sender name, media, bubble, reactions, footer), each pinned
/// to the message's own side, laid out as iOS lays out a message (M-195):
///
/// - The reaction pills hang from the message's bottom edge, `reactionOverlap` over it, on the side
///   facing the middle of the transcript, `sideInset` in from the message's edge: under an outgoing
///   bubble from its leading edge, under an incoming one to its trailing edge.
/// - The footer (status, time, Edited) sits under the message on its outer side, `sideInset` in. It
///   shares the pills' line when the two keep `footerClearance` apart and drops under the pills
///   when they don't.
///
/// A `VStack` can only align every part to one edge, and the pills' edge depends on the content's
/// width, which a sibling cannot read. One deterministic pass with no measured state keeps the
/// transcript's row measurement stable (whitenoise-mac#205): `sizeThatFits` and `placeSubviews`
/// share `frames`, so the measured row height is exactly what is drawn.
///
/// A part marked with `MessageRowMaxWidthKey` is offered no more than that width here rather than
/// capping itself with a flexible frame: a `frame(maxWidth:)` reports the whole width it is
/// offered, so a bubble behind one measured as wide as its cap and the pills under a sent bubble
/// started left of it.
///
/// `VerticalAlignment.messageRowContentBottom` is the bottom of the message itself, above the pills
/// and the footer, so the sender's avatar lines up with the message and not with what hangs under it.
struct MessageRowContentStack: Layout {
    let isOutgoing: Bool
    let spacing: CGFloat
    var hasSurfaceForReactions = true

    /// How far the pills reach up over the message's bottom edge (iOS: 7 of the 22 pt pill).
    static let reactionOverlap: CGFloat = 7
    /// The pills' and the footer's inset from the message's edge (iOS's bubble side inset).
    static let sideInset: CGFloat = 12
    /// The footer's gap under the message.
    static let footerGap: CGFloat = 3
    /// The least room between the pills and a footer sharing their line.
    static let footerClearance: CGFloat = 8
    /// The footer's gap under the pills when it drops to its own line.
    static let footerWrapGap: CGFloat = 2

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let sizes = Self.sizes(of: subviews, width: proposal.width)
        let roles = subviews.map(Self.role(of:))
        let natural = Self.naturalWidth(sizes: sizes, roles: roles)
        let width = proposal.width.map { min($0, natural) } ?? natural
        let layout = Self.frames(
            sizes: sizes, roles: roles, in: CGRect(x: 0, y: 0, width: width, height: 0),
            isOutgoing: isOutgoing, spacing: spacing, hasSurfaceForReactions: hasSurfaceForReactions)
        return CGSize(width: width, height: layout.height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let sizes = Self.sizes(of: subviews, width: bounds.width)
        let layout = Self.frames(
            sizes: sizes, roles: subviews.map(Self.role(of:)), in: bounds, isOutgoing: isOutgoing,
            spacing: spacing, hasSurfaceForReactions: hasSurfaceForReactions)
        for (subview, frame) in zip(subviews, layout.frames) {
            subview.place(
                at: frame.origin, anchor: .topLeading,
                proposal: Self.proposal(for: subview, width: bounds.width))
        }
    }

    func explicitAlignment(
        of guide: VerticalAlignment, in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews,
        cache: inout ()
    ) -> CGFloat? {
        guard guide == .messageRowBodyCenter || guide == .messageRowContentBottom else { return nil }
        let sizes = Self.sizes(of: subviews, width: bounds.width)
        let layout = Self.frames(
            sizes: sizes, roles: subviews.map(Self.role(of:)), in: bounds, isOutgoing: isOutgoing,
            spacing: spacing, hasSurfaceForReactions: hasSurfaceForReactions)
        if guide == .messageRowContentBottom {
            return layout.bodyBottom
        }
        // The middle of the parts marked `MessageRowBodyKey`, from the top of the first to the
        // bottom of the last; nil, the row's own middle, when none is marked.
        let body = zip(subviews, layout.frames).filter { $0.0[MessageRowBodyKey.self] }.map(\.1)
        guard let top = body.map(\.minY).min(), let bottom = body.map(\.maxY).max() else { return nil }
        return (top + bottom) / 2
    }

    enum Role: Equatable {
        case content
        case reactions
        case footer
    }

    struct Frames: Equatable {
        var frames: [CGRect]
        /// The bottom of the message itself, before the pills and the footer.
        var bodyBottom: CGFloat?
        var height: CGFloat
    }

    /// Every part's frame. Pure, so the row's geometry is testable without rendering.
    nonisolated static func frames(
        sizes: [CGSize], roles: [Role], in bounds: CGRect, isOutgoing: Bool, spacing: CGFloat,
        hasSurfaceForReactions: Bool = true
    ) -> Frames {
        // The pills and the footer hang off the message body (the last part before them), not
        // the widest part: a sender name wider than a short bubble must not pull them past it.
        let firstHanging: Int = roles.firstIndex { $0 != .content } ?? roles.count
        let contentWidth: CGFloat = firstHanging > 0 ? sizes[firstHanging - 1].width : 0
        let contentMinX = isOutgoing ? bounds.maxX - contentWidth : bounds.minX
        let contentMaxX = contentMinX + contentWidth
        var frames: [CGRect] = []
        var bottom = bounds.minY
        var placedContent = false
        var placedHanging = false
        var bodyBottom: CGFloat?
        var reactionsFrame: CGRect?
        for (size, role) in zip(sizes, roles) {
            var frame: CGRect
            switch role {
            case .content:
                let y = frames.isEmpty ? bounds.minY : bottom + spacing
                let x = isOutgoing ? bounds.maxX - size.width : bounds.minX
                frame = CGRect(origin: CGPoint(x: x, y: y), size: size)
                placedContent = true
                if !placedHanging {
                    bodyBottom = frame.maxY
                }
            case .reactions:
                let anchor = bodyBottom ?? bottom
                let x = reactionsMinX(
                    in: bounds.minX...bounds.maxX, contentWidth: contentWidth, reactionsWidth: size.width,
                    isOutgoing: isOutgoing, inset: sideInset)
                frame = CGRect(
                    origin: CGPoint(
                        x: x, y: anchor + (placedContent ? (hasSurfaceForReactions ? -reactionOverlap : spacing) : 0)),
                    size: size)
                reactionsFrame = frame
                placedHanging = true
            case .footer:
                let anchor = bodyBottom ?? bottom
                let x =
                    isOutgoing
                    ? max(bounds.minX, contentMaxX - sideInset - size.width)
                    : max(bounds.minX, min(bounds.maxX - size.width, contentMinX + sideInset))
                frame = CGRect(origin: CGPoint(x: x, y: anchor + footerGap), size: size)
                if let reactions = reactionsFrame {
                    let gap = isOutgoing ? frame.minX - reactions.maxX : reactions.minX - frame.maxX
                    if gap < footerClearance {
                        frame.origin.y = reactions.maxY + footerWrapGap
                    }
                }
                placedHanging = true
            }
            frames.append(frame)
            bottom = max(bottom, frame.maxY)
        }
        return Frames(frames: frames, bodyBottom: bodyBottom, height: bottom - bounds.minY)
    }

    /// Where the pills start: `inset` in from the content's inner edge (the side facing the middle
    /// of the transcript), and kept inside the row when they are wider than the content.
    nonisolated static func reactionsMinX(
        in horizontal: ClosedRange<CGFloat>,
        contentWidth: CGFloat,
        reactionsWidth: CGFloat,
        isOutgoing: Bool,
        inset: CGFloat = 0
    ) -> CGFloat {
        if isOutgoing {
            return max(
                horizontal.lowerBound,
                min(horizontal.upperBound - contentWidth + inset, horizontal.upperBound - reactionsWidth))
        }
        let contentMaxX = horizontal.lowerBound + contentWidth - inset
        return min(horizontal.upperBound, max(contentMaxX, horizontal.lowerBound + reactionsWidth)) - reactionsWidth
    }

    /// The row's width before any cap: the widest part, with the pills and the footer counted at
    /// their insets.
    private static func naturalWidth(sizes: [CGSize], roles: [Role]) -> CGFloat {
        zip(sizes, roles).map { size, role in
            switch role {
            case .content: size.width
            case .reactions, .footer: size.width + sideInset
            }
        }.max() ?? 0
    }

    private static func role(of subview: LayoutSubview) -> Role {
        if subview[MessageRowReactionsKey.self] { return .reactions }
        if subview[MessageRowFooterKey.self] { return .footer }
        return .content
    }

    private static func proposal(for subview: LayoutSubview, width: CGFloat?) -> ProposedViewSize {
        guard let maxWidth = subview[MessageRowMaxWidthKey.self] else {
            return ProposedViewSize(width: width, height: nil)
        }
        return ProposedViewSize(width: width.map { min($0, maxWidth) } ?? maxWidth, height: nil)
    }

    private static func sizes(of subviews: Subviews, width: CGFloat?) -> [CGSize] {
        subviews.map { $0.sizeThatFits(proposal(for: $0, width: width)) }
    }
}

/// Marks the footer (status, time, Edited) inside a `MessageRowContentStack`.
nonisolated struct MessageRowFooterKey: LayoutValueKey {
    static let defaultValue = false
}

/// Marks the reaction pills inside a `MessageRowContentStack`.
nonisolated struct MessageRowReactionsKey: LayoutValueKey {
    static let defaultValue = false
}

/// Marks the message itself inside a `MessageRowContentStack` (its bubble, media, sticker or
/// attachments), as opposed to the sender's name above it and the reactions and status under it.
nonisolated struct MessageRowBodyKey: LayoutValueKey {
    static let defaultValue = false
}

/// The widest a part of a `MessageRowContentStack` is offered; nil offers it the row's width.
nonisolated struct MessageRowMaxWidthKey: LayoutValueKey {
    static let defaultValue: CGFloat? = nil
}

extension VerticalAlignment {
    private enum MessageRowContentBottom: AlignmentID {
        static func defaultValue(in context: ViewDimensions) -> CGFloat {
            context[.bottom]
        }
    }

    /// The bottom of a message row's content above its reactions; see `MessageRowContentStack`.
    static let messageRowContentBottom = VerticalAlignment(MessageRowContentBottom.self)

    private enum MessageRowBodyCenter: AlignmentID {
        static func defaultValue(in context: ViewDimensions) -> CGFloat {
            context.height / 2
        }
    }

    /// The middle of the message itself, leaving out its sender's name and its reactions; see
    /// `MessageRowBodyKey`.
    static let messageRowBodyCenter = VerticalAlignment(MessageRowBodyCenter.self)
}

/// Whether a bubble's hover strip is drawn, and which of its popovers is open for which message.
///
/// One value owned by `MessageBubble`, read and written directly by the strip's popover bindings
/// (K06, P02, T06). The picker's open state used to live in the strip and reach the bubble through
/// an `onChange` copy, and the strip cleared that copy from `onDisappear`. A hover flicker could
/// replace the strip just before the click; the old instance's late `onDisappear` then cleared the
/// flag under a picker that was already open, and the first step off the row toward the picker
/// took the strip, the picker's anchor, and the picker with it. Now there is no copy to fall out of
/// step: the popover's binding is this value.
///
/// The open popover is bound to the message ID that opened it. A pick is accepted only for that
/// message, and `reconcile(with:)` closes the popover when the row stops offering it. The table
/// cell's `.id(rowId)` and the transcript's `.id(chat.id)` tear the whole bubble down on a recycle,
/// chat switch or account switch, so the popover cannot follow the row to another message.
nonisolated struct MessageInlineActionPresentation: Equatable, Sendable {
    enum Popover: Equatable, Sendable {
        case reactionPicker
        /// The full emoji picker, opened straight from the message menu's last palette slot and
        /// anchored on the row's content, which stays mounted while the hover strip comes and goes.
        case fullEmojiPicker
        /// The quick-reaction bar a press and hold on the bubble shows above it (M-29).
        case reactionBar

        /// Whether the popover opens from the hover strip, which then stays up as its anchor. The
        /// full emoji picker and the press-and-hold bar open from the message itself.
        var isAnchoredOnStrip: Bool { self == .reactionPicker }
    }

    /// What the row currently allows. The strip's popovers close when it stops allowing them.
    struct Eligibility: Equatable, Sendable {
        let messageID: String
        let supportsChatActions: Bool
        let canReact: Bool
        let isSelectionMode: Bool

        func permitsPicker(for id: String) -> Bool {
            messageID == id && supportsChatActions && !isSelectionMode && canReact
        }
    }

    private var eligibility: Eligibility?

    private(set) var popover: Popover?
    private(set) var messageID: String?
    /// The pointer is over the bubble's row.
    var isHoveringRow = false
    /// The pointer is over the strip itself, which can overhang the row's edge on a short bubble.
    var isHoveringStrip = false

    func isPresented(_ popover: Popover, for messageID: String) -> Bool {
        self.popover == popover && self.messageID == messageID
    }

    /// The setter behind a popover's `isPresented` binding. A `false` only closes that popover for
    /// that message, so SwiftUI resetting one binding cannot close the other popover.
    mutating func setPresented(_ isPresented: Bool, _ popover: Popover, for messageID: String) {
        if isPresented {
            guard eligibility?.permitsPicker(for: messageID) != false else { return }
            self.popover = popover
            self.messageID = messageID
        } else if self.isPresented(popover, for: messageID) {
            dismiss()
        }
    }

    /// The strip shows while the pointer is over the row or the strip, and for as long as one of
    /// its own popovers is open, except during multi-message selection mode where per-message hover
    /// actions are suppressed. Leaving the row on the way into the picker does not remove the
    /// picker's anchor. A popover anchored on the message does not hold the strip up.
    func showsStrip(supportsChatActions: Bool, isSelectionMode: Bool) -> Bool {
        supportsChatActions && !isSelectionMode
            && (isHoveringRow || isHoveringStrip || popover?.isAnchoredOnStrip == true)
    }

    /// Whether a pick from the open picker may be sent to `messageID`.
    func acceptsReactionPick(for messageID: String) -> Bool {
        isPresented(.reactionPicker, for: messageID) || isPresented(.fullEmojiPicker, for: messageID)
    }

    /// Whether any of the strip's popovers, or the press-and-hold bar, is open on `messageID`, so
    /// the row keeps the target highlight the message menu gives it.
    func isPresentingAny(for messageID: String) -> Bool {
        popover != nil && self.messageID == messageID
    }

    /// Closes an open popover that the row no longer offers: another message, a row that has lost
    /// its chat actions, selection mode, or a message that can no longer take reactions.
    mutating func reconcile(with eligibility: Eligibility) {
        self.eligibility = eligibility
        if let messageID, !eligibility.permitsPicker(for: messageID) { dismiss() }
    }

    private mutating func dismiss() {
        popover = nil
        messageID = nil
    }
}

/// What the reaction viewer needs from outside its own model: how to name a reactor, draw and load
/// a custom emoji, and add or remove the viewer's reaction. Closures rather than the workspace, so
/// the popover can be previewed and tested with plain values.
struct MessageReactionDetailsDependencies {
    var reactor: (String) -> ReactionReactorDisplay
    var emojiImage: (MessageReaction) -> NSImage? = { _ in nil }
    var loadEmojiImages: ([MessageReaction]) -> Void = { _ in }
    /// Reactors the complete read named, so ones outside the window's identity preview get a name
    /// from the profile directory instead of a short key.
    var requestProfiles: (Set<String>) -> Void = { _ in }
    /// Takes back the viewer's reaction from their own reactor row, confirming as the React
    /// control does when that retracts their other reactions too. Nil where the viewer cannot act
    /// on the message.
    var removeOwnReaction: ((MessageReaction) -> Void)?
    /// The configured quick reactions, offered by the viewer's React control.
    var quickReactions: [String] = []
    /// The chat's custom emoji, offered in the React control's full picker. Nil offers Unicode only.
    var customEmoji: CustomEmojiPickerContent?
    /// Sends a React-control pick, already resolved against the complete list the popover shows:
    /// an emoji the viewer holds is a removal. Nil where the viewer cannot react, which hides the
    /// React control. The picker's selection marks come from the same list, never from the caller.
    var react: ((MessageReactionPick) -> Void)?
}

/// Reaction viewer: a horizontal "All / per-emoji" filter row over a list of reactors (avatar +
/// name + their emoji). Your own row can be clicked to remove your reaction, and the React control
/// beside the filters adds one without leaving the popover.
///
/// It lists MDK's complete `messageReactions` read, not only the conversation window's bounded
/// preview. A preview that is already complete shows at once, so a small tally opens with no wait;
/// a truncated one waits for the read, with a spinner only once the read is slower than
/// `MessageReactionDetailsPresentation.loadingIndicatorDelay`.
struct MessageReactionDetailsView: View {
    let model: MessageReactionsViewModel
    /// The window's preview for the message, which carries the viewer's own react or un-react
    /// before the complete read catches up.
    let projected: MessageReactionDetails
    @Binding var selectedEmoji: String?
    let dependencies: MessageReactionDetailsDependencies

    init(
        model: MessageReactionsViewModel,
        projected: MessageReactionDetails,
        selectedEmoji: Binding<String?>,
        dependencies: MessageReactionDetailsDependencies
    ) {
        self.model = model
        self.projected = projected
        self._selectedEmoji = selectedEmoji
        self.dependencies = dependencies
    }

    var body: some View {
        let content = model.content(projected: projected)
        VStack(spacing: 0) {
            switch content {
            case .details(let details, let refreshFailed):
                let selection = MessageReactionDetailsPresentation.selection(
                    selectedEmoji, availableEmojis: details.reactions.map(\.emoji))
                HStack(spacing: 0) {
                    MessageReactionFilterRow(
                        details: details,
                        selectedEmoji: selection,
                        emojiImage: dependencies.emojiImage
                    ) { selectedEmoji = $0 }
                    if let react = dependencies.react {
                        MessageReactionAddButton(
                            quickReactions: dependencies.quickReactions,
                            selectedEmojis: details.selectedEmojis,
                            customEmoji: dependencies.customEmoji
                        ) { emoji in
                            react(details.pick(emoji))
                        }
                        .padding(.trailing, 14)
                    }
                }
                Divider()
                if refreshFailed {
                    MessageReactionRefreshFailedRow { model.retry() }
                }
                MessageReactionReactorList(
                    details: details,
                    selectedEmoji: selection,
                    removesSeveralReactions: projected.omittedKinds > 0
                        || details.unreactMayRemoveSeveralReactions,
                    dependencies: dependencies
                )
                .task(id: details.reactions) {
                    dependencies.loadEmojiImages(details.reactions)
                }
            case .loading:
                MessageReactionDetailsLoadingView(showsIndicator: model.showsLoadingIndicator)
                    .frame(height: MessageReactionDetailsLayout.stateHeight)
            case .failed:
                ContentUnavailableView {
                    Label(L10n.string("Couldn’t load reactions"), systemImage: "exclamationmark.triangle")
                } actions: {
                    Button(L10n.string("Retry")) { model.retry() }
                        .wnSecondaryButtonStyle()
                }
                .frame(height: MessageReactionDetailsLayout.stateHeight)
            case .empty:
                ContentUnavailableView {
                    Label(L10n.string("No reactions"), systemImage: "face.smiling")
                } description: {
                    Text(L10n.string("This message has no reactions, or it’s no longer available."))
                }
                .frame(height: MessageReactionDetailsLayout.stateHeight)
            }
        }
        // As tall as what it lists, up to a cap past which the reactor list scrolls
        // (`MessageReactionReactorList`), so one reaction does not open a mostly empty page.
        .frame(width: MessageReactionDetailsLayout.width, alignment: .top)
        // An opaque page, as the pickers have, so the bubbles under the popover never read through.
        .messagePopoverPageBackground()
        .task(id: model.reactorAccountIds) {
            dependencies.requestProfiles(model.reactorAccountIds)
        }
    }
}

private enum MessageReactionDetailsLayout {
    static let width: CGFloat = 320
    /// The most the popover grows to.
    static let maxHeight: CGFloat = 420
    /// The filters and the divider above the reactor list.
    static let headerHeight: CGFloat = 51
    /// The loading, failed and empty states, which have no list to size to.
    static let stateHeight: CGFloat = 220
    /// The most the reactor list takes before it scrolls.
    static var maxListHeight: CGFloat { maxHeight - headerHeight }
}

private struct MessageReactionDetailsLoadingView: View {
    let showsIndicator: Bool

    var body: some View {
        Group {
            if showsIndicator {
                ProgressView()
                    .controlSize(.small)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

private struct MessageReactionRefreshFailedRow: View {
    let onRetry: () -> Void

    var body: some View {
        HStack(spacing: 8) {
            Text(L10n.string("Couldn’t refresh reactions."))
                .font(.caption)
                .foregroundStyle(WNColor.intentionErrorContent)
            Spacer(minLength: 8)
            Button(L10n.string("Retry"), action: onRetry)
                .wnSecondaryButtonStyle()
                .controlSize(.small)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 6)
    }
}

private struct MessageReactionFilterRow: View {
    let details: MessageReactionDetails
    let selectedEmoji: String?
    let emojiImage: (MessageReaction) -> NSImage?
    let onSelect: (String?) -> Void

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                MessageReactionFilterPill(isSelected: selectedEmoji == nil, count: details.totalCount) {
                    onSelect(nil)
                } label: {
                    Text(L10n.string("All"))
                }
                ForEach(details.reactions) { reaction in
                    MessageReactionFilterPill(isSelected: selectedEmoji == reaction.emoji, count: reaction.count) {
                        onSelect(reaction.emoji)
                    } label: {
                        ReactionEmojiGlyph(emoji: reaction.emoji, image: emojiImage(reaction))
                    }
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
        }
    }
}

/// Opens the same quick-reaction picker as the hover React control. It sits outside the filters'
/// scroll view so it stays reachable however many emoji kinds the message carries.
private struct MessageReactionAddButton: View {
    @State private var isPickerPresented = false
    @State private var isHovering = false
    let quickReactions: [String]
    let selectedEmojis: Set<String>
    let customEmoji: CustomEmojiPickerContent?
    let onPick: (String) -> Void

    var body: some View {
        Button {
            isPickerPresented = true
        } label: {
            Image(systemName: "face.smiling")
                .font(.caption.weight(.semibold))
                // A filter pill at rest: a button on a `background*` surface takes the
                // fill/fill-content pair.
                .foregroundStyle(WNColor.fillContentSecondary)
                .frame(width: 30, height: 30)
                .background(isHovering ? WNColor.fillSecondaryHover : WNColor.fillSecondary, in: Circle())
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .onHover { isHovering = $0 }
        .accessibilityLabel(L10n.string("React"))
        .help(L10n.string("React"))
        // Above, as the hover React control's picker opens.
        .popover(isPresented: $isPickerPresented, arrowEdge: .top) {
            QuickReactionPicker(
                emojis: quickReactions, selectedEmojis: selectedEmojis, customEmoji: customEmoji
            ) { emoji in
                isPickerPresented = false
                onPick(emoji)
            }
        }
    }
}

private struct MessageReactionFilterPill<Label: View>: View {
    @State private var isHovering = false
    let isSelected: Bool
    let count: Int
    let action: () -> Void
    @ViewBuilder let label: Label

    var body: some View {
        Button(action: action) {
            HStack(spacing: 5) {
                label
                Text(verbatim: "\(count)")
                    .font(.caption2.weight(.semibold).monospacedDigit())
            }
            .font(.caption.weight(.semibold))
            // The viewer's filter pills are buttons on a `background*` surface, so they take the
            // fill/fill-content pairs: `fillPrimary` when active, `fillSecondary` at rest.
            .foregroundStyle(isSelected ? WNColor.fillContentPrimary : WNColor.fillContentSecondary)
            .padding(.horizontal, 12)
            .frame(minHeight: 30)
            .background(pillFill, in: Capsule())
        }
        .buttonStyle(.plain)
        .onHover { isHovering = $0 }
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    private var pillFill: Color {
        if isSelected { return WNColor.fillPrimary }
        return isHovering ? WNColor.fillSecondaryHover : WNColor.fillSecondary
    }
}

private struct MessageReactionReactorList: View {
    let details: MessageReactionDetails
    let selectedEmoji: String?
    let removesSeveralReactions: Bool
    let dependencies: MessageReactionDetailsDependencies

    fileprivate struct Row: Identifiable {
        let reactor: ReactionReactorDisplay
        let reaction: MessageReaction
        var id: String { "\(reactor.accountIdHex)|\(reaction.emoji)" }
    }

    /// The full height of the rows, measured, so the list is only as tall as what it holds.
    @State private var contentHeight: CGFloat = 0

    var body: some View {
        let rows = rows
        ScrollView {
            LazyVStack(spacing: 0) {
                ForEach(rows) { row in
                    MessageReactionReactorRow(
                        row: row,
                        emojiImage: dependencies.emojiImage(row.reaction),
                        removesSeveralReactions: removesSeveralReactions,
                        onRemove: row.reactor.isSelf && row.reaction.canRemoveOwnReaction
                            ? dependencies.removeOwnReaction : nil
                    )
                    if row.id != rows.last?.id {
                        Divider().padding(.leading, 54)
                    }
                }
            }
            .padding(.vertical, 4)
            .onGeometryChange(for: CGFloat.self) { proxy in
                proxy.size.height
            } action: { height in
                contentHeight = height
            }
        }
        // Until the rows are measured the list takes its cap, as the popover used to throughout.
        .frame(
            height: contentHeight > 0
                ? min(contentHeight, MessageReactionDetailsLayout.maxListHeight)
                : MessageReactionDetailsLayout.maxListHeight
        )
    }

    private var rows: [Row] {
        let filtered =
            selectedEmoji.map { emoji in details.reactions.filter { $0.emoji == emoji } } ?? details.reactions
        let unsorted = filtered.flatMap { reaction in
            reaction.senders.map { Row(reactor: dependencies.reactor($0), reaction: reaction) }
        }
        // Local account first, then by display name.
        return unsorted.sorted { lhs, rhs in
            if lhs.reactor.isSelf != rhs.reactor.isSelf { return lhs.reactor.isSelf }
            let comparison = lhs.reactor.name.localizedCaseInsensitiveCompare(rhs.reactor.name)
            return comparison == .orderedSame
                ? lhs.reactor.accountIdHex < rhs.reactor.accountIdHex
                : comparison == .orderedAscending
        }
    }
}

private struct MessageReactionReactorRow: View {
    @State private var isHovering = false
    let row: MessageReactionReactorList.Row
    let emojiImage: NSImage?
    let removesSeveralReactions: Bool
    let onRemove: ((MessageReaction) -> Void)?

    var body: some View {
        if let onRemove {
            // A `Button` (not a tap gesture) so removing your reaction is keyboard/VoiceOver
            // reachable.
            Button {
                onRemove(row.reaction)
            } label: {
                MessageReactionReactorRowContent(
                    row: row, emojiImage: emojiImage, removeHint: removeHint, isHovering: isHovering)
            }
            .buttonStyle(.plain)
            .onHover { isHovering = $0 }
        } else {
            MessageReactionReactorRowContent(row: row, emojiImage: emojiImage, removeHint: nil, isHovering: false)
        }
    }

    private var removeHint: String {
        removesSeveralReactions
            ? L10n.string("Click to remove all your reactions") : L10n.string("Click to remove")
    }
}

private struct MessageReactionReactorRowContent: View {
    let row: MessageReactionReactorList.Row
    let emojiImage: NSImage?
    let removeHint: String?
    let isHovering: Bool

    var body: some View {
        HStack(spacing: 10) {
            ProfileImageAvatarView(
                seed: row.reactor.accountIdHex,
                initials: row.reactor.name,
                sanitizedPictureURL: row.reactor.sanitizedPictureURL,
                size: 32,
                isSelected: false
            )
            VStack(alignment: .leading, spacing: 1) {
                Text(row.reactor.isSelf ? L10n.string("You") : row.reactor.name)
                    .font(.subheadline)
                    .foregroundStyle(WNColor.textPrimary)
                    .lineLimit(1)
                if let removeHint {
                    Text(removeHint)
                        .font(.caption)
                        .foregroundStyle(WNColor.messageReceivedSecondaryContent)
                }
            }
            Spacer(minLength: 8)
            ReactionEmojiGlyph(emoji: row.reaction.emoji, image: emojiImage, size: 20)
                .font(.body)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .background(isHovering ? WNColor.fillTertiaryHover : .clear)
        .contentShape(Rectangle())
    }
}

#if DEBUG
    private enum MessageReactionDetailsPreviewData {
        static let me = String(repeating: "11", count: 32)
        static let names = [
            me: "Pepi", String(repeating: "22", count: 32): "Ana", String(repeating: "33", count: 32): "Bruno",
        ]

        static let projected = MessageReactionDetails(
            reactions: [
                MessageReaction(emoji: "👍", count: 3, isOwn: true, senders: [me, String(repeating: "22", count: 32)]),
                MessageReaction(emoji: "🔥", count: 1, isOwn: false, senders: [String(repeating: "33", count: 32)]),
            ],
            omittedKinds: 1,
            totalCount: 5
        )

        struct ReadFailure: Error {}

        static func model(
            loadingIndicatorDelay: Duration = MessageReactionDetailsPresentation.loadingIndicatorDelay,
            _ load: @escaping MessageReactionsViewModel.Loader
        ) -> MessageReactionsViewModel {
            let model = MessageReactionsViewModel(
                messageIdHex: "message", viewerAccountIdHex: me, loadingIndicatorDelay: loadingIndicatorDelay,
                load: load)
            model.start()
            return model
        }

        static func model(_ reactions: [TimelineUserReactionFfi]) -> MessageReactionsViewModel {
            model { reactions }
        }

        static let complete =
            names.keys.sorted().enumerated().map { index, sender in
                TimelineUserReactionFfi(
                    reactionMessageIdHex: "r\(index)", targetMessageIdHex: "message", sender: sender, emoji: "👍",
                    reactedAt: UInt64(index))
            } + [
                TimelineUserReactionFfi(
                    reactionMessageIdHex: "r9", targetMessageIdHex: "message",
                    sender: String(repeating: "33", count: 32),
                    emoji: "🔥", reactedAt: 9),
                TimelineUserReactionFfi(
                    reactionMessageIdHex: "r10", targetMessageIdHex: "message",
                    sender: String(repeating: "44", count: 32),
                    emoji: "🎉", reactedAt: 10),
            ]

        static let dependencies = MessageReactionDetailsDependencies(
            reactor: { id in
                ReactionReactorDisplay(
                    accountIdHex: id, name: names[id] ?? DisplayText.short(id), sanitizedPictureURL: nil,
                    isSelf: id == me)
            },
            removeOwnReaction: { _ in },
            quickReactions: ChatReactionDefaults.quick,
            react: { _ in }
        )
    }

    #Preview("Reaction chips – Light & Dark") {
        HStack(spacing: 16) {
            MessageReactionChips(
                reactions: MessageReactionDetailsPreviewData.projected.reactions,
                omittedKinds: 2
            ) { _ in }
            .padding()
            .background(WNColor.backgroundPrimary)
            .environment(\.colorScheme, .light)

            MessageReactionChips(
                reactions: MessageReactionDetailsPreviewData.projected.reactions,
                omittedKinds: 2
            ) { _ in }
            .padding()
            .background(WNColor.backgroundPrimary)
            .environment(\.colorScheme, .dark)
        }
    }

    #Preview("Reaction details") {
        @Previewable @State var selected: String?
        MessageReactionDetailsView(
            model: MessageReactionDetailsPreviewData.model(MessageReactionDetailsPreviewData.complete),
            projected: MessageReactionDetailsPreviewData.projected,
            selectedEmoji: $selected,
            dependencies: MessageReactionDetailsPreviewData.dependencies
        )
    }

    #Preview("Reaction details – loading") {
        @Previewable @State var selected: String?
        // The preview tally is truncated, so it waits on a read that never answers.
        MessageReactionDetailsView(
            model: MessageReactionDetailsPreviewData.model(loadingIndicatorDelay: .zero) {
                Thread.sleep(forTimeInterval: 3600)
                return []
            },
            projected: MessageReactionDetailsPreviewData.projected,
            selectedEmoji: $selected,
            dependencies: MessageReactionDetailsPreviewData.dependencies
        )
    }

    #Preview("Reaction details – failed") {
        @Previewable @State var selected: String?
        MessageReactionDetailsView(
            model: MessageReactionDetailsPreviewData.model { throw MessageReactionDetailsPreviewData.ReadFailure() },
            projected: MessageReactionDetailsPreviewData.projected,
            selectedEmoji: $selected,
            dependencies: MessageReactionDetailsPreviewData.dependencies
        )
    }

    #Preview("Reaction details – empty") {
        @Previewable @State var selected: String?
        MessageReactionDetailsView(
            model: MessageReactionDetailsPreviewData.model([]),
            // The viewer's own reactions follow the window, so an empty state needs an empty one.
            projected: MessageReactionDetails(reactions: []),
            selectedEmoji: $selected,
            dependencies: MessageReactionDetailsPreviewData.dependencies
        )
    }
#endif

extension View {
    /// An opaque system page behind a message popover's content (the quick reactions, reaction
    /// details), so the transcript's high-contrast bubbles never read through it.
    ///
    /// The page sits inside the popover, inset from its rounded edge, so the system popover keeps
    /// its own material, rim and shadow around it. A presentation background is deliberately not
    /// used: it replaces the popover's chrome, which left a white page with no visible boundary
    /// over a white transcript.
    func messagePopoverPageBackground() -> some View {
        background {
            RoundedRectangle(cornerRadius: MessagePopoverPageMetrics.cornerRadius, style: .continuous)
                .inset(by: MessagePopoverPageMetrics.inset)
                .fill(Color(nsColor: .windowBackgroundColor))
        }
    }
}

private enum MessagePopoverPageMetrics {
    /// Roughly the popover's own corner radius, so the inset page follows its outline instead of
    /// drawing a tighter corner inside it. macOS 26 popovers are rounder than earlier ones.
    static var cornerRadius: CGFloat {
        if #available(macOS 26.0, *) {
            return 22
        }
        return 16
    }
    /// Keeps the page off the popover's rim.
    static let inset: CGFloat = 1
}
