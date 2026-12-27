import AppKit
import ImageIO
import SwiftUI
import UniformTypeIdentifiers

/// The files staged for the next message, followed by any the last selection refused. A refused
/// file stays in line with the ones that made it, as a failed tile, until the user dismisses it,
/// stages again, or sends.
struct PendingMediaDraftStrip: View {
    let attachments: [PendingMediaAttachment]
    let isSending: Bool
    let onRemove: (PendingMediaAttachment.ID) -> Void
    var rejections: [ComposerAttachmentRejections.Item] = []
    var onDismissRejection: (ComposerAttachmentRejections.Item.ID) -> Void = { _ in }

    private let tileSize = CGSize(width: 74, height: 74)

    var body: some View {
        ScrollView(.horizontal) {
            // Tiles stand as far apart as the strip stands from the field's edge.
            HStack(spacing: ComposerFieldLayout.innerInset) {
                ForEach(attachments) { attachment in
                    ZStack(alignment: .topTrailing) {
                        PendingMediaDraftTile(
                            attachment: attachment,
                            tileSize: tileSize
                        )

                        if !isSending {
                            PendingMediaDraftRemoveButton(help: L10n.string("Remove attachment")) {
                                onRemove(attachment.id)
                            }
                        }
                    }
                }

                ForEach(rejections) { item in
                    ZStack(alignment: .topTrailing) {
                        RejectedAttachmentTile(rejection: item.rejection, tileSize: tileSize)
                        PendingMediaDraftRemoveButton(help: L10n.string("Dismiss"), isDestructive: true) {
                            onDismissRejection(item.id)
                        }
                    }
                }
            }
            .padding(.horizontal, 2)
            .padding(.top, 4)
            .padding(.bottom, 2)
        }
        .scrollIndicators(.automatic)
    }
}

/// The small disc inside a strip tile's top-trailing corner that takes it out of the draft. Kept
/// within the tile so it never clips against the field's edge or touches the next tile. A refused
/// file's tile wears it red, matching the tile it dismisses.
private struct PendingMediaDraftRemoveButton: View {
    let help: String
    var isDestructive = false
    let action: () -> Void

    var body: some View {
        ComposerDismissDisc(
            help: help,
            style: isDestructive ? .destructive : .standard,
            hitSize: PendingMediaDraftTileMetrics.cornerControlSize,
            action: action
        )
        .padding(PendingMediaDraftTileMetrics.cornerControlInset)
    }
}

/// The composer's one ✕ (M-182, M-188): a 16 pt disc of translucent white with no outline, inside
/// a larger click area, on the staged attachments and the reply card alike.
struct ComposerDismissDisc: View {
    enum Style {
        /// Translucent white with a gray glyph in Light; in Dark a near-opaque gray with a light glyph,
        /// since translucent white vanishes over a bright photo.
        case standard
        /// A refused file's red.
        case destructive
    }

    static let discSize: CGFloat = 16

    let help: String
    var style: Style = .standard
    /// The click area around the disc.
    var hitSize: CGFloat = 20
    var keyboardShortcut: KeyboardShortcut?
    let action: () -> Void

    @Environment(\.colorScheme) private var colorScheme

    private var glyphStyle: Color {
        switch style {
        case .destructive: WNColor.fillContentQuaternary
        case .standard: colorScheme == .dark ? Color.white.opacity(0.9) : Color.secondary
        }
    }

    var body: some View {
        Button(action: action) {
            Image(systemName: "xmark")
                .font(.system(size: 8, weight: .bold))
                .foregroundStyle(glyphStyle)
                .frame(width: Self.discSize, height: Self.discSize)
                .background {
                    switch style {
                    case .destructive:
                        Circle().fill(WNColor.fillDestructive)
                    case .standard:
                        Circle().fill(
                            colorScheme == .dark ? Color(white: 0.32, opacity: 0.9) : Color.white.opacity(0.85))
                    }
                }
                .frame(width: hitSize, height: hitSize)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .keyboardShortcut(keyboardShortcut)
        .help(help)
        .accessibilityLabel(help)
    }
}

#Preview("Composer dismiss disc") {
    HStack(spacing: 12) {
        ComposerDismissDisc(help: "Remove attachment") {}
        ComposerDismissDisc(help: "Dismiss", style: .destructive) {}
        ComposerDismissDisc(help: "Cancel reply", hitSize: 28) {}
    }
    .padding()
}

/// The size and inset of a draft tile's corner control (Remove, top trailing).
enum PendingMediaDraftTileMetrics {
    static let cornerControlSize: CGFloat = 20
    /// Puts the 16 pt disc 4 pt from the tile's top and trailing edges, the tile's own inset in the
    /// field.
    static let cornerControlInset: CGFloat =
        ComposerFieldLayout.innerInset - (cornerControlSize - ComposerDismissDisc.discSize) / 2
}

struct PendingMediaDraftTile: View {
    let attachment: PendingMediaAttachment
    let tileSize: CGSize

    var body: some View {
        Group {
            switch attachment.kind {
            case .image:
                PendingMediaImagePreview(attachment: attachment, tileSize: tileSize)
            case .audio, .video, .file:
                PendingMediaFilePreview(attachment: attachment)
            }
        }
        .frame(width: tileSize.width, height: tileSize.height)
        // One surface for every kind: a photo covers the fill edge to edge, while a file or a
        // recording sits on it, and the same hairline outlines both. A system fill, not the
        // white media-chrome wash, so a tile reads as a tile on the field's glass.
        .background {
            RoundedRectangle(cornerRadius: ComposerFieldLayout.innerCornerRadius, style: .continuous)
                .fill(Color(nsColor: .quaternarySystemFill))
        }
        .overlay {
            RoundedRectangle(cornerRadius: ComposerFieldLayout.innerCornerRadius, style: .continuous)
                .strokeBorder(Color(nsColor: .separatorColor), lineWidth: 0.5)
        }
        .clipShape(RoundedRectangle(cornerRadius: ComposerFieldLayout.innerCornerRadius, style: .continuous))
        // Thumbnails can look alike and a long name is cut short on the tile.
        .help(attachment.fileName)
    }
}

