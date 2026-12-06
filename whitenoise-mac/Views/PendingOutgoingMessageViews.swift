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
    @State private var isHovering = false
    let message: PendingOutgoingMediaMessage
    let timestampReferenceDate: Date
    let timestampLocale: Locale

    private let maxContentWidth: CGFloat = 660
    private let bubbleGutter = MessageBubble.openSideReserve

    var body: some View {
        content
            .overlay(alignment: .leading) { retryControl }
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
            attachments
                .background {
                    if isMenuTarget {
                        RoundedRectangle(cornerRadius: MessageBubbleShape.cornerRadius, style: .continuous)
                            .fill(WNColor.fillSecondaryHover)
                            .padding(-4)
                    }
                }
                .opacity(dimsForSend ? 0.55 : 1)
                .overlay(alignment: .center) {
                    if dimsForSend {
                        ProgressView()
                            .controlSize(.large)
                            .accessibilityLabel(L10n.string("Sending"))
                    }
                }

            if !message.caption.isEmpty {
                PendingOutgoingMessageCaption(caption: message.caption)
                    .opacity(dimsForSend ? 0.55 : 1)
            }

            // Under the message on its outer side, as the committed row draws it (M-196). It says
            // what happened; Retry is on the hover strip and first in the right-click menu.
            metadata
                .opacity(dimsForSend ? 0.55 : 1)
                .font(MessageTypography.footer)
                .padding(.trailing, MessageRowContentStack.sideInset)
                .padding(.top, MessageRowContentStack.footerGap - 6)
        }
    }

    private var dimsForSend: Bool {
        message.state.isInFlight && message.inlineLoadingAudioAttachment == nil
    }

    /// The visual body of the bubble: the grid, then any audio/document rows. Never empty — a
    /// pending outgoing message exists only because it carries attachments.
    @ViewBuilder
    private var attachments: some View {
        VStack(alignment: .trailing, spacing: 6) {
            if let audio = message.inlineLoadingAudioAttachment {
                PendingOutgoingAudioRow(
                    attachment: audio,
                    isFailed: message.state == .failed,
                    onRetry: { workspace.retryPendingOutgoingMediaMessage(message.id) }
                )
            } else {
                if !message.visualAttachments.isEmpty {
                    PendingOutgoingMediaGrid(attachments: message.visualAttachments)
                }

                ForEach(message.nonvisualAttachments) { attachment in
                    PendingOutgoingMediaAttachmentRow(attachment: attachment)
                }
            }
        }
    }

    private var metadata: some View {
        PendingOutgoingMessageMetadata(
            createdAt: message.createdAt,
            isFailed: message.state == .failed,
            timestampReferenceDate: timestampReferenceDate,
            timestampLocale: timestampLocale,
            onRetry: workspace.isTimelineSelectionMode
                ? nil : { workspace.retryPendingOutgoingMediaMessage(message.id) }
        )
    }
}

/// Caption surface for a pending message, matching the sent bubble's fill and corner treatment so
/// the row does not visibly change shape when the real message replaces it.
private struct PendingOutgoingMessageCaption: View {
    let caption: String

    var body: some View {
        Text(caption)
            .font(MessageTypography.body)
            .foregroundStyle(MessagesPalette.sentBubbleContent)
            .multilineTextAlignment(.leading)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background {
                // The bubble's own shape, not a copy of it: the invariant this surface exists for is
                // that a pending row and the committed message that replaces it are the same shape.
                MessageBubbleShape()
                    .fill(MessagesPalette.sentBubble)
            }
            .frame(maxWidth: 540, alignment: .trailing)
    }
}

/// Delivery marker plus timestamp, matching `MessageBubble.compactMetadata` — a pending row is a
/// send that has not been confirmed yet, so it wears the same marker the core-committed ones do,
/// and a failed one says "Not delivered" where its time would be.
private struct PendingOutgoingMessageMetadata: View {
    let createdAt: Date
    let isFailed: Bool
    let timestampReferenceDate: Date
    let timestampLocale: Locale
    let onRetry: (() -> Void)?

