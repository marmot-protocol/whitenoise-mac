//
//  SharedMediaViewer.swift
//  whitenoise-mac
//
//  The viewer a shared-media tile opens, over the whole window and its title bar: the photo or
//  video fitted on an opaque black backdrop, its sender and date above it, Close in the top-left
//  corner and Save in the top-right, and paging through the rest of what Chat Info has loaded. Fed from retained attachments.
//

import AVKit
import Combine
import ImageIO
import MarmotKit
import SwiftUI

struct SharedMediaViewerOverlay: View {
    let presentation: SharedMediaViewerPresentation
    let model: any RetainedAttachmentProviding
    let senders: [String: SharedMediaViewerSender]
    var onShowInChat: ((RetainedAttachmentItem) -> Void)? = nil
    let onClose: () -> Void
    @State private var selectedIndex: Int
    @State private var initialPlayback: SharedMediaViewerPresentation.VideoPlayback?
    @Environment(\.attachmentSave) private var attachmentSave
    @Environment(\.initialImageZoom) private var initialZoom
    @State private var zoom = ImageZoomState()
    @State private var isSaving = false
    @State private var saveError: String?
    /// The item's own size once its page has read it, so the caption can sit on the media's
    /// leading edge; `nil` while it loads or when it cannot be shown.
    @State private var mediaSize: CGSize?
    @State private var saveTask: Task<Void, Never>?

    init(
        presentation: SharedMediaViewerPresentation,
        model: any RetainedAttachmentProviding,
        senders: [String: SharedMediaViewerSender],
        onShowInChat: ((RetainedAttachmentItem) -> Void)? = nil,
        onClose: @escaping () -> Void
    ) {
        self.presentation = presentation
        self.model = model
        self.senders = senders
        self.onShowInChat = onShowInChat
        self.onClose = onClose
        _selectedIndex = State(initialValue: presentation.initialIndex)
        _initialPlayback = State(initialValue: presentation.initialPlayback)
    }

    private var selectedItem: RetainedAttachmentItem {
        presentation.items[min(max(0, selectedIndex), presentation.items.count - 1)]
    }

    private var canNavigate: Bool {
        presentation.items.count > 1
    }

