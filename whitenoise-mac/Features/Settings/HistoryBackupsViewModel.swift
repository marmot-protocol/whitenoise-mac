//
//  HistoryBackupsViewModel.swift
//  whitenoise-mac
//
//  Account-scoped ViewModel driving encrypted chat-history backups and history-only restoration
//  through MDK's backup bindings (#1339).
//
//  Ownership & privacy invariants:
//  - Bound to one `accountRef` + `runtime` lifetime on `AccountScope.settingsModel`. Switching
//    accounts or signing out calls `deactivate()`, which cancels active observation, clears
//    in-memory recovery words, and asks MDK to forget any unconfirmed setup words.
//  - Recovery words are never written to logs, analytics, `UserDefaults`, or persistent UI state.
//  - Leaving the History Backups screen clears typed restore words and stops watching, without
//    cancelling an in-flight restore owned by MDK.
//

import AppKit
import Foundation
import MarmotKit
import Observation

@MainActor
@Observable
final class HistoryBackupsViewModel {
    enum Action: Equatable {
        case refresh
        case beginSetup
        case confirmSetup
        case cancelSetup
        case turnOff
        case runDuePass
        case beginRestore
        case cancelRestore
    }

    enum ProblemScope: Equatable {
        case status
        case setup
        case restore
    }

    private static let concealedPasteboardType = NSPasteboard.PasteboardType("org.nspasteboard.ConcealedType")
    private static let transientPasteboardType = NSPasteboard.PasteboardType("org.nspasteboard.TransientType")
    private static let maxWatchRetries = 6

    private(set) var status: HistoryBackupStatus = .loading
    private(set) var setup: RecoveryWordsSetup?
    private(set) var restore: HistoryRestoreProgress?
    private(set) var activeAction: Action?
    private(set) var problem: HistoryBackupProblem?
    private(set) var problemScope: ProblemScope?
    private(set) var duePassState: HistoryBackupPassState = .idle
    private(set) var isWordsRevealed = false
    private(set) var didCopyWords = false

    var isBusy: Bool { activeAction != nil }
    var isRestoreRunning: Bool { restore?.isRunning == true }
    var statusProblem: HistoryBackupProblem? { problemScope == .status ? problem : nil }
    var setupProblem: HistoryBackupProblem? { problemScope == .setup ? problem : nil }
    var restoreProblem: HistoryBackupProblem? { problemScope == .restore ? problem : nil }

    @ObservationIgnored let accountRef: String
    @ObservationIgnored private let runtime: (any MarmotRuntime)?
    @ObservationIgnored private let authenticator: any DeviceOwnerAuthenticating
    @ObservationIgnored private let onScheduleNeedsSync: @MainActor () async -> Void
    @ObservationIgnored private let copyToPasteboard: @MainActor (String) -> Int
    @ObservationIgnored private let clearPasteboardIfUnchanged: @MainActor (Int) -> Void
    @ObservationIgnored private let remaskDelay: @MainActor () async -> Void
    @ObservationIgnored private let clipboardClearDelay: @MainActor () async -> Void
    @ObservationIgnored private let watchRetryDelay: @MainActor (Int) async -> Void

    @ObservationIgnored private var isDeactivated = false
    @ObservationIgnored private var watchTask: Task<Void, Never>?
    @ObservationIgnored private var remaskTask: Task<Void, Never>?
    @ObservationIgnored private var copiedChangeCount: Int?
    @ObservationIgnored private var setupAttempt: UUID?
    @ObservationIgnored private var clipboardClearTask: Task<Void, Never>?

    init(
        accountRef: String,
        runtime: (any MarmotRuntime)?,
        authenticator: any DeviceOwnerAuthenticating = LocalAuthenticationDeviceOwnerAuthenticator(),
        onScheduleNeedsSync: @escaping @MainActor () async -> Void = {},
        copyToPasteboard: @escaping @MainActor (String) -> Int = HistoryBackupsViewModel.defaultCopyConcealed,
        clearPasteboardIfUnchanged: @escaping @MainActor (Int) -> Void = HistoryBackupsViewModel.defaultClearPasteboard,
        remaskDelay: @escaping @MainActor () async -> Void = { try? await Task.sleep(for: .seconds(60)) },
        clipboardClearDelay: @escaping @MainActor () async -> Void = { try? await Task.sleep(for: .seconds(60)) },
        watchRetryDelay: @escaping @MainActor (Int) async -> Void = { attempt in
            let seconds = min(30, 1 << min(attempt, 4))
            try? await Task.sleep(for: .seconds(seconds))
        }
    ) {
        self.accountRef = accountRef
        self.runtime = runtime
        self.authenticator = authenticator
        self.onScheduleNeedsSync = onScheduleNeedsSync
        self.copyToPasteboard = copyToPasteboard
        self.clearPasteboardIfUnchanged = clearPasteboardIfUnchanged
        self.remaskDelay = remaskDelay
        self.clipboardClearDelay = clipboardClearDelay
        self.watchRetryDelay = watchRetryDelay
    }

