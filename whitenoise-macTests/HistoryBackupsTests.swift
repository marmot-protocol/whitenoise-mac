//
//  HistoryBackupsTests.swift
//  whitenoise-macTests
//
//  Deterministic unit, lifecycle, scheduler, and view coverage for encrypted chat-history backups
//  and history-only restoration (#1339).
//

import Foundation
import MarmotKit
import SwiftUI
import Testing
import os

@testable import whitenoise_mac

private nonisolated final class BackupScriptedAuthenticator: DeviceOwnerAuthenticating, @unchecked Sendable {
    private let state:
        OSAllocatedUnfairLock<
            (
                results: [DeviceOwnerAuthenticationResult],
                fallback: DeviceOwnerAuthenticationResult,
                reasons: [String]
            )
        >

    init(
        results: [DeviceOwnerAuthenticationResult] = [],
        fallback: DeviceOwnerAuthenticationResult = .authenticated
    ) {
        self.state = OSAllocatedUnfairLock(initialState: (results, fallback, []))
    }

    var reasons: [String] { state.withLock { $0.reasons } }

    func authenticate(localizedReason: String) async -> DeviceOwnerAuthenticationResult {
        state.withLock { s in
            s.reasons.append(localizedReason)
            if !s.results.isEmpty {
                return s.results.removeFirst()
            }
            return s.fallback
        }
    }
}

@MainActor
private final class FakeBackgroundBackupActivityDriver: BackgroundBackupActivityDriving {
    private(set) var isScheduled = false
    private(set) var scheduleCallCount = 0
    private(set) var invalidateCallCount = 0
    private(set) var lastInterval: TimeInterval?
    private(set) var lastTolerance: TimeInterval?
    private var handler: (@MainActor () async -> Void)?

    func schedule(interval: TimeInterval, tolerance: TimeInterval, handler: @escaping @MainActor () async -> Void) {
        scheduleCallCount += 1
        lastInterval = interval
        lastTolerance = tolerance
        self.handler = handler
        isScheduled = true
    }

    func invalidate() {
        invalidateCallCount += 1
        isScheduled = false
        handler = nil
    }

    func trigger() async {
        await handler?()
    }
}

@MainActor
struct HistoryBackupsTests: WorkspaceTestSupport {
    private static func makeAccount(
        label: String = "Desktop",
        hexChar: Character = "a",
        signedOut: Bool = false,
        unlinked: Bool = false
    ) -> AccountSummaryFfi {
        AccountSummaryFfi(
            label: label,
            accountIdHex: String(repeating: String(hexChar), count: 64),
            localSigning: true,
            externalSigning: false,
            signedOut: signedOut,
            running: !signedOut,
            unlinked: unlinked
        )
    }

    // MARK: - Recovery-Word Privacy, Setup, Confirmation & Turn Off

    @Test func recoveryWordsSetupRedactsLogsAndDropsWordsBeforeConfirmation() {
        let words = [
            "abandon", "ability", "cactus", "debate", "eager", "fabric",
            "gadget", "harbor", "icicle", "jacket", "kernel", "ladder",
            "magnet", "napkin", "object", "paddle", "quartz", "rabbit",
            "saddle", "tablet", "umpire", "velvet", "wallet", "yellow",
        ]
        let setup = RecoveryWordsSetup(words: words, confirmPositions: [3, 17])

        #expect(!setup.description.contains("abandon"))
        #expect(!setup.debugDescription.contains("quartz"))
        #expect(setup.description.contains("redacted"))

        let confirming = setup.confirming()
        #expect(confirming.isConfirming)
        #expect(confirming.words.isEmpty)
        #expect(!confirming.description.contains("cactus"))
        #expect(!confirming.description.contains("quartz"))

        // Prefix is neutral, exact match is true, mismatch or non-alpha is false.
        #expect(confirming.matchesAnswer(at: 0, typed: "") == nil)
        #expect(confirming.matchesAnswer(at: 0, typed: "cac") == nil)
        #expect(confirming.matchesAnswer(at: 0, typed: "CACTUS") == true)
        #expect(confirming.matchesAnswer(at: 0, typed: "wrong") == false)
        #expect(confirming.matchesAnswer(at: 0, typed: "cactus3") == false)
        #expect(confirming.matchesAnswer(at: 0, typed: "word!") == false)
        #expect(confirming.matchesAnswer(at: 1, typed: "quartz") == true)
    }

