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
                screen(
                    "repeated requests", "Two or more requests in an hour went unanswered.",
                    DebugLinkingScenario(surface: .sidebar, unansweredRequests: 3)),
                screen(
                    "request for another profile", "Review would switch to that profile.",
                    DebugLinkingScenario(
                        surface: .sidebar,
                        otherProfileRequests: [
                            .init(accountIdHex: DebugFixtures.otherAccountIdHex, profileName: "Bob")
                        ]
                    )),
                screen(
                    "repeated requests for another profile", "Someone keeps asking there.",
                    DebugLinkingScenario(
                        surface: .sidebar,
                        otherProfileRequests: [
                            .init(
                                accountIdHex: DebugFixtures.otherAccountIdHex, profileName: "Bob",
                                hasRepeatedRequests: true)
                        ]
                    )),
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
                    "after linking, some left behind", "All that could arrive did.",
                    progress(DebugFixtures.thisSlot, onNewDevice: true, remaining: 0, closed: 3)),
            ]
        }

        private static func sidebar(
            _ title: String, _ note: String,
            report: @escaping @MainActor (FakeDeviceLinkingState) -> Void
        ) -> DebugScreen {
            screen(title, note, DebugLinkingScenario(surface: .sidebar, report: report))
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
                    progress(DebugFixtures.thisSlot, onNewDevice: true, remaining: 0, closed: 9)),
                emptyChats(
                    "adding chats turned off", "“Add to all my chats” is off for this Mac.", nil,
                    addToAllChats: false),
                receiving("earlier messages arriving", "Shown over the composer.", retrying: false),
                receiving("still trying", "The other device went away.", retrying: true),
                DebugScreen("end of synced history", "A named device, an unnamed one, and a backup.") {
                    VStack(spacing: 24) {
                        ImportedHistoryDivider(
                            source: .device(slotIdHex: DebugFixtures.phoneSlot, label: ""), deviceName: "Alice’s iPhone"
                        )
                        ImportedHistoryDivider(
                            source: .device(slotIdHex: DebugFixtures.phoneSlot, label: ""), deviceName: nil)
                        ImportedHistoryDivider(source: .backup, deviceName: nil)
                    }
                    .padding(28)
                    .frame(width: 520)
                    .background(.background)
                },
            ]
        }

        private static func emptyChats(
            _ title: String, _ note: String, _ progress: LinkChatProgressFfi?,
            addToAllChats: Bool = true
        ) -> DebugScreen {
            screen(
                title, note,
                DebugLinkingScenario(
                    surface: .emptyChats,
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
            screen(
                title, note,
                DebugLinkingScenario(
                    surface: .chatNotice,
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
                DebugScreen(title, "The Linked devices line in a group’s Chat Info.") {
                    Form {
                        GroupLinkedDevicesStatusSection(
                            model: .preview(
                                activation, ownAccount: ownBlock,
                                blockingAccounts: ownBlock.map {
                                    [AccountDevicesBlockerFfi(accountIdHex: DebugFixtures.accountIdHex, block: $0)]
                                } ?? []))
                    }
                    .formStyle(.grouped)
                    .frame(width: 440, height: 320)
                }
            }
        }

        // MARK: - Alerts

        static var alerts: [DebugScreen] {
            [
                DebugScreen("this Mac was unlinked", "Another device removed this Mac.") {
                    DebugUnlinkedAlertStage()
                },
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

        private static func wipe(
            _ title: String, _ note: String,
            change: @escaping @MainActor (inout WipeOutcomeFfi) -> Void
        ) -> DebugScreen {
            DebugScreen(title, note) {
                var outcome = WipeOutcomeFfi(
                    groupsLeft: 0, groupLeaveFailures: [], keyPackagesDeleted: 0, keyPackageFailures: [],
                    localCleanup: LocalCleanupReportFfi(completed: true, reason: nil), groupsLeftToSiblings: 0,
                    siblingsNotReached: false)
                change(&outcome)
                return DebugWipeReportStage(outcome: outcome)
            }
        }
    }

    // MARK: - Stages

    private struct DebugUnlinkedAlertStage: View {
        @State private var monitor = DeviceUnlinkMonitor()

        var body: some View {
            DebugEndCard(title: "The alert is closed")
                .deviceUnlinkAlert(
                    monitor, accountName: { _ in DebugFixtures.profileName }, onRemove: { _ in }, onLater: { _ in }
                )
                .onAppear {
                    monitor.receive(
                        DeviceUnlinkMonitor.Notice(
                            accountIdHex: DebugFixtures.accountIdHex, accountLabel: DebugFixtures.account.label))
                }
        }
    }

    private struct DebugWipeReportStage: View {
        let outcome: WipeOutcomeFfi
        @State private var session = SessionState()

        var body: some View {
            DebugEndCard(title: "The alert is closed")
                .accountWipeReportAlert(session)
                .onAppear { session.reportWipe(outcome) }
        }
    }
#endif
