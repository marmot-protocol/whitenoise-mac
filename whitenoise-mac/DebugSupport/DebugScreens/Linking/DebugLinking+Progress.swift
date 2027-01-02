// coverage:ignore-file
//
//  DebugLinking+Progress.swift
//
//  While the two devices confirm a link.
//

#if DEBUG
    import SwiftUI
    import MarmotKit

    extension DebugLinking {
        static var thisMacSteps: [DebugScreen] {
            [
                linkStep("asking other devices", "The request hasn’t gone out yet.", .starting),
                linkStep("cancelling", "Cancel Linking was pressed before the other device answered.", .cancelling),
                linkStep("confirming", "The emoji matched and the answer is being sent.", .confirming),
                linkStep("name too long", "The new name for this Mac is too long.", .name),
                linkStep("couldn’t save name", "This Mac linked but its new name couldn’t be saved.", .rename),
            ]
        }

        static var approvalSteps: [DebugScreen] {
            [
                deviceScreen(
                    "request ready", "A request arrived while Add Device was open in Settings.", in: .settingsSheet,
                    report: {
                        $0.devices = [DebugFixtures.thisMac()]
                        $0.snapshot.prompts = [DebugFixtures.prompt(.comparing(code: DebugFixtures.code))]
                    },
                    act: { stage in
                        let app = stage.app
                        await app.waitForDeviceRow()
                        guard let root = app.settingsWindow?.contentView else { return }
                        // The production host follows the key window. Keep this request with this Settings
                        // window even while a different debug app has the keyboard.
                        let model = DeviceLinkingViewModel(
                            accountRef: app.owner.label, accountIdHex: app.owner.accountIdHex, runtime: app.runtime,
                            requestLedger: DeviceLinkRequestLedger(defaults: app.workspace.preferences.defaults),
                            ownerAuthenticator: app.scenario.ownerAuthenticator)
                        await model.refreshAll()
                        guard !app.isFinished, !Task.isCancelled, app.settingsWindow?.contentView === root else {
                            return
                        }
                        let anchor = NSHostingView(
                            rootView: Color.clear.deviceLinkSheet(
                                model, profileName: DebugFixtures.profileName, locale: app.workspace.preferredLocale,
                                suggestionAllowed: false))
                        app.deviceSheetAnchor = anchor
                        root.addSubview(anchor)
                        model.showAddNewDevice()
                    },
                    check: { $0.app.shows("addNewDevice.reviewPrompt") }),
                linkStep("request expired", "The request ended just as it was opened.", .expired),
                linkStep("reporting", "The request was reported before checking the emoji.", .report),
                linkStep("device name too long", "The name for the new phone is too long.", .phone),
                linkStep("first link, Mac name too long", "Both devices need names and this Mac’s is too long.", .own),
                linkStep("leave chats off", "The phone won’t be added to all chats.", .optOut),
                linkStep("approving", "The two sets of emoji matched and approval is being sent.", .submit),
                linkStep("declining", "A request that came too soon is being declined.", .decline),
            ]
        }

        private enum Step {
            case starting, cancelling, confirming, name, rename, expired, report, phone, own, optOut, submit, decline
        }

        private static func linkStep(_ title: String, _ note: String, _ step: Step) -> DebugScreen {
            let id = DebugFixtures.promptId
            return DebugScreen(
                title, note,
                scenario(
                    report: { state in
                        switch step {
                        case .starting, .expired: break
                        case .cancelling: state.snapshot.newDevice = .waitingForAnswer
                        case .confirming: state.snapshot.newDevice = .comparing(code: DebugFixtures.code)
                        case .name, .rename:
                            state.snapshot.newDevice = .linked
                            state.devices = [
                                DebugFixtures.thisMac(label: "", linkedIn: true), DebugFixtures.phone(isFounding: true),
                            ]
                        default:
                            if step != .own { state.devices = [DebugFixtures.thisMac()] }
                            if step == .optOut { state.chatsClosedToLinkedDevices = Array(closedChatRecords.prefix(2)) }
                            state.snapshot.prompts = [
                                DebugFixtures.prompt(
                                    step == .decline
                                        ? .rateLimited(retryAt: UInt64(Date.now.timeIntervalSince1970 + 900))
                                        : .comparing(code: DebugFixtures.code))
                            ]
                        }
                    },
                    act: { stage in
                        let app = stage.app
                        let model = stage.linking
                        switch step {
                        case .starting:
                            stage.hold()
                            await model.startLink()
                        case .cancelling, .confirming:
                            model.showNewDeviceLink()
                            stage.hold()
                            if step == .cancelling { await model.cancelLink() } else { await model.confirmMatch() }
                        case .name, .rename:
                            model.showNewDeviceLink()
                            await app.wait { app.shows("newDeviceLink.editName") || app.showsText("Name This Mac") }
                            if app.shows("newDeviceLink.editName") { await app.press("newDeviceLink.editName") }
                            await app.fillDeviceName(step == .name ? longName : "Kitchen Mac", field: "Name This Mac")
                            if step == .rename {
                                stage.state.renameError = MarmotKitError.TransportClosed
                                model.saveThisDeviceName("Kitchen Mac")
                            }
                        case .expired: model.showPrompt(id)
                        case .report, .decline:
                            model.showPrompt(id)
                            app.hold(stage.state.declineGate)
                            if step == .report {
                                await model.reportUnrecognizedLinkRequest(promptId: id)
                            } else {
                                await model.decline(promptId: id)
                            }
                        case .phone, .own, .optOut, .submit:
                            await stage.openVerifiedRequest()
                            await stage.showOptions(editingLocalName: step == .own)
                            await app.fillDeviceName(step == .phone ? longName : "Work phone")
                            if step == .own { await app.fillDeviceName(longName, field: "This Mac’s Name") }
                            if step == .optOut {
                                // The checkbox can include the count of excluded chats in its label.
                                await app.wait { app.showsText("Add to Chats") || app.showsText("Add to all my chats") }
                                let option = app.showsText("Add to Chats") ? "Add to Chats" : "Add to all my chats"
                                await app.pressOption(containing: option)
                            }
                            if step == .submit {
                                stage.hold()
                                await app.wait { model.isLinkEnabled(for: id) }
                                await model.link(
                                    promptId: id, label: "Work phone", addToAllChats: true, bringHistory: true)
                            }
                        }
                    })
            ).shows(in: .sheet) { app in
                guard let model = app.session.accountScope?.deviceLinking else { return false }
                switch step {
                case .starting: return model.isBusy(.startLink) && model.snapshot.newDevice == nil
                case .cancelling: return model.isBusy(.cancelLink)
                case .confirming: return model.isBusy(.confirmMatch)
                case .name, .own, .phone: return app.showsText("That name is too long.")
                case .rename: return model.actionError != nil
                case .expired: return app.showsText("That link request has expired.")
                case .report: return model.isBusy(.reportUnrecognizedLink(promptId: id))
                case .decline: return model.isBusy(.decline(promptId: id))
                case .submit: return model.isBusy(.link(promptId: id))
                case .optOut:
                    if app.showsText("Add to Chats") {
                        return !app.showsText(L10n.plural("%lld chats not ready yet", Int64(2)))
                    }
                    let warning = L10n.string(
                        "Chats that can’t add linked devices yet: %lld. Eligible chats turn on automatically once everyone updates White Noise."
                    )
                    return app.showsText("Add to all my chats") && !app.showsText(String(format: warning, 2))
                }
            }
        }
    }
#endif