    var body: some View {
        GeometryReader { geometry in
            let pageID = selectedItem.id
            let mediaBox = SharedMediaViewerLayout.mediaBox(in: geometry.size)
            let mediaRect = SharedMediaViewerLayout.fittedRect(for: mediaSize, in: mediaBox)

            ZStack(alignment: .topLeading) {
                // Opaque black in both appearances: nothing of the app shows behind the media.
                // A click on it closes the viewer.
                WNColor.shadow
                    .contentShape(Rectangle())
                    .onTapGesture(perform: onClose)
                    .frame(width: geometry.size.width, height: geometry.size.height)

                SharedMediaViewerPage(
                    item: selectedItem, model: model,
                    transcriptDownload: selectedIndex == presentation.initialIndex ? presentation.initialDownload : nil,
                    initialPlayback: selectedIndex == presentation.initialIndex ? initialPlayback : nil,
                    zoom: $zoom
                ) { size in
                    if selectedItem.id == pageID { mediaSize = size }
                }
                .id(selectedItem.id)
                .frame(width: mediaBox.width, height: mediaBox.height)
                .alignmentGuide(.leading) { _ in -mediaBox.minX }
                .alignmentGuide(.top) { _ in -mediaBox.minY }

                // Above the media, on its leading edge, and never under Save.
                SharedMediaViewerCaption(
                    sender: senders[selectedItem.sender.lowercased()],
                    fallbackTitle: selectedItem.reference?.fileName ?? L10n.string("Attachment"),
                    sentAt: selectedItem.timelineAt > 0
                        ? Date(timeIntervalSince1970: TimeInterval(selectedItem.timelineAt)) : nil
                )
                .frame(
                    maxWidth: max(
                        0,
                        geometry.size.width - mediaRect.minX
                            - (onShowInChat != nil
                                ? SharedMediaViewerLayout.trailingControlsWidthWithJump
                                : SharedMediaViewerLayout.trailingControlsWidth)
                    ),
                    alignment: .leading
                )
                .alignmentGuide(.leading) { _ in -mediaRect.minX }
                .alignmentGuide(.top) { dimensions in
                    dimensions[.bottom] - (mediaRect.minY - SharedMediaViewerLayout.captionGap)
                }

                // Close in the window's top-left corner, where a window's own close button sits.
                SharedMediaViewerCircleButton(systemName: "xmark", label: L10n.string("Close"), action: onClose)
                    // Escape closes the viewer wherever keyboard focus is, not only from inside it.
                    .keyboardShortcut(.cancelAction)
                    .padding(SharedMediaViewerLayout.edgeInset)

                HStack(spacing: 8) {
                    if let onShowInChat, selectedItem.groupIdHex != nil {
                        SharedMediaViewerCircleButton(
                            systemName: "bubble.left.and.text.bubble.right",
                            label: L10n.string("Show in Chat")
                        ) {
                            onShowInChat(selectedItem)
                        }
                        .keyboardShortcut(.return, modifiers: .command)
                    }
                    if selectedItem.target != nil {
                        SharedMediaViewerSaveButton(
                            download: SharedMediaViewerDownload(isInFlight: isSaving, perform: save)
                        )
                    }
                }
                .padding(SharedMediaViewerLayout.edgeInset)
                .frame(width: geometry.size.width, height: geometry.size.height, alignment: .topTrailing)

                if canNavigate {
                    HStack {
                        SharedMediaViewerNavigationButton(
                            systemName: "chevron.left",
                            accessibilityLabel: L10n.string("Previous image"),
                            isEnabled: selectedIndex > 0 && !zoom.isZoomed
                        ) {
                            selectedIndex = max(0, selectedIndex - 1)
                        }
                        .keyboardShortcut(.leftArrow, modifiers: [])

                        Spacer()

                        SharedMediaViewerNavigationButton(
                            systemName: "chevron.right",
                            accessibilityLabel: L10n.string("Next image"),
                            isEnabled: selectedIndex < presentation.items.count - 1 && !zoom.isZoomed
                        ) {
                            selectedIndex = min(presentation.items.count - 1, selectedIndex + 1)
                        }
                        .keyboardShortcut(.rightArrow, modifiers: [])
                    }
                    .padding(.horizontal, SharedMediaViewerLayout.edgeInset)
                    .frame(width: geometry.size.width, height: geometry.size.height)
                }
            }
        }
        // Over the title bar too: the window's toolbar and buttons are hidden while the viewer is
        // up, so the black runs to every edge of the window.
        .ignoresSafeArea()
        .onAppear { if let initialZoom { zoom = initialZoom } }
        // Each page starts fitted, as in the message gallery.
        .onChange(of: selectedIndex) {
            initialPlayback = nil
            zoom.reset()
            mediaSize = nil
        }
        .onDisappear {
            saveTask?.cancel()
            saveTask = nil
            isSaving = false
        }
        .retainedAttachmentErrorAlert($saveError)
    }

    /// Saves the item on screen, not the whole message — as the message gallery's button does.
    private func save() {
        guard !isSaving else { return }
        let item = selectedItem
        isSaving = true
        saveTask?.cancel()
        saveTask = Task {
            defer {
                if !Task.isCancelled {
                    isSaving = false
                    saveTask = nil
                }
            }
            do {
                try await attachmentSave.save(item, model)
            } catch is CancellationError {
            } catch {
                guard !Task.isCancelled else { return }
                saveError = UserFacingError.message(for: error)
            }
        }
    }
}

/// The viewer's geometry. The media keeps one margin on every side — the controls' inset, their
/// size and a clear gap — so it never runs under Close, Save or the paging arrows, and the
/// caption above it has room in the top margin.
private enum SharedMediaViewerLayout {
    /// The controls' inset from the window edge.
    static let edgeInset: CGFloat = 20
    /// Close, Save and the paging arrows share one size.
    static let buttonSide: CGFloat = 34
    /// Clear space between a control and the media.
    static let controlClearance: CGFloat = 12
    /// Between the caption and the top of the media.
    static let captionGap: CGFloat = 8
    static let mediaMargin: CGFloat = edgeInset + buttonSide + controlClearance
    /// The top-right width the caption leaves to Save.
    static let trailingControlsWidth: CGFloat = edgeInset + buttonSide + 16
    /// Width left for Show in Chat beside Save As in cross-chat browsing.
    static let trailingControlsWidthWithJump: CGFloat = edgeInset + (buttonSide * 2) + 24

    /// Where the page is laid out: the window less the margin on every side.
    static func mediaBox(in size: CGSize) -> CGRect {
        CGRect(
            x: mediaMargin,
            y: mediaMargin,
            width: max(1, size.width - 2 * mediaMargin),
            height: max(1, size.height - 2 * mediaMargin)
        )
    }

