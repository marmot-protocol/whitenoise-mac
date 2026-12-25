import AVFoundation
import AppKit
import MarmotKit
import SwiftUI

/// Group info's shared-media section, after iOS's `GroupSharedMediaSection`: the most recent
/// photos and videos on one horizontally scrolling row, and a row into the full library — which
/// is where older media, files, and paging live.
struct RetainedSharedMediaSection: View {
    let model: AttachmentViewModel
    let onOpenLibrary: () -> Void
    let onOpenMedia: (SharedMediaViewerPresentation) -> Void

    /// iOS's strip tile, so the row holds the same number of tiles at the pane's width.
    static let stripTileSide: CGFloat = 92

    var body: some View {
        let visualItems = model.items.filter(\.isVisualMedia)
        let isLoadingFirstPage = model.isLoading && model.items.isEmpty
        let firstPageError = model.items.isEmpty ? model.error : nil

        Section(L10n.string("Shared Media")) {
            if isLoadingFirstPage {
                RetainedSharedMediaLoadingRow()
            } else if let firstPageError {
                RetainedSharedMediaErrorRow(error: firstPageError) {
                    Task { await model.refreshHistory() }
                }
            } else {
                if !visualItems.isEmpty {
                    RetainedSharedMediaStrip(
                        items: SharedMediaStripPreview.visible(visualItems),
                        model: model,
                        // The viewer pages through everything loaded, not only the strip.
                        onOpen: { item in
                            SharedMediaViewerPresentation(items: visualItems, initial: item).map(onOpenMedia)
                        }
                    )
                }
                DetailsDisclosureRow(
                    title: L10n.string("View Shared Media"),
                    systemImage: "photo.on.rectangle",
                    value: "",
                    action: onOpenLibrary
                )
            }
        }
        .task(id: model.groupIdHex) {
            if model.items.isEmpty {
                await model.refreshHistory()
            } else {
                await model.refreshLocalAssets()
            }
        }
        .retainedAttachmentTransferObservation(model)
    }
}

/// One row of square tiles that scrolls sideways instead of wrapping.
private struct RetainedSharedMediaStrip: View {
    let items: [RetainedAttachmentItem]
    let model: AttachmentViewModel
    let onOpen: (RetainedAttachmentItem) -> Void

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 4) {
                ForEach(items) { item in
                    RetainedMediaTile(
                        item: item,
                        model: model,
                        sideLength: RetainedSharedMediaSection.stripTileSide,
                        cornerRadius: 10,
                        onOpen: onOpen
                    )
                }
            }
        }
        .frame(height: RetainedSharedMediaSection.stripTileSide)
        .padding(.vertical, 2)
    }
}

extension View {
    /// Keeps the retained-asset map in step with the transfer projection while the view is up,
    /// and stops the transfer subscription once the last mounted media surface disappears.
    func retainedAttachmentTransferObservation(_ model: any RetainedAttachmentProviding) -> some View {
        modifier(RetainedAttachmentTransferObservationModifier(model: model))
    }
}

private struct RetainedAttachmentTransferObservationModifier: ViewModifier {
    let model: any RetainedAttachmentProviding
    @State private var observedModel: (any RetainedAttachmentProviding)?
    @State private var observationToken: UUID?

    func body(content: Content) -> some View {
        content
            .onAppear {
                attach(to: model)
            }
            .onChange(of: ObjectIdentifier(model)) { _, _ in
                detach()
                attach(to: model)
            }
            .onDisappear {
                detach()
            }
    }

    private func attach(to target: any RetainedAttachmentProviding) {
        if observedModel === target, observationToken != nil { return }
        detach()
        observedModel = target
        observationToken = target.beginTransferObservation()
    }

    private func detach() {
        if let observedModel, let observationToken {
            observedModel.endTransferObservation(observationToken)
        }
        observedModel = nil
        observationToken = nil
    }
}

struct RetainedSharedMediaLoadingRow: View {
    var body: some View {
        HStack {
            Spacer()
            ProgressView()
            Spacer()
        }
        .padding(.vertical, 16)
    }
}

