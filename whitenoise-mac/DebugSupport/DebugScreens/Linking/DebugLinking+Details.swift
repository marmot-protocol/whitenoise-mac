// coverage:ignore-file
//
//  DebugLinking+Details.swift
//
//  Device details, sign-in checks and repair in Settings.
//

#if DEBUG
    import AppKit
    import SwiftUI
    import MarmotKit

    extension DebugLinking {
        static let longName = "The little silver laptop on the desk upstairs by the kitchen window"

        static func deviceScreen(
            _ title: String, _ note: String, in place: DebugPlace = .settings,
            report: @escaping @MainActor (FakeDeviceLinkingState) -> Void = { _ in },
            act: @escaping @MainActor (Stage) async -> Void = { _ in },
            check: @escaping @MainActor (Stage) -> Bool
        ) -> DebugScreen {
            DebugScreen(
                title, note,
                scenario(
                    in: .settings,
                    report: {
                        $0.devices = [DebugFixtures.thisMac(), DebugFixtures.phone()]
                        report($0)
                    }, act: act)
            ).shows(in: place) { app in
                guard let linking = app.session.accountScope?.deviceLinking, app.settings.page == .devices else {
                    return false
                }
                return check(Stage(app: app, linking: linking))
            }
        }

        static var details: [DebugScreen] {
            [
                deviceScreen(
                    "this Mac", "The first device has no record of who linked it.", in: .settingsSheet,
                    act: { await $0.openDevice("Studio Mac") },
                    check: { $0.app.shows("Device Name") && !$0.app.shows("Remove Device…") }),
                deviceScreen(
                    "another device", "The phone was linked from this Mac.", in: .settingsSheet,
                    act: { await $0.openDevice() }, check: { $0.app.shows("Remove Device…") }),
                deviceScreen(
                    "name too long", "The new name is longer than the limit.", in: .settingsSheet,
                    act: {
                        await $0.openDevice()
                        await $0.app.fillDeviceName(longName)
                    },
                    check: { stage in
                        let message = String(
                            format: L10n.string(
                                "That name is too long. Use up to %lld bytes.",
                                locale: stage.app.workspace.preferredLocale),
                            Int64(DeviceLinkPresentation.maxLabelBytes))
                        let shorter = String(
                            format: L10n.string(
                                "Choose a shorter name. Use up to %lld bytes.",
                                locale: stage.app.workspace.preferredLocale),
                            Int64(DeviceLinkPresentation.maxLabelBytes))
                        return stage.app.shows("That name is too long.") || stage.app.showsText(message)
                            || stage.app.showsText(shorter)
                    }),
                deviceScreen(
                    "saving a name", "Done was pressed after renaming the phone.", in: .settingsSheet,
                    act: { stage in
                        await stage.openDevice()
                        await stage.app.fillDeviceName("Work phone")
                        await stage.app.wait { stage.app.showsText("Work phone") }
                        stage.app.hold(stage.state.renameGate)
                        _ = await stage.linking.rename(slotIdHex: DebugFixtures.phoneSlot, label: "Work phone")
                    }, check: { $0.state.renameGate.didReach }),
                deviceScreen(
                    "changing history", "Bring chat history was turned off without editing the name.",
                    in: .settingsSheet,
                    act: {
                        await $0.openDevice()
                        $0.hold()
                        await $0.linking.update(slotIdHex: DebugFixtures.phoneSlot, bringHistory: false)
                    },
                    check: { $0.linking.isBusy(.device(slotIdHex: DebugFixtures.phoneSlot)) && $0.app.canPress("Done") }
                ),
                deviceScreen(
                    "confirm removal", "Remove Device asks before taking the phone off the list.", in: .settingsSheet,
                    act: {
                        await $0.openDevice()
                        await $0.app.press("Remove Device…")
                    },
                    check: { $0.app.shows("Remove") }),
                deviceScreen(
                    "removal pending", "The phone is still being removed.", in: .settingsSheet,
                    report: { $0.devices = [DebugFixtures.thisMac(), DebugFixtures.phone(removalPending: true)] },
                    act: { await $0.openDevice() },
                    check: { $0.app.shows("Device Name") && !$0.app.shows("Remove Device…") }),
                deviceScreen(
                    "already removed", "The phone had already gone by the time its details opened.", in: .settingsSheet,
                    report: { $0.devices = [DebugFixtures.thisMac()] },
                    act: { stage in
                        await stage.app.waitForDeviceRow()
                        stage.showInSettings(
                            LinkedDeviceSheet(
                                model: stage.linking, slotIdHex: DebugFixtures.phoneSlot,
                                profileName: DebugFixtures.profileName))
                    },
                    check: {
                        $0.app.showsText("That device is no longer in your device list.")
                            || $0.app.showsText("Device No Longer Listed")
                    }),
                deviceScreen(
                    "removed elsewhere", "The phone disappeared while its details were open.",
                    act: {
                        await $0.openDevice()
                        $0.state.devices = [DebugFixtures.thisMac()]
                        await $0.linking.refreshDevices()
                    }, check: { $0.state.devices.count == 1 && $0.linking.devices.count == 1 }),
                deviceScreen(
                    "inactive devices", "An old phone is being kept and another Mac hasn’t been seen for a month.",
                    report: {
                        var phone = DebugFixtures.phone(label: "", status: .inactive)
                        phone.keepWhileInactive = true
                        phone.client = ""
                        phone.platform = ""
                        var laptop = DebugFixtures.otherMac()
                        laptop.inactive = true
                        laptop.keepWhileInactive = false
                        laptop.linkedAt = DebugFixtures.daysAgo(60)
                        laptop.lastActiveAt = DebugFixtures.daysAgo(31)
                        $0.devices = [DebugFixtures.thisMac(), phone, laptop]
                    }, check: { $0.linking.devices.count == 3 && $0.app.showsText("Unnamed device") }),
                deviceScreen(
                    "some chats left behind", "Two chats couldn’t be added to the phone.",
                    report: {
                        $0.snapshot.chatProgress = [
                            progress(DebugFixtures.phoneSlot, onNewDevice: false, remaining: 0, closed: 2)
                        ]
                    },
                    check: { $0.linking.chatProgress(forSlotIdHex: DebugFixtures.phoneSlot)?.closed == 2 }),
                DebugScreen(
                    "repeated requests for another profile", "Another profile received several requests in an hour.",
                    requestForOtherProfile(in: .settings, isRepeated: true)
                ).shows(in: .settings) {
                    !$0.session.linkRequests.pending.isEmpty
                        && $0.showsText(
                            ProfileLinkRequestsPresentation.repeatedMessage(profileName: DebugFixtures.otherProfileName)
                        )
                },
                switchedProfile,
            ]
        }

        private static var switchedProfile: DebugScreen {
            DebugScreen(
                "alert for another profile", "A security alert opened Devices for the other profile.",
                DebugScenario(
                    profiles: [DebugFixtures.account, DebugFixtures.otherAccount], settingsPage: .devices,
                    prepare: { $0.runtime.deviceLinking.devices = [DebugFixtures.thisMac(), DebugFixtures.phone()] },
                    act: { app in
                        guard
                            let account = app.workspace.accounts.first(where: {
                                $0.accountIdHex == DebugFixtures.otherAccountIdHex
                            })
                        else { return }
                        app.workspace.switchActiveAccount(account, finalSelection: nil)
                    })
            ).shows(in: .settings) {
                $0.workspace.activeAccount?.accountIdHex == DebugFixtures.otherAccountIdHex
                    && $0.workspace.selectedComposerDraftKey == nil && $0.settings.page == .devices
                    && $0.showsText("Studio Mac")
            }
        }

        private static var failedCheck: DebugScreen {
            deviceScreen(
                "check failed", "The last sign-in is still listed after Check Now failed.",
                report: { $0.signIns = [DebugFixtures.signIn()] },
                act: {
                    await $0.app.waitForDeviceRow()
                    $0.state.nextActionError = MarmotKitError.TransportClosed
                    await $0.linking.checkSignIns()
                }, check: { $0.linking.signInsReadError != nil && !$0.linking.signIns.isEmpty })
        }

        static var signInChecks: [DebugScreen] {
            [
                deviceScreen(
                    "two warnings", "An unknown app used a different key on a device that used to be linked.",
                    report: {
                        var signIn = DebugFixtures.signIn(wasLinkedHere: true, hasOtherKey: true)
                        signIn.client = ""
                        $0.signIns = [signIn]
                    }, check: { $0.linking.signIns.first?.otherPqKey == true && $0.app.showsText("Unknown app") }),
                deviceScreen(
                    "confirm rejection", "This Wasn’t Me asks before rejecting a sign-in.",
                    in: .settingsSheet, report: { $0.signIns = [DebugFixtures.signIn()] },
                    act: { await $0.app.press("This Wasn’t Me…") }, check: { $0.app.shows("This Wasn’t Me") }),
                deviceScreen(
                    "answering", "The phone’s sign-in is being put off until later.",
                    report: { $0.signIns = [DebugFixtures.signIn()] },
                    act: {
                        $0.hold()
                        await $0.linking.answer(slotIdHex: DebugFixtures.unknownSlot, response: .notNow)
                    },
                    check: { $0.linking.isBusy(.signIn(slotIdHex: DebugFixtures.unknownSlot)) }),
                deviceScreen(
                    "checking", "Check Now is looking for new sign-ins.",
                    act: {
                        $0.hold()
                        await $0.linking.checkSignIns()
                    }, check: { $0.linking.isBusy(.checkSignIns) }),
                failedCheck,
                failedCheck.askingAgain(
                    "checking again", "Check Now was pressed again after a failed check.",
                    asking: { app in
                        app.hold(app.runtime.deviceLinking.deviceActionGate)
                        await app.session.accountScope?.deviceLinking.checkSignIns()
                    }, isAsking: { $0.session.accountScope?.deviceLinking.isBusy(.checkSignIns) == true }),
            ]
        }

        static var repairs: [DebugScreen] {
            [
                deviceScreen(
                    "starting a link", "The link sheet was closed while the request was going out.",
                    act: { stage in
                        stage.hold()
                        await stage.app.press("Link This Mac…")
                        await stage.app.wait { stage.linking.isBusy(.startLink) }
                        stage.linking.closeSheet()
                    },
                    check: { $0.linking.isBusy(.startLink) }),
                deviceScreen(
                    "confirm reset", "Reset Device Group asks before discarding the list on this Mac.",
                    in: .settingsSheet,
                    report: { $0.snapshot.deviceGroupStalled = true },
                    act: { stage in
                        await stage.app.waitForDeviceRow()
                        if !stage.app.shows("devices.resetDeviceGroup") {
                            await stage.app.scrollSettingsToEnd()
                        }
                        await stage.app.press("devices.resetDeviceGroup")
                    },
                    check: { $0.app.shows("Reset Device Group") || $0.app.shows("Reset") }),
                deviceScreen(
                    "resetting", "The reset is still under way.",
                    act: {
                        $0.hold()
                        await $0.linking.resetForRepair()
                    }, check: { $0.linking.isBusy(.reset) }),
            ]
        }
    }

    @Observable private final class DebugSettingsPresentation {
        var isPresented = true
    }

    extension DebugLinking.Stage {
        /// Present a sheet whose original row is gone or outside the visible sidebar.
        func showInSettings(_ sheet: some View) {
            guard !app.isFinished, !Task.isCancelled, let root = app.settingsWindow?.contentView else { return }
            @Bindable var presentation = DebugSettingsPresentation()
            let anchor = NSHostingView(
                rootView: Color.clear.sheet(isPresented: $presentation.isPresented) { [weak app] in
                    if let app {
                        sheet.environment(app.workspace).environment(app.session).environment(app.settings)
                            .environment(\.locale, app.workspace.preferredLocale)
                    }
                })
            app.deviceSheetAnchor = anchor
            root.addSubview(anchor)
        }

        func hold() { app.hold(state.deviceActionGate) }

        var showsRenameError: Bool {
            guard let error = linking.actionError else { return false }
            return app.showsText(error)
        }

        func renameDevice(_ current: String, to name: String) async {
            await openDevice(current)
            await app.fillDeviceName(name)
            await app.wait { app.showsText(name) && app.canPress("Done") }
            // Done closes the sheet until the sheet has taken in the new name.
            try? await Task.sleep(for: .milliseconds(300))
            await app.press("Done")
        }

        func openDevice(_ name: String = "Alice’s iPhone") async {
            await app.waitForDeviceRow()
            await app.pressDetailsButton(containing: name)
            await app.wait { app.shows("Device Name") }
        }
    }

    extension DebugApp {
        func waitForDeviceRow() async { await wait { self.showsText("Studio Mac") } }

        func fillDeviceName(_ name: String, field: String = "Device Name") async {
            await replaceField(prompt: field == "Device Name" ? "e.g. iPhone" : "Mac", with: name)
        }
    }
#endif
