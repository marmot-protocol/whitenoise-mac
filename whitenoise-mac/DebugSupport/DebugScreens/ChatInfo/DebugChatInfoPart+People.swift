// coverage:ignore-file
//
//  DebugChatInfoPart+People.swift
//
//  Chat Info for people and groups in Debug Screens.
//
#if DEBUG
    import SwiftUI
    import MarmotKit
    extension DebugChatInfoPart {
        static func profile(
            _ person: Person = .carol, then change: @escaping @MainActor (WorkspaceState) -> Void = { _ in }
        ) -> @MainActor (DebugApp) async -> Void {
            { app in
                let w = app.workspace
                if let member = w.groupDetailsSnapshot?.members.first(where: { $0.id == person.id }) {
                    await w.showContactDetails(for: member)
                } else {
                    await w.showContactDetails(
                        accountIdHex: person.id, displayName: person.name, pictureURL: person.pictureURL)
                }
                change(w)
            }
        }
        static func opened(_ app: DebugApp) -> Bool { app.workspace.contactDetailsTarget != nil }
        static func key(_ source: PeerPqKeyAlertSourceFfi, missing: Bool = false) -> @MainActor (DebugApp) -> Void {
            { app in
                app.runtime.peerPqKeyAlertsList = [
                    PeerPqKeyAlertFfi(
                        accountIdHex: Person.carol.id,
                        observedPqKeyHashHex: missing ? nil : String(repeating: "a3", count: 32),
                        pinnedPqKeyHashHex: String(repeating: "b1", count: 32),
                        groupIdHex: source == .keyPackage ? nil : id, leafIndex: source == .keyPackage ? nil : 1,
                        source: source, firstSeenAt: DebugFixtures.minutesAgo(9))
                ]
            }
        }
        static func nickname(_ person: Person = .carol, old: Bool = false, type: Bool = false)
            -> @MainActor (DebugApp) async -> Void
        {
            { app in
                if old { app.workspace.setContactNickname("Caz", forContactAccountIdHex: person.id) }
                await app.wait { app.showsText("Nickname") }
                try? await Task.sleep(for: .milliseconds(600))
                await app.pressDetailsButton(containing: "Nickname")
                if type {
                    await app.wait { app.window?.attachedSheet != nil && app.shows("Save") }
                    if !(app.window?.attachedSheet?.firstResponder is NSTextView) {
                        app.window?.attachedSheet?.selectNextKeyView(nil)
                    }
                    await app.wait { app.window?.attachedSheet?.firstResponder is NSTextView }
                    guard let editor = app.window?.attachedSheet?.firstResponder as? NSTextView else { return }
                    editor.selectAll(nil)
                    app.type("Caroline")
                }
            }
        }
        static let profiles = DebugSection(
            "Member Profiles",
            [
                info(
                    "fellow member", "You opened Carol’s profile from the group.", club.with { $0.isMine = false },
                    act: profile(), see: ["Carol"], hide: ["Make Admin"], check: { opened($0) }),
                info(
                    "from a message", "The profile opens straight from a message.",
                    act: { app in
                        app.workspace.isGroupDetailsPresented = false
                        await profile()(app)
                    }, see: ["Carol", "Hide Chat Info"], check: { opened($0) }),
                info(
                    "private nickname", "You have a private name for Carol.",
                    act: profile { $0.setContactNickname("Caz", forContactAccountIdHex: Person.carol.id) },
                    see: ["Caz", "Name from profile"], check: { opened($0) }),
                info(
                    "blocked member", "You can still manage this member’s role.", prepare: { block($0) },
                    act: profile(), see: ["Unblock User…", "Make Admin"], check: { opened($0) }),
                info(
                    "manage member", "You can promote Carol or remove her from the group.", act: profile(),
                    see: ["Make Admin", "Remove from Group…"], check: { opened($0) }),
                info(
                    "another admin", "Dan can step down or be removed by another admin.", act: profile(.dan),
                    see: ["Remove Admin"], check: { opened($0) }),
                info(
                    "official account", "A badge appears beside the name.", prepare: { official($0) }, act: profile(),
                    see: ["Official verified account"], check: { opened($0) }),
                info(
                    "your profile", "You opened your own entry in the list.",
                    act: profile(Person(id: DebugFixtures.accountIdHex, name: DebugFixtures.profileName)),
                    see: ["Alice"], hide: ["Block User…"], check: { opened($0) }),
                info(
                    "another local profile", "Bob is signed in on this Mac too.", group([bob, .dan]), local: true,
                    act: profile(bob), see: ["Bob"], hide: ["Block User…"], check: { opened($0) }),
                info(
                    "invited by another profile", "Bob invited your current profile to join.",
                    group([bob, .dan]).with {
                        $0.isInvitation = true
                        $0.isMine = false
                        $0.admins = [bob]
                    }, local: true, act: profile(bob), see: ["Bob", "Load Photos"], check: { opened($0) }),
                info(
                    "name only", "Dan has no photo or introduction.", act: profile(.dan), see: ["Dan"], hide: ["About"],
                    check: { opened($0) }),
                info(
                    "public key only", "This member hasn’t published a name.", group([.nameless, .dan]),
                    act: profile(.nameless), see: ["0dd00dd0...d00dd0"], check: { opened($0) }),
                info(
                    "long name and nickname", "A bilingual introduction follows two long names.", group([poet, .dan]),
                    act: profile(poet) {
                        $0.setContactNickname(
                            "Layla from the Thursday evening reading circle", forContactAccountIdHex: poet.id)
                    }, see: ["Layla from the Thursday evening", "ليلى حداد"], check: { opened($0) }),
                info(
                    "unnamed group", "The group has no name to put above the admin actions.",
                    group([.carol, .dan], name: ""), act: profile(), see: ["Unnamed group", "Make Admin"],
                    check: { opened($0) }),
                info(
                    "changing role", "You just made Carol an admin.",
                    act: { app in
                        await profile()(app)
                        app.hold(app.runtime.groupMutationGate)
                        await app.press("Make Admin")
                        await app.scrollChatInfo(by: 280)
                    },
                    check: {
                        opened($0) && $0.runtime.groupMutationGate.didReach && $0.shows("Make Admin")
                            && !$0.canPress("Make Admin")
                    }),
                info(
                    "removing from the group", "You confirmed and Carol is being removed.",
                    act: { app in
                        await profile()(app)
                        app.hold(app.runtime.groupMutationGate)
                        await app.press("Remove from Group…")
                        await app.wait { app.window?.attachedSheet != nil }
                        await app.press("Remove from Group")
                        await app.wait { app.window?.attachedSheet == nil }
                        await app.scrollChatInfo(by: 280)
                    },
                    check: {
                        opened($0) && $0.runtime.groupMutationGate.didReach && !$0.canPress("Remove from Group…")
                    }),
                info(
                    "refreshing", "The latest profile is still loading.",
                    act: profile { $0.isLoadingContactDetails = true }, check: { opened($0) }),
                info(
                    "opening chat", "A direct chat is being created.", act: profile { $0.isCreatingChat = true },
                    check: { opened($0) }),
                info(
                    "saving group changes", "Role changes wait until the group finishes saving.",
                    act: profile { $0.isSavingGroupProfile = true },
                    check: { opened($0) && $0.shows("Make Admin") && !$0.canPress("Make Admin") }),
                info(
                    "couldn’t open chat", "Starting a conversation failed.",
                    act: profile { $0.lastError = UserFacingError.message(for: MarmotKitError.TransportClosed) },
                    see: [UserFacingError.message(for: MarmotKitError.TransportClosed)], check: { opened($0) }),
            ])
        static let nicknames = DebugSection(
            "Contact Nicknames",
            [
                info(
                    "set nickname", "You haven’t typed a name yet.", direct(), act: nickname(), place: .sheet,
                    check: showing("Save")),
                info(
                    "ready to save", "You typed a new nickname.", direct(), act: nickname(type: true), place: .sheet,
                    check: { $0.canPress("Save") }),
                info(
                    "edit nickname", "Your current nickname is still in the field.", direct(), act: nickname(old: true),
                    place: .sheet, check: showing("Save")),
                info(
                    "changed nickname", "You edited an existing nickname.", direct(),
                    act: nickname(old: true, type: true), place: .sheet, check: { $0.canPress("Save") }),
                info(
                    "no published name", "Only the nickname identifies this person.", direct(.nameless),
                    act: nickname(.nameless, old: true), place: .sheet, check: showing("Save")),
            ])
        static let keys = DebugSection(
            "Profile Security Keys",
            [
                info(
                    "invitation", "The key changed in a group invitation.", prepare: key(.welcome, missing: false),
                    act: profile(), check: showing("Confirm New Key")),
                info(
                    "adding a member", "A different key appeared while inviting Carol.",
                    prepare: key(.keyPackage, missing: false), act: profile(), check: showing("Confirm New Key")),
                info(
                    "group update", "A group change brought a different key.", prepare: key(.commit, missing: false),
                    act: profile(), check: showing("Confirm New Key")),
                info(
                    "missing key", "Carol appeared without a quantum-safe key.", prepare: key(.commit, missing: true),
                    act: profile(), check: showing("Confirm Without Key")),
                info(
                    "confirming", "The new key is being confirmed.", prepare: key(.commit, missing: false),
                    act: { app in
                        await profile()(app)
                        holdAction(app)
                        if let model = app.session.accountScope?.peerPqKeyAlerts, let alert = model.alerts.first {
                            await model.confirm(alert)
                        }
                    }, check: { $0.runtime.chatInfoActionGate.didReach }),
                info(
                    "couldn’t confirm", "The new key couldn’t be saved.", prepare: key(.commit, missing: false),
                    act: { app in
                        await profile()(app)
                        app.runtime.peerPqKeyActionError = MarmotKitError.TransportClosed
                        if let model = app.session.accountScope?.peerPqKeyAlerts, let alert = model.alerts.first {
                            await model.confirm(alert)
                        }
                    }, check: { $0.session.accountScope?.peerPqKeyAlerts.lastError != nil }),
            ])
    }
#endif