    static func preview(
        status: HistoryBackupStatus = .off,
        setup: RecoveryWordsSetup? = nil,
        restore: HistoryRestoreProgress? = nil,
        problem: HistoryBackupProblem? = nil,
        problemScope: ProblemScope = .status,
        duePassState: HistoryBackupPassState = .idle,
        isWordsRevealed: Bool = false
    ) -> HistoryBackupsViewModel {
        let model = HistoryBackupsViewModel(accountRef: "preview-account", runtime: nil)
        model.status = status
        model.setup = setup
        model.restore = restore
        model.problem = problem
        model.problemScope = problem == nil ? nil : problemScope
        model.duePassState = duePassState
        model.isWordsRevealed = isWordsRevealed
        return model
    }

    // MARK: - Loading & Watching

    /// Reloads confirmed backup settings and aggregate restore progress from MDK.
    func load() async {
        guard !isDeactivated else { return }
        guard activeAction == nil else { return }
        activeAction = .refresh
        clearProblem()
        defer { activeAction = nil }

        await reloadSettings()
        guard !isDeactivated, !Task.isCancelled else { return }
        if status != .unavailable {
            await reloadRestoreStatus()
            startWatchingRestore()
        }
    }

    func startWatchingRestore() {
        guard !isDeactivated, runtime != nil, status != .unavailable else { return }
        guard watchTask == nil else { return }
        watchTask = Task { @MainActor [weak self] in
            await self?.runRestoreWatchLoop()
        }
    }

    /// Stops observing restore updates and masks/clears temporary setup state when leaving the view.
    /// Does not cancel an in-flight restore owned by MDK.
    func screenDidDisappear() {
        setupAttempt = nil
        stopWatchingRestore()
        maskWords()
        if setup != nil {
            let pendingAccountRef = accountRef
            let pendingRuntime = runtime
            setup = nil
            Task {
                try? await pendingRuntime?.cancelRecoveryWords(accountRef: pendingAccountRef)
            }
        }
    }

    /// Tears down all account-scoped work when the owning `AccountScope` deactivates (account switch,
    /// sign-out, removal, or unlink).
    func deactivate() {
        guard !isDeactivated else { return }
        isDeactivated = true
        setupAttempt = nil
        stopWatchingRestore()
        cancelTransientTimers()
        isWordsRevealed = false
        didCopyWords = false
        let hadSetup = setup != nil
        setup = nil
        if hadSetup, let runtime {
            let ref = accountRef
            Task {
                try? await runtime.cancelRecoveryWords(accountRef: ref)
            }
        }
    }

    // MARK: - Recovery-Word Setup & Confirmation

    /// Generates new recovery words in MDK after verifying device-owner authentication.
    @discardableResult
    func beginSetup(isReplacingExisting: Bool = false) async -> Bool {
        guard !isDeactivated, activeAction == nil, let runtime else { return false }
        clearProblem()

        let attempt = UUID()
        setupAttempt = attempt
        activeAction = .beginSetup
        defer {
            if setupAttempt == attempt {
                setupAttempt = nil
            }
            activeAction = nil
        }

        let reason =
            isReplacingExisting
            ? L10n.string("Generate new history backup recovery words")
            : L10n.string("Turn on encrypted history backups")
        guard await authenticateOwner(reason: reason, scope: .status) else { return false }
        guard !isDeactivated, !Task.isCancelled, setupAttempt == attempt else { return false }

        do {
            let generated = try await runtime.beginRecoveryWords(accountRef: accountRef)
            guard !isDeactivated, !Task.isCancelled, setupAttempt == attempt else {
                try? await runtime.cancelRecoveryWords(accountRef: accountRef)
                return false
            }
            isWordsRevealed = false
            didCopyWords = false
            cancelRemaskTimer()
            setup = RecoveryWordsSetup(
                words: generated.words,
                confirmPositions: generated.confirmPositions.map(Int.init)
            )
            return true
        } catch  where !(error is CancellationError) {
            handleError(error, scope: .status)
            return false
        } catch {
            return false
        }
    }

