// coverage:ignore-file
//
//  DebugSettingsPart+Accounts.swift
//

#if DEBUG
    import AppKit
    import MarmotKit
    import SwiftUI

    extension DebugSettingsPart {
        static let manyAccounts =
            [DebugFixtures.account]
            + DebugChats.Person.crowd(18).enumerated().map { index, person in
                DebugFixtures.makeAccount(label: "walker-\(index)", id: person.id)
            }
        enum CodeScene { case name, address, long, copy, loading, error }
        static func qrPage(_ title: String, _ note: String, _ scene: CodeScene) -> DebugScreen {
            page(
                .profile, title, note, place: .settingsSheet,
                prepare: { app in
                    if scene == .long {
                        app.runtime.installProfile(
                            accountIdHex: app.owner.accountIdHex,
                            profile: DebugFixtures.profile(DebugChats.Person.longName.name))
                    } else {
                        portrait(app)
                    }
                    if scene == .loading {
                        let gate = app.holdAction()
                        app.settings.qrInput = { _ in
                            await gate.passIfArmed()
                            return ""
                        }
                    }
                    if scene == .error { app.settings.qrInput = { _ in "" } }
                },
                act: { app in
                    await app.wait { app.workspace.publishedProfile != nil }
                    if scene == .address || scene == .long {
                        app.workspace.profileDraft.nip05 =
                            scene == .long ? "maximiliana@walking-along-the-coast.invalid" : "alice@coast.invalid"
                    }
                    await sidebarAction("settings.sidebar.active-profile", on: app)
                    if scene == .copy { await copy("Copy npub", on: app) }
                },
                check: { app in
                    switch scene {
                    case .copy: return app.runtime.copiedInDebugWindow
                    case .loading: return app.heldChatActions.last?.didReach == true
                    case .error: return app.showsText("QR code unavailable")
                    default: return app.shows("Copy npub")
                    }
                })
        }

        enum DeleteScene { case solo, busy, named, unnamed, spaces, ready, deleting, failed }
        static func deletePage(_ title: String, _ note: String, _ scene: DeleteScene) -> DebugScreen {
            page(
                .deleteProfile, title, note, place: scene == .solo || scene == .busy ? .settings : .settingsSheet,
                profiles: scene == .unnamed ? [DebugFixtures.makeAccount(label: DebugFixtures.accountIdHex)] : nil,
                prepare: { app in
                    if scene == .unnamed {
                        app.runtime.installProfile(
                            accountIdHex: app.owner.accountIdHex, profile: DebugFixtures.profile(""))
                    }
                    if scene == .deleting {
                        let gate = app.holdAction()
                        app.runtime.onRemoveAccountMidFlight = { _ in await gate.passIfArmed() }
                    }
                    if scene == .failed { app.runtime.removeAccountError = MarmotKitError.TransportClosed }
                },
                act: { app in
                    guard let account = app.workspace.activeAccount, let deletion = model(app)?.deleteProfile,
                        scene != .solo
                    else { return }
                    if scene == .busy {
                        app.workspace.isRemovingAccount = true
                        return
                    }
                    await app.press("Delete Profile…")
                    await app.wait { app.settingsWindow?.attachedSheet != nil }
                    try? await Task.sleep(for: .milliseconds(300))
                    guard scene != .named, scene != .unnamed else { return }
                    let name = AccountWipeConfirmation.Challenge(for: account, fallback: "WIPE").phrase
                    deletion.confirmation = scene == .spaces ? name + " " : name
                    if scene == .deleting || scene == .failed {
                        await deletion.delete(account: account, challenge: name, isAccountMutationInProgress: false)
                    }
                },
                check: { app in
                    guard let deletion = model(app)?.deleteProfile, let account = app.workspace.activeAccount else {
                        return false
                    }
                    let name = AccountWipeConfirmation.Challenge(for: account, fallback: "WIPE").phrase
                    switch scene {
                    case .deleting: return deletion.isDeleting
                    case .failed: return deletion.error != nil
                    case .spaces: return deletion.showsExtraWhitespaceHint(challenge: name)
                    case .ready: return deletion.canDelete(challenge: name, isAccountMutationInProgress: false)
                    case .busy: return app.workspace.isAccountMutationInProgress
                    case .unnamed: return name == "WIPE"
                    default: return deletion.confirmation.isEmpty
                    }
                })
        }

        enum ExitScene { case normal, erase, ready, signing, wiping, failed }
        static func exitPage(_ title: String, _ note: String, _ scene: ExitScene) -> DebugScreen {
            page(
                .profile, title, note, place: .settingsSheet,
                prepare: { app in
                    if scene == .signing || scene == .wiping {
                        let gate = app.holdAction()
                        app.runtime.onSignOutAccountMidFlight = { _ in await gate.passIfArmed() }
                        app.runtime.onRemoveAccountMidFlight = { _ in await gate.passIfArmed() }
                    }
                    if scene == .failed { app.runtime.signOutError = MarmotKitError.TransportClosed }
                },
                act: { app in
                    await sidebarAction("settings.sidebar.sign-out", on: app)
                    await app.wait { app.settingsWindow?.attachedSheet != nil }
                    try? await Task.sleep(for: .milliseconds(400))
                    if [.erase, .ready, .wiping].contains(scene) {
                        await app.pressOption(containing: "Erase data from this Mac")
                        if scene != .erase { await enter("Alice", in: "Erase data from this Mac", on: app) }
                        if scene == .wiping {
                            await app.wait { app.canPress("Sign Out and Erase Data") }
                            await app.press("Sign Out and Erase Data")
                        }
                    }
                    if scene == .failed || scene == .signing { await app.press("Sign Out", at: 1) }
                },
                check: { app in
                    switch scene {
                    case .normal: return app.shows("Sign Out")
                    case .erase: return app.shows("Sign Out and Erase Data")
                    case .ready: return app.canPress("Sign Out and Erase Data")
                    case .signing, .wiping: return app.heldChatActions.last?.didReach == true
                    case .failed: return app.settings.lastError != nil
                    }
                })
        }
        static let sidebar = DebugSection(
            "Settings Profile Card",
            [
                page(
                    .profile, "many profiles", "The switcher has more profiles than fit in the window.",
                    profiles: manyAccounts,
                    prepare: { app in
                        for person in DebugChats.Person.crowd(18) {
                            app.runtime.installProfile(
                                accountIdHex: person.id, profile: DebugFixtures.profile(person.name))
                        }
                    }, act: openSwitcher
                ) { $0.shows("sidebar.profileSwitcher.panel") && $0.workspace.signedInAccounts.count > 12 },
                page(
                    .profile, "quantum-safe details", "Someone opened the badge beside their profile.",
                    prepare: { installPackages($0, .normal) },
                    act: { await sidebarAction("settings.sidebar.pq-ready-badge", on: $0) }
                ) { app in
                    hasPopover(app)
                },
                DebugScreen(
                    "add a profile", "Adding a profile continues in the main window.",
                    DebugScenario(
                        act: { app in
                            await app.wait { app.workspace.showsMessengerChrome }
                            // The destination is in the main window. Keep the return page without showing a second window.
                            app.settings.open(at: .profile, show: {})
                            app.settings.beginAddProfile()
                        })
                ).shows(in: .sheet) { $0.addProfile.isPresented(in: $0.workspace) },
                page(
                    .profile, "switching profiles", "The next profile is still opening.", profiles: profiles,
                    act: { app in
                        app.holdsNextProfile = true
                        if let other = app.workspace.signedInAccounts.first(where: {
                            $0.id != app.workspace.activeAccountId
                        }) {
                            app.workspace.selectAccount(other)
                        }
                    }
                ) { $0.workspace.activeAccountId != $0.session.accountScope?.account.id },
            ])

        static let qr = DebugSection(
            "Profile QR Codes",
            [
                qrPage("without an address", "The profile has no Nostr address.", .name),
                qrPage("with an address", "The profile includes a Nostr address.", .address),
                qrPage("long name", "A long name and address accompany the initials.", .long),
                qrPage("copied", "Someone copied the public key.", .copy),
                qrPage("drawing the code", "The image is still being prepared.", .loading),
                qrPage("code unavailable", "The code could not be drawn.", .error),
            ])

        static let deletion = DebugSection(
            "Deleting a Profile",
            [
                deletePage("one device", "Only this Mac holds the profile.", .solo),
                deletePage("busy", "Another profile change is in progress.", .busy),
                deletePage("confirm name", "The profile name is required.", .named),
                deletePage("no name", "The profile has no name to type.", .unnamed),
                deletePage("extra space", "The name has an extra space.", .spaces),
                deletePage("ready", "The profile name matches.", .ready),
                deletePage("deleting", "The profile is being removed.", .deleting),
                deletePage("couldn’t delete", "The profile could not be removed.", .failed),
            ])

        static let signOut = DebugSection(
            "Signing Out in Settings",
            [
                exitPage("keep data", "Local data will stay on the Mac.", .normal),
                exitPage("erase local data", "The profile name is needed to erase local data.", .erase),
                exitPage("ready to erase", "The profile name matches.", .ready),
                exitPage("signing out", "Sign-out is in progress.", .signing),
                exitPage("erasing", "Sign-out includes removing local data.", .wiping),
                exitPage("couldn’t sign out", "Sign-out failed and can be tried again.", .failed),
            ])
    }
#endif
