//
//  AccountSetupStepScreenTests.swift
//  whitenoise-macTests
//

import MarmotKit
import SwiftUI
import Testing

@testable import whitenoise_mac

/// Every step screen, in every shape MarmotKit can put it in, lays out in the onboarding column
/// inside the smallest window, and the coordinator opens and closes the screens in place of the
/// checklist.
@Suite(.serialized) @MainActor struct AccountSetupStepScreenTests {
    private typealias F = OnboardingFixtures

    private static let windowSize = CGSize(width: 940, height: 620)

    /// The screen fills the window it is given — its column scrolls rather than growing the pane
    /// — and the step underneath it stays inside the onboarding column, as Sign Up's form does.
    private static func expectScreenFits(
        _ step: OnboardingStepFfi,
        _ steps: [OnboardingStepStateFfi],
        proposal: OnboardingRepairProposalFfi? = nil,
        notice: OnboardingSingleDeviceNoticeFfi? = nil,
        sourceLocation: SourceLocation = #_sourceLocation
    ) {
        let model = OnboardingCoordinator.preview(steps: steps, proposal: proposal, singleDeviceNotice: notice)
        let screen = F.hostedSize(
            AccountSetupStepScreen(model: model, step: step)
                .frame(width: windowSize.width, height: windowSize.height)
        )
        #expect(screen == windowSize, "\(step) with \(steps.map(\.actions))", sourceLocation: sourceLocation)
    }

    @Test func profileScreens() {
        Self.expectScreenFits(.profile, [F.step(.profile, .needsInput, actions: [.editProfile, .continueWithout])])
        Self.expectScreenFits(
            .profile,
            [
                F.step(
                    .profile, .retryableFailure, findings: [.preview(issue: .timedOut, endpoint: nil)],
                    actions: [.retry, .continueWithout]
                )
            ]
        )
        Self.expectScreenFits(
            .profile, [F.step(.profile, .needsInput, actions: [.approveRepair, .cancelRepair])],
            proposal: F.proposal(.profile, profile: F.profile(name: "Ada"))
        )
        Self.expectScreenFits(
            .profile, [F.step(.profile, .retryableFailure, actions: [.retry])],
            proposal: F.proposal(.profile, profile: F.profile(name: "Ada"))
        )
        Self.expectScreenFits(.profile, [F.step(.profile, .waitingForSigner)])
    }

    @Test func relayScreens() {
        Self.expectScreenFits(
            .relays,
            [
                F.step(
                    .relays, .needsInput, findings: [.preview(issue: .missing, endpoint: nil)],
                    actions: [.useRecommendedRelays, .editRelays, .editDiscoveryRelays, .retry]
                )
            ]
        )
        Self.expectScreenFits(
            .relays, [F.step(.relays, .needsInput, actions: [.approveRepair, .cancelRepair])],
            proposal: F.proposal(.relays, reads: ["wss://a.example", "wss://b.example"], writes: ["wss://a.example"])
        )
        Self.expectScreenFits(
            .relays, [F.step(.relays, .retryableFailure, actions: [.retry])],
            proposal: F.proposal(.relays, reads: ["wss://a.example"], writes: ["wss://a.example"])
        )
        Self.expectScreenFits(
            .relays,
            [
                F.step(
                    .relays, .needsInput, findings: [.preview(issue: .noUsableRoute, endpoint: "wss://a.example")],
                    actions: [.editRelays, .editDiscoveryRelays]
                )
            ]
        )
        Self.expectScreenFits(
            .inboxRelays, [F.step(.inboxRelays, .retryableFailure, actions: [.retry, .editDiscoveryRelays])]
        )
        Self.expectScreenFits(.relays, [F.step(.relays, .waitingForSigner, actions: [.reconnectSigner])])
        Self.expectScreenFits(
            .inboxRelays, [F.step(.inboxRelays, .needsInput, actions: [.useRecommendedRelays, .editRelays])]
        )
        Self.expectScreenFits(
            .inboxRelays, [F.step(.inboxRelays, .needsInput, actions: [.approveRepair, .cancelRepair])],
            proposal: F.proposal(.inboxRelays, reads: ["wss://inbox.example"])
        )
    }

    @Test func deviceScreens() {
        for discovery in [OnboardingDeviceDiscoveryFfi.noneFound, .otherInstallationPossible, .unknown] {
            Self.expectScreenFits(
                .singleDevice, [F.step(.singleDevice, .needsInput, actions: [.continueAnyway])],
                notice: F.notice(discovery)
            )
        }
        Self.expectScreenFits(
            .singleDevice,
            [
                F.step(
                    .singleDevice, .retryableFailure, findings: [.preview(issue: .discoveryIncomplete, endpoint: nil)],
                    actions: [.retry]
                )
            ],
            notice: F.notice(.unknown)
        )
    }

