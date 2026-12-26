//
//  PendingOutgoingMessageViews.swift
//  whitenoise-mac
//
//  The bubble a media message wears between "sent" and "published": laid out like the real
//  outgoing row it is about to become, rendered from the plaintext still in memory, and covered by
//  a single loading treatment for the whole message rather than a badge per attachment.
//

import AppKit
import SwiftUI

/// Matches the published bubble's tile oversample so a pending preview and the row that replaces
/// it are decoded at the same resolution.
private let pendingMediaThumbnailOversample: CGFloat = 1.5

extension EnvironmentValues {
    @Entry fileprivate var pendingSendIsMenuTarget = false
}

/// A failed send uses the same row-owned menu highlight as a committed message.
struct PendingSendMenuTarget: ViewModifier {
    let rowID: String
    @State private var isMenuTarget = false
    @Environment(\.conversationHoverSelectionCoordinator) private var menus

    func body(content: Content) -> some View {
        content
            .environment(\.pendingSendIsMenuTarget, isMenuTarget)
            .onAppear { menus.register(messageID: rowID, isSelectable: .constant(false), isMenuTarget: $isMenuTarget) }
            .onDisappear { menus.unregister(messageID: rowID) }
    }
}

struct PendingOutgoingMessageBubble: View {
    @Environment(WorkspaceState.self) private var workspace
    @Environment(\.transcriptCellVisibility) private var cellVisibility
    @Environment(\.pendingSendIsMenuTarget) private var isMenuTarget
    @Environment(\.initialRowHover) private var initialRowHover
    @State private var isHovering = false
    let message: PendingOutgoingMediaMessage
    let timestampReferenceDate: Date
    let timestampLocale: Locale
    /// Opens the message this one replies to, as the committed row's quote does. Inert by default
    /// (previews, tests that do not need it).
    var onNavigateToMessage: (String) -> Void = { _ in }

    private let maxContentWidth: CGFloat = 660
    private let bubbleGutter = MessageBubble.openSideReserve

    var body: some View {
        content
            .contextMenu {
                if message.state == .failed, !workspace.isTimelineSelectionMode {
                    MessageOverflowMenu(actions: MessageRowAction.all(for: message, workspace: workspace))
                }
            }
            .animation(.smooth(duration: 0.12), value: showsOverflowControl)
            .frame(maxWidth: maxContentWidth, alignment: .trailing)
            .frame(maxWidth: .infinity, alignment: .trailing)
            .padding(.leading, bubbleGutter)
            // The committed row's trailing edge, so nothing moves sideways when the send lands.
            .padding(.trailing, MessageSelectionMark.contentClearance(isSelecting: workspace.isTimelineSelectionMode))
            .accessibilityElement(children: .contain)
            .accessibilityLabel(accessibilityLabel)
            // The whole row is the hover target, matching `MessageBubble`: the ⋯ appears when the
            // pointer is anywhere on the message, not only over the media itself.
            .contentShape(.rect)
            .onHover { isHovering = $0 }
            .onAppear { if initialRowHover != nil { isHovering = true } }
    }

    /// Retry on hover for a send that never reached the core, as a committed failed row has it;
    /// Retry and Remove are in the right-click menu too.
    private var retryControl: some View {
        PendingOutgoingRetryControl(
            isVisible: showsOverflowControl,
            removal: MessageRowAction.all(for: message, workspace: workspace).first { $0.kind == .delete }
        ) {
            workspace.retryPendingOutgoingMediaMessage(message.id)
        }
    }

    /// Failed sends only: a message still on its way out has nothing to retry and no cancellation
    /// story in the core, so an open menu would offer two actions that do nothing.
    private var showsOverflowControl: Bool {
        message.state == .failed && isHovering && !workspace.isTimelineSelectionMode
            && cellVisibility?.isObscured != true && !isMenuTarget
    }

    private var accessibilityLabel: String {
        message.state == .failed ? L10n.string("Not delivered") : L10n.string("Sending")
    }

