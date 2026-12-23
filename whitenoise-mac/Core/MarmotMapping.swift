import Foundation
import MarmotKit
import OSLog

nonisolated extension AccountItem {
    init(summary: AccountSummaryFfi) {
        let accountRef = summary.label.isEmpty ? summary.accountIdHex : summary.label
        let title = summary.label.isEmpty ? DisplayText.short(accountRef) : summary.label
        self.init(
            id: accountRef,
            accountRef: accountRef,
            displayName: title,
            accountIdHex: summary.accountIdHex,
            localSigning: summary.localSigning,
            externalSigning: summary.externalSigning,
            isRunning: summary.running,
            signedOut: summary.signedOut,
            unlinked: summary.unlinked
        )
    }
}

extension GroupMemberDetailsFfi {
    /// The viewer's private nickname for this member, or nil where none applies.
    ///
    /// Keyed on `memberIdHex` — the member's pubkey — because that is what a nickname is stored
    /// against everywhere else (`groupDetailsSnapshot`, `requestPeerProfileRefresh`). `account`
    /// is the local account *label*, not an id, so it must never be used here.
    ///
    /// Self rows never take one: `ContactNicknames.owner` refuses to write a nickname for one of
    /// this device's accounts, but an account added *after* someone nicknamed it still has the
    /// old entry on file, and it must not surface as your own name.
    nonisolated func nickname(from nicknames: ContactNicknames) -> String? {
        isSelf ? nil : nicknames.nickname(forContactAccountIdHex: memberIdHex)
    }

    /// Projects a group member FFI record into a message-search sender filter option, applying
    /// canonical id normalization, self detection, private nicknames, and blocked-sender exclusion.
    nonisolated func messageSearchSenderOption(
        localAccountIdHex: String?,
        localDisplayName: String,
        nicknames: ContactNicknames,
        isBlocked: Bool = false,
        fallbackDisplayName: (String) -> String? = { _ in nil }
    ) -> MessageSearchSenderOption? {
        let id = memberIdHex.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !id.isEmpty else { return nil }
        let selfHex = localAccountIdHex?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let isOwnMember = isSelf || (selfHex.map { !$0.isEmpty && id == $0 } ?? false)
        if !isOwnMember, isBlocked { return nil }
        let resolvedName: String
        if isOwnMember {
            resolvedName = PeerDisplayText.sanitize(localDisplayName) ?? Self.abbreviatedMemberId(id)
        } else if let nickname = nickname(from: nicknames) {
            resolvedName = nickname
        } else if let displayName = PeerDisplayText.sanitize(displayName) {
            resolvedName = displayName
        } else if let fallback = PeerDisplayText.sanitize(fallbackDisplayName(id)) {
            resolvedName = fallback
        } else {
            resolvedName = Self.abbreviatedMemberId(id)
        }
        return MessageSearchSenderOption(accountIdHex: id, displayName: resolvedName, isSelf: isOwnMember)
    }

    private nonisolated static func abbreviatedMemberId(_ value: String) -> String {
        guard value.count > 12 else { return value }
        return "\(value.prefix(8))…\(value.suffix(4))"
    }
}

extension ConversationWindowSnapshotFfi {
    /// The newest non-deleted row in this snapshot that MDK counts as unread activity.
    ///
    /// Reading directly from the authoritative snapshot lets commands such as Mark as Read target
    /// the exact page that established `hasMoreAfter == false`, even while the UI observer is
    /// still presenting that page into the workspace's timeline store.
    nonisolated func latestReadableActivityMarker(
        inAuthoritativeGroup isAuthoritativeGroup: Bool
    ) -> ReadMarker? {
        for row in messages.reversed() {
            let record = row.timeline
            guard !record.deleted else { continue }
            let presentation = MessageItem.presentation(for: record.kind, thread: record.thread)
            let groupSystemType =
                presentation == .groupSystem
                ? record.groupSystem?.systemType ?? MessageItem.tagValue("system", in: record.tags)
                : nil
            if MessageItem.countsAsReadActivity(
                presentation: presentation,
                groupSystemType: groupSystemType,
                inAuthoritativeGroup: isAuthoritativeGroup
            ) {
                return ReadMarker(
                    sentAt: Date(timeIntervalSince1970: TimeInterval(record.timelineAt)),
                    messageId: record.messageIdHex
                )
            }
        }
        return nil
    }

    /// Maps the bounded identity table carried by a complete conversation snapshot into the
    /// renderer's value type. The only host-side overlay is the viewer's private nickname; no
    /// profile, directory, or group-member lookup is allowed on this path.
    func senderProfiles(
        activeAccount: AccountItem,
        nicknames: ContactNicknames,
        avatarBytesByReference: [String: AvatarBytesFfi] = [:]
    ) -> [String: ChatPeerProfile] {
        identities.reduce(into: [String: ChatPeerProfile]()) { result, identity in
            let publishedName = PeerDisplayText.sanitize(identity.displayName)
            let nickname =
                identity.accountIdHex == activeAccount.accountIdHex
                ? nil : nicknames.nickname(forContactAccountIdHex: identity.accountIdHex)
            let pictureURL: String?
            switch identity.avatar {
            case .remoteImage(let url, _):
                pictureURL = url.nilIfBlank
            case .encryptedGroupImage, .placeholder:
                pictureURL = nil
            }
            result[identity.accountIdHex] = ChatPeerProfile(
                accountIdHex: identity.accountIdHex,
                displayName: nickname ?? publishedName,
                publishedDisplayName: nickname == nil ? nil : publishedName,
                pictureURL: pictureURL,
                imagePayload: AvatarAssetReads.drawablePayload(
                    identity.avatarAsset?.reference.flatMap { avatarBytesByReference[$0] }
                )
            )
        }
    }

    /// Maps the complete conversation window's bounded mention references through the identity
    /// table carried by that same snapshot. The core owns the published presentation; the host's
    /// only overlay is the viewer's private nickname.
    ///
    /// Mention Markdown is keyed by the canonical npub embedded in the message body, while the
    /// prepared snapshot intentionally keys identities and references by account-id hex. The
    /// supplied conversion closes that representation gap without issuing profile or directory
    /// reads from a row-rendering path.
    func mentionNames(
        activeAccount: AccountItem,
        nicknames: ContactNicknames,
        npubForAccountIdHex: (String) -> String?
    ) -> MarkdownMentionNames {
        let referencedAccountIDs = Set(
            messages.flatMap { message in
                message.references.mentions + message.references.replyMentions
            }
        )
        guard !referencedAccountIDs.isEmpty else { return [:] }

        let identitiesByAccountID = Dictionary(
            identities.map { ($0.accountIdHex, $0) },
            uniquingKeysWith: { _, latest in latest }
        )
        return referencedAccountIDs.reduce(into: MarkdownMentionNames()) { names, accountIdHex in
            guard let npub = npubForAccountIdHex(accountIdHex)?.nilIfBlank else { return }
            let published = identitiesByAccountID[accountIdHex]
                .flatMap { PeerDisplayText.sanitize($0.displayName) }
            let nickname =
                accountIdHex == activeAccount.accountIdHex
                ? nil : nicknames.nickname(forContactAccountIdHex: accountIdHex)
            guard let name = nickname ?? published else { return }
            names[npub] = name
        }
    }

    /// Each row's prepared reactions keyed by message id. The window's `timeline.reactions` is
    /// always empty, so this is the only reaction source for a conversation snapshot.
    func preparedReactions(activeAccountIdHex: String) -> [String: PreparedMessageReactions] {
        Dictionary(
            messages.map { message in
                let reactions = message.references.reactions
                return (
                    message.timeline.messageIdHex,
                    PreparedMessageReactions(
                        reactions: MessageReaction.prepared(reactions, activeAccountIdHex: activeAccountIdHex),
                        totalCount: Int(clamping: reactions.totalCount),
                        omittedKinds: Int(clamping: reactions.omittedKinds)
                    )
                )
            },
            uniquingKeysWith: { _, latest in latest }
        )
    }
}

nonisolated extension RememberedDirectPeer {
    /// The peer a prepared chat-list row presents, or nil when it presents none — a group, a
    /// named conversation, or a direct chat this account has left.
    ///
    /// A name and picture from the peer's own profile always win. MDK's fallback title for a peer
    /// with no profile name is kept only as a last resort — when nothing is recorded for that same
    /// peer — so a chat with a profile-less peer still has more than truncated hex to go by once
    /// this account leaves it, and never overwrites a real name recorded earlier.
    init?(presented: PresentedChatRowFfi, recorded: RememberedDirectPeer?) {
        let presentation = presented.presentation
        guard presented.row.conversationKind == .direct,
            PeerDisplayText.sanitize(presented.row.groupName) == nil,
            let peerId = presentation.peerId?.nilIfBlank
        else { return nil }
        var displayName: String?
        var fallbackName: String?
        if case .literal(let text) = presentation.title {
            switch presentation.titleSource {
            case .peerProfile: displayName = PeerDisplayText.sanitize(text)
            case .peerFallback: fallbackName = PeerDisplayText.sanitize(text)
            case .group, .groupFallback, .unknownFallback: break
            }
        }
        var pictureURL: String?
        if presentation.avatarSource == .peerProfile, case .remoteImage(let url, _) = presentation.avatar {
            pictureURL = url.nilIfBlank
        }
        if let recorded, recorded.accountIdHex == peerId {
            displayName = displayName ?? recorded.displayName
            pictureURL = pictureURL ?? recorded.pictureURL
        }
        self.init(accountIdHex: peerId, displayName: displayName ?? fallbackName, pictureURL: pictureURL)
    }
}

extension PresentedChatRowFfi {
    /// Whether the line this row previews carries a canonical `@npub1…` mention, so it needs the
    /// group's mention names to read as a person rather than as bech32.
    ///
    /// Callers ask before building those names: they come from the group roster, and a row that
    /// mentions nobody has no reason to read — or observe — a roster at all.
    nonisolated var previewMentionsAnyone: Bool {
        let text: String?
        switch preview {
        case .draft(let draft):
            text = draft.text
        case .message:
            text = row.lastMessage?.plaintext
        case .invitation, .empty:
            text = nil
        }
        return text?.contains("@npub1") == true
    }

    /// Account ids whose kind:0 profile MDK has not yet projected for this prepared chat-list
    /// snapshot: direct-chat peers still on fallback presentation, and non-self last-message
    /// senders in groups whose preview carries no resolved sender name.
    nonisolated static func unresolvedPeerProfileIds(
        in rows: some Sequence<PresentedChatRowFfi>,
        activeAccountIdHex: String
    ) -> [String] {
        var ids: [String] = []
        for prepared in rows {
            if PeerDisplayText.sanitize(prepared.row.groupName) == nil,
                let peerId = prepared.presentation.peerId?.nilIfBlank,
                (prepared.presentation.titleSource == .peerFallback
                    && prepared.presentation.avatarSource == .peerFallback)
                    || prepared.presentation.resolution == .fallback
            {
                ids.append(peerId)
            }
            if prepared.row.conversationKind == .group,
                let lastMessage = prepared.row.lastMessage,
                let sender = lastMessage.sender.nilIfBlank,
                sender != activeAccountIdHex,
                PeerDisplayText.sanitize(lastMessage.senderDisplayName) == nil
            {
                ids.append(sender)
            }
        }
        return ids
    }
}

