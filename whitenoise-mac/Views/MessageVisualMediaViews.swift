import AVFoundation
import AppKit
import MarmotKit
import SwiftUI

/// Oversample factor applied to media thumbnails over their display-point size.
/// Because tiles use `scaledToFill` (which crops to the center square), a source
/// whose aspect ratio is `r:1` needs `r×` the display pixels on its shorter side
/// to stay crisp. 1.5 keeps the common 4:3/3:2 photo ratios sharp while decoding
/// ~44% fewer pixels than the previous 2× factor, which also lets ~2× more tiles
/// fit in the cost-bounded decoded-image cache.
let mediaThumbnailOversample: CGFloat = 1.5

struct MessageImageGalleryPresentation: Identifiable, Equatable {
    let id: String
    let message: MessageItem
    /// The clicked video's download, held while the shell looks up its place in the library.
    var transcriptVideo: MessageMediaDownload?
    /// The message's photos, or for a video's Full Screen button that video alone.
    let imageAttachments: [MessageMediaAttachment]
    let initialIndex: Int
    /// Remains playing until the shell has a viewer ready for this exact video.
    private(set) weak var inlineVideoPlayer: AVPlayer?

    init?(message: MessageItem, initialAttachment: MessageMediaAttachment) {
        let imageAttachments = message.contentMediaAttachments.filter { $0.kind == .image }
        guard !imageAttachments.isEmpty else { return nil }
        self.id = "\(message.id)-image-gallery"
        self.message = message
        self.imageAttachments = imageAttachments
        self.initialIndex = imageAttachments.firstIndex(of: initialAttachment) ?? 0
    }

    /// A video's Full Screen button: the viewer opened on that video alone. The shell routes it
    /// like a photo, so the chat's shared media opens positioned on the video.
    init(message: MessageItem, video: MessageMediaAttachment, inlineVideoPlayer: AVPlayer? = nil) {
        self.inlineVideoPlayer = inlineVideoPlayer
        self.id = "\(message.id)-video-\(video.id)"
        self.message = message
        self.imageAttachments = [video]
        self.initialIndex = 0
    }
}

enum MessageVisualMediaTileTapAction: Equatable {
    /// Media that does not load on its own (a pending invitation, a blocked sender) loads on click.
    case startDownload
    case retryDownload
    case openImageGallery
    case none
}

enum MessageVisualMediaTileInteraction {
    static func tapAction(
        downloadState: MediaDownloadState,
        attachmentKind: MessageMediaKind,
        hasOverflowImage: Bool = false,
        requiresManualDownload: Bool = false
    ) -> MessageVisualMediaTileTapAction {
        if hasOverflowImage { return .openImageGallery }
        if case .failed = downloadState { return .retryDownload }
        if requiresManualDownload, case .idle = downloadState { return .startDownload }
        return attachmentKind == .image ? .openImageGallery : .none
    }

    static func accessibilityLabel(for action: MessageVisualMediaTileTapAction, isGIF: Bool = false) -> String? {
        switch action {
        case .startDownload:
            return L10n.string("Download")
        case .retryDownload:
            return L10n.string("Retry download")
        case .openImageGallery:
            return isGIF ? L10n.string("Open GIF") : L10n.string("Open image")
        case .none:
            return nil
        }
    }
}

/// A message's photos and videos as one album inside its bubble: the iOS gallery frames at the
/// Mac's width, 2 pt seams, and one 12 pt clip concentric with the bubble (M-197).
struct MessageVisualMediaGrid: View {
    @Environment(WorkspaceState.self) private var workspace
    let message: MessageItem
    let attachments: [MessageMediaAttachment]
    let isOutgoing: Bool
    /// Whether a lone photo spans the album's width (`MessageBubbleMedia.albumFillsShell`).
    var fillsShell = false
    let onOpenImageGallery: (MessageImageGalleryPresentation) -> Void

    /// The widest an album draws; a bubble holding media takes it as its content width.
    static let width: CGFloat = 360

    static func layout(for attachments: [MessageMediaAttachment], fillsShell: Bool = false) -> MessageMediaGridLayout {
        MessageMediaGridPresentation.layout(
            totalCount: attachments.count, width: width, singleItemDim: attachments.first?.reference.dim,
            singleItemFillsWidth: fillsShell)
    }