    @ViewBuilder
    private var content: some View {
        VStack(alignment: .trailing, spacing: 6) {
            // One dimmer and one spinner for the message, never one per file: the user pressed
            // Send once, so there is one thing to wait for. The spinner is centered on the media
            // alone rather than on the whole row — a caption or the timestamp footer below the
            // grid would otherwise drag the overlay's midpoint down off the image. The dim is
            // applied per part instead of to the stack so it does not fade the spinner with it.
            //
            // An audio-only message opts out of both: its row shows the wait in the well the play
            // button lands in (`inlineLoadingAudioAttachment`), which is where a listener already
            // looks. A large spinner floated over that single short row on top of it would be the
            // same send announced twice, and the dim would fade the inline one along with the row.
            // The committed row's media shell (M-197): media, then the caption on the text
            // column, 6 pt in from the sent bubble's edge.
            Group {
                if isFilesOnly {
                    // Files alone, as the committed row: the shell hugs the widest file name or the
                    // caption, between the card's minimum and the album's width.
                    MessageBubbleColumn(
                        spacing: MessageReplyMediaLayout.outerInset, maxWidth: MessageVisualMediaGrid.width
                    ) {
                        if let replyContext = message.replyContext {
                            // Spans the shell, never widens it: the column offers it the widest card's
                            // width, as on the committed row.
                            replyQuote(replyContext)
                                .opacity(dimsForSend ? 0.55 : 1)
                                .layoutValue(key: MessageBubbleFillsWidthKey.self, value: true)
                        }
                        ForEach(message.nonvisualAttachments) { attachment in
                            PendingOutgoingMediaAttachmentRow(attachment: attachment)
                                // The committed card's width rule, so the bubble keeps its width when the send lands.
                                .frame(
                                    idealWidth: MessageBubbleMedia.fileCardWidth(fileName: attachment.fileName),
                                    maxWidth: .infinity, alignment: .leading
                                )
                                .opacity(dimsForSend ? 0.55 : 1)
                                .layoutValue(key: MessageBubbleFillsWidthKey.self, value: true)
                        }
                        if !message.caption.isEmpty {
                            PendingOutgoingMessageCaption(caption: message.caption)
                                .opacity(dimsForSend ? 0.55 : 1)
                                .layoutValue(key: MessageBubbleFillsWidthKey.self, value: true)
                        }
                    }
                    .overlay(alignment: .center) {
                        if dimsForSend {
                            PendingOutgoingUploadIndicator()
                        }
                    }
                } else {
                    VStack(alignment: .leading, spacing: MessageReplyMediaLayout.outerInset) {
                        // Above the media at the media's inset, as the committed row draws it; the
                        // shell's fixed width below keeps a caption-less bubble at the media's width.
                        if let replyContext = message.replyContext {
                            replyQuote(replyContext)
                                .opacity(dimsForSend ? 0.55 : 1)
                        }

                        if let audio = message.inlineLoadingAudioAttachment {
                            PendingOutgoingAudioRow(attachment: audio, isFailed: message.state == .failed)
                        } else {
                            attachments
                                .opacity(dimsForSend ? 0.55 : 1)
                                .overlay(alignment: .center) {
                                    if dimsForSend {
                                        PendingOutgoingUploadIndicator()
                                    }
                                }
                        }

                        if !message.caption.isEmpty {
                            PendingOutgoingMessageCaption(caption: message.caption)
                                .opacity(dimsForSend ? 0.55 : 1)
                        }
                    }
                    .frame(width: shellWidth, alignment: .leading)
                }
            }
            .padding(MessageReplyMediaLayout.outerInset)
            .background {
                BubbleBackground(polarity: .sent, isHighlighted: isMenuTarget)
            }
            .overlay(alignment: .leading) { retryControl }

            // A failed send offers Retry beside its status, as the committed row does (M-196).
            metadata
                .opacity(dimsForSend ? 0.55 : 1)
                .font(MessageTypography.footer)
                .padding(.trailing, MessageRowContentStack.sideInset)
                .padding(.top, MessageRowContentStack.footerGap - 6)
        }
    }