    /// Where the media is drawn inside `box` once fitted to it, centred as the page centres it;
    /// the whole box while its size is unknown.
    static func fittedRect(for mediaSize: CGSize?, in box: CGRect) -> CGRect {
        guard let mediaSize, mediaSize.width > 0, mediaSize.height > 0 else { return box }
        let scale = min(box.width / mediaSize.width, box.height / mediaSize.height)
        let width = mediaSize.width * scale
        let height = mediaSize.height * scale
        return CGRect(x: box.midX - width / 2, y: box.midY - height / 2, width: width, height: height)
    }
}

/// The sender's avatar beside their name over the date, in white on the black backdrop. A sender
/// the roster does not know (one who left) keeps the name line alone.
private struct SharedMediaViewerCaption: View {
    /// As tall as the name and date together, so the avatar does not push the media down.
    private static let avatarSize: CGFloat = 32

    let sender: SharedMediaViewerSender?
    let fallbackTitle: String
    let sentAt: Date?

    var body: some View {
        HStack(spacing: 8) {
            if let sender {
                ProfileImageAvatarView(
                    seed: sender.accountIdHex,
                    initials: sender.displayName,
                    sanitizedPictureURL: sender.pictureURL,
                    profileID: sender.accountIdHex,
                    size: Self.avatarSize,
                    isSelected: false
                )
                .accessibilityHidden(true)
            }
            VStack(alignment: .leading, spacing: 0) {
                Text(sender?.displayName ?? fallbackTitle)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(WNColor.fillContentQuaternary)
                if let sentAt {
                    Text(sentAt, format: .dateTime.day().month().year().hour().minute())
                        .font(.caption)
                        .foregroundStyle(WNColor.fillContentQuaternary.opacity(0.72))
                }
            }
            .lineLimit(1)
        }
        .accessibilityElement(children: .combine)
    }
}

/// The Save As button: what it does, and whether a save is already running.
private struct SharedMediaViewerDownload {
    let isInFlight: Bool
    let perform: () -> Void
}

/// Save As, top right, a secondary glass circle like Close.
private struct SharedMediaViewerSaveButton: View {
    let download: SharedMediaViewerDownload

    var body: some View {
        // It opens a save panel to pick a name and place, so it is named like the menu command
        // that does the same.
        SharedMediaViewerCircleButton(
            systemName: "square.and.arrow.down",
            label: L10n.string("Save As…"),
            isInFlight: download.isInFlight,
            action: download.perform
        )
        .disabled(download.isInFlight)
    }
}

/// One of the viewer's round icon controls: clear glass on macOS 26, a material disc before it,
/// in the dark appearance whatever the app's, since it always sits on black.
private struct SharedMediaViewerCircleButton: View {
    let systemName: String
    let label: String
    var isInFlight = false
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Group {
                if isInFlight {
                    ProgressView()
                        .controlSize(.small)
                        .tint(WNColor.fillContentQuaternary)
                } else {
                    Image(systemName: systemName)
                        .font(.body.weight(.semibold))
                }
            }
            .foregroundStyle(WNColor.fillContentQuaternary)
            .frame(width: SharedMediaViewerLayout.buttonSide, height: SharedMediaViewerLayout.buttonSide)
            .contentShape(Circle())
            .wnFloatingGlass(in: Circle(), interactive: true)
        }
        .buttonStyle(.plain)
        .environment(\.colorScheme, .dark)
        .help(label)
        .accessibilityLabel(label)
    }
}

private struct SharedMediaViewerNavigationButton: View {
    let systemName: String
    let accessibilityLabel: String
    let isEnabled: Bool
    let action: () -> Void

    var body: some View {
        SharedMediaViewerCircleButton(systemName: systemName, label: accessibilityLabel, action: action)
            .disabled(!isEnabled)
            // An arrow that can't page (the first or last item, or a zoomed photo) is not drawn at
            // all rather than left as a faint disc; it keeps its place so the other one doesn't move.
            .opacity(isEnabled ? 1 : 0)
            .accessibilityHidden(!isEnabled)
    }
}

/// One photo or video in the viewer. Opening it is an explicit request, so an attachment the
/// automatic policy left alone is downloaded here; the page waits for that item's retained bytes.
private struct SharedMediaViewerPage: View {
    let item: RetainedAttachmentItem
    let model: any RetainedAttachmentProviding
    let transcriptDownload: MessageMediaDownload?
    let initialPlayback: SharedMediaViewerPresentation.VideoPlayback?
    @Binding var zoom: ImageZoomState
    /// The media's own size once it is known, `nil` while it loads or when it fails.
    let onMediaSize: (CGSize?) -> Void
    @State private var phase = Phase.loading
    @State private var player: AVPlayer?
    @State private var videoURL: URL?
    @Environment(\.initialControlHover) private var initialHover
    @State private var isHoveringVideo = false
    @State private var retryID = 0

