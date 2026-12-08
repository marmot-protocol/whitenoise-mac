import Foundation
import MarmotKit
import UniformTypeIdentifiers

nonisolated enum MessageMediaKind: Hashable, Sendable {
    case image
    case audio
    case video
    case file

    var systemImageName: String {
        switch self {
        case .image:
            "photo"
        case .audio:
            "waveform"
        case .video:
            "play.rectangle"
        case .file:
            "doc"
        }
    }
}

nonisolated struct MessageMediaAttachment: Identifiable, Hashable {
    let id: String
    let reference: MediaAttachmentReferenceFfi
    let rejectionKind: MediaAttachmentRejectionKindFfi?
    /// The slot MDK resolved this attachment from, when it did. Nil for references parsed locally
    /// from a record that predates FFI media resolution, which MDK holds no slot for.
    let attachmentIndex: UInt32?

    init(
        id: String,
        reference: MediaAttachmentReferenceFfi,
        rejectionKind: MediaAttachmentRejectionKindFfi? = nil,
        attachmentIndex: UInt32? = nil
    ) {
        self.id = id
        self.reference = reference
        self.rejectionKind = rejectionKind
        self.attachmentIndex = attachmentIndex
    }

    /// The original source slot MDK retains this attachment under, which is what a handoff lease
    /// opens. Nil while the message has no source id yet (an own send still going out) or when the
    /// attachment was not resolved by MDK.
    func localTarget(in message: MessageItem) -> AttachmentLocalTargetFfi? {
        guard let attachmentIndex, rejectionKind == nil, let source = message.sourceMessageIdHex else { return nil }
        return AttachmentLocalTargetFfi(
            messageIdHex: message.id, sourceMessageIdHex: source, attachmentIndex: attachmentIndex)
    }

    static func rejected(
        id: String,
        kind: MediaAttachmentRejectionKindFfi
    ) -> MessageMediaAttachment {
        MessageMediaAttachment(
            id: id,
            reference: MediaAttachmentReferenceFfi(
                locators: [],
                ciphertextSha256: "",
                plaintextSha256: "",
                nonceHex: "",
                fileName: L10n.string("Attachment"),
                mediaType: "application/octet-stream",
                version: .v2,
                sourceEpoch: 0,
                dim: nil,
                thumbhash: nil
            ),
            rejectionKind: kind
        )
    }

    var rejectionMessage: String? {
        guard let rejectionKind else { return nil }
        return rejectionKind == .unsupportedFormat
            ? L10n.string("Unsupported attachment")
            : L10n.string("Attachment couldn’t be read")
    }

    var fileName: String {
        reference.fileName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? L10n.string("Attachment")
            : reference.fileName
    }

    var mediaType: String {
        reference.mediaType.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? "application/octet-stream"
            : reference.mediaType
    }

    var kind: MessageMediaKind {
        OutgoingMediaAttachmentPolicy.kind(mediaType: mediaType, fileName: fileName)
    }

    var previewLabel: String {
        if let rejectionMessage {
            return rejectionMessage
        }
        switch kind {
        case .image:
            return L10n.string("Photo")
        case .audio:
            return L10n.string("Audio")
        case .video:
            return L10n.string("Video")
        case .file:
            return L10n.string("Attachment")
        }
    }

    static func previewText(for attachments: [MessageMediaAttachment]) -> String {
        guard let first = attachments.first else { return "" }
        if attachments.count == 1 {
            return first.previewLabel
        }
        return L10n.plural("%lld attachments", Int64(attachments.count))
    }
}

nonisolated final class DownloadedMediaPayload: @unchecked Sendable, Hashable {
    let id: String
    private let storage: Data

    init(id: String = UUID().uuidString, data: Data) {
        self.id = id
        self.storage = data
    }

    var data: Data {
        storage
    }

    var byteCount: Int {
        storage.count
    }

    static func == (lhs: DownloadedMediaPayload, rhs: DownloadedMediaPayload) -> Bool {
        lhs.id == rhs.id
    }

    func hash(into hasher: inout Hasher) {
        hasher.combine(id)
    }
}