    /// The committed row's quote card (`MessageBubble.standardBubbleContent`), so the reply keeps
    /// its quote while the media uploads and nothing shifts when the send lands.
    private func replyQuote(_ context: MessageReplyContext) -> MessageReplyContextView {
        MessageReplyContextView(
            context: context,
            isOutgoing: true,
            quotesViewer: quotesViewer(context),
            fillsWidth: true,
            onOpen: { onNavigateToMessage(context.targetMessageId) }
        )
    }

    /// As `MessageBubble.quotesViewer`: a quote of the viewer's own message names "You".
    private func quotesViewer(_ context: MessageReplyContext) -> Bool {
        guard let author = context.senderAccountIdHex?.lowercased(), !author.isEmpty,
            let viewer = workspace.activeAccount?.accountIdHex.lowercased()
        else { return false }
        return author == viewer
    }

    private var dimsForSend: Bool {
        message.state.isInFlight && message.inlineLoadingAudioAttachment == nil
    }

    /// The visual body of the bubble: the grid, then any audio/document rows. Never empty — a
    /// pending outgoing message exists only because it carries attachments.
    private var attachments: some View {
        VStack(alignment: .leading, spacing: MessageReplyMediaLayout.outerInset) {
            if !album.isEmpty {
                PendingOutgoingMediaGrid(attachments: album)
            }

            // A GIF stages in the tile the committed row draws it in (`MessageGIFAttachmentTile`),
            // so the row keeps its height when the send lands.
            ForEach(gifs) { attachment in
                PendingOutgoingMediaTile(attachment: attachment, size: MessageGIFAttachmentTile.size, hiddenCount: 0)
                    .clipShape(.rect(cornerRadius: MessageReplyMediaLayout.innerCornerRadius, style: .continuous))
            }

            ForEach(message.nonvisualAttachments) { attachment in
                if attachment.kind == .audio {
                    PendingOutgoingAudioRow(
                        attachment: attachment, isFailed: message.state == .failed, showsProgress: false)
                } else {
                    PendingOutgoingMediaAttachmentRow(attachment: attachment)
                }
            }
        }
    }

    private var gifs: [PendingMediaAttachment] {
        message.visualAttachments.filter { $0.kind == .image && AttachmentGIF.isGIF(mediaType: $0.mediaType) }
    }

    /// Photos and videos, as the committed row's album.
    private var album: [PendingMediaAttachment] {
        message.visualAttachments.filter { !($0.kind == .image && AttachmentGIF.isGIF(mediaType: $0.mediaType)) }
    }

    /// Files and nothing visual, as the committed row's `MessageBubbleMedia.isFilesOnly`.
    private var isFilesOnly: Bool {
        message.visualAttachments.isEmpty && !message.nonvisualAttachments.isEmpty
            && message.nonvisualAttachments.allSatisfy { $0.kind == .file }
    }

    /// The shell's content width, as the committed row's `MessageBubbleMedia.shellWidth`.
    private var shellWidth: CGFloat {
        // Audio-only sends keep the committed player's compact width.
        if !message.attachments.isEmpty, message.attachments.allSatisfy({ $0.kind == .audio }) {
            return MessageAudioRow<EmptyView, EmptyView>.shellContentWidth
        }
        let album = album
        guard album.count == 1, gifs.isEmpty, message.nonvisualAttachments.isEmpty
        else { return MessageVisualMediaGrid.width }
        return PendingOutgoingMediaGrid.layout(for: album).size.width
    }

    private var metadata: some View {
        PendingOutgoingMessageMetadata(
            createdAt: message.createdAt,
            isFailed: message.state == .failed,
            failureReason: message.failureReason,
            timestampReferenceDate: timestampReferenceDate,
            timestampLocale: timestampLocale,
            onRetry: workspace.isTimelineSelectionMode
                ? nil : { workspace.retryPendingOutgoingMediaMessage(message.id) }
        )
    }
}

/// A pending message's caption on the media shell's text column: 12 pt from the bubble's side and
/// 8 pt from its bottom, as the committed row draws it.
private struct PendingOutgoingMessageCaption: View {
    let caption: String

