//
//  AppLockPreference.swift
//  whitenoise-mac
//
//  User-configurable macOS app lock preference: opt-in toggle and relock delay.
//  Stored in the injected `UserDefaults` owned by `AppPreferencesStore` so tests,
//  previews, and UI fixtures remain isolated from `UserDefaults.standard`.
//

import Foundation
import Observation

/// How long White Noise may stay in the background before locking again.
///
/// Sleep, screen lock, manual lock, and relaunch always lock when app lock is enabled;
/// this policy controls automatic relocking when switching away to another application.
nonisolated enum AppLockDelay: String, CaseIterable, Identifiable, Sendable {
    case immediately
    case oneMinute
    case fiveMinutes
    case fifteenMinutes
    case oneHour
    case manualOnly

    var id: Self { self }

    /// Elapsed seconds away from White Noise before relocking, or `nil` when only explicit
    /// locks (manual command, Mac sleep, screen lock, or relaunch) should lock the app.
    var timeoutSeconds: TimeInterval? {
        switch self {
        case .immediately:
            0
        case .oneMinute:
            60
        case .fiveMinutes:
            300
        case .fifteenMinutes:
            900
        case .oneHour:
            3600
        case .manualOnly:
            nil
        }
    }

    func title(in locale: Locale = .current) -> String {
        switch self {
        case .immediately:
            L10n.string("Immediately", locale: locale)
        case .oneMinute:
            L10n.string("After 1 minute", locale: locale)
        case .fiveMinutes:
            L10n.string("After 5 minutes", locale: locale)
        case .fifteenMinutes:
            L10n.string("After 15 minutes", locale: locale)
        case .oneHour:
            L10n.string("After 1 hour", locale: locale)
        case .manualOnly:
            L10n.string("Only when locked manually", locale: locale)
        }
    }
}

@MainActor
@Observable
final class AppLockPreference {
    enum Key {
        static let isEnabled = "whitenoise.mac.appLock.enabled"
        static let delay = "whitenoise.mac.appLock.delay"
    }

    @ObservationIgnored private let defaults: UserDefaults

    private(set) var isEnabled: Bool
    private(set) var delay: AppLockDelay

    init(defaults: UserDefaults) {
        self.defaults = defaults
        self.isEnabled = defaults.bool(forKey: Key.isEnabled)
        let storedDelay = defaults.string(forKey: Key.delay)
        self.delay = storedDelay.flatMap(AppLockDelay.init(rawValue:)) ?? .fiveMinutes
    }

    func setEnabled(_ enabled: Bool) {
        guard isEnabled != enabled else { return }
        isEnabled = enabled
        defaults.set(enabled, forKey: Key.isEnabled)
    }

    func setDelay(_ delay: AppLockDelay) {
        guard self.delay != delay else { return }
        self.delay = delay
        defaults.set(delay.rawValue, forKey: Key.delay)
    }

    /// Restores defaults for Erase App Data.
    func reset() {
        isEnabled = false
        delay = .fiveMinutes
        defaults.removeObject(forKey: Key.isEnabled)
        defaults.removeObject(forKey: Key.delay)
    }
}

/// View- and feature-facing interface for App Lock state and actions so `Features` and `Views`
/// remain independent of `Session/AppLockController` (`App → Session → Features → Core`).
@MainActor
protocol AppLockPresenting: AnyObject {
    var preference: AppLockPreference { get }
    var isLocked: Bool { get }
    var isAuthenticating: Bool { get }
    var isTogglingSetting: Bool { get }
    var canLockManually: Bool { get }
    var unlockError: String? { get }
    var settingsError: String? { get }
    @discardableResult func enableAppLock() async -> Bool
    @discardableResult func disableAppLock() async -> Bool
    @discardableResult func unlock() async -> Bool
    func updateDelay(_ delay: AppLockDelay)
    func lockNow()
}
