import Foundation
import MarmotKit

nonisolated struct MessageItem: Identifiable, Hashable, Sendable {
    let id: String
    let groupIdHex: String
    let sourceMessageIdHex: String?
    /// MDK proved delivery of an own send that failed with no relay acceptance on record: a peer
    /// reacted to it. Such a row keeps a nil `sourceMessageIdHex`, so it must read as delivered.
    let recipientConfirmed: Bool
    /// Where the row came from when it arrived in chat history another of this account's devices
    /// (or a backup) sent, rather than live. MDK stores such rows with no source event id, so an own
    /// message among them would otherwise read as a send that never left: the device that sent it
    /// delivered it.
    let importSource: MessageImportSource?
    nonisolated var isImportedHistory: Bool { importSource != nil }
    /// Authenticated MLS epoch and pinned retention decision for this exact message.
    let sourceEpoch: UInt64?
    let retentionSeconds: UInt64?
    let retentionExpiresAt: UInt64?
    let replyTargetIdHex: String?
    let senderAccountIdHex: String
    /// The viewer's private nickname for the sender when one is set, else the resolved
    /// published name. `var` so a nickname write can relabel rows already materialized in a
    /// timeline window — see `applyingSenderNickname(_:)`.
    var senderName: String
    /// The published sender name `senderName` overrides; nil when no nickname applies. Carried on
    /// the row so clearing a nickname restores the real name without consulting a profile cache.
    var publishedSenderName: String?
    let senderPictureURL: String?
    let senderImagePayload: DownloadedMediaPayload?
    let body: String
    /// Canonical plaintext used when editing or forwarding. For edited messages, `body` is the
    /// roster-resolved display text while this retains stable npub mention tokens.
    let wireBody: String
    /// Pre-rendered Markdown display model for the message body. The Marmot core supplies
    /// parsed tokens; `MessageItem` converts them once so SwiftUI body/layout passes do not
    /// rebuild attributed strings or enumerated block arrays while scrolling.
    /// `var` for the same reason `senderName` is: the label a mention resolves to can change under
    /// a materialized row (the viewer sets or clears a private nickname), and rewriting the runs
    /// that name that person is far cheaper than re-projecting the window — see
    /// `applyingMentionLabel(bech32:name:)`.
    var contentMarkdown: MarkdownDisplayDocument?
    /// The core's parse that `contentMarkdown` was built from, kept so a quote of this message
    /// (`replyPreviewText`) reads the bubble's words without the syntax. Flattened on demand, with
    /// the current `mentionNames`, rather than per row on every projection. Nil exactly when
    /// `contentMarkdown` is, and left out of equality for the same reason.
    let contentTokens: MarkdownDocumentFfi?
    var mentionNames: MarkdownMentionNames
    let trimmedBody: String
    let sentAt: Date
    let timelineAt: UInt64
    let timelineKind: UInt64
    let isDeleted: Bool
    let deletionSource: MessageDeletionSource
    let hasReports: Bool
    let invalidationStatus: String?
    let isEdited: Bool
    /// How many times the message was edited (`TimelineEditSummaryFfi.editCount`): one edit is 1.
    /// An edit applied live (`applyingEdit`) keeps the previous count, so it can still read 0.
    let editCount: UInt64
    let isOutgoing: Bool
    let reactions: [MessageReaction]
    /// Exact reaction total, which exceeds the sum of `reactions` when kinds were omitted.
    let reactionTotalCount: Int
    /// Emoji kinds the conversation window omitted from `reactions`.
    let omittedReactionKinds: Int

    /// Whether `unreactFromMessage`, which retracts every reaction the viewer holds on this
    /// message, may take more than one. True when several visible kinds are the viewer's, and
    /// whenever kinds were omitted: the window fills its slots by popularity, so one of the
    /// viewer's own kinds can sit among the omitted ones.
    var unreactMayRemoveSeveralReactions: Bool {
        omittedReactionKinds > 0 || reactions.lazy.filter(\.isOwn).count > 1
    }
    var replyContext: MessageReplyContext?
    let mediaAttachments: [MessageMediaAttachment]
    /// The Sonar sticker this kind-9 carries, drawn on its own above any caption. Not an
    /// attachment and not a custom emoji: it names an image in a public pack.
    let sticker: StickerKey?
    /// The message's NIP-30 `emoji` tags, kept so an edit can re-resolve them against new text.
    let customEmojiTags: [CustomEmojiTag]
    /// Shortcode → the attachment the text draws inline in its place. See `CustomEmojiTag`.
    let customEmoji: [String: MessageMediaAttachment]
    /// `mediaAttachments` less the ones drawn inline as custom emoji: what the media grid, the
    /// file rows and the download action show.
    let contentMediaAttachments: [MessageMediaAttachment]
    let visualMediaAttachments: [MessageMediaAttachment]
    let nonvisualMediaAttachments: [MessageMediaAttachment]
    let hasBubbleContent: Bool
    let presentation: MessagePresentation
    /// MDK's tally for a `.poll` row; nil for every other presentation and for a malformed poll.
    let poll: MessagePoll?
    /// The event behind an `.unsupported` row, which the transcript draws as a card; nil for every
    /// other presentation and for a deleted row.
    let unsupportedEvent: UnsupportedEvent?
    /// The kind-1210 `system_type` (`member_added`, `admin_removed`, …); nil for every other kind.
    let groupSystemType: String?
    /// The agent item this row carries, or the agent's words it is (marmot-agents); nil for any
    /// other row. Set after the memberwise init by the record mapping.
    var agent: MessageAgentContext?
    let timeLabel: String
    let statusLabel: String?
    let metadataLabel: String

    var hasFiniteRetentionExpiry: Bool {
        (retentionSeconds ?? 0) > 0 && (retentionExpiresAt ?? 0) > 0
    }

    nonisolated func retentionExpirationLabel(locale: Locale = AppLanguage.currentLocale) -> String? {
        guard hasFiniteRetentionExpiry, let retentionExpiresAt else { return nil }
        let style = Date.FormatStyle(date: .abbreviated, time: .standard).locale(locale)
        let expiration = Date(timeIntervalSince1970: TimeInterval(retentionExpiresAt)).formatted(style)
        return String(format: L10n.string("Disappearing messages: %@", locale: locale), expiration)
    }

    /// Whether the bubble should render the parsed Markdown AST instead of plain text.
    var rendersMarkdown: Bool { contentMarkdown != nil }

    /// Group-system changes MarmotKit promotes to chat activity. Mirrors MDK's
    /// `CHAT_LIST_GROUP_ACTIVITY_TYPES`; other system rows (renames, timer changes) are not.
    nonisolated static let readActivityGroupSystemTypes: Set<String> = [
        "member_added", "member_removed", "member_left", "admin_added", "admin_removed",
    ]

    /// Whether MarmotKit counts this row toward a chat's unread state, and so accepts it as a
    /// read-marker target. Chat messages (thread messages included, since MarmotKit 0.19.0) and
    /// polls always count; membership and admin changes count only in a chat MarmotKit classifies
    /// as a group (`ChatItem.isAuthoritativeGroup`). A read marker parked on the newest chat
    /// message leaves any member change after it unread, which is why the marker must consider
    /// these rows too.
    nonisolated static func countsAsReadActivity(
        presentation: MessagePresentation,
        groupSystemType: String?,
        inAuthoritativeGroup isAuthoritativeGroup: Bool
    ) -> Bool {
        switch presentation {
        case .chat, .poll:
            return true
        case .groupSystem:
            return isAuthoritativeGroup && groupSystemType.map(Self.readActivityGroupSystemTypes.contains) == true
        case .agentActivity, .agentOperation, .unsupported:
            return false
        }
    }

    nonisolated func countsAsReadActivity(inAuthoritativeGroup isAuthoritativeGroup: Bool) -> Bool {
        Self.countsAsReadActivity(
            presentation: presentation,
            groupSystemType: groupSystemType,
            inAuthoritativeGroup: isAuthoritativeGroup
        )
    }
    nonisolated func applyingSenderNickname(_ nickname: String?) -> MessageItem? {
        let published = publishedSenderName ?? senderName
        var copy = self
        if let nickname {
            copy.senderName = nickname
            copy.publishedSenderName = nickname == published ? nil : published
        } else {
            copy.senderName = published
            copy.publishedSenderName = nil
        }
        return copy == self ? nil : copy
    }

    /// Relabels this row's mentions of one person — `bech32` is the npub the mention travels as,
    /// `name` the label it should now read as (nil restores the truncated-bech32 fallback).
    ///
    /// Returns nil when neither this row nor the message it quotes mentions them, so a rename
    /// touches only the bubbles that actually name the renamed person instead of re-rendering the
    /// window. The rewrite works off the `nostr:` link the projection put on every mention run, so
    /// it also upgrades a mention that was rendered before the roster was known and is still
    /// showing truncated bech32. A quote is re-flattened from its parse with the new name.
    nonisolated func applyingMentionLabel(bech32: String, name: String?) -> MessageItem? {
        var mentionNames = mentionNames
        mentionNames[bech32] = name
        let relabeledBody = contentMarkdown?.relabelingMention(bech32: bech32, name: name)
        let relabeledQuote = replyContext?.relabelingMentions(with: mentionNames)
        guard relabeledBody != nil || relabeledQuote != nil else { return nil }
        var copy = self
        if let relabeledBody { copy.contentMarkdown = relabeledBody }
        if let relabeledQuote { copy.replyContext = relabeledQuote }
        // Kept in step with the rendered runs: `mentionNames` is what equality compares, and it is
        // what the next projection of this window will be built from.
        copy.mentionNames = mentionNames
        return copy
    }

    /// Relabels the sender of the message this row quotes. A quote stores a resolved name rather
    /// than an account id, so the timeline store resolves the quoted row and hands over its
    /// post-relabel `senderName`. Returns nil when nothing changes.
    nonisolated func applyingReplyContextSenderName(_ senderName: String) -> MessageItem? {
        guard var context = replyContext, context.senderName != senderName else { return nil }
        context.senderName = senderName
        var copy = self
        copy.replyContext = context
        return copy
    }

    /// A single rendered emoji, including multi-scalar flags, skin tones, keycaps, and
    /// joined families. Used by the chat row to opt into the large, bubble-free treatment.
    var singleEmoji: String? { EmojiPresentation.singleEmoji(in: trimmedBody) }

    /// The GIF this row carries when its text is a GIPHY envelope (see `RemoteGiphyMedia`). A row
    /// with attachments or a deleted row renders its text as usual, as on the other clients.
    var remoteGiphyMedia: RemoteGiphyMedia? {
        guard !isDeleted, contentMediaAttachments.isEmpty, presentation.isChatBubble else { return nil }
        return RemoteGiphyMedia.parse(wireText: trimmedBody)
    }

    /// The sender's avatar URL, passed through the remote-image policy for incoming-bubble avatars.
    var senderSanitizedPictureURL: URL? { RemoteImageURLPolicy.sanitizedURL(from: senderPictureURL) }

    /// Plain text and a single Markdown paragraph reserve the metadata slot at the
    /// end of the final text line (under the bottom-trailing overlay). Structured
    /// Markdown reserves a separate row so its block semantics remain intact.
    var supportsInlineMetadata: Bool {
        contentMarkdown == nil || contentMarkdown?.inlineParagraph != nil
    }

    /// Body text shown when the bubble uses the plain `Text` fallback instead of the
    /// pre-rendered Markdown AST. Strips bidi embedding/override/isolate controls while
    /// preserving unrelated format characters such as ZWJ/ZWNJ.
    var rawBubbleDisplayBody: String {
        PeerDisplayText.strippingBidiControls(body)
    }

    /// The footer's time. Time only on every day: the day header above the row names the day, and
    /// `timestampHelp` gives the full date on hover. `now` stays so callers keep one signature
    /// with the delivery state, which is time-sensitive.
    nonisolated func timeLabel(
        at now: Date,
        locale: Locale = AppLanguage.currentLocale
    ) -> String {
        DisplayText.messageTime(for: sentAt, locale: locale)
    }

    /// Hover help for the footer's time: the full date and time, then when the message disappears.
    nonisolated func timestampHelp(locale: Locale = AppLanguage.currentLocale) -> String {
        let dateTime = DisplayText.messageDateTime(for: sentAt, locale: locale)
        guard let retention = retentionExpirationLabel(locale: locale) else { return dateTime }
        return "\(dateTime)\n\(retention)"
    }

    /// Spoken counterpart of the delivery marker, so VoiceOver says "Sending" while the icon is a
    /// clock instead of announcing a failure the send has not had yet.
    nonisolated func statusLabel(for indicator: MessageDeliveryIndicator) -> String? {
        switch indicator {
        case .none:
            return nil
        case .sending:
            return L10n.string("Sending")
        case .delivered:
            return L10n.string("Sent")
        case .warning:
            return L10n.string("May not have reached everyone")
        case .failed:
            // One wording for an own send that did not go out, however the core reports it — the
            // sidebar says the same, and "group" would be wrong inside a DM.
            return L10n.string("Not delivered")
        }
    }

    /// Rebuilds the rendered metadata while preserving the message's edited suffix and re-reading
    /// the delivery state, which is time-sensitive while a send is still in flight.
    nonisolated func metadataLabel(
        at now: Date,
        locale: Locale = AppLanguage.currentLocale
    ) -> String {
        metadataLabel(at: now, indicator: deliveryIndicator(at: now), locale: locale)
    }

    /// The bubble supplies its scheduled delivery marker. The timestamp shows the send time.
    nonisolated func metadataLabel(
        at now: Date,
        indicator: MessageDeliveryIndicator,
        locale: Locale = AppLanguage.currentLocale
    ) -> String {
        var parts = [timeLabel(at: now, locale: locale)]
        if isEdited {
            parts.append(L10n.string("Edited"))
        }
        if hasReports {
            parts.append(L10n.string("Report submitted"))
        }
        if let retention = retentionExpirationLabel(locale: locale) {
            parts.append(retention)
        }
        if let statusLabel = statusLabel(for: indicator) {
            parts.append(statusLabel)
        }
        return parts.joined(separator: "  ")
    }

    // `nonisolated` so the timeline record → view-model mapping (`MessageItem.timeline`)
    // can build items in the off-main window/projection closure (whitenoise-mac#285)
    // without inheriting the module's default main-actor isolation.
    nonisolated init(
        id: String,
        groupIdHex: String = "",
        sourceMessageIdHex: String? = nil,
        recipientConfirmed: Bool = false,
        importSource: MessageImportSource? = nil,
        sourceEpoch: UInt64? = nil,
        retentionSeconds: UInt64? = nil,
        retentionExpiresAt: UInt64? = nil,
        replyTargetIdHex: String? = nil,
        senderAccountIdHex: String? = nil,
        senderName: String,
        publishedSenderName: String? = nil,
        senderPictureURL: String? = nil,
        senderImagePayload: DownloadedMediaPayload? = nil,
        body: String,
        wireBody: String? = nil,
        contentMarkdown: MarkdownDocumentFfi? = nil,
        mentionNames: MarkdownMentionNames = [:],
        sentAt: Date,
        timelineAt: UInt64? = nil,
        timelineKind: UInt64 = 9,
        isDeleted: Bool = false,
        deletionSource: MessageDeletionSource = .unknown,
        hasReports: Bool = false,
        invalidationStatus: String? = nil,
        isEdited: Bool = false,
        editCount: UInt64 = 0,
        isOutgoing: Bool,
        reactions: [MessageReaction] = [],
        reactionTotalCount: Int? = nil,
        omittedReactionKinds: Int = 0,
        replyContext: MessageReplyContext? = nil,
        mediaAttachments: [MessageMediaAttachment] = [],
        sticker: StickerKey? = nil,
        customEmojiTags: [CustomEmojiTag] = [],
        presentation: MessagePresentation = .chat,
        poll: MessagePoll? = nil,
        unsupportedEvent: UnsupportedEvent? = nil,
        groupSystemType: String? = nil
    ) {
        let trimmedBody = body.trimmingCharacters(in: .whitespacesAndNewlines)
        let customEmoji = CustomEmojiTag.resolve(customEmojiTags, attachments: mediaAttachments, text: body)
        let emojiAttachmentIds = Set(customEmoji.values.map(\.id))
        let contentMediaAttachments = mediaAttachments.filter { !emojiAttachmentIds.contains($0.id) }
        let partitionedAttachments = Self.partitionMediaAttachments(contentMediaAttachments)

        self.id = id
        self.groupIdHex = groupIdHex
        self.sourceMessageIdHex = Self.nonBlank(sourceMessageIdHex)
        self.recipientConfirmed = recipientConfirmed
        self.importSource = importSource
        self.sourceEpoch = sourceEpoch
        self.retentionSeconds = retentionSeconds
        self.retentionExpiresAt = retentionExpiresAt
        self.replyTargetIdHex = Self.nonBlank(replyTargetIdHex)
        self.senderAccountIdHex = senderAccountIdHex ?? senderName
        self.senderName = senderName
        self.publishedSenderName = publishedSenderName
        self.senderPictureURL = senderPictureURL
        self.senderImagePayload = senderImagePayload
        self.body = body
        self.wireBody = wireBody ?? body
        // Built here — once, off-main — rather than during a body pass, so a layout pass never
        // rewrites it (whitenoise-mac#205). It no longer needs to know which bubble it will land
        // in: a mention takes the mentioned person's accent, which reads on either one.
        self.contentMarkdown = contentMarkdown.map {
            MarkdownDisplayDocument(document: $0, mentionNames: mentionNames)
        }
        self.contentTokens = contentMarkdown
        self.mentionNames = mentionNames
        self.trimmedBody = trimmedBody
        self.sentAt = sentAt
        // `timelineAt` is normally supplied by the core mapping; the fallback derives it from
        // `sentAt`. A pre-epoch, non-finite, or oversized `sentAt` would trap the `UInt64(_:)`
        // conversion, so clamp the floored timestamp into the representable range first.
        let fallbackTimeline = sentAt.timeIntervalSince1970
        let resolvedTimelineAt: UInt64
        if let timelineAt = timelineAt {
            resolvedTimelineAt = timelineAt
        } else if fallbackTimeline.isFinite {
            let flooredTimeline = fallbackTimeline.rounded(.down)
            if flooredTimeline <= 0 {
                resolvedTimelineAt = 0
            } else if flooredTimeline >= Double(UInt64.max) {
                resolvedTimelineAt = UInt64.max
            } else {
                resolvedTimelineAt = UInt64(flooredTimeline)
            }
        } else {
            resolvedTimelineAt = 0
        }
        self.timelineAt = resolvedTimelineAt
        self.timelineKind = timelineKind
        self.isDeleted = isDeleted
        self.deletionSource = deletionSource
        self.hasReports = hasReports
        self.invalidationStatus = invalidationStatus
        self.isEdited = isEdited
        self.editCount = editCount
        self.isOutgoing = isOutgoing
        self.reactions = reactions
        self.reactionTotalCount = reactionTotalCount ?? reactions.reduce(0) { $0 + $1.count }
        self.omittedReactionKinds = omittedReactionKinds
        self.replyContext = replyContext
        self.mediaAttachments = mediaAttachments
        self.sticker = sticker
        self.customEmojiTags = customEmojiTags
        self.customEmoji = customEmoji
        self.contentMediaAttachments = contentMediaAttachments
        self.visualMediaAttachments = partitionedAttachments.visual
        self.nonvisualMediaAttachments = partitionedAttachments.nonvisual
        self.hasBubbleContent = replyContext != nil || !trimmedBody.isEmpty
        self.presentation = presentation
        self.poll = presentation == .poll ? poll : nil
        self.unsupportedEvent = presentation == .unsupported ? unsupportedEvent : nil
        self.groupSystemType = groupSystemType
        let timeLabel = DisplayText.messageTime(for: sentAt)
        self.timeLabel = timeLabel
        let statusLabel: String?
        if presentation.isChatBubble {
            if Self.isLocalPublishFailure(isOutgoing: isOutgoing, invalidationStatus: invalidationStatus) {
                statusLabel = L10n.string("Not delivered")
            } else if invalidationStatus != nil {
                statusLabel = L10n.string("May not have reached everyone")
            } else if isOutgoing && Self.nonBlank(sourceMessageIdHex) == nil && !recipientConfirmed
                && importSource == nil
            {
                statusLabel = L10n.string("Not delivered")
            } else {
                statusLabel = isOutgoing ? L10n.string("Sent") : nil
            }
        } else {
            statusLabel = nil
        }
        self.statusLabel = statusLabel
        var metadataParts = [timeLabel]
        if isEdited {
            metadataParts.append(L10n.string("Edited"))
        }
        if hasReports {
            metadataParts.append(L10n.string("Report submitted"))
        }
        if let statusLabel {
            metadataParts.append(statusLabel)
        }
        self.metadataLabel = metadataParts.joined(separator: "  ")
    }

    /// Whether the Edited label opens the history sheet. Any edit means an earlier version exists;
    /// when this Mac holds none of them, the sheet says so itself.
    var offersEditHistory: Bool {
        editCount > 0 || isEdited
    }

    /// `contentTokens` is the core's Markdown parse of `editedPlaintext`; with it the edited bubble
    /// keeps rendering Markdown and mention links instead of collapsing to plain text.
    func applyingEdit(plaintext editedPlaintext: String, contentTokens: MarkdownDocumentFfi? = nil) -> MessageItem {
        let wireBody = MessageItem.displayText(
            presentation: presentation,
            plaintext: editedPlaintext,
            tags: [],
            deleted: isDeleted,
            hasMediaAttachments: !mediaAttachments.isEmpty
        )
        let body = MentionDisplayResolver.resolve(in: wireBody, mentionNames: mentionNames)
        return MessageItem(
            id: id,
            groupIdHex: groupIdHex,
            sourceMessageIdHex: sourceMessageIdHex,
            recipientConfirmed: recipientConfirmed,
            importSource: importSource,
            sourceEpoch: sourceEpoch,
            retentionSeconds: retentionSeconds,
            retentionExpiresAt: retentionExpiresAt,
            replyTargetIdHex: replyTargetIdHex,
            senderAccountIdHex: senderAccountIdHex,
            senderName: senderName,
            publishedSenderName: publishedSenderName,
            senderPictureURL: senderPictureURL,
            senderImagePayload: senderImagePayload,
            body: body,
            wireBody: wireBody,
            contentMarkdown: contentTokens.flatMap {
                MessageItem.renderableMarkdown(
                    document: $0,
                    displayedBody: wireBody,
                    deleted: isDeleted,
                    presentation: presentation
                )
            },
            mentionNames: mentionNames,
            sentAt: sentAt,
            timelineAt: timelineAt,
            timelineKind: timelineKind,
            isDeleted: isDeleted,
            hasReports: hasReports,
            invalidationStatus: invalidationStatus,
            isEdited: true,
            editCount: editCount,
            isOutgoing: isOutgoing,
            reactions: reactions,
            reactionTotalCount: reactionTotalCount,
            omittedReactionKinds: omittedReactionKinds,
            replyContext: replyContext,
            mediaAttachments: mediaAttachments,
            sticker: sticker,
            customEmojiTags: customEmojiTags,
            presentation: presentation,
            poll: poll,
            unsupportedEvent: unsupportedEvent
        )
    }

    nonisolated private static func partitionMediaAttachments(_ attachments: [MessageMediaAttachment]) -> (
        visual: [MessageMediaAttachment], nonvisual: [MessageMediaAttachment]
    ) {
        var visual: [MessageMediaAttachment] = []
        var nonvisual: [MessageMediaAttachment] = []

        for attachment in attachments {
            switch attachment.kind {
            case .image, .video:
                visual.append(attachment)
            case .audio, .file:
                nonvisual.append(attachment)
            }
        }

        return (visual, nonvisual)
    }

    var debugTitle: String {
        "kind \(timelineKind) - \(presentation.debugLabel)"
    }

    var debugDetail: String {
        var parts = ["\(DisplayText.short(id, head: 10, tail: 8)) - \(timelineAt)"]
        if let sourceMessageIdHex {
            parts.append("source \(DisplayText.short(sourceMessageIdHex, head: 10, tail: 8))")
        }
        if let replyTargetIdHex {
            parts.append("reply \(DisplayText.short(replyTargetIdHex, head: 10, tail: 8))")
        }
        return parts.joined(separator: " - ")
    }

    private var hasCopyableBody: Bool {
        !trimmedBody.isEmpty
    }

    /// What a quote of this message says: the composer's "Replying to" card (and the pending
    /// bubble that copies it) and the forward sheet. It reads the bubble's Markdown without the
    /// syntax, as the confirmed reply's quote does, so the quote does not change on send.
    var replyPreviewText: String {
        if let label = RemoteGiphyMedia.envelopePreviewText(for: trimmedBody) {
            return label
        }
        if let contentTokens, let flattened = MarkdownPlainText.flatten(contentTokens, mentionNames: mentionNames) {
            return flattened
        }
        if !trimmedBody.isEmpty {
            return trimmedBody
        }
        return MessageMediaAttachment.previewText(for: mediaAttachments)
    }

    private nonisolated static func nonBlank(_ value: String?) -> String? {
        guard let value else { return nil }
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    /// Whether the row carries real content the user can act on.
    ///
    /// Invalidated rows count. Convergence retired them, but they are still drawn with their own
    /// content and their own failure marker, so to the reader they are a failed message like any
    /// other — and a failed message the app refuses to retry, forward, edit, copy or delete is a
    /// bubble the user is simply stuck with. Only a deleted row, whose body is a placeholder rather
    /// than anything the user wrote, is excluded.
    private var isActionableContent: Bool {
        !isDeleted
    }

    private var isActionableChatBubble: Bool {
        presentation.isChatBubble && isActionableContent
    }

    var supportsChatActions: Bool {
        isActionableChatBubble
    }

    var canReport: Bool {
        isActionableChatBubble && !isOutgoing && !hasReports
    }

    /// The core commits outgoing messages locally before publishing them. A missing source
    /// event id therefore means this bubble has not reached the relays yet.
    var isPendingDelivery: Bool {
        presentation.isChatBubble
            && isOutgoing
            && !isDeleted
            && invalidationStatus == nil
            && sourceMessageIdHex == nil
            && !recipientConfirmed
            && !isImportedHistory
    }

    /// Whether this row may be re-driven to the relays at `now`.
    ///
    /// Keyed on the marker the bubble is actually wearing, so retry appears exactly when the row
    /// starts reading as an error and never before. That is time-sensitive on purpose: a send still
    /// inside `pendingDeliveryGrace` reads as "Sending", and offering to retry something the app is
    /// telling the user is still going out invites a second click on a first attempt that has not
    /// finished.
    ///
    /// A `local_publish_failed` row qualifies too, because it wears the same marker. The retry is
    /// `retryGroupConvergence`, which only releases sends the core still holds as *pending*; it
    /// does not revive a `local_publish_failed` retraction. In mdk only a fresh send intent or a
    /// relay later accepting the row clears that (`clear_local_publish_failure`), and the binding
    /// has no resend-by-id call yet — so for those rows Retry is offered but cannot succeed today.
    /// Convergence-invalidated rows wear `.warning` and offer no retry: the message did go out,
    /// and no retry the core offers can bring back a retired message.
    func canRetryDelivery(at now: Date) -> Bool {
        guard presentation.isChatBubble, isOutgoing, !isDeleted else { return false }
        return deliveryIndicator(at: now) == .failed
    }

    /// An own send nobody has received: its marker reads failed (an in-flight retry included, which
    /// the workspace folds back to "Sending"). Such a row offers only what still works on it —
    /// Retry where the core can re-drive it, Copy Text, and Delete or Remove — and none of the
    /// actions that would answer a message the group never had (react, reply, edit, forward).
    func isUndeliveredSend(at now: Date) -> Bool {
        isOutgoing && deliveryIndicator(at: now) == .failed
    }

    /// Whether Retry is worth offering: a send the core still holds as pending. A
    /// `local_publish_failed` row wears the same marker, but `retryGroupConvergence` cannot revive
    /// it (see `canRetryDelivery`), so it gets no Retry control rather than one that cannot work.
    func offersDeliveryRetry(at now: Date) -> Bool {
        canRetryDelivery(at: now) && !isLocalPublishFailure
    }

    /// The core's own verdict that this send never left the device — the one invalidation that is
    /// a real send failure rather than convergence retiring a message some members may still have.
    nonisolated var isLocalPublishFailure: Bool {
        Self.isLocalPublishFailure(isOutgoing: isOutgoing, invalidationStatus: invalidationStatus)
    }

    /// The same predicate for `init`, which has to decide its status label before `self` exists.
    nonisolated static func isLocalPublishFailure(isOutgoing: Bool, invalidationStatus: String?) -> Bool {
        isOutgoing && invalidationStatus == localPublishFailedStatus
    }

    nonisolated static let localPublishFailedStatus = "local_publish_failed"

    /// How long an own send may stay unconfirmed before its bubble stops reading as "Sending" and
    /// starts reading as an error. Publishing is a relay round-trip whose payload the composer has
    /// already uploaded, so this only has to outlast a slow network — not a transfer.
    static let pendingDeliveryGrace: TimeInterval = 15

    /// What the bubble's delivery footer should show at `now`.
    ///
    /// `.none` for the rows that never carried a marker (incoming, uninvalidated). Invalidation is
    /// terminal, so it resolves immediately rather than waiting out the grace window: red only for
    /// an own send the core says never published, yellow for anything convergence retired later.
    func deliveryIndicator(at now: Date) -> MessageDeliveryIndicator {
        guard presentation.isChatBubble else { return .none }
        if isLocalPublishFailure { return .failed }
        if invalidationStatus != nil { return .warning }
        guard isOutgoing else { return .none }
        guard isPendingDelivery else { return .delivered }
        return pendingDeliveryGraceRemaining(at: now) == nil ? .failed : .sending
    }

    /// Time left before `deliveryIndicator(at:)` escalates this send to `.failed`, or nil once the
    /// window has passed (or never applied).
    ///
    /// Measured from `sentAt`, not from when the bubble appeared: a message left pending across a
    /// relaunch has already had its grace and should read as failed on sight rather than restart
    /// the countdown. `sentAt` is second-granular and can round slightly ahead of the wall clock,
    /// so the remainder is clamped to the full window.
    func pendingDeliveryGraceRemaining(at now: Date) -> TimeInterval? {
        guard isPendingDelivery else { return nil }
        let remaining = Self.pendingDeliveryGrace - now.timeIntervalSince(sentAt)
        guard remaining > 0 else { return nil }
        return min(remaining, Self.pendingDeliveryGrace)
    }

    /// The parts of a row that decide its delivery footer. Used as the identity of the view's
    /// grace-window timer so it restarts when delivery actually moves, not on every unrelated
    /// re-render (a new reaction, a resolved sender name).
    var deliverySignature: MessageDeliverySignature {
        MessageDeliverySignature(
            messageId: id,
            sentAt: sentAt,
            isPendingDelivery: isPendingDelivery,
            isInvalidated: invalidationStatus != nil,
            isOutgoing: isOutgoing
        )
    }

    var canCopyText: Bool {
        isActionableContent && hasCopyableBody
    }

    var canReact: Bool {
        isActionableChatBubble
    }

    var canReply: Bool {
        isActionableChatBubble
    }

    var canDelete: Bool {
        isActionableChatBubble && isOutgoing
    }

    /// Text, a captioned attachment and an attachment-only message all forward: the text goes out
    /// as text and every attachment through the destination's attachment send. Custom emoji drawn
    /// inline are not content attachments, so they never make an otherwise empty message forwardable.
    var canForward: Bool { canForward(at: .now) }

    func canForward(at now: Date) -> Bool {
        isActionableChatBubble && (hasCopyableBody || !contentMediaAttachments.isEmpty) && !isUndeliveredSend(at: now)
    }

    /// An edit replaces a message's text and nothing else: MDK keeps the original's attachments, so
    /// on a message with media it is the caption that changes. MDK refuses an edit to empty text,
    /// so there has to be a caption to start from.
    ///
    /// A message drawing custom emoji inline is not editable. Their images are attachments the text
    /// names by shortcode, so rewording one away would leave its image behind as a photo.
    var canEdit: Bool {
        isActionableChatBubble && isOutgoing && hasCopyableBody && customEmoji.isEmpty
    }

    /// Whether the hover actions offer "download every attachment on this message". Own messages
    /// qualify too — the local copy of a sent photo is only in the app until it is downloaded.
    var canDownloadMediaAttachments: Bool {
        isActionableChatBubble && !contentMediaAttachments.isEmpty
    }

    /// One gesture, two jobs: a lone attachment downloads itself, several download together, and
    /// the hover tooltip and the context menu both have to say which before the click.
    var mediaDownloadActionTitle: String {
        Self.mediaDownloadActionTitle(forAttachmentCount: contentMediaAttachments.count)
    }

    /// The same wording for a gesture that targets a subset of the message: the image gallery's
    /// button saves the photo on screen, so it is a "Download" even on a message carrying five.
    static func mediaDownloadActionTitle(forAttachmentCount count: Int) -> String {
        count > 1
            ? L10n.string("Download attachments")
            : L10n.string("Download")
    }
}

extension MessageItem {
    // Hand-written `Equatable`/`Hashable` so equality and hashing stay O(1) instead of
    // recursively walking `contentMarkdown`'s pre-rendered Markdown tree.
    //
    // `contentMarkdown` is a deterministic display projection of the message content
    // (the core's `contentTokens`), fully determined by the content-bearing fields
    // compared below — chiefly `body`, the names it shows, `isDeleted`, and `presentation`. Two items
    // that agree on those always carry the same AST, so excluding it from equality is sound
    // while avoiding an O(AST) traversal on every comparison. That traversal otherwise
    // ran for each row whenever SwiftUI diffed the transcript (and on any Set/Dictionary
    // use), adding up across a live-update burst. The remaining fields are the
    // independent inputs; rendered labels are compared too because they are cheap and
    // directly displayed by the row. The rest of the stored properties are pure functions of
    // these (`trimmedBody`, the media partitions, `hasBubbleContent`) or reach the row through one
    // of them (`hasReports` through `metadataLabel`, `deletionSource` through `body`), so comparing
    // them too would be redundant. A row on screen is drawn again only when it compares as
    // changed: whatever else a row comes to show has to be compared here.
    nonisolated static func == (lhs: MessageItem, rhs: MessageItem) -> Bool {
        lhs.id == rhs.id
            && lhs.groupIdHex == rhs.groupIdHex
            && lhs.sourceMessageIdHex == rhs.sourceMessageIdHex
            && lhs.recipientConfirmed == rhs.recipientConfirmed
            && lhs.importSource == rhs.importSource
            && lhs.retentionSeconds == rhs.retentionSeconds
            && lhs.retentionExpiresAt == rhs.retentionExpiresAt
            && lhs.sticker == rhs.sticker
            && lhs.replyTargetIdHex == rhs.replyTargetIdHex
            && lhs.senderAccountIdHex == rhs.senderAccountIdHex
            && lhs.senderName == rhs.senderName
            && lhs.publishedSenderName == rhs.publishedSenderName
            && lhs.senderPictureURL == rhs.senderPictureURL
            && lhs.senderImagePayload == rhs.senderImagePayload
            && lhs.body == rhs.body
            && lhs.wireBody == rhs.wireBody
            && lhs.showsSameNames(as: rhs)
            && lhs.sentAt == rhs.sentAt
            && lhs.timelineAt == rhs.timelineAt
            && lhs.timelineKind == rhs.timelineKind
            && lhs.isDeleted == rhs.isDeleted
            && lhs.invalidationStatus == rhs.invalidationStatus
            && lhs.isEdited == rhs.isEdited
            && lhs.editCount == rhs.editCount
            && lhs.isOutgoing == rhs.isOutgoing
            && lhs.reactions == rhs.reactions
            && lhs.reactionTotalCount == rhs.reactionTotalCount
            && lhs.omittedReactionKinds == rhs.omittedReactionKinds
            && lhs.replyContext == rhs.replyContext
            && lhs.mediaAttachments == rhs.mediaAttachments
            && lhs.customEmojiTags == rhs.customEmojiTags
            && lhs.presentation == rhs.presentation
            && lhs.poll == rhs.poll
            && lhs.unsupportedEvent == rhs.unsupportedEvent
            && lhs.groupSystemType == rhs.groupSystemType
            && lhs.agent == rhs.agent
            && lhs.timeLabel == rhs.timeLabel
            && lhs.statusLabel == rhs.statusLabel
            && lhs.metadataLabel == rhs.metadataLabel
    }

    /// Whether an item with the same `wireBody` names the people in it the same. `mentionNames` holds
    /// everyone mentioned in the loaded messages, and a change to someone else's name there does not
    /// make this a different row.
    nonisolated private func showsSameNames(as other: MessageItem) -> Bool {
        mentionNames == other.mentionNames
            || [mentionNames, other.mentionNames].allSatisfy { names in
                names.keys.allSatisfy { bech32 in
                    mentionNames[bech32] == other.mentionNames[bech32] || !wireBody.contains(bech32)
                }
            }
    }

    // Hashes a cheap, well-distributed subset of the equality fields. Hashing only a
    // subset is valid — equal values still hash equally — and keeps the message id (which
    // is unique per message) doing the bulk of the distribution work.
    nonisolated func hash(into hasher: inout Hasher) {
        hasher.combine(id)
        hasher.combine(replyTargetIdHex)
        hasher.combine(timelineAt)
        hasher.combine(isEdited)
    }
}

extension MessageItem {
    static let samples: [String: [MessageItem]] = [
        "chat-design": [
            MessageItem(
                id: "m1",
                senderName: "NVK",
                body:
                    "We should keep accounts visible all the time. Switching identities is core, not a settings errand.",
                sentAt: Date().addingTimeInterval(-4_500),
                isOutgoing: false
            ),
            MessageItem(
                id: "m2",
                senderName: "Jeff",
                body: "Agree. Narrow account rail, wider chat drawer, detail area does the heavy lifting.",
                sentAt: Date().addingTimeInterval(-3_900),
                isOutgoing: true
            ),
            MessageItem(
                id: "m3",
                senderName: "Shaka",
                body: "I will wire the app frame around MarmotKit so real accounts and chats have a place to land.",
                sentAt: Date().addingTimeInterval(-800),
                isOutgoing: false
            ),
        ],
        "chat-nvk": [
            MessageItem(
                id: "m4",
                senderName: "NVK",
                body: "Desktop should feel denser than mobile without turning into a spreadsheet.",
                sentAt: Date().addingTimeInterval(-7_600),
                isOutgoing: false
            )
        ],
        "chat-relays": [
            MessageItem(
                id: "m5",
                senderName: "Relay Ops",
                body: "Seed relays now point at the EU and US White Noise relays for the initial Marmot runtime.",
                sentAt: Date().addingTimeInterval(-90_000),
                isOutgoing: false
            )
        ],
    ]
}
