// coverage:ignore-file
//
//  DebugOnboarding+Setup.swift
//
//  Account setup after signing in: the checklist, and every step's own screen.
//

#if DEBUG
    import MarmotKit
    import SwiftUI

    extension DebugOnboarding {
        /// A setup state that stays as it is until a button is pressed.
        static func setup(
            _ title: String, _ note: String, _ step: OnboardingStepStateFfi,
            proposal: OnboardingRepairProposalFfi? = nil, opensStep: Bool = true,
            mode: AccountSetupRelayStep.Mode = .overview, refusal: MarmotKitError? = nil,
            act: @escaping @MainActor (DebugApp) async -> Void = { _ in }
        ) -> DebugScreen {
            DebugScreen(
                title, note,
                scenario(
                    setup: .init(
                        snapshot: DebugSetup.snapshot(at: step, proposal: proposal),
                        reviewing: opensStep ? step.step : nil,
                        relayMode: mode,
                        isExternalSigner: step.actions.contains(.reconnectSigner)),
                    script: DebugSetupScript(refusal: refusal),
                    act: act
                ))
        }

        /// Try Again was pressed on a step that failed, and it is still looking.
        private static func tryingAgain(_ step: OnboardingStepFfi) -> DebugScreen {
            DebugScreen(
                "trying again", "Try Again was pressed and the step is being checked.",
                scenario(
                    setup: .init(
                        snapshot: DebugSetup.snapshot(
                            at: DebugSetup.step(
                                step, .retryableFailure, issues: [.timedOut], actions: [.retry, .continueWithout])),
                        reviewing: step),
                    script: DebugSetupScript(retriesForever: true),
                    act: { app in
                        await app.wait { app.canPress("Try Again") }
                        await app.press("Try Again")
                    })
            ).shows(in: .card) { app in
                guard app.onboarding?.reviewingStep == step, app.onboarding?.isBusy == true else { return false }
                return step != .profile || app.shows("Try Again")
                    || app.shows("onboarding.account-setup.retry-profile")
            }
        }

        static func showsSetupError(_ app: DebugApp) -> Bool {
            guard let error = app.onboarding?.error else { return false }
            return app.showsText(error)
        }

        // MARK: - Checklist

        private static var signInToCancel: DebugScenario {
            scenario(
                setup: .init(snapshot: DebugSetup.snapshot(at: DebugSetup.addProfile)),
                act: { app in
                    await app.wait {
                        app.onboarding?.currentStep?.step == .profile && app.canPress("Review and Continue")
                    }
                })
        }

        private static var couldntCancel: DebugScreen {
            DebugScreen(
                "couldn’t cancel", "Cancelling was confirmed and failed.",
                signInToCancel.then { app in
                    await signInToCancel.act(app)
                    app.runtime.beforeOnboardingCancel = { throw MarmotKitError.TransportClosed }
                    _ = await app.onboarding?.cancel()
                }
            ).shows(in: .card, when: showsSetupError)
        }

        static func cancelSignIn(_ app: DebugApp) async {
            let gate = app.holdAction()
            app.runtime.beforeOnboardingCancel = { await gate.passIfArmed() }
            _ = await app.onboarding?.cancel()
        }

        static func isCancellingSignIn(_ app: DebugApp) -> Bool {
            app.onboarding?.isBusy == true && app.heldChatActions.last?.didReach == true
        }

        private static var couldntBeRead: DebugScreen {
            DebugScreen(
                "couldn’t be read", "A new profile was added, but its setup didn’t load. Try Again works.",
                addingProfile { app in
                    await app.wait { app.onboarding?.hasReadCheckpoint == true }
                    guard let presentationID = app.addProfile.presentationID else { return }
                    app.runtime.onboardingReadError = .StorageBusy(details: "")
                    app.workspace.showLogin()
                    app.workspace.loginIdentity = DebugFixtures.privateKey
                    await app.session.signInForAddProfile(
                        app.addProfile, in: app.workspace, presentationID: presentationID)
                    await app.wait { app.onboarding?.error != nil }
                    app.runtime.onboardingReadError = nil
                })
        }

        private static var checkFailed: DebugScreen {
            DebugScreen(
                "check failed", "Setup couldn’t run. Try Again starts it once more.",
                scenario(
                    setup: .init(snapshot: DebugSetup.snapshot(at: DebugSetup.step(.relays, .pending))),
                    prepare: { $0.runtime.runOnboardingError = MarmotKitError.TransportClosed },
                    act: { stage in
                        await stage.wait { stage.onboarding?.error != nil }
                        stage.runtime.runOnboardingError = nil
                    }
                ))
        }

        static var checklist: [DebugScreen] {
            [
                DebugScreen(
                    "loading", "A new profile was added and its setup is being read.",
                    addingProfile { app in
                        guard let presentationID = app.addProfile.presentationID else { return }
                        app.workspace.showLogin()
                        app.workspace.loginIdentity = DebugFixtures.privateKey
                        app.holdsNextProfile = true
                        await app.session.signInForAddProfile(
                            app.addProfile, in: app.workspace, presentationID: presentationID)
                    }),
                couldntBeRead,
                checking("checking first step", "Right after signing in.", .profile),
                checking("checking later step", "Some steps are done, one is being checked.", .inboxRelays),
                checking("checking last step", "Only secure messaging is left.", .keyPackage),
                setup(
                    "can be skipped", "No profile was found. It can be skipped.",
                    DebugSetup.addProfile, opensStep: false
                )
                .council("onb-setup-guide"),
                hoveredStep,
                pressed(
                    "cancel sign-in", "Closing setup asks before signing out.",
                    on: signInToCancel,
                    "Cancel Sign-In", showing: "Keep Setting Up", in: .cardWithAlert),
                DebugScreen(
                    "cancelling sign-in", "Cancelling was confirmed and hasn’t gone through yet.",
                    signInToCancel.then { app in
                        await signInToCancel.act(app)
                        await cancelSignIn(app)
                    }
                ).shows(in: .card, when: isCancellingSignIn),
                couldntCancel,
                couldntCancel.askingAgain(
                    "cancelling again", "Cancellation is in progress after the previous attempt failed.",
                    retainedFailure: { $0.onboarding?.error != nil },
                    asking: cancelSignIn, isAsking: isCancellingSignIn),
                cancelling(
                    "cancelling, couldn’t be read", "Cancelling was confirmed on a setup that didn’t load.",
                    on: couldntBeRead, in: .sheet),
                cancelling(
                    "cancelling, check failed", "Cancelling was confirmed after setup couldn’t run.", on: checkFailed),
                setup(
                    "relays need fixing", "Setup can’t go on until this is fixed.",
                    DebugSetup.relayDefaults, opensStep: false),
                setup(
                    "message inbox needs fixing", "Setup can’t go on until this is fixed.",
                    DebugSetup.inboxDefaults, opensStep: false),
                setup(
                    "secure messaging needs fixing", "The last step failed.", failedSecureMessaging,
                    opensStep: false),
                DebugScreen(
                    "step skipped", "The profile was skipped and setup went on.",
                    scenario(setup: .init(snapshot: skippedProfile), script: DebugSetupScript(checksForever: true))),
                checkFailed,
                DebugScreen(
                    "approve in the browser",
                    "A remote signer wants a step approved in the browser.", signerApproval),
                setup(
                    "reconnecting the signer", "Reconnect Signer was pressed on a step the signer has to answer.",
                    signer(.keyPackage),
                    act: { $0.onboarding?.beginReconnectSigner(for: .keyPackage) }),
                DebugScreen(
                    "closing sign-in", "Sign-in was cancelled and is being wrapped up.",
                    scenario(
                        setup: .init(
                            snapshot: DebugSetup.snapshot(at: DebugSetup.step(.relays, .checking), cancelling: true)))),
                DebugScreen(
                    "ready to chat", "Every step is done.",
                    scenario(setup: .init(snapshot: lastStepWaiting))
                )
                .council("onb-setup-done"),
                DebugScreen(
                    "opening chats", "Open Chats was pressed and the chats are on their way.",
                    scenario(
                        setup: .init(snapshot: lastStepWaiting),
                        act: { app in
                            await app.wait { app.canPress("Open Chats") }
                            app.hold(app.runtime.listAccountsGate)
                            await app.press("Open Chats")
                        })
                ).shows(in: .card) { $0.showsText("Opening Chats…") },
            ]
        }

        /// Setup starts the check by itself, and it goes on until another state is chosen.
        private static func checking(_ title: String, _ note: String, _ step: OnboardingStepFfi) -> DebugScreen {
            DebugScreen(
                title, note,
                scenario(
                    setup: .init(snapshot: DebugSetup.snapshot(at: DebugSetup.step(step, .pending))),
                    script: DebugSetupScript(checksForever: true)))
        }

        private static var hoveredStep: DebugScreen {
            var scene = scenario(setup: .init(snapshot: DebugSetup.snapshot(at: DebugSetup.addProfile)))
            scene.surround = { AnyView($1.environment(\.initiallyHoveredSetupStep, .profile)) }
            return DebugScreen("reviewable row", "The pointer is over the profile step.", scene)
                .shows(in: .card) { $0.onboarding?.currentStep?.step == .profile && $0.canPress("Review and Continue") }
        }

        private static var skippedProfile: OnboardingSnapshotFfi {
            var snapshot = DebugSetup.snapshot(at: DebugSetup.step(.relays, .pending))
            snapshot.steps[0] = DebugSetup.step(.profile, .skipped)
            snapshot.steps[1] = DebugSetup.step(.follows, .skipped)
            return snapshot
        }

        /// Ready only shows after an unfinished setup, so this finishes its last step by itself.
        private static var lastStepWaiting: OnboardingSnapshotFfi {
            DebugSetup.snapshot(at: DebugSetup.step(.keyPackage, .pending))
        }

        private static var signerApproval: DebugScenario {
            scenario(
                setup: .init(
                    snapshot: DebugSetup.snapshot(at: DebugSetup.step(.keyPackage, .pending)), isExternalSigner: true),
                prepare: {
                    $0.runtime.onboardingRunGate.isEnabled = true
                    $0.runtime.nip46SessionsByAccountRef[DebugFixtures.account.label] = FakeNip46SessionHandle(
                        status: DebugFixtures.approvalStatus)
                },
                act: { stage in
                    let session = stage.runtime.nip46SessionsByAccountRef[DebugFixtures.account.label]
                    guard let handle = session as? FakeNip46SessionHandle else { return }
                    await stage.wait {
                        !handle.completedAuthRequestIds.isEmpty || !handle.cancelledRequestIds.isEmpty
                    }
                    if !handle.cancelledRequestIds.isEmpty {
                        DebugSetupScript(firstAnswers: [.keyPackage: signer(.keyPackage, .signerRejected)])
                            .install(on: stage.runtime)
                    }
                    try? await Task.sleep(for: .seconds(1))
                    stage.runtime.onboardingRunGate.release()
                }
            )
        }

        static func signer(
            _ step: OnboardingStepFfi, _ issue: OnboardingIssueFfi = .signerUnavailable
        ) -> OnboardingStepStateFfi {
            DebugSetup.step(step, .waitingForSigner, issues: [issue], actions: [.reconnectSigner, .retry])
        }

        // MARK: - Your profile

        static var couldntSaveProfile: DebugScreen {
            setup(
                "couldn’t save", "The new name couldn’t be published.",
                DebugSetup.addProfile, refusal: .Publish(details: ""),
                act: { app in
                    await app.replaceField(prompt: "Enter your name", with: "Alice")
                    _ = await app.onboarding?.saveProfile(displayName: "Alice", about: "", avatar: nil)
                }
            ).shows(in: .card, when: showsSetupError)
        }

        static var profileStep: [DebugScreen] {
            [
                setup(
                    "no profile found", "No profile was found for this key.", DebugSetup.addProfile
                )
                .council("onb-setup-profile"),
                profilePhoto(failed: false),
                profilePhoto(failed: true),
                leavingProfile(skip: false),
                leavingProfile(skip: true),
                signerStep,
                setup(
                    "review changes", "A profile is filled in but not shared yet.",
                    DebugSetup.step(.profile, .needsInput, actions: [.approveRepair, .cancelRepair]),
                    proposal: DebugSetup.profileProposal()),
                setup(
                    "update didn’t finish", "Sharing the profile was interrupted.",
                    DebugSetup.step(.profile, .retryableFailure, issues: [.interrupted], actions: [.retry]),
                    proposal: DebugSetup.profileProposal()),
                lookup("service too slow", .timedOut),
                lookup("service can’t be reached", .unreachable),
                lookup("profile can’t be read", .malformed),
                lookup("couldn’t load, other reason", .accessRestricted),
                tryingAgain(.profile),
                retryFailed,
                again(
                    "trying after an error", "Another attempt is in progress after a failure.",
                    on: retryFailed, pressing: ["Try Again"]),
                setup(
                    "couldn’t load, no way to skip", "Only Try Again is offered.",
                    DebugSetup.step(.profile, .retryableFailure, issues: [.timedOut], actions: [.retry])),
                setup(
                    "signer unavailable", "The remote signer has to answer first.",
                    signer(.profile)),
                couldntSaveProfile,
                again(
                    "saving again", "Save was pressed again after a failure.",
                    on: couldntSaveProfile, pressing: ["Save"]),
                setup(
                    "nothing to press", "Setup needs something this Mac can’t offer.",
                    DebugSetup.step(.profile, .needsInput, issues: [.missing])),
            ] + workingProfile
        }

        static var retryFailed: DebugScreen {
            setup(
                "Try Again failed", "The second attempt to look up the profile failed.",
                DebugSetup.step(
                    .profile, .retryableFailure, issues: [.timedOut], actions: [.retry, .continueWithout]),
                refusal: .TransportClosed, act: { await $0.onboarding?.retry(.profile) }
            ).shows(in: .card, when: showsSetupError)
        }

        private static func lookup(_ title: String, _ issue: OnboardingIssueFfi) -> DebugScreen {
            setup(
                title, "Looking up the profile failed. It can be skipped.",
                DebugSetup.step(.profile, .retryableFailure, issues: [issue], actions: [.retry, .continueWithout]))
        }

        // MARK: - Relays and message inbox

        private static func buttonFailed(_ step: OnboardingStepFfi) -> DebugScreen {
            setup(
                "button failed", "The recommended relays couldn’t be saved.",
                step == .inboxRelays ? DebugSetup.inboxDefaults : DebugSetup.relayDefaults,
                refusal: .TransportClosed, act: { await $0.onboarding?.useRecommendedRelays(step: step) }
            ).shows(in: .card, when: showsSetupError)
        }

        /// The two relay steps share one screen, with different words.
        static func relayStep(_ step: OnboardingStepFfi) -> [DebugScreen] {
            let endpoint = "wss://relay.example.com"
            let defaults = step == .inboxRelays ? DebugSetup.inboxDefaults : DebugSetup.relayDefaults
            let edits: [OnboardingActionFfi] = [.editRelays, .editDiscoveryRelays, .retry]
            let noList = setup("no list found", "The default relays are offered.", defaults)
            return [
                step == .relays ? noList.council("onb-setup-relays") : noList,
                setup(
                    "list needs attention", "A list exists but doesn’t work.",
                    DebugSetup.step(
                        step, .needsInput, issues: [.noUsableRoute, .paymentRequired], endpoint: endpoint,
                        actions: edits)),
                setup(
                    "couldn’t finish checking", "The usual relays didn’t answer.",
                    DebugSetup.step(
                        step, .retryableFailure, issues: [.timedOut], endpoint: endpoint,
                        actions: [.retry, .editDiscoveryRelays])),
                setup(
                    "only Try Again", "Nothing else is offered.",
                    DebugSetup.step(
                        step, .retryableFailure, issues: [.unreachable], endpoint: endpoint, actions: [.retry])),
                tryingAgain(step),
                setup("editing the list", "Opened with Edit.", defaults, mode: .editing),
                setup("searching another relay", "Opened with Find My Relays.", defaults, mode: .searching),
                setup(
                    "review changes", "A new list is ready but not shared yet.",
                    DebugSetup.step(step, .needsInput, actions: [.approveRepair, .cancelRepair]),
                    proposal: DebugSetup.relayProposal(step)),
                setup(
                    "review with a warning",
                    "A relay that may hold a newer list never answered. Saving asks first.",
                    DebugSetup.step(step, .needsInput, actions: [.approveRepair, .cancelRepair]),
                    proposal: DebugSetup.relayProposal(step, inconclusive: true)),
                setup(
                    "update didn’t finish", "Sharing the list was interrupted.",
                    DebugSetup.step(step, .retryableFailure, issues: [.publicationFailed], actions: [.retry]),
                    proposal: DebugSetup.relayProposal(step)),
                setup(
                    "update didn’t finish, signer needed",
                    "The remote signer has to answer to finish it.",
                    DebugSetup.step(
                        step, .waitingForSigner, issues: [.signerUnavailable], actions: [.reconnectSigner]),
                    proposal: DebugSetup.relayProposal(step)),
                setup("signer unavailable", "The remote signer has to answer first.", signer(step)),
                buttonFailed(step),
                again(
                    "trying the button again",
                    "Use Default Relays was pressed again after a failure.",
                    on: buttonFailed(step), pressing: ["Use Default Relays"]),
                setup(
                    "every problem", "All the problems a relay list can have, at once.",
                    DebugSetup.step(step, .needsInput, issues: everyIssue, endpoint: endpoint, actions: edits)),
                setup(
                    "nothing to press", "Setup needs something this Mac can’t offer.",
                    DebugSetup.step(step, .needsInput, issues: [.missing])),
            ]
        }

        private static let everyIssue: [OnboardingIssueFfi] = [
            .missing, .malformed, .futureDated, .invalidRelay, .retiredRelay, .unsafeRelay, .unreachable, .timedOut,
            .authenticationRequired, .paymentRequired, .accessRestricted, .rateLimited, .noUsableRoute,
            .publicationFailed, .recordChanged, .interrupted, .tooManyRelays, .discoveryIncomplete,
        ]

        // MARK: - Secure messaging

        private static let failedSecureMessaging = DebugSetup.step(
            .keyPackage, .retryableFailure, issues: [.publicationFailed], actions: [.retry])

        private static var stillCouldntPrepare: DebugScreen {
            setup(
                "Try Again failed", "The second attempt to prepare secure messaging failed.", failedSecureMessaging,
                refusal: .TransportClosed, act: { await $0.onboarding?.retry(.keyPackage) }
            ).shows(in: .card, when: showsSetupError)
        }

        static var secureMessaging: [DebugScreen] {
            [
                pressed(
                    "preparing", "Try Again was pressed and it’s being set up.",
                    on: scenario(
                        setup: .init(
                            snapshot: DebugSetup.snapshot(at: failedSecureMessaging), reviewing: .keyPackage),
                        script: DebugSetupScript(retriesForever: true)),
                    "Try Again", showing: "Preparing secure messaging…"),
                setup("couldn’t prepare", "Publishing didn’t finish.", failedSecureMessaging),
                setup(
                    "relay can’t be reached", "The relay it publishes to didn’t answer.",
                    DebugSetup.step(
                        .keyPackage, .retryableFailure, issues: [.unreachable], endpoint: "wss://relay.example.com",
                        actions: [.retry])),
                setup(
                    "signer unavailable", "The remote signer has to answer first.",
                    signer(.keyPackage)),
                setup(
                    "signer declined", "The request was turned down in the signer.",
                    signer(.keyPackage, .signerRejected)),
                reconnected(.keyPackage),
                stillCouldntPrepare,
                again(
                    "preparing after an error", "Another attempt is in progress after a failure.",
                    on: stillCouldntPrepare, pressing: ["Try Again"]),
                setup(
                    "nothing to press", "Setup needs something this Mac can’t offer.",
                    DebugSetup.step(.keyPackage, .needsInput)),
            ]
        }

        // MARK: - Chats on this Mac

        static var deviceStep: [DebugScreen] {
            [
                setup(
                    "couldn’t check", "The one state of this step people can meet.",
                    DebugSetup.step(
                        .singleDevice, .retryableFailure, issues: [.discoveryIncomplete], actions: [.retry])),
                checkingDevicesAgain,
                deviceNotice("no other device found", .noneFound),
                deviceNotice("another device may exist", .otherInstallationPossible),
                deviceNotice("couldn’t tell", .unknown),
            ]
        }

        private static func deviceNotice(
            _ title: String, _ discovery: OnboardingDeviceDiscoveryFfi
        ) -> DebugScreen {
            DebugScreen(
                "\(title) (not used)",
                "People don’t see this today: with device linking on, setup moves past it by itself.",
                scenario(
                    setup: .init(
                        snapshot: DebugSetup.snapshot(
                            at: DebugSetup.step(.singleDevice, .needsInput, actions: [.continueAnyway, .retry]),
                            notice: OnboardingSingleDeviceNoticeFfi(
                                discovery: discovery, otherPackages: [], discoveryComplete: discovery != .unknown,
                                acknowledgedAt: nil)),
                        reviewing: .singleDevice),
                    prepare: { $0.runtime.deviceGroupsEnabled = false }
                ))
        }

        // MARK: - People you follow

        static var followsStep: [DebugScreen] {
            [
                setup(
                    "couldn’t check", "Usually skipped by itself. Shown only when it can’t be.",
                    DebugSetup.step(.follows, .retryableFailure, issues: [.timedOut], actions: [.retry])),
                setup(
                    "signer unavailable", "The remote signer has to answer first.",
                    signer(.follows)),
            ]
        }

    }
#endif
