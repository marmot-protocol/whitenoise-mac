// coverage:ignore-file
//
//  DebugChatInfoPart+Actions.swift
//
//  Chat Info for people and groups in Debug Screens.
//
#if DEBUG
    import SwiftUI
    import MarmotKit
    extension DebugChatInfoPart {
        static let crowd = group(Person.crowd(49))
        static func followRead(failed: Bool) -> @MainActor (DebugApp) async -> Void {
            { app in
                let w = app.workspace
                w.followStateByAccountIdHex.removeAll()
                w.hasCompleteFollowList = false
                w.followStatusContactIdHex = Person.carol.id
                w.isLoadingFollowStatus = !failed
                w.followStatusReadFailed = failed
            }
        }
        static func reports(_ more: Bool) -> @MainActor (DebugApp) -> Void {
            { app in
                app.runtime.contentReportPage = ContentReportPageFfi(
                    reports: [Person.dan, Person.erin].enumerated().map { index, person in
                        ContentReportFfi(
                            reportIdHex: person.id, messageIdHex: DebugChat.id(index + 30),
                            messageAuthor: Person.carol.id, reporter: person.id, reason: .spam, explanation: "",
                            reportedAt: DebugFixtures.minutesAgo(12), dismissed: false)
                    }, nextCursor: more ? "more" : nil)
            }
        }
        static func hasReports(_ app: DebugApp) -> Bool {
            app.session.accountScope?.safetyModel(groupIdHex: id).reports.count == 2
        }
        static func reporting(_ app: DebugApp) { app.runtime.isModerationReportingAvailable = true }
        static func mutate(_ block: Bool) -> @MainActor (DebugApp) async -> Void {
            { app in
                holdAction(app)
                await app.session.accountScope?.blockedUsers.setBlocked(block, accountID: Person.carol.id)
            }
        }
        static func blockError(_ app: DebugApp) async {
            app.runtime.blockUserError = MarmotKitError.BlockPublicationUncertain
            await app.session.accountScope?.blockedUsers.setBlocked(true, accountID: Person.carol.id)
        }
        static func waiting(_ app: DebugApp) -> Bool { app.runtime.chatInfoActionGate.didReach }
        static func editTimer(_ app: DebugApp) async {
            let workspace = app.workspace
            let model = app.session.accountScope?.selectedConversationModel
            let timer = ChatInfoTimerAction(
                workspace: workspace, session: app.session, accountID: workspace.activeAccountId,
                groupID: id, capabilities: { model?.snapshot?.header.capabilities })
            await app.wait { timer.canSet && app.durationPanelAnchor.view?.window != nil }
            // The panel takes its position once, after the inspector has slid into place.
            try? await Task.sleep(for: .milliseconds(500))
            guard !Task.isCancelled, timer.canSet,
                let seconds = workspace.groupDetailsSnapshot?.disappearingMessageSecs
            else { return }
            app.durationPanel.openCustomDuration(
                below: app.durationPanelAnchor.view, locale: workspace.preferredLocale, currentSeconds: seconds,
                timer: timer)
        }
        private static func timerLabel(_ seconds: UInt64) -> String {
            String(
                format: L10n.string("Disappearing messages: %@"),
                DisappearingCustomDurationUnit.durationLabel(seconds: seconds))
        }
        private static var allMembers: String { L10n.plural("See all %lld members", Int64(50)) }

        static let quick = DebugSection(
            "Chat Info Actions",
            [
                info(
                    "muted with a timer", "Messages disappear after a day and notifications are muted.",
                    club.with {
                        $0.isMuted = true
                        $0.changeGroup = { $0.disappearingMessageSecs = 86400 }
                    }, see: ["Unmute", timerLabel(86400)]),
                info(
                    "custom timer", "The group chose a duration outside the usual choices.",
                    club.with { $0.changeGroup = { $0.disappearingMessageSecs = 5400 } },
                    see: [timerLabel(5400)]),
                info(
                    "choose a custom timer", "You opened Custom to choose when messages disappear.",
                    club.with { $0.changeGroup = { $0.disappearingMessageSecs = 5400 } },
                    act: editTimer, check: { $0.durationPanel.isOpen && $0.shows("Set") }),
                info(
                    "timer off", "An admin can turn on disappearing messages here.",
                    club.with { $0.changeGroup = { $0.disappearingMessageSecs = 0 } },
                    check: { $0.workspace.groupDetailsSnapshot?.disappearingMessageSecs == 0 }
                ),
                info(
                    "following", "You already follow Carol.", direct(),
                    act: { $0.workspace.followStateByAccountIdHex[Person.carol.id] = true },
                    check: { $0.workspace.followStateByAccountIdHex[Person.carol.id] == true }),
                info(
                    "checking follow status", "The follow list hasn’t loaded yet.", direct(),
                    act: followRead(failed: false), check: { $0.workspace.isLoadingFollowStatus }),
                info(
                    "following in progress", "Your follow request is still being saved.", direct(),
                    act: { $0.workspace.isTogglingFollow = true }, check: { $0.workspace.isTogglingFollow }),
                info(
                    "follow unavailable", "The follow list couldn’t be read.", direct(), act: followRead(failed: true),
                    check: { $0.workspace.followStatusReadFailed }),
                info(
                    "muting", "Notification settings are being saved.",
                    act: { $0.workspace.mutatingChatPreferenceIds.insert(id) },
                    check: { $0.workspace.mutatingChatPreferenceIds.contains(id) }),
                info(
                    "archive chat", "You chose to archive this chat.", direct(), act: press("Archive Chat…"),
                    place: .sheet, check: showing("Archive Chat")),
                info(
                    "restore chat", "You chose to restore this chat.", direct().with { $0.isArchived = true },
                    act: press("Unarchive Chat…"), place: .sheet, check: showing("Unarchive Chat")),
                info(
                    "archive group", "You chose to archive this group.", club, act: press("Archive Group…"),
                    place: .sheet, check: showing("Archive Group")),
                info(
                    "restore group", "You chose to restore this group.", club.with { $0.isArchived = true },
                    act: press("Unarchive Group…"), place: .sheet, check: showing("Unarchive Group")),
                info(
                    "archived", "This group is already in the archive.", club.with { $0.isArchived = true },
                    see: ["Unarchive Group…"]),
                info(
                    "archiving", "The group is moving into the archive.", act: { $0.workspace.isArchivingGroup = true },
                    check: { $0.workspace.isArchivingGroup }),
            ])
        static let members = DebugSection(
            "Group Member List",
            [
                info(
                    "mixed roster", "A local profile, a nickname and a long admin name share a small group.",
                    group([bob, .carol, .longName, .nameless]).with { $0.admins = [.longName] }, local: true,
                    prepare: { $0.runtime.groupDetailsById[id]?.members[1].local = true },
                    act: {
                        await $0.scrollChatInfo(by: 320)
                        $0.workspace.setContactNickname("Caz", forContactAccountIdHex: Person.carol.id)
                    }, see: ["Bob", "Caz", "npub10dd00dd00dd0", "Maximiliana Theodora"]),
                info(
                    "fifty members", "The list starts with only the first few people.", crowd,
                    act: { await $0.scrollChatInfo(by: 320) }, check: showing(allMembers)),
                info(
                    "everyone", "You expanded the list to see the whole group.", crowd,
                    act: { app in
                        await app.press(allMembers)
                        await app.scrollChatInfo(by: 350)
                    }, check: { $0.hasLoadedChat && !$0.shows(allMembers) && $0.shows("Search members") }),
                info(
                    "matching names", "Search narrows the list to a few names.", crowd,
                    prepare: { $0.initialMemberSearch = "Ada" },
                    check: { $0.shows("Ada") && !$0.shows(allMembers) && $0.shows("Ada B.") }),
                info(
                    "no matches", "Nobody has this name.", crowd, prepare: { $0.initialMemberSearch = "Zelda" },
                    check: showing("No members match your search.")),
                info(
                    "empty roster", "The group returned no members.",
                    prepare: { $0.runtime.groupDetailsById[id]?.members = [] },
                    check: { $0.workspace.groupDetailsSnapshot?.members.isEmpty == true }),
                info(
                    "changing a role", "Carol’s role is being updated.",
                    act: { app in
                        app.workspace.mutatingGroupMemberId = Person.carol.id
                        await app.scrollChatInfo(by: 280)
                    }, check: { $0.workspace.mutatingGroupMemberId != nil }),
                info(
                    "remove a member", "You chose to remove Carol from the group.",
                    act: { app in
                        await profile()(app)
                        await app.press("Remove from Group…")
                    }, place: .sheet, check: showing("Remove from Group")),
                info(
                    "open reports", "Two reports need attention.", bottom: true, prepare: reports(false),
                    check: { hasReports($0) }),
                info(
                    "more reports", "There are more reports on the next page.", bottom: true, prepare: reports(true),
                    check: { hasReports($0) }),
            ])
        private static let retryBlocking = info(
            "retry blocking", "The change couldn’t be confirmed.", direct(), bottom: true,
            act: { app in
                await blockError(app)
                await app.scrollChatInfo(by: 160)
            }, check: { $0.session.accountScope?.blockedUsers.uncertainIntent != nil })

        static let blocking = DebugSection(
            "Chat Info Blocking",
            [
                info(
                    "block and report", "You can also send a report when blocking Carol.", direct(), bottom: true,
                    prepare: { reporting($0) }, act: press("Block User…"), place: .sheet,
                    check: showing("Block and Report")),
                info(
                    "block only", "Reporting isn’t available for this account.", direct(), bottom: true,
                    prepare: { $0.runtime.isModerationReportingAvailable = false }, act: press("Block User…"),
                    place: .sheet, check: showing("Block User")),
                info(
                    "unblock", "You chose to unblock Carol.", direct(), bottom: true, prepare: { block($0) },
                    act: press("Unblock User…"), place: .sheet, check: showing("Unblock User")),
                info(
                    "blocking", "The block is being saved.", direct(), bottom: true, act: mutate(true),
                    check: { waiting($0) }),
                info(
                    "unblocking", "Carol is being removed from the block list.", direct(), bottom: true,
                    prepare: { block($0) }, act: mutate(false), check: { waiting($0) }),
                info(
                    "loading block list", "Blocking waits until the list is available.", direct(), bottom: true,
                    prepare: { app in
                        let gate = app.holdRead()
                        app.runtime.subscribeBlockedUsersHandler = { _ in
                            gate.passIfArmed()
                            return FakeBlockListSubscription(initial: .init(revision: 0, users: []), updates: [])
                        }
                    }, check: { blockList($0) { !$0.isLoaded && $0.error == nil } }),
                info(
                    "couldn’t load block list", "Blocking stays off until the list loads.", direct(), bottom: true,
                    prepare: {
                        $0.runtime.subscribeBlockedUsersHandler = { _ in throw MarmotKitError.TransportClosed }
                    }, check: { blockList($0) { !$0.isLoaded && $0.error != nil } }),
                retryBlocking,
                retryBlocking.askingAgain(
                    "retrying the block", "Retry was pressed and the earlier error is still there.",
                    asking: { app in
                        holdAction(app)
                        await app.pressDetailsButton(containing: "Retry")
                    }, isAsking: { waiting($0) }),
                info(
                    "report submitted", "Your report was sent.", direct(), prepare: { reporting($0) },
                    act: { app in
                        await app.session.accountScope?.moderationReporter.block(
                            accountIdHex: Person.carol.id, reporting: true)
                    }, check: { $0.session.accountScope?.moderationReporter.notice != nil }),
                info(
                    "block failed", "Carol couldn’t be blocked.", direct(), prepare: { reporting($0) },
                    act: { app in
                        app.runtime.blockUserError = MarmotKitError.TransportClosed
                        await app.session.accountScope?.moderationReporter.block(
                            accountIdHex: Person.carol.id, reporting: true)
                    }, check: { $0.session.accountScope?.moderationReporter.notice != nil }),
                info(
                    "report failed", "Carol was blocked but the report failed.", direct(), prepare: { reporting($0) },
                    act: { app in
                        app.runtime.moderationReportError = MarmotKitError.TransportClosed
                        await app.session.accountScope?.moderationReporter.block(
                            accountIdHex: Person.carol.id, reporting: true)
                    }, check: { $0.session.accountScope?.moderationReporter.notice != nil }),
            ])

        private static func blockList(_ app: DebugApp, _ isInState: (BlockedUsersViewModel) -> Bool) -> Bool {
            app.session.accountScope.map { isInState($0.blockedUsers) } ?? false
        }
    }
#endif
