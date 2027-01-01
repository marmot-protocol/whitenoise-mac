import Foundation
import MarmotKit
import Observation

/// Restores and drives MarmotKit's durable onboarding checkpoint for one account. The UI renders
/// this snapshot instead of maintaining a second checklist that can diverge after termination.
@MainActor
@Observable
final class OnboardingCoordinator {
    private(set) var snapshot: OnboardingSnapshotFfi?
    /// The initial read may return no checkpoint. Add Profile can then offer sign-in again.
    private(set) var hasReadCheckpoint = false
    private(set) var recoveryRequired = false
    private(set) var isBusy = false {
        didSet {
            guard isBusy != oldValue else { return }
            snapshotBeforeCommand = isBusy ? snapshot : nil
        }
    }
    /// The checkpoint the command in flight started from, held for `settledSnapshot`; nil while
    /// nothing runs.
    private var snapshotBeforeCommand: OnboardingSnapshotFfi?
    private(set) var isObserving = false
    private var lastError: String? {
        // A fresh failure can arrive while Try Again is still reading the checkpoint,
        // including a failed cancellation with the same message as the previous error.
        didSet { failureSource = lastError == nil ? nil : .setup }
    }

    /// Cancel Sign-In belongs to the checklist. Reviewing a step hides that failure until
    /// Back, leaving the underlying error in place for command results and automatic retries.
    var error: String? {
        if reviewingStep != nil, failureSource == .cancellation { return nil }
        return lastError
    }

    /// The checklist can hide a previous failure while rereading the checkpoint. The original
    /// error still drives the shell's routing and the automatic command policy.
    struct ChecklistFailure: Equatable {
        let message: String
        let isCancellation: Bool
    }
    private enum FailureSource { case setup, cancellation, readAfterCancellation, supersededProfileRetry }
    private var failureSource: FailureSource?
    private var isCancellingSignIn = false
    private var isReadingAfterCancellation = false

    /// Keep the closing pane until the fresh read replaces the old checklist.
    var isClosingSignIn: Bool {
        isCancellingSignIn || isReadingAfterCancellation
    }

    /// A cancelled checkpoint can still be needed for shell routing, but its steps are obsolete.
    var hasObsoleteChecklist: Bool { isReadingAfterCancellation || failureSource == .readAfterCancellation }

    var checklistGuide: AccountSetupGuide {
        AccountSetupGuide(
            snapshot: hasObsoleteChecklist ? nil : snapshot,
            recoveryRequired: !hasObsoleteChecklist && recoveryRequired,
            acknowledgesSingleDeviceAutomatically: offersLinkingAfterSetup,
            isClosingSignIn: isClosingSignIn,
            hasFailure: visibleChecklistFailure != nil
        )
    }

    var visibleChecklistFailure: ChecklistFailure? {
        guard let error, let failureSource, !isBusy, !(isDurablyReady && hasConfirmedOpenChats) else { return nil }
        // Back should show the same profile result as the step. Keep failures that
        // the checklist needs for recovery or for a different unfinished step.
        if failureSource == .supersededProfileRetry, currentStep?.step == .profile,
            snapshot?.cancellationPending == false, !recoveryRequired
        {
            return nil
        }
        return ChecklistFailure(message: error, isCancellation: failureSource == .cancellation)
    }

    /// Set once this coordinator has installed a snapshot that was not ready, i.e. the user has
    /// been walked through at least one check on this launch. Only then does entering the chats
    /// wait for `openChats()`; an account whose checkpoint was already ready goes straight in.
    private(set) var hasShownIncompleteSetup = false
    private(set) var hasConfirmedOpenChats = false
    /// Set by the shell once it has left onboarding for this account's chats. From then on the
    /// checkpoint is history: Settings → Add Account reopens onboarding with this scope still
    /// active, and must land on Welcome rather than on this account's finished checklist.
    private(set) var hasEnteredChats = false
    /// The step whose own screen stands in place of the checklist, or nil while the checklist is
    /// showing. Navigation only — no progress lives here, so losing it on relaunch just lands the
    /// user back on the checklist, which reopens the same step. Cleared by `install` once the step
    /// passes, is skipped, or a cancellation starts; see `closeFinishedReview()`.
    private(set) var reviewingStep: OnboardingStepFfi?
    /// Non-nil when the user chose Reconnect Signer on a step waiting for a remote signer.
    private(set) var reconnectingStep: OnboardingStepFfi?
    /// The step can outlive its view during signer reconnection. Keep the retry message for
    /// that step across a repeat delivery of the same checkpoint, separate from session errors.
    private var retryFailure: (step: OnboardingStepFfi, message: String)?