extension ChatSelfMembership {
    nonisolated init(_ membership: SelfMembershipFfi) {
        switch membership {
        case .member:
            self = .member
        case .left:
            self = .left
        case .removed:
            self = .removed
        case .deviceRemoved:
            self = .deviceRemoved
        }
    }
}

extension ChatItem {
    init(
        row: ChatListRowFfi,
        activeAccountIdHex: String?,
        directPeer: ChatPeerProfile? = nil,
        groupAvatarURL: String? = nil,
        groupImagePayload: DownloadedMediaPayload? = nil,
        selectedAvatarPayload: DownloadedMediaPayload? = nil,
        mentionNames: MarkdownMentionNames = [:],
        nicknames: ContactNicknames = .none
    ) {
        let groupName = PeerDisplayText.sanitize(row.groupName) ?? ""
        // MDK classifies any conversation carrying a group name as a group whatever its member
        // count (`conversation_kind`: a non-blank name returns `Group` before member count is even
        // consulted). Naming a two-person chat is the user saying "this is the group Book club",
        // not "this is my DM with Alice" — so a named row drops the direct-peer projection its
        // one-other-member roster resolves, which would otherwise win `resolvedTitle` and replace
        // the name they typed with the other member's name.
        //
        // Keyed on the name rather than on `.group`: MDK also reports `.group` for a conversation
        // whose roster has emptied out, and that case is exactly where the remembered/recovered
        // peer is the only thing left that can name the chat.
        let peer = groupName.isEmpty ? directPeer : nil
        let peerName = PeerDisplayText.sanitize(peer?.displayName)
        let projectedTitle = PeerDisplayText.sanitize(row.title) ?? ""
        let fallbackId = peer?.accountIdHex ?? row.groupIdHex
        let title = Self.resolvedTitle(
            peerName: peerName,
            projectedTitle: projectedTitle,
            groupName: groupName,
            fallbackId: fallbackId
        )

        let publishedTitle = peer?.publishedDisplayName?.nilIfBlank.map { peerPublishedName in
            Self.resolvedTitle(
                peerName: PeerDisplayText.sanitize(peerPublishedName),
                projectedTitle: projectedTitle,
                groupName: groupName,
                fallbackId: fallbackId
            )
        }
        let preview = row.lastMessage.map {
            ChatItem.previewProjection(
                for: $0,
                activeAccountIdHex: activeAccountIdHex,
                mentionNames: mentionNames,
                nicknames: nicknames
            )
        }
        // MDK owns durable chat ordering. `updatedAt` includes maintenance-only
        // writes and must not make a conversation jump in the sidebar.
        let timestamp = row.activitySortAt > 0 ? row.activitySortAt : row.conversationCreatedAt
        let updatedAt = timestamp > 0 ? Date(timeIntervalSince1970: TimeInterval(timestamp)) : nil
        // The row prints the last message's own time. `activitySortAt` also moves when linking
        // imports history, which would stamp every imported chat with the moment it arrived.
        let lastMessageAt = row.lastMessage.flatMap {
            $0.timelineAt > 0 ? Date(timeIntervalSince1970: TimeInterval($0.timelineAt)) : nil
        }
        let isDirect = row.conversationKind == .direct || peer != nil
        let subtitle: String
        if row.archived {
            subtitle = L10n.string("Archived")
        } else if isDirect {
            subtitle = L10n.string("Direct message")
        } else if !groupName.isEmpty {
            subtitle = groupName
        } else {
            subtitle = L10n.string("Group message")
        }

        self.init(
            id: row.groupIdHex,
            title: title,
            publishedTitle: publishedTitle,
            subtitle: subtitle,
            // Empty means "no last message"; `ChatItem.previewPlaceholder(locale:)` decides what
            // the row says instead, since that answer is localized and invite-dependent.
            preview: preview?.text ?? "",
            previewAttachmentKind: preview?.attachmentKind,
            previewAttribution: preview?.attribution,
            previewSystemEvent: preview?.systemEvent,
            updatedAt: updatedAt,
            lastMessageAt: lastMessageAt,
            avatarSeed: peer?.accountIdHex ?? row.groupIdHex,
            directPeerAccountIdHex: peer?.accountIdHex,
            pictureURL: peer?.pictureURL ?? groupAvatarURL,
            // MDK's own retained bytes for the avatar it selected apply to direct chats as well:
            // for a DM they are the peer's picture. Only the legacy encrypted-group payload is
            // group-only.
            groupImagePayload: selectedAvatarPayload ?? (isDirect ? nil : groupImagePayload),
            groupImageHashHex: isDirect ? nil : row.avatar?.imageHashHex.nilIfBlank,
            unreadCount: Int(clamping: row.unreadCount),
            hasUnread: row.hasUnread,
            manuallyMarkedUnread: row.manuallyMarkedUnread,
            unreadMentionCount: Int(clamping: row.unreadMentionCount),
            isDirect: isDirect,
            hasAuthoritativeConversationKind: row.conversationKind != .unknown,
            isAuthoritativeGroup: row.conversationKind == .group,
            muted: row.muted,
            mutedUntilMs: row.mutedUntilMs,
            leaveRequestPending: row.leaveRequestPending,
            leaveBlocked: row.leaveBlocked,
            latestMessageDelivery: ChatMessageDeliveryState(row.lastMessage?.deliveryState),
            pendingConfirmation: row.pendingConfirmation,
            selfMembership: ChatSelfMembership(row.selfMembership),
            lifecycle: GroupLifecycle(lifecycleState: row.lifecycleState, disbanding: row.disbanding)
        )
    }

    private static func resolvedTitle(
        peerName: String?,
        projectedTitle: String,
        groupName: String,
        fallbackId: String
    ) -> String {
        if let peerName, !peerName.isEmpty {
            return peerName
        }
        if !projectedTitle.isEmpty {
            return projectedTitle
        }
        if !groupName.isEmpty {
            return groupName
        }
        return DisplayText.short(fallbackId)
    }

    /// A chat row's last-message text together with the media glyph that belongs beside it.
    ///
    /// Both come out of one pass so a row can never pair a photo glyph with a plain-text
    /// preview, or drop the glyph from a preview that reads "Photo".
    private struct PreviewProjection {
        let text: String
        var attachmentKind: ChatPreviewAttachmentKind?
        var attribution: ChatPreviewAttribution?
        var systemEvent: ChatPreviewSystemEvent?
    }

    /// The viewer's private label for `accountIdHex` in a chat-list preview, or nil where none
    /// applies. Your own account never takes one: an account added *after* someone nicknamed it
    /// still has the old entry on file, and it must not surface as your own name.
    private static func previewNickname(
        for accountIdHex: String?,
        activeAccountIdHex: String?,
        nicknames: ContactNicknames
    ) -> String? {
        // Ahead of the normalizing below, which allocates: this runs for every row on every
        // sidebar recompute, and most accounts have nicknamed nobody.
        guard !nicknames.isEmpty else { return nil }
        guard let accountIdHex = accountIdHex?.nilIfBlank else { return nil }
        if let activeAccountIdHex = activeAccountIdHex?.nilIfBlank,
            ContactNicknames.normalizedHex(activeAccountIdHex) == ContactNicknames.normalizedHex(accountIdHex)
        {
            return nil
        }
        return PeerDisplayText.sanitize(nicknames.nickname(forContactAccountIdHex: accountIdHex))
    }

    /// The names a chat-list preview has for a group-system event's actor and subject. The row
    /// carries no roster, so these are MDK's names on the event itself, with your nickname for
    /// either person taking precedence as it does in the timeline — "Alice made Bobby an admin"
    /// in the sidebar as well as in the chat once you have nicknamed Bob "Bobby".
    private static func systemPreviewEvent(
        for preview: ChatListMessagePreviewFfi,
        activeAccountIdHex: String?,
        nicknames: ContactNicknames
    ) -> ChatPreviewSystemEvent? {
        guard let event = preview.groupSystem else { return nil }
        var publishedNames: [String: String] = [:]
        var appliedNicknames: [String: String] = [:]
        func record(_ accountIdHex: String?, publishedName: String?) {
            guard let accountIdHex = accountIdHex?.nilIfBlank else { return }
            // Compared as `previewNickname` compares ids, so the two cannot disagree on who is who.
            let isSender =
                ContactNicknames.normalizedHex(accountIdHex) == ContactNicknames.normalizedHex(preview.sender)
            publishedNames[accountIdHex] =
                PeerDisplayText.sanitize(publishedName)
                ?? (isSender ? PeerDisplayText.sanitize(preview.senderDisplayName) : nil)
            appliedNicknames[accountIdHex] = previewNickname(
                for: accountIdHex,
                activeAccountIdHex: activeAccountIdHex,
                nicknames: nicknames
            )
        }
        record(event.actorAccountIdHex, publishedName: event.actorDisplayName)
        record(event.subjectAccountIdHex, publishedName: event.subjectDisplayName)
        return ChatPreviewSystemEvent(
            event: event,
            activeAccountIdHex: activeAccountIdHex,
            publishedNames: publishedNames,
            nicknames: appliedNicknames
        )
    }

