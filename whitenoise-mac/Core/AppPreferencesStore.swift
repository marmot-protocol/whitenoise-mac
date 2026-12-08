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
import os

/// An in-memory `UserDefaults` subclass that never talks to `cfprefsd` or creates `.plist` files
/// in `~/Library/Preferences`. Used by `-uiFixture` launches, previews, and unit tests.
nonisolated final class EphemeralUserDefaults: UserDefaults, @unchecked Sendable {
    private let storage = OSAllocatedUnfairLock<[String: Any]>(initialState: [:])

    override init?(suiteName suitename: String?) {
        super.init(suiteName: suitename)
    }

    override func object(forKey defaultName: String) -> Any? {
        storage.withLock { $0[defaultName] }
    }

    override func set(_ value: Any?, forKey defaultName: String) {
        storage.withLock { state in
            if let value {
                state[defaultName] = value
            } else {
                _ = state.removeValue(forKey: defaultName)
            }
        }
    }

    override func removeObject(forKey defaultName: String) {
        storage.withLock { _ = $0.removeValue(forKey: defaultName) }
    }

    override func dictionaryRepresentation() -> [String: Any] {
        storage.withLock { $0 }
    }

    override func synchronize() -> Bool {
        true
    }
}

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
    let remoteGIFLoading: RemoteGIFLoadingPreference
    let stickerLoading: StickerLoadingPreference
    let dictation: DictationPreference
    let linkPreview: LinkPreviewPreference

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

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        self.remoteGIFLoading = RemoteGIFLoadingPreference(defaults: defaults)
        self.stickerLoading = StickerLoadingPreference(defaults: defaults)
        self.dictation = DictationPreference(defaults: defaults)
        self.linkPreview = LinkPreviewPreference(defaults: defaults)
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

    /// An in-memory throwaway store for `-uiFixture` launches, previews, and isolated tests.
    static func makeEphemeral() -> AppPreferencesStore {
        AppPreferencesStore(defaults: EphemeralUserDefaults())
    }

    /// Under a unit-test host, a workspace that does not inject preferences gets a throwaway
    /// in-memory store rather than `UserDefaults.standard`, matching `MessageMediaDiskCache.shared`
    /// so tests cannot pollute the developer's dev app or race with each other.
    static func makeDefaultForCurrentProcess() -> AppPreferencesStore {
        if AppLaunchConfiguration.isRunningUnderTest {
            return makeEphemeral()
        }
        return AppPreferencesStore(defaults: .standard)
    }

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

    /// Resets per-feature preferences and ledgers owned by this domain, for Erase App Data.
    func resetFeaturePreferences() {
        remoteGIFLoading.reset()
        stickerLoading.reset()
        dictation.reset()
        StickerDefaultPackLedger(defaults: defaults).reset()
        linkPreview.reset()
    }
}