/// One quiet row: what failed in secondary text, a small Retry trailing, and a second line only
/// when the error says something the title does not.
struct RetainedSharedMediaErrorRow: View {
    let error: AttachmentFeatureError
    let retry: () -> Void

    private var title: String { L10n.string("Shared media unavailable") }

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .foregroundStyle(WNColor.backgroundContentSecondary)
                if let detail {
                    Text(detail)
                        .font(.caption)
                        .foregroundStyle(WNColor.backgroundContentSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 0)
            Button(L10n.string("Retry"), action: retry)
                .wnSecondaryButtonStyle()
                .controlSize(.small)
        }
    }

    private var detail: String? {
        let message: String
        switch error {
        case .unavailable(let text): message = text
        case .invalidPage: return nil
        case .assetBecameUnavailable, .truncatedAsset: message = L10n.string("Attachment couldn’t be read")
        }
        let trimmed = message.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty || trimmed == title ? nil : trimmed
    }
}

#Preview("Shared media error") {
    Form {
        Section("Shared Media") {
            RetainedSharedMediaErrorRow(error: .invalidPage) {}
            RetainedSharedMediaErrorRow(error: .truncatedAsset) {}
        }
    }
    .formStyle(.grouped)
    .frame(width: 320, height: 200)
}

struct RetainedFileList: View {
    let items: [RetainedAttachmentItem]
    let model: any RetainedAttachmentProviding
    var chatTitle: ((RetainedAttachmentItem) -> String?)? = nil
    var onShowInChat: ((RetainedAttachmentItem) -> Void)? = nil

    var body: some View {
        if items.isEmpty {
            RetainedSharedMediaEmptyRow(title: L10n.string("No files"), systemImage: "doc")
        } else {
            ForEach(items) { item in
                RetainedFileRow(
                    item: item,
                    model: model,
                    chatName: chatTitle?(item),
                    onShowInChat: onShowInChat
                )
            }
        }
    }
}

struct RetainedSharedMediaEmptyRow: View {
    let title: String
    let systemImage: String

    var body: some View {
        ContentUnavailableView(title, systemImage: systemImage)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 12)
    }
}

/// A square shared-media tile, loaded the way a message bubble loads its media: it asks the core
/// for the attachment as soon as it is on screen — through the automatic-download path, so the
/// download policy still decides — and draws a downsampled, center-cropped preview once the bytes
/// are retained. A video shows its first frame under a play badge.
///
/// `sideLength` fixes the tile for the group info strip; `nil` lets a grid column decide, and the
/// tile stays square either way.
struct RetainedMediaTile: View {
    @Environment(\.displayScale) private var displayScale
    /// Chat info's strip while a profile is pushed over it: mounted, but off screen.
    @Environment(\.isCoveredByPushedProfile) private var isCovered
    @Environment(\.mediaAutoDownloadPolicy) private var autoDownloadPolicy
    let item: RetainedAttachmentItem
    let model: any RetainedAttachmentProviding
    var sideLength: CGFloat?
    var cornerRadius: CGFloat = 4
    var isSelected = false
    var loader: RemoteImageLoader = .shared
    var onShowInChat: ((RetainedAttachmentItem) -> Void)? = nil
    /// Hands the tile to the full-pane viewer, which downloads it if the tile could not.
    let onOpen: (RetainedAttachmentItem) -> Void
    private struct LoadedPreview {
        let reference: String
        let image: Image
    }

    @State private var preview: LoadedPreview?
    @State private var actionError: String?
    /// Decode budget in points for a grid tile, whose side the column decides: a three-column
    /// grid on a wide pane draws tiles well past the strip's size.
    private static let gridPointSize: CGFloat = 320

