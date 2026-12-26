// coverage:ignore-file
//
//  DebugSettingsPart.swift
//

#if DEBUG
    import AppKit
    import MarmotKit
    import SwiftUI

    enum DebugSettingsPart {
        static let part = DebugPart(
            title: "Settings",
            sections: [
                window, sidebar, search, profile, addresses, qr, keys, backup, signer, notifications, appearance,
                privacy, blocked, logSettings, help, data, usage, files, removeFiles, relays, details, adding,
                agents, preferences, translation, speech, support, donation, developer, packages, recovery,
                deletion, signOut,
            ])
        static func page(
            _ page: SettingsPage, _ title: String, _ note: String,
            place: DebugPlace = .settings, profiles: [AccountSummaryFfi]? = nil, offline: Bool = false,
            language: AppLanguage? = nil,
            prepare: @escaping @MainActor (DebugApp) -> Void = { _ in },
            arrange: @escaping @MainActor (DebugApp) async -> Void = { _ in },
            act: @escaping @MainActor (DebugApp) async -> Void = { _ in },
            check: @escaping @MainActor (DebugApp) -> Bool
        ) -> DebugScreen {
            let scenario = DebugScenario(
                language: language, profiles: profiles, isOffline: offline, settingsPage: page, prepare: prepare,
                arrange: arrange, act: act)
            return DebugScreen(title, note, scenario).shows(in: place) { app in
                app.settings.page == page && check(app)
            }
        }

        static func bottom(_ app: DebugApp) async { await app.scrollSettingsToEnd() }

        static func model(_ app: DebugApp) -> SettingsViewModel? { app.session.accountScope?.settingsModel }
        static let failure = "Couldn’t save changes. Try again."
        static let profiles = [DebugFixtures.account, DebugFixtures.otherAccount, DebugFixtures.thirdAccount]

        static func copy(_ button: String, on app: DebugApp) async { await app.press(button) }
    }
#endif
