import AppKit
import Foundation
import LocalAuthentication
import SwiftUI
import os

/// Whether macOS device-owner authentication (Touch ID or system password) can currently run.
nonisolated enum DeviceOwnerAuthenticationAvailability: Equatable, Sendable {
    case available
    case unavailable(message: String)
}

/// Outcome of verifying the Mac owner with Touch ID or the macOS account password.
nonisolated enum DeviceOwnerAuthenticationResult: Equatable, Sendable {
    case authenticated
    case cancelled
    case failed(message: String)
}

/// Verifies that the person at this Mac is the device owner before revealing device-linking
/// verification emoji, removing a linked device, or unlocking White Noise.
nonisolated protocol DeviceOwnerAuthenticating: Sendable {
    func canAuthenticate() -> DeviceOwnerAuthenticationAvailability
    func authenticate(localizedReason: String) async -> DeviceOwnerAuthenticationResult
}

nonisolated extension DeviceOwnerAuthenticating {
    func canAuthenticate() -> DeviceOwnerAuthenticationAvailability {
        .available
    }
}

/// Production `LocalAuthentication` owner verification using Touch ID or the macOS account password.
nonisolated final class LocalAuthenticationDeviceOwnerAuthenticator: DeviceOwnerAuthenticating {
    private static let activePrompts = OSAllocatedUnfairLock(initialState: 0)
    static var isPrompting: Bool { activePrompts.withLock { $0 > 0 } }
    func canAuthenticate() -> DeviceOwnerAuthenticationAvailability {
        let context = LAContext()
        var policyError: NSError?
        guard context.canEvaluatePolicy(.deviceOwnerAuthentication, error: &policyError) else {
            let message =
                policyError?.localizedDescription ?? L10n.string("Authentication isn’t available on this Mac.")
            return .unavailable(message: message)
        }
        return .available
    }

    func authenticate(localizedReason: String) async -> DeviceOwnerAuthenticationResult {
        let context = LAContext()
        var policyError: NSError?
        guard context.canEvaluatePolicy(.deviceOwnerAuthentication, error: &policyError) else {
            let message =
                policyError?.localizedDescription ?? L10n.string("Authentication isn’t available on this Mac.")
            return .failed(message: message)
        }
        Self.activePrompts.withLock { $0 += 1 }
        defer { Self.activePrompts.withLock { $0 -= 1 } }
        do {
            let ok = try await context.evaluatePolicy(
                .deviceOwnerAuthentication,
                localizedReason: localizedReason
            )
            return ok ? .authenticated : .cancelled
        } catch let error as LAError {
            switch error.code {
            case .userCancel, .appCancel, .systemCancel:
                return .cancelled
            default:
                return .failed(message: error.localizedDescription)
            }
        } catch {
            return .failed(message: error.localizedDescription)
        }
    }
}

/// Persisted per-account timestamps of unanswered or declined device-link prompts so repeated
/// requests within one hour consolidate into a single compromise warning across app launches.
///
/// Backed by an injected `UserDefaults` (from `AppPreferencesStore.defaults`), never touching
/// `UserDefaults.standard` directly in tests.
nonisolated struct DeviceLinkRequestLedger: @unchecked Sendable {
    static let keyPrefix = "whitenoise.mac.devices.unansweredLinkRequests."
    static let repeatWindowSeconds: TimeInterval = 3600
    private static let maxStoredEntries = 128
    private static let maxHandledPromptIds = 256

    nonisolated struct RecordedEntry: Codable, Equatable, Sendable {
        let promptId: String
        let slotIdHex: String?
        let occurredAt: TimeInterval

        init(promptId: String, slotIdHex: String? = nil, occurredAt: TimeInterval) {
            self.promptId = promptId
            let normalizedSlot = slotIdHex?.trimmingCharacters(in: .whitespacesAndNewlines)
            self.slotIdHex = normalizedSlot?.isEmpty == false ? normalizedSlot : nil
            self.occurredAt = occurredAt
        }
    }

    private nonisolated struct AccountRecord: Codable, Equatable {
        var entries: [RecordedEntry] = []
        var handledPromptIds: [String] = []
    }

    private let defaults: UserDefaults

    init(defaults: UserDefaults) {
        self.defaults = defaults
    }

    /// Records `promptId` once with its original `occurredAt` timestamp and optional `slotIdHex` if
    /// it is within the repeat window and has not already been recorded or handled. Returns `true`
    /// when state changed.
    @discardableResult
    func record(
        promptId: String,
        slotIdHex: String? = nil,
        accountIdHex: String,
        occurredAt: Date,
        now: Date
    ) -> Bool {
        guard !promptId.isEmpty else { return false }
        let timestamp = occurredAt.timeIntervalSince1970
        let cutoff = now.timeIntervalSince1970 - Self.repeatWindowSeconds
        guard timestamp >= cutoff else { return false }

        let key = storageKey(for: accountIdHex)
        var record = loadRecord(forKey: key)
        guard !record.handledPromptIds.contains(promptId),
            !record.entries.contains(where: { $0.promptId == promptId })
        else { return false }

        record.entries.append(RecordedEntry(promptId: promptId, slotIdHex: slotIdHex, occurredAt: timestamp))
        if record.entries.count > Self.maxStoredEntries {
            record.entries = Array(record.entries.suffix(Self.maxStoredEntries))
        }
        saveRecord(record, forKey: key)
        return true
    }

    /// Marks `promptIds` as handled (approved, answered elsewhere, or already acted upon) so
    /// retained MDK snapshot entries are never re-recorded into the repeated-request counter.
    @discardableResult
    func markHandled(_ promptIds: some Sequence<String>, accountIdHex: String) -> Bool {
        let normalized = promptIds.filter { !$0.isEmpty }
        guard !normalized.isEmpty else { return false }
        let key = storageKey(for: accountIdHex)
        var record = loadRecord(forKey: key)
        let before = record

        let idSet = Set(normalized)
        record.entries.removeAll { idSet.contains($0.promptId) }
        for id in normalized where !record.handledPromptIds.contains(id) {
            record.handledPromptIds.append(id)
        }
        if record.handledPromptIds.count > Self.maxHandledPromptIds {
            record.handledPromptIds = Array(record.handledPromptIds.suffix(Self.maxHandledPromptIds))
        }
        guard record != before else { return false }
        saveRecord(record, forKey: key)
        return true
    }

    /// Read-only query of unanswered/declined prompt records within the last hour for
    /// `accountIdHex`. Never mutates `UserDefaults`, so it is safe to call from SwiftUI view
    /// evaluation.
    func recentEntries(accountIdHex: String, now: Date) -> [RecordedEntry] {
        let key = storageKey(for: accountIdHex)
        let cutoff = now.timeIntervalSince1970 - Self.repeatWindowSeconds
        let record = loadRecord(forKey: key)
        return record.entries.filter { $0.occurredAt >= cutoff }
    }

    /// Read-only query of unanswered/declined prompt IDs within the last hour for `accountIdHex`.
    /// Never mutates `UserDefaults`, so it is safe to call from SwiftUI view evaluation.
    func recentPromptIds(accountIdHex: String, now: Date) -> Set<String> {
        Set(recentEntries(accountIdHex: accountIdHex, now: now).map(\.promptId))
    }

    /// Clears all recorded entries for one account (when the profile is deleted or unlinked).
    func clear(accountIdHex: String) {
        defaults.removeObject(forKey: storageKey(for: accountIdHex))
    }

    /// Forgets every account's record, for Erase App Data.
    func reset() {
        for key in defaults.dictionaryRepresentation().keys where key.hasPrefix(Self.keyPrefix) {
            defaults.removeObject(forKey: key)
        }
    }

    private func storageKey(for accountIdHex: String) -> String {
        Self.keyPrefix + accountIdHex.lowercased()
    }

    private func loadRecord(forKey key: String) -> AccountRecord {
        guard let data = defaults.data(forKey: key),
            let decoded = try? JSONDecoder().decode(AccountRecord.self, from: data)
        else { return AccountRecord() }
        return decoded
    }

    private func saveRecord(_ record: AccountRecord, forKey key: String) {
        if record.entries.isEmpty && record.handledPromptIds.isEmpty {
            defaults.removeObject(forKey: key)
        } else if let data = try? JSONEncoder().encode(record) {
            defaults.set(data, forKey: key)
        }
    }
}

