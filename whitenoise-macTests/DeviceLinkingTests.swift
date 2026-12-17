import Foundation
import MarmotKit
import Observation
import Testing
import os

@testable import whitenoise_mac

/// Deterministic `DeviceOwnerAuthenticating` fake so unit tests never trigger macOS Touch ID /
/// password dialogs and can exercise success, cancellation, and error paths.
nonisolated final class FakeDeviceOwnerAuthenticator: DeviceOwnerAuthenticating, @unchecked Sendable {
    private let state = OSAllocatedUnfairLock<
        (result: DeviceOwnerAuthenticationResult, requestedReasons: [String])
    >(initialState: (.authenticated, []))
    let gate = AsyncFfiGate()

    init(result: DeviceOwnerAuthenticationResult = .authenticated) {
        self.result = result
    }

    var result: DeviceOwnerAuthenticationResult {
        get { state.withLock(\.result) }
        set { state.withLock { $0.result = newValue } }
    }

    var requestedReasons: [String] {
        state.withLock(\.requestedReasons)
    }

    func authenticate(localizedReason: String) async -> DeviceOwnerAuthenticationResult {
        state.withLock { $0.requestedReasons.append(localizedReason) }
        await gate.passIfArmed()
        return state.withLock(\.result)
    }
}

/// Deterministic `Sendable` clock for 1-hour repeated-request and 72-hour newly-linked-device tests.
nonisolated final class MutableTestClock: @unchecked Sendable {
    private let current: OSAllocatedUnfairLock<Date>

    init(_ initial: Date = Date(timeIntervalSince1970: 1_760_000_000)) {
        self.current = OSAllocatedUnfairLock(initialState: initial)
    }

    var now: Date {
        get { current.withLock { $0 } }
        set { current.withLock { $0 = newValue } }
    }

    func advance(by seconds: TimeInterval) {
        current.withLock { $0 = $0.addingTimeInterval(seconds) }
    }
}

/// Device linking over MDK's device groups: the account's model mirrors MDK's reads,
/// re-reads them on the events MDK names, surfaces incoming requests without opening sheets on
/// their own, enforces pre-emoji confirmation + owner authentication + anti-tapjacking delay, and
/// routes the user's answers back. Linking is inert unless the runtime opened with device groups.
@MainActor
struct DeviceLinkingTests: WorkspaceTestSupport {
    private static let account = AccountItem.samples[0]
    private static let code = [DeviceLinkEmojiFfi(emoji: "🐶", description: "dog")]

    private func makeRuntime(enabled: Bool = true) -> FakeMarmotRuntime {
        let runtime = FakeMarmotRuntime(accounts: [])
        runtime.deviceGroupsEnabled = enabled
        return runtime
    }

    private func makeModel(
        _ runtime: FakeMarmotRuntime,
        requestLedger: DeviceLinkRequestLedger? = nil,
        authenticator: any DeviceOwnerAuthenticating = FakeDeviceOwnerAuthenticator(result: .authenticated),
        clock: MutableTestClock = MutableTestClock(),
        linkApprovalDelay: @escaping @Sendable () async throws -> Void = {}
    ) -> DeviceLinkingViewModel {
        DeviceLinkingViewModel(
            accountRef: Self.account.accountRef,
            accountIdHex: Self.account.accountIdHex,
            runtime: runtime,
            requestLedger: requestLedger ?? DeviceLinkRequestLedger(defaults: EphemeralUserDefaults()),
            ownerAuthenticator: authenticator,
            now: { clock.now },
            linkApprovalDelay: linkApprovalDelay
        )
    }

    private static func prompt(
        _ id: String,
        _ state: DeviceLinkPromptStateFfi,
        slotIdHex: String? = nil,
        requestedAt: UInt64 = 1_700_000_000
    ) -> DeviceLinkPromptFfi {
        DeviceLinkPromptFfi(promptId: id, slotIdHex: slotIdHex, requestedAt: requestedAt, state: state)
    }

    private static func snapshot(prompts: [DeviceLinkPromptFfi] = []) -> DeviceLinkSnapshotFfi {
        DeviceLinkSnapshotFfi(newDevice: nil, prompts: prompts, moves: [], deviceGroupStalled: false)
    }

    static func makeDevice(_ slot: Character, thisDevice: Bool = false) -> LinkedDeviceFfi {
        device(slot, thisDevice: thisDevice)
    }

    private static func device(_ slot: Character, thisDevice: Bool = false) -> LinkedDeviceFfi {
        LinkedDeviceFfi(
            slotIdHex: String(repeating: slot, count: 64), isThisDevice: thisDevice, label: "", client: "",
            platform: "", linkedAt: 0, linkedBySlotIdHex: nil, status: .active, addToAllChats: true,
            bringHistory: true, keepWhileInactive: false, lastActiveAt: nil, inactive: false, removalPending: false)
    }

    // MARK: Availability

    @Test func withoutDeviceGroupsTheModelReadsAndSendsNothing() async {
        let runtime = makeRuntime(enabled: false)
        let model = makeModel(runtime)

        model.start()
        await model.startLink()
        await model.refreshAll()

        #expect(!model.isAvailable)
        #expect(runtime.deviceLinking.snapshotReadCount == 0)
        #expect(runtime.deviceLinking.deviceReadCount == 0)
        #expect(runtime.eventHub.subscriberCount == 0)
        #expect(runtime.deviceLinking.snapshot.newDevice == nil)
    }

    // MARK: Reads and events

    @Test func startingReadsEveryPart() async {
        let runtime = makeRuntime()
        runtime.deviceLinking.devices = [Self.device("a", thisDevice: true), Self.device("b")]
        runtime.deviceLinking.keyPackageRefreshOverdue = true
        runtime.deviceLinking.chatsClosedToLinkedDevices = [
            ChatClosedToLinkedDevicesFfi(groupIdHex: "g1", reason: .accountDevicesOff, activation: .eligible),
            ChatClosedToLinkedDevicesFfi(groupIdHex: "g2", reason: .chatRelays, activation: .alreadyEnabled),
            ChatClosedToLinkedDevicesFfi(groupIdHex: "g3", reason: .deviceLimitReached, activation: .alreadyEnabled),
        ]
        let model = makeModel(runtime)

        model.start()
        defer { model.stop() }
        await Self.waitUntil { model.devices.count == 2 && model.keyPackageRefreshOverdue }

        #expect(model.otherDevices.map(\.slotIdHex) == [String(repeating: "b", count: 64)])
        #expect(model.chatsClosedToLinkedDevices == 3)
        #expect(runtime.deviceLinking.snapshotReadCount == 1)
    }

    @Test func aLinkChangeForThisAccountReReadsTheSnapshotOnly() async {
        let runtime = makeRuntime()
        let model = makeModel(runtime)
        model.start()
        defer { model.stop() }
        await Self.waitUntil {
            runtime.deviceLinking.snapshotReadCount == 1 && runtime.deviceLinking.deviceReadCount == 1
        }

        runtime.deviceLinking.snapshot.newDevice = .joining
        runtime.eventHub.emit(.deviceLinkChanged(accountIdHex: AccountItem.samples[1].accountIdHex, accountLabel: "x"))
        runtime.eventHub.emit(
            .deviceLinkChanged(accountIdHex: Self.account.accountIdHex.uppercased(), accountLabel: "jeff"))
        await Self.waitUntil { model.snapshot.newDevice == .joining }

        #expect(runtime.deviceLinking.snapshotReadCount == 2)
        #expect(runtime.deviceLinking.deviceReadCount == 1)
    }

    /// Removing a device re-reads the roster while its `LinkedDevicesChanged` asks for the same
    /// read. Overlapping requests for one read used to spin the main actor at 100% CPU: a waiter
    /// looped on a read that had finished but that only the read's own caller could clear.
    @Test func overlappingReadsOfOnePartAllFinish() async {
        let runtime = makeRuntime()
        let slot = String(repeating: "b", count: 64)
        runtime.deviceLinking.devices = [Self.device("a", thisDevice: true), Self.device("b")]
        let model = makeModel(runtime)
        model.start()
        defer { model.stop() }
        await Self.waitUntil { model.devices.count == 2 }

        let accountIdHex = Self.account.accountIdHex
        await withTaskGroup(of: Void.self) { group in
            group.addTask { await model.remove(slotIdHex: slot) }
            for _ in 0..<8 {
                group.addTask {
                    runtime.eventHub.emit(
                        .linkedDevicesChanged(accountIdHex: accountIdHex, accountLabel: "jeff"))
                    await model.refreshAll()
                }
            }
        }

        #expect(runtime.deviceLinking.removedSlots == [slot])
        #expect(model.device(slotIdHex: slot)?.removalPending == true)
    }

    @Test func linkedDevicesChangedReReadsTheDeviceList() async {
        let runtime = makeRuntime()
        let model = makeModel(runtime)
        model.start()
        defer { model.stop() }
        await Self.waitUntil { runtime.deviceLinking.deviceReadCount == 1 }

        runtime.deviceLinking.devices = [Self.device("a", thisDevice: true)]
        runtime.eventHub.emit(.linkedDevicesChanged(accountIdHex: Self.account.accountIdHex, accountLabel: "jeff"))
        await Self.waitUntil { model.devices.count == 1 }

        #expect(model.devices.count == 1)
    }

    /// MDK warns that moving this device can fail a link it approved that is still joining, so the
    /// Devices page says to finish it first, once this device is in a device list. Closing a prompt's
    /// sheet doesn't finish its link, so any prompt still `Linking` counts.
    @Test func aLinkThisDeviceApprovedThatIsStillJoiningIsMentionedBeforeAMove() async {
        let runtime = makeRuntime()
        runtime.deviceLinking.snapshot = Self.snapshot(prompts: [
            Self.prompt("p1", .linked), Self.prompt("p2", .linking),
        ])
        let model = makeModel(runtime)

        await model.refreshAll()
        #expect(!model.approvedLinkStillJoining)

        runtime.deviceLinking.devices = [Self.device("a", thisDevice: true), Self.device("b")]
        await model.refreshAll()
        #expect(model.approvedLinkStillJoining)

        runtime.deviceLinking.snapshot = Self.snapshot(prompts: [Self.prompt("p2", .linked)])
        await model.refreshAll()
        #expect(!model.approvedLinkStillJoining)
    }

    @Test func aFailedReadKeepsWhatWasShown() async {
        let runtime = makeRuntime()
        runtime.deviceLinking.devices = [Self.device("a", thisDevice: true)]
        let model = makeModel(runtime)
        await model.refreshAll()
        runtime.deviceLinking.error = FakeMarmotRuntimeError.unused

        await model.refreshAll()

        #expect(model.devices.count == 1)
    }

    // MARK: Prompts on a device already signed in

    @Test func incomingPromptsNeverAutoOpenSheetForAnyAttentionState() async {
        let attentionStates: [DeviceLinkPromptStateFfi] = [
            .preparing,
            .comparing(code: Self.code),
            .competingRequests,
            .rateLimited(retryAt: 1_760_000_600),
            .cannotLink(missing: ["capability"]),
            .tooManyDevices,
        ]
        for (index, state) in attentionStates.enumerated() {
            let runtime = makeRuntime()
            let promptId = "p-\(index)"
            runtime.deviceLinking.snapshot = Self.snapshot(prompts: [Self.prompt(promptId, state)])
            let model = makeModel(runtime)

            await model.refreshAll()

            #expect(model.presentedSheet == nil)
            #expect(model.attentionPrompts.map(\.promptId) == [promptId])
            #expect(model.devicesBadgeCount == 1)

            // Clicking Review explicitly opens the prompt sheet at the pre-emoji confirmation stage.
            model.showPrompt(promptId)
            #expect(model.presentedSheet == .prompt(id: promptId))
            #expect(model.approvalStage(for: promptId) == .confirmInitiator)
        }
    }

    @Test func finishedPromptsDoNotOpenASheet() async {
        let runtime = makeRuntime()
        runtime.deviceLinking.snapshot = Self.snapshot(prompts: [
            Self.prompt("p1", .ended(reason: .timedOut)), Self.prompt("p2", .linking),
        ])
        let model = makeModel(runtime)

        await model.refreshAll()

        #expect(model.presentedSheet == nil)
        #expect(model.openPrompts.count == 2)
    }

    @Test func closingAPromptStaysClosedAndDoesNotAutoOpenAnother() async {
        let runtime = makeRuntime()
        runtime.deviceLinking.snapshot = Self.snapshot(prompts: [
            Self.prompt("p1", .competingRequests), Self.prompt("p2", .preparing),
        ])
        let model = makeModel(runtime)
        await model.refreshAll()
        #expect(model.presentedSheet == nil)

        model.showPrompt("p1")
        #expect(model.presentedSheet == .prompt(id: "p1"))

        model.closeSheet()
        await model.refreshAll()

        #expect(model.presentedSheet == nil)
        #expect(model.openPrompts.map(\.promptId) == ["p2"])
    }

    /// Done on a linked prompt has to take its "linked · Review" row off the Devices page at once.
    /// MDK keeps the finished prompt listed, so nothing else would redraw the page to drop it.
    @Test func closingAFinishedPromptRedrawsTheDevicesPage() async {
        let runtime = makeRuntime()
        runtime.deviceLinking.snapshot = Self.snapshot(prompts: [Self.prompt("p1", .linked)])
        let model = makeModel(runtime)
        await model.refreshAll()
        #expect(model.openPrompts.map(\.promptId) == ["p1"])

        let redrawn = ObservationInvalidationFlag()
        withObservationTracking {
            _ = model.openPrompts
        } onChange: {
            redrawn.markInvalidated()
        }
        model.closePrompt("p1")

        #expect(redrawn.value)
        #expect(model.openPrompts.isEmpty)
    }

    @Test func devicesNameWhiteNoiseByItsProductName() {
        #expect(DeviceLinkPresentation.clientName("whitenoise") == "White Noise")
        #expect(DeviceLinkPresentation.clientName("other-client") == "other-client")
        #expect(DeviceLinkPresentation.appDescription(platform: "iOS", client: "whitenoise") == "iOS · White Noise")
        #expect(DeviceLinkPresentation.appDescription(platform: "", client: "") == nil)
        // The link suggestion and Settings → Devices share this line, so they cannot disagree.
        let claim = DeviceLinkPresentation.clientClaim(for: Self.earlierSignIn())
        #expect(claim.contains(PeerDisplayText.templateFragment("White Noise")))
        #expect(DeviceLinkPresentation.subtitle(for: Self.earlierSignIn()).hasPrefix("\(claim) · "))
        #expect(DeviceLinkPresentation.compromiseNextSteps.count == 3)
    }

    @Test func linkingSendsTheTrimmedLabelAndBothChoices() async {
        let runtime = makeRuntime()
        runtime.deviceLinking.snapshot = Self.snapshot(prompts: [Self.prompt("p1", .comparing(code: Self.code))])
        let model = makeModel(runtime)
        await model.refreshAll()
        model.showPrompt("p1")

        #expect(await model.confirmNewDeviceIsWithMe(promptId: "p1"))
        await Self.waitUntil { model.isLinkEnabled(for: "p1") }

        await model.link(promptId: "p1", label: "  iPhone \n", addToAllChats: true, bringHistory: false)

        let call = runtime.deviceLinking.linkCalls.first
        #expect(call?.promptId == "p1")
        #expect(call?.label == "iPhone")
        #expect(call?.addToAllChats == true)
        #expect(call?.bringHistory == false)
        #expect(model.prompt(id: "p1")?.state == .linking)
    }

    @Test func notNowDeclinesAndClosesTheSheet() async {
        let runtime = makeRuntime()
        runtime.deviceLinking.snapshot = Self.snapshot(prompts: [Self.prompt("p1", .comparing(code: Self.code))])
        let model = makeModel(runtime)
        await model.refreshAll()
        model.showPrompt("p1")

        await model.decline(promptId: "p1")

        #expect(runtime.deviceLinking.declinedPromptIds == ["p1"])
        #expect(model.presentedSheet == nil)
    }

    @Test func aRefusalIsShownInItsOwnWords() async {
        let runtime = makeRuntime()
        runtime.deviceLinking.snapshot = Self.snapshot(prompts: [Self.prompt("p1", .comparing(code: Self.code))])
        runtime.deviceLinking.nextActionError = MarmotKitError.Runtime(
            details: "device group refused: too_many_devices")
        let model = makeModel(runtime)
        await model.refreshAll()
        model.showPrompt("p1")
        #expect(await model.confirmNewDeviceIsWithMe(promptId: "p1"))
        await Self.waitUntil { model.isLinkEnabled(for: "p1") }

        await model.link(promptId: "p1", label: "iPhone", addToAllChats: true, bringHistory: true)

        #expect(model.actionError == DeviceLinkPresentation.refusalMessage("too_many_devices"))
        #expect(!model.isBusy(.link(promptId: "p1")))
    }

    // MARK: Pre-emoji confirmation, LocalAuthentication, anti-tapjacking delay, and compromise flow (#1090, #1091)

    @Test func linkIsBlockedUntilConfirmedAuthenticatedAndDelayElapsed() async {
        let runtime = makeRuntime()
        runtime.deviceLinking.snapshot = Self.snapshot(prompts: [Self.prompt("p1", .comparing(code: Self.code))])
        let authenticator = FakeDeviceOwnerAuthenticator(result: .cancelled)
        let delayGate = AsyncFfiGate()
        delayGate.isEnabled = true
        let model = makeModel(
            runtime,
            authenticator: authenticator,
            linkApprovalDelay: { await delayGate.passIfArmed() }
        )
        await model.refreshAll()
        model.showPrompt("p1")

        // Before confirmation: link refuses to run.
        await model.link(promptId: "p1", label: "iPhone", addToAllChats: true, bringHistory: true)
        #expect(runtime.deviceLinking.linkCalls.isEmpty)
        #expect(model.approvalStage(for: "p1") == .confirmInitiator)

        // Cancelled authentication keeps emoji hidden with no error.
        #expect(await model.confirmNewDeviceIsWithMe(promptId: "p1") == false)
        #expect(model.approvalStage(for: "p1") == .confirmInitiator)
        #expect(model.actionError == nil)

        // Failed authentication keeps emoji hidden and surfaces the error.
        authenticator.result = .failed(message: "Biometrics unavailable")
        #expect(await model.confirmNewDeviceIsWithMe(promptId: "p1") == false)
        #expect(model.approvalStage(for: "p1") == .confirmInitiator)
        #expect(model.actionError == "Biometrics unavailable")

        // Successful authentication reveals emoji, but Link Device stays disabled during the 1s delay.
        authenticator.result = .authenticated
        #expect(await model.confirmNewDeviceIsWithMe(promptId: "p1"))
        #expect(model.approvalStage(for: "p1") == .verified)
        #expect(model.actionError == nil)
        await delayGate.waitUntilReached()
        #expect(!model.isLinkEnabled(for: "p1"))
        await model.link(promptId: "p1", label: "iPhone", addToAllChats: true, bringHistory: true)
        #expect(runtime.deviceLinking.linkCalls.isEmpty)

        // Once the 1-second delay finishes, Link Device enables and succeeds.
        delayGate.release()
        await Self.waitUntil { model.isLinkEnabled(for: "p1") }
        await model.link(promptId: "p1", label: "iPhone", addToAllChats: true, bringHistory: true)
        #expect(runtime.deviceLinking.linkCalls.count == 1)
        #expect(authenticator.requestedReasons.count == 3)
    }

    @Test func authenticationWhilePreparingStartsDelayOnlyOnceEmojiAppear() async {
        let runtime = makeRuntime()
        runtime.deviceLinking.snapshot = Self.snapshot(prompts: [Self.prompt("p1", .preparing)])
        let delayGate = AsyncFfiGate()
        delayGate.isEnabled = true
        let model = makeModel(runtime, linkApprovalDelay: { await delayGate.passIfArmed() })
        await model.refreshAll()
        model.showPrompt("p1")

        #expect(await model.confirmNewDeviceIsWithMe(promptId: "p1"))
        #expect(model.approvalStage(for: "p1") == .verified)
        #expect(!model.isLinkEnabled(for: "p1"))

        // Transitioning to `.comparing` arms the 1-second delay.
        runtime.deviceLinking.snapshot = Self.snapshot(prompts: [Self.prompt("p1", .comparing(code: Self.code))])
        await model.refreshAll()
        await delayGate.waitUntilReached()
        #expect(!model.isLinkEnabled(for: "p1"))

        delayGate.release()
        await Self.waitUntil { model.isLinkEnabled(for: "p1") }
        #expect(model.isLinkEnabled(for: "p1"))
    }

    @Test func reportingUnrecognizedPromptDeclinesRejectsSignInAndShowsCompromiseWarning() async {
        let slot = String(repeating: "c", count: 64)
        let runtime = makeRuntime()
        runtime.deviceLinking.snapshot = Self.snapshot(prompts: [
            Self.prompt("p1", .comparing(code: Self.code), slotIdHex: slot)
        ])
        let model = makeModel(runtime)
        await model.refreshAll()
        model.showPrompt("p1")

        await model.reportUnrecognizedLinkRequest(promptId: "p1")

        #expect(runtime.deviceLinking.declinedPromptIds == ["p1"])
        #expect(runtime.deviceLinking.answers.map(\.slotIdHex) == [slot])
        #expect(runtime.deviceLinking.answers.map(\.response) == [.reject])
        #expect(model.presentedSheet == .compromiseWarning)
    }

