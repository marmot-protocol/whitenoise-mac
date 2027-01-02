import Foundation
import MarmotKit
import Observation

enum GroupSafetyError: Error, Equatable {
    case staleInvitation
}

@MainActor
@Observable
final class GroupSafetyViewModel {
    let groupIdHex: String
    let canRepairFromAnotherDevice: Bool
    private(set) var recovery: GroupRecoveryStatusFfi?
    private(set) var reports: [ContentReportFfi] = []
    private(set) var nextReportCursor: String?
    private(set) var isApplyingRecoveryDecision = false
    private(set) var isRequestingSiblingResync = false
    private(set) var isApplyingSiblingDecision = false
    private(set) var siblingResyncError: String?
    private(set) var isLoadingReports = false
    private(set) var isModerating = false
    private(set) var canModerate = false
    private(set) var error: String?
    /// The account's notices, for the cause behind this group's `historyNoticeIds` and for
    /// routing their dismissal. `nil` only where no account scope exists (previews).
    let historyNotices: HistoryNoticesViewModel?
    /// The account's White Noise reporting and blocking. `nil` only where no account scope exists
    /// (previews), which leaves just the in-group report.
    let moderation: ModerationReporter?

    @ObservationIgnored private let accountRef: String
    @ObservationIgnored private let accountIdHex: String?
    @ObservationIgnored private let runtime: any MarmotRuntime
    /// Removes what the app kept of the group once MDK has deleted it.
    @ObservationIgnored private let chatWasDeleted: @MainActor (_ groupIdHex: String) async -> Void
    /// Serializes all recovery-status FFI calls (`groupRecoveryStatus`, `requestSiblingChatResync`,
    /// `confirmSiblingChatResync`, `cancelSiblingChatResync`, `confirmGroupRejoin`,
    /// `declineGroupRejoin`) one at a time in FIFO order so no concurrent refresh can overtake an
    /// in-flight repair or rejoin and no generation guessing is needed.
    @ObservationIgnored private var recoveryTail: Task<Void, Never>?
    /// Task cancellation cannot replace `reportsGeneration`: `load()` runs on caller-owned `.task`s,
    /// so overlapping `load(canModerate:)` calls must discard older `contentReports` reads without
    /// cancelling the caller's task. Kept separate from recovery serialization so live recovery
    /// refreshes cannot invalidate an in-flight `contentReports` read (note that `load()` still
    /// waits for queued recovery calls before starting its own reports read).
    @ObservationIgnored private var reportsGeneration: UInt64 = 0
    @ObservationIgnored private var isStopped = false

    init(
        accountRef: String,
        accountIdHex: String? = nil,
        groupIdHex: String,
        runtime: any MarmotRuntime,
        historyNotices: HistoryNoticesViewModel? = nil,
        moderation: ModerationReporter? = nil,
        canRepairFromAnotherDevice: Bool? = nil,
        chatWasDeleted: @escaping @MainActor (_ groupIdHex: String) async -> Void = { _ in }
    ) {
        self.accountRef = accountRef
        self.accountIdHex = accountIdHex?.lowercased()
        self.groupIdHex = groupIdHex
        self.runtime = runtime
        self.historyNotices = historyNotices
        self.moderation = moderation
        self.canRepairFromAnotherDevice = canRepairFromAnotherDevice ?? runtime.deviceGroupsEnabled
        self.chatWasDeleted = chatWasDeleted
    }

    var siblingRecoveryPresentation: SiblingChatRecoveryPresentation? {
        recovery?.siblingRecovery.map(SiblingChatRecoveryPresentation.init)
    }

    var isSiblingRepairInFlight: Bool {
        isRequestingSiblingResync || isApplyingSiblingDecision || siblingRecoveryPresentation?.isInFlight == true
    }

    var showsSiblingGrantConfirmationActions: Bool {
        canRepairFromAnotherDevice && siblingRecoveryPresentation?.awaitsGrantConfirmation == true
    }

