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
                DebugSection("Setup Profile", profileStep + workingProfileButtons),
                DebugSection("Setup Relays", relayStep(.relays) + relayEdits + workingRelayButtons),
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

        // MARK: - Whole flows

        private static let flows: [DebugScreen] = [
            DebugScreen(
                "sign in and set up",
                "From Welcome to the chats. Choose Sign In, then paste the test private key from Copy Test Value. Setup stops at the profile and the relays.",
                scenario(
                    script: DebugSetupScript(firstAnswers: [
                        .profile: DebugSetup.addProfile, .relays: DebugSetup.relayDefaults,
                    ]),
                    prepare: {
                        $0.runtime.onboardingStateOnBegin = DebugSetup.untouched
                        $0.runtime.loginGate.isEnabled = true
                    },
                    act: { stage in
                        await stage.runtime.loginGate.waitUntilReached()
                        try? await Task.sleep(for: .seconds(1.2))
                        stage.runtime.loginGate.release()
                    }
                )),
            DebugScreen(
                "sign in with a remote signer",
                "Choose Sign In, then the remote signer, and paste the test signer link from Copy Test Value. The signer asks for approval in the browser.",
                scenario(prepare: {
                    $0.runtime.onboardingStateOnBegin = DebugSetup.untouched
                    $0.runtime.nip46SessionFactory = { _ in DebugFixtures.signerWantingApproval() }
                })),
            DebugScreen(
                "create a profile",
                "Choose Sign Up, type a name, then press Create Profile.",
                scenario(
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
            DebugScreen(
                "starting", "While the app opens its data, before anything else shows.",
                DebugScenario(start: .launching(failure: nil))),
            DebugScreen(
                "Keychain locked", "The Mac’s Keychain can’t be read.",
                DebugScenario(start: .launching(failure: .KeystoreUnavailable(details: "")))),
            DebugScreen(
                "no storage left", "The disk is full.",
                DebugScenario(start: .launching(failure: .StorageFull(details: "")))),
        ]
    }
#endif
