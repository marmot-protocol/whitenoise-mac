import MarmotKit
import SwiftUI

/// Oversample factor applied to media thumbnails over their display-point size.
/// Because tiles use `scaledToFill` (which crops to the center square), a source
/// whose aspect ratio is `r:1` needs `r×` the display pixels on its shorter side
/// to stay crisp. 1.5 keeps the common 4:3/3:2 photo ratios sharp while decoding
/// ~44% fewer pixels than the previous 2× factor, which also lets ~2× more tiles
/// fit in the cost-bounded decoded-image cache.
private let mediaThumbnailOversample: CGFloat = 1.5

struct MessageImageGalleryPresentation: Identifiable, Equatable {
    let id: String
    let message: MessageItem
    let imageAttachments: [MessageMediaAttachment]
    let initialIndex: Int

    init?(message: MessageItem, initialAttachment: MessageMediaAttachment) {
        let imageAttachments = message.contentMediaAttachments.filter { $0.kind == .image }
        guard !imageAttachments.isEmpty else { return nil }
        self.id = "\(message.id)-image-gallery"
        self.message = message
        self.imageAttachments = imageAttachments
        self.initialIndex = imageAttachments.firstIndex(of: initialAttachment) ?? 0
    }
}

enum MessageVisualMediaTileTapAction: Equatable {
    case retryDownload
    case openImageGallery
    case none
}

enum MessageVisualMediaTileInteraction {
    static func tapAction(
        downloadState: MediaDownloadState,
        attachmentKind: MessageMediaKind
    ) -> MessageVisualMediaTileTapAction {
        if case .failed = downloadState { return .retryDownload }
        return attachmentKind == .image ? .openImageGallery : .none
    }

    static func accessibilityLabel(for action: MessageVisualMediaTileTapAction) -> String? {
        switch action {
        case .retryDownload:
            return L10n.string("Retry download")
        case .openImageGallery:
            return L10n.string("Open image")
        case .none:
            return nil
        }
    }
}

struct MessageVisualMediaGrid: View {
    @Environment(WorkspaceState.self) private var workspace
    let message: MessageItem
    let attachments: [MessageMediaAttachment]
    let isOutgoing: Bool
    let onOpenImageGallery: (MessageImageGalleryPresentation) -> Void
    /// A standalone grid's own rounding; a bubble wrapping the grid passes its concentric radius.
    var cornerRadius: CGFloat = 10

    /// The grid's fixed width; a reply bubble that embeds the grid takes it as its content width.
    static let width: CGFloat = 360

    private let maxWidth = Self.width
    private let spacing: CGFloat = 3

    private var visibleAttachments: [MessageMediaAttachment] {
        Array(attachments.prefix(MessageMediaGridPresentation.visibleCount(totalCount: attachments.count)))
    }

    private var hiddenCount: Int {
        MessageMediaGridPresentation.hiddenCount(totalCount: attachments.count)
    }

    private var gridHeight: CGFloat {
        MessageMediaGridPresentation.gridHeight(totalCount: attachments.count, maxWidth: maxWidth, spacing: spacing)
    }