    @Test func setupFlowRequiresOwnerAuthHandlesWrongWordsAndEnablesBackups() async {
        let account = Self.makeAccount(label: "Alice", hexChar: "a")
        let runtime = FakeMarmotRuntime(accounts: [account])
        runtime.historyBackups.withState { state in
            state.nextGeneratedWords = RecoveryWordsFfi(
                words: (1...24).map { "alpha\($0)" },
                confirmPositions: [3, 17]
            )
        }
        let auth = BackupScriptedAuthenticator(
            results: [.cancelled, .authenticated, .authenticated]
        )
        var scheduleSyncCount = 0
        let model = HistoryBackupsViewModel(
            accountRef: account.label,
            runtime: runtime,
            authenticator: auth,
            onScheduleNeedsSync: { scheduleSyncCount += 1 },
            remaskDelay: {},
            clipboardClearDelay: {}
        )

        await model.load()
        #expect(model.status == .off)

        // Cancelled owner authentication prevents starting setup.
        #expect(await model.beginSetup() == false)
        #expect(model.setup == nil)

        // Authenticated setup generates masked words.
        #expect(await model.beginSetup() == true)
        #expect(model.setup?.words.count == 24)
        #expect(!model.isWordsRevealed)

        // Revealing words requires authentication too.
        #expect(await model.revealWords() == true)
        #expect(model.isWordsRevealed)
        model.maskWords()
        #expect(!model.isWordsRevealed)

        // Advancing to confirmation drops the 24-word list in memory.
        model.continueToConfirm()
        #expect(model.setup?.isConfirming == true)
        #expect(model.setup?.words.isEmpty == true)

        // Wrong confirmation words keep setup open with typed mismatch error.
        #expect(await model.confirmSetup(answers: ["wrong", "alpha17"]) == false)
        #expect(model.problem == .wrongWords)
        #expect(model.setup?.isConfirming == true)
        #expect(model.status == .off)

        // Correct words confirm in MDK, clear setup state, reload confirmed status, and sync schedule.
        #expect(await model.confirmSetup(answers: ["alpha3", "alpha17"]) == true)
        #expect(model.setup == nil)
        #expect(model.problem == nil)
        #expect(model.status == .on(thisDeviceWrites: true))
        #expect(scheduleSyncCount == 1)
    }

    @Test func copyWordsClearsClipboardAfterDelayAndCancelForgetsInMDK() async {
        let account = Self.makeAccount(label: "Alice", hexChar: "a")
        let runtime = FakeMarmotRuntime(accounts: [account])
        let clearGate = AsyncFfiGate()
        clearGate.isEnabled = true
        defer { clearGate.release() }

        var copiedValues: [String] = []
        var clearedChangeCounts: [Int] = []
        let model = HistoryBackupsViewModel(
            accountRef: account.label,
            runtime: runtime,
            authenticator: BackupScriptedAuthenticator(fallback: .authenticated),
            copyToPasteboard: { value in
                copiedValues.append(value)
                return 42
            },
            clearPasteboardIfUnchanged: { count in
                clearedChangeCounts.append(count)
            },
            clipboardClearDelay: { await clearGate.passIfArmed() }
        )

        #expect(await model.beginSetup() == true)
        // Masked words cannot be copied until authenticated reveal succeeds.
        model.copyWords()
        #expect(copiedValues.isEmpty)
        #expect(!model.didCopyWords)

        #expect(await model.revealWords() == true)
        model.copyWords()
        #expect(copiedValues.count == 1)
        #expect(copiedValues[0].split(separator: " ").count == 24)
        #expect(model.didCopyWords)

        // After re-masking, copying is refused again until re-authenticated.
        model.maskWords()
        model.copyWords()
        #expect(copiedValues.count == 1)

        await clearGate.waitUntilReached()
        clearGate.release()
        let cleared = await Self.waitForCondition { clearedChangeCounts == [42] }
        #expect(cleared)
        #expect(!model.didCopyWords)

        await model.cancelSetup()
        #expect(model.setup == nil)
        let cancelledRefs = runtime.historyBackups.withState { $0.cancelRecoveryWordsAccountRefs }
        #expect(cancelledRefs == [account.label])
    }

