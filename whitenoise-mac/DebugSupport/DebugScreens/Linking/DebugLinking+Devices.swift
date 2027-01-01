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
                settings("linked devices", "This Mac shares the profile with a phone and another Mac.") {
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
                deviceScreen(
                    "couldn’t rename", "The new name couldn’t be saved and is still in the field.", in: .settingsSheet,
                    report: { $0.renameError = MarmotKitError.TransportClosed },
                    act: { stage in
                        await stage.openDevice()
                        await stage.app.fillDeviceName("Work phone")
                        await stage.app.wait { stage.app.showsText("Work phone") }
                        // Let the editor own the failed submission and retain the typed name.
                        await stage.app.wait { stage.app.canPress("Done") }
                        await stage.app.press("Done")
                    },
                    check: { $0.showsRenameError }),
                deviceScreen(
                    "couldn’t rename this Mac", "The new name couldn’t be saved and is still in the field.",
                    in: .settingsSheet, report: { $0.renameError = MarmotKitError.TransportClosed },
                    act: { await $0.renameThisMac() }, check: { $0.showsRenameError }
                ).askingAgain(
                    "renaming this Mac again", "Done was pressed again and the earlier error is still there.",
                    asking: { app in
                        app.hold(app.runtime.deviceLinking.renameGate)
                        await app.wait { app.canPress("Done") }
                        await app.press("Done")
                    }, isAsking: { $0.runtime.deviceLinking.renameGate.didReach }),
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
                settings("approved device still joining", "This Mac approved an iPhone that isn’t done yet.") {
                    $0.devices = [DebugFixtures.thisMac()]
                    $0.snapshot.prompts = [DebugFixtures.prompt(.linking)]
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
                settings("sign-in with another key", "Contacts would get a security warning about it.") {
                    $0.devices = [DebugFixtures.thisMac(), DebugFixtures.phone()]
                    $0.signIns = [DebugFixtures.signIn(hasOtherKey: true)]
                },
                settings("sign-in linked here before", "It’s missing from this Mac’s device list.") {
                    $0.devices = [DebugFixtures.thisMac(), DebugFixtures.phone()]
                    $0.signIns = [DebugFixtures.signIn(wasLinkedHere: true)]
                },
                DebugScreen(
                    "sign-in kept out of alerts", "It was marked as your own. Show in Alerts brings it back.",
                    scenario(
                        in: .settings,
                        report: {
                            $0.devices = [DebugFixtures.thisMac(), DebugFixtures.phone()]
                            $0.signIns = [DebugFixtures.signIn()]
                        },
                        act: { $0.linking.setSignInIgnored(true, slotIdHex: DebugFixtures.unknownSlot) }
                    )),
                settings("started fresh", "“I Don’t Have Those Devices” was pressed.") {
                    $0.signIns = [DebugFixtures.signIn(slot: DebugFixtures.phoneSlot, before: true, state: .notNow)]
                    $0.startedFresh = true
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
                settings("moving to a new list", "A move in each of its four states, one with a Mac left behind.") {
                    $0.devices = [DebugFixtures.thisMac(), DebugFixtures.phone()]
                    $0.snapshot.moves = moves
                },
                DebugScreen(
                    "request for another profile", "Review switches to that profile and opens the request.",
                    requestForOtherProfile(in: .settings)),
                DebugScreen(
                    "button failed", "The security warning couldn’t be dismissed.",
                    scenario(
                        in: .settings,
                        report: {
                            $0.devices = [DebugFixtures.thisMac(), DebugFixtures.phone()]
                            $0.compromiseItems = [DebugFixtures.compromise(.rejectedSignIn)]
                        },
                        act: {
                            $0.state.nextActionError = MarmotKitError.TransportClosed
                            await $0.linking.dismissCompromiseWarning()
                            if let error = $0.linking.actionError {
                                await $0.app.showSettingsError(error)
                            }
                        }
                    )
                ).shows(in: .settings) { app in
                    guard let error = app.session.accountScope?.deviceLinking.actionError else { return false }
                    return app.settings.page == .devices && app.showsText(error)
                },
                reset("reset done", "Reset Device Group went through.") { _ in },
                reset("reset has to wait", "The devices are still syncing an earlier change.") {
                    $0.nextActionError = refusal("device_group_busy")
                },
                reset("reset half done", "The group was reset, but this Mac’s new key didn’t go out.") {
                    $0.keyPackageRotationError = MarmotKitError.TransportClosed
                },
                reset("reset failed", "Nothing was reset. The error is at the end of the page too.") {
                    $0.nextActionError = MarmotKitError.TransportClosed
                },
            ]
        }

        private static func settings(
            _ title: String, _ note: String,
            report: @escaping @MainActor (FakeDeviceLinkingState) -> Void
        ) -> DebugScreen {
            DebugScreen(title, note, scenario(in: .settings, report: report))
        }

        /// Reset Device Group, near the end of the page, once it was confirmed.
        private static func reset(
            _ title: String, _ note: String,
            answer: @escaping @MainActor (FakeDeviceLinkingState) -> Void
        ) -> DebugScreen {
            DebugScreen(
                title, note,
                scenario(
                    in: .settings,
                    report: { $0.devices = [DebugFixtures.thisMac(), DebugFixtures.phone()] },
                    act: {
                        answer($0.state)
                        await $0.linking.resetForRepair()
                    }
                ))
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
                                slotIdHex: DebugFixtures.otherMacSlot, label: "MacBook Air", questionSuppressed: true)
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