    var body: some View {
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
        .font(MessageTypography.footer)
        .foregroundStyle(tint)
    }

    /// The transcript's secondary ink `MessageBubble.compactMetadata` uses, so a pending row and the
    /// delivered row that replaces it read identically.
    private var tint: Color { WNColor.messageReceivedSecondaryContent }
}

/// Grid of locally staged previews, using the published bubble's own row/tile geometry
/// (`MessageMediaGridPresentation`) so the layout does not shift when the real row lands.
private struct PendingOutgoingMediaGrid: View {
    let attachments: [PendingMediaAttachment]

    private let maxWidth: CGFloat = 360
    private let spacing: CGFloat = 3
    private let cornerRadius: CGFloat = AttachmentRowMetrics.cornerRadius

    var body: some View {
        VStack(alignment: .leading, spacing: spacing) {
            ForEach(rows) { row in
                HStack(spacing: spacing) {
                    ForEach(row.attachments) { attachment in
                        PendingOutgoingMediaTile(
                            attachment: attachment,
                            sideLength: row.side,
                            hiddenCount: attachment.id == visibleAttachments.last?.id ? hiddenCount : 0
                        )
                    }
                }
            }
        }
        .frame(
            width: maxWidth,
            height: MessageMediaGridPresentation.gridHeight(
                totalCount: attachments.count,
                maxWidth: maxWidth,
                spacing: spacing
            ),
            alignment: .topLeading
        )
        .clipShape(.rect(cornerRadius: cornerRadius, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                .strokeBorder(WNColor.borderTertiary, lineWidth: 1)
        }
    }

    private var visibleAttachments: [PendingMediaAttachment] {
        Array(attachments.prefix(MessageMediaGridPresentation.visibleCount(totalCount: attachments.count)))
    }

    private var hiddenCount: Int {
        MessageMediaGridPresentation.hiddenCount(totalCount: attachments.count)
    }

    private var rows: [PendingOutgoingMediaGridRow] {
        let visible = visibleAttachments
        return MessageMediaGridPresentation.rowRanges(totalCount: attachments.count)
            .enumerated()
            .compactMap { index, range in
                guard !range.isEmpty, range.upperBound <= visible.count else { return nil }
                return PendingOutgoingMediaGridRow(
                    id: index,
                    side: MessageMediaGridPresentation.tileSide(
                        rowCount: range.count,
                        maxWidth: maxWidth,
                        spacing: spacing
                    ),
                    attachments: Array(visible[range])
                )
            }
    }
}

private struct PendingOutgoingMediaGridRow: Identifiable {
    let id: Int
    let side: CGFloat
    let attachments: [PendingMediaAttachment]
}

private struct PendingOutgoingMediaTile: View {
    @Environment(\.displayScale) private var displayScale
    let attachment: PendingMediaAttachment
    let sideLength: CGFloat
    let hiddenCount: Int

    @State private var preview: NSImage?

    var body: some View {
        ZStack {
            WNColor.backgroundTertiary

            if let preview {
                Image(nsImage: preview)
                    .resizable()
                    .scaledToFill()
                    .frame(width: sideLength, height: sideLength)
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
                    .font(.title2.weight(.bold))
                    .foregroundStyle(WNColor.fillContentQuaternary)
            }
        }
        .frame(width: sideLength, height: sideLength)
        .clipped()
        .task(id: attachment.id) {
            await loadPreview()
        }
    }

