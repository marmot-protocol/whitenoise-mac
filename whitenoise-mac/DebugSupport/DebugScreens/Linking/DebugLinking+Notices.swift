// coverage:ignore-file
//
//  DebugLinking+Notices.swift
//
//  What device linking says outside its own sheets: above the chat list, in the chat pane, in Chat
//  Info, and in alerts.
//

#if DEBUG
    import MarmotKit
    import SwiftUI

    extension DebugLinking {
        // MARK: - Sidebar

        static var sidebarNotices: [DebugScreen] {
            [
                sidebar("device wants to link", "Review opens the request.") {
                    $0.devices = [DebugFixtures.thisMac()]
                    $0.snapshot.prompts = [DebugFixtures.prompt(.comparing(code: DebugFixtures.code))]
                }
                .council("notice-device"),
                DebugScreen(
                    "repeated requests", "Two or more requests in an hour went unanswered.",
                    scenario(unansweredRequests: 3)),
                DebugScreen(
                    "request for another profile", "Review switches to that profile and opens the request.",
                    requestForOtherProfile()),
                DebugScreen(
                    "repeated requests for another profile", "Someone keeps asking there.",
                    requestForOtherProfile(isRepeated: true)),
                stacked,
                sidebar("device just linked", "Shown for three days, or until dismissed.") {
                    $0.devices = [DebugFixtures.thisMac(), DebugFixtures.phone(linkedDaysAgo: 0.1)]
                },
                sidebar("new sign-in to review", "Nobody recognizes it yet.") {
                    $0.devices = [DebugFixtures.thisMac(), DebugFixtures.phone()]
                    $0.signIns = [DebugFixtures.signIn()]
                },
                sidebar("key may be stolen", "A refused sign-in, or a key not from here.") {
                    $0.compromiseItems = [DebugFixtures.compromise(.rejectedSignIn)]
                },
                sidebar("device list stuck", "It needs a reset.") {
                    $0.snapshot.deviceGroupStalled = true
                },
                sidebar("key refresh late", "The other devices couldn’t sync this Mac’s key.") {
                    $0.keyPackageRefreshOverdue = true
                },
                sidebar("several warnings at once", "They share one notice.") {
                    $0.devices = [DebugFixtures.thisMac(), DebugFixtures.phone()]
                    $0.compromiseItems = [
                        DebugFixtures.compromise(.rejectedSignIn), DebugFixtures.compromise(.foreignOwnSlotKeyPackage),
                    ]
                    $0.signIns = [DebugFixtures.signIn()]
                    $0.snapshot.deviceGroupStalled = true
                    $0.keyPackageRefreshOverdue = true
                },
                afterLinking("after linking this Mac", "No numbers from the other device yet.", nil),
                afterLinking(
                    "after linking, chats arriving", "Some have arrived, some can’t.",
                    progress(DebugFixtures.thisSlot, onNewDevice: true, remaining: 4, closed: 3)),
                afterLinking(
                    "chats arriving, none left behind", "All the chats can be added to this Mac.",
                    progress(DebugFixtures.thisSlot, onNewDevice: true)
                )
                .shows { $0.session.accountScope?.deviceLinking.newDeviceChatProgress?.remaining == 4 },
                afterLinking(
                    "after linking, some left behind", "All that could arrive did.",
                    progress(DebugFixtures.thisSlot, onNewDevice: true, remaining: 0, closed: 3)),
            ]
        }

        private static var stacked: DebugScreen {
            let third = DebugFixtures.thirdAccount
            var scene = requestForOtherProfile(isRepeated: true)
            scene.profiles = [DebugFixtures.account, DebugFixtures.otherAccount, third]
            let prepare = scene.prepare
            scene.prepare = { app in
                prepare(app)
                let state = app.runtime.deviceLinking
                state.devices = [DebugFixtures.thisMac(), DebugFixtures.phone(linkedDaysAgo: 0.1)]
                var request = DebugFixtures.prompt(.comparing(code: DebugFixtures.code), id: "new-laptop")
                request.slotIdHex = DebugFixtures.otherMacSlot
                state.snapshot.prompts = [request]
                state.snapshotsByAccountRef[third.label] = state.snapshot
                state.devicesByAccountRef[third.label] = [DebugFixtures.thisMac()]
            }
            return DebugScreen(
                "requests on three profiles", "A phone just linked and three profiles have new requests.", scene
            )
            .shows { app in
                guard let model = app.session.accountScope?.deviceLinking else { return false }
                return !model.recentlyLinkedDevices.isEmpty && model.firstAttentionPrompt != nil
                    && app.session.linkRequests.requests(
                        excluding: DebugFixtures.accountIdHex, accounts: app.workspace.accounts
                    ).count == 2
            }
        }

        private static func sidebar(
            _ title: String, _ note: String,
            report: @escaping @MainActor (FakeDeviceLinkingState) -> Void
        ) -> DebugScreen {
            DebugScreen(title, note, scenario(report: report))
        }

        private static func afterLinking(
            _ title: String, _ note: String, _ progress: LinkChatProgressFfi?
        ) -> DebugScreen {
            sidebar(title, note) {
                $0.devices = [DebugFixtures.thisMac(linkedIn: true), DebugFixtures.phone(isFounding: true)]
                $0.snapshot.chatProgress = progress.map { [$0] } ?? []
            }
        }

        // MARK: - Chats after linking

        static var chats: [DebugScreen] {
            [
                emptyChats(
                    "syncing chats", "This Mac was just linked and nothing has arrived yet.",
                    progress(DebugFixtures.thisSlot, onNewDevice: true, remaining: 12)),
                emptyChats(
                    "no synced chats yet", "The other device hasn’t said what it will send.", nil),
                emptyChats(
                    "nothing could be synced", "None of the chats support linked devices yet.",
                    progress(DebugFixtures.thisSlot, onNewDevice: true, total: 0, remaining: 0, closed: 9)),
                emptyChats(
                    "adding chats turned off", "“Add to all my chats” is off for this Mac.", nil,
                    addToAllChats: false),
                receiving("earlier messages arriving", "Shown over the composer.", retrying: false),
                receiving("still trying", "The other device went away.", retrying: true),
                DebugScreen(
                    "end of synced history", "A named device, an unnamed one, and a backup, up in the chat.",
                    importedHistory),
            ]
        }

        /// Lines drawn where messages that came from elsewhere end, so some are marked as such.
        private static var importedHistory: DebugScenario {
            var scenario = scenario(report: {
                $0.devices = [DebugFixtures.thisMac(linkedIn: true), DebugFixtures.phone(isFounding: true)]
            })
            let report = scenario.prepare
            scenario.prepare = { app in
                report(app)
                app.changeOpenConversation { snapshot in
                    for (index, slot) in [(0, DebugFixtures.phoneSlot), (2, DebugFixtures.otherMacSlot)] {
                        snapshot.messages[index].timeline.importedFrom = HistoryImportSourceFfi(
                            deviceSlotIdHex: slot, deviceLabel: "")
                        snapshot.messages[index].timeline.historyImportProvenance = .device(deviceSlotIdHex: slot)
                    }
                    snapshot.messages[4].timeline.historyImportProvenance = .backup(
                        source: BackupHistorySourceFfi(
                            recoveryPublicKeyHex: String(repeating: "8b", count: 32),
                            backupIdHex: String(repeating: "8c", count: 32),
                            headSha256Hex: String(repeating: "8d", count: 32), writtenAt: DebugFixtures.daysAgo(3)))
                }
            }
            return scenario
        }

        private static func emptyChats(
            _ title: String, _ note: String, _ progress: LinkChatProgressFfi?,
            addToAllChats: Bool = true
        ) -> DebugScreen {
            DebugScreen(
                title, note,
                scenario(
                    in: .noChats,
                    report: {
                        $0.devices = [
                            DebugFixtures.thisMac(linkedIn: true, addToAllChats: addToAllChats),
                            DebugFixtures.phone(isFounding: true),
                        ]
                        $0.snapshot.chatProgress = progress.map { [$0] } ?? []
                    }
                ))
        }

        private static func receiving(
            _ title: String, _ note: String, retrying: Bool
        ) -> DebugScreen {
            DebugScreen(
                title, note,
                scenario(
                    report: {
                        $0.historyImports = [
                            ChatHistoryImportFfi(
                                groupIdHex: DebugFixtures.groupIdHex, state: .receiving(retrying: retrying))
                        ]
                    }
                ))
        }

        // MARK: - Chat Info

        static var chatInfoDevices: [DebugScreen] {
            let states: [(String, AccountDevicesActivationFfi, AccountDevicesBlockFfi?)] = [
                ("on", .alreadyEnabled, nil),
                ("turning on, you’re an admin", .eligible, nil),
                ("turning on", .notAdmin, nil),
                ("chat is too old", .legacyGroup, nil),
                ("someone needs an update", .membersNeedUpdate, nil),
                ("you need an update", .membersNeedUpdate, .needsUpdate),
                ("a device needs replacing", .devicesNeedReplacement, .needsReplacement),
                ("too many devices", .deviceLimitExceeded, .deviceLimitExceeded),
            ]
            return states.map { title, activation, ownBlock in
                DebugScreen(
                    title, "The Linked devices line, near the end of a group’s Chat Info.",
                    DebugScenario(
                        prepare: { app in
                            // An admin is told who the chat waits on.
                            var blockers: [AccountDevicesBlockerFfi] = []
                            if let ownBlock {
                                blockers = [.init(accountIdHex: DebugFixtures.accountIdHex, block: ownBlock)]
                            } else if activation == .membersNeedUpdate {
                                blockers = [
                                    .init(accountIdHex: DebugChats.Person.carol.id, block: .needsUpdate),
                                    .init(accountIdHex: DebugChats.Person.dan.id, block: .needsReplacement),
                                ]
                            }
                            app.runtime.accountDevicesReadiness[DebugFixtures.groupIdHex] = AccountDevicesReadinessFfi(
                                activation: activation, ownAccount: ownBlock, blockingAccounts: blockers)
                            if activation == .notAdmin { DebugChats.makeCarolTheAdmin(on: app.runtime) }
                        },
                        act: { await $0.openChatInfo(scrollingToEnd: true) }
                    ))
            }
        }

        // MARK: - Alerts

        static var alerts: [DebugScreen] {
            [
                DebugScreen(
                    "erase with other devices", "The other devices keep the chats if this Mac’s data is erased.",
                    scenario(
                        in: .settings, report: { $0.devices = [DebugFixtures.thisMac(), DebugFixtures.phone()] },
                        act: { stage in
                            await stage.app.waitForDeviceRow()
                            guard let account = stage.app.workspace.activeAccount else { return }
                            stage.showInSettings(SignOutSheet(account: account))
                            await stage.app.pressOption(containing: "Erase data from this Mac")
                        })
                ).shows(in: .settingsSheet) {
                    $0.showsText(L10n.string(LinkedDeviceHandOff.note)) && $0.shows("Sign Out and Erase Data")
                },
                DebugScreen(
                    "this Mac was unlinked", "Another device removed this Mac.",
                    DebugScenario(start: .signedOut, profiles: [DebugFixtures.makeAccount(unlinked: true)])),
                DebugScreen(
                    "deleting a profile with other devices",
                    "They keep the chats. Sign Out in the sidebar says so too, once its option is on.",
                    deletingProfile),
                wipe("signed out, devices not told", "The other devices couldn’t be reached.") {
                    $0.siblingsNotReached = true
                },
                wipe("signed out, chats handed over", "The other devices finish the rest.") {
                    $0.groupsLeftToSiblings = 5
                },
                wipe("signed out, everything went wrong", "Every line it can show.") {
                    $0.siblingsNotReached = true
                    $0.groupsLeftToSiblings = 5
                    $0.groupLeaveFailures = [
                        GroupLeaveFailureFfi(groupIdHex: DebugFixtures.groupIdHex, reason: "debug")
                    ]
                    $0.keyPackageFailures = [RelayFailureFfi(eventIdHex: DebugFixtures.groupIdHex, reason: "debug")]
                    $0.localCleanup = LocalCleanupReportFfi(completed: false, reason: "debug")
                },
            ]
        }

        private static var deletingProfile: DebugScenario {
            var scenario = scenario(
                in: .settings, report: { $0.devices = [DebugFixtures.thisMac(), DebugFixtures.phone()] })
            scenario.settingsPage = .deleteProfile
            return scenario
        }

        private static func wipe(
            _ title: String, _ note: String,
            change: @escaping @MainActor (inout WipeOutcomeFfi) -> Void
        ) -> DebugScreen {
            DebugScreen(
                title, note,
                DebugScenario(
                    start: .signedOut,
                    act: { app in
                        var outcome = WipeOutcomeFfi(
                            groupsLeft: 0, groupLeaveFailures: [], keyPackagesDeleted: 0, keyPackageFailures: [],
                            localCleanup: LocalCleanupReportFfi(completed: true, reason: nil), groupsLeftToSiblings: 0,
                            siblingsNotReached: false)
                        change(&outcome)
                        app.session.reportWipe(outcome)
                    }
                ))
        }
    }
#endif