    private struct LoadRequest: Equatable {
        let reference: String?
        let retryID: Int
    }

    private enum Phase {
        case loading
        case image(DownloadedMediaPayload)
        case video
        case failed
    }

    private var retainedReference: String? {
        model.localAsset(for: item)?.reference
    }

    var body: some View {
        Group {
            switch phase {
            case .loading:
                ProgressView()
                    .controlSize(.regular)
                    .tint(WNColor.fillContentQuaternary)
            case .image(let payload):
                ZoomableMediaImage(
                    payload: payload,
                    zoom: $zoom,
                    accessibilityLabel: item.reference?.fileName
                ) {
                    SharedMediaViewerUnavailable(onRetry: nil)
                }
            case .video:
                if let player {
                    VideoPlayer(player: player)
                        .overlay {
                            VideoHoverPlayPauseButton(player: player, isHovering: isHoveringVideo, size: .viewer)
                        }
                        .onAppear { if initialHover == "viewer" { isHoveringVideo = true } }
                        .onHover { isHoveringVideo = $0 }
                        .task(id: ObjectIdentifier(player)) {
                            if let initialPlayback {
                                guard let item = player.currentItem else { return }
                                for await status in item.publisher(for: \.status, options: [.initial, .new]).values {
                                    guard !Task.isCancelled else { return }
                                    if status == .failed {
                                        phase = .failed
                                        return
                                    }
                                    if status == .readyToPlay { break }
                                }
                                guard !Task.isCancelled, item.status == .readyToPlay else { return }
                                let position = CMTime(seconds: initialPlayback.seconds, preferredTimescale: 600)
                                guard await player.seek(to: position, toleranceBefore: .zero, toleranceAfter: .zero),
                                    !initialPlayback.isPaused
                                else { return }
                            }
                            if !Task.isCancelled { player.play() }
                        }
                        .onReceive(
                            NotificationCenter.default.publisher(
                                for: AVPlayerItem.didPlayToEndTimeNotification,
                                object: player.currentItem
                            ).receive(on: DispatchQueue.main)
                        ) { notification in
                            guard self.player === player, let item = notification.object as? AVPlayerItem,
                                player.currentItem === item
                            else { return }
                            player.seek(to: .zero)
                        }
                }
            case .failed:
                SharedMediaViewerUnavailable {
                    phase = .loading
                    retryID += 1
                }
            }
        }
        .task(id: LoadRequest(reference: transcriptDownload == nil ? retainedReference : nil, retryID: retryID)) {
            await load()
        }
        .onDisappear(perform: releaseVideo)
    }

    /// The playback store never cleans up after itself, and every `fileURL` call materializes a
    /// fresh decrypted copy, so whichever copy the page holds is deleted here — after its player
    /// lets go of it.
    private func releaseVideo() {
        player?.pause()
        player = nil
        if let videoURL {
            MessageMediaPlaybackFileStore.remove(at: videoURL)
        }
        videoURL = nil
    }

    private func load() async {
        guard let target = item.target, let reference = item.reference else {
            phase = .failed
            onMediaSize(nil)
            return
        }
        let attachment = MessageMediaAttachment(id: item.id, reference: reference)
        if let transcriptDownload {
            await present(transcriptDownload, attachment: attachment)
            return
        }
        do {
            let asset: AttachmentLocalAssetFfi
            if let cached = model.localAsset(for: item), cached.reference != nil {
                asset = cached
            } else {
                phase = .loading
                onMediaSize(nil)
                asset = try await model.assetForViewer(for: item)
            }
            try Task.checkCancellation()
            guard let retained = asset.reference else { throw AttachmentFeatureError.assetBecameUnavailable }
            let bytes = try await model.readRetainedAsset(reference: retained, byteCount: asset.byteCount)
            try Task.checkCancellation()
            let payload = DownloadedMediaPayload(id: "retained:\(retained)", data: bytes)
            let download = MessageMediaDownload(
                payload: payload,
                fileName: attachment.fileName,
                mediaType: attachment.mediaType,
                sizeBytes: UInt64(payload.byteCount)
            )
            await present(download, attachment: attachment)
        } catch is CancellationError {
            return
        } catch {
            guard !Task.isCancelled else { return }
            phase = .failed
            onMediaSize(nil)
        }
    }

