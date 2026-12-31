import AppKit
import MarmotKit
import SwiftUI

/// The reaction details popover's body. It is the only view that reads
/// `conversationModel.reactionDetails`, so opening or closing one message's popover cannot widen
/// the observation of every bubble with reactions.
private struct MessageReactionDetailsPopoverContent: View {
    let conversationModel: ConversationViewModel
    let message: MessageItem
    @Binding var selectedEmoji: String?
    let dependencies: MessageReactionDetailsDependencies

    var body: some View {
        if let model = conversationModel.reactionDetails, model.messageIdHex == message.id {
            MessageReactionDetailsView(
                model: model,
                projected: MessageReactionDetails(projectedFrom: message),
                selectedEmoji: $selectedEmoji,
                dependencies: dependencies
            )
        }
    }
}

/// A reaction removal held for confirmation, with the details model whose complete list it was
/// resolved against (nil for a hover-strip or context-menu pick), so confirming re-validates it
/// against the same reactions.
private struct PendingReactionRemoval: Equatable {
    /// Each request is its own confirmation, even for the same pick.
    let id = UUID()
    let pick: MessageReactionPick
    let completeRead: MessageReactionsViewModel?

    static func == (lhs: Self, rhs: Self) -> Bool { lhs.id == rhs.id }
}

