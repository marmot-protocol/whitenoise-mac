//
//  OnboardingCoordinatorTests.swift
//  whitenoise-macTests
//

import Foundation
import MarmotKit
import Testing

@testable import whitenoise_mac

/// What each of `OnboardingCoordinator`'s commands asks MarmotKit for, and what it does with the
/// answer: install the returned checkpoint, or keep the error for the screen that pressed it.
@Suite(.serialized) @MainActor struct OnboardingCoordinatorTests: WorkspaceTestSupport {
    private typealias F = OnboardingFixtures

    @Test func standaloneSignInAfterCancellingSetupFollowsTheFreshChecklist() async throws {
        let b = AccountSummaryFfi(
            label: "B", accountIdHex: String(repeating: "b", count: 64), localSigning: true,
            externalSigning: false, signedOut: false, running: true, unlinked: false)
        let runtime = FakeMarmotRuntime(accounts: [], createdAccount: b)
        let workspace = WorkspaceState(clientFactory: { runtime })
        let session = SessionState()
        await workspace.bootstrap()

        func checkpoint(_ step: OnboardingStepFfi, revision: UInt64) -> OnboardingSnapshotFfi {
            var snapshot = F.snapshot(steps: [F.step(step, .needsInput, actions: [])], revision: revision)
            snapshot.accountIdHex = b.accountIdHex
            return snapshot
        }
        func signIn(_ snapshot: OnboardingSnapshotFfi) async {
            runtime.onboardingState = snapshot
            workspace.showLogin()
            workspace.loginIdentity = "nsec1b"
            await session.signInFromWindow(in: workspace)
            await session.activate(account: workspace.activeAccount, runtime: runtime, connectivityAvailable: true)
        }

        await signIn(checkpoint(.profile, revision: 8))
        let model = try #require(session.accountScope?.onboarding)
        try #require(await waitFor { model.isObserving && model.snapshot?.revision == 8 })
        let firstSubscription = try #require(runtime.onboardingSubscription)
        try #require(await model.cancel())
        try #require(await waitFor { model.snapshot == nil && !model.isObserving })
        #expect(!OnboardingView.showsAccountSetup(model))

        await signIn(checkpoint(.keyPackage, revision: 1))
        #expect(session.accountScope?.onboarding === model)
        try #require(await waitFor { model.isObserving && model.snapshot?.revision == 1 })
        #expect(model.snapshot?.steps.map(\.step) == [.keyPackage])
        #expect(OnboardingView.showsAccountSetup(model))
        #expect(!model.canEnterChats && !workspace.showsMessengerChrome && workspace.phase == .onboarding)

        let freshSubscription = try #require(runtime.onboardingSubscription)
        #expect(freshSubscription !== firstSubscription)
        freshSubscription.deliver(checkpoint(.profile, revision: 2))
        try #require(await waitFor { model.snapshot?.revision == 2 })
        #expect(model.snapshot?.steps.map(\.step) == [.profile])
        #expect(OnboardingView.showsAccountSetup(model))
        #expect(!model.canEnterChats && !workspace.showsMessengerChrome && workspace.phase == .onboarding)
        await session.deactivate()
    }

