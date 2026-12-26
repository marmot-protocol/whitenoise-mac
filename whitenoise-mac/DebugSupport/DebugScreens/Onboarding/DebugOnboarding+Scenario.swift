// coverage:ignore-file
//
//  DebugOnboarding+Scenario.swift
//
//  Builds the onboarding states: the Welcome card or account setup, over a runtime that answers every
//  button.
//

#if DEBUG
    import MarmotKit
    import SwiftUI

    extension DebugOnboarding {
        /// Account setup shown straight away, skipping sign-in.
        struct Setup {
            var snapshot: OnboardingSnapshotFfi
            var reviewing: OnboardingStepFfi?
            var relayMode: AccountSetupRelayStep.Mode = .overview
            var isExternalSigner = false
            var photo: SignUpProfileImage?
            var photoError: String?
        }

        static func scenario(
            isOffline: Bool = false, setup: Setup? = nil, script: DebugSetupScript = DebugSetupScript(),
            prepare: @escaping @MainActor (DebugApp) -> Void = { _ in },
            act: @escaping @MainActor (DebugApp) async -> Void = { _ in }
        ) -> DebugScenario {
            var scenario = DebugScenario(
                start: setup == nil ? .signedOut : .setup,
                isOffline: isOffline,
                prepare: { app in
                    app.runtime.nip46SessionFactory = { _ in DebugFixtures.signer(answersAfter: .seconds(1.5)) }
                    script.install(on: app.runtime)
                    if let setup {
                        app.runtime.onboardingState = setup.snapshot
                        app.runtime.onboardingStateOnBegin = DebugSetup.untouched
                    }
                    prepare(app)
                },
                act: act
            )
            guard let setup else { return scenario }
            scenario.profiles = [DebugFixtures.makeAccount(external: setup.isExternalSigner)]
            guard let step = setup.reviewing else { return scenario }
            scenario.arrange = { app in
                await app.wait { app.onboarding?.snapshot != nil }
                app.onboarding?.review(step)
            }
            if setup.relayMode != .overview || setup.photo != nil || setup.photoError != nil {
                scenario.standIn = { AnyView(DebugReviewStep(app: $0, step: step, setup: setup)) }
            }
            return scenario
        }

        /// Add Profile, opened from the chats of the profile already on this Mac.
        static func addingProfile(
            act: @escaping @MainActor (DebugApp) async -> Void = { _ in }
        ) -> DebugScenario {
            DebugScenario(
                profiles: [DebugFixtures.otherAccount],
                prepare: { app in
                    app.runtime.nip46SessionFactory = { _ in DebugFixtures.signer(answersAfter: .seconds(1.5)) }
                    app.runtime.onboardingStateOnBegin = DebugSetup.untouched
                    DebugSetupScript().install(on: app.runtime)
                },
                act: { app in
                    app.addProfile.begin(in: app.workspace)
                    await act(app)
                }
            )
        }
    }

    extension DebugApp {
        /// Fills in a signer link and stops at the permissions.
        func openSignerPermissions(_ handle: FakeNip46SessionHandle) async {
            // Trying again after this one connects.
            runtime.nip46SessionFactory = nil
            runtime.nextNip46Session = handle
            workspace.showRemoteSigner(pastedLink: DebugFixtures.signerLink)
            await wait {
                if case .reviewPermissions = workspace.remoteSignerSignIn.step { return true }
                return false
            }
        }

        /// Fills in a signer link and approves, as pressing the button does.
        func connectSigner(_ handle: FakeNip46SessionHandle) async {
            await openSignerPermissions(handle)
            workspace.remoteSignerSignIn.approveAndConnect(
                adopt: { [session, workspace] in
                    await session.completeNip46SignInFromWindow(session: $0, in: workspace)
                },
                onAccountUnlinked: { [session] in session.deviceUnlinks.present($0) }
            )
        }
    }

    /// The setup card opened after picking a photo or opening a relay editor with a
    /// press.
    private struct DebugReviewStep: View {
        let app: DebugApp
        let step: OnboardingStepFfi
        let setup: DebugOnboarding.Setup
        /// Once the step is left, everything is as the app shows it, also when it is opened again.
        @State private var isFirstVisit = true

        /// Setup finished, or its sign-in was cancelled: the app goes on by itself from there.
        private var isOver: Bool {
            app.onboarding?.snapshot == nil || app.onboarding?.canEnterChats == true
        }

        var body: some View {
            OnboardingCard {
                if let coordinator = app.onboarding, coordinator.snapshot != nil {
                    if !isFirstVisit || coordinator.reviewingStep != step {
                        AccountSetupView(model: coordinator)
                            .onAppear { isFirstVisit = false }
                    } else {
                        Group {
                            if step == .profile {
                                AccountSetupProfileStep(
                                    model: coordinator, avatar: setup.photo, photoError: setup.photoError)
                            } else {
                                AccountSetupRelayStep(model: coordinator, step: step, initialMode: setup.relayMode)
                            }
                        }
                        .environment(
                            \.accountSetupStepProgress,
                            AccountSetupStepProgressContext(
                                guide: AccountSetupGuide(
                                    snapshot: coordinator.settledSnapshot, recoveryRequired: false,
                                    acknowledgesSingleDeviceAutomatically: true),
                                step: step)
                        )
                    }
                } else {
                    OnboardingLoadingPane()
                }
            }
            .onboardingCardWindow()
            .wnInputFocusStyle(.halo)
            .onChange(of: isOver) { if isOver { app.closeStandIn() } }
        }
    }

    #Preview("Relay step, loading") {
        let app = DebugApp(DebugScenario(start: .setup))
        DebugReviewStep(app: app, step: .relays, setup: .init(snapshot: DebugSetup.untouched, relayMode: .editing))
            .environment(app.workspace)
            .environment(app.session)
    }
#endif