    var body: some View {
        let visiblePreview =
            autoDownloadPolicy.isLockdownModeEnabled
            ? nil : preview.flatMap { $0.reference == localAsset?.reference ? $0.image : nil }
        Button {
            if item.reference != nil { onOpen(item) }
        } label: {
            WNColor.backgroundTertiary
                .aspectRatio(1, contentMode: .fit)
                .frame(width: sideLength, height: sideLength)
                .overlay {
                    if let visiblePreview {
                        visiblePreview.resizable().scaledToFill()
                    } else {
                        RetainedMediaTilePlaceholder(
                            item: item,
                            isWorking: transferStatus?.isWorking == true
                        )
                    }
                }
                .overlay {
                    if item.category == .video, visiblePreview != nil {
                        RetainedVideoPlayBadge()
                    }
                }
                .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
                .overlay {
                    if isSelected {
                        RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                            .strokeBorder(WNColor.fillPrimary, lineWidth: 2)
                    }
                }
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(item.reference?.fileName ?? L10n.string("Attachment"))
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        // Nothing is fetched or decoded for a strip a pushed profile covers or while macOS Lockdown
        // Mode is active; uncovering or leaving Lockdown Mode runs this again.
        .task(id: previewLoadTaskKey) {
            guard !isCovered else { return }
            if autoDownloadPolicy.isLockdownModeEnabled {
                preview = nil
                return
            }
            switch localAssetState {
            case .unknown:
                return
            case .absent:
                preview = nil
                await requestAutomatically()
            case .retained:
                await loadPreviewIfAvailable()
            }
        }
        .contextMenu {
            RetainedAttachmentControlMenu(
                item: item,
                model: model,
                status: transferStatus,
                onShowInChat: onShowInChat
            )
        }
        .retainedAttachmentErrorAlert($actionError)
    }

    private enum LocalAssetState: Hashable {
        /// The asset map has not been read for this target yet.
        case unknown
        /// The core has no readable bytes for it.
        case absent
        case retained(String)
    }

    private struct PreviewLoadTaskKey: Hashable {
        let isLockdownModeEnabled: Bool
        let assetState: LocalAssetState
    }

    private var previewLoadTaskKey: PreviewLoadTaskKey? {
        guard !isCovered else { return nil }
        return PreviewLoadTaskKey(
            isLockdownModeEnabled: autoDownloadPolicy.isLockdownModeEnabled,
            assetState: localAssetState
        )
    }

    private var localAssetState: LocalAssetState {
        guard let asset = localAsset else { return .unknown }
        return asset.reference.map(LocalAssetState.retained) ?? .absent
    }

    private var localAsset: AttachmentLocalAssetFfi? {
        model.localAsset(for: item)
    }

    private var transferStatus: AttachmentTransferStatusFfi? {
        model.transferStatus(for: item)
    }

    /// Bubbles fetch what scrolls into view without a click; this is the same request, routed
    /// through the core's policy fence. A refusal leaves the download glyph for an explicit tap.
    private func requestAutomatically() async {
        guard !autoDownloadPolicy.isLockdownModeEnabled, item.target != nil, item.rejection == nil else { return }
        guard let result = try? await model.requestAutomatically(for: item) else { return }
        try? Task.checkCancellation()
        guard !autoDownloadPolicy.isLockdownModeEnabled else { return }
        if result.status.state == .ready {
            await model.refreshLocalAssets()
        }
    }

    private func loadPreviewIfAvailable() async {
        guard !autoDownloadPolicy.isLockdownModeEnabled else {
            preview = nil
            return
        }
        guard let asset = localAsset, let retainedReference = asset.reference, let reference = item.reference
        else {
            preview = nil
            return
        }
        guard preview?.reference != retainedReference else { return }
        let payloadID = "retained:\(retainedReference)"
        let maxPixelSize = (sideLength ?? Self.gridPointSize) * max(1, displayScale) * 1.5
        // A tile is built anew each time it scrolls into view. While its picture is still decoded,
        // the file is not read from MDK again.
        if let decoded = loader.decodedImage(forLocalImageID: payloadID, maxPixelSize: maxPixelSize) {
            preview = LoadedPreview(reference: retainedReference, image: Image(nsImage: decoded.nsImage))
            return
        }
        preview = nil
        do {
            let bytes = try await model.readRetainedAsset(
                reference: retainedReference,
                byteCount: asset.byteCount
            )
            try Task.checkCancellation()
            guard !autoDownloadPolicy.isLockdownModeEnabled else {
                preview = nil
                return
            }
            let loadedPayload = DownloadedMediaPayload(id: payloadID, data: bytes)
            switch item.category {
            case .image:
                let decoded = await loader.image(for: loadedPayload, maxPixelSize: maxPixelSize)
                try Task.checkCancellation()
                guard !autoDownloadPolicy.isLockdownModeEnabled else {
                    preview = nil
                    return
                }
                preview = decoded.map { LoadedPreview(reference: retainedReference, image: Image(nsImage: $0.nsImage)) }
            case .video:
                let poster = await videoPoster(
                    payload: loadedPayload, reference: reference, maxPixelSize: maxPixelSize)
                try Task.checkCancellation()
                guard !autoDownloadPolicy.isLockdownModeEnabled else {
                    preview = nil
                    return
                }
                preview = poster.map { LoadedPreview(reference: retainedReference, image: Image(nsImage: $0)) }
            default:
                return
            }
        } catch is CancellationError {
            return
        } catch {
            actionError = UserFacingError.message(for: error)
        }
    }

    private func videoPoster(
        payload: DownloadedMediaPayload, reference: MediaAttachmentReferenceFfi, maxPixelSize: CGFloat
    ) async -> NSImage? {
        let attachment = MessageMediaAttachment(id: item.id, reference: reference)
        let download = MessageMediaDownload(
            payload: payload,
            fileName: attachment.fileName,
            mediaType: attachment.mediaType,
            sizeBytes: UInt64(payload.byteCount)
        )
        return await RetainedVideoPoster.firstFrame(
            of: download, attachment: attachment, maxPixelSize: maxPixelSize, loader: loader)
    }

}

/// The first frame of a video, bounded to `maxPixelSize` on its long edge.
nonisolated enum RetainedVideoPoster {
    static func firstFrame(of url: URL, maxPixelSize: CGFloat) async -> CGImage? {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        guard let header = try? handle.read(upToCount: 64),
            !header.isEmpty,
            MediaContentSniffer.audioVisualFormat(of: header) != nil
        else { return nil }

        let boundedEdge = min(max(1, maxPixelSize), 4096)
        let generator = AVAssetImageGenerator(asset: AVURLAsset(url: url))
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: boundedEdge, height: boundedEdge)
        return try? await generator.image(at: .zero).image
    }