nonisolated struct MessageMediaDownload: Hashable, Sendable {
    let payload: DownloadedMediaPayload
    let fileName: String
    let mediaType: String
    let sizeBytes: UInt64
    let sizeLabel: String
    /// Whether this download's own type and name are both set, so they alone decide the kind
    /// and the caller's fallbacks never apply.
    private let ownValuesDecideKind: Bool
    /// The file extension this download's own type and name resolve to, worked out once like
    /// `sizeLabel`: `detailText` runs on every render of a document card, and a `UTType` lookup
    /// per call costs more than the formatter it replaced. Only the extension is kept, not the
    /// localized generic word, so the card picks up a language change the next time it renders;
    /// `L10n.string` is not something SwiftUI tracks, so that render has to come from elsewhere,
    /// as it does for the row's other `L10n.string` labels.
    private let ownFileExtensionKind: String?

    init(
        payload: DownloadedMediaPayload,
        fileName: String,
        mediaType: String,
        sizeBytes: UInt64
    ) {
        self.payload = payload
        self.fileName = fileName
        self.mediaType = mediaType
        self.sizeBytes = sizeBytes
        self.sizeLabel = Self.sizeLabel(for: sizeBytes)
        self.ownValuesDecideKind = mediaType.nilIfBlank != nil && fileName.nilIfBlank != nil
        self.ownFileExtensionKind =
            ownValuesDecideKind
            ? AttachmentContentType.fileExtensionKind(mediaType: mediaType, fileName: fileName) : nil
    }

    init(
        data: Data,
        fileName: String,
        mediaType: String,
        sizeBytes: UInt64,
        payloadId: String = UUID().uuidString
    ) {
        self.init(
            payload: DownloadedMediaPayload(id: payloadId, data: data),
            fileName: fileName,
            mediaType: mediaType,
            sizeBytes: sizeBytes
        )
    }

    var data: Data {
        payload.data
    }

    /// The document card's second line. The fallbacks are the attachment's own type and name,
    /// the same ones the card's title and icon fall back to, so the label never describes a
    /// different file than the title names.
    func detailText(fallbackMediaType: String, fallbackFileName: String) -> String {
        let fileExtensionKind =
            ownValuesDecideKind
            ? ownFileExtensionKind
            : AttachmentContentType.fileExtensionKind(
                mediaType: mediaType.nilIfBlank ?? fallbackMediaType,
                fileName: fileName.nilIfBlank ?? fallbackFileName
            )
        let kind = fileExtensionKind ?? AttachmentContentType.genericKindLabel
        return "\(kind) - \(sizeLabel)"
    }

    private static func sizeLabel(for sizeBytes: UInt64) -> String {
        ByteCountFormatter.string(fromByteCount: Int64(clamping: sizeBytes), countStyle: .file)
    }
}

/// What kind of file an attachment is: its MIME type when the system knows it (never a dynamic
/// type), then its file name's extension, then `.data`. The one resolution behind both a
/// document card's icon and its kind label.
nonisolated enum AttachmentContentType {
    static func resolve(mediaType: String, fileName: String) -> UTType {
        let trimmedMediaType = mediaType.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedMediaType.isEmpty,
            let mimeType = UTType(mimeType: trimmedMediaType),
            !mimeType.isDynamic
        {
            return mimeType
        }
        let ext = URL(fileURLWithPath: fileName).pathExtension.trimmingCharacters(in: .whitespacesAndNewlines)
        if !ext.isEmpty, let extType = UTType(filenameExtension: ext) {
            return extType
        }
        return .data
    }

    /// A short, human-readable kind for a document: the file name's own extension when it is a
    /// more specific name for the declared type ("SWIFT" for `main.swift` sent as `text/plain`),
    /// else the type's preferred file extension ("PDF" for `application/pdf`), then the file
    /// name's own extension, then the generic
    /// "File", so a card never reads a MIME type such as `application/octet-stream`. Shared by
    /// the loaded and the still-downloading document card, so the label does not change when
    /// the bytes land.
    static func kindLabel(mediaType: String, fileName: String) -> String {
        fileExtensionKind(mediaType: mediaType, fileName: fileName) ?? genericKindLabel
    }

    /// Longer than this and an extension stops reading as a kind ("VERYLONGCUSTOMEXTENSION"),
    /// so the card says "File" instead.
    private static let maxKindLabelLength = 8

    static var genericKindLabel: String {
        L10n.string("File")
    }

    /// The upper-cased extension naming the file's kind, or nil when neither the type nor the
    /// name gives one. Reads the same resolved type as the card's icon. The name's extension
    /// wins only when its type conforms to that resolved type, since it is then the same kind
    /// said more precisely (`photo.jpg` reads "JPG", not "JPEG"); a name that contradicts the
    /// declared type (`x.bin` sent as `application/pdf`) never overrides it. The name's
    /// extension also covers a type with no preferred one (`public.data` for
    /// `application/octet-stream`).
    static func fileExtensionKind(mediaType: String, fileName: String) -> String? {
        let contentType = resolve(mediaType: mediaType, fileName: fileName)
        let nameExtension = (fileName as NSString).pathExtension.nilIfBlank
        let nameRefinesType =
            nameExtension.flatMap { UTType(filenameExtension: $0) }?.conforms(to: contentType) ?? false
        let ext =
            nameRefinesType
            ? nameExtension
            : contentType.preferredFilenameExtension?.nilIfBlank ?? nameExtension
        guard let ext, ext.count <= maxKindLabelLength else { return nil }
        return ext.uppercased()
    }
}