    @Test func secureMessagingAndFollowsScreens() {
        Self.expectScreenFits(
            .keyPackage,
            [
                F.step(
                    .keyPackage, .retryableFailure, findings: [.preview(issue: .publicationFailed, endpoint: nil)],
                    actions: [.retry]
                )
            ]
        )
        Self.expectScreenFits(.keyPackage, [F.step(.keyPackage, .waitingForSigner)])
        Self.expectScreenFits(
            .follows,
            [
                F.step(
                    .follows, .retryableFailure, findings: [.preview(issue: .unreachable, endpoint: "wss://a.example")],
                    actions: [.retry, .continueWithout]
                )
            ]
        )
        Self.expectScreenFits(.follows, [F.step(.follows, .needsInput, actions: [.cancelRepair])])
    }

    /// The relay editor and the relay search, which replace the relay screen's overview, fill the
    /// window too.
    @Test func relayEditorAndSearchPanes() {
        for step in [OnboardingStepFfi.relays, .inboxRelays] {
            let model = OnboardingCoordinator.preview(steps: [
                F.step(step, .needsInput, actions: [.editRelays, .editDiscoveryRelays])
            ])
            for mode in [AccountSetupRelayStep.Mode.editing, .searching] {
                let size = F.hostedSize(
                    AccountSetupRelayStep(model: model, step: step, initialMode: mode)
                        .frame(width: Self.windowSize.width, height: Self.windowSize.height)
                )
                #expect(size == Self.windowSize, "\(step) \(mode)")
            }
        }
    }

    @Test func aStepWithoutContentLeavesOneGapBetweenItsHeadingAndActions() {
        func height(showsContent: Bool) -> CGFloat {
            let column = AccountSetupStepColumn {
                Color.clear.frame(height: 20)
            } content: {
                if showsContent {
                    Color.clear.frame(height: 16)
                    Color.clear.frame(height: 16)
                }
                // The profile step still supplies these views while both messages are absent.
                AccountSetupNoActionLines(step: .profile, snapshot: nil)
                AccountSetupErrorLine(message: nil)
            } actions: {
                Color.clear.frame(height: 40)
            }
            return F.hostedSize(column).height
        }

        let emptyHeight = height(showsContent: false)
        let populatedHeight = height(showsContent: true)
        let insets: CGFloat = 40 + 40
        let expectedEmptyHeight: CGFloat = insets + 20 + 24 + 40
        // The two 16 pt sections keep their original 16 pt gap.
        let expectedPopulatedHeight: CGFloat = insets + 20 + 24 + 16 + 16 + 16 + 24 + 40
        #expect(emptyHeight == expectedEmptyHeight)
        #expect(populatedHeight == expectedPopulatedHeight)
    }

    @Test func anEmptyChecklistStackLeavesOnlyOneGapBeforeTheAction() throws {
        let pane = OnboardingScaffold {
            Color.clear.frame(height: 340)
        } content: {
            // The checklist keeps its container even when there are no rows or notices.
            VStack { EmptyView() }
        } actions: {
            Color.clear.frame(height: 40)
        }
        let geometry = try #require(F.scrollGeometry(pane, size: CGSize(width: 480, height: 400)))
        let expectedHeight: CGFloat = 40 + 340 + 24 + 40 + 40
        #expect(abs(geometry.documentHeight - expectedHeight) <= 1)
    }

    /// Collapsing a long notice should let the host shrink even while the old viewport is tall.
    @Test func aShortStepReportsItsNaturalHeightAfterScrollingContentCollapses() {
        func step(expanded: Bool) -> some View {
            AccountSetupStepLayout {
                Color.clear.frame(height: 40)
            } content: {
                Color.clear.frame(height: expanded ? 800 : 60)
            } actions: {
                Color.clear.frame(height: 40)
            }
            .frame(width: 480)
        }

        let host = NSHostingView(rootView: step(expanded: true))
        host.frame.size = CGSize(width: 480, height: 680)
        host.layoutSubtreeIfNeeded()
        host.rootView = step(expanded: false)
        host.layoutSubtreeIfNeeded()
        let height = host.intrinsicContentSize.height
        let naturalHeight: CGFloat = 40 + 40 + 24 + 60 + 24 + 40 + 40
        #expect(height == naturalHeight)
    }

