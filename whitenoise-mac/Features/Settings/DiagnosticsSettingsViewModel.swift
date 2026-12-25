import Foundation
import MarmotKit
import Observation

enum DiagnosticsSettingsError: Equatable {
    case unavailable(String)

    var message: String {
        switch self {
        case .unavailable(let message): message
        }
    }
}

@MainActor
@Observable
final class DiagnosticsSettingsViewModel {
    private(set) var settings: UsageDiagnosticsSettingsFfi?
    private(set) var status: UsageDiagnosticsStatusFfi?
    private(set) var auditSettings: AuditLogSettingsFfi?
    private(set) var auditLogFiles: [AuditLogFileFfi] = []
    private(set) var isLoading = false
    private(set) var isSavingUsage = false
    private(set) var isSavingAudit = false
    private(set) var isLoadingAuditLogs = false
    private(set) var isDeletingAuditLogs = false
    private(set) var isUploadingAuditLogs = false
    private(set) var auditUploadStatus: String?
    /// Whether the last read of the audit log files succeeded, so an empty `auditLogFiles` can be
    /// told apart from one a failed read emptied. Presentation only.
    private(set) var hasLoadedAuditLogs = false
    private(set) var error: DiagnosticsSettingsError?
    /// How long and how much audit logging keeps (MarmotKit 0.16.0).
    let retention: AuditLogRetentionViewModel

    @ObservationIgnored private let runtime: (any MarmotRuntime)?
    @ObservationIgnored private let productAnalytics: ProductAnalyticsRecorder?
    @ObservationIgnored private var isActive = true

    init(
        runtime: (any MarmotRuntime)?,
        productAnalytics: ProductAnalyticsRecorder? = nil
    ) {
        self.runtime = runtime
        self.productAnalytics = productAnalytics
        retention = AuditLogRetentionViewModel(runtime: runtime)
    }

    /// The retention pickers wait while the page reloads or a save runs: a reload's read that
    /// overlapped a change could finish after it and put the older policy back on screen.
    var canChangeRetention: Bool {
        !isLoading && !retention.isBusy
    }

    /// MDK enforces retention whether or not logging is on right now, so the section shows once
    /// retention has been read (or failed to be), independent of the other audit reads.
    var showsRetention: Bool {
        retention.retention != nil || retention.error != nil
    }

    func load() async {
        guard let runtime, !isLoading else { return }
        isLoading = true
        defer { isLoading = false }
        do {
            // The receipt is read and kept on its own: the first-run prompt decides from it alone,
            // and losing it to a failed status or audit read would let the prompt close without
            // recording a decline, leaving the receipt pending for the next sign-in.
            let receipt = try await FFIExecutor.run { [runtime] in try runtime.usageDiagnosticsSettings() }
            guard isActive else { return }
            settings = receipt
            let loaded = try await FFIExecutor.run { [runtime] in
                (try runtime.usageDiagnosticsStatus(), try runtime.auditLogSettings())
            }
            guard isActive else { return }
            status = loaded.0
            auditSettings = loaded.1
            configureProductAnalytics(for: receipt)
            error = nil
            await loadAuditLogs()
        } catch {
            productAnalytics?.deactivate()
            self.error = .unavailable(UserFacingError.message(for: error))
        }
        // Retention is its own read with its own error: the settings above failing must not take
        // the pickers away. Still inside `isLoading`, so the pickers stay disabled until it lands.
        await retention.load()
    }

    /// The account is gone. A load outlives the page that asked for it, and one that ends after this
    /// installs nothing and must not start the usage reports again.
    func deactivate() { isActive = false }

    func setEnabled(_ enabled: Bool) async {
        guard let runtime, !isSavingUsage else { return }
        isSavingUsage = true
        defer { isSavingUsage = false }
        do {
            settings = try await FFIExecutor.run { [runtime] in
                try runtime.setUsageDiagnosticsConsent(enabled: enabled)
            }
            status = try await FFIExecutor.run { [runtime] in try runtime.usageDiagnosticsStatus() }
            if let settings {
                configureProductAnalytics(for: settings)
            }
            error = nil
        } catch is CancellationError {
            return
        } catch {
            productAnalytics?.deactivate()
            self.error = .unavailable(UserFacingError.message(for: error))
        }
    }

