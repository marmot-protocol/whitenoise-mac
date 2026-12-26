// coverage:ignore-file
//
//  DebugSettingsPart+More.swift
//

#if DEBUG
    import AppKit
    import MarmotKit
    import SwiftUI

    extension DebugSettingsPart {
        static func searchPage(
            _ title: String, _ note: String, _ query: String, reveal: Bool = false, busy: Bool = false
        ) -> DebugScreen {
            let destination: SettingsPage = reveal ? .notifications : .profile
            return page(
                destination, title, note,
                act: { app in
                    if busy { app.workspace.isSigningOutAccount = true }
                    if reveal { app.settings.navigate(to: .profile) }
                    await enter(query, in: "Search", on: app)
                    if reveal {
                        await app.wait { app.shows("settings.search.results") }
                        await sidebarAction("settings.search.result.notificationPreview", on: app)
                        guard
                            let entry = SettingsSearchIndex.entries.first(where: { $0.target == .notificationPreview })
                        else { return }
                        while !Task.isCancelled {
                            app.settings.reveal(entry, movingFocus: false)
                            try? await Task.sleep(for: .seconds(1))
                        }
                    }
                },
                check: { app in
                    if query == "windmills" { return app.shows("settings.search.no-results") }
                    if reveal {
                        return app.shows("settings.search.results")
                            && app.settings.page == .notifications
                    }
                    return app.shows("settings.search.results") && (!busy || app.workspace.isAccountMutationInProgress)
                })
        }
        static func donate(_ title: String, _ note: String, _ method: DonationMethod) -> DebugScreen {
            page(
                .donate, title, note,
                act: { app in
                    if method != .lightning { await app.press(method.switcherLabel) }
                },
                check: { app in app.shows(method.qrCodeAccessibilityLabel) || app.shows(method.copyActionDescription) })
        }

        enum SupportScene { case start, open, links, resolving, starting, failed }
        static func supportPage(_ title: String, _ note: String, _ scene: SupportScene) -> DebugScreen {
            page(
                .support, title, note, place: scene == .failed ? .settingsSheet : .settings,
                arrange: { app in
                    guard let key = SupportContactBuildConfig.current()?.pubkey else { return }
                    let runtime = app.runtime
                    let person: DebugChats.Person = scene == .open ? .farid : .nameless
                    runtime.normalizedMembersByRef[key] = .init(
                        memberRef: person.id, accountIdHex: person.id, npub: "npub1support")
                    if scene == .links { runtime.invalidMemberRefs.insert(key) }
                    if scene == .resolving {
                        let gate = app.holdRead()
                        runtime.beforeMemberDecode = { value in if value == key { gate.passIfArmed() } }
                    }
                    if scene == .starting { runtime.createGroupGate.isEnabled = true }
                },
                act: { app in
                    guard let support = model(app)?.support else { return }
                    if scene == .failed { support.showsFailure = true }
                    if scene == .starting { await app.press("Start Chat") }
                },
                check: { app in
                    guard let support = model(app)?.support else { return false }
                    switch scene {
                    case .start: return support.contact != nil && app.shows("Start Chat")
                    case .open: return support.contact != nil && app.shows("Open Chat")
                    case .links: return support.isUnavailable
                    case .resolving: return app.heldChatReads.last?.didReach == true
                    case .starting: return support.isStarting
                    case .failed: return support.showsFailure
                    }
                })
        }
        static let search = DebugSection(
            "Searching Settings",
            [
                searchPage("matching choices", "A search for notifications finds several choices.", "notifications"),
                searchPage(
                    "chosen result", "Someone chose the setting for notification previews.", "preview", reveal: true),
                searchPage("busy", "Delete Profile is unavailable while signing out.", "delete profile", busy: true),
                searchPage("nothing found", "No setting matches the search.", "windmills"),
            ])

        static let agents = DebugSection(
            "Agent Settings",
            [
                page(.agents, "connectors", "The available assistants each have a setup prompt.") {
                    $0.shows("Preview Prompt")
                },
                page(
                    .agents, "preview a prompt", "Someone opened the first setup prompt.", place: .settingsSheet,
                    act: { await $0.press("Preview Prompt") }
                ) { $0.shows("Copy Prompt") },
                page(
                    .agents, "manual setup", "The public key and the documentation link appear below the prompts.",
                    act: bottom
                ) { $0.shows("Copy Public Key") },
                page(
                    .agents, "prompt copied", "The first prompt was copied.", act: { await copy("Copy Prompt", on: $0) }
                ) { $0.runtime.copiedInDebugWindow },
                page(
                    .agents, "public key copied", "The public key was copied for manual setup.",
                    act: { app in
                        await bottom(app)
                        await copy("Copy Public Key", on: app)
                    }
                ) { $0.runtime.copiedInDebugWindow },
            ])

        static let donation = DebugSection(
            "Donation Settings",
            [
                donate("lightning", "Someone chose to give using Lightning.", .lightning),
                donate("bitcoin", "Someone chose to give using Bitcoin.", .bitcoin),
                donate("monero", "Someone chose to give using Monero.", .monero),
                page(
                    .donate, "address copied", "Someone copied the donation address.",
                    act: { await copy(DonationMethod.lightning.copyActionDescription, on: $0) }
                ) { $0.runtime.copiedInDebugWindow },
            ])

        static let support = DebugSection(
            "Support Settings",
            [
                supportPage("start a chat", "No support chat exists yet.", .start),
                supportPage("existing chat", "An earlier conversation can be reopened.", .open),
                supportPage("links only", "The support account is unavailable.", .links),
                supportPage("finding support", "The support contact is still loading.", .resolving),
                supportPage("starting a chat", "The conversation is being created.", .starting),
                supportPage("couldn’t connect", "The connection to support failed.", .failed),
            ])
    }
#endif