    func retryError(for step: OnboardingStepFfi) -> String? {
        retryFailure?.step == step ? retryFailure?.message : nil
    }

    /// A retry can fail after the subscription has already supplied a newer profile result.
    /// Keep the failure for command handling and automatic retry policy, off the newer form.
    var profileCommandError: String? {
        failureSource == .supersededProfileRetry ? nil : error
    }

    /// Active `https://` `auth_url` challenge observed from `nip46Resume` while an onboarding
    /// command is waiting on the remote signer.
    private(set) var signerAuthChallenge: RemoteSignerAuthChallenge?
    private(set) var hasAcknowledgedSignerAuth = false
    let isExternalSigner: Bool

    @ObservationIgnored let accountRef: String
    /// Nil only for a preview, which renders a fixed snapshot and runs nothing.
    @ObservationIgnored let runtime: (any MarmotRuntime)?
    @ObservationIgnored private var observationTask: Task<Void, Never>?
    @ObservationIgnored private var operationTask: Task<Void, Never>?
    @ObservationIgnored private var signerMonitorTask: Task<Void, Never>?
    @ObservationIgnored private var activeSignerSession: (any Nip46SessionHandle)?
    @ObservationIgnored private var awaitsSignInAfterCancellation = false
    @ObservationIgnored private let signerPollIntervalNanoseconds: UInt64
    /// The revision an automatic follows action last ran against, so a core that answers it with
    /// the same snapshot stops the loop instead of spinning on it. Not a staleness token: it never
    /// guards a write, it only refuses to repeat one automatic command on an unchanged snapshot.
    @ObservationIgnored private var lastAutomaticRevision: UInt64?

    /// Whether finishing setup leads into device linking, so the single-device step can say so. Only
    /// a runtime with `deviceGroupsEnabled` links; the step itself never offers a Link
    /// action, as MDK asks.
    var offersLinkingAfterSetup: Bool {
        runtime?.deviceGroupsEnabled == true
    }

    init(
        accountRef: String,
        runtime: any MarmotRuntime,
        isExternalSigner: Bool = false,
        signerPollIntervalNanoseconds: UInt64 = 250_000_000
    ) {
        self.accountRef = accountRef
        self.runtime = runtime
        self.isExternalSigner = isExternalSigner
        self.signerPollIntervalNanoseconds = signerPollIntervalNanoseconds
    }

    private init(previewSnapshot: OnboardingSnapshotFfi, isExternalSigner: Bool = false) {
        accountRef = previewSnapshot.accountIdHex
        runtime = nil
        self.isExternalSigner = isExternalSigner
        self.signerPollIntervalNanoseconds = 250_000_000
        snapshot = previewSnapshot
    }

    /// A coordinator that shows `snapshot` and does nothing when pressed, for `#Preview`. Not
    /// `DEBUG`-only: `#Preview` blocks compile in Release too.
    static func preview(
        steps: [OnboardingStepStateFfi],
        proposal: OnboardingRepairProposalFfi? = nil,
        singleDeviceNotice: OnboardingSingleDeviceNoticeFfi? = nil,
        reviewing: OnboardingStepFfi? = nil
    ) -> OnboardingCoordinator {
        let model = OnboardingCoordinator(
            previewSnapshot: OnboardingSnapshotFfi(
                accountIdHex: "preview",
                recoveryEpoch: nil,
                revision: 1,
                ready: false,
                steps: steps,
                proposal: proposal,
                singleDeviceNotice: singleDeviceNotice,
                cancellationPending: false
            )
        )
        if let reviewing { model.review(reviewing) }
        return model
    }

    /// Starts a new session on the checkpoint, on the checklist: every caller — Try Again,
    /// Cancel, Recover — begins again from the top, so no step's screen survives into it.
    func start() {
        stop()
        failureSource = nil
        isReadingAfterCancellation = awaitsSignInAfterCancellation
        reviewingStep = nil
        retryFailure = nil
        // A new session may send an automatic command once more on the same revision: Try Again
        // after an automatic acknowledgement threw would otherwise find it already spent.
        lastAutomaticRevision = nil
        observationTask = Task { [weak self] in await self?.restoreAndObserve() }
    }