    var body: some View {
        let layout = Self.layout(for: attachments, fillsShell: fillsShell)
        let visible = Array(attachments.prefix(layout.frames.count))
        // The "+N" tile opens the album at the first hidden photo when it is a video itself, so
        // the count never promises photos its click cannot reach.
        let firstHiddenImage = attachments.dropFirst(visible.count).first { $0.kind == .image }
        ZStack(alignment: .topLeading) {
            ForEach(Array(visible.enumerated()), id: \.element.id) { index, attachment in
                let frame = layout.frames[index]
                MessageVisualMediaTile(
                    downloadState: workspace.mediaDownloadStateStore(for: message, attachment: attachment),
                    message: message,
                    attachment: attachment,
                    isOutgoing: isOutgoing,
                    size: frame.size,
                    hiddenCount: index == visible.count - 1 ? layout.overflowCount : 0,
                    overflowImage: index == visible.count - 1 ? firstHiddenImage : nil,
                    onOpenImageGallery: onOpenImageGallery
                )
                .position(x: frame.midX, y: frame.midY)
            }
        }
        .frame(width: layout.size.width, height: layout.size.height, alignment: .topLeading)
        .clipShape(.rect(cornerRadius: MessageReplyMediaLayout.innerCornerRadius, style: .continuous))
    }
}

/// An animated GIF attachment: its own tile under the album rather than one of its cells, as on
/// iOS (`tile(item, size: CGSize(width: maxWidth, height: 188))` at 256 pt, so 360 × 264 here).
/// It opens in the viewer like any image.
struct MessageGIFAttachmentTile: View {
    @Environment(WorkspaceState.self) private var workspace
    let message: MessageItem
    let attachment: MessageMediaAttachment
    let isOutgoing: Bool
    let onOpenImageGallery: (MessageImageGalleryPresentation) -> Void

    static let size = CGSize(width: MessageVisualMediaGrid.width, height: 264)

    var body: some View {
        MessageVisualMediaTile(
            downloadState: workspace.mediaDownloadStateStore(for: message, attachment: attachment),
            message: message,
            attachment: attachment,
            isOutgoing: isOutgoing,
            size: Self.size,
            hiddenCount: 0,
            onOpenImageGallery: onOpenImageGallery
        )
        .clipShape(.rect(cornerRadius: MessageReplyMediaLayout.innerCornerRadius, style: .continuous))
    }
}

struct MessageVisualMediaTile: View {
    @Environment(WorkspaceState.self) private var workspace
    @Environment(\.displayScale) private var displayScale
    @Environment(\.mediaAutoDownloadPolicy) private var autoDownloadPolicy
    let downloadState: MediaDownloadStateStore
    let message: MessageItem
    let attachment: MessageMediaAttachment
    let isOutgoing: Bool
    let size: CGSize
    let hiddenCount: Int
    /// On the "+N" tile, the first photo it hides: where the album opens when this tile is a video.
    var overflowImage: MessageMediaAttachment? = nil
    let onOpenImageGallery: (MessageImageGalleryPresentation) -> Void

    /// Only a GIF reads this: an off-screen tile stops animating.
    @State private var isVisible = false

    var body: some View {
        let tapAction = self.tapAction
        Group {
            if tapAction == .none {
                tileBody
            } else {
                Button(action: performPrimaryAction) {
                    tileBody
                }
                .buttonStyle(.plain)
                .pointerStyle(.link)
                .accessibilityLabel(
                    MessageVisualMediaTileInteraction.accessibilityLabel(
                        for: tapAction, isGIF: AttachmentGIF.isGIF(mediaType: attachment.mediaType)) ?? ""
                )
                .accessibilityValue(hiddenCount > 0 ? Text(verbatim: "+\(hiddenCount)") : Text(verbatim: ""))
            }
        }
        .overlay(alignment: .bottom) {
            if attachment.kind == .video, overflowImage != nil, case .failed = downloadState.state {
                Button(L10n.string("Retry"), systemImage: "arrow.clockwise") {
                    Task { await workspace.loadMediaAttachment(attachment, for: message) }
                }
                .wnSecondaryButtonStyle()
                .padding(4)
            }
        }
        .accessibilityIdentifier("message.media.visualTile.\(attachment.id)")
        .onTranscriptVisibilityChange(threshold: 0.01) { isVisible = $0 }
    }