    private func loadPreview() async {
        let data = attachment.data
        let maxPixelSize = ceil(sideLength * max(1, displayScale) * pendingMediaThumbnailOversample)
        preview = await Task.detached(priority: .utility) {
            PendingMediaDraftThumbnailDecoder.image(from: data, maxPixelSize: maxPixelSize)
        }.value
    }
}

/// A lone audio attachment on its way out, wearing the delivered player's exact geometry with a
/// spinner where the play button will be.
///
/// It renders through `MessageAudioAttachmentPlaceholder` — the same row a not-yet-downloaded
/// audio uses — rather than a shape of its own, which is the only way the row is guaranteed not to
/// resize when the published message replaces it. The waveform and duration are the real ones: the
/// sender recorded this audio, so unlike a download this side already knows both.
private struct PendingOutgoingAudioRow: View {
    let attachment: PendingMediaAttachment
    let isFailed: Bool
    let onRetry: () -> Void

    var body: some View {
        MessageAudioAttachmentPlaceholder(
            isOutgoing: true,
            accessibilityLabel: isFailed ? L10n.string("Not delivered") : L10n.string("Sending"),
            bars: bars,
            durationLabel: attachment.durationSeconds.map(MediaDurationLabel.string(for:))
                ?? MediaDurationLabel.placeholder,
            retryAction: isFailed ? onRetry : nil,
            retryHelp: L10n.string("Retry")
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

/// Document attachments, and audio travelling alongside them, which never enter the grid. Kept
/// intentionally plain: the message is still going out, so there is nothing to play or reveal yet.
///
/// A recording never reaches here — it takes the composer over on its own, so it is always the
/// message's only attachment and always renders as `PendingOutgoingAudioRow`.
private struct PendingOutgoingMediaAttachmentRow: View {
    let attachment: PendingMediaAttachment

    var body: some View {
        fileRow
            .foregroundStyle(AttachmentRowPalette.content(isOutgoing: true))
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .frame(width: 260, alignment: .leading)
            // The committed file card's corner, so nothing changes shape when the send lands.
            .background {
                RoundedRectangle(cornerRadius: AttachmentRowMetrics.cornerRadius, style: .continuous)
                    .fill(MessagesPalette.sentBubble)
            }
    }

    private var fileRow: some View {
        HStack(spacing: 10) {
            Image(systemName: attachment.kind.systemImageName)
                .font(.title3.weight(.semibold))

            VStack(alignment: .leading, spacing: 2) {
                Text(attachment.fileName)
                    .font(.subheadline.weight(.semibold))
                    .lineLimit(1)
                    .truncationMode(.middle)
                Text(attachment.durationLabel ?? attachment.sizeLabel)
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(AttachmentRowPalette.detailContent(isOutgoing: true))
            }

            Spacer(minLength: 0)
        }
    }
}
/// The bubble a text message wears while the core cannot speak for it: queued behind an earlier send,
/// or rolled back after its publish failed.
///
/// Shaped by the same `MessageBubbleShape`/`sentBubble` pair as a media caption and a committed own
/// row, so the swap to the real row does not change the row's shape. Deliberately *not* dimmed the
/// way a pending media bubble is: there is no preview here whose readiness is in question, only the
/// user's own sentence, and the footer marker already says it is on its way.
struct PendingOutgoingTextBubble: View {
    @Environment(WorkspaceState.self) private var workspace
    @Environment(\.transcriptCellVisibility) private var cellVisibility
    @Environment(\.pendingSendIsMenuTarget) private var isMenuTarget
    @State private var isHovering = false
    let message: PendingOutgoingTextMessage
    let timestampReferenceDate: Date
    let timestampLocale: Locale

    private let maxContentWidth: CGFloat = 660
    private let bubbleGutter = MessageBubble.openSideReserve

    var body: some View {
        VStack(alignment: .trailing, spacing: MessageRowContentStack.footerGap) {
            bubble

            // Below the bubble, on its outer side, as on every committed row (M-196): the marker,
            // then "Not delivered" or the time. Retry is on the hover strip and in the menu.
            PendingOutgoingMessageMetadata(
                createdAt: message.createdAt,
                isFailed: message.state == .failed,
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
            .foregroundStyle(MessagesPalette.sentBubbleContent)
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