    /// A successful cancel removes the old checkpoint. A new sign-in can reuse this account
    /// scope, so read the new attempt and observe its updates as a fresh setup.
    func resumeAfterCancelledSignIn() {
        guard awaitsSignInAfterCancellation else { return }
        awaitsSignInAfterCancellation = false
        hasReadCheckpoint = false
        snapshot = nil
        recoveryRequired = false
        lastError = nil
        hasShownIncompleteSetup = false
        hasConfirmedOpenChats = false
        hasEnteredChats = false
        start()
    }

    func stop() {
        observationTask?.cancel()
        observationTask = nil
        operationTask?.cancel()
        operationTask = nil
        stopSignerMonitor()
        reconnectingStep = nil
        isBusy = false
        isReadingAfterCancellation = false
        isCancellingSignIn = false
        isObserving = false
    }

    func beginReconnectSigner(for step: OnboardingStepFfi) {
        guard !isBusy, snapshot?.cancellationPending != true else { return }
        reconnectingStep = step
    }

    func cancelReconnectSigner() {
        reconnectingStep = nil
    }

    func finishReconnectSigner(for step: OnboardingStepFfi) async {
        reconnectingStep = nil
        await retry(step)
    }

    func acknowledgeSignerAuthChallenge() {
        guard let session = activeSignerSession,
            let challenge = signerAuthChallenge
        else { return }
        do {
            try session.completeAuth(requestId: challenge.requestId)
            hasAcknowledgedSignerAuth = true
        } catch {
            // Stale challenge id; polling or the in-flight command will update state.
        }
    }

    func cancelSignerAuthChallenge() {
        guard let session = activeSignerSession,
            let challenge = signerAuthChallenge
        else { return }
        do {
            try session.cancelRequest(requestId: challenge.requestId)
            signerAuthChallenge = nil
            hasAcknowledgedSignerAuth = false
        } catch {
            // Stale request id; command will settle on its own.
        }
    }

    /// The checkpoint a step's screen renders: `snapshot`, except while a command is in flight,
    /// when it stays on the checkpoint the command started from until the command settles.
    ///
    /// MarmotKit reports every state a command passes through, and some of them read as failures
    /// out of context: a publication that has started but not finished carries its proposal with
    /// neither Approve nor Discard offered, which is exactly what an interrupted one looks like.
    /// Redrawn as they arrive, they flash "didn’t finish" on a screen whose step then passes and
    /// closes. The checklist keeps following `snapshot`, where a check's progress is the point.
    /// `whitenoise-ios` holds its step sheets the same way (`AccountSetupRecoveryPresentation`).
    var settledSnapshot: OnboardingSnapshotFfi? {
        snapshotBeforeCommand ?? snapshot
    }

    var isDurablyReady: Bool {
        snapshot?.ready == true && snapshot?.cancellationPending == false
    }

    /// Whether the profile check has finished (passed or skipped), so MDK's local directory now
    /// holds whatever kind:0 profile onboarding found for this identity.
    var isProfileStepComplete: Bool {
        snapshot?.steps.first { $0.step == .profile }.map { AccountSetupGuide.isComplete($0.status) } == true
    }

    /// Whether the shell may leave onboarding for the chat list. A guided setup ends on its own
    /// "You’re ready to chat" step, which the user leaves with Open Chats, instead of the chat list
    /// replacing the checklist the moment the last check passes.
    var canEnterChats: Bool {
        isDurablyReady && (!hasShownIncompleteSetup || hasConfirmedOpenChats)
    }

    func openChats() {
        guard isDurablyReady else { return }
        hasConfirmedOpenChats = true
    }

    /// Records that the shell entered the chats. See `hasEnteredChats`.
    func didEnterChats() {
        guard canEnterChats else { return }
        hasEnteredChats = true
    }

    /// Records that this account's chats are on screen however they got there: a launch or an
    /// account switch opens them without passing through onboarding, so `didEnterChats()` never
    /// runs for that scope. Without this, Settings → Add Profile reopened onboarding with a scope
    /// that had never "entered", so the account's own checklist could stand in for Welcome, and its
    /// next checkpoint revision sent the shell straight back to the chats. Unlike `didEnterChats()`,
    /// it does not need a ready checkpoint: the chats are already showing.
    func chatsAreShowing() {
        hasEnteredChats = true
    }