    private static func previewProjection(
        for preview: ChatListMessagePreviewFfi,
        activeAccountIdHex: String?,
        mentionNames: MarkdownMentionNames = [:],
        nicknames: ContactNicknames = .none
    ) -> PreviewProjection {
        if preview.deleted {
            let text =
                preview.deletionSource == .admin
                ? MessageItem.deletionText(source: preview.deletionSource, isOutgoing: false)
                : L10n.string("Message deleted")
            return PreviewProjection(text: text)
        }

        let presentation = MessageItem.presentation(for: preview.kind, thread: nil, isChatActivity: true)
        if presentation == .poll {
            return PreviewProjection(text: MessageItem.pollLabel(question: preview.plaintext))
        }
        // A GIF travels as its GIPHY envelope; the row names it rather than showing the CDN URL.
        let giphyLabel =
            presentation.isChatBubble ? RemoteGiphyMedia.envelopePreviewText(for: preview.plaintext) : nil
        // A group-system row reads exactly as the timeline draws it: localized from MDK's structured
        // event, never from the event's English `text`.
        let systemEvent =
            presentation == .groupSystem
            ? systemPreviewEvent(for: preview, activeAccountIdHex: activeAccountIdHex, nicknames: nicknames)
            : nil
        let systemEventText = systemEvent?.text
        let text =
            giphyLabel
            ?? systemEventText
            ?? MessageItem.displayText(
                presentation: presentation,
                plaintext: preview.plaintext,
                tags: [],
                deleted: preview.deleted,
                hasMediaAttachments: false
            )
        let sourceTextIsEmpty = preview.plaintext.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        let isStickerOnlyChat =
            presentation.isChatBubble && sourceTextIsEmpty && preview.sticker != nil && preview.attachmentCount == 0
        let isMediaOnlyChat =
            presentation.isChatBubble
            && sourceTextIsEmpty
            && (preview.attachmentCount > 0 || text == L10n.string("Unsupported message"))
        // Resolve the body first so the sender prefix applies to media-only previews too, not
        // just text — otherwise a group attachment shows up unattributed.
        let body: String
        // A captioned attachment shows its caption, so the glyph is the only thing marking the
        // row as media; a media-only preview gets it alongside the "Photo"/"2 videos" wording.
        var attachmentKind: ChatPreviewAttachmentKind?
        if isStickerOnlyChat {
            body = L10n.string("Sticker")
        } else if text.isEmpty || isMediaOnlyChat {
            body =
                presentation.isChatBubble
                ? attachmentPreview(kind: preview.attachmentKind, count: preview.attachmentCount)
                : L10n.string("Unsupported message")
            attachmentKind = presentation.isChatBubble ? ChatPreviewAttachmentKind(preview.attachmentKind) : nil
        } else if presentation.isChatBubble, giphyLabel == nil,
            let flattened = MarkdownPlainText.flatten(preview.contentTokens, mentionNames: mentionNames)
        {
            // The bubble renders the core's Markdown parse, so the row reads the same words
            // without the syntax: `**bold**` is "bold", a link is its label, a mention its name.
            body = flattened
            attachmentKind =
                preview.attachmentCount > 0
                ? ChatPreviewAttachmentKind(preview.attachmentKind)
                : nil
        } else {
            // No parse to read (an older row, or text that is all syntax): the plaintext, with
            // canonical mentions still named.
            body = MentionDisplayResolver.resolve(in: text, mentionNames: mentionNames)
            attachmentKind =
                presentation.isChatBubble && preview.attachmentCount > 0
                ? ChatPreviewAttachmentKind(preview.attachmentKind)
                : nil
        }
        guard presentation.isChatBubble else {
            return PreviewProjection(
                text: body,
                attachmentKind: attachmentKind,
                // Kept only when the line is the event's own wording, which is what a nickname
                // change rewords in place.
                systemEvent: systemEventText != nil && body == systemEventText ? systemEvent : nil
            )
        }

        // Your own last word is attributed to you, the way the other clients do it, so a row you
        // spoke in last does not read as though the peer did. Localized as a whole template
        // because the separator is not ": " in every language.
        if let activeAccountIdHex, !activeAccountIdHex.isEmpty, preview.sender == activeAccountIdHex {
            return PreviewProjection(
                text: String(format: L10n.string("You: %@"), body),
                attachmentKind: attachmentKind
            )
        }

        // A private nickname outranks the published name here exactly as it does in the row title —
        // the last sender is the same person under the same label.
        let publishedSenderName = PeerDisplayText.sanitize(preview.senderDisplayName)
        let senderNickname = previewNickname(
            for: preview.sender,
            activeAccountIdHex: activeAccountIdHex,
            nicknames: nicknames
        )
        return PreviewProjection(
            text: attributedPreviewText(body: body, senderName: senderNickname ?? publishedSenderName),
            attachmentKind: attachmentKind,
            // Only a sender the row can name is relabelable; an unidentified one still gets
            // whatever name came with the preview, it just cannot be renamed in place.
            attribution: preview.sender.nilIfBlank.map { sender in
                ChatPreviewAttribution(
                    senderAccountIdHex: sender,
                    publishedSenderName: publishedSenderName,
                    body: body
                )
            }
        )
    }

    private static func attachmentPreview(kind: ChatListAttachmentKindFfi?, count: UInt32) -> String {
        guard count > 1 else {
            switch kind {
            case .photo:
                return L10n.string("Photo")
            case .video:
                return L10n.string("Video")
            case .audio:
                return L10n.string("Audio")
            case .file:
                return L10n.string("File")
            case .mixed, .none:
                return L10n.string("Attachment")
            }
        }
        switch kind {
        case .photo:
            return L10n.plural("%lld photos", Int64(count))
        case .video:
            return L10n.plural("%lld videos", Int64(count))
        case .audio:
            return L10n.plural("%lld audio clips", Int64(count))
        case .file:
            return L10n.plural("%lld files", Int64(count))
        case .mixed, .none:
            return L10n.plural("%lld attachments", Int64(count))
        }
    }

}

extension ChatPreviewAttachmentKind {
    /// A missing kind still means "there is an attachment here" — the core reports `nil` for a
    /// media type it does not classify, and for legacy rows that predate the kind field.
    nonisolated init(_ kind: ChatListAttachmentKindFfi?) {
        switch kind {
        case .photo:
            self = .photo
        case .video:
            self = .video
        case .audio:
            self = .audio
        case .file:
            self = .file
        case .mixed, .none:
            self = .mixed
        }
    }
}

extension ChatMessageDeliveryState {
    nonisolated init(_ state: ChatListMessageDeliveryStateFfi?) {
        switch state {
        case .pending:
            self = .pending
        case .delivered:
            self = .delivered
        case .failed:
            self = .failed
        case .notApplicable, .none:
            self = .notApplicable
        }
    }
}

extension MessageDeletionSource {
    nonisolated init(_ source: DeletionSourceFfi) {
        switch source {
        case .unknown:
            self = .unknown
        case .author:
            self = .author
        case .admin:
            self = .admin
        }
    }
}

nonisolated enum MessageEditMutation: Equatable, Sendable {
    case upsert(MessageEditOverlay)
    case retract(editMessageIdHex: String)
}

/// One revision of an edited message for the edit-history viewer: the original, then each
/// accepted edit. `date` is derived from the record's second-granular `timelineAt`.
nonisolated struct MessageEditVersion: Identifiable, Equatable, Sendable {
    let id: String
    let text: String
    let date: Date
    let isOriginal: Bool
}

nonisolated struct MessageEditOverlay: Equatable, Sendable {
    let targetMessageIdHex: String
    let editMessageIdHex: String
    let sender: String
    let plaintext: String
    let timelineAt: UInt64
    /// The core's Markdown parse of `plaintext`, so the edited bubble keeps its formatting and
    /// mention links. `nil` renders the edit as plain text with mentions resolved into it.
    var contentTokens: MarkdownDocumentFfi? = nil

    static func mutations(from records: [TimelineMessageRecordFfi]) -> [MessageEditMutation] {
        records.compactMap { record in
            guard record.kind == MarmotTimelineKind.messageEdit else { return nil }
            if record.deleted || record.invalidationStatus != nil {
                return .retract(editMessageIdHex: record.messageIdHex)
            }
            guard let targetId = editTargetMessageId(in: record.tags) else {
                return .retract(editMessageIdHex: record.messageIdHex)
            }
            return .upsert(
                MessageEditOverlay(
                    targetMessageIdHex: targetId,
                    editMessageIdHex: record.messageIdHex,
                    sender: record.sender,
                    plaintext: record.plaintext,
                    timelineAt: record.timelineAt,
                    contentTokens: record.contentTokens
                )
            )
        }
    }

    static func shouldPrefer(_ candidate: MessageEditOverlay, over existing: MessageEditOverlay?) -> Bool {
        guard let existing else { return true }
        if candidate.timelineAt != existing.timelineAt {
            return candidate.timelineAt > existing.timelineAt
        }
        return candidate.editMessageIdHex > existing.editMessageIdHex
    }

    fileprivate static func editTargetMessageId(in tags: [MessageTagFfi]) -> String? {
        tags.lazy
            .filter { $0.values.first == "e" }
            .compactMap { $0.values.dropFirst().first?.nilIfBlank }
            .first
    }
}

