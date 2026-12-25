// coverage:ignore-file
//
//  DebugOnboardingStage.swift
//
//  Shows the real onboarding card for one state, over a made-up profile and a runtime that answers
//  its buttons.
//

#if DEBUG
    import MarmotKit
    import SwiftUI

    /// One onboarding state: what stands behind it, and what happens once it is on screen.
    struct DebugOnboardingScenario {
        /// Account setup shown straight away, skipping sign-in.
        struct Setup {
            var snapshot: OnboardingSnapshotFfi
            var reviewing: OnboardingStepFfi?
            var relayMode: AccountSetupRelayStep.Mode = .overview
            var isExternalSigner = false
        }

        var isOffline = false
        /// Another profile is already signed in, as when adding one.
        var hasOtherProfile = false
        var setup: Setup?
        var script = DebugSetupScript()
        /// Set up before the card is drawn.
        var prepare: @MainActor (DebugOnboardingStageModel) -> Void = { _ in }
        /// Runs once the card is on screen, until another state is chosen.
        var act: @MainActor (DebugOnboardingStageModel) async -> Void = { _ in }
    }

    @Observable
    final class DebugOnboardingStageModel {
        let runtime: FakeMarmotRuntime
        let workspace: WorkspaceState
        let session = SessionState()
        let scenario: DebugOnboardingScenario
        private(set) var coordinator: OnboardingCoordinator?

        init(_ scenario: DebugOnboardingScenario) {
            self.scenario = scenario
            runtime = DebugFixtures.makeRuntime(accounts: scenario.hasOtherProfile ? [DebugFixtures.otherAccount] : [])
            workspace = DebugFixtures.makeWorkspace(runtime: runtime, signedIn: scenario.hasOtherProfile)
            workspace.phase = .onboarding
            workspace.isOffline = scenario.isOffline
            runtime.nip46SessionFactory = { _ in DebugFixtures.signer(answersAfter: .seconds(1.5)) }
            scenario.script.install(on: runtime)
            if let setup = scenario.setup {
                runtime.onboardingState = setup.snapshot
                coordinator = OnboardingCoordinator(
                    accountRef: DebugFixtures.account.label, runtime: runtime,
                    isExternalSigner: setup.isExternalSigner)
            }
            scenario.prepare(self)
        }

        var hasOpenedChats: Bool {
            workspace.phase == .ready || coordinator?.canEnterChats == true
        }

        func run() async {
            if let coordinator, let setup = scenario.setup {
                coordinator.start()
                await wait { coordinator.snapshot != nil }
                if let step = setup.reviewing { coordinator.review(step) }
            }
            await scenario.act(self)
        }

        /// What the app shell does once sign-in has an account: follow its setup.
        func followSignedInAccount() {
            guard let account = workspace.activeAccount else { return }
            if let coordinator {
                coordinator.resumeAfterCancelledSignIn()
            } else {
                let coordinator = OnboardingCoordinator(
                    accountRef: account.accountRef, runtime: runtime, isExternalSigner: account.externalSigning)
                self.coordinator = coordinator
                coordinator.start()
            }
        }

        /// Lets go of anything the state holds open, so nothing is left waiting behind the window.
        func finish() {
            coordinator?.stop()
            workspace.remoteSignerSignIn.reset()
            runtime.loginGate.release()
            runtime.createIdentityGate.release()
            runtime.onboardingRunGate.release()
        }

        func wait(until condition: () -> Bool) async {
            while !Task.isCancelled, !condition() {
                try? await Task.sleep(for: .milliseconds(30))
            }
        }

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

    struct DebugOnboardingStage: View {
        let scenario: DebugOnboardingScenario

        var body: some View {
            DebugLazyStage {
                DebugOnboardingStageModel(scenario)
            } content: {
                DebugOnboardingStageContent(model: $0)
            }
        }
    }

    private struct DebugOnboardingStageContent: View {
        let model: DebugOnboardingStageModel

        var body: some View {
            Group {
                if model.hasOpenedChats {
                    DebugEndCard(title: "Chats open here")
                } else if let coordinator = model.coordinator, let setup = model.scenario.setup,
                    setup.relayMode != .overview, let step = setup.reviewing
                {
                    DebugRelayStep(coordinator: coordinator, step: step, mode: setup.relayMode)
                } else {
                    OnboardingView(model: model.coordinator)
                        .environment(\.onboardingPresentation, .sheet)
                }
            }
            .deviceUnlinkAlert(
                model.session.deviceUnlinks,
                accountName: { _ in DebugFixtures.profileName },
                onRemove: { _ in },
                onLater: { _ in }
            )
            .environment(model.workspace)
            .environment(model.session)
            .task { await model.run() }
            .onChange(of: model.workspace.activeAccount?.id) { model.followSignedInAccount() }
            .onDisappear { model.finish() }
        }
    }

    /// A relay step opened on its editor or its search, which the app only reaches with a press.
    private struct DebugRelayStep: View {
        let coordinator: OnboardingCoordinator
        let step: OnboardingStepFfi
        let mode: AccountSetupRelayStep.Mode

        var body: some View {
            OnboardingCard {
                if coordinator.snapshot == nil {
                    OnboardingLoadingPane()
                } else if coordinator.reviewingStep == nil {
                    AccountSetupView(model: coordinator)
                } else {
                    AccountSetupRelayStep(model: coordinator, step: step, initialMode: mode)
                        .environment(
                            \.accountSetupStepProgress,
                            AccountSetupStepProgressContext(
                                guide: AccountSetupGuide(
                                    snapshot: coordinator.settledSnapshot, recoveryRequired: false,
                                    acknowledgesSingleDeviceAutomatically: true),
                                step: step)
                        )
                }
            }
            .wnInputFocusStyle(.halo)
        }
    }

    #Preview("Sign In") {
        DebugOnboardingStage(scenario: DebugOnboardingScenario(prepare: { $0.workspace.showLogin() }))
            .padding(40)
    }
#endif