    /// Opens `step`'s own screen. Refused for a step the checkpoint does not list or has already
    /// finished, and while a cancellation is finishing.
    func review(_ step: OnboardingStepFfi) {
        guard let snapshot, !snapshot.cancellationPending,
            let state = snapshot.steps.first(where: { $0.step == step }),
            !AccountSetupGuide.isComplete(state.status)
        else { return }
        reviewingStep = step
    }

    /// Returns from a step's screen to the checklist.
    func endReview() {
        reviewingStep = nil
    }

    var currentStep: OnboardingStepStateFfi? {
        snapshot?.steps.first { !AccountSetupGuide.isComplete($0.status) }
    }

    func run() async { await update { try await $0.runOnboarding(accountRef: $1) } }

    func retry(_ step: OnboardingStepFfi) async {
        await update(retrying: step) { try await $0.retryOnboardingStep(accountRef: $1, step: step) }
    }

    func skip(_ step: OnboardingStepFfi) async {
        await update { try await $0.continueOnboardingWithout(accountRef: $1, step: step) }
    }

    func proposeRelays(step: OnboardingStepFfi, read: [String], write: [String]) async {
        await update {
            try await $0.proposeOnboardingRelays(
                accountRef: $1, step: step, readRelays: read, writeRelays: write
            )
        }
    }

    func setDiscoveryRelays(_ relays: [String]) async {
        await update { try await $0.setOnboardingDiscoveryRelays(accountRef: $1, discoveryRelays: relays) }
    }

    /// Approves the proposal on screen. One built on an inconclusive check (a relay that may hold
    /// newer settings never answered) needs `acceptingInconclusiveCheck`, which the view passes
    /// only once the user has confirmed at their own risk, as MDK asks.
    func approveRepair(acceptingInconclusiveCheck: Bool = false) async {
        guard let snapshot else { return }
        guard acceptingInconclusiveCheck || snapshot.proposal?.inconclusive != true else { return }
        let revision = snapshot.revision
        await update { try await $0.approveOnboardingRepair(accountRef: $1, revision: revision) }
    }

    /// Saves the profile step's form: uploads the cropped photo first, when there is one, then
    /// proposes the profile and approves that proposal, so a single Save publishes it — as iOS's
    /// `AccountSetupCommand.saveProfile` does. Returns whether the step passed.
    ///
    /// Never offered for an interrupted publication: `AccountSetupProfilePlan` turns editing off
    /// for one, and its screen finishes it with `retry(.profile)` instead.
    @discardableResult
    func saveProfile(displayName: String, about: String, avatar: SignUpProfileImage?) async -> Bool {
        let existing = snapshot?.proposal.flatMap { $0.step == .profile ? $0.profile : nil }
        // Save is disabled on an empty form; this keeps an empty one from reaching the upload.
        let staged = avatar.map { _ in "staged" }
        guard
            AccountSetupProfilePlan.metadata(
                displayName: displayName, about: about, pictureURL: staged, existing: existing
            ) != nil
        else { return false }
        await publish(step: .profile) { runtime, accountRef in
            var pictureURL: String?
            if let avatar {
                pictureURL = try await runtime.uploadProfileImage(
                    accountRef: accountRef, data: avatar.data, mediaType: avatar.mediaType, blossomServer: nil
                )
                try Task.checkCancellation()
            }
            // Checked before the upload above, so only a cancelled save gets here empty.
            guard
                let profile = AccountSetupProfilePlan.metadata(
                    displayName: displayName, about: about, pictureURL: pictureURL, existing: existing
                )
            else { throw CancellationError() }
            return try await runtime.proposeOnboardingProfile(accountRef: accountRef, profile: profile)
        }
        return lastError == nil && snapshot?.steps.first { $0.step == .profile }?.status == .passed
    }

    /// Use Default Relays: proposes the recommended relays for `step` and approves the proposal in
    /// one press. MDK merges the defaults with the checked record and keeps existing entries. A
    /// proposal built on an inconclusive check is left on screen instead, for the confirmation
    /// `approveRepair(acceptingInconclusiveCheck:)` needs.
    func useRecommendedRelays(step: OnboardingStepFfi) async {
        await publish(step: step) { try await $0.proposeOnboardingRecommendedRelays(accountRef: $1, step: step) }
    }

