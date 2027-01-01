// coverage:ignore-file
//
//  DebugChatInfoPart.swift
//
//  Chat Info for people and groups in Debug Screens.
//
#if DEBUG
    import SwiftUI
    import MarmotKit
    enum DebugChatInfoPart {
        typealias Person = DebugChats.Person
        static let id = DebugChat.id(0)
        static let bob = Person(id: DebugFixtures.otherAccountIdHex, name: "Bob")
        static let poet = Person(
            id: Person.layla.id, name: "ليلى حداد — نادي القراءة والمشي على ضفاف النهر",
            about: "نلتقي مساء الخميس لمناقشة كتاب جديد كل شهر.\nBring a book, a friend and a picnic blanket.",
            picture: .desert)
        static let club = DebugChats.all[0].with {
            $0.about = "A book a month, with tea and cake."
            $0.admins = [.dan]
        }
        static func direct(_ person: Person = .carol) -> DebugChat {
            DebugChat(
                0, "", [person],
                [
                    DebugMessage(person, "Shall we meet at the library?", 15),
                    DebugMessage(.me, "I’ll be by the front steps.", 12),
                ])
        }
        static func group(_ people: [Person], name: String = "Book Club") -> DebugChat {
            DebugChat(0, name, people, [DebugMessage(.me, "See you on Thursday!", 9)])
        }
        static func block(_ app: DebugApp) {
            app.runtime.blockedUsers = [
                .init(
                    publicKey: Person.carol.id, isPrivate: true, createdAtMs: Int64(DebugFixtures.minutesAgo(10)) * 1000
                )
            ]
        }
        static func official(_ app: DebugApp) {
            app.sidebarOfficials = OfficialAccounts(
                whiteNoisePubkey: nil, marmotPubkey: nil, supportPubkey: Person.carol.id)
        }
        /// `see` and `hide` are parts of texts the window shows, and mustn’t show, in this state.
        /// Resolve formatted names only when checking the window. The catalog lives across language changes.
        /// Only this example opens the older native disclosure. Newer versions use Show More.
        private struct ExpandedDeviceList: DisclosureGroupStyle {
            func makeBody(configuration: Configuration) -> some View {
                AutomaticDisclosureGroupStyle().makeBody(configuration: configuration)
                    .onAppear { configuration.isExpanded = true }
            }
        }

        static func info(
            _ title: String, _ note: String, _ chat: DebugChat = club, bottom: Bool = false, local: Bool = false,
            expandDeviceList: Bool = false, prepare: @escaping @MainActor (DebugApp) -> Void = { _ in },
            act: @escaping @MainActor (DebugApp) async -> Void = { _ in }, place: DebugPlace = .window,
            see: @autoclosure @escaping @MainActor () -> [String] = [], hide: [String] = [],
            check: @escaping @MainActor (DebugApp) -> Bool = { $0.workspace.groupDetailsSnapshot?.groupIdHex == id }
        ) -> DebugScreen {
            var scenario = DebugScenario.chats(chat).preparing(prepare)
            if expandDeviceList {
                scenario.surround = { AnyView($1.disclosureGroupStyle(ExpandedDeviceList())) }
            }
            if chat.isArchived {
                scenario.arrange = { app in
                    app.workspace.chatListFilter = .archived
                    await app.wait { app.workspace.archivedChats.contains { $0.id == id } }
                    if let selected = app.workspace.archivedChats.first(where: { $0.id == id }) {
                        app.workspace.selectChat(selected)
                        await app.synchronizeConversationProjection()
                    }
                }
            }
            if local { scenario.profiles = [DebugFixtures.account, DebugFixtures.otherAccount] }
            return DebugScreen(
                title, note,
                scenario.then { app in
                    await app.openChatInfo(scrollingToEnd: bottom)
                    await act(app)
                }
            ).shows(in: place) { app in
                (app.workspace.isGroupDetailsPresented || app.workspace.contactDetailsTarget != nil) && check(app)
                    && see().allSatisfy(app.showsText) && !hide.contains(where: app.showsText)
            }
        }

        static func holdAction(_ app: DebugApp) { app.hold(app.runtime.chatInfoActionGate) }
        static func press(_ name: String) -> @MainActor (DebugApp) async -> Void {
            { app in
                await app.wait { app.showsText(name) }
                await app.pressDetailsButton(containing: name)
            }
        }
        static func showing(_ name: @autoclosure @escaping @MainActor () -> String) -> @MainActor (DebugApp) -> Bool {
            { $0.shows(name()) }
        }
        static let part = DebugPart(
            title: "Chat Info",
            sections: [
                directChats, groups, profiles, nicknames, keys, quick, members, blocking, roles, leave, delete,
                endingGroup, endStatus, devices, encryption, diagnostics, mediaStrip, common,
            ])
    }
#endif
