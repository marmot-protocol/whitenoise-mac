import Foundation
import MarmotKit
import Testing

@testable import whitenoise_mac

@MainActor
struct SiblingChatRecoveryTests {
    nonisolated private static func makeStatus(
        state: SiblingChatRecoveryStateFfi,
        confirmedMissingOwnMessageIds: [String] = [],
        deliveryUnverified: Bool = false,
        requiresAdminResync: Bool = false
    ) -> SiblingChatRecoveryStatusFfi {
        SiblingChatRecoveryStatusFfi(
            state: state,
            trigger: .manual,
            startedAt: 100,
            updatedAt: 200,
            confirmedMissingOwnMessageIds: confirmedMissingOwnMessageIds,
            deliveryUnverified: deliveryUnverified,
            requiresAdminResync: requiresAdminResync
        )
    }

    // MARK: - State & refusal mapping

    @Test func everySiblingRecoveryStateMapsToDistinctPlainLanguageCopy() {
        let allStates: [SiblingChatRecoveryStateFfi] = [
            .probing, .granted, .awaitingConfirmation, .awaitingGrantConfirmation,
            .healed, .alreadyConverged, .requiresAdminResync, .noHealthySibling,
            .fallbackNip59, .cancelled, .failed,
        ]
        let presentations = allStates.map { SiblingChatRecoveryPresentation(Self.makeStatus(state: $0)) }
        #expect(Set(presentations.map(\.message)).count == allStates.count)

        let byState = Dictionary(uniqueKeysWithValues: zip(allStates, presentations))
        #expect(byState[.probing]?.isInFlight == true)
        #expect(byState[.probing]?.showsProgress == true)
        #expect(byState[.granted]?.isInFlight == true)
        #expect(byState[.granted]?.showsProgress == true)
        #expect(byState[.awaitingConfirmation]?.isInFlight == true)
        #expect(byState[.awaitingConfirmation]?.showsProgress == false)
        #expect(byState[.awaitingGrantConfirmation]?.isInFlight == true)
        #expect(byState[.awaitingGrantConfirmation]?.showsProgress == false)
        #expect(byState[.awaitingGrantConfirmation]?.awaitsGrantConfirmation == true)
        #expect(byState[.awaitingGrantConfirmation]?.tone == .neutral)
        for state in allStates where state != .awaitingGrantConfirmation {
            #expect(byState[state]?.awaitsGrantConfirmation == false)
        }
        #expect(byState[.fallbackNip59]?.isInFlight == true)
        #expect(byState[.fallbackNip59]?.showsProgress == true)
        #expect(byState[.fallbackNip59]?.tone != .success)
        #expect(byState[.healed]?.tone == .success)
        #expect(byState[.healed]?.isInFlight == false)
        #expect(byState[.alreadyConverged]?.isInFlight == false)
        #expect(byState[.requiresAdminResync]?.tone == .warning)
        #expect(byState[.noHealthySibling]?.tone == .warning)
        #expect(byState[.cancelled]?.tone == .neutral)
        #expect(byState[.cancelled]?.isInFlight == false)
        #expect(byState[.cancelled]?.showsProgress == false)
        #expect(byState[.failed]?.tone == .error)
    }

    @Test func confirmedMissingOwnMessagesSurfaceWarningNoteWithoutResending() {
        let clean = SiblingChatRecoveryPresentation(Self.makeStatus(state: .healed))
        #expect(clean.missingOwnMessagesNote == nil)

        let missing = SiblingChatRecoveryPresentation(
            Self.makeStatus(state: .healed, confirmedMissingOwnMessageIds: ["msg-1", "msg-2"])
        )
        #expect(missing.missingOwnMessagesNote != nil)

        let unverified = SiblingChatRecoveryPresentation(
            Self.makeStatus(state: .awaitingGrantConfirmation, deliveryUnverified: true)
        )
        #expect(unverified.missingOwnMessagesNote != nil)
    }