    @Test func turnOffRequiresAuthAndForegroundDuePassReportsTruthfulMDKOutcome() async {
        let account = Self.makeAccount(label: "Alice", hexChar: "a")
        let runtime = FakeMarmotRuntime(accounts: [account])
        runtime.historyBackups.withState { state in
            state.settingsByAccountRef[account.label] = BackupSettingsFfi(enabled: true, thisDeviceWrites: true)
            state.runDuePassOutcomeByAccountRef[account.label] = .notStarted
        }
        let auth = BackupScriptedAuthenticator(results: [.cancelled, .authenticated])
        var scheduleSyncCount = 0
        let model = HistoryBackupsViewModel(
            accountRef: account.label,
            runtime: runtime,
            authenticator: auth,
            onScheduleNeedsSync: { scheduleSyncCount += 1 }
        )

        await model.load()
        #expect(model.status == .on(thisDeviceWrites: true))

        // Foreground due pass reflects MDK's exact outcome (notStarted vs finishedAttempt).
        #expect(await model.runDueBackupPass() == .notStarted)
        #expect(model.duePassState == .notDue)

        runtime.historyBackups.withState { state in
            state.runDuePassOutcomeByAccountRef[account.label] = .finishedAttempt
        }
        #expect(await model.runDueBackupPass() == .finishedAttempt)
        #expect(model.duePassState == .finishedAttempt)

        // Cancelled auth leaves backups enabled.
        #expect(await model.turnOffBackups() == false)
        #expect(model.status == .on(thisDeviceWrites: true))

        // Authenticated turn-off disables backups and resynchronizes schedule.
        #expect(await model.turnOffBackups() == true)
        #expect(model.status == .off)
        #expect(scheduleSyncCount == 1)
    }

    // MARK: - History-Only Restore, Cancellation, Offline Errors & Account Isolation

    @Test func restoreSupports12And24WordsStreamsProgressCancelsAndHandlesOfflineErrors() async {
        let account = Self.makeAccount(label: "Alice", hexChar: "a")
        let runtime = FakeMarmotRuntime(accounts: [account])
        let model = HistoryBackupsViewModel(
            accountRef: account.label,
            runtime: runtime,
            watchRetryDelay: { _ in }
        )

        await model.load()
        defer { model.deactivate() }

        // Rejects incomplete word counts without calling MDK.
        let phrase23 = (1...23).map { "word\($0)" }.joined(separator: " ")
        #expect(await model.beginRestore(phrase: phrase23) == false)
        #expect(model.problem == .invalidRestoreWords)
        #expect(runtime.historyBackups.withState { $0.beginRestoreCallCountByAccountRef[account.label] ?? 0 } == 0)

        // Offline error is classified cleanly.
        runtime.historyBackups.withState { $0.beginRestoreError = MarmotKitError.NoUsableRelay }
        let phrase24 = (1...24).map { "word\($0)" }.joined(separator: " ")
        #expect(await model.beginRestore(phrase: phrase24) == false)
        #expect(model.problem == .offline)
        runtime.historyBackups.withState { $0.beginRestoreError = nil }

        // Starts restore with 24 words, streams live updates, blocks concurrent restore, and cancels cleanly.
        #expect(await model.beginRestore(phrase: phrase24) == true)
        #expect(model.restore?.phase == .discovering)
        #expect(model.isRestoreRunning)

        // Concurrent restore attempt is refused while running.
        #expect(await model.beginRestore(phrase: phrase24) == false)
        #expect(model.problem == .restoreBusy)

        // Deliver restoring progress from the watch subscription.
        let activeOperation = model.restore?.operation
        runtime.historyBackups.withState { state in
            let progress = BackupRestoreStatusFfi(
                operation: activeOperation,
                phase: .restoring,
                importedBundles: 1,
                importedEvents: 14,
                failedArchives: 0,
                failedBundles: 0,
                skippedBundles: 0,
                revision: 2
            )
            state.restoreStatusByAccountRef[account.label] = progress
            for sub in state.restoreSubscriptionsByAccountRef[account.label] ?? [] {
                sub.deliver(progress)
            }
        }
        let sawProgress = await Self.waitForCondition {
            model.restore?.phase == .restoring && model.restore?.importedMessages == 14
        }
        #expect(sawProgress)

        // Cancel stops the restore and preserves already-imported count.
        #expect(await model.cancelRestore() == true)
        #expect(model.restore?.phase == .cancelled)
        #expect(model.restore?.importedMessages == 14)

        // Legacy 12-word phrase with extra whitespace is also accepted.
        let legacy12 = "  " + (1...12).map { "Legacy\($0)" }.joined(separator: "   ") + "  "
        #expect(await model.beginRestore(phrase: legacy12) == true)
        #expect(model.restore?.phase == .discovering)
    }

