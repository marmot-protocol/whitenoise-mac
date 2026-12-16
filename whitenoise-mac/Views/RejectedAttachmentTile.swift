import SwiftUI

/// The files the composer refused, pinned to the conversation they were picked for.
///
/// `ConversationView` is not rebuilt per chat, so the set carries the chat it belongs to and
/// only shows while that chat is on screen. Refusals accumulate across staging batches (see
/// `merging(_:forChat:into:)`), so a later pick never takes away the explanation of an earlier
/// one; only dismissing a tile or sending the message clears them.
struct ComposerAttachmentRejections: Equatable {
    /// One refused file. The id keeps a tile's popover with its own file when a neighbor is
    /// dismissed, which an index would not.
    struct Item: Identifiable, Equatable {
        let id: UUID
        let rejection: AttachmentRejection
    }

    let chatId: String
    private(set) var items: [Item]

    /// One batch's refusals. A file refused twice for the same reason in one batch gets one tile,
    /// as it would across two batches.
    init(chatId: String, rejections: [AttachmentRejection]) {
        self.chatId = chatId
        self.items = []
        append(rejections)
    }

    /// The files refused for something wrong with the file itself, each drawn as a failed tile.
    var failedItems: [Item] { items.filter { !$0.rejection.isOverAttachmentLimit } }

    /// The files left out only because the message was already full. They are not failures, so
    /// the strip reports them in one note under the tiles rather than one red tile apiece.
    var overLimitItems: [Item] { items.filter(\.rejection.isOverAttachmentLimit) }

    mutating func remove(_ id: Item.ID) {
        items.removeAll { $0.id == id }
    }

    /// Dismisses the attachment-limit note: forgets every file it stood for.
    mutating func removeOverLimitItems() {
        items.removeAll(where: \.rejection.isOverAttachmentLimit)
    }

    /// Adds the refusals not already shown, after the ones that are.
    private mutating func append(_ rejections: [AttachmentRejection]) {
        for rejection in rejections where !items.contains(where: { $0.rejection.isSameRefusal(as: rejection) }) {
            items.append(Item(id: UUID(), rejection: rejection))
        }
    }

    /// What the composer shows once a staging batch for `chatId` has refused `result.rejections`
    /// and staged `result.stagedIdentities`.
    ///
    /// A batch adds to the refusals already shown for the same chat, after them, and does not clear
    /// them for being otherwise successful: a pick of other files leaves the earlier failed tiles
    /// in place until the user dismisses them or sends. What a batch does clear is the tile of a
    /// file it has now staged: refused at the cap or for the send's size bound, then picked again
    /// once room was made, that file is no longer refused, and a tile or note naming it beside its
    /// staged tile would contradict it. The same file (by URL) refused again for the same reason keeps its
    /// existing tile (and its id, so an open popover stays put) instead of drawing a duplicate; two
    /// files that only share a name are two tiles, and pasted image bytes, which have no URL, are
    /// never taken for one another. Refusals for another chat are replaced, since the set holds one
    /// chat's; a batch that refused nothing leaves even those alone.
    static func merging(
        _ result: AttachmentStagingResult,
        forChat chatId: String,
        into existing: ComposerAttachmentRejections?
    ) -> ComposerAttachmentRejections? {
        guard var merged = existing, merged.chatId == chatId else {
            guard !result.rejections.isEmpty else { return existing }
            return ComposerAttachmentRejections(chatId: chatId, rejections: result.rejections)
        }
        merged.items.removeAll { item in
            item.rejection.identity.map(result.stagedIdentities.contains) ?? false
        }
        merged.append(result.rejections)
        return merged.items.isEmpty ? nil : merged
    }
}

/// A file the composer refused, drawn in the staging strip as the tile it would have been, tinted
/// red so it reads as a problem at a glance. The reason is one click away (and on hover) behind
/// the small info badge rather than spelled out above the composer, so a refused file costs the
/// strip one tile. The strip's red X on the corner is the only X: it dismisses the tile.
struct RejectedAttachmentTile: View {
    @Environment(\.locale) private var locale
    let rejection: AttachmentRejection
    let tileSize: CGSize

    @State private var isExplanationPresented = false

