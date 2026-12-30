// coverage:ignore-file
//
//  DebugOnboarding+Editing.swift
//
//  Answers on the card that depend on a press or an unfinished change.
//

#if DEBUG
    import AppKit
    import MarmotKit

    extension DebugOnboarding {
        static func pressed(
            _ title: String, _ note: String, on base: DebugScenario, _ control: String,
            showing text: @autoclosure @escaping @MainActor () -> String,
            inline alternative: String? = nil, in place: DebugPlace = .card
        ) -> DebugScreen {
            var scene = base
            scene.act = { app in
                await base.act(app)
                await app.wait { alternative.map(app.shows) == true || app.canPress(control) }
                if alternative.map(app.shows) == true { return }
                await pressUntilShown(control, in: app, showing: text)
            }
            return DebugScreen(title, note, scene).shows(in: place) { app in
                alternative.map(app.shows) == true || app.showsText(text())
            }
        }

        private static func pressUntilShown(
            _ control: String, in app: DebugApp, showing text: @MainActor () -> String
        ) async {
            // A step that is still settling can miss the first press.
            for _ in 0..<5 where !Task.isCancelled && !app.showsText(text()) {
                await app.press(control)
                for _ in 0..<20 where !Task.isCancelled && !app.showsText(text()) {
                    try? await Task.sleep(for: .milliseconds(75))
                }
            }
        }

        static var checkingLink: DebugScreen {
            DebugScreen(
                "checking link", "Continue is checking what the signer needs.",
                scenario(
                    prepare: { app in
                        let gate = BlockingFfiGate()
                        app.hold(gate)
                        app.runtime.nip46SessionFactory = { _ in
                            gate.passIfArmed()
                            return DebugFixtures.signer(answersAfter: .seconds(1))
                        }
                        app.workspace.showRemoteSigner()
                        app.workspace.remoteSignerSignIn.bunkerLink = DebugFixtures.signerLink
                    }, act: { await $0.press("onboarding.bunker-continue") })
            )
            .shows(in: .card) { $0.heldChatReads.first?.didReach == true && $0.showsText("Checking Link…") }
        }

        static var permissions: DebugScenario {
            scenario(act: { await $0.openSignerPermissions(DebugFixtures.signer(answersAfter: .seconds(1.5))) })
        }

        static var permissionLoss: DebugScreen {
            var scene = permissions
            scene.act = { app in
                await permissions.act(app)
                app.workspace.isOffline = true
            }
            return DebugScreen("permissions offline", "The connection dropped before approval.", scene)
                .shows(in: .card) {
                    $0.workspace.isOffline && $0.shows("onboarding.bunker-approve")
                        && !$0.canPress("onboarding.bunker-approve")
                }
        }

        // The draft stores a message, not a file. Use the copy shipped with the selected version.
        static var unreadablePhotoMessage: String {
            let key = "This photo couldn’t be opened. Choose another photo."
            let fallback = UserFacingError.message(for: CocoaError(.fileReadCorruptFile))
            let message = Bundle.main.localizedString(forKey: key, value: fallback, table: nil)
            return message == fallback ? fallback : L10n.string(key)
        }

        static func profilePhoto(failed: Bool) -> DebugScreen {
            return DebugScreen(
                failed ? "unreadable photo" : "photo chosen",
                failed ? "The chosen photo couldn’t be read." : "The photo is cropped and ready to save.",
                scenario(
                    setup: .init(
                        snapshot: DebugSetup.snapshot(at: DebugSetup.addProfile), reviewing: .profile,
                        photo: failed ? nil : DebugFixtures.photo(), hasUnreadablePhoto: failed))
            )
            .shows(in: .card) { app in
                if failed { return app.shows(unreadablePhotoMessage) }
                // A draft photo shows Change Photo as a menu or, in older builds, Remove Photo beside it.
                return app.shows("Change Photo") || app.shows("Remove Photo")
            }
        }

        static func leavingProfile(skip: Bool) -> DebugScreen {
            pressed(
                skip ? "skip with edits" : "back with edits",
                skip ? "Not Now asks before dropping the new photo." : "Back asks before discarding the new photo.",
                on: profilePhoto(failed: false).scenario, skip ? "Not Now" : "Back to Setup",
                showing: skip ? "Discard and Skip" : "Discard", in: .cardWithAlert)
        }

        /// The button pressed once more after it failed. The coordinator retains the earlier error.
        static func again(
            _ title: String, _ note: String, on base: DebugScreen, pressing buttons: [String]
        ) -> DebugScreen {
            base.askingAgain(
                title, note, retainedFailure: { $0.onboarding?.error != nil },
                asking: { app in
                    DebugSetupScript(holdStep: true).install(on: app.runtime)
                    for button in buttons {
                        await app.wait { app.canPress(button) }
                        await app.press(button)
                    }
                }, isAsking: { $0.onboarding?.isBusy == true && $0.runtime.onboardingRunGate.didReach })
        }

        /// A button that was pressed, with what it asked for still going on.
        static func held(
            _ title: String, _ note: String, on base: DebugScenario, pressing buttons: [String],
            step: OnboardingStepFfi = .relays
        ) -> DebugScreen {
            var scene = base
            scene.act = { app in
                await base.act(app)
                for button in buttons {
                    await app.wait { app.canPress(button) }
                    await app.press(button)
                }
            }
            return DebugScreen(title, note, scene).shows(in: .card) {
                $0.onboarding?.reviewingStep == step && $0.onboarding?.isBusy == true
                    && $0.runtime.onboardingRunGate.didReach
            }
        }

        static var workingProfile: [DebugScreen] {
            [
                held(
                    "skipping", "Not Now was pressed and setup is moving on.",
                    on: scenario(
                        setup: .init(snapshot: DebugSetup.snapshot(at: DebugSetup.addProfile), reviewing: .profile),
                        script: DebugSetupScript(holdStep: true)),
                    pressing: ["Not Now"], step: .profile),
                held(
                    "saving", "Save was pressed and the profile is being shared.",
                    on: scenario(
                        setup: .init(
                            snapshot: DebugSetup.snapshot(at: DebugSetup.addProfile), reviewing: .profile,
                            photo: DebugFixtures.photo()),
                        script: DebugSetupScript(holdStep: true)),
                    pressing: ["Save"], step: .profile),
            ]
        }

        static var signerStep: DebugScreen {
            DebugScreen(
                "approve while saving", "The signer needs approval before the profile can be shared.",
                scenario(
                    setup: .init(
                        snapshot: DebugSetup.snapshot(at: DebugSetup.addProfile), reviewing: .profile,
                        isExternalSigner: true, photo: DebugFixtures.photo()),
                    script: DebugSetupScript(holdStep: true),
                    prepare: {
                        $0.runtime.nip46SessionsByAccountRef[DebugFixtures.account.label] = FakeNip46SessionHandle(
                            status: DebugFixtures.approvalStatus)
                    },
                    act: { app in
                        await app.wait { app.canPress("Save") }
                        await app.press("Save")
                    })
            )
            .shows(in: .card) { $0.onboarding?.reviewingStep == .profile && $0.onboarding?.signerAuthChallenge != nil }
        }

        static var relayEdits: [DebugScreen] {
            [
                editingRelay("invalid address", "Review Changes found an invalid relay address."),
                editingRelay("discard changes", "Cancel asks before dropping the new relay.", discard: true),
                editingRelay("invalid search", "The address entered for the search isn’t a relay URL.", search: true),
                held(
                    "searching", "The relay that was entered is being searched.",
                    on: typingRelay("wss://garden.example.org", search: true), pressing: ["Search Relay"]),
                failedSearch,
                again(
                    "searching again", "Search Relay was pressed again after a failure.",
                    on: failedSearch,
                    pressing: ["Search Relay"]),
                held(
                    "reviewing changes", "Review Changes was pressed and the new list is being checked.",
                    on: typingRelay("wss://garden.example.org"), pressing: ["Review Changes"]),
                failedReview,
                again(
                    "reviewing again", "Review Changes was pressed again after a failure.",
                    on: failedReview, pressing: ["Review Changes"]),
                setup(
                    "review changes, same role", "Every relay in the new list is for reading and writing.",
                    DebugSetup.step(.relays, .needsInput, actions: [.approveRepair, .cancelRepair]),
                    proposal: DebugSetup.relayProposal(
                        .relays, writes: ["wss://relay.example.com", "wss://nos.example.net"])),
                DebugScreen(
                    "save anyway", "The latest relay list couldn’t be confirmed.",
                    unconfirmedRelays().then { await askToSaveRelays($0) }
                ).shows(in: .cardWithAlert) { $0.canPress("Save Anyway") },
                held(
                    "saving anyway", "Save Anyway was pressed and the list is being shared.",
                    on: unconfirmedRelays(hold: true).then { await askToSaveRelays($0) }, pressing: ["Save Anyway"]),
                failedSave,
                failedSave.askingAgain(
                    "saving anyway again", "Save Anyway was pressed again after a failure.",
                    retainedFailure: { $0.onboarding?.error != nil },
                    asking: { app in
                        DebugSetupScript(holdStep: true).install(on: app.runtime)
                        await saveAnyway(app)
                    }, isAsking: { $0.onboarding?.isBusy == true && $0.runtime.onboardingRunGate.didReach }),
            ]
        }

        private static var failedSearch: DebugScreen {
            failedRelay("search failed", "The relay that was entered couldn’t be searched.", search: true)
        }

        private static var failedReview: DebugScreen {
            failedRelay("review failed", "The new list couldn’t be checked.", search: false)
        }

        private static func failedRelay(_ title: String, _ note: String, search: Bool) -> DebugScreen {
            let typed = typingRelay("wss://garden.example.org", search: search, refusal: .TransportClosed)
            let button = search ? "Search Relay" : "Review Changes"
            return DebugScreen(
                title, note,
                typed.then { app in
                    await typed.act(app)
                    await app.wait { app.canPress(button) }
                    await app.press(button)
                }
            ).shows(in: .card) { app in
                guard let error = app.onboarding?.error else { return false }
                if search && app.showsText("Relay Search Didn’t Finish") {
                    return app.showsText("Please check your connection and try again.")
                }
                let previousTitle = search ? "Couldn’t Find Your Relay Settings" : "Choose Your Relay List"
                return app.showsText(error)
                    && (app.showsText(previousTitle) || (!search && app.showsText("Couldn’t Review Relay Changes")))
            }
        }

        static var failedSave: DebugScreen {
            let list = unconfirmedRelays(refusal: .TransportClosed)
            return DebugScreen(
                "couldn’t save anyway", "Save Anyway was pressed and the list couldn’t be shared.",
                list.then { app in
                    await list.act(app)
                    await saveAnyway(app)
                }
            ).shows(in: .card) { app in
                guard let error = app.onboarding?.error else { return false }
                return app.showsText(error)
            }
        }

        /// Only newer versions mark the confirmation step with an ellipsis.
        private static func askToSaveRelays(_ app: DebugApp) async {
            let titles = ["Save Relay Changes…", "Save Relay Changes"]
            await app.wait { titles.contains(where: app.canPress) }
            guard !Task.isCancelled, let title = titles.first(where: app.canPress) else { return }
            await pressUntilShown(title, in: app) { "Save Anyway" }
        }

        private static func saveAnyway(_ app: DebugApp) async {
            await askToSaveRelays(app)
            await app.wait { app.canPress("Save Anyway") }
            guard !Task.isCancelled else { return }
            await app.press("Save Anyway")
        }

        static func unconfirmedRelays(hold: Bool = false, refusal: MarmotKitError? = nil) -> DebugScenario {
            scenario(
                setup: .init(
                    snapshot: DebugSetup.snapshot(
                        at: DebugSetup.step(.relays, .needsInput, actions: [.approveRepair, .cancelRepair]),
                        proposal: DebugSetup.relayProposal(.relays, inconclusive: true)), reviewing: .relays),
                script: DebugSetupScript(refusal: refusal, holdStep: hold))
        }

        private static func typingRelay(
            _ address: String, search: Bool = false, refusal: MarmotKitError? = nil
        ) -> DebugScenario {
            scenario(
                setup: .init(
                    snapshot: DebugSetup.snapshot(at: DebugSetup.relayDefaults),
                    reviewing: .relays, relayMode: search ? .searching : .editing),
                script: DebugSetupScript(refusal: refusal, holdStep: refusal == nil),
                act: { app in
                    if !search {
                        // Some versions start with an empty list, others with a blank field.
                        await app.wait { app.canPress("Add Relay") }
                        if app.showsText("No relays added") { await app.press("Add Relay") }
                    }
                    await app.replaceField(prompt: "wss://relay.example.com", with: address)
                    await app.wait { app.showsText(address) }
                })
        }

        static func editingRelay(_ title: String, _ note: String, search: Bool = false, discard: Bool = false)
            -> DebugScreen
        {
            let scene = typingRelay(discard ? "wss://garden.example.org" : "relay with spaces", search: search)
            return pressed(
                title, note, on: scene, discard ? "Cancel" : search ? "Search Relay" : "Review Changes",
                showing: discard ? "Discard" : "Enter a valid relay URL", in: discard ? .cardWithAlert : .card)
        }
    }
#endif