    /// Observes `GroupStateUpdated` for this group while recovery UI is hosted on a stable view
    /// container (such as `GroupDetailsSheet`'s `.task(id: chat.id)`), re-reading recovery status
    /// whenever the group updates without polling.
    func observeRecoveryEvents() async {
        guard !isStopped else { return }
        let events = runtime.events()
        let expectedGroup = groupIdHex.lowercased()
        let expectedAccount = accountIdHex
        for await event in events {
            guard !Task.isCancelled, !isStopped else { break }
            guard case .groupStateUpdated(let eventAccountIdHex, _, let eventGroupIdHex) = event else { continue }
            guard eventGroupIdHex.lowercased() == expectedGroup else { continue }
            if let expectedAccount, eventAccountIdHex.lowercased() != expectedAccount { continue }
            await refreshRecovery()
        }
    }

    /// Permanently stops this model when its account scope or conversation tears down, so late
    /// FFI replies from a previous account are dropped.
    func stop() {
        isStopped = true
        reportsGeneration &+= 1
    }

    private func serializedRecovery<T>(
        _ operation: @MainActor () async throws -> T
    ) async throws -> T {
        let previous = recoveryTail
        let (stream, continuation) = AsyncStream<Void>.makeStream()
        let current = Task<Void, Never> {
            for await _ in stream {}
        }
        recoveryTail = current
        defer { continuation.finish() }
        if let previous {
            await previous.value
        }
        try Task.checkCancellation()
        return try await operation()
    }

    private func applyRecovery(_ status: GroupRecoveryStatusFfi) {
        guard !isStopped else { return }
        let previousSibling = recovery?.siblingRecovery
        recovery = status
        if let incomingSibling = status.siblingRecovery, incomingSibling != previousSibling {
            siblingResyncError = nil
        }
    }

    func refreshRecovery() async {
        guard !isStopped else { return }
        do {
            let status = try await serializedRecovery {
                guard !isStopped else { throw CancellationError() }
                return try await runtime.groupRecoveryStatus(accountRef: accountRef, groupIdHex: groupIdHex)
            }
            guard !Task.isCancelled, !isStopped else { return }
            applyRecovery(status)
        } catch is CancellationError {
            return
        } catch {
            // Keep the last known recovery status on transient refresh failures.
        }
    }

    /// Requests sibling chat healing once per tap. Ignores overlapping taps and drops late replies
    /// after account switch or teardown.
    func requestSiblingChatResync() async {
        guard canRepairFromAnotherDevice, !isStopped, !isSiblingRepairInFlight else { return }
        isRequestingSiblingResync = true
        siblingResyncError = nil
        defer { isRequestingSiblingResync = false }
        do {
            let updated = try await serializedRecovery {
                guard !isStopped else { throw CancellationError() }
                return try await runtime.requestSiblingChatResync(accountRef: accountRef, groupIdHex: groupIdHex)
            }
            guard !Task.isCancelled, !isStopped else { return }
            applyRecovery(updated)
        } catch is CancellationError {
            return
        } catch {
            guard !isStopped else { return }
            siblingResyncError = SiblingChatRecoveryPresentation.errorMessage(for: error)
        }
    }

    /// Explicitly confirms a pending pre-grant sibling chat recovery offer (`.awaitingGrantConfirmation`).
    func confirmSiblingChatResync() async {
        guard canRepairFromAnotherDevice, !isStopped, !isApplyingSiblingDecision else { return }
        guard let expectedSibling = recovery?.siblingRecovery,
            expectedSibling.state == .awaitingGrantConfirmation
        else { return }
        isApplyingSiblingDecision = true
        siblingResyncError = nil
        defer { isApplyingSiblingDecision = false }
        do {
            let updated = try await serializedRecovery {
                guard !isStopped, recovery?.siblingRecovery == expectedSibling else {
                    throw CancellationError()
                }
                return try await runtime.confirmSiblingChatResync(accountRef: accountRef, groupIdHex: groupIdHex)
            }
            guard !Task.isCancelled, !isStopped else { return }
            applyRecovery(updated)
        } catch is CancellationError {
            return
        } catch {
            guard !isStopped else { return }
            siblingResyncError = SiblingChatRecoveryPresentation.errorMessage(
                for: error,
                fallback: L10n.string("Couldn't confirm repair from another device. Try again.")
            )
            await refreshRecovery()
        }
    }

