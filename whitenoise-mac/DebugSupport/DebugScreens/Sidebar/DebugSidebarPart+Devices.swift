// coverage:ignore-file
//
//  DebugSidebarPart+Devices.swift
//
//  Empty lists after linking, and notices that share space with chats.
//

#if DEBUG
    import SwiftUI
    import MarmotKit

    extension DebugSidebarPart {
        static let empty = DebugSection(
            "First Chats on This Mac",
            [
                DebugScreen(
                    "no chats", "The first chat can be started from the main window.",
                    DebugScenario(start: .noChats, prepare: { $0.windowAppearsActive = true })
                ).shows { $0.session.accountScope?.chatListModel.hasNoChats == true && $0.windowAppearsActive == true },
                DebugScreen(
                    "inactive window", "Another window has the keyboard while there are no chats.",
                    DebugScenario(start: .noChats, prepare: { $0.windowAppearsActive = false })
                ).shows {
                    $0.session.accountScope?.chatListModel.hasNoChats == true && $0.windowAppearsActive == false
                },
                DebugScreen(
                    "starting a chat", "The first new chat is being written.",
                    DebugScenario(start: .noChats, act: { $0.workspace.showNewChat() })
                )
                .shows {
                    $0.workspace.isNewChatComposerVisible && $0.session.accountScope?.chatListModel.hasNoChats == true
                },
                linked(
                    "automatic sync off", "The other device won’t add this Mac to chats automatically.",
                    automatic: false),
                linked("waiting for chats", "This Mac has just linked and no chats have arrived."),
                linked("starting while waiting", "New Chat is open while this Mac waits for chats.", compose: true),
                linked("syncing chats", "The other device is adding this Mac to its chats.", remaining: 8),
                linked("older chats", "The remaining chats need people to update their apps.", remaining: 0, closed: 3),
            ])

        private static func linked(
            _ title: String, _ note: String, automatic: Bool = true, compose: Bool = false,
            remaining: UInt32? = nil, closed: UInt32 = 0
        ) -> DebugScreen {
            DebugScreen(
                title, note,
                DebugScenario(
                    start: .noChats,
                    prepare: { app in
                        installDevices(app, automatic: automatic)
                        if let remaining {
                            app.runtime.deviceLinking.snapshot.chatProgress = [
                                .init(
                                    slotIdHex: DebugChat.id(31),
                                    onNewDevice: true, total: remaining + closed, remaining: remaining, closed: closed)
                            ]
                        }
                    },
                    act: { app in
                        await app.session.accountScope?.deviceLinking.refreshAll()
                        if compose { app.workspace.showNewChat() }
                    })
            ).shows { app in
                guard let scope = app.session.accountScope else { return false }
                return scope.chatListModel.hasNoChats && scope.deviceLinking.linkedEmptyState != nil
                    && app.workspace.isNewChatComposerVisible == compose
                    && scope.deviceLinking.newDeviceChatProgress?.remaining == remaining
            }
        }

        private static func installDevices(_ app: DebugApp, automatic: Bool = true, count: Int = 2) {
            let names = ["Home phone", "Studio Mac", "Work phone", "Travel laptop", "Kitchen tablet", "Desk Mac"]
            app.runtime.deviceLinking.devices = (0..<count).map { index in
                let inactive = index > 2 && index.isMultiple(of: 4)
                return LinkedDeviceFfi(
                    slotIdHex: DebugChat.id(30 + index), isThisDevice: index == 1,
                    label: index < names.count ? names[index] : "Studio laptop \(index-4)",
                    client: "whitenoise", platform: index.isMultiple(of: 2) ? "ios" : "macos",
                    linkedAt: DebugFixtures.daysAgo(index == 1 ? 0.01 : Double(90 - index)),
                    linkedBySlotIdHex: index == 0 ? nil : DebugChat.id(30), status: inactive ? .inactive : .active,
                    addToAllChats: automatic, bringHistory: true, keepWhileInactive: false,
                    lastActiveAt: inactive ? DebugFixtures.daysAgo(36) : DebugFixtures.minutesAgo(Double(index + 1)),
                    inactive: inactive, removalPending: false)
            }
        }

        static let notices = DebugSection(
            "Chat List Notices",
            [
                DebugScreen(
                    "several notices",
                    "A newly linked Mac is catching up and has missing history and a device warning.",
                    history.preparing { app in
                        installDevices(app)
                        app.runtime.deviceLinking.snapshot.deviceGroupStalled = true
                        app.runtime.inboxCatchingUp = true
                    }.then { await $0.session.accountScope?.deviceLinking.refreshAll() }
                )
                .shows { app in
                    guard let scope = app.session.accountScope else { return false }
                    return scope.recoveryStatus.isCatchingUp && !scope.historyNotices.notices.isEmpty
                        && scope.deviceLinking.showsPostLinkChatsNotice
                },
                DebugScreen(
                    "above an empty list", "A history warning stays visible with no archived chats.",
                    history.then { $0.workspace.chatListFilter = .archived }
                )
                .shows {
                    $0.workspace.chatListFilter == .archived
                        && $0.session.accountScope?.historyNotices.notices.isEmpty == false
                },
                DebugScreen(
                    "dismissing a warning", "The request to dismiss a history warning is still in progress.",
                    history.then { app in
                        guard let notices = app.session.accountScope?.historyNotices else { return }
                        let gate = app.runtime.dismissHistoryGate
                        gate.isEnabled = true
                        app.heldChatActions.append(gate)
                        await app.wait { !notices.notices.isEmpty }
                        await notices.dismiss(["missing"])
                    }
                ).shows {
                    $0.runtime.dismissHistoryGate.didReach
                        && $0.session.accountScope?.historyNotices.isDismissing(["missing"]) == true
                },
                DebugScreen(
                    "reporting requests", "Several unexpected requests to link a device are being declined.",
                    DebugScenario(
                        prepare: { app in
                            let ledger = DeviceLinkRequestLedger(defaults: app.workspace.preferences.defaults)
                            for number in 1...3 {
                                ledger.record(
                                    promptId: "request-\(number)", slotIdHex: DebugChat.id(42),
                                    accountIdHex: app.owner.accountIdHex,
                                    occurredAt: .now.addingTimeInterval(Double(-600 * number)), now: .now)
                            }
                            let state = app.runtime.deviceLinking
                            state.snapshot.prompts = [
                                .init(
                                    promptId: "request-1", slotIdHex: DebugChat.id(42),
                                    requestedAt: DebugFixtures.minutesAgo(10), state: .comparing(code: []))
                            ]
                            state.declineGate.isEnabled = true
                            app.heldChatActions.append(state.declineGate)
                        },
                        act: { app in
                            guard let linking = app.session.accountScope?.deviceLinking else { return }
                            await linking.refreshAll()
                            await linking.handleRepeatedLinkRequests()
                        })
                ).shows {
                    $0.runtime.deviceLinking.declineGate.didReach
                        && $0.session.accountScope?.deviceLinking.hasRepeatedLinkRequestsWithinHour == true
                },
                DebugScreen(
                    "many devices", "Twenty devices are linked to this profile.",
                    DebugScenario(
                        settingsPage: .devices, prepare: { installDevices($0, count: 20) },
                        act: { await $0.session.accountScope?.deviceLinking.refreshAll() })
                )
                .shows(in: .settings) { $0.session.accountScope?.deviceLinking.devices.count == 20 },
                DebugScreen(
                    "all device warnings",
                    "A security warning, a stuck device list and an overdue key refresh appear together.",
                    DebugScenario(
                        settingsPage: .devices,
                        prepare: { app in
                            installDevices(app)
                            let state = app.runtime.deviceLinking
                            state.snapshot.deviceGroupStalled = true
                            state.keyPackageRefreshOverdue = true
                            state.compromiseItems = [
                                CompromiseWarningReasonFfi.rejectedSignIn, .foreignOwnSlotKeyPackage,
                            ].map {
                                .init(
                                    reason: $0, slotIdHex: DebugChat.id(43), keyPackageRefHex: nil,
                                    occurredAt: DebugFixtures.minutesAgo(60))
                            }
                        }, act: { await $0.session.accountScope?.deviceLinking.refreshAll() })
                )
                .shows(in: .settings) {
                    $0.session.accountScope?.deviceLinking.compromiseItems.count == 2
                        && $0.session.accountScope?.deviceLinking.keyPackageRefreshOverdue == true
                },
            ])

        private static var history: DebugScenario {
            DebugScenario(prepare: { app in
                app.runtime.historyNoticeRecords = [
                    .init(noticeId: "missing", cause: .deliveryLoss, groupIdHex: nil, parkedAtMs: nil)
                ]
            })
        }
    }
#endif
