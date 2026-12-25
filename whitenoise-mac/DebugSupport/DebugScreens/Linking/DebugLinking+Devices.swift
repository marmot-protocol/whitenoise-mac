// coverage:ignore-file
//
//  DebugLinking+Devices.swift
//
//  Settings → Devices, and the chats it lists as not ready for linked devices.
//

#if DEBUG
    import MarmotKit
    import SwiftUI

    extension DebugLinking {
        // MARK: - Settings → Devices

        static var devices: [DebugScreen] {
            [
                settings("nothing linked", "This Mac has never been linked.") { _ in },
                settings("couldn’t load", "The device list and sign-ins failed.") {
                    $0.error = refusal("roster_unavailable")
                },
                settings("linked devices", "Three devices. Click one for its settings.") {
                    $0.devices = [DebugFixtures.thisMac(), DebugFixtures.phone(), DebugFixtures.otherMac()]
                }
                .council("set-devices"),
                settings("devices without names", "Linked, but never named.") {
                    $0.devices = [DebugFixtures.thisMac(label: ""), DebugFixtures.phone(label: "")]
                },
                settings("inactive, leaving and moved", "One device in each less usual state.") {
                    var moved = DebugFixtures.phone(label: "Old iPhone", status: .moved)
                    moved.slotIdHex = String(repeating: "e", count: 64)
                    $0.devices = [
                        DebugFixtures.thisMac(), DebugFixtures.phone(status: .inactive),
                        DebugFixtures.otherMac(status: .leaving), moved,
                    ]
                },
                settings("removing a device", "Removed here, not yet everywhere.") {
                    $0.devices = [DebugFixtures.thisMac(), DebugFixtures.phone(removalPending: true)]
                    $0.removedDeviceLeftoverChats = 3
                },
                settings("device wants to link", "A link request waits for an answer.") {
                    $0.devices = [DebugFixtures.thisMac()]
                    $0.snapshot.prompts = [DebugFixtures.prompt(.comparing(code: DebugFixtures.code))]
                },
                settings("linking this Mac", "The sheet was closed while it went on.") {
                    $0.snapshot.newDevice = .joining
                },
                settings("linking stopped", "This Mac’s own request ended.") {
                    $0.snapshot.newDevice = .ended(reason: .timedOut)
                },
                settings("adding chats", "The iPhone was just linked.") {
                    $0.devices = [DebugFixtures.thisMac(), DebugFixtures.phone(linkedDaysAgo: 0)]
                    $0.snapshot.chatProgress = [progress(DebugFixtures.phoneSlot, onNewDevice: false)]
                },
                settings("older sign-in", "An older sign-in that could be linked.") {
                    $0.signIns = [DebugFixtures.signIn(slot: DebugFixtures.phoneSlot, before: true)]
                },
                settings("new sign-in to review", "Nobody recognizes it yet.") {
                    $0.devices = [DebugFixtures.thisMac(), DebugFixtures.phone()]
                    $0.signIns = [DebugFixtures.signIn()]
                },
                settings("answered sign-ins", "One put off, two answered elsewhere.") {
                    $0.devices = [DebugFixtures.thisMac(), DebugFixtures.phone()]
                    $0.signIns = [
                        DebugFixtures.signIn(slot: String(repeating: "1", count: 64), state: .notNow),
                        DebugFixtures.signIn(slot: String(repeating: "2", count: 64), state: .linkedElsewhere),
                        DebugFixtures.signIn(slot: String(repeating: "3", count: 64), state: .rejectedElsewhere),
                    ]
                },
                settings("key may be stolen", "Both kinds of warning at once.") {
                    $0.devices = [DebugFixtures.thisMac(), DebugFixtures.phone()]
                    $0.compromiseItems = [
                        DebugFixtures.compromise(.rejectedSignIn), DebugFixtures.compromise(.foreignOwnSlotKeyPackage),
                    ]
                },
                settings("device list stuck", "It needs a reset.") {
                    $0.devices = [DebugFixtures.thisMac(), DebugFixtures.phone()]
                    $0.snapshot.deviceGroupStalled = true
                },
                settings("key refresh late", "The other devices couldn’t sync this Mac’s key.") {
                    $0.devices = [DebugFixtures.thisMac(), DebugFixtures.phone()]
                    $0.keyPackageRefreshOverdue = true
                },
                DebugScreen(
                    "chats that can’t sync yet", "Every reason a chat stays off linked devices.",
                    scenario(
                        in: .settings,
                        report: {
                            $0.devices = [DebugFixtures.thisMac(), DebugFixtures.phone()]
                            $0.chatsClosedToLinkedDevices = closedChatRecords
                        },
                        act: { await $0.linking.closedChats.load() }
                    )),
                settings("moving to a new list", "A move in each of its four states.") {
                    $0.devices = [DebugFixtures.thisMac(), DebugFixtures.phone()]
                    $0.snapshot.moves = moves
                },
                DebugScreen(
                    "request for another profile", "Review switches to that profile and opens the request.",
                    requestForOtherProfile(in: .settings)),
                DebugScreen(
                    "button failed", "Check for sign-ins was pressed and failed.",
                    scenario(
                        in: .settings,
                        report: { $0.devices = [DebugFixtures.thisMac(), DebugFixtures.phone()] },
                        act: {
                            $0.state.nextActionError = MarmotKitError.TransportClosed
                            await $0.linking.checkSignIns()
                        }
                    )),
            ]
        }

        private static func settings(
            _ title: String, _ note: String,
            report: @escaping @MainActor (FakeDeviceLinkingState) -> Void
        ) -> DebugScreen {
            DebugScreen(title, note, scenario(in: .settings, report: report))
        }

        private static var moves: [DeviceGroupMoveViewFfi] {
            let states: [(String, DeviceGroupMoveStateFfi)] = [
                ("waiting", .waitingForWelcome), ("joining", .joining), ("made", .made), ("failed", .failed),
            ]
            return states.map { id, state in
                DeviceGroupMoveViewFfi(
                    moveId: "debug-move-\(id)", state: state,
                    oldSiblings: state == .made
                        ? [
                            DeviceGroupMoveSiblingFfi(
                                slotIdHex: DebugFixtures.otherMacSlot, label: "MacBook Air", questionSuppressed: false)
                        ] : [],
                    overriddenRejectionSlots: [])
            }
        }

        // MARK: - Chats that can’t take linked devices

        /// Every reason, one for each of the made-up chats.
        static let closedChatRecords: [ChatClosedToLinkedDevicesFfi] = {
            let reasons: [(ChatClosedToLinkedDevicesReasonFfi, AccountDevicesActivationFfi)] = [
                (.accountDevicesOff, .eligible),
                (.accountDevicesOff, .notAdmin),
                (.accountDevicesOff, .membersNeedUpdate),
                (.accountDevicesOff, .devicesNeedReplacement),
                (.accountDevicesOff, .legacyGroup),
                (.accountDevicesOff, .deviceLimitExceeded),
                (.chatRelays, .alreadyEnabled),
                (.deviceLimitReached, .alreadyEnabled),
            ]
            return zip(DebugChats.all, reasons).map { chat, item in
                ChatClosedToLinkedDevicesFfi(groupIdHex: chat.id, reason: item.0, activation: item.1)
            }
        }()
    }
#endif