    /// Reveals the generated recovery words after fresh owner authentication, and schedules a 60s
    /// automatic re-mask.
    @discardableResult
    func revealWords() async -> Bool {
        guard !isDeactivated, let setup, !setup.isConfirming, !setup.words.isEmpty else { return false }
        guard !isWordsRevealed else { return true }

        guard await authenticateOwner(reason: L10n.string("Reveal backup recovery words"), scope: .setup) else {
            return false
        }
        guard !isDeactivated, !Task.isCancelled, self.setup == setup else { return false }
        isWordsRevealed = true
        scheduleRemaskTimer()
        return true
    }

    /// Immediately re-masks the recovery words (e.g., on app deactivation or timeout).
    func maskWords() {
        cancelRemaskTimer()
        isWordsRevealed = false
    }

    /// Copies the generated words to the pasteboard with Concealed + Transient markers and schedules
    /// a 60-second automatic clear if the clipboard still holds them.
    ///
    /// Requires the words to be currently revealed after owner authentication so masked words can
    /// never be exported without authenticating again.
    func copyWords() {
        guard !isDeactivated, isWordsRevealed, let setup, !setup.isConfirming, !setup.words.isEmpty else { return }
        let joined = setup.words.joined(separator: " ")
        let changeCount = copyToPasteboard(joined)
        copiedChangeCount = changeCount
        didCopyWords = true
        clipboardClearTask?.cancel()
        clipboardClearTask = Task { @MainActor [weak self, clipboardClearDelay, clearPasteboardIfUnchanged] in
            await clipboardClearDelay()
            guard !Task.isCancelled else { return }
            clearPasteboardIfUnchanged(changeCount)
            if self?.copiedChangeCount == changeCount {
                self?.copiedChangeCount = nil
            }
            self?.didCopyWords = false
        }
    }

    /// Drops the full 24-word list in memory and advances to confirming the two MDK positions.
    func continueToConfirm() {
        guard let setup, !setup.isConfirming else { return }
        maskWords()
        clearProblem()
        self.setup = setup.confirming()
    }

    /// Submits the two typed confirmation words to MDK. On mismatch, keeps confirmation open so the
    /// user can retry; on success, reloads confirmed MDK status and synchronizes background scheduling.
    @discardableResult
    func confirmSetup(answers: [String]) async -> Bool {
        guard !isDeactivated, activeAction == nil, let runtime, setup?.isConfirming == true else { return false }
        activeAction = .confirmSetup
        clearProblem()
        defer { activeAction = nil }

        let trimmed = answers.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
        do {
            try await runtime.confirmRecoveryWords(accountRef: accountRef, answers: trimmed)
            guard !isDeactivated else { return false }
            setup = nil
            duePassState = .idle
            await reloadSettings()
            await onScheduleNeedsSync()
            return true
        } catch  where !(error is CancellationError) {
            let classified = HistoryBackupProblem.classify(error)
            if case .setupExpired = classified {
                setup = nil
                setProblem(classified, scope: .status)
            } else {
                setProblem(classified, scope: .setup)
            }
            return false
        } catch {
            return false
        }
    }

    /// Cancels an in-progress recovery-word setup and tells MDK to forget the unconfirmed words.
    func cancelSetup() async {
        guard !isDeactivated, activeAction == nil, setup != nil else { return }
        activeAction = .cancelSetup
        clearProblem()
        defer { activeAction = nil }

        maskWords()
        setup = nil
        if let runtime {
            try? await runtime.cancelRecoveryWords(accountRef: accountRef)
        }
    }

    // MARK: - Turn Off & Foreground Backup Pass

