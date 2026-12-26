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
            _ title: String, _ note: String, on base: DebugScenario, _ control: String, showing text: String,
            in place: DebugPlace = .card
        ) -> DebugScreen {
            var scene = base
            scene.act = { app in
                await base.act(app)
                await app.wait { app.canPress(control) }
                // A step that is still settling can miss the first press.
                for _ in 0..<5 where !Task.isCancelled && !app.showsText(text) {
                    await app.press(control)
                    for _ in 0..<20 where !Task.isCancelled && !app.showsText(text) {
                        try? await Task.sleep(for: .milliseconds(75))
                    }
                }
            }
            return DebugScreen(title, note, scene).shows(in: place) { $0.showsText(text) }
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
            .shows(in: .card) { $0.heldChatReads.first?.didReach == true && $0.showsText("Checking Link") }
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

        static func profilePhoto(failed: Bool) -> DebugScreen {
            let error = UserFacingError.message(for: CocoaError(.fileReadCorruptFile))
            return DebugScreen(
                failed ? "unreadable photo" : "photo chosen",
                failed ? "The chosen photo couldn’t be read." : "The photo is cropped and ready to save.",
                scenario(
                    setup: .init(
                        snapshot: DebugSetup.snapshot(at: DebugSetup.addProfile), reviewing: .profile,
                        photo: failed ? nil : DebugFixtures.photo(), photoError: failed ? error : nil))
            )
            .shows(in: .card) { $0.shows(failed ? error : "Remove Photo") }
        }

        static func leavingProfile(skip: Bool) -> DebugScreen {
            pressed(
                skip ? "skip with edits" : "back with edits",
                skip ? "Not Now asks before dropping the new photo." : "Back asks before discarding the new photo.",
                on: profilePhoto(failed: false).scenario, skip ? "Not Now" : "Back to Setup",
                showing: skip ? "Discard and Skip" : "Discard", in: .cardWithAlert)
        }

        static func workingProfile(skipping: Bool) -> DebugScreen {
            DebugScreen(
                skipping ? "skipping" : "checking again",
                skipping ? "Not Now was pressed and setup is moving on." : "Setup is looking for the profile again.",
                scenario(
                    setup: .init(snapshot: DebugSetup.snapshot(at: DebugSetup.addProfile), reviewing: .profile),
                    script: DebugSetupScript(holdStep: true),
                    act: { app in
                        if skipping { await app.press("Not Now") } else { await app.onboarding?.retry(.profile) }
                    })
            ).shows(in: .card) {
                $0.onboarding?.reviewingStep == .profile && $0.onboarding?.isBusy == true
                    && $0.runtime.onboardingRunGate.didReach
            }
        }

        static var signerStep: DebugScreen {
            DebugScreen(
                "approve while checking", "The signer needs approval while the profile is being checked.",
                scenario(
                    setup: .init(
                        snapshot: DebugSetup.snapshot(at: DebugSetup.addProfile), reviewing: .profile,
                        isExternalSigner: true),
                    script: DebugSetupScript(holdStep: true),
                    prepare: {
                        $0.runtime.nip46SessionsByAccountRef[DebugFixtures.account.label] = FakeNip46SessionHandle(
                            status: DebugFixtures.approvalStatus)
                    },
                    act: { await $0.onboarding?.retry(.profile) })
            )
            .shows(in: .card) { $0.onboarding?.reviewingStep == .profile && $0.onboarding?.signerAuthChallenge != nil }
        }

        static var relayEdits: [DebugScreen] {
            [
                editingRelay("invalid address", "Review Changes found an invalid relay address."),
                editingRelay("discard changes", "Cancel asks before dropping the new relay.", discard: true),
                editingRelay("invalid search", "The address entered for the search isn’t a relay URL.", search: true),
                pressed(
                    "save anyway", "The latest relay list couldn’t be confirmed.",
                    on: scenario(
                        setup: .init(
                            snapshot: DebugSetup.snapshot(
                                at:
                                    DebugSetup.step(.relays, .needsInput, actions: [.approveRepair, .cancelRepair]),
                                proposal: DebugSetup.relayProposal(.relays, inconclusive: true)), reviewing: .relays)),
                    "Save Relay Changes", showing: "Save Anyway", in: .cardWithAlert),
            ]
        }

        static func editingRelay(_ title: String, _ note: String, search: Bool = false, discard: Bool = false)
            -> DebugScreen
        {
            let scene = scenario(
                setup: .init(
                    snapshot: DebugSetup.snapshot(at: DebugSetup.relayDefaults),
                    reviewing: .relays, relayMode: search ? .searching : .editing),
                act: { app in
                    await app.replaceField(
                        prompt: "wss://relay.example.com",
                        with: discard ? "wss://garden.example.org" : "relay with spaces")
                    await app.wait { app.showsText(discard ? "garden.example.org" : "relay with spaces") }
                })
            return pressed(
                title, note, on: scene, discard ? "Cancel" : search ? "Search Relay" : "Review Changes",
                showing: discard ? "Discard" : "Enter a valid relay URL", in: discard ? .cardWithAlert : .card)
        }
    }
#endif
