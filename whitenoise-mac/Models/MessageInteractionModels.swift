import Foundation
import MarmotKit

/// What one bubble's delivery footer should read right now — the timeline counterpart of the
/// sidebar's `ChatMessageDeliveryState`.
///
/// The core commits an own send locally *before* it publishes, and the only per-message signal it
/// exposes is `sourceMessageIdHex`, which stays nil for both "still going out" and "never made
/// it". Collapsing those two into one red error made every ordinary send flash "not delivered"
/// before settling — most visibly for media, whose larger event spends longer in the publish
/// round-trip. `.sending` covers the in-flight window; the bubble only escalates to `.failed`
/// once the send has been outstanding past `MessageItem.pendingDeliveryGrace`.
///
/// `.warning` is a message convergence invalidated after the fact (a losing branch, beyond the
/// anchor): it went out, but some of the group may not have it. Painting that red read as "unsent",
/// so red is kept for `.failed` — an own send that really did not publish.
nonisolated enum MessageDeliveryIndicator: Hashable, Sendable {
    case none
    case sending
    case delivered
    case warning
    case failed
}

/// The parts of a `MessageItem` that decide its delivery footer.
nonisolated struct MessageDeliverySignature: Hashable, Sendable {
    let messageId: String
    let sentAt: Date
    let isPendingDelivery: Bool
    let isInvalidated: Bool
    let isOutgoing: Bool
}

// `Sendable` so the timeline window/projection mapping can capture the resolved
// sender-profile map in the off-main `MessageItem.timeline(...)` closure
// (whitenoise-mac#285). All stored properties are value types, so the conformance is
// checked; `nonisolated` opts the value type out of the module's default main-actor
// isolation (`SWIFT_DEFAULT_ACTOR_ISOLATION = MainActor`), a prerequisite for `Sendable`.
/// A reactor or poll voter as a row shows them: display name and avatar resolved from cached data.
nonisolated struct ReactionReactorDisplay: Identifiable, Hashable, Sendable {
    let accountIdHex: String
    let name: String
    let sanitizedPictureURL: URL?
    let isSelf: Bool
    var id: String { accountIdHex }
}

nonisolated struct MessageReaction: Identifiable, Hashable, Sendable {
    let emoji: String
    /// Exact number of distinct reactors, which can exceed `senders.count`: the prepared
    /// conversation window carries only a bounded reactor preview per emoji.
    let count: Int
    let isOwn: Bool
    /// Account-id-hex of the reactors the viewer can list. A bounded preview from the conversation
    /// window, so it is not a complete roster when `count` is larger.
    let senders: [String]
    /// The earliest active kind-7 carrying this emoji. For a NIP-30 `:shortcode:` reaction its
    /// image is that event's attachment, which `reactionAttachment` finds under this id.
    let reactionMessageIdHex: String?

    init(emoji: String, count: Int, isOwn: Bool, senders: [String] = [], reactionMessageIdHex: String? = nil) {
        self.emoji = emoji
        self.count = count
        self.isOwn = isOwn
        self.senders = senders
        self.reactionMessageIdHex = reactionMessageIdHex
    }

    /// The custom emoji shortcode this reaction names, when it can carry an image.
    var customEmojiShortcode: String? {
        reactionMessageIdHex == nil ? nil : CustomEmojiText.reactionShortcode(emoji)
    }

    var id: String { emoji }

    var label: String {
        count > 1 ? "\(emoji) \(count)" : emoji
    }

    /// Removal goes through `unreactFromMessage`, which needs only the target message, so any
    /// reaction the viewing account holds is removable.
    var canRemoveOwnReaction: Bool {
        isOwn
    }
}

/// What picking an emoji from a reaction menu does to a message: react with it, or — when the
/// viewing account already reacted with that emoji — take the reaction back.
///
/// Re-sending an emoji the account already holds is an idempotent no-op in the core, so without
/// this the second click on a selected emoji silently does nothing. Removal goes through
/// `unreactFromMessage`, which retracts every reaction the account holds on the target; the FFI
/// has no per-emoji retraction.
nonisolated enum MessageReactionPick: Equatable {
    case add(String)
    case remove(MessageReaction)

    static func resolve(emoji: String, reactions: [MessageReaction]) -> Self {
        if let own = reactions.first(where: { $0.emoji == emoji && $0.canRemoveOwnReaction }) {
            return .remove(own)
        }
        return .add(emoji)
    }

    /// Whether this pick has to be confirmed before it is sent: a removal that may take more than
    /// the one emoji picked, since `unreactFromMessage` retracts all of the account's reactions.
    func needsConfirmation(on message: MessageItem) -> Bool {
        guard case .remove = self else { return false }
        return message.unreactMayRemoveSeveralReactions
    }

    /// The removal a confirmation should still send, re-resolved against the reactions as they are
    /// now. Nil when the account no longer holds the emoji — it was taken back on another device —
    /// and never an add: a confirmed removal must not turn into a reaction.
    func confirmedRemoval(in reactions: [MessageReaction]) -> Self? {
        guard case .remove(let held) = self,
            case .remove(let current) = Self.resolve(emoji: held.emoji, reactions: reactions)
        else { return nil }
        return .remove(current)
    }

    /// The emoji a reaction menu draws as selected.
    static func selectedEmojis(in reactions: [MessageReaction]) -> Set<String> {
        Set(reactions.lazy.filter(\.isOwn).map(\.emoji))
    }
}