    @Test func refusalCodesMapToDistinctPlainLanguageMessagesNeverRawText() {
        let knownCodes = [
            "roster_unsupported",
            "not_trusted_device_group",
            "device_group_forbidden",
            "sender_not_tagged",
        ]
        let messages = knownCodes.map {
            SiblingChatRecoveryPresentation.errorMessage(for: MarmotKitError.Refused(code: $0))
        }
        #expect(Set(messages).count == knownCodes.count)
        for (code, message) in zip(knownCodes, messages) {
            #expect(!message.contains(code))
        }

        let unknown = SiblingChatRecoveryPresentation.errorMessage(
            for: MarmotKitError.Refused(code: "unexpected_internal_code")
        )
        #expect(!unknown.contains("unexpected_internal_code"))
        let runtimeError = SiblingChatRecoveryPresentation.errorMessage(
            for: MarmotKitError.Runtime(details: "sensitive raw internal detail")
        )
        #expect(!runtimeError.contains("sensitive raw internal detail"))
    }

    // MARK: - ViewModel behavior

    @Test func requestSiblingChatResyncSendsOncePerTapAndIgnoresOverlappingTaps() async {
        let account = desktopAccount()
        let runtime = FakeMarmotRuntime(accounts: [account])
        runtime.deviceGroupsEnabled = true
        let gate = AsyncFfiGate()
        gate.isEnabled = true
        runtime.requestSiblingChatResyncHandler = { _, groupIdHex in
            await gate.passIfArmed()
            return GroupRecoveryStatusFfi(
                groupIdHex: groupIdHex,
                automaticRecoveryFailed: false,
                pendingReinvites: 0,
                failedReinvites: 0,
                rejoinInvitations: [],
                siblingRecovery: Self.makeStatus(state: .probing)
            )
        }
        let model = GroupSafetyViewModel(
            accountRef: account.label,
            accountIdHex: account.accountIdHex,
            groupIdHex: "group-1",
            runtime: runtime
        )

        let first = Task { await model.requestSiblingChatResync() }
        await gate.waitUntilReached()
        #expect(model.isRequestingSiblingResync)
        #expect(model.isSiblingRepairInFlight)

        // Second tap while first is in flight must be ignored.
        await model.requestSiblingChatResync()
        gate.release()
        await first.value

        #expect(runtime.requestSiblingChatResyncCalls == ["group-1"])
        #expect(model.recovery?.siblingRecovery?.state == .probing)
        #expect(model.isSiblingRepairInFlight)

        // Another tap while MDK reports an active probing episode is also ignored.
        await model.requestSiblingChatResync()
        #expect(runtime.requestSiblingChatResyncCalls == ["group-1"])
    }

    @Test func stopDropsLateSiblingResyncReplyOnAccountSwitch() async {
        let account = desktopAccount()
        let runtime = FakeMarmotRuntime(accounts: [account])
        runtime.deviceGroupsEnabled = true
        let gate = AsyncFfiGate()
        gate.isEnabled = true
        runtime.requestSiblingChatResyncHandler = { _, groupIdHex in
            await gate.passIfArmed()
            return GroupRecoveryStatusFfi(
                groupIdHex: groupIdHex,
                automaticRecoveryFailed: false,
                pendingReinvites: 0,
                failedReinvites: 0,
                rejoinInvitations: [],
                siblingRecovery: Self.makeStatus(state: .healed)
            )
        }
        let model = GroupSafetyViewModel(
            accountRef: account.label,
            accountIdHex: account.accountIdHex,
            groupIdHex: "group-1",
            runtime: runtime
        )

        let request = Task { await model.requestSiblingChatResync() }
        await gate.waitUntilReached()
        model.stop()
        gate.release()
        await request.value

        #expect(model.recovery == nil)
        #expect(model.siblingResyncError == nil)
    }

