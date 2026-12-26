// coverage:ignore-file
//
//  DebugSettingsPart+Relays.swift
//

#if DEBUG
    import AppKit
    import MarmotKit
    import SwiftUI

    extension DebugSettingsPart {
        enum RelayScene {
            case list, missing, many, empty, loading, readError, saving, failed, restore
            case detail, insecure, locked, unpublished, remove, changing, changeFailed
        }
        static func setupRelays(_ app: DebugApp, _ scene: RelayScene) {
            let runtime = app.runtime
            var urls = ["wss://coast.invalid", "wss://hill.invalid", "ws://localhost:8080"]
            if scene == .locked { urls = [urls[0]] }
            if scene == .empty { urls = [] }
            if scene == .many { urls += (1...20).map { "wss://island-\($0).invalid" } }
            let missing = scene == .missing || scene == .unpublished
            runtime.relayLists = .init(
                complete: !missing, missing: missing ? [.inbox] : [],
                defaultRelays: scene == .restore ? [urls[0]] : urls, bootstrapRelays: urls,
                nip65: .init(kind: 10002, relays: urls), inbox: .init(kind: 10050, relays: missing ? [] : urls))
            if scene == .readError { runtime.relayListsError = MarmotKitError.TransportClosed }
            if scene == .loading {
                let gate = app.holdRead()
                runtime.beforeRelayRead = { gate.passIfArmed() }
            }
            if scene == .saving || scene == .changing {
                app.hold(runtime.setAccountRelaysGate)
                runtime.setAccountRelaysGateEnabled = true
            }
            if scene == .failed || scene == .changeFailed {
                runtime.relayPublishErrors[.profile] = MarmotKitError.TransportClosed
            }
        }

        static func relay(_ title: String, _ note: String, _ scene: RelayScene) -> DebugScreen {
            let detail = [RelayScene.detail, .insecure, .locked, .unpublished, .remove, .changing, .changeFailed]
                .contains(scene)
            return page(
                .relays, title, note, place: scene == .remove || scene == .restore ? .settingsSheet : .settings,
                arrange: { setupRelays($0, scene) },
                act: { app in
                    guard let relays = model(app)?.relays, scene != .loading, scene != .readError else { return }
                    await app.wait { relays.settings != nil }
                    if scene == .restore {
                        await bottom(app)
                        await app.press("Restore Defaults…")
                    }
                    if scene == .saving || scene == .failed {
                        _ = await relays.addRelay("wss://harbour.invalid", roles: [.profile])
                    }
                    guard detail,
                        let endpoint = relays.endpoints.first(where: { $0.isInsecure == (scene == .insecure) })
                    else { return }
                    app.settings.show(.relay(id: endpoint.id, name: endpoint.displayName))
                    if scene == .remove { await app.press("Remove Relay…") }
                    if scene == .changing || scene == .changeFailed {
                        await relays.setRole(.profile, isEnabled: false, forRelay: endpoint.url)
                    }
                },
                check: { app in
                    guard let relays = model(app)?.relays, !detail || app.settings.step != nil else { return false }
                    switch scene {
                    case .loading: return relays.isLoading
                    case .saving, .changing: return relays.isSaving
                    case .readError, .failed, .changeFailed: return relays.error != nil
                    case .empty: return relays.settings != nil && relays.endpoints.isEmpty
                    case .missing, .unpublished: return relays.settings?.isComplete == false
                    default: return !relays.endpoints.isEmpty
                    }
                })
        }
        static func addRelay(_ title: String, _ note: String, _ url: String, saving: Bool = false, failed: Bool = false)
            -> DebugScreen
        {
            page(
                .relays, title, note, place: .settingsSheet,
                arrange: { setupRelays($0, saving ? .saving : failed ? .failed : .list) },
                act: { app in
                    await app.wait { model(app)?.relays.settings != nil }
                    await bottom(app)
                    await app.press("Add Relay…")
                    try? await Task.sleep(for: .milliseconds(500))
                    if !url.isEmpty { await enter(url, in: "Relay URL", on: app) }
                    if saving || failed {
                        await app.wait { app.canPress("Add") }
                        await app.press("Add")
                    }
                },
                check: { app in
                    if saving { return model(app)?.relays.isSaving == true }
                    if failed { return app.showsText(UserFacingError.message(for: MarmotKitError.TransportClosed)) }
                    if url.isEmpty { return app.shows("Add Relay") }
                    if url.hasPrefix("https") {
                        return app.showsText(
                            "Relay URLs must use wss:// (cleartext ws:// is allowed only for localhost).")
                    }
                    if url.contains("coast") { return app.showsText("This account already uses this relay.") }
                    return app.canPress("Add")
                })
        }
        static let relays = DebugSection(
            "Settings Relays",
            [
                page(
                    .relays, "pointing at a relay", "The pointer rests over the first relay.",
                    arrange: { setupRelays($0, .list) },
                    act: { app in
                        await app.wait { model(app)?.relays.settings != nil }
                        app.settings.hoveredRelayID = model(app)?.relays.endpoints.first?.id
                    }
                ) { $0.settings.hoveredRelayID != nil },
                relay("current relays", "Two secure relays and a local relay share the work.", .list),
                relay("missing inbox", "The inbox list has yet to be published.", .missing),
                relay("many relays", "The list fills the window.", .many),
                relay("none", "No default or published relays are available.", .empty),
                relay("loading", "The relay lists are being read.", .loading),
                relay("couldn’t load", "The relay lists could not be read.", .readError),
                relay("publishing", "A new relay is being published.", .saving),
                relay("couldn’t publish", "A change to the relay list failed.", .failed),
                relay("restore defaults", "Someone asked to restore the original relays.", .restore),
            ])

        static let details = DebugSection(
            "Settings Relay Details",
            [
                relay("secure", "A secure relay is open.", .detail),
                relay("local connection", "The local relay uses an unencrypted connection.", .insecure),
                relay("last relay", "Only one relay serves this profile.", .locked),
                relay("not published", "This default relay has yet to be published.", .unpublished),
                relay("confirm removal", "Someone chose to remove this relay.", .remove),
                relay("saving", "A role change is being published.", .changing),
                relay("couldn’t change", "The role change failed.", .changeFailed),
            ])

        static let adding = DebugSection(
            "Adding a Relay",
            [
                addRelay("empty field", "Someone chose Add Relay.", ""),
                addRelay("ready", "The new address is valid.", "wss://harbour.invalid"),
                addRelay("wrong address", "The address uses the wrong scheme.", "https://harbour.invalid"),
                addRelay("already added", "The profile already uses this relay.", "wss://coast.invalid"),
                addRelay("publishing", "The new relay is being published.", "wss://harbour.invalid", saving: true),
                addRelay("couldn’t add", "Publishing the new address failed.", "wss://harbour.invalid", failed: true),
            ])
    }
#endif
