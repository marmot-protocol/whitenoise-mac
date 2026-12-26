import Foundation
import MarmotKit

/// A message the user has already sent that has no row from MarmotKit in the transcript yet.
///
/// Send empties the composer at once, so from then on this is the message: the transcript draws it while
/// its photos and files upload, while it waits for the message before it, and after it failed.
nonisolated struct PendingOutgoingMessage: Identifiable, Hashable, Sendable {
    enum State: Hashable, Sendable {
        /// Waits for the message sent before it; MarmotKit does not know it yet.
        case queued
        /// Uploading, or handed to MarmotKit.
        case sending
        /// MarmotKit has it. It stays until its row is there, or until its chat is left.
        case admitted
        /// Not sent, and this is the only copy. MarmotKit can refuse a client token for good
        /// (`.refusedNewMembers`); the message then needs a new one to be sent again.
        case failed(reason: String?, needsNewToken: Bool)
    }

    let id: UUID
    /// What MarmotKit knows the message by, over all attempts. Sending it again under the same token
    /// cannot send it twice, and the row that carries the token is the one that replaces it.
    private(set) var clientToken: String
    /// Exactly what MarmotKit gets, with mentions written as keys. The caption when there are
    /// attachments, and then possibly empty.
    let text: String
    let attachments: [PendingMediaAttachment]
    /// The message this one answers, so that a retry answers it too.
    let replyContext: MessageReplyContext?
    let createdAt: Date
    var state: State

    init(
        id: UUID = UUID(),
        clientToken: String? = nil,
        text: String,
        attachments: [PendingMediaAttachment] = [],
        replyContext: MessageReplyContext? = nil,
        createdAt: Date = Date(),
        state: State = .queued
    ) {
        self.id = id
        self.clientToken = clientToken ?? id.uuidString.lowercased()
        self.text = text
        self.attachments = attachments
        self.replyContext = replyContext
        self.createdAt = createdAt
        self.state = state
    }

    /// Leaves the failure behind, for another attempt.
    mutating func prepareRetry() {
        if case .failed(_, needsNewToken: true) = state {
            clientToken = UUID().uuidString.lowercased()
        }
        state = .sending
    }

    var isFailed: Bool {
        if case .failed = state { true } else { false }
    }

    /// Why the last attempt failed, said on the failed row.
    var failureReason: String? {
        if case .failed(let reason, _) = state { reason } else { nil }
    }

    /// Attachments that render as grid tiles, matching `MessageItem.visualMediaAttachments` so a
    /// pending bubble and the published one it becomes lay out the same way.
    var visualAttachments: [PendingMediaAttachment] {
        attachments.filter { $0.kind == .image || $0.kind == .video }
    }

    var nonvisualAttachments: [PendingMediaAttachment] {
        attachments.filter { $0.kind == .audio || $0.kind == .file }
    }

    /// The one audio attachment that carries this message's loading state inside its own row, or
    /// `nil` when the bubble has to fall back to the centered overlay.
    ///
    /// An audio row has a natural home for progress — the circular well the play button lands in,
    /// which `MessageAudioRow` reserves at the same size whatever the row's state. A grid of tiles
    /// and a document row do not, so a message carrying either keeps the overlay; lighting up both
    /// treatments would give one Send press two loading indicators.
    var inlineLoadingAudioAttachment: PendingMediaAttachment? {
        guard attachments.count == 1, let only = attachments.first, only.kind == .audio else { return nil }
        return only
    }
}

nonisolated struct PendingMediaAttachment: Identifiable, Hashable, Sendable {
    let id: UUID
    let fileName: String
    let mediaType: String
    let data: Data
    /// SHA-256 of `data`, the digest a media reference carries as `plaintextSha256`.
    ///
    /// Computed once here rather than on demand: it is how a published row is recognized as one of
    /// *these* bytes — by `MessageBubble` looking for a plaintext it already holds, and by the
    /// placeholder's own retirement — and both would otherwise rehash megabytes inside a render.
    let plaintextSHA256: String
    let dim: String?
    let thumbhash: String?
    let durationSeconds: Double?
    let waveformSamples: [CGFloat]
    /// Set only for audio the user recorded here, in the composer. Such a recording is not a
    /// staged media file: it takes the composer over on its own and is sent as an audio-only
    /// message, so it never mixes with text or other attachments. Audio *files* the user
    /// attaches stay ordinary media and leave this `false`.
    let isVoiceMessage: Bool

    init(
        id: UUID = UUID(),
        fileName: String,
        mediaType: String,
        data: Data,
        dim: String?,
        thumbhash: String? = nil,
        durationSeconds: Double? = nil,
        waveformSamples: [CGFloat] = [],
        isVoiceMessage: Bool = false
    ) {
        self.id = id
        self.fileName = fileName
        self.mediaType = mediaType
        self.data = data
        self.plaintextSHA256 = MessageMediaDiskCacheKey.plaintextDigest(for: data)
        self.dim = dim
        self.thumbhash = thumbhash
        self.durationSeconds = durationSeconds
        self.waveformSamples = waveformSamples
        self.isVoiceMessage = isVoiceMessage
    }

    var kind: MessageMediaKind {
        OutgoingMediaAttachmentPolicy.kind(mediaType: mediaType, fileName: fileName)
    }

    var uploadRequest: MediaUploadAttachmentRequestFfi {
        MediaUploadAttachmentRequestFfi(
            fileName: fileName,
            mediaType: mediaType,
            plaintext: data,
            dim: dim,
            thumbhash: thumbhash
        )
    }

    var sizeLabel: String {
        ByteCountFormatter.string(fromByteCount: Int64(data.count), countStyle: .file)
    }

    var durationLabel: String? {
        guard let durationSeconds else { return nil }
        return MediaDurationLabel.string(for: durationSeconds)
    }
}

nonisolated struct VoiceRecordingResult: Sendable {
    let url: URL
    let fileName: String
    let durationSeconds: Double
    let waveformSamples: [CGFloat]
}