    @Test func reportingPreparingPromptWithoutSlotIdUsesSinglePendingSignInFallbackAndAlwaysWarns() async {
        // Case 1: `.preparing` with nil slotIdHex and one unambiguous pending non-earlier sign-in.
        do {
            let slot = String(repeating: "d", count: 64)
            let runtime = makeRuntime()
            runtime.deviceLinking.snapshot = Self.snapshot(prompts: [
                Self.prompt("p-prep-1", .preparing, slotIdHex: nil)
            ])
            runtime.deviceLinking.signIns = [
                UnrecognizedSignInFfi(
                    slotIdHex: slot, client: "other-app", appearedAt: 1_760_000_000,
                    lastSeenAt: 1_760_000_000, beforeThisDevice: false, signedIn: true,
                    state: .prompt, linkedBySlotIdHex: nil, previouslyLinkedHere: false)
            ]
            let model = makeModel(runtime)
            await model.refreshAll()
            model.showPrompt("p-prep-1")

            await model.reportUnrecognizedLinkRequest(promptId: "p-prep-1")

            #expect(runtime.deviceLinking.declinedPromptIds == ["p-prep-1"])
            #expect(runtime.deviceLinking.answers.map(\.slotIdHex) == [slot])
            #expect(runtime.deviceLinking.answers.map(\.response) == [.reject])
            #expect(model.presentedSheet == .compromiseWarning)
        }

        // Case 2: `.preparing` with nil slotIdHex and a sign-in marked "Mine, don't link":
        // never rejects an ignored sign-in, and always presents the compromise warning.
        do {
            let ignoredSlot = String(repeating: "e", count: 64)
            let runtime = makeRuntime()
            runtime.deviceLinking.snapshot = Self.snapshot(prompts: [
                Self.prompt("p-prep-ignored", .preparing, slotIdHex: nil)
            ])
            runtime.deviceLinking.signIns = [
                UnrecognizedSignInFfi(
                    slotIdHex: ignoredSlot, client: "my-other-app", appearedAt: 1_760_000_000,
                    lastSeenAt: 1_760_000_000, beforeThisDevice: false, signedIn: true,
                    state: .prompt, linkedBySlotIdHex: nil, previouslyLinkedHere: false)
            ]
            let model = makeModel(runtime)
            model.setSignInIgnored(true, slotIdHex: ignoredSlot)
            await model.refreshAll()
            model.showPrompt("p-prep-ignored")

            await model.reportUnrecognizedLinkRequest(promptId: "p-prep-ignored")

            #expect(runtime.deviceLinking.declinedPromptIds == ["p-prep-ignored"])
            #expect(runtime.deviceLinking.answers.isEmpty)
            #expect(model.presentedSheet == .compromiseWarning)
            #expect(model.compromiseSheetState?.didConfirmDecline == true)
        }

        // Case 3: When decline fails with a real error (not unknown_prompt), the compromise warning
        // STILL opens, does NOT falsely claim decline succeeded, surfaces actionError, and allows retry.
        do {
            let runtime = makeRuntime()
            runtime.deviceLinking.snapshot = Self.snapshot(prompts: [
                Self.prompt("p-prep-fail", .preparing, slotIdHex: nil)
            ])
            runtime.deviceLinking.nextActionError = MarmotKitError.Runtime(
                details: "device group refused: device_group_busy")
            let model = makeModel(runtime)
            await model.refreshAll()
            model.showPrompt("p-prep-fail")

            await model.reportUnrecognizedLinkRequest(promptId: "p-prep-fail")

            #expect(model.presentedSheet == .compromiseWarning)
            #expect(model.compromiseSheetState?.didConfirmDecline == false)
            #expect(model.compromiseSheetState?.canRetry == true)
            #expect(model.actionError == DeviceLinkPresentation.refusalMessage("device_group_busy"))

            await model.retryCompromiseAction()
            #expect(runtime.deviceLinking.declinedPromptIds == ["p-prep-fail"])
            #expect(model.compromiseSheetState?.didConfirmDecline == true)
            #expect(model.compromiseSheetState?.canRetry == false)
            #expect(model.actionError == nil)
        }
    }

    @Test func oneTimedOutAttemptFollowedByActiveRetryDoesNotTriggerRepeatedRequestAlarm() async {
        let clock = MutableTestClock(Date(timeIntervalSince1970: 1_760_000_000))
        let ledger = DeviceLinkRequestLedger(defaults: EphemeralUserDefaults())
        let runtime = makeRuntime()
        runtime.deviceLinking.snapshot = Self.snapshot(prompts: [
            Self.prompt("p-timeout", .ended(reason: .timedOut), requestedAt: 1_760_000_000),
            Self.prompt("p-retry", .comparing(code: Self.code), requestedAt: 1_760_000_060),
        ])
        let model = makeModel(runtime, requestLedger: ledger, clock: clock)

        await model.refreshAll()

        // Active in-progress retry is not counted as unanswered/declined -> only 1 ended request.
        #expect(!model.hasRepeatedLinkRequestsWithinHour)
        #expect(model.firstAttentionPrompt?.promptId == "p-retry")
    }

    @Test func repeatedUnansweredOrDeclinedRequestsPersistStayClearedAfterHandlingAndExpireWhenRetained() async {
        let defaults = EphemeralUserDefaults()
        let preferences = AppPreferencesStore(defaults: defaults)
        let ledger = DeviceLinkRequestLedger(defaults: preferences.defaults)
        let baseTs: UInt64 = 1_760_000_000
        let clock = MutableTestClock(Date(timeIntervalSince1970: TimeInterval(baseTs)))

        let runtime = makeRuntime()
        runtime.deviceLinking.snapshot = Self.snapshot(prompts: [
            Self.prompt("p1", .comparing(code: Self.code), requestedAt: baseTs)
        ])
        let model = makeModel(runtime, requestLedger: ledger, clock: clock)
        await model.refreshAll()
        #expect(!model.hasRepeatedLinkRequestsWithinHour)

        // Decline first request; MDK removes declined prompts, while the ledger records it. Still only 1 within the hour.
        await model.decline(promptId: "p1")
        #expect(!model.hasRepeatedLinkRequestsWithinHour)

        // Relaunch 15 minutes later (with a retained timed-out prompt still listed by MDK) when a
        // second request is also declined -> repeated alarm activates.
        clock.advance(by: 15 * 60)
        let slot2 = String(repeating: "f", count: 64)
        let secondTs = baseTs + 15 * 60
        runtime.deviceLinking.snapshot = Self.snapshot(prompts: [
            Self.prompt("p1", .ended(reason: .timedOut), requestedAt: baseTs),
            Self.prompt("p2", .comparing(code: Self.code), slotIdHex: slot2, requestedAt: secondTs),
        ])
        let relaunched = makeModel(runtime, requestLedger: ledger, clock: clock)
        await relaunched.refreshAll()
        #expect(!relaunched.hasRepeatedLinkRequestsWithinHour)

        await relaunched.decline(promptId: "p2")
        #expect(relaunched.hasRepeatedLinkRequestsWithinHour)

        // A third active request arrives; clicking "I didn't start this" declines it, rejects both
        // its sign-in and the earlier declined prompt's persisted slot, marks all cohort prompts
        // handled, and STAYS cleared even on subsequent refreshes with retained ended prompts.
        let slot3 = String(repeating: "e", count: 64)
        runtime.deviceLinking.snapshot.prompts.append(
            Self.prompt("p3", .comparing(code: Self.code), slotIdHex: slot3, requestedAt: secondTs + 60)
        )
        await relaunched.refreshAll()
        #expect(relaunched.hasRepeatedLinkRequestsWithinHour)

        await relaunched.handleRepeatedLinkRequests()
        #expect(runtime.deviceLinking.declinedPromptIds == ["p1", "p2", "p3"])
        #expect(Set(runtime.deviceLinking.answers.map(\.slotIdHex)) == Set([slot2, slot3]))
        #expect(runtime.deviceLinking.answers.map(\.response) == [.reject, .reject])
        #expect(relaunched.presentedSheet == .compromiseWarning)
        #expect(!relaunched.hasRepeatedLinkRequestsWithinHour)

        // Retained `.ended` prompts in MDK's snapshot must NEVER re-trigger the cleared notice.
        await relaunched.refreshAll()
        #expect(!relaunched.hasRepeatedLinkRequestsWithinHour)

        // Retained old ended prompts past the 1-hour window must never get re-stamped as recent.
        let expired1Ts = UInt64(clock.now.timeIntervalSince1970)
        runtime.deviceLinking.snapshot = Self.snapshot(prompts: [
            Self.prompt("old-ended-1", .ended(reason: .timedOut), requestedAt: expired1Ts),
            Self.prompt("old-ended-2", .ended(reason: .timedOut), requestedAt: 0),
        ])
        await relaunched.refreshAll()
        #expect(relaunched.hasRepeatedLinkRequestsWithinHour)

        clock.advance(by: 3601)
        await relaunched.refreshAll()
        #expect(!relaunched.hasRepeatedLinkRequestsWithinHour)

        // Erase App Data resets the ledger cleanly.
        ledger.record(
            promptId: "fresh-1", accountIdHex: Self.account.accountIdHex, occurredAt: clock.now, now: clock.now)
        ledger.record(
            promptId: "fresh-2", accountIdHex: Self.account.accountIdHex, occurredAt: clock.now, now: clock.now)
        #expect(relaunched.hasRepeatedLinkRequestsWithinHour)
        preferences.resetFeaturePreferences()
        #expect(!relaunched.hasRepeatedLinkRequestsWithinHour)
    }

    @Test func handleRepeatedLinkRequestsDeclinesLocallyClosedUnansweredPromptsToo() async {
        let clock = MutableTestClock(Date(timeIntervalSince1970: 1_760_000_000))
        let slot1 = String(repeating: "1", count: 64)
        let slot2 = String(repeating: "2", count: 64)
        let runtime = makeRuntime()
        runtime.deviceLinking.snapshot = Self.snapshot(prompts: [
            Self.prompt("p1", .comparing(code: Self.code), slotIdHex: slot1, requestedAt: 1_760_000_000),
            Self.prompt("p2", .comparing(code: Self.code), slotIdHex: slot2, requestedAt: 1_760_000_030),
        ])
        let model = makeModel(runtime, clock: clock)
        await model.refreshAll()

        // Locally closing both prompt sheets settles them in `settledPromptIds` without declining.
        model.closePrompt("p1")
        model.closePrompt("p2")
        #expect(model.attentionPrompts.isEmpty)
        #expect(model.hasRepeatedLinkRequestsWithinHour)

        // Acting on the repeated-request notice still declines BOTH unresolved prompts and rejects both slots.
        await model.handleRepeatedLinkRequests()
        #expect(runtime.deviceLinking.declinedPromptIds == ["p1", "p2"])
        #expect(runtime.deviceLinking.answers.map(\.slotIdHex) == [slot1, slot2])
        #expect(runtime.deviceLinking.answers.map(\.response) == [.reject, .reject])
        #expect(model.presentedSheet == .compromiseWarning)
        #expect(model.compromiseSheetState?.didConfirmDecline == true)
        #expect(!model.hasRepeatedLinkRequestsWithinHour)
    }

    @Test func successfulLinkClearsPriorRepeatedRequestWarning() async {
        let clock = MutableTestClock(Date(timeIntervalSince1970: 1_760_000_000))
        let runtime = makeRuntime()
        runtime.deviceLinking.snapshot = Self.snapshot(prompts: [
            Self.prompt("p-timeout-1", .ended(reason: .timedOut), requestedAt: 1_760_000_000),
            Self.prompt("p-timeout-2", .ended(reason: .timedOut), requestedAt: 1_760_000_060),
            Self.prompt("p-success", .comparing(code: Self.code), requestedAt: 1_760_000_120),
        ])
        let model = makeModel(runtime, clock: clock)
        await model.refreshAll()
        #expect(model.hasRepeatedLinkRequestsWithinHour)

        model.showPrompt("p-success")
        #expect(await model.confirmNewDeviceIsWithMe(promptId: "p-success"))
        await Self.waitUntil { model.isLinkEnabled(for: "p-success") }
        await model.link(promptId: "p-success", label: "iPhone", addToAllChats: true, bringHistory: true)

        #expect(runtime.deviceLinking.linkCalls.count == 1)
        #expect(!model.hasRepeatedLinkRequestsWithinHour)
        // Retained timed-out prompts must not bring the alarm back on subsequent refreshes.
        await model.refreshAll()
        #expect(!model.hasRepeatedLinkRequestsWithinHour)
    }

    @Test func dismissRepeatedLinkRequestsClearsWarningWithoutRejectingSignIn() async {
        let clock = MutableTestClock(Date(timeIntervalSince1970: 1_760_000_000))
        let mySlot = String(repeating: "7", count: 64)
        let runtime = makeRuntime()
        runtime.deviceLinking.snapshot = Self.snapshot(prompts: [
            Self.prompt("p-timeout-1", .ended(reason: .timedOut), requestedAt: 1_760_000_000),
            Self.prompt("p-timeout-2", .ended(reason: .timedOut), requestedAt: 1_760_000_060),
            Self.prompt("p-mine", .comparing(code: Self.code), slotIdHex: mySlot, requestedAt: 1_760_000_120),
        ])
        runtime.deviceLinking.signIns = [Self.signIn(slotIdHex: mySlot)]
        let model = makeModel(runtime, clock: clock)
        await model.refreshAll()
        #expect(model.hasRepeatedLinkRequestsWithinHour)

        // Clicking "It was me" acknowledges the earlier timed-out cohort without rejecting any
        // sign-in or declining the active request.
        model.dismissRepeatedLinkRequests()

        #expect(!model.hasRepeatedLinkRequestsWithinHour)
        #expect(runtime.deviceLinking.answers.isEmpty)
        #expect(runtime.deviceLinking.declinedPromptIds.isEmpty)
        #expect(model.firstAttentionPrompt?.promptId == "p-mine")
        await model.refreshAll()
        #expect(!model.hasRepeatedLinkRequestsWithinHour)
    }

    @Test func handleRepeatedLinkRequestsAndRetryOnlyAcknowledgeCapturedCohort() async {
        let clock = MutableTestClock(Date(timeIntervalSince1970: 1_760_000_000))
        let midAwaitSlot = String(repeating: "9", count: 64)
        let runtime = makeRuntime()
        runtime.deviceLinking.snapshot = Self.snapshot(prompts: [
            Self.prompt("p-old-1", .ended(reason: .timedOut), requestedAt: 1_760_000_000),
            Self.prompt("p-old-2", .ended(reason: .timedOut), requestedAt: 1_760_000_030),
            Self.prompt("p-active", .preparing, requestedAt: 1_760_000_060),
        ])
        let model = makeModel(runtime, clock: clock)
        await model.refreshAll()
        #expect(model.hasRepeatedLinkRequestsWithinHour)

        // 1. Hold decline mid-flight, inject a brand-new prompt AND its sign-in while awaiting,
        //    and fail the first decline so we also exercise the Retry path.
        runtime.deviceLinking.declineGate.isEnabled = true
        runtime.deviceLinking.nextActionError = MarmotKitError.Runtime(details: "relay offline")
        let handling = Task { await model.handleRepeatedLinkRequests() }
        await runtime.deviceLinking.declineGate.waitUntilReached()

        runtime.deviceLinking.snapshot.prompts.append(
            Self.prompt(
                "p-arrived-mid-await", .comparing(code: Self.code), slotIdHex: midAwaitSlot,
                requestedAt: 1_760_000_090)
        )
        runtime.deviceLinking.signIns.append(Self.signIn(slotIdHex: midAwaitSlot))
        runtime.deviceLinking.declineGate.release()
        await handling.value

        #expect(model.compromiseSheetState?.canRetry == true)
        #expect(model.hasRepeatedLinkRequestsWithinHour)
        // The sign-in that arrived during the decline await must NEVER be rejected by fallback.
        #expect(runtime.deviceLinking.answers.isEmpty)

        // 2. Inject another brand-new prompt before Retry succeeds.
        runtime.deviceLinking.snapshot.prompts.append(
            Self.prompt("p-arrived-before-retry", .comparing(code: Self.code), requestedAt: 1_760_000_120)
        )
        await model.retryCompromiseAction()

        #expect(model.compromiseSheetState?.canRetry == false)
        #expect(model.compromiseSheetState?.didConfirmDecline == true)
        #expect(!model.hasRepeatedLinkRequestsWithinHour)
        #expect(runtime.deviceLinking.declinedPromptIds == ["p-active"])
        #expect(runtime.deviceLinking.answers.isEmpty)

        // Neither newly arrived prompt was acknowledged by the cohort completion: when both later
        // time out, they properly trigger a fresh repeated-request warning.
        runtime.deviceLinking.snapshot.prompts = runtime.deviceLinking.snapshot.prompts.map { prompt in
            if prompt.promptId == "p-arrived-mid-await" || prompt.promptId == "p-arrived-before-retry" {
                var ended = prompt
                ended.state = .ended(reason: .timedOut)
                return ended
            }
            return prompt
        }
        await model.refreshAll()
        #expect(model.hasRepeatedLinkRequestsWithinHour)
    }

    @Test func codesDifferAndVerificationFailedCountTowardRepeatedRequestAlarm() async {
        let clock = MutableTestClock(Date(timeIntervalSince1970: 1_760_000_000))
        let runtime = makeRuntime()
        runtime.deviceLinking.snapshot = Self.snapshot(prompts: [
            Self.prompt("p-codes-differ", .ended(reason: .codesDiffer), requestedAt: 1_760_000_000),
            Self.prompt("p-verify-fail", .ended(reason: .verificationFailed), requestedAt: 1_760_000_060),
        ])
        let model = makeModel(runtime, clock: clock)
        await model.refreshAll()

        #expect(model.hasRepeatedLinkRequestsWithinHour)
    }

    @Test func decliningAfterPassingTouchIDStillCountsInRepeatedRequestLedger() async {
        let clock = MutableTestClock(Date(timeIntervalSince1970: 1_760_000_000))
        let runtime = makeRuntime()
        runtime.deviceLinking.snapshot = Self.snapshot(prompts: [
            Self.prompt("p1", .comparing(code: Self.code), requestedAt: 1_760_000_000),
            Self.prompt("p2", .comparing(code: Self.code), requestedAt: 1_760_000_060),
        ])
        let model = makeModel(runtime, clock: clock)
        await model.refreshAll()

        // User passes Touch ID on both prompts, sees mismatched emoji, and declines with Not Now.
        model.showPrompt("p1")
        #expect(await model.confirmNewDeviceIsWithMe(promptId: "p1"))
        await model.decline(promptId: "p1")
        #expect(!model.hasRepeatedLinkRequestsWithinHour)

        model.showPrompt("p2")
        #expect(await model.confirmNewDeviceIsWithMe(promptId: "p2"))
        await model.decline(promptId: "p2")
        #expect(model.hasRepeatedLinkRequestsWithinHour)
    }

    @Test func retryCompromiseActionRejectsSlotDiscoveredAfterInitialFailureAndIgnoresMidAwaitSignIn() async {
        let clock = MutableTestClock(Date(timeIntervalSince1970: 1_760_000_000))
        let discoveredSlot = String(repeating: "d", count: 64)
        let unrelatedMidAwaitSlot = String(repeating: "8", count: 64)
        let runtime = makeRuntime()
        runtime.deviceLinking.snapshot = Self.snapshot(prompts: [
            Self.prompt("p-prep", .preparing, slotIdHex: nil, requestedAt: 1_760_000_000)
        ])
        let model = makeModel(runtime, clock: clock)
        await model.refreshAll()

        // Initial report fails to decline while `p-prep` has `slotIdHex == nil`; meanwhile an
        // unrelated sign-in arrives mid-await and must NOT be rejected by fallback.
        runtime.deviceLinking.declineGate.isEnabled = true
        runtime.deviceLinking.nextActionError = MarmotKitError.Runtime(details: "relay offline")
        let reporting = Task { await model.reportUnrecognizedLinkRequest(promptId: "p-prep") }
        await runtime.deviceLinking.declineGate.waitUntilReached()

        runtime.deviceLinking.signIns.append(Self.signIn(slotIdHex: unrelatedMidAwaitSlot))
        runtime.deviceLinking.declineGate.release()
        await reporting.value

        #expect(model.compromiseSheetState?.canRetry == true)
        #expect(runtime.deviceLinking.answers.isEmpty)

        // Before the user taps Try Again, `p-prep` advances to `.comparing` with its real slot.
        runtime.deviceLinking.snapshot = Self.snapshot(prompts: [
            Self.prompt("p-prep", .comparing(code: Self.code), slotIdHex: discoveredSlot, requestedAt: 1_760_000_000)
        ])
        runtime.deviceLinking.signIns.append(Self.signIn(slotIdHex: discoveredSlot))
        await model.refreshAll()

        await model.retryCompromiseAction()
        #expect(runtime.deviceLinking.declinedPromptIds == ["p-prep"])
        #expect(runtime.deviceLinking.answers.map(\.slotIdHex) == [discoveredSlot])
        #expect(runtime.deviceLinking.answers.map(\.response) == [.reject])
        #expect(model.compromiseSheetState?.canRetry == false)
        #expect(model.compromiseSheetState?.didConfirmDecline == true)
    }

    @Test func handleRepeatedLinkRequestsRejectsKnownSlotsFromEndedPromptsWithoutFalseDeclineClaim() async {
        let clock = MutableTestClock(Date(timeIntervalSince1970: 1_760_000_000))
        let slotA = String(repeating: "a", count: 64)
        let slotB = String(repeating: "b", count: 64)
        let runtime = makeRuntime()
        runtime.deviceLinking.snapshot = Self.snapshot(prompts: [
            Self.prompt("p-ended-a", .ended(reason: .timedOut), slotIdHex: slotA, requestedAt: 1_760_000_000),
            Self.prompt("p-ended-b", .ended(reason: .timedOut), slotIdHex: slotB, requestedAt: 1_760_000_030),
        ])
        runtime.deviceLinking.signIns = [
            Self.signIn(slotIdHex: slotA),
            Self.signIn(slotIdHex: slotB),
        ]
        let model = makeModel(runtime, clock: clock)
        await model.refreshAll()
        #expect(model.hasRepeatedLinkRequestsWithinHour)

        // Even with zero active attention prompts and two reviewable sign-ins (where the single-
        // candidate fallback wouldn't pick either), both explicitly associated slots are rejected,
        // and the sheet does NOT claim an active request was declined.
        await model.handleRepeatedLinkRequests()

        #expect(runtime.deviceLinking.declinedPromptIds.isEmpty)
        #expect(runtime.deviceLinking.answers.map(\.slotIdHex) == [slotA, slotB])
        #expect(runtime.deviceLinking.answers.map(\.response) == [.reject, .reject])
        #expect(model.presentedSheet == .compromiseWarning)
        #expect(model.compromiseSheetState?.didConfirmDecline == false)
        #expect(model.compromiseSheetState?.canRetry == false)
        #expect(!model.hasRepeatedLinkRequestsWithinHour)
    }

    @Test func removeDeviceRequiresOwnerAuthentication() async {
        let runtime = makeRuntime()
        let slot = String(repeating: "b", count: 64)
        runtime.deviceLinking.devices = [Self.device("a", thisDevice: true), Self.device("b")]
        let authenticator = FakeDeviceOwnerAuthenticator(result: .cancelled)
        let model = makeModel(runtime, authenticator: authenticator)
        await model.refreshAll()

        #expect(await model.remove(slotIdHex: slot) == false)
        #expect(runtime.deviceLinking.removedSlots.isEmpty)
        #expect(model.actionError == nil)

        authenticator.result = .failed(message: "Password required")
        #expect(await model.remove(slotIdHex: slot) == false)
        #expect(runtime.deviceLinking.removedSlots.isEmpty)
        #expect(model.actionError == "Password required")

        authenticator.result = .authenticated
        #expect(await model.remove(slotIdHex: slot))
        #expect(runtime.deviceLinking.removedSlots == [slot])
        #expect(model.actionError == nil)
    }

    @Test func recentlyLinkedDevicesShowFor72HoursAndExpireAfterward() async {
        let clock = MutableTestClock(Date(timeIntervalSince1970: 1_760_000_000))
        let founderSlot = String(repeating: "a", count: 64)
        let newSlot = String(repeating: "b", count: 64)
        let pendingRemovalSlot = String(repeating: "c", count: 64)
        let runtime = makeRuntime()
        runtime.deviceLinking.devices = [
            LinkedDeviceFfi(
                slotIdHex: founderSlot, isThisDevice: true, label: "Mac", client: "whitenoise", platform: "macOS",
                linkedAt: 1_759_999_000, linkedBySlotIdHex: nil, status: .active, addToAllChats: true,
                bringHistory: true, keepWhileInactive: false, lastActiveAt: nil, inactive: false,
                removalPending: false),
            LinkedDeviceFfi(
                slotIdHex: newSlot, isThisDevice: false, label: "iPhone", client: "whitenoise", platform: "iOS",
                linkedAt: 1_760_000_000, linkedBySlotIdHex: founderSlot, status: .active, addToAllChats: true,
                bringHistory: true, keepWhileInactive: false, lastActiveAt: nil, inactive: false,
                removalPending: false),
            LinkedDeviceFfi(
                slotIdHex: pendingRemovalSlot, isThisDevice: false, label: "Removed iPad", client: "whitenoise",
                platform: "iOS", linkedAt: 1_760_000_000, linkedBySlotIdHex: founderSlot, status: .active,
                addToAllChats: true, bringHistory: true, keepWhileInactive: false, lastActiveAt: nil,
                inactive: false, removalPending: true),
        ]
        let model = makeModel(runtime, clock: clock)
        await model.refreshAll()

        #expect(model.recentlyLinkedDevices.map(\.slotIdHex) == [newSlot])
        #expect(
            DeviceLinkPresentation.recentlyLinkedDevicesTitle(for: model.recentlyLinkedDevices)
                == "New device linked: iPhone")