struct MessageBubble: View {
    @Environment(WorkspaceState.self) private var workspace
    /// Whether this row sits in a faded band (under the toolbar or above the composer).
    @Environment(\.transcriptCellVisibility) private var cellVisibility
    @Environment(\.conversationHoverSelectionCoordinator) private var hoverSelectionCoordinator
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.messageSearchHighlight) private var searchHighlight
    /// Custom emoji are uploaded media too: a pending invitation's, or a blocked sender's, do not
    /// download as the message renders.
    @Environment(\.mediaAutoDownloadPolicy) private var mediaAutoDownloadPolicy
    @Environment(\.initialRowHover) private var initialRowHover
    /// Hover and the hover strip's open popover. See `MessageInlineActionPresentation`.
    @State private var inlineActionPresentation = MessageInlineActionPresentation()
    /// The hover strip's own width, measured. See `inlineActions`.
    @State private var inlineActionWidth: CGFloat = 0
    /// The row's whole width and its content's, measured only for a row with media, whose strip
    /// may carry Download. See `foldsDownloadIntoMenu`.
    @State private var rowWidth: CGFloat = 0
    @State private var contentWidth: CGFloat = 0
    @State private var isSelectable = false
    /// The message menu is open on this row; see `ConversationHoverSelectionCoordinator`.
    @State private var isMenuTarget = false
    /// Owned here, above the selection gate, so the link geometry the body text recorded
    /// survives the gate's branch flip on hover. See `MessageLinkRegions`.
    @State private var linkRegions = MessageLinkRegions()
    /// Whether the message collapses behind Read more, decided once per message value rather than
    /// on every hover pass (`MessageBodyCollapseMemo`).
    @State private var bodyCollapse = MessageBodyCollapseMemo()
    @State private var reactionChipAnchor = ComposerControlAnchor(primaryClicksOnly: true)
    @State private var isReactionViewerPresented = false
    @State private var reactionViewerEmoji: String?
    /// Clock the delivery marker is resolved against, advanced once this row's send has been
    /// unconfirmed long enough to stop reading as "Sending". Separate from the shared
    /// `timestampReferenceDate`, which only moves on calendar-day changes.
    @State private var deliveryClock = Date.now
    /// The open Report Message sheet's model, built when Report is picked.
    @State private var reportModel: ReportMessageViewModel?
    @Environment(\.initialReactionRemoval) private var initialRemoval
    @Environment(\.initialReport) private var initialReport
    @Environment(\.initialBlockTarget) private var initialBlockTarget
    /// The author a picked Block is waiting on confirmation for.
    @State private var blockTarget: MessageBlockTarget?
    /// A picked removal that would also retract the account's other reactions, held for
    /// confirmation. Owned here because the context menu that picks it is gone by the time the
    /// dialog shows.
    @State private var reactionPendingRemoval: PendingReactionRemoval?
    let message: MessageItem
    let safetyModel: GroupSafetyViewModel
    let customEmojiImages: CustomEmojiImageStore
    /// Owns the reaction details popover's model, so its read follows the conversation's window.
    let conversationModel: ConversationViewModel
    /// Whether this conversation is a direct chat. Defaults to `true` so an unknown chat never
    /// exposes group reports or group sender chrome, and bubbles never observe `workspace.selectedChat`.
    var isDirect = true
    /// The person a direct chat is with, whose messages need no name; see `showsSenderIdentity`.
    let directPeerAccountIdHex: String?
    /// Whether in-chat Find is currently open.
    var isSearchActive = false
    /// Whether this conversation is read-only (pending invitation, left/ended group, blocked peer).
    let isReadOnly: Bool
    let showsDebugMetadata: Bool
    let timestampReferenceDate: Date
    let timestampLocale: Locale
    /// Where the row sits in its run of messages from one person: the sender's name heads the run,
    /// their avatar and the routine timestamp close it.
    var cluster: MessageClusterPosition = .standalone
    /// The reader opened this long message with "Read more". Owned by the conversation, not the
    /// bubble: a table cell is rebuilt when its row scrolls away, and the choice must outlive it.
    var isBodyExpanded = false
    let onOpenImageGallery: (MessageImageGalleryPresentation) -> Void
    let onNavigateToMessage: (String) -> Void

    /// Gap between the row's stacked parts — sender name, media, bubble, reactions.
    private static let contentSpacing: CGFloat = 6

    var body: some View {
        // Alignment is done with a fill-frame + opposite-side padding rather than the old
        // `HStack { Spacer(minLength: 72); … }`. Two flexible `Spacer`s plus the nested
        // `maxWidth` frames formed an underdetermined flexible-width system that SwiftUI
        // re-solved on every `sizeThatFits` — and the transcript's lazy stack issues dozens
        // of those per row while resolving the bottom scroll anchor. Frame-alignment is a
        // single deterministic pass with the same result: bubble pinned to its side, the strip's reserve
        // gutter opposite. See whitenoise-mac#205 (scroll-layout hangs).
        MessageRowContentStack(
            isOutgoing: message.isOutgoing, spacing: Self.contentSpacing,
            hasSurfaceForReactions: hasSurfaceForReactions
        ) {
            if showsSenderIdentity, cluster.startsCluster {
                if showsSenderContactLink {
                    Button {
                        Task { await workspace.showContactDetails(for: message) }
                    } label: {
                        Text(message.senderName)
                            .font(MessageTypography.senderName)
                            .foregroundStyle(WNColor.messageReceivedSecondaryContent)
                            .padding(.horizontal, 4)
                    }
                    .buttonStyle(.plain)
                    .pointerStyle(.link)
                    .accessibilityLabel(
                        String(format: L10n.string("View contact %@"), message.senderName)
                    )
                } else {
                    Text(message.senderName)
                        .font(MessageTypography.senderName)
                        .foregroundStyle(WNColor.messageReceivedSecondaryContent)
                        .padding(.horizontal, 4)
                }
            }

            // A sticker stands alone, above any caption or quote that came with it.
            if let sticker = message.sticker, let stickers = conversationModel.stickers {
                MessageStickerView(
                    library: stickers, loadingPreference: workspace.preferences.stickerLoading, sticker: sticker,
                    isOutgoing: message.isOutgoing,
                    isHeld: mediaAutoDownloadPolicy.requiresManualDownload(for: message)
                )
                .padding(.horizontal, 4)
                .simultaneousGesture(
                    TapGesture(count: 2).onEnded { handleDoubleClickReaction() },
                    including: isDoubleClickReactionEnabled ? .all : .subviews
                )
                .layoutValue(key: MessageRowBodyKey.self, value: true)
            }

            if usesBubbleSurface {
                // The stack caps the bubble's width itself, so the bubble reports the width it
                // draws and reactions hang from its real edge.
                bubbleContent
                    .layoutValue(key: MessageRowMaxWidthKey.self, value: Self.maxBubbleWidth)
                    .layoutValue(key: MessageRowBodyKey.self, value: true)
            }

            if message.supportsChatActions && !displayedReactions.isEmpty {
                MessageReactionChips(
                    reactions: displayedReactions,
                    omittedKinds: message.omittedReactionKinds,
                    emojiImages: reactionEmojiImages
                ) { emoji in
                    if isReactionViewerPresented {
                        if reactionViewerEmoji == emoji {
                            isReactionViewerPresented = false
                        } else {
                            reactionViewerEmoji = emoji
                        }
                        return
                    }
                    reactionViewerEmoji = emoji
                    // The read starts before the popover's first frame, so a truncated preview
                    // shows the read in flight rather than an empty list.
                    conversationModel.showReactionDetails(messageIdHex: message.id)
                    isReactionViewerPresented = true
                }
                .background(ComposerControlAnchorView(anchor: reactionChipAnchor))
                // Keyed on the policy too, so accepting the invitation or unblocking a reactor
                // loads what it held back.
                .task(id: ReactionArtworkLoadKey(reactions: message.reactions, policy: mediaAutoDownloadPolicy)) {
                    guard !mediaAutoDownloadPolicy.isPendingInvitation, !mediaAutoDownloadPolicy.isLockdownModeEnabled
                    else { return }
                    customEmojiImages.loadReactions(message.reactions, policy: mediaAutoDownloadPolicy)
                }
                // Over the bubble's bottom edge, toward the middle of the transcript, as on iOS
                // (`MessageRowContentStack`, M-195).
                // Sideways into the open transcript, as every other reaction popover opens, so it
                // covers neither the message nor the ones around it.
                .messageGlassPanel(
                    isPresented: isReactionViewerPresented,
                    isOutgoing: message.isOutgoing,
                    opener: reactionChipAnchor,
                    onClose: { isReactionViewerPresented = false }
                ) {
                    MessageReactionDetailsPopoverContent(
                        conversationModel: conversationModel,
                        message: message,
                        selectedEmoji: $reactionViewerEmoji,
                        dependencies: reactionDetailsDependencies
                    )
                }
                .onChange(of: isReactionViewerPresented) { _, isPresented in
                    if !isPresented {
                        conversationModel.dismissReactionDetails(messageIdHex: message.id)
                    }
                }
                // Selection mode takes the message's other pickers away too.
                .onChange(of: workspace.isTimelineSelectionMode) { _, isSelecting in
                    if isSelecting { isReactionViewerPresented = false }
                }
                // A transcript cell can be recycled or torn down with its popover up, and then no
                // `false` is ever observed; the model would keep re-reading on every revision.
                // Dismissal is guarded by message id, so running it twice is harmless.
                .onDisappear {
                    isReactionViewerPresented = false
                    conversationModel.dismissReactionDetails(messageIdHex: message.id)
                }
                .layoutValue(key: MessageRowReactionsKey.self, value: true)
            }

            // Every kind of message carries its status, time and Edited on one line under it, on
            // its outer side, as on iOS (M-196): never inside the bubble or on a photo's corner.
            if showsBubbleMetadata || showsRetryAction {
                compactMetadata()
                    .layoutValue(key: MessageRowFooterKey.self, value: true)
            }
        }
        .modifier(
            MessageDoubleClickReactionAccessibilityModifier(
                isEnabled: isDoubleClickReactionEnabled,
                title: doubleClickReactionActionTitle,
                action: handleDoubleClickReaction
            )
        )
        .onGeometryChange(for: CGFloat.self) { [measuresGutter = self.measuresGutter] proxy in
            measuresGutter ? proxy.size.width : 0
        } action: { width in
            contentWidth = width
        }
        // Level with the sticker itself, not the middle of its name, reactions and footer.
        .overlay(
            alignment: Alignment(horizontal: message.isOutgoing ? .leading : .trailing, vertical: .messageRowBodyCenter)
        ) {
            if !usesBubbleSurface {
                inlineActions
            }
        }
        .animation(reduceMotion ? nil : .smooth(duration: 0.12), value: showsInlineActions)
        // The full emoji picker the message menu's last palette slot opens. Anchored here, on the
        // row's own content, rather than on the hover strip: the strip is only mounted while the
        // pointer is on the row, and a menu that has just closed leaves it unmounted, so a popover
        // aimed at it had nothing to open from. It opens sideways into the open transcript beside
        // the message — past a received bubble's trailing edge, a sent one's leading edge — because
        // the picker is taller than most rows: above or below, it covers the neighbouring messages,
        // and from a received bubble it reaches back across the sidebar.
        .messageGlassPanel(
            isPresented: inlineActionPresentation.isPresented(.fullEmojiPicker, for: message.id),
            isOutgoing: message.isOutgoing,
            onClose: closeFullEmojiPicker
        ) {
            // Opened from the menu's quick reactions, so Recently Used leaves those out.
            ChatEmojiPicker(
                custom: .conversation(conversationModel), recentExclusions: Set(workspace.quickReactions),
                defaults: workspace.preferences.defaults,
                onDismiss: closeFullEmojiPicker
            ) { [message] emoji in
                guard inlineActionPresentation.acceptsReactionPick(for: message.id) else { return }
                inlineActionPresentation.setPresented(false, .fullEmojiPicker, for: message.id)
                pickReaction(emoji)
            }
        }
        // A message a menu or a reaction picker is acting on stays marked on
        // its own surface: a bubble takes its fill's next step (`BubbleBackground`); a row with no
        // bubble (a sticker, an album, a file) takes a quiet rounded fill around its content.
        .background {
            if !drawsBubbleFill, isActionTarget {
                RoundedRectangle(cornerRadius: MessageBubbleShape.cornerRadius, style: .continuous)
                    .fill(WNColor.fillSecondaryHover)
                    .padding(-4)
                    .allowsHitTesting(false)
            }
        }
        .frame(maxWidth: 660, alignment: message.isOutgoing ? .trailing : .leading)
        .frame(maxWidth: .infinity, alignment: message.isOutgoing ? .trailing : .leading)
        // The open side keeps room for the hover strip's React, Reply and More (reaching into the
        // side margin), so a full-width bubble in a narrow pane never has the strip drawn over it.
        .padding(message.isOutgoing ? .leading : .trailing, Self.openSideReserve)
        // A sent bubble ends on the side line at rest and steps in while selecting, clear of
        // selection mode's mark column.
        .padding(
            .trailing,
            message.isOutgoing
                ? MessageSelectionMark.contentClearance(isSelecting: workspace.isTimelineSelectionMode) : 0
        )
        // Sender avatar in a leading gutter for incoming messages that name their sender (never own). Every
        // row of a run keeps the gutter so its bubbles line up; only the run's last row fills it.
        .padding(.leading, showsSenderIdentity ? 36 : 0)
        .onGeometryChange(for: CGFloat.self) { [measuresGutter = self.measuresGutter] proxy in
            measuresGutter ? proxy.size.width : 0
        } action: { width in
            rowWidth = width
        }
        // Selection mode's marks share one column inside the selection band's leading end, level
        // with the middle of the message itself rather than of its name and reactions.
        .overlay(alignment: Alignment(horizontal: .leading, vertical: .messageRowBodyCenter)) {
            if showsSelectionMark {
                MessageSelectionMark(isSelected: workspace.selectedTimelineMessageIds.contains(message.id))
                    .offset(x: MessageSelectionMark.leadingOffset)
            }
        }
        // Level with the bottom of the message itself, not of the reactions hanging under it.
        .overlay(alignment: Alignment(horizontal: .leading, vertical: .messageRowContentBottom)) {
            if showsSenderIdentity, cluster.endsCluster {
                Button {
                    Task { await workspace.showContactDetails(for: message) }
                } label: {
                    ProfileImageAvatarView(
                        seed: message.senderAccountIdHex,
                        initials: message.senderName,
                        sanitizedPictureURL: message.senderSanitizedPictureURL,
                        localImagePayload: message.senderImagePayload,
                        profileID: message.senderAccountIdHex,
                        size: 28,
                        isSelected: false
                    )
                }
                .buttonStyle(.plain)
                .pointerStyle(.link)
                .accessibilityLabel(
                    String(format: L10n.string("View contact %@"), message.senderName)
                )
                .allowsHitTesting(!workspace.isTimelineSelectionMode)
                .padding(.bottom, 2)
            }
        }
        .contentShape(Rectangle())
        .contextMenu {
            if !workspace.isTimelineSelectionMode {
                MessageContextMenuItems(
                    message: message,
                    onReactionPick: pickReaction,
                    onShowReactionPicker: showReactionPicker,
                    moderation: moderationActions,
                    translation: conversationModel.translation,
                    readAloud: conversationModel.readAloud,
                    discardFailedSend: discardFailedSend,
                    retryDelivery: retryDelivery
                )
            }
        }
        .messageModerationPresentations(
            report: $reportModel,
            blockTarget: $blockTarget,
            reporter: safetyModel.moderation
        )
        // Remove All answers no Return; Escape cancels (M-31).
        .noDefaultConfirmation(item: $reactionPendingRemoval) { pending in
            NoDefaultConfirmationContent(
                title: L10n.string("Remove All Your Reactions?"),
                message: L10n.string("Removing a reaction removes every reaction you added to this message."),
                choices: [
                    .init(title: L10n.string("Remove All")) {
                        // The reactions may have changed while the alert was open.
                        guard let removal = confirmedRemoval(of: pending) else { return }
                        Task { await conversationModel.attempt { await removal.perform(on: message, in: workspace) } }
                    }
                ],
                cancelTitle: L10n.string("Cancel")
            )
        }
        .onAppear {
            if let initialRemoval { reactionPendingRemoval = .init(pick: .remove(initialRemoval), completeRead: nil) }
            if let initialReport { reportModel = initialReport }
            if let initialBlockTarget { blockTarget = initialBlockTarget }
            if initialRowHover == MessageInlineActionPresentation.initiallyHeld {
                inlineActionPresentation.setPresented(true, .reactionBar, for: message.id)
            } else if initialRowHover != nil {
                inlineActionPresentation.isHoveringRow = true
            }
            hoverSelectionCoordinator.register(
                messageID: message.id, isSelectable: $isSelectable, isMenuTarget: $isMenuTarget,
                resetHover: { [$inlineActionPresentation] in
                    $inlineActionPresentation.wrappedValue.isHoveringRow = false
                    $inlineActionPresentation.wrappedValue.isHoveringStrip = false
                })
        }
        .onDisappear {
            hoverSelectionCoordinator.unregister(messageID: message.id)
        }
        // A recycled row, a deleted message, or selection mode closes a popover the row no
        // longer offers instead of leaving it aimed at whatever the row now shows.
        .onChange(of: inlineActionEligibility, initial: true) { previous, eligibility in
            inlineActionPresentation.reconcile(with: eligibility)
            if previous.messageID != eligibility.messageID {
                conversationModel.dismissReactionDetails(messageIdHex: previous.messageID)
                isReactionViewerPresented = false
            } else if eligibility.isSelectionMode {
                isReactionViewerPresented = false
            }
        }
        .onHover { hovering in
            inlineActionPresentation.isHoveringRow = hovering
        }
        // Make this the active (selectable) bubble once the pointer rests on it, not as it passes
        // over: turning selection on redraws the text, which blinked under a pointer crossing the
        // transcript. Not cleared on exit, so the selection survives moving the cursor toward ⌘C
        // or the menu bar.
        .task(id: inlineActionPresentation.isHoveringRow) {
            guard inlineActionPresentation.isHoveringRow else { return }
            try? await Task.sleep(for: Self.selectionHoverDwell)
            guard !Task.isCancelled, inlineActionPresentation.isHoveringRow else { return }
            hoverSelectionCoordinator.activate(messageID: message.id)
        }
        // Keyed on the delivery-relevant fields only: a new reaction or a resolved sender name
        // must not restart a grace window that is already counting down.
        .task(id: message.deliverySignature) {
            deliveryClock = .now
            guard let remaining = message.pendingDeliveryGraceRemaining(at: deliveryClock) else { return }
            try? await Task.sleep(for: .seconds(remaining))
            guard !Task.isCancelled else { return }
            deliveryClock = .now
        }
    }

    private var showsInlineActions: Bool {
        // The row's context menu already offers every action the strip would, and the strip
        // would sit beside the open menu as a second, unreachable set of controls.
        if isMenuTarget || (isUndeliveredSend && workspace.isRetryingDelivery(of: message)) { return false }
        // Not offered on a row faded out under the toolbar or above the composer, unless one of
        // its popovers is already open there.
        if cellVisibility?.isObscured == true, !inlineActionPresentation.isPresentingAny(for: message.id) {
            return false
        }
        return inlineActionPresentation.showsStrip(
            supportsChatActions: message.supportsChatActions,
            isSelectionMode: workspace.isTimelineSelectionMode
        )
    }

    private var inlineActionEligibility: MessageInlineActionPresentation.Eligibility {
        MessageInlineActionPresentation.Eligibility(
            messageID: message.id,
            supportsChatActions: message.supportsChatActions,
            // An undelivered own send takes no reaction: a picker already open when the grace
            // window runs out closes, since `reconcile` sees this turn false.
            canReact: message.canReact && !message.isUndeliveredSend(at: deliveryClock),
            isSelectionMode: workspace.isTimelineSelectionMode
        )
    }

    /// Remove for a failed own send: discarded on this device and never published, because a
    /// delete would tell the group about a message nobody received. `nil` for every other row.
    private var discardFailedSend: (() -> Void)? {
        guard message.isLocalPublishFailure else { return nil }
        return { [conversationModel, workspace, message] in
            Task {
                await conversationModel.attempt {
                    await FailedSendDiscard.run(message, model: conversationModel, workspace: workspace)
                }
            }
        }
    }

    private func retryDelivery() {
        Task { [conversationModel, workspace, message] in
            await conversationModel.attempt { await workspace.retryDelivery(of: message) }
        }
    }

    /// Report and Block for the context menu and the hover strip's overflow. Resolved against the
    /// open conversation: a direct chat has no group report, and the White Noise copy and Block and
    /// Report depend on this build's reports key. An unknown chat is treated as direct, so a report
    /// is never shared with members the reporter cannot see.
    private var moderationActions: MessageModerationActions {
        let eligibility = safetyModel.moderationEligibility(
            for: message,
            isDirectChat: isDirect
        )
        return MessageModerationActions(
            eligibility: eligibility,
            report: {
                reportModel = ReportMessageViewModel(
                    eligibility: eligibility,
                    dependencies: .live(
                        messageId: message.id,
                        authorAccountIdHex: eligibility.authorAccountIdHex,
                        safety: safetyModel,
                        reporter: safetyModel.moderation
                    )
                )
            },
            block: {
                guard let author = eligibility.authorAccountIdHex, let reporter = safetyModel.moderation else { return }
                blockTarget = MessageBlockTarget(accountIdHex: author, reporter: reporter)
            }
        )
    }

    /// Opens the full emoji picker from the message menu, anchored on the row's content: the
    /// menu's palette already offered the quick reactions. On the next turn, so the menu has
    /// closed before the popover opens.
    private func showReactionPicker() {
        guard !message.isUndeliveredSend(at: .now) else { return }
        let messageID = message.id
        Task { @MainActor in
            inlineActionPresentation.setPresented(true, .fullEmojiPicker, for: messageID)
        }
    }

    /// Sends a hover-strip or context-menu pick. Those menus only have the window preview, so the
    /// pick is resolved against it.
    private func pickReaction(_ emoji: String) {
        handleReactionPick(MessageReactionPick.resolve(emoji: emoji, reactions: message.reactions), completeRead: nil)
    }

    private var isDoubleClickReactionEnabled: Bool {
        MessageDoubleClickReaction.isEligible(
            message: message,
            deliveryIndicator: deliveryIndicator,
            isSelectionMode: workspace.isTimelineSelectionMode,
            isSearchActive: isSearchActive,
            isReadOnly: isReadOnly
        )
    }

    private var doubleClickReactionActionTitle: String {
        MessageDoubleClickReaction.accessibilityActionTitle(
            emoji: workspace.preferences.doubleClickReaction.emoji,
            reactions: message.reactions,
            locale: timestampLocale
        )
    }

    private func handleDoubleClickReaction() {
        guard isDoubleClickReactionEnabled else { return }
        pickReaction(workspace.preferences.doubleClickReaction.emoji)
    }

    /// Sends a pick, or holds it for confirmation when retracting the picked emoji would retract
    /// the account's other reactions with it. `completeRead` is the details popover's model when
    /// the pick was resolved against its complete list.
    private func handleReactionPick(_ pick: MessageReactionPick, completeRead: MessageReactionsViewModel?) {
        // Re-checked at the pick: a picker opened during the grace window may still be on screen
        // for the turn in which the send turned undelivered.
        guard !message.isUndeliveredSend(at: .now) else { return }
        // A custom emoji goes out with its image, so clients without it still draw it.
        if case .add(let emoji) = pick,
            let sendable = CustomEmojiSendCatalog.sendable(
                forReaction: emoji, in: conversationModel.customEmojiSendables)
        {
            Task { [conversationModel, message] in
                await conversationModel.customEmojiSender.react(with: sendable, to: message.id)
            }
            return
        }
        guard pick.needsConfirmation(on: message) else {
            Task { await conversationModel.attempt { await pick.perform(on: message, in: workspace) } }
            return
        }
        let pending = PendingReactionRemoval(pick: pick, completeRead: completeRead)
        guard completeRead != nil else {
            reactionPendingRemoval = pending
            return
        }
        // A pick from the details popover: a dialog presented while that transient popover is up
        // may not show, or show behind it. Close the popover, then present on the next turn. The
        // pending removal keeps the model, so its last complete read still re-validates the pick.
        isReactionViewerPresented = false
        Task { @MainActor in reactionPendingRemoval = pending }
    }

    /// The removal "Remove All" still sends, re-resolved against the same source the pick came
    /// from: a pick from the complete read may name an emoji the preview left out, and checking it
    /// against the preview would quietly send nothing.
    private func confirmedRemoval(of pending: PendingReactionRemoval) -> MessageReactionPick? {
        let current =
            pending.completeRead?.content(projected: MessageReactionDetails(projectedFrom: message))
            .listedReactions ?? message.reactions
        return pending.pick.confirmedRemoval(in: current)
    }

    /// This message's details model, while its popover owns one.
    private var reactionDetailsModel: MessageReactionsViewModel? {
        conversationModel.reactionDetails.flatMap { $0.messageIdHex == message.id ? $0 : nil }
    }

    /// Whether a quote is of the viewer's own message, which it then attributes to "You".
    private func quotesViewer(_ context: MessageReplyContext) -> Bool {
        guard let author = context.senderAccountIdHex?.lowercased(), !author.isEmpty,
            let viewer = workspace.activeAccount?.accountIdHex.lowercased()
        else { return false }
        return author == viewer
    }

    /// Closes this row's full emoji picker, and only that one.
    private func closeFullEmojiPicker() {
        inlineActionPresentation.setPresented(false, .fullEmojiPicker, for: message.id)
    }

    /// The message a menu or a reaction picker is acting on.
    private var isActionTarget: Bool {
        isMenuTarget || isReactionViewerPresented || inlineActionPresentation.isPresentingAny(for: message.id)
    }

    private var usesBubbleSurface: Bool {
        showsDebugMetadata || message.hasBubbleContent || media.fillsShell
    }

    /// How the message's attachments divide between the bubble's media shell and the row.
    private var media: MessageBubbleMedia {
        MessageBubbleMedia(message.contentMediaAttachments)
    }

    /// Whether the message draws a bubble fill: a lone emoji is drawn large with none.
    private var drawsBubbleFill: Bool {
        usesBubbleSurface && stickerEmoji == nil && customStickerEmoji == nil
    }

    /// Reactions follow the last visible part: a caption, a standalone sticker, or a media tile.
    private var hasSurfaceForReactions: Bool {
        if usesBubbleSurface { return drawsBubbleFill }
        return message.sticker == nil || conversationModel.stickers == nil
    }

    /// A bubble holding a quote or media hugs it at `MessageReplyMediaLayout.outerInset` on every
    /// side, as iOS's bubbles do (M-197), and moves its text back in by the difference, so the text
    /// keeps the plain bubble's insets: a caption sits under the media on the text column.
    private var usesInsetShell: Bool {
        media.fillsShell || message.replyContext != nil || message.remoteGiphyMedia != nil
    }

    /// The bubble's padding: the inset shell's, or the plain text bubble's.
    private var bubbleHorizontalInset: CGFloat {
        usesInsetShell ? MessageReplyMediaLayout.outerInset : 12
    }

    private var bubbleVerticalInset: CGFloat {
        usesInsetShell ? MessageReplyMediaLayout.outerInset : 8
    }

    private var textHorizontalInset: CGFloat {
        12 - bubbleHorizontalInset
    }

    private var textBottomInset: CGFloat {
        8 - bubbleVerticalInset
    }

    /// Replies, media captions, deleted messages, and debug rows retain the normal bubble
    /// because they contain additional visual context that needs a shared surface.
    private var stickerEmoji: String? {
        guard !showsDebugMetadata,
            !message.isDeleted,
            message.replyContext == nil,
            message.contentMediaAttachments.isEmpty
        else { return nil }
        return message.singleEmoji
    }

    /// A message that is exactly one custom emoji takes the same bubble-free treatment, unless its
    /// image failed to load and it falls back to the literal `:shortcode:` in a bubble.
    private var customStickerEmoji: (shortcode: String, attachment: MessageMediaAttachment)? {
        guard !showsDebugMetadata,
            !message.isDeleted,
            message.replyContext == nil,
            message.contentMediaAttachments.isEmpty,
            let shortcode = CustomEmojiText.soleEmoji(
                in: message.trimmedBody, shortcodes: Set(message.customEmoji.keys)),
            let attachment = message.customEmoji[shortcode],
            !customEmojiImages.isUnavailable(attachment.reference)
        else { return nil }
        return (shortcode, attachment)
    }

    private var reactionDetailsDependencies: MessageReactionDetailsDependencies {
        MessageReactionDetailsDependencies(
            reactor: { [workspace] in workspace.reactionReactorDisplay(accountIdHex: $0) },
            emojiImage: { [customEmojiImages] in customEmojiImages.reactionImage(for: $0) },
            loadEmojiImages: { [customEmojiImages, mediaAutoDownloadPolicy] in
                customEmojiImages.loadReactions($0, policy: mediaAutoDownloadPolicy)
            },
            requestProfiles: { [workspace] in workspace.requestPeerProfileRefresh($0) },
            removeOwnReaction: { reaction in
                handleReactionPick(.remove(reaction), completeRead: reactionDetailsModel)
            }
        )
    }

    /// Custom emoji reactions this device is still sending to this message.
    private var pendingCustomReactions: [CustomEmojiSendable] {
        conversationModel.customEmojiSender.pendingReactions(on: message.id)
    }

    /// The window's reactions plus the custom emoji reactions still being sent, so a pick shows at
    /// once instead of after its image uploads.
    private var displayedReactions: [MessageReaction] {
        PendingCustomEmojiReactions.merge(message.reactions, pending: pendingCustomReactions)
    }

    /// A pending reaction's image stands in until the window's own reaction resolves its artwork,
    /// so the chip never falls back to its literal `:shortcode:` in between.
    private var reactionEmojiImages: [String: NSImage] {
        var images: [String: NSImage] = [:]
        for emoji in pendingCustomReactions {
            images[emoji.token] = customEmojiImages.pendingReactionImage(for: emoji)
        }
        for reaction in message.reactions {
            if let image = customEmojiImages.reactionImage(for: reaction) { images[reaction.emoji] = image }
        }
        return images
    }

    /// Incoming messages in a group carry the sender's name above the bubble and their avatar in a
    /// leading gutter. The local account's own messages carry neither, nor do the peer's in a
    /// direct chat, whose title names them. A direct chat that used to have more members still
    /// names the ones who left (`ChatLineSenderPrefix`). Shared with poll rows so the two never
    /// disagree.
    static func showsSenderIdentity(
        for message: MessageItem, isDirect: Bool, directPeerAccountIdHex: String?
    ) -> Bool {
        guard !message.isOutgoing else { return false }
        return ChatLineSenderPrefix.resolve(
            isDirect: isDirect,
            directPeerAccountIdHex: directPeerAccountIdHex,
            senderAccountIdHex: message.senderAccountIdHex,
            isOutgoing: false
        ) == .name
    }

    private var showsSenderIdentity: Bool {
        Self.showsSenderIdentity(
            for: message, isDirect: isDirect, directPeerAccountIdHex: directPeerAccountIdHex)
    }

    private var showsSenderContactLink: Bool {
        showsSenderIdentity && !workspace.isTimelineSelectionMode
    }

    /// The widest a bubble draws; `MessageRowContentStack` proposes no more than this to it.
    static let maxBubbleWidth: CGFloat = 540

    private var showsSelectionMark: Bool {
        workspace.isTimelineSelectionMode
            && (ConversationMessageRow.isSelectable(message)
                || workspace.selectedTimelineMessageIds.contains(message.id))
    }

    /// Only a row with an attachment can offer Download, so only its widths are measured.
    private var measuresGutter: Bool {
        !message.visualMediaAttachments.isEmpty || !message.nonvisualMediaAttachments.isEmpty
    }

    /// Whether Download moves from the hover strip into its More menu: when the strip with all its
    /// controls would not fit the room beside the message, as on a full-width photo in a narrow
    /// pane. React, Reply and More stay.
    private var foldsDownloadIntoMenu: Bool {
        guard measuresGutter, rowWidth > 0, contentWidth > 0 else { return false }
        let avatarGutter: CGFloat = !message.isOutgoing && showsSenderIdentity ? 36 : 0
        let gutter = rowWidth - avatarGutter - contentWidth + Self.inlineActionMarginReach
        let controlCount =
            [message.canReact, message.canReply, true, message.supportsChatActions].filter { $0 }.count
        return gutter < MessageInlineActions.width(controlCount: controlCount) + Self.inlineActionBubbleGap
    }

    /// How far into the transcript's side margin the hover strip may reach, keeping clear of the
    /// window edge and the overlay scroller.
    private static let inlineActionMarginReach = TranscriptRowHighlight.transcriptSideMargin

    @ViewBuilder
    private var inlineActions: some View {
        if showsInlineActions {
            MessageInlineActions(
                presentation: $inlineActionPresentation,
                message: message,
                onReactionPick: pickReaction,
                moderation: moderationActions,
                translation: conversationModel.translation,
                readAloud: conversationModel.readAloud,
                discardFailedSend: discardFailedSend,
                foldsDownloadIntoMenu: foldsDownloadIntoMenu,
                isUndeliveredSend: isUndeliveredSend,
                onRetry: showsRetryAction ? { retryDelivery() } : nil
            )
            // The strip is an overlay on the bubble's edge, pushed clear of it by the width
            // SwiftUI measured — not by a count of the controls kept in step with the row's `if`
            // ladder by hand, which is a mirror that goes stale the next time a control is added.
            //
            // `.alignmentGuide` would say this without the state, but an explicit guide does not
            // survive the `ViewBuilder` conditionals between here and the overlay that consumes
            // it: the guide is dropped and the strip renders on top of the bubble. `.offset` is a
            // draw-time transform, so it does not care what it is nested in.
            .onGeometryChange(for: CGFloat.self) { proxy in
                proxy.size.width
            } action: { width in
                inlineActionWidth = width
            }
            // Inside the offset, so the strip's drawn position is what meets the jump button.
            .transcriptFloatingControlClearance(isExempt: inlineActionPresentation.isPresentingAny(for: message.id))
            .offset(x: message.isOutgoing ? -inlineActionOffset : inlineActionOffset)
            // Hidden for the frame between first layout and the width arriving, so the strip is
            // never seen at a position derived from a width of zero.
            .opacity(inlineActionWidth > 0 ? 1 : 0)
            .transition(
                .opacity.combined(
                    with: .scale(
                        scale: 0.96,
                        anchor: message.isOutgoing ? .trailing : .leading
                    )))
        }
    }

    /// Retry on the hover strip of a failed own send, in place of every other control: nobody
    /// received the message, so reacting, replying or forwarding would act on nothing. Only where
    /// the core can re-drive the send (`offersDeliveryRetry`).
    ///
    /// Gated on `deliveryIndicator`, which reads `.sending` again while a retry runs — so this
    /// stands down for that window and the footer shows the same clock a first attempt shows.
    private var showsRetryAction: Bool {
        message.offersDeliveryRetry(at: deliveryClock) && deliveryIndicator == .failed
            && !workspace.isTimelineSelectionMode
    }

    /// A send nobody received: the hover strip, the hold bar and the menu drop everything that
    /// would answer it.
    private var isUndeliveredSend: Bool {
        message.isUndeliveredSend(at: deliveryClock)
    }

    /// Breathing room between the hover strip and the bubble edge.
    private static let inlineActionBubbleGap: CGFloat = 8
    /// How long the pointer rests on a bubble before its text becomes selectable: longer than a
    /// pointer crossing the transcript takes, shorter than reaching for a word to select.
    static let selectionHoverDwell: Duration = .milliseconds(250)

    /// The room a bubble leaves on its open side: the strip's three standing controls and their
    /// gap, less what the strip may borrow from the side margin.
    static let openSideReserve: CGFloat =
        MessageInlineActions.width(controlCount: 3) + inlineActionBubbleGap - inlineActionMarginReach

    private var inlineActionOffset: CGFloat {
        inlineActionWidth + Self.inlineActionBubbleGap
    }

    @ViewBuilder
    private var bubbleContent: some View {
        Group {
            if let stickerEmoji {
                stickerContent(
                    Text(verbatim: stickerEmoji)
                        .font(MessageTypography.loneEmoji)
                        .lineLimit(1)
                )
            } else if let customStickerEmoji {
                stickerContent(
                    CustomEmojiSticker(
                        shortcode: customStickerEmoji.shortcode,
                        image: customEmojiImages.image(for: customStickerEmoji.attachment.reference),
                        plaintextSha256: customStickerEmoji.attachment.reference.plaintextSha256
                    )
                )
            } else {
                standardBubbleContent
                    .environment(
                        \.customEmojiGlyphs, CustomEmojiGlyphs.value(for: message, store: customEmojiImages))
            }
        }
        .task(
            id: CustomEmojiLoadKey(
                value: message.customEmoji.values.map(\.id).sorted(),
                isAllowed: !mediaAutoDownloadPolicy.requiresManualDownload(for: message)
            )
        ) {
            guard !mediaAutoDownloadPolicy.requiresManualDownload(for: message) else { return }
            customEmojiImages.releaseHold(forMessageIdHex: message.id)
            for attachment in message.customEmoji.values {
                customEmojiImages.load(attachment.reference, messageIdHex: message.id)
            }
        }
    }

    private func stickerContent(_ glyph: some View) -> some View {
        glyph
            .padding(.horizontal, 4)
            .simultaneousGesture(
                TapGesture(count: 2).onEnded { handleDoubleClickReaction() },
                including: isDoubleClickReactionEnabled ? .all : .subviews
            )
            .textSelectable(isSelectable)
            .overlay(alignment: message.isOutgoing ? .leading : .trailing) {
                inlineActions
            }
    }

    /// Press and hold on the bubble's background or text for the quick-reaction bar. Applied to the
    /// bubble's own surface, inside its positioning frame, so the bar points at the bubble and not
    /// at the width the row could have taken.
    private var reactionHold: MessageReactionHoldModifier {
        MessageReactionHoldModifier(
            presentation: $inlineActionPresentation,
            message: message,
            isEnabled: message.supportsChatActions && message.canReact && !workspace.isTimelineSelectionMode
                && !isUndeliveredSend,
            isDoubleClickEnabled: isDoubleClickReactionEnabled,
            pickerLift: quickReactionLift,
            onReactionPick: pickReaction,
            onDoubleClick: handleDoubleClickReaction
        )
    }

    /// The first message of a received run carries the sender's name above it; the quick
    /// reactions rise past that line so they never cover the name.
    private var quickReactionLift: CGFloat {
        guard showsSenderIdentity, cluster.startsCluster else { return 0 }
        let font = NSFont.preferredFont(forTextStyle: .callout)
        return (font.ascender - font.descender + font.leading).rounded(.up) + Self.contentSpacing
    }

    private var standardBubbleContent: some View {
        let collapsedBody = collapsedBody
        return MessageBubbleColumn(
            spacing: usesInsetShell ? MessageReplyMediaLayout.outerInset : 8, maxWidth: media.fileShellMaxWidth
        ) {
            if showsDebugMetadata {
                MessageDebugMetadataView(message: message, isOutgoing: message.isOutgoing)
            }

            if let replyContext = message.replyContext {
                // Over media the quote sits at the media's inset, not the text's, on purpose: it
                // lines up with the grid under it, as the iOS rich-media bubble does. It spans the
                // bubble, whichever of the quote and the message under it is wider.
                MessageReplyContextView(
                    context: replyContext,
                    isOutgoing: message.isOutgoing,
                    quotesViewer: quotesViewer(replyContext),
                    fillsWidth: true,
                    onOpen: { onNavigateToMessage(replyContext.targetMessageId) }
                )
                .textSelectable(isSelectable)
                .layoutValue(key: MessageBubbleFillsWidthKey.self, value: true)
            }

            if !media.album.isEmpty {
                MessageVisualMediaGrid(
                    message: message,
                    attachments: media.album,
                    isOutgoing: message.isOutgoing,
                    onOpenImageGallery: onOpenImageGallery
                )
            }

            // Under the album in the message's own order, as iOS's inline rows: a GIF as its own
            // tile, a voice note's player or a file's card spanning the shell.
            ForEach(media.inline) { attachment in
                if media.isGIF(attachment) {
                    MessageGIFAttachmentTile(
                        message: message,
                        attachment: attachment,
                        isOutgoing: message.isOutgoing,
                        onOpenImageGallery: onOpenImageGallery
                    )
                } else {
                    MessageMediaAttachmentView(
                        downloadState: workspace.mediaDownloadStateStore(for: message, attachment: attachment),
                        message: message,
                        attachment: attachment,
                        isOutgoing: message.isOutgoing,
                        voicePlayback: conversationModel.voicePlayback,
                        audioTranscriptions: conversationModel.audioTranscriptions,
                        isTextSelectable: isSelectable
                    )
                    // Under photos or a GIF the card spans the shell they set. A bubble of files
                    // alone hugs its widest part instead — the file name, the caption or the quote —
                    // between `fileCardMinWidth` and the album's width, so no empty fill sits beside
                    // a short name. The card's own width comes from the message's file name, never
                    // from what the card shows now, so loading, ready and staged agree.
                    .frame(
                        idealWidth: media.isFilesOnly
                            ? MessageBubbleMedia.fileCardWidth(fileName: attachment.fileName)
                            : MessageVisualMediaGrid.width,
                        maxWidth: .infinity,
                        alignment: .leading
                    )
                    .layoutValue(key: MessageBubbleFillsWidthKey.self, value: true)
                }
            }

            // Nothing for media alone: an empty block would still add its inset and a gap.
            if message.remoteGiphyMedia != nil || !message.trimmedBody.isEmpty {
                // One container, so the insets wrap the text block rather than each line of it.
                VStack(alignment: .leading, spacing: 8) {
                    if let giphyMedia = message.remoteGiphyMedia {
                        RemoteGiphyMediaView(
                            media: giphyMedia,
                            mayLoadAutomatically: message.isOutgoing,
                            isHeld: mediaAutoDownloadPolicy.requiresManualDownload(for: message),
                            loadingPreference: workspace.preferences.remoteGIFLoading
                        )
                    } else if !message.trimmedBody.isEmpty {
                        if let linkPreviewURL {
                            LinkPreviewCard(
                                url: linkPreviewURL,
                                accountIdHex: conversationModel.account.accountIdHex,
                                loader: .shared
                            )
                            .id("\(conversationModel.account.accountIdHex)|\(linkPreviewURL.absoluteString)")
                        }

                        if let nostrEventReference {
                            NostrEventPreviewCard(
                                reference: nostrEventReference,
                                store: conversationModel.nostrEventPreviews,
                                accountIdHex: conversationModel.account.accountIdHex
                            )
                            .id("\(conversationModel.account.accountIdHex)|\(nostrEventReference)")
                        }

                        // The text is most of what a bubble shows, so a hold on it opens the bar too.
                        // The hover-gated selection gate sits on the text alone (and on the quote
                        // above): the switch between selectable and not rebuilds what it wraps, so
                        // around the bubble it reloaded photos, link and event previews and GIFs on
                        // every pass of the pointer and they blinked. Only the active bubble
                        // (`isSelectable`) is backed by a selection NSView. See whitenoise-mac#205.
                        // A translation's text gets the same, so it can be selected and copied too.
                        let textInteraction = MessageBodyTextInteraction(
                            presentation: $inlineActionPresentation,
                            messageID: message.id,
                            isHoldEnabled: reactionHold.isEnabled,
                            isDoubleClickEnabled: isDoubleClickReactionEnabled,
                            isSelectable: isSelectable,
                            linkRegions: linkRegions,
                            onDoubleClick: handleDoubleClickReaction
                        )
                        // A translation takes the body's place; Show Original puts it back.
                        MessageTranslatedBody(
                            translation: conversationModel.translation,
                            messageId: message.id,
                            polarity: bubblePolarity,
                            textInteraction: textInteraction
                        ) {
                            MarkdownMessageView(message: message, excerpt: collapsedBody)
                                .font(MessageTypography.body)
                                .foregroundStyle(bodyColor)
                                // A mention is a link run without a color, so the tint is what it draws in: the
                                // bubble's own content, as on iOS. Real links take the bubble's link role per run
                                // (`MessageLinkStyle`).
                                .tint(bodyColor)
                                .multilineTextAlignment(.leading)
                                .modifier(textInteraction)

                            if collapsedBody != nil {
                                MessageReadMoreButton(polarity: bubblePolarity) {
                                    conversationModel.expandBody(messageIdHex: message.id)
                                }
                            }
                        }
                    }
                }
                // A GIPHY tile sits at the shell's inset like any media; its credit line keeps
                // the text column itself.
                .padding(.horizontal, message.remoteGiphyMedia == nil ? textHorizontalInset : 0)
                .padding(.bottom, textBottomInset)
            }
        }
        // Media sets the bubble's width: the quote and file cards stretch to it and the caption
        // wraps inside it.
        .frame(width: media.shellWidth, alignment: .leading)
        // Stated, not inherited: the app enables selection globally (ContentView), and the media
        // must never carry a selection NSView (whitenoise-mac#205).
        .textSelection(.disabled)
        .environment(\.messageTextSelectable, isSelectable)
        .environment(\.messageLinkRegions, linkRegions)
        .environment(\.markdownDetailsExpansion, conversationModel.markdownDetailsExpansion)
        // Quotes, links and Markdown's quieter runs take the bubble's own foreground set.
        .environment(\.messageBubblePolarity, bubblePolarity)
        .padding(.horizontal, bubbleHorizontalInset)
        .padding(.vertical, bubbleVerticalInset)
        // Between the padding and the fill: the hold layer covers the whole bubble, in front of
        // the fill and behind the content; the text carries its own hold (see
        // `MessageReactionHoldModifier`).
        .modifier(reactionHold)
        .background { BubbleBackground(polarity: bubblePolarity, isHighlighted: isActionTarget) }
        .modifier(
            HiddenMessageMetadata(
                label: showsBubbleMetadata ? nil : footerMetadataLabel,
                help: showsClusterFooter ? "" : hiddenMetadataHelp)
        )
        // The width cap is the row stack's (`MessageRowMaxWidthKey`), so these controls sit on
        // the visible bubble edge.
        .overlay(alignment: message.isOutgoing ? .leading : .trailing) {
            inlineActions
        }
    }

    /// Whether the row draws its routine timestamp/delivery footer: a run of messages shows the
    /// routine time once, on its last row (`MessageClusterPosition.showsFooter`).
    private var showsClusterFooter: Bool {
        Self.footerVisibility(cluster: cluster, message: message, indicator: footerIndicator).showsClusterFooter
    }

    /// Whether the footer slot renders at all: either the grouped timestamp footer or this
    /// message's own disappearing countdown (T11, #1040). Keeping the countdown independent of
    /// `showsClusterFooter` ensures earlier messages in a run keep their own expiry indicator
    /// without re-showing grouped timestamps.
    private var showsBubbleMetadata: Bool {
        Self.footerVisibility(cluster: cluster, message: message, indicator: footerIndicator).showsAnyMetadata
    }

    /// Per-row footer visibility split into grouped timestamp/status vs per-message disappearing
    /// countdown, so grouped messages keep timestamp grouping while each disappearing message
    /// shows its own expiry pie.
    nonisolated struct FooterVisibility: Equatable {
        let showsClusterFooter: Bool
        let showsRetentionCountdown: Bool

        var showsAnyMetadata: Bool {
            showsClusterFooter || showsRetentionCountdown
        }
    }

    static func footerVisibility(
        cluster: MessageClusterPosition,
        message: MessageItem,
        indicator: MessageDeliveryIndicator
    ) -> FooterVisibility {
        FooterVisibility(
            showsClusterFooter: cluster.showsFooter(
                isDeleted: message.isDeleted,
                isEdited: message.isEdited,
                hasReports: message.hasReports,
                indicator: indicator
            ),
            showsRetentionCountdown: MessageRetentionCountdown(message: message) != nil
        )
    }

    /// The marker the footer draws. A deleted message keeps its time but carries no delivery
    /// state: there is nothing left of it to deliver.
    private var footerIndicator: MessageDeliveryIndicator {
        message.isDeleted ? .none : deliveryIndicator
    }

    /// A send that did not go out says so where its time would be; the Retry link under the bubble
    /// is the action. An edited or reported failure keeps its time beside the notice.
    private var showsFailureNotice: Bool {
        showsClusterFooter && footerIndicator == .failed
    }

    private var showsFooterTime: Bool {
        showsClusterFooter && (!showsFailureNotice || message.isEdited || message.hasReports)
    }

    private var showsEditedLabel: Bool {
        showsClusterFooter && message.isEdited && !message.isDeleted
    }

    private var bubblePolarity: MessageBubblePolarity {
        MessageBubblePolarity(isOutgoing: message.isOutgoing)
    }

    /// The deleted label is quieter than a message, as on iOS, in the bubble's own secondary role.
    private var bodyColor: Color {
        message.isDeleted ? bubblePolarity.secondaryContent : bubblePolarity.content
    }

    /// The full spoken metadata, including on grouped rows that show only an expiry pie.
    private var footerMetadataLabel: String {
        message.metadataLabel(at: timestampReferenceDate, indicator: footerIndicator, locale: timestampLocale)
    }

    /// The hidden footer's hover tooltip: the same full date (and expiry) a visible footer time
    /// gives on hover, then the footer's status, one per line.
    private var hiddenMetadataHelp: String {
        var lines = [message.timestampHelp(locale: timestampLocale)]
        if message.isEdited, !message.isDeleted {
            lines.append(L10n.string("Edited"))
        }
        if message.hasReports {
            lines.append(L10n.string("Report submitted"))
        }
        if let status = message.statusLabel(for: footerIndicator) {
            lines.append(status)
        }
        return lines.joined(separator: "\n")
    }

    /// The first fetchable link in the message, while "Show Link Previews" is on.
    private var linkPreviewURL: URL? {
        guard !message.isDeleted,
            mediaAutoDownloadPolicy.showsPreviews(
                for: message, whenEnabled: workspace.preferences.linkPreview.showsPreviews)
        else { return nil }
        return LinkPreviewMetadata.previewURL(in: message.contentMarkdown)
    }

    /// The first public Nostr event the message links, while "Show Link Previews" is on: loading
    /// it asks relays the sender chose, the same cost a web preview has.
    private var nostrEventReference: String? {
        guard !message.isDeleted,
            mediaAutoDownloadPolicy.showsPreviews(
                for: message, whenEnabled: workspace.preferences.linkPreview.showsPreviews)
        else { return nil }
        return NostrEventPreview.previewReference(in: message.contentMarkdown)
    }

    /// What the bubble shows of a long message until the reader opens it with Read more; nil when
    /// the body is drawn whole (`MessageBodyCollapse.excerpt(for:isExpanded:isSearchMatch:)`).
    private var collapsedBody: MessageBodyCollapse.Excerpt? {
        bodyCollapse.excerpt(for: message, isExpanded: isBodyExpanded, isSearchMatch: searchHighlight != nil)
    }

    private static func deliveryMarkerColor(
        for indicator: MessageDeliveryIndicator,
        isOutgoing: Bool,
        otherwise: Color
    ) -> Color {
        switch indicator {
        case .failed:
            WNColor.backgroundContentDestructiveSecondary
        case .warning:
            // The sent bubble is `fillPrimary`, which the plain warning token does not clear in Dark.
            isOutgoing ? WNColor.intentionWarningContentOnFill : WNColor.intentionWarningContent
        case .none, .sending, .delivered:
            otherwise
        }
    }

    private var deliveryIndicator: MessageDeliveryIndicator {
        workspace.deliveryIndicator(for: message, at: deliveryClock)
    }

    /// Hover text for the failure and warning glyphs. The bubble keeps the message's own text now,
    /// so the glyph is the only visible thing saying something went wrong — the tooltip carries
    /// the reason the old tombstone body spelled out: "Not delivered" (an own send that did not go
    /// out) or "May not have reached everyone" (convergence retired it). Empty in every other
    /// state, which shows no tooltip.
    private var deliveryMarkerHelp: String {
        guard deliveryIndicator == .failed || deliveryIndicator == .warning else { return "" }
        return message.statusLabel(for: deliveryIndicator) ?? ""
    }

    /// The transcript footer (T13/M-196) shows delivery, time or failure, expiry, reports and
    /// edited status. An eligible failed send also offers Retry beside its status.
    private func compactMetadata() -> some View {
        let tint = WNColor.messageReceivedSecondaryContent
        return HStack(spacing: 6) {
            footerMetadata(tint: tint)
            if showsRetryAction {
                MessageSendFailureActions(onRetry: retryDelivery)
            }
        }
        .font(MessageTypography.footer)
    }

    @ViewBuilder
    private func footerMetadata(tint: Color) -> some View {
        let metadata = HStack(spacing: 3) {
            if showsClusterFooter, MessageDeliveryMarker.systemImage(for: footerIndicator) != nil {
                MessageDeliveryMarker(indicator: footerIndicator)
                    // Only a real failure earns the alarm color, and a message some members may lack
                    // the warning color; an in-flight send stays in the metadata's own tint.
                    .foregroundStyle(
                        Self.deliveryMarkerColor(
                            for: footerIndicator,
                            isOutgoing: false,
                            otherwise: tint
                        )
                    )
                    .help(deliveryMarkerHelp)
            }
            if showsFailureNotice {
                Text(L10n.string("Not delivered"))
                    .foregroundStyle(
                        Self.deliveryMarkerColor(for: .failed, isOutgoing: false, otherwise: tint)
                    )
            }
            if showsFooterTime {
                Text(message.timeLabel(at: timestampReferenceDate, locale: timestampLocale))
                    .monospacedDigit()
                    .help(message.timestampHelp(locale: timestampLocale))
            }
            if let countdown = MessageRetentionCountdown(message: message) {
                MessageRetentionIndicator(countdown: countdown)
                    .help(message.retentionExpirationLabel(locale: timestampLocale) ?? "")
            }
            if showsClusterFooter, message.hasReports {
                Image(systemName: "exclamationmark.bubble")
                    .help(L10n.string("Report submitted"))
            }
            if showsEditedLabel {
                if showsFooterTime || MessageRetentionCountdown(message: message) != nil {
                    Text(verbatim: "·")
                }
                // `editCount` counts edits, so a message edited once (count 1) has an original to show.
                MessageEditedLabel(hasEarlierVersions: message.offersEditHistory) {
                    workspace.messagePendingEditHistory = message
                }
                .id(message.id)
            }
        }
        .foregroundStyle(tint)

        if !showsClusterFooter && showsBubbleMetadata {
            // The expiry pie is decorative. In a grouped row it is the footer's only child.
            metadata.accessibilityRepresentation { Text(verbatim: footerMetadataLabel) }
        } else {
            metadata.accessibilityLabel(footerMetadataLabel)
        }
    }
}