    @Test func deactivateForgetsUnconfirmedWordsAndDropsLateSetupResponses() async {
        let account = Self.makeAccount(label: "Alice", hexChar: "a")
        let runtime = FakeMarmotRuntime(accounts: [account])
        runtime.historyBackups.beginWordsGate.isEnabled = true
        defer { runtime.historyBackups.beginWordsGate.release() }

        let model = HistoryBackupsViewModel(
            accountRef: account.label,
            runtime: runtime,
            authenticator: BackupScriptedAuthenticator(fallback: .authenticated)
        )

        let setupTask = Task { await model.beginSetup() }
        await runtime.historyBackups.beginWordsGate.waitUntilReached()

        // Account signs out / switches while `beginRecoveryWords` is suspended in MDK.
        model.deactivate()
        runtime.historyBackups.beginWordsGate.release()

        #expect(await setupTask.value == false)
        #expect(model.setup == nil)
        let forgotten = await Self.waitForCondition {
            runtime.historyBackups.withState { $0.cancelRecoveryWordsAccountRefs.contains(account.label) }
        }
        #expect(forgotten)
    }

    @Test func unavailableBuildMarksStatusUnavailableAndHidesRestore() async {
        let account = Self.makeAccount(label: "Alice", hexChar: "a")
        let runtime = FakeMarmotRuntime(accounts: [account])
        runtime.historyBackups.withState { state in
            state.settingsErrorByAccountRef[account.label] = MarmotKitError.Runtime(
                details: "device group refused: roster_unsupported"
            )
        }
        let model = HistoryBackupsViewModel(accountRef: account.label, runtime: runtime)
        await model.load()
        #expect(model.status == .unavailable)
        #expect(model.problem == nil)
    }

    @Test func deactivationClearsUnchangedClipboardAndRespectsReplacement() async {
        let account = Self.makeAccount(label: "Alice", hexChar: "a")
        let runtime = FakeMarmotRuntime(accounts: [account])
        var pasteboardChangeCount = 78
        var pasteboardContents: String?
        let model = HistoryBackupsViewModel(
            accountRef: account.label,
            runtime: runtime,
            authenticator: BackupScriptedAuthenticator(fallback: .authenticated),
            copyToPasteboard: { value in
                pasteboardContents = value
                pasteboardChangeCount += 1
                return pasteboardChangeCount
            },
            clearPasteboardIfUnchanged: { expected in
                if pasteboardChangeCount == expected {
                    pasteboardContents = nil
                }
            }
        )
        #expect(await model.beginSetup())
        #expect(await model.revealWords())
        model.copyWords()
        #expect(pasteboardContents != nil)
        model.deactivate()
        #expect(pasteboardContents == nil)
        #expect(!model.didCopyWords)

        // If another app replaces the clipboard before teardown, deactivation must leave it alone.
        let second = HistoryBackupsViewModel(
            accountRef: account.label,
            runtime: runtime,
            authenticator: BackupScriptedAuthenticator(fallback: .authenticated),
            copyToPasteboard: { value in
                pasteboardContents = value
                pasteboardChangeCount += 1
                return pasteboardChangeCount
            },
            clearPasteboardIfUnchanged: { expected in
                if pasteboardChangeCount == expected {
                    pasteboardContents = nil
                }
            }
        )
        #expect(await second.beginSetup())
        #expect(await second.revealWords())
        second.copyWords()
        pasteboardContents = "unrelated user copy"
        pasteboardChangeCount += 1
        second.deactivate()
        #expect(pasteboardContents == "unrelated user copy")
    }