// The whole timeline record → view-model transformation is pure (it only reads the
// `Sendable` FFI record and the resolved sender-profile map) and is deliberately run
// off the main actor while mapping a window/projection so the attributed-string /
// Markdown-AST build and media-JSON parse do not block the UI thread. `nonisolated`
// opts these out of the module's default main-actor isolation
// (`SWIFT_DEFAULT_ACTOR_ISOLATION = MainActor`) so they can be called from the
// `@Sendable` off-main closure in `WorkspaceState+Timeline`. See whitenoise-mac#285.
nonisolated extension MessageItem {
    /// `importedFrom` is device-only and carries the label; the typed provenance also covers
    /// backups, so either one marks the row imported.
    static func importSource(
        provenance: HistoryImportProvenanceFfi?, importedFrom: HistoryImportSourceFfi?
    ) -> MessageImportSource? {
        switch provenance {
        case .backup: return .backup
        case .device(let slotIdHex):
            return .device(slotIdHex: slotIdHex, label: importedFrom?.deviceLabel ?? "")
        case nil:
            return importedFrom.map { .device(slotIdHex: $0.deviceSlotIdHex, label: $0.deviceLabel) }
        }
    }

    private init(
        record: TimelineMessageRecordFfi,
        activeAccountIdHex: String?,
        senderProfiles: [String: ChatPeerProfile],
        mentionNames: MarkdownMentionNames = [:],
        editedPlaintext: String? = nil,
        isEdited: Bool = false,
        reactions: [MessageReaction],
        reactionTotalCount: Int? = nil,
        omittedReactionKinds: Int = 0,
        replyContext: MessageReplyContext?
    ) {
        let senderProfile = senderProfiles[record.sender]
        // MDK keeps `thread` on a deleted row, so a retracted thread message stays a reply bubble,
        // now deleted.
        let presentation = MessageItem.presentation(for: record.kind, thread: record.thread)
        let plaintext = editedPlaintext ?? record.plaintext
        let projectedIsEdited = isEdited || record.edit != nil
        // A poll card and an unsupported-event card sit on their author's side like a bubble does,
        // so they need the direction too.
        let isOutgoing =
            (presentation.isChatBubble || presentation == .poll || presentation == .unsupported)
            && (record.sender == activeAccountIdHex || record.direction.lowercased() == "outbound")
        let poll = record.deleted || presentation != .poll ? nil : record.poll.map(MessagePoll.init(projection:))
        let mediaAttachments = MessageMediaParser.attachments(
            resolvedMedia: record.media,
            mediaJson: record.mediaJson,
            tags: record.tags,
            messageIdHex: record.messageIdHex
        )
        let sticker = presentation.isChatBubble && !record.deleted ? record.sticker.map(StickerKey.init) : nil
        // A projected poll's body is the one-line label copy and search use; the card draws the
        // question and options from `poll` itself.
        let body =
            poll.map { MessageItem.pollLabel(question: $0.question) }
            ?? MessageItem.systemText(
                record.groupSystem,
                activeAccountIdHex: activeAccountIdHex,
                senderProfiles: senderProfiles
            )
            ?? MessageItem.displayText(
                presentation: presentation,
                plaintext: plaintext,
                tags: record.tags,
                deleted: record.deleted,
                deletionSource: record.deletionSource,
                isOutgoing: isOutgoing,
                // A sticker message's content is empty: the sticker is the message.
                hasMediaAttachments: !mediaAttachments.isEmpty || sticker != nil
            )

        self.init(
            id: record.messageIdHex,
            groupIdHex: record.groupIdHex,
            sourceMessageIdHex: record.sourceMessageIdHex,
            recipientConfirmed: record.recipientConfirmed,
            importSource: MessageItem.importSource(
                provenance: record.historyImportProvenance, importedFrom: record.importedFrom),
            sourceEpoch: record.sourceEpoch,
            retentionSeconds: record.retentionSeconds,
            retentionExpiresAt: record.retentionExpiresAt,
            replyTargetIdHex: record.replyToMessageIdHex,
            senderAccountIdHex: record.sender,
            senderName: MessageItem.senderName(
                for: record.sender,
                profile: senderProfile,
                presentation: presentation
            ),
            publishedSenderName: MessageItem.publishedSenderName(
                for: record.sender,
                profile: senderProfile,
                presentation: presentation
            ),
            senderPictureURL: senderProfile?.pictureURL,
            senderImagePayload: senderProfile?.imagePayload,
            body: body,
            // The core parses `contentTokens` from this record's own `plaintext`, which for an edited
            // record is already the latest edit, so the tokens describe the text shown here and the
            // edit keeps its Markdown and mention links. Only a host-supplied `editedPlaintext`
            // outruns them.
            contentMarkdown: editedPlaintext != nil
                ? nil
                : MessageItem.renderableMarkdown(
                    document: record.contentTokens,
                    displayedBody: body,
                    deleted: record.deleted,
                    presentation: presentation
                ),
            mentionNames: mentionNames,
            sentAt: Date(timeIntervalSince1970: TimeInterval(record.timelineAt)),
            timelineAt: record.timelineAt,
            timelineKind: record.kind,
            isDeleted: record.deleted,
            deletionSource: MessageDeletionSource(record.deletionSource),
            hasReports: record.hasReports,
            invalidationStatus: record.invalidationStatus,
            isEdited: projectedIsEdited,
            editCount: record.edit?.editCount ?? (isEdited ? 1 : 0),
            isOutgoing: isOutgoing,
            reactions: presentation.isChatBubble ? reactions : [],
            reactionTotalCount: presentation.isChatBubble ? reactionTotalCount : 0,
            omittedReactionKinds: presentation.isChatBubble ? omittedReactionKinds : 0,
            replyContext: presentation.isChatBubble ? replyContext : nil,
            mediaAttachments: presentation.isChatBubble ? mediaAttachments : [],
            sticker: sticker,
            // MarmotKit 0.12.0 keeps NIP-30 `emoji` tags on conversation-window chat rows.
            customEmojiTags: presentation.isChatBubble && !record.deleted ? CustomEmojiTag.parse(record.tags) : [],
            presentation: presentation,
            poll: poll,
            unsupportedEvent: record.deleted || presentation != .unsupported
                ? nil
                : UnsupportedEvent(
                    id: record.messageIdHex,
                    pubkey: record.sender,
                    createdAt: record.timelineAt,
                    kind: record.kind,
                    tags: record.tags.map(\.values),
                    content: record.plaintext
                ),
            groupSystemType: presentation == .groupSystem
                ? record.groupSystem?.systemType ?? MessageItem.tagValue("system", in: record.tags)
                : nil
        )
        self.agent = MessageAgentContext.make(record: record)
    }

    /// `preparedReactions`, keyed by message id, replaces each record's own reaction summary. A
    /// conversation window passes it because its records' `reactions` are always empty; a record
    /// missing from a supplied map has no reactions.
    static func timeline(
        from page: TimelinePageFfi,
        activeAccountIdHex: String?,
        senderProfiles: [String: ChatPeerProfile] = [:],
        mentionNames: MarkdownMentionNames = [:],
        preparedReactions: [String: PreparedMessageReactions]? = nil
    ) -> [MessageItem] {
        // MarmotKit returns an authoritative timeline window. Keep that order
        // intact: `timelineAt` is second-granular, and re-sorting in the client
        // can reshuffle records that the runtime/database already tie-broke.
        return page.messages.compactMap { record in
            guard record.kind != MarmotTimelineKind.messageEdit else { return nil }
            let prepared = preparedReactions.map {
                $0[record.messageIdHex] ?? PreparedMessageReactions(reactions: [], totalCount: 0, omittedKinds: 0)
            }
            return MessageItem(
                record: record,
                activeAccountIdHex: activeAccountIdHex,
                senderProfiles: senderProfiles,
                mentionNames: mentionNames,
                reactions: prepared?.reactions
                    ?? MessageReaction.summarize(
                        record.reactions,
                        activeAccountIdHex: activeAccountIdHex
                    ),
                reactionTotalCount: prepared?.totalCount,
                omittedReactionKinds: prepared?.omittedKinds ?? 0,
                replyContext: MessageItem.replyContext(
                    for: record.replyPreview,
                    senderProfiles: senderProfiles,
                    mentionNames: mentionNames
                )
            )
        }
    }

    /// The kind of a NIP-22 thread message (and of any other kind-1111 event).
    static let nip22CommentKind = MarmotTimelineKind.comment

    /// A NIP-22 thread message, which MDK treats as chat: it marks every one with `thread` (a
    /// deleted one too), counts it toward unread, mentions and the read position, projects its
    /// parent as the reply target and quote, and accepts its author's edits. Hosts never parse its
    /// tags; a kind-1111 event without `thread` is a custom event.
    static func isThreadMessage(kind: UInt64, thread: TimelineThreadRefFfi?) -> Bool {
        kind == MarmotTimelineKind.comment && thread != nil
    }

    /// A text message as MDK treats one: kind 9 or a thread message. Search covers these.
    static func isTextMessage(_ record: TimelineMessageRecordFfi) -> Bool {
        record.kind == MarmotTimelineKind.chat || isThreadMessage(kind: record.kind, thread: record.thread)
    }

    /// `thread` is MDK's thread placement for the row. A chat-list preview has none to pass: MDK
    /// previews chat activity only, so a kind 1111 there is always a thread message.
    fileprivate static func presentation(
        for kind: UInt64,
        thread: TimelineThreadRefFfi?,
        isChatActivity: Bool = false
    ) -> MessagePresentation {
        switch kind {
        case MarmotTimelineKind.chat:
            return .chat
        // A thread message answers another message, and MDK projects its parent as the reply
        // target and quote, so it reads as a chat reply.
        case MarmotTimelineKind.comment:
            return isChatActivity || isThreadMessage(kind: kind, thread: thread) ? .chat : .unsupported
        case MarmotTimelineKind.agentActivity:
            return .agentActivity
        case MarmotTimelineKind.agentOperation:
            return .agentOperation
        case MarmotTimelineKind.groupSystem:
            return .groupSystem
        case MarmotTimelineKind.poll:
            return .poll
        default:
            return .unsupported
        }
    }

    /// The core's structured rendering for a group-system row (member changes,
    /// disappearing-timer changes, etc.), or `nil` when the record isn't a system
    /// event — in which case the caller falls back to the kind-based decode.
    fileprivate static func systemText(
        _ event: GroupSystemEventFfi?,
        activeAccountIdHex: String?,
        senderProfiles: [String: ChatPeerProfile]
    ) -> String? {
        guard let event else { return nil }
        switch event.systemType {
        case "member_added":
            if let text = memberAddedText(
                event,
                activeAccountIdHex: activeAccountIdHex,
                senderProfiles: senderProfiles
            ) {
                return text
            }
        case "member_removed":
            if let text = memberRemovedText(
                event,
                activeAccountIdHex: activeAccountIdHex,
                senderProfiles: senderProfiles
            ) {
                return text
            }
        case "member_left":
            if let text = memberLeftText(
                event,
                activeAccountIdHex: activeAccountIdHex,
                senderProfiles: senderProfiles
            ) {
                return text
            }
        case "admin_added":
            if let text = adminAddedText(
                event,
                activeAccountIdHex: activeAccountIdHex,
                senderProfiles: senderProfiles
            ) {
                return text
            }
        case "admin_removed":
            if let text = adminRemovedText(
                event,
                activeAccountIdHex: activeAccountIdHex,
                senderProfiles: senderProfiles
            ) {
                return text
            }
        case "group_renamed":
            if let text = groupRenamedText(
                event,
                activeAccountIdHex: activeAccountIdHex,
                senderProfiles: senderProfiles
            ) {
                return text
            }
        case "group_avatar_changed":
            if let text = groupAvatarChangedText(
                event,
                activeAccountIdHex: activeAccountIdHex,
                senderProfiles: senderProfiles
            ) {
                return text
            }
        case GroupLifecycle.disbandedSystemType:
            // MDK's own text for this row is unlocalized English, so it is never shown. The row
            // names who ended the group; the chat-list row keeps the actor-less "Group ended".
            return groupDisbandedText(
                event,
                activeAccountIdHex: activeAccountIdHex,
                senderProfiles: senderProfiles
            )
        case GroupLifecycle.reinitializedSystemType:
            return GroupLifecycle.reinitializedSystemText()
        case "disappearing_timer_changed":
            if let text = disappearingTimerChangedText(
                event,
                activeAccountIdHex: activeAccountIdHex,
                senderProfiles: senderProfiles
            ) {
                return text
            }
        default:
            break
        }

        return PeerDisplayText.sanitize(event.text) ?? groupSystemFallback(event.systemType)
    }

    private static func memberAddedText(
        _ event: GroupSystemEventFfi,
        activeAccountIdHex: String?,
        senderProfiles: [String: ChatPeerProfile]
    ) -> String? {
        let actorName = systemAccountName(
            event.actorAccountIdHex,
            activeAccountIdHex: activeAccountIdHex,
            senderProfiles: senderProfiles,
            position: .subject
        )
        let subjectName = systemAccountName(
            event.subjectAccountIdHex,
            activeAccountIdHex: activeAccountIdHex,
            senderProfiles: senderProfiles,
            position: .object
        )
        let subjectStartName = systemAccountName(
            event.subjectAccountIdHex,
            activeAccountIdHex: activeAccountIdHex,
            senderProfiles: senderProfiles,
            position: .subject
        )

        // See `adminAddedText`: every "you" case has its own key rather than splicing "You".
        let actorIsYou = isActiveAccount(event.actorAccountIdHex, activeAccountIdHex)
        let subjectIsYou = isActiveAccount(event.subjectAccountIdHex, activeAccountIdHex)

        if let actorName, let subjectName {
            if event.actorAccountIdHex == event.subjectAccountIdHex {
                if subjectIsYou {
                    return L10n.string("You joined")
                }
                return String(format: L10n.string("%@ joined"), subjectStartName ?? actorName)
            }
            if actorIsYou {
                return String(format: L10n.string("You added %@"), subjectName)
            }
            if subjectIsYou {
                return String(format: L10n.string("%@ added you"), actorName)
            }
            return String(format: L10n.string("%@ added %@"), actorName, subjectName)
        }
        if let subjectStartName {
            if subjectIsYou {
                return L10n.string("You were added")
            }
            return String(format: L10n.string("%@ was added"), subjectStartName)
        }
        if let actorName {
            if actorIsYou {
                return L10n.string("You added a member")
            }
            return String(format: L10n.string("%@ added a member"), actorName)
        }
        return nil
    }

    private static func memberRemovedText(
        _ event: GroupSystemEventFfi,
        activeAccountIdHex: String?,
        senderProfiles: [String: ChatPeerProfile]
    ) -> String? {
        let actorName = systemAccountName(
            event.actorAccountIdHex,
            activeAccountIdHex: activeAccountIdHex,
            senderProfiles: senderProfiles,
            position: .subject
        )
        let subjectName = systemAccountName(
            event.subjectAccountIdHex,
            activeAccountIdHex: activeAccountIdHex,
            senderProfiles: senderProfiles,
            position: .object
        )
        let subjectStartName = systemAccountName(
            event.subjectAccountIdHex,
            activeAccountIdHex: activeAccountIdHex,
            senderProfiles: senderProfiles,
            position: .subject
        )

        // See `adminAddedText`: every "you" case has its own key rather than splicing "You".
        let actorIsYou = isActiveAccount(event.actorAccountIdHex, activeAccountIdHex)
        let subjectIsYou = isActiveAccount(event.subjectAccountIdHex, activeAccountIdHex)

        if let actorName, let subjectName {
            if event.actorAccountIdHex == event.subjectAccountIdHex {
                if subjectIsYou {
                    return L10n.string("You left the group")
                }
                return String(format: L10n.string("%@ left the group"), subjectStartName ?? actorName)
            }
            if actorIsYou {
                return String(format: L10n.string("You removed %@"), subjectName)
            }
            if subjectIsYou {
                return String(format: L10n.string("You were removed from the group by %@"), actorName)
            }
            return String(format: L10n.string("%@ removed %@"), actorName, subjectName)
        }
        if let subjectStartName {
            if subjectIsYou {
                return L10n.string("You were removed")
            }
            return String(format: L10n.string("%@ was removed"), subjectStartName)
        }
        if let actorName {
            if actorIsYou {
                return L10n.string("You removed a member")
            }
            return String(format: L10n.string("%@ removed a member"), actorName)
        }
        return nil
    }

    private static func memberLeftText(
        _ event: GroupSystemEventFfi,
        activeAccountIdHex: String?,
        senderProfiles: [String: ChatPeerProfile]
    ) -> String? {
        // The leaver is the subject, or the actor when the core recorded no subject.
        let leaverIdHex = nonBlank(event.subjectAccountIdHex) ?? nonBlank(event.actorAccountIdHex)
        if isActiveAccount(leaverIdHex, activeAccountIdHex) {
            return L10n.string("You left")
        }
        let leaverName = systemAccountName(
            leaverIdHex,
            activeAccountIdHex: activeAccountIdHex,
            senderProfiles: senderProfiles,
            position: .subject
        )
        return leaverName.map { String(format: L10n.string("%@ left"), $0) }
    }

    private static func adminAddedText(
        _ event: GroupSystemEventFfi,
        activeAccountIdHex: String?,
        senderProfiles: [String: ChatPeerProfile]
    ) -> String? {
        let actorName = systemAccountName(
            event.actorAccountIdHex,
            activeAccountIdHex: activeAccountIdHex,
            senderProfiles: senderProfiles,
            position: .subject
        )
        let subjectName = systemAccountName(
            event.subjectAccountIdHex,
            activeAccountIdHex: activeAccountIdHex,
            senderProfiles: senderProfiles,
            position: .object
        )
        let subjectStartName = systemAccountName(
            event.subjectAccountIdHex,
            activeAccountIdHex: activeAccountIdHex,
            senderProfiles: senderProfiles,
            position: .subject
        )

        // "You" is never spliced into a third-person template: every target language except
        // Chinese conjugates the verb (or case-marks the pronoun) for the subject, so
        // "%@ made %@ an admin" with "You" reads "Tú nombró administrador a …". Each "you" case
        // has its own key.
        let actorIsYou = isActiveAccount(event.actorAccountIdHex, activeAccountIdHex)
        let subjectIsYou = isActiveAccount(event.subjectAccountIdHex, activeAccountIdHex)

        if let actorName, let subjectName {
            if event.actorAccountIdHex == event.subjectAccountIdHex {
                if actorIsYou {
                    return L10n.string("You became an admin")
                }
                return String(format: L10n.string("%@ became an admin"), subjectStartName ?? actorName)
            }
            if actorIsYou {
                return String(format: L10n.string("You made %@ an admin"), subjectName)
            }
            if subjectIsYou {
                return String(format: L10n.string("%@ made you an admin"), actorName)
            }
            return String(format: L10n.string("%@ made %@ an admin"), actorName, subjectName)
        }
        if let subjectStartName {
            if subjectIsYou {
                return L10n.string("You were made an admin")
            }
            return String(format: L10n.string("%@ was made an admin"), subjectStartName)
        }
        if let actorName {
            if actorIsYou {
                return L10n.string("You added an admin")
            }
            return String(format: L10n.string("%@ added an admin"), actorName)
        }
        return nil
    }

    private static func adminRemovedText(
        _ event: GroupSystemEventFfi,
        activeAccountIdHex: String?,
        senderProfiles: [String: ChatPeerProfile]
    ) -> String? {
        let actorName = systemAccountName(
            event.actorAccountIdHex,
            activeAccountIdHex: activeAccountIdHex,
            senderProfiles: senderProfiles,
            position: .subject
        )
        let subjectName = systemAccountName(
            event.subjectAccountIdHex,
            activeAccountIdHex: activeAccountIdHex,
            senderProfiles: senderProfiles,
            position: .object
        )
        let subjectStartName = systemAccountName(
            event.subjectAccountIdHex,
            activeAccountIdHex: activeAccountIdHex,
            senderProfiles: senderProfiles,
            position: .subject
        )

        // See `adminAddedText`: every "you" case has its own key rather than splicing "You".
        let actorIsYou = isActiveAccount(event.actorAccountIdHex, activeAccountIdHex)
        let subjectIsYou = isActiveAccount(event.subjectAccountIdHex, activeAccountIdHex)

        if let actorName, let subjectName {
            if event.actorAccountIdHex == event.subjectAccountIdHex {
                if actorIsYou {
                    return L10n.string("You stepped down as admin")
                }
                return String(format: L10n.string("%@ stepped down as admin"), subjectStartName ?? actorName)
            }
            if actorIsYou {
                return String(format: L10n.string("You removed %@ as admin"), subjectName)
            }
            if subjectIsYou {
                return String(format: L10n.string("You were removed as admin by %@"), actorName)
            }
            return String(format: L10n.string("%@ removed %@ as admin"), actorName, subjectName)
        }
        if let subjectStartName {
            if subjectIsYou {
                return L10n.string("You are no longer an admin")
            }
            return String(format: L10n.string("%@ is no longer an admin"), subjectStartName)
        }
        if let actorName {
            if actorIsYou {
                return L10n.string("You removed an admin")
            }
            return String(format: L10n.string("%@ removed an admin"), actorName)
        }
        return nil
    }

    private static func groupRenamedText(
        _ event: GroupSystemEventFfi,
        activeAccountIdHex: String?,
        senderProfiles: [String: ChatPeerProfile]
    ) -> String? {
        guard let name = PeerDisplayText.sanitize(event.name) else { return nil }
        let actorName = systemAccountName(
            event.actorAccountIdHex,
            activeAccountIdHex: activeAccountIdHex,
            senderProfiles: senderProfiles,
            position: .subject
        )
        let oldName = PeerDisplayText.sanitize(event.oldName)
        let isolatedName = PeerDisplayText.templateFragment(name)
        // See `adminAddedText`: every "you" case has its own key rather than splicing "You".
        let actorIsYou = isActiveAccount(event.actorAccountIdHex, activeAccountIdHex)

        if let actorName, let oldName {
            if actorIsYou {
                return String(
                    format: L10n.string("You renamed the group from \"%@\" to \"%@\""),
                    PeerDisplayText.templateFragment(oldName),
                    isolatedName
                )
            }
            return String(
                format: L10n.string("%@ renamed the group from \"%@\" to \"%@\""),
                actorName,
                PeerDisplayText.templateFragment(oldName),
                isolatedName
            )
        }
        if let actorName {
            if actorIsYou {
                return String(format: L10n.string("You renamed the group to \"%@\""), isolatedName)
            }
            return String(format: L10n.string("%@ renamed the group to \"%@\""), actorName, isolatedName)
        }
        if let oldName {
            return String(
                format: L10n.string("The group was renamed from \"%@\" to \"%@\""),
                PeerDisplayText.templateFragment(oldName),
                isolatedName
            )
        }
        return String(format: L10n.string("The group was renamed to \"%@\""), isolatedName)
    }

    /// The timeline row a disband leaves behind: who ended the group, or `disbandedSystemText()`
    /// ("Group ended", the chat-list row's wording) when the event names no actor.
    private static func groupDisbandedText(
        _ event: GroupSystemEventFfi,
        activeAccountIdHex: String?,
        senderProfiles: [String: ChatPeerProfile]
    ) -> String {
        let actorName = systemAccountName(
            event.actorAccountIdHex,
            activeAccountIdHex: activeAccountIdHex,
            senderProfiles: senderProfiles,
            position: .subject
        )
        guard let actorName else { return GroupLifecycle.disbandedSystemText() }
        // See `adminAddedText`: every "you" case has its own key rather than splicing "You".
        if isActiveAccount(event.actorAccountIdHex, activeAccountIdHex) {
            return L10n.string("You ended the group")
        }
        return String(format: L10n.string("%@ ended the group"), actorName)
    }

    private static func groupAvatarChangedText(
        _ event: GroupSystemEventFfi,
        activeAccountIdHex: String?,
        senderProfiles: [String: ChatPeerProfile]
    ) -> String? {
        let actorName = systemAccountName(
            event.actorAccountIdHex,
            activeAccountIdHex: activeAccountIdHex,
            senderProfiles: senderProfiles,
            position: .subject
        )
        if let actorName {
            // See `adminAddedText`: every "you" case has its own key rather than splicing "You".
            if isActiveAccount(event.actorAccountIdHex, activeAccountIdHex) {
                return L10n.string("You changed the group avatar")
            }
            return String(format: L10n.string("%@ changed the group avatar"), actorName)
        }
        return L10n.string("The group avatar changed")
    }

    private static func disappearingTimerChangedText(
        _ event: GroupSystemEventFfi,
        activeAccountIdHex: String?,
        senderProfiles: [String: ChatPeerProfile]
    ) -> String? {
        let actorName = systemAccountName(
            event.actorAccountIdHex,
            activeAccountIdHex: activeAccountIdHex,
            senderProfiles: senderProfiles,
            position: .subject
        )
        let newLabel = event.newRetentionSeconds.map(retentionDurationLabel)
        let oldLabel = event.oldRetentionSeconds.map(retentionDurationLabel)
        // See `adminAddedText`: every "you" case has its own key rather than splicing "You".
        let actorIsYou = isActiveAccount(event.actorAccountIdHex, activeAccountIdHex)

        if let actorName, let oldLabel, let newLabel {
            if actorIsYou {
                return String(
                    format: L10n.string("You changed disappearing messages from %@ to %@"),
                    oldLabel,
                    newLabel
                )
            }
            return String(
                format: L10n.string("%@ changed disappearing messages from %@ to %@"),
                actorName,
                oldLabel,
                newLabel
            )
        }
        if let oldLabel, let newLabel {
            return String(format: L10n.string("Disappearing messages changed from %@ to %@"), oldLabel, newLabel)
        }
        if let actorName, let newLabel {
            if actorIsYou {
                return String(format: L10n.string("You set disappearing messages to %@"), newLabel)
            }
            return String(format: L10n.string("%@ set disappearing messages to %@"), actorName, newLabel)
        }
        if let newLabel {
            return String(format: L10n.string("Disappearing messages set to %@"), newLabel)
        }
        if let actorName {
            if actorIsYou {
                return L10n.string("You changed disappearing messages")
            }
            return String(format: L10n.string("%@ changed disappearing messages"), actorName)
        }
        return nil
    }

    private static func systemAccountName(
        _ accountIdHex: String?,
        activeAccountIdHex: String?,
        senderProfiles: [String: ChatPeerProfile],
        position: SystemAccountNamePosition
    ) -> String? {
        guard let accountIdHex = nonBlank(accountIdHex) else { return nil }
        // Safety net only: every system-text template checks for the active account first and
        // uses its own "you" key, so no template should ever splice this "You"/"you".
        if isActiveAccount(accountIdHex, activeAccountIdHex) {
            switch position {
            case .subject:
                return L10n.string("You")
            case .object:
                return L10n.string("you")
            }
        }
        return PeerDisplayText.templateFragment(
            displayName(for: accountIdHex, profile: senderProfiles[accountIdHex])
        )
    }

    private static func isActiveAccount(_ accountIdHex: String?, _ activeAccountIdHex: String?) -> Bool {
        guard let accountIdHex = nonBlank(accountIdHex) else { return false }
        return accountIdHex == activeAccountIdHex
    }

    private enum SystemAccountNamePosition {
        case subject
        case object
    }

    private static func nonBlank(_ text: String?) -> String? {
        guard let text else { return nil }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    private static func retentionDurationLabel(_ seconds: UInt64) -> String {
        if seconds == 0 {
            return L10n.string("off")
        }
        if seconds == 604_800 {
            return L10n.plural("%llu weeks", UInt64(1))
        }
        if seconds == 2_592_000 {
            return L10n.plural("%llu months", UInt64(1))
        }
        if seconds.isMultiple(of: 86_400) {
            return L10n.plural("%llu days", seconds / 86_400)
        }
        if seconds.isMultiple(of: 3_600) {
            return L10n.plural("%llu hours", seconds / 3_600)
        }
        if seconds.isMultiple(of: 60) {
            return L10n.plural("%llu minutes", seconds / 60)
        }
        return L10n.plural("%llu seconds", seconds)
    }

    /// The Markdown document to render in a chat bubble, or `nil` when the bubble
    /// should fall back to plain text — system rows, deleted messages, or content
    /// the core parsed into no blocks (e.g. media-only / empty plaintext).
    ///
    /// An invalidated row is *not* excluded: it still shows its own content, so it renders with
    /// the same formatting it would have had on delivery.
    static func renderableMarkdown(
        document: MarkdownDocumentFfi,
        displayedBody: String,
        deleted: Bool,
        presentation: MessagePresentation
    ) -> MarkdownDocumentFfi? {
        guard presentation.isChatBubble, !deleted, !document.blocks.isEmpty else {
            return nil
        }
        // Fast path: an unstyled single-paragraph message renders identically to the plain
        // `Text(message.rawBubbleDisplayBody)` fallback, which is dramatically cheaper for SwiftUI to size
        // than the Markdown block/inline view tree (VStack → ForEach → MarkdownBlockView →
        // MarkdownInlineText → fixed-size Text). Most chat messages are exactly this, and
        // sizing/re-measuring that tree for ~100–200 rows during scroll-anchor resolution was
        // the send-time main-thread freeze (Instruments: continuous StackLayout.sizeThatFits /
        // LazyStack.measureEstimates). Returning nil keeps the common message as light as the
        // pre-Markdown bubble — and, since `MessageItem.contentMarkdown` is then nil, also
        // shrinks the struct SwiftUI copies per row. See whitenoise-mac#205.
        if isPlainTextParagraph(document, displayedBody: displayedBody) { return nil }
        return document
    }

    /// True when `document` is a single paragraph of unstyled text runs — no emphasis, code,
    /// links, mentions, soft/hard breaks, or multiple blocks — and the parsed text exactly
    /// matches the displayed body. Escaped Markdown (`\*`) parses to a different displayed
    /// string (`*`), so it must keep the Markdown renderer even though the AST contains only
    /// a text run.
    fileprivate static func isPlainTextParagraph(
        _ document: MarkdownDocumentFfi,
        displayedBody: String
    ) -> Bool {
        guard !document.truncated, document.blocks.count == 1,
            case .paragraph(let inlines) = document.blocks[0]
        else { return false }

        var parsedText = ""
        for inline in inlines {
            guard case .text(let content) = inline else { return false }
            parsedText += content
        }
        return parsedText == displayedBody
    }

    /// Invalidation deliberately has no say here. A message that lost convergence keeps its own
    /// text — replacing it with a tombstone threw away the one thing the reader wants, which was
    /// *what* failed to send. The state is carried by the bubble's delivery footer instead
    /// (`deliveryIndicator(at:)` → `.warning`, or `.failed` for an own `local_publish_failed`
    /// send), matching the iOS client. Deletion still tombstones:
    /// there the content is genuinely retracted rather than merely undelivered.
    static func displayText(
        presentation: MessagePresentation,
        plaintext: String,
        tags: [MessageTagFfi],
        deleted: Bool,
        deletionSource: DeletionSourceFfi = .unknown,
        isOutgoing: Bool = false,
        hasMediaAttachments: Bool = false
    ) -> String {
        if deleted {
            return deletionText(source: deletionSource, isOutgoing: isOutgoing)
        }

        let body = plaintext.trimmingCharacters(in: .whitespacesAndNewlines)

        // Only the agent / group-system rows consult the JSON payload, so each of those
        // cases decodes it locally — the common chat path never pays for the decode. This
        // runs for every message during mapping.
        switch presentation {
        case .chat:
            if !body.isEmpty {
                return body
            }
            return hasMediaAttachments ? "" : L10n.string("Unsupported message")
        case .agentActivity:
            let payload = TimelinePayload.decode(from: body)
            return firstNonBlank([
                payload?.text,
                payload?.status.map { "\(L10n.string("Agent activity")): \(humanized($0))" },
                payload == nil ? body : nil,
            ]) ?? L10n.string("Agent activity")
        case .agentOperation:
            let payload = TimelinePayload.decode(from: body)
            if let text = firstNonBlank([payload?.text, payload?.preview]) {
                return text
            }
            if let name = payload?.name?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty,
                let status = payload?.status?.trimmingCharacters(in: .whitespacesAndNewlines), !status.isEmpty
            {
                return "\(name) \(humanized(status))"
            }
            if let eventType = payload?.eventType?.trimmingCharacters(in: .whitespacesAndNewlines), !eventType.isEmpty {
                return "\(L10n.string("Agent operation")): \(humanized(eventType))"
            }
            if payload == nil, !body.isEmpty {
                return body
            }
            return L10n.string("Agent operation")
        case .groupSystem:
            let payload = TimelinePayload.decode(from: body)
            if let text = PeerDisplayText.sanitize(payload?.text) {
                return text
            }
            if payload == nil, let text = PeerDisplayText.sanitize(body) {
                return text
            }
            return groupSystemFallback(payload?.systemType ?? tagValue("system", in: tags))
        case .poll:
            return "\(pollLabel(question: body)) \(L10n.string("This poll can’t be displayed."))"
        case .unsupported:
            return body.isEmpty ? L10n.string("Unsupported message") : body
        }
    }

    /// "📊 Poll: <question>", the label every client uses for a poll in a preview. The poll's
    /// plaintext is its question.
    static func pollLabel(question: String) -> String {
        let question = PeerDisplayText.sanitize(question) ?? ""
        return question.isEmpty ? L10n.string("Poll") : String(format: L10n.string("📊 Poll: %@"), question)
    }

    private static func replyContext(
        for preview: TimelineReplyPreviewFfi?,
        senderProfiles: [String: ChatPeerProfile],
        mentionNames: MarkdownMentionNames
    ) -> MessageReplyContext? {
        guard let preview else { return nil }
        let mediaAttachments = MessageMediaParser.attachments(
            resolvedMedia: preview.media,
            mediaJson: preview.mediaJson,
            tags: [],
            messageIdHex: preview.messageIdHex
        )
        let hasSticker = preview.sticker != nil && !preview.deleted
        let previewPresentation = presentation(for: preview.kind, thread: preview.thread)
        let rawBody = displayText(
            presentation: previewPresentation,
            plaintext: preview.plaintext,
            tags: [],
            deleted: preview.deleted,
            deletionSource: preview.deletionSource,
            hasMediaAttachments: !mediaAttachments.isEmpty || hasSticker
        )
        let giphyLabel =
            preview.deleted || !mediaAttachments.isEmpty
            ? nil : RemoteGiphyMedia.envelopePreviewText(for: preview.plaintext)
        // The quoted bubble renders the core's Markdown parse, so the quote reads the same words
        // without the syntax, as the chat-list row does. Deleted, poll, GIF and caption-less
        // sticker/media previews keep their labels; no parse (or one that is all syntax) keeps
        // the plaintext, with canonical mentions still named.
        let isQuotedText = previewPresentation.isChatBubble && !preview.deleted && giphyLabel == nil
        let body: String
        var bodyTokens: MarkdownDocumentFfi?
        if isQuotedText, !rawBody.isEmpty,
            let flattened = MarkdownPlainText.flatten(preview.contentTokens, mentionNames: mentionNames)
        {
            body = flattened
            bodyTokens = preview.contentTokens
        } else if isQuotedText {
            body = MentionDisplayResolver.resolve(in: rawBody, mentionNames: mentionNames)
        } else {
            body = rawBody
        }
        let emptyBodyLabel =
            hasSticker && mediaAttachments.isEmpty
            ? L10n.string("Sticker") : MessageMediaAttachment.previewText(for: mediaAttachments)
        return MessageReplyContext(
            targetMessageId: preview.messageIdHex,
            senderName: MessageItem.displayName(for: preview.sender, profile: senderProfiles[preview.sender]),
            body: giphyLabel ?? (body.isEmpty ? emptyBodyLabel : body),
            senderAccountIdHex: preview.sender,
            bodyTokens: giphyLabel == nil ? bodyTokens : nil
        )
    }

    fileprivate static func deletionText(source: DeletionSourceFfi, isOutgoing: Bool) -> String {
        switch source {
        case .admin:
            return L10n.string("This message was deleted by an admin.")
        case .author where isOutgoing:
            return L10n.string("You deleted this message.")
        case .author, .unknown:
            return L10n.string("This message was deleted")
        }
    }

    private static func senderName(
        for sender: String,
        profile: ChatPeerProfile?,
        presentation: MessagePresentation
    ) -> String {
        switch presentation {
        case .agentActivity, .agentOperation:
            return L10n.string("Agent")
        case .groupSystem:
            return L10n.string("System")
        case .chat, .poll, .unsupported:
            return displayName(for: sender, profile: profile)
        }
    }

    private static func displayName(for sender: String, profile: ChatPeerProfile?) -> String {
        PeerDisplayText.sanitize(profile?.displayName) ?? DisplayText.short(sender)
    }

    private static func publishedSenderName(
        for sender: String,
        profile: ChatPeerProfile?,
        presentation: MessagePresentation
    ) -> String? {
        switch presentation {
        case .agentActivity, .agentOperation, .groupSystem:
            return nil
        case .chat, .poll, .unsupported:
            guard profile?.publishedDisplayName != nil else { return nil }
            return PeerDisplayText.sanitize(profile?.publishedDisplayName) ?? DisplayText.short(sender)
        }
    }

    fileprivate static func tagValue(_ name: String, in tags: [MessageTagFfi]) -> String? {
        tags.first { $0.values.first == name }?.values.dropFirst().first
    }

    private static func humanized(_ value: String) -> String {
        value
            .replacingOccurrences(of: "_", with: " ")
            .replacingOccurrences(of: "-", with: " ")
    }

    private static func groupSystemFallback(_ systemType: String?) -> String {
        switch systemType {
        case "member_added":
            return L10n.string("Member added")
        case "member_removed":
            return L10n.string("Member removed")
        case "member_left":
            return L10n.string("Member left")
        case "admin_added":
            return L10n.string("Admin added")
        case "admin_removed":
            return L10n.string("Admin removed")
        case "group_renamed":
            return L10n.string("Group renamed")
        case "group_avatar_changed":
            return L10n.string("Group avatar changed")
        case "disappearing_timer_changed":
            return L10n.string("Disappearing timer changed")
        case GroupLifecycle.disbandedSystemType:
            return GroupLifecycle.disbandedSystemText()
        case GroupLifecycle.reinitializedSystemType:
            return GroupLifecycle.reinitializedSystemText()
        default:
            return L10n.string("Group updated")
        }
    }
}

nonisolated extension MessagePoll {
    init(projection: PollProjectionFfi) {
        self.init(
            question: projection.question,
            options: projection.options.map { Option(id: $0.id, label: $0.label, votes: $0.votes) },
            kind: projection.pollType == .multipleChoice ? .multipleChoice : .singleChoice,
            participants: projection.participants,
            localSelection: projection.localSelection,
            endsAt: projection.endsAt,
            isOpen: projection.open
        )
    }
}

private nonisolated enum MarmotTimelineKind {
    static let chat: UInt64 = 9
    static let comment: UInt64 = 1111
    static let messageEdit: UInt64 = 1009
    static let agentActivity: UInt64 = 1201
    static let agentOperation: UInt64 = 1202
    static let groupSystem: UInt64 = 1210
    static let poll: UInt64 = 1068
}

private nonisolated enum UntrustedJSON {
    static let maxNestingDepth = 32

    static func nestingExceedsLimit(_ json: String, maxDepth: Int = maxNestingDepth) -> Bool {
        var depth = 0
        var isInsideString = false
        var isEscaped = false

        for scalar in json.unicodeScalars {
            if isInsideString {
                if isEscaped {
                    isEscaped = false
                } else if scalar.value == 0x5C {  // \\
                    isEscaped = true
                } else if scalar.value == 0x22 {  // "
                    isInsideString = false
                }
                continue
            }

            switch scalar.value {
            case 0x22:  // "
                isInsideString = true
            case 0x7B, 0x5B:  // { or [
                depth += 1
                if depth > maxDepth {
                    return true
                }
            case 0x7D, 0x5D:  // } or ]
                depth = max(0, depth - 1)
            default:
                continue
            }
        }

        return false
    }
}

nonisolated enum MessageMediaParser {
    // Legacy inbound fallback parsing intentionally mirrors the compose cap for now,
    // but keeps its own policy name so it can diverge from outgoing media limits.
    private static let maxFallbackAttachmentsPerMessage =
        OutgoingMediaDraftProcessor.maxAttachmentCount
    private static let maxFallbackLocatorsPerAttachment =
        maxFallbackAttachmentsPerMessage
    /// Mirrors MDK `ENCRYPTED_MEDIA_LOCATOR_KIND_MAX_LEN` for legacy fallback parsing.
    private static let maxFallbackLocatorKindUTF8Bytes = 64
    /// Mirrors MDK `ENCRYPTED_MEDIA_ENDPOINT_URL_MAX_LEN` for legacy fallback parsing.
    private static let maxFallbackLocatorValueUTF8Bytes = 2048
    private static let logger = Logger(subsystem: "com.whitenoise.media", category: "MessageMediaParser")

    static func attachments(
        resolvedMedia: [MediaAttachmentOutcomeFfi],
        mediaJson: String?,
        tags: [MessageTagFfi],
        messageIdHex: String
    ) -> [MessageMediaAttachment] {
        // Prefer the core's already-resolved and validated media references
        // (`TimelineMessageRecordFfi.media`): they use the same resolution as
        // `list_media`, with malformed `imeta` attachments already dropped. Fall
        // back to local parsing only for records that predate FFI media resolution
        // (e.g. an empty `media` list paired with a populated `mediaJson`).
        if !resolvedMedia.isEmpty {
            return resolvedMedia.map { outcome in
                switch outcome {
                case .accepted(let attachmentIndex, let reference):
                    return MessageMediaAttachment(
                        id: mediaAttachmentId(
                            messageIdHex: messageIdHex,
                            reference: reference,
                            index: Int(attachmentIndex)
                        ),
                        reference: reference,
                        attachmentIndex: attachmentIndex
                    )
                case .rejected(let attachmentIndex, let rejection):
                    return MessageMediaAttachment.rejected(
                        id: "\(messageIdHex)#\(attachmentIndex)#rejected",
                        kind: rejection.kind
                    )
                }
            }
        }

        let tagReferences = references(fromIMetaTags: tags)
        let jsonReferences = references(fromMediaJson: mediaJson)
        let fallbackReferences =
            jsonReferences.references.isEmpty ? tagReferences : jsonReferences
        if fallbackReferences.wasTruncated {
            logFallbackOverflow()
        }

        return fallbackReferences.references.enumerated().map { index, reference in
            MessageMediaAttachment(
                id: mediaAttachmentId(messageIdHex: messageIdHex, reference: reference, index: index),
                reference: reference
            )
        }
    }

    private struct FallbackReferenceParseResult {
        var references: [MediaAttachmentReferenceFfi] = []
        var wasTruncated = false
    }

    private static func references(fromIMetaTags tags: [MessageTagFfi]) -> FallbackReferenceParseResult {
        var result = FallbackReferenceParseResult()
        for tag in tags where tag.values.first == "imeta" {
            guard result.references.count < maxFallbackAttachmentsPerMessage else {
                result.wasTruncated = true
                break
            }
            if let reference = reference(fromIMetaTag: tag.values, sourceEpoch: 0) {
                result.references.append(reference)
            }
        }
        return result
    }

    private static func logFallbackOverflow() {
        logger.notice(
            "Dropped fallback media attachment references after reaching cap \(maxFallbackAttachmentsPerMessage)"
        )
    }

    private static func references(fromMediaJson mediaJson: String?) -> FallbackReferenceParseResult {
        guard let mediaJson,
            !UntrustedJSON.nestingExceedsLimit(mediaJson),
            let data = mediaJson.data(using: .utf8),
            let root = try? JSONSerialization.jsonObject(with: data)
        else { return FallbackReferenceParseResult() }

        var result = FallbackReferenceParseResult()
        collectReferences(fromJSONObject: root, remainingDepth: UntrustedJSON.maxNestingDepth, into: &result)
        return result
    }

    private static func collectReferences(
        fromJSONObject value: Any,
        remainingDepth: Int,
        into result: inout FallbackReferenceParseResult
    ) {
        guard remainingDepth >= 0, !result.wasTruncated else { return }

        if let dictionary = value as? [String: Any] {
            // Branches are mutually exclusive in precedence order so a single object
            // carrying multiple shapes (e.g. both `imeta` and the flat direct-reference
            // keys) cannot emit duplicate references for the same logical attachment.
            if let imeta = dictionary["imeta"] {
                // any object graph deeper than UntrustedJSON.maxNestingDepth before parsing.
                let beforeCount = result.references.count
                collectReferences(
                    fromIMetaValue: imeta,
                    sourceEpoch: unsignedInteger(dictionary["source_epoch"] ?? dictionary["sourceEpoch"]),
                    into: &result
                )
                if result.wasTruncated || result.references.count > beforeCount {
                    return
                }
            }
            if let media = dictionary["media"] {
                let beforeCount = result.references.count
                collectReferences(
                    fromJSONObject: media,
                    remainingDepth: remainingDepth - 1,
                    into: &result
                )
                if result.wasTruncated || result.references.count > beforeCount {
                    return
                }
            }
            if let direct = reference(fromJSONObject: dictionary) {
                append(direct, into: &result)
            }
            return
        }

        if let array = value as? [Any] {
            let stringArray = array.compactMap { $0 as? String }
            if stringArray.count == array.count, stringArray.first == "imeta" {
                if let reference = reference(fromIMetaTag: stringArray, sourceEpoch: 0) {
                    append(reference, into: &result)
                }
                return
            }

            for item in array {
                guard result.references.count < maxFallbackAttachmentsPerMessage else {
                    result.wasTruncated = true
                    return
                }
                collectReferences(fromJSONObject: item, remainingDepth: remainingDepth - 1, into: &result)
                if result.wasTruncated { return }
            }
        }
    }

    private static func collectReferences(
        fromIMetaValue value: Any,
        sourceEpoch: UInt64?,
        into result: inout FallbackReferenceParseResult
    ) {
        guard let array = value as? [Any] else { return }
        collectReferences(fromIMetaArray: array, sourceEpoch: sourceEpoch, into: &result)
    }

    private static func collectReferences(
        fromIMetaArray array: [Any],
        sourceEpoch: UInt64?,
        into result: inout FallbackReferenceParseResult
    ) {
        let stringArray = array.compactMap { $0 as? String }
        if stringArray.count == array.count, stringArray.first == "imeta" {
            if let reference = reference(fromIMetaTag: stringArray, sourceEpoch: sourceEpoch ?? 0) {
                append(reference, into: &result)
            }
            return
        }

        for item in array {
            guard let tagArray = item as? [Any] else { continue }
            let tag = tagArray.compactMap { $0 as? String }
            guard tag.count == tagArray.count, tag.first == "imeta" else { continue }
            guard result.references.count < maxFallbackAttachmentsPerMessage else {
                result.wasTruncated = true
                return
            }
            if let reference = reference(fromIMetaTag: tag, sourceEpoch: sourceEpoch ?? 0) {
                result.references.append(reference)
            }
        }
    }

    private static func append(
        _ reference: MediaAttachmentReferenceFfi,
        into result: inout FallbackReferenceParseResult
    ) {
        guard result.references.count < maxFallbackAttachmentsPerMessage else {
            result.wasTruncated = true
            return
        }
        result.references.append(reference)
    }

    private static func reference(fromJSONObject dictionary: [String: Any]) -> MediaAttachmentReferenceFfi? {
        guard let ciphertextSha256 = string(dictionary, keys: ["ciphertext_sha256", "ciphertextSha256"]),
            let plaintextSha256 = string(dictionary, keys: ["plaintext_sha256", "plaintextSha256"]),
            let nonceHex = string(dictionary, keys: ["nonce_hex", "nonceHex", "nonce"]),
            let fileName = string(dictionary, keys: ["file_name", "fileName", "filename"]),
            let mediaType = string(dictionary, keys: ["media_type", "mediaType", "m"]),
            let version = encryptedMediaVersion(string(dictionary, keys: ["version", "v"]))
        else { return nil }

        return MediaAttachmentReferenceFfi(
            locators: locators(fromJSONObject: dictionary["locators"]),
            ciphertextSha256: ciphertextSha256,
            plaintextSha256: plaintextSha256,
            nonceHex: nonceHex,
            fileName: fileName,
            mediaType: mediaType,
            version: version,
            sourceEpoch: unsignedInteger(dictionary["source_epoch"] ?? dictionary["sourceEpoch"]) ?? 0,
            dim: string(dictionary, keys: ["dim"]),
            thumbhash: string(dictionary, keys: ["thumbhash"])
        )
    }

    private static func reference(fromIMetaTag tag: [String], sourceEpoch: UInt64) -> MediaAttachmentReferenceFfi? {
        var locators: [MediaLocatorFfi] = []
        var fields: [String: String] = [:]

        for field in tag.dropFirst() {
            if field.hasPrefix("blurhash ") {
                // Recognized NIP-92 placeholder; unsupported locally, but keep the attachment.
                continue
            }
            if let locator = field.dropPrefix("locator "),
                let split = locator.firstIndex(of: " ")
            {
                let kind = String(locator[..<split])
                let value = String(locator[locator.index(after: split)...])
                if locators.count < maxFallbackLocatorsPerAttachment,
                    let validated = validatedLocator(kind: kind, value: value)
                {
                    locators.append(validated)
                }
                continue
            }
            guard let split = field.firstIndex(of: " ") else { continue }
            let key = String(field[..<split])
            let value = String(field[field.index(after: split)...])
            fields[key] = value
        }

        guard let ciphertextSha256 = required("ciphertext_sha256", in: fields),
            let plaintextSha256 = required("plaintext_sha256", in: fields),
            let nonce = required("nonce", in: fields),
            let fileName = required("filename", in: fields),
            let mediaType = required("m", in: fields),
            let version = encryptedMediaVersion(required("v", in: fields))
        else { return nil }

        return MediaAttachmentReferenceFfi(
            locators: locators,
            ciphertextSha256: ciphertextSha256,
            plaintextSha256: plaintextSha256,
            nonceHex: nonce,
            fileName: fileName,
            mediaType: mediaType,
            version: version,
            sourceEpoch: sourceEpoch,
            dim: fields["dim"],
            thumbhash: fields["thumbhash"]
        )
    }

    private static func encryptedMediaVersion(_ value: String?) -> EncryptedMediaVersionFfi? {
        switch value?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "marmot.encrypted-media.v1", "v1", "1":
            return .v1
        case "marmot.encrypted-media.v2", "v2", "2":
            return .v2
        default:
            return nil
        }
    }

    private static func locators(fromJSONObject value: Any?) -> [MediaLocatorFfi] {
        guard let locators = value as? [Any] else { return [] }
        return locators.prefix(maxFallbackLocatorsPerAttachment).compactMap { locator in
            guard let locator = locator as? [String: Any],
                let kind = string(locator, keys: ["kind"]),
                let value = string(locator, keys: ["value"])
            else { return nil }
            return validatedLocator(kind: kind, value: value)
        }
    }

    private static func validatedLocator(kind: String, value: String) -> MediaLocatorFfi? {
        guard !kind.isEmpty,
            !value.isEmpty,
            kind.utf8.count <= maxFallbackLocatorKindUTF8Bytes,
            value.utf8.count <= maxFallbackLocatorValueUTF8Bytes
        else { return nil }
        return MediaLocatorFfi(kind: kind, value: value)
    }

    private static func string(_ dictionary: [String: Any], keys: [String]) -> String? {
        for key in keys {
            guard let value = dictionary[key] else { continue }
            if let string = value as? String {
                if let value = string.trimmingCharacters(in: .whitespacesAndNewlines).nilIfBlank {
                    return value
                }
            } else if let number = value as? NSNumber {
                if CFGetTypeID(number) == CFBooleanGetTypeID() {
                    // JSON booleans bridge as NSNumber. Skip them rather than returning
                    // "1"/"0", and allow later alias keys to supply the real string.
                    continue
                }
                return number.stringValue
            }
        }
        return nil
    }

    private static func required(_ key: String, in fields: [String: String]) -> String? {
        fields[key]?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfBlank
    }

    private static func unsignedInteger(_ value: Any?) -> UInt64? {
        if let number = value as? NSNumber {
            if CFGetTypeID(number) == CFBooleanGetTypeID() {
                return nil
            }
            // `uint64Value` silently wraps negatives (`-1` -> `UInt64.max`) and truncates
            // fractions (`3.9` -> `3`). A peer-controlled `source_epoch` feeds MLS epoch
            // selection, so reject anything that is not an exact, in-range unsigned integer
            // rather than letting garbage flow into the crypto layer. Round-tripping through
            // the string value keeps this path semantically aligned with the `String` branch.
            return UInt64(number.stringValue)
        }
        if let string = value as? String {
            return UInt64(string.trimmingCharacters(in: .whitespacesAndNewlines))
        }
        return nil
    }

    private static func mediaAttachmentId(
        messageIdHex: String,
        reference: MediaAttachmentReferenceFfi,
        index: Int
    ) -> String {
        let stableHash =
            reference.plaintextSha256.nilIfBlank
            ?? reference.ciphertextSha256.nilIfBlank
            ?? reference.fileName
        return "\(messageIdHex)#\(index)#\(stableHash)"
    }
}

