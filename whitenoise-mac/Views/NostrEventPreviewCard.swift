//
//  NostrEventPreviewCard.swift
//  whitenoise-mac
//
//  The card under a message for the first public Nostr event it links: a text note drawn in
//  place, an article as a title card, anything else as a pointer. The app has no view of its own
//  for a public event, so a click opens it on njump.me. Shown only while "Show Link Previews" is
//  on, because loading one asks relays the sender chose.
//

import SwiftUI

/// Loads `reference` once its row is on screen, and draws nothing until there is an event —
/// one that is missing, deleted, or fails to load leaves the message as plain text.
struct NostrEventPreviewCard: View {
    let reference: String
    let store: NostrEventPreviewStore
    let accountIdHex: String
    var linkPreviewLoader: LinkPreviewLoader = .shared

    @Environment(\.openURL) private var openURL
    /// The cover loaded for one image URL. An article is replaceable, so a refresh can name a new
    /// one; state for another URL is never drawn.
    @State private var cover: Cover?
    @State private var isVisible = false

    var body: some View {
        Group {
            if let preview = store.preview(for: reference),
                let viewerURL = MarkdownLinkPolicy.eventViewerURL(for: reference)
            {
                let imageURL = articleImageURL(of: preview)
                let resolvedImage =
                    cover(for: preview)?.image
                    ?? imageURL.flatMap { linkPreviewLoader.cachedStandaloneImage(for: $0, accountIdHex: accountIdHex) }
                // Through the environment's `openURL`, so the card opens exactly the way a web
                // link in the text does — after the app-side external-link gate.
                Button {
                    openURL(viewerURL)
                } label: {
                    NostrEventPreviewCardContent(
                        preview: preview,
                        author: visibleAuthor(of: preview),
                        image: resolvedImage,
                        showsImageSlot: cover(for: preview)?.failed != true
                    )
                }
                .buttonStyle(.plain)
                .pointerStyle(.link)
                .help(viewerURL.absoluteString)
                .task(id: CoverTaskID(url: imageURL, accountIdHex: accountIdHex, isVisible: isVisible)) {
                    guard isVisible else { return }
                    await loadImage(imageURL)
                }
            } else {
                Color.clear.frame(width: 0, height: 0)
            }
        }
        .onTranscriptVisibilityChange { isVisible = $0 }
        .task(id: NostrEventPreviewTaskID(reference: reference, isVisible: isVisible)) {
            guard isVisible else { return }
            store.load(reference)
        }
    }

    /// The author, with no picture while the row is off screen: an event that resolves after the
    /// reader scrolled past must not make the transcript fetch from the avatar's host.
    private func visibleAuthor(of preview: NostrEventPreview) -> NostrEventPreviewStore.Author? {
        guard let author = store.author(preview.authorIdHex) else { return nil }
        return isVisible ? author : NostrEventPreviewStore.Author(name: author.name, pictureURL: nil)
    }

    private func articleImageURL(of preview: NostrEventPreview) -> URL? {
        guard case .article(_, _, let imageURL) = preview.body else { return nil }
        return imageURL
    }

    private func cover(for preview: NostrEventPreview) -> Cover? {
        guard let cover, cover.url == articleImageURL(of: preview) else { return nil }
        return cover
    }

    private func loadImage(_ url: URL?) async {
        guard let url, cover?.url != url else { return }
        if let warmImage = linkPreviewLoader.cachedStandaloneImage(for: url, accountIdHex: accountIdHex) {
            cover = Cover(url: url, image: warmImage, failed: false)
            return
        }
        if let loaded = await linkPreviewLoader.standaloneImage(for: url, accountIdHex: accountIdHex) {
            // A cached image comes back even to a cancelled task; one whose URL was replaced must not
            // overwrite the current cover.
            guard !Task.isCancelled else { return }
            cover = Cover(url: url, image: loaded, failed: false)
        } else if !Task.isCancelled {
            cover = Cover(url: url, image: nil, failed: true)
        }
    }

    private struct Cover {
        let url: URL
        let image: NSImage?
        let failed: Bool
    }
}

private struct CoverTaskID: Equatable {
    let url: URL?
    let accountIdHex: String
    let isVisible: Bool
}

private struct NostrEventPreviewTaskID: Equatable {
    let reference: String
    let isVisible: Bool
}

/// The card itself, with everything it shows passed in. The same frame as a web link preview.
struct NostrEventPreviewCardContent: View {
    static let viewerHost = "njump.me"
    static let avatarSize: CGFloat = 18

    @Environment(\.messageBubblePolarity) private var bubblePolarity

