//
//  HistoryBackupScheduler.swift
//  whitenoise-mac
//
//  Reports macOS network/power conditions to MDK (`setRuntimeBackupBackgroundConditions`) and
//  schedules periodic due-backup passes via `NSBackgroundActivityScheduler` only when at least
//  one signed-in account has history backups enabled (#1339).
//

import Foundation
import IOKit.ps
import MarmotKit
import Network
import OSLog

private nonisolated let historyBackupSchedulerLogger = Logger(
    subsystem: Bundle.main.bundleIdentifier ?? "dev.ipf.whitenoise.mac",
    category: "HistoryBackups"
)

/// Platform power and network conditions reported to MDK so MDK decides when a backup pass is due.
nonisolated struct HistoryBackupPlatformConditions: Equatable, Sendable {
    let unmeteredNetwork: Bool
    let charging: Bool

    /// Reads current macOS AC-power status via IOKit Power Sources. Desktop Macs without a battery
    /// report AC power (`kIOPMACPowerValue`).
    static func currentChargingState() -> Bool {
        guard let snapshot = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
            let type = IOPSGetProvidingPowerSourceType(snapshot)?.takeUnretainedValue() as String?
        else { return false }
        return type == "AC Power"
    }
}

/// Schedule decision for macOS periodic history-backup evaluation.
nonisolated enum HistoryBackupScheduleDecision: Equatable, Sendable {
    /// At least one signed-in account has confirmed history backups enabled.
    case schedule
    /// Every signed-in account is confirmed off/unavailable, or no accounts are signed in.
    case cancel
    /// Inventory is not yet ready or read failed transiently; keep current schedule unchanged.
    case preserve
}

/// Abstract driver over `NSBackgroundActivityScheduler` so scheduling lifecycle can be tested
/// deterministically without waiting 24 hours.
@MainActor
protocol BackgroundBackupActivityDriving: AnyObject {
    var isScheduled: Bool { get }
    func schedule(interval: TimeInterval, tolerance: TimeInterval, handler: @escaping @MainActor () async -> Void)
    func invalidate()
}

@MainActor
final class SystemBackgroundBackupActivityDriver: BackgroundBackupActivityDriving {
    private let identifier: String
    private var scheduler: NSBackgroundActivityScheduler?

    var isScheduled: Bool { scheduler != nil }

    init(identifier: String = "\(Bundle.main.bundleIdentifier ?? "dev.ipf.whitenoise.mac").history-backup-pass") {
        self.identifier = identifier
    }

    func schedule(interval: TimeInterval, tolerance: TimeInterval, handler: @escaping @MainActor () async -> Void) {
        guard scheduler == nil else { return }
        let activity = NSBackgroundActivityScheduler(identifier: identifier)
        activity.repeats = true
        activity.interval = interval
        activity.tolerance = tolerance
        activity.qualityOfService = .utility
        activity.schedule { completion in
            Task { @MainActor in
                await handler()
                completion(.finished)
            }
        }
        scheduler = activity
    }

    func invalidate() {
        scheduler?.invalidate()
        scheduler = nil
    }
}

/// Evaluates whether periodic background backup passes should be scheduled for the signed-in roster,
/// reports macOS network and AC-power conditions to MDK, and runs due passes without ever claiming
/// that a scheduler wakeup guarantees archive publication.
@MainActor
final class HistoryBackupScheduler {
    static let dailyInterval: TimeInterval = 24 * 60 * 60
    static let dailyTolerance: TimeInterval = 4 * 60 * 60

    private let driver: any BackgroundBackupActivityDriving
    private let readConditions: @MainActor () -> HistoryBackupPlatformConditions
    private let hasInjectedConditionReader: Bool
    private var pathMonitor: NWPathMonitor?
    private var powerSource: CFRunLoopSource?
    private var lastObservedUnmeteredNetwork = false
    private var lastReportedConditions: HistoryBackupPlatformConditions?
    // Only a successful report can establish which runtime saw these conditions.
    private weak var observedRuntime: AnyObject?
    private var runtimeRef: (any MarmotRuntime)?
    private var signedInAccountsProvider: (@MainActor () -> [AccountItem])?