private nonisolated struct TimelinePayload: Decodable {
    let text: String?
    let status: String?
    let eventType: String?
    let name: String?
    let preview: String?
    let systemType: String?

    enum CodingKeys: String, CodingKey {
        case text
        case status
        case eventType = "event_type"
        case name
        case preview
        case systemType = "system_type"
    }

    private static let decoder = JSONDecoder()

    static func decode(from text: String) -> TimelinePayload? {
        guard !UntrustedJSON.nestingExceedsLimit(text),
            let data = text.data(using: .utf8)
        else { return nil }
        return try? decoder.decode(TimelinePayload.self, from: data)
    }
}

private extension String {
    nonisolated func dropPrefix(_ prefix: String) -> String? {
        hasPrefix(prefix) ? String(dropFirst(prefix.count)) : nil
    }
}

nonisolated extension MessageReaction {
    fileprivate static func summarize(
        _ summary: TimelineReactionSummaryFfi,
        activeAccountIdHex: String?
    ) -> [MessageReaction] {
        summary.byEmoji.map { reaction in
            MessageReaction(
                emoji: reaction.emoji,
                count: reaction.senders.count,
                isOwn: activeAccountIdHex.map { reaction.senders.contains($0) } ?? false,
                senders: reaction.senders
            )
        }
    }

    /// Maps a conversation window's prepared reactions. Since MarmotKit 0.11.0 the window blanks
    /// `timeline.reactions` and ships reactions only here: exact counts, at most a few emoji kinds,
    /// and a bounded reactor preview per kind. `viewerReacted` is authoritative for the viewing
    /// account even when the preview leaves it out, so the viewer is listed first in that case —
    /// the reaction viewer's "You · Tap to remove" row depends on it.
    static func prepared(
        _ reactions: ConversationReactionsFfi,
        activeAccountIdHex: String?
    ) -> [MessageReaction] {
        reactions.items.map { reaction in
            var senders = reaction.reactors
            if reaction.viewerReacted, let activeAccountIdHex, !senders.contains(activeAccountIdHex) {
                senders.insert(activeAccountIdHex, at: 0)
            }
            return MessageReaction(
                emoji: reaction.emoji,
                count: Int(clamping: reaction.count),
                isOwn: reaction.viewerReacted,
                senders: senders,
                reactionMessageIdHex: reaction.reactionMessageIdHex
            )
        }
    }
}