    private var tileBody: some View {
        ZStack {
            if overflowImage != nil, case .failed = downloadState.state {
                WNColor.backgroundTertiary
            } else {
                content
            }

            if hiddenCount > 0 && tapAction == .openImageGallery {
                // Chrome over media: `overlayTertiary` is the palette's scrim, and content on it
                // takes `fillContentQuaternary` — white in both appearances, because the scrim is
                // dark in both. iOS's 22 pt medium count, which is the Mac's `.title`.
                WNColor.overlayTertiary
                Text(verbatim: "+\(hiddenCount)")
                    .font(.title.weight(.medium))
                    .foregroundStyle(WNColor.fillContentQuaternary)
            } else if hiddenCount > 0 {
                // Keep the count clear of the tile’s playback or retry control.
                Text(verbatim: "+\(hiddenCount)")
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(WNColor.fillContentQuaternary)
                    .padding(.horizontal, 5)
                    .background(WNColor.overlayTertiary, in: .capsule)
                    .padding(4)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                    .allowsHitTesting(false)
            } else if showsGIFBadge {
                MessageGIFBadge()
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
            }
        }
        .frame(width: size.width, height: size.height)
        .contentShape(Rectangle())
        .clipped()
        .autoDownloadMediaAttachment(
            downloadState,
            attachment: attachment,
            message: message
        )
    }

    /// iOS labels a GIF once it has loaded, never over its placeholder.
    private var showsGIFBadge: Bool {
        guard AttachmentGIF.isGIF(mediaType: attachment.mediaType), case .loaded = downloadState.state else {
            return false
        }
        return true
    }

    private var tapAction: MessageVisualMediaTileTapAction {
        MessageVisualMediaTileInteraction.tapAction(
            downloadState: downloadState.state,
            attachmentKind: attachment.kind, hasOverflowImage: overflowImage != nil,
            requiresManualDownload: autoDownloadPolicy.requiresManualDownload(for: attachment, in: message)
        )
    }

    /// Full Screen on a video. Nil while MDK holds no slot for it (an own send still going out):
    /// the viewer pages through the chat's shared media and would not find it there.
    private var openVideoViewer: ((AVPlayer?) -> Void)? {
        guard attachment.localTarget(in: message) != nil else { return nil }
        let message = message
        let attachment = attachment
        let open = onOpenImageGallery
        return { open(MessageImageGalleryPresentation(message: message, video: attachment, inlineVideoPlayer: $0)) }
    }

    private func performPrimaryAction() {
        switch tapAction {
        case .startDownload, .retryDownload:
            Task { await workspace.loadMediaAttachment(attachment, for: message) }
        case .openImageGallery:
            let initial: MessageMediaAttachment
            if let overflowImage, case .failed = downloadState.state {
                initial = overflowImage
            } else {
                initial = attachment.kind == .image ? attachment : (overflowImage ?? attachment)
            }
            if let gallery = MessageImageGalleryPresentation(message: message, initialAttachment: initial) {
                onOpenImageGallery(gallery)
            }
        case .none:
            break
        }
    }

    @ViewBuilder
    private var content: some View {
        switch downloadState.state {
        case .idle where autoDownloadPolicy.requiresManualDownload(for: attachment, in: message):
            MessageMediaDownloadPromptPlaceholder(isVideo: attachment.kind == .video)
        case .idle, .loading:
            placeholder(systemImage: attachment.kind == .video ? "play.rectangle" : "photo", isLoading: true)
        case .failed:
            MessageMediaDownloadFailedPlaceholder(isVideo: attachment.kind == .video)
        case .loaded(let download):
            switch attachment.kind {
            case .image:
                DownsampledDataImage(
                    payload: download.payload,
                    maxPixelSize: max(size.width, size.height) * max(1, displayScale) * mediaThumbnailOversample
                ) { image in
                    AttachmentGIFPlayback(
                        contentID: download.payload.id,
                        data: AttachmentGIF.isGIF(mediaType: attachment.mediaType) ? download.payload.data : nil,
                        isActive: isVisible
                    ) { frame in
                        (frame ?? image)
                            .resizable()
                            .scaledToFill()
                            .frame(width: size.width, height: size.height)
                            .clipped()
                            .accessibilityLabel(attachment.fileName)
                    }
                } placeholder: {
                    placeholder(systemImage: "photo", isLoading: false)
                }
            case .video:
                if overflowImage != nil {
                    MessageVideoPoster(download: download, attachment: attachment, size: size)
                        .id(download.payload.id)
                } else {
                    MessageVideoAttachmentPlayer(
                        download: download,
                        attachment: attachment,
                        isOutgoing: isOutgoing,
                        size: size,
                        onOpenViewer: openVideoViewer
                    )
                }
            case .audio, .file:
                placeholder(systemImage: attachment.kind.systemImageName, isLoading: false)
            }
        }
    }