    var isScheduled: Bool { driver.isScheduled }

    init(
        driver: (any BackgroundBackupActivityDriving)? = nil,
        readConditions: (@MainActor () -> HistoryBackupPlatformConditions)? = nil
    ) {
        self.driver = driver ?? SystemBackgroundBackupActivityDriver()
        if let readConditions {
            self.readConditions = readConditions
            self.hasInjectedConditionReader = true
        } else {
            self.hasInjectedConditionReader = false
            self.readConditions = {
                HistoryBackupPlatformConditions(
                    unmeteredNetwork: false,
                    charging: HistoryBackupPlatformConditions.currentChargingState()
                )
            }
        }
    }

    /// Starts observing `NWPathMonitor` and IOKit power-source transitions in production.
    func startConditionMonitoring(
        runtime: (any MarmotRuntime)?,
        signedInAccounts: @escaping @MainActor () -> [AccountItem]
    ) {
        self.runtimeRef = runtime
        self.signedInAccountsProvider = signedInAccounts
        guard pathMonitor == nil else { return }

        let monitor = NWPathMonitor()
        monitor.pathUpdateHandler = { [weak self] path in
            let unmetered = path.status == .satisfied && !path.isExpensive && !path.isConstrained
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.lastObservedUnmeteredNetwork = unmetered
                await self.reportCurrentConditions()
            }
        }
        monitor.start(queue: DispatchQueue(label: "dev.ipf.whitenoise.mac.history-backup.network", qos: .utility))
        pathMonitor = monitor