nonisolated enum MessageMediaGridPresentation {
    static let maxVisibleItems = 6

    static func visibleCount(totalCount: Int) -> Int {
        min(max(totalCount, 0), maxVisibleItems)
    }

    static func hiddenCount(totalCount: Int) -> Int {
        max(0, totalCount - maxVisibleItems)
    }

    static func rowCounts(totalCount: Int) -> [Int] {
        switch visibleCount(totalCount: totalCount) {
        case 1: [1]
        case 2: [2]
        case 3: [3]
        case 4: [2, 2]
        case 5: [3, 2]
        case 6...: [3, 3]
        default: []
        }
    }

    static func rowRanges(totalCount: Int) -> [Range<Int>] {
        var ranges: [Range<Int>] = []
        var start = 0
        for count in rowCounts(totalCount: totalCount) {
            ranges.append(start..<(start + count))
            start += count
        }
        return ranges
    }

    static func tileSide(rowCount: Int, maxWidth: CGFloat, spacing: CGFloat) -> CGFloat {
        guard rowCount > 0 else { return 1 }
        let totalSpacing = CGFloat(rowCount - 1) * spacing
        return max(1, (maxWidth - totalSpacing) / CGFloat(rowCount))
    }

    static func gridHeight(totalCount: Int, maxWidth: CGFloat, spacing: CGFloat) -> CGFloat {
        let rows = rowCounts(totalCount: totalCount)
        guard !rows.isEmpty else { return 0 }
        let tileHeights = rows.reduce(0) { partial, count in
            partial + tileSide(rowCount: count, maxWidth: maxWidth, spacing: spacing)
        }
        return tileHeights + CGFloat(rows.count - 1) * spacing
    }
}

nonisolated enum MediaDurationLabel {
    /// Stands in for a duration that is not known yet — an audio attachment still downloading,
    /// whose length only its payload can reveal. Deliberately unlocalized: it is the digits of
    /// `string(for:)` blanked out, so it has to occupy the same monospaced slot.
    static let placeholder = "--:--"

    static func string(for durationSeconds: Double) -> String {
        // The duration can be peer-derived (see MediaWaveformAnalyzer), so it may be
        // NaN, ±Infinity, negative, or larger than Int.max. The trapping Int(_:)
        // initializer would crash on non-finite or out-of-range values, so clamp the
        // floored duration into the representable range before converting.
        let total: Int
        if durationSeconds.isFinite {
            let flooredSeconds = durationSeconds.rounded(.down)
            if flooredSeconds <= 0 {
                total = 0
            } else if flooredSeconds >= Double(Int.max) {
                total = Int.max
            } else {
                total = Int(flooredSeconds)
            }
        } else {
            total = 0
        }
        let hours = total / 3_600
        let minutes = (total % 3_600) / 60
        let seconds = total % 60

        if hours > 0 {
            return "\(hours):" + String(format: "%02d:%02d", minutes, seconds)
        }
        return String(format: "%d:%02d", minutes, seconds)
    }
}

enum MediaDownloadState: Equatable {
    case idle
    case loading
    case loaded(MessageMediaDownload)
    case failed(String)

    /// The case name alone, for the public half of a download-failure log line.
    ///
    /// Spelled out rather than derived with `String(describing:)`, which would carry the associated
    /// values along with the case: `.failed`'s reason is the core's own text and `.loaded`'s payload
    /// is the file, and neither belongs in a `.public` field. A new case has to be named here, which
    /// is the point.
    var logLabel: String {
        switch self {
        case .idle: "idle"
        case .loading: "loading"
        case .loaded: "loaded"
        case .failed: "failed"
        }
    }
}