    @Test func groupStateUpdatedRefreshesSiblingRecoveryStatus() async {
        let account = desktopAccount()
        let runtime = FakeMarmotRuntime(accounts: [account])
        runtime.deviceGroupsEnabled = true
        runtime.groupRecoveryStatuses["group-1"] = GroupRecoveryStatusFfi(
            groupIdHex: "group-1",
            automaticRecoveryFailed: false,
            pendingReinvites: 0,
            failedReinvites: 0,
            rejoinInvitations: [],
            siblingRecovery: Self.makeStatus(state: .probing)
        )
        let model = GroupSafetyViewModel(
            accountRef: account.label,
            accountIdHex: account.accountIdHex,
            groupIdHex: "group-1",
            runtime: runtime
        )
        await model.load(canModerate: false)
        #expect(model.recovery?.siblingRecovery?.state == .probing)

        let observeTask = Task { await model.observeRecoveryEvents() }
        await Task.yield()

        // Events for another group or another account must be ignored.
        runtime.groupRecoveryStatuses["group-1"] = GroupRecoveryStatusFfi(
            groupIdHex: "group-1",
            automaticRecoveryFailed: false,
            pendingReinvites: 0,
            failedReinvites: 0,
            rejoinInvitations: [],
            siblingRecovery: Self.makeStatus(state: .healed)
        )
        runtime.eventHub.emit(
            .groupStateUpdated(
                accountIdHex: account.accountIdHex,
                accountLabel: account.label,
                groupIdHex: "other-group"
            )
        )
        runtime.eventHub.emit(
            .groupStateUpdated(
                accountIdHex: "other-account-hex",
                accountLabel: "other",
                groupIdHex: "group-1"
            )
        )
        try? await Task.sleep(for: .milliseconds(30))
        #expect(model.recovery?.siblingRecovery?.state == .probing)

        runtime.groupRecoveryStatuses["group-1"] = GroupRecoveryStatusFfi(
            groupIdHex: "group-1",
            automaticRecoveryFailed: false,
            pendingReinvites: 0,
            failedReinvites: 0,
            rejoinInvitations: [
                GroupRejoinInvitationFfi(
                    welcomeIdHex: "welcome-1",
                    welcomerAccountIdHex: account.accountIdHex,
                    epoch: 12,
                    localStateToken: "token-1"
                )
            ],
            siblingRecovery: Self.makeStatus(state: .awaitingConfirmation)
        )
        runtime.eventHub.emit(
            .groupStateUpdated(
                accountIdHex: account.accountIdHex,
                accountLabel: account.label,
                groupIdHex: "group-1"
            )
        )

        for _ in 0..<50 where model.recovery?.siblingRecovery?.state != .awaitingConfirmation {
            try? await Task.sleep(for: .milliseconds(10))
        }
        observeTask.cancel()
        await observeTask.value

        #expect(model.recovery?.siblingRecovery?.state == .awaitingConfirmation)
        #expect(model.recovery?.rejoinInvitations.map(\.welcomeIdHex) == ["welcome-1"])
    }

    @Test func concurrentGroupStateUpdatedDoesNotDropAdminReports() async {
        let account = desktopAccount()
        let runtime = FakeMarmotRuntime(accounts: [account])
        runtime.deviceGroupsEnabled = true
        let report = ContentReportFfi(
            reportIdHex: "report-1",
            messageIdHex: "msg-1",
            messageAuthor: "author",
            reporter: account.accountIdHex,
            reason: .spam,
            explanation: "spam",
            reportedAt: 100,
            dismissed: false
        )
        let gate = BlockingFfiGate()
        gate.isEnabled = true
        defer { gate.release() }
        runtime.contentReportsHandler = {
            gate.passIfArmed()
            return ContentReportPageFfi(reports: [report], nextCursor: nil)
        }
        let model = GroupSafetyViewModel(
            accountRef: account.label,
            accountIdHex: account.accountIdHex,
            groupIdHex: "group-1",
            runtime: runtime
        )

        let loadTask = Task { await model.load(canModerate: true) }
        for _ in 0..<200 where !gate.didReach {
            try? await Task.sleep(for: .milliseconds(5))
        }
        #expect(gate.didReach)
        // A concurrent recovery refresh while `contentReports` is in flight must not drop reports.
        await model.refreshRecovery()
        gate.release()
        await loadTask.value

        #expect(model.reports.map(\.reportIdHex) == ["report-1"])
        #expect(model.error == nil)
    }

    @Test func concurrentGroupStateUpdatedDoesNotDropRefusedResyncOrValidResult() async {
        let account = desktopAccount()
        let runtime = FakeMarmotRuntime(accounts: [account])
        runtime.deviceGroupsEnabled = true
        let gate = AsyncFfiGate()
        gate.isEnabled = true
        runtime.requestSiblingChatResyncHandler = { _, _ in
            await gate.passIfArmed()
            throw MarmotKitError.Refused(code: "sender_not_tagged")
        }
        let model = GroupSafetyViewModel(
            accountRef: account.label,
            accountIdHex: account.accountIdHex,
            groupIdHex: "group-1",
            runtime: runtime
        )

        let resyncTask = Task { await model.requestSiblingChatResync() }
        await gate.waitUntilReached()
        let refreshTask = Task { await model.refreshRecovery() }
        gate.release()
        await resyncTask.value
        await refreshTask.value

        #expect(
            model.siblingResyncError
                == SiblingChatRecoveryPresentation.refusalMessage(forCode: "sender_not_tagged")
        )

