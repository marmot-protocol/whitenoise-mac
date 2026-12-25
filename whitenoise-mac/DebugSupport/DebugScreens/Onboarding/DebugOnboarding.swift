// coverage:ignore-file
//
//  DebugOnboarding.swift
//
//  The onboarding part of Debug Screens: opening the app, signing in, signing up and account setup.
//

#if DEBUG
    import MarmotKit
    import SwiftUI

    enum DebugOnboarding {
        static let part = DebugPart(
            title: "Onboarding",
            sections: [
                DebugSection("Onboarding Flow", flows),
                DebugSection("Launch", launch),
                DebugSection("Welcome", welcome),
                DebugSection("Sign In", signIn),
                DebugSection("Remote Signer", remoteSigner + signerFailures),
                DebugSection("Create Profile", signUp),
                DebugSection("Setup", checklist),
                DebugSection("Setup Profile", profileStep),
                DebugSection("Setup Relays", relayStep(.relays)),
                DebugSection("Setup Message Inbox", relayStep(.inboxRelays)),
                DebugSection("Setup Secure Messaging", secureMessaging),
                DebugSection("Setup Devices", deviceStep),
                DebugSection("Setup Follows", followsStep),
            ],
            valuesToPaste: [
                DebugPasteValue(title: "Test Private Key", value: DebugFixtures.privateKey),
                DebugPasteValue(title: "Test Signer Link", value: DebugFixtures.signerLink),
            ]
        )

        static func screen(_ title: String, _ note: String, _ scenario: DebugOnboardingScenario) -> DebugScreen {
            DebugScreen(title, note) { DebugOnboardingStage(scenario: scenario) }
        }

        // MARK: - Whole flows

        private static let flows: [DebugScreen] = [
            screen(
                "sign in and set up",
                "From Welcome to the chats. Choose Sign In, then paste the test private key from the toolbar. Setup stops at the profile and the relays.",
                DebugOnboardingScenario(
                    script: DebugSetupScript(firstAnswers: [
                        .profile: DebugSetup.addProfile, .relays: DebugSetup.relayDefaults,
                    ]),
                    prepare: {
                        $0.runtime.onboardingState = DebugSetup.untouched
                        $0.runtime.loginGate.isEnabled = true
                    },
                    act: { stage in
                        await stage.runtime.loginGate.waitUntilReached()
                        try? await Task.sleep(for: .seconds(1.2))
                        stage.runtime.loginGate.release()
                    }
                )),
            screen(
                "sign in with a remote signer",
                "Choose Sign In, then the remote signer, and paste the test signer link from the toolbar. The signer asks for approval in the browser.",
                DebugOnboardingScenario(prepare: {
                    $0.runtime.onboardingState = DebugSetup.untouched
                    $0.runtime.nip46SessionFactory = { _ in DebugFixtures.signerWantingApproval() }
                })),
            screen(
                "create a profile",
                "Choose Create Profile, type a name, and continue.",
                DebugOnboardingScenario(
                    prepare: { $0.runtime.createIdentityGate.isEnabled = true },
                    act: { stage in
                        await stage.runtime.createIdentityGate.waitUntilReached()
                        try? await Task.sleep(for: .seconds(1.5))
                        stage.runtime.createIdentityGate.release()
                    }
                )),
        ]

        // MARK: - App launch

        private static let launch: [DebugScreen] = [
            DebugScreen("starting", "While the app opens its data, before anything else shows.") {
                StartupView()
                    .background(.background)
            },
            DebugScreen("Keychain locked", "The Mac’s Keychain can’t be read.") {
                FailureView(message: UserFacingError.message(for: MarmotKitError.KeystoreUnavailable(details: "")))
                    .background(.background)
            },
            DebugScreen("no storage left", "The disk is full.") {
                FailureView(message: UserFacingError.message(for: MarmotKitError.StorageFull(details: "")))
                    .background(.background)
            },
        ]
    }
#endif