    /// A spinner while loading and the media glyph when no preview is available.
    private func placeholder(systemImage: String, isLoading: Bool) -> some View {
        ZStack {
            WNColor.backgroundTertiary
            if isLoading {
                ProgressView()
                    .controlSize(.small)
            } else {
                Image(systemName: systemImage)
                    .font(.title2)
                    .foregroundStyle(WNColor.messageReceivedSecondaryContent)
            }
        }
    }
}

/// A photo or video that would not download: what went wrong, then Retry, on the tile's own
/// placeholder fill and in its fixed frame, so the row keeps its height. The whole tile retries
/// (`MessageVisualMediaTileTapAction.retryDownload`); the small Retry capsule says where to click
/// without being a second target.
struct MessageMediaDownloadFailedPlaceholder: View {
    let isVideo: Bool

    var body: some View {
        ZStack {
            WNColor.backgroundTertiary
            VStack(spacing: 8) {
                Text(isVideo ? L10n.string("Couldn't download video") : L10n.string("Couldn't download photo"))
                    .font(.subheadline)
                    .foregroundStyle(WNColor.messageReceivedSecondaryContent)
                    .multilineTextAlignment(.center)
                Label(L10n.string("Retry"), systemImage: "arrow.clockwise")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(WNColor.textPrimary)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 4)
                    // The page colour on the tile's tertiary fill: `fillTertiary` is transparent at rest.
                    .background(WNColor.backgroundPrimary, in: .capsule)
            }
            .padding(12)
        }
    }
}

/// A photo or video that waits for a click before it downloads: a pending invitation's or a
/// blocked sender's. The whole tile downloads (`MessageVisualMediaTileTapAction.startDownload`);
/// the capsule says where to click, as the failed placeholder's Retry does.
struct MessageMediaDownloadPromptPlaceholder: View {
    let isVideo: Bool

    var body: some View {
        ZStack {
            WNColor.backgroundTertiary
            VStack(spacing: 8) {
                Image(systemName: isVideo ? "play.rectangle" : "photo")
                    .font(.title2)
                    .foregroundStyle(WNColor.messageReceivedSecondaryContent)
                    .accessibilityHidden(true)
                Label(L10n.string("Download"), systemImage: "arrow.down.circle")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(WNColor.textPrimary)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 4)
                    .background(WNColor.backgroundPrimary, in: .capsule)
            }
            .padding(12)
        }
    }
}

#Preview("Media download prompt") {
    MessageMediaDownloadPromptPlaceholder(isVideo: false)
        .frame(width: 360, height: 240)
        .clipShape(.rect(cornerRadius: 10))
        .padding()
}

#Preview("Media download failed") {
    MessageMediaDownloadFailedPlaceholder(isVideo: false)
        .frame(width: 360, height: 240)
        .clipShape(.rect(cornerRadius: 10))
        .padding()
}

/// The "GIF" label at a loaded GIF's bottom-leading corner: iOS's 12 pt caption (the Mac's
/// `.callout`), 7 × 3 pt padding, white on black at 0.6, 7 pt in from the corner.
struct MessageGIFBadge: View {
    var body: some View {
        Text(verbatim: "GIF")
            .font(.callout)
            .padding(.horizontal, 7)
            .padding(.vertical, 3)
            .foregroundStyle(WNColor.fillContentQuaternary)
            .background(Color.black.opacity(0.6), in: .capsule)
            .padding(7)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}

#Preview("GIF badge") {
    MessageGIFBadge()
        .frame(width: 180, height: 132, alignment: .bottomLeading)
        .background(Color.gray)
}

#Preview("GIF tile and file card glyphs") {
    let gif = MessageMediaAttachment(
        id: "gif",
        reference: MediaAttachmentReferenceFfi(
            locators: [], ciphertextSha256: "", plaintextSha256: "", nonceHex: "", fileName: "loop.gif",
            mediaType: "image/gif", version: .v2, sourceEpoch: 0, dim: "480x352", thumbhash: nil)
    )
    VStack(alignment: .leading, spacing: 6) {
        MessageGIFAttachmentTile(
            message: MessageItem(
                id: "preview", senderName: "Avery", body: "", sentAt: Date(), isOutgoing: false,
                mediaAttachments: [gif]),
            attachment: gif,
            isOutgoing: false,
            onOpenImageGallery: { _ in }
        )
        HStack {
            MessageAttachmentTrailingGlyph(systemName: "chevron.right")
            MessageAttachmentTrailingGlyph(systemName: "arrow.clockwise")
        }
    }
    .padding()
    .environment(WorkspaceState.preview())
}