    /// The first frame of a decrypted video, kept in the loader's cache. It is read from a scratch
    /// copy of the video made for it alone, deleted as soon as the frame is read (or the read is
    /// cancelled), so the poster leaves no plaintext behind.
    static func firstFrame(
        of download: MessageMediaDownload, attachment: MessageMediaAttachment, maxPixelSize: CGFloat,
        loader: RemoteImageLoader = .shared
    ) async -> NSImage? {
        await loader.image(forLocalImageID: download.payload.id, maxPixelSize: maxPixelSize) {
            guard let url = await MessageMediaPlaybackFileStore.fileURL(attachment: attachment, download: download)
            else { return nil }
            defer { MediaPlaybackTempStore.remove(at: url) }
            guard !Task.isCancelled else { return nil }
            return await firstFrame(of: url, maxPixelSize: maxPixelSize)
        }?.nsImage
    }
}

/// The play disc a video tile carries over its poster, as iOS draws it.
private struct RetainedVideoPlayBadge: View {
    var body: some View {
        Image(systemName: "play.fill")
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(WNColor.fillContentQuaternary)
            .frame(width: 32, height: 32)
            .background(WNColor.overlayTertiary, in: Circle())
    }
}

private struct RetainedMediaTilePlaceholder: View {
    let item: RetainedAttachmentItem
    let isWorking: Bool

    var body: some View {
        if isWorking {
            ProgressView().controlSize(.small)
        } else if item.rejection != nil {
            Image(systemName: "exclamationmark.triangle")
                .foregroundStyle(WNColor.backgroundContentTertiary)
        } else if item.category == .video {
            Image(systemName: "play.circle.fill")
                .font(.title3.weight(.medium))
                .foregroundStyle(WNColor.backgroundContentTertiary)
        } else {
            Image(systemName: "arrow.down.circle")
                .foregroundStyle(WNColor.backgroundContentTertiary)
        }
    }
}