    /// Explicitly cancels a pending pre-grant sibling chat recovery offer (`.awaitingGrantConfirmation`).
    func cancelSiblingChatResync() async {
        guard canRepairFromAnotherDevice, !isStopped, !isApplyingSiblingDecision else { return }
        guard let expectedSibling = recovery?.siblingRecovery,
            expectedSibling.state == .awaitingGrantConfirmation
        else { return }
        isApplyingSiblingDecision = true
        siblingResyncError = nil
        defer { isApplyingSiblingDecision = false }
        do {
            let updated = try await serializedRecovery {
                guard !isStopped, recovery?.siblingRecovery == expectedSibling else {
                    throw CancellationError()
                }
                return try await runtime.cancelSiblingChatResync(accountRef: accountRef, groupIdHex: groupIdHex)
            }
            guard !Task.isCancelled, !isStopped else { return }
            applyRecovery(updated)
        } catch is CancellationError {
            return
        } catch {
            guard !isStopped else { return }
            siblingResyncError = SiblingChatRecoveryPresentation.errorMessage(
                for: error,
                fallback: L10n.string("Couldn't cancel repair from another device. Try again.")
            )
            await refreshRecovery()
        }
    }

    /// Which report and block actions `message`'s menu offers in this conversation.
    func moderationEligibility(for message: MessageItem, isDirectChat: Bool) -> MessageModerationEligibility {
        let author = MessageModerationEligibility.otherAuthor(
            of: message,
            activeAccountIdHex: moderation?.accountIdHex
        )
        return MessageModerationEligibility.resolve(
            for: message,
            isDirectChat: isDirectChat,
            teamReportingAvailable: moderation?.isAvailable == true,
            activeAccountIdHex: moderation?.accountIdHex,
            canBlock: author.map { moderation?.canBlock(accountIdHex: $0) == true } ?? false
        )
    }

    /// This group's own "history may be incomplete" occurrences, oldest first. Empty unless the
    /// core both flags the group and names the occurrences, so there is always something to dismiss.
    var historyNoticeIds: [String] {
        guard let recovery, recovery.historyMayBeIncomplete else { return [] }
        return recovery.historyNoticeIds
    }

    var historyNoticeMessage: String {
        HistoryNoticePresentation.groupMessage(
            noticeIds: historyNoticeIds,
            notices: historyNotices?.notices ?? []
        )
    }

    var isDismissingHistoryNotice: Bool {
        historyNotices?.isDismissing(historyNoticeIds) ?? false
    }

    /// Dismisses what the user was shown, then re-reads the group's status so the flag and ids
    /// reflect the core rather than the local guess.
    func dismissHistoryNotice() async {
        let noticeIds = historyNoticeIds
        guard let historyNotices, !noticeIds.isEmpty else { return }
        await historyNotices.dismiss(noticeIds)
        await load(canModerate: canModerate)
    }

    func load(canModerate: Bool) async {
        guard !isStopped else { return }
        self.canModerate = canModerate
        reportsGeneration &+= 1
        let repGen = reportsGeneration
        do {
            let status = try await serializedRecovery {
                guard !isStopped else { throw CancellationError() }
                return try await runtime.groupRecoveryStatus(accountRef: accountRef, groupIdHex: groupIdHex)
            }
            guard !Task.isCancelled, !isStopped else { return }
            applyRecovery(status)
            if canModerate {
                let page = try await FFIExecutor.run { [runtime, accountRef, groupIdHex] in
                    try runtime.contentReports(
                        accountRef: accountRef,
                        groupIdHex: groupIdHex,
                        messageId: nil,
                        after: nil,
                        limit: 100
                    )
                }
                guard !Task.isCancelled, !isStopped, reportsGeneration == repGen else { return }
                reports = page.reports
                nextReportCursor = page.nextCursor
            } else if reportsGeneration == repGen {
                reports = []
                nextReportCursor = nil
            }
            if reportsGeneration == repGen {
                error = nil
            }
        } catch is CancellationError {
            return
        } catch {
            guard !isStopped, reportsGeneration == repGen else { return }
            self.error = UserFacingError.message(for: error)
        }
    }

    @discardableResult
    func report(messageID: String, reason: ReportReasonFfi, explanation: String) async throws -> SendSummaryFfi {
        try await runtime.reportMessage(
            accountRef: accountRef,
            groupIdHex: groupIdHex,
            messageId: messageID,
            reason: reason,
            explanation: explanation
        )
    }

