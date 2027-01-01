// coverage:ignore-file
//
//  DebugLinking+Sheets.swift
//
//  Linking this Mac, approving another device, and the security warnings.
//

#if DEBUG
    import Foundation
    import MarmotKit
    import SwiftUI

    extension DebugLinking {
        // MARK: - Link this Mac

        static var linkThisMac: [DebugScreen] {
            [
                offer("offer", "The profile is signed in on an older device."),
                offer(
                    "offer with a security note",
                    "The older device holds a different quantum-safe key.", otherKey: true),
                newDevice(
                    "waiting for other device", "The request was sent.", .waitingForAnswer),
                newDevice(
                    "compare emoji", "Both devices show the same seven.",
                    .comparing(code: DebugFixtures.code)),
                newDevice(
                    "waiting to be approved", "The emoji matched on this Mac.",
                    .waitingForOtherDevice),
                newDevice("linking", "The other device is adding this Mac.", .joining),
                newDevice(
                    "linked, name this Mac", "Done. This Mac has no name yet.", .linked,
                    devices: [
                        DebugFixtures.thisMac(label: "", linkedIn: true), DebugFixtures.phone(isFounding: true),
                    ]),
                newDevice(
                    "linked", "Done, and this Mac already has a name.", .linked,
                    devices: [DebugFixtures.thisMac(linkedIn: true), DebugFixtures.phone(isFounding: true)]),
                DebugScreen(
                    "couldn’t start", "The request couldn’t be sent.",
                    scenario(
                        act: {
                            $0.state.nextActionError = refusal("sign_ins_unchecked")
                            await $0.linking.startLink()
                        }
                    )),
                DebugScreen(
                    "couldn’t confirm match", "They Match was pressed and failed.",
                    scenario(
                        report: { $0.snapshot.newDevice = .comparing(code: DebugFixtures.code) },
                        act: {
                            $0.linking.showNewDeviceLink()
                            $0.state.nextActionError = refusal("no_link_in_progress")
                            await $0.linking.confirmMatch()
                        }
                    )),
            ]
        }

        static var endedForThisMac: [DebugScreen] {
            ends.map { title, reason in
                newDevice("stopped, \(title)", "The link ended.", .ended(reason: reason))
            } + [
                newDevice("stopped", "The link ended.", .ended(reason: ends[0].1)).askingAgain(
                    "starting again", "Try Again was pressed after the link ended.", in: .sheet,
                    failed: { app in
                        guard case .ended = app.session.accountScope?.deviceLinking.snapshot.newDevice else {
                            return false
                        }
                        return app.shows("Try Again")
                    },
                    retainedFailure: { app in
                        // The retry can replace Try Again with its progress label.
                        guard case .ended = app.session.accountScope?.deviceLinking.snapshot.newDevice else {
                            return false
                        }
                        return true
                    },
                    asking: { app in
                        app.hold(app.runtime.deviceLinking.deviceActionGate)
                        await app.press("Try Again")
                    }, isAsking: { $0.session.accountScope?.deviceLinking.isBusy(.startLink) == true })
            ]
        }

        private static func offer(
            _ title: String, _ note: String, otherKey: Bool = false
        ) -> DebugScreen {
            DebugScreen(
                title, note,
                scenario(
                    report: {
                        var signIn = DebugFixtures.signIn(slot: DebugFixtures.phoneSlot, before: true)
                        signIn.otherPqKey = otherKey
                        $0.signIns = [signIn]
                    },
                    act: { $0.linking.presentedSheet = .linkSuggestion },
                    plays: .approvesThisMac
                ))
        }

        private static func newDevice(
            _ title: String, _ note: String, _ state: NewDeviceLinkStateFfi,
            devices: @autoclosure @escaping () -> [LinkedDeviceFfi] = []
        ) -> DebugScreen {
            DebugScreen(
                title, note,
                scenario(
                    report: {
                        $0.snapshot.newDevice = state
                        $0.devices = devices()
                    },
                    act: { $0.linking.showNewDeviceLink() }
                ))
        }

        // MARK: - Approve another device

        static var approve: [DebugScreen] {
            let comparing = DeviceLinkPromptStateFfi.comparing(code: DebugFixtures.code)
            return [
                DebugScreen(
                    "how to start", "Explains how to start, and waits for the request.",
                    scenario(
                        report: { $0.devices = [DebugFixtures.thisMac()] },
                        act: { $0.linking.showAddNewDevice() }
                    )),
                prompt("is the device with you", "Asked before any emoji show.", comparing),
                prompt(
                    "waiting for Touch ID", "The Mac’s own Touch ID question is up.", comparing,
                    authentication: .wait, verified: true),
                prompt(
                    "Touch ID failed", "It couldn’t be checked, so no emoji show.",
                    comparing, authentication: .fail, verified: true),
                prompt(
                    "getting the code", "Confirmed, but the emoji aren’t here yet.", .preparing,
                    verified: true),
                prompt(
                    "compare emoji", "Compare the seven emoji before choosing what to share.", comparing,
                    verified: true),
                prompt(
                    "compare emoji, first link", "This Mac needs a name too.", comparing,
                    devices: [], verified: true),
                prompt(
                    "compare emoji, some chats stay behind",
                    "Two chats can’t include linked devices yet.", comparing, closedChats: 2, verified: true),
                prompt(
                    "couldn’t link", "The request was refused after the emoji matched.",
                    comparing, verified: true, refusal: refusal("link_unavailable")
                ).shows(in: .sheet) { app in
                    guard let error = app.session.accountScope?.deviceLinking.actionError else { return false }
                    return app.showsText(error)
                },
                prompt("two requests at once", "Neither can be approved.", .competingRequests),
                prompt(
                    "too many requests", "Has to wait before trying again.",
                    .rateLimited(retryAt: UInt64(Date.now.timeIntervalSince1970 + 900))),
                prompt(
                    "device list stuck", "The list is stuck, so nothing can join.",
                    .cannotLink(missing: ["device_group:stalled"])),
                prompt(
                    "can’t be linked", "The list is stuck, or a device is out of date.",
                    .cannotLink(missing: ["device_linking"])),
                prompt("new device needs update", "Its app is too old.", .updateNewDevice),
                prompt("this Mac needs update", "This app is too old.", .updateThisDevice),
                prompt("too many devices", "All 20 places are taken.", .tooManyDevices),
                prompt("linking", "Approved. The new device is being added.", .linking),
                prompt("linked", "Done.", .linked),
                prompt(
                    "linked from another device", "The iPhone approved it first.",
                    .addedElsewhere(deviceLabel: "MacBook Air", addedByLabel: "Alice’s iPhone")),
            ]
        }

        static var endedForOtherDevice: [DebugScreen] {
            ends.map { title, reason in
                prompt("stopped, \(title)", "The link ended.", .ended(reason: reason))
            }
        }

        private static func prompt(
            _ title: String, _ note: String, _ state: @autoclosure @escaping () -> DeviceLinkPromptStateFfi,
            devices: @autoclosure @escaping () -> [LinkedDeviceFfi] = [DebugFixtures.thisMac()], closedChats: Int = 0,
            authentication: DebugOwnerAuthenticator.Answer = .approve, verified: Bool = false,
            refusal: MarmotKitError? = nil
        ) -> DebugScreen {
            DebugScreen(
                title, note,
                scenario(
                    authentication: authentication,
                    report: {
                        $0.snapshot.prompts = [DebugFixtures.prompt(state())]
                        $0.devices = devices()
                        $0.chatsClosedToLinkedDevices = Array(closedChatRecords.prefix(closedChats))
                    },
                    act: {
                        if verified {
                            await $0.openVerifiedRequest()
                            if title == "compare emoji, first link" || closedChats > 0 || refusal != nil {
                                await $0.showOptions()
                            }
                        } else {
                            $0.linking.showPrompt(DebugFixtures.promptId)
                        }
                        guard let refusal else { return }
                        let stage = $0
                        let id = DebugFixtures.promptId
                        await stage.app.fillDeviceName("Work phone")
                        await stage.app.wait { stage.linking.isLinkEnabled(for: id) }
                        stage.state.nextActionError = refusal
                        await stage.linking.link(
                            promptId: id, label: "Work phone", addToAllChats: true, bringHistory: true)
                    }
                ))
        }

        // MARK: - Security warnings

        private static var couldntReport: DebugScreen {
            DebugScreen(
                "couldn’t report", "The refusal didn’t go through. Retry works.",
                scenario(
                    report: { reportRequest($0) },
                    act: {
                        $0.linking.showPrompt(DebugFixtures.promptId)
                        $0.state.nextActionError = MarmotKitError.TransportClosed
                        await $0.linking.reportUnrecognizedLinkRequest(promptId: DebugFixtures.promptId)
                    }
                ))
        }

        static var warnings: [DebugScreen] {
            [
                DebugScreen(
                    "request reported", "The request was turned down and the sign-in refused.",
                    scenario(
                        report: { reportRequest($0) },
                        act: {
                            $0.linking.showPrompt(DebugFixtures.promptId)
                            $0.state.compromiseItems = [DebugFixtures.compromise(.rejectedSignIn)]
                            await $0.linking.reportUnrecognizedLinkRequest(promptId: DebugFixtures.promptId)
                        }
                    )),
                couldntReport,
                couldntReport.askingAgain(
                    "reporting again", "Try Again was pressed after the refusal didn’t go through.", in: .sheet,
                    failed: { $0.session.accountScope?.deviceLinking.compromiseSheetState?.canRetry == true },
                    asking: { app in
                        app.hold(app.runtime.deviceLinking.declineGate)
                        await app.press("Try Again")
                    },
                    isAsking: { $0.session.accountScope?.deviceLinking.isBusy(.handleRepeatedLinkRequests) == true }),
                DebugScreen(
                    "someone keeps asking", "“I didn’t start this” was pressed. The requests had already run out.",
                    scenario(
                        unansweredRequests: 3,
                        report: { $0.devices = [DebugFixtures.thisMac()] },
                        act: { await $0.linking.handleRepeatedLinkRequests() }
                    )),
            ]
        }

        private static func reportRequest(_ state: FakeDeviceLinkingState) {
            state.devices = [DebugFixtures.thisMac()]
            state.signIns = [DebugFixtures.signIn(slot: DebugFixtures.phoneSlot)]
            state.snapshot.prompts = [DebugFixtures.prompt(.comparing(code: DebugFixtures.code))]
        }
    }
#endif