    var body: some View {
        Text(caption)
            .font(MessageTypography.body)
            .foregroundStyle(MessageBubblePolarity.sent.content)
            .multilineTextAlignment(.leading)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 12 - MessageReplyMediaLayout.outerInset)
            .padding(.bottom, 8 - MessageReplyMediaLayout.outerInset)
    }
}

/// The one wait over a sending message's media, iOS's `MessageMediaUploadIndicator` without byte
/// progress (which this send path does not report): a white spinner in a 48 pt disc of black at
/// 0.55.
private struct PendingOutgoingUploadIndicator: View {
    var body: some View {
        ProgressView()
            .controlSize(.regular)
            .tint(WNColor.fillContentQuaternary)
            .frame(width: 48, height: 48)
            .background(Color.black.opacity(0.55), in: Circle())
            .accessibilityLabel(L10n.string("Sending"))
    }
}

#Preview("Pending media reply") {
    let image = NSImage(size: NSSize(width: 320, height: 200), flipped: false) { rect in
        NSColor.systemTeal.setFill()
        rect.fill()
        return true
    }
    let png =
        NSBitmapImageRep(data: image.tiffRepresentation ?? Data())?
        .representation(using: .png, properties: [:]) ?? Data()
    let reply = MessageReplyContext(
        targetMessageId: "preview-target", senderName: "Alice", body: "Can you send the photo from yesterday?")
    VStack(alignment: .trailing, spacing: 16) {
        PendingOutgoingMessageBubble(
            message: PendingOutgoingMediaMessage(
                attachments: [
                    PendingMediaAttachment(fileName: "photo.png", mediaType: "image/png", data: png, dim: "320x200")
                ],
                caption: "",
                replyContext: reply
            ),
            timestampReferenceDate: Date(),
            timestampLocale: .current
        )
        PendingOutgoingMessageBubble(
            message: PendingOutgoingMediaMessage(
                attachments: [
                    PendingMediaAttachment(fileName: "notes.pdf", mediaType: "application/pdf", data: Data(), dim: nil)
                ],
                caption: "",
                replyContext: reply,
                state: .failed
            ),
            timestampReferenceDate: Date(),
            timestampLocale: .current
        )
    }
    .padding()
    .frame(width: 600)
    .environment(WorkspaceState.preview())
}

#Preview("Upload indicator") {
    PendingOutgoingUploadIndicator()
        .padding()
        .background(Color.gray)
}

#Preview("Not delivered, and why") {
    var message = PendingOutgoingTextMessage(text: "Ok")
    message.markFailed(
        reason: L10n.string("This conversation needs to be rejoined before you can send messages."),
        needsFreshClientTokenOnRetry: false)
    return PendingOutgoingTextBubble(message: message, timestampReferenceDate: Date(), timestampLocale: .current)
        .padding()
        .frame(width: 600)
        .environment(WorkspaceState.preview())
}

/// Delivery marker plus timestamp, matching `MessageBubble.compactMetadata` — a pending row is a
/// send that has not been confirmed yet, so it wears the same marker the core-committed ones do,
/// and a failed one says "Not delivered" where its time would be, and why on the line below.
private struct PendingOutgoingMessageMetadata: View {
    let createdAt: Date
    let isFailed: Bool
    let failureReason: String?
    let timestampReferenceDate: Date
    let timestampLocale: Locale
    let onRetry: (() -> Void)?

    var body: some View {
        VStack(alignment: .trailing, spacing: 2) {
            HStack(spacing: 3) {
                MessageDeliveryMarker(indicator: isFailed ? .failed : .sending)
                    .foregroundStyle(isFailed ? WNColor.backgroundContentDestructiveSecondary : tint)

                if isFailed {
                    Text(L10n.string("Not delivered"))
                        .foregroundStyle(WNColor.backgroundContentDestructiveSecondary)
                    if let onRetry { MessageSendFailureActions(onRetry: onRetry) }
                } else {
                    // Time only, as on the committed row that replaces it: the day header above names
                    // the day, and the full date shows on hover.
                    Text(DisplayText.messageTime(for: createdAt, locale: timestampLocale))
                        .monospacedDigit()
                        .help(DisplayText.messageDateTime(for: createdAt, locale: timestampLocale))
                }
            }
            if let failureReason {
                Text(failureReason)
                    .multilineTextAlignment(.trailing)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: MessageVisualMediaGrid.width, alignment: .trailing)
            }
        }
        .font(MessageTypography.footer)
        .foregroundStyle(tint)
    }

    /// The transcript's secondary ink `MessageBubble.compactMetadata` uses, so a pending row and the
    /// delivered row that replaces it read identically.
    private var tint: Color { WNColor.messageReceivedSecondaryContent }
}