/// Truthful metadata subtitle for a file row in Shared Media → Files, using only the already-known
/// type and name and the retained local byte count (never touching disk or triggering a download).
/// The kind reads like the chat's document card ("PDF", never `application/pdf`), from the same
/// resolution as the row's icon, so the two cannot disagree.
nonisolated enum RetainedFileRowMetadata {
    static func subtitle(
        mediaType: String?,
        fileName: String?,
        isRejected: Bool,
        retainedByteCount: UInt64?
    ) -> String {
        if isRejected { return L10n.string("Attachment couldn’t be read") }
        let typeLabel = AttachmentContentType.kindLabel(mediaType: mediaType ?? "", fileName: fileName ?? "")
        guard let retainedByteCount, retainedByteCount > 0 else { return typeLabel }
        let formattedSize = ByteCountFormatter.string(
            fromByteCount: Int64(min(retainedByteCount, UInt64(Int64.max))),
            countStyle: .file
        )
        return "\(typeLabel) · \(formattedSize)"
    }
}

private struct RetainedFileRow: View {
    let item: RetainedAttachmentItem
    let model: any RetainedAttachmentProviding
    var chatName: String? = nil
    var onShowInChat: ((RetainedAttachmentItem) -> Void)? = nil
    @State private var isWorking = false
    @State private var actionError: String?
    @State private var saveTask: Task<Void, Never>?

    var body: some View {
        HStack(spacing: 10) {
            if let reference = item.reference {
                let attachment = MessageMediaAttachment(id: item.id, reference: reference)
                Image(
                    nsImage: AttachmentFileTypeIcon.icon(
                        mediaType: attachment.mediaType,
                        fileName: attachment.fileName
                    )
                )
                .resizable()
                .scaledToFit()
                .frame(width: 28, height: 28)
                .accessibilityHidden(true)
            } else {
                Image(systemName: "exclamationmark.triangle")
                    .font(.body.weight(.medium))
                    .foregroundStyle(WNColor.backgroundContentSecondary)
                    .frame(width: 28, height: 28)
                    .accessibilityHidden(true)
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.callout)
                    .lineLimit(1)
                Text(subtitle)
                    .font(.caption)
                    .foregroundStyle(WNColor.backgroundContentSecondary)
                    .lineLimit(1)
            }
            Spacer(minLength: 8)
            if let onShowInChat, item.groupIdHex != nil {
                Button {
                    onShowInChat(item)
                } label: {
                    Image(systemName: "bubble.left.and.text.bubble.right")
                }
                .buttonStyle(.borderless)
                .help(L10n.string("Show in Chat"))
                .accessibilityLabel(L10n.string("Show in Chat"))
            }
            if isWorking || transferStatus?.isWorking == true {
                ProgressView().controlSize(.small)
                if let reference = transferStatus?.reference, transferStatus?.isWorking == true {
                    Button {
                        Task { _ = try? await model.control(for: item, reference: reference, .cancel) }
                    } label: {
                        Image(systemName: "xmark.circle")
                    }
                    .buttonStyle(.borderless)
                    .help(L10n.string("Cancel"))
                    .accessibilityLabel(L10n.string("Cancel"))
                }
            } else {
                if let reference = transferStatus?.reference, transferStatus?.canRetry == true {
                    Button {
                        Task { _ = try? await model.control(for: item, reference: reference, .retry) }
                    } label: {
                        Image(systemName: "arrow.clockwise")
                    }
                    .buttonStyle(.borderless)
                    .help(L10n.string("Retry"))
                    .accessibilityLabel(L10n.string("Retry"))
                }
                if item.target != nil {
                    Button {
                        guard !isWorking else { return }
                        isWorking = true
                        saveTask?.cancel()
                        saveTask = Task { await saveOrDownload() }
                    } label: {
                        Image(systemName: localAsset?.reference == nil ? "arrow.down.circle" : "square.and.arrow.down")
                    }
                    .buttonStyle(.borderless)
                    // Saving opens a save panel to pick a name and place, so it is named like the
                    // menu command that does the same.
                    .help(localAsset?.reference == nil ? L10n.string("Download") : L10n.string("Save As…"))
                    .accessibilityLabel(
                        localAsset?.reference == nil ? L10n.string("Download") : L10n.string("Save As…")
                    )
                }
            }
            RetainedAttachmentControlMenu(
                item: item,
                model: model,
                status: transferStatus,
                includeTransferControls: false,
                onShowInChat: onShowInChat
            )
        }
        .padding(.vertical, 2)
        .onDisappear {
            saveTask?.cancel()
            saveTask = nil
            isWorking = false
        }
        .retainedAttachmentErrorAlert($actionError)
    }

    private var localAsset: AttachmentLocalAssetFfi? {
        model.localAsset(for: item)
    }

    private var transferStatus: AttachmentTransferStatusFfi? {
        model.transferStatus(for: item)
    }

    private var title: String {
        item.reference.map { MessageMediaAttachment(id: item.id, reference: $0).fileName }
            ?? L10n.string("Unsupported attachment")
    }

    private var subtitle: String {
        let base = RetainedFileRowMetadata.subtitle(
            mediaType: item.reference?.mediaType,
            fileName: item.reference.map { MessageMediaAttachment(id: item.id, reference: $0).fileName },
            isRejected: item.rejection != nil,
            retainedByteCount: localAsset?.reference != nil ? localAsset?.byteCount : nil
        )
        guard let chatName, !chatName.isEmpty else { return base }
        return "\(chatName) · \(base)"
    }

    private func saveOrDownload() async {
        defer {
            if !Task.isCancelled {
                isWorking = false
                saveTask = nil
            }
        }
        do {
            try await saveRetainedAttachment(item, model: model)
        } catch is CancellationError {
            return
        } catch {
            guard !Task.isCancelled else { return }
            actionError = UserFacingError.message(for: error)
        }
    }
}