struct MessageMediaAttachmentView: View {
    @Environment(WorkspaceState.self) private var workspace
    @Environment(\.displayScale) private var displayScale
    @Environment(\.mediaAutoDownloadPolicy) private var autoDownloadPolicy
    let downloadState: MediaDownloadStateStore
    let message: MessageItem
    let attachment: MessageMediaAttachment
    let isOutgoing: Bool
    var voicePlayback: ConversationVoicePlaybackCoordinator? = nil
    /// The conversation's transcripts, which offer Transcribe under a received recording; nil where
    /// no conversation owns the row.
    var audioTranscriptions: AudioTranscriptionsViewModel?
    /// Whether the bubble is the transcript's active, selectable one (whitenoise-mac#205).
    var isTextSelectable = false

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
                case .idle where autoDownloadPolicy.requiresManualDownload(for: attachment, in: message):
                    // A pending invitation's, blocked sender's, or manual-download file waits for a click.
                    if attachment.kind == .audio {
                        MessageAudioAttachmentPlaceholder(
                            isOutgoing: isOutgoing,
                            accessibilityLabel: attachment.previewLabel,
                            retryAction: startDownload,
                            retryHelp: L10n.string("Download"),
                            retrySystemImage: "arrow.down"
                        )
                    } else {
                        MessageAttachmentStatusRow(
                            systemImage: fileSymbol,
                            title: attachment.fileName,
                            detail: AttachmentContentType.kindLabel(
                                mediaType: attachment.mediaType,
                                fileName: attachment.fileName
                            ),
                            isOutgoing: isOutgoing,
                            isLoading: false,
                            retryAction: startDownload,
                            retrySystemImage: "arrow.down",
                            retryHelp: L10n.string("Download")
                        )
                    }
                case .idle, .loading:
                    // Audio keeps the player's shell while it downloads so the row does not reflow
                    // when the payload lands; every other kind still names the file it is fetching.
                    if attachment.kind == .audio {
                        let itemID = VoicePlaybackItemID(messageId: message.id, attachmentId: attachment.id)
                        let isPreparingAutoplay = voicePlayback?.isPreparing(itemID) == true
                        MessageAudioAttachmentPlaceholder(
                            isOutgoing: isOutgoing,
                            accessibilityLabel: isPreparingAutoplay
                                ? L10n.string("Stop") : attachment.previewLabel,
                            retryAction: isPreparingAutoplay ? { voicePlayback?.stop() } : nil,
                            retryHelp: L10n.string("Stop"),
                            retrySystemImage: "stop.fill"
                        )
                    } else {
                        MessageAttachmentStatusRow(
                            systemImage: fileSymbol,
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
                            systemImage: fileSymbol,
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
            VStack(alignment: .leading, spacing: 4) {
                MessageAudioAttachmentPlayer(
                    download: download,
                    isOutgoing: isOutgoing,
                    coordinator: voicePlayback,
                    itemID: VoicePlaybackItemID(messageId: message.id, attachmentId: attachment.id)
                )
                // Received recordings only: the sender of an own one already knows what it says.
                if let audioTranscriptions, audioTranscriptions.isAvailable, !isOutgoing, !message.isDeleted {
                    MessageAudioTranscriptionView(
                        model: audioTranscriptions,
                        key: AudioTranscriptionKey(messageID: message.id, attachment: attachment),
                        audio: download.payload,
                        isOutgoing: isOutgoing,
                        isTextSelectable: isTextSelectable
                    )
                }
            }
        case .video:
            MessageVideoAttachmentPlayer(
                download: download,
                attachment: attachment,
                isOutgoing: isOutgoing,
                size: CGSize(width: 260, height: 260)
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

    private var fileSymbol: String {
        AttachmentFileSymbol.name(mediaType: attachment.mediaType, fileName: attachment.fileName)
    }

    private func startDownload() {
        Task { await workspace.loadMediaAttachment(attachment, for: message) }
    }
}