        // Still visible at 71h 59m.
        clock.advance(by: 72 * 3600 - 60)
        #expect(model.recentlyLinkedDevices.map(\.slotIdHex) == [newSlot])

        // Expires once past 72 hours.
        clock.advance(by: 61)
        #expect(model.recentlyLinkedDevices.isEmpty)
    }

    @Test func dismissingRecentlyLinkedDevicesPersistsAcrossRelaunchAndShowsLaterLinkedDevices() async {
        let clock = MutableTestClock(Date(timeIntervalSince1970: 1_760_000_000))
        let founderSlot = String(repeating: "a", count: 64)
        let firstSlot = String(repeating: "b", count: 64)
        let secondSlot = String(repeating: "d", count: 64)
        let runtime = makeRuntime()
        let noticeStore = LinkedDevicesNoticeFileStore(storageRootPath: runtime.storageRootPath)
        runtime.deviceLinking.devices = [
            LinkedDeviceFfi(
                slotIdHex: founderSlot, isThisDevice: true, label: "Mac", client: "whitenoise", platform: "macOS",
                linkedAt: 1_759_999_000, linkedBySlotIdHex: nil, status: .active, addToAllChats: true,
                bringHistory: true, keepWhileInactive: false, lastActiveAt: nil, inactive: false,
                removalPending: false),
            LinkedDeviceFfi(
                slotIdHex: firstSlot, isThisDevice: false, label: "iPhone", client: "whitenoise", platform: "iOS",
                linkedAt: 1_760_000_000, linkedBySlotIdHex: founderSlot, status: .active, addToAllChats: true,
                bringHistory: true, keepWhileInactive: false, lastActiveAt: nil, inactive: false,
                removalPending: false),
        ]
        let model = DeviceLinkingViewModel(
            accountRef: "alice",
            accountIdHex: Self.account.accountIdHex,
            runtime: runtime,
            noticeStore: noticeStore,
            now: { clock.now }
        )
        await model.refreshAll()
        #expect(model.recentlyLinkedDevices.map(\.slotIdHex) == [firstSlot])

        model.dismissRecentlyLinkedDevices()
        #expect(model.recentlyLinkedDevices.isEmpty)

        // Survives relaunch with a fresh store reading from the same storage root.
        let reloadedStore = LinkedDevicesNoticeFileStore(storageRootPath: runtime.storageRootPath)
        let relaunched = DeviceLinkingViewModel(
            accountRef: "alice",
            accountIdHex: Self.account.accountIdHex,
            runtime: runtime,
            noticeStore: reloadedStore,
            now: { clock.now }
        )
        await relaunched.refreshAll()
        #expect(relaunched.recentlyLinkedDevices.isEmpty)

        // Re-linking the same slot with a newer `linkedAt` surfaces the notice again.
        runtime.deviceLinking.devices[1] = LinkedDeviceFfi(
            slotIdHex: firstSlot, isThisDevice: false, label: "iPhone", client: "whitenoise", platform: "iOS",
            linkedAt: 1_760_000_060, linkedBySlotIdHex: founderSlot, status: .active, addToAllChats: true,
            bringHistory: true, keepWhileInactive: false, lastActiveAt: nil, inactive: false,
            removalPending: false)
        await relaunched.refreshAll()
        #expect(relaunched.recentlyLinkedDevices.map(\.slotIdHex) == [firstSlot])

        // A newly linked device with a different slot still surfaces.
        runtime.deviceLinking.devices.append(
            LinkedDeviceFfi(
                slotIdHex: secondSlot, isThisDevice: false, label: "iPad", client: "whitenoise", platform: "iOS",
                linkedAt: 1_760_000_120, linkedBySlotIdHex: founderSlot, status: .active, addToAllChats: true,
                bringHistory: true, keepWhileInactive: false, lastActiveAt: nil, inactive: false,
                removalPending: false)
        )
        await relaunched.refreshAll()
        #expect(relaunched.recentlyLinkedDevices.map(\.slotIdHex) == [secondSlot, firstSlot])
    }

    @Test func openingTheDevicesPageRetiresTheRecentlyLinkedNoticeButALaterLinkStillAlerts() async {
        let clock = MutableTestClock(Date(timeIntervalSince1970: 1_760_000_000))
        let founderSlot = String(repeating: "a", count: 64)
        let firstSlot = String(repeating: "b", count: 64)
        let secondSlot = String(repeating: "d", count: 64)
        let runtime = makeRuntime()
        let noticeStore = LinkedDevicesNoticeFileStore(storageRootPath: runtime.storageRootPath)
        runtime.deviceLinking.devices = [
            LinkedDeviceFfi(
                slotIdHex: founderSlot, isThisDevice: true, label: "Mac", client: "whitenoise", platform: "macOS",
                linkedAt: 1_759_999_000, linkedBySlotIdHex: nil, status: .active, addToAllChats: true,
                bringHistory: true, keepWhileInactive: false, lastActiveAt: nil, inactive: false,
                removalPending: false),
            LinkedDeviceFfi(
                slotIdHex: firstSlot, isThisDevice: false, label: "iPhone", client: "whitenoise", platform: "iOS",
                linkedAt: 1_760_000_000, linkedBySlotIdHex: founderSlot, status: .active, addToAllChats: true,
                bringHistory: true, keepWhileInactive: false, lastActiveAt: nil, inactive: false,
                removalPending: false),
        ]
        let model = DeviceLinkingViewModel(
            accountRef: "alice",
            accountIdHex: Self.account.accountIdHex,
            runtime: runtime,
            noticeStore: noticeStore,
            now: { clock.now }
        )
        await model.refreshAll()
        #expect(model.recentlyLinkedDevices.map(\.slotIdHex) == [firstSlot])

        // Visiting Settings → Devices answers the notice.
        await model.refreshForDevicesPage()
        #expect(model.recentlyLinkedDevices.isEmpty)

        // Persisted: a relaunch does not bring it back.
        let relaunched = DeviceLinkingViewModel(
            accountRef: "alice",
            accountIdHex: Self.account.accountIdHex,
            runtime: runtime,
            noticeStore: LinkedDevicesNoticeFileStore(storageRootPath: runtime.storageRootPath),
            now: { clock.now }
        )
        await relaunched.refreshAll()
        #expect(relaunched.recentlyLinkedDevices.isEmpty)

        // A device linked after the visit still raises the notice.
        runtime.deviceLinking.devices.append(
            LinkedDeviceFfi(
                slotIdHex: secondSlot, isThisDevice: false, label: "iPad", client: "whitenoise", platform: "iOS",
                linkedAt: 1_760_000_120, linkedBySlotIdHex: founderSlot, status: .active, addToAllChats: true,
                bringHistory: true, keepWhileInactive: false, lastActiveAt: nil, inactive: false,
                removalPending: false)
        )
        await relaunched.refreshAll()
        #expect(relaunched.recentlyLinkedDevices.map(\.slotIdHex) == [secondSlot])
    }

    @Test func openingTheDevicesPageOnAColdModelLoadsTheRosterBeforeRetiringTheNotice() async {
        let clock = MutableTestClock(Date(timeIntervalSince1970: 1_760_000_000))
        let founderSlot = String(repeating: "a", count: 64)
        let firstSlot = String(repeating: "b", count: 64)
        let runtime = makeRuntime()
        let noticeStore = LinkedDevicesNoticeFileStore(storageRootPath: runtime.storageRootPath)
        runtime.deviceLinking.devices = [
            LinkedDeviceFfi(
                slotIdHex: founderSlot, isThisDevice: true, label: "Mac", client: "whitenoise", platform: "macOS",
                linkedAt: 1_759_999_000, linkedBySlotIdHex: nil, status: .active, addToAllChats: true,
                bringHistory: true, keepWhileInactive: false, lastActiveAt: nil, inactive: false,
                removalPending: false),
            LinkedDeviceFfi(
                slotIdHex: firstSlot, isThisDevice: false, label: "iPhone", client: "whitenoise", platform: "iOS",
                linkedAt: 1_760_000_000, linkedBySlotIdHex: founderSlot, status: .active, addToAllChats: true,
                bringHistory: true, keepWhileInactive: false, lastActiveAt: nil, inactive: false,
                removalPending: false),
        ]
        let model = DeviceLinkingViewModel(
            accountRef: "alice",
            accountIdHex: Self.account.accountIdHex,
            runtime: runtime,
            noticeStore: noticeStore,
            now: { clock.now }
        )
        // No refresh first: the page is the first thing to read the roster.
        await model.refreshForDevicesPage()
        #expect(model.devices.count == 2)
        #expect(model.recentlyLinkedDevices.isEmpty)
        #expect(
            noticeStore.dismissedRecentlyLinkedKeys(accountIdHex: Self.account.accountIdHex)
                == [LinkedDevicesNoticeFileStore.recentlyLinkedKey(slotIdHex: firstSlot, linkedAt: 1_760_000_000)])
    }

    // MARK: This device asks to be linked

    @Test func startingALinkOpensTheNewDeviceSheetAndWaitsForAnAnswer() async {
        let runtime = makeRuntime()
        let model = makeModel(runtime)

        await model.startLink()

        #expect(model.presentedSheet == .newDevice)
        #expect(model.snapshot.newDevice == .waitingForAnswer)
    }

    /// The request names a published KeyPackage; without one, publish it and ask again rather than
    /// failing the user's first try.
    @Test func startingWithoutAPublishedKeyPackagePublishesOneAndRetries() async {
        let runtime = makeRuntime()
        runtime.deviceLinking.nextActionError = MarmotKitError.Runtime(
            details: "device group refused: key_package_not_published")
        let model = makeModel(runtime)

        await model.startLink()

        #expect(runtime.deviceLinking.keyPackageRotationCount == 1)
        #expect(model.snapshot.newDevice == .waitingForAnswer)
        #expect(model.actionError == nil)
    }

    @Test func confirmingAndCancellingFollowTheCore() async {
        let runtime = makeRuntime()
        let model = makeModel(runtime)
        await model.startLink()

        await model.confirmMatch()
        #expect(model.snapshot.newDevice == .waitingForOtherDevice)

        await model.cancelLink()
        #expect(model.snapshot.newDevice == .ended(reason: .cancelled))
    }

    // MARK: Suggesting a link after sign-in

    private static func signIn(
        slotIdHex: String, state: UnrecognizedSignInStateFfi = .prompt
    ) -> UnrecognizedSignInFfi {
        UnrecognizedSignInFfi(
            slotIdHex: slotIdHex, client: "whitenoise", appearedAt: 1_760_000_000, lastSeenAt: 1_760_000_000,
            beforeThisDevice: false, signedIn: true, state: state, linkedBySlotIdHex: nil, previouslyLinkedHere: false)
    }

    private static func earlierSignIn(_ state: UnrecognizedSignInStateFfi = .prompt) -> UnrecognizedSignInFfi {
        UnrecognizedSignInFfi(
            slotIdHex: String(repeating: "e", count: 64), client: "whitenoise", appearedAt: 0, lastSeenAt: 0,
            beforeThisDevice: true, signedIn: true, state: state, linkedBySlotIdHex: nil, previouslyLinkedHere: false)
    }

    /// A fresh sign-in on a profile already used elsewhere is offered a link, once.
    @Test func aSignInFromBeforeThisDeviceSuggestsLinkingOnce() async {
        let runtime = makeRuntime()
        runtime.deviceLinking.signIns = [Self.earlierSignIn()]
        let model = makeModel(runtime)
        await model.refreshAll()

        model.presentLinkSuggestionIfNeeded()
        #expect(model.presentedSheet == .linkSuggestion)

        model.closeSheet()
        model.presentLinkSuggestionIfNeeded()
        #expect(model.presentedSheet == nil)
    }

    @Test func noSuggestionOnceLinkedStartedFreshOrAnswered() async {
        let linked = makeRuntime()
        linked.deviceLinking.signIns = [Self.earlierSignIn()]
        linked.deviceLinking.devices = [Self.device("a", thisDevice: true), Self.device("b")]
        let fresh = makeRuntime()
        fresh.deviceLinking.signIns = [Self.earlierSignIn()]
        fresh.deviceLinking.startedFresh = true
        let answered = makeRuntime()
        answered.deviceLinking.signIns = [Self.earlierSignIn(.notNow)]

        for runtime in [linked, fresh, answered] {
            let model = makeModel(runtime)
            await model.refreshAll()
            #expect(!model.suggestsLinking)
        }
    }

    @Test func linkingFromTheSuggestionStartsThisDevicesLink() async {
        let runtime = makeRuntime()
        runtime.deviceLinking.signIns = [Self.earlierSignIn()]
        let model = makeModel(runtime)
        await model.refreshAll()
        model.presentLinkSuggestionIfNeeded()

        await model.startLink()

        #expect(model.presentedSheet == .newDevice)
        #expect(model.snapshot.newDevice == .waitingForAnswer)
        #expect(!model.suggestsLinking)
    }

    /// Only the new device can start a link. The user-initiated Add a New Device sheet transitions
    /// to the arriving prompt (explicit opt-in), whereas the link-suggestion sheet is never hijacked.
    @Test func anArrivingRequestTransitionsAddNewDeviceSheetButNotLinkSuggestion() async {
        let runtime = makeRuntime()
        runtime.deviceLinking.signIns = [Self.earlierSignIn()]
        let model = makeModel(runtime)
        await model.refreshAll()

        // Arriving prompt does NOT hijack `.linkSuggestion`.
        model.presentLinkSuggestionIfNeeded()
        #expect(model.presentedSheet == .linkSuggestion)
        runtime.deviceLinking.snapshot = Self.snapshot(prompts: [Self.prompt("p0", .preparing)])
        await model.refreshAll()
        #expect(model.presentedSheet == .linkSuggestion)

        // User-initiated Add a New Device sheet DOES transition when a prompt arrives.
        runtime.deviceLinking.snapshot = Self.snapshot(prompts: [])
        await model.refreshAll()
        model.showAddNewDevice()
        #expect(model.presentedSheet == .addNewDevice)

        runtime.deviceLinking.snapshot = Self.snapshot(prompts: [Self.prompt("p1", .preparing)])
        await model.refreshAll()

        #expect(model.presentedSheet == .prompt(id: "p1"))
        #expect(model.approvalStage(for: "p1") == .confirmInitiator)
    }

    @Test func thisDevicesOwnLinkIsNotReplacedByARequest() async {
        let runtime = makeRuntime()
        let model = makeModel(runtime)
        await model.startLink()

        runtime.deviceLinking.snapshot = Self.snapshot(prompts: [Self.prompt("p1", .preparing)])
        runtime.deviceLinking.snapshot.newDevice = .waitingForAnswer
        await model.refreshAll()

        #expect(model.presentedSheet == .newDevice)
    }

    // MARK: Devices and repair

    @Test func removingADeviceReReadsTheList() async {
        let runtime = makeRuntime()
        runtime.deviceLinking.devices = [Self.device("a", thisDevice: true), Self.device("b")]
        let model = makeModel(runtime)
        await model.refreshAll()
        let slot = String(repeating: "b", count: 64)

        let removed = await model.remove(slotIdHex: slot)

        #expect(removed)
        #expect(runtime.deviceLinking.removedSlots == [slot])
        #expect(model.device(slotIdHex: slot)?.removalPending == true)
    }

    @Test func settingsPatchOnlyTheChangedToggle() async {
        let runtime = makeRuntime()
        runtime.deviceLinking.devices = [Self.device("b")]
        let model = makeModel(runtime)
        let slot = String(repeating: "b", count: 64)

        await model.update(slotIdHex: slot, keepWhileInactive: true)

        let update = runtime.deviceLinking.settingsUpdates.first
        #expect(update?.addToAllChats == nil)
        #expect(update?.bringHistory == nil)
        #expect(update?.keepWhileInactive == true)
        #expect(model.device(slotIdHex: slot)?.keepWhileInactive == true)
    }

    /// MDK's repair is two steps before a fresh link: discard the stalled copy, publish a KeyPackage.
    @Test func resetForRepairAlsoPublishesAKeyPackage() async {
        let runtime = makeRuntime()
        runtime.deviceLinking.snapshot.deviceGroupStalled = true
        let model = makeModel(runtime)
        await model.refreshAll()

        await model.resetForRepair()

        #expect(runtime.deviceLinking.resetCount == 1)
        #expect(runtime.deviceLinking.keyPackageRotationCount == 1)
        #expect(!model.snapshot.deviceGroupStalled)
    }

    /// The reset can go through and the KeyPackage fail: the repair state still leaves the screen.
    @Test func aResetWhoseKeyPackageFailsStillShowsTheReset() async {
        let runtime = makeRuntime()
        runtime.deviceLinking.snapshot.deviceGroupStalled = true
        runtime.deviceLinking.keyPackageRotationError = FakeMarmotRuntimeError.unused
        let model = makeModel(runtime)
        await model.refreshAll()

        await model.resetForRepair()

        #expect(runtime.deviceLinking.resetCount == 1)
        #expect(model.actionError != nil)
        #expect(!model.snapshot.deviceGroupStalled)
    }

    @Test func answeringASignInReReadsTheList() async {
        let runtime = makeRuntime()
        let slot = String(repeating: "c", count: 64)
        runtime.deviceLinking.signIns = [
            UnrecognizedSignInFfi(
                slotIdHex: slot, client: "", appearedAt: 0, lastSeenAt: 0, beforeThisDevice: false, signedIn: true,
                state: .prompt, linkedBySlotIdHex: nil, previouslyLinkedHere: false)
        ]
        let model = makeModel(runtime)
        await model.refreshAll()

        await model.answer(slotIdHex: slot, response: .reject)

        #expect(runtime.deviceLinking.answers.map(\.response) == [.reject])
        #expect(model.signIns.isEmpty)
    }

    // MARK: Presentation

    @Test func labelsAreNonBlankAndAtMost64Bytes() {
        #expect(!DeviceLinkPresentation.isValidLabel("   "))
        #expect(DeviceLinkPresentation.isValidLabel(String(repeating: "a", count: 64)))
        #expect(!DeviceLinkPresentation.isValidLabel(String(repeating: "a", count: 65)))
        // 22 three-byte characters are 66 bytes: the limit is bytes, not characters.
        #expect(!DeviceLinkPresentation.isValidLabel(String(repeating: "€", count: 22)))
    }

    @Test func refusalsOutsideTheDeviceGroupFallBackToTheGeneralCopy() {
        let other = MarmotKitError.Runtime(details: "something else")
        #expect(DeviceLinkPresentation.errorMessage(for: other) == UserFacingError.message(for: other))
        let unknown = MarmotKitError.Runtime(details: "device group refused: brand_new_reason")
        #expect(
            DeviceLinkPresentation.errorMessage(for: unknown)
                == DeviceLinkPresentation.refusalMessage("brand_new_reason"))
    }

    @Test func anInactiveDeviceOffersKeepOnlyWhenNothingKeepsIt() {
        var device = Self.device("b")
        device.status = .inactive
        #expect(DeviceLinkPresentation.offersKeepOrRemove(device))
        device.keepWhileInactive = true
        #expect(!DeviceLinkPresentation.offersKeepOrRemove(device))
    }

    @Test func reviewableSignInsExcludeIgnoredAndBeforeThisDeviceAndPersistAcrossRelaunch() async {
        let runtime = makeRuntime()
        let noticeStore = LinkedDevicesNoticeFileStore(storageRootPath: runtime.storageRootPath)
        let model = DeviceLinkingViewModel(
            accountRef: Self.account.accountRef,
            accountIdHex: Self.account.accountIdHex,
            runtime: runtime,
            noticeStore: noticeStore
        )

        var older = Self.earlierSignIn()
        older.beforeThisDevice = true
        var newer = Self.earlierSignIn()
        newer.slotIdHex = "slot-new"
        newer.client = "suspicious-client"
        newer.beforeThisDevice = false
        runtime.deviceLinking.signIns = [older, newer]

        await model.refreshAll()
        #expect(model.reviewableSignIns.map(\.slotIdHex) == ["slot-new"])
        #expect(model.devicesBadgeCount == 1)

        // Marking "Mine, don't link" persists and drops it from reviewableSignIns and the badge.
        model.setSignInIgnored(true, slotIdHex: "slot-new")
        #expect(model.isSignInIgnored("slot-new"))
        #expect(model.reviewableSignIns.isEmpty)
        #expect(model.devicesBadgeCount == 0)

        let relaunched = DeviceLinkingViewModel(
            accountRef: Self.account.accountRef,
            accountIdHex: Self.account.accountIdHex,
            runtime: runtime,
            noticeStore: noticeStore
        )
        await relaunched.refreshAll()
        #expect(relaunched.isSignInIgnored("slot-new"))
        #expect(relaunched.reviewableSignIns.isEmpty)
        #expect(relaunched.devicesBadgeCount == 0)
    }

    @Test func compromiseWarningContributesToDevicesBadgeCount() async {
        let runtime = makeRuntime()
        let model = DeviceLinkingViewModel(
            accountRef: Self.account.accountRef,
            accountIdHex: Self.account.accountIdHex,
            runtime: runtime
        )
        runtime.deviceLinking.compromiseItems = [
            CompromiseWarningItemFfi(
                reason: .rejectedSignIn,
                slotIdHex: "slot-1",
                keyPackageRefHex: nil,
                occurredAt: 1_700_000_000
            )
        ]

        await model.refreshAll()
        #expect(model.devicesBadgeCount == 1)
    }
}

/// A chat lets members' linked devices join only once an admin turns account-devices on, and the
/// switch is a group change: MDK's advisory refusals ask first, and a refusal names why.
@MainActor
struct GroupAccountDevicesTests {
    private static func readiness(
        _ activation: AccountDevicesActivationFfi,
        ownAccount: AccountDevicesBlockFfi? = nil,
        blockingAccounts: [AccountDevicesBlockerFfi] = []
    ) -> AccountDevicesReadinessFfi {
        AccountDevicesReadinessFfi(
            activation: activation, ownAccount: ownAccount, blockingAccounts: blockingAccounts)
    }