    /// Searches the default relays for the profile's existing settings. Publishes nothing.
    func searchDefaultRelays() async {
        await setDiscoveryRelays(MarmotClient.seedRelays)
    }

    /// Runs `propose`, checks that the snapshot it returns offers exactly that proposal for
    /// approval, and approves it.
    private func publish(
        step: OnboardingStepFfi,
        propose: @escaping (any MarmotRuntime, String) async throws -> OnboardingSnapshotFfi
    ) async {
        await update { runtime, accountRef in
            let proposed = try await propose(runtime, accountRef)
            try Task.checkCancellation()
            guard let proposal = proposed.proposal, proposal.step == step,
                proposal.revision == proposed.revision,
                proposed.steps.first(where: { $0.step == step })?.actions.contains(.approveRepair) == true
            else { throw AccountSetupFailure.settingsChanged }
            if proposal.inconclusive { return proposed }
            return try await runtime.approveOnboardingRepair(accountRef: accountRef, revision: proposed.revision)
        }
    }

    func acknowledgeSingleDevice() async {
        guard let revision = snapshot?.revision else { return }
        await update { try await $0.acknowledgeOnboardingSingleDevice(accountRef: $1, revision: revision) }
    }

    func cancelRepair() async {
        await update { try await $0.cancelOnboardingRepair(accountRef: $1) }
    }

    /// Replaces an unreadable checkpoint and starts over. Refused while another command is in
    /// flight or a cancellation is finishing, like `cancel()`.
    func recover(acknowledgeLatestOnlyEvidence: Bool) async {
        guard canStartSessionCommand, let runtime else { return }
        isBusy = true
        do {
            _ = try await runtime.recoverOnboarding(
                accountRef: accountRef,
                acknowledgeLatestOnlyEvidence: acknowledgeLatestOnlyEvidence
            )
            isBusy = false
            start()
        } catch is CancellationError {
            isBusy = false
        } catch {
            retryFailure = nil
            isBusy = false
            lastError = UserFacingError.message(for: error)
        }
    }

    /// Cancels the sign-in. Refused — returning false — while a command is in flight, since
    /// restarting the observation would only drop the wrapper task and leave MarmotKit working
    /// with every button enabled again, and while a cancellation is already finishing. Holds
    /// `isBusy` for its own call, so a second press during the first is refused too.
    @discardableResult
    func cancel() async -> Bool {
        guard canStartSessionCommand, let runtime else { return false }
        isBusy = true
        isCancellingSignIn = true
        do {
            try await runtime.cancelOnboarding(accountRef: accountRef)
            awaitsSignInAfterCancellation = true
            isBusy = false
            start()
            return true
        } catch {
            if !(error is CancellationError) { retryFailure = nil }
            isBusy = false
            isCancellingSignIn = false
            if !(error is CancellationError) {
                lastError = UserFacingError.message(for: error)
                failureSource = .cancellation
            }
            return false
        }
    }

    /// Whether `cancel()` or `recover` may run: nothing is in flight and no cancellation is
    /// finishing.
    var canStartSessionCommand: Bool {
        !isBusy && snapshot?.cancellationPending != true
    }

    private func restoreAndObserve() async {
        guard let runtime else { return }
        do {
            let restored = try await FFIExecutor.run { [runtime, accountRef] in
                (
                    try runtime.onboardingSnapshot(accountRef: accountRef),
                    try runtime.onboardingRecoveryRequired(accountRef: accountRef)
                )
            }
            try Task.checkCancellation()
            isReadingAfterCancellation = false
            hasReadCheckpoint = true
            guard let restoredSnapshot = restored.0 else {
                if awaitsSignInAfterCancellation { lastError = nil }
                snapshot = nil
                reviewingStep = nil
                recoveryRequired = restored.1
                return
            }
            // Through `install`, like every other checkpoint, so the restored one also counts
            // toward `hasShownIncompleteSetup` — not only the subscription snapshot after it.
            install(restoredSnapshot, restoring: true)
            // MarmotKit's answer, not the snapshot's epoch that `install` read it from, so the
            // screen check `install` ran has to see the final value too.
            recoveryRequired = restored.1
            closeFinishedReview()

            let subscription = try await FFIExecutor.run { [runtime, accountRef] in
                try runtime.subscribeOnboarding(accountRef: accountRef)
            }
            try Task.checkCancellation()
            install(runtime.onboardingSubscriptionSnapshot(subscription: subscription))
            isObserving = true
            runAutomaticallyIfNeeded()
            while let replacement = try await runtime.nextOnboardingSnapshot(subscription: subscription) {
                try Task.checkCancellation()
                install(replacement)
                runAutomaticallyIfNeeded()
            }
            try Task.checkCancellation()
            isObserving = false
        } catch is CancellationError {
            if !Task.isCancelled { isReadingAfterCancellation = false }
            return
        } catch {
            if !Task.isCancelled { retryFailure = nil }
            guard !Task.isCancelled else { return }
            isObserving = false
            lastError = UserFacingError.message(for: error)
            if isReadingAfterCancellation { failureSource = .readAfterCancellation }
            isReadingAfterCancellation = false
        }
    }

