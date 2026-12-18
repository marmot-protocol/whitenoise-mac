import Foundation
import MarmotKit
import Observation

/// Link requests for the signed-in profiles that aren't active, plus security notifications
/// (unknown sign-ins and compromise warnings) for every signed-in profile including the active one.
///
/// Incoming requests for inactive profiles surface as a non-intrusive sidebar notice and in
/// Settings → Devices; they never raise modal alerts or switch the active profile on their own.
/// Clicking Review switches to that profile explicitly and opens the prompt sheet there.
/// Owned by `SessionState`, for the life of the runtime.
@MainActor
@Observable
final class ProfileLinkRequestsMonitor {
    struct Request: Identifiable, Equatable {
        var id: String { accountIdHex }
        let accountIdHex: String
        let profileName: String
        let hasRepeatedRequests: Bool

        init(accountIdHex: String, profileName: String, hasRepeatedRequests: Bool = false) {
            self.accountIdHex = accountIdHex
            self.profileName = profileName
            self.hasRepeatedRequests = hasRepeatedRequests
        }
    }

    /// Profiles with a request that needs an answer, by account id: their prompt ids.
    private(set) var pending: [String: [String]] = [:]
    /// Bumped whenever `refresh` updates the persisted repeated-request ledger so notices refresh.
    private var ledgerRevision = 0
    @ObservationIgnored private var observedRequestLedger: DeviceLinkRequestLedger?
    @ObservationIgnored private var observedNow: @Sendable () -> Date = { Date() }

    /// Runs until cancelled. The shell restarts it when the runtime or the set of signed-in profiles
    /// changes: a profile signed in meanwhile may have had its one `DeviceLinkChanged` before it was
    /// listed, so every start reads each profile again, and drops what a signed-out profile had.
    func observe(
        _ runtime: any MarmotRuntime,
        accounts: @escaping @MainActor () -> [AccountItem],
        noticeStore: LinkedDevicesNoticeFileStore? = nil,
        requestLedger: DeviceLinkRequestLedger? = nil,
        now: @escaping @Sendable () -> Date = { Date() },
        onSecurityNotification: (@MainActor (AccountItem, LocalNotificationRequest) async -> Bool)? = nil
    ) async {
        guard runtime.deviceGroupsEnabled else { return }
        observedRequestLedger = requestLedger
        observedNow = now
        let subscription = runtime.subscribeEvents()
        let signedIn = Set(accounts().filter { !$0.signedOut }.map { $0.accountIdHex.lowercased() })
        pending = pending.filter { signedIn.contains($0.key) }
        for account in accounts() {
            await refresh(account, runtime: runtime, requestLedger: requestLedger, now: now)
            if onSecurityNotification != nil {
                await refreshSignIns(
                    account,
                    runtime: runtime,
                    noticeStore: noticeStore,
                    notify: onSecurityNotification
                )
                await refreshCompromise(
                    account,
                    runtime: runtime,
                    noticeStore: noticeStore,
                    notify: onSecurityNotification
                )
            }
        }
        while !Task.isCancelled {
            guard let event = try? await runtime.nextEvent(subscription: subscription) else { return }
            switch event {
            case .deviceLinkChanged(let accountIdHex, _):
                let id = accountIdHex.lowercased()
                if let account = accounts().first(where: { $0.accountIdHex.lowercased() == id }),
                    !account.externalSigning
                {
                    await refresh(account, runtime: runtime, requestLedger: requestLedger, now: now)
                }
            case .deviceLinkActivityChanged(let accountIdHex, _):
                let id = accountIdHex.lowercased()
                if let account = accounts().first(where: { $0.accountIdHex.lowercased() == id }),
                    account.externalSigning
                {
                    await refresh(account, runtime: runtime, requestLedger: requestLedger, now: now)
                }
            case .unrecognizedSignInsChanged(let accountIdHex, _):
                guard let onSecurityNotification else { continue }
                let id = accountIdHex.lowercased()
                if let account = accounts().first(where: { $0.accountIdHex.lowercased() == id }) {
                    await refreshSignIns(
                        account,
                        runtime: runtime,
                        noticeStore: noticeStore,
                        notify: onSecurityNotification
                    )
                }
            case .compromiseWarningChanged(let accountIdHex, _):
                guard let onSecurityNotification else { continue }
                let id = accountIdHex.lowercased()
                if let account = accounts().first(where: { $0.accountIdHex.lowercased() == id }) {
                    await refreshCompromise(
                        account,
                        runtime: runtime,
                        noticeStore: noticeStore,
                        notify: onSecurityNotification
                    )
                }
            default:
                continue
            }
        }
    }

