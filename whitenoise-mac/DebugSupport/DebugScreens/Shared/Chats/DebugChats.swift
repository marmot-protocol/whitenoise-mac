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
        /// The newest first, as the chat list has them. The first one is open.
        static let all: [DebugChat] = [
            DebugChat(
                0, "Book Club", [.carol, .dan, .erin],
                [
                    DebugMessage(.carol, "Did everyone finish chapter six?", 1_500),
                    DebugMessage(.dan, "Almost. The end of five kept me up.", 1_494),
                    DebugMessage(.me, "Same here. I read it twice.", 1_490).reacted("😂", by: [.dan]),
                    DebugMessage(.erin, "No spoilers please, I’m still on four!", 1_452),
                    DebugMessage(.carol, "Then let’s talk about one to four on Thursday.", 1_450)
                        .reacted("👍", by: [.erin, .dan, .me]),
                    DebugMessage(.me, "Works for me. Same place?", 38),
                    DebugMessage(.dan, "The café closes early this week. My place instead?", 31),
                    DebugMessage(.erin, "Yes! I’ll bring cake.", 24),
                    DebugMessage(.carol, "Perfect. Thursday at Dan’s then.", 9),
                ]
            ).with { $0.picture = .dawn },
            DebugChat(
                1, "", [.erin],
                [
                    DebugMessage(.me, "Do you still have my cake tin?", 60),
                    DebugMessage(.erin, "I do! And there’s cake in it.", 52),
                ]
            ).with { $0.unread = 1 },
            DebugChat(
                2, "Climbing", [.dan, .farid, .priya],
                [
                    DebugMessage(.me, "The new wall opens on Saturday.", 130),
                    DebugMessage(.dan, "I’m in. Who has a spare rope?", 95),
                ]
            ).with { $0.picture = .snow },
            DebugChat(
                3, "Family", [.carol, .dan, .erin],
                [
                    DebugMessage(.carol, "Dinner on Sunday? I’m making the lemon one.", 320),
                    DebugMessage(.me, "We’ll be there at six.", 300),
                ]
            ).with { $0.isPinned = true },
            DebugChat(
                4, "", [.hana],
                [DebugMessage(.hana, "写真、とてもきれいでした。ありがとう！", 1_100)]
            ),
            DebugChat(
                5, "Garden Share", [.carol, .dan, .erin, .layla],
                [DebugMessage(.erin, "Too many tomatoes again. Help yourselves, they’re by the gate.", 1_700)]
            ).with {
                $0.picture = .meadow
                $0.isMuted = true
                $0.unread = 12
            },
            DebugChat(6, "Neighbours", [.dan, .farid], [DebugMessage(.farid, "The lift is fixed.", 2_900)]),
            DebugChat(
                7, "Open Studio", [.carol, .dan, .erin],
                [
                    DebugMessage(.carol, "Doors at ten, coffee from nine thirty.", 4_400),
                    DebugMessage(.me, "I’ll bring the prints.", 4_380),
                ]),
            DebugChat(8, "", [.farid], [DebugMessage(.me, "Thanks for the lift home!", 5_800)]),
            DebugChat(
                9, "Sunday Football", Person.crowd(9),
                [DebugMessage(.dan, "Seven so far, we need three more.", 7_300)]
            ).with { $0.isMine = false },
            DebugChat(
                10, "Travel Plans", [.carol, .dan, .erin],
                [DebugMessage(.erin, "The early train is cheaper, but it’s very early.", 11_600)]
            ).with { $0.picture = .sea },
        ]

        /// Gives `owner`, and no other profile, these chats.
        static func install(
            _ chats: [DebugChat] = all, on runtime: FakeMarmotRuntime, for owner: AccountSummaryFfi
        ) {
            runtime.chatsOwnerAccountRef = owner.label
            for chat in chats { add(chat, on: runtime, for: owner) }
        }

        /// Adds a chat, or puts it in place of the one with the same id.
        static func add(_ chat: DebugChat, on runtime: FakeMarmotRuntime, for owner: AccountSummaryFfi) {
            let me = Person(
                id: owner.accountIdHex,
                name: owner.accountIdHex == DebugFixtures.accountIdHex
                    ? DebugFixtures.profileName : DebugFixtures.otherProfileName)
            chat.install(on: runtime, for: owner, me: me)
        }

        /// Takes the admin role in the open chat away from whoever is signed in.
        static func makeCarolTheAdmin(on runtime: FakeMarmotRuntime) {
            guard var details = runtime.groupDetailsById[DebugFixtures.groupIdHex] else { return }
            for index in details.members.indices {
                details.members[index].isAdmin = details.members[index].memberIdHex == Person.carol.id
            }
            details.group.admins = [Person.carol.id]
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
    }
#endif