    private func update(
        retrying step: OnboardingStepFfi? = nil,
        _ operation: (any MarmotRuntime, String) async throws -> OnboardingSnapshotFfi
    ) async {
        guard !isBusy, let runtime else { return }
        isBusy = true
        if isExternalSigner {
            startSignerMonitor(runtime: runtime)
        }
        defer {
            stopSignerMonitor()
        }
        do {
            install(try await operation(runtime, accountRef))
            retryFailure = nil
        } catch is CancellationError {
            isBusy = false
            return
        } catch {
            let message = UserFacingError.message(for: error)
            lastError = message
            // Keep the failure across repeats of the checkpoint visible when the retry ends.
            // Profile progress or an unrelated revision can arrive without a new diagnosis.
            if step == .profile, hasNewProfileResult {
                retryFailure = nil
                failureSource = .supersededProfileRetry
            } else if let step, step == .profile || snapshotBeforeCommand == snapshot {
                retryFailure = (step, message)
            } else {
                retryFailure = nil
            }
        }
        isBusy = false
        runAutomaticallyIfNeeded()
    }

    /// A progress update or an unrelated revision cannot explain why the retry failed.
    private var hasNewProfileResult: Bool {
        guard let status = snapshot?.steps.first(where: { $0.step == .profile })?.status,
            [.needsInput, .retryableFailure, .waitingForSigner].contains(status)
        else { return false }
        return AccountSetupProfilePlan(snapshot: snapshot) != AccountSetupProfilePlan(snapshot: snapshotBeforeCommand)
    }

    private func startSignerMonitor(runtime: any MarmotRuntime) {
        stopSignerMonitor()
        let ref = accountRef
        let interval = signerPollIntervalNanoseconds
        signerMonitorTask = Task { [weak self] in
            guard let session = try? await runtime.nip46Resume(accountRef: ref) else { return }
            guard !Task.isCancelled, let self else { return }
            self.activeSignerSession = session
            while !Task.isCancelled {
                let status = session.status()
                if let challenge = RemoteSignerAuthChallenge(status: status) {
                    if self.signerAuthChallenge?.requestId != challenge.requestId {
                        self.signerAuthChallenge = challenge
                        self.hasAcknowledgedSignerAuth = false
                    }
                } else if status.state != .approval {
                    self.signerAuthChallenge = nil
                    self.hasAcknowledgedSignerAuth = false
                }
                do {
                    try await Task.sleep(nanoseconds: interval)
                } catch {
                    return
                }
            }
        }
    }

    private func stopSignerMonitor() {
        signerMonitorTask?.cancel()
        signerMonitorTask = nil
        activeSignerSession = nil
        signerAuthChallenge = nil
        hasAcknowledgedSignerAuth = false
    }

    /// Installs `replacement` unless it is older than the checkpoint on screen. A restore skips
    /// that comparison: it starts a new session, and the checkpoint after a cancellation or a
    /// recovery may carry a lower revision than the one it replaces.
    private func install(_ replacement: OnboardingSnapshotFfi, restoring: Bool = false) {
        if !restoring, let snapshot, replacement.revision < snapshot.revision { return }
        if retryFailure != nil, replacement != snapshot { retryFailure = nil }
        snapshot = replacement
        if !replacement.ready { hasShownIncompleteSetup = true }
        recoveryRequired = replacement.recoveryEpoch != nil
        lastError = nil
        closeFinishedReview()
    }

