// coverage:ignore-file
//
//  DebugOnboarding+SignIn.swift
//
//  Welcome, Sign In, the remote signer and Create Profile.
//

#if DEBUG
    import MarmotKit
    import SwiftUI

    extension DebugOnboarding {
        // MARK: - Welcome

        static var welcome: [DebugScreen] {
            [
                screen(
                    "first launch",
                    "First launch, or after the last profile left this Mac. Its ✕ closes the app’s main window, not this one.",
                    DebugOnboardingScenario()
                )
                .council("onb-welcome"),
                screen(
                    "offline", "No network, so neither way in can start.",
                    DebugOnboardingScenario(isOffline: true)),
                screen(
                    "adding another profile", "Someone already signed in chose Add Profile. ✕ goes back.",
                    DebugOnboardingScenario(hasOtherProfile: true)
                )
                .council("onb-add-profile-sheet"),
                screen(
                    "with an error", "The app’s data couldn’t be opened before signing in.",
                    DebugOnboardingScenario(prepare: {
                        $0.workspace.lastError = UserFacingError.message(
                            for: MarmotKitError.KeystoreUnavailable(details: ""))
                    })),
            ]
        }

        // MARK: - Sign In

        static var signIn: [DebugScreen] {
            [
                signInPane("empty", "Nothing pasted yet.")
                    .council("onb-signin"),
                signInPane(
                    "key entered", "Ready to sign in. Sign In opens the chats here.",
                    typed: DebugFixtures.privateKey
                )
                .council("onb-signin-typed"),
                signInPane(
                    "wrong key", "A public key, or anything else that isn’t a private key.",
                    typed: DebugFixtures.publicKey
                )
                .council("onb-signin-error"),
                signInPane(
                    "signer link pasted", "A signer link in the key field goes to the signer.",
                    typed: DebugFixtures.signerLink),
                signInPane(
                    "wrong signer link", "Part of the link is missing.",
                    typed: DebugFixtures.invalidSignerLink),
                screen(
                    "signing in", "The key was accepted and the profile is being opened.",
                    DebugOnboardingScenario(
                        prepare: {
                            $0.workspace.showLogin()
                            $0.workspace.loginIdentity = DebugFixtures.privateKey
                            $0.runtime.loginGate.isEnabled = true
                        },
                        act: { await $0.session.signInFromWindow(in: $0.workspace) }
                    )
                )
                .council("onb-signin-loading"),
                screen(
                    "couldn’t sign in", "Signing in failed. The key is cleared, so it’s pasted again.",
                    DebugOnboardingScenario(
                        prepare: {
                            $0.workspace.showLogin()
                            $0.workspace.loginIdentity = DebugFixtures.privateKey
                            $0.runtime.beginOnboardingError = MarmotKitError.TransportClosed
                        },
                        act: { await $0.session.signInFromWindow(in: $0.workspace) }
                    )),
                screen(
                    "this Mac was removed", "Another of the profile’s devices removed this Mac.",
                    DebugOnboardingScenario(
                        prepare: {
                            $0.workspace.showLogin()
                            $0.workspace.loginIdentity = DebugFixtures.privateKey
                            $0.runtime.storedAccounts = [DebugFixtures.makeAccount(unlinked: true)]
                            $0.runtime.beginOnboardingError = MarmotKitError.AccountUnlinked(
                                accountRef: DebugFixtures.account.label)
                        },
                        act: { await $0.session.signInFromWindow(in: $0.workspace) }
                    )),
                screen(
                    "offline", "The key can be pasted, but not sent.",
                    DebugOnboardingScenario(
                        isOffline: true,
                        prepare: {
                            $0.workspace.showLogin()
                            $0.workspace.loginIdentity = DebugFixtures.privateKey
                        }
                    )),
            ]
        }

        private static func signInPane(
            _ title: String, _ note: String, typed: String = ""
        ) -> DebugScreen {
            screen(
                title, note,
                DebugOnboardingScenario(prepare: {
                    $0.workspace.showLogin()
                    $0.workspace.loginIdentity = typed
                }))
        }

        // MARK: - Remote signer

        static var remoteSigner: [DebugScreen] {
            [
                signerLink("empty", "Asks for the signer’s link."),
                signerLink(
                    "link entered", "Ready to continue.", typed: DebugFixtures.signerLink),
                signerLink(
                    "wrong link", "Part of the link is missing.",
                    typed: DebugFixtures.invalidSignerLink),
                signerLink(
                    "private key, not a link", "The wrong thing was pasted.",
                    typed: DebugFixtures.privateKey),
                screen(
                    "link refused", "The link looked right but couldn’t be used.",
                    DebugOnboardingScenario(prepare: {
                        $0.runtime.nip46SessionFactory = { _ in throw Nip46ErrorFfi.Invalid }
                        $0.workspace.showRemoteSigner(pastedLink: DebugFixtures.signerLink)
                    })),
                screen(
                    "permissions", "What the signer will be asked to allow, before connecting.",
                    DebugOnboardingScenario(act: {
                        await $0.openSignerPermissions(DebugFixtures.signer(answersAfter: .seconds(1.5)))
                    })),
                screen(
                    "connecting", "Waiting for the signer to answer.",
                    DebugOnboardingScenario(act: {
                        await $0.connectSigner(DebugFixtures.signer(answersAfter: .seconds(3_600)))
                    })),
                screen(
                    "approve in the browser", "The signer wants the connection approved on its page.",
                    DebugOnboardingScenario(act: { await $0.connectSigner(DebugFixtures.signerWantingApproval()) })),
                screen(
                    "approved, waiting", "Approved in the browser, not confirmed yet.",
                    DebugOnboardingScenario(act: { stage in
                        let handle = FakeNip46SessionHandle()
                        handle.onConnect = { handle in
                            handle.currentStatus = DebugFixtures.approvalStatus
                            try await Task.sleep(for: .seconds(3_600))
                            return DebugFixtures.accountIdHex
                        }
                        await stage.connectSigner(handle)
                        let signer = stage.workspace.remoteSignerSignIn
                        await stage.wait { signer.authChallenge != nil }
                        signer.acknowledgeAuthChallenge()
                        // Still the same question: only the signer’s answer ends it.
                        handle.currentStatus = DebugFixtures.approvalStatus
                    })),
                screen(
                    "finishing sign-in", "The signer connected and the profile is being opened.",
                    DebugOnboardingScenario(act: {
                        $0.runtime.loginGate.isEnabled = true
                        await $0.connectSigner(DebugFixtures.signer(answersAfter: .milliseconds(200)))
                    })),
                screen(
                    "this Mac was removed", "Another of the profile’s devices removed this Mac.",
                    DebugOnboardingScenario(act: {
                        $0.runtime.storedAccounts = [DebugFixtures.makeAccount(external: true, unlinked: true)]
                        $0.runtime.beginNip46OnboardingError = MarmotKitError.AccountUnlinked(
                            accountRef: DebugFixtures.account.label)
                        await $0.connectSigner(DebugFixtures.signer(answersAfter: .milliseconds(200)))
                    })),
            ]
        }

        private static func signerLink(
            _ title: String, _ note: String, typed: String = ""
        ) -> DebugScreen {
            screen(
                title, note,
                DebugOnboardingScenario(prepare: {
                    $0.workspace.showRemoteSigner()
                    $0.workspace.remoteSignerSignIn.bunkerLink = typed
                }))
        }

        /// One for each different message a failed connection can show.
        static var signerFailures: [DebugScreen] {
            let failures: [(String, Nip46ErrorFfi)] = [
                ("signer declined", .Rejected),
                ("signer didn’t answer", .Timeout),
                ("signer can’t be reached", .Unavailable),
                ("link expired", .Invalid),
                ("signer has another profile open", .Mismatch),
                ("signer ended the session", .LoggedOut),
                ("profile already connected", .AccountBound),
                ("connection already in use", .ClientKeyInUse),
                ("something else went wrong", .Unsupported),
            ]
            return failures.map { title, error in
                screen(
                    "failed, \(title)", "Connecting to the signer ended with this message.",
                    DebugOnboardingScenario(act: { await $0.connectSigner(DebugFixtures.failingSigner(error)) }))
            }
        }

        // MARK: - Create Profile

        static var signUp: [DebugScreen] {
            [
                signUpPane("empty", "A name is needed before continuing.")
                    .council("onb-signup"),
                signUpPane("filled in", "Name and description, no photo.") { fill($0) }
                    .council("onb-signup-filled"),
                signUpPane("with a photo", "A photo was chosen.") {
                    fill($0)
                    $0.workspace.signUpDraft.image = DebugFixtures.photo()
                },
                signUpPane("preparing the photo", "A chosen photo is still being prepared.") {
                    fill($0)
                    $0.workspace.isUploadingProfileImage = true
                },
                screen(
                    "creating", "The profile is being created.",
                    DebugOnboardingScenario(
                        prepare: {
                            $0.workspace.showSignUp()
                            fill($0)
                            $0.runtime.createIdentityGate.isEnabled = true
                        },
                        act: { await $0.workspace.completeSignUp() }
                    )),
                signUpPane("couldn’t create", "Nothing was created, so it can be tried again.") {
                    fill($0)
                    $0.workspace.lastError = UserFacingError.message(for: MarmotKitError.TransportClosed)
                },
                signUpPane(
                    "created, but not finished",
                    "The profile exists, but its name or photo didn’t go out. Leaving asks first."
                ) {
                    fill($0)
                    $0.workspace.signUpCreatedAccountRef = DebugFixtures.account.label
                    $0.workspace.lastError = UserFacingError.message(for: MarmotKitError.Publish(details: ""))
                },
                screen(
                    "offline", "Can be filled in, but not sent.",
                    DebugOnboardingScenario(
                        isOffline: true,
                        prepare: {
                            $0.workspace.showSignUp()
                            fill($0)
                        }
                    )),
            ]
        }

        private static func signUpPane(
            _ title: String, _ note: String,
            with change: @escaping @MainActor (DebugOnboardingStageModel) -> Void = { _ in }
        ) -> DebugScreen {
            screen(
                title, note,
                DebugOnboardingScenario(prepare: {
                    $0.workspace.showSignUp()
                    change($0)
                }))
        }

        private static func fill(_ stage: DebugOnboardingStageModel) {
            stage.workspace.signUpDraft.displayName = DebugFixtures.profileName
            stage.workspace.signUpDraft.about = "Designer and weekend baker."
        }
    }
#endif
