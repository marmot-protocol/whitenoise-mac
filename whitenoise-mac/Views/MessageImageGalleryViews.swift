import AppKit
import SwiftUI

extension EnvironmentValues { @Entry var initialImageZoom: ImageZoomState? = nil }

struct MessageImageGalleryOverlay: View {
    @Environment(\.initialImageZoom) private var initialZoom
    @Environment(WorkspaceState.self) private var workspace
    @Environment(\.mediaDownloadNotices) private var mediaDownloadNotices
    let presentation: MessageImageGalleryPresentation
    let onClose: () -> Void
    @State private var selectedIndex: Int
    @State private var zoom = ImageZoomState()

    init(presentation: MessageImageGalleryPresentation, onClose: @escaping () -> Void) {
        self.presentation = presentation
        self.onClose = onClose
        _selectedIndex = State(initialValue: presentation.initialIndex)
    }

    private var selectedAttachment: MessageMediaAttachment {
        presentation.imageAttachments[min(max(0, selectedIndex), presentation.imageAttachments.count - 1)]
    }

    private var canNavigate: Bool {
        presentation.imageAttachments.count > 1
    }

    var body: some View {
        // Re-resolve the selected attachment's ignored state store after a manual cache clear.
        let _ = workspace.mediaCacheGeneration
        GeometryReader { geometry in
            ZStack {
                // The full-bleed viewer backdrop. `shadow` is the palette's black — the only pure
                // black it defines, and black in both appearances — held at viewer strength rather
                // than `overlayTertiary`'s 50%, which would leave the transcript legible behind the
                // photo.
                WNColor.shadow.opacity(0.92)
                    .onTapGesture(perform: onClose)

                imageContent
                    .frame(
                        maxWidth: max(1, geometry.size.width - 104),
                        maxHeight: max(1, geometry.size.height - 120)
                    )

                VStack {
                    HStack(spacing: 12) {
                        Text(selectedAttachment.fileName)
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(WNColor.fillContentQuaternary)
                            .lineLimit(1)

                        Spacer()

                        if canNavigate {
                            Text(verbatim: "\(selectedIndex + 1) / \(presentation.imageAttachments.count)")
                                .font(.caption.weight(.semibold).monospacedDigit())
                                .foregroundStyle(WNColor.fillContentQuaternary.opacity(0.72))
                        }

                        // Downloads the photo on screen, not the whole message: the bubble's own
                        // action is the one that takes every attachment.
                        if let download = MessageMediaDownloadAction(
                            message: presentation.message,
                            attachments: [selectedAttachment],
                            workspace: workspace,
                            notices: mediaDownloadNotices
                        ) {
                            Button(action: download.perform) {
                                Group {
                                    if download.isInFlight {
                                        ProgressView()
                                            .controlSize(.small)
                                            .tint(WNColor.fillContentQuaternary)
                                    } else {
                                        Image(systemName: "square.and.arrow.down")
                                            .font(.body.weight(.semibold))
                                    }
                                }
                                .frame(width: 34, height: 34)
                                .background(
                                    WNColor.fillContentQuaternary.opacity(0.14), in: Circle())
                            }
                            .buttonStyle(.plain)
                            .foregroundStyle(WNColor.fillContentQuaternary)
                            .disabled(download.isInFlight)
                            .help(download.title)
                            .accessibilityLabel(download.title)
                        }

                        Button(action: onClose) {
                            Image(systemName: "xmark")
                                .font(.body.weight(.semibold))
                                .frame(width: 34, height: 34)
                                .background(
                                    WNColor.fillContentQuaternary.opacity(0.14), in: Circle())
                        }
                        .buttonStyle(.plain)
                        .foregroundStyle(WNColor.fillContentQuaternary)
                        .help(L10n.string("Close"))
                        .accessibilityLabel(L10n.string("Close"))
                    }
                    .padding(.horizontal, 22)
                    .padding(.top, 18)

                    Spacer()
                }

                if canNavigate {
                    HStack {
                        navigationButton(
                            systemName: "chevron.left",
                            accessibilityLabel: L10n.string("Previous image"),
                            isEnabled: selectedIndex > 0 && !zoom.isZoomed
                        ) {
                            selectedIndex = max(0, selectedIndex - 1)
                        }
                        .keyboardShortcut(.leftArrow, modifiers: [])

                        Spacer()

                        navigationButton(
                            systemName: "chevron.right",
                            accessibilityLabel: L10n.string("Next image"),
                            isEnabled: selectedIndex < presentation.imageAttachments.count - 1
                                && !zoom.isZoomed
                        ) {
                            selectedIndex = min(presentation.imageAttachments.count - 1, selectedIndex + 1)
                        }
                        .keyboardShortcut(.rightArrow, modifiers: [])
                    }
                    .padding(.horizontal, 22)
                }
            }
        }
        .onExitCommand(perform: onClose)
        // Paging out of a magnified photo would drop the next one in at someone else's
        // zoom, so each image starts fitted. Flutter suppresses paging entirely while
        // zoomed; the chevrons above disable for the same reason.
        .onAppear { if let initialZoom { zoom = initialZoom } }
        .onChange(of: selectedIndex) { zoom.reset() }
    }

