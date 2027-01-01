//
//  AccountSetupGuideTests.swift
//  whitenoise-macTests
//

import AppKit
import MarmotKit
import SwiftUI
import Testing

@testable import whitenoise_mac

/// The guided account setup after Sign In: the vertical checklist and which step it offers for
/// review, what each step's own screen offers, that a walked-through setup ends on Open Chats
/// instead of jumping to the chat list, and that its tallest states still fit the smallest window.
@Suite(.serialized) @MainActor struct AccountSetupGuideTests {
    private typealias F = OnboardingFixtures

    // MARK: - Checklist

    @Test func whileChecksRunNoStepIsOfferedForReview() {
        let guide = AccountSetupGuide(
            snapshot: F.snapshot(steps: [
                F.step(.profile, .passed),
                F.step(.follows, .skipped),
                F.step(.relays, .checking),
                F.step(.inboxRelays, .pending),
            ]),
            recoveryRequired: false
        )

        #expect(guide.phase == .working(F.step(.relays, .checking)))
        #expect(guide.reviewStep == nil)
        #expect(guide.steps.map { AccountSetupGuide.checkState($0) } == [.passed, .skipped, .checking, .pending])
        #expect(guide.titleKey == "Getting Ready to Chat")
        #expect(guide.checkingStep == .relays)
    }

    @Test func closingSuppressesUnfinishedChecksAndKeepsCompletedResults() {
        let snapshot = F.snapshot(steps: [
            F.step(.profile, .passed), F.step(.follows, .skipped), F.step(.relays, .checking),
            F.step(.inboxRelays, .pending),
        ])
        let closing = AccountSetupGuide(
            snapshot: snapshot, recoveryRequired: false, isClosingSignIn: true, hasFailure: true)
        #expect(closing.phase == .cancelling)
        #expect(closing.checkingStep == nil)
        #expect(closing.steps.map { closing.rowState($0) } == [.passed, .skipped, nil, nil])

        let stopped = AccountSetupGuide(snapshot: snapshot, recoveryRequired: false, hasFailure: true)
        #expect(stopped.phase == .stopped)
        #expect(stopped.subtitleKey == nil)
        #expect(stopped.checkingStep == nil)
        #expect(stopped.steps.map { stopped.rowState($0) } == [.passed, .skipped, nil, nil])
    }

    @Test func aFailedReadDuringPendingCancellationStopsProgressWithoutReopeningTheStep() {
        var snapshot = F.snapshot(steps: [F.step(.relays, .retryableFailure, actions: [.retry])])
        snapshot.cancellationPending = true
        let guide = AccountSetupGuide(snapshot: snapshot, recoveryRequired: false, hasFailure: true)
        #expect(guide.phase == .stopped)
        #expect(guide.reviewStep == nil)
        #expect(guide.steps.map { guide.rowState($0) } == [nil])
        let recovery = AccountSetupGuide(snapshot: snapshot, recoveryRequired: true, hasFailure: true)
        #expect(recovery.phase == .stopped)
    }

    @Test func checkingProgressFollowsTheVisibleCheckEvenWhenAnEarlierStepNeedsReview() {
        let snapshot = F.snapshot(steps: [
            F.step(.relays, .retryableFailure, actions: [.retry]), F.step(.inboxRelays, .checking),
        ])
        let guide = AccountSetupGuide(snapshot: snapshot, recoveryRequired: false)
        #expect(guide.reviewStep == .relays)
        #expect(guide.checkingStep == .inboxRelays)
        #expect(guide.steps.map { guide.rowState($0) } == [.requiredFix, .checking])
    }

    @Test func cancellationFailureLeavesTheStepAvailableForReview() {
        let snapshot = F.snapshot(steps: [F.step(.profile, .needsInput, actions: [.continueWithout])])
        let closing = AccountSetupGuide(snapshot: snapshot, recoveryRequired: false, isClosingSignIn: true)
        #expect(closing.reviewStep == nil)
        let failed = AccountSetupGuide(snapshot: snapshot, recoveryRequired: false, hasFailure: true)
        #expect(failed.reviewStep == .profile)
    }

    @Test func onlyTheFirstUnfinishedStepCanBeReviewed() {
        let relays = F.step(.relays, .retryableFailure, actions: [.retry, .useRecommendedRelays])
        let device = F.step(.singleDevice, .needsInput, actions: [.continueAnyway])
        let guide = AccountSetupGuide(
            snapshot: F.snapshot(steps: [F.step(.profile, .passed), relays, device]),
            recoveryRequired: false
        )

        #expect(guide.phase == .attention(relays))
        #expect(guide.reviewStep == .relays)
        #expect(guide.titleKey == "A Little More to Do")
    }

    /// The three "needs attention" splits iOS draws: an acknowledgment, an optional review, or a
    /// fix that cannot be skipped.
    @Test func attentionStatesSplitByWhatTheUserIsAskedFor() {
        let device = F.step(.singleDevice, .needsInput, actions: [.continueAnyway])
        let profile = F.step(.profile, .needsInput, actions: [.continueWithout, .editProfile])
        let relays = F.step(.relays, .needsInput, actions: [.continueAnyway, .continueWithout, .retry])

        #expect(AccountSetupGuide.checkState(device) == .acknowledgment)
        #expect(AccountSetupGuide.checkState(profile) == .optionalReview)
        #expect(AccountSetupGuide.checkState(relays) == .requiredFix)
        #expect(AccountSetupGuide.CheckState.requiredFix.subtitleKey == "Fix to continue")
        #expect(AccountSetupGuide.CheckState.optionalReview.subtitleKey == "Review or skip")
        #expect(AccountSetupGuide.CheckState.acknowledgment.subtitleKey == "Review to continue")
    }