    /// Disables future backups in MDK after fresh owner authentication, preserving existing archives.
    @discardableResult
    func turnOffBackups() async -> Bool {
        guard !isDeactivated, activeAction == nil, let runtime else { return false }
        activeAction = .turnOff
        clearProblem()
        defer { activeAction = nil }

        guard await authenticateOwner(reason: L10n.string("Turn off encrypted history backups"), scope: .status) else {
            return false
        }
        guard !isDeactivated, !Task.isCancelled else { return false }

        do {
            try await runtime.turnOffBackups(accountRef: accountRef)
            guard !isDeactivated else { return false }
            setup = nil
            duePassState = .idle
            await reloadSettings()
            await onScheduleNeedsSync()
            return true
        } catch  where !(error is CancellationError) {
            handleError(error, scope: .status)
            return false
        } catch {
            return false
        }
    }

    /// Requests MDK to run a due backup pass in the foreground. Reports MDK's exact outcome without
    /// presenting a finished attempt as a publication receipt.
    @discardableResult
    func runDueBackupPass() async -> BackgroundBackupOutcomeFfi? {
        guard !isDeactivated, activeAction == nil, let runtime else { return nil }
        activeAction = .runDuePass
        duePassState = .running
        clearProblem()
        defer { activeAction = nil }

        do {
            let outcome = try await runtime.runDueBackupPass(accountRef: accountRef)
            guard !isDeactivated else { return nil }
            switch outcome {
            case .finishedAttempt:
                duePassState = .finishedAttempt
            case .notStarted:
                duePassState = .notDue
            }
            await reloadSettings()
            return outcome
        } catch  where !(error is CancellationError) {
            duePassState = .idle
            handleError(error, scope: .status)
            return nil
        } catch {
            duePassState = .idle
            return nil
        }
    }

    // MARK: - History-Only Restore

    /// Starts a manual history-only restore with a 12- or 24-word recovery phrase.
    /// Does not modify account keys, enable backups, or rejoin chats.
    @discardableResult
    func beginRestore(phrase: String) async -> Bool {
        guard !isDeactivated, activeAction == nil, let runtime else { return false }
        guard !isRestoreRunning else {
            setProblem(.restoreBusy, scope: .restore)
            return false
        }
        guard RecoveryPhraseInput.hasSupportedWordCount(phrase) else {
            setProblem(.invalidRestoreWords, scope: .restore)
            return false
        }

        activeAction = .beginRestore
        clearProblem()
        defer { activeAction = nil }

        let normalized = RecoveryPhraseInput.normalizedPhrase(from: phrase)
        do {
            let status = try await runtime.beginBackupRestore(accountRef: accountRef, words: normalized)
            guard !isDeactivated else { return false }
            applyRestoreStatus(status, allowLowerRevision: true)
            startWatchingRestore()
            return true
        } catch  where !(error is CancellationError) {
            handleError(error, scope: .restore)
            return false
        } catch {
            return false
        }
    }

    /// Cancels the currently running restore operation in MDK. Already-imported history remains.
    @discardableResult
    func cancelRestore() async -> Bool {
        guard !isDeactivated, activeAction == nil, let runtime, let operation = restore?.operation else {
            return false
        }
        activeAction = .cancelRestore
        clearProblem()
        defer { activeAction = nil }

        do {
            let cancelled = try await runtime.cancelBackupRestore(accountRef: accountRef, operation: operation)
            guard !isDeactivated else { return false }
            await reloadRestoreStatus()
            return cancelled
        } catch  where !(error is CancellationError) {
            handleError(error, scope: .restore)
            return false
        } catch {
            return false
        }
    }

    // MARK: - Private Helpers

    private func setProblem(_ problem: HistoryBackupProblem, scope: ProblemScope) {
        self.problem = problem
        self.problemScope = scope
    }

    private func clearProblem() {
        problem = nil
        problemScope = nil
    }

    private func authenticateOwner(reason: String, scope: ProblemScope) async -> Bool {
        let result = await authenticator.authenticate(localizedReason: reason)
        switch result {
        case .authenticated:
            return true
        case .cancelled:
            return false
        case .failed(let message):
            setProblem(.failed(message), scope: scope)
            return false
        }
    }

    private func reloadSettings() async {
        guard let runtime else {
            status = .unavailable
            return
        }
        do {
            let settings = try await runtime.backupSettings(accountRef: accountRef)
            guard !isDeactivated else { return }
            status = settings.enabled ? .on(thisDeviceWrites: settings.thisDeviceWrites) : .off
        } catch  where !(error is CancellationError) {
            guard !isDeactivated else { return }
            let classified = HistoryBackupProblem.classify(error)
            if case .unavailable = classified {
                status = .unavailable
                clearProblem()
            } else {
                status = .loadFailed
                setProblem(classified, scope: .status)
            }
        } catch {}
    }

