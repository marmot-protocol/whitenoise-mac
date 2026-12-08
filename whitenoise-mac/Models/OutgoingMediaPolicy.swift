import AppKit
import Foundation
import MarmotKit
import UniformTypeIdentifiers

nonisolated enum OutgoingMediaAttachmentPolicy {
    /// Recognizes a draft attachment as audio recorded in this composer.
    ///
    /// A persisted draft crosses the FFI boundary as a plain media record with no "recorded
    /// here" flag, so a restored recording is identified by the exact name
    /// `MediaPlaybackTempStore.prepareVoiceRecordingFile` gave it — `voice-<UUID>.m4a`.
    /// Requiring the UUID stem keeps a user's own `voice-notes.m4a` an ordinary attachment.
    static func isVoiceRecordingFileName(_ fileName: String, mediaType: String) -> Bool {
        guard supportedAudioMediaTypes.contains(mediaType.lowercased()) else { return false }
        let name = fileName.lowercased()
        guard name.hasSuffix(".m4a") else { return false }
        let stem = name.dropLast(".m4a".count)
        guard stem.hasPrefix("voice-") else { return false }
        return UUID(uuidString: String(stem.dropFirst("voice-".count))) != nil
    }

    static let supportedAudioMediaTypes: Set<String> = [
        "audio/aac",
        "audio/mp4",
        "audio/mpeg",
        "audio/wav",
        "audio/x-m4a",
        "audio/x-wav",
    ]

    static let supportedVideoMediaTypes: Set<String> = [
        "video/mp4",
        "video/quicktime",
    ]

    static let supportedDocumentMediaTypes: Set<String> = [
        "application/json",
        "application/msword",
        "application/pdf",
        "application/rtf",
        "application/vnd.ms-excel",
        "application/vnd.ms-powerpoint",
        "application/vnd.openxmlformats-officedocument.presentationml.presentation",
        "application/vnd.openxmlformats-officedocument.spreadsheetml.sheet",
        "application/vnd.openxmlformats-officedocument.wordprocessingml.document",
        "application/x-yaml",
        "application/x-zip-compressed",
        "application/xml",
        "application/yaml",
        "application/zip",
        "text/csv",
        "text/html",
        "text/json",
        "text/markdown",
        "text/plain",
        "text/rtf",
        "text/x-markdown",
        "text/x-yaml",
        "text/xml",
        "text/yaml",
    ]

    static let supportedDocumentExtensions: Set<String> = [
        "csv",
        "doc",
        "docx",
        "htm",
        "html",
        "json",
        "markdown",
        "md",
        "pdf",
        "ppt",
        "pptx",
        "rtf",
        "txt",
        "xls",
        "xlsx",
        "xml",
        "yaml",
        "yml",
        "zip",
    ]

    static let fileImporterAllowedTypes: [UTType] = {
        var types: [UTType] = [.image, .movie, .audio, .pdf, .plainText, .rtf, .commaSeparatedText, .json]
        for ext in supportedDocumentExtensions.sorted() {
            if let type = UTType(filenameExtension: ext), !types.contains(type) {
                types.append(type)
            }
        }
        return types
    }()

    static func canonicalMediaType(_ mediaType: String) -> String {
        let base =
            mediaType
            .split(separator: ";", maxSplits: 1, omittingEmptySubsequences: false)
            .first
            .map(String.init) ?? mediaType
        let canonical = base.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return canonical == "image/jpg" ? "image/jpeg" : canonical
    }

    static func isDecodableImageMediaType(_ mediaType: String) -> Bool {
        let canonical = canonicalMediaType(mediaType)
        guard canonical.hasPrefix("image/") else { return false }
        return canonical != "image/svg+xml"
    }

    static func isSupported(mediaType: String, fileName: String? = nil) -> Bool {
        let canonical = canonicalMediaType(mediaType)
        if isDecodableImageMediaType(canonical) { return true }
        if supportedVideoMediaTypes.contains(canonical) { return true }
        if supportedAudioMediaTypes.contains(canonical) { return true }
        if supportedDocumentMediaTypes.contains(canonical) { return true }
        if let fileName {
            // `pathExtension`, as in `fileExtension(for:fileName:)`: `README` has no extension.
            let fileExtension = (fileName as NSString).pathExtension
            return supportedDocumentExtensions.contains(fileExtension.lowercased())
        }
        return false
    }

    static func mediaType(typeIdentifier: String?, fileName: String?, fallbackKind: MessageMediaKind?) -> String? {
        if let typeIdentifier,
            let type = UTType(typeIdentifier),
            let mediaType = type.preferredMIMEType
        {
            return canonicalMediaType(mediaType)
        }
        if let fileName,
            case let fileExtension = (fileName as NSString).pathExtension, !fileExtension.isEmpty,
            let mediaType = mediaType(forFileExtension: fileExtension)
        {
            return canonicalMediaType(mediaType)
        }
        switch fallbackKind {
        case .video:
            return "video/mp4"
        case .audio:
            return "audio/mp4"
        case .image:
            return "image/jpeg"
        case .file, .none:
            return nil
        }
    }

    /// App-controlled extension-to-MIME mapping used for scratch suffix inference and as
    /// the first lookup in `mediaType(forFileExtension:)`. Extensions outside this list
    /// must not influence scratch paths even when UTType recognizes them.
    private static func allowlistedMediaType(forFileExtension fileExtension: String) -> String? {
        switch fileExtension.lowercased() {
        case "gif":
            return "image/gif"
        case "heic":
            return "image/heic"
        case "jpeg", "jpg":
            return "image/jpeg"
        case "png":
            return "image/png"
        case "webp":
            return "image/webp"
        case "aac":
            return "audio/aac"
        case "m4a":
            return "audio/mp4"
        case "mp3":
            return "audio/mpeg"
        case "wav":
            return "audio/wav"
        case "mov":
            return "video/quicktime"
        case "mp4", "m4v":
            return "video/mp4"
        case "txt":
            return "text/plain"
        case "csv":
            return "text/csv"
        case "json":
            return "application/json"
        case "rtf":
            return "application/rtf"
        case "pdf":
            return "application/pdf"
        case "doc":
            return "application/msword"
        case "docx":
            return "application/vnd.openxmlformats-officedocument.wordprocessingml.document"
        case "xls":
            return "application/vnd.ms-excel"
        case "xlsx":
            return "application/vnd.openxmlformats-officedocument.spreadsheetml.sheet"
        case "ppt":
            return "application/vnd.ms-powerpoint"
        case "pptx":
            return "application/vnd.openxmlformats-officedocument.presentationml.presentation"
        default:
            return nil
        }
    }

    static func mediaType(forFileExtension fileExtension: String) -> String? {
        if let allowlisted = allowlistedMediaType(forFileExtension: fileExtension) {
            return allowlisted
        }
        return UTType(filenameExtension: fileExtension.lowercased())?.preferredMIMEType
    }

    static func fileExtension(for mediaType: String, fileName: String? = nil) -> String {
        // `pathExtension`, not the last `.`-separated piece: `README` has no extension, and
        // splitting would hand back the whole name as one. Every name lookup here parses it so.
        if let fileName {
            let ext = (fileName as NSString).pathExtension
            if !ext.isEmpty { return ext.lowercased() }
        }
        switch canonicalMediaType(mediaType) {
        case "image/jpeg":
            return "jpg"
        case "image/png":
            return "png"
        case "image/gif":
            return "gif"
        case "image/heic":
            return "heic"
        case "image/webp":
            return "webp"
        case "video/mp4":
            return "mp4"
        case "video/quicktime":
            return "mov"
        case "audio/aac", "audio/mp4", "audio/x-m4a":
            return "m4a"
        case "audio/mpeg":
            return "mp3"
        case "audio/wav", "audio/x-wav":
            return "wav"
        case "application/pdf":
            return "pdf"
        case "application/json", "text/json":
            return "json"
        case "application/rtf", "text/rtf":
            return "rtf"
        case "text/csv":
            return "csv"
        case "text/plain":
            return "txt"
        case "application/msword":
            return "doc"
        case "application/vnd.openxmlformats-officedocument.wordprocessingml.document":
            return "docx"
        case "application/vnd.ms-excel":
            return "xls"
        case "application/vnd.openxmlformats-officedocument.spreadsheetml.sheet":
            return "xlsx"
        case "application/vnd.ms-powerpoint":
            return "ppt"
        case "application/vnd.openxmlformats-officedocument.presentationml.presentation":
            return "pptx"
        case "text/markdown", "text/x-markdown":
            return "md"
        case "application/zip", "application/x-zip-compressed":
            return "zip"
        case "application/yaml", "application/x-yaml", "text/yaml", "text/x-yaml":
            return "yaml"
        case "application/xml", "text/xml":
            return "xml"
        case "text/html":
            return "html"
        default:
            return "bin"
        }
    }

    /// Canonical scratch-file suffix for decrypted media handoff.
    ///
    /// Peer `fileName` is consulted only when `mediaType` is empty or generic
    /// (`application/octet-stream`). In that case an allowlisted extension maps to a known
    /// media type, and a supported document extension with no mapping (`md`, `zip`, …) is
    /// kept as is so Launch Services can still pick an app. The returned suffix is always a
    /// member of an app-controlled list; peer basename text is never copied into the path.
    static func scratchFileExtension(for mediaType: String, fileName: String?) -> String {
        let canonical = canonicalMediaType(mediaType)
        if shouldInferKindFromFileName(canonicalMediaType: canonical),
            let fileName,
            case let fileExtension = (fileName as NSString).pathExtension.lowercased(), !fileExtension.isEmpty
        {
            if let resolved = allowlistedMediaType(forFileExtension: fileExtension) {
                return Self.fileExtension(for: canonicalMediaType(resolved))
            }
            if supportedDocumentExtensions.contains(fileExtension) {
                return fileExtension
            }
        }
        return fileExtension(for: canonical)
    }

    static func kind(mediaType: String, fileName: String? = nil) -> MessageMediaKind {
        let canonical = canonicalMediaType(mediaType)
        if let kind = kind(canonicalMediaType: canonical) { return kind }
        // Only generic/unknown media types should defer to the filename. Concrete
        // document types like `application/pdf` must remain authoritative even if a
        // mismatched extension is supplied.
        if shouldInferKindFromFileName(canonicalMediaType: canonical),
            let fileName,
            case let fileExtension = (fileName as NSString).pathExtension, !fileExtension.isEmpty,
            let resolved = Self.mediaType(forFileExtension: fileExtension),
            let kind = kind(canonicalMediaType: canonicalMediaType(resolved))
        {
            return kind
        }
        return .file
    }

    private static func kind(canonicalMediaType canonical: String) -> MessageMediaKind? {
        if isDecodableImageMediaType(canonical) { return .image }
        if canonical.hasPrefix("video/") { return .video }
        if canonical.hasPrefix("audio/") { return .audio }
        return nil
    }

    private static func shouldInferKindFromFileName(canonicalMediaType canonical: String) -> Bool {
        canonical.isEmpty || canonical == "application/octet-stream"
    }
}