    func dismiss(reportIDs: [String], explanation: String) async throws {
        guard canModerate, !reportIDs.isEmpty, !isModerating else { return }
        isModerating = true
        defer { isModerating = false }
        do {
            _ = try await runtime.dismissReports(
                accountRef: accountRef,
                groupIdHex: groupIdHex,
                reportIds: reportIDs,
                explanation: explanation
            )
            reports.removeAll { reportIDs.contains($0.reportIdHex) }
            error = nil
        } catch {
            self.error = UserFacingError.message(for: error)
            throw error
        }
    }

    func loadMoreReports() async {
        guard canModerate, let cursor = nextReportCursor, !isLoadingReports else { return }
        isLoadingReports = true
        defer { isLoadingReports = false }
        do {
            let page = try await FFIExecutor.run { [runtime, accountRef, groupIdHex] in
                try runtime.contentReports(
                    accountRef: accountRef,
                    groupIdHex: groupIdHex,
                    messageId: nil,
                    after: cursor,
                    limit: 100
                )
            }
            let existing = Set(reports.map(\.reportIdHex))
            reports.append(contentsOf: page.reports.filter { !existing.contains($0.reportIdHex) })
            nextReportCursor = page.nextCursor
            error = nil
        } catch is CancellationError {
            return
        } catch {
            self.error = UserFacingError.message(for: error)
        }
    }

    func confirm(_ invitation: GroupRejoinInvitationFfi) async throws {
        guard containsDisplayed(invitation) else { throw GroupSafetyError.staleInvitation }
        isApplyingRecoveryDecision = true
        defer { isApplyingRecoveryDecision = false }
        do {
            let updated = try await serializedRecovery {
                guard !isStopped else { throw CancellationError() }
                guard containsDisplayed(invitation) else { throw GroupSafetyError.staleInvitation }
                return try await runtime.confirmGroupRejoin(
                    accountRef: accountRef,
                    welcomeIdHex: invitation.welcomeIdHex,
                    localStateToken: invitation.localStateToken
                )
            }
            guard !Task.isCancelled, !isStopped else { return }
            applyRecovery(updated)
            error = nil
        } catch {
            await load(canModerate: canModerate)
            throw error
        }
    }

    func decline(_ invitation: GroupRejoinInvitationFfi) async throws {
        guard containsDisplayed(invitation) else { throw GroupSafetyError.staleInvitation }
        isApplyingRecoveryDecision = true
        defer { isApplyingRecoveryDecision = false }
        do {
            let refreshed: GroupRecoveryStatusFfi? = try await serializedRecovery {
                guard !isStopped else { throw CancellationError() }
                guard containsDisplayed(invitation) else { throw GroupSafetyError.staleInvitation }
                try await runtime.declineGroupRejoin(accountRef: accountRef, welcomeIdHex: invitation.welcomeIdHex)
                guard !Task.isCancelled, !isStopped else { return nil }
                return try? await runtime.groupRecoveryStatus(accountRef: accountRef, groupIdHex: groupIdHex)
            }
            guard !Task.isCancelled, !isStopped else { return }
            if let refreshed {
                applyRecovery(refreshed)
            } else {
                recovery?.rejoinInvitations.removeAll { $0.welcomeIdHex == invitation.welcomeIdHex }
            }
            error = nil
        } catch {
            await load(canModerate: canModerate)
            throw error
        }
    }

    @discardableResult
    func forgetLocally() async throws -> Bool {
        guard !isModerating else { return false }
        isModerating = true
        defer { isModerating = false }
        do {
            let forgotten = try await runtime.forgetGroupLocal(accountRef: accountRef, groupIdHex: groupIdHex)
            await chatWasDeleted(groupIdHex)
            error = nil
            return forgotten
        } catch {
            self.error = UserFacingError.message(for: error)
            throw error
        }
    }

    private func containsDisplayed(_ invitation: GroupRejoinInvitationFfi) -> Bool {
        recovery?.rejoinInvitations.contains {
            $0.welcomeIdHex == invitation.welcomeIdHex
                && $0.welcomerAccountIdHex == invitation.welcomerAccountIdHex
                && $0.epoch == invitation.epoch
                && $0.localStateToken == invitation.localStateToken
        } == true
    }
}
