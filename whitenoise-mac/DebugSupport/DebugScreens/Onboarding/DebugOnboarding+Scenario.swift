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
            var hasUnreadablePhoto = false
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
                app.setupStepStart = .init(
                    relayMode: setup.relayMode, photo: setup.photo,
                    photoError: setup.hasUnreadablePhoto ? unreadablePhotoMessage : nil)
                app.onboarding?.review(step)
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
#endif