/// A message with a previous version opens the existing history sheet; otherwise the footer
/// explains why earlier versions are unavailable on this Mac.
private struct MessageEditedLabel: View {
    let hasEarlierVersions: Bool
    let onShowHistory: () -> Void
    @State private var isHovering = false

    var body: some View {
        if hasEarlierVersions {
            Button(L10n.string("Edited"), action: onShowHistory)
                .buttonStyle(.plain)
                .underline(isHovering)
                .pointerStyle(.link)
                .onHover { isHovering = $0 }
                .help(L10n.string("View edit history"))
        } else {
            Text(L10n.string("Edited"))
                .help(L10n.string("Earlier versions aren’t available on this Mac."))
        }
    }
}

#Preview("Edited label") {
    VStack(alignment: .trailing, spacing: 8) {
        MessageEditedLabel(hasEarlierVersions: true, onShowHistory: {})
        MessageEditedLabel(hasEarlierVersions: false, onShowHistory: {})
    }
    .font(MessageTypography.footer)
    .padding()
}

/// What a bubble's custom-emoji load runs for: the emoji, and whether they may load on their own,
/// so accepting an invitation or unblocking a sender loads what was held back.
private struct CustomEmojiLoadKey<Value: Equatable>: Equatable {
    let value: Value
    let isAllowed: Bool
}

