import CoreGraphics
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

nonisolated struct MessageMediaAttachment: Identifiable, Hashable, Sendable {
    let id: String
    let reference: MediaAttachmentReferenceFfi
    let rejectionKind: MediaAttachmentRejectionKindFfi?
    /// The place of this attachment among the message's, by which MDK finds what it keeps of it. Nil for
    /// one MDK rejected, and for a file that is shown outside its message.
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
    /// opens. Nil while the message has no source id yet (an own send still going out).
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

    /// The sender's file name with bidi and control characters removed: a right-to-left
    /// override would otherwise draw `Invoice\u{202E}fdp.terminal` as `Invoicelanimret.pdf`.
    var fileName: String {
        PeerDisplayText.sanitize(reference.fileName)?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfBlank
            ?? L10n.string("Attachment")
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

/// Maps MDK's byte-verified `AttachmentKindFfi` to its canonical MIME type so previews and
/// saved files follow the verified bytes rather than a sender-declared media type.
nonisolated enum AttachmentVerificationMediaType {
    static func mimeType(for kind: AttachmentKindFfi) -> String {
        switch kind {
        case .jpeg: "image/jpeg"
        case .png: "image/png"
        case .gif: "image/gif"
        case .webp: "image/webp"
        case .heic: "image/heic"
        case .avif: "image/avif"
        case .mp4: "video/mp4"
        case .m4a: "audio/mp4"
        case .mp3: "audio/mpeg"
        case .ogg: "audio/ogg"
        case .wave: "audio/wav"
        case .pdf: "application/pdf"
        case .plainText: "text/plain"
        case .zip: "application/zip"
        case .apk: "application/vnd.android.package-archive"
        case .executable, .unknown: "application/octet-stream"
        @unknown default: "application/octet-stream"
        }
    }
}

nonisolated struct MessageMediaDownload: Hashable, Sendable {
    let payload: DownloadedMediaPayload
    let fileName: String
    let mediaType: String
    let sizeBytes: UInt64
    let sizeLabel: String
    /// MDK's byte-verified kind, open class, declaration match, and sender-declared type when
    /// downloaded through `downloadMedia`, or `nil` for locally cached / outgoing copies.
    let verifiedKind: AttachmentKindFfi?
    let verifiedOpenClass: AttachmentOpenClassFfi?
    let verifiedDeclaredMatch: AttachmentDeclaredMatchFfi?
    let declaredMediaType: String?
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
        sizeBytes: UInt64,
        verifiedKind: AttachmentKindFfi? = nil,
        verifiedOpenClass: AttachmentOpenClassFfi? = nil,
        verifiedDeclaredMatch: AttachmentDeclaredMatchFfi? = nil,
        declaredMediaType: String? = nil
    ) {
        self.payload = payload
        // As `MessageMediaAttachment.fileName`: a peer's name, without bidi or control characters.
        self.fileName = PeerDisplayText.sanitize(fileName)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        self.mediaType = mediaType
        self.sizeBytes = sizeBytes
        self.sizeLabel = Self.sizeLabel(for: sizeBytes)
        self.verifiedKind = verifiedKind
        self.verifiedOpenClass = verifiedOpenClass
        self.verifiedDeclaredMatch = verifiedDeclaredMatch
        self.declaredMediaType = declaredMediaType
        self.ownValuesDecideKind = mediaType.nilIfBlank != nil && self.fileName.nilIfBlank != nil
        self.ownFileExtensionKind =
            ownValuesDecideKind
            ? AttachmentContentType.fileExtensionKind(mediaType: mediaType, fileName: self.fileName) : nil
    }

    var verification: AttachmentVerificationFfi? {
        guard let verifiedKind, let verifiedOpenClass, let verifiedDeclaredMatch else { return nil }
        return AttachmentVerificationFfi(
            kind: verifiedKind,
            declaredMediaType: declaredMediaType ?? mediaType,
            declaredMatch: verifiedDeclaredMatch,
            openClass: verifiedOpenClass,
            fileName: fileName
        )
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
        return "\(kind) • \(sizeLabel)"
    }

    private static func sizeLabel(for sizeBytes: UInt64) -> String {
        ByteCountFormatter.string(fromByteCount: Int64(clamping: sizeBytes), countStyle: .file)
    }
}

/// What kind of file an attachment is, as macOS will treat it: its file name's extension when
/// the system knows it (never a dynamic type), then its declared MIME type, then `.data`. The
/// sender chooses both and nothing checks one against the other, but LaunchServices opens a file
/// by its extension, so the card must describe the extension (`x.terminal` declared as
/// `application/pdf` reads "TERMINAL", not "PDF"). The one resolution behind both a document
/// card's icon and its kind label.
nonisolated enum AttachmentContentType {
    static func resolve(mediaType: String, fileName: String) -> UTType {
        let ext = (fileName as NSString).pathExtension.trimmingCharacters(in: .whitespacesAndNewlines)
        if !ext.isEmpty, let extType = UTType(filenameExtension: ext), !extType.isDynamic {
            return extType
        }
        let trimmedMediaType = mediaType.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedMediaType.isEmpty,
            let mimeType = UTType(mimeType: trimmedMediaType),
            !mimeType.isDynamic
        {
            return mimeType
        }
        if !ext.isEmpty, let extType = UTType(filenameExtension: ext) {
            return extType
        }
        return .data
    }

    /// A short, human-readable kind for a document: the file name's own extension, which is what
    /// macOS opens it by ("SWIFT" for `main.swift` sent as `text/plain`, "TERMINAL" for
    /// `x.terminal` sent as `application/pdf`), else the declared type's preferred file extension
    /// ("PDF" for a nameless `application/pdf`), then the generic "File", so a card never reads a
    /// MIME type such as `application/octet-stream`. Shared by the loaded and the
    /// still-downloading document card, so the label does not change when the bytes land.
    static func kindLabel(mediaType: String, fileName: String) -> String {
        fileExtensionKind(mediaType: mediaType, fileName: fileName) ?? genericKindLabel
    }

    /// Longer than this and an extension stops reading as a kind ("VERYLONGCUSTOMEXTENSION"),
    /// so the card says "File" instead.
    private static let maxKindLabelLength = 8

    static var genericKindLabel: String {
        L10n.string("File")
    }

    /// The upper-cased extension naming the file's kind, or nil when neither the name nor the
    /// type gives one. The name's own extension always wins (`photo.jpg` reads "JPG", and
    /// `x.bin` sent as `application/pdf` reads "BIN"): it is what decides which app opens the
    /// file. Only a name with no extension falls back to the declared type's preferred one.
    static func fileExtensionKind(mediaType: String, fileName: String) -> String? {
        let ext =
            (fileName as NSString).pathExtension.trimmingCharacters(in: .whitespacesAndNewlines).nilIfBlank
            ?? resolve(mediaType: mediaType, fileName: fileName).preferredFilenameExtension?.nilIfBlank
        guard let ext, ext.count <= maxKindLabelLength else { return nil }
        return ext.uppercased()
    }
}

/// Where each visible tile of a message's photo/video album sits, in the album's own coordinates.
nonisolated struct MessageMediaGridLayout: Equatable {
    let size: CGSize
    let frames: [CGRect]
    /// Attachments past the last tile, counted on it as "+N".
    let overflowCount: Int
}

/// The album geometry of the iOS client's `MessageMediaGridPresentation`, at the Mac's width: its
/// 256 pt reference frames are thirds and halves of the width less fixed seams, so they are
/// computed here from the width rather than scaled, which keeps the seams a crisp 2 pt at 360 pt
/// where scaling would widen them to 2.81. iOS stops at five; a Mac album goes on to three over
/// three, with "+N" on the sixth tile. Pure, so a row's height follows from the message alone.
nonisolated enum MessageMediaGridPresentation {
    static let maxVisibleItems = 6
    /// The gap between tiles (iOS: 2 pt at its 256 pt reference width).
    static let seam: CGFloat = 2
    /// A lone image is never narrower than this (iOS: `min(192, extent)`).
    static let singleItemMinimumWidth: CGFloat = 192

    static func visibleCount(totalCount: Int) -> Int {
        min(max(totalCount, 0), maxVisibleItems)
    }

    static func hiddenCount(totalCount: Int) -> Int {
        max(0, totalCount - maxVisibleItems)
    }

    /// 1: the image's own shape (a square without dimensions); 2: side by side; 3: one large tile
    /// beside two stacked; 4: two by two; 5: two over three; 6 or more: three over three.
    /// `singleItemFillsWidth` is for a lone image over other rows, which set the bubble's width.
    static func layout(
        totalCount: Int, width: CGFloat, seam: CGFloat = seam, singleItemDim: String? = nil,
        singleItemFillsWidth: Bool = false
    ) -> MessageMediaGridLayout {
        let width = max(1, width)
        let half = (width - seam) / 2
        let third = (width - 2 * seam) / 3
        func row(y: CGFloat, count: Int, side: CGFloat) -> [CGRect] {
            (0..<count).map { CGRect(x: CGFloat($0) * (side + seam), y: y, width: side, height: side) }
        }
        let frames: [CGRect]
        switch visibleCount(totalCount: totalCount) {
        case 0:
            frames = []
        case 1:
            let size =
                singleItemFillsWidth
                ? singleItemFillingSize(width: width, dim: singleItemDim)
                : singleItemSize(width: width, dim: singleItemDim)
            frames = [CGRect(origin: .zero, size: size)]
        case 2:
            frames = row(y: 0, count: 2, side: half)
        case 3:
            let large = 2 * third + seam
            frames = [
                CGRect(x: 0, y: 0, width: large, height: large),
                CGRect(x: large + seam, y: 0, width: third, height: third),
                CGRect(x: large + seam, y: third + seam, width: third, height: third),
            ]
        case 4:
            frames = row(y: 0, count: 2, side: half) + row(y: half + seam, count: 2, side: half)
        case 5:
            frames = row(y: 0, count: 2, side: half) + row(y: half + seam, count: 3, side: third)
        default:
            frames = row(y: 0, count: 3, side: third) + row(y: third + seam, count: 3, side: third)
        }
        return MessageMediaGridLayout(
            size: CGSize(
                width: frames.map(\.maxX).max() ?? 0,
                height: frames.map(\.maxY).max() ?? 0
            ),
            frames: frames,
            overflowCount: hiddenCount(totalCount: totalCount)
        )
    }

    /// A lone image or video in its own proportions, as iOS's
    /// `MessageVisualMediaBubblePresentation.displaySize`: the aspect clamped to 0.35…2.857, no
    /// narrower than `singleItemMinimumWidth`, and a small source not blown up past that floor.
    /// `dim` is the reference's `WIDTHxHEIGHT`; without a usable one the tile is square.
    static func singleItemSize(width: CGFloat, dim: String?) -> CGSize {
        let extent = max(1, width)
        guard let source = sourceSize(dim: dim) else { return CGSize(width: extent, height: extent) }

        let ratio = clampedAspect(of: source)
        let minimumWidth = min(singleItemMinimumWidth, extent)
        var tileWidth = max(minimumWidth, min(extent, extent * ratio))
        var tileHeight = min(extent, extent / ratio)
        let shortSide = min(tileWidth, tileHeight)
        if shortSide > minimumWidth, shortSide > min(source.width, source.height) {
            let scale = minimumWidth / shortSide
            tileWidth *= scale
            tileHeight *= scale
        }
        return CGSize(width: max(1, tileWidth.rounded()), height: max(1, tileHeight.rounded()))
    }

    /// A lone image or video that shares its bubble with a file, GIF or voice note: always the full
    /// width, so no bubble fill shows beside it, and as tall as its aspect asks up to a square. A
    /// portrait is cropped to that square, as in an album.
    static func singleItemFillingSize(width: CGFloat, dim: String?) -> CGSize {
        let extent = max(1, width)
        guard let source = sourceSize(dim: dim) else { return CGSize(width: extent, height: extent) }
        return CGSize(width: extent, height: max(1, min(extent, extent / clampedAspect(of: source)).rounded()))
    }

    /// A reference's `WIDTHxHEIGHT`, or nil when it is missing or unusable.
    private static func sourceSize(dim: String?) -> CGSize? {
        let parts = dim?.lowercased().split(separator: "x", maxSplits: 1, omittingEmptySubsequences: false)
        guard let parts, parts.count == 2,
            let width = Double(parts[0].trimmingCharacters(in: .whitespaces)),
            let height = Double(parts[1].trimmingCharacters(in: .whitespaces)),
            width.isFinite, height.isFinite, width > 0, height > 0
        else { return nil }
        return CGSize(width: width, height: height)
    }

    private static func clampedAspect(of source: CGSize) -> CGFloat {
        min(1 / 0.35, max(0.35, source.width / source.height))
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
