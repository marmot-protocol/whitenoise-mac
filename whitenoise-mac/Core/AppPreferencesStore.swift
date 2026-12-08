//
//  AppPreferencesStore.swift
//  whitenoise-mac
//
//  Single injectable owner for app-wide `UserDefaults`-backed preferences.
//

import CoreGraphics
import Foundation
import Observation
import SwiftUI

@MainActor
@Observable
final class AppPreferencesStore {
    enum Key {
        static let activeAccount = "whitenoise.mac.activeAccountId"
        static let developerMode = "whitenoise.mac.developerMode"
        static let streamingDebugMode = "whitenoise.mac.streamingDebugMode"
        static let appearancePreference = "whitenoise.mac.appearancePreference"
        static let notificationPreviewMode = "whitenoise.mac.notificationPreviewMode"
        static let chatListWidth = "whitenoise.mac.chatListWidth"
        static let legacyHiddenMessages = "hiddenMessageIdsByChat"
        static let legacyImprovementsPromptOffered = "whitenoise.mac.improvementsPromptOfferedAccountIdHexes"
    }

    @ObservationIgnored let defaults: UserDefaults
    @ObservationIgnored private let ephemeralSuiteName: String?

    var chatListWidth: CGFloat {
        didSet {
            defaults.set(Double(chatListWidth), forKey: Key.chatListWidth)
        }
    }

    var developerMode: Bool {
        didSet {
            defaults.set(developerMode, forKey: Key.developerMode)
        }
    }

    var streamingDebugMode: Bool {
        didSet {
            defaults.set(streamingDebugMode, forKey: Key.streamingDebugMode)
        }
    }

    var appearancePreference: AppearancePreference {
        didSet {
            defaults.set(appearancePreference.rawValue, forKey: Key.appearancePreference)
        }
    }

    var notificationPreviewMode: NotificationPreviewMode {
        didSet {
            defaults.set(notificationPreviewMode.rawValue, forKey: Key.notificationPreviewMode)
        }
    }

    var languagePreference: AppLanguage {
        didSet {
            defaults.set(languagePreference.rawValue, forKey: AppLanguage.storageKey)
            if languagePreference == .system {
                observedSystemLocaleIdentifier = AppLanguage.currentSystemLocaleIdentifier()
            }
            AppLanguage.refreshCachedLocale(ifUsing: defaults)
        }
    }

    var observedSystemLocaleIdentifier = AppLanguage.currentSystemLocaleIdentifier()
    var systemLocaleRefreshRevision = 0

    init(defaults: UserDefaults = .standard, ephemeralSuiteName: String? = nil) {
        self.defaults = defaults
        self.ephemeralSuiteName = ephemeralSuiteName
        self.developerMode = defaults.bool(forKey: Key.developerMode)
        self.streamingDebugMode = defaults.bool(forKey: Key.streamingDebugMode)
        self.chatListWidth = ChatListWidthPolicy.restored(
            storedWidth: defaults.object(forKey: Key.chatListWidth) as? Double
        )
        let storedAppearance = defaults.string(forKey: Key.appearancePreference)
        self.appearancePreference = storedAppearance.flatMap(AppearancePreference.init(rawValue:)) ?? .system
        let storedPreviewMode = defaults.string(forKey: Key.notificationPreviewMode)
        self.notificationPreviewMode = storedPreviewMode.flatMap(NotificationPreviewMode.init(rawValue:)) ?? .full
        let storedLanguage = defaults.string(forKey: AppLanguage.storageKey)
        self.languagePreference = AppLanguage.resolved(rawValue: storedLanguage)
    }

    deinit {
        if let ephemeralSuiteName {
            UserDefaults(suiteName: ephemeralSuiteName)?.removePersistentDomain(forName: ephemeralSuiteName)
        }
    }

    /// A fresh throwaway `UserDefaults` suite, cleared at creation and removed on deallocation,
    /// for `-uiFixture` launches, previews, and isolated tests.
    static func makeEphemeral(suitePrefix: String = "dev.ipf.whitenoise.mac.ephemeral") -> AppPreferencesStore {
        let suiteName = "\(suitePrefix).\(ProcessInfo.processInfo.processIdentifier).\(UUID().uuidString)"
        if let defaults = UserDefaults(suiteName: suiteName) {
            defaults.removePersistentDomain(forName: suiteName)
            return AppPreferencesStore(defaults: defaults, ephemeralSuiteName: suiteName)
        }
        return AppPreferencesStore(defaults: UserDefaults())
    }

    #if DEBUG
        /// Under a unit-test host, a workspace that does not inject preferences gets a throwaway
        /// suite rather than `UserDefaults.standard`, matching `MessageMediaDiskCache.shared` so
        /// tests cannot pollute the developer's dev app or race with each other.
        static func makeDefaultForCurrentProcess() -> AppPreferencesStore {
            if isRunningUnderTest {
                return makeEphemeral()
            }
            return AppPreferencesStore(defaults: .standard)
        }

        private static var isRunningUnderTest: Bool {
            NSClassFromString("XCTestCase") != nil
                || ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil
        }
    #else
        static func makeDefaultForCurrentProcess() -> AppPreferencesStore {
            AppPreferencesStore(defaults: .standard)
        }
    #endif

    var preferredColorScheme: ColorScheme? {
        switch appearancePreference {
        case .system:
            nil
        case .light:
            .light
        case .dark:
            .dark
        }
    }

    var preferredLocale: Locale {
        if let locale = languagePreference.locale {
            return locale
        }
        _ = systemLocaleRefreshRevision
        return AppLanguage.currentSystemLocale()
    }

    func refreshSystemLanguageIfNeeded() {
        guard languagePreference == .system else { return }
        let systemLocaleIdentifier = AppLanguage.currentSystemLocaleIdentifier()
        guard systemLocaleIdentifier != observedSystemLocaleIdentifier else { return }

        observedSystemLocaleIdentifier = systemLocaleIdentifier
        AppLanguage.refreshCachedLocale(ifUsing: defaults)
        // `preferredLocale` reads this revision so SwiftUI has a concrete
        // observable mutation to re-render against after the system language
        // changes without rewriting the stored in-app language preference.
        systemLocaleRefreshRevision += 1
    }

    var savedActiveAccountId: String? {
        get { defaults.string(forKey: Key.activeAccount) }
        set {
            if let newValue {
                defaults.set(newValue, forKey: Key.activeAccount)
            } else {
                defaults.removeObject(forKey: Key.activeAccount)
            }
        }
    }

    var legacyHiddenMessages: [String: [String]]? {
        defaults.dictionary(forKey: Key.legacyHiddenMessages) as? [String: [String]]
    }

    func clearLegacyHiddenMessages() {
        defaults.removeObject(forKey: Key.legacyHiddenMessages)
    }

    func clearLegacyImprovementsPromptOffered() {
        defaults.removeObject(forKey: Key.legacyImprovementsPromptOffered)
    }
}
