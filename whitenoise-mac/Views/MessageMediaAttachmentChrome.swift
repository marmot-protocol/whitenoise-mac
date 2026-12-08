import MarmotKit
import SwiftUI
import UniformTypeIdentifiers

/// How a reply that carries images or videos is laid out: one bubble, quote on top, then the
/// media, then the caption — the iOS client's rich-media bubble. Audio and documents keep their
/// own rows above the bubble, as they do on iOS.
nonisolated enum MessageReplyMediaLayout {
    /// The gap between the bubble's edge and the media it wraps.
    static let outerInset: CGFloat = 6

    /// The wrapped media's corner radius: concentric with the bubble's, so the rim of bubble fill
    /// around the media is as thick at the corners as along the edges.
    static let innerCornerRadius = MessageBubbleShape.cornerRadius - outerInset

    static func embedsVisualMedia(hasReply: Bool, visualMediaCount: Int) -> Bool {
        hasReply && visualMediaCount > 0
    }
}

extension View {
    /// Chrome shared by every non-visual attachment presentation: the audio player, the
    /// download/failed status rows, and the document row. See `AttachmentRowPalette` for why the
    /// outgoing fill is the opaque accent rather than a wash over whatever sits behind the row.
    func attachmentRowChrome(isOutgoing: Bool) -> some View {
        foregroundStyle(AttachmentRowPalette.content(isOutgoing: isOutgoing))
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .frame(width: 260, alignment: .leading)
            .background {
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(AttachmentRowPalette.fill(isOutgoing: isOutgoing))
            }
    }

    func autoDownloadMediaAttachment(
        _ downloadState: MediaDownloadStateStore,
        attachment: MessageMediaAttachment,
        message: MessageItem,
        requiresScrollVisibility: Bool = true
    ) -> some View {
        modifier(
            AutomaticMediaDownloadModifier(
                downloadState: downloadState,
                attachment: attachment,
                message: message,
                requiresScrollVisibility: requiresScrollVisibility
            )
        )
    }
}

private struct AutomaticMediaDownloadModifier: ViewModifier {
    @Environment(WorkspaceState.self) private var workspace
    let downloadState: MediaDownloadStateStore
    let attachment: MessageMediaAttachment
    let message: MessageItem
    let requiresScrollVisibility: Bool
    @State private var isVisibleInScrollView = false
    @State private var automaticDownloadTask: Task<Void, Never>?

    func body(content: Content) -> some View {
        Group {
            if requiresScrollVisibility {
                content
                    // A tiny non-zero threshold means eager, non-lazy transcript rows do not
                    // auto-download until at least part of the tile intersects the ScrollView.
                    .onTranscriptVisibilityChange(threshold: 0.01) { isVisible in
                        isVisibleInScrollView = isVisible
                        if isVisible {
                            startAutomaticDownloadIfNeeded()
                        } else {
                            cancelAutomaticDownload()
                        }
                    }
            } else {
                content
                    .onAppear {
                        startAutomaticDownloadIfNeeded()
                    }
            }
        }
        .onChange(of: attachment.id) { _, _ in
            cancelAutomaticDownload()
            if shouldStartForCurrentVisibility {
                startAutomaticDownloadIfNeeded()
            }
        }
        .onChange(of: downloadState.shouldStartAutomaticDownload) { _, shouldStart in
            if shouldStart, shouldStartForCurrentVisibility {
                startAutomaticDownloadIfNeeded()
            }
        }
        .onDisappear {
            cancelAutomaticDownload()
        }
    }

    private var shouldStartForCurrentVisibility: Bool {
        !requiresScrollVisibility || isVisibleInScrollView
    }

    private func startAutomaticDownloadIfNeeded() {
        guard downloadState.shouldStartAutomaticDownload else { return }
        automaticDownloadTask?.cancel()
        automaticDownloadTask = Task {
            await workspace.loadMediaAttachment(attachment, for: message)
        }
    }

    private func cancelAutomaticDownload() {
        automaticDownloadTask?.cancel()
        automaticDownloadTask = nil
    }
}

/// Resolves a native macOS file-type icon via `UTType` and `NSWorkspace.shared.icon(for:)` (D02).
/// Used only for loaded document cards — never in place of a meaningful failed or loading state.
nonisolated enum AttachmentFileTypeIcon {
    static func contentType(mediaType: String, fileName: String) -> UTType {
        AttachmentContentType.resolve(mediaType: mediaType, fileName: fileName)
    }

    static func icon(mediaType: String, fileName: String) -> NSImage {
        NSWorkspace.shared.icon(for: contentType(mediaType: mediaType, fileName: fileName))
    }
}

struct MessageDocumentAttachmentRow: View {
    let download: MessageMediaDownload
    let attachment: MessageMediaAttachment
    let isOutgoing: Bool
    /// Opens MDK's handoff lease for this document; nil when MDK has no slot for it.
    var openHandoff: (MediaFileTransferControlFfi) async throws -> AttachmentHandoffLease? = { _ in nil }

    @State private var isOpening = false
    @State private var handoffControl: MediaFileTransferControlFfi?

