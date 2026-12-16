//
//  SettingsSearchTests.swift
//  whitenoise-macTests
//
//  Settings search (#1326): the index finds controls by their localized label and by synonyms in
//  the reader's language, offers only what the sidebar and pages offer, holds nothing but catalog
//  strings, and opens a result through the window's ordinary history.
//

import Foundation
import Testing

@testable import whitenoise_mac

struct SettingsSearchTests {
    private let english = Locale(identifier: "en")
    private let spanish = Locale(identifier: "es")

    private let everything = SettingsSearchContext(
        devicesAvailable: true, developerModeEnabled: true, localSigning: true, dictationSupported: true,
        externalSigning: true)

    private func targets(
        _ query: String,
        locale: Locale,
        context: SettingsSearchContext? = nil
    ) -> [SettingsSearchTarget?] {
        SettingsSearchIndex.results(for: query, context: context ?? everything, locale: locale).map(\.entry.target)
    }

    @Test func findsControlsByTitleAndBySynonymInEnglish() {
        #expect(targets("blocked users", locale: english).first == .blockedUsers)
        #expect(targets("notification sound", locale: english).first == .localNotifications)
        #expect(targets("dark mode", locale: english).first == .appearanceMode)
        // A word from the title and one from the page narrow it down together.
        #expect(targets("preview notifications", locale: english).first == .notificationPreview)
    }

    @Test func findsControlsByLocalizedTitleAndSynonymInSpanish() throws {
        let local = try #require(
            SettingsSearchIndex.results(for: "notificaciones locales", context: everything, locale: spanish).first)
        #expect(local.entry.target == .localNotifications)
        #expect(local.title == L10n.string("Local notifications", locale: spanish))
        #expect(local.pageTitle == SettingsPage.notifications.title(in: spanish))