/// Grid of locally staged previews, using the published bubble's own frames
/// (`MessageMediaGridPresentation`) so the layout does not shift when the real row lands.
private struct PendingOutgoingMediaGrid: View {
    let attachments: [PendingMediaAttachment]

    static func layout(for attachments: [PendingMediaAttachment]) -> MessageMediaGridLayout {
        MessageMediaGridPresentation.layout(
            totalCount: attachments.count, width: MessageVisualMediaGrid.width,
            singleItemDim: attachments.first?.dim)
    }

    var body: some View {
        let layout = Self.layout(for: attachments)
        let visible = Array(attachments.prefix(layout.frames.count))
        ZStack(alignment: .topLeading) {
            ForEach(Array(visible.enumerated()), id: \.element.id) { index, attachment in
                let frame = layout.frames[index]
                PendingOutgoingMediaTile(
                    attachment: attachment,
                    size: frame.size,
                    hiddenCount: index == visible.count - 1 ? layout.overflowCount : 0
                )
                .position(x: frame.midX, y: frame.midY)
            }
        }
        .frame(width: layout.size.width, height: layout.size.height, alignment: .topLeading)
        .clipShape(.rect(cornerRadius: MessageReplyMediaLayout.innerCornerRadius, style: .continuous))
    }
}

private struct PendingOutgoingMediaTile: View {
    @Environment(\.displayScale) private var displayScale
    let attachment: PendingMediaAttachment
    let size: CGSize
    let hiddenCount: Int

    @State private var preview: NSImage?

    var body: some View {
        ZStack {
            WNColor.backgroundTertiary

            if let preview {
                Image(nsImage: preview)
                    .resizable()
                    .scaledToFill()
                    .frame(width: size.width, height: size.height)
                    .clipped()
                    .accessibilityLabel(attachment.fileName)
            } else {
                Image(systemName: attachment.kind.systemImageName)
                    .font(.title.weight(.semibold))
                    .foregroundStyle(WNColor.backgroundContentTertiary)
            }

            if hiddenCount > 0 {
                WNColor.overlayTertiary
                Text(verbatim: "+\(hiddenCount)")
                    .font(.title.weight(.medium))
                    .foregroundStyle(WNColor.fillContentQuaternary)
            }
        }
        .frame(width: size.width, height: size.height)
        .clipped()
        .task(id: attachment.id) {
            await loadPreview()
        }
    }

    private func loadPreview() async {
        let data = attachment.data
        let maxPixelSize = ceil(max(size.width, size.height) * max(1, displayScale) * pendingMediaThumbnailOversample)
        preview = await Task.detached(priority: .utility) {
            PendingMediaDraftThumbnailDecoder.image(from: data, maxPixelSize: maxPixelSize)
        }.value
    }
}

/// Pending audio shares the delivered player's dimensions. A single attachment shows progress in
/// the play well. Audio in a multi-attachment send shows an idle play glyph under the shared
/// progress overlay. Failed sends also use the idle glyph and offer Retry beside the bubble.
private struct PendingOutgoingAudioRow: View {
    let attachment: PendingMediaAttachment
    let isFailed: Bool
    var showsProgress = true

    var body: some View {
        MessageAudioAttachmentPlaceholder(
            isOutgoing: true,
            accessibilityLabel: isFailed ? L10n.string("Not delivered") : L10n.string("Sending"),
            bars: bars,
            durationLabel: attachment.durationSeconds.map(MediaDurationLabel.string(for:))
                ?? MediaDurationLabel.placeholder,
            retryAction: nil,
            isSettled: isFailed || !showsProgress
        )
    }

