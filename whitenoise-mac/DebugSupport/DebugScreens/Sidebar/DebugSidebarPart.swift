// coverage:ignore-file
//
//  DebugSidebarPart.swift
//
//  The chat list and its filters.
//

#if DEBUG
    import SwiftUI
    import MarmotKit

    enum DebugSidebarPart {
        static let part = DebugPart(
            title: "Sidebar",
            sections: [
                list, previews, filters, empty, selection, search, chatsFound, messagesFound, older, notices, profiles,
                window,
            ])

        static let list = DebugSection(
            "Chat List Rows",
            [
                DebugScreen(
                    "everyday chats", "A conversation is open beside pinned, muted and unread chats.",
                    .chats(
                        DebugChats.all[1].with { $0.picture = .sunset },
                        DebugChats.all[2].with { $0.isMuted = true },
                        DebugChats.all[6].with {
                            $0.isMarkedUnread = true
                            $0.changeRow = { $0.hasUnread = true }
                        },
                        DebugChat(
                            4, "Night Walks", [.priya, .dan],
                            [DebugMessage(.dan, "@Alice are you joining us?", 14).mentioning(.me)]
                        ).with {
                            $0.unread = 126
                            $0.unreadMentions = 1
                        },
                        DebugChat(10, "Autumn Fair", [.erin, .dan], [DebugMessage(.erin, "See you next year!", 21600)])
                    ).preparing { app in
                        app.sidebarOfficials = OfficialAccounts(
                            whiteNoisePubkey: nil, marmotPubkey: nil,
                            supportPubkey: DebugChats.Person.farid.id)
                    }
                ).shows { $0.hasLoadedChat && $0.sidebarRows.count == 11 },
                DebugScreen(
                    "leaving a busy group", "A muted group still has a mention and over a hundred unread messages.",
                    .chats(
                        DebugChat(
                            4, "North Harbour Community Garden Volunteers", [.dan, .erin],
                            [DebugMessage(.dan, "@Alice can you bring the seeds?", 4).mentioning(.me)]
                        ).with {
                            $0.isMuted = true
                            $0.unread = 126
                            $0.unreadMentions = 1
                            $0.changeRow = { $0.leaveRequestPending = true }
                        })
                ).shows { app in
                    app.sidebarRows.contains {
                        $0.row.leaveRequestPending && $0.row.muted && $0.row.unreadMention && $0.row.unreadCount > 99
                    }
                },
                DebugScreen(
                    "long and missing names", "Some names fill the row and others are missing altogether.",
                    rows([
                        DebugChat(
                            1,
                            "NorthHarbourCommunityGardenAndAllotmentAssociationSpringPlantExchangeVolunteersCommittee",
                            [.dan, .erin],
                            [
                                DebugMessage(
                                    .dan,
                                    "We’ve changed the meeting point. Follow the riverside path until you see the little green gate.",
                                    4)
                            ]),
                        DebugChat(
                            2, "نادي القراءة", [.layla, .erin], [DebugMessage(.layla, "هل نلتقي مساء الخميس؟", 15)]),
                        DebugChat(3, "", [.dan, .erin], [DebugMessage(.erin, "It’s a surprise!", 45)]),
                        DebugChat(4, "Writing Circle", [.dan, .priya], []),
                        DebugChat(5, "", [.longName], [DebugMessage(.longName, "Thanks!", 80)]),
                        DebugChat(6, "", [.nameless], []),
                    ]).preparing { app in
                        app.runtime.presentedChatRowChanges[DebugChat.id(6)] = {
                            $0.presentation.title = .unavailableConversation
                        }
                        app.runtime.presentedChatRowChanges[DebugChat.id(3)] = {
                            $0.presentation.title = .unnamedGroup(memberCount: 3)
                        }
                    }
                ).shows { $0.sidebarRows.count == 6 },
                DebugScreen(
                    "blocked contact", "A blocked contact’s chat is still in the list.",
                    .chat("", with: [.dan], [DebugMessage(.dan, "Can we talk?", 16)]).preparing { app in
                        app.runtime.blockedUsers = [
                            .init(
                                publicKey: DebugChats.Person.dan.id, isPrivate: true,
                                createdAtMs: Int64(DebugFixtures.minutesAgo(10)) * 1000)
                        ]
                    }
                ).shows {
                    $0.hasLoadedChat
                        && $0.session.accountScope?.blockedUsers.isBlocked(accountID: DebugChats.Person.dan.id) == true
                },
                DebugScreen(
                    "leaving a group", "A request to leave the neighbours’ group is still waiting.",
                    .chats(DebugChats.all[6].with { $0.changeRow = { $0.leaveRequestPending = true } })
                ).shows { $0.sidebarRows.contains { $0.row.leaveRequestPending } },
                DebugScreen(
                    "groups in transition", "An ending group and an upgraded group appear in Left Chats.",
                    rows(
                        [
                            DebugChats.all[2].with { $0.changeRow = { $0.disbanding = true } },
                            DebugChats.all[3].with { $0.changeRow = { $0.lifecycleState = .reinitialized } },
                        ], filter: .left)
                ).shows { $0.sidebarRows.count == 2 && $0.workspace.chatListFilter == .left },
                DebugScreen("nothing selected", "The last conversation has been closed.", rows(DebugChats.all))
                    .shows { $0.sidebarRows.count == 11 && $0.workspace.selection == nil },
                DebugScreen("loading chats", "The first list of chats hasn’t arrived yet.", loading(false))
                    .shows { $0.runtime.openPresentedChatListGate.didReach && $0.sidebarRows.isEmpty },
                DebugScreen("couldn’t load", "The first attempt to read the chat list failed.", loading(true))
                    .shows { $0.session.accountScope?.chatListModel.loadFailure != nil },
            ])

        static func rows(_ chats: [DebugChat], filter: ChatListFilter = .active) -> DebugScenario {
            DebugScenario(
                start: .noChats,
                prepare: { app in
                    DebugChats.install(chats, on: app.runtime, for: app.owner)
                },
                arrange: { app in
                    app.workspace.leaveActiveConversation()
                    app.workspace.selection = nil
                    app.workspace.chatListFilter = filter
                })
        }

        private static func loading(_ fails: Bool) -> DebugScenario {
            DebugScenario(
                start: .noChats,
                prepare: { app in
                    if fails {
                        app.runtime.openPresentedChatListErrors = [MarmotKitError.StorageFull(details: "chat list")]
                    }
                    let gate = app.runtime.openPresentedChatListGate
                    app.hold(gate)
                })
        }

        static let departed = [
            DebugChats.all[2].with { $0.membership = .left },
            DebugChats.all[3].with { $0.membership = .removed },
            DebugChats.all[6].with { $0.membership = .deviceRemoved },
            DebugChats.all[7].with { $0.changeRow = { $0.lifecycleState = .disbanded } },
        ]

        static let filters = DebugSection(
            "Chat List Filters",
            filterPanels + [
                filtered("unread", "Only chats with unread messages are visible.", .unread, DebugChats.all),
                filtered(
                    "invitations", "A person and a group have invited you to chat.", .invites,
                    [DebugChats.all[1], DebugChats.all[2]].map {
                        $0.with {
                            $0.isInvitation = true
                            $0.isMine = false
                            $0.unread = 0
                            $0.picture = .snow
                        }
                    }),
                filtered("left chats", "These chats ended or are no longer available on this Mac.", .left, departed),
                filtered(
                    "all archived", "Every chat has been archived.", .active,
                    [DebugChats.all[2].with { $0.isArchived = true }]),
                filtered("only past chats", "All the groups have been left or ended.", .active, departed),
                filtered("all read", "There are no unread messages.", .unread),
                filtered("no invitations", "All invitations have been answered.", .invites),
                filtered("nothing archived", "No chats have been archived.", .archived),
                filtered("none left", "There are no past chats on this Mac.", .left),
            ])

        private static var filterPanels: [DebugScreen] {
            // Earlier systems use a blocking native menu.
            guard #available(macOS 26.0, *) else { return [] }
            return [
                filterPanel("panel open", "The filter panel opens over the chat list.", .active),
                filterPanel("unread selected", "The filter panel shows Unread as the current choice.", .unread),
            ]
        }

        private static func filterPanel(_ title: String, _ note: String, _ filter: ChatListFilter) -> DebugScreen {
            DebugScreen(
                title, note,
                rows(DebugChats.all, filter: filter).then { app in
                    // The toolbar needs its frame before it can open the glass panel.
                    try? await Task.sleep(for: .milliseconds(500))
                    app.window?.makeKey()
                    await app.press("chat.list.filter")
                }
            ).shows { app in
                app.workspace.chatListFilter == filter && app.shows("chat.list.filter.panel")
            }
        }

        private static func filtered(
            _ title: String, _ note: String, _ filter: ChatListFilter,
            _ chats: [DebugChat] = [DebugChats.all[0]]
        ) -> DebugScreen {
            DebugScreen(title, note, rows(chats, filter: filter)).shows {
                $0.workspace.chatListFilter == filter && $0.sidebarRows.count == chats.count
            }
        }
    }

    extension DebugApp {
        var sidebarRows: [PresentedChatRowFfi] { session.accountScope?.chatListModel.presentedRows ?? [] }
    }
#endif
