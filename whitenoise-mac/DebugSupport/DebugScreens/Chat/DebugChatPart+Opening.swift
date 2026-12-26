// coverage:ignore-file
//
//  DebugChatPart+Opening.swift
//
//  Opening a conversation and finding messages in its history.
//

#if DEBUG
    import MarmotKit
    import SwiftUI

    extension DebugChatPart {
        static let club = DebugChats.all[0].messages

        static let opening = DebugSection(
            "Opening a Chat",
            [
                DebugScreen(
                    "new messages", "The last three messages haven’t been read.",
                    .chat(club) {
                        $0.unread = 3
                        $0.changeWindow = { $0.anchor = .init(kind: .firstUnread, index: 6) }
                    }
                ).shows { $0.chatModel?.unreadDivider != nil },
                DebugScreen(
                    "long group name", "The name runs out of room in the toolbar.",
                    .chat(
                        "North Harbour Community Garden and Allotment Association Spring Plant Exchange Volunteers",
                        club)
                ).shows { $0.hasLoadedChat },
                DebugScreen(
                    "disappearing in a group", "The group keeps messages for one day.",
                    .chat(club.suffix(4).map { $0.disappearing(after: 86_400) }) {
                        $0.changeGroup = { $0.disappearingMessageSecs = 86_400 }
                    }
                ).shows { $0.hasLoadedChat },
                DebugScreen(
                    "several disappearing in a row",
                    "Each keeps its own countdown, though only the last shows its time.",
                    .chat([
                        DebugMessage(.dan, "The gate has a new code.", 15).disappearing(after: 3_600),
                        DebugMessage(.dan, "It’s 4527.", 14).disappearing(after: 3_600),
                        DebugMessage(.dan, "Close it behind you, please.", 13).disappearing(after: 3_600),
                    ]) { $0.changeGroup = { $0.disappearingMessageSecs = 3_600 } }
                ).shows { $0.hasLoadedChat },
                DebugScreen(
                    "disappearing one to one", "Both people keep messages for a week.",
                    .chat("", with: [.erin], DebugChats.all[1].messages.map { $0.disappearing(after: 604_800) }) {
                        $0.changeGroup = { $0.disappearingMessageSecs = 604_800 }
                    }
                ).shows { $0.hasLoadedChat },
                DebugScreen(
                    "official account", "The conversation is with a verified support account.",
                    .chat("", with: [.erin], [DebugMessage(.erin, "How can I help?", 7)]).preparing { app in
                        app.sidebarOfficials = OfficialAccounts(
                            whiteNoisePubkey: nil, marmotPubkey: nil, supportPubkey: DebugChats.Person.erin.id)
                    }
                ).shows { app in
                    guard let chat = app.workspace.selectedChat else { return false }
                    return app.hasLoadedChat && app.sidebarOfficials.isOfficialDirectChat(chat)
                },
                DebugScreen(
                    "long official name beside chat info", "The badge and the timer stay whole when the name is cut.",
                    .chat("", with: [.erin], [DebugMessage(.erin, "How can I help?", 7)]) {
                        $0.changeGroup = { $0.disappearingMessageSecs = 604_800 }
                    }.preparing { app in
                        app.sidebarOfficials = OfficialAccounts(
                            whiteNoisePubkey: nil, marmotPubkey: nil, supportPubkey: DebugChats.Person.erin.id)
                    }.then { app in
                        app.workspace.setContactNickname(
                            "Erin from the White Noise support desk, weekdays and Saturday mornings",
                            forContactAccountIdHex: DebugChats.Person.erin.id)
                        await app.openChatInfo()
                    }
                ).shows {
                    $0.workspace.groupDetailsSnapshot != nil && $0.showsText("Erin from the White Noise support desk")
                        && $0.shows("officialAccount.badge")
                },
                DebugScreen(
                    "chat info", "The group details are open beside the messages.",
                    .chat(club).then { await $0.openChatInfo() }
                ).shows { $0.workspace.groupDetailsSnapshot != nil },
                DebugScreen(
                    "shared media", "Nobody has sent a photo or video to the group yet.",
                    .chat(club).then { app in
                        await app.openChatInfo()
                        await app.press("View Shared Media")
                    }
                ).shows { $0.shows("No photos or videos") },
                DebugScreen(
                    "member profile", "A member’s profile is open inside Chat Info.",
                    .chat(club).then { app in
                        await app.openChatInfo()
                        if let message = await app.lastMessage() {
                            await app.workspace.showContactDetails(for: message)
                        }
                    }
                ).shows { $0.workspace.isGroupDetailsPresented && $0.workspace.contactDetailsTarget != nil },
                DebugScreen(
                    "floating date", "The date stays above the messages while you scroll.",
                    bigGroup.then { app in
                        guard await app.lastMessage() != nil,
                            let scroll = app.lastChatCell?.enclosingScrollView
                        else { return }
                        await app.scrollChat(to: 0.45)
                        // Hold the same live gesture until the reader scrolls again or closes this chat.
                        NotificationCenter.default.post(
                            name: NSScrollView.willStartLiveScrollNotification, object: scroll)
                    }
                ).shows { $0.shows("Today") || $0.shows("Yesterday") },
                DebugScreen(
                    "older messages", "The reader has scrolled away from the newest message.",
                    bigGroup.then { app in
                        guard await app.lastMessage() != nil else { return }
                        await app.scrollChat(to: 0.32)
                    }
                ).shows { app in
                    guard let model = app.chatModel, let last = model.snapshot?.messages.last else { return false }
                    return model.visibleMessageIds.count > 0
                        && !model.visibleMessageIds.contains(last.timeline.messageIdHex)
                },
                DebugScreen(
                    "message details", "Developer settings show extra details under each message.",
                    .chat([
                        .notice("member_added", 45, by: .carol, about: .dan),
                        DebugMessage(.dan, "Hello everyone!", 42), DebugMessage(.carol, "Welcome", 38).ofKind(3456),
                    ])
                    .preparing { app in
                        app.workspace.developerMode = true
                        app.workspace.streamingDebugMode = true
                    }
                ).shows { $0.hasLoadedChat && $0.workspace.streamingDebugEnabled },
                DebugScreen(
                    "switching chats", "The new chat’s name appears before its messages.",
                    .chat(club).then { app in
                        guard await app.lastMessage() != nil else { return }
                        app.session.accountScope?.releaseSelectedConversation()
                    }
                ).shows { app in
                    app.workspace.selectedChat?.id == DebugFixtures.groupIdHex
                        && app.session.accountScope?.selectedConversationModel == nil
                },
                DebugScreen("no messages", "Nobody has written to the group yet.", .chat([]))
                    .shows { $0.hasLoadedChat },
                DebugScreen(
                    "invitation", "The group invitation is still unanswered.",
                    .chat([]) {
                        $0.isInvitation = true
                        $0.isMine = false
                        $0.admins = [.carol]
                    }
                ).shows { $0.chatModel?.snapshot?.pendingConfirmation == true },
                DebugScreen(
                    "loading messages", "The first messages haven’t arrived yet.",
                    .chat(club).preparing { app in
                        let gate = app.holdAction()
                        app.runtime.openConversationWindowHandler = { _, _, _, _ in
                            await gate.passIfArmed()
                            throw CancellationError()
                        }
                    }
                ).shows { $0.heldChatActions.first?.didReach == true && $0.chatModel?.snapshot == nil },
                DebugScreen(
                    "loading older messages", "The reader has reached the top of the loaded messages.",
                    .chat(Array(club.suffix(4))) { chat in
                        chat.changeWindow = { $0.hasMoreBefore = true }
                    }.preparing { app in
                        let gate = app.holdAction()
                        let initial = app.runtime.conversationWindowInitialSnapshots[DebugFixtures.groupIdHex]
                        app.runtime.openConversationWindowHandler = { _, _, _, _ in
                            let window = FakeConversationWindowSubscription(initial: initial)
                            window.stalePagesRemaining = 1
                            window.beforeStalePage = { await gate.passIfArmed() }
                            return window
                        }
                    }.then { app in
                        let model = await app.openConversation()
                        await model?.page(.older)
                    }
                ).shows { $0.chatModel?.isPaging == true && $0.heldChatActions.first?.didReach == true },
                DebugScreen(
                    "couldn’t load", "The conversation couldn’t be opened.",
                    .chat(club).preparing {
                        $0.runtime.openConversationWindowHandler = { _, _, _, _ in
                            throw MarmotKitError.StorageBusy(details: "")
                        }
                    }
                ).shows { $0.chatModel?.openingFailure != nil },
            ])

        static let finding = DebugSection(
            "Find in Chat",
            [
                DebugScreen("two matches", "Find jumps to the latest mention of Thursday.", find("Thursday"))
                    .shows { $0.chatModel?.search.matches.count == 2 && $0.chatModel?.search.currentIndex != nil },
                DebugScreen(
                    "beside chat info", "The search stays above the messages with Chat Info open.",
                    find("place", withInfo: true)
                ).shows { $0.workspace.groupDetailsSnapshot != nil && $0.chatModel?.search.currentIndex != nil },
                DebugScreen(
                    "while offline", "The connection notice sits above the search.",
                    find("Thursday", offline: true)
                ).shows { $0.workspace.isOffline && $0.chatModel?.search.currentIndex != nil },
                DebugScreen(
                    "matches after deletion", "The current match disappeared while Find was open.",
                    .chat(club).then { app in
                        guard let model = await app.openConversation() else { return }
                        model.search.activate(withQuery: "Thursday")
                        await app.wait { model.search.currentIndex == 1 }
                        app.removeLastMessage()
                        model.search.historyDidChange()
                    }
                ).shows { $0.chatModel?.search.matches.count == 1 && $0.chatModel?.search.currentIndex == nil },
                DebugScreen("before typing", "Find is open with an empty search field.", find(""))
                    .shows { $0.chatModel?.search.isActive == true },
                DebugScreen("no matches", "Nobody has mentioned Sunday.", find("Sunday"))
                    .shows { app in
                        guard let search = app.chatModel?.search else { return false }
                        return search.hasQuery && !search.isSearching && !search.didFail && search.matches.isEmpty
                    },
                DebugScreen(
                    "searching", "Find is still reading older messages.",
                    find("Thursday").preparing { app in
                        let gate = app.holdRead()
                        let page = app.runtime.timelinePagesByGroupId[DebugFixtures.groupIdHex]
                        app.runtime.timelineMessagesHandler = { _ in
                            gate.passIfArmed()
                            return page ?? emptyTimelinePage()
                        }
                    }
                ).shows { $0.chatModel?.search.isSearching == true && $0.heldChatReads.first?.didReach == true },
                DebugScreen(
                    "search failed", "Find couldn’t read the chat history.",
                    find("Thursday").preparing {
                        $0.runtime.timelineMessagesHandler = { _ in throw MarmotKitError.StorageBusy(details: "") }
                    }
                ).shows { $0.chatModel?.search.didFail == true },
            ])

        private static func find(_ text: String, withInfo: Bool = false, offline: Bool = false) -> DebugScenario {
            var scenario = DebugScenario.chat(club).then { app in
                if withInfo { await app.openChatInfo() }
                let model = await app.openConversation()
                model?.search.activate(withQuery: text)
            }
            scenario.isOffline = offline
            return scenario
        }
    }
#endif
