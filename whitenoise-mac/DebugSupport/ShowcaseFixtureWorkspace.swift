// coverage:ignore-file
//  The DEBUG-only `-uiFixture showcase` workspace: a small, realistic demo of White Noise for
//  walking through the redesign. Ignored by coverage: it is fixture data, not app behaviour.

#if DEBUG
    import AppKit
    import CryptoKit
    import Foundation
    import MarmotKit

    /// Three signed-in profiles (Mara Vale, active; Theo Alder; June Calder) and their chats, on an
    /// in-memory `FakeMarmotRuntime`, offline and the same on every launch. Like the heavy-chat
    /// fixture it runs the app's real bootstrap, account scope and conversation windows, and keeps
    /// its account data, file stores and media cache in a fresh temporary directory, so it never
    /// reads or writes a real install. Timestamps are placed relative to the launch time, so the
    /// sidebar always shows today, yesterday and earlier days.
    ///
    /// Everyone here is a fictional QA person; the texts are the ones typed into the development
    /// app while testing the redesign, plus a few replies in the same tone.
    enum ShowcaseFixtureWorkspace {
        static func makeWorkspace() -> WorkspaceState {
            let storageRoot = FileManager.default.temporaryDirectory
                .appendingPathComponent("whitenoise-showcase-fixture-\(UUID().uuidString)", isDirectory: true)
            // Onboarding captures start with nobody signed in, so the welcome screen shows. No
            // account scope comes online to run the state driver, so size the window and report
            // its number once the onboarding window is up.
            if CouncilLaunch.stateId?.hasPrefix("onb") == true {
                DispatchQueue.main.asyncAfter(deadline: .now() + 3) { CouncilStateDriver.applyWindow() }
            }
            let accounts =
                CouncilLaunch.stateId?.hasPrefix("onb") == true
                ? [] : [Person.mara, .theo, .june].map(\.account)
            let runtime = FakeMarmotRuntime(accounts: accounts, storageRootPath: storageRoot.path)
            for person in Person.everyone {
                runtime.installProfile(accountIdHex: person.id, profile: person.profile)
            }
            runtime.answersTextFiltersFromTitles = true
            // Answered, so launch doesn't put the diagnostics prompt over the chats.
            runtime.usageSettings.decision = .declined

            let script = ShowcaseScript(clock: ShowcaseClock(now: Date()))
            var chatsByViewer = script.chatsByViewer
            // Design-council states (`-councilState`, DebugSupport/CouncilStateLauncher.swift).
            if CouncilLaunch.is("long-names"), let index = chatsByViewer.firstIndex(where: { $0.0 == .mara }) {
                chatsByViewer[index].1.insert(script.councilLongNameChat, at: 1)
            }
            if CouncilLaunch.is("empty-account"), let index = chatsByViewer.firstIndex(where: { $0.0 == .mara }) {
                chatsByViewer[index].1 = []
            }
            if CouncilLaunch.stateId?.hasPrefix("set") == true {
                // Settings captures include the Devices page, which needs device linking on.
                runtime.deviceGroupsEnabled = true
            }
            if CouncilLaunch.is("notice-catching-up") {
                runtime.inboxCatchingUp = true
                runtime.catchingUpGroupIds = [ShowcaseScript.riverLoopId]
            }
            if CouncilLaunch.is("notice-history") {
                runtime.historyNoticeRecords = [
                    HistoryNoticeFfi(
                        noticeId: String(repeating: "c", count: 48),
                        cause: .deliveryLoss,
                        groupIdHex: nil,
                        parkedAtMs: UInt64(Date().timeIntervalSince1970 * 1000) - 3_600_000
                    )
                ]
            }
            if CouncilLaunch.is("notice-device") {
                runtime.deviceGroupsEnabled = true
                runtime.deviceLinking.snapshot.deviceGroupStalled = true
            }
            var groups: [AppGroupRecordFfi] = []
            var attention: [AccountAttentionEntryFfi] = []
            for (viewer, chats) in chatsByViewer {
                let built = chats.map { ShowcaseChatBuilder(chat: $0) }
                groups += built.map(\.groupRecord)
                // Keyed by the account ref the app opens the list with, which is the account's
                // label, not its hex id; under the hex id every profile fell back to the shared
                // groups, with no last messages and no times.
                let accountRef = AccountItem(summary: viewer.account).accountRef
                runtime.windowChatListRowsByAccountRef[accountRef] = built.map(\.chatListRow)
                attention.append(attentionEntry(for: viewer, rows: built.map(\.chatListRow)))
            }
            runtime.installGroups(groups)
            for (_, chats) in chatsByViewer {
                for chat in chats {
                    let builder = ShowcaseChatBuilder(chat: chat)
                    runtime.installGroupDetailsRecord(builder.groupDetails)
                    runtime.conversationWindowInitialSnapshots[chat.id] = builder.conversationSnapshot
                    if chat.lines.count > 50 {
                        runtime.pagedConversationWindowIds.insert(chat.id)
                    }
                    builder.installMedia(in: runtime)
                    runtime.installTimelinePage(builder.timelinePage, groupIdHex: chat.id)
                }
            }
            runtime.accountAttentionInitialSnapshot = AccountAttentionSnapshotFfi(
                subscriptionGeneration: "showcase-attention",
                sequence: 1,
                accounts: attention
            )

            // Its own media cache: the shared one is the development app's Application Support
            // directory and keychain item.
            let mediaCacheRoot = storageRoot.appendingPathComponent("media-cache", isDirectory: true)
            let mediaCacheKey = SymmetricKey(size: .bits256)
            let mediaDiskCache = MessageMediaDiskCache(
                directoryResolver: { mediaCacheRoot },
                keyProvider: { mediaCacheKey },
                keyDeleter: {}
            )
            let state = WorkspaceState(
                appActivityProvider: { true },
                conversationWindowVisibilityProvider: { true },
                mediaDiskCache: mediaDiskCache,
                clientFactory: { runtime }
            )
            // Named before bootstrap, so bootstrap keeps it rather than saving a pick as the account
            // the next normal launch reopens.
            let viewer = CouncilLaunch.is("filter-empty") ? Person.june : Person.mara
            state.activeAccountId = AccountItem(summary: viewer.account).id
            let opensRiverLoop = CouncilLaunch.is(
                "list-selected", "notice-catching-up", "notice-history", "notice-device", "long-names",
                "narrow-window")
            if CouncilLaunch.stateId == nil || opensRiverLoop {
                state.selection = .chat(ShowcaseScript.riverLoopId)
            }
            if CouncilLaunch.stateId?.hasPrefix("onb") == true {
                CouncilOnboardingScript.install(on: runtime, workspace: state, account: Person.newcomer.account)
            }
            return state
        }

        private static func attentionEntry(for viewer: Person, rows: [ChatListRowFfi]) -> AccountAttentionEntryFfi {
            let active = rows.filter { !$0.archived && $0.selfMembership == .member }
            let unread = active.filter { $0.unreadCount > 0 && !$0.muted }
            return AccountAttentionEntryFfi(
                accountIdHex: viewer.id,
                state: .ready(
                    total: AccountAttentionTotalFfi(
                        unreadCount: unread.reduce(0) { $0 + $1.unreadCount },
                        unreadMentionCount: active.reduce(0) { $0 + $1.unreadMentionCount },
                        unreadConversations: UInt64(unread.count),
                        attentionOnlyConversations: UInt64(active.filter(\.pendingConfirmation).count)
                    )
                )
            )
        }
    }

    // MARK: - People

    private struct Person: Hashable {
        let name: String
        let username: String
        let about: String

        /// A stable, realistic-looking account id derived from the name.
        var id: String { SHA256.hash(data: Data(name.utf8)).map { String(format: "%02x", $0) }.joined() }

        /// The fake runtime's npub for this id, which mention Markdown has to match.
        var npub: String { "npub1\(id.prefix(12))" }

        var profile: UserProfileMetadataFfi {
            UserProfileMetadataFfi(
                name: username,
                displayName: name,
                about: about,
                picture: nil,
                nip05: nil,
                lud16: nil
            )
        }

        var account: AccountSummaryFfi {
            AccountSummaryFfi(
                label: name,
                accountIdHex: id,
                localSigning: true,
                externalSigning: false,
                signedOut: false,
                running: true,
                unlinked: false
            )
        }

        static let mara = Person(
            name: "Mara Vale",
            username: "mara",
            about: "Fictional White Noise QA profile. Weekend planner and map keeper."
        )
        static let theo = Person(
            name: "Theo Alder",
            username: "theo",
            about: "Fictional White Noise QA profile. Usually brings the camera."
        )
        static let june = Person(
            name: "June Calder",
            username: "june",
            about: "Fictional White Noise QA profile. Collects trail maps and café recommendations."
        )
        static let samir = Person(
            name: "Samir Hale",
            username: "samir",
            about: "Fictional White Noise QA profile. Keeps the bikes running and checks the forecast."
        )
        static let ivo = Person(
            name: "Ivo Linden",
            username: "ivo",
            about: "Fictional White Noise QA profile. In charge of breakfast and the spare gloves."
        )
        static let leena = Person(
            name: "Leena Finch",
            username: "leena",
            about: "Fictional White Noise QA profile. Prints every map twice, just in case."
        )

        /// The profile onboarding captures create with Sign Up or Sign In. Not one of the people
        /// above, so it reveals none of their chats, and not in `everyone`: a new key publishes no
        /// profile, which is why the setup guide asks for one.
        static let newcomer = Person(
            name: "Noa Reyes",
            username: "noa",
            about: "Fictional White Noise QA profile. New to White Noise."
        )

        static let everyone: [Person] = [.mara, .theo, .june, .samir, .ivo, .leena]
    }

    // MARK: - Time

    /// Places messages relative to launch: minutes ago for today (squeezed so they never cross
    /// midnight), or a wall-clock time on an earlier day.
    private struct ShowcaseClock {
        let now: Date
        private let calendar = Calendar.current

        init(now: Date) {
            self.now = now
        }

        /// `minutes` before launch, at most 300; compressed so even a launch just after midnight
        /// keeps every "today" message on today.
        func today(_ minutes: Int) -> UInt64 {
            let startOfToday = calendar.startOfDay(for: now)
            let available = max(now.timeIntervalSince(startOfToday) - 60, 0)
            let wanted = Double(minutes) * 60
            let scale = min(1, available / (300 * 60))
            return UInt64(now.timeIntervalSince1970 - wanted * scale)
        }

        func day(_ daysAgo: Int, _ hour: Int, _ minute: Int) -> UInt64 {
            let startOfToday = calendar.startOfDay(for: now)
            let day = calendar.date(byAdding: .day, value: -daysAgo, to: startOfToday) ?? startOfToday
            let date = calendar.date(bySettingHour: hour, minute: minute, second: 0, of: day) ?? day
            return UInt64(date.timeIntervalSince1970)
        }
    }

    // MARK: - Script

    private struct SystemEvent {
        let type: String
        let text: String
        var actor: Person?
        var subject: Person?
        var newRetentionSeconds: UInt64?
    }

    private struct Line {
        /// Stable within its chat; replies name their target by key.
        var key: String
        var sender: Person?
        var text: String
        var at: UInt64
        var attachments: [ShowcaseAsset] = []
        var replyTo: String?
        var reactions: [(emoji: String, people: [Person])] = []
        var editedAt: UInt64?
        var deletedByAdmin = false
        var system: SystemEvent?
        var poll: PollProjectionFfi?
        /// Starts the message with an @-mention of this person.
        var mention: Person?
    }

    private struct Chat {
        let id: String
        let viewer: Person
        /// Nil for a direct message.
        var title: String?
        var description = ""
        var members: [Person]
        var admins: [Person]
        var lines: [Line]
        var unread = 0
        var unreadMentions = 0
        var pinned = false
        var muted = false
        var archived = false
        var invitedBy: Person?
        var invitedAt: UInt64?
        var membership: SelfMembershipFfi = .member
        var disappearingSeconds: UInt64 = 0

        var peers: [Person] { members.filter { $0 != viewer } }
        var isDirect: Bool { title == nil }
        var displayTitle: String { title ?? peers.first?.name ?? "" }
    }

    private struct ShowcaseScript {
        static let riverLoopId = "showcase-mara-river-loop-weekend"

        let clock: ShowcaseClock

        var chatsByViewer: [(Person, [Chat])] {
            [(.mara, maraChats), (.theo, theoChats), (.june, juneChats)]
        }

        // Newest activity first, the order MDK hands the sidebar.
        private var maraChats: [Chat] {
            [
                riverLoopWeekend, orchardInvite, ivoDirect, eastTrailRecon, juneDirect(viewer: .mara),
                trailWeatherWindow, trailCrewRoster, leenaDirect, theoDirect(viewer: .mara), trailheadBreakfast,
                contactSheet, springBirdCount, samirDirect,
            ]
        }

        private var theoChats: [Chat] { [sunriseShots, theoDirect(viewer: .theo)] }

        /// `-councilState long-names`: a very long name and preview, 99+ unread.
        var councilLongNameChat: Chat {
            Chat(
                id: "showcase-mara-council-long-name",
                viewer: .mara,
                title: "Northern Ridge Overnight Hike, Gear Swap and Carpool Coordination (Spring Edition)",
                members: [.mara, .theo, .june, .samir],
                admins: [.mara],
                lines: [
                    Line(
                        key: "long",
                        sender: .samir,
                        text:
                            "Reminder for everyone joining the overnight: the forecast now shows rain after midnight, so please pack the heavier tarps and an extra layer, and let me know who still needs a seat from the station.",
                        at: clock.today(3)
                    )
                ],
                unread: 128
            )
        }

        private var juneChats: [Chat] { [juneDirect(viewer: .june), juneLeenaDirect] }

        // MARK: Mara

        private var riverLoopWeekend: Chat {
            Chat(
                id: Self.riverLoopId,
                viewer: .mara,
                title: "River Loop Weekend",
                description: "Sunday walk: the river loop, clockwise.",
                members: [.mara, .theo, .june, .samir, .ivo],
                admins: [.mara],
                lines: history(senders: [.mara, .theo, .june, .samir, .ivo], startingTopic: 0) + [
                    pastDeparture(.leena, daysAgo: 9),
                    Line(
                        key: "history-itinerary",
                        sender: .mara,
                        text: "Here’s the itinerary for anyone who wants a paper copy.",
                        at: clock.day(4, 16, 0),
                        attachments: [.itinerary]
                    ),
                    Line(
                        key: "plan",
                        sender: .mara,
                        text:
                            "Sunday plan: meet at the north entrance at 8:15, take the river loop clockwise, then stop at the overlook for a group photo. If the path is muddy, we’ll cut across at the stone steps and head to the café early.",
                        at: clock.day(1, 19, 20),
                        reactions: [("👍", [.theo, .june, .ivo]), ("❤️", [.samir])]
                    ),
                    Line(
                        key: "pdf",
                        sender: .mara,
                        text: "",
                        at: clock.day(1, 19, 22),
                        attachments: [.itinerary]
                    ),
                    Line(
                        key: "tyres",
                        sender: .samir,
                        text: "Clockwise works for me. I’ll pump the tyres on Saturday night.",
                        at: clock.day(1, 19, 40)
                    ),
                    Line(
                        key: "cafe",
                        sender: .june,
                        text: "If we cut across at the stone steps, the café opens at 10, so we’d have a short wait.",
                        at: clock.day(1, 20, 2),
                        replyTo: "plan"
                    ),
                    Line(
                        key: "tripod",
                        sender: .theo,
                        text: "I’ll bring the small tripod for the overlook photo. It fits in the side pocket.",
                        at: clock.today(190)
                    ),
                    Line(
                        key: "printed",
                        sender: .mara,
                        text: "I’ll bring the printed itinerary in case we lose signal down by the river.",
                        at: clock.today(175),
                        reactions: [("🙏", [.june])],
                        editedAt: clock.today(172)
                    ),
                    Line(
                        key: "breakfast",
                        sender: .ivo,
                        text: "Breakfast is covered. Oranges, the kettle, and the good mugs.",
                        at: clock.today(150)
                    ),
                    Line(
                        key: "ready",
                        sender: .mara,
                        text: "I’ll log off for a bit and get everything ready. The north entrance gate opens at 8.",
                        at: clock.today(95)
                    ),
                ],
                pinned: true
            )
        }

        private var orchardInvite: Chat {
            Chat(
                id: "showcase-mara-orchard-cleanup-day",
                viewer: .mara,
                title: "Orchard Cleanup Day",
                description: "Saturday morning at the orchard wall.",
                members: [.leena, .mara, .june],
                admins: [.leena],
                lines: [],
                invitedBy: .leena,
                invitedAt: clock.today(25)
            )
        }

        private var ivoDirect: Chat {
            Chat(
                id: "showcase-mara-dm-ivo",
                viewer: .mara,
                members: [.mara, .ivo],
                admins: [.mara, .ivo],
                lines: history(senders: [.mara, .ivo], startingTopic: 4) + [
                    Line(
                        key: "history-breakfast-plan",
                        sender: .mara,
                        text: "Here’s where breakfast fits in the morning plan.",
                        at: clock.day(5, 16, 0),
                        attachments: [.itinerary]
                    ),
                    Line(
                        key: "stove",
                        sender: .mara,
                        text:
                            "Do you still have the windscreen for the camping stove? The overlook gets windy before nine.",
                        at: clock.day(3, 17, 10)
                    ),
                    Line(
                        key: "crate",
                        sender: .ivo,
                        text: "I think it’s in the blue crate. I’ll check tonight.",
                        at: clock.day(3, 17, 32)
                    ),
                    Line(
                        key: "kettle",
                        sender: .mara,
                        text: "Thanks. If it doesn’t fit the small stove, we’ll just use the kettle.",
                        at: clock.day(3, 17, 35)
                    ),
                    Line(
                        key: "found",
                        sender: .ivo,
                        text: "Found the windscreen in the blue crate.",
                        at: clock.today(40)
                    ),
                    Line(
                        key: "fits",
                        sender: .ivo,
                        text: "Yes, it fits. I’ll bring the windscreen too. It made a big difference last time.",
                        at: clock.today(38)
                    ),
                ],
                unread: 2
            )
        }

        private var eastTrailRecon: Chat {
            Chat(
                id: "showcase-mara-east-trail-recon",
                viewer: .mara,
                title: "East Trail Recon",
                members: [.mara, .theo, .june],
                admins: [.mara],
                lines: history(senders: [.mara, .theo, .june], startingTopic: 5) + [
                    pastDeparture(.samir, daysAgo: 8),
                    pastDeparture(.ivo, daysAgo: 5),
                    Line(
                        key: "history-map",
                        sender: .june,
                        text: "Here’s the wide map with the crossing marked.",
                        at: clock.day(2, 16, 0),
                        attachments: [.wideMap]
                    ),
                    Line(
                        key: "history-bridge",
                        sender: .theo,
                        text: "And a closer look at the footbridge.",
                        at: clock.day(1, 16, 0),
                        attachments: [.footbridgeDetail]
                    ),
                    Line(
                        key: "routes",
                        sender: .mara,
                        text:
                            "I’m writing down two versions so we can decide at the entrance.\n\nDry route: orchard, east footbridge, overlook, then the long path beside the river.\n\nWet route: north path, stone steps, overlook, then back through the orchard. The wet route cuts about twenty minutes and avoids the low ground.",
                        at: clock.day(3, 9, 0)
                    ),
                    Line(
                        key: "stile",
                        sender: .mara,
                        text:
                            "The route notes call the wooden gate “the old stile.” It’s the same spot. The stile was replaced after the storm.",
                        at: clock.day(3, 9, 2)
                    ),
                    Line(
                        key: "bench",
                        sender: .mara,
                        text:
                            "One more thing: the picnic bench symbol on the old map still points to the right place, but the actual bench is now on the opposite side of the clearing.",
                        at: clock.day(3, 9, 4)
                    ),
                    Line(
                        key: "label",
                        sender: .june,
                        text: "Good to know. I’ll label it “gate (old stile)” on the clean map.",
                        at: clock.day(3, 9, 30),
                        replyTo: "stile"
                    ),
                    Line(
                        key: "dry",
                        sender: .june,
                        text: "The orchard path was dry at noon, so the dry route should work.",
                        at: clock.today(70)
                    ),
                    Line(
                        key: "north",
                        sender: .theo,
                        text:
                            "I checked from the north side this morning. The low ground by the river is still soft, so the wet route might be safer.",
                        at: clock.today(62),
                        mention: .mara
                    ),
                ],
                unread: 2,
                unreadMentions: 1
            )
        }

        private func juneDirect(viewer: Person) -> Chat {
            Chat(
                id: viewer == .mara ? "showcase-mara-dm-june" : "showcase-june-dm-mara",
                viewer: viewer,
                members: [.mara, .june],
                admins: [.mara, .june],
                lines: [
                    Line(
                        key: "old-map",
                        sender: .june,
                        text:
                            "Do you still have the old trail map with the east footbridge marked? I’d like to compare it with the new route.",
                        at: clock.day(4, 11, 5)
                    ),
                    Line(
                        key: "map",
                        sender: .mara,
                        text:
                            "Found it. The bridge is the crossing halfway down the map. The red dot at the top is where we used to park.",
                        at: clock.day(4, 12, 30),
                        attachments: [.oldMap],
                        reactions: [("🙏", [.june])]
                    ),
                    Line(
                        key: "parking",
                        sender: .june,
                        text: "Perfect, that’s the one. The new map moved the parking area further north.",
                        at: clock.day(4, 12, 41)
                    ),
                    Line(
                        key: "marker",
                        sender: .mara,
                        text:
                            "The white marker with the blue stripe is easy to miss from the parking lot. Look for the low stone wall and the opening beside the wooden gate. I’m taking a paper map so I can read the labels in the sun.",
                        at: clock.day(1, 9, 15),
                        editedAt: clock.day(1, 9, 18)
                    ),
                    Line(
                        key: "clean-map",
                        sender: .june,
                        text:
                            "I started the clean map with the things you can actually see from the path. The footbridge and orchard wall stay. The shortcut gets a dashed line, so it’s easy to pick out even on a black-and-white print.",
                        at: clock.today(130)
                    ),
                    Line(
                        key: "dashed",
                        sender: .mara,
                        text: "Love that. Dashed for the shortcut, solid for everything we’ve walked ourselves.",
                        at: clock.today(122)
                    ),
                    Line(
                        key: "tomorrow",
                        sender: .june,
                        text: "I think it’s clear enough now. I’ll take one more look at it tomorrow morning.",
                        at: clock.today(118)
                    ),
                ]
            )
        }

        private var trailWeatherWindow: Chat {
            let day: UInt64 = 86_400
            return Chat(
                id: "showcase-mara-trail-weather-window",
                viewer: .mara,
                title: "Trail Weather Window",
                description: "Forecast checks before we head out. Messages disappear after a day.",
                members: [.mara, .samir, .june, .theo],
                admins: [.mara],
                lines: [
                    Line(
                        key: "timer",
                        sender: nil,
                        text: "",
                        at: clock.today(170),
                        system: SystemEvent(
                            type: "disappearing_timer_changed",
                            text: "Mara Vale set disappearing messages to 1 day",
                            actor: .mara,
                            newRetentionSeconds: day
                        )
                    ),
                    Line(
                        key: "poll",
                        sender: .mara,
                        text: "Which route should we take if both paths are dry?",
                        at: clock.today(165),
                        poll: PollProjectionFfi(
                            question: "Which route should we take if both paths are dry?",
                            options: [
                                PollOptionResultFfi(id: "0", label: "River loop via the footbridge", votes: 2),
                                PollOptionResultFfi(id: "1", label: "Short loop via the stone steps", votes: 1),
                            ],
                            pollType: .singleChoice,
                            participants: 3,
                            localSelection: ["0"],
                            creator: Person.mara.id,
                            endsAt: clock.today(0) + 2 * day,
                            open: true
                        )
                    ),
                    Line(
                        key: "dew",
                        sender: .samir,
                        text: "Footbridge, if the boards are dry. The steps get slippery after dew.",
                        at: clock.today(160)
                    ),
                    Line(
                        key: "light",
                        sender: .theo,
                        text: "Same. Better light on the river side too.",
                        at: clock.today(150)
                    ),
                    Line(
                        key: "left",
                        sender: nil,
                        text: "",
                        at: clock.today(140),
                        system: SystemEvent(type: "member_left", text: "Ivo Linden left", subject: .ivo)
                    ),
                ],
                disappearingSeconds: day
            )
        }

        private var trailCrewRoster: Chat {
            Chat(
                id: "showcase-mara-trail-crew-roster",
                viewer: .mara,
                title: "Trail Crew Roster",
                description: "Riverside cleanup crew.",
                members: [.mara, .ivo, .june, .leena],
                admins: [.mara],
                lines: [
                    Line(
                        key: "gloves",
                        sender: .mara,
                        text:
                            "Crew check-in for the riverside cleanup. Ivo, can you confirm where you left the spare gloves?",
                        at: clock.day(2, 10, 5)
                    ),
                    Line(
                        key: "shed",
                        sender: .ivo,
                        text: "Bottom shelf of the shed, in the green bag. There are eight pairs.",
                        at: clock.day(2, 10, 21)
                    ),
                    Line(
                        key: "pickers",
                        sender: .leena,
                        text: "I’ll bring the litter pickers and a roll of bin bags.",
                        at: clock.day(2, 10, 30)
                    ),
                    Line(
                        key: "theo-left",
                        sender: nil,
                        text: "",
                        at: clock.day(1, 16, 2),
                        system: SystemEvent(type: "member_left", text: "Theo Alder left", subject: .theo)
                    ),
                    Line(
                        key: "samir-removed",
                        sender: nil,
                        text: "",
                        at: clock.today(200),
                        system: SystemEvent(
                            type: "member_removed",
                            text: "Mara Vale removed Samir Hale",
                            actor: .mara,
                            subject: .samir
                        )
                    ),
                ]
            )
        }

        private var leenaDirect: Chat {
            Chat(
                id: "showcase-mara-dm-leena",
                viewer: .mara,
                members: [.mara, .leena],
                admins: [.mara, .leena],
                lines: [
                    Line(
                        key: "print",
                        sender: .mara,
                        text: "Could you print the route notes for Sunday? Two copies is plenty.",
                        at: clock.day(1, 14, 10)
                    ),
                    Line(
                        key: "same-page",
                        sender: .leena,
                        text: "Sure. Do you want the wide map and the footbridge detail on the same page?",
                        at: clock.day(1, 14, 26)
                    ),
                    Line(
                        key: "side",
                        sender: .mara,
                        text: "Yes please, side by side if it fits.",
                        at: clock.day(1, 14, 30)
                    ),
                    Line(
                        key: "fold",
                        sender: .leena,
                        text: "Yes, I’ll print both on the same paper so we can fold it into a pocket.",
                        at: clock.today(270)
                    ),
                ]
            )
        }

        private func theoDirect(viewer: Person) -> Chat {
            Chat(
                id: viewer == .mara ? "showcase-mara-dm-theo" : "showcase-theo-dm-mara",
                viewer: viewer,
                members: [.mara, .theo],
                admins: [.mara, .theo],
                lines: [
                    Line(
                        key: "sunrise",
                        sender: .theo,
                        text:
                            "Hey Mara, is the footbridge still open on the east trail? I’m picking a spot for sunrise photos.",
                        at: clock.day(5, 6, 40)
                    ),
                    Line(
                        key: "boards",
                        sender: .mara,
                        text: "It reopened last month. The boards are new, so they look a bit bright in photos.",
                        at: clock.day(5, 7, 2)
                    ),
                    Line(
                        key: "scout",
                        sender: .theo,
                        text: "Bright is fine. I’ll scout it on Thursday.",
                        at: clock.day(5, 7, 10),
                        reactions: [("👍", [.mara])]
                    ),
                    Line(
                        key: "solid",
                        sender: .theo,
                        text: "Checked it this morning and the bridge is solid. The light hits it around 7:20.",
                        at: clock.today(260)
                    ),
                    Line(
                        key: "others",
                        sender: .mara,
                        text: "Great, I’ll let the others know the bridge is fine.",
                        at: clock.today(255)
                    ),
                ]
            )
        }

        private var trailheadBreakfast: Chat {
            Chat(
                id: "showcase-mara-trailhead-breakfast",
                viewer: .mara,
                title: "Trailhead Breakfast",
                members: [.samir, .mara, .june, .theo, .ivo],
                admins: [.samir],
                lines: [
                    Line(
                        key: "bread",
                        sender: .samir,
                        text: "Breakfast at the trailhead before the walk? I can bring bread and the camping stove.",
                        at: clock.day(1, 8, 2)
                    ),
                    Line(
                        key: "jam",
                        sender: .june,
                        text: "Yes! I’ll bring jam and the thermos.",
                        at: clock.day(1, 8, 15)
                    ),
                    Line(
                        key: "cups",
                        sender: .mara,
                        text: "Count me in. I’ll bring cups for everyone.",
                        at: clock.today(300)
                    ),
                    Line(
                        key: "coffee",
                        sender: .theo,
                        text: "Coffee for me, please. I’ll be there at 7:45.",
                        at: clock.today(290)
                    ),
                    Line(
                        key: "blanket",
                        sender: .june,
                        text: "Does anyone have a picnic blanket? The benches are usually damp.",
                        at: clock.today(280)
                    ),
                    Line(
                        key: "oranges",
                        sender: .ivo,
                        text: "I’ll bring the big kettle and a bag of oranges. Can someone pack a lighter as backup?",
                        at: clock.today(275)
                    ),
                ],
                unread: 3,
                muted: true
            )
        }

        private var contactSheet: Chat {
            Chat(
                id: "showcase-mara-contact-sheet",
                viewer: .mara,
                title: "Contact Sheet",
                members: [.mara, .june, .leena, .theo],
                admins: [.mara],
                lines: [
                    Line(
                        key: "which",
                        sender: .mara,
                        text: "For the print, which two should we use?",
                        at: clock.day(2, 15, 10)
                    ),
                    Line(
                        key: "maps",
                        sender: .mara,
                        text: "",
                        at: clock.day(2, 15, 11),
                        attachments: [.wideMap, .footbridgeDetail],
                        reactions: [("❤️", [.june, .leena])]
                    ),
                    Line(
                        key: "pair",
                        sender: .theo,
                        text:
                            "I’d pair the wide map with the footbridge detail. The red marker makes it easy to spot the crossing.",
                        at: clock.day(2, 15, 40),
                        replyTo: "maps"
                    ),
                    Line(
                        key: "a4",
                        sender: .leena,
                        text: "Agreed. I can print them at A4 so the labels stay readable.",
                        at: clock.day(2, 16, 5)
                    ),
                    Line(
                        key: "removed",
                        sender: .june,
                        text: "",
                        at: clock.day(1, 11, 20),
                        deletedByAdmin: true
                    ),
                ]
            )
        }

        private var springBirdCount: Chat {
            Chat(
                id: "showcase-mara-spring-bird-count",
                viewer: .mara,
                title: "Spring Bird Count",
                members: [.leena, .samir],
                admins: [.leena],
                lines: [
                    Line(
                        key: "thanks",
                        sender: .leena,
                        text: "Thanks for counting with us! Totals go up on the board tomorrow.",
                        at: clock.day(6, 9, 0)
                    ),
                    Line(
                        key: "mara-left",
                        sender: nil,
                        text: "",
                        at: clock.day(5, 20, 0),
                        system: SystemEvent(type: "member_left", text: "Mara Vale left", subject: .mara)
                    ),
                ],
                membership: .left
            )
        }

        private var samirDirect: Chat {
            Chat(
                id: "showcase-mara-dm-samir",
                viewer: .mara,
                members: [.mara, .samir],
                admins: [.mara, .samir],
                lines: [
                    Line(
                        key: "forecast",
                        sender: .samir,
                        text:
                            "The forecast cleared up for Sunday morning. Want to meet at the old station at 8? I can bring the bike pump.",
                        at: clock.day(6, 18, 30)
                    ),
                    Line(
                        key: "racks",
                        sender: .mara,
                        text: "8 works. Let’s use the north entrance by the bike racks. I’ll bring a thermos.",
                        at: clock.day(6, 18, 45)
                    ),
                    Line(
                        key: "deal",
                        sender: .samir,
                        text: "Deal. See you there.",
                        at: clock.day(6, 18, 50),
                        reactions: [("👍", [.mara])]
                    ),
                ],
                archived: true
            )
        }

        // MARK: Long conversations

        private static let historyTopics = [
            "the north entrance", "the stone steps", "the river path", "the overlook",
            "the orchard gate", "the café", "the footbridge", "the picnic clearing",
        ]

        private func history(senders: [Person], startingTopic: Int) -> [Line] {
            // Morning check-ins on earlier days, and before the original closing exchange today.
            (0...13).reversed().flatMap { daysAgo in
                let topics = Self.historyTopics
                let topic = topics[(daysAgo + startingTopic) % topics.count]
                let followUp = topics[(daysAgo + startingTopic + 3) % topics.count]
                return historyMessages(near: topic, and: followUp, variant: (daysAgo + startingTopic) % 3)
                    .enumerated().map { index, message in
                        let senderIndex = (daysAgo + index) % senders.count
                        return Line(
                            key: "history-\(daysAgo)-\(index)",
                            sender: senders[senderIndex],
                            text: message,
                            at: daysAgo == 0 ? clock.today(300 - 8 * index) : clock.day(daysAgo, 7, 10 + 4 * index),
                            replyTo: index == 6 ? "history-\(daysAgo)-5" : nil,
                            reactions: index == 8 ? [("👍", [senders[(senderIndex + 1) % senders.count]])] : []
                        )
                    }
            }
        }

        private func historyMessages(near topic: String, and followUp: String, variant: Int) -> [String] {
            switch variant {
            case 0:
                [
                    "Have you been past \(topic) this week?",
                    "I went by yesterday. It was quiet before nine.",
                    "Good to know.",
                    "I’ve marked \(topic) on my paper map. The turn is easy to miss if you’re coming from the river.",
                    "Thanks! I’ll check on my way back.",
                    "Was there anywhere dry to sit near \(followUp)?",
                    "There’s a bench a little further along. I’d bring something dry to sit on anyway.",
                    "I can pack a spare.",
                    "One thing I noticed on the last walk: people tend to pause right where the path narrows. If we stop near \(topic), there’s room to step aside and let bikes pass.\n\nI’d keep the first stop short and save the photos and snacks for somewhere with a bit more room. We can decide where that is once we see how busy it gets.",
                    "That works for me.",
                    "I’ll check the light near \(followUp) next time I’m out that way.",
                    "Send a photo if you get a chance.",
                ]
            case 1:
                [
                    "Morning! Clear skies here.",
                    "The path by \(topic) was still damp when I went out.",
                    "I’ll wear the old boots.",
                    "That’s what I did. I put a dry pair of socks in the top pocket too.",
                    "Good call.",
                    "Do you want to take photos near \(followUp) if it clears?",
                    "Yes, let’s try it from the path first. There’s a gap where you can see right across.",
                    "I’ll bring a lens cloth.",
                    "I sorted through the photos from the last walk. The wide shots are a nice record of where we went, especially the one near \(topic) with the trail marker in the corner.\n\nI’m keeping a separate folder for the closer shots so they’re easier to find later. I’ll bring a couple of small prints next time.",
                    "I’d love to see those.",
                    "The small prints fit in the back of my notebook.",
                    "Perfect.",
                ]
            default:
                [
                    "I’ll be out near \(topic) later.",
                    "Let me know how busy it gets.",
                    "Will do.",
                    "It was quiet at this hour last time. Most people seemed to come through around lunch.",
                    "Earlier sounds good.",
                    "Should we bring a thermos or pick up coffee near \(followUp)?",
                    "I’d bring a thermos. That gives us more time to get started while it’s quiet.",
                    "Tea for me, please.",
                    "I made a little list for the next walk. I’ve got water, something to sit on, and a spare bag for anything that gets muddy. I’ll bring enough snacks to share.\n\nThe only thing I’m still deciding is where we’ll stop. We can take a look near \(topic) when we pass it.",
                    "Sounds good.",
                    "I found the small cups in the kitchen drawer.",
                    "Those will do nicely.",
                ]
            }
        }

        private func pastDeparture(_ person: Person, daysAgo: Int) -> Line {
            Line(
                key: "history-left-\(daysAgo)",
                sender: nil,
                text: "",
                at: clock.day(daysAgo, 16, 0),
                system: SystemEvent(type: "member_left", text: "\(person.name) left", subject: person)
            )
        }

        // MARK: Theo and June

        private var sunriseShots: Chat {
            Chat(
                id: "showcase-theo-sunrise-shots",
                viewer: .theo,
                title: "Sunrise Shots",
                members: [.theo, .ivo, .leena],
                admins: [.theo],
                lines: [
                    Line(
                        key: "who",
                        sender: .theo,
                        text: "Sunrise is at 7:20 on Sunday. Who’s in for the overlook?",
                        at: clock.day(2, 6, 10)
                    ),
                    Line(
                        key: "lens",
                        sender: .leena,
                        text: "I’m in. I’ll bring the spare lens cloth.",
                        at: clock.day(2, 6, 30)
                    ),
                    Line(
                        key: "after",
                        sender: .ivo,
                        text: "Count me in if breakfast is after.",
                        at: clock.today(30)
                    ),
                ],
                unread: 1
            )
        }

        private var juneLeenaDirect: Chat {
            Chat(
                id: "showcase-june-dm-leena",
                viewer: .june,
                members: [.june, .leena],
                admins: [.june, .leena],
                lines: [
                    Line(
                        key: "printer",
                        sender: .june,
                        text: "Do you have a black-and-white printer? I want to test the dashed line.",
                        at: clock.day(3, 13, 0)
                    ),
                    Line(
                        key: "usb",
                        sender: .leena,
                        text: "Yes, bring a USB stick on Saturday.",
                        at: clock.today(45)
                    ),
                ],
                unread: 1
            )
        }
    }

    // MARK: - Projection

    /// Turns one scripted chat into the records MDK would hand the app: the group and its roster,
    /// the chat-list row, and the conversation window.
    private struct ShowcaseChatBuilder {
        let chat: Chat

        // Keep the script's order for equal timestamps, which can occur near midnight.
        private let lines: [Line]

        init(chat: Chat) {
            self.chat = chat
            lines = chat.lines.sorted { $0.at < $1.at }
        }

        private var isPendingInvite: Bool { chat.invitedBy != nil }
        private var isActive: Bool { chat.membership == .member && !isPendingInvite }
        private var viewerIsAdmin: Bool { chat.admins.contains(chat.viewer) }

        private var participation: ConversationParticipationFfi {
            if isPendingInvite { return .pendingInvitation }
            return chat.membership == .member ? .active : .left
        }

        private func messageId(_ key: String) -> String { "\(chat.id)-\(key)" }

        private func line(_ key: String) -> Line? { lines.first { $0.key == key } }

        // MARK: Group

        var groupRecord: AppGroupRecordFfi {
            AppGroupRecordFfi(
                groupIdHex: chat.id,
                endpoint: "",
                name: chat.title ?? "",
                description: chat.description,
                admins: chat.admins.map(\.id),
                relays: MarmotClient.seedRelays,
                nostrGroupIdHex: "",
                avatarUrl: nil,
                avatarDim: nil,
                avatarThumbhash: nil,
                imageHashHex: nil,
                encryptedMedia: encryptedMediaComponent(),
                disappearingMessageSecs: chat.disappearingSeconds,
                archived: chat.archived,
                pendingConfirmation: isPendingInvite,
                selfMembership: chat.membership,
                welcomerAccountIdHex: chat.invitedBy?.id,
                viaWelcomeMessageIdHex: nil
            )
        }

        var groupDetails: GroupDetailsFfi {
            let roster = chat.membership == .member ? chat.members : chat.members.filter { $0 != chat.viewer }
            return GroupDetailsFfi(
                group: groupRecord,
                members: roster.map { person in
                    GroupMemberDetailsFfi(
                        memberIdHex: person.id,
                        account: person == chat.viewer ? person.name : nil,
                        local: person == chat.viewer,
                        isAdmin: chat.admins.contains(person),
                        isSelf: person == chat.viewer,
                        npub: person.npub,
                        displayName: person.name
                    )
                }
            )
        }

        // MARK: Chat list

        private var readState: (firstUnread: Line?, lastRead: Line?) {
            guard chat.unread > 0 else { return (nil, lines.last) }
            let incoming = lines.enumerated().filter {
                $0.element.sender != nil && $0.element.sender != chat.viewer
            }
            guard let first = incoming.suffix(chat.unread).first else { return (nil, lines.last) }
            return (first.element, first.offset > 0 ? lines[first.offset - 1] : nil)
        }

        var chatListRow: ChatListRowFfi {
            let last = lines.last
            let (firstUnread, lastRead) = readState
            var row = ChatListRowFfi(
                groupIdHex: chat.id,
                archived: chat.archived,
                pendingConfirmation: isPendingInvite,
                title: chat.displayTitle,
                groupName: chat.title ?? "",
                avatarUrl: nil,
                avatar: nil,
                lastMessage: last.map(preview(for:)),
                unreadCount: UInt64(chat.unread),
                hasUnread: chat.unread > 0,
                unreadMentionCount: UInt64(chat.unreadMentions),
                unreadMention: chat.unreadMentions > 0,
                firstUnreadMessageIdHex: firstUnread.map { messageId($0.key) },
                lastReadMessageIdHex: lastRead.map { messageId($0.key) },
                lastReadTimelineAt: lastRead?.at,
                updatedAt: last?.at ?? chat.invitedAt ?? 0,
                selfMembership: chat.membership,
                conversationKind: chat.isDirect ? .direct : .group,
                pinned: chat.pinned,
                pinnedPosition: chat.pinned ? 0 : nil
            )
            row.muted = chat.muted
            // `-councilState list-row-kinds` adds a chat marked unread by hand (the
            // dot), so every row kind the Chats filter can show is in one viewport.
            if CouncilLaunch.is("list-row-kinds"), chat.id == "showcase-mara-trail-weather-window" {
                row.manuallyMarkedUnread = true
                row.hasUnread = true
            }
            return row
        }

        private func preview(for line: Line) -> ChatListMessagePreviewFfi {
            let images = line.attachments.filter(\.isImage).count
            let attachmentKind: ChatListAttachmentKindFfi? =
                line.attachments.isEmpty
                ? nil : images == line.attachments.count ? .photo : images == 0 ? .file : .mixed
            var preview = ChatListMessagePreviewFfi(
                messageIdHex: messageId(line.key),
                sender: line.sender?.id ?? "",
                senderDisplayName: line.sender?.name,
                plaintext: plaintext(for: line),
                contentTokens: contentTokens(for: line),
                kind: kind(for: line),
                timelineAt: line.at,
                deleted: line.deletedByAdmin,
                attachmentKind: attachmentKind,
                attachmentCount: UInt32(line.attachments.count),
                deliveryState: line.sender == chat.viewer ? .delivered : .notApplicable
            )
            preview.groupSystem = line.system.map(groupSystemEvent(for:))
            preview.deletionSource = line.deletedByAdmin ? .admin : .unknown
            if chat.disappearingSeconds > 0 {
                preview.retentionSeconds = chat.disappearingSeconds
                preview.retentionExpiresAt = line.at + chat.disappearingSeconds
            }
            return preview
        }

        // MARK: Conversation window

        var conversationSnapshot: ConversationWindowSnapshotFfi {
            let messages = lines.map(conversationMessage(for:))
            let (firstUnread, lastRead) = readState
            return ConversationWindowSnapshotFfi(
                revision: ConversationWindowRevisionFfi(generation: "showcase", sequence: 1),
                header: ConversationHeaderFfi(
                    selected: ConversationPresentationFfi(
                        title: .literal(text: chat.displayTitle),
                        avatar: .placeholder(
                            stableSeed: chat.isDirect ? chat.peers.first?.id ?? chat.id : chat.id,
                            source: chat.isDirect ? .peerProfile : .group
                        ),
                        titleSource: chat.isDirect ? .peerProfile : .group,
                        avatarSource: chat.isDirect ? .peerProfile : .group,
                        peerId: chat.isDirect ? chat.peers.first?.id : nil,
                        resolution: .cached
                    ),
                    memberCount: UInt64(groupDetails.members.count),
                    archived: chat.archived,
                    epoch: 1,
                    lifecycle: .stable,
                    disbanding: false,
                    unrecoverable: false,
                    capabilities: ConversationCapabilitiesFfi(
                        participation: participation,
                        isSelfAdmin: isActive && viewerIsAdmin,
                        isLastAdmin: isActive && viewerIsAdmin && chat.admins.count == 1,
                        canSend: isActive,
                        canInvite: isActive && viewerIsAdmin && !chat.isDirect,
                        canEditGroup: isActive && viewerIsAdmin && !chat.isDirect,
                        canLeave: isActive,
                        requiresSelfDemoteBeforeLeave: isActive && viewerIsAdmin && !chat.isDirect,
                        canCancelLeave: false,
                        canEnableDisbanding: false,
                        canDisband: false
                    ),
                    avatarAsset: nil
                ),
                messages: messages,
                identities: Person.everyone.map { person in
                    ConversationIdentityFfi(
                        accountIdHex: person.id,
                        displayName: person.name,
                        avatar: .placeholder(stableSeed: person.id, source: .peerProfile),
                        hasCachedProfile: true,
                        avatarAsset: nil
                    )
                },
                readState: ConversationOpenReadStateFfi(
                    initialized: true,
                    lastReadMessageIdHex: lastRead.map { messageId($0.key) },
                    lastReadTimelineAt: lastRead?.at,
                    manuallyMarkedUnread: false,
                    unreadCount: UInt64(chat.unread),
                    unreadMentionCount: UInt64(chat.unreadMentions),
                    firstUnreadMessageIdHex: firstUnread.map { messageId($0.key) }
                ),
                draft: SelectedMessageDraftFfi(
                    revision: MessageDraftRevisionFfi(noPointer: .init()),
                    draft: nil
                ),
                pendingConfirmation: isPendingInvite,
                anchor: ConversationAnchorOutcomeFfi(kind: .latest, index: nil),
                hasMoreBefore: false,
                hasMoreAfter: false
            )
        }

        private func conversationMessage(for line: Line) -> ConversationMessageFfi {
            let record = timelineRecord(for: line)
            let replyAuthor = line.replyTo.flatMap { self.line($0)?.sender?.id }
            return ConversationMessageFfi(
                timeline: record,
                references: ConversationMessageReferencesFfi(
                    messageIdHex: record.messageIdHex,
                    sender: line.sender?.id,
                    replyAuthor: replyAuthor,
                    mentions: line.mention.map { [$0.id] } ?? [],
                    mentionsTruncated: false,
                    replyMentions: [],
                    replyMentionsTruncated: false,
                    system: line.system.map {
                        ConversationSystemReferencesFfi(
                            systemType: $0.type,
                            actor: $0.actor?.id,
                            subject: $0.subject?.id
                        )
                    },
                    reactions: reactions(for: line)
                )
            )
        }

        private func timelineRecord(for line: Line) -> TimelineMessageRecordFfi {
            let replyTarget = line.replyTo.flatMap { self.line($0) }
            var record = timelineMessage(
                id: messageId(line.key),
                // Relay-confirmed: an own row without a source id reads as an unconfirmed send.
                sourceMessageIdHex: "\(messageId(line.key))-source",
                direction: line.sender == chat.viewer ? "outbound" : "inbound",
                groupIdHex: chat.id,
                sender: line.sender?.id ?? "",
                plaintext: plaintext(for: line),
                kind: kind(for: line),
                recordedAt: line.at,
                media: mediaReferences(for: line),
                groupSystem: line.system.map(groupSystemEvent(for:)),
                replyToMessageIdHex: replyTarget.map { messageId($0.key) },
                replyPreview: replyTarget.map { target in
                    TimelineReplyPreviewFfi(
                        messageIdHex: messageId(target.key),
                        sender: target.sender?.id ?? "",
                        plaintext: plaintext(for: target),
                        contentTokens: contentTokens(for: target),
                        kind: kind(for: target),
                        mediaJson: nil,
                        media: mediaReferences(for: target),
                        deleted: target.deletedByAdmin,
                        invalidationStatus: nil
                    )
                },
                contentTokens: contentTokens(for: line),
                deleted: line.deletedByAdmin
            )
            record.poll = line.poll
            if line.deletedByAdmin {
                record.deletionSource = .admin
            }
            if let editedAt = line.editedAt {
                record.edit = TimelineEditSummaryFfi(
                    editCount: 1,
                    latestEditMessageIdHex: "\(messageId(line.key))-edit",
                    editedAt: editedAt
                )
            }
            if chat.disappearingSeconds > 0 {
                record.retentionSeconds = chat.disappearingSeconds
                record.retentionExpiresAt = line.at + chat.disappearingSeconds
            }
            return record
        }

        private func kind(for line: Line) -> UInt64 {
            if line.system != nil { return 1210 }
            if line.poll != nil { return 1068 }
            return 9
        }

        private func plaintext(for line: Line) -> String {
            guard let mention = line.mention else { return line.text }
            return "@\(mention.npub) \(line.text)"
        }

        /// The core's Markdown parse, which the fake's `parseMarkdown` doesn't produce: needed only
        /// where a row carries a mention, since a plain row renders from its plaintext.
        private func contentTokens(for line: Line) -> MarkdownDocumentFfi {
            guard let mention = line.mention else { return emptyMarkdownDocument() }
            return MarkdownDocumentFfi(
                blocks: [
                    .paragraph(inlines: [
                        .nostrMention(entity: MarkdownNostrEntityFfi(hrp: .npub, bech32: mention.npub)),
                        .text(content: " \(line.text)"),
                    ])
                ],
                truncated: false
            )
        }

        private func groupSystemEvent(for event: SystemEvent) -> GroupSystemEventFfi {
            GroupSystemEventFfi(
                provenance: .authenticatedGroupState,
                actorDisplayName: event.actor?.name,
                subjectDisplayName: event.subject?.name,
                systemType: event.type,
                text: event.text,
                actorAccountIdHex: event.actor?.id,
                subjectAccountIdHex: event.subject?.id,
                name: nil,
                oldName: nil,
                oldRetentionSeconds: event.newRetentionSeconds.map { _ in 0 },
                newRetentionSeconds: event.newRetentionSeconds
            )
        }

        private func reactions(for line: Line) -> ConversationReactionsFfi {
            let items = line.reactions.enumerated().map { offset, reaction in
                ConversationReactionFfi(
                    emoji: reaction.emoji,
                    count: UInt64(reaction.people.count),
                    reactors: reaction.people.map(\.id),
                    viewerReacted: reaction.people.contains(chat.viewer),
                    reactionMessageIdHex: "\(messageId(line.key))-reaction-\(offset)"
                )
            }
            return ConversationReactionsFfi(
                totalCount: items.reduce(0) { $0 + $1.count },
                totalKinds: UInt64(items.count),
                items: items,
                omittedKinds: 0
            )
        }

        // MARK: Media

        private func mediaReferences(for line: Line) -> [MediaAttachmentReferenceFfi] {
            line.attachments.enumerated().map { offset, asset in
                let seed = "\(messageId(line.key))-\(offset)"
                return MediaAttachmentReferenceFfi(
                    locators: [MediaLocatorFfi(kind: "blossom", value: "https://fixture.invalid/\(seed)")],
                    ciphertextSha256: Self.hex(seed, length: 64),
                    // The digest of the bytes the runtime serves: the media cache keeps only bytes
                    // that match their reference.
                    plaintextSha256: asset.digest,
                    nonceHex: Self.hex("nonce-\(seed)", length: 24),
                    fileName: asset.fileName,
                    mediaType: asset.mediaType,
                    version: .v1,
                    sourceEpoch: 1,
                    dim: asset.dim,
                    thumbhash: nil
                )
            }
        }

        /// Every line as timeline records, oldest first, so the sidebar's message search (which pages
        /// `timelineMessages` per chat) finds them, as it would in a real account.
        var timelinePage: TimelinePageFfi {
            TimelinePageFfi(
                messages: lines.sorted { $0.at < $1.at }.map(timelineRecord(for:)),
                hasMoreBefore: false,
                hasMoreAfter: false
            )
        }

        /// Serves every attachment through the runtime, so the transcript and Shared Media load them
        /// on the same download path a real attachment takes.
        func installMedia(in runtime: FakeMarmotRuntime) {
            // Chat Info's Shared Media reads the attachment history and retained bytes, not the
            // media records, so each attachment is installed there too, already downloaded.
            var retained: [(entry: AttachmentEntryFfi, bytes: Data)] = []
            for line in lines where !line.attachments.isEmpty {
                let record = timelineRecord(for: line)
                for case .accepted(let index, let reference) in record.media {
                    let asset = line.attachments[Int(index)]
                    if !line.deletedByAdmin {
                        let entry = AttachmentEntryFfi(
                            messageIdHex: record.messageIdHex,
                            sourceMessageIdHex: record.sourceMessageIdHex ?? record.messageIdHex,
                            sender: record.sender,
                            timelineAt: record.timelineAt,
                            receivedAt: record.receivedAt,
                            sourceEpoch: reference.sourceEpoch,
                            category: asset.isImage ? .image : .file,
                            role: .shared,
                            attachment: .accepted(attachmentIndex: index, reference: reference)
                        )
                        retained.append((entry: entry, bytes: asset.data))
                    }
                    runtime.installMediaRecord(
                        MediaRecordFfi(
                            messageIdHex: record.messageIdHex,
                            attachmentIndex: index,
                            direction: record.direction,
                            groupIdHex: chat.id,
                            sender: record.sender,
                            reference: reference,
                            caption: line.text.isEmpty ? nil : line.text,
                            recordedAt: record.timelineAt,
                            receivedAt: record.receivedAt
                        ),
                        download: MediaDownloadResultFfi(
                            plaintext: asset.data,
                            fileName: asset.fileName,
                            mediaType: asset.mediaType,
                            sizeBytes: UInt64(asset.data.count)
                        )
                    )
                }
            }
            runtime.installRetainedAttachments(retained, groupIdHex: chat.id)
        }

        private static func hex(_ seed: String, length: Int) -> String {
            let digest = SHA256.hash(data: Data(seed.utf8)).map { String(format: "%02x", $0) }.joined()
            return String(digest.prefix(length))
        }
    }

    // MARK: - Attachments

    /// The demo's attachments, drawn in code so the repository carries no binary assets.
    private enum ShowcaseAsset {
        case wideMap
        case footbridgeDetail
        case oldMap
        case itinerary

        var fileName: String {
            switch self {
            case .wideMap: "East Trail Map.png"
            case .footbridgeDetail: "Footbridge Detail.png"
            case .oldMap: "Map.png"
            case .itinerary: "Sunday Itinerary.pdf"
            }
        }

        var mediaType: String { isImage ? "image/png" : "application/pdf" }

        var isImage: Bool { self != .itinerary }

        var dim: String? { isImage ? "960x640" : nil }

        var data: Data {
            switch self {
            case .wideMap: Self.wideMapData
            case .footbridgeDetail: Self.footbridgeDetailData
            case .oldMap: Self.oldMapData
            case .itinerary: Self.itineraryData
            }
        }

        var digest: String { MessageMediaDiskCacheKey.plaintextDigest(for: data) }

        private static let wideMapData = TrailMapPainter(palette: .fresh, zoom: 1).png()
        private static let footbridgeDetailData = TrailMapPainter(palette: .fresh, zoom: 2.2).png()
        private static let oldMapData = TrailMapPainter(palette: .aged, zoom: 1).png()
        private static let itineraryData = ItineraryDocument.pdf()
    }

    /// A stylised trail map: a river, a dashed trail crossing it on a footbridge, and red markers.
    private struct TrailMapPainter {
        struct Palette {
            let ground: CGColor
            let patch: CGColor
            let riverBank: CGColor
            let river: CGColor
            let trail: CGColor
            let bridge: CGColor
            let marker: CGColor

            static let fresh = Palette(
                ground: CGColor(srgbRed: 0.87, green: 0.91, blue: 0.79, alpha: 1),
                patch: CGColor(srgbRed: 0.82, green: 0.87, blue: 0.73, alpha: 1),
                riverBank: CGColor(srgbRed: 0.62, green: 0.75, blue: 0.80, alpha: 1),
                river: CGColor(srgbRed: 0.42, green: 0.62, blue: 0.76, alpha: 1),
                trail: CGColor(srgbRed: 0.55, green: 0.35, blue: 0.20, alpha: 1),
                bridge: CGColor(srgbRed: 0.47, green: 0.31, blue: 0.18, alpha: 1),
                marker: CGColor(srgbRed: 0.69, green: 0.18, blue: 0.16, alpha: 1)
            )
            static let aged = Palette(
                ground: CGColor(srgbRed: 0.93, green: 0.88, blue: 0.76, alpha: 1),
                patch: CGColor(srgbRed: 0.89, green: 0.83, blue: 0.69, alpha: 1),
                riverBank: CGColor(srgbRed: 0.70, green: 0.74, blue: 0.70, alpha: 1),
                river: CGColor(srgbRed: 0.52, green: 0.62, blue: 0.64, alpha: 1),
                trail: CGColor(srgbRed: 0.45, green: 0.32, blue: 0.22, alpha: 1),
                bridge: CGColor(srgbRed: 0.40, green: 0.28, blue: 0.18, alpha: 1),
                marker: CGColor(srgbRed: 0.66, green: 0.20, blue: 0.16, alpha: 1)
            )
        }

        let palette: Palette
        let zoom: CGFloat
        let width = 960
        let height = 640

        func png() -> Data {
            guard
                let context = CGContext(
                    data: nil,
                    width: width,
                    height: height,
                    bitsPerComponent: 8,
                    bytesPerRow: 0,
                    space: CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB(),
                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
                )
            else { return Data() }
            draw(in: context)
            guard let image = context.makeImage(),
                let png = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])
            else { return Data() }
            return png
        }

        private func draw(in context: CGContext) {
            let w = CGFloat(width)
            let h = CGFloat(height)
            context.setFillColor(palette.ground)
            context.fill(CGRect(x: 0, y: 0, width: w, height: h))

            // Zoom about the footbridge, which sits in the middle.
            context.translateBy(x: w / 2, y: h / 2)
            context.scaleBy(x: zoom, y: zoom)
            context.translateBy(x: -w / 2, y: -h / 2)

            context.setFillColor(palette.patch)
            let tile: CGFloat = 120
            for row in -2...8 {
                for column in -2...10 where (row + column).isMultiple(of: 2) {
                    let center = CGPoint(x: CGFloat(column) * tile, y: CGFloat(row) * tile)
                    let diamond = CGMutablePath()
                    diamond.move(to: CGPoint(x: center.x, y: center.y - tile / 2))
                    diamond.addLine(to: CGPoint(x: center.x + tile / 2, y: center.y))
                    diamond.addLine(to: CGPoint(x: center.x, y: center.y + tile / 2))
                    diamond.addLine(to: CGPoint(x: center.x - tile / 2, y: center.y))
                    diamond.closeSubpath()
                    context.addPath(diamond)
                }
            }
            context.fillPath()

            let river = CGMutablePath()
            river.move(to: CGPoint(x: 0.72 * w, y: h + 40))
            river.addCurve(
                to: CGPoint(x: 0.5 * w, y: 0.5 * h),
                control1: CGPoint(x: 0.30 * w, y: 0.85 * h),
                control2: CGPoint(x: 0.66 * w, y: 0.62 * h)
            )
            river.addCurve(
                to: CGPoint(x: 0.34 * w, y: -40),
                control1: CGPoint(x: 0.34 * w, y: 0.38 * h),
                control2: CGPoint(x: 0.66 * w, y: 0.14 * h)
            )
            context.setLineCap(.round)
            context.addPath(river)
            context.setStrokeColor(palette.riverBank)
            context.setLineWidth(96)
            context.strokePath()
            context.addPath(river)
            context.setStrokeColor(palette.river)
            context.setLineWidth(78)
            context.strokePath()

            let trail = CGMutablePath()
            trail.move(to: CGPoint(x: 0.16 * w, y: h + 20))
            trail.addCurve(
                to: CGPoint(x: 0.5 * w, y: 0.5 * h),
                control1: CGPoint(x: 0.04 * w, y: 0.70 * h),
                control2: CGPoint(x: 0.30 * w, y: 0.50 * h)
            )
            trail.addCurve(
                to: CGPoint(x: 0.80 * w, y: -20),
                control1: CGPoint(x: 0.72 * w, y: 0.50 * h),
                control2: CGPoint(x: 0.94 * w, y: 0.28 * h)
            )
            context.addPath(trail)
            context.setStrokeColor(palette.trail)
            context.setLineWidth(12)
            context.setLineDash(phase: 0, lengths: [20, 12])
            context.strokePath()
            context.setLineDash(phase: 0, lengths: [])

            context.saveGState()
            context.translateBy(x: 0.5 * w, y: 0.5 * h)
            context.rotate(by: -0.08)
            context.setFillColor(palette.bridge)
            context.fill(CGRect(x: -96, y: -14, width: 192, height: 28))
            context.restoreGState()

            context.setFillColor(palette.marker)
            for point in [CGPoint(x: 0.33 * w, y: 0.84 * h), CGPoint(x: 0.47 * w, y: 0.5 * h)] {
                context.fillEllipse(in: CGRect(x: point.x - 15, y: point.y - 15, width: 30, height: 30))
            }
            context.fillEllipse(in: CGRect(x: 0.62 * w - 15, y: 0.2 * h - 15, width: 30, height: 30))
        }
    }

    /// A one-page "Sunday Itinerary.pdf".
    private enum ItineraryDocument {
        static func pdf() -> Data {
            let data = NSMutableData()
            var mediaBox = CGRect(x: 0, y: 0, width: 612, height: 792)
            guard let consumer = CGDataConsumer(data: data as CFMutableData),
                let context = CGContext(consumer: consumer, mediaBox: &mediaBox, nil)
            else { return Data() }
            context.beginPDFPage(nil)
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
            let title: [NSAttributedString.Key: Any] = [.font: NSFont.boldSystemFont(ofSize: 26)]
            let body: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 14)]
            ("Sunday Itinerary" as NSString).draw(at: NSPoint(x: 72, y: 700), withAttributes: title)
            let lines = [
                "8:15  Meet at the north entrance, by the bike racks",
                "8:30  River loop, clockwise",
                "9:10  East footbridge",
                "9:40  Overlook: group photo",
                "10:15  Café, or cut across at the stone steps if the path is muddy",
                "",
                "Bring: water, a paper map, gloves for the cleanup.",
            ]
            for (offset, line) in lines.enumerated() {
                (line as NSString).draw(at: NSPoint(x: 72, y: 650 - CGFloat(offset) * 24), withAttributes: body)
            }
            NSGraphicsContext.restoreGraphicsState()
            context.endPDFPage()
            context.closePDF()
            return data as Data
        }
    }
#endif
