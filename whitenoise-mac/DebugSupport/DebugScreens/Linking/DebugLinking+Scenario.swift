// coverage:ignore-file
//
//  DebugLinking+Scenario.swift
//
//  Builds the device-linking states over a runtime that reports what MarmotKit would, and plays the
//  other device where a state asks for it.
//

#if DEBUG
    import Foundation
    import MarmotKit

    extension DebugLinking {
        /// What stands behind the state.
        enum Place {
            /// The chats, with one open.
            case chats
            /// A profile with no chats on this Mac.
            case noChats
            /// Settings → Devices, over the chats.
            case settings
        }

        /// What the other device does in a walkthrough. It only moves after this Mac has.
        enum OtherDevice {
            /// It approves this Mac.
            case approvesThisMac
            /// It asks this Mac to link it.
            case asksThisMac
        }

        /// The open state, for what is pressed in it.
        struct Stage {
            let app: DebugApp
            let linking: DeviceLinkingViewModel
            var state: FakeDeviceLinkingState { app.runtime.deviceLinking }

            /// Older builds put the options on the comparison. Newer ones open them
            /// with They Match. Use the actual controls so either version is reviewable.
            func showOptions(editingLocalName: Bool = false) async {
                await app.wait {
                    app.shows("deviceLinkPrompt.match") || app.shows("deviceLinkPrompt.linkDevice")
                }
                if app.shows("deviceLinkPrompt.match") {
                    await app.press("deviceLinkPrompt.match")
                    if editingLocalName { await app.press("Edit") }
                }
            }

            /// Opens the request and gets past "The new device is with me", to the emoji.
            func openVerifiedRequest() async {
                linking.showPrompt(DebugFixtures.promptId)
                await linking.confirmNewDeviceIsWithMe(promptId: DebugFixtures.promptId)
            }
        }

        /// - Parameters:
        ///   - unansweredRequests: Earlier requests nobody answered. Two in an hour reads as someone who
        ///     keeps asking.
        ///   - report: Fills in what MarmotKit reports.
        ///   - act: Runs once the state is loaded, as the user's presses would.
        ///   - plays: Plays the other device until another state is chosen.
        static func scenario(
            in place: Place = .chats, authentication: DebugOwnerAuthenticator.Answer = .approve,
            unansweredRequests: Int = 0,
            report: @escaping @MainActor (FakeDeviceLinkingState) -> Void = { _ in },
            act: @escaping @MainActor (Stage) async -> Void = { _ in },
            plays other: OtherDevice? = nil
        ) -> DebugScenario {
            DebugScenario(
                start: place == .noChats ? .noChats : .chats,
                settingsPage: place == .settings ? .devices : nil,
                ownerAuthenticator: DebugOwnerAuthenticator(authentication),
                prepare: { app in
                    recordRequests(unansweredRequests, for: DebugFixtures.accountIdHex, in: app)
                    report(app.runtime.deviceLinking)
                },
                act: { app in
                    guard let linking = app.session.accountScope?.deviceLinking else { return }
                    let stage = Stage(app: app, linking: linking)
                    await linking.refreshAll()
                    await act(stage)
                    guard let other else { return }
                    while !Task.isCancelled {
                        try? await Task.sleep(for: .seconds(2.2))
                        guard !Task.isCancelled else { return }
                        if play(other, in: stage) { await linking.refreshAll() }
                    }
                }
            )
        }

        /// A request that waits on Bob, a second profile on this Mac.
        static func requestForOtherProfile(in place: Place = .chats, isRepeated: Bool = false) -> DebugScenario {
            DebugScenario(
                profiles: [DebugFixtures.account, DebugFixtures.otherAccount],
                settingsPage: place == .settings ? .devices : nil,
                prepare: { app in
                    let state = app.runtime.deviceLinking
                    state.devices = [DebugFixtures.thisMac()]
                    var snapshot = state.snapshot
                    snapshot.prompts = [DebugFixtures.prompt(.comparing(code: DebugFixtures.code))]
                    state.snapshotsByAccountRef[DebugFixtures.otherAccount.label] = snapshot
                    state.devicesByAccountRef[DebugFixtures.otherAccount.label] = state.devices
                    recordRequests(isRepeated ? 3 : 0, for: DebugFixtures.otherAccountIdHex, in: app)
                }
            )
        }

        private static func recordRequests(_ count: Int, for accountIdHex: String, in app: DebugApp) {
            let ledger = DeviceLinkRequestLedger(defaults: app.workspace.preferences.defaults)
            for index in 0..<count {
                ledger.record(
                    promptId: "debug-earlier-\(index)", slotIdHex: DebugFixtures.unknownSlot,
                    accountIdHex: accountIdHex, occurredAt: .now.addingTimeInterval(-600), now: .now)
            }
        }

        /// The other device's next move. False when it is waiting on this Mac.
        private static func play(_ other: OtherDevice, in stage: Stage) -> Bool {
            let state = stage.state
            switch other {
            case .approvesThisMac:
                switch state.snapshot.newDevice {
                case .waitingForAnswer:
                    state.snapshot.newDevice = .comparing(code: DebugFixtures.code)
                case .waitingForOtherDevice:
                    state.snapshot.newDevice = .joining
                case .joining:
                    state.snapshot.newDevice = .linked
                    state.devices = [
                        DebugFixtures.thisMac(label: "", linkedIn: true), DebugFixtures.phone(isFounding: true),
                    ]
                default:
                    return false
                }
            case .asksThisMac:
                guard let prompt = state.snapshot.prompts.first else {
                    guard stage.linking.presentedSheet == .addNewDevice else { return false }
                    state.snapshot.prompts = [DebugFixtures.prompt(.preparing)]
                    return true
                }
                switch prompt.state {
                case .preparing:
                    state.snapshot.prompts = [DebugFixtures.prompt(.comparing(code: DebugFixtures.code))]
                case .linking:
                    state.snapshot.prompts = [DebugFixtures.prompt(.linked)]
                    var phone = DebugFixtures.phone(linkedDaysAgo: 0)
                    if let choices = state.linkCalls.last {
                        phone.label = choices.label
                        phone.addToAllChats = choices.addToAllChats
                        phone.bringHistory = choices.bringHistory
                    }
                    state.devices = [DebugFixtures.thisMac(), phone]
                default:
                    return false
                }
            }
            return true
        }
    }
#endif