    let preview: NostrEventPreview
    let author: NostrEventPreviewStore.Author?
    let image: NSImage?
    /// Reserved as soon as an article names an image, so the card does not grow when it arrives.
    let showsImageSlot: Bool

    private var palette: MessageEmbeddedCardPalette { MessageEmbeddedCardPalette(polarity: bubblePolarity) }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if case .article(_, _, let imageURL) = preview.body, imageURL != nil, showsImageSlot {
                palette.imageSlotFill
                    .aspectRatio(LinkPreviewCardContent.imageAspectRatio, contentMode: .fit)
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
            VStack(alignment: .leading, spacing: 4) {
                switch preview.body {
                case .note(let text):
                    NostrEventAuthorLine(
                        preview: preview,
                        author: author,
                        primaryContent: palette.primaryContent,
                        secondaryContent: palette.secondaryContent
                    )
                    if !text.isEmpty {
                        Text(verbatim: text)
                            .font(.subheadline)
                            .foregroundStyle(palette.primaryContent)
                            .lineLimit(8)
                            .multilineTextAlignment(.leading)
                    }
                case .article(let title, let summary, _):
                    if let title {
                        Text(verbatim: title)
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(palette.primaryContent)
                            .lineLimit(2)
                            .multilineTextAlignment(.leading)
                    }
                    if let summary {
                        Text(verbatim: summary)
                            .font(.subheadline)
                            .foregroundStyle(palette.secondaryContent)
                            .lineLimit(3)
                            .multilineTextAlignment(.leading)
                    }
                    NostrEventAuthorLine(
                        preview: preview,
                        author: author,
                        primaryContent: palette.primaryContent,
                        secondaryContent: palette.secondaryContent
                    )
                case .other:
                    Text(L10n.string("Nostr event"))
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(palette.primaryContent)
                    NostrEventAuthorLine(
                        preview: preview,
                        author: author,
                        primaryContent: palette.primaryContent,
                        secondaryContent: palette.secondaryContent
                    )
                }
                Label {
                    Text(verbatim: Self.viewerHost)
                } icon: {
                    Image(systemName: "arrow.up.right")
                }
                .labelStyle(.titleAndIcon)
                .font(.caption)
                .foregroundStyle(palette.secondaryContent)
                .lineLimit(1)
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

/// Avatar, name and date of the event's author. Until the profile is read the name is blank and
/// the avatar shows the key's colors, so the line does not jump when it arrives.
private struct NostrEventAuthorLine: View {
    let preview: NostrEventPreview
    let author: NostrEventPreviewStore.Author?
    let primaryContent: Color
    let secondaryContent: Color

    var body: some View {
        HStack(spacing: 6) {
            ProfileImageAvatarView(
                seed: preview.authorIdHex,
                initials: author?.name ?? "",
                sanitizedPictureURL: author?.pictureURL,
                profileID: preview.authorIdHex,
                size: NostrEventPreviewCardContent.avatarSize,
                isSelected: false
            )
            .accessibilityHidden(true)
            if let name = author?.name {
                Text(verbatim: name)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(primaryContent)
                    .lineLimit(1)
            }
            Text(preview.createdAt, format: .dateTime.year().month(.abbreviated).day())
                .font(.caption)
                .foregroundStyle(secondaryContent)
                .lineLimit(1)
        }
    }
}

#Preview("Nostr event preview cards") {
    let author = NostrEventPreviewStore.Author(name: "Alice", pictureURL: nil)
    let authorIdHex = String(repeating: "ab", count: 32)
    let date = Date(timeIntervalSince1970: 1_760_000_000)
    ScrollView {
        VStack(spacing: 16) {
            NostrEventPreviewCardContent(
                preview: NostrEventPreview(
                    authorIdHex: authorIdHex,
                    createdAt: date,
                    body: .note(
                        text: "Just shipped encrypted group chats over Nostr. Feedback welcome!\n\nnpub1abcde...wxyz"
                    )
                ),
                author: author,
                image: nil,
                showsImageSlot: true
            )
            NostrEventPreviewCardContent(
                preview: NostrEventPreview(
                    authorIdHex: authorIdHex,
                    createdAt: date,
                    body: .article(
                        title: "How Marmot brings MLS to Nostr",
                        summary:
                            "A walk through key packages, welcomes and commits, and what they mean for your groups.",
                        imageURL: URL(string: "https://example.com/cover.png")
                    )
                ),
                author: author,
                image: nil,
                showsImageSlot: true
            )
            NostrEventPreviewCardContent(
                preview: NostrEventPreview(authorIdHex: authorIdHex, createdAt: date, body: .other),
                author: nil,
                image: nil,
                showsImageSlot: true
            )
        }
        .frame(width: LinkPreviewCard.maximumWidth)
        .padding()
    }
}