    @ViewBuilder
    private var imageContent: some View {
        MessageImageGalleryContent(
            downloadState: workspace.mediaDownloadStateStore(for: presentation.message, attachment: selectedAttachment),
            message: presentation.message,
            attachment: selectedAttachment,
            zoom: $zoom
        )
    }

    private func navigationButton(
        systemName: String,
        accessibilityLabel: String,
        isEnabled: Bool,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Image(systemName: systemName)
                .font(.title.weight(.semibold))
                .frame(width: 54, height: 54)
                .background(
                    WNColor.fillContentQuaternary.opacity(isEnabled ? 0.16 : 0.06), in: Circle())
        }
        .buttonStyle(.plain)
        .foregroundStyle(WNColor.fillContentQuaternary.opacity(isEnabled ? 0.96 : 0.28))
        .disabled(!isEnabled)
        .help(accessibilityLabel)
        .accessibilityLabel(accessibilityLabel)
    }
}

struct MessageImageGalleryContent: View {
    @Environment(WorkspaceState.self) private var workspace
    @Environment(\.mediaAutoDownloadPolicy) private var autoDownloadPolicy
    let downloadState: MediaDownloadStateStore
    let message: MessageItem
    let attachment: MessageMediaAttachment
    @Binding var zoom: ImageZoomState

    var body: some View {
        Group {
            switch downloadState.state {
            case .idle where autoDownloadPolicy.isLockdownModeEnabled:
                Button {
                    Task { await workspace.loadMediaAttachment(attachment, for: message) }
                } label: {
                    Label(L10n.string("Download"), systemImage: "arrow.down.circle")
                }
                .wnSecondaryButtonStyle()
                .foregroundStyle(WNColor.fillContentQuaternary)
                .accessibilityIdentifier("gallery.lockdownDownloadButton")
            case .idle, .loading:
                ProgressView()
                    .controlSize(.regular)
                    .tint(WNColor.fillContentQuaternary)
            case .failed:
                VStack(spacing: 10) {
                    Image(systemName: "exclamationmark.triangle")
                        .font(.title3)
                    Text(L10n.string("Image unavailable"))
                        .font(.subheadline.weight(.semibold))
                    Button {
                        Task { await workspace.loadMediaAttachment(attachment, for: message) }
                    } label: {
                        Label(L10n.string("Retry"), systemImage: "arrow.clockwise")
                    }
                    .wnSecondaryButtonStyle()
                }
                .foregroundStyle(WNColor.fillContentQuaternary)
            case .loaded(let download):
                DownsampledMessageGalleryImage(download: download, attachment: attachment, zoom: $zoom)
            }
        }
        .autoDownloadMediaAttachment(
            downloadState,
            attachment: attachment,
            message: message,
            requiresScrollVisibility: false
        )
        // Paging inside an explicitly opened gallery is a user-initiated view, so allow image
        // acquisition even when transcript automatic downloads are turned off.
        .environment(\.mediaAutoDownloadPolicy, autoDownloadPolicy.allowingAllCategories)
    }
}

struct DownsampledMessageGalleryImage: View {
    let download: MessageMediaDownload
    let attachment: MessageMediaAttachment
    @Binding var zoom: ImageZoomState

    var body: some View {
        ZoomableMediaImage(
            payload: download.payload,
            zoom: $zoom,
            accessibilityLabel: attachment.fileName
        ) {
            Text(L10n.string("Image unavailable"))
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(WNColor.fillContentQuaternary)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
}