    func setAuditEnabled(_ enabled: Bool) async {
        guard let runtime, !isSavingAudit else { return }
        isSavingAudit = true
        defer { isSavingAudit = false }
        do {
            auditSettings = try await runtime.setAuditLogSettings(
                settings: AuditLogSettingsFfi(enabled: enabled)
            )
            error = nil
            await loadAuditLogs()
        } catch is CancellationError {
            return
        } catch {
            self.error = .unavailable(UserFacingError.message(for: error))
        }
    }

    func refresh() async {
        await load()
    }

    // MARK: - The first-run prompt

    /// Nobody on this Mac has answered the usage question yet, or the policy changed since.
    /// MarmotKit's receipt is device-wide, so this is what keeps the prompt to the first account.
    var isPromptPending: Bool { settings?.decision == .acceptanceRequired }

    /// Whether closing the prompt can run now: never while a write is in flight, so a decline
    /// cannot race the switch the user just flipped.
    var canFinishPrompt: Bool { !isLoading && !isSavingUsage && !isSavingAudit }

    /// Why a Mac that already answered is being asked again. Mirrors iOS's
    /// `DeviceDiagnosticsConsent.explanation` case for case, so both apps read MarmotKit's receipt
    /// the same way.
    var promptExplanation: String? {
        guard let settings, isPromptPending else { return nil }
        if settings.previouslyEnabled && settings.policyRevision.isEmpty {
            return L10n.string(
                "You previously shared reliability metrics. Sharing now also includes feature usage, so we need your permission again."
            )
        }
        if !settings.policyRevision.isEmpty {
            return L10n.string(
                "The scope of usage and diagnostics has changed. Review the updated information before sharing again."
            )
        }
        return nil
    }

    /// Closes the prompt the way iOS does: leaving the usage switch untouched is an answer, so a
    /// still-pending receipt is written as declined. Without that the receipt would stay pending
    /// and the next account signed up on this Mac would be asked the same question again.
    ///
    /// Returns whether the sheet may close. A failed write keeps it open with the error showing,
    /// because the choice was not recorded. A decline that *was* recorded closes it even if the
    /// status re-read after it failed: the receipt is what keeps the next account from being asked.
    /// An unreadable receipt (`settings == nil`) is not pending, so the sheet closes and
    /// Privacy & Security remains the place to choose.
    func finishPrompt() async -> Bool {
        guard canFinishPrompt else { return false }
        guard isPromptPending else { return true }
        await setEnabled(false)
        return !isPromptPending
    }

    /// The ✕: tries the same decline as Done, but closes even when the write fails, so a write
    /// that keeps failing cannot hold a modal over Chats. The receipt then stays pending and the
    /// next first entry asks again. Done stays strict (`finishPrompt()`).
    func dismissPrompt() async -> Bool {
        guard canFinishPrompt else { return false }
        _ = await finishPrompt()
        return true
    }

    func flush() async {
        guard let runtime else { return }
        do {
            try await runtime.flushProductAnalytics()
            guard !Task.isCancelled else { return }
            status = try await FFIExecutor.run { [runtime] in try runtime.usageDiagnosticsStatus() }
            error = nil
        } catch is CancellationError {
            return
        } catch {
            self.error = .unavailable(UserFacingError.message(for: error))
        }
    }

    func loadAuditLogs() async {
        guard let runtime, !isLoadingAuditLogs else { return }
        isLoadingAuditLogs = true
        defer { isLoadingAuditLogs = false }
        do {
            let files = try await FFIExecutor.run { [runtime] in try runtime.auditLogFiles() }
            guard isActive else { return }
            auditLogFiles = Self.sortedAuditLogFiles(files)
            hasLoadedAuditLogs = true
            error = nil
        } catch {
            auditLogFiles = []
            hasLoadedAuditLogs = false
            self.error = .unavailable(UserFacingError.message(for: error))
        }
    }

    /// Orders audit log files reverse chronologically (newest first), falling back to filename
    /// and path descending when timestamps match or are absent.
    nonisolated static func sortedAuditLogFiles(_ files: [AuditLogFileFfi]) -> [AuditLogFileFfi] {
        files.sorted { lhs, rhs in
            let lhsTime = lhs.modifiedAtMs ?? 0
            let rhsTime = rhs.modifiedAtMs ?? 0
            if lhsTime != rhsTime { return lhsTime > rhsTime }
            if lhs.fileName != rhs.fileName { return lhs.fileName > rhs.fileName }
            return lhs.path > rhs.path
        }
    }