/// Saves one retained attachment wherever the user picks, downloading it first when the automatic
/// policy left it alone. Shared by the file row and the full-pane viewer, so both write the same
/// bytes under the same name.
///
/// The bytes come from MDK's handoff lease when it can lend one, so a large file is copied on disk
/// rather than read through app memory; the lease is released as soon as the copy is written.
func saveRetainedAttachment(_ item: RetainedAttachmentItem, model: any RetainedAttachmentProviding) async throws {
    guard item.target != nil, let reference = item.reference else { return }
    if model.localAsset(for: item)?.reference == nil {
        _ = try await model.downloadExplicitly(for: item)
    }
    guard let asset = model.localAsset(for: item), let retainedReference = asset.reference else {
        return
    }
    let panel = NSSavePanel()
    panel.nameFieldStringValue = MessageMediaAttachment(id: item.id, reference: reference).fileName
    panel.canCreateDirectories = true
    guard panel.runModal() == .OK, let url = panel.url else { return }
    if let lease = try? await model.openHandoff(for: item) {
        defer { lease.release() }
        try RetainedAttachmentFileCopy.copy(from: lease.url, to: url)
        try FileQuarantine.markIfNeeded(url)
        return
    }
    let data = try await model.readRetainedAsset(
        reference: retainedReference,
        byteCount: asset.byteCount
    )
    try data.write(to: url, options: .atomic)
    try FileQuarantine.markIfNeeded(url)
}

/// Copies a leased file to the place the user chose. The save panel already confirmed replacing
/// an existing file there, which `copyItem` would otherwise refuse.
nonisolated enum RetainedAttachmentFileCopy {
    static func copy(from source: URL, to destination: URL, fileManager: FileManager = .default) throws {
        if fileManager.fileExists(atPath: destination.path(percentEncoded: false)) {
            try fileManager.removeItem(at: destination)
        }
        try fileManager.copyItem(at: source, to: destination)
    }
}

private struct RetainedAttachmentControlMenu: View {
    let item: RetainedAttachmentItem
    let model: any RetainedAttachmentProviding
    let status: AttachmentTransferStatusFfi?
    var includeTransferControls = true
    var onShowInChat: ((RetainedAttachmentItem) -> Void)? = nil

    private var showsCancel: Bool {
        includeTransferControls && status?.isWorking == true
    }

    private var showsRetry: Bool {
        includeTransferControls && status?.isWorking != true && status?.canRetry == true
    }

    private var showsRemove: Bool {
        status?.canRemove == true
    }

    private var showsJumpToChat: Bool {
        onShowInChat != nil && item.groupIdHex != nil
    }