    /// An audio *file* the user attached carries no samples — nothing analysed it — so it falls
    /// back to the same flat bars a download shows until its payload lands.
    private var bars: [ComposerAudioWaveformBar] {
        attachment.waveformSamples.isEmpty
            ? ComposerAudioWaveformPresentation.fallbackPlaybackBars
            : ComposerAudioWaveformPresentation.bars(for: attachment.waveformSamples)
    }
}

private struct PendingOutgoingMediaAttachmentRow: View {
    let attachment: PendingMediaAttachment

    var body: some View {
        MessageAttachmentStatusRow(
            systemImage: AttachmentFileSymbol.name(mediaType: attachment.mediaType, fileName: attachment.fileName),
            title: attachment.fileName,
            detail: attachment.durationLabel ?? attachment.sizeLabel,
            isOutgoing: true
        )
    }
}
/// The bubble a text message wears while the core cannot speak for it: queued behind an earlier send,
/// or rolled back after its publish failed.
///
/// Drawn on the same `BubbleBackground` in the sent polarity as a media caption and a committed own
/// row, so the swap to the real row does not change the row's shape. Deliberately *not* dimmed the
/// way a pending media bubble is: there is no preview here whose readiness is in question, only the
/// user's own sentence, and the footer marker already says it is on its way.
struct PendingOutgoingTextBubble: View {
    @Environment(WorkspaceState.self) private var workspace
    @Environment(\.transcriptCellVisibility) private var cellVisibility
    @Environment(\.pendingSendIsMenuTarget) private var isMenuTarget
    @Environment(\.initialRowHover) private var initialRowHover
    @State private var isHovering = false
    let message: PendingOutgoingTextMessage
    let timestampReferenceDate: Date
    let timestampLocale: Locale

    private let maxContentWidth: CGFloat = 660
    private let bubbleGutter = MessageBubble.openSideReserve

    var body: some View {
        VStack(alignment: .trailing, spacing: MessageRowContentStack.footerGap) {
            bubble

            // The marker, failure status and Retry share the same line as on a committed row.
            PendingOutgoingMessageMetadata(
                createdAt: message.createdAt,
                isFailed: message.state == .failed,
                failureReason: message.failureReason,
                timestampReferenceDate: timestampReferenceDate,
                timestampLocale: timestampLocale,
                onRetry: workspace.isTimelineSelectionMode
                    ? nil : { workspace.retryPendingOutgoingTextMessage(message.id) }
            )
            .padding(.trailing, MessageRowContentStack.sideInset)
        }
        .contextMenu {
            if message.state == .failed, !workspace.isTimelineSelectionMode {
                MessageOverflowMenu(actions: MessageRowAction.all(for: message, workspace: workspace))
            }
        }
        .animation(.smooth(duration: 0.12), value: showsOverflowControl)
        .frame(maxWidth: maxContentWidth, alignment: .trailing)
        .frame(maxWidth: .infinity, alignment: .trailing)
        .padding(.leading, bubbleGutter)
        // The committed row's trailing edge, so nothing moves sideways when the send lands.
        .padding(.trailing, MessageSelectionMark.contentClearance(isSelecting: workspace.isTimelineSelectionMode))
        .accessibilityElement(children: .contain)
        .accessibilityLabel(accessibilityLabel)
        .contentShape(.rect)
        .onHover { isHovering = $0 }
        .onAppear { if initialRowHover != nil { isHovering = true } }
    }