        // IOKit invokes this callback on the main run loop; `stop()` and `isolated deinit`
        // invalidate the run-loop source before releasing `self` or its unretained context.
        let context = Unmanaged.passUnretained(self).toOpaque()
        powerSource = IOPSNotificationCreateRunLoopSource(
            { context in
                guard let context else { return }
                let scheduler = Unmanaged<HistoryBackupScheduler>.fromOpaque(context).takeUnretainedValue()
                Task { @MainActor [weak scheduler] in
                    guard let scheduler, scheduler.powerSource != nil else { return }
                    await scheduler.handlePowerSourceChange()
                }
            },
            context
        )?.takeRetainedValue()
        if let powerSource {
            CFRunLoopAddSource(CFRunLoopGetMain(), powerSource, .commonModes)
        }
    }

    isolated deinit {
        if let powerSource {
            CFRunLoopSourceInvalidate(powerSource)
        }
        pathMonitor?.cancel()
    }

    func stop() {
        if let powerSource {
            CFRunLoopSourceInvalidate(powerSource)
        }
        powerSource = nil
        pathMonitor?.cancel()
        pathMonitor = nil
        driver.invalidate()
        runtimeRef = nil
        observedRuntime = nil
        lastReportedConditions = nil
    }

    /// Re-evaluates and reports power/network conditions when the Mac's power source changes
    /// independently of any network transition.
    func handlePowerSourceChange() async {
        await reportCurrentConditions()
    }

    /// Reports current macOS network and charging conditions to MDK once per runtime and on changes.
    func reportCurrentConditions(to explicitRuntime: (any MarmotRuntime)? = nil) async {
        guard let runtime = explicitRuntime ?? runtimeRef else { return }
        let conditions = currentConditions()
        let runtimeChanged = observedRuntime !== (runtime as AnyObject)
        guard runtimeChanged || lastReportedConditions != conditions else { return }
        do {
            try await runtime.setRuntimeBackupBackgroundConditions(
                wifi: conditions.unmeteredNetwork,
                charging: conditions.charging
            )
            guard runtimeRef == nil || (runtimeRef as AnyObject) === (runtime as AnyObject) else { return }
            observedRuntime = runtime as AnyObject
            lastReportedConditions = conditions
        } catch  where !(error is CancellationError) {
            historyBackupSchedulerLogger.error(
                "Failed to report backup background conditions: \(StorageErrorDiagnostics.publicSummary(for: error), privacy: .public)"
            )
        } catch {}
    }

    /// Pure decision helper matching Android's schedule contract: schedules only when at least one
    /// signed-in account has backups enabled, cancels when all are off/unavailable or signed out,
    /// and preserves the existing schedule on transient read errors.
    static func evaluateDecision(
        accounts: [AccountItem],
        runtime: (any MarmotRuntime)?
    ) async -> HistoryBackupScheduleDecision {
        let eligible = accounts.filter { !$0.signedOut && !$0.unlinked }
        guard !eligible.isEmpty else { return .cancel }
        guard let runtime else { return .preserve }

        var hadUnknownFailure = false
        for account in eligible {
            do {
                let settings = try await runtime.backupSettings(accountRef: account.accountRef)
                if settings.enabled {
                    return .schedule
                }
            } catch {
                if case .unavailable = HistoryBackupProblem.classify(error) {
                    continue
                }
                hadUnknownFailure = true
            }
        }
        return hadUnknownFailure ? .preserve : .cancel
    }

    /// Re-evaluates whether periodic scheduling should be armed or cancelled for the current roster.
    @discardableResult
    func synchronizeSchedule(
        accounts: [AccountItem],
        runtime: (any MarmotRuntime)?
    ) async -> HistoryBackupScheduleDecision {
        self.runtimeRef = runtime
        await reportCurrentConditions(to: runtime)

        let decision = await Self.evaluateDecision(accounts: accounts, runtime: runtime)
        switch decision {
        case .schedule:
            driver.schedule(interval: Self.dailyInterval, tolerance: Self.dailyTolerance) { [weak self] in
                await self?.runScheduledDuePasses()
            }
        case .cancel:
            driver.invalidate()
        case .preserve:
            break
        }
        return decision
    }

    /// Executes one scheduled pass across enabled signed-in accounts, letting MDK decide whether
    /// each account has due work. Never fabricates a publication receipt.
    @discardableResult
    func runScheduledDuePasses(
        accounts explicitAccounts: [AccountItem]? = nil,
        runtime explicitRuntime: (any MarmotRuntime)? = nil
    ) async -> [String: BackgroundBackupOutcomeFfi] {
        guard let runtime = explicitRuntime ?? runtimeRef else { return [:] }
        let accounts = (explicitAccounts ?? signedInAccountsProvider?() ?? []).filter { !$0.signedOut && !$0.unlinked }
        guard !accounts.isEmpty else {
            driver.invalidate()
            return [:]
        }

        await reportCurrentConditions(to: runtime)
        var outcomes: [String: BackgroundBackupOutcomeFfi] = [:]
        var anyEnabled = false
        var hadUnknownFailure = false

        for account in accounts {
            do {
                let settings = try await runtime.backupSettings(accountRef: account.accountRef)
                guard settings.enabled else { continue }
                anyEnabled = true
                outcomes[account.accountRef] = try await runtime.runDueBackupPass(accountRef: account.accountRef)
            } catch  where !(error is CancellationError) {
                if case .unavailable = HistoryBackupProblem.classify(error) {
                    continue
                }
                hadUnknownFailure = true
                historyBackupSchedulerLogger.error(
                    "Scheduled history backup pass failed: \(StorageErrorDiagnostics.publicSummary(for: error), privacy: .public)"
                )
            } catch {}
        }

        if !anyEnabled && !hadUnknownFailure {
            driver.invalidate()
        }
        return outcomes
    }

    private func currentConditions() -> HistoryBackupPlatformConditions {
        if !hasInjectedConditionReader, pathMonitor != nil {
            return HistoryBackupPlatformConditions(
                unmeteredNetwork: lastObservedUnmeteredNetwork,
                charging: HistoryBackupPlatformConditions.currentChargingState()
            )
        }
        return readConditions()
    }
}
