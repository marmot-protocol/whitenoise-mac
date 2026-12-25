import Foundation
import MarmotKit

nonisolated extension Dictionary {
    /// The conversation a waiting message is in now. A send looks it up by the message's id, because
    /// a chat that is replaced (ReInit) hands its messages to its successor while they go out.
    func key<Message: Identifiable>(holding id: Message.ID) -> Key? where Value == [Message] {
        first { $0.value.contains { $0.id == id } }?.key
    }
}

/// Where a sent-but-not-yet-published media message has got to.
///
/// Both in-flight cases render identically — one spinner over the whole bubble, never a badge per
/// attachment — because the user pressed Send once and is waiting for one thing to happen. They
/// stay distinct so a retry knows whether it has to re-upload or only re-publish.
nonisolated enum PendingOutgoingMediaMessageState: Hashable, Sendable {
    case uploading
    case publishing
    case failed

    var isInFlight: Bool {
        self != .failed
    }
}

/// A media message the user has already sent, still on its way to the relay.
///
/// Send does not wait for Blossom: pressing it empties the composer and parks the attachments
/// here, where the bubble renders them from the plaintext we are still holding while the uploads
/// finish. This is the row the transcript shows in the gap between "sent" and "published".
nonisolated struct PendingOutgoingMediaMessage: Identifiable, Hashable, Sendable {
    let id: UUID
    /// Stable idempotency and reconciliation identity for the draft submission.
    /// Retries reuse this value unless MDK terminally refused the token with `.refusedNewMembers`.
    var clientToken: String
    let attachments: [PendingMediaAttachment]
    let caption: String
    /// The message this answers, carried so a retry re-sends it as the same reply. Sent as the
    /// upload's `e`/`q` message tags (`MessageReplyTags`).
    let replyContext: MessageReplyContext?
    let createdAt: Date
    var state: PendingOutgoingMediaMessageState
    /// Set only when MDK explicitly reports `.refusedNewMembers` (final for the current token), so
    /// Retry starts a fresh submission instead of resending a permanently refused token.
    var needsFreshClientTokenOnRetry: Bool

    init(
        id: UUID = UUID(),
        clientToken: String? = nil,
        attachments: [PendingMediaAttachment],
        caption: String,
        replyContext: MessageReplyContext? = nil,
        createdAt: Date = Date(),
        state: PendingOutgoingMediaMessageState = .uploading,
        needsFreshClientTokenOnRetry: Bool = false
    ) {
        self.id = id
        self.clientToken = clientToken ?? id.uuidString.lowercased()
        self.attachments = attachments
        self.caption = caption
        self.replyContext = replyContext
        self.createdAt = createdAt
        self.state = state
        self.needsFreshClientTokenOnRetry = needsFreshClientTokenOnRetry
    }

    /// Transitions this failed submission back to `.uploading`, minting a fresh client token only
    /// when MDK terminally refused the previous token with `.refusedNewMembers`.
    mutating func prepareRetry() {
        if needsFreshClientTokenOnRetry {
            clientToken = UUID().uuidString.lowercased()
            needsFreshClientTokenOnRetry = false
        }
        state = .uploading
    }

    mutating func markFailed(needsFreshClientTokenOnRetry: Bool) {
        state = .failed
        self.needsFreshClientTokenOnRetry = needsFreshClientTokenOnRetry
    }

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.id == rhs.id
            && lhs.clientToken == rhs.clientToken
            && lhs.attachments == rhs.attachments
            && lhs.caption == rhs.caption
            && lhs.replyContext == rhs.replyContext
            && lhs.createdAt == rhs.createdAt
            && lhs.state == rhs.state
            && lhs.needsFreshClientTokenOnRetry == rhs.needsFreshClientTokenOnRetry
    }

    func hash(into hasher: inout Hasher) {
        hasher.combine(id)
        hasher.combine(clientToken)
        hasher.combine(attachments)
        hasher.combine(caption)
        hasher.combine(replyContext)
        hasher.combine(createdAt)
        hasher.combine(state)
        hasher.combine(needsFreshClientTokenOnRetry)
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

/// Where a sent-but-not-yet-published text message has got to.
///
/// Text has no upload leg, so this looks thinner than the media states — but it carries a wait
/// media does not: `.queued`. Sends in one conversation publish in the order Send was pressed,
/// which means a message can be waiting on the one ahead of it without having reached the core at
/// all. While it is there, nothing else on screen represents it: the composer emptied on the Send
/// press and the core has no row to project yet.
nonisolated enum PendingOutgoingTextMessageState: Hashable, Sendable {
    /// Waiting for the send ahead of it in this conversation. This row is the only thing carrying
    /// the message — a relay that takes the predecessor thirty seconds to give up on used to be
    /// thirty seconds with the message nowhere at all.
    case queued
    /// Handed to the core and still awaiting durable local admission.
    case publishing
    /// Durably admitted locally by MDK and waiting for the authoritative projection to return the
    /// row carrying this client token. Renders like `.publishing`, but can retire immediately if
    /// the user leaves the conversation before the projection arrives.
    case admitted
    /// The publish failed and the core retracted its local projection, leaving this row the only
    /// copy of what the user wrote. It keeps the text and owns the retry.
    case failed

    var isInFlight: Bool {
        self != .failed
    }
}

/// A text message the user has already sent, still on its way to the relay.
///
/// The counterpart of `PendingOutgoingMediaMessage`, and here for the same reason: Send empties the
/// composer without waiting, so something has to hold the message in the meantime. Media always
/// needed it for the uploads; text needs it for the two windows where the core cannot speak for the
/// message — before the send reaches it, and after a failed publish rolls its projection back.
nonisolated struct PendingOutgoingTextMessage: Identifiable, Hashable, Sendable {
    let id: UUID
    /// Stable idempotency and reconciliation identity owned by the durable-send contract.
    /// Retries reuse this exact value unless MDK terminally refused the token with
    /// `.refusedNewMembers`; only a projected row carrying it retires the placeholder.
    var clientToken: String
    /// Exactly the bytes handed to the core: mentions already canonicalized, ends already trimmed.
    let text: String
    /// Carried so a retry re-sends the message as the reply it was, rather than as a loose message
    /// under the one it was answering.
    let replyContext: MessageReplyContext?
    let createdAt: Date
    var state: PendingOutgoingTextMessageState
    /// Set only when MDK explicitly reports `.refusedNewMembers` (final for the current token), so
    /// Retry starts a fresh submission instead of resending a permanently refused token.
    var needsFreshClientTokenOnRetry: Bool

    init(
        id: UUID = UUID(),
        clientToken: String? = nil,
        text: String,
        replyContext: MessageReplyContext? = nil,
        createdAt: Date = Date(),
        state: PendingOutgoingTextMessageState = .queued,
        needsFreshClientTokenOnRetry: Bool = false
    ) {
        self.id = id
        self.clientToken = clientToken ?? id.uuidString.lowercased()
        self.text = text
        self.replyContext = replyContext
        self.createdAt = createdAt
        self.state = state
        self.needsFreshClientTokenOnRetry = needsFreshClientTokenOnRetry
    }

    /// Transitions this failed submission back to `.publishing`, minting a fresh client token only
    /// when MDK terminally refused the previous token with `.refusedNewMembers`.
    mutating func prepareRetry() {
        if needsFreshClientTokenOnRetry {
            clientToken = UUID().uuidString.lowercased()
            needsFreshClientTokenOnRetry = false
        }
        state = .publishing
    }

    mutating func markFailed(needsFreshClientTokenOnRetry: Bool) {
        state = .failed
        self.needsFreshClientTokenOnRetry = needsFreshClientTokenOnRetry
    }
}

/// One row in the transcript's pending tail, whichever kind of send produced it.
///
/// The two pending lists are separate — they wait on entirely different things — but they share one
/// stretch of transcript, so they cannot each render their own `ForEach`: that orders every text
/// row before every media row, and a photo sent before a sentence would appear after it.
nonisolated enum PendingOutgoingMessageRow: Identifiable, Hashable, Sendable {
    case text(PendingOutgoingTextMessage)
    case media(PendingOutgoingMediaMessage)

    var id: UUID {
        switch self {
        case .text(let message): message.id
        case .media(let message): message.id
        }
    }

    var createdAt: Date {
        switch self {
        case .text(let message): message.createdAt
        case .media(let message): message.createdAt
        }
    }

    /// Whether the send did not go out: the row says "Not delivered" where its time would be.
    var isFailed: Bool {
        switch self {
        case .text(let message): message.state == .failed
        case .media(let message): message.state == .failed
        }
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
