// coverage:ignore-file
//
//  DebugSheetsPart+Members.swift
//

#if DEBUG
    import SwiftUI
    import MarmotKit

    extension DebugSheetsPart {

        private enum Invite {
            case contacts, query, one, many, key, empty, busy, sending, missing, several, unknown, invalid, existing,
                blocked, failed, resolving
        }
        private static func invite(_ title: String, _ note: String, _ state: Invite) -> DebugScreen {
            let scenario = DebugScenario.chat(DebugChats.all[0].messages).preparing { app in
                identify(.carol, in: app)
                identify(.farid, in: app)
                let runtime = app.runtime
                switch state {
                case .sending: runtime.groupMutationGateEnabled = true
                case .missing, .several, .unknown:
                    for person in [Person.farid, .priya] {
                        let id = state == .unknown ? Person.nameless.id : person.id
                        runtime.missingKeyPackageAccountIdHexByMemberRef[person.id] = id
                        runtime.missingKeyPackageAccountIdHexByMemberRef[MarkdownInlineFfi.npub(person.id)] = id
                    }
                case .failed: runtime.groupChangeAdvisoryRefusals[DebugChat.id(0)] = .TransportClosed
                case .invalid: runtime.invalidMemberRefs = [String(repeating: "f", count: 64)]
                default: break
                }
                if state == .blocked {
                    runtime.blockedUsers = [
                        BlockedUserFfi(
                            publicKey: Person.farid.id, isPrivate: true,
                            createdAtMs: Int64(DebugFixtures.minutesAgo(20)) * 1_000)
                    ]
                }
            }.then { app in
                await app.openChatInfo(scrollingToEnd: true)
                let w = app.workspace
                await app.pressDetailsButton(containing: "Add Members")
                await app.wait {
                    app.shows("addMembers.list") && !w.isLoadingComposeContacts && !w.composeContacts.isEmpty
                }
                await w.refreshComposeContacts()
                let people: [Person] = [.farid, .priya, .carol, .dan, .erin]
                w.composeContacts = state == .empty ? [] : people.map(contact)
                switch state {
                case .contacts, .empty: return
                case .resolving: await inviteBeforeLookup(app)
                case .query: await search(app, query: "a", results: [.longName])
                case .key, .existing, .blocked, .invalid:
                    w.newChatQuery =
                        state == .invalid
                        ? String(repeating: "f", count: 64) : state == .existing ? Person.carol.id : Person.farid.id
                    if state != .key {
                        try? await Task.sleep(for: .milliseconds(450))
                        await app.wait { app.canPress("Invite") && !w.isResolvingNewChat }
                        await app.press("Invite")
                    }
                default:
                    await app.wait { app.showsText("Farid") }
                    await app.press("compose.member.\(Person.farid.id)")
                    await app.wait { app.canPress("Invite") }
                    if state == .busy { w.isSavingGroupProfile = true }
                    if state == .many || state == .several { await app.press("compose.member.\(Person.priya.id)") }
                    if [.missing, .several, .unknown, .failed, .sending].contains(state) {
                        await app.press(state == .several ? String(format: L10n.string("Invite %lld"), 2) : "Invite")
                    }
                }
            }
            return DebugScreen(title, note, scenario).shows(in: .sheet) { app in
                guard app.window?.attachedSheet != nil else { return false }
                let w = app.workspace
                switch state {
                case .contacts: return app.showsText("Member") && app.shows("compose.member.\(Person.farid.id)")
                case .query: return app.shows("People")
                case .empty: return w.composeContacts.isEmpty && app.shows("addMembers.list")
                case .one: return app.canPress("Invite")
                case .many: return app.shows(String(format: L10n.string("Invite %lld"), 2))
                case .key: return w.resolvedNewChatRecipient != nil && app.canPress("Invite")
                case .busy: return w.isSavingGroupProfile && !app.canPress("Invite")
                case .sending: return app.runtime.didReachGroupMutationGate
                case .resolving:
                    return app.runtime.memberLookupGates[Person.farid.id]?.last?.didReach == true
                        && !w.newChatQuery.isEmpty
                        && !app.canPress("Invite") && app.canPress("Cancel")
                case .missing, .several, .unknown: return app.shows("addMembers.notOnWhiteNoise")
                case .invalid: return app.showsText("Enter a valid NIP-05, npub, profile link, or hex public key.")
                case .existing: return app.showsText("That person is already in this group.")
                case .blocked: return app.showsText("You blocked this user")
                case .failed: return app.showsText(UserFacingError.message(for: MarmotKitError.TransportClosed))
                }
            }
        }
        /// Presses Invite in the moment after pasting, before the field looks the key up by itself. Both
        /// look-ups are held: once either ended, the invitation would go out.
        private static func inviteBeforeLookup(_ app: DebugApp) async {
            let w = app.workspace
            for _ in 0..<10 where !Task.isCancelled {
                let gates = [app.holdAction(), app.holdAction()]
                app.runtime.memberLookupGates[Person.farid.id] = gates
                w.newChatQuery = Person.farid.id
                await app.wait { app.canPress("Invite") || gates[0].didReach }
                if !gates[0].didReach, await app.press("Invite") {
                    for _ in 0..<100 where !gates[1].didReach && !Task.isCancelled {
                        try? await Task.sleep(for: .milliseconds(50))
                    }
                    if gates[1].didReach { return }
                }
                // The field was first, and Invite can't be pressed until it is done.
                for gate in gates { gate.release() }
                w.clearComposeSearch()
                try? await Task.sleep(for: .milliseconds(300))
            }
        }

        private static var addToGroupCaption: String {
            String(format: L10n.string("Adds %@ to the group you pick."), Person.hana.name)
        }

        private enum Groups { case list, empty, loading, partial, failed, busy, inviting, error }
        private static func groups(_ title: String, _ note: String, _ state: Groups) -> DebugScreen {
            let scenario = DebugScenario.chat("", with: [.hana], [DebugMessage(.hana, "Could I join the walk?", 4)])
                .preparing { app in
                    for chat in DebugChats.all.dropFirst() where !chat.isDirect {
                        if state == .empty || [DebugChat.id(7), DebugChat.id(10)].contains(chat.id) {
                            app.add(
                                chat.with {
                                    $0.isMine = false
                                    $0.admins = Array(chat.people.prefix(1))
                                })
                        }
                    }
                }.then { app in
                    await app.openChatInfo(scrollingToEnd: true)
                    let runtime = app.runtime
                    let groups = Set(runtime.groupDetailsById.keys).subtracting([DebugChat.id(0)])
                    switch state {
                    case .loading:
                        app.hold(runtime.chatInfoActionGate)
                        runtime.heldRosterGroupId = DebugChat.id(2)
                    case .partial: runtime.groupDetailsFailureGroupIds = [DebugChat.id(2)]
                    case .failed: runtime.groupDetailsFailureGroupIds = groups
                    case .inviting: runtime.groupMutationGateEnabled = true
                    case .error:
                        for id in groups { runtime.groupChangeAdvisoryRefusals[id] = .TransportClosed }
                    default: break
                    }
                    await app.press("Add to Group…")
                    await app.wait { app.window?.attachedSheet != nil }
                    if state == .busy { app.workspace.isSavingGroupProfile = true }
                    if state == .inviting || state == .error {
                        await app.wait { app.showsText(addToGroupCaption) }
                        await app.pressDetailsButton(containing: "Climbing")
                    }
                }
            return DebugScreen(title, note, scenario).shows(in: .sheet) { app in
                guard app.window?.attachedSheet != nil else { return false }
                switch state {
                case .loading: return app.runtime.chatInfoActionGate.didReach && app.showsText("Checking your groups…")
                case .empty: return app.showsText("No groups to add them to")
                case .partial: return app.showsText("Some groups could not be checked.")
                case .busy: return app.workspace.isSavingGroupProfile && app.showsText(addToGroupCaption)
                case .failed: return app.showsText("Couldn’t check your groups")
                case .list: return app.showsText(addToGroupCaption)
                case .inviting: return app.runtime.didReachGroupMutationGate
                case .error: return app.showsText(UserFacingError.message(for: MarmotKitError.TransportClosed))
                }
            }
        }

        static let members = DebugSection(
            "Add Members",
            [
                invite("contacts and members", "People already in Book Club appear below the others.", .contacts),
                invite("search by name", "The search finds contacts and another person.", .query),
                invite("one person", "Farid is ready to invite.", .one),
                invite("two people", "Farid and Priya are ready to invite.", .many),
                invite("pasted key", "A key can be invited without picking its row.", .key),
                invite("no contacts", "There are no contacts to suggest.", .empty),
                invite("another change", "Another change to Book Club is still saving.", .busy),
                invite(
                    "looking up a pasted key", "Invite was pressed right after pasting. Cancel still works.", .resolving
                ),
                invite("sending invitations", "The group is adding Farid.", .sending),
                invite("one unavailable", "Farid hasn’t joined White Noise.", .missing),
                invite("both unavailable", "Neither person can join yet.", .several),
                invite("unknown person", "The group couldn’t say who was unavailable.", .unknown),
                invite("invalid key", "The pasted key can’t be used.", .invalid),
                invite("already a member", "The pasted key belongs to Carol.", .existing),
                invite("blocked person", "The pasted key belongs to someone blocked.", .blocked),
                invite("invite failed", "The invitation couldn’t be sent.", .failed),
            ])

        static let groups = DebugSection(
            "Add to Group",
            [
                groups("available groups", "These groups can add a new member.", .list),
                groups("no groups", "There are no groups this person can join.", .empty),
                groups("checking groups", "The group lists are still being checked.", .loading),
                groups("adding someone", "A group has been chosen.", .inviting),
                groups("another change", "A group change is still saving.", .busy),
                groups("couldn’t check groups", "None of the groups could be checked.", .failed),
                groups("some groups missing", "Only some groups could be checked.", .partial),
                groups("couldn’t add", "The group couldn’t add this person.", .error),
            ])

    }
#endif