    @Test func lateBeginSetupCompletionAfterScreenDisappearsCancelsInMDK() async {
        let account = Self.makeAccount(label: "Alice", hexChar: "a")
        let runtime = FakeMarmotRuntime(accounts: [account])
        runtime.historyBackups.beginWordsGate.isEnabled = true
        defer { runtime.historyBackups.beginWordsGate.release() }

        let model = HistoryBackupsViewModel(
            accountRef: account.label,
            runtime: runtime,
            authenticator: BackupScriptedAuthenticator(fallback: .authenticated)
        )
        let setupTask = Task { await model.beginSetup() }
        await runtime.historyBackups.beginWordsGate.waitUntilReached()

        // User navigates away while beginRecoveryWords is still in flight.
        model.screenDidDisappear()
        runtime.historyBackups.beginWordsGate.release()

        #expect(await setupTask.value == false)
        #expect(model.setup == nil)
        #expect(runtime.historyBackups.withState { $0.cancelRecoveryWordsAccountRefs } == [account.label])
    }

    @Test func recreatedRuntimeReceivesConditionsAndPowerChangeReportsIndependently() async {
        let alice = Self.makeAccount(label: "Alice", hexChar: "a")
        let firstRuntime = FakeMarmotRuntime(accounts: [alice])
        let secondRuntime = FakeMarmotRuntime(accounts: [alice])
        let workspace = WorkspaceState(clientFactory: { firstRuntime })
        await workspace.bootstrap()
        let accounts = workspace.signedInAccounts
        var conditions = HistoryBackupPlatformConditions(unmeteredNetwork: true, charging: false)

        let scheduler = HistoryBackupScheduler(
            driver: FakeBackgroundBackupActivityDriver(),
            readConditions: { conditions }
        )

        // First runtime receives initial conditions (unmetered Wi-Fi, on battery).
        await scheduler.synchronizeSchedule(accounts: accounts, runtime: firstRuntime)
        #expect(
            firstRuntime.historyBackups.withState { $0.recordedBackgroundConditions }
                == [FakeHistoryBackupState.BackgroundConditions(wifi: true, charging: false)]
        )