    var body: some View {
        let resolvedFileName = download.fileName.nilIfBlank ?? attachment.fileName
        let resolvedMediaType = download.mediaType.nilIfBlank ?? attachment.mediaType
        // A finished document opens on click of the whole row — no trailing retry/download glyph
        // (the file is already in hand, especially for our own sends). A `Button` (not a tap
        // gesture) keeps it reachable by keyboard/VoiceOver.
        Button {
            guard !isOpening else { return }
            Task { await openAttachment() }
        } label: {
            MessageAttachmentStatusRow(
                systemImage: "doc",
                fileIcon: AttachmentFileTypeIcon.icon(mediaType: resolvedMediaType, fileName: resolvedFileName),
                title: resolvedFileName,
                detail: mediaDetail,
                isOutgoing: isOutgoing,
                isLoading: isOpening
            )
        }
        .buttonStyle(.plain)
        .help(L10n.string("Open"))
        // A copy still being written for a row that scrolled away is cancelled through its control,
        // never by cancelling the task awaiting it — that could drop a finished lease.
        .onDisappear { handoffControl?.cancel() }
    }

    private var mediaDetail: String {
        download.detailText(fallbackMediaType: attachment.mediaType, fallbackFileName: attachment.fileName)
    }

    @MainActor
    private func openAttachment() async {
        isOpening = true
        let control = MediaFileTransferControlFfi()
        handoffControl = control
        defer {
            isOpening = false
            if handoffControl === control { handoffControl = nil }
        }
        do {
            if let lease = try await openHandoff(control) {
                Self.open(lease)
                return
            }
        } catch is CancellationError {
            return
        } catch {
            // Fall through to the bytes this row already holds: the document is on screen, so the
            // host export still opens it even when MDK's copy could not be made.
        }
        await openHostExport()
    }

    /// `open` returns once LaunchServices accepts the handoff; the receiving app may still be
    /// reading the file. Release shortly after so the plaintext copy does not linger, while giving
    /// the app a window to read it. MDK wipes any copy still leased on the next launch.
    @MainActor
    private static func open(_ lease: AttachmentHandoffLease) {
        guard NSWorkspace.shared.open(lease.url) else {
            lease.release()
            return
        }
        let delay = Duration.seconds(cleanupDelaySeconds)
        Task.detached(priority: .utility) {
            try? await Task.sleep(for: delay)
            lease.release()
        }
    }

    @MainActor
    private func openHostExport() async {
        guard
            let url = await MessageMediaPlaybackFileStore.handoffFileURL(
                attachment: attachment,
                download: download
            )
        else { return }
        // Delete shortly after so we don't leave decrypted plaintext on disk, while giving the
        // app a brief window to read the bytes. The whole handoff directory goes, so anything
        // the app wrote beside the file (Archive Utility's expanded `.zip`) goes with it.
        let didOpen = NSWorkspace.shared.open(url)
        let cleanupDelay: TimeInterval = didOpen ? Self.cleanupDelaySeconds : 0
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + cleanupDelay) {
            MediaPlaybackTempStore.removeHandoff(at: url)
        }
    }

    private static let cleanupDelaySeconds: TimeInterval = 30
}

struct MessageAttachmentStatusRow: View {
    let systemImage: String
    /// Native macOS file-type icon for loaded documents (`D02`). Nil for loading, failed, or
    /// rejected rows so status glyphs are never replaced by a generic file thumbnail.
    var fileIcon: NSImage? = nil
    let title: String
    let detail: String
    let isOutgoing: Bool
    var isLoading = false
    var retryAction: (() -> Void)?

    var body: some View {
        HStack(spacing: 10) {
            if !isLoading, let fileIcon {
                Image(nsImage: fileIcon)
                    .resizable()
                    .scaledToFit()
                    .frame(width: 30, height: 30)
                    .accessibilityHidden(true)
            } else {
                ZStack {
                    Circle()
                        .fill(AttachmentRowPalette.controlFill(isOutgoing: isOutgoing))
                        .frame(width: 30, height: 30)
                    if isLoading {
                        ProgressView()
                            .controlSize(.small)
                            .tint(AttachmentRowPalette.content(isOutgoing: isOutgoing))
                    } else {
                        Image(systemName: systemImage)
                            .font(.subheadline.weight(.semibold))
                    }
                }
            }

            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.subheadline.weight(.semibold))
                    .lineLimit(1)
                    .truncationMode(.middle)
                Text(detail)
                    .font(.caption)
                    .foregroundStyle(AttachmentRowPalette.detailContent(isOutgoing: isOutgoing))
                    .lineLimit(1)
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            if let retryAction {
                Button(action: retryAction) {
                    Image(systemName: "arrow.clockwise")
                        .font(.subheadline.weight(.semibold))
                }
                .buttonStyle(.plain)
                .help(L10n.string("Retry"))
                .accessibilityLabel(L10n.string("Retry"))
            }
        }
        .attachmentRowChrome(isOutgoing: isOutgoing)
    }
}

#if DEBUG
    #Preview("Attachment rows – Polarities") {
        VStack(alignment: .leading, spacing: 12) {
            MessageAttachmentStatusRow(
                systemImage: "doc",
                fileIcon: AttachmentFileTypeIcon.icon(mediaType: "application/pdf", fileName: "architecture.pdf"),
                title: "architecture.pdf",
                detail: "2.4 MB",
                isOutgoing: false
            )
            MessageAttachmentStatusRow(
                systemImage: "doc",
                fileIcon: AttachmentFileTypeIcon.icon(mediaType: "application/pdf", fileName: "architecture.pdf"),
                title: "architecture.pdf",
                detail: "2.4 MB",
                isOutgoing: true
            )
            MessageAttachmentStatusRow(
                systemImage: "exclamationmark.triangle",
                title: "missing.zip",
                detail: L10n.string("Attachment unavailable"),
                isOutgoing: false,
                retryAction: {}
            )
            MessageAudioAttachmentPlaceholder(
                isOutgoing: true,
                accessibilityLabel: "Voice message"
            )
        }
        .padding()
        .background(WNColor.backgroundPrimary)
    }
#endif