/// What a bubble's reaction-image load runs for: the reactions, and the policy that decides whose
/// images may load on their own.
private struct ReactionArtworkLoadKey: Equatable {
    let reactions: [MessageReaction]
    let policy: MediaAutoDownloadPolicy
}

/// What a bubble's body text answers to: a hold opens the reaction bar, a double-click toggles
/// the user's default reaction (except on links/mentions), and the active bubble's text can be
/// selected by dragging. Shared by the original body and its translation.
///
/// Double-click stays active after the 250 ms hover dwell enables `.textSelection(.enabled)` so
/// double-clicking a text bubble works reliably on macOS; drag-selection and Copy Selection stay
/// unaffected, and double-clicks inside recorded link/mention regions are ignored.
struct MessageBodyTextInteraction: ViewModifier {
    @Binding var presentation: MessageInlineActionPresentation
    let messageID: String
    let isHoldEnabled: Bool
    var isDoubleClickEnabled: Bool = false
    let isSelectable: Bool
    var linkRegions: MessageLinkRegions? = nil
    var onDoubleClick: (() -> Void)? = nil

    func body(content: Content) -> some View {
        content
            .coordinateSpace(name: MessageLinkRegions.bodyCoordinateSpace)
            .modifier(
                MessageReactionHoldGesture(
                    presentation: $presentation, messageID: messageID, isEnabled: isHoldEnabled)
            )
            .simultaneousGesture(
                SpatialTapGesture(count: 2).onEnded { value in
                    guard linkRegions?.isPointOverLink(value.location) != true else { return }
                    onDoubleClick?()
                },
                including: isDoubleClickEnabled && onDoubleClick != nil ? .all : .subviews
            )
            .textSelectable(isSelectable)
    }
}

/// Exposes the bubble's double-click reaction toggle as an equivalent VoiceOver action only when
/// the message is eligible, without branching around `content` so flipping `isEnabled` never
/// destroys child view identity or restarts media/preview tasks.
struct MessageDoubleClickReactionAccessibilityModifier: ViewModifier {
    let isEnabled: Bool
    let title: String
    let action: () -> Void

    func body(content: Content) -> some View {
        content.accessibilityActions {
            if isEnabled {
                Button(title, action: action)
            }
        }
    }
}

extension EnvironmentValues {
    @Entry var initialReport: ReportMessageViewModel? = nil
    @Entry var initialBlockTarget: MessageBlockTarget? = nil
    @Entry var initialReactionRemoval: MessageReaction? = nil
}