    /// The sentence on the sent-bubble fill.
    ///
    /// Not `PendingOutgoingMessageCaption`: that surface stretches its text to the full proposed
    /// width so a caption lines up with the media grid above it, which for a bubble with no grid
    /// would render every "ok" as a 540pt-wide slab. The width cap is applied *outside* the
    /// background here, so the fill hugs the text and the cap only bounds how far it may wrap.
    private var bubble: some View {
        Text(displayText)
            .font(MessageTypography.body)
            .foregroundStyle(MessageBubblePolarity.sent.content)
            .multilineTextAlignment(.leading)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background {
                // The bubble's own shape, not a copy of it: a pending row and the committed message
                // that replaces it have to be the same shape.
                BubbleBackground(polarity: .sent, isHighlighted: isMenuTarget)
            }
            // On the painted bubble, not the row: a short text's footer is wider than its bubble, and
            // Retry belongs 8 pt off the bubble's open side, as a committed row's hover strip is.
            .overlay(alignment: .leading) { retryControl }
            .frame(maxWidth: 540, alignment: .trailing)
    }

    private var retryControl: some View {
        PendingOutgoingRetryControl(
            isVisible: showsOverflowControl,
            removal: MessageRowAction.all(for: message, workspace: workspace).first { $0.kind == .delete }
        ) {
            workspace.retryPendingOutgoingTextMessage(message.id)
        }
    }

    /// Failed sends only, matching the media bubble: a message still on its way out has nothing to
    /// retry and no cancellation story in the core.
    private var showsOverflowControl: Bool {
        message.state == .failed && isHovering && !workspace.isTimelineSelectionMode
            && cellVisibility?.isObscured != true && !isMenuTarget
    }

    private var accessibilityLabel: String {
        message.state == .failed ? L10n.string("Not delivered") : L10n.string("Sending")
    }

    /// The message with its mention tokens read back as names.
    ///
    /// `message.text` is the wire form — Send canonicalizes every mention to an npub — so rendering
    /// it raw would put `@npub1…` in the bubble and then swap it for `@Alice` the moment the real row
    /// arrived. Resolved here rather than stored on the message so a nickname written while the send
    /// is still out is picked up too, exactly as the committed rows do it.
    private var displayText: String {
        guard let groupIdHex = workspace.selectedChat?.id else { return message.text }
        return MentionDisplayResolver.resolve(
            in: message.text,
            mentionNames: workspace.cachedMentionNames(groupIdHex: groupIdHex)
        )
    }
}

/// The Retry control both pending bubbles wear on hover, where a committed row has its hover
/// strip: a failed send offers Retry and Remove there, as a committed failed row does (M-214). Both
/// are in the bubble's right-click menu too (`MessageOverflowMenu`).
///
/// The visibility gate stays with the caller — each bubble animates on it — and the measured width
/// stays here, where the control that is measured lives.
private struct PendingOutgoingRetryControl: View {
    let isVisible: Bool
    /// The menu's own Remove, one click away; nil leaves Retry alone.
    var removal: MessageRowAction?
    let onRetry: () -> Void

    @State private var overflowWidth: CGFloat = 0

    /// Breathing room between the control and the bubble edge, matching `MessageBubble`.
    private static let overflowBubbleGap: CGFloat = 8

    var body: some View {
        if isVisible {
            HStack(spacing: MessageInlineActions.spacing) {
                Button(action: onRetry) {
                    MessageInlineActionIcon(systemName: "arrow.clockwise", label: L10n.string("Retry"))
                }
                .buttonStyle(.plain)
                .help(L10n.string("Retry"))
                if let removal {
                    Button(action: removal.run) {
                        MessageInlineActionIcon(systemName: "trash", label: removal.title)
                    }
                    .buttonStyle(.plain)
                    .help(removal.title)
                }
            }
            .fixedSize()
            // Pushed clear of the bubble by the width SwiftUI measured, the way `MessageBubble`
            // places its own hover strip — `.alignmentGuide` does not survive the `ViewBuilder`
            // conditional above it, and would leave the control drawn on top of the message.
            .onGeometryChange(for: CGFloat.self) { proxy in
                proxy.size.width
            } action: { width in
                overflowWidth = width
            }
            .transcriptFloatingControlClearance()
            .offset(x: -(overflowWidth + Self.overflowBubbleGap))
            .opacity(overflowWidth > 0 ? 1 : 0)
            .transition(.opacity.combined(with: .scale(scale: 0.96, anchor: .trailing)))
        }
    }
}