    @Test func recoveryOutranksCancellationWhichOutranksReady() {
        let ready = F.snapshot(steps: [F.step(.profile, .passed)], ready: true)
        var cancelling = ready
        cancelling.cancellationPending = true

        #expect(AccountSetupGuide(snapshot: ready, recoveryRequired: false).phase == .ready)
        #expect(AccountSetupGuide(snapshot: cancelling, recoveryRequired: false).phase == .cancelling)
        #expect(AccountSetupGuide(snapshot: cancelling, recoveryRequired: true).phase == .recovery)
        // Recovery is not "a little more to do": nothing can be done but recover.
        #expect(
            AccountSetupGuide(snapshot: cancelling, recoveryRequired: true).titleKey == "Recover Sign-In Setup"
        )
    }

    // MARK: - Profile step

    @Test func anEditableProfileOffersTheFormSaveAndNotNow() {
        let plan = AccountSetupProfilePlan(
            snapshot: F.snapshot(steps: [
                F.step(.profile, .needsInput, actions: [.editProfile, .continueWithout])
            ])
        )

        #expect(plan.canEdit)
        #expect(plan.canSkip)
        #expect(plan.primaryAction == .save)
        #expect(plan.titleKey == "Add Your Profile")
        #expect(plan.headingKey == "Add Your Profile")
    }

    @Test func aFailedProfileLookupOffersTryAgainAndExplainsTheFailure() {
        let plan = AccountSetupProfilePlan(
            snapshot: F.snapshot(steps: [
                F.step(
                    .profile, .retryableFailure, findings: [.preview(issue: .timedOut, endpoint: nil)],
                    actions: [.retry, .continueWithout]
                )
            ])
        )

        #expect(plan.canEdit == false)
        #expect(plan.primaryAction == .retry)
        #expect(plan.titleKey == "Couldn’t Load Your Profile")
        #expect(plan.headingKey == nil)
        #expect(plan.actionErrorContextKey == "The earlier profile check timed out.")
        #expect(
            plan.messageKeys == [
                "The service we checked took too long to respond.",
                "Try again, or continue signing in without changing your profile.",
            ]
        )
    }

    @Test func aFailedProfileRetryDoesNotRepeatAnEarlierSignerFailure() {
        var snapshot = F.snapshot(steps: [
            F.step(
                .profile, .waitingForSigner, findings: [.preview(issue: .signerUnavailable, endpoint: nil)],
                actions: [.reconnectSigner, .retry])
        ])
        let waiting = AccountSetupProfilePlan(snapshot: snapshot)
        #expect(waiting.messageKeys == ["Your signer is unavailable.", "Reconnect your signer or try again."])
        #expect(waiting.actionErrorContextKey == nil)

        snapshot.proposal = F.proposal(.profile, profile: F.profile(name: "Ada"))
        let interrupted = AccountSetupProfilePlan(snapshot: snapshot)
        #expect(interrupted.actionErrorContextKey == "Your Profile Update Didn’t Finish")
        #expect(interrupted.messageKeys == waiting.messageKeys)
    }

    @Test func aDeclinedProfileRequestNamesOnlyTheAvailableRecoveryAction() {
        var snapshot = F.snapshot(steps: [
            F.step(
                .profile, .waitingForSigner, findings: [.preview(issue: .signerRejected, endpoint: nil)],
                actions: [.reconnectSigner])
        ])
        let reason = "Your signer declined the request."
        #expect(
            AccountSetupProfilePlan(snapshot: snapshot).messageKeys == [reason, "Reconnect your signer to continue."])
        snapshot.proposal = F.proposal(.profile, profile: F.profile(name: "Ada"))
        #expect(
            AccountSetupProfilePlan(snapshot: snapshot).messageKeys == [
                reason, "Reconnect your signer to finish publishing your changes.",
            ])
        snapshot.steps[0].actions = [.retry]
        #expect(AccountSetupProfilePlan(snapshot: snapshot).messageKeys == [reason, "Try again to continue."])
    }

    @Test func anInterruptedProfilePublicationCanOnlyBeFinished() {
        var snapshot = F.snapshot(steps: [
            F.step(.profile, .retryableFailure, actions: [.retry, .continueWithout])
        ])
        snapshot.proposal = F.proposal(.profile, profile: F.profile(name: "Ada"))
        let plan = AccountSetupProfilePlan(snapshot: snapshot)

        #expect(plan.isInterrupted)
        #expect(plan.canEdit == false)
        #expect(plan.canSkip == false)
        #expect(plan.primaryAction == .retry)
    }

    @Test func theNameFieldWritesBothNostrNamesAndKeepsUnshownFields() {
        var existing = F.profile(name: "old")
        existing.nip05 = "ada@example.com"
        existing.picture = "https://example.com/old.jpg"

        let profile = AccountSetupProfilePlan.metadata(
            displayName: "  Ada  ", about: "Hi", pictureURL: "https://example.com/new.jpg", existing: existing
        )

        #expect(profile?.name == "Ada")
        #expect(profile?.displayName == "Ada")
        #expect(profile?.about == "Hi")
        #expect(profile?.picture == "https://example.com/new.jpg")
        #expect(profile?.nip05 == "ada@example.com")
        #expect(AccountSetupProfilePlan.metadata(displayName: " ", about: "", pictureURL: nil, existing: nil) == nil)
    }

    @Test func savingTheProfileUploadsThePhotoThenProposesAndApproves() async throws {
        let runtime = FakeMarmotRuntime(accounts: [])
        var snapshot = F.snapshot(steps: [F.step(.profile, .needsInput, actions: [.editProfile, .approveRepair])])
        // The fake's run and propose each only bump the revision, so the proposal propose returns
        // has to be there already, at the revision it will return: 1, then 2 after run, then 3.
        var reviewed = F.profile(name: "Ada")
        reviewed.nip05 = "ada@example.com"
        reviewed.lud16 = "ada@ln.example.com"
        snapshot.proposal = F.proposal(.profile, revision: 3, profile: reviewed)
        runtime.onboardingState = snapshot
        let model = OnboardingCoordinator(accountRef: "account", runtime: runtime)
        await model.run()
        let photo = SignUpProfileImage(
            attachment: try await AvatarImageCropper.attachment(fromCroppedImageData: Self.jpeg())
        )

        await model.saveProfile(displayName: "Ada", about: "", avatar: photo)

        #expect(runtime.uploadedProfileImageData == photo.data)
        // What was published: the uploaded photo, the typed name, and the fields the form does
        // not show carried over from the proposal it was filled from.
        let published = runtime.proposedOnboardingProfiles.last
        #expect(runtime.proposedOnboardingProfiles.count == 1)
        #expect(published?.picture == runtime.uploadedProfileImageURL)
        #expect(published?.displayName == "Ada")
        #expect(published?.name == "Ada")
        #expect(published?.nip05 == "ada@example.com")
        #expect(published?.lud16 == "ada@ln.example.com")
        #expect(model.error == nil)
        // Approved: one revision past the proposal.
        #expect(model.snapshot?.revision == 4)
    }

    @Test func publishingRefusesAProposalTheSnapshotDoesNotOffer() async {
        let runtime = FakeMarmotRuntime(accounts: [])
        runtime.onboardingState = F.snapshot(steps: [
            F.step(.relays, .needsInput, actions: [.useRecommendedRelays])
        ])
        let model = OnboardingCoordinator(accountRef: "account", runtime: runtime)
        await model.run()

        await model.useRecommendedRelays(step: .relays)

        #expect(model.error == AccountSetupFailure.settingsChanged.errorDescription)
    }

    /// A proposal built on an inconclusive check (a relay that may hold newer settings never
    /// answered) is never saved without the user's at-your-own-risk confirmation, as MDK asks:
    /// Use Default Relays stops at the proposal, and Approve needs the confirmed flag.
    @Test func anInconclusiveProposalIsSavedOnlyOnceTheUserConfirms() async {
        let runtime = FakeMarmotRuntime(accounts: [])
        var snapshot = F.snapshot(steps: [
            F.step(.relays, .retryableFailure, actions: [.useRecommendedRelays, .approveRepair, .cancelRepair])
        ])
        // Run makes it revision 2, propose 3 (see the profile test above).
        var proposal = F.proposal(.relays, revision: 3, reads: ["wss://relay.example"])
        proposal.inconclusive = true
        snapshot.proposal = proposal
        runtime.onboardingState = snapshot
        let model = OnboardingCoordinator(accountRef: "account", runtime: runtime)
        await model.run()

        await model.useRecommendedRelays(step: .relays)
        #expect(model.error == nil)
        #expect(model.snapshot?.revision == 3)

        await model.approveRepair()
        #expect(model.snapshot?.revision == 3)

        await model.approveRepair(acceptingInconclusiveCheck: true)
        #expect(model.error == nil)
        #expect(model.snapshot?.revision == 4)
    }

    // MARK: - Relay steps

    @Test func saveAnywayDoesNotApproveAReplacementRelayList() async {
        let runtime = FakeMarmotRuntime(accounts: [])
        var snapshot = F.snapshot(steps: [F.step(.relays, .needsInput, actions: [.approveRepair, .cancelRepair])])
        snapshot.proposal = F.proposal(.relays, revision: 2, reads: ["wss://first.example"])
        snapshot.proposal?.inconclusive = true
        let model = await F.coordinator(snapshot, runtime: runtime)
        let reviewed = AccountSetupRelayPlan(model: model, step: .relays)

        snapshot.revision = 2
        snapshot.proposal = F.proposal(.relays, revision: 3, reads: ["wss://second.example"])
        snapshot.proposal?.inconclusive = true
        runtime.onboardingState = snapshot
        await model.run()
        #expect(model.snapshot?.proposal?.readRelays == ["wss://second.example"])

        await reviewed.approveIfCurrent(using: model, confirmed: true)
        #expect(model.snapshot?.revision == 3)
        let replacement = AccountSetupRelayPlan(model: model, step: .relays)
        await replacement.approveIfCurrent(using: model, confirmed: true)
        #expect(model.error == nil)
        #expect(model.snapshot?.revision == 4)
    }

    @Test func missingRelaysLeadWithTheDefaultsAndListThem() {
        let plan = AccountSetupRelayPlan(
            snapshot: F.snapshot(steps: [
                F.step(
                    .relays, .needsInput,
                    actions: [.retry, .editRelays, .editDiscoveryRelays, .useRecommendedRelays]
                )
            ]),
            step: .relays
        )

        #expect(plan.primaryAction == .useDefaults)
        #expect(plan.secondaryActions == [.edit, .discovery])
        #expect(plan.statusTitleKey == "No Usable Relay List Found")
        let list = plan.addressList(defaultRelays: ["wss://a.example"], searchRelays: [])
        #expect(list?.headerKey == "Default Relays")
        #expect(list?.entries.first?.roleKey == "Read and write")
        #expect(list.flatMap { AccountSetupRelayPlan.sharedRoleKey($0.entries) } == "Read and write")
    }

    @Test func aDefaultsErrorKeepsThePublicationGuidanceAndOmitsOnlyTheSearchHint() async {
        for step in [OnboardingStepFfi.relays, .inboxRelays] {
            let state = F.step(step, .needsInput, actions: [.useRecommendedRelays, .editDiscoveryRelays])
            let runtime = FakeMarmotRuntime(accounts: [])
            let model = await F.coordinator(F.snapshot(steps: [state]), runtime: runtime)
            let hint = "Find My Relays checks an address you enter for your settings without publishing changes."
            let idle = AccountSetupRelayPlan(model: model, step: step).messageKeys
            runtime.onboardingState = nil
            await model.useRecommendedRelays(step: step)
            let plan = AccountSetupRelayPlan(model: model, step: step)
            let failed = plan.messageKeys
            #expect(idle.contains(hint))
            #expect(failed == idle.filter { $0 != hint })
            #expect(failed.contains { $0 == plan.publicationKey })
        }
    }

    /// Both defaults headings name the missing list. Other problems still need their own lines.
    @Test func theDefaultsCalloutDoesNotRepeatAMissingList() {
        let findings: [OnboardingFindingFfi] = [
            .preview(issue: .missing, endpoint: nil), .preview(issue: .unreachable, endpoint: "wss://a.example"),
        ]
        let defaults = AccountSetupRelayPlan(
            snapshot: F.snapshot(steps: [
                F.step(.relays, .needsInput, findings: findings, actions: [.useRecommendedRelays, .editRelays])
            ]),
            step: .relays
        )
        let edit = AccountSetupRelayPlan(
            snapshot: F.snapshot(steps: [F.step(.relays, .needsInput, findings: findings, actions: [.editRelays])]),
            step: .relays
        )

        let inbox = AccountSetupRelayPlan(
            snapshot: F.snapshot(steps: [
                F.step(.inboxRelays, .needsInput, findings: findings, actions: [.useRecommendedRelays, .editRelays])
            ]),
            step: .inboxRelays
        )

        #expect(defaults.listedFindings.map(\.issue) == [.unreachable])
        #expect(edit.listedFindings.map(\.issue) == [.missing, .unreachable])
        #expect(inbox.statusTitleKey == "No Usable Inbox Relays Found")
        #expect(inbox.listedFindings.map(\.issue) == [.unreachable])
    }

    @Test func anIncompleteInboxCheckDoesNotClaimTheListIsMissing() {
        let plan = AccountSetupRelayPlan(
            snapshot: F.snapshot(steps: [
                F.step(.inboxRelays, .retryableFailure, actions: [.retry, .editRelays])
            ]),
            step: .inboxRelays
        )
        #expect(plan.statusTitleKey == "Couldn’t Check Your Inbox Relays")
        #expect(plan.showsFailureNotice)
        #expect(plan.checkHintKey == "Try again to continue.")
    }

    @Test func savingDefaultsKeepsAKnownResultButClearsAnEarlierCheckFailure() {
        for step in [OnboardingStepFfi.relays, .inboxRelays] {
            for status in [OnboardingStatusFfi.needsInput, .retryableFailure] {
                let state = F.step(step, status, actions: [.retry, .useRecommendedRelays])
                let plan = AccountSetupRelayPlan(snapshot: F.snapshot(steps: [state]), step: step)
                let idle = plan.headingKey(isBusy: false, active: nil)
                let saving = plan.headingKey(isBusy: true, active: .useDefaults)
                #expect(idle != nil)
                #expect(saving == (status == .needsInput ? idle : nil))
                #expect(plan.contextKeys.contains { $0 == plan.publicationKey })
            }
        }
    }

    @Test func relayIssuesCountReasonsAndGroupAddressesSeparatelyFromSearchDestinations() {
        let findings: [OnboardingFindingFfi] = [
            .preview(issue: .inspectionCompleted, endpoint: "wss://ok.example"),
            .preview(issue: .noUsableRoute, endpoint: "wss://first.example"),
            .preview(issue: .unreachable, endpoint: "wss://second.example"),
            .preview(issue: .paymentRequired, endpoint: "wss://first.example"),
            .preview(issue: .malformed, endpoint: nil),
        ]
        for step in [OnboardingStepFfi.relays, .inboxRelays] {
            let state = F.step(
                step, .needsInput, findings: findings, actions: [.retry, .editRelays, .editDiscoveryRelays])
            let plan = AccountSetupRelayPlan(snapshot: F.snapshot(steps: [state]), step: step)
            let issues = plan.issueLists.details
            #expect(issues.count == 4)
            #expect(issues.publicationStatusKey == nil)
            #expect(issues.groups.map(\.endpoint) == ["wss://first.example", "wss://second.example", nil])
            #expect(issues.groups.first?.reasons == ["No usable relay route was found.", "A relay requires payment."])
            let search = plan.addressList(defaultRelays: [], searchRelays: ["wss://lookup.example"])
            #expect(search?.entries.map(\.address) == ["wss://lookup.example"])
        }
    }

    @Test func findingsWithoutAnEditActionDoNotImplyTheCheckFailed() {
        let findings: [OnboardingFindingFfi] = [
            .preview(issue: .paymentRequired, endpoint: "wss://first.example"),
            .preview(issue: .noUsableRoute, endpoint: "wss://second.example"),
        ]
        for step in [OnboardingStepFfi.relays, .inboxRelays] {
            let title = step == .inboxRelays ? "Your Inbox Relays Need Attention" : "Your Relays Need Attention"
            let choices: [[OnboardingActionFfi]] = [[], [.retry], [.editDiscoveryRelays], [.reconnectSigner]]
            for actions in choices {
                let state = F.step(step, .needsInput, findings: findings, actions: actions)
                let plan = AccountSetupRelayPlan(snapshot: F.snapshot(steps: [state]), step: step)
                #expect(plan.issueLists.details.count == 2)
                #expect(plan.statusTitleKey == title)
            }
        }
    }

    @Test func aFailedCheckWithSeveralIssuesOnlyPromptsForAnAvailableRetry() {
        let findings: [OnboardingFindingFfi] = [
            .preview(issue: .rateLimited, endpoint: "wss://first.example"),
            .preview(issue: .recordChanged, endpoint: "wss://second.example"),
        ]
        for step in [OnboardingStepFfi.relays, .inboxRelays] {
            for canRetry in [true, false] {
                let state = F.step(
                    step, .retryableFailure, findings: findings,
                    actions: canRetry ? [.retry, .editDiscoveryRelays] : [.editDiscoveryRelays])
                let plan = AccountSetupRelayPlan(snapshot: F.snapshot(steps: [state]), step: step)
                #expect(plan.issueLists.details.groups.first?.reasons == ["A relay is limiting requests."])
                let change = canRetry ? AccountSetupGuide.issueKey(.recordChanged) : "The published settings changed."
                #expect(plan.issueLists.details.groups.last?.reasons.first == change)
                let title = step == .inboxRelays ? "Couldn’t Check Your Inbox Relays" : "Couldn’t Check Your Relays"
                #expect(plan.statusTitleKey == title)
                #expect(plan.issueLists.details.count == 2)
                #expect(plan.issueLists.cause.count == 0)
                #expect(plan.showsFailureNotice == canRetry)
                #expect(plan.checkHintKey == (canRetry ? AccountSetupGuide.issueKey(.rateLimited) : nil))
                #expect(plan.headingKey(isBusy: false, active: nil) == (canRetry ? nil : plan.statusTitleKey))
            }
        }
    }

    @Test func rateLimitTimingStaysWithTheAddressForASingleFaultOrSignerRecovery() {
        let limited = OnboardingFindingFfi.preview(issue: .rateLimited, endpoint: "wss://limited.example")
        let answered = OnboardingFindingFfi.preview(issue: .inspectionCompleted, endpoint: "wss://ok.example")
        let check = F.step(.relays, .retryableFailure, findings: [answered, limited], actions: [.retry])
        let single = AccountSetupRelayPlan(snapshot: F.snapshot(steps: [check]), step: .relays)
        let advice = "A relay is limiting requests. Try again in a moment."
        #expect(single.checkHintKey == nil)
        #expect(single.issueLists.cause.groups.first?.endpoint == limited.endpoint)
        #expect(single.issueLists.cause.groups.first?.reasons == [advice])

        let declined = OnboardingFindingFfi.preview(issue: .signerRejected, endpoint: nil)
        let waiting = F.step(
            .relays, .waitingForSigner, findings: [limited, declined], actions: [.reconnectSigner, .retry])
        let signer = AccountSetupRelayPlan(snapshot: F.snapshot(steps: [waiting]), step: .relays)
        #expect(signer.checkHintKey == "Reconnect your signer or try again.")
        #expect(signer.issueLists.details.groups.first?.reasons == [advice])
    }

    @Test func aDeclinedSignerRequestNamesOnlyAvailableRecoveryActions() {
        let reason = OnboardingFindingFfi.preview(issue: .signerRejected, endpoint: nil)
        let cases: [([OnboardingActionFfi], String)] = [
            ([.retry, .reconnectSigner], "Reconnect your signer or try again."),
            ([.reconnectSigner], "Reconnect your signer to continue."),
            ([.retry], "Try again to continue."),
        ]
        for (actions, hint) in cases {
            let state = F.step(.inboxRelays, .waitingForSigner, findings: [reason], actions: actions)
            let plan = AccountSetupRelayPlan(snapshot: F.snapshot(steps: [state]), step: .inboxRelays)
            #expect(plan.issueLists.cause.groups.first?.reasons == ["Your signer declined the request."])
            #expect(plan.checkHintKey == hint)
            #expect(plan.contextKeys.isEmpty)
        }
    }

    @Test func aFailedRetryReplacesTheSignerFailureButKeepsTheRelayFault() async {
        let cases: [(OnboardingStepFfi, OnboardingIssueFfi)] = [
            (.relays, .signerRejected), (.inboxRelays, .signerUnavailable),
        ]
        for (step, issue) in cases {
            let signer = OnboardingFindingFfi.preview(issue: issue, endpoint: "wss://signer.example")
            let fault = OnboardingFindingFfi.preview(issue: .timedOut, endpoint: "wss://a.example")
            let state = F.step(
                step, .waitingForSigner, findings: [signer, fault], actions: [.reconnectSigner, .retry])
            let runtime = FakeMarmotRuntime(accounts: [])
            let model = await F.coordinator(F.snapshot(steps: [state]), runtime: runtime)
            let initial = AccountSetupRelayPlan(model: model, step: step).issueLists
            #expect(initial.cause.count == 1)
            #expect(initial.cause.groups.first?.reasons.first == AccountSetupGuide.issueKey(issue))
            #expect(initial.cause.groups.first?.endpoint == signer.endpoint)
            #expect(initial.details.count == 1)
            #expect(initial.details.groups.first?.endpoint == fault.endpoint)
            runtime.onboardingState = nil
            await model.retry(step)

            let plan = AccountSetupRelayPlan(model: model, step: step)
            #expect(plan.error != nil && plan.error == model.error)
            #expect(plan.errorTitleKey == "Couldn’t Finish Relay Setup")
            #expect(plan.listedFindings == [signer, fault])
            #expect(plan.issueLists.cause.count == 0)
            #expect(plan.issueLists.details.count == 1)
            #expect(plan.issueLists.details.groups.first?.endpoint == fault.endpoint)
            #expect(plan.checkHintKey == nil)
            #expect(plan.primaryAction == .retry)
            #expect(plan.secondaryActions == [.reconnectSigner])

            // The same text from a different command should no longer displace the signer.
            await model.run()
            model.review(step)
            let reopened = AccountSetupRelayPlan(model: model, step: step)
            #expect(reopened.error == plan.error)
            #expect(reopened.errorTitleKey == "Couldn’t Continue Setup")
            #expect(reopened.headingKey(isBusy: false, active: nil) == reopened.statusTitleKey)
            #expect(reopened.messageKeys.contains("Reconnect your signer or try again."))
            #expect(reopened.issueLists.details.groups.map(\.endpoint) == [fault.endpoint])
            #expect(reopened.issueLists.cause.groups.first?.reasons.first == AccountSetupGuide.issueKey(issue))
        }
    }

    @Test func aFailedRetryKeepsRelayAddressesWithoutRepeatingRecoveryAdvice() async {
        let saved = "Your relay changes haven’t finished publishing. Your progress is saved."
        let limited = OnboardingFindingFfi.preview(issue: .rateLimited, endpoint: "wss://limited.example")
        let down = OnboardingFindingFfi.preview(issue: .unreachable, endpoint: "wss://down.example")
        let publication = OnboardingFindingFfi.preview(issue: .publicationFailed, endpoint: "wss://write.example")
        let changed = OnboardingFindingFfi.preview(issue: .recordChanged, endpoint: publication.endpoint)
        let answered = OnboardingFindingFfi.preview(issue: .inspectionCompleted, endpoint: "wss://read.example")
        let cases: [(OnboardingStepFfi, OnboardingStatusFfi)] = [
            (.relays, .retryableFailure), (.inboxRelays, .needsInput),
        ]
        for (step, status) in cases {
            let state = F.step(
                step, status, findings: [limited, down, answered, publication, changed],
                actions: [.retry, .editDiscoveryRelays])
            let runtime = FakeMarmotRuntime(accounts: [])
            let model = await F.coordinator(F.snapshot(steps: [state]), runtime: runtime)
            let initial = AccountSetupRelayPlan(model: model, step: step)
            let timing = AccountSetupGuide.issueKey(.rateLimited)
            let inlineReason = status == .retryableFailure ? "A relay is limiting requests." : timing
            #expect(initial.issueLists.details.groups.first?.reasons.first == inlineReason)
            #expect(initial.checkHintKey == (status == .retryableFailure ? timing : nil))
            #expect(initial.statusTitleKey == "Your Relay Update Didn’t Finish")
            #expect(initial.issueLists.details.publicationStatusKey == saved)

            runtime.onboardingState = nil
            await model.retry(step)
            let failed = AccountSetupRelayPlan(model: model, step: step)
            #expect(failed.error != nil && failed.error == model.error)
            #expect(failed.checkHintKey == nil)
            let issues = failed.issueLists.details
            #expect(issues.publicationStatusKey == saved)
            #expect(issues.count == 4)
            let facts = issues.groups
            #expect(facts.map(\.endpoint) == [limited.endpoint, down.endpoint, publication.endpoint])
            #expect(
                facts.flatMap(\.reasons) == [
                    "A relay is limiting requests.", "A relay could not be reached.",
                    saved, "The published settings changed.",
                ])
        }
    }

    @Test func aRepeatedCheckpointKeepsTheRetryMessageUntilTheStepChanges() async throws {
        let signer = OnboardingFindingFfi.preview(issue: .signerRejected, endpoint: nil)
        let state = F.step(.relays, .waitingForSigner, findings: [signer], actions: [.retry])
        let snapshot = F.snapshot(steps: [state])
        let runtime = FakeMarmotRuntime(accounts: [])
        runtime.onboardingState = snapshot
        let model = OnboardingCoordinator(accountRef: "account", runtime: runtime)
        model.start()
        defer { model.stop() }
        try #require(await waitFor { model.isObserving })
        let subscription = try #require(runtime.onboardingSubscription)
        runtime.onboardingState = nil
        await model.retry(.relays)
        let message = try #require(model.error)

        subscription.deliver(snapshot)
        try #require(await waitFor { model.error == nil })
        let repeated = AccountSetupRelayPlan(model: model, step: .relays)
        #expect(repeated.error == message)
        #expect(repeated.issueLists.details.count == 0)
        #expect(AccountSetupRelayPlan(model: model, step: .inboxRelays).error == nil)

        subscription.deliver(F.snapshot(steps: [state], revision: 2))
        try #require(await waitFor { model.snapshot?.revision == 2 })
        #expect(AccountSetupRelayPlan(model: model, step: .relays).error == nil)
    }

    @Test func aCheckWithOnlyASearchAndNoFaultDoesNotOfferARetry() {
        let answered = OnboardingFindingFfi.preview(issue: .inspectionCompleted, endpoint: "wss://a.example")
        let plan = AccountSetupRelayPlan(
            snapshot: F.snapshot(steps: [
                F.step(.relays, .retryableFailure, findings: [answered], actions: [.editDiscoveryRelays])
            ]),
            step: .relays
        )
        #expect(plan.checkHintKey == nil)
        #expect(!plan.showsFailureNotice)
    }

    @Test func onlyInconclusiveRelayProposalsSignalConfirmation() {
        for step in [OnboardingStepFfi.relays, .inboxRelays] {
            var snapshot = F.snapshot(steps: [F.step(step, .needsInput, actions: [.approveRepair, .cancelRepair])])
            snapshot.proposal = F.proposal(step, reads: ["wss://a.example"], writes: ["wss://a.example"])
            for inconclusive in [false, true] {
                snapshot.proposal?.inconclusive = inconclusive
                let plan = AccountSetupRelayPlan(snapshot: snapshot, step: step)
                #expect(plan.titleKey(.approve, isPrimary: true).hasSuffix("…") == inconclusive)
            }
        }
    }

    @Test func aProposalIsReviewedThenSavedOrDiscarded() {
        var snapshot = F.snapshot(steps: [F.step(.relays, .needsInput, actions: [.approveRepair, .cancelRepair])])
        snapshot.proposal = F.proposal(
            .relays, reads: ["wss://a.example", "wss://b.example"], writes: ["wss://a.example"])
        let plan = AccountSetupRelayPlan(snapshot: snapshot, step: .relays)

        #expect(plan.primaryAction == .approve)
        #expect(plan.secondaryActions == [.edit, .discard])
        #expect(plan.titleKey(.approve, isPrimary: true) == "Save Relay Changes")
        let entries = plan.addressList(defaultRelays: [], searchRelays: [])?.entries
        #expect(entries?.map(\.roleKey) == ["Read and write", "Read only"])
    }

    @Test func withoutDefaultsTheInboxSearchesTheDefaultRelaysFirst() {
        let plan = AccountSetupRelayPlan(
            snapshot: F.snapshot(steps: [
                F.step(.inboxRelays, .retryableFailure, actions: [.retry, .editDiscoveryRelays])
            ]),
            step: .inboxRelays
        )

        #expect(plan.primaryAction == .searchDefaults)
        #expect(plan.secondaryActions == [.retry, .discovery])
        #expect(plan.titleKey(.discovery, isPrimary: false) == "Find My Relays")
    }

    @Test func anInterruptedRelayPublicationOnlyRetries() {
        let saved = "Your relay changes haven’t finished publishing. Your progress is saved."
        let failure = OnboardingFindingFfi.preview(issue: .publicationFailed, endpoint: nil)
        let state = F.step(.relays, .retryableFailure, findings: [failure], actions: [.retry, .editRelays])
        var snapshot = F.snapshot(steps: [state])
        snapshot.proposal = F.proposal(.relays, reads: ["wss://a.example"], writes: ["wss://a.example"])
        let plan = AccountSetupRelayPlan(snapshot: snapshot, step: .relays)

        #expect(plan.isInterrupted)
        #expect(plan.primaryAction == .retry)
        #expect(plan.secondaryActions.isEmpty)
        #expect(plan.showsFailureNotice)
        #expect(plan.issueLists.cause.groups.first?.reasons == [saved])
        #expect(plan.issueLists.details.count == 0)
        #expect(plan.messageKeys.isEmpty)
    }

    @Test func anInterruptedProposalKeepsBothIssuesAtOneRelayAfterRetry() async {
        let endpoint = "wss://rate.example"
        let saved = "Your relay changes haven’t finished publishing. Your progress is saved."
        let limited = OnboardingFindingFfi.preview(issue: .rateLimited, endpoint: endpoint)
        let failure = OnboardingFindingFfi.preview(issue: .publicationFailed, endpoint: endpoint)
        let state = F.step(.inboxRelays, .retryableFailure, findings: [limited, failure], actions: [.retry])
        var snapshot = F.snapshot(steps: [state])
        snapshot.proposal = F.proposal(.inboxRelays, reads: [endpoint])
        let runtime = FakeMarmotRuntime(accounts: [])
        let model = await F.coordinator(snapshot, runtime: runtime)
        let initial = AccountSetupRelayPlan(model: model, step: .inboxRelays)
        #expect(initial.issueLists.details.publicationStatusKey == saved)
        runtime.onboardingState = nil
        await model.retry(.inboxRelays)
        let failed = AccountSetupRelayPlan(model: model, step: .inboxRelays)
        let issues = failed.issueLists.details
        #expect(failed.proposal == snapshot.proposal)
        #expect(failed.statusTitleKey == "Couldn’t Finish Publishing")
        #expect(failed.error != nil && failed.messageKeys.isEmpty)
        #expect(issues.publicationStatusKey == saved)
        #expect(issues.count == 2)
        #expect(issues.groups.map(\.endpoint) == [endpoint])
        #expect(issues.groups.first?.reasons == ["A relay is limiting requests.", saved])
    }

    @Test func aFailedSignerRetryKeepsThePublicationDisclosure() async throws {
        let state = F.step(.relays, .waitingForSigner, actions: [.reconnectSigner, .approveRepair, .cancelRepair])
        var snapshot = F.snapshot(steps: [state])
        snapshot.proposal = F.proposal(.relays, reads: ["wss://a.example"])
        let runtime = FakeMarmotRuntime(accounts: [])
        let model = await F.coordinator(snapshot, runtime: runtime)
        let plan = AccountSetupRelayPlan(model: model, step: .relays)
        let hint = try #require(plan.checkHintKey)
        let disclosure = try #require(plan.publicationKey)
        #expect(plan.messageKeys.contains(hint))
        runtime.onboardingState = nil
        model.beginReconnectSigner(for: .relays)
        await model.finishReconnectSigner(for: .relays)
        let failed = AccountSetupRelayPlan(model: model, step: .relays)
        #expect(failed.error != nil)
        #expect(failed.messageKeys == [disclosure])
    }

    @Test func anInterruptedUpdateKeepsItsProposalAndReplacesOldRecoveryAdviceOnError() async throws {
        let signerReason = try #require(AccountSetupGuide.issueKey(.signerUnavailable))
        for action in [OnboardingActionFfi.retry, .reconnectSigner] {
            let signer = OnboardingFindingFfi.preview(issue: .signerUnavailable, endpoint: nil)
            let state = F.step(.relays, .waitingForSigner, findings: [signer], actions: [action])
            var snapshot = F.snapshot(steps: [state])
            snapshot.proposal = F.proposal(.relays, reads: ["wss://a.example"])
            let runtime = FakeMarmotRuntime(accounts: [])
            let model = await F.coordinator(snapshot, runtime: runtime)
            runtime.onboardingState = nil
            await model.run()
            let initial = AccountSetupRelayPlan(model: model, step: .relays)
            #expect(initial.messageKeys.contains(signerReason))
            #expect(initial.statusTitleKey == "Your Relay Update Didn’t Finish")
            if action == .reconnectSigner {
                model.beginReconnectSigner(for: .relays)
                await model.finishReconnectSigner(for: .relays)
            } else {
                await model.retry(.relays)
            }
            let plan = AccountSetupRelayPlan(model: model, step: .relays)
            #expect(plan.error != nil)
            #expect(plan.messageKeys.isEmpty)
            #expect(plan.showsFailureNotice)
            #expect(plan.statusTitleKey == "Couldn’t Finish Publishing")
            #expect(plan.addressList(defaultRelays: [], searchRelays: [])?.entries.first?.address == "wss://a.example")
        }
    }

    @Test func interruptedPublicationWithoutActionsUsesOnlyTheSharedRecoveryNotice() {
        var snapshot = F.snapshot(steps: [F.step(.relays, .retryableFailure)])
        snapshot.proposal = F.proposal(.relays, reads: ["wss://a.example"], writes: ["wss://a.example"])
        let plan = AccountSetupRelayPlan(snapshot: snapshot, step: .relays)

        #expect(!plan.showsFailureNotice)
        #expect(!AccountSetupNoActionLines.messageKeys(.relays, in: snapshot).isEmpty)
    }

    /// A step offering only unsupported (or no) actions says it cannot be finished here instead
    /// of showing a lone Close. A step offering `.reconnectSigner` now routes to remote-signer
    /// reconnection rather than falling back to the unsupported message.
    @Test func aStepOfferingOnlyUnsupportedActionsSaysItCannotBeFinishedHere() {
        let reconnectable = F.snapshot(steps: [F.step(.relays, .waitingForSigner, actions: [.reconnectSigner])])
        let reconnectPlan = AccountSetupRelayPlan(snapshot: reconnectable, step: .relays)
        #expect(reconnectPlan.primaryAction == .reconnectSigner)
        #expect(reconnectPlan.secondaryActions.isEmpty)
        #expect(reconnectPlan.checkHintKey == "Reconnect your signer to continue.")
        #expect(!reconnectPlan.offersNoAction)
        #expect(AccountSetupNoActionLines.messageKeys(.relays, in: reconnectable).isEmpty)

        let signerWithoutAction = F.snapshot(steps: [F.step(.relays, .waitingForSigner, actions: [])])
        let plan = AccountSetupRelayPlan(snapshot: signerWithoutAction, step: .relays)

        #expect(plan.primaryAction == nil)
        #expect(plan.secondaryActions.isEmpty)
        #expect(plan.offersNoAction)
        #expect(
            AccountSetupNoActionLines.messageKeys(.relays, in: signerWithoutAction) == [
                "Couldn’t access your private key", AccountSetupNoActionLines.unsupportedKey,
            ]
        )
        #expect(
            AccountSetupNoActionLines.messageKeys(.relays, in: signerWithoutAction, isExternalSigner: true) == [
                "Your signer is unavailable.", AccountSetupNoActionLines.unsupportedKey,
            ]
        )
        let unsupported = AccountSetupNoActionLines.unsupportedKey
        let secureMessaging = F.snapshot(steps: [F.step(.keyPackage, .retryableFailure)])
        #expect(AccountSetupNoActionLines.messageKeys(.keyPackage, in: secureMessaging) == [unsupported])
        let follows = F.snapshot(steps: [F.step(.follows, .needsInput, actions: [.editFollows])])
        #expect(AccountSetupNoActionLines.messageKeys(.follows, in: follows) == [unsupported])
        let device = F.snapshot(steps: [F.step(.singleDevice, .needsInput)])
        #expect(AccountSetupNoActionLines.messageKeys(.singleDevice, in: device) == [unsupported])
        let profile = F.snapshot(steps: [F.step(.profile, .needsInput, actions: [.editFollows])])
        #expect(AccountSetupNoActionLines.messageKeys(.profile, in: profile) == [unsupported])
    }

    /// A screen with something to press, or a step being checked again, says nothing extra.
    @Test func aStepWithAnActionOrBeingCheckedHasNoFallbackLine() {
        let defaults = F.snapshot(steps: [F.step(.relays, .needsInput, actions: [.useRecommendedRelays])])
        let checking = F.snapshot(steps: [F.step(.keyPackage, .checking)])
        let profile = F.snapshot(steps: [F.step(.profile, .needsInput, actions: [.editProfile])])
        let device = F.snapshot(steps: [F.step(.singleDevice, .needsInput, actions: [.continueAnyway])])

        #expect(AccountSetupNoActionLines.messageKeys(.relays, in: defaults).isEmpty)
        #expect(AccountSetupNoActionLines.messageKeys(.keyPackage, in: checking).isEmpty)
        #expect(AccountSetupNoActionLines.messageKeys(.profile, in: profile).isEmpty)
        #expect(AccountSetupNoActionLines.messageKeys(.singleDevice, in: device).isEmpty)
        #expect(AccountSetupNoActionLines.messageKeys(.relays, in: nil).isEmpty)
    }

    @Test func theRelayDraftNeedsValidAddressesAndAWriteRelay() {
        typealias Entry = AccountSetupRelayDraft.Entry
        #expect(AccountSetupRelayDraft(entries: [Entry()]).selection(for: .relays).problem == .empty)
        #expect(
            AccountSetupRelayDraft(entries: [Entry(address: "https://a.example")]).selection(for: .relays).problem
                == .invalidAddress
        )
        #expect(
            AccountSetupRelayDraft(entries: [Entry(address: "wss://a.example", reads: true, writes: false)])
                .selection(for: .relays).problem == .noWriteRelay
        )
        let inbox = AccountSetupRelayDraft(entries: [
            Entry(address: "wss://a.example", reads: false, writes: false),
            Entry(address: " wss://a.example "),
        ])
        #expect(inbox.selection(for: .inboxRelays).lists?.reads == ["wss://a.example"])
        #expect(inbox.selection(for: .inboxRelays).lists?.writes == [])

        let relays = AccountSetupRelayDraft(entries: [
            Entry(address: "wss://a.example", reads: true, writes: false),
            Entry(address: "wss://b.example"),
        ])
        #expect(relays.selection(for: .relays).lists?.reads == ["wss://a.example", "wss://b.example"])
        #expect(relays.selection(for: .relays).lists?.writes == ["wss://b.example"])
    }

    // MARK: - Follows

    @Test func theFollowsStepIsSkippedOrItsProposalWithdrawnAutomatically() {
        let skippable = F.snapshot(steps: [
            F.step(.profile, .passed), F.step(.follows, .needsInput, actions: [.continueWithout]),
        ])
        var proposed = F.snapshot(steps: [F.step(.follows, .needsInput, actions: [.cancelRepair])])
        proposed.proposal = F.proposal(.follows)
        let otherStep = F.snapshot(steps: [F.step(.profile, .needsInput, actions: [.continueWithout])])

        #expect(OnboardingCoordinator.automaticFollowsAction(skippable) == .skip)
        #expect(OnboardingCoordinator.automaticFollowsAction(proposed) == .cancelRepair)
        #expect(OnboardingCoordinator.automaticFollowsAction(otherStep) == nil)
    }

    /// A device-group build acknowledges "Chats on this device" without a screen and offers a link
    /// after setup instead; an ordinary build still shows it.
    @Test func theSingleDeviceNoticeIsAcknowledgedAutomaticallyOnlyWithDeviceGroups() {
        let notice = F.snapshot(steps: [
            F.step(.profile, .passed), F.step(.singleDevice, .needsInput, actions: [.continueAnyway]),
        ])
        let retryOnly = F.snapshot(steps: [F.step(.singleDevice, .retryableFailure, actions: [.retry])])
        let otherStep = F.snapshot(steps: [F.step(.profile, .needsInput, actions: [.continueWithout])])

        #expect(OnboardingCoordinator.acknowledgesSingleDeviceAutomatically(notice, deviceGroupsEnabled: true))
        #expect(!OnboardingCoordinator.acknowledgesSingleDeviceAutomatically(notice, deviceGroupsEnabled: false))
        #expect(!OnboardingCoordinator.acknowledgesSingleDeviceAutomatically(retryOnly, deviceGroupsEnabled: true))
        #expect(!OnboardingCoordinator.acknowledgesSingleDeviceAutomatically(otherStep, deviceGroupsEnabled: true))
    }

    /// A device-group build has no "Chats on this device" row: the step is acknowledged in the
    /// background, and setup reads as working meanwhile. A failed check keeps its row for Try Again.
    @Test func deviceGroupBuildsHideTheSingleDeviceStep() {
        let waiting = F.snapshot(steps: [
            F.step(.profile, .passed), F.step(.singleDevice, .needsInput, actions: [.continueAnyway]),
            F.step(.keyPackage, .pending),
        ])
        let failed = F.snapshot(steps: [F.step(.singleDevice, .retryableFailure, actions: [.retry])])

        let hidden = AccountSetupGuide(
            snapshot: waiting, recoveryRequired: false, acknowledgesSingleDeviceAutomatically: true)
        #expect(!hidden.steps.contains { $0.step == .singleDevice })
        #expect(hidden.reviewStep == nil)
        let shown = AccountSetupGuide(snapshot: waiting, recoveryRequired: false)
        #expect(shown.reviewStep == .singleDevice)

        let retry = AccountSetupGuide(
            snapshot: failed, recoveryRequired: false, acknowledgesSingleDeviceAutomatically: true)
        #expect(retry.steps.contains { $0.step == .singleDevice })
        #expect(retry.reviewStep == .singleDevice)
    }

    // MARK: - Catalog

    /// Every key the guide and the step plans hand the views is in the catalog, so no step shows
    /// English in a translated build.
    @Test func everySetupKeyIsInTheCatalog() throws {
        let steps: [OnboardingStepFfi] = [.profile, .follows, .relays, .inboxRelays, .singleDevice, .keyPackage]
        var keys = steps.flatMap {
            [AccountSetupGuide.titleKey($0), AccountSetupGuide.headingKey($0), AccountSetupGuide.descriptionKey($0)]
        }
        let states: [AccountSetupGuide.CheckState] = [
            .pending, .checking, .passed, .skipped, .optionalReview, .requiredFix, .acknowledgment,
        ]
        keys += states.map(\.subtitleKey)
        let discoveries: [OnboardingDeviceDiscoveryFfi] = [.noneFound, .otherInstallationPossible, .unknown]
        keys += discoveries.flatMap { [AccountSetupGuide.deviceNoticeKey($0), AccountSetupGuide.deviceActionKey($0)] }
        var closing = F.snapshot(steps: [F.step(.relays, .checking)])
        closing.cancellationPending = true
        let phases: [(OnboardingSnapshotFfi?, Bool)] = [
            (closing, false),
            (F.snapshot(steps: [F.step(.profile, .checking)]), false),
            (F.snapshot(steps: [F.step(.profile, .needsInput)]), false),
            (F.snapshot(steps: [], ready: true), false),
            (nil, true),
        ]
        for (snapshot, recovery) in phases {
            let guide = AccountSetupGuide(snapshot: snapshot, recoveryRequired: recovery)
            keys.append(guide.titleKey)
            if let subtitle = guide.subtitleKey { keys.append(subtitle) }
        }
        keys.append(AccountSetupGuide(snapshot: nil, recoveryRequired: false, hasFailure: true).titleKey)
        let stopped = F.snapshot(steps: [F.step(.relays, .pending)])
        keys.append(AccountSetupGuide(snapshot: stopped, recoveryRequired: false, hasFailure: true).titleKey)

        let proposal = F.proposal(.profile, profile: F.profile(name: "Ada"))
        let signer = F.step(
            .profile, .waitingForSigner, findings: [.preview(issue: .signerUnavailable, endpoint: nil)],
            actions: [.reconnectSigner])
        let timeout = F.step(
            .profile, .retryableFailure, findings: [.preview(issue: .timedOut, endpoint: nil)],
            actions: [.retry, .continueWithout])
        let profileActions: [(OnboardingStepStateFfi, OnboardingRepairProposalFfi?)] = [
            (F.step(.profile, .needsInput, actions: [.editProfile]), nil),
            (F.step(.profile, .retryableFailure, actions: [.retry, .continueWithout]), nil),
            (timeout, nil),
            (F.step(.profile, .retryableFailure, actions: [.retry]), nil),
            (F.step(.profile, .needsInput, actions: [.continueWithout]), nil),
            (F.step(.profile, .needsInput, actions: [.approveRepair, .cancelRepair]), proposal),
            (F.step(.profile, .retryableFailure, actions: [.retry]), proposal),
            (signer, proposal),
        ]
        for (step, draft) in profileActions {
            var snapshot = F.snapshot(steps: [step])
            snapshot.proposal = draft
            let plan = AccountSetupProfilePlan(snapshot: snapshot)
            keys += [plan.titleKey, plan.resultKey, plan.retryProgressKey]
            if let context = plan.actionErrorContextKey { keys.append(context) }
            keys += plan.messageKeys
            if let heading = plan.headingKey { keys.append(heading) }
        }
        let relayActions: [[OnboardingActionFfi]] = [
            [.useRecommendedRelays, .editRelays, .editDiscoveryRelays, .retry],
            [.editRelays, .editDiscoveryRelays], [.retry, .editDiscoveryRelays], [.retry],
        ]
        let allRelayActions: [AccountSetupRelayPlan.Action] = [
            .approve, .useDefaults, .retry, .discard, .edit, .discovery, .searchDefaults,
        ]
        for step in [OnboardingStepFfi.relays, .inboxRelays] {
            for actions in relayActions {
                let plan = AccountSetupRelayPlan(
                    snapshot: F.snapshot(steps: [F.step(step, .needsInput, actions: actions)]), step: step
                )
                keys += [plan.statusTitleKey] + plan.messageKeys
                keys += allRelayActions.flatMap {
                    [plan.titleKey($0, isPrimary: true), plan.titleKey($0, isPrimary: false)]
                }
            }
            var snapshot = F.snapshot(steps: [
                F.step(step, .needsInput, actions: [.approveRepair, .cancelRepair])
            ])
            snapshot.proposal = F.proposal(step, reads: ["wss://a.example"], writes: [])
            let plan = AccountSetupRelayPlan(snapshot: snapshot, step: step)
            keys += [plan.statusTitleKey] + plan.messageKeys
            keys += [plan.addressList(defaultRelays: [], searchRelays: [])?.headerKey].compactMap { $0 }
        }
        keys += ["Read and write", "Write only", "Read only", "Default Relays", "Relays to Search"]
        let problems: [AccountSetupRelayDraft.Problem] = [
            .empty, .invalidAddress, .missingUse, .noWriteRelay, .tooMany,
        ]
        keys += problems.map(\.messageKey)
        keys += [AccountSetupFailure.settingsChanged.errorDescription].compactMap { $0 }
        keys += [AccountSetupNoActionLines.unsupportedKey, AccountSetupNoActionLines.signerKey]

        let german = try #require(Bundle.main.path(forResource: "de", ofType: "lproj").flatMap(Bundle.init(path:)))
        for key in Set(keys) {
            #expect(german.localizedString(forKey: key, value: nil, table: nil) != key, "untranslated: \(key)")
        }
    }

    // MARK: - Open Chats

    @Test func aWalkedThroughSetupWaitsForOpenChats() async {
        let runtime = FakeMarmotRuntime(accounts: [])
        runtime.onboardingState = F.snapshot(steps: [F.step(.relays, .checking)])
        let model = OnboardingCoordinator(accountRef: "account", runtime: runtime)

        await model.run()
        #expect(model.canEnterChats == false)

        runtime.onboardingState = F.snapshot(steps: [F.step(.relays, .passed)], ready: true, revision: 5)
        await model.run()

        #expect(model.isDurablyReady)
        #expect(model.canEnterChats == false)

        model.openChats()
        #expect(model.canEnterChats)
    }

    @Test func anAlreadyReadyCheckpointGoesStraightIn() async {
        let runtime = FakeMarmotRuntime(accounts: [])
        runtime.onboardingState = F.snapshot(steps: [F.step(.relays, .passed)], ready: true)
        let model = OnboardingCoordinator(accountRef: "account", runtime: runtime)

        await model.run()

        #expect(model.canEnterChats)
    }

    @Test func openChatsDoesNothingBeforeTheCheckpointIsReady() async {
        let runtime = FakeMarmotRuntime(accounts: [])
        runtime.onboardingState = F.snapshot(steps: [F.step(.relays, .checking)])
        let model = OnboardingCoordinator(accountRef: "account", runtime: runtime)

        await model.run()
        model.openChats()

        #expect(model.hasConfirmedOpenChats == false)
        #expect(model.canEnterChats == false)
    }

    /// Settings → Add Account reopens onboarding while the current account's scope, and its
    /// ready checkpoint, are still active. That checkpoint must not stand in for Welcome.
    @Test func anAlreadyReadyCheckpointDoesNotReplaceWelcome() async {
        let model = await F.coordinator(F.snapshot(steps: [F.step(.relays, .passed)], ready: true))

        #expect(model.canEnterChats)
        #expect(OnboardingView.showsAccountSetup(model) == false)
        #expect(OnboardingView.showsAccountSetup(nil) == false)
    }

    /// A walked-through setup keeps its pane through Open Chats and the shell's move to the chats,
    /// then gives it up, so a later Add Account lands on Welcome.
    @Test func aWalkedThroughSetupLeavesThePaneOnceTheChatsAreEntered() async {
        let runtime = FakeMarmotRuntime(accounts: [])
        let model = await F.coordinator(F.snapshot(steps: [F.step(.relays, .checking)]), runtime: runtime)
        #expect(OnboardingView.showsAccountSetup(model))

        runtime.onboardingState = F.snapshot(steps: [F.step(.relays, .passed)], ready: true, revision: 5)
        await model.run()
        model.didEnterChats()
        #expect(model.hasEnteredChats == false, "the shell cannot enter before Open Chats")
        #expect(OnboardingView.showsAccountSetup(model))

        model.openChats()
        #expect(OnboardingView.showsAccountSetup(model), "Opening your chats… stays up until the shell leaves")

        model.didEnterChats()
        #expect(OnboardingView.showsAccountSetup(model) == false)
    }

    /// An account opened at launch or by a switch is in its chats without ever passing through
    /// onboarding. Settings → Add Profile reopens onboarding with that account still active, and its
    /// checkpoint, ready or not, must neither replace Welcome nor take the user back to the chats.
    @Test func anAccountWhoseChatsAreShowingNeverTakesOverAddProfile() async {
        let model = await F.coordinator(F.snapshot(steps: [F.step(.relays, .checking)]))
        #expect(OnboardingView.showsAccountSetup(model), "an unfinished checkpoint shows while signing in")

        model.chatsAreShowing()

        #expect(model.hasEnteredChats)
        #expect(OnboardingView.showsAccountSetup(model) == false)
    }

    // MARK: - Cancel

    /// A cancellation MarmotKit is still finishing cannot be asked for again: the pane hides its
    /// ✕ then, and the coordinator refuses the press that slips through.
    @Test func aFinishingCancellationRefusesAnotherCancel() async {
        var snapshot = F.snapshot(steps: [F.step(.relays, .checking)])
        snapshot.cancellationPending = true
        let runtime = FakeMarmotRuntime(accounts: [])
        let model = await F.coordinator(snapshot, runtime: runtime)

        let first = await model.cancel()
        let second = await model.cancel()

        #expect(first == false)
        #expect(second == false)
        #expect(model.canStartSessionCommand == false)
        #expect(runtime.cancelOnboardingCallCount == 0)
    }

    /// Cancelling while a check runs would restart the observation and re-enable every button
    /// while MarmotKit is still working, so it is refused until the check returns.
    @Test func cancelIsRefusedWhileACheckIsInFlight() async {
        let runtime = FakeMarmotRuntime(accounts: [])
        runtime.onboardingState = F.snapshot(steps: [F.step(.relays, .checking)])
        runtime.onboardingRunGate.isEnabled = true
        let model = OnboardingCoordinator(accountRef: "account", runtime: runtime)
        let running = Task { await model.run() }
        await runtime.onboardingRunGate.waitUntilReached()

        let cancelledMidCheck = await model.cancel()

        #expect(cancelledMidCheck == false)
        #expect(model.isBusy)
        #expect(runtime.cancelOnboardingCallCount == 0)

        runtime.onboardingRunGate.release()
        await running.value
        let cancelledAfter = await model.cancel()

        #expect(cancelledAfter)
        #expect(runtime.cancelOnboardingCallCount == 1)
        model.stop()
    }

    // MARK: - Fixtures

    /// A small JPEG, encoded the way the crop editor encodes its output.
    private static func jpeg() throws -> Data {
        let image = NSImage(size: NSSize(width: 8, height: 8), flipped: false) { rect in
            NSColor.systemTeal.setFill()
            rect.fill()
            return true
        }
        let tiff = try #require(image.tiffRepresentation)
        let bitmap = try #require(NSBitmapImageRep(data: tiff))
        return try #require(bitmap.representation(using: .jpeg, properties: [:]))
    }

}

extension Result where Success == (reads: [String], writes: [String]), Failure == AccountSetupRelayDraft.Problem {
    fileprivate var problem: AccountSetupRelayDraft.Problem? {
        if case .failure(let problem) = self { return problem }
        return nil
    }

    fileprivate var lists: (reads: [String], writes: [String])? {
        if case .success(let lists) = self { return lists }
        return nil
    }
}