    /// Requests for profiles other than `activeAccountIdHex`, with their names and repeated-request
    /// status, for the sidebar notice and Settings → Devices.
    func requests(
        excluding activeAccountIdHex: String?,
        accounts: [AccountItem],
        requestLedger: DeviceLinkRequestLedger? = nil,
        now: Date? = nil
    ) -> [Request] {
        _ = ledgerRevision
        let active = activeAccountIdHex?.lowercased()
        let ledger = requestLedger ?? observedRequestLedger
        let currentTime = now ?? observedNow()
        let listed = accounts.compactMap { account -> Request? in
            let id = account.accountIdHex.lowercased()
            guard !account.signedOut, id != active else { return nil }
            let hasPending = pending[id]?.isEmpty == false
            let hasRepeated = (ledger?.recentPromptIds(accountIdHex: id, now: currentTime).count ?? 0) >= 2
            guard hasPending || hasRepeated else { return nil }
            return Request(
                accountIdHex: id,
                profileName: account.displayName,
                hasRepeatedRequests: hasRepeated
            )
        }
        return listed.sorted { lhs, rhs in
            if lhs.hasRepeatedRequests != rhs.hasRepeatedRequests {
                return lhs.hasRepeatedRequests
            }
            return false
        }
    }

    private func refresh(
        _ account: AccountItem,
        runtime: any MarmotRuntime,
        requestLedger: DeviceLinkRequestLedger?,
        now: @Sendable () -> Date
    ) async {
        // A replaced observer's read can finish after its successor pruned or re-read this profile,
        // so a cancelled one writes nothing.
        guard !account.signedOut, !Task.isCancelled else { return }
        if account.externalSigning {
            await refreshExternalSignerActivity(account, runtime: runtime, requestLedger: requestLedger, now: now)
            return
        }
        let id = account.accountIdHex.lowercased()
        guard let snapshot = try? await runtime.deviceLinkSnapshot(accountRef: account.accountRef),
            !Task.isCancelled
        else { return }
        if let requestLedger {
            let currentTime = now()
            var changed = false
            for prompt in snapshot.prompts {
                if DeviceLinkPresentation.isApprovedPromptState(prompt.state) {
                    if requestLedger.markHandled([prompt.promptId], accountIdHex: id) {
                        changed = true
                    }
                } else if DeviceLinkPresentation.isEndedUnansweredOrDeclinedPromptState(prompt.state) {
                    let occurredAt = DeviceLinkPresentation.promptOccurredAt(for: prompt, fallback: currentTime)
                    if requestLedger.record(
                        promptId: prompt.promptId,
                        slotIdHex: prompt.slotIdHex,
                        accountIdHex: id,
                        occurredAt: occurredAt,
                        now: currentTime
                    ) {
                        changed = true
                    }
                }
            }
            if changed {
                ledgerRevision += 1
            }
        }
        let prompts = snapshot.prompts.filter { DeviceLinkPresentation.needsAttention($0.state) }.map(\.promptId)
        pending[id] = prompts.isEmpty ? nil : prompts
    }

    /// Reads passive device-link activity for external-signer accounts so background monitoring
    /// never advances pairing or triggers an unsolicited remote-signer prompt.
    private func refreshExternalSignerActivity(
        _ account: AccountItem,
        runtime: any MarmotRuntime,
        requestLedger: DeviceLinkRequestLedger?,
        now: @Sendable () -> Date
    ) async {
        let id = account.accountIdHex.lowercased()
        let attempts: [DeviceLinkAttemptFfi]?
        do {
            attempts = try await runtime.deviceLinkActivity(accountRef: account.accountRef)
        } catch {
            return
        }
        guard !Task.isCancelled else { return }
        guard let attempts else {
            pending[id] = nil
            return
        }
        if let requestLedger {
            let currentTime = now()
            var changed = false
            for attempt in attempts {
                // Passive activity carries no `slotIdHex` or `.addedElsewhere` state; `.linked`
                // marks this attempt handled, while an attempt resolved on another device clears
                // when the profile is opened or the ledger window ages out.
                if case .linked = attempt.state {
                    if requestLedger.markHandled([attempt.attemptId], accountIdHex: id) {
                        changed = true
                    }
                } else if DeviceLinkPresentation.isEndedUnansweredOrDeclinedAttemptState(attempt.state) {
                    let occurredAt = DeviceLinkPresentation.attemptOccurredAt(for: attempt, fallback: currentTime)
                    if requestLedger.record(
                        promptId: attempt.attemptId,
                        slotIdHex: nil,
                        accountIdHex: id,
                        occurredAt: occurredAt,
                        now: currentTime
                    ) {
                        changed = true
                    }
                }
            }
            if changed {
                ledgerRevision += 1
            }
        }
        let activeAttempts = attempts.filter { DeviceLinkPresentation.needsAttention($0.state) }.map(\.attemptId)
        pending[id] = activeAttempts.isEmpty ? nil : activeAttempts
    }

