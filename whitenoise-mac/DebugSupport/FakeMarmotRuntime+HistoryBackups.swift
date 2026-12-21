// coverage:ignore-file
//
//  FakeMarmotRuntime+HistoryBackups.swift
//
//  Controllable encrypted history-backup state and FFI implementation for `FakeMarmotRuntime`.
//

#if DEBUG
    import Foundation
    import MarmotKit
    import os

    nonisolated final class FakeHistoryBackupState: @unchecked Sendable {
        nonisolated struct BackgroundConditions: Equatable, Sendable {
            let wifi: Bool
            let charging: Bool
        }

        nonisolated struct RecordedState {
            var settingsByAccountRef: [String: BackupSettingsFfi] = [:]
            var settingsErrorByAccountRef: [String: Error] = [:]
            var pendingWordsByAccountRef: [String: RecoveryWordsFfi] = [:]
            var nextGeneratedWords: RecoveryWordsFfi = RecoveryWordsFfi(
                words: (1...24).map { "word\($0)" },
                confirmPositions: [3, 17]
            )
            var beginWordsError: Error?
            var confirmWordsError: Error?
            var turnOffError: Error?
            var runDuePassOutcomeByAccountRef: [String: BackgroundBackupOutcomeFfi] = [:]
            var runDuePassError: Error?
            var runDuePassAccountRefs: [String] = []
            var cancelRecoveryWordsAccountRefs: [String] = []
            var confirmedAnswersByAccountRef: [String: [[String]]] = [:]
            var turnedOffAccountRefs: [String] = []
            var recordedBackgroundConditions: [BackgroundConditions] = []
            var restoreStatusByAccountRef: [String: BackupRestoreStatusFfi] = [:]
            var beginRestoreError: Error?
            var cancelRestoreError: Error?
            var restoreSubscriptionsByAccountRef: [String: [FakeBackupRestoreSubscription]] = [:]
            var queuedRestoreUpdatesByAccountRef: [String: [BackupRestoreStatusFfi]] = [:]
            var watchRestoreError: Error?
            var beginRestoreCallCountByAccountRef: [String: Int] = [:]
            var cancelRestoreOperationsByAccountRef: [String: [String]] = [:]
            var historyAvailabilityByAccountAndGroup: [String: [BackupHistoryAvailabilityFfi]] = [:]
            var historyAvailabilityError: Error?
        }

        private let lock = OSAllocatedUnfairLock(initialState: RecordedState())

        let beginWordsGate = AsyncFfiGate()
        let confirmWordsGate = AsyncFfiGate()
        let runDuePassGate = AsyncFfiGate()
        let beginRestoreGate = AsyncFfiGate()

        func withState<T>(_ body: (inout RecordedState) throws -> T) rethrows -> T {
            try lock.withLock(body)
        }

        static func idleRestoreStatus(revision: UInt64 = 0) -> BackupRestoreStatusFfi {
            BackupRestoreStatusFfi(
                operation: nil,
                phase: .idle,
                importedBundles: 0,
                importedEvents: 0,
                failedArchives: 0,
                failedBundles: 0,
                skippedBundles: 0,
                revision: revision
            )
        }
    }

    nonisolated extension FakeMarmotRuntime {
        func backupSettings(accountRef: String) async throws -> BackupSettingsFfi {
            try historyBackups.withState { state in
                if let error = state.settingsErrorByAccountRef[accountRef] {
                    throw error
                }
                return state.settingsByAccountRef[accountRef]
                    ?? BackupSettingsFfi(enabled: false, thisDeviceWrites: false)
            }
        }

        func beginRecoveryWords(accountRef: String) async throws -> RecoveryWordsFfi {
            await historyBackups.beginWordsGate.passIfArmed()
            return try historyBackups.withState { state in
                if let error = state.beginWordsError {
                    throw error
                }
                let generated = state.nextGeneratedWords
                state.pendingWordsByAccountRef[accountRef] = generated
                return generated
            }
        }

        func confirmRecoveryWords(accountRef: String, answers: [String]) async throws {
            await historyBackups.confirmWordsGate.passIfArmed()
            try historyBackups.withState { state in
                state.confirmedAnswersByAccountRef[accountRef, default: []].append(answers)
                if let error = state.confirmWordsError {
                    throw error
                }
                guard let pending = state.pendingWordsByAccountRef[accountRef] else {
                    throw MarmotKitError.Runtime(details: "device group refused: recovery_words_not_started")
                }
                let expected = pending.confirmPositions.compactMap { position -> String? in
                    let index = Int(position) - 1
                    guard pending.words.indices.contains(index) else { return nil }
                    return pending.words[index].lowercased()
                }
                let normalized = answers.map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
                guard normalized == expected else {
                    throw MarmotKitError.Runtime(details: "device group refused: recovery_words_mismatch")
                }
                state.pendingWordsByAccountRef[accountRef] = nil
                state.settingsByAccountRef[accountRef] = BackupSettingsFfi(enabled: true, thisDeviceWrites: true)
            }
        }

        func cancelRecoveryWords(accountRef: String) async throws {
            historyBackups.withState { state in
                state.cancelRecoveryWordsAccountRefs.append(accountRef)
                state.pendingWordsByAccountRef[accountRef] = nil
            }
        }

        func turnOffBackups(accountRef: String) async throws {
            try historyBackups.withState { state in
                if let error = state.turnOffError {
                    throw error
                }
                state.turnedOffAccountRefs.append(accountRef)
                state.pendingWordsByAccountRef[accountRef] = nil
                state.settingsByAccountRef[accountRef] = BackupSettingsFfi(enabled: false, thisDeviceWrites: false)
            }
        }

        func runDueBackupPass(accountRef: String) async throws -> BackgroundBackupOutcomeFfi {
            await historyBackups.runDuePassGate.passIfArmed()
            return try historyBackups.withState { state in
                state.runDuePassAccountRefs.append(accountRef)
                if let error = state.runDuePassError {
                    throw error
                }
                return state.runDuePassOutcomeByAccountRef[accountRef] ?? .notStarted
            }
        }

        func setRuntimeBackupBackgroundConditions(wifi: Bool, charging: Bool) async throws {
            historyBackups.withState { state in
                state.recordedBackgroundConditions.append(
                    FakeHistoryBackupState.BackgroundConditions(wifi: wifi, charging: charging)
                )
            }
        }

        func backupRestoreStatus(accountRef: String) async throws -> BackupRestoreStatusFfi {
            historyBackups.withState { state in
                state.restoreStatusByAccountRef[accountRef] ?? FakeHistoryBackupState.idleRestoreStatus()
            }
        }

        func beginBackupRestore(accountRef: String, words: String) async throws -> BackupRestoreStatusFfi {
            await historyBackups.beginRestoreGate.passIfArmed()
            return try historyBackups.withState { state in
                state.beginRestoreCallCountByAccountRef[accountRef, default: 0] += 1
                if let error = state.beginRestoreError {
                    throw error
                }
                let tokens = words.split(whereSeparator: \.isWhitespace)
                guard tokens.count == 12 || tokens.count == 24 else {
                    throw MarmotKitError.Runtime(details: "device group refused: backup_recovery_words")
                }
                if let current = state.restoreStatusByAccountRef[accountRef],
                    current.phase == .discovering || current.phase == .restoring
                {
                    throw MarmotKitError.Runtime(details: "device group refused: backup_restore_busy")
                }
                let nextRevision = (state.restoreStatusByAccountRef[accountRef]?.revision ?? 0) + 1
                let status = BackupRestoreStatusFfi(
                    operation: "restore-\(accountRef)-\(nextRevision)",
                    phase: .discovering,
                    importedBundles: 0,
                    importedEvents: 0,
                    failedArchives: 0,
                    failedBundles: 0,
                    skippedBundles: 0,
                    revision: nextRevision
                )
                state.restoreStatusByAccountRef[accountRef] = status
                for sub in state.restoreSubscriptionsByAccountRef[accountRef] ?? [] {
                    sub.deliver(status)
                }
                return status
            }
        }

        func cancelBackupRestore(accountRef: String, operation: String) async throws -> Bool {
            try historyBackups.withState { state in
                if let error = state.cancelRestoreError {
                    throw error
                }
                state.cancelRestoreOperationsByAccountRef[accountRef, default: []].append(operation)
                guard let current = state.restoreStatusByAccountRef[accountRef],
                    current.operation == operation,
                    current.phase == .discovering || current.phase == .restoring
                else { return false }
                let cancelled = BackupRestoreStatusFfi(
                    operation: operation,
                    phase: .cancelled,
                    importedBundles: current.importedBundles,
                    importedEvents: current.importedEvents,
                    failedArchives: current.failedArchives,
                    failedBundles: current.failedBundles,
                    skippedBundles: current.skippedBundles,
                    revision: current.revision + 1
                )
                state.restoreStatusByAccountRef[accountRef] = cancelled
                for sub in state.restoreSubscriptionsByAccountRef[accountRef] ?? [] {
                    sub.deliver(cancelled)
                }
                return true
            }
        }

        func watchBackupRestore(accountRef: String) async throws -> BackupRestoreSubscription {
            try historyBackups.withState { state in
                if let error = state.watchRestoreError {
                    throw error
                }
                let initial = state.restoreStatusByAccountRef[accountRef] ?? FakeHistoryBackupState.idleRestoreStatus()
                let queued = state.queuedRestoreUpdatesByAccountRef[accountRef] ?? []
                state.queuedRestoreUpdatesByAccountRef[accountRef] = []
                let subscription = FakeBackupRestoreSubscription(initial: initial, updates: queued)
                state.restoreSubscriptionsByAccountRef[accountRef, default: []].append(subscription)
                return subscription
            }
        }

        func backupRestoreSubscriptionSnapshot(subscription: BackupRestoreSubscription) -> BackupRestoreStatusFfi? {
            subscription.snapshot()
        }

        func nextBackupRestoreStatus(subscription: BackupRestoreSubscription) async throws -> BackupRestoreStatusFfi? {
            await subscription.next()
        }

        func backupHistoryAvailability(accountRef: String, groupIdHex: String) async throws
            -> [BackupHistoryAvailabilityFfi]
        {
            try historyBackups.withState { state in
                if let error = state.historyAvailabilityError {
                    throw error
                }
                return state.historyAvailabilityByAccountAndGroup["\(accountRef)|\(groupIdHex)"] ?? []
            }
        }
    }
#endif