    func deleteAllAuditLogs() async {
        guard let runtime, !isDeletingAuditLogs else { return }
        isDeletingAuditLogs = true
        auditUploadStatus = nil
        defer { isDeletingAuditLogs = false }
        do {
            for file in auditLogFiles {
                _ = try await runtime.deleteAuditLogFile(path: file.path)
            }
            error = nil
        } catch is CancellationError {
            return
        } catch {
            self.error = .unavailable(UserFacingError.message(for: error))
        }
        await loadAuditLogs()
    }

    func uploadAuditLogs() async {
        guard let runtime, !isUploadingAuditLogs else { return }
        isUploadingAuditLogs = true
        auditUploadStatus = nil
        defer { isUploadingAuditLogs = false }
        do {
            let result = try await runtime.postAuditLogTrackerUpdateV5()
            auditUploadStatus = Self.auditUploadStatusMessage(result)
            error = nil
            await loadAuditLogs()
        } catch is CancellationError {
            return
        } catch {
            self.error = .unavailable(UserFacingError.message(for: error))
        }
    }

    func diagnosticLogExport(path: String? = nil) async throws -> DiagnosticLogSnapshot {
        guard let runtime else { throw DiagnosticLogExport.ExportError.noLogs }
        let files = try await FFIExecutor.run { [runtime] in try runtime.auditLogFiles() }
        let file = try DiagnosticLogExport.fileForExport(in: files, path: path)
        for attempt in 0..<3 {
            do {
                return try await Task.detached(priority: .userInitiated) {
                    try DiagnosticLogExport.snapshot(file: file)
                }.value
            } catch DiagnosticLogExport.ExportError.fileChangedDuringRead where attempt < 2 {
                try await Task.sleep(for: .milliseconds(25))
            }
        }
        throw DiagnosticLogExport.ExportError.fileChangedDuringRead
    }

    static func preview() -> DiagnosticsSettingsViewModel {
        let model = DiagnosticsSettingsViewModel(runtime: nil)
        model.hasLoadedAuditLogs = true
        return model
    }

    private func configureProductAnalytics(for settings: UsageDiagnosticsSettingsFfi) {
        guard settings.decision == .granted, let runtime, let productAnalytics else {
            productAnalytics?.deactivate()
            return
        }
        productAnalytics.activate(
            event: { event in
                _ = try? runtime.recordProductEvent(event: event.ffi)
            },
            timing: { stage, durationMs, outcome in
                _ = try runtime.recordHostTiming(
                    name: stage.rawValue,
                    durationMs: durationMs,
                    outcome: outcome
                )
            }
        )
    }

    /// What one delivery pass did. Since MarmotKit 0.17 the pass is v5 only: the v4 whole-file
    /// upload is gone, and leftover v4 files stay local until retention expires them.
    static func auditUploadStatusMessage(_ result: AuditLogTrackerUpdateResultV5Ffi) -> String {
        guard result.enabled else {
            guard let reason = nonEmpty(result.v5?.skippedReason) else {
                return L10n.string("No audit logs uploaded.")
            }
            return String(format: L10n.string("Audit upload skipped: %@"), reason)
        }

        var lines: [String] = []
        guard let v5 = result.v5 else {
            lines.append(L10n.string("No audit destination is configured, so audit logs stay on this Mac."))
            return lines.joined(separator: " ")
        }
        if let reason = nonEmpty(v5.skippedReason) {
            lines.append(String(format: L10n.string("Audit upload skipped: %@"), reason))
            return lines.joined(separator: " ")
        }
        if v5.acceptedBatches > 0 {
            lines.append(L10n.string("Audit logs sent."))
        }
        if v5.blockedAccounts > 0 {
            lines.append(L10n.string("Some accounts could not send their audit logs."))
        }
        if v5.pendingAccounts > 0 {
            lines.append(L10n.string("Some audit logs are still waiting to be sent. Try again later."))
        }
        if lines.isEmpty {
            lines.append(L10n.string("Audit logs are up to date."))
        }
        return lines.joined(separator: " ")
    }

    private static func nonEmpty(_ value: String?) -> String? {
        guard let value, !value.isEmpty else { return nil }
        return value
    }
}
