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
                DebugScreen(
                    "first launch",
                    "First launch, or after the last profile left this Mac. ✕ closes the window. Choose a state to open it again.",
                    scenario()
                )
                .council("onb-welcome"),
                DebugScreen(
                    "chat link", "A chat link arrived before sign-in.",
                    scenario(act: { app in
                        guard let url = URL(string: MarmotProfileLink.qrPayload(npub: DebugFixtures.publicKey)) else {
                            return
                        }
                        app.workspace.handleDeepLinkURL(url) { app.session.chatLinkNotice.present() }
                    })
                ).shows(in: .card) {
                    $0.showsText("Sign in to start a chat from this link.")
                        || $0.showsText("Sign in or sign up to start a chat from this link.")
                        || ($0.showsText("Chat Link") && $0.showsText("Sign in or sign up to start this chat."))
                },
                DebugScreen(
                    "offline", "No network, so neither way in can start.",
                    scenario(isOffline: true)),
                DebugScreen(
                    "adding another profile", "Someone already signed in chose Add Profile. ✕ goes back.",
                    addingProfile()
                )
                .council("onb-add-profile-sheet"),
                DebugScreen(
                    "choose a profile", "The open profile signed out, and two others are still signed in.",
                    DebugScenario(
                        profiles: [DebugFixtures.account, DebugFixtures.otherAccount, DebugFixtures.thirdAccount],
                        arrange: { app in
                            guard let account = app.workspace.activeAccount else { return }
                            await app.workspace.signOutAccount(account)
                        }
                    )),
                DebugScreen(
                    "choose a profile, still signing out", "The profile that was open is still being signed out.",
                    DebugScenario(
                        profiles: [DebugFixtures.account, DebugFixtures.otherAccount, DebugFixtures.thirdAccount],
                        arrange: { app in
                            guard let account = app.workspace.activeAccount else { return }
                            await app.workspace.signOutAccount(account)
                        }, act: { $0.workspace.isSigningOutAccount = true })
                ).shows(in: .window) {
                    guard $0.workspace.isAccountMutationInProgress else { return false }
                    let title = $0.shows("Add Profile…") ? "Add Profile…" : "Add Profile"
                    return $0.shows(title) && !$0.canPress(title)
                },
                DebugScreen(
                    "with an error", "The app’s data couldn’t be opened before signing in.",
                    scenario(prepare: {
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
                    "key entered", "Ready to sign in. Sign In opens the chats.",
                    typed: DebugFixtures.privateKey
                )
                .council("onb-signin-typed"),
                pressed(
                    "key visible", "The eye shows the test key.",
                    on: scenario(prepare: {
                        $0.workspace.showLogin()
                        $0.workspace.loginIdentity = DebugFixtures.privateKey
                    }), "onboarding.key-field.reveal", showing: "Hide private key"),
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
                DebugScreen(
                    "signing in", "The key was accepted and the profile is being opened.",
                    scenario(
                        prepare: {
                            $0.workspace.showLogin()
                            $0.workspace.loginIdentity = DebugFixtures.privateKey
                            $0.runtime.loginGate.isEnabled = true
                        },
                        act: { await $0.session.signInFromWindow(in: $0.workspace) }
                    )
                )
                .council("onb-signin-loading"),
                DebugScreen(
                    "couldn’t sign in", "Signing in failed. The key is cleared, so it’s pasted again.",
                    scenario(
                        prepare: {
                            $0.workspace.showLogin()
                            $0.workspace.loginIdentity = DebugFixtures.privateKey
                            $0.runtime.beginOnboardingError = MarmotKitError.TransportClosed
                        },
                        act: { await $0.session.signInFromWindow(in: $0.workspace) }
                    )),
                DebugScreen(
                    "this Mac was removed", "Another of the profile’s devices removed this Mac.",
                    scenario(
                        prepare: {
                            $0.workspace.showLogin()
                            $0.workspace.loginIdentity = DebugFixtures.privateKey
                            $0.runtime.storedAccounts = [DebugFixtures.makeAccount(unlinked: true)]
                            $0.runtime.beginOnboardingError = MarmotKitError.AccountUnlinked(
                                accountRef: DebugFixtures.account.label)
                        },
                        act: { await $0.session.signInFromWindow(in: $0.workspace) }
                    )),
                DebugScreen(
                    "offline", "The key can be pasted, but not sent.",
                    scenario(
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
            DebugScreen(
                title, note,
                scenario(prepare: {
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
                signerLink(
                    "offline", "The link can be pasted, but not used.", typed: DebugFixtures.signerLink,
                    isOffline: true),
                DebugScreen(
                    "link refused", "The link looked right but couldn’t be used.",
                    scenario(prepare: {
                        $0.runtime.nip46SessionFactory = { _ in throw Nip46ErrorFfi.Invalid }
                        $0.workspace.showRemoteSigner(pastedLink: DebugFixtures.signerLink)
                    })),
                checkingLink,
                DebugScreen(
                    "permissions", "What the signer will be asked to allow, before connecting.",
                    scenario(act: {
                        await $0.openSignerPermissions(DebugFixtures.signer(answersAfter: .seconds(1.5)))
                    })),
                pressed(
                    "all permissions", "The full list of signer permissions is open.", on: permissions,
                    "onboarding.bunker-permissions-details",
                    showing: String(
                        format: L10n.string("Permission set %lld"), locale: AppLanguage.currentLocale,
                        Int64(FakeNip46SessionHandle.defaultPermissions.version))),
                permissionLoss,
                DebugScreen(
                    "connecting", "Waiting for the signer to answer.",
                    scenario(act: {
                        await $0.connectSigner(DebugFixtures.signer(answersAfter: .seconds(3_600)))
                    })),
                DebugScreen(
                    "approve in the browser", "The signer wants the connection approved on its page.",
                    scenario(act: { await $0.connectSigner(DebugFixtures.signerWantingApproval()) })),
                DebugScreen(
                    "approved, waiting", "Approved in the browser, not confirmed yet.",
                    scenario(act: { stage in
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
                DebugScreen(
                    "finishing sign-in", "The signer connected and the profile is being opened.",
                    scenario(act: {
                        $0.runtime.loginGate.isEnabled = true
                        await $0.connectSigner(DebugFixtures.signer(answersAfter: .milliseconds(200)))
                    })),
                DebugScreen(
                    "this Mac was removed", "Another of the profile’s devices removed this Mac.",
                    scenario(act: {
                        $0.runtime.storedAccounts = [DebugFixtures.makeAccount(external: true, unlinked: true)]
                        $0.runtime.beginNip46OnboardingError = MarmotKitError.AccountUnlinked(
                            accountRef: DebugFixtures.account.label)
                        await $0.connectSigner(DebugFixtures.signer(answersAfter: .milliseconds(200)))
                    })),
            ]
        }

        private static func signerLink(
            _ title: String, _ note: String, typed: String = "", isOffline: Bool = false
        ) -> DebugScreen {
            DebugScreen(
                title, note,
                scenario(
                    isOffline: isOffline,
                    prepare: {
                        $0.workspace.showRemoteSigner()
                        $0.workspace.remoteSignerSignIn.bunkerLink = typed
                    }
                ))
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
                DebugScreen(
                    "failed, \(title)", "Connecting to the signer ended with this message.",
                    scenario(act: { await $0.connectSigner(DebugFixtures.failingSigner(error)) }))
            }
        }

        // MARK: - Create Profile

        static var signUp: [DebugScreen] {
            [
                signUpPane("empty", "A name is needed before continuing.")
                    .council("onb-signup"),
                signUpPane("filled in", "Name and description, no photo.") { fill($0) }
                    .council("onb-signup-filled"),
                pressed(
                    "privacy details", "Check the public profile summary. Older builds open a separate explanation.",
                    on: draft,
                    "profile.privacy-learn-more", showing: "profile.privacy-disclosure",
                    inline: "profile.privacy-summary"),
                pressed(
                    "discard profile", "Back asks before discarding an unfinished profile.", on: draft,
                    "onboarding.back", showing: "Discard", in: .cardWithAlert),
                DebugScreen(
                    "find a photo", "Find Image on Web opens the photo search.",
                    scenario(prepare: { $0.workspace.showSignUp() }, act: { $0.workspace.showSignUpImagePicker() })
                )
                .shows(in: .cardWithAlert) { $0.workspace.isProfileImagePickerPresented },
                signUpPane("with a photo", "A photo was chosen.") {
                    fill($0)
                    $0.workspace.signUpDraft.image = DebugFixtures.photo()
                },
                DebugScreen(
                    "creating", "The profile is being created.",
                    scenario(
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
                DebugScreen(
                    "created, but not finished",
                    "The profile exists, but its name or photo didn’t go out. Trying again works, and leaving asks first.",
                    unfinished),
                DebugScreen(
                    "finishing setup", "The profile exists, and its name is being sent again.",
                    unfinished.then { app in
                        await unfinished.act(app)
                        app.hold(app.runtime.publishUserProfileGate)
                        await app.workspace.completeSignUp()
                    }),
                pressed(
                    "leave setup", "Back asks before leaving an already created profile.", on: unfinished,
                    "onboarding.back", showing: "Leave Setup", in: .cardWithAlert),
                DebugScreen(
                    "offline", "Can be filled in, but not sent.",
                    scenario(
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
            with change: @escaping @MainActor (DebugApp) -> Void = { _ in }
        ) -> DebugScreen {
            DebugScreen(
                title, note,
                scenario(prepare: {
                    $0.workspace.showSignUp()
                    change($0)
                }))
        }

        private static var unfinished: DebugScenario {
            scenario(
                prepare: {
                    $0.workspace.showSignUp()
                    fill($0)
                    $0.runtime.ignoresInitialProfile = true
                    $0.runtime.publishUserProfileError = MarmotKitError.Publish(details: "")
                },
                act: {
                    await $0.workspace.completeSignUp()
                    $0.runtime.publishUserProfileError = nil
                }
            )
        }

        private static var draft: DebugScenario {
            scenario(prepare: {
                $0.workspace.showSignUp()
                fill($0)
            })
        }

        private static func fill(_ stage: DebugApp) {
            stage.workspace.signUpDraft.displayName = DebugFixtures.profileName
            stage.workspace.signUpDraft.about = "Designer and weekend baker."
        }
    }
#endif