    var body: some View {
        let reason = rejection.reasonDescription(locale: locale)

        Button {
            isExplanationPresented.toggle()
        } label: {
            VStack(spacing: 5) {
                Image(systemName: rejection.mediaKind.systemImageName)
                    .font(.title3)
                Text(rejection.displayName(locale: locale))
                    .font(.caption2)
                    .lineLimit(2)
                    .truncationMode(.middle)
                    .multilineTextAlignment(.center)
            }
            .foregroundStyle(WNColor.intentionErrorContent)
            .padding(.horizontal, 8)
            .frame(width: tileSize.width, height: tileSize.height)
            .background {
                RoundedRectangle(cornerRadius: ComposerFieldLayout.innerCornerRadius, style: .continuous)
                    .fill(WNColor.intentionErrorBackground)
            }
            .overlay {
                RoundedRectangle(cornerRadius: ComposerFieldLayout.innerCornerRadius, style: .continuous)
                    .strokeBorder(WNColor.borderDestructiveSecondary, lineWidth: 1)
            }
            // The one free corner: the strip's dismiss X takes the top trailing one, and a bottom
            // badge would sit on a two-line file name.
            .overlay(alignment: .topLeading) {
                RejectedAttachmentInfoBadge()
                    .padding(5)
            }
            .clipShape(.rect(cornerRadius: 8, style: .continuous))
            .contentShape(.rect(cornerRadius: 8, style: .continuous))
        }
        .buttonStyle(.plain)
        .help(reason)
        .accessibilityLabel(
            "\(rejection.displayName(locale: locale)), \(L10n.string("This file wasn’t attached", locale: locale))"
        )
        .accessibilityHint(reason)
        .popover(isPresented: $isExplanationPresented, arrowEdge: .top) {
            // A popover does not inherit the injected locale; hand it over explicitly.
            RejectedAttachmentExplanation(rejection: rejection)
                .environment(\.locale, locale)
        }
    }
}

/// The small "i" on a refused tile's corner: the reason is behind it. Deliberately not an X, which
/// the strip already puts on the tile to dismiss it; two would read as two ways to remove it.
private struct RejectedAttachmentInfoBadge: View {
    var body: some View {
        Image(systemName: "info.circle.fill")
            .font(.caption.weight(.semibold))
            .symbolRenderingMode(.palette)
            // Two-layer glyph: a white "i" punched into a red disc.
            .foregroundStyle(WNColor.fillContentQuaternary, WNColor.fillDestructive)
            .accessibilityHidden(true)
    }
}

/// Why a file was refused: what the tile's popover says.
struct RejectedAttachmentExplanation: View {
    @Environment(\.locale) private var locale
    let rejection: AttachmentRejection

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(L10n.string("This file wasn’t attached", locale: locale))
                .font(.headline)
                .foregroundStyle(WNColor.intentionErrorContent)
            Text(rejection.displayName(locale: locale))
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(WNColor.textPrimary)
                .lineLimit(1)
                .truncationMode(.middle)
            Text(rejection.reasonDescription(locale: locale))
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(14)
        .frame(width: 260, alignment: .leading)
        .accessibilityElement(children: .combine)
    }
}

#Preview("Rejected tiles") {
    let tileSize = CGSize(width: 74, height: 74)
    HStack(spacing: 8) {
        RejectedAttachmentTile(
            rejection: AttachmentRejection(
                source: .file(name: "holiday-video.mov"),
                reason: .tooLarge(limitBytes: OutgoingMediaDraftProcessor.maxAttachmentBytes)
            ),
            tileSize: tileSize
        )
        RejectedAttachmentTile(
            rejection: AttachmentRejection(source: .file(name: "installer.exe"), reason: .unsupportedType),
            tileSize: tileSize
        )
        RejectedAttachmentTile(
            rejection: AttachmentRejection(source: .pastedImage, reason: .unreadableImage),
            tileSize: tileSize
        )
    }
    .padding()
}

#Preview("Explanation") {
    RejectedAttachmentExplanation(
        rejection: AttachmentRejection(
            source: .file(name: "holiday-video.mov"),
            reason: .tooLarge(limitBytes: OutgoingMediaDraftProcessor.maxAttachmentBytes)
        )
    )
}