nonisolated struct OutgoingMediaPasteboardAttachment: Equatable, Sendable {
    enum Payload: Equatable, Sendable {
        case fileURL(URL)
        case imageData(Data, typeIdentifier: String?)
    }

    let payload: Payload
}

@MainActor
enum OutgoingMediaPasteboardReader {
    /// GIF first: a copied GIF usually also offers a TIFF or PNG of its first frame, and taking
    /// that one would send a still.
    private static let preferredImagePasteboardTypes: [NSPasteboard.PasteboardType] = [
        NSPasteboard.PasteboardType(UTType.gif.identifier),
        NSPasteboard.PasteboardType(UTType.png.identifier),
        NSPasteboard.PasteboardType(UTType.jpeg.identifier),
        NSPasteboard.PasteboardType(UTType.tiff.identifier),
    ]
    private static let legacyFilenamesPasteboardType = NSPasteboard.PasteboardType("NSFilenamesPboardType")

    static func attachments(from pasteboard: NSPasteboard) -> [OutgoingMediaPasteboardAttachment] {
        let itemAttachments = pasteboard.pasteboardItems?.compactMap(attachment(from:)) ?? []
        if !itemAttachments.isEmpty {
            return itemAttachments
        }
        let fileAttachments = legacyFileURLs(from: pasteboard)
            .map { OutgoingMediaPasteboardAttachment(payload: .fileURL($0)) }
        if !fileAttachments.isEmpty {
            return fileAttachments
        }
        if let imageData = imageDataFromPasteboardFallback(pasteboard) {
            return [
                OutgoingMediaPasteboardAttachment(
                    payload: .imageData(imageData, typeIdentifier: UTType.tiff.identifier)
                )
            ]
        }
        return []
    }

