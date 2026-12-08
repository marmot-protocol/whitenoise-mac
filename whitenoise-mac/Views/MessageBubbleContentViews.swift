import SwiftUI

/// Compact footer for a message bubble, sticker, or captionless media row.
///
/// Ordered to match iOS: delivery marker, then the time (or the failure notice), then Edited.
/// A message with its own finite expiry shows its twelve-step countdown just before the time.
/// The chat's timer setting stays in the conversation header, and the exact expiry stays in
/// the tooltip and the spoken label.
struct MessageBubbleCompactMetadata: View {
    let message: MessageItem
    let bubblePolarity: MessageBubblePolarity
    let showsClusterFooter: Bool
    let footerIndicator: MessageDeliveryIndicator
    let deliveryMarkerHelp: String
    let showsFailureNotice: Bool
    let retentionCountdown: MessageRetentionCountdown?
    let showsFooterTime: Bool
    let showsEditedLabel: Bool
    let timestampReferenceDate: Date
    let timestampLocale: Locale
    let onBubble: Bool
    var isPlaceholder: Bool = false
    let onViewEditHistory: () -> Void

    var placeholder: Self {
        var copy = self
        copy.isPlaceholder = true
        return copy
    }

    /// The timestamp/delivery footer's tint: the sent or received bubble's own secondary role
    /// inside a bubble, and the native secondary label on the transcript surface beneath a sticker
    /// or a caption-less media card.
    private var tint: Color {
        onBubble ? bubblePolarity.secondaryContent : WNColor.messageReceivedSecondaryContent
    }

    var body: some View {
        HStack(spacing: 4) {
            if showsClusterFooter, MessageDeliveryMarker.systemImage(for: footerIndicator) != nil {
                MessageDeliveryMarker(indicator: footerIndicator)
                    // Only a real failure earns the alarm color, and a message some members may lack
                    // the warning color; an in-flight send stays in the metadata's own tint.
                    .foregroundStyle(
                        Self.deliveryMarkerColor(
                            for: footerIndicator,
                            isOutgoing: message.isOutgoing,
                            otherwise: tint
                        )
                    )
                    .help(deliveryMarkerHelp)
            }
            if showsFailureNotice {
                Text(L10n.string("Not delivered"))
                    .foregroundStyle(
                        Self.deliveryMarkerColor(for: .failed, isOutgoing: message.isOutgoing, otherwise: tint)
                    )
            }
            if let retentionCountdown {
                if isPlaceholder {
                    // Reserves the indicator's exact symbol frame without scheduling a second timeline.
                    Image(systemName: "circle")
                } else {
                    MessageRetentionIndicator(countdown: retentionCountdown)
                        .help(message.retentionExpirationLabel(locale: timestampLocale) ?? "")
                }
            }
            if showsFooterTime {
                Text(message.timeLabel(at: timestampReferenceDate, locale: timestampLocale))
                    .monospacedDigit()
                    .help(message.retentionExpirationLabel(locale: timestampLocale) ?? "")
            }
            if showsEditedLabel {
                Button(L10n.string("Edited"), action: onViewEditHistory)
                    .buttonStyle(.plain)
                    .help(L10n.string("View edit history"))
            }
        }
        .font(MessageTypography.footer)
        .foregroundStyle(tint)
        .accessibilityLabel(
            message.metadataLabel(
                at: timestampReferenceDate,
                indicator: footerIndicator,
                locale: timestampLocale
            )
        )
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
}

struct MessageBubbleStickerContent<Glyph: View, InlineActions: View>: View {
    let isOutgoing: Bool
    let isSelectable: Bool
    let showsBubbleMetadata: Bool
    let metadata: MessageBubbleCompactMetadata
    @ViewBuilder let glyph: () -> Glyph
    @ViewBuilder let inlineActions: () -> InlineActions