    private static func setUp(
        _ activation: AccountDevicesActivationFfi,
        ownAccount: AccountDevicesBlockFfi? = nil,
        blockingAccounts: [AccountDevicesBlockerFfi] = [],
        prompter: GroupChangeAdvisoryPrompter? = nil
    ) -> (FakeMarmotRuntime, GroupAccountDevicesViewModel, String) {
        let account = desktopAccount()
        let runtime = FakeMarmotRuntime(accounts: [account])
        runtime.deviceGroupsEnabled = true
        let details = groupDetailsFixture(selfAccountIdHex: account.accountIdHex)
        runtime.installGroupDetails(details)
        let groupIdHex = details.group.groupIdHex
        runtime.accountDevicesReadiness[groupIdHex] = Self.readiness(
            activation, ownAccount: ownAccount, blockingAccounts: blockingAccounts)
        let model = GroupAccountDevicesViewModel(
            accountRef: account.accountIdHex,
            groupIdHex: groupIdHex,
            runtime: runtime,
            advisory: prompter
        )
        return (runtime, model, groupIdHex)
    }

    @Test func withoutDeviceGroupsNothingIsReadOrSent() async {
        let runtime = FakeMarmotRuntime(accounts: [])
        let model = GroupAccountDevicesViewModel(
            accountRef: "a", groupIdHex: "g", runtime: runtime, advisory: nil)

        await model.load()
        let enabled = await model.enable()

        #expect(model.activation == nil)
        #expect(!enabled)
        #expect(runtime.enabledAccountDevicesGroupIds.isEmpty)
    }

    @Test func enablingAnEligibleChatTurnsItOnAndReReads() async {
        let (runtime, model, groupIdHex) = Self.setUp(.eligible)
        await model.load()
        #expect(model.activation == .eligible)

        let enabled = await model.enable()

        #expect(enabled)
        #expect(runtime.enabledAccountDevicesGroupIds == [groupIdHex])
        #expect(model.activation == .alreadyEnabled)
        #expect(model.error == nil)
    }

    /// Turned on is turned on: a re-read that fails afterwards doesn't offer Turn On again.
    @Test func aChatTurnedOnStaysOnWhenTheReReadFails() async {
        let (runtime, model, _) = Self.setUp(.eligible)
        await model.load()
        runtime.accountDevicesActivationError = FakeMarmotRuntimeError.unused

        let enabled = await model.enable()

        #expect(enabled)
        #expect(model.activation == .alreadyEnabled)
    }

    /// MDK checks again when the commit is built; its reason replaces the stale answer on screen
    /// and refreshes the full readiness payload (ownAccount + blockingAccounts).
    @Test func aRefusalShowsMDKsReason() async {
        let (runtime, model, groupIdHex) = Self.setUp(.eligible)
        await model.load()
        runtime.accountDevicesReadiness[groupIdHex] = Self.readiness(
            .membersNeedUpdate,
            ownAccount: .needsUpdate,
            blockingAccounts: [AccountDevicesBlockerFfi(accountIdHex: "bob", block: .needsUpdate)]
        )

        let enabled = await model.enable()

        #expect(!enabled)
        #expect(model.activation == .membersNeedUpdate)
        #expect(model.ownAccountBlock == .needsUpdate)
        #expect(model.blockingAccounts.map(\.accountIdHex) == ["bob"])
        #expect(model.error == nil)
    }

    @Test func anAdvisoryRefusalAsksAndRetriesOnConsent() async throws {
        let prompter = GroupChangeAdvisoryPrompter()
        let (runtime, model, groupIdHex) = Self.setUp(.eligible, prompter: prompter)
        runtime.groupChangeAdvisoryRefusals[groupIdHex] = .GroupCatchingUp(groupIdHex: groupIdHex)

        let enabling = Task { await model.enable() }
        var prompt: GroupChangeAdvisoryPrompter.Prompt?
        for _ in 0..<10_000 where prompt == nil {
            prompt = prompter.prompt
            await Task.yield()
        }
        let shown = try #require(prompt)
        prompter.resolve(id: shown.id, approved: true)

        #expect(await enabling.value)
        #expect(runtime.groupChangeAdvisoryAcknowledgements == ["catchingUp:\(groupIdHex)"])
        #expect(runtime.enabledAccountDevicesGroupIds == [groupIdHex])
    }

    @Test func choosingWaitIsNotAnError() async throws {
        let prompter = GroupChangeAdvisoryPrompter()
        let (runtime, model, groupIdHex) = Self.setUp(.eligible, prompter: prompter)
        runtime.groupChangeAdvisoryRefusals[groupIdHex] = .GroupCommitUndelivered(groupIdHex: groupIdHex)

        let enabling = Task { await model.enable() }
        var prompt: GroupChangeAdvisoryPrompter.Prompt?
        for _ in 0..<10_000 where prompt == nil {
            prompt = prompter.prompt
            await Task.yield()
        }
        prompter.resolve(id: try #require(prompt).id, approved: false)

        #expect(await enabling.value == false)
        #expect(model.error == nil)
        #expect(runtime.enabledAccountDevicesGroupIds.isEmpty)
    }

    @Test func eligibleAndNotAdminBothReportTurningOnAutomatically() {
        #expect(
            GroupAccountDevicesPresentation.statusLabel(for: .eligible)
                == L10n.string("Turning on automatically"))
        #expect(
            GroupAccountDevicesPresentation.statusLabel(for: .notAdmin)
                == L10n.string("Turning on automatically"))
        #expect(GroupAccountDevicesPresentation.statusLabel(for: .alreadyEnabled) == L10n.string("On"))
    }

    @Test func postLinkNoticeAndEmptyStateRespectDeviceRoleAndAddToAllChatsSetting() async throws {
        let account = desktopAccount()
        let runtime = FakeMarmotRuntime(accounts: [account])
        runtime.deviceGroupsEnabled = true
        let slotA = String(repeating: "a", count: 64)
        let slotB = String(repeating: "b", count: 64)
        // Founding device: linkedBySlotIdHex is nil — never shows post-link notice or linked empty state.
        runtime.deviceLinking.devices = [
            LinkedDeviceFfi(
                slotIdHex: slotA, isThisDevice: true, label: "Mac", client: "whitenoise", platform: "macOS",
                linkedAt: 100, linkedBySlotIdHex: nil, status: .active, addToAllChats: true, bringHistory: true,
                keepWhileInactive: false, lastActiveAt: nil, inactive: false, removalPending: false),
            LinkedDeviceFfi(
                slotIdHex: slotB, isThisDevice: false, label: "iPhone", client: "whitenoise", platform: "iOS",
                linkedAt: 200, linkedBySlotIdHex: slotA, status: .active, addToAllChats: true, bringHistory: true,
                keepWhileInactive: false, lastActiveAt: nil, inactive: false, removalPending: false),
        ]
        let store = LinkedDevicesNoticeFileStore(storageRootPath: runtime.storageRootPath)
        let founding = DeviceLinkingViewModel(
            accountRef: account.accountIdHex, accountIdHex: account.accountIdHex, runtime: runtime, noticeStore: store)
        await founding.refreshAll()
        #expect(!founding.showsPostLinkChatsNotice)
        #expect(founding.linkedEmptyState == nil)

        // Newly linked device with "Add to all my chats" off: no "Missing older chats?" banner,
        // and empty state explains the disabled setting instead of blaming remote chat readiness.
        runtime.deviceLinking.devices[0].linkedBySlotIdHex = slotB
        runtime.deviceLinking.devices[0].addToAllChats = false
        let optOut = DeviceLinkingViewModel(
            accountRef: account.accountIdHex, accountIdHex: account.accountIdHex, runtime: runtime, noticeStore: store)
        await optOut.refreshAll()
        #expect(!optOut.showsPostLinkChatsNotice)
        #expect(optOut.linkedEmptyState == .addToAllChatsDisabled)

        // Newly linked device with "Add to all my chats" on: shows notice and persists dismissal.
        runtime.deviceLinking.devices[0].addToAllChats = true
        let linked = DeviceLinkingViewModel(
            accountRef: account.accountIdHex, accountIdHex: account.accountIdHex, runtime: runtime, noticeStore: store)
        await linked.refreshAll()
        #expect(linked.showsPostLinkChatsNotice)
        #expect(linked.linkedEmptyState == .syncingOrWaiting)

        linked.dismissPostLinkChatsNotice()
        #expect(!linked.showsPostLinkChatsNotice)

        let relaunched = DeviceLinkingViewModel(
            accountRef: account.accountIdHex,
            accountIdHex: account.accountIdHex,
            runtime: runtime,
            noticeStore: LinkedDevicesNoticeFileStore(storageRootPath: runtime.storageRootPath)
        )
        await relaunched.refreshAll()
        #expect(!relaunched.showsPostLinkChatsNotice)

        // Legacy v1 files written before automatic activation retired the ready banner still
        // decode cleanly and preserve post-link notice dismissals without keeping the legacy key.
        let legacyRoot = URL(fileURLWithPath: runtime.storageRootPath, isDirectory: true)
            .appendingPathComponent("LegacyNoticesTest-\(UUID().uuidString)", isDirectory: true)
        let seedStore = LinkedDevicesNoticeFileStore(storageRootPath: legacyRoot.path)
        seedStore.dismissPostLinkNotice(accountIdHex: account.accountIdHex, slotIdHex: slotA)
        let legacyDir = legacyRoot.appendingPathComponent("Linked Devices Notices", isDirectory: true)
        let legacyFile = try #require(
            FileManager.default.contentsOfDirectory(at: legacyDir, includingPropertiesForKeys: nil)
                .first(where: { $0.pathExtension == "json" })
        )
        let legacyJSON = """
            {"version":1,"accountIdHex":"\(account.accountIdHex.lowercased())","dismissedReadyGroupIds":["gg"],"dismissedPostLinkSlotIds":["\(slotA.lowercased())"]}
            """
        try Data(legacyJSON.utf8).write(to: legacyFile)
        let legacyStore = LinkedDevicesNoticeFileStore(storageRootPath: legacyRoot.path)
        #expect(legacyStore.isPostLinkNoticeDismissed(accountIdHex: account.accountIdHex, slotIdHex: slotA))
        legacyStore.dismissPostLinkNotice(accountIdHex: account.accountIdHex, slotIdHex: slotB)
        let rewritten = try String(contentsOf: legacyFile, encoding: .utf8)
        #expect(!rewritten.contains("dismissedReadyGroupIds"))
        #expect(legacyStore.isPostLinkNoticeDismissed(accountIdHex: account.accountIdHex, slotIdHex: slotB))
    }

    @Test func closedChatsCategorizesActiveChatsAndEnablesEligibleOnes() async {
        let account = desktopAccount()
        let runtime = FakeMarmotRuntime(accounts: [account])
        runtime.deviceGroupsEnabled = true
        let readyDetails = groupDetailsFixture(selfAccountIdHex: account.accountIdHex)
        runtime.installGroupDetails(readyDetails)
        let readyGroupId = readyDetails.group.groupIdHex

        func row(
            _ id: String, title: String, archived: Bool = false, pending: Bool = false,
            membership: SelfMembershipFfi = .member
        ) -> ChatListRowFfi {
            ChatListRowFfi(
                groupIdHex: id,
                pinned: false,
                pinnedPosition: nil,
                archived: archived,
                pendingConfirmation: pending,
                lifecycleState: .stable,
                disbanding: false,
                disbandRequest: nil,
                title: title,
                groupName: title,
                avatarUrl: nil,
                avatar: nil,
                lastMessage: nil,
                unreadCount: 0,
                hasUnread: false,
                manuallyMarkedUnread: false,
                unreadMentionCount: 0,
                unreadMention: false,
                firstUnreadMessageIdHex: nil,
                lastReadMessageIdHex: nil,
                lastReadTimelineAt: nil,
                conversationCreatedAt: 100,
                activitySortAt: 100,
                updatedAt: 100,
                selfMembership: membership,
                conversationKind: .group,
                muted: false,
                mutedUntilMs: nil,
                leaveRequestPending: false,
                leaveRequestedAtMs: nil,
                leaveBlocked: false
            )
        }

        runtime.chatListRowsByAccountRef[account.accountIdHex] = [
            row(readyGroupId, title: "Design"),
            row("g-updates", title: "Core"),
            row("g-rejoin", title: "Ops"),
            row("g-admin", title: "Friends"),
            row("g-legacy", title: "Old Chat"),
            row("g-relays", title: "Local Relay"),
            row("g-limit", title: "Full Devices"),
            row("g-archived", title: "Archived Closed", archived: true),
            row("g-enabled", title: "Already On"),
        ]
        runtime.deviceLinking.chatsClosedToLinkedDevices = [
            ChatClosedToLinkedDevicesFfi(groupIdHex: readyGroupId, reason: .accountDevicesOff, activation: .eligible),
            ChatClosedToLinkedDevicesFfi(
                groupIdHex: "g-updates", reason: .accountDevicesOff, activation: .membersNeedUpdate),
            ChatClosedToLinkedDevicesFfi(
                groupIdHex: "g-rejoin", reason: .accountDevicesOff, activation: .devicesNeedReplacement),
            ChatClosedToLinkedDevicesFfi(groupIdHex: "g-admin", reason: .accountDevicesOff, activation: .notAdmin),
            ChatClosedToLinkedDevicesFfi(groupIdHex: "g-legacy", reason: .accountDevicesOff, activation: .legacyGroup),
            ChatClosedToLinkedDevicesFfi(groupIdHex: "g-relays", reason: .chatRelays, activation: .alreadyEnabled),
            ChatClosedToLinkedDevicesFfi(
                groupIdHex: "g-limit", reason: .deviceLimitReached, activation: .alreadyEnabled),
            ChatClosedToLinkedDevicesFfi(
                groupIdHex: "g-archived", reason: .accountDevicesOff, activation: .notAdmin),
        ]
        runtime.accountDevicesReadiness[readyGroupId] = Self.readiness(.eligible)

        var didEnableIds: [String] = []
        let closed = ClosedChatsViewModel(
            accountRef: account.accountIdHex,
            accountIdHex: account.accountIdHex,
            runtime: runtime,
            onDidEnable: { didEnableIds.append($0) }
        )

        await closed.load()

        #expect(closed.turningOnAutomatically.map(\.groupIdHex) == ["g-archived", readyGroupId, "g-admin"])
        #expect(
            closed.turningOnAutomatically.filter { $0.activation == .eligible }.map(\.groupIdHex) == [readyGroupId])
        #expect(closed.turningOnAutomatically.first?.title == "Archived Closed")
        #expect(closed.waitingForUpdates.map(\.groupIdHex) == ["g-updates", "g-rejoin"])
        #expect(closed.legacy.map(\.groupIdHex) == ["g-legacy"])
        #expect(closed.missingRelays.map(\.groupIdHex) == ["g-relays"])
        #expect(closed.deviceLimitReached.map(\.groupIdHex) == ["g-limit"])

        let enabled = await closed.enable(groupIdHex: readyGroupId, advisory: nil)
        #expect(enabled)
        #expect(closed.turningOnAutomatically.map(\.groupIdHex) == ["g-archived", "g-admin"])
        #expect(didEnableIds == [readyGroupId])
        #expect(runtime.enabledAccountDevicesGroupIds == [readyGroupId])
    }

    @Test func closedChatsReclassifiesWhenCoreRefusesEnable() async {
        let account = desktopAccount()
        let runtime = FakeMarmotRuntime(accounts: [account])
        runtime.deviceGroupsEnabled = true
        runtime.chatListRowsByAccountRef[account.accountIdHex] = [
            ChatListRowFfi(
                groupIdHex: "g-race",
                pinned: false,
                pinnedPosition: nil,
                archived: false,
                pendingConfirmation: false,
                lifecycleState: .stable,
                disbanding: false,
                disbandRequest: nil,
                title: "Engineering",
                groupName: "Engineering",
                avatarUrl: nil,
                avatar: nil,
                lastMessage: nil,
                unreadCount: 0,
                hasUnread: false,
                manuallyMarkedUnread: false,
                unreadMentionCount: 0,
                unreadMention: false,
                firstUnreadMessageIdHex: nil,
                lastReadMessageIdHex: nil,
                lastReadTimelineAt: nil,
                conversationCreatedAt: 100,
                activitySortAt: 100,
                updatedAt: 100,
                selfMembership: .member,
                conversationKind: .group,
                muted: false,
                mutedUntilMs: nil,
                leaveRequestPending: false,
                leaveRequestedAtMs: nil,
                leaveBlocked: false
            )
        ]
        runtime.deviceLinking.chatsClosedToLinkedDevices = [
            ChatClosedToLinkedDevicesFfi(groupIdHex: "g-race", reason: .accountDevicesOff, activation: .eligible)
        ]
        runtime.accountDevicesReadiness["g-race"] = Self.readiness(.eligible)

        let closed = ClosedChatsViewModel(
            accountRef: account.accountIdHex, accountIdHex: account.accountIdHex, runtime: runtime)
        await closed.load()
        #expect(closed.turningOnAutomatically.map(\.groupIdHex) == ["g-race"])
        #expect(closed.turningOnAutomatically.first?.activation == .eligible)

        runtime.accountDevicesReadiness["g-race"] = Self.readiness(.membersNeedUpdate)
        let enabled = await closed.enable(groupIdHex: "g-race", advisory: nil)
        #expect(!enabled)
        #expect(closed.error == nil)
        #expect(closed.turningOnAutomatically.isEmpty)
        #expect(closed.waitingForUpdates.map(\.groupIdHex) == ["g-race"])
    }

    @Test func closedChatsRefreshesWhenGroupStateUpdatesWithConstantClosedCount() async {
        let account = desktopAccount()
        let runtime = FakeMarmotRuntime(accounts: [account])
        runtime.deviceGroupsEnabled = true
        runtime.deviceLinking.chatsClosedToLinkedDevices = [
            ChatClosedToLinkedDevicesFfi(
                groupIdHex: "g-upgrade", reason: .accountDevicesOff, activation: .membersNeedUpdate)
        ]
        runtime.chatListRowsByAccountRef[account.accountIdHex] = [
            ChatListRowFfi(
                groupIdHex: "g-upgrade",
                pinned: false,
                pinnedPosition: nil,
                archived: false,
                pendingConfirmation: false,
                lifecycleState: .stable,
                disbanding: false,
                disbandRequest: nil,
                title: "Design",
                groupName: "Design",
                avatarUrl: nil,
                avatar: nil,
                lastMessage: nil,
                unreadCount: 0,
                hasUnread: false,
                manuallyMarkedUnread: false,
                unreadMentionCount: 0,
                unreadMention: false,
                firstUnreadMessageIdHex: nil,
                lastReadMessageIdHex: nil,
                lastReadTimelineAt: nil,
                conversationCreatedAt: 100,
                activitySortAt: 100,
                updatedAt: 100,
                selfMembership: .member,
                conversationKind: .group,
                muted: false,
                mutedUntilMs: nil,
                leaveRequestPending: false,
                leaveRequestedAtMs: nil,
                leaveBlocked: false
            )
        ]

        let closed = ClosedChatsViewModel(
            accountRef: account.accountIdHex, accountIdHex: account.accountIdHex, runtime: runtime)
        let observing = Task { await closed.observe(loadInitially: true) }
        defer { observing.cancel() }

        for _ in 0..<1_000 where closed.waitingForUpdates.isEmpty {
            try? await Task.sleep(for: .milliseconds(5))
        }
        #expect(closed.waitingForUpdates.map(\.groupIdHex) == ["g-upgrade"])
        #expect(closed.turningOnAutomatically.isEmpty)

        // The last member updates: activation moves to `.eligible` while the closed-chat count
        // stays 1. A `groupStateUpdated` event refreshes the list into `turningOnAutomatically`.
        runtime.deviceLinking.chatsClosedToLinkedDevices = [
            ChatClosedToLinkedDevicesFfi(groupIdHex: "g-upgrade", reason: .accountDevicesOff, activation: .eligible)
        ]
        runtime.eventHub.emit(
            .groupStateUpdated(
                accountIdHex: account.accountIdHex,
                accountLabel: account.label,
                groupIdHex: "g-upgrade"
            )
        )
        for _ in 0..<1_000 where closed.turningOnAutomatically.isEmpty {
            try? await Task.sleep(for: .milliseconds(5))
        }
        #expect(closed.turningOnAutomatically.map(\.groupIdHex) == ["g-upgrade"])
        #expect(closed.turningOnAutomatically.first?.activation == .eligible)
        #expect(closed.waitingForUpdates.isEmpty)
    }

    @Test func markEnabledAndRefreshPreservesAlreadyEnabledWhenFollowUpReadFails() async {
        let (runtime, model, _) = Self.setUp(.eligible)
        await model.load()
        #expect(model.activation == .eligible)

        runtime.accountDevicesActivationError = FakeMarmotRuntimeError.unused
        await model.markEnabledAndRefresh()

        #expect(model.activation == .alreadyEnabled)
    }

    @Test func presentationProvidesCopyForEveryActivationAndBlockState() {
        let states: [AccountDevicesActivationFfi] = [
            .eligible, .alreadyEnabled, .membersNeedUpdate,
            .devicesNeedReplacement, .deviceLimitExceeded, .notAdmin, .legacyGroup,
        ]
        for state in states {
            #expect(!GroupAccountDevicesPresentation.statusLabel(for: state).isEmpty)
            #expect(!GroupAccountDevicesPresentation.detailMessage(for: state).isEmpty)
        }
        let blocks: [AccountDevicesBlockFfi] = [.needsUpdate, .needsReplacement, .deviceLimitExceeded]
        for block in blocks {
            #expect(!GroupAccountDevicesPresentation.ownAccountMessage(for: block).isEmpty)
            #expect(!GroupAccountDevicesPresentation.blockerStatusLabel(for: block).isEmpty)
        }
    }

    @Test func resolvedBlockersPlacesSelfFirstAndFallsBackToShortHex() {
        let members = [
            GroupMemberItem(
                id: "self-hex", displayName: "Alice", publishedDisplayName: nil, profileName: "Alice",
                npub: "npub1alice", accountLabel: nil, isLocal: true, isAdmin: true, isSelf: true,
                canRemove: false, canPromote: false, canDemote: false),
            GroupMemberItem(
                id: "zoe-hex", displayName: "Zoe", publishedDisplayName: nil, profileName: "Zoe",
                npub: "npub1zoe", accountLabel: nil, isLocal: false, isAdmin: false, isSelf: false,
                canRemove: true, canPromote: true, canDemote: false),
            GroupMemberItem(
                id: "bob-hex", displayName: "Bob", publishedDisplayName: nil, profileName: "Bob",
                npub: "npub1bob", accountLabel: nil, isLocal: false, isAdmin: false, isSelf: false,
                canRemove: true, canPromote: true, canDemote: false),
        ]
        let blockers = [
            AccountDevicesBlockerFfi(accountIdHex: "ZOE-HEX", block: .needsReplacement),
            AccountDevicesBlockerFfi(accountIdHex: "0123456789abcdef", block: .deviceLimitExceeded),
            AccountDevicesBlockerFfi(accountIdHex: "SELF-HEX", block: .needsUpdate),
            AccountDevicesBlockerFfi(accountIdHex: "bob-hex", block: .needsUpdate),
        ]
        let resolved = GroupAccountDevicesPresentation.resolvedBlockers(blockers, members: members)
        #expect(resolved.map(\.accountIdHex) == ["self-hex", "0123456789abcdef", "bob-hex", "zoe-hex"])
        #expect(resolved[0].displayName == L10n.string("You"))
        #expect(resolved[0].isSelf)
        #expect(resolved[1].displayName == "01234567…")
        #expect(resolved[2].displayName == "Bob")
        #expect(resolved[3].displayName == "Zoe")
    }

    @Test func postLinkChatProgressDrivesNoticeVisibilityAndFormatting() async {
        let account = desktopAccount()
        let runtime = FakeMarmotRuntime(accounts: [account])
        runtime.deviceGroupsEnabled = true
        let slotA = String(repeating: "a", count: 64)
        let slotB = String(repeating: "b", count: 64)
        runtime.deviceLinking.devices = [
            LinkedDeviceFfi(
                slotIdHex: slotA, isThisDevice: true, label: "Mac", client: "whitenoise", platform: "macOS",
                linkedAt: 100, linkedBySlotIdHex: slotB, status: .active, addToAllChats: true, bringHistory: true,
                keepWhileInactive: false, lastActiveAt: nil, inactive: false, removalPending: false),
            LinkedDeviceFfi(
                slotIdHex: slotB, isThisDevice: false, label: "iPhone", client: "whitenoise", platform: "iOS",
                linkedAt: 50, linkedBySlotIdHex: nil, status: .active, addToAllChats: true, bringHistory: true,
                keepWhileInactive: false, lastActiveAt: nil, inactive: false, removalPending: false),
        ]

        // All eligible chats synced and zero closed: suppresses the "Missing older chats?" banner.
        runtime.deviceLinking.snapshot = DeviceLinkSnapshotFfi(
            newDevice: nil, prompts: [], moves: [], deviceGroupStalled: false,
            chatProgress: [
                LinkChatProgressFfi(slotIdHex: slotA, onNewDevice: true, total: 5, remaining: 0, closed: 0)
            ]
        )
        let model = DeviceLinkingViewModel(
            accountRef: account.accountIdHex, accountIdHex: account.accountIdHex, runtime: runtime)
        await model.refreshAll()
        #expect(!model.showsPostLinkChatsNotice)

        // With closed chats left behind: shows notice with concrete counts.
        let withClosed = LinkChatProgressFfi(slotIdHex: slotA, onNewDevice: true, total: 2, remaining: 0, closed: 14)
        runtime.deviceLinking.snapshot.chatProgress = [withClosed]
        await model.refreshAll()
        #expect(model.showsPostLinkChatsNotice)
        #expect(model.newDeviceChatProgress == withClosed)
        let en = Locale(identifier: "en")
        #expect(
            DeviceLinkPresentation.newDeviceProgressSummary(for: withClosed, locale: en)
                == "2 chats synced · 14 not ready yet")

        // While still syncing on the new device: includes syncing fraction + closed count.
        let syncing = LinkChatProgressFfi(slotIdHex: slotA, onNewDevice: true, total: 6, remaining: 4, closed: 3)
        #expect(
            DeviceLinkPresentation.newDeviceProgressSummary(for: syncing, locale: en)
                == "Syncing chats: 2 of 6 · 3 not ready yet")

        // Approver-side progress includes closed-chat counts while syncing and after eligible adds finish.
        let approverProgress = LinkChatProgressFfi(
            slotIdHex: slotB, onNewDevice: false, total: 8, remaining: 3, closed: 2)
        runtime.deviceLinking.snapshot.chatProgress = [approverProgress]
        await model.refreshAll()
        #expect(model.chatProgress(forSlotIdHex: slotB) == approverProgress)
        #expect(
            DeviceLinkPresentation.approverProgressDetail(for: approverProgress, locale: en)
                == "Adding to chats: 5 of 8 · 2 not ready yet")
        let approverSyncingOnly = LinkChatProgressFfi(
            slotIdHex: slotB, onNewDevice: false, total: 8, remaining: 3, closed: 0)
        #expect(
            DeviceLinkPresentation.approverProgressDetail(for: approverSyncingOnly, locale: en)
                == "Adding to chats: 5 of 8")
        let approverDoneWithClosed = LinkChatProgressFfi(
            slotIdHex: slotB, onNewDevice: false, total: 8, remaining: 0, closed: 2)
        #expect(
            DeviceLinkPresentation.approverProgressDetail(for: approverDoneWithClosed, locale: en)
                == "8 chats synced · 2 not ready yet")
        let approverOnlyClosed = LinkChatProgressFfi(
            slotIdHex: slotB, onNewDevice: false, total: 0, remaining: 0, closed: 2)
        #expect(
            DeviceLinkPresentation.approverProgressDetail(for: approverOnlyClosed, locale: en)
                == "2 chats not ready yet")
        let approverAllSynced = LinkChatProgressFfi(
            slotIdHex: slotB, onNewDevice: false, total: 8, remaining: 0, closed: 0)
        #expect(DeviceLinkPresentation.approverProgressDetail(for: approverAllSynced, locale: en) == nil)
    }
}