    private func reloadRestoreStatus() async {
        guard let runtime else { return }
        do {
            let latest = try await runtime.backupRestoreStatus(accountRef: accountRef)
            guard !isDeactivated else { return }
            // A point-in-time read reconciles back to idle if the worker restarted and reset state.
            applyRestoreStatus(latest, allowLowerRevision: latest.phase == .idle)
        } catch  where !(error is CancellationError) {
            guard !isDeactivated else { return }
            let classified = HistoryBackupProblem.classify(error)
            if case .unavailable = classified {
                status = .unavailable
            }
        } catch {}
    }

    private func applyRestoreStatus(_ status: BackupRestoreStatusFfi, allowLowerRevision: Bool) {
        let next = HistoryRestoreProgress(from: status)
        if !allowLowerRevision, let current = restore, next.revision < current.revision {
            return
        }
        restore = next
    }

    private func stopWatchingRestore() {
        watchTask?.cancel()
        watchTask = nil
    }

    private func runRestoreWatchLoop() async {
        defer { watchTask = nil }
        guard let runtime else { return }

        var consecutiveFailures = 0
        while !Task.isCancelled, !isDeactivated, status != .unavailable {
            do {
                let subscription = try await runtime.watchBackupRestore(accountRef: accountRef)
                guard !Task.isCancelled, !isDeactivated else { return }
                consecutiveFailures = 0

                if let initial = runtime.backupRestoreSubscriptionSnapshot(subscription: subscription) {
                    applyRestoreStatus(initial, allowLowerRevision: initial.phase == .idle)
                }

                while !Task.isCancelled, !isDeactivated {
                    guard let update = try await runtime.nextBackupRestoreStatus(subscription: subscription) else {
                        break
                    }
                    guard !Task.isCancelled, !isDeactivated else { return }
                    applyRestoreStatus(update, allowLowerRevision: update.phase == .idle)
                }

                // Stream closed cleanly: refresh point-in-time state (handles worker reset to idle).
                if !Task.isCancelled, !isDeactivated {
                    await reloadRestoreStatus()
                }
            } catch is CancellationError {
                return
            } catch {
                if case .unavailable = HistoryBackupProblem.classify(error) {
                    status = .unavailable
                    return
                }
            }

            guard !Task.isCancelled, !isDeactivated else { return }
            consecutiveFailures += 1
            if !isRestoreRunning && consecutiveFailures >= Self.maxWatchRetries {
                return
            }
            await watchRetryDelay(consecutiveFailures)
        }
    }

    private func handleError(_ error: Error, scope: ProblemScope) {
        let classified = HistoryBackupProblem.classify(error)
        if case .unavailable = classified {
            status = .unavailable
        }
        setProblem(classified, scope: scope)
    }

    private func scheduleRemaskTimer() {
        cancelRemaskTimer()
        remaskTask = Task { @MainActor [weak self] in
            guard let self else { return }
            await self.remaskDelay()
            guard !Task.isCancelled else { return }
            self.isWordsRevealed = false
        }
    }

    private func cancelRemaskTimer() {
        remaskTask?.cancel()
        remaskTask = nil
    }

    private func cancelTransientTimers() {
        cancelRemaskTimer()
        clipboardClearTask?.cancel()
        clipboardClearTask = nil
        if let copiedChangeCount {
            clearPasteboardIfUnchanged(copiedChangeCount)
            self.copiedChangeCount = nil
        }
    }

    private static func defaultCopyConcealed(_ value: String) -> Int {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        let item = NSPasteboardItem()
        item.setString(value, forType: .string)
        item.setData(Data(), forType: concealedPasteboardType)
        item.setData(Data(), forType: transientPasteboardType)
        pasteboard.writeObjects([item])
        return pasteboard.changeCount
    }

    private static func defaultClearPasteboard(_ expectedChangeCount: Int) {
        let pasteboard = NSPasteboard.general
        guard pasteboard.changeCount == expectedChangeCount else { return }
        pasteboard.clearContents()
    }
}