    var body: some View {
        VStack(alignment: .trailing, spacing: 2) {
            glyph()
                .padding(.horizontal, 4)

            if showsBubbleMetadata {
                metadata
                    .padding(.horizontal, 4)
            }
        }
        .textSelectable(isSelectable)
        .overlay(alignment: isOutgoing ? .leading : .trailing) {
            inlineActions()
        }
        .frame(maxWidth: 540, alignment: isOutgoing ? .trailing : .leading)
    }
}

struct MessageBubbleStandardContent<InlineActions: View>: View {
    let message: MessageItem
    let conversationModel: ConversationViewModel
    let bubblePolarity: MessageBubblePolarity
    let bodyColor: Color
    let showsDebugMetadata: Bool
    let embedsVisualMediaInBubble: Bool
    let collapsedBody: MessageBodyCollapse.Excerpt?
    let linkPreviewURL: URL?
    let nostrEventReference: String?
    let remoteGIFLoadingPreference: RemoteGIFLoadingPreference
    let showsInlineMetadata: Bool
    let showsReservedMetadataRow: Bool
    let showsBubbleMetadata: Bool
    let showsClusterFooter: Bool
    let hiddenMetadataLabel: String
    let inlineMetadataSpacer: Text
    let bubbleHorizontalInset: CGFloat
    let bubbleVerticalInset: CGFloat
    let textHorizontalInset: CGFloat
    let textBottomInset: CGFloat
    let isSelectable: Bool
    let linkRegions: MessageLinkRegions
    let metadata: MessageBubbleCompactMetadata
    let onOpenImageGallery: (MessageImageGalleryPresentation) -> Void
    let onNavigateToMessage: (String) -> Void
    @ViewBuilder let inlineActions: () -> InlineActions

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if showsDebugMetadata {
                MessageDebugMetadataView(message: message, isOutgoing: message.isOutgoing)
            }

            if let replyContext = message.replyContext {
                // Over media the quote sits at the media's inset, not the text's, on purpose: it
                // lines up with the grid under it, as the iOS rich-media bubble does.
                MessageReplyContextView(
                    context: replyContext,
                    isOutgoing: message.isOutgoing,
                    fillsWidth: embedsVisualMediaInBubble,
                    onOpen: { onNavigateToMessage(replyContext.targetMessageId) }
                )
            }

            if embedsVisualMediaInBubble {
                MessageVisualMediaGrid(
                    message: message,
                    attachments: message.visualMediaAttachments,
                    isOutgoing: message.isOutgoing,
                    onOpenImageGallery: onOpenImageGallery,
                    cornerRadius: MessageReplyMediaLayout.innerCornerRadius
                )
            }

            // One container, so the insets wrap the text block rather than each line of it.
            VStack(alignment: .leading, spacing: 8) {
                if let giphyMedia = message.remoteGiphyMedia {
                    RemoteGiphyMediaView(
                        media: giphyMedia,
                        mayLoadAutomatically: message.isOutgoing,
                        loadingPreference: remoteGIFLoadingPreference
                    )
                } else if !message.trimmedBody.isEmpty {
                    if let linkPreviewURL {
                        LinkPreviewCard(url: linkPreviewURL, loader: .shared)
                            .id(linkPreviewURL)
                    }

                    if let nostrEventReference {
                        NostrEventPreviewCard(
                            reference: nostrEventReference, store: conversationModel.nostrEventPreviews
                        )
                        .id(nostrEventReference)
                    }

                    MarkdownMessageView(
                        message: message,
                        excerpt: collapsedBody,
                        // A collapsed bubble's last line is Read more, which reserves the slot.
                        trailingMetadata: showsInlineMetadata && collapsedBody == nil ? inlineMetadataSpacer : nil
                    )
                    .font(MessageTypography.body)
                    .foregroundStyle(bodyColor)
                    // A mention is a link run without a color, so the tint is what it draws in: the
                    // bubble's own content, as on iOS. Real links take the bubble's link role per run
                    // (`MessageLinkStyle`).
                    .tint(bodyColor)
                    .multilineTextAlignment(.leading)

                    if collapsedBody != nil {
                        MessageReadMoreButton(
                            polarity: bubblePolarity,
                            trailingMetadata: showsBubbleMetadata ? inlineMetadataSpacer : nil
                        ) {
                            conversationModel.expandBody(messageIdHex: message.id)
                        }
                    }
                }

                if showsReservedMetadataRow, collapsedBody == nil {
                    metadata.placeholder.hidden()
                }
            }
            .padding(.horizontal, textHorizontalInset)
            .padding(.bottom, textBottomInset)
        }
        // Media sets the bubble's width: the quote stretches to it and the caption wraps inside it.
        .frame(width: embedsVisualMediaInBubble ? MessageVisualMediaGrid.width : nil, alignment: .leading)
        // One hover-gated selection gate for the whole bubble: `.textSelection` propagates
        // through the environment to the body + reply-quote Text, so only the active bubble
        // (`isSelectable`) is backed by a selection NSView. See whitenoise-mac#205.
        .textSelectable(isSelectable)
        .environment(\.messageLinkRegions, linkRegions)
        // Quotes, links and Markdown's quieter runs take the bubble's own foreground set.
        .environment(\.messageBubblePolarity, bubblePolarity)
        // Metadata is pinned to the bubble's bottom-trailing corner no matter how the text
        // wraps. The inline spacer (flowing text) or hidden row (structured Markdown, empty
        // body) above reserves the space this overlay occupies, so it never covers content.
        .overlay(alignment: .bottomTrailing) {
            if showsBubbleMetadata {
                metadata
                    .padding(.trailing, textHorizontalInset)
                    .padding(.bottom, textBottomInset)
            }
        }
        .padding(.horizontal, bubbleHorizontalInset)
        .padding(.vertical, bubbleVerticalInset)
        .background { BubbleBackground(polarity: bubblePolarity) }
        .modifier(HiddenMessageMetadata(isHidden: !showsClusterFooter, label: hiddenMetadataLabel))
        // Attach controls before the positioning frame so short messages use the visible
        // bubble edge instead of the frame's maximum width.
        .overlay(alignment: message.isOutgoing ? .leading : .trailing) {
            inlineActions()
        }
        .frame(maxWidth: 540, alignment: message.isOutgoing ? .trailing : .leading)
    }
}