/// "This Mac was unlinked": MDK fires `DeviceUnlinked` once per account, after signing it out here.
@MainActor
struct DeviceUnlinkMonitorTests: WorkspaceTestSupport {
    @Test func anUnlinkEventRaisesOneNoticePerAccountInTurn() async {
        let runtime = FakeMarmotRuntime(accounts: [])
        runtime.deviceGroupsEnabled = true
        let monitor = DeviceUnlinkMonitor()
        let observing = Task { await monitor.observe(runtime) }
        defer { observing.cancel() }
        await Self.waitUntil { runtime.eventHub.subscriberCount == 1 }

        runtime.eventHub.emit(.deviceUnlinked(accountIdHex: "AA", accountLabel: "jeff"))
        runtime.eventHub.emit(.deviceUnlinked(accountIdHex: "aa", accountLabel: "jeff"))
        runtime.eventHub.emit(.deviceUnlinked(accountIdHex: "bb", accountLabel: "lab"))
        await Self.waitUntil { monitor.notice != nil }
        // Give the queued events time to land.
        await Self.waitUntil(timeout: .milliseconds(200)) { false }

        #expect(monitor.notice?.accountIdHex == "aa")
        monitor.dismiss()
        #expect(monitor.notice?.accountIdHex == "bb")
        monitor.dismiss()
        #expect(monitor.notice == nil)
    }

    /// The shell signs the account out as the event arrives, before the notice is answered.
    @Test func theEventHandsTheAccountToTheShellAsItArrives() async {
        let runtime = FakeMarmotRuntime(accounts: [])
        runtime.deviceGroupsEnabled = true
        let monitor = DeviceUnlinkMonitor()
        var unlinked: [String] = []
        let observing = Task { await monitor.observe(runtime) { unlinked.append($0) } }
        defer { observing.cancel() }
        await Self.waitUntil { runtime.eventHub.subscriberCount == 1 }

        runtime.eventHub.emit(.deviceUnlinked(accountIdHex: "AA", accountLabel: "jeff"))
        await Self.waitUntil { !unlinked.isEmpty }

        #expect(unlinked == ["aa"])
        #expect(monitor.notice?.accountIdHex == "aa")
    }

    /// MDK has already signed an unlinked account out, so leaving it does only the app's half: the
    /// last signed-in profile's chats stop showing, without asking MDK to sign out again.
    @Test func leavingAnAccountMDKAlreadySignedOutTearsItDownWithoutSigningOutAgain() async throws {
        let account = desktopAccount()
        let runtime = FakeMarmotRuntime(accounts: [account])
        runtime.installGroup(messageGroup())
        let state = WorkspaceState(clientFactory: { runtime })
        await state.bootstrap()
        let active = try #require(state.activeAccount)
        state.selectChat(try #require(state.activeChats.first { $0.id == "group" }))

        runtime.unlinkFromAnotherDevice(accountRef: account.label)
        await state.signOutAccount(active)

        #expect(runtime.signOutCallCount == 0)
        #expect(state.activeAccountId == nil)
        #expect(state.phase == .onboarding)
        #expect(state.activeChats.isEmpty)
        #expect(state.accounts.first?.unlinked == true)
    }

    /// Another account change can hold the account-change gate through the event and the Delete
    /// press. The app still leaves the unlinked profile at once, and the delete runs when the other
    /// change ends instead of being dropped.
    @Test func anUnlinkDuringAnotherAccountChangeIsLeftAndDeletedAfterIt() async throws {
        let desktop = desktopAccount()
        let backup = AccountSummaryFfi(
            label: "Backup Account",
            accountIdHex: "1111111111111111111111111111111111111111111111111111111111111111",
            localSigning: true, externalSigning: false, signedOut: false, running: true, unlinked: false)
        let runtime = FakeMarmotRuntime(accounts: [desktop, backup])
        runtime.installGroup(messageGroup())
        let state = WorkspaceState(clientFactory: { runtime })
        await state.bootstrap()
        #expect(state.activeAccountId == desktop.label)
        let backupItem = try #require(state.accounts.first { $0.id == backup.label })

        let otherChange = AsyncFfiGate()
        otherChange.isEnabled = true
        runtime.onSignOutAccountMidFlight = { _ in await otherChange.passIfArmed() }
        let signingOutBackup = Task { await state.signOutAccount(backupItem) }
        await otherChange.waitUntilReached()
        #expect(state.isAccountMutationInProgress)

        runtime.unlinkFromAnotherDevice(accountRef: desktop.label)
        // The leave takes the profile off screen at once, then checks again once the other change ends.
        let leaving = Task {
            await AccountExit.leaveSignedOutAccount(accountIdHex: desktop.accountIdHex.lowercased(), in: state)
        }
        await Self.waitUntil { state.activeAccountId == nil }
        #expect(state.activeChats.isEmpty)

        let deleting = Task {
            await AccountExit.removeUnlinkedAccount(accountIdHex: desktop.accountIdHex.lowercased(), in: state)
        }
        await Self.waitUntil(timeout: .milliseconds(200)) { false }
        #expect(runtime.removedAccountRefs.isEmpty)

        otherChange.release()
        await signingOutBackup.value
        await leaving.value
        _ = await deleting.value

        #expect(runtime.removedAccountRefs == [desktop.label])
        #expect(!state.accounts.contains { $0.id == desktop.label })
    }

    /// The other order: a sign-out of another profile read the account list before MDK signed the
    /// unlinked one out, and installs that list after the app left it. The unlinked profile must not
    /// come back as signed in, or become the profile on screen.
    @Test func anOlderAccountListInstalledAfterTheUnlinkDoesNotBringItBack() async throws {
        let desktop = desktopAccount()
        let backup = AccountSummaryFfi(
            label: "Backup Account",
            accountIdHex: "1111111111111111111111111111111111111111111111111111111111111111",
            localSigning: true, externalSigning: false, signedOut: false, running: true, unlinked: false)
        let runtime = FakeMarmotRuntime(accounts: [desktop, backup])
        let state = WorkspaceState(clientFactory: { runtime })
        await state.bootstrap()
        let backupItem = try #require(state.accounts.first { $0.id == backup.label })

        // Hold the account-list read that follows MDK's sign-out of the backup profile, after it has
        // taken MDK's list (desktop still signed in).
        runtime.onSignOutAccountMidFlight = { _ in runtime.userProfileGateEnabled = true }
        let signingOutBackup = Task { await state.signOutAccount(backupItem) }
        await Self.waitUntil { runtime.didReachUserProfileGate }

        runtime.unlinkFromAnotherDevice(accountRef: desktop.label)
        // The leave's own read waits behind the held one, so the held one can't land after it.
        let leaving = Task {
            await AccountExit.leaveSignedOutAccount(accountIdHex: desktop.accountIdHex.lowercased(), in: state)
        }
        await Self.waitUntil(timeout: .milliseconds(100)) { false }

        runtime.releaseUserProfileGate()
        await signingOutBackup.value
        await leaving.value

        #expect(state.activeAccountId == nil)
        #expect(state.accounts.first { $0.id == desktop.label }?.signedOut == true)
        #expect(state.phase == .onboarding)
    }

    /// The profile refresh that runs when the app comes back to the front takes no account-change
    /// gate. One that read the list before the unlink still can't put the profile back.
    @Test func aProfileRefreshThatReadBeforeTheUnlinkDoesNotBringItBack() async throws {
        let desktop = desktopAccount()
        let backup = AccountSummaryFfi(
            label: "Backup Account",
            accountIdHex: "1111111111111111111111111111111111111111111111111111111111111111",
            localSigning: true, externalSigning: false, signedOut: false, running: true, unlinked: false)
        let runtime = FakeMarmotRuntime(accounts: [desktop, backup])
        let state = WorkspaceState(clientFactory: { runtime })
        await state.bootstrap()
        #expect(state.activeAccountId == desktop.label)

        runtime.userProfileGateEnabled = true
        let refreshing = Task { await state.refreshAccountProfiles() }
        await Self.waitUntil { runtime.didReachUserProfileGate }

        runtime.unlinkFromAnotherDevice(accountRef: desktop.label)
        let leaving = Task {
            await AccountExit.leaveSignedOutAccount(accountIdHex: desktop.accountIdHex.lowercased(), in: state)
        }
        await Self.waitUntil(timeout: .milliseconds(100)) { false }
        runtime.releaseUserProfileGate()
        await refreshing.value
        await leaving.value

        #expect(state.activeAccountId == backup.label)
        #expect(state.accounts.first { $0.id == desktop.label }?.signedOut == true)
    }

    /// With two profiles left the unlink opens the profile chooser, and the refresh that runs when
    /// the app comes back to the front leaves it open rather than picking one.
    @Test func theChooserAfterAnUnlinkSurvivesAFocusRefresh() async throws {
        let desktop = desktopAccount()
        let others = ["1111", "2222"].map { prefix in
            AccountSummaryFfi(
                label: "Account \(prefix)", accountIdHex: String(repeating: prefix, count: 16),
                localSigning: true, externalSigning: false, signedOut: false, running: true, unlinked: false)
        }
        let runtime = FakeMarmotRuntime(accounts: [desktop] + others)
        let state = WorkspaceState(clientFactory: { runtime })
        await state.bootstrap()
        #expect(state.activeAccountId == desktop.label)

        runtime.unlinkFromAnotherDevice(accountRef: desktop.label)
        await AccountExit.leaveSignedOutAccount(accountIdHex: desktop.accountIdHex.lowercased(), in: state)
        #expect(state.activeAccountId == nil)

        await state.refreshAccountProfiles()

        #expect(state.activeAccountId == nil)
        #expect(state.signedInAccounts.count == 2)
    }

    /// MDK has signed the account out when the event arrives, so the app leaves it even when the
    /// account list can't be read then; the event won't come again.
    @Test func anUnlinkLeavesTheProfileEvenWhenTheListCantBeRead() async throws {
        let desktop = desktopAccount()
        let backup = AccountSummaryFfi(
            label: "Backup Account",
            accountIdHex: "1111111111111111111111111111111111111111111111111111111111111111",
            localSigning: true, externalSigning: false, signedOut: false, running: true, unlinked: false)
        let runtime = FakeMarmotRuntime(accounts: [desktop, backup])
        runtime.installGroup(messageGroup())
        let state = WorkspaceState(clientFactory: { runtime })
        await state.bootstrap()
        #expect(state.activeAccountId == desktop.label)

        runtime.unlinkFromAnotherDevice(accountRef: desktop.label)
        runtime.listAccountsError = MarmotKitError.Runtime(details: "storage busy")
        await AccountExit.leaveSignedOutAccount(accountIdHex: desktop.accountIdHex.lowercased(), in: state)

        #expect(state.activeAccountId == backup.label)
        #expect(state.accounts.first { $0.id == desktop.label }?.signedOut == true)
        #expect(state.chatsByAccount[desktop.label]?.isEmpty ?? true)
        #expect(state.lastError == nil)
    }

    /// The unlinked profile goes off screen before the app awaits anything: its chats are gone while
    /// the account list is still being read.
    @Test func anUnlinkedProfileIsOffScreenBeforeTheListIsRead() async throws {
        let desktop = desktopAccount()
        let backup = AccountSummaryFfi(
            label: "Backup Account",
            accountIdHex: "1111111111111111111111111111111111111111111111111111111111111111",
            localSigning: true, externalSigning: false, signedOut: false, running: true, unlinked: false)
        let runtime = FakeMarmotRuntime(accounts: [desktop, backup])
        runtime.installGroup(messageGroup())
        let state = WorkspaceState(clientFactory: { runtime })
        await state.bootstrap()
        #expect(!state.activeChats.isEmpty)

        runtime.unlinkFromAnotherDevice(accountRef: desktop.label)
        runtime.userProfileGateEnabled = true
        let leaving = Task {
            await AccountExit.leaveSignedOutAccount(accountIdHex: desktop.accountIdHex.lowercased(), in: state)
        }
        await Self.waitUntil { runtime.didReachUserProfileGate }

        #expect(state.activeAccountId == nil)
        #expect(state.activeChats.isEmpty)
        #expect(state.chatsByAccount[desktop.label]?.isEmpty ?? true)

        runtime.releaseUserProfileGate()
        await leaving.value
        #expect(state.activeAccountId == backup.label)
    }

    private func twoProfiles() async -> (FakeMarmotRuntime, WorkspaceState) {
        let runtime = FakeMarmotRuntime(accounts: [desktopAccount(), Self.backupSummary])
        runtime.installGroup(messageGroup())
        let state = WorkspaceState(clientFactory: { runtime })
        await state.bootstrap()
        return (runtime, state)
    }

    private static let backupSummary = AccountSummaryFfi(
        label: "Backup Account",
        accountIdHex: "1111111111111111111111111111111111111111111111111111111111111111",
        localSigning: true, externalSigning: false, signedOut: false, running: true, unlinked: false)

    /// One slow teardown doesn't hold up the next unlink: each account's runs on its own.
    @Test func aSlowTeardownDoesNotHoldUpTheNextUnlink() async {
        let runtime = FakeMarmotRuntime(accounts: [])
        runtime.deviceGroupsEnabled = true
        let monitor = DeviceUnlinkMonitor()
        let firstTeardown = AsyncFfiGate()
        firstTeardown.isEnabled = true
        var started: [String] = []
        let observing = Task {
            await monitor.observe(runtime) { id in
                started.append(id)
                if id == "aa" { await firstTeardown.passIfArmed() }
            }
        }
        defer { observing.cancel() }
        await Self.waitUntil { runtime.eventHub.subscriberCount == 1 }

        runtime.eventHub.emit(.deviceUnlinked(accountIdHex: "aa", accountLabel: "jeff"))
        await firstTeardown.waitUntilReached()
        runtime.eventHub.emit(.deviceUnlinked(accountIdHex: "bb", accountLabel: "lab"))
        await Self.waitUntil(timeout: .seconds(2)) { started.contains("bb") }

        #expect(started == ["aa", "bb"])
        firstTeardown.release()
    }

    /// Delete Everything on an unlinked profile goes through MDK's full wipe, as MDK asks, and hands
    /// its report to the shell, even when the account list couldn't be read as the unlink arrived.
    @Test func deletingAnUnlinkedProfileWipesItThroughMDK() async throws {
        let (runtime, state) = await twoProfiles()
        var partial = runtime.wipeOutcome
        partial.keyPackageFailures = [RelayFailureFfi(eventIdHex: "kp", reason: "relay refused")]
        runtime.wipeOutcome = partial
        runtime.unlinkFromAnotherDevice(accountRef: desktopAccount().label)
        runtime.listAccountsError = MarmotKitError.Runtime(details: "busy")
        await AccountExit.leaveSignedOutAccount(accountIdHex: desktopAccount().accountIdHex.lowercased(), in: state)
        runtime.listAccountsError = nil

        let removal = await AccountExit.removeUnlinkedAccount(
            accountIdHex: desktopAccount().accountIdHex.lowercased(), in: state)

        #expect(runtime.wipedAccountRefs == [desktopAccount().label])
        #expect(removal.outcome?.keyPackageFailures.count == 1)
        #expect(removal.leftBehind == nil)
        #expect(!state.accounts.contains { $0.id == desktopAccount().label })
    }

    /// A delete that fails leaves the profile here and says so, so the notice can offer it again.
    @Test func aFailedDeleteOfAnUnlinkedProfileIsReportedAsFailed() async throws {
        let (runtime, state) = await twoProfiles()
        runtime.unlinkFromAnotherDevice(accountRef: desktopAccount().label)
        await AccountExit.leaveSignedOutAccount(accountIdHex: desktopAccount().accountIdHex.lowercased(), in: state)
        runtime.removeAccountError = MarmotKitError.Runtime(details: "storage busy")

        let removal = await AccountExit.removeUnlinkedAccount(
            accountIdHex: desktopAccount().accountIdHex.lowercased(), in: state)

        #expect(removal.leftBehind?.id == desktopAccount().label)
        #expect(state.accounts.contains { $0.id == desktopAccount().label })
        #expect(state.lastError != nil)
    }

    /// A wipe that returns has removed the profile (MDK's contract: the account ref is then
    /// invalid), even when its cleanup didn't finish and the list can't be read. The profile goes,
    /// and the report says what was left undone; there is nothing to retry.
    @Test func anIncompleteWipeStillRemovesTheUnlinkedProfile() async throws {
        let (runtime, state) = await twoProfiles()
        var incomplete = runtime.wipeOutcome
        incomplete.localCleanup = LocalCleanupReportFfi(completed: false, reason: "locked")
        runtime.wipeOutcome = incomplete
        runtime.unlinkFromAnotherDevice(accountRef: desktopAccount().label)
        await AccountExit.leaveSignedOutAccount(accountIdHex: desktopAccount().accountIdHex.lowercased(), in: state)
        runtime.onRemoveAccountMidFlight = { _ in runtime.listAccountsError = MarmotKitError.Runtime(details: "busy") }

        let removal = await AccountExit.removeUnlinkedAccount(
            accountIdHex: desktopAccount().accountIdHex.lowercased(), in: state)

        #expect(removal.outcome?.localCleanup.completed == false)
        #expect(removal.leftBehind == nil)
        #expect(!state.accounts.contains { $0.id == desktopAccount().label })
    }

    /// The same for the profile on screen: an incomplete wipe with an unreadable list still leaves
    /// it at once, rather than restoring a session for an account MDK no longer holds.
    @Test func anIncompleteWipeOfTheActiveProfileStillLeavesIt() async throws {
        let (runtime, state) = await twoProfiles()
        let desktop = try #require(state.activeAccount)
        var incomplete = runtime.wipeOutcome
        incomplete.localCleanup = LocalCleanupReportFfi(completed: false, reason: "disk")
        runtime.wipeOutcome = incomplete
        runtime.onRemoveAccountMidFlight = { _ in runtime.listAccountsError = MarmotKitError.Runtime(details: "disk") }

        let outcome = await state.removeAccount(desktop)

        #expect(outcome?.localCleanup.completed == false)
        #expect(!state.accounts.contains { $0.id == desktop.id })
        #expect(state.activeAccountId == Self.backupSummary.label)
    }

    /// A profile still listed here that MDK no longer holds (it answers `UnknownAccount`) is gone:
    /// deleting it finishes leaving it instead of restoring it.
    @Test func deletingAProfileMDKNoLongerHoldsFinishesLeavingIt() async throws {
        let (runtime, state) = await twoProfiles()
        let desktop = try #require(state.activeAccount)
        try await runtime.removeAccount(accountRef: desktop.accountRef)  // gone in MDK, still listed here

        _ = await state.removeAccount(desktop)

        #expect(!state.accounts.contains { $0.id == desktop.id })
        #expect(state.activeAccountId == Self.backupSummary.label)
    }

    /// The same when the read after still lists it (it lagged MDK): MDK said it holds no such
    /// account, so the profile goes rather than being offered for deletion again.
    @Test func aProfileMDKNoLongerHoldsGoesEvenWhenTheListStillHasIt() async throws {
        let (runtime, state) = await twoProfiles()
        let desktop = try #require(state.activeAccount)
        runtime.listedAccountsOverride = try runtime.listAccounts()
        try await runtime.removeAccount(accountRef: desktop.accountRef)  // gone in MDK, still listed

        _ = await state.removeAccount(desktop)

        #expect(!state.accounts.contains { $0.id == desktop.id })
        #expect(state.activeAccountId == Self.backupSummary.label)
    }

    /// A focus read that sees a profile merely signed out (a Sign Out still finishing) doesn't treat
    /// it as unlinked: no false unlink notice, no Delete Everything wipe.
    @Test func aFocusRefreshLeavesAPlainSignOutAlone() async throws {
        let (runtime, state) = await twoProfiles()
        _ = try await runtime.signOut(accountRef: desktopAccount().label, deleteKeyPackages: false)

        await state.refreshAccountProfiles()

        // The unlink path isn't taken: the Sign Out that signed it out moves the app on itself.
        #expect(state.activeAccountId == desktopAccount().label)
        #expect(state.accounts.first { $0.id == desktopAccount().label }?.unlinked == false)
    }

    /// An unlink that lands while the refresh waits on a relay is caught by its final read.
    @Test func aMissedUnlinkDuringTheRelayRefreshIsLeftByItsFinalRead() async throws {
        let (runtime, state) = await twoProfiles()
        let relayWait = AsyncFfiGate()
        relayWait.isEnabled = true
        runtime.onRefreshProfile = { _ in await relayWait.passIfArmed() }
        let refreshing = Task { await state.refreshAccountProfiles() }
        await relayWait.waitUntilReached()
        runtime.unlinkFromAnotherDevice(accountRef: desktopAccount().label)  // nothing observes the event
        relayWait.release()
        await refreshing.value

        #expect(state.activeAccountId == Self.backupSummary.label)
        #expect(state.chatsByAccount[desktopAccount().label]?.isEmpty ?? true)
    }

    /// A refresh still waiting on a relay doesn't hold up the next focus's check for a missed unlink.
    @Test func aMissedUnlinkIsLeftWhileAnEarlierRefreshWaitsOnARelay() async throws {
        let (runtime, state) = await twoProfiles()
        runtime.profileRefreshDelaysByAccountId[Self.backupSummary.accountIdHex] = 30_000_000_000
        let earlier = Task { await state.refreshAccountProfiles() }
        await Self.waitUntil { state.isRefreshingAccountProfiles }
        runtime.unlinkFromAnotherDevice(accountRef: desktopAccount().label)  // nothing observes the event

        await state.refreshAccountProfiles()

        #expect(state.activeAccountId == Self.backupSummary.label)
        earlier.cancel()
        await earlier.value
    }

    /// Once MDK has wiped the profile on screen, an account list that can't be read must not bring
    /// its session back: the app moves on as if the list had been read, and the delete went through,
    /// so there is no error to show.
    @Test func aWipeWhoseListCantBeReadStillLeavesTheProfile() async throws {
        let (runtime, state) = await twoProfiles()
        let desktop = try #require(state.activeAccount)
        runtime.onRemoveAccountMidFlight = { _ in runtime.listAccountsError = MarmotKitError.Runtime(details: "busy") }

        _ = await state.removeAccount(desktop)

        #expect(runtime.wipedAccountRefs == [desktop.accountRef])
        #expect(!state.accounts.contains { $0.id == desktop.id })
        #expect(state.activeAccountId == Self.backupSummary.label)
        #expect(state.lastError == nil)
    }

    /// A read after the wipe that still lists the profile (it lagged MDK) doesn't bring it back:
    /// MDK's wipe returned, so the profile is gone.
    @Test func aWipeWhoseListStillHasTheProfileStillLeavesIt() async throws {
        let (runtime, state) = await twoProfiles()
        let desktop = try #require(state.activeAccount)
        let listedBefore = try runtime.listAccounts()
        runtime.onRemoveAccountMidFlight = { _ in runtime.listedAccountsOverride = listedBefore }

        _ = await state.removeAccount(desktop)

        #expect(runtime.wipedAccountRefs == [desktop.accountRef])
        #expect(!state.accounts.contains { $0.id == desktop.id })
        #expect(state.activeAccountId == Self.backupSummary.label)
    }

    /// Two profiles unlinked at once: Delete Everything on the first brings the second's notice
    /// straight up. SwiftUI shows one alert at a time, so the first's wipe report waits for that
    /// notice to be answered instead of racing it.
    @Test func aWipeReportWaitsForTheNextUnlinkNotice() async throws {
        let (runtime, state) = await twoProfiles()
        var incomplete = runtime.wipeOutcome
        incomplete.localCleanup = LocalCleanupReportFfi(completed: false, reason: "locked")
        runtime.wipeOutcome = incomplete
        let session = SessionState()
        for summary in [desktopAccount(), Self.backupSummary] {
            let id = summary.accountIdHex.lowercased()
            runtime.unlinkFromAnotherDevice(accountRef: summary.label)
            session.deviceUnlinks.receive(DeviceUnlinkMonitor.Notice(accountIdHex: id, accountLabel: summary.label))
            await AccountExit.leaveSignedOutAccount(accountIdHex: id, in: state)
        }

        session.deviceUnlinks.dismiss()  // Delete Everything on the first
        let removal = await AccountExit.removeUnlinkedAccount(
            accountIdHex: desktopAccount().accountIdHex.lowercased(), in: state)
        session.reportWipe(removal.outcome)

        #expect(session.wipeReport != nil)
        #expect(session.deviceUnlinks.notice?.accountIdHex == Self.backupSummary.accountIdHex.lowercased())
        #expect(session.wipeReportToShow == nil)
        session.deviceUnlinks.dismiss()  // Later on the second
        #expect(session.wipeReportToShow == session.wipeReport)
    }

    /// Three profiles unlinked at once, the first two deleted in turn while the third's notice is
    /// up: both wipe reports are kept and shown one after the other once that notice is answered.
    @Test func wipeReportsQueueBehindAnUnlinkNotice() {
        let session = SessionState()
        for id in ["aa", "bb", "cc"] {
            session.deviceUnlinks.receive(DeviceUnlinkMonitor.Notice(accountIdHex: id, accountLabel: id))
        }
        let clean = WipeOutcomeFfi(
            groupsLeft: 0, groupLeaveFailures: [], keyPackagesDeleted: 0, keyPackageFailures: [],
            localCleanup: LocalCleanupReportFfi(completed: true, reason: nil), groupsLeftToSiblings: 0,
            siblingsNotReached: false)
        var first = clean
        first.siblingsNotReached = true
        var second = clean
        second.localCleanup = LocalCleanupReportFfi(completed: false, reason: "locked")

        session.deviceUnlinks.dismiss()  // Delete Everything on aa
        session.reportWipe(first)
        session.deviceUnlinks.dismiss()  // Delete Everything on bb
        session.reportWipe(second)

        #expect(session.wipeReportToShow == nil)  // cc's notice is up
        session.deviceUnlinks.dismiss()
        let shownFirst = session.wipeReportToShow
        session.dismissWipeReport()
        let shownSecond = session.wipeReportToShow
        session.dismissWipeReport()

        #expect(shownFirst?.lines == AccountWipeReport(outcome: first)?.lines)
        #expect(shownSecond?.lines == AccountWipeReport(outcome: second)?.lines)
        #expect(session.wipeReportToShow == nil)
    }

    /// The same for Sign Out: once MDK has signed the profile out, a failed read doesn't restore it.
    /// The sign-out went through, so there is no error to show.
    @Test func aSignOutWhoseListCantBeReadStillLeavesTheProfile() async throws {
        let (runtime, state) = await twoProfiles()
        let desktop = try #require(state.activeAccount)
        runtime.onSignOutAccountMidFlight = { _ in runtime.listAccountsError = MarmotKitError.Runtime(details: "busy") }

        await state.signOutAccount(desktop)

        #expect(state.accounts.first { $0.id == desktop.id }?.signedOut == true)
        #expect(state.activeAccountId == Self.backupSummary.label)
        #expect(state.lastError == nil)
    }

    /// An unlink whose event the app missed shows up at the next focus refresh as the profile on
    /// screen signed out, and the app leaves it then, before waiting on any relay.
    @Test func aFocusRefreshLeavesAnUnlinkTheEventMissed() async throws {
        let (runtime, state) = await twoProfiles()
        #expect(state.activeAccountId == desktopAccount().label)
        runtime.unlinkFromAnotherDevice(accountRef: desktopAccount().label)  // nothing observes the event
        runtime.profileRefreshDelaysByAccountId[desktopAccount().accountIdHex] = 30_000_000_000

        let refreshing = Task { await state.refreshAccountProfiles() }
        await Self.waitUntil(timeout: .seconds(5)) { state.activeAccountId == Self.backupSummary.label }
        #expect(state.activeAccountId == Self.backupSummary.label)  // while the relay read still waits
        refreshing.cancel()
        await refreshing.value

        #expect(state.activeAccountId == Self.backupSummary.label)
        #expect(state.accounts.first { $0.id == desktopAccount().label }?.signedOut == true)
        #expect(state.chatsByAccount[desktopAccount().label]?.isEmpty ?? true)
    }

    /// A profile left with Later stays here signed out, and signed-out profiles show nowhere else, so
    /// the notice comes back once a launch. Signing in to it raises it again even after Later.
    @Test func anUnlinkedProfileStillHereIsRaisedOnceALaunchAndOnSignIn() {
        let monitor = DeviceUnlinkMonitor()
        let unlinked = AccountItem(
            id: "jeff", accountRef: "jeff", displayName: "Jeff", accountIdHex: "AA", signedOut: true, unlinked: true)
        let signedOut = AccountItem(
            id: "lab", accountRef: "lab", displayName: "Lab", accountIdHex: "bb", signedOut: true)

        monitor.remind(about: [unlinked, signedOut])
        #expect(monitor.notice?.accountIdHex == "aa")
        monitor.dismiss()
        #expect(monitor.notice == nil)

        monitor.remind(about: [unlinked, signedOut])
        #expect(monitor.notice == nil)

        monitor.present(unlinked)
        #expect(monitor.notice?.accountIdHex == "aa")
    }

    /// The live event counts as this launch's notice, so the reminder doesn't repeat it.
    @Test func theLiveEventCountsAsThisLaunchsReminder() {
        let monitor = DeviceUnlinkMonitor()
        monitor.receive(.init(accountIdHex: "aa", accountLabel: "jeff"))
        monitor.dismiss()

        monitor.remind(about: [
            AccountItem(
                id: "jeff", accountRef: "jeff", displayName: "Jeff", accountIdHex: "aa", signedOut: true,
                unlinked: true)
        ])

        #expect(monitor.notice == nil)
    }

    /// Signing in with the key of a profile another device unlinked hands that profile back, so the
    /// sign-in pane can offer to delete it, rather than ending in an error with no way forward.
    @Test func signingInToAnUnlinkedProfileHandsItBack() async throws {
        var summary = desktopAccount()
        summary.signedOut = true
        summary.unlinked = true
        let runtime = FakeMarmotRuntime(accounts: [summary])
        runtime.beginOnboardingError = MarmotKitError.AccountUnlinked(accountRef: summary.label)
        let state = WorkspaceState(clientFactory: { runtime })

        await state.bootstrap()
        state.showLogin()
        state.loginIdentity = "nsec1desktop"
        let unlinked = await state.login()

        #expect(unlinked?.accountRef == summary.label)
        #expect(unlinked?.unlinked == true)
        #expect(
            state.lastError == UserFacingError.message(for: MarmotKitError.AccountUnlinked(accountRef: summary.label)))
    }