    private func present(_ download: MessageMediaDownload, attachment: MessageMediaAttachment) async {
        guard item.category == .video else {
            phase = .image(download.payload)
            onMediaSize(SharedMediaViewerMediaSize.image(download.payload.data))
            return
        }
        guard let url = await MessageMediaPlaybackFileStore.fileURL(attachment: attachment, download: download)
        else {
            phase = .failed
            onMediaSize(nil)
            return
        }
        guard !Task.isCancelled else {
            // Not attached to the page yet, so nothing else would ever remove it.
            MessageMediaPlaybackFileStore.remove(at: url)
            return
        }
        // A new retained reference reruns this load over a video already on screen.
        releaseVideo()
        videoURL = url
        player = AVPlayer.attachmentPlayer(url: url)
        phase = .video
        let size = await SharedMediaViewerMediaSize.video(at: url)
        guard !Task.isCancelled else { return }
        onMediaSize(size)
    }
}

/// The natural size of what the viewer shows, read without decoding it, so the caption can be
/// placed on the media's edge.
nonisolated private enum SharedMediaViewerMediaSize {
    /// From the image header, turned for an EXIF orientation that swaps width and height.
    static func image(_ data: Data) -> CGSize? {
        let options = [kCGImageSourceShouldCache: false] as CFDictionary
        guard
            let source = MediaContentSniffer.imageSource(for: data, options: options),
            let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, options) as? [CFString: Any],
            let width = (properties[kCGImagePropertyPixelWidth] as? NSNumber)?.doubleValue,
            let height = (properties[kCGImagePropertyPixelHeight] as? NSNumber)?.doubleValue,
            width > 0, height > 0
        else { return nil }
        let orientation = (properties[kCGImagePropertyOrientation] as? NSNumber)?.intValue ?? 1
        return (5...8).contains(orientation)
            ? CGSize(width: height, height: width) : CGSize(width: width, height: height)
    }

    /// From the video track, turned by its preferred transform.
    static func video(at url: URL) async -> CGSize? {
        do {
            guard let track = try await AVURLAsset(url: url).loadTracks(withMediaType: .video).first else {
                return nil
            }
            let (size, transform) = try await track.load(.naturalSize, .preferredTransform)
            let turned = size.applying(transform)
            let width = abs(turned.width)
            let height = abs(turned.height)
            return width > 0 && height > 0 ? CGSize(width: width, height: height) : nil
        } catch {
            return nil
        }
    }
}

private struct SharedMediaViewerUnavailable: View {
    let onRetry: (() -> Void)?

    var body: some View {
        VStack(spacing: 10) {
            Image(systemName: "exclamationmark.triangle")
                .font(.title3.weight(.medium))
            Text(L10n.string("Attachment unavailable"))
                .font(.callout.weight(.semibold))
            if let onRetry {
                // Drawn like the viewer's other controls on the dark backdrop: a light tinted
                // capsule the height of its round buttons, not a default bezel.
                Button(action: onRetry) {
                    Label(L10n.string("Retry"), systemImage: "arrow.clockwise")
                        .font(.callout.weight(.semibold))
                        .padding(.horizontal, 14)
                        .frame(height: SharedMediaViewerLayout.buttonSide)
                        .background(WNColor.fillContentQuaternary.opacity(0.14), in: Capsule())
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .foregroundStyle(WNColor.fillContentQuaternary)
            }
        }
        .foregroundStyle(WNColor.fillContentQuaternary)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

#Preview("Chrome") {
    ZStack(alignment: .topLeading) {
        WNColor.shadow
        SharedMediaViewerUnavailable(onRetry: {})
        SharedMediaViewerCaption(
            sender: SharedMediaViewerSender(accountIdHex: "a1ce", displayName: "Alice", pictureURL: nil),
            fallbackTitle: "IMG_2041.jpg",
            sentAt: Date(timeIntervalSince1970: 1_796_000_000)
        )
        .padding(.leading, SharedMediaViewerLayout.mediaMargin)
        .padding(.top, SharedMediaViewerLayout.edgeInset)
        SharedMediaViewerCircleButton(systemName: "xmark", label: "Close", action: {})
            .padding(SharedMediaViewerLayout.edgeInset)
        SharedMediaViewerSaveButton(download: SharedMediaViewerDownload(isInFlight: false, perform: {}))
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
        HStack {
            SharedMediaViewerNavigationButton(
                systemName: "chevron.left", accessibilityLabel: "Previous image", isEnabled: true, action: {})
            Spacer()
            SharedMediaViewerNavigationButton(
                systemName: "chevron.right", accessibilityLabel: "Next image", isEnabled: false, action: {})
        }
        .padding(.horizontal, SharedMediaViewerLayout.edgeInset)
        .frame(maxHeight: .infinity)
    }
    .frame(width: 720, height: 480)
}
