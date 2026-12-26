// coverage:ignore-file
//
//  DebugChats.swift
//
//  The made-up chats behind every state, so a sheet, a notice or a broken chat is seen where people
//  see it.
//

#if DEBUG
    import Foundation
    import MarmotKit

    nonisolated enum DebugChats {
        nonisolated struct Person {
            let id: String
            let name: String

            /// Whoever is signed in.
            static let me = Person(id: "", name: "")
            static let carol = Person(id: String(repeating: "ca40", count: 16), name: "Carol")
            static let dan = Person(id: String(repeating: "da40", count: 16), name: "Dan")
            static let erin = Person(id: String(repeating: "e414", count: 16), name: "Erin")
            static let farid = Person(id: String(repeating: "fa41", count: 16), name: "Farid")
        }

        nonisolated struct Line {
            let sender: Person
            let text: String
            let minutesAgo: Double

            init(_ sender: Person, _ text: String, _ minutesAgo: Double) {
                self.sender = sender
                self.text = text
                self.minutesAgo = minutesAgo
            }
        }

        nonisolated struct Chat {
            let id: String
            let name: String
            let lines: [Line]

            var others: [Person] { name == "Neighbours" ? [.dan, .farid] : [.carol, .dan, .erin] }
        }

        /// The newest first, as the chat list has them. The first one is open.
        static let all: [Chat] = {
            let chats: [(String, [Line])] = [
                (
                    "Book Club",
                    [
                        Line(.carol, "Did everyone finish chapter six?", 1_500),
                        Line(.dan, "Almost. The end of five kept me up.", 1_494),
                        Line(.me, "Same here. I read it twice.", 1_490),
                        Line(.erin, "No spoilers please, I’m still on four!", 1_452),
                        Line(.carol, "Then let’s talk about one to four on Thursday.", 1_450),
                        Line(.me, "Works for me. Same place?", 38),
                        Line(.dan, "The café closes early this week. My place instead?", 31),
                        Line(.erin, "Yes! I’ll bring cake.", 24),
                        Line(.carol, "Perfect. Thursday at Dan’s then.", 9),
                    ]
                ),
                (
                    "Climbing",
                    [
                        Line(.me, "The new wall opens on Saturday.", 130),
                        Line(.dan, "I’m in. Who has a spare rope?", 95),
                    ]
                ),
                (
                    "Family",
                    [
                        Line(.carol, "Dinner on Sunday? I’m making the lemon one.", 320),
                        Line(.me, "We’ll be there at six.", 300),
                    ]
                ),
                (
                    "Garden Share",
                    [Line(.erin, "Too many tomatoes again. Help yourselves, they’re by the gate.", 1_700)]
                ),
                ("Neighbours", [Line(.farid, "The lift is fixed.", 2_900)]),
                (
                    "Open Studio",
                    [
                        Line(.carol, "Doors at ten, coffee from nine thirty.", 4_400),
                        Line(.me, "I’ll bring the prints.", 4_380),
                    ]
                ),
                ("Sunday Football", [Line(.dan, "Seven so far, we need three more.", 7_300)]),
                ("Travel Plans", [Line(.erin, "The early train is cheaper, but it’s very early.", 11_600)]),
            ]
            return chats.enumerated().map { index, chat in
                Chat(id: String(repeating: "\(index)f", count: 32), name: chat.0, lines: chat.1)
            }
        }()

        /// Gives `owner`, and no other profile, all the chats, as their admin.
        static func install(on runtime: FakeMarmotRuntime, for owner: AccountSummaryFfi) {
            runtime.chatsOwnerAccountRef = owner.label
            let me = Person(
                id: owner.accountIdHex,
                name: owner.accountIdHex == DebugFixtures.accountIdHex
                    ? DebugFixtures.profileName : DebugFixtures.otherProfileName)
            for person in [Person.carol, .dan, .erin, .farid] {
                runtime.installProfile(accountIdHex: person.id, profile: DebugFixtures.profile(person.name))
            }
            for chat in all {
                let people = [me] + chat.others
                let messages = chat.lines.enumerated().map { message($1, number: $0, in: chat, me: me) }
                runtime.installGroupDetailsRecord(
                    GroupDetailsFfi(
                        group: DebugFixtures.group(id: chat.id, name: chat.name),
                        members: people.map { member($0, account: $0.id == me.id ? owner.label : nil) }))
                runtime.timelinePagesByGroupId[chat.id] = TimelinePageFfi(
                    messages: messages.map(\.timeline), hasMoreBefore: false, hasMoreAfter: false)
                runtime.conversationWindowInitialSnapshots[chat.id] = window(
                    on: chat, people: people, messages: messages)
            }
        }

        /// Takes the admin role in the open chat away from whoever is signed in.
        static func makeCarolTheAdmin(on runtime: FakeMarmotRuntime) {
            guard var details = runtime.groupDetailsById[DebugFixtures.groupIdHex] else { return }
            for index in details.members.indices {
                details.members[index].isAdmin = details.members[index].memberIdHex == Person.carol.id
            }
            runtime.installGroupDetailsRecord(details)
            let chat = DebugFixtures.groupIdHex
            guard var header = runtime.conversationWindowInitialSnapshots[chat]?.header else { return }
            header.capabilities.isSelfAdmin = false
            header.capabilities.isLastAdmin = false
            header.capabilities.canInvite = false
            header.capabilities.canEditGroup = false
            header.capabilities.requiresSelfDemoteBeforeLeave = false
            runtime.conversationWindowInitialSnapshots[chat]?.header = header
        }

        private static func member(_ person: Person, account: String?) -> GroupMemberDetailsFfi {
            GroupMemberDetailsFfi(
                memberIdHex: person.id, account: account, local: account != nil, isAdmin: account != nil,
                isSelf: account != nil, npub: "npub1fake\(person.name.lowercased())", displayName: person.name)
        }

        private static func message(_ line: Line, number: Int, in chat: Chat, me: Person) -> ConversationMessageFfi {
            let id = "debug-\(chat.id.prefix(2))-\(number)"
            let isMine = line.sender.id == Person.me.id
            let sender = isMine ? me : line.sender
            let record = timelineMessage(
                id: id,
                // Delivered: without a source an old message of one's own reads as not sent.
                sourceMessageIdHex: "\(id)-source",
                direction: isMine ? "outbound" : "inbound",
                groupIdHex: chat.id,
                sender: sender.id,
                plaintext: line.text,
                recordedAt: DebugFixtures.minutesAgo(line.minutesAgo))
            return ConversationMessageFfi(
                timeline: record,
                references: ConversationMessageReferencesFfi(
                    messageIdHex: id, sender: sender.id, replyAuthor: nil, mentions: [], mentionsTruncated: false,
                    mentionsViewer: false, replyMentions: [], replyMentionsTruncated: false, system: nil,
                    reactions: ConversationReactionsFfi(totalCount: 0, totalKinds: 0, items: [], omittedKinds: 0)))
        }

        /// The open conversation as MarmotKit hands it over: everything read, the newest message last.
        private static func window(
            on chat: Chat, people: [Person], messages: [ConversationMessageFfi]
        ) -> ConversationWindowSnapshotFfi {
            ConversationWindowSnapshotFfi(
                revision: ConversationWindowRevisionFfi(generation: "debug-screens", sequence: 1),
                header: ConversationHeaderFfi(
                    selected: ConversationPresentationFfi(
                        title: .literal(text: chat.name),
                        avatar: .placeholder(stableSeed: chat.id, source: .groupFallback),
                        titleSource: .group, avatarSource: .groupFallback, peerId: nil, resolution: .cached),
                    memberCount: UInt64(people.count), archived: false, epoch: 1, lifecycle: .stable,
                    disbanding: false, unrecoverable: false,
                    capabilities: ConversationCapabilitiesFfi(
                        participation: .active, isSelfAdmin: true, isLastAdmin: true, canSend: true, canInvite: true,
                        canEditGroup: true, canLeave: true, requiresSelfDemoteBeforeLeave: true, canCancelLeave: false,
                        canEnableDisbanding: false, canDisband: false),
                    avatarAsset: nil),
                messages: messages,
                identities: people.map { person in
                    ConversationIdentityFfi(
                        accountIdHex: person.id, displayName: person.name,
                        avatar: .placeholder(stableSeed: person.id, source: .peerProfile), hasCachedProfile: true,
                        avatarAsset: nil)
                },
                readState: ConversationOpenReadStateFfi(
                    initialized: true, lastReadMessageIdHex: messages.last?.timeline.messageIdHex,
                    lastReadTimelineAt: messages.last?.timeline.timelineAt, manuallyMarkedUnread: false,
                    unreadCount: 0, unreadMentionCount: 0, firstUnreadMessageIdHex: nil),
                draft: SelectedMessageDraftFfi(revision: MessageDraftRevisionFfi(noPointer: .init()), draft: nil),
                pendingConfirmation: false,
                anchor: ConversationAnchorOutcomeFfi(kind: .latest, index: nil),
                hasMoreBefore: false,
                hasMoreAfter: false)
        }
    }
#endif
