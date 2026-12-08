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
private struct PendingReactionRemoval {
    let pick: MessageReactionPick
    let completeRead: MessageReactionsViewModel?
}

struct MessageBubble: View {
    @Environment(WorkspaceState.self) private var workspace
    @Environment(\.conversationHoverSelectionCoordinator) private var hoverSelectionCoordinator
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.messageSearchHighlight) private var searchHighlight
    /// Hover and the hover strip's open popover. See `MessageInlineActionPresentation`.
    @State private var inlineActionPresentation = MessageInlineActionPresentation()
    /// The hover strip's own width, measured. See `inlineActions`.
    @State private var inlineActionWidth: CGFloat = 0
    @State private var isSelectable = false
    /// Owned here, above the selection gate, so the link geometry the body text recorded
    /// survives the gate's branch flip on hover. See `MessageLinkRegions`.
    @State private var linkRegions = MessageLinkRegions()
    /// Whether the message collapses behind Read more, decided once per message value rather than
    /// on every hover pass (`MessageBodyCollapseMemo`).
    @State private var bodyCollapse = MessageBodyCollapseMemo()
    @State private var isReactionViewerPresented = false
    @State private var reactionViewerEmoji: String?
    /// Clock the delivery marker is resolved against, advanced once this row's send has been
    /// unconfirmed long enough to stop reading as "Sending". Separate from the shared
    /// `timestampReferenceDate`, which only moves on calendar-day changes.
    @State private var deliveryClock = Date.now
    /// The open Report Message sheet's model, built when Report is picked.
    @State private var reportModel: ReportMessageViewModel?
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

    /// Gap between the row's stacked parts — sender name, media, bubble, reactions. Named because
    /// the reaction chips' negative top padding has to cancel it before it can overlap the bubble.
    private static let contentSpacing: CGFloat = 6

    var body: some View {
        // Alignment is done with a fill-frame + opposite-side padding rather than the old
        // `HStack { Spacer(minLength: 72); … }`. Two flexible `Spacer`s plus the nested
        // `maxWidth` frames formed an underdetermined flexible-width system that SwiftUI
        // re-solved on every `sizeThatFits` — and the transcript's lazy stack issues dozens
        // of those per row while resolving the bottom scroll anchor. Frame-alignment is a
        // single deterministic pass with the same result: bubble pinned to its side, ≥72pt
        // gutter opposite. See whitenoise-mac#205 (scroll-layout hangs).
        VStack(alignment: message.isOutgoing ? .trailing : .leading, spacing: Self.contentSpacing) {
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

            if !message.visualMediaAttachments.isEmpty, !embedsVisualMediaInBubble {
                MessageVisualMediaGrid(
                    message: message,
                    attachments: message.visualMediaAttachments,
                    isOutgoing: message.isOutgoing,
                    onOpenImageGallery: onOpenImageGallery
                )
            }

            ForEach(message.nonvisualMediaAttachments) { attachment in
                MessageMediaAttachmentView(
                    downloadState: workspace.mediaDownloadStateStore(for: message, attachment: attachment),
                    message: message,
                    attachment: attachment,
                    isOutgoing: message.isOutgoing
                )
            }

            // A sticker stands alone, above any caption or quote that came with it.
            if let sticker = message.sticker, let stickers = conversationModel.stickers {
                MessageStickerView(
                    library: stickers, loadingPreference: workspace.preferences.stickerLoading, sticker: sticker,
                    isOutgoing: message.isOutgoing
                )
                .padding(.horizontal, 4)
            }

            if showsDebugMetadata || message.hasBubbleContent {
                bubbleContent
            }

            if message.supportsChatActions && !displayedReactions.isEmpty {
                MessageReactionChips(
                    reactions: displayedReactions,
                    omittedKinds: message.omittedReactionKinds,
                    emojiImages: reactionEmojiImages
                ) { emoji in
                    reactionViewerEmoji = emoji
                    // The read starts before the popover's first frame, so a truncated preview
                    // shows the read in flight rather than an empty list.
                    conversationModel.showReactionDetails(messageIdHex: message.id)
                    isReactionViewerPresented = true
                }
                .task(id: message.reactions) {
                    customEmojiImages.loadReactions(message.reactions)
                }
                // Hang the chips on the bubble's bottom edge (a slight upward overlap) instead of
                // floating as a detached row, matching the sibling clients' bubble-bound reactions.
                // The overlap comes from the chip so the pill's height and how much of it rides on
                // the bubble stay one decision.
                .padding(.horizontal, 10)
                .padding(.top, reactionChipPlacement.topPadding(contentSpacing: Self.contentSpacing))
                .popover(isPresented: $isReactionViewerPresented, arrowEdge: .bottom) {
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
                // A transcript cell can be recycled or torn down with its popover up, and then no
                // `false` is ever observed; the model would keep re-reading on every revision.
                // Dismissal is guarded by message id, so running it twice is harmless.
                .onDisappear {
                    conversationModel.dismissReactionDetails(messageIdHex: message.id)
                }
            }

            // After the chips, not before them: the pill rides up onto whatever precedes it, and a
            // caption-less row's metadata is a bare line of text rather than a surface with an edge
            // to spare. Emitted first, it was what the pill overlapped.
            if !message.hasBubbleContent, showsBubbleMetadata {
                compactMetadata(onBubble: false)
                    .padding(.horizontal, 5)
            }

            sendFailureActions
        }
        .overlay(alignment: message.isOutgoing ? .leading : .trailing) {
            if !usesBubbleSurface {
                inlineActions
            }
        }
        .animation(reduceMotion ? nil : .smooth(duration: 0.12), value: showsInlineActions)
        .frame(maxWidth: 660, alignment: message.isOutgoing ? .trailing : .leading)
        .frame(maxWidth: .infinity, alignment: message.isOutgoing ? .trailing : .leading)
        .padding(message.isOutgoing ? .leading : .trailing, 72)
        // Sender avatar in a leading gutter for incoming group messages (never DMs or own). Every
        // row of a run keeps the gutter so its bubbles line up; only the run's last row fills it.
        .padding(.leading, showsSenderIdentity ? 36 : 0)
        .overlay(alignment: .bottomLeading) {
            if showsSenderIdentity, cluster.endsCluster {
                Button {
                    Task { await workspace.showContactDetails(for: message) }
                } label: {
                    ProfileImageAvatarView(
                        seed: message.senderAccountIdHex,
                        initials: message.senderName,
                        sanitizedPictureURL: message.senderSanitizedPictureURL,
                        localImagePayload: message.senderImagePayload,
                        size: 28,
                        isSelected: false
                    )
                }
                .buttonStyle(.plain)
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
                    moderation: moderationActions,
                    discardFailedSend: discardFailedSend
                )
            }
        }
        .messageModerationPresentations(
            report: $reportModel,
            blockTarget: $blockTarget,
            reporter: safetyModel.moderation
        )
        .confirmationDialog(
            L10n.string("Remove all your reactions?"),
            isPresented: Binding(
                get: { reactionPendingRemoval != nil },
                set: { presented in
                    if !presented { reactionPendingRemoval = nil }
                }
            ),
            titleVisibility: .visible,
            presenting: reactionPendingRemoval
        ) { pending in
            Button(L10n.string("Remove all"), role: .destructive) {
                // The reactions may have changed while the dialog was open.
                guard let removal = confirmedRemoval(of: pending) else { return }
                Task { await removal.perform(on: message, in: workspace) }
            }
            Button(L10n.string("Cancel"), role: .cancel) {}
        } message: { _ in
            Text(L10n.string("Removing a reaction removes every reaction you added to this message."))
        }
        .onAppear {
            hoverSelectionCoordinator.register(messageID: message.id, isSelectable: $isSelectable)
        }
        .onDisappear {
            hoverSelectionCoordinator.unregister(messageID: message.id)
        }
        // A recycled row, a deleted message, or selection mode closes a popover the row no
        // longer offers instead of leaving it aimed at whatever the row now shows.
        .onChange(of: inlineActionEligibility) { _, eligibility in
            inlineActionPresentation.reconcile(with: eligibility)
        }
        .onHover { hovering in
            inlineActionPresentation.isHoveringRow = hovering
            // Make this the active (selectable) bubble on hover-enter; do NOT clear on
            // exit, so the selection survives moving the cursor toward ⌘C / the menu bar.
            if hovering {
                hoverSelectionCoordinator.activate(messageID: message.id)
            }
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
        inlineActionPresentation.showsStrip(
            supportsChatActions: message.supportsChatActions,
            isSelectionMode: workspace.isTimelineSelectionMode
        )
    }

    private var inlineActionEligibility: MessageInlineActionPresentation.Eligibility {
        MessageInlineActionPresentation.Eligibility(
            messageID: message.id,
            supportsChatActions: message.supportsChatActions,
            canReact: message.canReact,
            isSelectionMode: workspace.isTimelineSelectionMode
        )
    }

    /// Remove for a failed own send: discarded on this device and never published, because a
    /// delete would tell the group about a message nobody received. `nil` for every other row.
    private var discardFailedSend: (() -> Void)? {
        guard message.isLocalPublishFailure else { return nil }
        return { [conversationModel, workspace, message] in
            Task { await FailedSendDiscard.run(message, model: conversationModel, workspace: workspace) }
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
                guard let author = eligibility.authorAccountIdHex else { return }
                blockTarget = MessageBlockTarget(accountIdHex: author)
            }
        )
    }

    /// Sends a hover-strip or context-menu pick. Those menus only have the window preview, so the
    /// pick is resolved against it.
    private func pickReaction(_ emoji: String) {
        handleReactionPick(MessageReactionPick.resolve(emoji: emoji, reactions: message.reactions), completeRead: nil)
    }

    /// Sends a pick, or holds it for confirmation when retracting the picked emoji would retract
    /// the account's other reactions with it. `completeRead` is the details popover's model when
    /// the pick was resolved against its complete list.
    private func handleReactionPick(_ pick: MessageReactionPick, completeRead: MessageReactionsViewModel?) {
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
            Task { await pick.perform(on: message, in: workspace) }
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

    /// The removal "Remove all" still sends, re-resolved against the same source the pick came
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

    private var usesBubbleSurface: Bool {
        showsDebugMetadata || message.hasBubbleContent
    }

    /// A reply that carries images or videos draws them inside its own bubble, under the quote,
    /// as iOS does — instead of as a detached card above a bubble holding only the quote.
    private var embedsVisualMediaInBubble: Bool {
        MessageReplyMediaLayout.embedsVisualMedia(
            hasReply: message.replyContext != nil,
            visualMediaCount: message.visualMediaAttachments.count
        )
    }

    /// The bubble's padding. A bubble wrapping media hugs it at `MessageReplyMediaLayout.outerInset`
    /// and moves the text back in by the difference, so captions and the metadata footer keep the
    /// text bubble's insets.
    private var bubbleHorizontalInset: CGFloat {
        embedsVisualMediaInBubble ? MessageReplyMediaLayout.outerInset : 12
    }

    private var bubbleVerticalInset: CGFloat {
        embedsVisualMediaInBubble ? MessageReplyMediaLayout.outerInset : 8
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

    private var usesStickerStyle: Bool {
        stickerEmoji != nil || customStickerEmoji != nil
    }

    private var reactionDetailsDependencies: MessageReactionDetailsDependencies {
        MessageReactionDetailsDependencies(
            reactor: { [workspace] in workspace.reactionReactorDisplay(accountIdHex: $0) },
            emojiImage: { [customEmojiImages] in customEmojiImages.reactionImage(for: $0) },
            loadEmojiImages: { [customEmojiImages] in customEmojiImages.loadReactions($0) },
            requestProfiles: { [workspace] in workspace.requestPeerProfileRefresh($0) },
            // The same pick as the React control, so one popover has one removal rule: taking
            // back a reaction that retracts the others too is confirmed either way.
            removeOwnReaction: { reaction in
                handleReactionPick(.remove(reaction), completeRead: reactionDetailsModel)
            },
            quickReactions: workspace.quickReactions,
            customEmoji: .conversation(conversationModel),
            emojiRecentsDefaults: workspace.preferences.defaults,
            // The popover resolves the pick against its complete list; the bubble only confirms
            // and sends it, so a selected emoji is taken back rather than re-sent as a no-op.
            react: message.canReact ? { pick in handleReactionPick(pick, completeRead: reactionDetailsModel) } : nil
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

    /// The pill rides the caption bubble when there is one and the media card when there is not.
    /// A sticker carries no surface, and a row that is only a timestamp offers no edge — both take
    /// their own row instead of overlapping the text above them.
    private var reactionChipPlacement: MessageReactionChipPlacement {
        .value(
            usesSurface: usesBubbleSurface || !message.contentMediaAttachments.isEmpty,
            usesStickerStyle: usesStickerStyle
        )
    }

    /// Incoming messages in a group carry the sender's name above the bubble and their avatar in a
    /// leading gutter; DMs and the local account's own messages carry neither, since there is only
    /// one person the message can be from. Shared with poll rows so the two never disagree.
    static func showsSenderIdentity(for message: MessageItem, isDirect: Bool) -> Bool {
        !message.isOutgoing && !isDirect
    }

    static func showsSenderIdentity(for message: MessageItem, in chat: ChatItem?) -> Bool {
        showsSenderIdentity(for: message, isDirect: chat?.isDirect ?? true)
    }

    private var showsSenderIdentity: Bool {
        Self.showsSenderIdentity(for: message, isDirect: isDirect)
    }

    private var showsSenderContactLink: Bool {
        showsSenderIdentity && !workspace.isTimelineSelectionMode
    }

    @ViewBuilder
    private var inlineActions: some View {
        if showsInlineActions {
            MessageInlineActions(
                presentation: $inlineActionPresentation,
                message: message,
                onReactionPick: pickReaction,
                moderation: moderationActions,
                discardFailedSend: discardFailedSend,
                customEmoji: .conversation(conversationModel)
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

    /// Retry under a failed own send.
    ///
    /// The red footer glyph and its tooltip are the whole of the failure story otherwise, and a
    /// tooltip is not an affordance. Retry is in the row's ⋯ menu too, where every other thing that
    /// can be done to a message lives — but a failure is worth answering without making the user go
    /// looking, so this one action is answered twice on purpose. Delete is not: it is destructive
    /// and belongs with the rest of the menu. Suppressed during multi-select, where the row is a
    /// checkbox target rather than a message.
    ///
    /// Gated on `deliveryIndicator`, which reads `.sending` again while a retry runs — so this
    /// stands down for that window and the bubble shows the same clock a first attempt shows,
    /// inside its own footer, instead of a progress line hanging underneath it.
    @ViewBuilder
    private var sendFailureActions: some View {
        if message.canRetryDelivery(at: deliveryClock), deliveryIndicator == .failed,
            !workspace.isTimelineSelectionMode
        {
            MessageSendFailureActions {
                Task { await workspace.retryDelivery(of: message) }
            }
            .padding(.horizontal, 5)
        }
    }

    /// Breathing room between the hover strip and the bubble edge.
    private static let inlineActionBubbleGap: CGFloat = 8

    private var inlineActionOffset: CGFloat {
        inlineActionWidth + Self.inlineActionBubbleGap
    }

    @ViewBuilder
    private var bubbleContent: some View {
        Group {
            if let stickerEmoji {
                MessageBubbleStickerContent(
                    isOutgoing: message.isOutgoing,
                    isSelectable: isSelectable,
                    showsBubbleMetadata: showsBubbleMetadata,
                    metadata: compactMetadata(onBubble: false)
                ) {
                    Text(verbatim: stickerEmoji)
                        .wnFont(.medium60)
                        .lineLimit(1)
                } inlineActions: {
                    inlineActions
                }
            } else if let customStickerEmoji {
                MessageBubbleStickerContent(
                    isOutgoing: message.isOutgoing,
                    isSelectable: isSelectable,
                    showsBubbleMetadata: showsBubbleMetadata,
                    metadata: compactMetadata(onBubble: false)
                ) {
                    CustomEmojiSticker(
                        shortcode: customStickerEmoji.shortcode,
                        image: customEmojiImages.image(for: customStickerEmoji.attachment.reference),
                        plaintextSha256: customStickerEmoji.attachment.reference.plaintextSha256
                    )
                } inlineActions: {
                    inlineActions
                }
            } else {
                MessageBubbleStandardContent(
                    message: message,
                    conversationModel: conversationModel,
                    bubblePolarity: bubblePolarity,
                    bodyColor: bodyColor,
                    showsDebugMetadata: showsDebugMetadata,
                    embedsVisualMediaInBubble: embedsVisualMediaInBubble,
                    collapsedBody: collapsedBody,
                    linkPreviewURL: linkPreviewURL,
                    nostrEventReference: nostrEventReference,
                    remoteGIFLoadingPreference: workspace.preferences.remoteGIFLoading,
                    showsInlineMetadata: showsInlineMetadata,
                    showsReservedMetadataRow: showsReservedMetadataRow,
                    showsBubbleMetadata: showsBubbleMetadata,
                    showsClusterFooter: showsClusterFooter,
                    hiddenMetadataLabel: hiddenMetadataLabel,
                    inlineMetadataSpacer: inlineMetadataSpacer,
                    bubbleHorizontalInset: bubbleHorizontalInset,
                    bubbleVerticalInset: bubbleVerticalInset,
                    textHorizontalInset: textHorizontalInset,
                    textBottomInset: textBottomInset,
                    isSelectable: isSelectable,
                    linkRegions: linkRegions,
                    metadata: compactMetadata(onBubble: true),
                    onOpenImageGallery: onOpenImageGallery,
                    onNavigateToMessage: onNavigateToMessage
                ) {
                    inlineActions
                }
                .environment(
                    \.customEmojiGlyphs, CustomEmojiGlyphs.value(for: message, store: customEmojiImages))
            }
        }
        .task(id: message.customEmoji.values.map(\.id).sorted()) {
            for attachment in message.customEmoji.values {
                customEmojiImages.load(attachment.reference)
            }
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

    /// This message's own disappearing countdown, when the core gives it a finite expiry.
    private var retentionCountdown: MessageRetentionCountdown? {
        MessageRetentionCountdown(message: message)
    }

    /// What a hidden footer would have said, kept for VoiceOver and the bubble's hover tooltip.
    private var hiddenMetadataLabel: String {
        message.metadataLabel(at: timestampReferenceDate, indicator: footerIndicator, locale: timestampLocale)
    }

    /// The first fetchable link in the message, while "Show Link Previews" is on.
    private var linkPreviewURL: URL? {
        guard !message.isDeleted, workspace.preferences.linkPreview.showsPreviews else { return nil }
        return LinkPreviewMetadata.previewURL(in: message.contentMarkdown)
    }

    /// The first public Nostr event the message links, while "Show Link Previews" is on: loading
    /// it asks relays the sender chose, the same cost a web preview has.
    private var nostrEventReference: String? {
        guard !message.isDeleted, workspace.preferences.linkPreview.showsPreviews else { return nil }
        return NostrEventPreview.previewReference(in: message.contentMarkdown)
    }

    private var showsInlineMetadata: Bool {
        showsBubbleMetadata && !showsDebugMetadata && message.supportsInlineMetadata
            && message.remoteGiphyMedia == nil
    }

    /// What the bubble shows of a long message until the reader opens it with Read more; nil when
    /// the body is drawn whole (`MessageBodyCollapse.excerpt(for:isExpanded:isSearchMatch:)`).
    private var collapsedBody: MessageBodyCollapse.Excerpt? {
        bodyCollapse.excerpt(for: message, isExpanded: isBodyExpanded, isSearchMatch: searchHighlight != nil)
    }

    private var showsReservedMetadataRow: Bool {
        showsBubbleMetadata && (!showsInlineMetadata || message.trimmedBody.isEmpty)
    }

    /// Transparent replica of `compactMetadata`, appended to the final text line so the
    /// wrapped text reserves room under the pinned overlay. Same strings and fonts as the
    /// visible copy so their widths track; interaction (the edit-history control) lives on
    /// the overlay, so this carries no link.
    private var inlineMetadataSpacer: Text {
        let font = MessageTypography.footer
        var parts: [Text] = []
        if showsClusterFooter, let systemImage = MessageDeliveryMarker.systemImage(for: footerIndicator) {
            parts.append(Text(Image(systemName: systemImage)).font(font))
        }
        if showsFailureNotice {
            parts.append(Text(L10n.string("Not delivered")).font(font))
        }
        if retentionCountdown != nil {
            // The countdown's frame is this same symbol; see `MessageRetentionPie`.
            parts.append(Text(Image(systemName: "circle")).font(font))
        }
        if showsFooterTime {
            parts.append(
                Text(message.timeLabel(at: timestampReferenceDate, locale: timestampLocale))
                    .font(font)
                    .monospacedDigit())
        }
        if showsEditedLabel {
            parts.append(Text(L10n.string("Edited")).font(font))
        }
        var result = Text(verbatim: "  ")
        for (index, part) in parts.enumerated() {
            if index > 0 { result = result + Text(verbatim: " ") }
            result = result + part
        }
        return result.foregroundColor(.clear)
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

    private func compactMetadata(onBubble: Bool) -> MessageBubbleCompactMetadata {
        MessageBubbleCompactMetadata(
            message: message,
            bubblePolarity: bubblePolarity,
            showsClusterFooter: showsClusterFooter,
            footerIndicator: footerIndicator,
            deliveryMarkerHelp: deliveryMarkerHelp,
            showsFailureNotice: showsFailureNotice,
            retentionCountdown: retentionCountdown,
            showsFooterTime: showsFooterTime,
            showsEditedLabel: showsEditedLabel,
            timestampReferenceDate: timestampReferenceDate,
            timestampLocale: timestampLocale,
            onBubble: onBubble
        ) {
            workspace.messagePendingEditHistory = message
        }
    }
}
