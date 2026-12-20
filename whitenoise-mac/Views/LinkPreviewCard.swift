//
//  LinkPreviewCard.swift
//  whitenoise-mac
//
//  The title-and-image card above a message's text for the first link in it, shown only while
//  "Show Link Previews" is on. Ported from whitenoise-ios's `LinkPreviewCard`.
//

import SwiftUI

/// Loads the preview for `url` once its row is on screen, and draws nothing until there is one —
/// a page with no title or image, or one that fails to load, leaves the message as plain text.
struct LinkPreviewCard: View {
    /// The widest the card is ever drawn: a 540pt bubble less its 12pt side padding. The card
    /// fills whatever width the bubble has, so the image is decoded for the widest case.
    static let maximumWidth: CGFloat = 516

    let url: URL
    let accountId: String
    let loader: LinkPreviewLoader

    @Environment(\.openURL) private var openURL
    @State private var metadata: LinkPreviewMetadata?
    @State private var image: NSImage?
    @State private var imageFailed = false
    @State private var isVisible = false

    init(url: URL, accountId: String = "", loader: LinkPreviewLoader) {
        self.url = url
        self.accountId = accountId
        self.loader = loader
        _metadata = State(initialValue: loader.cachedMetadata(for: url, accountId: accountId) ?? nil)
        _image = State(initialValue: loader.cachedImage(forPageURL: url, accountId: accountId))
    }

    var body: some View {
        let resolvedMetadata = metadata ?? (loader.cachedMetadata(for: url, accountId: accountId) ?? nil)
        let resolvedImage = image ?? loader.cachedImage(forPageURL: url, accountId: accountId)
        Group {
            if let resolvedMetadata {
                // Through the environment's `openURL`, so the preview opens exactly the way the
                // link in the text does — after the app-side external-link gate.
                Button {
                    openURL(url)
                } label: {
                    LinkPreviewCardContent(
                        title: resolvedMetadata.title,
                        host: LinkPreviewCardContent.host(for: url),
                        image: resolvedImage,
                        showsImageSlot: resolvedMetadata.hasImage && !imageFailed
                    )
                }
                .buttonStyle(.plain)
                .pointerStyle(.link)
                .help(url.absoluteString)
            } else {
                Color.clear.frame(width: 0, height: 0)
            }
        }
        .onTranscriptVisibilityChange { isVisible = $0 }
        .task(id: LinkPreviewTaskID(url: url, accountId: accountId, isVisible: isVisible)) {
            guard isVisible else { return }
            await load()
        }
    }

    private func load() async {
        var currentMetadata = metadata ?? (loader.cachedMetadata(for: url, accountId: accountId) ?? nil)
        if currentMetadata == nil {
            guard let loaded = await loader.metadata(for: url, accountId: accountId), !Task.isCancelled else {
                return
            }
            currentMetadata = loaded
            metadata = loaded
            // A disk cache hit populates the in-memory image cache before returning metadata, so
            // grab it in the same turn to render title and image together with no blank slot.
            if let warmImage = loader.cachedImage(forPageURL: url, accountId: accountId) {
                image = warmImage
                return
            }
        } else if metadata == nil {
            metadata = currentMetadata
        }

        guard let currentMetadata, currentMetadata.hasImage, !imageFailed else { return }
        if let warmImage = image ?? loader.cachedImage(forPageURL: url, accountId: accountId) {
            if image == nil { image = warmImage }
            return
        }
        if let loaded = await loader.image(forPageURL: url, metadata: currentMetadata, accountId: accountId) {
            guard !Task.isCancelled else { return }
            image = loaded
        } else if !Task.isCancelled {
            imageFailed = true
        }
    }
}

private struct LinkPreviewTaskID: Equatable {
    let url: URL
    let accountId: String
    let isVisible: Bool
}

/// The card itself, with everything it shows passed in.
struct LinkPreviewCardContent: View {
    static let imageAspectRatio: CGFloat = 1.91

    @Environment(\.messageBubblePolarity) private var bubblePolarity

    let title: String?
    let host: String?
    let image: NSImage?
    /// Reserved as soon as the page names an image, so the card does not grow when it arrives.
    let showsImageSlot: Bool

    static func host(for url: URL) -> String? {
        guard let host = url.host(percentEncoded: false) else { return nil }
        let display = host.lowercased().hasPrefix("www.") ? String(host.dropFirst(4)) : host
        return PeerDisplayText.sanitize(display).map { String($0.prefix(64)) }
    }

    private var palette: MessageEmbeddedCardPalette { MessageEmbeddedCardPalette(polarity: bubblePolarity) }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if showsImageSlot {
                palette.imageSlotFill
                    .aspectRatio(Self.imageAspectRatio, contentMode: .fit)
                    .overlay {
                        if let image {
                            Image(nsImage: image)
                                .resizable()
                                .scaledToFill()
                        }
                    }
                    .clipped()
                    .accessibilityHidden(true)
            }
            VStack(alignment: .leading, spacing: 2) {
                if let title {
                    Text(verbatim: title)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(palette.primaryContent)
                        .lineLimit(2)
                        .multilineTextAlignment(.leading)
                }
                if let host {
                    Text(verbatim: host)
                        .font(.caption)
                        .foregroundStyle(palette.secondaryContent)
                        .lineLimit(1)
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(maxWidth: .infinity)
        .background(palette.surfaceFill)
        .clipShape(.rect(cornerRadius: 8, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .strokeBorder(palette.hairlineStroke, lineWidth: 1)
        }
        .contentShape(.rect(cornerRadius: 8, style: .continuous))
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isLink)
    }
}

#Preview("Link preview card – Polarities") {
    VStack(spacing: 16) {
        LinkPreviewCardContent(
            title: "An example article title that runs long enough to wrap onto a second line",
            host: "example.com",
            image: nil,
            showsImageSlot: true
        )
        .padding(10)
        .background(MessageBubblePolarity.received.fill, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .environment(\.messageBubblePolarity, .received)

        LinkPreviewCardContent(
            title: "A page without an image",
            host: "news.example.com",
            image: nil,
            showsImageSlot: false
        )
        .padding(10)
        .background(MessageBubblePolarity.sent.fill, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .environment(\.messageBubblePolarity, .sent)
    }
    .frame(width: LinkPreviewCard.maximumWidth)
    .padding()
}