/// Pure eligibility and accessibility-action copy for double-clicking a message bubble to toggle
/// the user's configured default reaction.
nonisolated enum MessageDoubleClickReaction {
    /// Only interactive, confirmed, non-deleted chat bubbles qualify: disabled on sending, failed,
    /// deleted, non-bubble rows, selection mode, active search, read-only chats (pending
    /// invitations, left/ended/blocked chats), and moderation/reader previews.
    static func isEligible(
        message: MessageItem,
        deliveryIndicator: MessageDeliveryIndicator,
        isSelectionMode: Bool,
        isSearchActive: Bool,
        isReadOnly: Bool,
        isPreview: Bool = false
    ) -> Bool {
        guard message.supportsChatActions, message.canReact else { return false }
        guard !isSelectionMode, !isSearchActive, !isReadOnly, !isPreview else { return false }
        guard deliveryIndicator != .sending, deliveryIndicator != .failed else { return false }
        guard !message.isPendingDelivery, !message.isLocalPublishFailure else { return false }
        return true
    }

    /// VoiceOver action label for toggling `emoji` on `reactions`.
    static func accessibilityActionTitle(
        emoji: String,
        reactions: [MessageReaction],
        locale: Locale
    ) -> String {
        switch MessageReactionPick.resolve(emoji: emoji, reactions: reactions) {
        case .add:
            String(format: L10n.string("React with %@", locale: locale), emoji)
        case .remove:
            String(format: L10n.string("Remove %@ reaction", locale: locale), emoji)
        }
    }
}

/// One message's reactions as a conversation window prepares them: the per-emoji tallies plus the
/// exact aggregates for kinds the window left out.
nonisolated struct PreparedMessageReactions: Hashable {
    let reactions: [MessageReaction]
    /// Exact reaction total across every kind, including omitted ones.
    let totalCount: Int
    /// Emoji kinds past the window's cap, absent from `reactions`.
    let omittedKinds: Int
}

nonisolated struct MessageReplyContext: Hashable, Sendable {
    let targetMessageId: String
    /// `var` so a private-nickname write can relabel a quote already on screen without
    /// re-projecting the timeline. See `MessageItem.applyingSenderNickname(_:)`.
    var senderName: String
    /// `var` so a private-nickname write can relabel a mention in the quote; see
    /// `relabelingMentions(with:)`.
    var body: String
    /// The quoted author's account, so a quote of the viewer's own message can say "You". Nil
    /// where the quote is built without one (a reply draft, a preview).
    var senderAccountIdHex: String? = nil
    /// The core's parse `body` was flattened from, kept so a nickname change can rename a mention
    /// in the quote without re-projecting the timeline. Nil when `body` is a label or plaintext.
    var bodyTokens: MarkdownDocumentFfi? = nil

    /// The quote re-flattened with `mentionNames`, or nil when it has no parse or reads the same.
    nonisolated func relabelingMentions(with mentionNames: MarkdownMentionNames) -> MessageReplyContext? {
        guard let bodyTokens, let relabeled = MarkdownPlainText.flatten(bodyTokens, mentionNames: mentionNames),
            relabeled != body
        else { return nil }
        var copy = self
        copy.body = relabeled
        return copy
    }

    // `bodyTokens` is left out: `body` is what it renders to, and comparing the tree would walk it
    // every time a transcript row is diffed (see `MessageItem`'s `==`).
    nonisolated static func == (lhs: MessageReplyContext, rhs: MessageReplyContext) -> Bool {
        lhs.targetMessageId == rhs.targetMessageId
            && lhs.senderName == rhs.senderName
            && lhs.body == rhs.body
            && lhs.senderAccountIdHex == rhs.senderAccountIdHex
    }

    nonisolated func hash(into hasher: inout Hasher) {
        hasher.combine(targetMessageId)
        hasher.combine(senderName)
        hasher.combine(body)
        hasher.combine(senderAccountIdHex)
    }
}

nonisolated struct MessageEditContext: Hashable {
    let targetMessageId: String
    let senderName: String
    let originalWireBody: String
    let preservedDraft: String
    let preservedMentionSelections: [ComposerMentionSelection]
    let preservedReplyContext: MessageReplyContext?
    let preservedMediaAttachments: [PendingMediaAttachment]
}