    private func refreshSignIns(
        _ account: AccountItem,
        runtime: any MarmotRuntime,
        noticeStore: LinkedDevicesNoticeFileStore?,
        notify: (@MainActor (AccountItem, LocalNotificationRequest) async -> Bool)?
    ) async {
        let accountIdHex = account.accountIdHex.lowercased()
        guard let notify, !account.signedOut, !account.unlinked, !Task.isCancelled,
            let signIns = try? await runtime.unrecognizedSignIns(accountRef: account.accountRef),
            !Task.isCancelled
        else { return }
        let ignored = noticeStore?.ignoredSignInSlotIds(accountIdHex: accountIdHex) ?? []
        let notified = noticeStore?.notifiedSignInSlotIds(accountIdHex: accountIdHex) ?? []
        let fresh = DeviceSecurityAlertNotifications.reviewableSignIns(from: signIns, ignoredSlots: ignored)
            .filter { !notified.contains($0.slotIdHex.lowercased()) }
        guard !fresh.isEmpty else { return }
        let request = DeviceSecurityAlertNotifications.signInRequest(accountIdHex: accountIdHex, signIns: fresh)
        if await notify(account, request) {
            noticeStore?.markSignInSlotsNotified(fresh.map { $0.slotIdHex.lowercased() }, accountIdHex: accountIdHex)
        }
    }

    private func refreshCompromise(
        _ account: AccountItem,
        runtime: any MarmotRuntime,
        noticeStore: LinkedDevicesNoticeFileStore?,
        notify: (@MainActor (AccountItem, LocalNotificationRequest) async -> Bool)?
    ) async {
        let accountIdHex = account.accountIdHex.lowercased()
        guard let notify, !account.signedOut, !account.unlinked, !Task.isCancelled,
            let items = try? await runtime.compromiseWarning(accountRef: account.accountRef),
            !Task.isCancelled
        else { return }
        let notified = noticeStore?.notifiedCompromiseKeys(accountIdHex: accountIdHex) ?? []
        let fresh = items.filter { !notified.contains(DeviceSecurityAlertNotifications.compromiseKey($0)) }
        guard !fresh.isEmpty else { return }
        let request = DeviceSecurityAlertNotifications.compromiseRequest(accountIdHex: accountIdHex, items: fresh)
        if await notify(account, request) {
            noticeStore?.markCompromiseKeysNotified(
                fresh.map(DeviceSecurityAlertNotifications.compromiseKey),
                accountIdHex: accountIdHex
            )
        }
    }
}

nonisolated enum ProfileLinkRequestsPresentation {
    static func message(profileName: String, locale: Locale = AppLanguage.currentLocale) -> String {
        String(format: L10n.string("A device wants to link %@.", locale: locale), profileName)
    }

    static func consolidatedMessage(
        for requests: [ProfileLinkRequestsMonitor.Request],
        locale: Locale = AppLanguage.currentLocale
    ) -> String {
        guard let first = requests.first else { return "" }
        if requests.count == 1 {
            return message(profileName: first.profileName, locale: locale)
        }
        return String(
            format: L10n.string("%@ and other profiles have device link requests.", locale: locale),
            first.profileName
        )
    }

    static func repeatedMessage(profileName: String, locale: Locale = AppLanguage.currentLocale) -> String {
        String(format: L10n.string("%@ received repeated link requests.", locale: locale), profileName)
    }
}
