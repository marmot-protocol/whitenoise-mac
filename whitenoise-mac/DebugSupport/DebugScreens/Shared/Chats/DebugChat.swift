// coverage:ignore-file
//
//  DebugChat.swift
//
//  One made-up chat: who is in it, what was said, and how it stands in the chat list.
//

#if DEBUG
    import Foundation
    import MarmotKit

    nonisolated struct DebugChat {
        typealias Person = DebugChats.Person

        let id: String
        /// Empty for a direct chat, and for a group nobody has named.
        var name: String
        var about = ""
        /// Everyone but me.
        var people: [Person]
        /// Oldest first.
        var messages: [DebugMessage]
        /// Whether I am an admin, and who else is.
        var isMine = true
        var admins: [Person] = []
        var picture: DebugPictures.Scene?

        var unread: UInt64 = 0
        var unreadMentions: UInt64 = 0
        var isMarkedUnread = false
        var isPinned = false
        var isMuted = false
        /// Text left in the composer.
        var draft: String?
        /// The answer to an invitation is still to give.
        var isInvitation = false
        var isArchived = false
        var membership = SelfMembershipFfi.member

        /// Anything the rest doesn't cover, in the chat's own record, its open window and its row.
        var changeGroup: (inout AppGroupRecordFfi) -> Void = { _ in }
        var changeWindow: (inout ConversationWindowSnapshotFfi) -> Void = { _ in }
        var changeRow: (inout ChatListRowFfi) -> Void = { _ in }

        init(_ number: Int, _ name: String, _ people: [Person], _ messages: [DebugMessage]) {
            id = Self.id(number)
            self.name = name
            self.people = people
            self.messages = messages
        }

        /// The id of the chat with this number. The open one is 0.
        static func id(_ number: Int) -> String {
            number < 16
                ? String(repeating: "\(String(number, radix: 16))f", count: 32)
                : String(String(repeating: String(format: "%04x", 0x5000 + number), count: 16))
        }

        var isDirect: Bool { name.isEmpty && people.count == 1 }

        func with(_ change: (inout DebugChat) -> Void) -> DebugChat {
            var chat = self
            change(&chat)
            return chat
        }

        // MARK: - For the runtime

        func install(on runtime: FakeMarmotRuntime, for owner: AccountSummaryFfi, me: Person) {
            for person in everyone(me: me) where person != me {
                runtime.installProfile(accountIdHex: person.id, profile: person.profile)
            }
            for media in messages.flatMap(\.media) where media.isAvailable {
                runtime.installMediaDownload(media.download, for: media.reference)
            }
            var earlier: [String: ConversationMessageFfi] = [:]
            let records = messages.enumerated().map { number, message in
                let record = message.record(number: number, in: id, me: me, earlier: earlier)
                if let name = message.name { earlier[name] = record }
                return record
            }
            var group = DebugFixtures.group(id: id, name: name)
            group.description = about
            group.archived = isArchived
            group.pendingConfirmation = isInvitation
            group.selfMembership = membership
            if isInvitation { group.welcomerAccountIdHex = people.first?.id }
            // A direct chat's people are both its admins.
            let admins = (isMine || isDirect ? [me] : []) + (isDirect ? people : self.admins)
            group.admins = admins.map(\.id)
            changeGroup(&group)
            let everyone = [me] + people
            runtime.installGroupDetailsRecord(
                GroupDetailsFfi(
                    group: group,
                    members: everyone.map { person in
                        GroupMemberDetailsFfi(
                            memberIdHex: person.id, account: person == me ? owner.label : nil, local: person == me,
                            isAdmin: admins.contains(person), isSelf: person == me,
                            npub: MarkdownInlineFfi.npub(person.id),
                            displayName: person.name.isEmpty ? nil : person.name)
                    }))
            installPicture(on: runtime)
            runtime.timelinePagesByGroupId[id] = TimelinePageFfi(
                messages: records.map(\.timeline), hasMoreBefore: false, hasMoreAfter: false)
            var window = window(me: me, admins: admins, messages: records, asset: asset)
            changeWindow(&window)
            runtime.conversationWindowInitialSnapshots[id] = window
            runtime.pinnedGroupIdsByAccountRef[owner.label]?.removeAll { $0 == id }
            if isPinned { runtime.pinnedGroupIdsByAccountRef[owner.label, default: []].append(id) }
            installRow(on: runtime, latest: records.last(where: { $0.timeline.kind != 1201 })?.timeline)
        }

        private func installRow(on runtime: FakeMarmotRuntime, latest: TimelineMessageRecordFfi?) {
            let latestMedia = messages.last?.media ?? []
            // The runtime keeps this, so it must not keep the runtime.
            runtime.chatListRowChanges[id] = { [self, weak runtime] row in
                row.unreadCount = unread
                row.hasUnread = unread > 0
                row.unreadMentionCount = unreadMentions
                row.unreadMention = unreadMentions > 0
                row.manuallyMarkedUnread = isMarkedUnread
                row.muted = isMuted
                if let latest, let runtime {
                    row.lastMessage = Self.preview(of: latest, media: latestMedia, on: runtime)
                    row.activitySortAt = latest.timelineAt
                    row.updatedAt = latest.timelineAt
                }
                changeRow(&row)
            }
            runtime.presentedChatRowChanges[id] = nil
            guard let draft else { return }
            runtime.presentedChatRowChanges[id] = { row in
                row.preview = .draft(
                    draft: ChatListDraftPreviewFfi(
                        text: draft, textTruncated: false, attachmentCount: 0, attachmentKind: nil))
            }
        }

        private static func preview(
            of record: TimelineMessageRecordFfi, media: [DebugMedia], on runtime: FakeMarmotRuntime
        ) -> ChatListMessagePreviewFfi {
            let kinds = Set(
                media.map { item -> ChatListAttachmentKindFfi in
                    switch item.mediaType.prefix(5) {
                    case "image": .photo
                    case "video": .video
                    case "audio": .audio
                    default: .file
                    }
                })
            var preview = ChatListMessagePreviewFfi(
                messageIdHex: record.messageIdHex, sender: record.sender,
                senderDisplayName: runtime.displayName(accountIdHex: record.sender), plaintext: record.plaintext,
                contentTokens: record.contentTokens, kind: record.kind, timelineAt: record.timelineAt,
                deleted: record.deleted)
            preview.groupSystem = record.groupSystem
            preview.sticker = record.sticker
            preview.deletionSource = record.deletionSource
            preview.attachmentKind = record.deleted ? nil : kinds.count > 1 ? .mixed : kinds.first
            preview.attachmentCount = record.deleted ? 0 : UInt32(media.count)
            if record.direction == "outbound" {
                preview.deliveryState =
                    record.invalidationStatus != nil
                    ? .failed : record.sourceMessageIdHex == nil ? .pending : .delivered
            }
            return preview
        }

        /// The members, and whoever else the messages name: people who have left, or never joined.
        private func everyone(me: Person) -> [Person] {
            var all = [me] + people
            for person in messages.flatMap(\.people) where person != .me && !all.contains(person) {
                all.append(person)
            }
            return all
        }

        // MARK: - Its picture

        private var pictureReference: String { "avatar:\(id)" }

        private var asset: AvatarAssetFfi? {
            picture.map {
                AvatarAssetFfi(
                    target: id, reference: pictureReference, availability: .ready, acquisition: nil,
                    contentRevision: 1, byteCount: UInt64(DebugPictures.jpeg($0, width: 192, height: 192).count))
            }
        }

        private func installPicture(on runtime: FakeMarmotRuntime) {
            runtime.avatarAssets.removeAll { $0.target == id }
            runtime.avatarBytes.removeAll { $0.reference == pictureReference }
            guard let picture, let asset else { return }
            let bytes = DebugPictures.jpeg(picture, width: 192, height: 192)
            runtime.avatarAssets.append(asset)
            runtime.avatarBytes.append(
                AvatarBytesFfi(
                    reference: pictureReference, availability: .ready, contentRevision: 1,
                    byteCount: UInt64(bytes.count), deferred: false, bytes: bytes, mediaType: "image/jpeg",
                    width: 192, height: 192))
        }

        // MARK: - Its window

        /// The open conversation as MarmotKit hands it over, the newest message last.
        private func window(
            me: Person, admins: [Person], messages: [ConversationMessageFfi], asset: AvatarAssetFfi?
        ) -> ConversationWindowSnapshotFfi {
            let isAdmin = admins.contains(me)
            let isLastAdmin = admins == [me]
            let isMember = membership == .member && !isInvitation
            let peer = isDirect ? people.first : nil
            let title: PresentationTextFfi =
                if let peer {
                    .literal(text: peer.name.isEmpty ? DisplayText.short(peer.id) : peer.name)
                } else if name.isEmpty { .unnamedGroup(memberCount: UInt64(people.count + 1)) } else {
                    .literal(text: name)
                }
            let source: PresentationSourceFfi = peer == nil ? .groupFallback : .peerProfile
            let firstUnread = unread > 0 && Int(unread) <= messages.count ? messages.count - Int(unread) : nil
            let lastRead = firstUnread.map { $0 > 0 ? messages[$0 - 1] : nil } ?? messages.last
            let participation: ConversationParticipationFfi =
                switch membership {
                case .member: isInvitation ? .pendingInvitation : .active
                case .left: .left
                case .removed: .removed
                case .deviceRemoved: .deviceRemoved
                }
            return ConversationWindowSnapshotFfi(
                revision: ConversationWindowRevisionFfi(generation: "debug-screens", sequence: 1),
                header: ConversationHeaderFfi(
                    selected: ConversationPresentationFfi(
                        title: title,
                        avatar: peer?.avatar ?? .placeholder(stableSeed: id, source: source),
                        titleSource: peer == nil ? .group : .peerProfile, avatarSource: source, peerId: peer?.id,
                        resolution: .cached),
                    memberCount: UInt64(people.count + 1), archived: isArchived, epoch: 1, lifecycle: .stable,
                    disbanding: false, unrecoverable: false,
                    capabilities: ConversationCapabilitiesFfi(
                        participation: participation, isSelfAdmin: isAdmin, isLastAdmin: isLastAdmin,
                        canSend: isMember, canInvite: isMember && isAdmin, canEditGroup: isMember && isAdmin,
                        canLeave: isMember, requiresSelfDemoteBeforeLeave: isAdmin, canCancelLeave: false,
                        canEnableDisbanding: false, canDisband: false),
                    avatarAsset: asset),
                messages: messages,
                identities: everyone(me: me).map { person in
                    ConversationIdentityFfi(
                        accountIdHex: person.id, displayName: person.name, avatar: person.avatar,
                        hasCachedProfile: !person.name.isEmpty, avatarAsset: nil)
                },
                readState: ConversationOpenReadStateFfi(
                    initialized: true, lastReadMessageIdHex: lastRead?.timeline.messageIdHex,
                    lastReadTimelineAt: lastRead?.timeline.timelineAt, manuallyMarkedUnread: isMarkedUnread,
                    unreadCount: unread, unreadMentionCount: unreadMentions,
                    firstUnreadMessageIdHex: firstUnread.map { messages[$0].timeline.messageIdHex }),
                draft: SelectedMessageDraftFfi(
                    revision: MessageDraftRevisionFfi(noPointer: .init()),
                    draft: draft.map {
                        SelectedMessageDraftContentFfi(
                            groupIdHex: id, content: $0, replyToMessageIdHex: nil, mediaAttachments: [],
                            createdAtMs: 0, updatedAtMs: Int64(Date.now.timeIntervalSince1970 * 1_000))
                    }),
                pendingConfirmation: isInvitation,
                anchor: ConversationAnchorOutcomeFfi(kind: .latest, index: nil),
                hasMoreBefore: false,
                hasMoreAfter: false)
        }
    }
#endif