    @Test func withoutDeviceGroupsItDoesNotSubscribe() async {
        let runtime = FakeMarmotRuntime(accounts: [])
        let monitor = DeviceUnlinkMonitor()

        await monitor.observe(runtime)

        #expect(runtime.eventHub.subscriberCount == 0)
    }

    /// Desktop (on screen) and Backup, signed in with notifications on, each with one delivered alert.
    private func unlinkHarness() async -> (FakeMarmotRuntime, WorkspaceState, FakeLocalNotificationCenter) {
        let desktop = desktopAccount()
        let runtime = FakeMarmotRuntime(accounts: [desktop, Self.backupSummary])
        runtime.deviceGroupsEnabled = true
        runtime.notificationSettings = notificationSettings(for: desktop, localEnabled: true)
        let notifications = FakeLocalNotificationCenter(status: .authorized)
        let state = WorkspaceState(
            localNotificationCenter: notifications,
            appActivityProvider: { false },
            clientFactory: { runtime }
        )
        await state.bootstrap()
        await state.handleNotificationUpdate(
            notificationUpdate(account: desktop, notificationKey: "desktop", senderName: "Alice", previewText: "D"))
        await state.handleNotificationUpdate(
            notificationUpdate(
                account: Self.backupSummary, notificationKey: "backup", senderName: "Bob", previewText: "B"))
        return (runtime, state, notifications)
    }

    private static func seededAlert(_ identifier: String, accountIdHex: String) -> LocalNotificationRequest {
        LocalNotificationRequest(
            identifier: identifier, title: "Alice", body: "Old", threadIdentifier: "group-1",
            userInfo: ["accountIdHex": accountIdHex, "groupIdHex": "group-1"])
    }

    /// Issue #1094: when another device removes this Mac, its alerts leave Notification Center and
    /// other accounts' stay.
    @Test func liveUnlinkWithdrawsOnlyTheUnlinkedAccountsNotifications() async throws {
        let (runtime, state, notifications) = await unlinkHarness()
        let desktopId = desktopAccount().accountIdHex.lowercased()
        let monitor = DeviceUnlinkMonitor()
        let observing = Task {
            await monitor.observe(runtime) { accountIdHex in
                await AccountExit.leaveSignedOutAccount(accountIdHex: accountIdHex, in: state)
            }
        }
        defer { observing.cancel() }
        await Self.waitUntil { runtime.eventHub.subscriberCount == 1 }

        runtime.unlinkFromAnotherDevice(accountRef: desktopAccount().label)
        await Self.waitUntil { monitor.notice?.accountIdHex == desktopId }
        await monitor.finishLeaving(desktopId)

        #expect(notifications.deliveredRequests.map(\.identifier) == ["backup"])
    }

    /// Issue #1094: an unlink whose live event was missed is caught by the focus refresh, for the
    /// profile on screen and for a background one, including one an unrelated reload saw first.
    @Test(arguments: [false, true])
    func missedUnlinkIsWithdrawnOnRefresh(ofBackgroundAccount background: Bool) async throws {
        let (runtime, state, notifications) = await unlinkHarness()
        let unlinked = background ? Self.backupSummary : desktopAccount()

        runtime.unlinkFromAnotherDevice(accountRef: unlinked.label)
        if background {
            _ = try await state.accountRoster.reload(from: runtime)
        }
        await state.refreshAccountProfiles()

        #expect(notifications.deliveredRequests.map(\.identifier) == [background ? "desktop" : "backup"])
        if background {
            #expect(state.activeAccountId == desktopAccount().label)
        }
    }

    /// Issue #1094: alerts left from before the quit go at launch for a profile already unlinked,
    /// whether the launch reaches a signed-in profile or, with none left, onboarding.
    @Test(arguments: [false, true])
    func previouslyUnlinkedAccountsNotificationsAreWithdrawnAtLaunch(soleProfile: Bool) async throws {
        var unlinkedDesktop = desktopAccount()
        unlinkedDesktop.signedOut = true
        unlinkedDesktop.unlinked = true
        let runtime = FakeMarmotRuntime(
            accounts: soleProfile ? [unlinkedDesktop] : [unlinkedDesktop, Self.backupSummary])
        let notifications = FakeLocalNotificationCenter(status: .authorized)
        notifications.seedDelivered(Self.seededAlert("stale", accountIdHex: unlinkedDesktop.accountIdHex.uppercased()))
        notifications.seedDelivered(Self.seededAlert("other", accountIdHex: Self.backupSummary.accountIdHex))
        let state = WorkspaceState(
            localNotificationCenter: notifications,
            appActivityProvider: { false },
            clientFactory: { runtime }
        )

        await state.bootstrap()

        #expect(state.phase == (soleProfile ? .onboarding : .ready))
        #expect(notifications.deliveredRequests.map(\.identifier) == ["other"])
    }

    /// Issue #1094: a sign-out that fails after the unlink (an unreadable account list) still
    /// withdraws the account's notifications.
    @Test func unlinkWithdrawsNotificationsEvenWhenTeardownFails() async throws {
        let (runtime, state, notifications) = await unlinkHarness()

        runtime.unlinkFromAnotherDevice(accountRef: desktopAccount().label)
        runtime.listAccountsError = MarmotKitError.Runtime(details: "storage busy")
        await AccountExit.leaveSignedOutAccount(accountIdHex: desktopAccount().accountIdHex, in: state)

        #expect(notifications.deliveredRequests.map(\.identifier) == ["backup"])
    }

    /// Issue #1094: an alert still being prepared when its account is unlinked, or unlinked and
    /// deleted, is never posted.
    @Test(arguments: [false, true])
    func notificationInPreparationIsDroppedOnUnlink(thenDeleted: Bool) async throws {
        let (runtime, state, notifications) = await unlinkHarness()
        let desktop = desktopAccount()
        runtime.notificationSettingsGateEnabled = true
        let incoming = Task {
            await state.handleNotificationUpdate(
                notificationUpdate(account: desktop, notificationKey: "late", senderName: "Alice", previewText: "Late"))
        }
        await Self.waitUntil { runtime.didReachNotificationSettingsGate }

        runtime.unlinkFromAnotherDevice(accountRef: desktop.label)
        await AccountExit.leaveSignedOutAccount(accountIdHex: desktop.accountIdHex, in: state)
        if thenDeleted {
            _ = await AccountExit.removeUnlinkedAccount(accountIdHex: desktop.accountIdHex.lowercased(), in: state)
            #expect(!state.accounts.contains { $0.accountIdHex == desktop.accountIdHex })
        }
        runtime.releaseNotificationSettingsGate()
        await incoming.value

        #expect(!notifications.postedRequests.map(\.identifier).contains("late"))
        #expect(notifications.deliveredRequests.map(\.identifier) == ["backup"])
    }

    /// Issue #1094: an alert whose post was already under way when the unlink landed is withdrawn
    /// by its own identifier once the post returns, delivered or not.
    @Test func notificationPostedDuringUnlinkIsWithdrawnByIdentifier() async throws {
        let (runtime, state, notifications) = await unlinkHarness()
        let desktop = desktopAccount()
        notifications.postGateEnabled = true
        let posting = Task {
            await state.handleNotificationUpdate(
                notificationUpdate(account: desktop, notificationKey: "raced", senderName: "Alice", previewText: "R"))
        }
        await Self.waitUntil { notifications.didReachPostGate }

        runtime.unlinkFromAnotherDevice(accountRef: desktop.label)
        await AccountExit.leaveSignedOutAccount(accountIdHex: desktop.accountIdHex, in: state)
        notifications.releasePostGate()
        await posting.value

        #expect(notifications.deliveredRequests.map(\.identifier) == ["backup"])
        #expect(notifications.removedExplicitIdentifiers == ["raced"])
    }

    /// Issue #1094: an unlink event for an account the roster already dropped still withdraws its
    /// notifications.
    @Test func leaveSignedOutAccountWithdrawsNotificationsOfAnAccountAlreadyGone() async throws {
        let runtime = FakeMarmotRuntime(accounts: [Self.backupSummary])
        let notifications = FakeLocalNotificationCenter(status: .authorized)
        let removedId = desktopAccount().accountIdHex
        notifications.seedDelivered(Self.seededAlert("orphan", accountIdHex: removedId))
        let state = WorkspaceState(
            localNotificationCenter: notifications,
            appActivityProvider: { false },
            clientFactory: { runtime }
        )
        await state.bootstrap()

        await AccountExit.leaveSignedOutAccount(accountIdHex: removedId.uppercased(), in: state)

        #expect(notifications.deliveredRequests.isEmpty)
    }

    /// Issue #1094: deleting an unlinked profile before any refresh swept it withdraws its alerts:
    /// once it is gone, no later sweep can find it.
    @Test func deletingAnUnlinkedAccountWithdrawsItsNotifications() async throws {
        let (runtime, state, notifications) = await unlinkHarness()

        runtime.unlinkFromAnotherDevice(accountRef: Self.backupSummary.label)
        _ = try await state.accountRoster.reload(from: runtime)
        _ = await AccountExit.removeUnlinkedAccount(accountIdHex: Self.backupSummary.accountIdHex, in: state)

        #expect(notifications.deliveredRequests.map(\.identifier) == ["desktop"])
    }
}

struct NotificationIdentifierMatchingTests {
    @Test func matchesAnyTargetAccountOnceCaseInsensitivelyAndIgnoresOtherOrMalformedEntries() {
        let delivered: [(identifier: String, userInfo: [AnyHashable: Any])] = [
            ("exact-lower", ["accountIdHex": "abcdef1234567890"]),
            ("exact-lower", ["accountIdHex": "abcdef1234567890"]),
            ("mixed-trimmed", ["accountIdHex": "  AbCdEf1234567890 \n"]),
            ("second-target", ["accountIdHex": "2222"]),
            ("other-account", ["accountIdHex": "1111111111111111"]),
            ("missing-key", ["groupIdHex": "g1"]),
            ("blank-value", ["accountIdHex": "   "]),
            ("non-string-value", ["accountIdHex": 12345]),
        ]

        let matched = MacLocalNotificationCenter.notificationIdentifiers(
            matchingAccountIdHexes: ["ABCDEF1234567890", "2222", "  "],
            in: delivered
        )

        #expect(matched == ["exact-lower", "mixed-trimmed", "second-target"])
    }

    @Test func explicitIdentifiersAreIncludedWithoutDuplicates() {
        let delivered: [(identifier: String, userInfo: [AnyHashable: Any])] = [
            ("already-delivered", ["accountIdHex": "abcdef"]),
            ("other-account", ["accountIdHex": "111111"]),
        ]

        let matched = MacLocalNotificationCenter.notificationIdentifiers(
            matchingAccountIdHexes: ["abcdef"],
            in: delivered,
            includingIdentifiers: ["already-delivered", "just-posted", "", "just-posted"]
        )

        #expect(matched == ["already-delivered", "just-posted"])
    }
}

struct DeviceUnlinkPresentationTests {
    @Test func theAlertNamesTheProfileWhenItHasOne() {
        #expect(DeviceUnlinkPresentation.message(accountName: "Jeff").contains("Jeff"))
        let unnamed = DeviceUnlinkPresentation.message(accountName: nil)
        #expect(DeviceUnlinkPresentation.message(accountName: "  ") == unnamed)
        #expect(!unnamed.contains("%@"))
    }
}