    private static func attachment(from item: NSPasteboardItem) -> OutgoingMediaPasteboardAttachment? {
        if let url = fileURL(from: item) {
            return OutgoingMediaPasteboardAttachment(payload: .fileURL(url))
        }
        if let image = imageData(from: item) {
            return OutgoingMediaPasteboardAttachment(
                payload: .imageData(image.data, typeIdentifier: image.typeIdentifier)
            )
        }
        return nil
    }

    private static func fileURL(from item: NSPasteboardItem) -> URL? {
        guard let value = item.string(forType: .fileURL),
            let url = URL(string: value),
            url.isFileURL
        else {
            return nil
        }
        return url
    }

    private static func imageData(from item: NSPasteboardItem) -> (data: Data, typeIdentifier: String?)? {
        for type in orderedImagePasteboardTypes(from: item) {
            guard let data = item.data(forType: type), !data.isEmpty else { continue }
            return (data, type.rawValue)
        }
        return nil
    }

    private static func orderedImagePasteboardTypes(from item: NSPasteboardItem) -> [NSPasteboard.PasteboardType] {
        var ordered = preferredImagePasteboardTypes.filter { item.types.contains($0) }
        for type in item.types where !ordered.contains(type) && isImagePasteboardType(type) {
            ordered.append(type)
        }
        return ordered
    }

