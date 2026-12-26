// coverage:ignore-file
//
//  DebugSidebarPart+Search.swift
//
//  Searching chats and their messages, including the next page of matches.
//

#if DEBUG
    import AppKit
    import MarmotKit

    extension DebugSidebarPart {
        private enum Read: Sendable {
            case normal, hold, fail, updating, older, retry, again
        }

        static let search = DebugSection(
            "Sidebar Search",
            [
                DebugScreen(
                    "over a draft", "Search covers an unfinished new chat.", find("market", ids: [0, 1], draft: true)
                )
                .shows { $0.messageMatches?.coversComposer == true && $0.finishedSearch("market", count: 4) },
                DebugScreen("before typing", "Search has just opened.", find(""))
                    .shows {
                        ($0.shows("chat.list.search") || $0.messageMatches?.isFieldFocused == true)
                            && $0.workspace.searchText.isEmpty
                    },
                DebugScreen("nothing found", "No chats or messages mention the museum.", find("museum"))
                    .shows { $0.chatMatches?.phase == .ready && $0.finishedSearch("museum", count: 0) },
            ])

        static let chatsFound = DebugSection(
            "Matching Chats",
            [
                DebugScreen("chat names", "Only the group name matches.", find("club", ids: [0]))
                    .shows { $0.chatMatches?.rows.count == 1 && $0.finishedSearch("club", count: 0) },
                DebugScreen(
                    "archived conversation", "A match in an archived conversation appears below its name.",
                    find("station", ids: [2], filter: .archived)
                ).shows {
                    $0.chatMatches?.rows.first?.row.archived == true
                        && $0.workspace.sidebarMessageSearchResultsByGroupId[DebugChat.id(2)] != nil
                },
                reached("chat reached", "The up arrow has moved from the first message to the last chat.", .chat),
                DebugScreen("many matches", "Only the first five hundred matching chats fit in the list.", manyMatches)
                    .shows {
                        $0.chatMatches?.isTruncated == true && $0.chatMatches?.hasMoreRows == false
                            && $0.chatMatches?.rows.last?.row.groupIdHex == DebugChat.id(499)
                    },
                DebugScreen("searching chats", "The list is still looking for chats.", find("museum", chats: .hold))
                    .shows { $0.chatMatches?.phase == .searching && $0.heldChatActions.first?.didReach == true },
                DebugScreen(
                    "chat search failed", "No messages matched and the chats couldn’t be searched.",
                    find("museum", chats: .fail)
                )
                .shows { $0.chatMatches?.phase == .failed && $0.finishedSearch("museum", count: 0) },
            ])

        static let messagesFound = DebugSection(
            "Matching Messages",
            [
                DebugScreen(
                    "chats and messages", "A search finds a group and messages from both sides of two chats.",
                    find("market", ids: [0, 1])
                ).shows { $0.chatMatches?.rows.count == 2 && $0.messageMatches?.visibleResults.count == 4 },
                DebugScreen(
                    "messages only", "A message matches outside the current filter.",
                    find("market", filter: .archived)
                ).shows { $0.chatMatches?.phase == .ready && $0.finishedSearch("market", count: 4) },
                reached(
                    "message reached", "The down arrow has passed the matching chats and reached a message.", .message),
                DebugScreen(
                    "searching messages", "The group name matched before the messages arrived.",
                    find("market", ids: [0, 1], messages: .hold)
                )
                .shows { $0.chatMatches?.rows.count == 2 && $0.heldChatReads.first?.didReach == true },
                DebugScreen(
                    "updating results", "The search changed while the previous matches were visible.",
                    find("market", ids: [0, 1], messages: .updating)
                )
                .shows {
                    $0.messageMatches?.isSearching == true && $0.messageMatches?.resultsQuery == "market"
                        && $0.heldChatReads.first?.didReach == true
                },
                DebugScreen(
                    "only messages loaded", "Messages matched even though the chat search failed.",
                    find("market", chats: .fail)
                )
                .shows { $0.chatMatches?.phase == .failed && $0.finishedSearch("market", count: 4) },
                DebugScreen(
                    "message search failed", "The chat names loaded but their messages couldn’t be searched.",
                    find("market", ids: [0, 1], messages: .fail)
                )
                .shows { $0.chatMatches?.phase == .ready && $0.messageMatches?.error != nil },
            ])

        static let reachedDuringSelection = reached(
            "reached while selecting", "The next chat has an outline while a different chat is selected.",
            .batch)

        static let older = DebugSection(
            "Older Sidebar Results",
            [
                DebugScreen("loading more", "Earlier messages are still loading.", find("market", messages: .older))
                    .shows { $0.messageMatches?.isLoadingMore == true && $0.heldChatReads.first?.didReach == true },
                DebugScreen(
                    "try again", "The first attempt to read older matches failed.", find("market", messages: .retry)
                )
                .shows { $0.messageMatches?.loadMoreFailureCount == 1 },
                DebugScreen(
                    "search again", "The second attempt to read older matches failed too.",
                    find("market", messages: .again)
                )
                .shows { $0.messageMatches?.offersSearchAgain == true },
            ])

        private static let market = [
            DebugChat(
                0, "Market Club", [.dan, .erin],
                [
                    DebugMessage(.dan, "Which market are we going to?", 95),
                    DebugMessage(.me, "The flower market by the river.", 74),
                ]),
            DebugChat(
                1, "", [.priya],
                [
                    DebugMessage(.me, "Meet you at the market?", 65),
                    DebugMessage(.priya, "I’m at the market now.", 22),
                ]),
            DebugChat(
                2, "Weekend Plans", [.erin, .dan], [DebugMessage(.erin, "The station is closed on Sunday.", 123)]
            ).with { $0.isArchived = true },
        ]

        /// An empty field closes when another window takes the keyboard, so this asks until it stays.
        private static func openEmptySearch(in app: DebugApp) async {
            var steadyLooks = 0
            for _ in 0..<100 where steadyLooks < 10 && !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(150))
                if app.shows("chat.list.search") {
                    steadyLooks += 1
                } else {
                    steadyLooks = 0
                    app.window?.makeKey()
                    SidebarGlobalSearchViewModel.open(in: app.workspace, globalSearch: app.messageMatches)
                }
            }
        }

        private static func find(
            _ text: String, ids: [Int] = [], filter: ChatListFilter = .active,
            draft: Bool = false, chats: Read = .normal, messages: Read = .normal
        ) -> DebugScenario {
            rows(market, filter: filter).preparing { app in
                let wait = AsyncFfiGate()
                if chats == .hold {
                    wait.isEnabled = true
                    app.heldChatActions.append(wait)
                }
                app.runtime.chatListQueryIdsHandler = { _ in
                    if chats == .fail { throw MarmotKitError.StorageBusy(details: "search") }
                    await wait.passIfArmed()
                    return ids.map(DebugChat.id)
                }
                guard messages != .normal else { return }
                let gate = BlockingFfiGate()
                if [.hold, .updating, .older].contains(messages) {
                    gate.isEnabled = true
                    app.heldChatReads.append(gate)
                }
                let records = app.runtime.timelinePagesByGroupId.values.flatMap(\.messages)
                app.runtime.timelineMessagesHandler = { query in
                    if messages == .fail { throw MarmotKitError.StorageBusy(details: "search") }
                    if messages == .hold || (messages == .updating && query.search == "market now") {
                        gate.passIfArmed()
                    }
                    var page = pagedTimeline(from: records, query: query)
                    if [.older, .retry, .again].contains(messages) {
                        if query.before != nil {
                            if messages == .older {
                                gate.passIfArmed()
                            } else {
                                throw MarmotKitError.StorageBusy(details: "search")
                            }
                        } else {
                            page.messages = Array(page.messages.suffix(2))
                            page.hasMoreBefore = true
                        }
                    }
                    return page
                }
            }.then { app in
                if draft {
                    app.workspace.showNewChat()
                    app.workspace.newChatQuery = "Car"
                    // Let the drawer finish replacing its list with the draft before asking it back.
                    try? await Task.sleep(for: .milliseconds(350))
                }
                if text.isEmpty { return await openEmptySearch(in: app) }
                if draft {
                    app.window?.makeKey()
                    SidebarGlobalSearchViewModel.open(in: app.workspace, globalSearch: app.messageMatches)
                }
                app.workspace.searchText = text
                if messages == .updating {
                    await app.wait { app.finishedSearch(text, count: 4) }
                    app.workspace.searchText = "market now"
                }
                if messages == .again {
                    await app.wait { app.messageMatches?.loadMoreFailureCount == 1 }
                    app.messageMatches?.retryLoadMore()
                }
            }
        }

        private enum Target { case chat, message, batch }

        private static func reached(_ title: String, _ note: String, _ target: Target) -> DebugScreen {
            var scenario = find("market", ids: [0, 1])
            let open = scenario.act
            scenario.act = { app in
                app.window?.makeKey()
                await open(app)
                await app.wait { app.chatMatches?.rows.count == 2 && app.finishedSearch("market", count: 4) }
                guard let window = app.window, !Task.isCancelled else { return }
                if target == .batch, let first = app.chatMatches?.rows.first {
                    app.session.accountScope?.chatListSelection.begin(with: first.row.groupIdHex)
                }
                window.makeKey()
                SidebarGlobalSearchViewModel.open(in: app.workspace, globalSearch: app.messageMatches)
                await app.wait { app.messageMatches?.isFieldFocused == true }
                guard !Task.isCancelled else { return }
                guard app.messageMatches?.moveSelection(down: true) == true else { return }
                if target != .message { app.sidebarSearchKey = .up }
            }
            return DebugScreen(title, note, scenario).shows { app in
                app.messageMatches?.isFieldFocused == true && app.chatMatches?.rows.count == 2
                    && (target == .message || app.sidebarSearchKey == .up)
                    && (target == .message) == (app.messageMatches?.selectedResultID != nil)
                    && (target != .batch || app.session.accountScope?.chatListSelection.isActive == true)
            }
        }

        private static var manyMatches: DebugScenario {
            let routes = [
                ("Old mill", "Meet by the gate at ten."), ("Canal path", "The bridge is open again."),
                ("North ridge", "Bring a warm coat."), ("Harbour", "See you on the pier!"),
                ("Willow wood", "Look out for bluebells."), ("Waterfall", "The steps are slippery."),
                ("West hill", "Anyone need a lift?"), ("Beacon", "Back before dark."),
                ("River loop", "Start at the lock."), ("Quarry", "Boots are a good idea."),
            ]
            let chats = (0...500).map { index in
                let route = routes[index % routes.count]
                return DebugChat(
                    index, "Walk \(index + 1) · \(route.0)", [.dan, .erin],
                    [DebugMessage(index.isMultiple(of: 2) ? .dan : .erin, route.1, Double(25 + index * 330))])
            }
            return rows(chats).preparing { app in
                let ids = chats.map(\.id)
                app.runtime.chatListQueryIdsHandler = { _ in ids }
                let shown = app.runtime.presentedChatRows(groupIds: Array(ids.prefix(500)))
                app.runtime.chatListQueryWindowRowLimit = 50
                app.runtime.chatListQueryWindowPages = (2...10).map { page in
                    let end = page * 50
                    let start = max(0, end - 150)
                    return ChatListWindowSnapshotFfi(
                        subscriptionGeneration: "query-window-1", sequence: UInt64(page), view: .chats,
                        rows: Array(shown[start..<end]), hasMoreBefore: start > 0, hasMoreAfter: end < 500,
                        anchor: .retained(groupIdHex: shown[end - 51].row.groupIdHex, index: UInt32(end - 51 - start)))
                }
            }.then { app in
                app.workspace.searchText = "walk"
                guard let search = app.chatMatches else { return }
                await app.wait { search.phase == .ready }
                for _ in 0..<9 where search.hasMoreRows && !Task.isCancelled {
                    search.pageForward()
                    await search.windowCommandTask?.value
                }
                await app.wait { app.window?.contentView != nil }
                try? await Task.sleep(for: .milliseconds(350))
                var views = [app.window?.contentView].compactMap(\.self)
                while let view = views.popLast() {
                    if let table = view as? NSTableView, table.numberOfRows > 20 {
                        table.scrollRowToVisible(table.numberOfRows - 1)
                        break
                    }
                    views += view.subviews
                }
            }
        }
    }

    private extension DebugApp {
        var chatMatches: ChatListSearchViewModel? { session.accountScope?.chatListSearch }
        var messageMatches: SidebarGlobalSearchViewModel? { session.accountScope?.globalMessageSearch }
        func finishedSearch(_ text: String, count: Int) -> Bool {
            messageMatches?.resultsQuery == text && messageMatches?.isSearching == false
                && messageMatches?.visibleResults.count == count
        }
    }
#endif
