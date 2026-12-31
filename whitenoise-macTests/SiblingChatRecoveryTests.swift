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
            .probing, .granted, .awaitingConfirmation, .healed, .alreadyConverged,
            .requiresAdminResync, .noHealthySibling, .fallbackNip59, .failed,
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
        #expect(byState[.fallbackNip59]?.isInFlight == true)
        #expect(byState[.fallbackNip59]?.showsProgress == true)
        #expect(byState[.fallbackNip59]?.tone != .success)
        #expect(byState[.healed]?.tone == .success)
        #expect(byState[.healed]?.isInFlight == false)
        #expect(byState[.alreadyConverged]?.isInFlight == false)
        #expect(byState[.requiresAdminResync]?.tone == .warning)
        #expect(byState[.noHealthySibling]?.tone == .warning)
        #expect(byState[.failed]?.tone == .error)
    }

    @Test func confirmedMissingOwnMessagesSurfaceWarningNoteWithoutResending() {
        let clean = SiblingChatRecoveryPresentation(Self.makeStatus(state: .healed))
        #expect(clean.missingOwnMessagesNote == nil)

        let missing = SiblingChatRecoveryPresentation(
            Self.makeStatus(state: .healed, confirmedMissingOwnMessageIds: ["msg-1", "msg-2"])
        )
        #expect(missing.missingOwnMessagesNote != nil)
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

        model.startObservingRecovery()
        await Task.yield()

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
        model.stop()

        #expect(model.recovery?.siblingRecovery?.state == .awaitingConfirmation)
        #expect(model.recovery?.rejoinInvitations.map(\.welcomeIdHex) == ["welcome-1"])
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
}