        // A failed concurrent refresh during a succeeding resync must not drop the valid reply.
        let gate2 = AsyncFfiGate()
        gate2.isEnabled = true
        runtime.groupRecoveryStatusError = MarmotKitError.Runtime(details: "transient")
        runtime.requestSiblingChatResyncHandler = { _, groupIdHex in
            await gate2.passIfArmed()
            return GroupRecoveryStatusFfi(
                groupIdHex: groupIdHex,
                automaticRecoveryFailed: false,
                pendingReinvites: 0,
                failedReinvites: 0,
                rejoinInvitations: [],
                siblingRecovery: Self.makeStatus(state: .probing)
            )
        }
        let resyncTask2 = Task { await model.requestSiblingChatResync() }
        await gate2.waitUntilReached()
        let refreshTask2 = Task { await model.refreshRecovery() }
        gate2.release()
        await resyncTask2.value
        await refreshTask2.value

        #expect(model.recovery?.siblingRecovery?.state == .probing)
        #expect(model.siblingResyncError == nil)
    }

    @Test func concurrentRefreshDuringSiblingResyncDoesNotDropNewerRepairResult() async {
        let account = desktopAccount()
        let runtime = FakeMarmotRuntime(accounts: [account])
        runtime.deviceGroupsEnabled = true
        let oldHealed = GroupRecoveryStatusFfi(
            groupIdHex: "group-1",
            automaticRecoveryFailed: false,
            pendingReinvites: 0,
            failedReinvites: 0,
            rejoinInvitations: [],
            siblingRecovery: Self.makeStatus(state: .healed)
        )
        runtime.groupRecoveryStatuses["group-1"] = oldHealed
        let gate = AsyncFfiGate()
        gate.isEnabled = true
        runtime.requestSiblingChatResyncHandler = { _, groupIdHex in
            await gate.passIfArmed()
            return GroupRecoveryStatusFfi(
                groupIdHex: groupIdHex,
                automaticRecoveryFailed: false,
                pendingReinvites: 0,
                failedReinvites: 0,
                rejoinInvitations: [],
                siblingRecovery: Self.makeStatus(state: .probing)
            )
        }
        let model = GroupSafetyViewModel(
            accountRef: account.label,
            accountIdHex: account.accountIdHex,
            groupIdHex: "group-1",
            runtime: runtime
        )
        await model.load(canModerate: false)
        #expect(model.recovery?.siblingRecovery?.state == .healed)

        // Start a new repair, then change the fake's stored status and trigger a concurrent
        // refresh while the repair is gated. Because recovery calls are serialized, the refresh
        // must wait until the repair finishes instead of applying `.noHealthySibling` early.
        let resyncTask = Task { await model.requestSiblingChatResync() }
        await gate.waitUntilReached()
        runtime.groupRecoveryStatuses["group-1"] = GroupRecoveryStatusFfi(
            groupIdHex: "group-1",
            automaticRecoveryFailed: false,
            pendingReinvites: 0,
            failedReinvites: 0,
            rejoinInvitations: [],
            siblingRecovery: Self.makeStatus(state: .noHealthySibling)
        )
        let refreshTask = Task { await model.refreshRecovery() }
        try? await Task.sleep(for: .milliseconds(20))
        #expect(model.recovery?.siblingRecovery?.state == .healed)
        gate.release()
        await resyncTask.value
        await refreshTask.value

        #expect(model.recovery?.siblingRecovery?.state == .probing)
    }

    @Test func queuedRejoinDecisionRejectsInvitationChangedWhileWaiting() async {
        let account = desktopAccount()
        let runtime = FakeMarmotRuntime(accounts: [account])
        runtime.deviceGroupsEnabled = true
        let oldInvitation = GroupRejoinInvitationFfi(
            welcomeIdHex: "welcome-1",
            welcomerAccountIdHex: account.accountIdHex,
            epoch: 9,
            localStateToken: "token-old"
        )
        let updatedInvitation = GroupRejoinInvitationFfi(
            welcomeIdHex: "welcome-1",
            welcomerAccountIdHex: account.accountIdHex,
            epoch: 9,
            localStateToken: "token-new"
        )
        runtime.groupRecoveryStatuses["group-1"] = GroupRecoveryStatusFfi(
            groupIdHex: "group-1",
            automaticRecoveryFailed: false,
            pendingReinvites: 0,
            failedReinvites: 0,
            rejoinInvitations: [oldInvitation]
        )
        let gate = AsyncFfiGate()
        gate.isEnabled = true
        runtime.requestSiblingChatResyncHandler = { _, groupIdHex in
            await gate.passIfArmed()
            return GroupRecoveryStatusFfi(
                groupIdHex: groupIdHex,
                automaticRecoveryFailed: false,
                pendingReinvites: 0,
                failedReinvites: 0,
                rejoinInvitations: [updatedInvitation],
                siblingRecovery: Self.makeStatus(state: .awaitingConfirmation)
            )
        }
        let model = GroupSafetyViewModel(
            accountRef: account.label,
            accountIdHex: account.accountIdHex,
            groupIdHex: "group-1",
            runtime: runtime
        )
        await model.load(canModerate: false)

        // Hold the recovery queue with a repair that replaces the invitation's token, then queue
        // a decline for the old invitation while the repair is still in flight.
        let resyncTask = Task { await model.requestSiblingChatResync() }
        await gate.waitUntilReached()
        let declineTask = Task {
            await #expect(throws: GroupSafetyError.staleInvitation) {
                try await model.decline(oldInvitation)
            }
        }
        try? await Task.sleep(for: .milliseconds(20))
        gate.release()
        await resyncTask.value
        await declineTask.value

        #expect(model.recovery?.rejoinInvitations == [updatedInvitation])
    }

    @Test func failedReportsReadAfterSuccessfulRecoveryPreservesError() async {
        let account = desktopAccount()
        let runtime = FakeMarmotRuntime(accounts: [account])
        runtime.deviceGroupsEnabled = true
        runtime.contentReportsError = MarmotKitError.Runtime(details: "reports unavailable")
        let model = GroupSafetyViewModel(
            accountRef: account.label,
            accountIdHex: account.accountIdHex,
            groupIdHex: "group-1",
            runtime: runtime
        )

        await model.load(canModerate: true)

        #expect(model.recovery != nil)
        #expect(model.error != nil)
    }

    @Test func accountScopeTeardownAndReleaseConversationStopSafetyModel() async {
        let account = desktopAccount()
        let runtime = FakeMarmotRuntime(accounts: [account])
        runtime.deviceGroupsEnabled = true
        let gate = AsyncFfiGate()
        gate.isEnabled = true
        runtime.requestSiblingChatResyncHandler = { _, groupIdHex in
            await gate.passIfArmed()
            return GroupRecoveryStatusFfi(
                groupIdHex: groupIdHex,
                automaticRecoveryFailed: false,
                pendingReinvites: 0,
                failedReinvites: 0,
                rejoinInvitations: [],
                siblingRecovery: Self.makeStatus(state: .healed)
            )
        }
        let scope = AccountScope(
            account: AccountItem(summary: account),
            runtime: runtime
        )
        _ = scope.selectConversation(groupIdHex: "group-1")
        let model = scope.safetyModel(groupIdHex: "group-1")
        let task = Task { await model.requestSiblingChatResync() }
        await gate.waitUntilReached()

        scope.releaseConversation(groupIdHex: "group-1")
        gate.release()
        await task.value
        #expect(model.recovery == nil)

        // A subsequent lookup after release returns a fresh safety model, which `cancelAll()` stops.
        let gate2 = AsyncFfiGate()
        gate2.isEnabled = true
        runtime.requestSiblingChatResyncHandler = { _, groupIdHex in
            await gate2.passIfArmed()
            return GroupRecoveryStatusFfi(
                groupIdHex: groupIdHex,
                automaticRecoveryFailed: false,
                pendingReinvites: 0,
                failedReinvites: 0,
                rejoinInvitations: [],
                siblingRecovery: Self.makeStatus(state: .healed)
            )
        }
        let freshModel = scope.safetyModel(groupIdHex: "group-1")
        #expect(freshModel !== model)
        let task2 = Task { await freshModel.requestSiblingChatResync() }
        await gate2.waitUntilReached()
        await scope.cancelAll()
        gate2.release()
        await task2.value
        #expect(freshModel.recovery == nil)
    }

    @Test func decliningRejoinInvitationRefreshesRecoveryAndNewSiblingStatusClearsError() async throws {
        let account = desktopAccount()
        let runtime = FakeMarmotRuntime(accounts: [account])
        runtime.deviceGroupsEnabled = true
        let invitation = GroupRejoinInvitationFfi(
            welcomeIdHex: "welcome-1",
            welcomerAccountIdHex: account.accountIdHex,
            epoch: 9,
            localStateToken: "tok-1"
        )
        runtime.groupRecoveryStatuses["group-1"] = GroupRecoveryStatusFfi(
            groupIdHex: "group-1",
            automaticRecoveryFailed: false,
            pendingReinvites: 0,
            failedReinvites: 0,
            rejoinInvitations: [invitation],
            siblingRecovery: Self.makeStatus(state: .awaitingConfirmation)
        )
        let model = GroupSafetyViewModel(
            accountRef: account.label,
            accountIdHex: account.accountIdHex,
            groupIdHex: "group-1",
            runtime: runtime
        )
        await model.load(canModerate: false)

        // Update fake status to reflect MDK clearing awaitingConfirmation after decline.
        runtime.groupRecoveryStatuses["group-1"] = GroupRecoveryStatusFfi(
            groupIdHex: "group-1",
            automaticRecoveryFailed: false,
            pendingReinvites: 0,
            failedReinvites: 0,
            rejoinInvitations: [],
            siblingRecovery: Self.makeStatus(state: .failed)
        )
        try await model.decline(invitation)
        #expect(model.recovery?.rejoinInvitations.isEmpty == true)
        #expect(model.recovery?.siblingRecovery?.state == .failed)

        // A refusal error followed by an unchanged previous episode must keep the refusal visible.
        runtime.requestSiblingChatResyncError = MarmotKitError.Refused(code: "sender_not_tagged")
        await model.requestSiblingChatResync()
        let refusal = SiblingChatRecoveryPresentation.refusalMessage(forCode: "sender_not_tagged")
        #expect(model.siblingResyncError == refusal)
        await model.refreshRecovery()
        #expect(model.siblingResyncError == refusal)

        // Once a newer sibling status arrives, the stale refusal clears.
        runtime.groupRecoveryStatuses["group-1"] = GroupRecoveryStatusFfi(
            groupIdHex: "group-1",
            automaticRecoveryFailed: false,
            pendingReinvites: 0,
            failedReinvites: 0,
            rejoinInvitations: [],
            siblingRecovery: Self.makeStatus(state: .healed)
        )
        await model.refreshRecovery()
        #expect(model.recovery?.siblingRecovery?.state == .healed)
        #expect(model.siblingResyncError == nil)
    }

    @Test func refusedSiblingResyncRecordsMappedError() async {
        let account = desktopAccount()
        let runtime = FakeMarmotRuntime(accounts: [account])
        runtime.deviceGroupsEnabled = true
        runtime.requestSiblingChatResyncError = MarmotKitError.Refused(code: "not_trusted_device_group")
        let model = GroupSafetyViewModel(
            accountRef: account.label,
            accountIdHex: account.accountIdHex,
            groupIdHex: "group-1",
            runtime: runtime
        )

        await model.requestSiblingChatResync()

        #expect(
            model.siblingResyncError
                == SiblingChatRecoveryPresentation.refusalMessage(forCode: "not_trusted_device_group")
        )
    }

    @Test func repairIsHiddenWhenDeviceGroupsDisabled() async {
        let account = desktopAccount()
        let runtime = FakeMarmotRuntime(accounts: [account])
        runtime.deviceGroupsEnabled = false
        let model = GroupSafetyViewModel(
            accountRef: account.label,
            accountIdHex: account.accountIdHex,
            groupIdHex: "group-1",
            runtime: runtime
        )

        #expect(!model.canRepairFromAnotherDevice)
        await model.requestSiblingChatResync()
        #expect(runtime.requestSiblingChatResyncCalls.isEmpty)
    }

    @Test func confirmSiblingChatResyncSendsOnceAppliesGrantedStatusAndIgnoresOverlappingTaps() async {
        let account = desktopAccount()
        let runtime = FakeMarmotRuntime(accounts: [account])
        runtime.deviceGroupsEnabled = true
        runtime.groupRecoveryStatuses["group-1"] = GroupRecoveryStatusFfi(
            groupIdHex: "group-1",
            automaticRecoveryFailed: false,
            pendingReinvites: 0,
            failedReinvites: 0,
            rejoinInvitations: [],
            siblingRecovery: Self.makeStatus(state: .awaitingGrantConfirmation, deliveryUnverified: true)
        )
        let gate = AsyncFfiGate()
        gate.isEnabled = true
        runtime.confirmSiblingChatResyncHandler = { _, groupIdHex in
            await gate.passIfArmed()
            return GroupRecoveryStatusFfi(
                groupIdHex: groupIdHex,
                automaticRecoveryFailed: false,
                pendingReinvites: 0,
                failedReinvites: 0,
                rejoinInvitations: [],
                siblingRecovery: Self.makeStatus(state: .granted)
            )
        }
        let model = GroupSafetyViewModel(
            accountRef: account.label,
            accountIdHex: account.accountIdHex,
            groupIdHex: "group-1",
            runtime: runtime
        )

        await model.refreshRecovery()
        #expect(model.showsSiblingGrantConfirmationActions)

        let first = Task { await model.confirmSiblingChatResync() }
        await gate.waitUntilReached()
        #expect(model.isApplyingSiblingDecision)

        // Overlapping confirm or cancel taps are ignored while in flight.
        await model.confirmSiblingChatResync()
        await model.cancelSiblingChatResync()
        #expect(runtime.confirmSiblingChatResyncCalls == ["group-1"])
        #expect(runtime.cancelSiblingChatResyncCalls.isEmpty)

        gate.release()
        await first.value

        #expect(!model.isApplyingSiblingDecision)
        #expect(model.recovery?.siblingRecovery?.state == .granted)
        #expect(!model.showsSiblingGrantConfirmationActions)
        #expect(model.siblingResyncError == nil)

        // Once no longer awaiting grant confirmation, repeat calls are no-ops.
        await model.confirmSiblingChatResync()
        #expect(runtime.confirmSiblingChatResyncCalls == ["group-1"])
    }

    @Test func cancelSiblingChatResyncAppliesCancelledStatusAndReenablesRepair() async {
        let account = desktopAccount()
        let runtime = FakeMarmotRuntime(accounts: [account])
        runtime.deviceGroupsEnabled = true
        runtime.groupRecoveryStatuses["group-1"] = GroupRecoveryStatusFfi(
            groupIdHex: "group-1",
            automaticRecoveryFailed: false,
            pendingReinvites: 0,
            failedReinvites: 0,
            rejoinInvitations: [],
            siblingRecovery: Self.makeStatus(state: .awaitingGrantConfirmation)
        )
        let model = GroupSafetyViewModel(
            accountRef: account.label,
            accountIdHex: account.accountIdHex,
            groupIdHex: "group-1",
            runtime: runtime
        )

        await model.refreshRecovery()
        #expect(model.showsSiblingGrantConfirmationActions)
        #expect(model.isSiblingRepairInFlight)

        await model.cancelSiblingChatResync()

        #expect(runtime.cancelSiblingChatResyncCalls == ["group-1"])
        #expect(model.recovery?.siblingRecovery?.state == .cancelled)
        #expect(!model.showsSiblingGrantConfirmationActions)
        #expect(!model.isSiblingRepairInFlight)
        #expect(model.siblingResyncError == nil)
    }

    @Test func failedConfirmOrCancelLeavesGrantConfirmationActionsAvailable() async {
        let account = desktopAccount()
        let runtime = FakeMarmotRuntime(accounts: [account])
        runtime.deviceGroupsEnabled = true
        runtime.groupRecoveryStatuses["group-1"] = GroupRecoveryStatusFfi(
            groupIdHex: "group-1",
            automaticRecoveryFailed: false,
            pendingReinvites: 0,
            failedReinvites: 0,
            rejoinInvitations: [],
            siblingRecovery: Self.makeStatus(state: .awaitingGrantConfirmation)
        )
        let model = GroupSafetyViewModel(
            accountRef: account.label,
            accountIdHex: account.accountIdHex,
            groupIdHex: "group-1",
            runtime: runtime
        )
        await model.refreshRecovery()

        runtime.confirmSiblingChatResyncError = MarmotKitError.Runtime(details: "transient relay error")
        await model.confirmSiblingChatResync()
        #expect(model.showsSiblingGrantConfirmationActions)
        #expect(!model.isApplyingSiblingDecision)
        #expect(
            model.siblingResyncError
                == L10n.string("Couldn't confirm repair from another device. Try again.")
        )

        runtime.cancelSiblingChatResyncError = MarmotKitError.Runtime(details: "transient relay error")
        await model.cancelSiblingChatResync()
        #expect(model.showsSiblingGrantConfirmationActions)
        #expect(!model.isApplyingSiblingDecision)
        #expect(
            model.siblingResyncError
                == L10n.string("Couldn't cancel repair from another device. Try again.")
        )

        runtime.cancelSiblingChatResyncError = MarmotKitError.Refused(code: "sender_not_tagged")
        await model.cancelSiblingChatResync()
        #expect(model.showsSiblingGrantConfirmationActions)
        #expect(!model.isApplyingSiblingDecision)
        #expect(
            model.siblingResyncError
                == SiblingChatRecoveryPresentation.refusalMessage(forCode: "sender_not_tagged")
        )
    }

    @Test func queuedSiblingGrantDecisionAbortsWhenOfferChangesDuringRefresh() async {
        let account = desktopAccount()
        let runtime = FakeMarmotRuntime(accounts: [account])
        runtime.deviceGroupsEnabled = true
        runtime.groupRecoveryStatuses["group-1"] = GroupRecoveryStatusFfi(
            groupIdHex: "group-1",
            automaticRecoveryFailed: false,
            pendingReinvites: 0,
            failedReinvites: 0,
            rejoinInvitations: [],
            siblingRecovery: Self.makeStatus(state: .awaitingGrantConfirmation, deliveryUnverified: false)
        )
        let model = GroupSafetyViewModel(
            accountRef: account.label,
            accountIdHex: account.accountIdHex,
            groupIdHex: "group-1",
            runtime: runtime
        )
        await model.refreshRecovery()
        #expect(model.showsSiblingGrantConfirmationActions)

        // Start a gated refresh that will flip deliveryUnverified to true before confirm runs.
        let gate = AsyncFfiGate()
        gate.isEnabled = true
        runtime.groupRecoveryStatusHandler = { _, groupIdHex in
            await gate.passIfArmed()
            return GroupRecoveryStatusFfi(
                groupIdHex: groupIdHex,
                automaticRecoveryFailed: false,
                pendingReinvites: 0,
                failedReinvites: 0,
                rejoinInvitations: [],
                siblingRecovery: Self.makeStatus(state: .awaitingGrantConfirmation, deliveryUnverified: true)
            )
        }
        let refreshTask = Task { await model.refreshRecovery() }
        await gate.waitUntilReached()

        let confirmTask = Task { await model.confirmSiblingChatResync() }
        // Let confirmTask queue behind refreshTask in serializedRecovery.
        try? await Task.sleep(for: .milliseconds(20))
        gate.release()
        await refreshTask.value
        await confirmTask.value

        #expect(runtime.confirmSiblingChatResyncCalls.isEmpty)
        #expect(model.recovery?.siblingRecovery?.deliveryUnverified == true)
        #expect(model.showsSiblingGrantConfirmationActions)
        #expect(!model.isApplyingSiblingDecision)
    }

    @Test func stopDropsLateSiblingGrantDecisionReplyOnAccountSwitch() async {
        let account = desktopAccount()
        let runtime = FakeMarmotRuntime(accounts: [account])
        runtime.deviceGroupsEnabled = true
        runtime.groupRecoveryStatuses["group-1"] = GroupRecoveryStatusFfi(
            groupIdHex: "group-1",
            automaticRecoveryFailed: false,
            pendingReinvites: 0,
            failedReinvites: 0,
            rejoinInvitations: [],
            siblingRecovery: Self.makeStatus(state: .awaitingGrantConfirmation)
        )
        let gate = AsyncFfiGate()
        gate.isEnabled = true
        runtime.confirmSiblingChatResyncHandler = { _, groupIdHex in
            await gate.passIfArmed()
            return GroupRecoveryStatusFfi(
                groupIdHex: groupIdHex,
                automaticRecoveryFailed: false,
                pendingReinvites: 0,
                failedReinvites: 0,
                rejoinInvitations: [],
                siblingRecovery: Self.makeStatus(state: .granted)
            )
        }
        let model = GroupSafetyViewModel(
            accountRef: account.label,
            accountIdHex: account.accountIdHex,
            groupIdHex: "group-1",
            runtime: runtime
        )
        await model.refreshRecovery()

        let task = Task { await model.confirmSiblingChatResync() }
        await gate.waitUntilReached()
        model.stop()
        gate.release()
        await task.value

        #expect(model.recovery?.siblingRecovery?.state == .awaitingGrantConfirmation)
        #expect(model.siblingResyncError == nil)
    }
}
