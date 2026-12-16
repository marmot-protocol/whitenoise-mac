import Foundation

/// A file the composer refused to stage, and why.
///
/// A multi-file selection stages everything it can and reports the rest one by one, so the user
/// only has to deal with the files that failed. The reason is kept as data rather than as a
/// pre-rendered string so the notice localizes it against the view's `\.locale`, and so a size
/// limit is formatted in the language it is shown in.
nonisolated struct AttachmentRejection: Equatable, Sendable {
    /// What the user picked, as they would recognize it.
    enum Source: Equatable, Sendable {
        case file(name: String)
        /// Image bytes pasted from the clipboard, which carry no name of their own.
        case pastedImage

        init(pasteboardItem: OutgoingMediaPasteboardAttachment) {
            switch pasteboardItem.payload {
            case .fileURL(let url): self = .file(name: url.lastPathComponent)
            case .imageData: self = .pastedImage
            }
        }
    }

    /// Which picked item this is, beyond the name a tile shows: two files called `report.pdf` in
    /// different folders are two refusals, and the same file refused again is one. Pasted image
    /// bytes have none, so they are never taken for one another.
    enum Identity: Hashable, Sendable {
        case file(URL)

        init(fileURL url: URL) {
            self = .file(url.standardizedFileURL.resolvingSymlinksInPath())
        }

        init?(pasteboardItem: OutgoingMediaPasteboardAttachment) {
            switch pasteboardItem.payload {
            case .fileURL(let url): self.init(fileURL: url)
            case .imageData: return nil
            }
        }
    }

    /// What a picked item is called and which item it is, known before it is prepared, for any
    /// refusal it gets.
    typealias Subject = (source: Source, identity: Identity?)

    static func subject(fileURL url: URL) -> Subject {
        (.file(name: url.lastPathComponent), Identity(fileURL: url))
    }

    static func subject(pasteboardItem: OutgoingMediaPasteboardAttachment) -> Subject {
        (Source(pasteboardItem: pasteboardItem), Identity(pasteboardItem: pasteboardItem))
    }

    enum Reason: Equatable, Sendable {
        case tooLarge(limitBytes: Int)
        case unsupportedType
        case unreadableImage
        case preparationFailed
        /// The selection went past the per-message attachment cap.
        case attachmentLimitReached(maxCount: Int)
        static var perMessageLimitReached: Reason {
            .attachmentLimitReached(maxCount: OutgoingMediaDraftProcessor.maxAttachmentCount)
        }
        /// Each file fits on its own, but together with what is already staged the message would
        /// pass MDK's per-send bound (`maxFileMediaCiphertextBytes()`).
        case exceedsBatchLimit

        /// Anything else, already localized by whoever threw it (a file-system error, usually).
        case other(String)

        init(_ error: any Error) {
            guard let failure = error as? OutgoingMediaDraftProcessor.Failure else {
                self = .other(UserFacingError.message(for: error))
                return
            }
            switch failure {
            case .attachmentTooLarge(_, let limit): self = .tooLarge(limitBytes: limit)
            case .unsupportedAttachment: self = .unsupportedType
            case .unsupportedImage: self = .unreadableImage
            case .encodingFailed: self = .preparationFailed
            }
        }
    }

    let source: Source
    /// `nil` when the item has no identity of its own (pasted bytes), or the caller only has a
    /// name (previews); such a refusal is never matched to another one.
    let identity: Identity?
    let reason: Reason

    init(source: Source, identity: Identity? = nil, reason: Reason) {
        self.source = source
        self.identity = identity
        self.reason = reason
    }

    init(fileURL url: URL, reason: Reason) {
        self.init(source: .file(name: url.lastPathComponent), identity: Identity(fileURL: url), reason: reason)
    }

    init(pasteboardItem: OutgoingMediaPasteboardAttachment, reason: Reason) {
        self.init(
            source: Source(pasteboardItem: pasteboardItem),
            identity: Identity(pasteboardItem: pasteboardItem),
            reason: reason
        )
    }

    /// Whether the file was only left out because the message already held as many attachments as
    /// one message can carry. Nothing is wrong with the file itself, so the composer reports these
    /// together in one quiet note instead of as failed tiles.
    var isOverAttachmentLimit: Bool {
        if case .attachmentLimitReached = reason { true } else { false }
    }

    /// Whether `other` is this same item refused for the same reason, so it needs no second tile.
    func isSameRefusal(as other: AttachmentRejection) -> Bool {
        identity != nil && identity == other.identity && reason == other.reason
    }

    func displayName(locale: Locale) -> String {
        switch source {
        case .file(let name): name
        case .pastedImage: L10n.string("Pasted image", locale: locale)
        }
    }

    /// What the file looks like it is, from its name alone: the bytes were refused, so the
    /// tile standing in for it draws the same glyph a staged file of that kind would.
    var mediaKind: MessageMediaKind {
        switch source {
        case .file(let name):
            OutgoingMediaAttachmentPolicy.kind(mediaType: "application/octet-stream", fileName: name)
        case .pastedImage:
            .image
        }
    }

    func reasonDescription(locale: Locale) -> String {
        switch reason {
        case .tooLarge(let limitBytes):
            String(
                format: L10n.string("That attachment is too large to send. The limit is %@.", locale: locale),
                Self.formattedLimit(limitBytes, locale: locale)
            )
        case .unsupportedType:
            L10n.string("That file type is not supported.", locale: locale)
        case .unreadableImage:
            L10n.string("That image could not be opened.", locale: locale)
        case .preparationFailed:
            L10n.string("That attachment could not be prepared.", locale: locale)
        case .attachmentLimitReached(let maxCount):
            String(
                format: L10n.string("You can send up to %lld attachments at once", locale: locale),
                Int64(maxCount)
            )
        case .exceedsBatchLimit:
            L10n.string("These attachments are too large to send together.", locale: locale)
        case .other(let description):
            description
        }
    }

    /// The limit in binary units, so the 50 MiB cap reads "50 MB" rather than "52.4 MB".
    static func formattedLimit(_ bytes: Int, locale: Locale) -> String {
        Int64(bytes).formatted(ByteCountFormatStyle(style: .binary, locale: locale))
    }
}

/// What one staging batch did with the items it was given: the ones it refused, and which of the
/// identifiable ones it staged. A file staged now no longer needs the "refused" tile an earlier
/// batch gave it (it was over the cap then, and room has been made since).
nonisolated struct AttachmentStagingResult: Equatable, Sendable {
    var rejections: [AttachmentRejection] = []
    var stagedIdentities: Set<AttachmentRejection.Identity> = []

    /// Nothing staged, nothing refused: the batch ended silently (a chat switch, say).
    static let empty = AttachmentStagingResult()
}