    private static func isImagePasteboardType(_ type: NSPasteboard.PasteboardType) -> Bool {
        UTType(type.rawValue)?.conforms(to: .image) == true
    }

    private static func legacyFileURLs(from pasteboard: NSPasteboard) -> [URL] {
        guard let paths = pasteboard.propertyList(forType: legacyFilenamesPasteboardType) as? [String] else {
            return []
        }
        return paths.map(URL.init(fileURLWithPath:)).filter(\.isFileURL)
    }

    private static func imageDataFromPasteboardFallback(_ pasteboard: NSPasteboard) -> Data? {
        guard let image = NSImage(pasteboard: pasteboard) else { return nil }
        return image.tiffRepresentation
    }
}

nonisolated enum TemporaryOutgoingMediaFile {
    static func withURL<T>(
        data: Data,
        fileExtension: String,
        directoryResolver: () throws -> URL = { try OutgoingMediaMetadataTempStore.directoryURL() },
        fallback: T,
        _ work: (URL) -> T
    ) -> T {
        guard
            let url = makeTempURL(
                data: data,
                fileExtension: fileExtension,
                directoryResolver: directoryResolver
            )
        else {
            return fallback
        }
        defer { OutgoingMediaMetadataTempStore.remove(at: url) }
        return work(url)
    }

    static func withURL<T>(
        data: Data,
        fileExtension: String,
        directoryResolver: () throws -> URL = { try OutgoingMediaMetadataTempStore.directoryURL() },
        fallback: T,
        _ work: (URL) async -> T
    ) async -> T {
        guard
            let url = makeTempURL(
                data: data,
                fileExtension: fileExtension,
                directoryResolver: directoryResolver
            )
        else {
            return fallback
        }
        defer { OutgoingMediaMetadataTempStore.remove(at: url) }
        return await work(url)
    }

    private static func makeTempURL(
        data: Data,
        fileExtension: String,
        directoryResolver: () throws -> URL
    ) -> URL? {
        guard let directory = try? directoryResolver() else {
            return nil
        }
        return try? OutgoingMediaMetadataTempStore.materialize(
            data: data,
            fileExtension: fileExtension,
            directory: directory
        )
    }
}