        // Plugging in AC power without changing network reports updated charging state.
        conditions = HistoryBackupPlatformConditions(unmeteredNetwork: true, charging: true)
        await scheduler.handlePowerSourceChange()
        #expect(
            firstRuntime.historyBackups.withState { $0.recordedBackgroundConditions }
                == [
                    FakeHistoryBackupState.BackgroundConditions(wifi: true, charging: false),
                    FakeHistoryBackupState.BackgroundConditions(wifi: true, charging: true),
                ]
        )

        // Replacing the runtime (e.g. after Erase App Data) reports unchanged conditions to the new runtime.
        scheduler.startConditionMonitoring(runtime: secondRuntime, signedInAccounts: { accounts })
        await scheduler.synchronizeSchedule(accounts: accounts, runtime: secondRuntime)
        scheduler.stop()
        #expect(
            secondRuntime.historyBackups.withState { $0.recordedBackgroundConditions }
                == [FakeHistoryBackupState.BackgroundConditions(wifi: true, charging: true)]
        )
    }

    // MARK: - Background Conditions & Scheduling

    @Test func schedulerArmsOnlyWhenEnabledCancelsWhenDisabledAndReportsPlatformConditions() async {
        let alice = Self.makeAccount(label: "Alice", hexChar: "a")
        let bob = Self.makeAccount(label: "Bob", hexChar: "b")
        let runtime = FakeMarmotRuntime(accounts: [alice, bob])
        let workspace = WorkspaceState(clientFactory: { runtime })
        await workspace.bootstrap()

        let driver = FakeBackgroundBackupActivityDriver()
        var conditions = HistoryBackupPlatformConditions(unmeteredNetwork: true, charging: true)
        let scheduler = HistoryBackupScheduler(
            driver: driver,
            readConditions: { conditions }
        )

        // All accounts off: never arms periodic wakeup, still reports platform conditions.
        let offDecision = await scheduler.synchronizeSchedule(
            accounts: workspace.signedInAccounts,
            runtime: runtime
        )
        #expect(offDecision == .cancel)
        #expect(!scheduler.isScheduled)
        let reported = runtime.historyBackups.withState { $0.recordedBackgroundConditions }
        #expect(reported == [FakeHistoryBackupState.BackgroundConditions(wifi: true, charging: true)])

        // Enable Alice: arms daily scheduler.
        runtime.historyBackups.withState { state in
            state.settingsByAccountRef[alice.label] = BackupSettingsFfi(enabled: true, thisDeviceWrites: true)
            state.runDuePassOutcomeByAccountRef[alice.label] = .finishedAttempt
        }
        let onDecision = await scheduler.synchronizeSchedule(
            accounts: workspace.signedInAccounts,
            runtime: runtime
        )
        #expect(onDecision == .schedule)
        #expect(scheduler.isScheduled)
        #expect(driver.lastInterval == HistoryBackupScheduler.dailyInterval)

        // Scheduled wakeup runs due pass only for enabled account (Alice, not Bob).
        conditions = HistoryBackupPlatformConditions(unmeteredNetwork: true, charging: false)
        let outcomes = await scheduler.runScheduledDuePasses(
            accounts: workspace.signedInAccounts,
            runtime: runtime
        )
        #expect(outcomes == [alice.label: .finishedAttempt])
        #expect(runtime.historyBackups.withState { $0.runDuePassAccountRefs } == [alice.label])

        // Disabling Alice invalidates the scheduler so future wakes stop.
        runtime.historyBackups.withState { state in
            state.settingsByAccountRef[alice.label] = BackupSettingsFfi(enabled: false, thisDeviceWrites: false)
        }
        let disabledDecision = await scheduler.synchronizeSchedule(
            accounts: workspace.signedInAccounts,
            runtime: runtime
        )
        #expect(disabledDecision == .cancel)
        #expect(!scheduler.isScheduled)
    }

    @Test func turnOffBackupsSetsBusyStateBeforeAuthenticationAndBlocksReentrancy() async {
        let account = Self.makeAccount(label: "Alice", hexChar: "a")
        let runtime = FakeMarmotRuntime(accounts: [account])
        runtime.historyBackups.withState { state in
            state.settingsByAccountRef[account.label] = BackupSettingsFfi(enabled: true, thisDeviceWrites: true)
        }
        let authGate = AsyncFfiGate()
        authGate.isEnabled = true
        defer { authGate.release() }

        final class GatedAuthenticator: DeviceOwnerAuthenticating, @unchecked Sendable {
            let gate: AsyncFfiGate
            let callCount = OSAllocatedUnfairLock(initialState: 0)
            init(gate: AsyncFfiGate) { self.gate = gate }
            func authenticate(localizedReason: String) async -> DeviceOwnerAuthenticationResult {
                callCount.withLock { $0 += 1 }
                await gate.passIfArmed()
                return .authenticated
            }
        }
        let auth = GatedAuthenticator(gate: authGate)
        let model = HistoryBackupsViewModel(
            accountRef: account.label,
            runtime: runtime,
            authenticator: auth
        )
        await model.load()
        #expect(model.status == .on(thisDeviceWrites: true))

        let firstTurnOff = Task { await model.turnOffBackups() }
        await authGate.waitUntilReached()

        // Busy state must already be active while suspended on owner authentication.
        #expect(model.isBusy)
        #expect(model.activeAction == .turnOff)

        // Concurrent turn-off and due-pass attempts must be rejected without re-prompting auth.
        #expect(await model.turnOffBackups() == false)
        #expect(await model.runDueBackupPass() == nil)
        #expect(auth.callCount.withLock { $0 } == 1)

        authGate.release()
        #expect(await firstTurnOff.value == true)
        #expect(!model.isBusy)
        #expect(model.status == .off)
        #expect(runtime.historyBackups.withState { $0.turnedOffAccountRefs } == [account.label])
    }

    @Test func problemsAreScopedToOwningSectionWithoutDuplicatingBanners() async {
        let account = Self.makeAccount(label: "Alice", hexChar: "a")
        let runtime = FakeMarmotRuntime(accounts: [account])
        runtime.historyBackups.withState { state in
            state.settingsByAccountRef[account.label] = BackupSettingsFfi(enabled: true, thisDeviceWrites: true)
            state.runDuePassError = MarmotKitError.NoUsableRelay
            state.beginRestoreError = MarmotKitError.Runtime(details: "device group refused: backup_recovery_words")
        }
        let model = HistoryBackupsViewModel(
            accountRef: account.label,
            runtime: runtime,
            authenticator: BackupScriptedAuthenticator(fallback: .authenticated)
        )
        await model.load()

        // Backup due-pass failure appears only in the status section, not in the restore section.
        #expect(await model.runDueBackupPass() == nil)
        #expect(model.statusProblem == .offline)
        #expect(model.restoreProblem == nil)
        #expect(model.setupProblem == nil)

        // Restore failure appears only in the restore section, not in the status section.
        let phrase24 = (1...24).map { "word\($0)" }.joined(separator: " ")
        #expect(await model.beginRestore(phrase: phrase24) == false)
        #expect(model.restoreProblem == .invalidRestoreWords)
        #expect(model.statusProblem == nil)
        #expect(model.setupProblem == nil)

        // Setup confirmation failure appears only in the setup section.
        #expect(await model.beginSetup(isReplacingExisting: true) == true)
        model.continueToConfirm()
        #expect(await model.confirmSetup(answers: ["wrong", "wrong"]) == false)
        #expect(model.setupProblem == .wrongWords)
        #expect(model.statusProblem == nil)
        #expect(model.restoreProblem == nil)
    }

    @Test func partialRestoreDetailShowsBothImportedMessagesAndFailedPartsWithPluralization() {
        let locale = Locale(identifier: "en")
        func progress(
            phase: BackupRestorePhaseFfi,
            importedEvents: UInt64,
            failedArchives: UInt64 = 0,
            failedBundles: UInt64 = 0
        ) -> HistoryRestoreProgress {
            HistoryRestoreProgress(
                from: BackupRestoreStatusFfi(
                    operation: "op-1",
                    phase: phase,
                    importedBundles: importedEvents > 0 ? 1 : 0,
                    importedEvents: importedEvents,
                    failedArchives: failedArchives,
                    failedBundles: failedBundles,
                    skippedBundles: 0,
                    revision: 1
                )
            )
        }

        #expect(
            HistoryBackupsSettingsView.restorePhaseDetail(progress(phase: .complete, importedEvents: 0), locale: locale)
                == nil
        )
        #expect(
            HistoryBackupsSettingsView.restorePhaseDetail(progress(phase: .complete, importedEvents: 1), locale: locale)
                == "Restored 1 message."
        )
        #expect(
            HistoryBackupsSettingsView.restorePhaseDetail(progress(phase: .complete, importedEvents: 5), locale: locale)
                == "Restored 5 messages."
        )
        #expect(
            HistoryBackupsSettingsView.restorePhaseDetail(
                progress(phase: .partial, importedEvents: 0, failedArchives: 1),
                locale: locale
            ) == "1 backup part could not be read."
        )
        #expect(
            HistoryBackupsSettingsView.restorePhaseDetail(
                progress(phase: .partial, importedEvents: 1, failedArchives: 1),
                locale: locale
            ) == "Restored 1 message. 1 backup part could not be read."
        )
        #expect(
            HistoryBackupsSettingsView.restorePhaseDetail(
                progress(phase: .partial, importedEvents: 14, failedArchives: 1, failedBundles: 2),
                locale: locale
            ) == "Restored 14 messages. 3 backup parts could not be read."
        )
    }

    @Test func currentChargingStateReadsPowerSourceSafelyAcrossRepeatedCalls() {
        for _ in 0..<25 {
            _ = HistoryBackupPlatformConditions.currentChargingState()
        }
    }

    @Test func settingsSearchFindsHistoryBackupsUnderDataUsage() {
        let context = SettingsSearchContext(
            devicesAvailable: true,
            developerModeEnabled: false,
            localSigning: true,
            dictationSupported: true
        )
        let matches = SettingsSearchIndex.results(
            for: "recovery words",
            context: context,
            locale: Locale(identifier: "en")
        )
        #expect(matches.contains { $0.entry.target == .historyBackups && $0.entry.page == .storage })
    }

    private static func waitForCondition(
        timeout: Duration = .seconds(5),
        condition: @escaping @MainActor () -> Bool
    ) async -> Bool {
        let deadline = ContinuousClock.now + timeout
        while ContinuousClock.now < deadline {
            if condition() { return true }
            try? await Task.sleep(for: .milliseconds(10))
        }
        return condition()
    }
}
