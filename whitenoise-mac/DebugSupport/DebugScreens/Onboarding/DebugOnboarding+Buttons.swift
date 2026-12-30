// coverage:ignore-file
//
//  DebugOnboarding+Buttons.swift
//
//  Setup buttons at work: the ones beside the main button, the ones pressed after something failed, and
//  Cancel Sign-In where setup has already stopped.
//

#if DEBUG
    import MarmotKit

    extension DebugOnboarding {
        static var workingProfileButtons: [DebugScreen] {
            [
                again(
                    "skipping after an error",
                    "Not Now was pressed after saving failed.",
                    on: couldntSaveProfile, pressing: ["Not Now", "Discard and Skip"]),
                held(
                    "skipping a failed lookup", "Not Now was pressed on a profile that couldn’t be looked up.",
                    on: stopped(at: failedLookup), pressing: ["Not Now"], step: .profile),
                again(
                    "skipping after Try Again failed", "Not Now was pressed after a failure.",
                    on: retryFailed, pressing: ["Not Now"]),
                held(
                    "discarding changes", "Discard Changes was pressed on the filled-in profile.",
                    on: stopped(
                        at: DebugSetup.step(.profile, .needsInput, actions: [.approveRepair, .cancelRepair]),
                        proposal: DebugSetup.profileProposal()),
                    pressing: ["Discard Changes"], step: .profile),
                held(
                    "finishing the update", "Try Again was pressed on an update that was interrupted.",
                    on: stopped(
                        at: DebugSetup.step(.profile, .retryableFailure, issues: [.interrupted], actions: [.retry]),
                        proposal: DebugSetup.profileProposal()),
                    pressing: ["Try Again"], step: .profile),
                reconnected(.profile),
                reconnected(.profile, afterAnError: true),
            ]
        }

        static var workingRelayButtons: [DebugScreen] {
            [
                held(
                    "using the default relays", "Use Default Relays was pressed and the list is being put together.",
                    on: stopped(at: DebugSetup.relayDefaults), pressing: ["Use Default Relays"]),
                editingProposal("editing several relays", "Each relay can be removed.", count: 3),
                editingProposal(
                    "editing the longest list", "The list has reached its limit of 16 relays.",
                    count: AccountSetupRelayDraft.selectionLimit),
                held(
                    "discarding changes", "Discard Changes was pressed on the new list.",
                    on: unconfirmedRelays(hold: true), pressing: ["Discard Changes"]),
                again(
                    "discarding after an error", "Discard Changes was pressed after a failure.",
                    on: failedSave, pressing: ["Discard Changes"]),
                held(
                    "trying again beside other choices", "Try Again was pressed above Search Default Relays.",
                    on: stopped(
                        at: DebugSetup.step(
                            .relays, .retryableFailure, issues: [.timedOut], endpoint: "wss://relay.example.com",
                            actions: [.retry, .editDiscoveryRelays])),
                    pressing: ["Try Again"]),
                held(
                    "finishing the update", "Try Again was pressed on an update that was interrupted.",
                    on: stopped(
                        at: DebugSetup.step(
                            .relays, .retryableFailure, issues: [.publicationFailed], actions: [.retry]),
                        proposal: DebugSetup.relayProposal(.relays)),
                    pressing: ["Try Again"]),
            ]
        }

        /// Edit Relays, pressed on a list that was about to be shared.
        private static func editingProposal(_ title: String, _ note: String, count: Int) -> DebugScreen {
            let relays = (1...count).map { "wss://relay\($0).example.com" }
            let review = setup(
                title, note, DebugSetup.step(.relays, .needsInput, actions: [.approveRepair, .cancelRepair]),
                proposal: DebugSetup.relayProposal(.relays, reads: relays, writes: Array(relays.prefix(2))))
            return DebugScreen(
                title, note,
                review.scenario.then { app in
                    await app.wait { app.canPress("Edit Relays") }
                    await app.press("Edit Relays")
                    await app.wait { app.canPress("Remove") }
                    if count == AccountSetupRelayDraft.selectionLimit { await app.scrollCardToEnd() }
                }
            ).shows(in: .card) { app in
                app.canPress("Review Changes") && app.canPress("Remove")
                    && app.canPress("Add Relay") == (count < AccountSetupRelayDraft.selectionLimit)
            }
        }

        static var checkingDevicesAgain: DebugScreen {
            held(
                "checking again", "Try Again was pressed and the step is being checked.",
                on: stopped(
                    at: DebugSetup.step(
                        .singleDevice, .retryableFailure, issues: [.discoveryIncomplete], actions: [.retry])),
                pressing: ["Try Again"], step: .singleDevice)
        }

        /// The signer was connected again, and setup goes on with the step that needed it by itself.
        static func reconnected(_ step: OnboardingStepFfi, afterAnError: Bool = false) -> DebugScreen {
            let base = setup(
                "signer connected again", "The step that needed the signer is being tried again by itself.",
                signer(step), refusal: afterAnError ? .TransportClosed : nil,
                act: { app in
                    if afterAnError { await app.onboarding?.retry(step) }
                })
            return DebugScreen(
                afterAnError ? "\(base.title) after an error" : base.title,
                afterAnError ? "\(base.note) The previous attempt failed." : base.note,
                base.scenario.then { app in
                    await base.scenario.act(app)
                    await app.wait {
                        app.onboarding?.reviewingStep == step && (!afterAnError || showsSetupError(app))
                    }
                    guard !Task.isCancelled else { return }
                    DebugSetupScript(holdStep: true).install(on: app.runtime)
                    app.onboarding?.beginReconnectSigner(for: step)
                    await app.onboarding?.finishReconnectSigner(for: step)
                }
            ).shows(in: .card) { app in
                app.onboarding?.isBusy == true && app.runtime.onboardingRunGate.didReach
                    && (app.onboarding?.error != nil) == afterAnError
            }
        }

        // MARK: - Cancel Sign-In

        /// Cancelling sign-in, confirmed on a state where setup has already stopped.
        static func cancelling(
            _ title: String, _ note: String, on base: DebugScreen, in place: DebugPlace = .card
        ) -> DebugScreen {
            DebugScreen(
                title, note,
                base.scenario.then { app in
                    await base.scenario.act(app)
                    await app.wait { app.onboarding?.canStartSessionCommand == true }
                    await cancelSignIn(app)
                }
            ).shows(in: place, when: isCancellingSignIn)
        }

        static func couldntCancel(_ note: String, on base: DebugScreen) -> DebugScreen {
            DebugScreen(
                "couldn’t cancel", note,
                base.scenario.then { app in
                    await base.scenario.act(app)
                    await app.wait { app.onboarding?.canStartSessionCommand == true }
                    app.runtime.beforeOnboardingCancel = { throw MarmotKitError.TransportClosed }
                    _ = await app.onboarding?.cancel()
                }
            ).shows(in: .card, when: showsSetupError)
        }

        // MARK: - Where they start

        private static let failedLookup = DebugSetup.step(
            .profile, .retryableFailure, issues: [.timedOut], actions: [.retry, .continueWithout])

        /// A step's own screen, where whatever is pressed goes on until the state is left.
        private static func stopped(
            at step: OnboardingStepStateFfi, proposal: OnboardingRepairProposalFfi? = nil
        ) -> DebugScenario {
            scenario(
                setup: .init(snapshot: DebugSetup.snapshot(at: step, proposal: proposal), reviewing: step.step),
                script: DebugSetupScript(holdStep: true))
        }
    }
#endif
