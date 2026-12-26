// coverage:ignore-file
//
//  DebugMessage.swift
//
//  One made-up message, written the way it is read: who, what, how long ago, and what happened to it.
//
//      DebugMessage(.carol, "Yes! I’ll bring cake.", 24).reacted("🎂", by: [.me, .dan])
//

#if DEBUG
    import Foundation
    import MarmotKit

    nonisolated struct DebugMessage {
        typealias Person = DebugChats.Person

        let sender: Person
        let text: String
        let minutesAgo: Double
        /// What other messages in the chat call it, to answer or thread it.
        private(set) var name: String?
        private(set) var media: [DebugMedia] = []
        private var kind: UInt64 = 9
        private var tags: [[String]] = []
        private var tokens = MarkdownDocumentFfi(blocks: [], truncated: false)
        private var answered: String?
        private var root: String?
        private var reactions: [(emoji: String, people: [Person])] = []
        private var mentioned: [Person] = []
        private var system: GroupSystemEventFfi?
        private var systemPeople: (actor: Person?, subject: Person?) = (nil, nil)
        private var changes: [(inout TimelineMessageRecordFfi) -> Void] = []

        init(_ sender: Person, _ text: String = "", _ minutesAgo: Double) {
            self.sender = sender
            self.text = text
            self.minutesAgo = minutesAgo
        }

        // MARK: - What it is

        func called(_ name: String) -> DebugMessage { with { $0.name = name } }
        func carrying(_ media: DebugMedia...) -> DebugMessage { carrying(media) }

        func carrying(_ media: [DebugMedia]) -> DebugMessage {
            with { message in
                for var item in media {
                    // Two of the same photo in one message are still two attachments.
                    item.copy += message.media.count { $0.fileName == item.fileName }
                    message.media.append(item)
                }
            }
        }

        /// Draws as `blocks`. The text stays what the chat list, search and copying use.
        func formatted(_ blocks: MarkdownBlockFfi...) -> DebugMessage { formatted(blocks) }

        func formatted(_ blocks: [MarkdownBlockFfi], truncated: Bool = false) -> DebugMessage {
            with { $0.tokens = MarkdownDocumentFfi(blocks: blocks, truncated: truncated) }
        }

        func mentioning(_ people: Person...) -> DebugMessage { with { $0.mentioned = people } }

        /// Answers an earlier message, by the name it was given.
        func answering(_ name: String) -> DebugMessage { with { $0.answered = name } }

        /// Belongs to the thread under an earlier message.
        func inThread(under root: String, answering parent: String? = nil) -> DebugMessage {
            with {
                $0.kind = 1111
                $0.root = root
                $0.answered = parent ?? root
            }
        }

        func reacted(_ emoji: String, by people: [Person]) -> DebugMessage {
            with { $0.reactions.append((emoji, people)) }
        }

        func sticker(_ sticker: StickerRefFfi) -> DebugMessage { changed { $0.sticker = sticker } }

        func poll(
            _ options: [(String, UInt64)], multiple: Bool = false, chosen: [Int] = [], participants: UInt64? = nil,
            endsAt: UInt64? = nil, isOpen: Bool = true
        ) -> DebugMessage {
            let question = text
            return with {
                $0.kind = 1068
                $0.changes.append { record in
                    record.poll = PollProjectionFfi(
                        question: question,
                        options: options.enumerated().map {
                            PollOptionResultFfi(id: "option-\($0.offset)", label: $0.element.0, votes: $0.element.1)
                        },
                        pollType: multiple ? .multipleChoice : .singleChoice,
                        participants: participants ?? options.reduce(0) { $0 + $1.1 },
                        localSelection: chosen.map { "option-\($0)" }, creator: record.sender, endsAt: endsAt,
                        open: isOpen)
                }
            }
        }

        // MARK: - What happened to it

        func edited(times: UInt64 = 1) -> DebugMessage {
            changed {
                $0.edit = TimelineEditSummaryFfi(
                    editCount: times, latestEditMessageIdHex: "\($0.messageIdHex)-edit", editedAt: $0.timelineAt + 60)
            }
        }

        func deleted(by source: DeletionSourceFfi = .author) -> DebugMessage {
            changed {
                $0.deleted = true
                $0.deletionSource = source
                $0.plaintext = ""
                $0.media = []
            }
        }

        /// Mine, and still on its way.
        var sending: DebugMessage { changed { $0.sourceMessageIdHex = nil } }

        /// Mine, and it never left.
        var failed: DebugMessage {
            changed {
                $0.sourceMessageIdHex = nil
                $0.invalidationStatus = MessageItem.localPublishFailedStatus
            }
        }

        /// The group has moved on without it.
        var notInGroupHistory: DebugMessage { changed { $0.invalidationStatus = "invalidated" } }

        var reported: DebugMessage { changed { $0.hasReports = true } }

        func disappearing(after seconds: UInt64) -> DebugMessage {
            changed {
                $0.retentionSeconds = seconds
                $0.retentionExpiresAt = $0.timelineAt + seconds
            }
        }

        /// Anything the rest doesn't cover.
        func changed(_ change: @escaping (inout TimelineMessageRecordFfi) -> Void) -> DebugMessage {
            with { $0.changes.append(change) }
        }

        func ofKind(_ kind: UInt64, tags: [[String]] = []) -> DebugMessage {
            with {
                $0.kind = kind
                $0.tags += tags
            }
        }

        // MARK: - Notices

        /// A line about the group, such as someone joining. `type` is MarmotKit's name for it.
        static func notice(
            _ type: String, _ minutesAgo: Double, by actor: Person? = nil, about subject: Person? = nil,
            name: String? = nil, oldName: String? = nil, oldSeconds: UInt64? = nil, seconds: UInt64? = nil,
            text: String = "", writtenByMember: Bool = false
        ) -> DebugMessage {
            DebugMessage(actor ?? subject ?? .carol, text, minutesAgo).with {
                $0.kind = 1210
                $0.systemPeople = (actor, subject)
                $0.system = GroupSystemEventFfi(
                    provenance: writtenByMember ? .memberAuthored : .authenticatedGroupState,
                    actorDisplayName: actor.flatMap { $0 == .me ? nil : $0.name },
                    subjectDisplayName: subject.flatMap { $0 == .me ? nil : $0.name },
                    systemType: type, text: text, actorAccountIdHex: actor?.id, subjectAccountIdHex: subject?.id,
                    name: name, oldName: oldName, oldRetentionSeconds: oldSeconds, newRetentionSeconds: seconds)
            }
        }

        private func with(_ change: (inout DebugMessage) -> Void) -> DebugMessage {
            var message = self
            change(&message)
            return message
        }

        // MARK: - For the runtime

        /// Everyone the message is about.
        var people: [Person] {
            [sender, systemPeople.actor, systemPeople.subject].compactMap(\.self) + mentioned
                + reactions.flatMap(\.people)
        }

        /// The message as MarmotKit hands it over. `earlier` is what it can answer, by name.
        func record(
            number: Int, in chatID: String, me: Person, earlier: [String: ConversationMessageFfi]
        ) -> ConversationMessageFfi {
            func resolved(_ person: Person) -> Person { person == .me ? me : person }
            let id = MessageMediaDiskCacheKey.plaintextDigest(for: Data("\(chatID)-\(name ?? "")-\(number)".utf8))
            let author = resolved(sender)
            let target = answered.flatMap { earlier[$0]?.timeline }
            let rootID = root.flatMap { earlier[$0]?.timeline.messageIdHex }
            var event = system
            if system != nil {
                event?.actorAccountIdHex = systemPeople.actor.map { resolved($0).id }
                event?.subjectAccountIdHex = systemPeople.subject.map { resolved($0).id }
            }
            var record = timelineMessage(
                id: id,
                // Delivered: without a source an old message of one's own reads as not sent.
                sourceMessageIdHex: MessageMediaDiskCacheKey.plaintextDigest(for: Data(id.utf8)),
                direction: author == me ? "outbound" : "inbound",
                groupIdHex: chatID,
                sender: author.id,
                plaintext: text,
                kind: kind,
                tags: tags.map { MessageTagFfi(values: $0) },
                recordedAt: DebugFixtures.minutesAgo(minutesAgo),
                media: media.map(\.reference),
                thread: rootID.map {
                    TimelineThreadRefFfi(rootMessageIdHex: $0, parentMessageIdHex: target?.messageIdHex ?? $0)
                },
                groupSystem: event,
                replyToMessageIdHex: target?.messageIdHex,
                replyPreview: target.map {
                    TimelineReplyPreviewFfi(
                        messageIdHex: $0.messageIdHex, replyToMessageIdHex: $0.replyToMessageIdHex, sender: $0.sender,
                        plaintext: $0.plaintext, contentTokens: $0.contentTokens, kind: $0.kind, sticker: $0.sticker,
                        mediaJson: nil, media: $0.media, deleted: $0.deleted, deletionSource: $0.deletionSource,
                        invalidationStatus: $0.invalidationStatus, thread: $0.thread, retentionSeconds: nil,
                        retentionExpiresAt: nil)
                },
                contentTokens: tokens)
            for change in changes { change(&record) }
            let summary = reactions.enumerated().map { index, reaction in
                let people = reaction.people.map(resolved)
                let isMine = people.contains(me)
                return ConversationReactionFfi(
                    emoji: reaction.emoji, count: UInt64(people.count), reactors: people.map(\.id),
                    viewerReacted: isMine, reactionMessageIdHex: isMine ? "\(id.prefix(60))ea\(index)" : nil)
            }
            return ConversationMessageFfi(
                timeline: record,
                references: ConversationMessageReferencesFfi(
                    messageIdHex: id, sender: author.id, replyAuthor: target?.sender,
                    mentions: mentioned.map { resolved($0).id }, mentionsTruncated: false,
                    mentionsViewer: mentioned.contains(.me), replyMentions: [], replyMentionsTruncated: false,
                    system: event.map {
                        ConversationSystemReferencesFfi(
                            systemType: $0.systemType, actor: $0.actorAccountIdHex, subject: $0.subjectAccountIdHex)
                    },
                    reactions: ConversationReactionsFfi(
                        totalCount: summary.reduce(0) { $0 + $1.count }, totalKinds: UInt64(summary.count),
                        items: summary, omittedKinds: 0)))
        }
    }
#endif