    var body: some View {
        if let reference = status?.reference, showsCancel || showsRetry || showsRemove {
            Menu {
                if showsJumpToChat, let onShowInChat {
                    Button(L10n.string("Show in Chat")) {
                        onShowInChat(item)
                    }
                    Divider()
                }
                if showsCancel {
                    Button(L10n.string("Cancel")) {
                        Task { _ = try? await model.control(for: item, reference: reference, .cancel) }
                    }
                } else if showsRetry {
                    Button(L10n.string("Retry")) {
                        Task { _ = try? await model.control(for: item, reference: reference, .retry) }
                    }
                }
                if showsRemove {
                    Button(L10n.string("Remove"), role: .destructive) {
                        Task { _ = try? await model.control(for: item, reference: reference, .remove) }
                    }
                }
            } label: {
                Image(systemName: "ellipsis.circle")
            }
            .menuStyle(.borderlessButton)
            // A bare ⋯, as the member rows' (S06): the symbol already says it opens a menu.
            .menuIndicator(.hidden)
            .fixedSize()
        } else if showsJumpToChat, let onShowInChat {
            Menu {
                Button(L10n.string("Show in Chat")) {
                    onShowInChat(item)
                }
            } label: {
                Image(systemName: "ellipsis.circle")
            }
            .menuStyle(.borderlessButton)
            // A bare ⋯, as the member rows' (S06): the symbol already says it opens a menu.
            .menuIndicator(.hidden)
            .fixedSize()
        }
    }
}

private extension AttachmentTransferStatusFfi {
    var isWorking: Bool {
        switch state {
        case .queued, .downloading, .verifyingCiphertext, .decrypting, .verifyingPlaintext:
            true
        case .unavailable, .notRequested, .ready, .retryScheduled, .failed, .cancelled, .paused,
            .removed, .cleanedBySetting, .policyBlocked, .previouslyAcquiredUnavailable,
            .completedUnretained, .retryExhausted, .storageBlocked:
            false
        }
    }

    var canRetry: Bool {
        switch state {
        // `storageBlocked` is parked for free space, not on a timer: an explicit Retry readmits it.
        case .failed, .cancelled, .paused, .policyBlocked, .previouslyAcquiredUnavailable,
            .completedUnretained, .retryExhausted, .storageBlocked:
            true
        // `cleanedBySetting` is a removal by the "Keep media" setting, so it behaves like `removed`.
        case .unavailable, .notRequested, .queued, .downloading, .verifyingCiphertext, .decrypting,
            .verifyingPlaintext, .ready, .retryScheduled, .removed, .cleanedBySetting:
            false
        }
    }

    var canRemove: Bool {
        switch state {
        case .unavailable, .notRequested, .removed, .cleanedBySetting:
            false
        case .queued, .downloading, .verifyingCiphertext, .decrypting, .verifyingPlaintext, .ready,
            .retryScheduled, .failed, .cancelled, .paused, .policyBlocked,
            .previouslyAcquiredUnavailable, .completedUnretained, .retryExhausted, .storageBlocked:
            true
        }
    }
}

extension View {
    func retainedAttachmentErrorAlert(_ message: Binding<String?>) -> some View {
        alert(
            L10n.string("Something went wrong"),
            isPresented: Binding(
                get: { message.wrappedValue != nil },
                set: { isPresented in
                    if !isPresented { message.wrappedValue = nil }
                }
            )
        ) {
            Button(L10n.string("OK"), role: .cancel) { message.wrappedValue = nil }
        } message: {
            Text(message.wrappedValue ?? "")
        }
    }
}

#Preview("Empty") {
    Form {
        Section(L10n.string("Shared Media")) {
            RetainedSharedMediaEmptyRow(
                title: L10n.string("No photos or videos"),
                systemImage: "photo.on.rectangle.angled"
            )
            DetailsDisclosureRow(
                title: L10n.string("View Shared Media"),
                systemImage: "photo.on.rectangle",
                value: "",
                action: {}
            )
        }
    }
    .formStyle(.grouped)
    .frame(width: 520, height: 320)
}

#Preview("Play badge") {
    WNColor.backgroundTertiary
        .frame(width: 92, height: 92)
        .overlay { RetainedVideoPlayBadge() }
        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        .padding()
}
