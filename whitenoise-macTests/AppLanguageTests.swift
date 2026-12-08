//
//  AppLanguageTests.swift
//  whitenoise-macTests
//
//  Stateless unit tests for `AppLanguage` locale resolution from stored preferences and
//  `AppPreferencesStore` language switching (issue #1027). Process-wide cache invalidation tests
//  that call `AppLanguage.setDefaults(_:)` stay in the serialized `whitenoise_macTests` suite.
//

import Foundation
import Testing

@testable import whitenoise_mac

struct AppLanguageTests {
    @Test func resolvedRawValueMapsExplicitSystemAndInvalidValues() {
        #expect(AppLanguage.resolved(rawValue: nil) == .system)
        #expect(AppLanguage.resolved(rawValue: AppLanguage.system.rawValue) == .system)

        for language in AppLanguage.supportedAppLanguages {
            #expect(AppLanguage.resolved(rawValue: language.rawValue) == language)
            #expect(language.locale == Locale(identifier: language.rawValue))
        }
        #expect(AppLanguage.system.locale == nil)

        for invalid in ["", "xx-INVALID", "EN", "de_DE", " zh-Hans "] {
            #expect(AppLanguage.resolved(rawValue: invalid) == .system)
        }
    }

    @Test func resolvedLocaleUsesExplicitStoredLanguageOverSystemLocale() {
        let defaults = EphemeralUserDefaults()
        let systemOverride = Locale(identifier: "de_DE")

        AppLanguage.$systemLocaleOverride.withValue(systemOverride) {
            for language in [AppLanguage.french, .chineseSimplified, .chineseTraditional, .english] {
                defaults.set(language.rawValue, forKey: AppLanguage.storageKey)
                let resolved = AppLanguage.resolvedLocale(in: defaults)
                #expect(resolved.identifier == language.rawValue)
            }
        }
    }

    @Test(arguments: ["es_MX", "fr_FR", "ja_JP", "sw_KE"])
    func resolvedLocaleFallsBackToSystemLocaleForUnsetSystemAndCorruptValues(systemIdentifier: String) {
        let systemOverride = Locale(identifier: systemIdentifier)

        AppLanguage.$systemLocaleOverride.withValue(systemOverride) {
            let unsetDefaults = EphemeralUserDefaults()
            #expect(AppLanguage.resolvedLocale(in: unsetDefaults) == systemOverride)

            let explicitSystemDefaults = EphemeralUserDefaults()
            explicitSystemDefaults.set(AppLanguage.system.rawValue, forKey: AppLanguage.storageKey)
            #expect(AppLanguage.resolvedLocale(in: explicitSystemDefaults) == systemOverride)

            let corruptStringDefaults = EphemeralUserDefaults()
            corruptStringDefaults.set("not-a-supported-language", forKey: AppLanguage.storageKey)
            #expect(AppLanguage.resolvedLocale(in: corruptStringDefaults) == systemOverride)

            let corruptTypeDefaults = EphemeralUserDefaults()
            corruptTypeDefaults.set(42, forKey: AppLanguage.storageKey)
            #expect(AppLanguage.resolvedLocale(in: corruptTypeDefaults) == systemOverride)
        }
    }

    @Test func currentSystemLocaleAndIdentifierFollowTaskLocalOverride() {
        let supported = Locale(identifier: "fi_FI")
        AppLanguage.$systemLocaleOverride.withValue(supported) {
            #expect(AppLanguage.currentSystemLocale() == supported)
            #expect(AppLanguage.currentSystemLocaleIdentifier() == "fi_FI")
        }

        let unsupported = Locale(identifier: "ja_JP")
        AppLanguage.$systemLocaleOverride.withValue(unsupported) {
            #expect(AppLanguage.currentSystemLocale() == unsupported)
            #expect(AppLanguage.currentSystemLocaleIdentifier() == "ja_JP")
        }

        #expect(AppLanguage.currentSystemLocaleIdentifier() == Locale.autoupdatingCurrent.identifier)
    }

    @MainActor
    @Test func preferencesStoreRestoresCorruptAndExplicitValuesAndSwitchesLanguages() {
        let defaults = EphemeralUserDefaults()
        defaults.set("corrupt-locale-value", forKey: AppLanguage.storageKey)

        AppLanguage.$systemLocaleOverride.withValue(Locale(identifier: "ja_JP")) {
            let store = AppPreferencesStore(defaults: defaults)
            #expect(store.languagePreference == .system)
            #expect(store.preferredLocale.identifier == "ja_JP")

            store.languagePreference = .german
            #expect(defaults.string(forKey: AppLanguage.storageKey) == AppLanguage.german.rawValue)
            #expect(store.preferredLocale.identifier == AppLanguage.german.rawValue)

            // Re-initializing from the same defaults restores the explicit language.
            let reopened = AppPreferencesStore(defaults: defaults)
            #expect(reopened.languagePreference == .german)
            #expect(reopened.preferredLocale.identifier == AppLanguage.german.rawValue)

            // Switching back to `.system` resolves the current system locale and refreshes
            // `observedSystemLocaleIdentifier`.
            AppLanguage.$systemLocaleOverride.withValue(Locale(identifier: "fr_FR")) {
                reopened.languagePreference = .system
                #expect(defaults.string(forKey: AppLanguage.storageKey) == AppLanguage.system.rawValue)
                #expect(reopened.observedSystemLocaleIdentifier == "fr_FR")
                #expect(reopened.preferredLocale.identifier == "fr_FR")
            }
        }
    }
}