    private var rows: [MediaGridRow] {
        let visible = visibleAttachments
        return MessageMediaGridPresentation.rowRanges(totalCount: attachments.count)
            .enumerated()
            .compactMap { index, range in
                guard !range.isEmpty, range.upperBound <= visible.count else { return nil }
                return MediaGridRow(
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

    var body: some View {
        VStack(alignment: .leading, spacing: spacing) {
            ForEach(rows) { row in
                HStack(spacing: spacing) {
                    ForEach(row.attachments) { attachment in
                        tile(for: attachment, side: row.side)
                    }
                }
            }
        }
        .frame(width: maxWidth, height: gridHeight, alignment: .topLeading)
        .clipShape(.rect(cornerRadius: cornerRadius, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                .strokeBorder(WNColor.borderTertiary, lineWidth: 1)
        }
    }

    private func tile(for attachment: MessageMediaAttachment, side: CGFloat) -> some View {
        let isLastVisible = attachment.id == visibleAttachments.last?.id
        return MessageVisualMediaTile(
            downloadState: workspace.mediaDownloadStateStore(for: message, attachment: attachment),
            message: message,
            attachment: attachment,
            isOutgoing: isOutgoing,
            sideLength: side,
            hiddenCount: isLastVisible ? hiddenCount : 0,
            onOpenImageGallery: onOpenImageGallery
        )
    }
}

private struct MediaGridRow: Identifiable {
    let id: Int
    let side: CGFloat
    let attachments: [MessageMediaAttachment]
}

struct MessageVisualMediaTile: View {
    @Environment(WorkspaceState.self) private var workspace
    @Environment(\.displayScale) private var displayScale
    let downloadState: MediaDownloadStateStore
    let message: MessageItem
    let attachment: MessageMediaAttachment
    let isOutgoing: Bool
    let sideLength: CGFloat
    let hiddenCount: Int
    let onOpenImageGallery: (MessageImageGalleryPresentation) -> Void

    /// Only a GIF reads this: an off-screen tile stops animating.
    @State private var isVisible = false

    var body: some View {
        let tapAction = MessageVisualMediaTileInteraction.tapAction(
            downloadState: downloadState.state,
            attachmentKind: attachment.kind
        )
        Group {
            if tapAction == .none {
                tileBody
            } else {
                Button(action: performPrimaryAction) {
                    tileBody
                }
                .buttonStyle(.plain)
                .accessibilityLabel(
                    MessageVisualMediaTileInteraction.accessibilityLabel(for: tapAction) ?? ""
                )
            }
        }
        .accessibilityIdentifier("message.media.visualTile.\(attachment.id)")
        .onTranscriptVisibilityChange(threshold: 0.01) { isVisible = $0 }
    }

    private var tileBody: some View {
        ZStack {
            MessageVisualMediaTileContent(
                downloadState: downloadState.state,
                attachment: attachment,
                isOutgoing: isOutgoing,
                sideLength: sideLength,
                displayScale: displayScale,
                isVisible: isVisible
            )

            if hiddenCount > 0 {
                // Chrome over media: `overlayTertiary` is the palette's scrim, and content on it
                // takes `fillContentQuaternary` — white in both appearances, because the scrim is
                // dark in both.
                WNColor.overlayTertiary
                Text(verbatim: "+\(hiddenCount)")
                    .font(.title3.weight(.bold))
                    .foregroundStyle(WNColor.fillContentQuaternary)
            }
        }
        .frame(width: sideLength, height: sideLength)
        .contentShape(Rectangle())
        .clipped()
        .autoDownloadMediaAttachment(
            downloadState,
            attachment: attachment,
            message: message
        )
    }

    private func performPrimaryAction() {
        switch MessageVisualMediaTileInteraction.tapAction(
            downloadState: downloadState.state,
            attachmentKind: attachment.kind
        ) {
        case .retryDownload:
            Task { await workspace.loadMediaAttachment(attachment, for: message) }
        case .openImageGallery:
            if let gallery = MessageImageGalleryPresentation(
                message: message,
                initialAttachment: attachment
            ) {
                onOpenImageGallery(gallery)
            }
        case .none:
            break
        }
    }
}

private struct MessageVisualMediaTileContent: View {
    let downloadState: MediaDownloadState
    let attachment: MessageMediaAttachment
    let isOutgoing: Bool
    let sideLength: CGFloat
    let displayScale: CGFloat
    let isVisible: Bool

    var body: some View {
        switch downloadState {
        case .idle, .loading:
            MessageVisualMediaPlaceholder(
                systemImage: attachment.kind == .video ? "play.rectangle" : "photo",
                isLoading: true
            )
        case .failed:
            MessageVisualMediaPlaceholder(systemImage: "arrow.clockwise", isLoading: false)
        case .loaded(let download):
            switch attachment.kind {
            case .image:
                DownsampledDataImage(
                    payload: download.payload,
                    maxPixelSize: sideLength * max(1, displayScale) * mediaThumbnailOversample
                ) { image in
                    AttachmentGIFPlayback(
                        contentID: download.payload.id,
                        data: AttachmentGIF.isGIF(mediaType: attachment.mediaType) ? download.payload.data : nil,
                        isActive: isVisible
                    ) { frame in
                        (frame ?? image)
                            .resizable()
                            .scaledToFill()
                            .frame(width: sideLength, height: sideLength)
                            .clipped()
                            .accessibilityLabel(attachment.fileName)
                    }
                } placeholder: {
                    MessageVisualMediaPlaceholder(systemImage: "photo", isLoading: false)
                }
            case .video:
                MessageVideoAttachmentPlayer(
                    download: download,
                    attachment: attachment,
                    isOutgoing: isOutgoing,
                    sideLength: sideLength
                )
            case .audio, .file:
                MessageVisualMediaPlaceholder(systemImage: attachment.kind.systemImageName, isLoading: false)
            }
        }
    }
}

private struct MessageVisualMediaPlaceholder: View {
    let systemImage: String
    let isLoading: Bool

    var body: some View {
        ZStack {
            WNColor.backgroundTertiary
            if isLoading {
                ProgressView()
                    .controlSize(.small)
            } else {
                Image(systemName: systemImage)
                    .font(.title2.weight(.semibold))
                    .foregroundStyle(WNColor.messageReceivedSecondaryContent)
            }
        }
    }
}

struct MessageMediaAttachmentView: View {
    @Environment(WorkspaceState.self) private var workspace
    @Environment(\.displayScale) private var displayScale
    let downloadState: MediaDownloadStateStore
    let message: MessageItem
    let attachment: MessageMediaAttachment
    let isOutgoing: Bool

    var body: some View {
        if let rejectionMessage = attachment.rejectionMessage {
            MessageAttachmentStatusRow(
                systemImage: "exclamationmark.triangle",
                title: L10n.string("Attachment"),
                detail: rejectionMessage,
                isOutgoing: isOutgoing,
                isLoading: false
            )
            .accessibilityIdentifier("message.media.attachment.\(attachment.id)")
        } else {
            Group {
                switch downloadState.state {
                case .idle, .loading:
                    // Audio keeps the player's shell while it downloads so the row does not reflow
                    // when the payload lands; every other kind still names the file it is fetching.
                    if attachment.kind == .audio {
                        MessageAudioAttachmentPlaceholder(
                            isOutgoing: isOutgoing,
                            accessibilityLabel: attachment.previewLabel
                        )
                    } else {
                        MessageAttachmentStatusRow(
                            systemImage: "arrow.down.circle",
                            title: attachment.fileName,
                            detail: AttachmentContentType.kindLabel(
                                mediaType: attachment.mediaType,
                                fileName: attachment.fileName
                            ),
                            isOutgoing: isOutgoing,
                            isLoading: true
                        )
                    }
                case .loaded(let download):
                    loadedContent(download)
                case .failed:
                    if attachment.kind == .audio {
                        MessageAudioAttachmentPlaceholder(
                            isOutgoing: isOutgoing,
                            accessibilityLabel: L10n.string("Attachment unavailable")
                        ) {
                            Task { await workspace.loadMediaAttachment(attachment, for: message) }
                        }
                    } else {
                        MessageAttachmentStatusRow(
                            systemImage: "exclamationmark.triangle",
                            title: attachment.fileName,
                            detail: L10n.string("Attachment unavailable"),
                            isOutgoing: isOutgoing,
                            isLoading: false
                        ) {
                            Task { await workspace.loadMediaAttachment(attachment, for: message) }
                        }
                    }
                }
            }
            .autoDownloadMediaAttachment(
                downloadState,
                attachment: attachment,
                message: message
            )
            .accessibilityIdentifier("message.media.attachment.\(attachment.id)")
        }
    }

    @ViewBuilder
    private func loadedContent(_ download: MessageMediaDownload) -> some View {
        switch attachment.kind {
        case .image:
            DownsampledDataImage(
                payload: download.payload,
                maxPixelSize: 260 * max(1, displayScale) * mediaThumbnailOversample
            ) { image in
                image
                    .resizable()
                    .scaledToFill()
                    .frame(width: 260, height: 260)
                    .clipped()
                    .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                    .accessibilityLabel(attachment.fileName)
            } placeholder: {
                MessageAttachmentStatusRow(
                    systemImage: "photo",
                    title: download.fileName.nilIfBlank ?? attachment.fileName,
                    detail: mediaDetail(download),
                    isOutgoing: isOutgoing
                )
            }
        case .audio:
            MessageAudioAttachmentPlayer(
                download: download,
                isOutgoing: isOutgoing
            )
        case .video:
            MessageVideoAttachmentPlayer(
                download: download,
                attachment: attachment,
                isOutgoing: isOutgoing,
                sideLength: 260
            )
        case .file:
            MessageDocumentAttachmentRow(
                download: download,
                attachment: attachment,
                isOutgoing: isOutgoing,
                openHandoff: documentHandoff
            )
        }
    }

    /// MDK's leased copy of this document's original slot, so another app opens a file with the
    /// attachment's real name rather than the host's own scratch export. Nil when MDK holds no slot
    /// for it — an own send still going out, or a record MDK did not resolve — and the row then
    /// opens the bytes it already has.
    private func documentHandoff(control: MediaFileTransferControlFfi) async throws -> AttachmentHandoffLease? {
        guard let target = attachment.localTarget(in: message),
            let runtime = workspace.client,
            let accountRef = workspace.activeAccount?.accountRef
        else { return nil }
        let workspace = workspace
        // Released through whichever runtime is open by then, not the one captured here.
        let releaser = LiveRuntimeHandoffReleaser { @MainActor [weak workspace] in
            workspace?.client.map { RuntimeHandoffReleaser(runtime: $0) }
        }
        return try await AttachmentHandoffOpening.openLease(
            runtime: runtime,
            accountRef: accountRef,
            groupIdHex: message.groupIdHex,
            target: target,
            control: control,
            releaser: releaser,
            hostHasBytes: true
        )
    }

    private func mediaDetail(_ download: MessageMediaDownload) -> String {
        download.detailText(fallbackMediaType: attachment.mediaType, fallbackFileName: attachment.fileName)
    }
}

#if DEBUG
    #Preview("Visual media placeholder") {
        HStack(spacing: 12) {
            MessageVisualMediaPlaceholder(systemImage: "photo", isLoading: true)
                .frame(width: 120, height: 120)
            MessageVisualMediaPlaceholder(systemImage: "arrow.clockwise", isLoading: false)
                .frame(width: 120, height: 120)
        }
        .padding()
        .background(WNColor.backgroundPrimary)
    }
#endif