nonisolated extension ChatPreviewSystemEvent {
    /// The line as the timeline words this event, under the names currently applied.
    var text: String? {
        var profiles: [String: ChatPeerProfile] = [:]
        for accountIdHex in [event.actorAccountIdHex, event.subjectAccountIdHex].compactMap({ $0?.nilIfBlank }) {
            let published = publishedNames[accountIdHex]
            guard let name = nicknames[accountIdHex] ?? published else { continue }
            profiles[accountIdHex] = ChatPeerProfile(
                accountIdHex: accountIdHex,
                displayName: name,
                publishedDisplayName: published,
                pictureURL: nil
            )
        }
        return MessageItem.systemText(event, activeAccountIdHex: activeAccountIdHex, senderProfiles: profiles)
    }

    /// A copy applying `nickname` to `contactAccountIdHex` (normalized), or nil when the event does
    /// not name that account or already reads that way. Your own account never takes a label: it
    /// reads as "you" whatever is on file for it.
    func relabeling(contactAccountIdHex: String, nickname: String?) -> ChatPreviewSystemEvent? {
        if let active = activeAccountIdHex.flatMap(ContactNicknames.normalizedHex), active == contactAccountIdHex {
            return nil
        }
        let label = PeerDisplayText.sanitize(nickname)
        var copy = self
        for accountIdHex in [event.actorAccountIdHex, event.subjectAccountIdHex].compactMap({ $0?.nilIfBlank })
        where ContactNicknames.normalizedHex(accountIdHex) == contactAccountIdHex {
            copy.nicknames[accountIdHex] = label
        }
        return copy == self ? nil : copy
    }
}