/// Chat history copied from another of the account's devices: where it ends in the transcript, what
/// the marker calls its source, and the "bringing earlier messages" progress.
@MainActor
struct ImportedHistoryTests {
    private static func item(_ id: String, _ source: MessageImportSource?) -> TimelineMessageDisplayItem {
        TimelineMessageDisplayItem(
            message: MessageItem(
                id: id, importSource: source, senderName: "Jeff", body: id, sentAt: Date(), isOutgoing: false),
            dayLabel: nil)
    }

    private static let context = TranscriptRowContext(
        canVoteInPolls: true, showsDebugMetadata: false, isSelectionMode: false, localeIdentifier: "en",
        referenceDay: 0, isDirect: false)

    @Test func theBoundaryMarksTheFirstLiveRowAfterImportedOnes() {
        let phone = MessageImportSource.device(slotIdHex: "a", label: "iPhone")
        let rows = TranscriptRow.rows(
            displayItems: [
                Self.item("old-1", phone), Self.item("old-2", phone), Self.item("live", nil),
                Self.item("later", nil),
            ],
            paging: .empty,
            pendingOutgoingRows: [],
            unreadDividerMessageId: nil,
            context: Self.context
        )
        let marked = rows.compactMap { row -> (String, MessageImportSource?)? in
            guard case .message(let item, _, _, _, let importedAbove, _, _) = row else { return nil }
            return (item.message.id, importedAbove)
        }
        #expect(marked.map(\.0) == ["old-1", "old-2", "live", "later"])
        #expect(marked.map(\.1) == [nil, nil, phone, nil])
    }

    @Test func anImportedRowNamesItsSource() {
        #expect(
            MessageItem.importSource(
                provenance: .backup(
                    source: BackupHistorySourceFfi(
                        recoveryPublicKeyHex: "", backupIdHex: "", headSha256Hex: "", writtenAt: 0)), importedFrom: nil)
                == .backup)
        #expect(
            MessageItem.importSource(
                provenance: .device(deviceSlotIdHex: "s"),
                importedFrom: HistoryImportSourceFfi(deviceSlotIdHex: "s", deviceLabel: "iPhone"))
                == .device(slotIdHex: "s", label: "iPhone"))
        #expect(MessageItem.importSource(provenance: nil, importedFrom: nil) == nil)
    }

    /// The marker follows renames: the roster's current name wins over the one the rows carried.
    @Test func theDeviceNameFollowsTheRoster() async {
        let runtime = FakeMarmotRuntime(accounts: [])
        runtime.deviceGroupsEnabled = true
        let slot = String(repeating: "b", count: 64)
        var phone = DeviceLinkingTests.makeDevice("b")
        phone.label = "Jeff's iPhone"
        runtime.deviceLinking.devices = [phone]
        let model = DeviceLinkingViewModel(accountRef: "a", accountIdHex: "a", runtime: runtime)
        await model.refreshAll()

        #expect(model.deviceName(for: .device(slotIdHex: slot, label: "iPhone")) == "Jeff's iPhone")
        #expect(model.deviceName(for: .device(slotIdHex: "gone", label: "Old")) == "Old")
        #expect(model.deviceName(for: .device(slotIdHex: "gone", label: "")) == nil)
        #expect(model.deviceName(for: .backup) == nil)
        #expect(
            ImportedHistoryDivider.text(source: .backup, deviceName: nil)
                != ImportedHistoryDivider.text(
                    source: .device(slotIdHex: slot, label: ""), deviceName: nil))
    }

    @Test func historyImportsAreReadPerChatAndOnTheirEvent() async {
        let runtime = FakeMarmotRuntime(accounts: [])
        runtime.deviceGroupsEnabled = true
        let account = AccountItem.samples[0]
        let model = DeviceLinkingViewModel(
            accountRef: account.accountRef, accountIdHex: account.accountIdHex, runtime: runtime)
        model.start()
        defer { model.stop() }
        await DeviceLinkingTests.waitUntil { runtime.eventHub.subscriberCount == 1 }

        runtime.deviceLinking.historyImports = [
            ChatHistoryImportFfi(groupIdHex: "ABC", state: .receiving(retrying: true))
        ]
        runtime.eventHub.emit(.chatHistoryImportsChanged(accountIdHex: account.accountIdHex, accountLabel: "jeff"))
        await DeviceLinkingTests.waitUntil { model.historyImportState(groupIdHex: "abc") != nil }

        #expect(model.historyImportState(groupIdHex: "abc") == .receiving(retrying: true))
    }
}

/// A linking call's reply can be older than the snapshot an event read already showed.
@MainActor
struct DeviceLinkActionReplyTests {
    @Test func aLateReplyDoesNotPutBackAnOlderSnapshot() async {
        let runtime = FakeMarmotRuntime(accounts: [])
        runtime.deviceGroupsEnabled = true
        runtime.deviceLinking.snapshot.prompts = [
            DeviceLinkPromptFfi(promptId: "p1", slotIdHex: nil, requestedAt: 0, state: .comparing(code: []))
        ]
        let model = DeviceLinkingViewModel(
            accountRef: "a",
            accountIdHex: "a",
            runtime: runtime,
            requestLedger: DeviceLinkRequestLedger(defaults: EphemeralUserDefaults()),
            ownerAuthenticator: FakeDeviceOwnerAuthenticator(result: .authenticated),
            linkApprovalDelay: {}
        )
        await model.refreshAll()
        #expect(model.prompt(id: "p1") != nil)
        model.showPrompt("p1")
        #expect(await model.confirmNewDeviceIsWithMe(promptId: "p1"))
        await DeviceLinkingTests.waitUntil { model.isLinkEnabled(for: "p1") }

        runtime.deviceLinking.linkReplyGate.isEnabled = true
        let linking = Task {
            await model.link(promptId: "p1", label: "Phone", addToAllChats: true, bringHistory: false)
        }
        await runtime.deviceLinking.linkReplyGate.waitUntilReached()
        // The link's event is read first and shows the prompt gone; the read after the reply fails.
        runtime.deviceLinking.snapshot.prompts = []
        await model.refreshAll()
        #expect(model.prompt(id: "p1") == nil)
        runtime.deviceLinking.error = MarmotKitError.Runtime(details: "relay unreachable")
        runtime.deviceLinking.linkReplyGate.release()
        await linking.value

        #expect(model.prompt(id: "p1") == nil)
    }
}

/// Naming this device, so no device is ever listed unnamed.
@MainActor
struct ThisDeviceNameTests {
    @Test func aNameGivenWhileUnnamedIsWrittenOnceTheRosterListsThisDevice() async {
        let runtime = FakeMarmotRuntime(accounts: [])
        runtime.deviceGroupsEnabled = true
        runtime.deviceLinking.devices = [DeviceLinkingTests.makeDevice("a", thisDevice: true)]
        let model = DeviceLinkingViewModel(accountRef: "a", accountIdHex: "a", runtime: runtime)
        #expect(model.thisDeviceNeedsName)

        model.nameThisDevice("  Studio Mac ")
        await DeviceLinkingTests.waitUntil { model.thisDevice?.label == "Studio Mac" }

        #expect(runtime.deviceLinking.renames.map(\.label) == ["Studio Mac"])
        #expect(!model.thisDeviceNeedsName)
    }

    /// iOS names a device it approves "New Device"; saving a name over it renames it outright.
    @Test func savingANameOverAnExistingOneRenamesIt() async {
        let runtime = FakeMarmotRuntime(accounts: [])
        runtime.deviceGroupsEnabled = true
        var me = DeviceLinkingTests.makeDevice("a", thisDevice: true)
        me.label = "New Device"
        runtime.deviceLinking.devices = [me]
        let model = DeviceLinkingViewModel(accountRef: "a", accountIdHex: "a", runtime: runtime)
        await model.refreshAll()

        model.saveThisDeviceName(" Studio Mac ")
        await DeviceLinkingTests.waitUntil { model.thisDevice?.label == "Studio Mac" }

        #expect(runtime.deviceLinking.renames.map(\.label) == ["Studio Mac"])
    }

    /// Saved before the roster is read, the typed name still replaces "New Device" once it arrives.
    @Test func aNameSavedBeforeTheRosterArrivesStillReplacesNewDevice() async {
        let runtime = FakeMarmotRuntime(accounts: [])
        runtime.deviceGroupsEnabled = true
        var me = DeviceLinkingTests.makeDevice("a", thisDevice: true)
        me.label = "New Device"
        runtime.deviceLinking.devices = [me]
        let model = DeviceLinkingViewModel(accountRef: "a", accountIdHex: "a", runtime: runtime)
        #expect(model.thisDevice == nil)

        model.saveThisDeviceName("Studio Mac")
        await DeviceLinkingTests.waitUntil { model.thisDevice?.label == "Studio Mac" }

        #expect(runtime.deviceLinking.renames.map(\.label) == ["Studio Mac"])
    }

    /// Two saves while the roster loads: the second name is the one written.
    @Test func aSecondSaveWhileTheRosterLoadsWins() async {
        let runtime = FakeMarmotRuntime(accounts: [])
        runtime.deviceGroupsEnabled = true
        var me = DeviceLinkingTests.makeDevice("a", thisDevice: true)
        me.label = "New Device"
        runtime.deviceLinking.devices = [me]
        let model = DeviceLinkingViewModel(accountRef: "a", accountIdHex: "a", runtime: runtime)
        runtime.deviceLinking.devicesReadGate.isEnabled = true

        model.saveThisDeviceName("Mac")
        await runtime.deviceLinking.devicesReadGate.waitUntilReached()
        model.saveThisDeviceName("Studio Mac")
        runtime.deviceLinking.devicesReadGate.release()
        await DeviceLinkingTests.waitUntil { model.thisDevice?.label == "Studio Mac" }

        #expect(runtime.deviceLinking.renames.map(\.label) == ["Studio Mac"])
    }

    /// A typed name that fails says so, and the next one that saves clears it.
    @Test func aSavedNameClearsTheErrorAnEarlierOneLeft() async {
        let runtime = FakeMarmotRuntime(accounts: [])
        runtime.deviceGroupsEnabled = true
        runtime.deviceLinking.devices = [DeviceLinkingTests.makeDevice("a", thisDevice: true)]
        let model = DeviceLinkingViewModel(accountRef: "a", accountIdHex: "a", runtime: runtime)
        await model.refreshAll()

        runtime.deviceLinking.nextActionError = MarmotKitError.Runtime(details: "storage closed")
        model.saveThisDeviceName("Mac")
        await DeviceLinkingTests.waitUntil { model.actionError != nil }
        model.saveThisDeviceName("Studio Mac")
        await DeviceLinkingTests.waitUntil { model.thisDevice?.label == "Studio Mac" }

        #expect(model.actionError == nil)
    }

    /// A rename of this Mac from Settings joins the same writer, so a name still being written from
    /// Name This Mac can't land after it. Meanwhile this Mac's other settings stay disabled.
    @Test func aSettingsRenameReplacesAWaitingName() async {
        let runtime = FakeMarmotRuntime(accounts: [])
        runtime.deviceGroupsEnabled = true
        var me = DeviceLinkingTests.makeDevice("a", thisDevice: true)
        me.label = "New Device"
        runtime.deviceLinking.devices = [me]
        let model = DeviceLinkingViewModel(accountRef: "a", accountIdHex: "a", runtime: runtime)
        await model.refreshAll()

        runtime.deviceLinking.renameGate.isEnabled = true
        model.saveThisDeviceName("Studio Mac")
        await runtime.deviceLinking.renameGate.waitUntilReached()
        #expect(model.isBusy(.device(slotIdHex: me.slotIdHex)))
        #expect(await model.rename(slotIdHex: me.slotIdHex, label: "Office Mac"))
        runtime.deviceLinking.renameGate.release()
        await DeviceLinkingTests.waitUntil { runtime.deviceLinking.renames.count == 2 }
        await DeviceLinkingTests.waitUntil { !model.isBusy(.device(slotIdHex: me.slotIdHex)) }

        #expect(runtime.deviceLinking.renames.map(\.label) == ["Studio Mac", "Office Mac"])
        #expect(model.thisDevice?.label == "Office Mac")
        #expect(model.actionError == nil)
    }

    /// A group that stays busy past the retries lets the name go and says so, so Save and this
    /// Mac's settings come back.
    @Test func aNameStillBusyAfterTheRetriesIsDroppedWithAnError() async {
        let runtime = FakeMarmotRuntime(accounts: [])
        runtime.deviceGroupsEnabled = true
        var me = DeviceLinkingTests.makeDevice("a", thisDevice: true)
        me.label = "New Device"
        runtime.deviceLinking.devices = [me]
        let model = DeviceLinkingViewModel(
            accountRef: "a", accountIdHex: "a", runtime: runtime, nameRetries: 3, nameRetryDelay: .milliseconds(10))
        await model.refreshAll()
        runtime.deviceLinking.renameError = MarmotKitError.Runtime(
            details: DeviceLinkPresentation.refusalPrefix + "device_group_busy")

        model.saveThisDeviceName("Studio Mac")
        await DeviceLinkingTests.waitUntil { model.actionError != nil }

        #expect(!model.isBusy(.device(slotIdHex: me.slotIdHex)))
        #expect(model.thisDevice?.label == "New Device")
    }

    /// Settings can clear this Mac's name, as MDK allows, through the same writer.
    @Test func settingsCanClearThisMacsName() async {
        let runtime = FakeMarmotRuntime(accounts: [])
        runtime.deviceGroupsEnabled = true
        var me = DeviceLinkingTests.makeDevice("a", thisDevice: true)
        me.label = "Mac"
        runtime.deviceLinking.devices = [me]
        let model = DeviceLinkingViewModel(accountRef: "a", accountIdHex: "a", runtime: runtime)
        await model.refreshAll()

        #expect(await model.rename(slotIdHex: me.slotIdHex, label: "  "))
        await DeviceLinkingTests.waitUntil { model.thisDevice?.label == "" }

        #expect(runtime.deviceLinking.renames.map(\.label) == [""])
    }

    @Test func aNameSomeoneElseGaveFirstStands() async {
        let runtime = FakeMarmotRuntime(accounts: [])
        runtime.deviceGroupsEnabled = true
        var me = DeviceLinkingTests.makeDevice("a", thisDevice: true)
        me.label = "Named Elsewhere"
        runtime.deviceLinking.devices = [me]
        let model = DeviceLinkingViewModel(accountRef: "a", accountIdHex: "a", runtime: runtime)

        model.nameThisDevice("Mac")
        await DeviceLinkingTests.waitUntil { model.thisDevice != nil }
        await DeviceLinkingTests.waitUntil(timeout: .milliseconds(200)) { false }

        #expect(runtime.deviceLinking.renames.isEmpty)
    }
}

/// A link request for a profile that isn't active surfaces as a non-intrusive notice without
/// raising modal alerts or switching profiles unasked (#1091).
@MainActor
struct ProfileLinkRequestsMonitorTests: WorkspaceTestSupport {
    private static let active = AccountItem.samples[0]
    private static let other = AccountItem.samples[1]

    private func makeRuntime() -> FakeMarmotRuntime {
        let runtime = FakeMarmotRuntime(accounts: [])
        runtime.deviceGroupsEnabled = true
        runtime.deviceLinking.snapshot = DeviceLinkSnapshotFfi(
            newDevice: nil,
            prompts: [DeviceLinkPromptFfi(promptId: "p1", slotIdHex: nil, requestedAt: 0, state: .preparing)],
            moves: [], deviceGroupStalled: false)
        return runtime
    }

    @Test func anotherProfilesRequestSurfacesForNoticeWithoutModalAlertAndSurfacesRepeatedRequests() async {
        let runtime = makeRuntime()
        let ledger = DeviceLinkRequestLedger(defaults: EphemeralUserDefaults())
        let clock = MutableTestClock(Date(timeIntervalSince1970: 1_760_000_000))
        let monitor = ProfileLinkRequestsMonitor()
        let accounts = [Self.active, Self.other]
        let observing = Task {
            await monitor.observe(runtime, accounts: { accounts }, requestLedger: ledger, now: { clock.now })
        }
        defer { observing.cancel() }
        await Self.waitUntil { monitor.pending.count == 2 }

        // In-progress request surfaces as ordinary Review notice, not recorded in repeated-request ledger yet.
        let initial = monitor.requests(excluding: Self.active.accountIdHex, accounts: accounts)
        #expect(initial.map(\.accountIdHex) == [Self.other.accountIdHex.lowercased()])
        #expect(initial.map(\.profileName) == [Self.other.displayName])
        #expect(initial.map(\.hasRepeatedRequests) == [false])
        #expect(ledger.recentPromptIds(accountIdHex: Self.other.accountIdHex, now: clock.now).isEmpty)

        // Two ended unanswered prompts on the inactive profile surface a repeated-request warning
        // even when no active prompt remains.
        runtime.deviceLinking.snapshot.prompts = [
            DeviceLinkPromptFfi(
                promptId: "ended-1", slotIdHex: nil, requestedAt: 1_760_000_000, state: .ended(reason: .timedOut)),
            DeviceLinkPromptFfi(
                promptId: "ended-2", slotIdHex: nil, requestedAt: 1_760_000_120, state: .ended(reason: .timedOut)),
        ]
        runtime.eventHub.emit(.deviceLinkChanged(accountIdHex: Self.other.accountIdHex, accountLabel: "other"))
        await Self.waitUntil {
            monitor.requests(excluding: Self.active.accountIdHex, accounts: accounts)
                .first?.hasRepeatedRequests == true
        }
        let repeated = monitor.requests(excluding: Self.active.accountIdHex, accounts: accounts)
        #expect(repeated.map(\.accountIdHex) == [Self.other.accountIdHex.lowercased()])
        #expect(repeated.map(\.hasRepeatedRequests) == [true])
    }

    @Test func explicitRepeatedRequestsActionOnInactiveProfileRoutesToCompromiseFlowAfterSwitch() async {
        let runtime = makeRuntime()
        let slot = String(repeating: "9", count: 64)
        runtime.deviceLinking.snapshot.prompts = [
            DeviceLinkPromptFfi(
                promptId: "p-active", slotIdHex: slot, requestedAt: 1_760_000_000, state: .preparing)
        ]
        let session = SessionState()
        let preferences = AppPreferencesStore.makeEphemeral()
        let ledger = DeviceLinkRequestLedger(defaults: preferences.defaults)
        let now = Date(timeIntervalSince1970: 1_760_000_060)
        ledger.record(promptId: "e1", accountIdHex: Self.other.accountIdHex, occurredAt: now, now: now)
        ledger.record(promptId: "e2", accountIdHex: Self.other.accountIdHex, occurredAt: now, now: now)

        session.requestRepeatedLinkRequestsAction(forAccountIdHex: Self.other.accountIdHex)
        await session.activate(
            account: Self.other,
            runtime: runtime,
            connectivityAvailable: true,
            preferences: preferences
        )
        defer { Task { await session.deactivate() } }

        await Self.waitUntil { session.accountScope?.deviceLinking.presentedSheet == .compromiseWarning }
        #expect(runtime.deviceLinking.declinedPromptIds == ["p-active"])
        #expect(runtime.deviceLinking.answers.map(\.slotIdHex) == [slot])
        #expect(runtime.deviceLinking.answers.map(\.response) == [.reject])
    }

    @Test func explicitReviewOfAnotherProfileOpensItsPromptOnceAfterAccountSwitch() async {
        let runtime = makeRuntime()
        let session = SessionState()
        let preferences = AppPreferencesStore.makeEphemeral()

        // Clicking Review on an inactive profile's notice requests a one-shot prompt open.
        session.requestLinkPromptReview(forAccountIdHex: Self.other.accountIdHex)
        await session.activate(
            account: Self.other,
            runtime: runtime,
            connectivityAvailable: true,
            preferences: preferences
        )
        defer { Task { await session.deactivate() } }

        await Self.waitUntil { session.accountScope?.deviceLinking.presentedSheet == .prompt(id: "p1") }
        #expect(session.accountScope?.deviceLinking.presentedSheet == .prompt(id: "p1"))
        #expect(session.accountScope?.deviceLinking.approvalStage(for: "p1") == .confirmInitiator)

        // Switching to a different account without clicking Review does NOT auto-open any prompt.
        await session.activate(
            account: Self.active,
            runtime: runtime,
            connectivityAvailable: true,
            preferences: preferences
        )
        await Self.waitUntil { session.accountScope?.deviceLinking.openPrompts.count == 1 }
        #expect(session.accountScope?.deviceLinking.presentedSheet == nil)
    }

    @Test func anAnsweredRequestLeavesOnItsProfilesEvent() async {
        let runtime = makeRuntime()
        let monitor = ProfileLinkRequestsMonitor()
        let accounts = [Self.other]
        let observing = Task { await monitor.observe(runtime, accounts: { accounts }) }
        defer { observing.cancel() }
        await Self.waitUntil { !monitor.pending.isEmpty }

        runtime.deviceLinking.snapshot.prompts = []
        runtime.eventHub.emit(.deviceLinkChanged(accountIdHex: Self.other.accountIdHex.uppercased(), accountLabel: "x"))
        await Self.waitUntil { monitor.pending.isEmpty }

        #expect(monitor.pending.isEmpty)
    }

    @Test func externalSignerProfileUsesPassiveDeviceLinkActivityWithoutReadingSnapshot() async {
        let runtime = FakeMarmotRuntime(accounts: [])
        runtime.deviceGroupsEnabled = true
        let remoteAccount = AccountItem(
            id: "remote-1",
            accountRef: "remote-1",
            displayName: "Remote",
            accountIdHex: String(repeating: "d", count: 64),
            localSigning: false,
            externalSigning: true
        )
        runtime.deviceLinking.activity = [
            DeviceLinkAttemptFfi(attemptId: "a1", receivedAt: 1_760_000_000, state: .pending)
        ]

        let ledger = DeviceLinkRequestLedger(defaults: EphemeralUserDefaults())
        let clock = MutableTestClock(Date(timeIntervalSince1970: 1_760_000_000))
        let monitor = ProfileLinkRequestsMonitor()
        let accounts = [Self.active, remoteAccount]
        let observing = Task {
            await monitor.observe(runtime, accounts: { accounts }, requestLedger: ledger, now: { clock.now })
        }
        defer { observing.cancel() }

        await Self.waitUntil { monitor.pending[remoteAccount.accountIdHex] == ["a1"] }
        #expect(runtime.deviceLinking.activityReadCount == 1)
        // Snapshot is only read for the local-signing active account, never for the external-signer account.
        #expect(runtime.deviceLinking.snapshotReadCount == 1)

        // Emitting `.deviceLinkChanged` for an external-signer account must not trigger a snapshot read.
        runtime.deviceLinking.activity = [
            DeviceLinkAttemptFfi(attemptId: "a2", receivedAt: 1_760_000_005, state: .cannotLink)
        ]
        runtime.eventHub.emit(
            .deviceLinkChanged(accountIdHex: remoteAccount.accountIdHex, accountLabel: remoteAccount.accountRef)
        )
        runtime.eventHub.emit(
            .deviceLinkActivityChanged(accountIdHex: remoteAccount.accountIdHex, accountLabel: remoteAccount.accountRef)
        )
        await Self.waitUntil { monitor.pending[remoteAccount.accountIdHex] == ["a2"] }
        #expect(runtime.deviceLinking.activityReadCount == 2)
        #expect(runtime.deviceLinking.snapshotReadCount == 1)

        // A transient read error preserves the last known pending notice.
        runtime.deviceLinking.error = MarmotKitError.Runtime(details: "transient")
        runtime.eventHub.emit(
            .deviceLinkActivityChanged(accountIdHex: remoteAccount.accountIdHex, accountLabel: remoteAccount.accountRef)
        )
        await Self.waitUntil { runtime.deviceLinking.activityReadCount == 3 }
        #expect(monitor.pending[remoteAccount.accountIdHex] == ["a2"])
        runtime.deviceLinking.error = nil

        // When activity becomes unavailable (`nil`, e.g., during reconnect backoff), pending clears.
        runtime.deviceLinking.activity = nil
        runtime.eventHub.emit(
            .deviceLinkActivityChanged(accountIdHex: remoteAccount.accountIdHex, accountLabel: remoteAccount.accountRef)
        )
        await Self.waitUntil { monitor.pending[remoteAccount.accountIdHex] == nil }
        #expect(runtime.deviceLinking.snapshotReadCount == 1)

        // Repeated ended attempts surface the repeated-request notice via passive activity.
        runtime.deviceLinking.activity = [
            DeviceLinkAttemptFfi(attemptId: "e1", receivedAt: 1_760_000_010, state: .ended(reason: .timedOut)),
            DeviceLinkAttemptFfi(attemptId: "e2", receivedAt: 1_760_000_020, state: .ended(reason: .rejected)),
        ]
        runtime.eventHub.emit(
            .deviceLinkActivityChanged(accountIdHex: remoteAccount.accountIdHex, accountLabel: remoteAccount.accountRef)
        )
        await Self.waitUntil {
            monitor.requests(excluding: Self.active.accountIdHex, accounts: accounts)
                .first?.hasRepeatedRequests == true
        }
        #expect(runtime.deviceLinking.snapshotReadCount == 1)
    }