    @Test(arguments: [false, true])
    func explicitSignInAfterCancellingSetupFollowsTheChosenAccount(choosesDifferentAccount: Bool) async throws {
        func account(_ name: String, hex: String) -> AccountSummaryFfi {
            AccountSummaryFfi(
                label: name, accountIdHex: String(repeating: hex, count: 64), localSigning: true,
                externalSigning: false, signedOut: false, running: true, unlinked: false)
        }
        func checkpoint(_ account: AccountSummaryFfi, revision: UInt64) -> OnboardingSnapshotFfi {
            var state = F.snapshot(steps: [F.step(.profile, .needsInput, actions: [])], revision: revision)
            state.accountIdHex = account.accountIdHex
            return state
        }

        let a = account("A", hex: "a")
        let b = account("B", hex: "b")
        let selected = choosesDifferentAccount ? account("C", hex: "c") : b
        let runtime = FakeMarmotRuntime(accounts: [a], createdAccount: b)
        let workspace = WorkspaceState(clientFactory: { runtime })
        let session = SessionState()
        let sheet = AddProfileSheetModel()
        await workspace.bootstrap()
        sheet.begin(in: workspace)
        let presentationID = try #require(sheet.presentationID)

        func signIn(_ chosen: AccountSummaryFfi, revision: UInt64) async {
            runtime.createdAccount = chosen
            runtime.onboardingState = checkpoint(chosen, revision: revision)
            workspace.showLogin()
            workspace.loginIdentity = "nsec1" + chosen.label.lowercased()
            await session.signInForAddProfile(sheet, in: workspace, presentationID: presentationID)
            // The shell synchronizes the scope once activeAccountId changes. Repeating activate
            // with the same identity must retain its coordinator.
            await session.activate(account: workspace.activeAccount, runtime: runtime, connectivityAvailable: true)
        }

        await signIn(b, revision: 8)
        let previous = try #require(session.accountScope?.onboarding)
        #expect(await waitFor { previous.isObserving && previous.snapshot?.revision == 8 })
        let previousSubscription = try #require(runtime.onboardingSubscription)
        #expect(await previous.cancel())
        #expect(await waitFor { previous.hasReadCheckpoint && previous.snapshot == nil && !previous.isObserving })

        // Back can run before the sign-in button's queued task starts. It must not consume
        // the cancelled account's next explicit sign-in or hand the sheet a new checkpoint.
        workspace.showLogin()
        workspace.cancelLogin()
        await session.signInForAddProfile(sheet, in: workspace, presentationID: presentationID)
        #expect(runtime.begunOnboardingIdentities == ["nsec1b"])
        #expect(previous.hasReadCheckpoint && previous.snapshot == nil && !previous.isObserving)

        await signIn(selected, revision: 1)
        let current = try #require(session.accountScope?.onboarding)
        #expect((current === previous) == !choosesDifferentAccount)
        #expect(await waitFor { current.isObserving && current.snapshot?.accountIdHex == selected.accountIdHex })
        #expect(current.snapshot?.revision == 1)
        #expect(OnboardingView.showsAccountSetup(current))
        #expect(!current.canEnterChats)
        #expect(workspace.phase == .onboarding)
        #expect(!workspace.showsMessengerChrome)
        #expect(sheet.showsNewProfileSetup(in: workspace))

        let subscription = try #require(runtime.onboardingSubscription)
        #expect(subscription !== previousSubscription)
        subscription.deliver(checkpoint(selected, revision: 2))
        #expect(await waitFor { current.snapshot?.revision == 2 })
        #expect(!current.canEnterChats)
        #expect(!workspace.showsMessengerChrome)
        var ready = checkpoint(selected, revision: 3)
        ready.ready = true
        subscription.deliver(ready)
        #expect(await waitFor { current.isDurablyReady })
        #expect(!current.canEnterChats)
        #expect(!workspace.showsMessengerChrome)
        current.openChats()
        #expect(current.canEnterChats)
        if choosesDifferentAccount { #expect(previous.snapshot == nil) }
        await session.deactivate()
    }

    /// Every command that returns a checkpoint installs it: the fake answers each one by moving
    /// the revision on by one.
    @Test func eachCommandInstallsTheCheckpointItReturns() async {
        let relays = F.step(
            .relays, .needsInput,
            actions: [.retry, .continueWithout, .editRelays, .useRecommendedRelays, .approveRepair, .cancelRepair]
        )
        let runtime = FakeMarmotRuntime(accounts: [])
        let model = await F.coordinator(F.snapshot(steps: [relays]), runtime: runtime)
        #expect(model.snapshot?.revision == 2)

        await model.retry(.relays)
        await model.skip(.relays)
        await model.proposeRelays(step: .relays, read: ["wss://a.example"], write: ["wss://a.example"])
        await model.cancelRepair()
        await model.approveRepair()
        await model.acknowledgeSingleDevice()

        #expect(model.error == nil)
        #expect(model.snapshot?.revision == 8)
        #expect(model.isBusy == false)
    }

    @Test func searchingTheDefaultsLooksOnTheSeedRelaysAndPublishesNothing() async {
        let runtime = FakeMarmotRuntime(accounts: [])
        let model = await F.coordinator(
            F.snapshot(steps: [F.step(.inboxRelays, .retryableFailure, actions: [.editDiscoveryRelays])]),
            runtime: runtime
        )

        await model.searchDefaultRelays()
        await model.setDiscoveryRelays(["wss://other.example"])

        #expect(runtime.onboardingDiscoveryRelayUpdates == [MarmotClient.seedRelays, ["wss://other.example"]])
        #expect(runtime.uploadedProfileImageData == nil)
    }

    /// A command MarmotKit refuses leaves the last checkpoint on screen and says why.
    @Test func aRefusedCommandKeepsTheCheckpointAndReportsTheError() async {
        let runtime = FakeMarmotRuntime(accounts: [])
        let model = await F.coordinator(
            F.snapshot(steps: [F.step(.keyPackage, .retryableFailure, actions: [.retry])]), runtime: runtime
        )
        runtime.onboardingState = nil

        await model.retry(.keyPackage)

        #expect(model.snapshot?.revision == 2)
        #expect(model.error != nil)
        #expect(model.isBusy == false)
    }

    @Test func aRepeatedCheckpointKeepsTheProfileRetryFailureUntilTheCheckpointChanges() async throws {
        let waiting = F.step(
            .profile, .waitingForSigner, findings: [.preview(issue: .signerUnavailable, endpoint: nil)],
            actions: [.reconnectSigner, .retry])
        let checkpoint = F.snapshot(steps: [waiting])
        let runtime = FakeMarmotRuntime(accounts: [])
        runtime.onboardingState = checkpoint
        let model = OnboardingCoordinator(accountRef: "account", runtime: runtime)
        model.start()
        defer { model.stop() }
        try #require(await waitFor { model.isObserving })
        let subscription = try #require(runtime.onboardingSubscription)
        model.review(.profile)

        // Refuse the retry without replacing the checkpoint that reported the signer unavailable.
        runtime.onboardingState = nil
        await model.retry(.profile)
        let failure = try #require(model.error)
        subscription.deliver(checkpoint)
        try #require(await waitFor { model.error == nil })
        let repeated = AccountSetupProfileStep.ProfilePresentation(coordinator: model, active: nil)
        #expect(repeated.actionError == failure)
        #expect(repeated.introKeys(locale: .current).isEmpty)
        #expect(repeated.noticeKeys(locale: .current) == ["Reconnect your signer or try again."])

        let editable = F.step(.profile, .needsInput, actions: [.editProfile])
        subscription.deliver(F.snapshot(steps: [editable], revision: 2))
        try #require(await waitFor { model.snapshot?.revision == 2 })
        #expect(AccountSetupProfileStep.ProfilePresentation(coordinator: model, active: nil).actionError == nil)
    }

    @Test(arguments: [OnboardingStatusFfi.waitingForSigner, .needsInput, .checking, .retryableFailure])
    func aLateRetryFailureDefersOnlyToANewerProfileResult(_ status: OnboardingStatusFfi) async throws {
        let runtime = FakeMarmotRuntime(accounts: [])
        runtime.onboardingState = F.snapshot(steps: [F.step(.profile, .retryableFailure, actions: [.retry])])
        let model = OnboardingCoordinator(accountRef: "account", runtime: runtime)
        model.start()
        defer { model.stop() }
        try #require(await waitFor { model.isObserving })
        let subscription = try #require(runtime.onboardingSubscription)
        model.review(.profile)

        runtime.onboardingRetryGate.isEnabled = true
        runtime.onboardingState = nil
        let retry = Task { await model.retry(.profile) }
        await runtime.onboardingRetryGate.waitUntilReached()
        var newer = F.snapshot(steps: [F.step(.profile, status)], revision: 2)
        if status == .waitingForSigner {
            newer.steps[0].findings = [.preview(issue: .signerRejected, endpoint: nil)]
            newer.steps[0].actions = [.reconnectSigner]
            newer.proposal = F.proposal(.profile, revision: 2, profile: F.profile(name: "Ada"))
        } else if status == .retryableFailure {
            // A new revision alone does not diagnose the failure.
            newer.steps[0].actions = [.retry]
        }
        subscription.deliver(newer)
        let advanced = await waitFor { model.snapshot == newer }
        runtime.onboardingRetryGate.release()
        await retry.value
        try #require(advanced)
        let failure = try #require(model.error)

        let immediate = AccountSetupProfileStep.ProfilePresentation(coordinator: model, active: nil)
        if status == .needsInput {
            // The new result offers no action, so shared recovery replaces the profile form.
            let feedback = AccountSetupStepFeedback(model: model, step: .profile)
            #expect(feedback.recovery == .cancelSignIn)
            #expect(feedback.actionError == nil)
            #expect(model.visibleChecklistFailure == nil)
        } else if status == .waitingForSigner {
            #expect(immediate.actionError == nil)
            #expect(immediate.noticeKeys(locale: .current).contains("Your signer declined the request."))
            model.endReview()
            #expect(model.visibleChecklistFailure == nil)
            #expect(model.checklistGuide.reviewStep == .profile)
            model.review(.profile)
        } else {
            #expect(immediate.actionError == failure)
            if status == .checking {
                #expect(immediate.error == failure)
                #expect(immediate.introKeys(locale: .current).isEmpty)
            }
        }

        subscription.deliver(newer)
        try #require(await waitFor { model.error == nil })
        let repeated = AccountSetupProfileStep.ProfilePresentation(coordinator: model, active: nil)
        #expect(repeated.actionError == immediate.actionError)
        #expect(repeated.error == immediate.error)
        #expect(repeated.noticeKeys(locale: .current) == immediate.noticeKeys(locale: .current))
    }

    @Test func onlyAnExplicitProfileRetryKeepsTheSignerButtonsWhileChecking() async {
        let runtime = FakeMarmotRuntime(accounts: [])
        let waiting = F.step(.profile, .waitingForSigner, actions: [.reconnectSigner, .retry])
        let model = await F.coordinator(F.snapshot(steps: [waiting]), runtime: runtime)
        model.review(.profile)
        runtime.onboardingRunGate.isEnabled = true
        let check = Task { await model.run() }
        await runtime.onboardingRunGate.waitUntilReached()

        // Same settled checkpoint, but the step has no pressed button after reconnection.
        let resumed = AccountSetupProfileStep.ProfilePresentation(coordinator: model, active: nil)
        #expect(!resumed.showsActions)
        #expect(resumed.introKeys(locale: .current) == ["Checking Your Profile…"])
        let retry = AccountSetupProfileStep.ProfilePresentation(
            coordinator: model, active: resumed.plan.retryProgressKey)
        #expect(retry.showsActions)
        #expect(retry.introKeys(locale: .current) == ["We’re checking your profile and connection."])

        runtime.onboardingRunGate.release()
        await check.value
        #expect(AccountSetupProfileStep.ProfilePresentation(coordinator: model, active: nil).showsActions)
    }

    @Test(arguments: [false, true])
    func aSeparateSetupFailureDoesNotReplaceTheProfileDiagnosis(canRetry: Bool) async {
        let runtime = FakeMarmotRuntime(accounts: [])
        let unreadable = F.step(
            .profile, .retryableFailure, findings: [.preview(issue: .malformed, endpoint: nil)],
            actions: canRetry ? [.retry] : [])
        let model = await F.coordinator(F.snapshot(steps: [unreadable]), runtime: runtime)
        runtime.runOnboardingError = MarmotKitError.ExternalSignerRejected
        await model.run()
        model.review(.profile)

        let profile = AccountSetupProfileStep.ProfilePresentation(coordinator: model, active: nil)
        #expect(profile.actionError == L10n.string("Your signer declined the request."))
        let diagnosis = "We found profile information, but couldn’t read it."
        let locale = AppLanguage.currentLocale
        if canRetry {
            #expect(profile.noticeKeys(locale: locale) == [diagnosis, "Try again to continue."])
        } else {
            #expect(profile.introKeys(locale: locale) == [diagnosis])
        }
    }

    /// A pending check whose run throws, instead of returning a failed step, is not run again
    /// automatically: that would retry it at once, with no backoff, for as long as it throws.
    @Test func aPendingCheckThatThrowsIsNotRetriedInALoop() async {
        let runtime = FakeMarmotRuntime(accounts: [])
        let model = await F.coordinator(F.snapshot(steps: [F.step(.relays, .checking)]), runtime: runtime)
        runtime.onboardingState = F.snapshot(steps: [F.step(.relays, .pending)], revision: 5)
        runtime.runOnboardingError = FakeMarmotRuntimeError.unused
        let runsBefore = runtime.runOnboardingCallCount

        // The retry returns a pending step, so the coordinator runs it on its own, and that throws.
        await model.retry(.relays)
        if let automatic = model.automaticOperation { await automatic.value }
        // A second automatic run, had the failure scheduled one.
        if let automatic = model.automaticOperation { await automatic.value }

        #expect(runtime.runOnboardingCallCount == runsBefore + 1)
        #expect(model.error != nil)
        #expect(model.automaticOperation == nil)
        model.stop()
    }

    /// With device groups "Chats on this device" is acknowledged in the background. When that throws,
    /// Try Again (`start()`) sends it once more on the same revision instead of finding it spent.
    @Test func tryAgainResendsAFailedAutomaticAcknowledgement() async {
        let runtime = FakeMarmotRuntime(accounts: [])
        runtime.deviceGroupsEnabled = true
        runtime.onboardingState = F.snapshot(steps: [
            F.step(.profile, .passed), F.step(.singleDevice, .needsInput, actions: [.continueAnyway]),
        ])
        runtime.acknowledgeSingleDeviceError = FakeMarmotRuntimeError.unused
        let model = OnboardingCoordinator(accountRef: "account", runtime: runtime)
        defer { model.stop() }

        model.start()
        #expect(await waitFor { model.error != nil })
        #expect(runtime.acknowledgeSingleDeviceCallCount == 1)
        runtime.acknowledgeSingleDeviceError = nil
        model.start()

        #expect(await waitFor { runtime.acknowledgeSingleDeviceCallCount == 2 })
        #expect(await waitFor { model.error == nil && model.automaticOperation == nil })
        #expect(runtime.acknowledgeSingleDeviceCallCount == 2)
    }

    @Test func theCurrentStepIsTheFirstOneNotPassedOrSkipped() async {
        let model = await F.coordinator(
            F.snapshot(steps: [
                F.step(.profile, .passed), F.step(.follows, .skipped), F.step(.relays, .checking),
                F.step(.keyPackage, .pending),
            ])
        )

        #expect(model.currentStep?.step == .relays)
        #expect(model.isDurablyReady == false)
    }

    @Test func approvingWithoutACheckpointAsksNothing() async {
        let runtime = FakeMarmotRuntime(accounts: [])
        let model = OnboardingCoordinator(accountRef: "account", runtime: runtime)

        await model.approveRepair()
        await model.acknowledgeSingleDevice()

        #expect(model.snapshot == nil)
        #expect(model.error == nil)
    }

    @Test func retryHidesThePreviousFailureAndCanShowTheSameFailureAgain() async throws {
        let runtime = FakeMarmotRuntime(accounts: [])
        runtime.onboardingState = F.snapshot(steps: [F.step(.relays, .pending)])
        runtime.runOnboardingError = MarmotKitError.TransportClosed
        let model = OnboardingCoordinator(accountRef: "account", runtime: runtime)
        defer { model.stop() }

        model.start()
        try #require(await waitFor { model.visibleChecklistFailure != nil })
        let failure = try #require(model.visibleChecklistFailure)
        model.start()
        #expect(model.visibleChecklistFailure == nil)
        #expect(model.error == failure.message)
        #expect(await waitFor { model.visibleChecklistFailure == failure })
        #expect(runtime.runOnboardingCallCount == 2)

        let gate = AsyncFfiGate()
        gate.isEnabled = true
        runtime.beforeOnboardingCancel = { await gate.passIfArmed() }
        let cancellation = Task { await model.cancel() }
        await gate.waitUntilReached()
        #expect(model.isClosingSignIn)
        #expect(model.visibleChecklistFailure == nil)
        #expect(await model.cancel() == false)

        gate.release()
        #expect(await cancellation.value)
        #expect(model.visibleChecklistFailure == nil)
        #expect(model.isClosingSignIn || model.snapshot == nil)
        #expect(await waitFor { model.snapshot == nil && !model.isClosingSignIn })
        #expect(model.visibleChecklistFailure == nil)
    }

    @Test func failedSignInCancellationStaysOnTheChecklistWhenReviewingAStep() async throws {
        let runtime = FakeMarmotRuntime(accounts: [])
        let profile = F.step(.profile, .needsInput, actions: [.editProfile, .continueWithout])
        let model = await F.coordinator(F.snapshot(steps: [profile]), runtime: runtime)
        runtime.beforeOnboardingCancel = { throw FakeMarmotRuntimeError.unused }

        #expect(await model.cancel() == false)
        #expect(!model.isClosingSignIn)
        let cancellation = try #require(model.visibleChecklistFailure)
        #expect(cancellation.isCancellation)

        model.review(.profile)
        try #require(model.reviewingStep == .profile)
        #expect(model.error == nil)
        model.endReview()
        #expect(model.visibleChecklistFailure == cancellation)

        // A refused skip has the same error text but now belongs to the profile step.
        model.review(.profile)
        runtime.onboardingState = nil
        await model.skip(.profile)
        #expect(model.error == cancellation.message)
        model.endReview()
        #expect(model.visibleChecklistFailure?.isCancellation == false)
    }

    @Test func aFailedReadAfterCancelOffersRetryInsteadOfReviewingTheCancelledStep() async throws {
        let runtime = FakeMarmotRuntime(accounts: [])
        let profile = F.step(.profile, .needsInput, actions: [.editProfile])
        let model = await F.coordinator(F.snapshot(steps: [profile]), runtime: runtime)
        defer { model.stop() }
        runtime.onboardingReadError = MarmotKitError.TransportClosed

        try #require(await model.cancel())
        try #require(await waitFor { model.visibleChecklistFailure != nil })
        #expect(model.checklistGuide.phase == .stopped)
        #expect(model.checklistGuide.reviewStep == nil)
        #expect(model.checklistGuide.steps.isEmpty)

        runtime.onboardingReadError = nil
        model.start()
        #expect(model.checklistGuide.steps.isEmpty)
        #expect(await waitFor { !model.isClosingSignIn && model.snapshot == nil })
        #expect(model.error == nil)
        #expect(runtime.cancelOnboardingCallCount == 1)
    }

    @Test func cancellingEndsTheAttempt() async {
        let runtime = FakeMarmotRuntime(accounts: [])
        let model = await F.coordinator(
            F.snapshot(steps: [F.step(.relays, .retryableFailure, actions: [.retry])]), runtime: runtime
        )

        let cancelled = await model.cancel()

        #expect(cancelled)
        #expect(runtime.onboardingState == nil)
        model.stop()
    }

    @Test func recoveryThatMarmotKitRefusesIsReported() async {
        let runtime = FakeMarmotRuntime(accounts: [])
        let model = await F.coordinator(
            F.snapshot(steps: [F.step(.relays, .retryableFailure, actions: [.retry])]), runtime: runtime
        )

        await model.recover(acknowledgeLatestOnlyEvidence: true)

        #expect(model.error != nil)
    }

    @Test func recoveryRestartsTheCheckpoint() async {
        let runtime = FakeMarmotRuntime(accounts: [])
        var snapshot = F.snapshot(steps: [F.step(.relays, .retryableFailure, actions: [.retry])])
        snapshot.recoveryEpoch = "epoch"
        let model = await F.coordinator(snapshot, runtime: runtime)
        #expect(model.recoveryRequired)

        runtime.onboardingState = nil
        await model.recover(acknowledgeLatestOnlyEvidence: true)
        #expect(model.visibleChecklistFailure != nil)
        runtime.onboardingState = snapshot
        await model.recover(acknowledgeLatestOnlyEvidence: true)

        #expect(model.visibleChecklistFailure == nil)
        #expect(await waitFor { model.isObserving })
        #expect(model.error == nil)
        model.stop()
    }

    /// A step screen keeps showing the checkpoint its command started from while MarmotKit works
    /// through it. Saving a profile passes through a publication in progress — the proposal with
    /// neither Approve nor Discard offered — which read on its own is an interrupted one: drawn,
    /// it flashed "Your Profile Update Didn’t Finish" just before the step passed and the screen
    /// went back to the checklist.
    @Test func aStepScreenDoesNotShowTheStatesACommandPassesThrough() async {
        let runtime = FakeMarmotRuntime(accounts: [])
        runtime.onboardingState = F.snapshot(
            steps: [F.step(.profile, .needsInput, actions: [.editProfile, .continueWithout])]
        )
        let model = OnboardingCoordinator(accountRef: "account", runtime: runtime)
        model.start()
        await Self.waitUntil { model.isObserving }
        model.review(.profile)
        #expect(model.reviewingStep == .profile)

        runtime.onboardingRunGate.isEnabled = true
        let command = Task { await model.run() }
        await runtime.onboardingRunGate.waitUntilReached()
        #expect(model.isBusy)

        var publishing = F.snapshot(steps: [F.step(.profile, .checking)], revision: 2)
        publishing.proposal = F.proposal(.profile, revision: 2, profile: F.profile(name: "Ada"))
        runtime.onboardingSubscription?.deliver(publishing)
        await Self.waitUntil { model.snapshot?.revision == 2 }

        // The checkpoint itself moved on, and read alone it is an interrupted publication…
        #expect(AccountSetupProfilePlan(snapshot: model.snapshot).isInterrupted)
        // …but the screen still draws the one the save started from.
        #expect(model.settledSnapshot?.revision == 1)
        #expect(AccountSetupProfilePlan(snapshot: model.settledSnapshot).isInterrupted == false)
        #expect(model.reviewingStep == .profile)

        runtime.onboardingState = F.snapshot(steps: [F.step(.profile, .passed)], ready: true, revision: 2)
        runtime.onboardingRunGate.release()
        await command.value

        #expect(model.isBusy == false)
        #expect(model.settledSnapshot?.revision == 3)
        #expect(model.settledSnapshot == model.snapshot)
        #expect(model.reviewingStep == nil)
        #expect(model.error == nil)
        model.stop()
    }

    /// A command that fails releases the screen to the checkpoint MarmotKit actually ended on, so
    /// a publication that really was interrupted is still reported as one.
    @Test func aFailedCommandShowsTheCheckpointItEndedOn() async {
        let runtime = FakeMarmotRuntime(accounts: [])
        runtime.onboardingState = F.snapshot(
            steps: [F.step(.profile, .needsInput, actions: [.editProfile, .continueWithout])]
        )
        let model = OnboardingCoordinator(accountRef: "account", runtime: runtime)
        model.start()
        await Self.waitUntil { model.isObserving }
        model.review(.profile)

        runtime.onboardingRunGate.isEnabled = true
        runtime.runOnboardingError = FakeMarmotRuntimeError.unused
        let command = Task { await model.run() }
        await runtime.onboardingRunGate.waitUntilReached()

        var interrupted = F.snapshot(steps: [F.step(.profile, .retryableFailure, actions: [.retry])], revision: 2)
        interrupted.proposal = F.proposal(.profile, revision: 2, profile: F.profile(name: "Ada"))
        runtime.onboardingSubscription?.deliver(interrupted)
        await Self.waitUntil { model.snapshot?.revision == 2 }
        #expect(model.settledSnapshot?.revision == 1)

        runtime.onboardingRunGate.release()
        await command.value

        #expect(model.error != nil)
        #expect(model.settledSnapshot?.revision == 2)
        #expect(AccountSetupProfilePlan(snapshot: model.settledSnapshot).isInterrupted)
        #expect(model.reviewingStep == .profile)
        model.stop()
    }

    @Test func retryingAnInterruptedUpdateReplacesTheFailureWithProgress() {
        let model = OnboardingCoordinator.preview(
            steps: [F.step(.profile, .retryableFailure, actions: [.retry])],
            proposal: F.proposal(.profile, revision: 1, profile: F.profile(name: "Ada"))
        )
        let plan = AccountSetupProfilePlan(snapshot: model.settledSnapshot)
        let retry = AccountSetupProfileStep.ProfilePresentation(coordinator: model, active: plan.retryProgressKey)
        #expect(retry.introKeys(locale: .current) == ["We’re resuming your profile update."])
    }

    @Test func aPreviewCoordinatorRunsNothing() async {
        let model = OnboardingCoordinator.preview(steps: [F.step(.relays, .retryableFailure, actions: [.retry])])

        await model.retry(.relays)
        let cancelled = await model.cancel()
        await model.recover(acknowledgeLatestOnlyEvidence: true)

        #expect(cancelled == false)
        #expect(model.snapshot?.revision == 1)
        #expect(model.error == nil)
    }
}
