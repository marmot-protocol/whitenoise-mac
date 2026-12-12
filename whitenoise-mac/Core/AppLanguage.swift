import Foundation
import os

nonisolated enum AppLanguage: String, CaseIterable, Identifiable {
    case system
    case english = "en"
    case german = "de"
    case spanish = "es"
    case french = "fr"
    case italian = "it"
    case portuguese = "pt"
    case russian = "ru"
    case turkish = "tr"
    case finnish = "fi"
    case chineseSimplified = "zh-Hans"
    case chineseTraditional = "zh-Hant"

    static let storageKey = "whitenoise.mac.appearance.language"

    static var supportedAppLanguages: [AppLanguage] {
        [
            .english,
            .german,
            .spanish,
            .french,
            .italian,
            .portuguese,
            .russian,
            .turkish,
            .finnish,
            .chineseSimplified,
            .chineseTraditional,
        ]
    }

    static var pickerChoices: [AppLanguage] {
        [.system] + supportedAppLanguages
    }

    // `currentLocale` is read from many hot paths (SwiftUI view bodies that
    // re-evaluate frequently, per-message mapping) on the main thread. Resolving
    // it must not read `UserDefaults` or allocate a `Locale` on every call. We
    // cache the resolved locale in memory and only recompute it when the stored
    // language preference or effective system locale changes. The unfair lock
    // keeps the cache safe if `currentLocale` is ever touched off the main thread.
    // The generation token prevents a cache-miss resolver from publishing a stale
    // `UserDefaults` read if `refreshCachedLocale()` updates the preference while
    // resolution happens outside the lock.
    private struct LocaleCache: @unchecked Sendable {
        var defaults: UserDefaults = .standard
        var locale: Locale?
        var twelveHourLocale: Locale?
        var generation: UInt64 = 0
    }

    private static let cachedLocale = OSAllocatedUnfairLock<LocaleCache>(initialState: LocaleCache())

    /// Stands in for the Mac's own locale (`.autoupdatingCurrent`) inside one task tree, set with
    /// `$systemLocaleOverride.withValue(_:operation:)`. A documented exception to "no test hooks
    /// in app code", like iOS's `AppLanguage.testDefaults`: threading a system locale through
    /// every `L10n` and `DisplayText` call would cost far more than it buys. Tests use it to play a
    /// system language or hour cycle, and Debug and Release run the same code. Nothing in the app
    /// sets it.
    ///
    /// Only the override itself is task-scoped. The locale resolved from it (`cachedLocale`) and
    /// `L10n`'s localized bundle cache are process-wide, so a `refreshCachedLocale()` inside the
    /// scope shows that locale to every test running at the time. A test that refreshes them
    /// inside the scope must stay in the serialized `whitenoise_macTests` suite and refresh again
    /// on exit.
    @TaskLocal static var systemLocaleOverride: Locale?

    static var currentLocale: Locale {
        currentLocalePair.locale
    }

    /// The selected locale with a forced 12-hour clock, cached alongside `currentLocale` so
    /// per-message timestamp formatting does not rebuild `Locale.Components` on the hot path.
    static var currentTwelveHourLocale: Locale {
        currentLocalePair.twelveHourLocale
    }

    /// `locale` with the Mac's own 12- or 24-hour clock, for message times: the selected language
    /// decides the words and the order, System Settings decides the hour cycle (as on iOS).
    ///
    /// An explicit app language is built from a bare identifier, which carries that language's
    /// default clock rather than the user's, so the system's hour cycle is copied onto it.
    static func deviceClockLocale(for locale: Locale) -> Locale {
        let hourCycle = systemLocale().hourCycle
        let key = DeviceClockKey(identifier: locale.identifier, hourCycle: hourCycle)
        if let cached = deviceClockLocales.withLock({ $0[key] }) {
            return cached
        }
        var components = Locale.Components(locale: locale)
        components.hourCycle = hourCycle
        let resolved = Locale(components: components)
        deviceClockLocales.withLock { cache in
            // A handful of keys at most (one per language and clock); clear rather than grow.
            if cache.count > 32 { cache.removeAll() }
            cache[key] = resolved
        }
        return resolved
    }

    private struct DeviceClockKey: Hashable {
        let identifier: String
        let hourCycle: Locale.HourCycle
    }

    private static let deviceClockLocales = OSAllocatedUnfairLock<[DeviceClockKey: Locale]>(initialState: [:])

    static func twelveHourLocale(for locale: Locale) -> Locale {
        let pair = currentLocalePair
        guard locale.identifier != pair.locale.identifier else {
            return pair.twelveHourLocale
        }
        return makeTwelveHourLocale(from: locale)
    }

    private static var currentLocalePair: (locale: Locale, twelveHourLocale: Locale) {
        while true {
            let snapshot = cachedLocale.withLock { cache in
                (
                    locale: cache.locale,
                    twelveHourLocale: cache.twelveHourLocale,
                    generation: cache.generation
                )
            }
            if let locale = snapshot.locale,
                let twelveHourLocale = snapshot.twelveHourLocale
            {
                return (locale, twelveHourLocale)
            }

            let resolvedLocale = resolvedLocaleFromDefaults()
            let resolvedTwelveHourLocale = makeTwelveHourLocale(from: resolvedLocale)
            if let pair = cachedLocale.withLock({ cache -> (Locale, Locale)? in
                if let locale = cache.locale,
                    let twelveHourLocale = cache.twelveHourLocale
                {
                    return (locale, twelveHourLocale)
                }
                guard cache.generation == snapshot.generation else {
                    return nil
                }
                cache.locale = resolvedLocale
                cache.twelveHourLocale = resolvedTwelveHourLocale
                return (resolvedLocale, resolvedTwelveHourLocale)
            }) {
                return pair
            }
        }
    }

    /// Replaces the `UserDefaults` domain that `currentLocale` reads the saved language from,
    /// and refreshes the cached locale and localized bundle. Returns the previous domain.
    ///
    /// Installed once at launch by `AppLaunchConfiguration.makeWorkspace()` (so `-uiFixture`
    /// launches and the unit-test host never read `UserDefaults.standard`). Tests that swap this
    /// domain mutate the same process-wide locale cache as `refreshCachedLocale()`, so they stay
    /// inside the serialized `whitenoise_macTests` suite and restore the previous domain on exit.
    @discardableResult
    static func setDefaults(_ defaults: UserDefaults) -> UserDefaults {
        let previous = cachedLocale.withLockUnchecked { cache -> UserDefaults in
            let old = cache.defaults
            cache.defaults = defaults
            cache.generation &+= 1
            cache.locale = nil
            cache.twelveHourLocale = nil
            return old
        }
        refreshCachedLocale()
        return previous
    }

    /// Recompute the cached locale only when `defaults` is the active domain `AppLanguage` reads
    /// from, so isolated workspaces do not clobber the process-wide locale cache.
    static func refreshCachedLocale(ifUsing defaults: UserDefaults) {
        let matches = cachedLocale.withLockUnchecked { $0.defaults === defaults }
        guard matches else { return }
        refreshCachedLocale()
    }

    /// Recompute the cached locale from the stored language preference. Call this
    /// whenever the preference changes so `currentLocale` remains an
    /// allocation-free in-memory read in the common case. Also invalidates
    /// `L10n`'s cached `.lproj` bundle, which is keyed on the same preference.
    static func refreshCachedLocale() {
        let locale = resolvedLocaleFromDefaults()
        let twelveHourLocale = makeTwelveHourLocale(from: locale)
        cachedLocale.withLock { cache in
            cache.generation &+= 1
            cache.locale = locale
            cache.twelveHourLocale = twelveHourLocale
        }
        // The localized `.lproj` bundle is cached against this same preference,
        // so invalidate it here too (the single shared invalidation point).
        L10n.refreshCachedLocalizedBundle()
    }

    private static func makeTwelveHourLocale(from locale: Locale) -> Locale {
        var components = Locale.Components(locale: locale)
        components.hourCycle = .oneToTwelve
        return Locale(components: components)
    }

    private static func resolvedLocaleFromDefaults() -> Locale {
        let defaults = cachedLocale.withLockUnchecked { $0.defaults }
        return resolvedLocale(in: defaults)
    }

    static func resolvedLocale(in defaults: UserDefaults) -> Locale {
        let rawValue = defaults.string(forKey: storageKey)
        let language = resolved(rawValue: rawValue)
        return language.locale ?? systemLocale()
    }

    private static func systemLocale() -> Locale {
        systemLocaleOverride ?? .autoupdatingCurrent
    }

    static func currentSystemLocale() -> Locale {
        systemLocale()
    }

    static func currentSystemLocaleIdentifier() -> String {
        systemLocale().identifier
    }

    static func resolved(rawValue: String?) -> AppLanguage {
        rawValue.flatMap(AppLanguage.init(rawValue:)) ?? .system
    }

    var id: String { rawValue }

    var locale: Locale? {
        switch self {
        case .system:
            nil
        default:
            Locale(identifier: rawValue)
        }
    }

    var displayName: String {
        displayName(in: AppLanguage.currentLocale)
    }

    func displayName(in locale: Locale) -> String {
        switch self {
        case .system:
            L10n.string("System", locale: locale)
        case .english:
            "English"
        case .german:
            "Deutsch"
        case .spanish:
            "Español"
        case .french:
            "Français"
        case .italian:
            "Italiano"
        case .portuguese:
            "Português"
        case .russian:
            "Русский"
        case .turkish:
            "Türkçe"
        case .finnish:
            "Suomi"
        case .chineseSimplified:
            "简体中文"
        case .chineseTraditional:
            "繁體中文"
        }
    }
}