        // Spanish synonyms, and case and accents do not matter.
        #expect(targets("SONIDO", locale: spanish).contains(.localNotifications))
        #expect(targets("modo oscuro", locale: spanish).first == .appearanceMode)
        #expect(targets("llave secreta", locale: spanish).contains(.backUpPrivateKey))
        #expect(targets("Usuarios Bloqueados", locale: spanish).first == .blockedUsers)
        // The English synonym is not a Spanish one.
        #expect(!targets("dark mode", locale: spanish).contains(.appearanceMode))
    }

    @Test func findsMessageTranslationRatherThanTheAppLanguage() {
        #expect(targets("translation", locale: english).first == .messageTranslation)
        #expect(targets("translate", locale: english).first == .messageTranslation)
        #expect(!targets("translation", locale: english).contains(.language))
        #expect(targets("language", locale: english).first == .language)

        #expect(targets("traducción", locale: spanish).first == .messageTranslation)
        #expect(targets("traducir", locale: spanish).first == .messageTranslation)
        #expect(!targets("traducción", locale: spanish).contains(.language))
        #expect(targets("idioma", locale: spanish).first == .language)
    }

    @Test func offersOnlyWhatTheSidebarAndPagesOffer() {
        let restricted = SettingsSearchContext(
            devicesAvailable: false, developerModeEnabled: false, localSigning: false, dictationSupported: false)
        let offered = Set(
            SettingsSearchIndex.entries.filter { $0.isAvailable(in: restricted) }.map(\.id))

        for entry in SettingsSearchIndex.entries where entry.page == .devices {
            #expect(!offered.contains(entry.id))
        }
        #expect(!offered.contains(SettingsSearchTarget.keyPackages.rawValue))
        #expect(!offered.contains(SettingsSearchTarget.quarantinedGroups.rawValue))
        #expect(!offered.contains(SettingsSearchTarget.backUpPrivateKey.rawValue))
        #expect(!offered.contains(SettingsSearchTarget.dictation.rawValue))
        #expect(!offered.contains(SettingsSearchTarget.remoteSigner.rawValue))
        // Developer mode's own switch stays findable, so it can be turned on.
        #expect(offered.contains(SettingsSearchTarget.developerMode.rawValue))
        #expect(targets("key packages", locale: english, context: restricted).isEmpty)
        #expect(targets("link this mac", locale: english, context: restricted).isEmpty)
    }

    @Test func indexHoldsOnlyCatalogLabelsAndSynonyms() {
        // Every control a page marks is in the index exactly once.
        let indexed = SettingsSearchIndex.entries.compactMap(\.target)
        #expect(Set(indexed) == Set(SettingsSearchTarget.allCases))
        #expect(indexed.count == SettingsSearchTarget.allCases.count)
        #expect(Set(SettingsSearchIndex.entries.map(\.id)).count == SettingsSearchIndex.entries.count)

        // Synonyms come from the catalog, translated, never from the account.
        for key in SettingsSearchIndex.entries.compactMap(\.synonymsKey) {
            #expect(L10n.string(key, locale: spanish) != key, "untranslated synonyms: \(key)")
            #expect(!SettingsSearchIndex.synonymList(L10n.string(key, locale: spanish)).isEmpty)
        }
        // What a result shows is the page's own label and page title, nothing else.
        let results = SettingsSearchIndex.results(for: "a", context: everything, locale: spanish)
        #expect(!results.isEmpty)
        for result in results {
            let label = L10n.string(result.entry.titleKey, locale: spanish)
                .replacingOccurrences(of: "…", with: "").trimmingCharacters(in: .whitespaces)
            #expect(result.title == label)
            let page =
                result.entry.target == nil
                ? L10n.string("Settings", locale: spanish) : result.entry.page.title(in: spanish)
            #expect(result.pageTitle == page)
        }
    }

    @Test func findsTheRemoteSignerOnlyForAnExternallySignedProfile() {
        #expect(targets("bunker", locale: english).first == .remoteSigner)
        #expect(targets("NIP-46", locale: english).first == .remoteSigner)
        #expect(targets("remote signer", locale: english).first == .remoteSigner)
        #expect(targets("firmante remoto", locale: spanish).first == .remoteSigner)
        var localKey = everything
        localKey.externalSigning = false
        #expect(!targets("bunker", locale: english, context: localKey).contains(.remoteSigner))
    }

    @Test func emptyQueryFindsNothingAndTitlesDropTheirEllipsis() throws {
        #expect(SettingsSearchIndex.results(for: "   ", context: everything, locale: english).isEmpty)
        let addRelay = try #require(
            SettingsSearchIndex.results(for: "add relay", context: everything, locale: english).first)
        #expect(addRelay.entry.target == .addRelay)
        #expect(addRelay.title == "Add Relay")
        #expect(addRelay.pageTitle == "Relays")
    }

    @Test func synonymListSplitsOnEveryLanguagesComma() {
        #expect(SettingsSearchIndex.synonymList("a, b ,c") == ["a", "b", "c"])
        #expect(SettingsSearchIndex.synonymList("深色模式、浅色模式，主题") == ["深色模式", "浅色模式", "主题"])
    }

    @MainActor
    @Test func openingAResultRevealsTheControlAndBackReturns() throws {
        let workspace = WorkspaceState.preview()
        defer { withExtendedLifetime(workspace) {} }
        let router = SettingsWindowCoordinator(workspace: workspace)
        router.open(show: {})
        router.navigate(to: .relays)

        let entry = try #require(SettingsSearchIndex.entries.first { $0.target == .localNotifications })
        router.reveal(entry, movingFocus: true)
        #expect(router.page == .notifications)
        let reveal = try #require(router.searchReveal)
        #expect(reveal.target == .localNotifications)
        #expect(reveal.movesFocus)

        // Choosing it again is a new reveal, even on the same page.
        router.reveal(entry, movingFocus: false)
        let again = try #require(router.searchReveal)
        #expect(again.id != reveal.id)
        #expect(!again.movesFocus)

        router.finishReveal(reveal.id)
        #expect(router.searchReveal == again)
        router.finishReveal(again.id)
        #expect(router.searchReveal == nil)

        // The result was a step in the window's history like a sidebar click.
        router.reveal(entry, movingFocus: false)
        router.goBack()
        #expect(router.page == .relays)
        #expect(router.searchReveal == nil)

        // A page entry only opens its page.
        let donatePage = try #require(SettingsSearchIndex.entries.first { $0.page == .donate && $0.target == nil })
        router.reveal(donatePage, movingFocus: true)
        #expect(router.page == .donate)
        #expect(router.searchReveal == nil)
    }

    @MainActor
    @Test func selectionDropsOnceTheWindowLeavesTheResultsPage() {
        let addRelay = SettingsSearchTarget.addRelay.rawValue
        #expect(SettingsLocation(page: .relays, step: nil).shows(addRelay))
        // Back to another page, or a step opened over the result's page.
        #expect(!SettingsLocation(page: .profile, step: nil).shows(addRelay))
        #expect(!SettingsLocation(page: .relays, step: .relay(id: "r", name: "R")).shows(addRelay))
        // A page result, and an id the index does not hold.
        let donatePage = SettingsSearchIndex.entries.first { $0.page == .donate && $0.target == nil }!.id
        #expect(SettingsLocation(page: .donate, step: nil).shows(donatePage))
        #expect(!SettingsLocation(page: .donate, step: nil).shows("not-an-entry"))
    }

    @MainActor
    @Test func deleteProfileIsRefusedWhileAnAccountChangeRuns() throws {
        let workspace = WorkspaceState.preview()
        defer { withExtendedLifetime(workspace) {} }
        let router = SettingsWindowCoordinator(workspace: workspace)
        router.open(show: {})
        let entry = try #require(SettingsSearchIndex.entries.first { $0.page == .deleteProfile })

        workspace.isDeletingAllData = true
        router.reveal(entry, movingFocus: true)
        #expect(router.page == .profile)

        workspace.isDeletingAllData = false
        router.reveal(entry, movingFocus: true)
        #expect(router.page == .deleteProfile)
    }
}