    /// A short status message sits halfway between the header and the action group. Without
    /// actions the message gets the whole viewport, including the space reserved for buttons.
    @Test(arguments: [(true, 60), (false, 60), (false, 320)])
    func shortStepCentresItsMessageAboveTheActions(_ hasActions: Bool, _ messageHeight: Int) async throws {
        var message: CGRect?
        var footer: CGRect?
        let step = AccountSetupStepLayout {
            Color.clear.frame(height: CGFloat(messageHeight))
                .onGeometryChange(for: CGRect.self) {
                    $0.frame(in: .named("step-host"))
                } action: {
                    message = $0
                }
        } content: {
            EmptyView()
        } actions: {
            if hasActions {
                Color.clear.frame(height: 40)
                    .onGeometryChange(for: CGRect.self) {
                        $0.frame(in: .named("step-host"))
                    } action: {
                        footer = $0
                    }
            }
        }

        // Measure in the window so the frames include the scroll view's centring of a short document.
        let size = CGSize(width: 480, height: 400)
        let host = HostedViewWindow(step.coordinateSpace(name: "step-host"), size: size)
        defer { host.close() }
        _ = try #require(await host.steadyDrawing())

        let body = try #require(message)
        if hasActions {
            let button = try #require(footer)
            #expect(abs(size.height - button.maxY - 40) <= 1)
            #expect(abs(body.midY - button.minY / 2) <= 1)
        } else {
            #expect(abs(body.midY - size.height / 2) <= 1)
        }
    }

    @Test func hidingCancelDuringSetupKeepsTheHeaderHeight() {
        func headerHeight(exit: OnboardingExitControl?) -> CGFloat {
            F.hostedSize(
                OnboardingCardHeader(exit: exit, topInset: OnboardingLayout.cardEdgeInset)
                    .environment(\.onboardingReservesExit, true)
                    .frame(width: 480)
            ).height
        }
        let idle = headerHeight(exit: .cancelSignIn {})
        #expect(idle > 0)
        #expect(headerHeight(exit: nil) == idle)
    }

    @Test func aStatusWithoutNavigationOrActionsIsCentredInTheWholeCard() async throws {
        var middle: CGFloat?
        let pane = OnboardingScaffold {
            Color.clear.frame(height: 64)
                .onGeometryChange(for: CGFloat.self) {
                    $0.frame(in: .named("card")).midY
                } action: {
                    middle = $0
                }
        } content: {
            EmptyView()
        } actions: {
            EmptyView()
        }
        let host = HostedViewWindow(pane.coordinateSpace(name: "card"), size: CGSize(width: 480, height: 400))
        defer { host.close() }
        _ = try #require(await host.steadyDrawing())
        let position = try #require(middle)
        #expect(abs(position - 200) <= 1)
    }

    /// A relay screen can stack four of the biggest buttons under its content. In every language
    /// they stay one button tall each — inside the onboarding column, not wrapped onto two lines.
    @Test func theRelayActionColumnStaysInTheOnboardingColumnInEveryLanguage() throws {
        let searchDefaults = F.snapshot(steps: [
            F.step(.relays, .needsInput, actions: [.retry, .editRelays, .editDiscoveryRelays])
        ])
        var proposed = F.snapshot(steps: [
            F.step(.relays, .needsInput, actions: [.approveRepair, .cancelRepair, .editDiscoveryRelays])
        ])
        proposed.proposal = F.proposal(.relays, reads: ["wss://a.example"], writes: ["wss://a.example"])
        let languages = Bundle.main.localizations.filter { $0 != "Base" }

        for snapshot in [searchDefaults, proposed] {
            let plan = AccountSetupRelayPlan(snapshot: snapshot, step: .relays)
            #expect(plan.secondaryActions.count + 1 == 4, "\(plan.secondaryActions)")
            let model = OnboardingCoordinator.preview(steps: snapshot.steps, proposal: snapshot.proposal)
            for language in languages {
                let column = F.hostedSize(
                    AccountSetupActionColumn {
                        AccountSetupRelayActions(plan: plan, model: model, active: nil) { _ in }
                    }
                    .environment(\.locale, Locale(identifier: language))
                    .controlSize(.extraLarge)
                    .wnButtonShape(.capsule)
                    .frame(width: OnboardingLayout.contentWidth)
                )
                #expect(column.width == OnboardingLayout.contentWidth, "\(language)")
                #expect(column.height < 4 * 64, "\(language): \(column.height)pt for four buttons")
            }
        }
    }