private struct PendingMediaImagePreview: View {
    let attachment: PendingMediaAttachment
    let tileSize: CGSize

    @State private var decodedImagePreview: NSImage?
    @State private var decodedImageTaskID: String?

    var body: some View {
        Group {
            if let image = decodedImagePreview {
                AttachmentGIFPlayback(
                    contentID: attachment.id.uuidString,
                    data: AttachmentGIF.isGIF(mediaType: attachment.mediaType) ? attachment.data : nil,
                    isActive: true
                ) { frame in
                    (frame ?? Image(nsImage: image))
                        .resizable()
                        .scaledToFill()
                        .accessibilityLabel(attachment.fileName)
                }
            } else {
                Image(systemName: attachment.kind.systemImageName)
                    .font(.title3)
                    .foregroundStyle(.secondary)
            }
        }
        .task(id: imagePreviewTaskID) {
            await loadImagePreview()
        }
    }

    private var imagePreviewTaskID: String {
        "\(attachment.id.uuidString)|\(attachment.data.count)|\(Int(imagePreviewMaxPixelSize))"
    }

    private var imagePreviewMaxPixelSize: CGFloat {
        ceil(max(tileSize.width, tileSize.height) * 2)
    }

    @MainActor
    private func loadImagePreview() async {
        let taskID = imagePreviewTaskID
        if decodedImageTaskID == taskID {
            return
        }

        decodedImageTaskID = taskID
        decodedImagePreview = nil

        let data = attachment.data
        let maxPixelSize = imagePreviewMaxPixelSize
        let decoded = await Task.detached(priority: .utility) {
            PendingMediaDraftThumbnailDecoder.image(from: data, maxPixelSize: maxPixelSize)
        }.value

        guard decodedImageTaskID == taskID else { return }
        decodedImagePreview = decoded
    }
}

/// A file, video or recording as an icon tile: the document's own icon (or the kind's symbol)
/// centred in the space above its name, with the size, or a recording's duration, under the name.
private struct PendingMediaFilePreview: View {
    let attachment: PendingMediaAttachment

    private var systemFileIcon: NSImage? {
        guard attachment.kind == .file else { return nil }
        let ext = (attachment.fileName as NSString).pathExtension
        guard
            let type = UTType(mimeType: attachment.mediaType)
                ?? (ext.isEmpty ? nil : UTType(filenameExtension: ext))
        else { return nil }
        return NSWorkspace.shared.icon(for: type)
    }

    private var detail: String {
        if attachment.kind == .audio {
            return attachment.durationLabel ?? attachment.sizeLabel
        }
        return Int64(attachment.data.count).formatted(.byteCount(style: .file))
    }

    /// Large enough to recognise the document type at a glance, small enough that with
    /// `iconTopClearance` the artwork stays clear of Remove and the status badge in the corners.
    private static let iconSize: CGFloat = 27
    private static let iconTopClearance: CGFloat = 6

    var body: some View {
        VStack(spacing: 2) {
            Group {
                if let systemFileIcon {
                    Image(nsImage: systemFileIcon)
                        .resizable()
                        .scaledToFit()
                        .frame(width: Self.iconSize, height: Self.iconSize)
                } else {
                    Image(systemName: attachment.kind.systemImageName)
                        .font(.system(size: 24))
                        .foregroundStyle(.secondary)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .padding(.top, Self.iconTopClearance)
            .accessibilityHidden(true)

            VStack(spacing: 1) {
                Text(attachment.fileName)
                    .font(.caption2)
                    .foregroundStyle(WNColor.textPrimary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Text(detail)
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.horizontal, 6)
        .padding(.top, 2)
        .padding(.bottom, 6)
        .frame(maxHeight: .infinity)
    }
}

#Preview("Pending media draft strip") {
    let pdf = PendingMediaAttachment(
        id: UUID(),
        fileName: "Quarterly-Report.pdf",
        mediaType: "application/pdf",
        data: Data(repeating: 0, count: 4096),
        dim: nil
    )
    let video = PendingMediaAttachment(
        id: UUID(),
        fileName: "clip.mp4",
        mediaType: "video/mp4",
        data: Data(repeating: 0, count: 8192),
        dim: nil
    )
    PendingMediaDraftStrip(
        attachments: [pdf, video],
        isSending: false,
        onRemove: { _ in },
        rejections: [
            ComposerAttachmentRejections.Item(
                id: UUID(),
                rejection: AttachmentRejection(source: .file(name: "archive.dmg"), reason: .unsupportedType)
            )
        ]
    )
    .padding()
    .frame(width: 420)
}

nonisolated enum PendingMediaDraftThumbnailDecoder {
    static func image(from data: Data, maxPixelSize: CGFloat) -> NSImage? {
        let sourceOptions = [kCGImageSourceShouldCache: false] as CFDictionary
        guard let source = CGImageSourceCreateWithData(data as CFData, sourceOptions) else {
            return nil
        }
        let options =
            [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceShouldCacheImmediately: true,
                kCGImageSourceThumbnailMaxPixelSize: Int(max(1, maxPixelSize)),
            ] as CFDictionary
        guard let cgImage = CGImageSourceCreateThumbnailAtIndex(source, 0, options) else {
            return nil
        }
        return DownsampledImageSizing.image(fromDownsampled: cgImage)
    }
}