nonisolated enum MessagePresentation: Hashable, Sendable {
    case chat
    case agentActivity
    case agentOperation
    case groupSystem
    /// A kind-1068 poll. A row carrying MDK's projected tally (`MessageItem.poll`) renders as a
    /// votable poll card; a malformed one has no tally and names the question in a notice
    /// instead of passing it off as a message.
    case poll
    case unsupported

    var isChatBubble: Bool {
        self == .chat
    }

    var systemImage: String {
        switch self {
        case .chat:
            return "text.bubble"
        case .agentActivity:
            return "waveform.path"
        case .agentOperation:
            return "hammer"
        case .groupSystem:
            return "person.2"
        case .poll:
            return "chart.bar.xaxis"
        case .unsupported:
            return "questionmark.bubble"
        }
    }

    var debugLabel: String {
        switch self {
        case .chat:
            return "chat"
        case .agentActivity:
            return "agent-activity"
        case .agentOperation:
            return "agent-operation"
        case .groupSystem:
            return "group-system"
        case .poll:
            return "poll"
        case .unsupported:
            return "unsupported"
        }
    }
}

/// Durable provenance for a projected deletion tombstone. Keeping this app-owned avoids
/// leaking generated FFI types into SwiftUI while still distinguishing moderation from an
/// author's own deletion.
nonisolated enum MessageDeletionSource: Hashable, Sendable {
    case unknown
    case author
    case admin
}

/// Which delete scopes the local account may perform on one message. Derived from conversation
/// type, message ownership, and the local account's admin role in *this* conversation.
///
/// Delete-for-me hides the message locally and never publishes. Delete-for-everyone publishes a
/// group-wide tombstone (self-retraction, or an admin moderating another member's group message).
/// A direct message is never removable for everyone by anyone but its author — an admin role from
/// another group, or an admin flag on a DM's own two-member group, must never grant it, which the
/// `isGroup` guard below enforces structurally.
nonisolated struct MessageDeletionCapability: Equatable {
    let canDeleteForMe: Bool
    let canDeleteForEveryone: Bool

    static let none = MessageDeletionCapability(canDeleteForMe: false, canDeleteForEveryone: false)

    var canDelete: Bool { canDeleteForMe || canDeleteForEveryone }

    /// - Parameters:
    ///   - isActionable: a real, non-deleted message bubble the user can act on.
    ///   - isDirectConversation: a two-member direct message rather than a group.
    ///   - isOwnMessage: the local account authored the message.
    ///   - isSelfGroupAdmin: the local account is admin/owner of THIS group. Ignored for DMs.
    static func resolve(
        isActionable: Bool,
        isDirectConversation: Bool,
        isOwnMessage: Bool,
        isSelfGroupAdmin: Bool
    ) -> MessageDeletionCapability {
        guard isActionable else { return .none }
        let forEveryone = isOwnMessage || (!isDirectConversation && isSelfGroupAdmin)
        return MessageDeletionCapability(canDeleteForMe: true, canDeleteForEveryone: forEveryone)
    }
}

/// Which of the two deletions the user chose: hide on this device, or remove for every member.
nonisolated enum MessageDeletionScope: Equatable {
    case forMe
    case forEveryone
}

/// Immutable account/conversation scope captured when a deletion action is opened. Confirmation
/// and async mutation paths use this instead of consulting the workspace's mutable selection.
nonisolated struct MessageDeletionTarget: Hashable {
    let message: MessageItem
    let accountId: String
    let accountRef: String
    let groupIdHex: String
    let isDirectConversation: Bool
    let isSelfGroupAdmin: Bool
}

/// Where an imported chat-history row came from. The device is named by its roster slot so the
/// name shown follows renames (`DeviceLinkingViewModel.deviceName(slotIdHex:fallback:)`); `label` is
/// what MDK reported with the row, for when the slot is no longer listed.
nonisolated enum MessageImportSource: Hashable, Sendable {
    case device(slotIdHex: String, label: String)
    case backup
}

nonisolated struct TimelineMessageDisplayItem: Identifiable {
    let message: MessageItem
    let dayLabel: String?

    var id: String { message.id }

    static func make(
        from messages: [MessageItem],
        now: Date = Date(),
        calendar: Calendar = .autoupdatingCurrent,
        locale: Locale = AppLanguage.currentLocale
    ) -> [TimelineMessageDisplayItem] {
        var previousDate: Date?
        return messages.map { message in
            let beginsDay = previousDate.map { !calendar.isDate($0, inSameDayAs: message.sentAt) } ?? true
            previousDate = message.sentAt
            return TimelineMessageDisplayItem(
                message: message,
                dayLabel: beginsDay
                    ? DisplayText.timelineDayLabel(
                        for: message.sentAt,
                        now: now,
                        calendar: calendar,
                        locale: locale
                    )
                    : nil
            )
        }
    }
}