/// Keeps a run's hidden timestamp reachable: VoiceOver still reads it, and hovering the bubble
/// shows it as a tooltip — the pointer's answer to a footer only the run's last row draws.
private struct HiddenMessageMetadata: ViewModifier {
    let isHidden: Bool
    let label: String

    // No `if` around `content`: a run gaining a row flips the row above it, and a branch would
    // rebuild that bubble's whole subtree instead of updating it.
    func body(content: Content) -> some View {
        content
            .help(isHidden ? label : "")
            .overlay(alignment: .bottomTrailing) {
                if isHidden {
                    Color.clear
                        .frame(width: 1, height: 1)
                        .accessibilityRepresentation { Text(label) }
                        .allowsHitTesting(false)
                }
            }
    }
}

/// The chat bubble's fill, in `MessageBubbleShape` — symmetric, and a capsule once the message is
/// short enough that half its height is the smaller radius.
///
/// The sent fill is the opaque inverted `fillPrimary`. The received fill is the native
/// `secondarySystemFill`, which always composites over the transcript's own opaque surface, so it
/// reads the same on every row. Neither carries a stroke. See `MessageBubblePolarity`.
private struct BubbleBackground: View {
    let polarity: MessageBubblePolarity

    var body: some View {
        MessageBubbleShape()
            .fill(polarity.fill)
    }
}

private extension View {
    /// Enable text selection only when `enabled`. `.textSelection(.enabled)` and `.disabled`
    /// are distinct types, so a ternary won't type-check. The inactive case states `.disabled`
    /// rather than leaving the bubble to inherit: the app enables selection globally
    /// (ContentView), so a bubble that applied nothing would pick up a selection NSView from
    /// the environment — exactly what whitenoise-mac#205 forbids across the transcript.
    @ViewBuilder
    func textSelectable(_ enabled: Bool) -> some View {
        if enabled {
            textSelection(.enabled)
        } else {
            textSelection(.disabled)
        }
    }
}

#if DEBUG
    #Preview("Bubble compact metadata") {
        let sample = MessageItem.samples["chat-design"]![1]
        VStack(alignment: .trailing, spacing: 8) {
            MessageBubbleCompactMetadata(
                message: sample,
                bubblePolarity: MessageBubblePolarity(isOutgoing: true),
                showsClusterFooter: true,
                footerIndicator: .delivered,
                deliveryMarkerHelp: "",
                showsFailureNotice: false,
                retentionCountdown: nil,
                showsFooterTime: true,
                showsEditedLabel: true,
                timestampReferenceDate: sample.sentAt,
                timestampLocale: Locale(identifier: "en_US"),
                onBubble: true
            ) {}
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background { BubbleBackground(polarity: MessageBubblePolarity(isOutgoing: true)) }
        }
        .padding()
        .background(WNColor.backgroundPrimary)
    }
#endif