    /// A profile signed in while the app runs may have had its only `DeviceLinkChanged` before it
    /// was listed; the shell restarts the monitor when the signed-in set changes, which reads it.
    /// A profile signed out meanwhile loses its pending entry.
    @Test func eachStartReadsEveryProfileAndDropsSignedOutOnes() async {
        let runtime = makeRuntime()
        let monitor = ProfileLinkRequestsMonitor()
        var accounts = [Self.other]
        var observing = Task { await monitor.observe(runtime, accounts: { accounts }) }
        await Self.waitUntil { !monitor.pending.isEmpty }
        observing.cancel()

        let third = AccountItem.samples[2]
        accounts = [third]
        observing = Task { await monitor.observe(runtime, accounts: { accounts }) }
        defer { observing.cancel() }
        await Self.waitUntil { monitor.pending[third.accountIdHex.lowercased()] != nil }

        #expect(Array(monitor.pending.keys) == [third.accountIdHex.lowercased()])
    }

    /// A replaced observer's read that finishes late writes nothing over its successor's.
    @Test func aReplacedObserversLateReadIsDropped() async {
        let runtime = makeRuntime()
        let monitor = ProfileLinkRequestsMonitor()
        var accounts = [Self.other]
        runtime.deviceLinking.snapshotReadGate.isEnabled = true
        let old = Task { await monitor.observe(runtime, accounts: { accounts }) }
        await runtime.deviceLinking.snapshotReadGate.waitUntilReached()
        old.cancel()

        runtime.deviceLinking.snapshot.prompts = []
        accounts = [AccountItem.samples[2]]
        let reads = runtime.deviceLinking.snapshotReadCount
        let observing = Task { await monitor.observe(runtime, accounts: { accounts }) }
        defer { observing.cancel() }
        await Self.waitUntil { runtime.deviceLinking.snapshotReadCount > reads }
        runtime.deviceLinking.snapshotReadGate.release()
        await old.value

        #expect(monitor.pending.isEmpty)
    }

    @Test func multipleOtherProfilesConsolidateIntoSingleSidebarNoticeMessage() {
        let requests = [
            ProfileLinkRequestsMonitor.Request(accountIdHex: "b", profileName: "Work"),
            ProfileLinkRequestsMonitor.Request(accountIdHex: "c", profileName: "Personal"),
        ]
        #expect(
            ProfileLinkRequestsPresentation.consolidatedMessage(for: [requests[0]]) == "A device wants to link Work.")
        #expect(
            ProfileLinkRequestsPresentation.consolidatedMessage(for: requests)
                == "Work and other profiles have device link requests.")
    }

    @Test func withoutDeviceGroupsItReadsNothing() async {
        let runtime = FakeMarmotRuntime(accounts: [])
        let monitor = ProfileLinkRequestsMonitor()

        await monitor.observe(runtime, accounts: { [Self.other] })

        #expect(runtime.deviceLinking.snapshotReadCount == 0)
    }

    @Test func monitorNotifiesForActiveAndInactiveAccountsWithDeduplicationAndRetry() async {
        let runtime = FakeMarmotRuntime(accounts: [])
        runtime.deviceGroupsEnabled = true
        let noticeStore = LinkedDevicesNoticeFileStore(storageRootPath: runtime.storageRootPath)
        let monitor = ProfileLinkRequestsMonitor()
        var shouldSucceed = false
        var posted: [(String, LocalNotificationRequest)] = []

        let task = Task {
            await monitor.observe(
                runtime,
                accounts: { [Self.active, Self.other] },
                noticeStore: noticeStore,
                onSecurityNotification: { account, request in
                    guard shouldSucceed else { return false }
                    posted.append((account.accountIdHex, request))
                    return true
                }
            )
        }
        defer { task.cancel() }

        // Wait until `observe` has subscribed to `eventHub` and completed its initial pass.
        await Self.waitUntil { runtime.deviceLinking.snapshotReadCount >= 2 }

        let ignored = UnrecognizedSignInFfi(
            slotIdHex: "ignored-slot",
            client: "ignored-client",
            appearedAt: 1_700_000_000,
            lastSeenAt: 1_700_000_000,
            beforeThisDevice: false,
            signedIn: true,
            state: .prompt,
            linkedBySlotIdHex: nil,
            previouslyLinkedHere: false
        )
        let earlier = UnrecognizedSignInFfi(
            slotIdHex: "earlier-slot",
            client: "old-client",
            appearedAt: 1_699_000_000,
            lastSeenAt: 1_699_000_000,
            beforeThisDevice: true,
            signedIn: true,
            state: .prompt,
            linkedBySlotIdHex: nil,
            previouslyLinkedHere: false
        )
        let fresh = UnrecognizedSignInFfi(
            slotIdHex: "fresh-slot",
            client: "suspicious-client",
            appearedAt: 1_700_000_000,
            lastSeenAt: 1_700_000_000,
            beforeThisDevice: false,
            signedIn: true,
            state: .prompt,
            linkedBySlotIdHex: nil,
            previouslyLinkedHere: false
        )
        noticeStore.setSignInIgnored(true, accountIdHex: Self.active.accountIdHex, slotIdHex: "ignored-slot")
        runtime.deviceLinking.signIns = [ignored, earlier, fresh]
        runtime.deviceLinking.compromiseItems = [
            CompromiseWarningItemFfi(
                reason: .rejectedSignIn,
                slotIdHex: "slot-1",
                keyPackageRefHex: nil,
                occurredAt: 1_700_000_000
            )
        ]

        // Failed / denied post must not mark notified, so a later event still delivers.
        runtime.eventHub.emit(
            .unrecognizedSignInsChanged(accountIdHex: Self.active.accountIdHex, accountLabel: "Active"))
        await Self.waitUntil(timeout: .milliseconds(100)) { false }
        #expect(posted.isEmpty)
        #expect(noticeStore.notifiedSignInSlotIds(accountIdHex: Self.active.accountIdHex).isEmpty)

        // Now delivery succeeds: both active and inactive accounts notify once with neutral lock-screen copy.
        shouldSucceed = true
        runtime.eventHub.emit(
            .unrecognizedSignInsChanged(accountIdHex: Self.active.accountIdHex, accountLabel: "Active"))
        runtime.eventHub.emit(.unrecognizedSignInsChanged(accountIdHex: Self.other.accountIdHex, accountLabel: "Other"))
        runtime.eventHub.emit(.compromiseWarningChanged(accountIdHex: Self.active.accountIdHex, accountLabel: "Active"))

        await Self.waitUntil { posted.count == 3 }
        #expect(posted.map(\.0) == [Self.active.accountIdHex, Self.other.accountIdHex, Self.active.accountIdHex])
        #expect(posted[0].1.userInfo["settingsPage"] == "devices")
        #expect(!posted[0].1.title.contains("suspicious-client"))
        #expect(!posted[0].1.body.contains("suspicious-client"))
        #expect(posted[2].1.title == L10n.string("Security check needed"))

        // Duplicate events do not re-notify.
        runtime.eventHub.emit(
            .unrecognizedSignInsChanged(accountIdHex: Self.active.accountIdHex, accountLabel: "Active"))
        runtime.eventHub.emit(.compromiseWarningChanged(accountIdHex: Self.active.accountIdHex, accountLabel: "Active"))
        await Self.waitUntil(timeout: .milliseconds(100)) { false }
        #expect(posted.count == 3)

        // Ignoring a slot on one account only filters that account, not another signed-in account.
        #expect(noticeStore.notifiedSignInSlotIds(accountIdHex: Self.active.accountIdHex) == ["fresh-slot"])
        #expect(
            noticeStore.notifiedSignInSlotIds(accountIdHex: Self.other.accountIdHex)
                == ["fresh-slot", "ignored-slot"]
        )

        // Clearing one account's notice store leaves another account's records intact.
        noticeStore.clear(accountIdHex: Self.active.accountIdHex)
        #expect(noticeStore.notifiedSignInSlotIds(accountIdHex: Self.active.accountIdHex).isEmpty)
        #expect(
            noticeStore.notifiedSignInSlotIds(accountIdHex: Self.other.accountIdHex)
                == ["fresh-slot", "ignored-slot"]
        )
    }

    /// Regression for PR #1204 review: switching active account from A to B while A's security-state
    /// read is suspended must not drop A's notification when A's `AccountScope` is torn down.
    @Test func accountSwitchDuringSuspendedSecurityReadStillDeliversOriginatingAccountNotification() async throws {

        let accountA = AccountSummaryFfi(
            label: "Account A",
            accountIdHex: String(repeating: "a", count: 64),
            localSigning: true,
            externalSigning: false,
            signedOut: false,
            running: true,
            unlinked: false
        )
        let accountB = AccountSummaryFfi(
            label: "Account B",
            accountIdHex: String(repeating: "b", count: 64),
            localSigning: true,
            externalSigning: false,
            signedOut: false,
            running: true,
            unlinked: false
        )

        let runtime = FakeMarmotRuntime(accounts: [accountA, accountB])
        runtime.deviceGroupsEnabled = true
        runtime.installNotificationSettings(
            accountRef: accountA.label,
            settings: notificationSettings(for: accountA, localEnabled: true)
        )
        runtime.installNotificationSettings(
            accountRef: accountB.label,
            settings: notificationSettings(for: accountB, localEnabled: false)
        )
        let notifications = FakeLocalNotificationCenter(status: .authorized)
        let workspace = WorkspaceState(
            localNotificationCenter: notifications,
            appActivityProvider: { false },
            clientFactory: { runtime }
        )
        await workspace.bootstrap()
        let session = SessionState()
        let itemA = try #require(workspace.accounts.first { $0.id == accountA.label })
        let itemB = try #require(workspace.accounts.first { $0.id == accountB.label })
        await session.activate(account: itemA, runtime: runtime, connectivityAvailable: true)

        let noticeStore = session.linkedDevicesNoticeStore(for: runtime)
        let task = Task {
            await session.linkRequests.observe(
                runtime,
                accounts: { workspace.signedInAccounts },
                noticeStore: noticeStore,
                onSecurityNotification: { account, request in
                    await session.securityNotifications.post(
                        request,
                        for: account,
                        in: workspace,
                        client: runtime
                    )
                }
            )
        }
        defer { task.cancel() }

        await Self.waitUntil { runtime.deviceLinking.snapshotReadCount >= 2 }

        runtime.deviceLinking.signIns = [
            UnrecognizedSignInFfi(
                slotIdHex: "mid-switch-slot",
                client: "other-app",
                appearedAt: 1_700_000_000,
                lastSeenAt: 1_700_000_000,
                beforeThisDevice: false,
                signedIn: true,
                state: .prompt,
                linkedBySlotIdHex: nil,
                previouslyLinkedHere: false
            )
        ]
        runtime.deviceLinking.signInsReadGate.isEnabled = true
        runtime.eventHub.emit(.unrecognizedSignInsChanged(accountIdHex: accountA.accountIdHex, accountLabel: "A"))
        await runtime.deviceLinking.signInsReadGate.waitUntilReached()

        // User switches from A to B (tearing down A's `AccountScope`) while A's read is suspended.
        workspace.switchActiveAccount(itemB, finalSelection: nil)
        await session.activate(account: itemB, runtime: runtime, connectivityAvailable: true)
        #expect(workspace.activeAccountId == itemB.id)
        #expect(session.accountScope?.account.id == itemB.id)

        runtime.deviceLinking.signInsReadGate.release()
        await Self.waitUntil { notifications.postedRequests.count == 1 }

        #expect(notifications.postedRequests[0].userInfo["accountIdHex"] == accountA.accountIdHex.lowercased())
        #expect(notifications.postedRequests[0].userInfo["settingsPage"] == "devices")
        #expect(noticeStore.notifiedSignInSlotIds(accountIdHex: accountA.accountIdHex) == ["mid-switch-slot"])
    }
}

@MainActor
struct DeviceSecurityNotificationDeliveryTests: WorkspaceTestSupport {
    nonisolated private static let accountA = AccountSummaryFfi(
        label: "Account A",
        accountIdHex: String(repeating: "a", count: 64),
        localSigning: true,
        externalSigning: false,
        signedOut: false,
        running: true,
        unlinked: false
    )
    nonisolated private static let accountB = AccountSummaryFfi(
        label: "Account B",
        accountIdHex: String(repeating: "b", count: 64),
        localSigning: true,
        externalSigning: false,
        signedOut: false,
        running: true,
        unlinked: false
    )

    private func makeWorkspace(
        accounts: [AccountSummaryFfi] = [accountA, accountB],
        status: LocalNotificationAuthorizationStatus = .authorized
    ) async -> (FakeMarmotRuntime, WorkspaceState, FakeLocalNotificationCenter) {
        let runtime = FakeMarmotRuntime(accounts: accounts)
        runtime.deviceGroupsEnabled = true
        let notifications = FakeLocalNotificationCenter(status: status)
        let workspace = WorkspaceState(
            localNotificationCenter: notifications,
            appActivityProvider: { false },
            clientFactory: { runtime }
        )
        await workspace.bootstrap()
        return (runtime, workspace, notifications)
    }

    private func signInRequest(for account: AccountItem, slot: String = "slot-1") -> LocalNotificationRequest {
        DeviceSecurityAlertNotifications.signInRequest(
            accountIdHex: account.accountIdHex,
            signIns: [
                UnrecognizedSignInFfi(
                    slotIdHex: slot,
                    client: "other-app",
                    appearedAt: 1_700_000_000,
                    lastSeenAt: 1_700_000_000,
                    beforeThisDevice: false,
                    signedIn: true,
                    state: .prompt,
                    linkedBySlotIdHex: nil,
                    previouslyLinkedHere: false
                )
            ]
        )
    }

    /// Regression for PR #1204 Codex P1: during an A -> B switch, `workspace.notificationSettings`
    /// still holds A's snapshot until async reload finishes. Security notifications must always read
    /// the originating account's authoritative FFI settings instead of `workspace.notificationSettings`.
    @Test func usesAuthoritativePerAccountNotificationSettingsDuringAccountSwitch() async throws {
        let (runtime, workspace, notifications) = await makeWorkspace()
        runtime.installNotificationSettings(
            accountRef: Self.accountA.label,
            settings: notificationSettings(for: Self.accountA, localEnabled: true)
        )
        runtime.installNotificationSettings(
            accountRef: Self.accountB.label,
            settings: notificationSettings(for: Self.accountB, localEnabled: false)
        )
        await workspace.loadSettingsData()
        #expect(workspace.notificationSettings.localNotificationsEnabled)

        let accountB = try #require(workspace.accounts.first { $0.id == Self.accountB.label })
        workspace.switchActiveAccount(accountB, finalSelection: nil)
        // `workspace.notificationSettings` still holds A's enabled snapshot before B's settings load.
        #expect(workspace.activeAccountId == accountB.id)
        #expect(workspace.notificationSettings.localNotificationsEnabled)

        let delivery = DeviceSecurityNotificationDelivery()
        let postedWhileBDisabled = await delivery.post(
            signInRequest(for: accountB, slot: "slot-opt-out"),
            for: accountB,
            in: workspace,
            client: runtime
        )
        #expect(!postedWhileBDisabled)
        #expect(notifications.postedRequests.isEmpty)

        // Now flip: stale `workspace.notificationSettings` is false, while B's authoritative FFI setting is true.
        workspace.notificationSettings = NotificationSettingsSnapshot(
            settings: notificationSettings(for: Self.accountA, localEnabled: false)
        )
        runtime.installNotificationSettings(
            accountRef: Self.accountB.label,
            settings: notificationSettings(for: Self.accountB, localEnabled: true)
        )
        let postedWhileBEnabled = await delivery.post(
            signInRequest(for: accountB, slot: "slot-opt-in"),
            for: accountB,
            in: workspace,
            client: runtime
        )
        #expect(postedWhileBEnabled)
        #expect(notifications.postedRequests.count == 1)
    }

    @Test func suppressesOrWithdrawsSecurityNotificationOnUnlinkSignOutAndRemovalMidFlight() async throws {
        // 1. Account unlinked while reading notificationSettings -> never posted.
        do {
            let (runtime, workspace, notifications) = await makeWorkspace()
            runtime.installNotificationSettings(
                accountRef: Self.accountA.label,
                settings: notificationSettings(for: Self.accountA, localEnabled: true)
            )
            let accountA = try #require(workspace.accounts.first { $0.id == Self.accountA.label })
            let delivery = DeviceSecurityNotificationDelivery()
            runtime.notificationSettingsGateEnabled = true
            let request = signInRequest(for: accountA, slot: "slot-unlink-pref")
            let posting = Task {
                await delivery.post(request, for: accountA, in: workspace, client: runtime)
            }
            await Self.waitUntil { runtime.didReachNotificationSettingsGate }

            runtime.unlinkFromAnotherDevice(accountRef: Self.accountA.label)
            await AccountExit.leaveSignedOutAccount(accountIdHex: Self.accountA.accountIdHex, in: workspace)
            runtime.releaseNotificationSettingsGate()

            #expect(await posting.value == false)
            #expect(notifications.postedRequests.isEmpty)
        }

        // 2. Account signed out while `localNotificationCenter.post` is in flight -> withdrawn by identifier.
        do {
            let (runtime, workspace, notifications) = await makeWorkspace()
            runtime.installNotificationSettings(
                accountRef: Self.accountA.label,
                settings: notificationSettings(for: Self.accountA, localEnabled: true)
            )
            let accountA = try #require(workspace.accounts.first { $0.id == Self.accountA.label })
            let delivery = DeviceSecurityNotificationDelivery()
            notifications.postGateEnabled = true
            let request = signInRequest(for: accountA, slot: "slot-signout-post")
            let posting = Task {
                await delivery.post(request, for: accountA, in: workspace, client: runtime)
            }
            await Self.waitUntil { notifications.didReachPostGate }

            await workspace.signOutAccount(accountA)
            notifications.releasePostGate()

            #expect(await posting.value == false)
            #expect(notifications.deliveredRequests.isEmpty)
            #expect(notifications.removedExplicitIdentifiers == [request.identifier])
        }

        // 3. Account deleted while `localNotificationCenter.post` is in flight -> withdrawn by identifier.
        do {
            let (runtime, workspace, notifications) = await makeWorkspace()
            runtime.installNotificationSettings(
                accountRef: Self.accountA.label,
                settings: notificationSettings(for: Self.accountA, localEnabled: true)
            )
            let accountA = try #require(workspace.accounts.first { $0.id == Self.accountA.label })
            let delivery = DeviceSecurityNotificationDelivery()
            notifications.postGateEnabled = true
            let request = signInRequest(for: accountA, slot: "slot-delete-post")
            let posting = Task {
                await delivery.post(request, for: accountA, in: workspace, client: runtime)
            }
            await Self.waitUntil { notifications.didReachPostGate }

            _ = await workspace.removeAccount(accountA, errorTarget: .none, postSettingsHandoff: false)
            notifications.releasePostGate()

            #expect(await posting.value == false)
            #expect(notifications.deliveredRequests.isEmpty)
            #expect(notifications.removedExplicitIdentifiers == [request.identifier])
        }
    }

    @Test func deduplicatesConcurrentInFlightDeliveryAndSharesNoticeStoreAcrossSession() async throws {
        let (runtime, workspace, notifications) = await makeWorkspace()
        runtime.installNotificationSettings(
            accountRef: Self.accountA.label,
            settings: notificationSettings(for: Self.accountA, localEnabled: true)
        )
        let accountA = try #require(workspace.accounts.first { $0.id == Self.accountA.label })
        let session = SessionState()

        // Concurrent calls with the same identifier post only once.
        notifications.postGateEnabled = true
        let request = signInRequest(for: accountA, slot: "slot-dup")
        let first = Task {
            await session.securityNotifications.post(request, for: accountA, in: workspace, client: runtime)
        }
        await Self.waitUntil { notifications.didReachPostGate }
        let second = await session.securityNotifications.post(request, for: accountA, in: workspace, client: runtime)
        #expect(!second)
        notifications.releasePostGate()
        #expect(await first.value)
        #expect(notifications.postedRequests.count == 1)

        // `SessionState.linkedDevicesNoticeStore(for:)` returns the exact same instance across callers,
        // so ignoring a sign-in in one caller and marking notified in another never overwrite each other.
        let store1 = session.linkedDevicesNoticeStore(for: runtime)
        let store2 = session.linkedDevicesNoticeStore(for: runtime)
        #expect(store1 === store2)
        store1.setSignInIgnored(true, accountIdHex: accountA.accountIdHex, slotIdHex: "slot-ignored")
        store2.markSignInSlotsNotified(["slot-dup"], accountIdHex: accountA.accountIdHex)
        #expect(store1.isSignInIgnored(accountIdHex: accountA.accountIdHex, slotIdHex: "slot-ignored"))
        #expect(store1.notifiedSignInSlotIds(accountIdHex: accountA.accountIdHex) == ["slot-dup"])

        // Deleting the profile clears the shared store's in-memory cache and on-disk record.
        let failure = await DeleteProfileRemoval.remover(for: workspace, session: session)(accountA)
        #expect(failure == nil)
        #expect(!store1.isSignInIgnored(accountIdHex: accountA.accountIdHex, slotIdHex: "slot-ignored"))
        #expect(store1.notifiedSignInSlotIds(accountIdHex: accountA.accountIdHex).isEmpty)
    }
}
