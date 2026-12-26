// coverage:ignore-file
//
//  DebugSheetsPart+Compose.swift
//

#if DEBUG
    import SwiftUI
    import MarmotKit

    extension DebugSheetsPart {

        typealias Person = DebugChats.Person
        nonisolated static func contact(_ person: Person) -> ComposeContact {
            ComposeContact(
                accountIdHex: person.id, npub: "", displayName: person.name, pictureURL: person.pictureURL,
                lastActivity: nil)
        }
        static func identify(_ person: Person, in app: DebugApp) {
            app.runtime.normalizedMembersByRef[person.id] = .init(
                memberRef: person.id, accountIdHex: person.id, npub: "")
            app.runtime.profilesByAccountId[person.id] = person.profile
        }

        static func search(_ app: DebugApp, query: String, results: [Person] = []) async {
            let w = app.workspace
            w.newChatQuery = query
            await app.wait { w.isSearchingPeople || w.discoveryResultsQuery == query }
            w.discoveryTask?.cancel()
            w.discoveryTask = nil
            w.isSearchingPeople = false
            w.discoveryResultsQuery = query
            w.discoveredPeople = results.enumerated().map { i, p in
                DiscoveredPerson(
                    accountIdHex: p.id, npub: "", radius: [1, 2, 255][i % 3], providerRank: nil, matchQualityRank: 0,
                    matchedFieldRank: 0, displayName: p.name, pictureURL: p.pictureURL)
            }
        }

        private enum Compose {
            case contacts, hover, keyboard, many, empty, loading, creating, invite, update, chooser, scroll, overChat
            case results, none, searching, partial, failed, resolving, found, invalid
            case members, picked, chips, blank, absent, outlined
            case setup, named, source, photo, pickError, making, refused, some, all, unnamed
        }
        /// The pane clears the last error as it opens, which can still be to come.
        private static func needsUpdate(_ workspace: WorkspaceState) async {
            for _ in 0..<10 where !Task.isCancelled {
                if workspace.lastError == nil {
                    workspace.lastError = ChatCreationFailure.needsAppUpdateMessage(recipientName: "Dan")
                }
                try? await Task.sleep(for: .milliseconds(150))
            }
        }

        private static func compose(_ title: String, _ note: String, _ state: Compose) -> DebugScreen {
            let members: [Compose] = [.members, .picked, .chips, .blank, .absent, .outlined]
            let setup: [Compose] = [
                .setup, .named, .source, .photo, .pickError, .making, .refused, .some, .all, .unnamed,
            ]
            let choosing = [Compose.chooser, .scroll, .overChat].contains(state)
            var scenario = DebugScenario(
                prepare: { app in
                    identify(.farid, in: app)
                    let own = app.owner.accountIdHex
                    app.runtime.normalizedMembersByRef[own] = .init(memberRef: own, accountIdHex: own, npub: "")
                    if choosing {
                        let lines = [
                            "See you at six.", "Is the hall free?", "Here’s the list.", "Thanks for the lift!",
                            "It’s on Friday.", "Shall we walk?", "All packed.", "That was fun!", "Same time next week?",
                            "I’ll bring tea.",
                        ]
                        for (i, line) in lines.prefix(state == .scroll ? 10 : 2).enumerated() {
                            app.add(
                                DebugChat(30 + i, "", [.carol], [DebugMessage(.carol, line, Double(i + 1) * 1440)]).with
                                { $0.isArchived = i % 2 == 1 })
                        }
                    }
                    if state == .making || state == .creating { app.runtime.createGroupGateEnabled = true }
                },
                act: { app in
                    let w = app.workspace
                    if state == .loading { app.runtime.groupDetailsGateEnabled = true }
                    w.showNewChat()
                    if members.contains(state) || setup.contains(state) { w.composeShowChooseMembers() }
                    if setup.contains(state) {
                        w.newChatRecipients = [Person.carol, .dan, .priya].map { contact($0).recipient }
                        w.composeShowNameGroup()
                        await app.wait { app.shows("compose.create") }
                        // Chosen once: removing it, or going back to the members, is up to whoever tries it.
                        app.initialDraftPicture = nil
                        if state != .setup { w.newChatName = "Sunday walks" }
                        switch state {
                        case .source:
                            try? await Task.sleep(for: .milliseconds(500))
                            await app.press("compose.groupImage")
                        case .making: await w.createGroupFromDraft()
                        case .refused: await needsUpdate(w)
                        case .some: w.unreachableDraftMemberIdHexes = [Person.dan.id, Person.priya.id]
                        case .all: w.unreachableDraftMemberIdHexes = Set(w.newChatRecipients.map(\.accountIdHex))
                        case .unnamed: w.hasUnnamedGroupDraftRefusal = true
                        default: break
                        }
                        return
                    }
                    // Let the pane start its own contact refresh before applying the fixture.
                    let generation = w.composeContactsGeneration
                    await app.wait { w.composeContactsGeneration != generation }
                    if state == .loading { return }
                    await w.refreshComposeContacts()
                    let people: [Person] = [.carol, .dan, .erin, .hana, .layla]
                    w.composeContacts = people.map(contact)
                    switch state {
                    case .empty, .blank: w.composeContacts = []
                    case .keyboard: app.initialComposeHighlight = "compose.newGroup"
                    case .outlined:
                        w.toggleComposeMember(contact(.carol).recipient)
                        app.initialComposeHighlight = Person.carol.id
                    case .many, .chips:
                        w.composeContacts = Person.crowd(40).map(contact)
                        if state == .chips {
                            w.newChatRecipients =
                                [contact(.longName).recipient]
                                + w.composeContacts.prefix(18).filter { $0.id != Person.longName.id }.map(\.recipient)
                        }
                    case .picked: w.newChatRecipients = [Person.carol, .dan].map { contact($0).recipient }
                    case .chooser, .scroll, .overChat: await app.press("compose.contact.\(Person.carol.id)")
                    case .invite:
                        w.startChatInvitePrompt = .init(accountIdHex: Person.dan.id, recipientName: "Dan", query: "")
                    case .update: await needsUpdate(w)
                    case .creating: await w.startDirectChat(with: contact(.dan).recipient, reusingExisting: false)
                    case .results, .partial, .searching, .failed:
                        await search(
                            app, query: "a",
                            results: state == .searching || state == .failed ? [] : [.farid, .priya, .longName])
                        w.discoveryIsPartial = state == .partial
                        w.discoveryDidFail = state == .failed
                        w.isSearchingPeople = state == .searching
                    case .none, .absent: await search(app, query: "Isobel")
                    case .found, .resolving, .invalid:
                        if state == .resolving { app.runtime.memberLookupGates[Person.farid.id] = [app.holdAction()] }
                        w.newChatQuery = state == .invalid ? app.owner.accountIdHex : Person.farid.id
                    default: break
                    }
                })
            if state == .overChat {
                scenario.surround = {
                    AnyView($1.environment(\.initialControlHover, "compose.chooser.chat.\(DebugChat.id(30))"))
                }
            }
            if state == .hover {
                scenario.surround = { AnyView($1.environment(\.initialControlHover, "compose.newGroup")) }
            }
            if state == .photo || state == .pickError {
                scenario.arrange = { app in
                    var draft = GroupDraftPicture()
                    if state == .photo,
                        let image = try? await GroupDraftImage.prepared(
                            fromCroppedImageData: DebugPictures.jpeg(.forest, width: 600, height: 600))
                    {
                        draft.choose(image)
                    }
                    if state == .pickError { draft.reportPickError("The image couldn’t be read.") }
                    app.initialDraftPicture = draft
                }
                scenario.surround = { app, content in
                    AnyView(content.environment(\.initialGroupPicture, app.initialDraftPicture))
                }
            }
            return DebugScreen(title, note, scenario).shows(in: choosing ? .sheet : .window) { app in
                let w = app.workspace
                guard w.isNewChatComposerVisible else { return false }
                switch state {
                case .chooser, .scroll, .overChat: return app.shows("Start New Conversation")
                case .loading: return w.isLoadingComposeContacts
                case .empty, .blank:
                    return w.composeContacts.isEmpty && app.shows(state == .blank ? "compose.next" : "compose.newGroup")
                case .creating, .making: return w.isCreatingChat && app.runtime.didReachCreateGroupGate
                case .invite: return app.shows("compose.startChatInvite")
                case .update, .refused: return w.lastError != nil
                case .many: return w.composeContacts.count == 40
                case .chips: return w.newChatRecipients.count == 18
                case .picked, .outlined: return !w.newChatRecipients.isEmpty
                case .members: return app.shows("compose.next") && w.composeContacts.count == 5
                case .none, .absent: return app.showsText("No matches")
                case .searching: return w.isSearchingPeople && w.discoveryResultsQuery == "a"
                case .partial: return w.discoveryIsPartial
                case .failed: return w.discoveryDidFail
                case .results: return w.discoveredPeopleForCurrentQuery.count == 3
                case .found: return w.resolvedNewChatRecipient?.accountIdHex == Person.farid.id
                case .invalid: return app.showsText("You can’t start a chat with yourself.")
                case .resolving:
                    return w.isResolvingNewChat
                        && app.runtime.memberLookupGates[Person.farid.id]?.first?.didReach == true
                case .some, .all, .unnamed: return app.shows("compose.invite")
                case .setup, .named: return app.shows("compose.create") && w.newChatName.isEmpty == (state == .setup)
                case .source: return app.shows("Find image on web")
                case .photo: return app.showsText("Remove")
                case .pickError: return app.showsText("couldn’t be read")
                default: return w.composeContacts.count == 5 && app.shows("compose.newGroup")
                }
            }
        }

        static let newChat = DebugSection(
            "New Chat",
            [
                compose("contacts", "People from earlier chats appear below New Group.", .contacts),
                compose("many contacts", "The list continues below the search field.", .many),
                compose("over new group", "The pointer rests on New Group.", .hover),
                compose("down arrow", "The first row is highlighted from the search field.", .keyboard),
                compose("existing chats", "Carol already has an active chat and an archived one.", .chooser),
                compose("many existing chats", "The list of conversations with Carol scrolls.", .scroll),
                compose("over an existing chat", "The pointer rests on the first chat with Carol.", .overChat),
                compose("no contacts", "There is nobody to suggest yet.", .empty),
                compose("finding contacts", "People from groups are still being found.", .loading),
                compose("starting a chat", "The chat with Dan is opening.", .creating),
                compose("invite a friend", "Dan hasn’t joined White Noise yet.", .invite),
                compose("needs an update", "Dan needs a newer version to chat.", .update),
            ])

        static let findPeople = DebugSection(
            "New Chat Search",
            [
                compose("people and contacts", "A name matches contacts and people further away.", .results),
                compose("one person", "A pasted key belongs to Farid.", .found),
                compose("no matches", "Nobody matches the name.", .none),
                compose("searching", "The search continues beyond known contacts.", .searching),
                compose("looking up a key", "A pasted key is being checked.", .resolving),
                compose("some results missing", "Only part of the search finished.", .partial),
                compose("search failed", "The search stopped after matching local contacts.", .failed),
                compose("own key", "The pasted key belongs to the current profile.", .invalid),
            ])

        static let newGroup = DebugSection(
            "New Group",
            [
                compose("choose people", "Nobody has been picked yet.", .members),
                compose("two people", "Carol and Dan are coming along.", .picked),
                compose("many people", "The chosen names fill more than two lines.", .chips),
                compose("selected by keyboard", "The down arrow highlights someone already picked.", .outlined),
                compose("no contacts", "There are no contacts to suggest.", .blank),
                compose("no matches", "Nobody matches the name.", .absent),
            ])

        static let setup = DebugSection(
            "Set Up Group",
            [
                compose("waiting for a name", "Three people have been chosen.", .setup),
                compose("ready to create", "The group has a name.", .named),
                compose("choose a picture", "The picture can come from a file or a search.", .source),
                compose("with a photo", "A woodland picture has been chosen.", .photo),
                compose("creating", "The group is being created.", .making),
                compose("unreadable photo", "The chosen picture couldn’t be read.", .pickError),
                compose("needs an update", "Dan can’t join until he updates.", .refused),
                compose(
                    "two people unavailable",
                    "Only Carol can join, and the invitation notice pushes the controls out of view.", .some),
                compose(
                    "nobody available", "Nobody can join, and the invitation notice pushes the controls out of view.",
                    .all),
                compose("unknown person", "The notice names nobody and pushes the controls out of view.", .unnamed),
            ])

    }
#endif