/// Reference-counted per-window screen-capture guard so overlapping SwiftUI view updates or
/// multiple protected views in the same window never overwrite the window's original `sharingType`
/// with `.none`.
@MainActor
private enum WindowScreenCaptureRegistry {
    private final class Entry {
        let originalSharingType: NSWindow.SharingType
        var count: Int

        init(originalSharingType: NSWindow.SharingType) {
            self.originalSharingType = originalSharingType
            self.count = 1
        }
    }

    private static let entries = NSMapTable<NSWindow, Entry>.weakToStrongObjects()

    static func acquire(for window: NSWindow) {
        if let existing = entries.object(forKey: window) {
            existing.count += 1
        } else {
            entries.setObject(Entry(originalSharingType: window.sharingType), forKey: window)
        }
        window.sharingType = .none
    }

    static func release(for window: NSWindow) {
        guard let existing = entries.object(forKey: window) else { return }
        existing.count -= 1
        if existing.count <= 0 {
            entries.removeObject(forKey: window)
            window.sharingType = existing.originalSharingType
        }
    }
}

/// Requests that macOS exclude the hosting `NSWindow` (specifically a `.sheet`'s own window) from
/// legacy window-sharing capture while this view is attached, restoring its prior `sharingType`
/// when removed. Note that `NSWindow.sharingType = .none` is best-effort: newer ScreenCaptureKit
/// capture paths on macOS 15+ may not honor it.
struct WindowScreenSharingProtection: NSViewRepresentable {
    func makeNSView(context: Context) -> ProtectionView {
        ProtectionView()
    }

    func updateNSView(_ nsView: ProtectionView, context: Context) {
        nsView.ensureProtectedIfInWindow()
    }

    static func dismantleNSView(_ nsView: ProtectionView, coordinator: ()) {
        nsView.restoreWindowSharingType()
    }

    final class ProtectionView: NSView {
        private weak var protectedWindow: NSWindow?

        override func viewWillMove(toWindow newWindow: NSWindow?) {
            super.viewWillMove(toWindow: newWindow)
            if newWindow !== protectedWindow {
                restoreWindowSharingType()
            }
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            ensureProtectedIfInWindow()
        }

        func ensureProtectedIfInWindow() {
            if window !== protectedWindow {
                restoreWindowSharingType()
            }
            if let window, protectedWindow == nil {
                protectedWindow = window
                WindowScreenCaptureRegistry.acquire(for: window)
            }
        }

        func restoreWindowSharingType() {
            if let protectedWindow {
                WindowScreenCaptureRegistry.release(for: protectedWindow)
            }
            protectedWindow = nil
        }
    }
}

extension View {
    /// Sets `sharingType = .none` on this view's own `NSWindow` while visible, keeping sensitive
    /// sheets (like device-link verification emoji) out of screen sharing without hiding the main
    /// chat window behind them.
    func preventScreenCapture() -> some View {
        background { WindowScreenSharingProtection() }
    }
}