    /// Sends a step's screen back to the checklist once there is nothing left to do on it: the
    /// step passed or was skipped, dropped out of the checkpoint, or the sign-in is being
    /// cancelled.
    private func closeFinishedReview() {
        guard let reviewingStep else { return }
        let state = snapshot?.steps.first { $0.step == reviewingStep }
        let finished = state.map { AccountSetupGuide.isComplete($0.status) } ?? true
        if finished || snapshot?.cancellationPending == true || recoveryRequired {
            self.reviewingStep = nil
            self.reconnectingStep = nil
        }
    }

    /// Runs a pending check, and settles the follows step the way iOS does: nobody is asked to
    /// review the people they follow during sign-in, so the step is skipped (or a follows proposal
    /// withdrawn) without a screen.
    private func runAutomaticallyIfNeeded() {
        guard !isDurablyReady, !isBusy,
            let snapshot, !snapshot.cancellationPending,
            operationTask == nil
        else { return }
        let operation: @MainActor (OnboardingCoordinator) async -> Void
        // Not after an error: a run that throws rather than returning a failed step would
        // otherwise be retried at once, forever. Try Again (`start()`) clears it.
        if lastError == nil, currentStep?.status == .pending {
            operation = { await $0.run() }
        } else if lastError == nil,
            Self.acknowledgesSingleDeviceAutomatically(snapshot, deviceGroupsEnabled: offersLinkingAfterSetup),
            lastAutomaticRevision != snapshot.revision
        {
            lastAutomaticRevision = snapshot.revision
            operation = { await $0.acknowledgeSingleDevice() }
        } else if lastError == nil, let followsAction = Self.automaticFollowsAction(snapshot),
            lastAutomaticRevision != snapshot.revision
        {
            lastAutomaticRevision = snapshot.revision
            switch followsAction {
            case .skip: operation = { await $0.skip(.follows) }
            case .cancelRepair: operation = { await $0.cancelRepair() }
            }
        } else {
            return
        }
        operationTask = Task { [weak self] in
            guard let self else { return }
            await operation(self)
            self.operationTask = nil
            self.runAutomaticallyIfNeeded()
        }
    }

    /// The automatic command in flight, if any, for a test to await rather than poll for.
    var automaticOperation: Task<Void, Never>? { operationTask }

    enum AutomaticFollowsAction: Equatable { case skip, cancelRepair }

    /// With device groups, the "Chats on this device" notice is acknowledged without a screen. It
    /// warns that signing in alone restores no chats; a device that can link is offered exactly that
    /// once setup finishes (`DeviceLinkSuggestionSheet`). MDK still pauses there before publishing
    /// this device's KeyPackage and still needs the acknowledgement, so this sends it. Without device
    /// groups the notice is shown as before: there is nothing to link to.
    static func acknowledgesSingleDeviceAutomatically(
        _ snapshot: OnboardingSnapshotFfi, deviceGroupsEnabled: Bool
    ) -> Bool {
        guard deviceGroupsEnabled, !snapshot.cancellationPending, snapshot.proposal == nil,
            let step = snapshot.steps.first(where: { !AccountSetupGuide.isComplete($0.status) })
        else { return false }
        return step.step == .singleDevice && step.actions.contains(.continueAnyway)
    }

    /// Ported from `whitenoise-ios`'s `AccountSetupPolicy.automaticAction`.
    static func automaticFollowsAction(_ snapshot: OnboardingSnapshotFfi) -> AutomaticFollowsAction? {
        guard !snapshot.cancellationPending else { return nil }
        if let proposal = snapshot.proposal {
            guard proposal.step == .follows,
                snapshot.steps.first(where: { $0.step == .follows })?.actions.contains(.cancelRepair) == true
            else { return nil }
            return .cancelRepair
        }
        guard let step = snapshot.steps.first(where: { !AccountSetupGuide.isComplete($0.status) }),
            step.step == .follows, step.actions.contains(.continueWithout)
        else { return nil }
        return .skip
    }
}

/// A setup action the coordinator refused before reaching MarmotKit.
enum AccountSetupFailure: LocalizedError, Equatable {
    /// The snapshot no longer offers what the user reviewed.
    case settingsChanged

    var errorDescription: String? {
        switch self {
        case .settingsChanged: L10n.string("Setup changed. Try again to review the latest options.")
        }
    }
}