    /// In every language, at both ends of the card’s height range, the real profile screen puts its whole column —
    /// Save and Not Now included — inside a scroll view that reaches its end. This replaces a test
    /// that sized the screen and then asserted the size it had set; here the probe reads AppKit's
    /// scroll view, so a screen that clipped its column instead would have no scroll view, or a
    /// document shorter than the column, and fail.
    @Test func theEditableProfileScreenReachesSaveAndNotNowInEveryLanguage() throws {
        let model = OnboardingCoordinator.preview(steps: [
            F.step(.profile, .needsInput, actions: [.editProfile, .continueWithout])
        ])
        for language in Bundle.main.localizations where language != "Base" {
            let locale = Locale(identifier: language)
            let column = try Self.editableProfileColumnHeight(locale: locale)
            for height in [OnboardingLayout.minimumCardHeight, OnboardingLayout.cardHeight] {
                let geometry = try #require(
                    F.scrollGeometry(
                        AccountSetupStepScreen(model: model, step: .profile).environment(\.locale, locale),
                        size: CGSize(width: OnboardingLayout.cardWidth, height: height)
                    ),
                    "\(language) at \(height)pt: no scroll view"
                )
                #expect(geometry.visibleTop <= 0.5, "\(language) at \(height)pt: the column did not open at its top")
                #expect(geometry.documentHeight >= column - 1, "\(language) at \(height)pt: \(geometry)")
                // The end is in view either way: scrolled to, or already above the bottom edge.
                #expect(
                    geometry.maximumVisibleBottom >= geometry.documentHeight - 1,
                    "\(language) at \(height)pt: the end of the column is out of reach — \(geometry)")
            }
        }
    }

    /// The editable profile screen's column — its heading, avatar, form and buttons — plus its
    /// margins in the card, in `locale`.
    private static func editableProfileColumnHeight(locale: Locale) throws -> CGFloat {
        let model = OnboardingCoordinator.preview(steps: [
            F.step(.profile, .needsInput, actions: [.editProfile, .continueWithout])
        ])
        let column = AccountSetupStepColumn {
            VStack(spacing: AccountSetupProfileAvatar.headingSpacing) {
                AccountSetupStepTitle(step: .profile, headingKey: "Add Your Profile")
                AccountSetupProfileAvatar(avatar: nil, displayName: "", choosePhoto: {}, removePhoto: {})
            }
        } content: {
            AccountSetupProfileForm(displayName: .constant(""), about: .constant(""))
        } actions: {
            AccountSetupStepButton(titleKey: "Not Now", tier: .secondary, model: model, active: .constant(nil)) {}
            AccountSetupStepButton(titleKey: "Save", model: model, active: .constant(nil)) {}
        }
        .controlSize(.extraLarge)
        .wnButtonShape(.capsule)
        // What `AccountSetupStepScreen` hands its step, so the heading carries its "Step N of M"
        // line, as on the real screen.
        .environment(
            \.accountSetupStepProgress,
            AccountSetupStepProgressContext(
                guide: AccountSetupGuide(snapshot: model.settledSnapshot, recoveryRequired: false), step: .profile)
        )
        .environment(\.locale, locale)
        .environment(WorkspaceState.preview())
        return try #require(ImageRenderer(content: column).nsImage?.size.height)
    }

    /// The progress over the heading counts the step being reviewed among the checklist's steps.
    @Test func theProgressNamesTheStepAmongTheCheckpointsSteps() {
        let guide = AccountSetupGuide(
            snapshot: F.snapshot(steps: [
                F.step(.profile, .passed), F.step(.relays, .needsInput), F.step(.keyPackage, .pending),
            ]),
            recoveryRequired: false
        )
        let progress = F.hostedSize(AccountSetupStepProgress(guide: guide, step: .relays))
        let missing = F.hostedSize(AccountSetupStepProgress(guide: guide, step: .singleDevice))

        #expect(progress.width > 0)
        #expect(missing == .zero)
        #expect(AccountSetupStepProgress.position(of: .relays, in: guide).map { [$0.number, $0.count] } == [2, 3])
        #expect(AccountSetupStepProgress.position(of: .singleDevice, in: guide) == nil)
    }

    // MARK: - Opening and closing a step's screen

    @Test(arguments: [OnboardingStepFfi.relays, .inboxRelays])
    func relayRetryFailureStaysVisibleWhenTheCheckpointRepeats(step: OnboardingStepFfi) async throws {
        for reconnect in [false, true] {
            let runtime = FakeMarmotRuntime(accounts: [])
            let state = F.step(
                step, reconnect ? .waitingForSigner : .retryableFailure,
                actions: reconnect ? [.reconnectSigner] : [.retry])
            let checkpoint = F.snapshot(steps: [state])
            runtime.onboardingState = checkpoint
            let model = OnboardingCoordinator(accountRef: "account", runtime: runtime)
            model.start()
            defer { model.stop() }
            try #require(await waitFor { model.isObserving })
            let subscription = try #require(runtime.onboardingSubscription)
            model.review(step)
            let host = HostedViewWindow(
                AccountSetupStepScreen(model: model, step: step).environment(\.locale, Locale(identifier: "en")),
                size: CGSize(width: OnboardingLayout.cardWidth, height: OnboardingLayout.cardHeight))
            defer { host.close() }

            func retry() async {
                if reconnect {
                    model.beginReconnectSigner(for: step)
                    await model.finishReconnectSigner(for: step)
                } else {
                    await model.retry(step)
                }
            }

            runtime.onboardingState = nil
            await retry()
            let failure = try #require(model.error)
            _ = try #require(await host.settleDrawing { DrawnText.contains(failure, in: $0) })

            subscription.deliver(checkpoint)
            try #require(await waitFor { model.error == nil })
            let replay = try #require(await host.steadyDrawing())
            #expect(DrawnText.contains(failure, in: replay))

            // A successful response advances the revision. Check the original checkpoint
            // while the new attempt is still in flight, before that response can hide the error.
            runtime.onboardingState = checkpoint
            runtime.onboardingRetryGate.isEnabled = true
            let attempt = Task { await retry() }
            await runtime.onboardingRetryGate.waitUntilReached()
            let pending = await host.steadyDrawing()
            runtime.onboardingRetryGate.release()
            await attempt.value
            let progress = try #require(pending)
            #expect(!DrawnText.contains(failure, in: progress))
            let updated = try #require(await host.steadyDrawing())
            #expect(!DrawnText.contains(failure, in: updated))
        }
    }

    @Test func aBlockedStepKeepsTheReconnectFailureWhenItsCheckpointRepeats() async throws {
        let runtime = FakeMarmotRuntime(accounts: [])
        let waiting = F.step(
            .keyPackage, .waitingForSigner, findings: [.preview(issue: .signerUnavailable, endpoint: nil)],
            actions: [.reconnectSigner])
        runtime.onboardingState = F.snapshot(steps: [waiting])
        let model = OnboardingCoordinator(accountRef: "account", runtime: runtime)
        model.start()
        defer { model.stop() }
        try #require(await waitFor { model.isObserving })
        let subscription = try #require(runtime.onboardingSubscription)
        model.review(.keyPackage)
        model.beginReconnectSigner(for: .keyPackage)

        // While the signer is open, the checkpoint stops offering a way forward.
        let blocked = F.snapshot(
            steps: [F.step(.keyPackage, .waitingForSigner, findings: waiting.findings)], revision: 2)
        subscription.deliver(blocked)
        try #require(await waitFor { model.snapshot?.revision == 2 })
        runtime.onboardingState = nil
        await model.finishReconnectSigner(for: .keyPackage)
        let failure = try #require(model.error)
        subscription.deliver(blocked)
        try #require(await waitFor { model.error == nil })

        let feedback = AccountSetupStepFeedback(model: model, step: .keyPackage)
        #expect(feedback.recovery == .cancelSignIn)
        #expect(feedback.actionError == failure)
    }

    @Test func aBlockedStepStopsOfferingTheWayOutWhileItsActionsRefresh() async {
        let runtime = FakeMarmotRuntime(accounts: [])
        let model = await F.coordinator(F.snapshot(steps: [F.step(.keyPackage, .needsInput)]), runtime: runtime)
        model.review(.keyPackage)
        #expect(AccountSetupStepFeedback(model: model, step: .keyPackage).recovery == .cancelSignIn)

        runtime.onboardingRunGate.isEnabled = true
        let refresh = Task { await model.run() }
        await runtime.onboardingRunGate.waitUntilReached()
        #expect(AccountSetupStepFeedback(model: model, step: .keyPackage).recovery == nil)

        runtime.onboardingState = F.snapshot(
            steps: [F.step(.keyPackage, .waitingForSigner, actions: [.reconnectSigner])], revision: 3)
        runtime.onboardingRunGate.release()
        await refresh.value
        #expect(model.reviewingStep == .keyPackage)
        #expect(AccountSetupStepFeedback(model: model, step: .keyPackage).recovery == nil)
    }

    @Test func aFailedAutomaticCheckCanBeRetriedFromSetup() async {
        let runtime = FakeMarmotRuntime(accounts: [])
        let model = await F.coordinator(
            F.snapshot(steps: [F.step(.keyPackage, .retryableFailure, actions: [.retry])]), runtime: runtime)
        model.review(.keyPackage)
        runtime.onboardingState = F.snapshot(steps: [F.step(.keyPackage, .pending)], revision: 5)
        runtime.runOnboardingError = FakeMarmotRuntimeError.unused
        await model.retry(.keyPackage)
        if let automatic = model.automaticOperation { await automatic.value }

        #expect(model.reviewingStep == .keyPackage)
        #expect(AccountSetupStepFeedback(model: model, step: .keyPackage).recovery == .retry)
        model.stop()
    }

    @Test func reviewingAStepOpensItsScreenAndBackReturnsToTheChecklist() async {
        let model = await F.coordinator(
            F.snapshot(steps: [F.step(.profile, .needsInput, actions: [.editProfile, .continueWithout])])
        )
        #expect(model.reviewingStep == nil)

        model.review(.profile)
        #expect(model.reviewingStep == .profile)

        model.endReview()
        #expect(model.reviewingStep == nil)
    }

    /// Only an unfinished step listed in the checkpoint has a screen to open.
    @Test func aFinishedOrUnlistedStepHasNoScreenToOpen() async {
        let model = await F.coordinator(
            F.snapshot(steps: [F.step(.profile, .passed), F.step(.relays, .needsInput, actions: [.retry])])
        )

        model.review(.profile)
        #expect(model.reviewingStep == nil)
        model.review(.singleDevice)
        #expect(model.reviewingStep == nil)
        model.review(.relays)
        #expect(model.reviewingStep == .relays)
    }

    /// Once the step passes or is skipped, the checklist comes back on its own — the screen has
    /// nothing left to offer.
    @Test func finishingTheStepReturnsToTheChecklist() async {
        let runtime = FakeMarmotRuntime(accounts: [])
        let model = await F.coordinator(
            F.snapshot(steps: [
                F.step(.profile, .needsInput, actions: [.editProfile, .continueWithout]),
                F.step(.relays, .needsInput, actions: [.retry]),
            ]),
            runtime: runtime
        )
        model.review(.profile)

        runtime.onboardingState = F.snapshot(
            steps: [F.step(.profile, .skipped), F.step(.relays, .needsInput, actions: [.retry])], revision: 10
        )
        await model.skip(.profile)

        #expect(model.reviewingStep == nil)
    }

    /// A step still waiting on the user keeps its screen up across a new checkpoint, as when an
    /// action failed and the screen has to show why.
    @Test func anUnfinishedStepKeepsItsScreenAcrossANewCheckpoint() async {
        let runtime = FakeMarmotRuntime(accounts: [])
        let model = await F.coordinator(
            F.snapshot(steps: [F.step(.keyPackage, .retryableFailure, actions: [.retry])]), runtime: runtime
        )
        model.review(.keyPackage)

        await model.retry(.keyPackage)

        #expect(model.snapshot?.revision == 3)
        #expect(model.reviewingStep == .keyPackage)
    }

    /// A cancellation closes the screen: the pane behind it shows the sign-in closing.
    @Test func aCancellationReturnsToTheChecklist() async {
        let runtime = FakeMarmotRuntime(accounts: [])
        let model = await F.coordinator(
            F.snapshot(steps: [F.step(.relays, .needsInput, actions: [.retry])]), runtime: runtime
        )
        model.review(.relays)

        var cancelling = F.snapshot(steps: [F.step(.relays, .needsInput, actions: [.retry])], revision: 10)
        cancelling.cancellationPending = true
        runtime.onboardingState = cancelling
        await model.retry(.relays)

        #expect(model.reviewingStep == nil)
        model.review(.relays)
        #expect(model.reviewingStep == nil)
    }

    /// Recovering restarts the session on the checklist, even when the step whose screen was open
    /// is still unfinished in the checkpoint that comes back.
    @Test func recoveringReturnsToTheChecklist() async {
        let runtime = FakeMarmotRuntime(accounts: [])
        let model = await F.coordinator(
            F.snapshot(steps: [F.step(.relays, .needsInput, actions: [.retry])]), runtime: runtime
        )
        model.review(.relays)
        #expect(model.reviewingStep == .relays)

        var unreadable = F.snapshot(steps: [F.step(.relays, .needsInput, actions: [.retry])])
        unreadable.recoveryEpoch = "epoch"
        runtime.onboardingState = unreadable
        await model.recover(acknowledgeLatestOnlyEvidence: true)

        #expect(model.error == nil)
        #expect(model.reviewingStep == nil)
        model.stop()
    }

    @Test func blockedRelayFindingsLeaveTheNextActionToTheChecklist() {
        let endpoint = "wss://busy.example.com"
        let findings: [OnboardingFindingFfi] = [
            .preview(issue: .rateLimited, endpoint: endpoint),
            .preview(issue: .recordChanged, endpoint: nil),
            .preview(issue: .futureDated, endpoint: nil),
            .preview(issue: .publicationFailed, endpoint: nil),
            .preview(issue: .inspectionCompleted, endpoint: "wss://ok.example.com"),
        ]
        for step in [OnboardingStepFfi.relays, .inboxRelays] {
            let model = OnboardingCoordinator.preview(steps: [F.step(step, .retryableFailure, findings: findings)])
            let feedback = AccountSetupStepFeedback(model: model, step: step)
            #expect(feedback.recovery == .cancelSignIn)
            let issues = feedback.blockedRelays?.issueLists.details
            #expect(issues?.count == 4)
            #expect(
                issues?.groups.flatMap(\.reasons) == [
                    "A relay is limiting requests.", "The published settings changed.",
                    "The published settings have a future date.",
                    "Your relay changes haven’t finished publishing. Your progress is saved.",
                ])
            #expect(issues?.groups.compactMap(\.endpoint) == [endpoint])

            // Even without an explicit publication failure, the blocked proposal still
            // needs its Details sheet and the full list of problems.
            let blocked = F.step(step, .retryableFailure, findings: Array(findings.prefix(3)))
            let interrupted = OnboardingCoordinator.preview(
                steps: [blocked], proposal: F.proposal(step, reads: [endpoint]))
            let pending = AccountSetupStepFeedback(model: interrupted, step: step)
            #expect(pending.blockedRelays?.issueLists.details.count == 3)
        }

        let retry = F.step(.keyPackage, .retryableFailure, findings: [findings[0]], actions: [.retry])
        let feedback = AccountSetupStepFeedback(model: .preview(steps: [retry]), step: .keyPackage)
        #expect(feedback.recovery == nil)
        let reasons = AccountSetupFindingLines.problems(in: retry.findings, feedback: feedback)
        #expect(reasons.first?.key == AccountSetupGuide.issueKey(.rateLimited))
    }

    @Test func aBlockedProfileExplainsTheLookupFailure() {
        let cases: [(OnboardingIssueFfi, String)] = [
            (.missing, "We couldn’t get your profile details."),
            (.malformed, "We found profile information, but couldn’t read it."),
            (.unreachable, "We couldn’t connect to the service that provides your profile."),
            (.timedOut, "The service we checked took too long to respond."),
        ]
        for (issue, reason) in cases {
            let step = F.step(.profile, .retryableFailure, findings: [.preview(issue: issue, endpoint: nil)])
            let feedback = AccountSetupStepFeedback(model: .preview(steps: [step]), step: .profile)
            #expect(feedback.recovery == .cancelSignIn)
            let reasons = AccountSetupFindingLines.problems(in: step.findings, feedback: feedback)
            #expect(reasons.map(\.key) == [reason])
        }
    }

    /// Every fault MarmotKit can report has its own line of copy; a relay that answered has none.
    @Test func everyFindingHasItsOwnLine() {
        let issues: [OnboardingIssueFfi] = [
            .missing, .malformed, .futureDated, .invalidRelay, .retiredRelay, .unsafeRelay, .unreachable,
            .timedOut, .authenticationRequired, .paymentRequired, .accessRestricted, .noUsableRoute,
            .publicationFailed, .signerUnavailable, .signerRejected, .recordChanged, .interrupted,
            .tooManyRelays, .multiDeviceUnsupported, .otherInstallationPossible, .discoveryIncomplete,
        ]
        let lines = issues.compactMap(AccountSetupGuide.issueKey)

        #expect(lines.count == issues.count)
        #expect(Set(lines).count == issues.count)
        #expect(AccountSetupGuide.issueKey(.inspectionCompleted) == nil)
    }

    /// `inspectionCompleted` only says a relay answered. A step whose only finding is that one
    /// prints nothing under it — no "Complete", no relay address — and a failed step falls back to
    /// its generic line exactly as if it had named nothing.
    @Test func anAnsweredRelayIsNotListedAsAProblem() {
        let answered = OnboardingFindingFfi.preview(issue: .inspectionCompleted, endpoint: "wss://relay.example.com")
        let unreachable = OnboardingFindingFfi.preview(issue: .unreachable, endpoint: "wss://down.example.com")

        #expect(AccountSetupFindingLines.problems(in: [answered]).isEmpty)
        #expect(
            AccountSetupFindingLines.problems(in: [answered, unreachable]).map(\.endpoint) == ["wss://down.example.com"]
        )

        func height(_ findings: [OnboardingFindingFfi], isFailure: Bool) -> CGFloat {
            F.hostedSize(
                VStack(spacing: 0) { AccountSetupFindingLines(findings: findings, isFailure: isFailure) }
                    .frame(width: 400)
            ).height
        }
        #expect(height([answered], isFailure: false) == height([], isFailure: false))
        #expect(height([answered], isFailure: true) == height([], isFailure: true))
        #expect(height([answered, unreachable], isFailure: true) == height([unreachable], isFailure: true))
    }

    /// A relay that merely answered adds no message to the overview.
    @Test func theRelayStepDrawsNoFindingsForAnAnsweredRelay() async {
        let answered = OnboardingFindingFfi.preview(issue: .inspectionCompleted, endpoint: "wss://relay.example.com")
        let withAnswer = await F.coordinator(
            F.snapshot(steps: [F.step(.relays, .needsInput, findings: [answered], actions: [.retry])])
        )
        let without = await F.coordinator(
            F.snapshot(steps: [F.step(.relays, .needsInput, actions: [.retry])])
        )

        let answeredSize = F.hostedSize(AccountSetupRelayStep(model: withAnswer, step: .relays).frame(width: 400))
        let emptySize = F.hostedSize(AccountSetupRelayStep(model: without, step: .relays).frame(width: 400))
        #expect(answeredSize == emptySize)
        withAnswer.stop()
        without.stop()
    }

    @Test func theRelayEditorDrawsOneRowPerAddress() {
        let draft = AccountSetupRelayDraft(entries: [
            .init(address: "wss://a.example"), .init(address: "wss://b.example", reads: true, writes: false),
        ])
        let one = F.hostedSize(
            AccountSetupRelayDraftEditor(
                draft: .constant(AccountSetupRelayDraft(entries: [.init()])), showsRoles: true,
                pendingFocusID: .constant(nil)
            )
            .frame(width: 400)
        )
        let two = F.hostedSize(
            AccountSetupRelayDraftEditor(draft: .constant(draft), showsRoles: true, pendingFocusID: .constant(nil))
                .frame(width: 400))
        let inbox = F.hostedSize(
            AccountSetupRelayDraftEditor(draft: .constant(draft), showsRoles: false, pendingFocusID: .constant(nil))
                .frame(width: 400)
        )

        #expect(two.height > one.height)
        // The inbox has no Read and Write uses to draw under each address.
        #expect(inbox.height < two.height)
    }

    @Test func submittingFocusesAnOffscreenInvalidRelayAndCorrectingItClearsTheWarning() async throws {
        struct Editor: View {
            let model: OnboardingCoordinator
            @State var draft: AccountSetupRelayDraft

            var body: some View {
                AccountSetupRelayEditorPane(model: model, step: .relays, draft: $draft, reviewed: {}, cancel: {})
                    .onboardingPaneControls()
                    .environment(\.locale, Locale(identifier: "en"))
            }
        }

        let model = OnboardingCoordinator.preview(steps: [F.step(.relays, .needsInput, actions: [.editRelays])])
        var entries = (1...10).map { AccountSetupRelayDraft.Entry(address: "wss://relay\($0).example.com") }
        entries.append(.init(address: "invalid"))
        let host = HostedViewWindow(
            Editor(model: model, draft: .init(entries: entries)),
            size: CGSize(width: OnboardingLayout.cardWidth, height: OnboardingLayout.cardHeight))
        defer { host.close() }
        let content = try #require(host.window.contentView)
        func field(_ address: String, in view: NSView) -> NSTextField? {
            if let input = view as? NSTextField, input.isEditable, input.stringValue == address { return input }
            for child in view.subviews {
                if let match = field(address, in: child) { return match }
            }
            return nil
        }

        _ = try #require(await host.steadyDrawing())
        let first = try #require(field(entries[0].address, in: content))
        try #require(host.window.makeFirstResponder(first))
        try #require(first.currentEditor() != nil)
        try #require(field("invalid", in: content)?.visibleRect.isEmpty != false)
        let submit = try #require(
            NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: host.window.windowNumber, context: nil, characters: "\r",
                charactersIgnoringModifiers: "\r",
                isARepeat: false, keyCode: 36))
        if !host.window.performKeyEquivalent(with: submit) { host.window.sendEvent(submit) }

        try #require(
            await host.settle {
                guard let bad = field("invalid", in: content), let editor = bad.currentEditor() else { return false }
                return !bad.visibleRect.isEmpty && host.window.firstResponder === editor
            })
        let warning = "Enter a valid relay URL"
        _ = try #require(await host.settleDrawing { DrawnText.contains(warning, in: $0) })
        let editor = try #require(field("invalid", in: content)?.currentEditor() as? NSTextView)
        let corrected = "wss://corrected.example.com"
        editor.insertText(corrected, replacementRange: NSRange(location: 0, length: editor.string.utf16.count))
        try #require(await host.settle { field(corrected, in: content)?.visibleRect.isEmpty == false })
        let drawing = try #require(await host.steadyDrawing())
        #expect(!DrawnText.contains(warning, in: drawing))
    }

    // MARK: - The pane

    /// The pane in the states the fit test does not draw: still checking, closing, and stopped
    /// on an error with Try Again.
    @Test func thePaneDrawsItsWaitingStates() async {
        let checking = await F.coordinator(F.snapshot(steps: [F.step(.relays, .checking)]))
        var cancelling = F.snapshot(steps: [F.step(.relays, .checking)])
        cancelling.cancellationPending = true
        let closing = await F.coordinator(cancelling)
        let runtime = FakeMarmotRuntime(accounts: [])
        let failed = await F.coordinator(F.snapshot(steps: [F.step(.relays, .checking)]), runtime: runtime)
        runtime.onboardingState = nil
        await failed.retry(.relays)
        #expect(failed.error != nil)

        for model in [checking, closing, failed] {
            let size = F.hostedSize(AccountSetupView(model: model).frame(width: 940))
            #expect(size.width == 940)
        }
    }

    /// The onboarding surface shows the setup pane for a checkpoint, and the landing pane without.
    @Test func theOnboardingSurfaceRoutesOnTheCheckpoint() async {
        let model = await F.coordinator(F.snapshot(steps: [F.step(.relays, .checking)]))

        let notice = ChatLinkNoticeViewModel()
        let withSetup = F.hostedSize(OnboardingView(model: model, chatLinkNotice: notice).frame(width: 940))
        let withoutSetup = F.hostedSize(OnboardingView(model: nil, chatLinkNotice: notice).frame(width: 940))

        #expect(withSetup.width == 940)
        #expect(withoutSetup.width == 940)
    }
}
