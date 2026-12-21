//
//  LockdownModePolicy.swift
//  whitenoise-mac
//
//  Detects macOS Lockdown Mode via Apple's public WebKit API (`WKWebpagePreferences`) and
//  provides session-only manual avatar reveal tracking so received media never decodes
//  automatically while Lockdown Mode is active (#1313).
//

import AppKit
import Foundation
import Observation
import SwiftUI
import WebKit

/// Observes system Lockdown Mode on macOS.
///
/// Uses WebKit's public `WKWebpagePreferences().isLockdownModeEnabled` API (matching White Noise
/// for iOS, requiring no private defaults or special entitlements). Refreshes on app activation
/// so enabling or disabling Lockdown Mode in System Settings is picked up promptly.
@MainActor
@Observable
final class LockdownModeMonitor {
    static let shared = LockdownModeMonitor()

    private(set) var isEnabled: Bool

    @ObservationIgnored private let detect: @MainActor () -> Bool
    @ObservationIgnored private var changeHandlers: [UUID: @MainActor (Bool) -> Void] = [:]
    @ObservationIgnored private var activationObserver: NSObjectProtocol?

    init(
        detect: @escaping @MainActor () -> Bool = LockdownModeMonitor.systemLockdownModeEnabled,
        observeAppActivation: Bool = true
    ) {
        self.detect = detect
        self.isEnabled = detect()
        if observeAppActivation {
            activationObserver = NotificationCenter.default.addObserver(
                forName: NSApplication.didBecomeActiveNotification,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.refresh()
                }
            }
        }
    }

    deinit {
        if let activationObserver {
            NotificationCenter.default.removeObserver(activationObserver)
        }
    }

    @discardableResult
    func refresh() -> Bool {
        let latest = detect()
        guard latest != isEnabled else { return false }
        isEnabled = latest
        for handler in changeHandlers.values {
            handler(latest)
        }
        return true
    }

    /// Registers a callback fired whenever `isEnabled` changes. Returns a cancellation token.
    func observeChanges(_ handler: @escaping @MainActor (Bool) -> Void) -> UUID {
        let id = UUID()
        changeHandlers[id] = handler
        return id
    }

    func removeObserver(_ id: UUID) {
        changeHandlers.removeValue(forKey: id)
    }

    static func systemLockdownModeEnabled() -> Bool {
        WKWebpagePreferences().isLockdownModeEnabled
    }
}

/// Session-only manual avatar reveals while Lockdown Mode is active, scoped to one signed-in
/// account (`AccountScope`). Cleared automatically on account switch, sign-out, or removal.
@MainActor
@Observable
final class LockdownAvatarReveals {
    private(set) var revealedSeeds: Set<String> = []

    func isRevealed(_ seed: String) -> Bool {
        guard let normalized = Self.normalize(seed) else { return false }
        return revealedSeeds.contains(normalized)
    }

    func reveal(_ seed: String) {
        guard let normalized = Self.normalize(seed) else { return }
        revealedSeeds.insert(normalized)
    }

    func reset() {
        revealedSeeds.removeAll()
    }

    private static func normalize(_ raw: String) -> String? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return trimmed.isEmpty ? nil : trimmed
    }
}

extension EnvironmentValues {
    /// Session-only avatar reveals for the active account under Lockdown Mode.
    @Entry var lockdownAvatarReveals: LockdownAvatarReveals?
}
