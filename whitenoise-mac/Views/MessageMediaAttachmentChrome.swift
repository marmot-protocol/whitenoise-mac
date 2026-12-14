import AppKit
import MarmotKit
import SwiftUI
import UniformTypeIdentifiers

extension View {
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

extension EnvironmentValues {
    /// Whether the transcript's media may download as it scrolls into view. The conversation sets
    /// it per chat; anywhere else (the media viewer, opened by a click) is unrestricted.
    @Entry var mediaAutoDownloadPolicy: MediaAutoDownloadPolicy = .unrestricted
}

extension MediaAutoDownloadPolicy {
    /// True when `message`'s media waits for a click on Download instead of loading on its own.
    func requiresManualDownload(for message: MessageItem) -> Bool {
        !allowsAutomaticDownload(senderAccountIdHex: message.senderAccountIdHex, isOutgoing: message.isOutgoing)
    }

    /// Whether `message` shows its link or Nostr event preview, which fetches from a server or
    /// relays its sender chose: only with Show Link Previews on, and never while its media is held.
    func showsPreviews(for message: MessageItem, whenEnabled enabled: Bool) -> Bool {
        enabled && !requiresManualDownload(for: message)
    }
}

private struct AutomaticMediaDownloadModifier: ViewModifier {
    @Environment(WorkspaceState.self) private var workspace
    @Environment(\.mediaAutoDownloadPolicy) private var policy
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
        // Accepting the invitation or unblocking the sender lets the media load on its own.
        .onChange(of: policy) { _, _ in
            if shouldStartForCurrentVisibility {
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
        guard downloadState.shouldStartAutomaticDownload, !policy.requiresManualDownload(for: message) else { return }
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

/// The media shell: one bubble holding the quote, then the media, then the caption — the iOS
/// client's rich-media bubble (M-197). Every part sits 6 pt in from the bubble's edge.
nonisolated enum MessageReplyMediaLayout {
    /// The gap between the bubble's edge and the media it wraps.
    static let outerInset: CGFloat = 6

    /// The wrapped media's corner radius: concentric with the bubble's, so the rim of bubble fill
    /// around the media is as thick at the corners as along the edges.
    static let innerCornerRadius = MessageBubbleShape.cornerRadius - outerInset
}

/// A message's attachments, split the way iOS's media bubble draws them: photos and videos as one
/// album, then GIFs, voice notes and files in their own rows, all inside the bubble's 6 pt shell.
struct MessageBubbleMedia {
    /// Photos and videos, drawn by `MessageVisualMediaGrid`.
    let album: [MessageMediaAttachment]
    /// GIFs, audio and files, under the album.
    let inline: [MessageMediaAttachment]

    init(_ attachments: [MessageMediaAttachment]) {
        var album: [MessageMediaAttachment] = []
        var inline: [MessageMediaAttachment] = []
        for attachment in attachments {
            switch attachment.kind {
            case .image where AttachmentGIF.isGIF(mediaType: attachment.mediaType): inline.append(attachment)
            case .image, .video: album.append(attachment)
            case .file, .audio: inline.append(attachment)
            }
        }
        self.album = album
        self.inline = inline
    }

    func isGIF(_ attachment: MessageMediaAttachment) -> Bool {
        attachment.kind == .image && AttachmentGIF.isGIF(mediaType: attachment.mediaType)
    }

    /// Whether the bubble wraps media at all, so draws even with no text.
    var fillsShell: Bool {
        !album.isEmpty || !inline.isEmpty
    }

    /// Files and nothing visual: the shell follows its widest part rather than the album's width.
    var isFilesOnly: Bool {
        album.isEmpty && !inline.isEmpty && inline.allSatisfy { $0.kind == .file }
    }

    /// The narrowest a file card gets, so a short name still reads as a card, not a chip.
    static let fileCardMinWidth: CGFloat = 200

    /// A files-only card's width, from the message's file name alone: the card's insets, symbol,
    /// gaps and the trailing slot every state reserves, around the name in the card's semibold
    /// body, between `fileCardMinWidth` and the album's width. Narrower panes still offer less,
    /// and the card then takes what it is offered.
    static func fileCardWidth(fileName: String) -> CGFloat {
        let font = NSFont.systemFont(
            ofSize: NSFont.preferredFont(forTextStyle: .body).pointSize, weight: .semibold)
        let nameWidth = (fileName as NSString).size(withAttributes: [.font: font]).width.rounded(.up)
        let chrome =
            MessageAttachmentStatusRow.horizontalPadding * 2 + MessageAttachmentStatusRow.symbolWidth
            + MessageAttachmentStatusRow.spacing * 2 + MessageAttachmentStatusRow.trailingSlotWidth
        return min(max(nameWidth + chrome, fileCardMinWidth), MessageVisualMediaGrid.width)
    }

    /// The widest a files-only shell's content grows: the album's width, as every other shell.
    var fileShellMaxWidth: CGFloat? {
        isFilesOnly ? MessageVisualMediaGrid.width : nil
    }

    /// The shell's content width: a lone photo or video at its own width, as iOS's
    /// `MessageVisualMediaBubblePresentation.contentWidth`, else the album's full width. Nil for a
    /// bubble with no media, which hugs its text.
    var shellWidth: CGFloat? {
        guard fillsShell, !isFilesOnly else { return nil }
        // Voice notes alone keep the compact player's width, a caption wrapping inside it.
        if album.isEmpty, inline.allSatisfy({ $0.kind == .audio }) {
            return MessageAudioRow<EmptyView, EmptyView>.shellContentWidth
        }
        // A GIF, file or voice note under a lone photo spans the album's width, so the photo does
        // not narrow it.
        if album.count == 1, inline.isEmpty {
            return MessageVisualMediaGrid.layout(for: album).size.width
        }
        return MessageVisualMediaGrid.width
    }
}

/// Resolves a native macOS file-type icon via `UTType` and `NSWorkspace.shared.icon(for:)` (D02),
/// for Shared Media's file list. A file in the transcript uses `AttachmentFileSymbol` instead.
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
    /// A file whose real kind can run code or differs from the declared one, waiting for the
    /// user to confirm before it goes to another app.
    @State private var pendingRiskyOpen: PendingRiskyAttachmentOpen?

    private var resolvedFileName: String { download.fileName.nilIfBlank ?? attachment.fileName }
    private var resolvedMediaType: String { download.mediaType.nilIfBlank ?? attachment.mediaType }

    var body: some View {
        // A finished document opens on click of the whole row — no trailing retry/download glyph
        // (the file is already in hand, especially for our own sends). A `Button` (not a tap
        // gesture) keeps it reachable by keyboard/VoiceOver.
        Button {
            guard !isOpening else { return }
            Task { await openAttachment() }
        } label: {
            MessageAttachmentStatusRow(
                systemImage: AttachmentFileSymbol.name(
                    mediaType: resolvedMediaType, fileName: resolvedFileName,
                    openClass: download.verification?.openClass),
                title: resolvedFileName,
                detail: mediaDetail,
                isOutgoing: isOutgoing,
                isLoading: isOpening,
                showsDisclosure: true
            )
        }
        .buttonStyle(.plain)
        .pointerStyle(.link)
        .help(L10n.string("Open"))
        // A copy still being written for a row that scrolled away is cancelled through its control,
        // never by cancelling the task awaiting it — that could drop a finished lease. A choice
        // still waiting goes as Cancel: for a host export that is what deletes the plaintext copy.
        .onDisappear {
            handoffControl?.cancel()
            if let pending = pendingRiskyOpen {
                pendingRiskyOpen = nil
                pending.cancel()
            }
        }
        .alert(
            pendingRiskyOpen?.title ?? "",
            isPresented: Binding(
                get: { pendingRiskyOpen != nil },
                set: { presented in
                    // Dismissed without a choice (Escape) counts as Cancel.
                    if !presented, let pending = pendingRiskyOpen {
                        pendingRiskyOpen = nil
                        pending.cancel()
                    }
                }
            ),
            presenting: pendingRiskyOpen
        ) { pending in
            Button(L10n.string("Open Anyway")) {
                pendingRiskyOpen = nil
                pending.open()
            }
            Button(L10n.string("Cancel"), role: .cancel) {
                pendingRiskyOpen = nil
                pending.cancel()
            }
        } message: { pending in
            Text(pending.message)
        }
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
                confirmIfRisky(
                    risk: Self.openRisk(
                        verification: lease.verification, declaredMediaType: resolvedMediaType, fileURL: lease.url),
                    open: { Self.open(lease) },
                    cancel: { lease.release() }
                )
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

    /// MDK's verdict when it judged the bytes; otherwise the extension of the file about to open.
    /// LaunchServices goes by the extension on disk, so one that can run code still asks even
    /// when MDK judged the bytes harmless.
    static func openRisk(
        verification: AttachmentVerificationFfi?, declaredMediaType: String, fileURL: URL
    ) -> AttachmentOpenRisk {
        let onDisk = AttachmentOpenSafety.assess(
            declaredMediaType: declaredMediaType, fileName: fileURL.lastPathComponent)
        guard let verification else { return onDisk }
        let verdict = AttachmentOpenSafety.assess(verification)
        if case .mayRunCode = verdict { return verdict }
        if case .mayRunCode = onDisk { return onDisk }
        return verdict
    }

    /// Opens at once when the file is harmless and is what the sender declared; otherwise asks
    /// first, naming the kind macOS will open it as.
    @MainActor
    private func confirmIfRisky(risk: AttachmentOpenRisk, open: @escaping () -> Void, cancel: @escaping () -> Void) {
        guard risk != .none else {
            open()
            return
        }
        pendingRiskyOpen = PendingRiskyAttachmentOpen(
            fileName: resolvedFileName, risk: risk, open: open, cancel: cancel)
    }

    /// `open` returns once LaunchServices accepts the handoff; the receiving app may still be
    /// reading the file. Release shortly after so the plaintext copy does not linger, while giving
    /// the app a window to read it. MDK wipes any copy still leased on the next launch.
    @MainActor
    private static func open(_ lease: AttachmentHandoffLease) {
        guard (try? FileQuarantine.markIfNeeded(lease.url)) != nil, NSWorkspace.shared.open(lease.url) else {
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
        confirmIfRisky(
            risk: Self.openRisk(
                verification: download.verification, declaredMediaType: resolvedMediaType, fileURL: url),
            open: { Self.openHostExport(url) },
            cancel: { MediaPlaybackTempStore.removeHandoff(at: url) }
        )
    }

    @MainActor
    private static func openHostExport(_ url: URL) {
        // Delete shortly after so we don't leave decrypted plaintext on disk, while giving the
        // app a brief window to read the bytes. The whole handoff directory goes, so anything
        // the app wrote beside the file (Archive Utility's expanded `.zip`) goes with it. A file
        // that could not be quarantined is not opened.
        let didOpen = (try? FileQuarantine.markIfNeeded(url)) != nil && NSWorkspace.shared.open(url)
        let cleanupDelay: TimeInterval = didOpen ? Self.cleanupDelaySeconds : 0
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + cleanupDelay) {
            MediaPlaybackTempStore.removeHandoff(at: url)
        }
    }

    private static let cleanupDelaySeconds: TimeInterval = 30
}

/// A received file held back from another app until the user confirms opening it.
struct PendingRiskyAttachmentOpen {
    let fileName: String
    let risk: AttachmentOpenRisk
    let open: () -> Void
    let cancel: () -> Void

    var title: String {
        String(format: L10n.string("Open “%@”?"), PeerDisplayText.templateFragment(fileName))
    }

    var message: String {
        switch risk {
        case .none:
            return ""
        case .mayRunCode(let actualKind):
            return String(
                format: L10n.string(
                    "This is a %@ file. Files like this can run programs or change settings on your Mac. Open it only if you trust the sender and expected this file."
                ),
                actualKind
            )
        case .archive(let actualKind):
            return String(
                format: L10n.string(
                    "This is a %@ archive. Opening it unpacks its contents, and White Noise can’t check what’s inside. Open it only if you trust the sender and expected this file."
                ),
                actualKind
            )
        case .typeMismatch(let declaredKind, let actualKind):
            return String(
                format: L10n.string(
                    "The sender said this is a %1$@ file, but its name makes it a %2$@ file, and your Mac will open it as one. Open it only if you trust the sender."
                ),
                declaredKind,
                actualKind
            )
        }
    }
}

/// A file inside the bubble, as iOS's document card: the kind's SF Symbol, the name over "PDF •
/// 1.2 MB", and at the trailing end a chevron to open it, a spinner while it loads, or Retry. A
/// 12 pt card in the bubble's own ink at 0.16 on a sent bubble and 0.09 on a received one,
/// spanning the media shell.
struct MessageAttachmentStatusRow: View {
    let systemImage: String
    let title: String
    let detail: String
    let isOutgoing: Bool
    var isLoading = false
    /// A loaded document that opens on click shows the chevron.
    var showsDisclosure = false
    var retryAction: (() -> Void)?
    /// The trailing control's glyph and tooltip: Retry, or Download where nothing loads on its own.
    var retrySystemImage = "arrow.clockwise"
    var retryHelp = L10n.string("Retry")

    static let horizontalPadding: CGFloat = 10
    static let symbolWidth: CGFloat = 24
    static let spacing: CGFloat = 8
    /// The trailing glyph's 20 × 24 slot and its 4 pt inset, reserved in every state — chevron,
    /// spinner, Retry or nothing — so a card never changes width as a file loads or lands.
    static let trailingSlotWidth: CGFloat = 24

    var body: some View {
        HStack(spacing: Self.spacing) {
            Image(systemName: systemImage)
                .font(.title2.weight(.medium))
                .frame(width: Self.symbolWidth, alignment: .leading)
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(MessageTypography.bodySemibold)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Text(detail)
                    .font(.subheadline)
                    .foregroundStyle(AttachmentRowPalette.detailContent(isOutgoing: isOutgoing))
                    .lineLimit(1)
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            Group {
                if isLoading {
                    ProgressView()
                        .controlSize(.small)
                        .tint(AttachmentRowPalette.content(isOutgoing: isOutgoing))
                } else if let retryAction {
                    Button(action: retryAction) {
                        MessageAttachmentTrailingGlyph(systemName: retrySystemImage)
                    }
                    .buttonStyle(.plain)
                    .help(retryHelp)
                    .accessibilityLabel(retryHelp)
                } else if showsDisclosure {
                    MessageAttachmentTrailingGlyph(systemName: "chevron.right")
                }
            }
            .frame(width: Self.trailingSlotWidth, alignment: .leading)
        }
        .foregroundStyle(AttachmentRowPalette.content(isOutgoing: isOutgoing))
        // Clear of the card's 12 pt corners on both sides.
        .padding(.horizontal, Self.horizontalPadding)
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            MessageBubblePolarity(isOutgoing: isOutgoing).cardFill,
            in: .rect(cornerRadius: MessageReplyMediaLayout.innerCornerRadius, style: .continuous)
        )
    }
}

/// A file card's trailing glyph, in iOS's 20 × 24 slot 4 pt in from the card's edge.
struct MessageAttachmentTrailingGlyph: View {
    let systemName: String

    var body: some View {
        Image(systemName: systemName)
            .font(.caption.weight(.semibold))
            .frame(width: 20, height: 24)
            .padding(.trailing, 4)
    }
}

/// The monochrome SF Symbol for a file's kind, by extension, as iOS's document card picks it.
nonisolated enum AttachmentFileSymbol {
    /// `openClass` is MDK's verdict on the bytes when it has judged them; it overrides the name.
    static func name(mediaType: String, fileName: String, openClass: AttachmentOpenClassFfi? = nil) -> String {
        // A file that can run code or install something says so before anyone clicks it.
        switch openClass {
        case .runsCode: return "exclamationmark.triangle"
        case .archive: return "archivebox"
        case .media, .document: break
        case nil: if AttachmentOpenSafety.isHazardous(fileName: fileName) { return "exclamationmark.triangle" }
        }
        let nameExtension = (fileName as NSString).pathExtension.lowercased()
        let ext =
            nameExtension.isEmpty
            ? AttachmentContentType.fileExtensionKind(mediaType: mediaType, fileName: fileName)?.lowercased()
            : nameExtension
        switch ext {
        case "pdf": return "doc.richtext"
        case "doc", "docx", "txt": return "doc.text"
        case "xls", "xlsx": return "tablecells"
        case "zip": return "archivebox"
        case "vcf", "vcard": return "person.crop.circle"
        default: return "doc"
        }
    }
}
