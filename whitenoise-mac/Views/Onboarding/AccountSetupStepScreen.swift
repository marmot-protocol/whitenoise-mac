import MarmotKit
import SwiftUI

/// One setup step's own screen, opened from its checklist row or from Review and Continue.
///
/// `whitenoise-ios` opens these as sheets over the sign-in list, because on a phone a sheet is a
/// screen. On the Mac a sheet is a modal dialog hovering over a pane that cannot be used while it
/// is up, so the step takes the card instead, the way Sign In and Sign Up do: the same header Back,
/// the same centred column, the same capsule actions. What the sheet gave for free — the checklist
/// still visible behind it — is kept by a Back to Setup named for the checklist it returns to, and
/// by which step of the setup this is, over the step's heading. See `AccountSetupStepProgress`.
///
/// Each screen's one primary action answers Return, and a Cancel that closes an editor inside the
/// screen answers Escape before the screen's own way back does. See `AccountSetupStepButton`. The
/// profile and relay screens draw their own way back, since they hold edits it would drop; see
/// `AccountSetupStepBackControl`.
///
/// The coordinator returns to the checklist once the step passes or is skipped; see
/// `OnboardingCoordinator.reviewingStep`. Until then every step screen draws
/// `OnboardingCoordinator.settledSnapshot`, never `snapshot`, so the states MarmotKit passes
/// through while a command runs are not shown as the step's outcome.
struct AccountSetupStepScreen: View {
    @Environment(\.accountSetupStepStart) private var start
    let model: OnboardingCoordinator
    let step: OnboardingStepFfi

    var body: some View {
        let feedback = AccountSetupStepFeedback(model: model, step: step)
        Group {
            switch step {
            case .profile:
                AccountSetupProfileStep(model: model, avatar: start?.photo, photoError: start?.photoError)
            case .relays, .inboxRelays:
                AccountSetupRelayStep(model: model, step: step, initialMode: start?.relayMode ?? .overview)
            case .singleDevice:
                AccountSetupCheckStep(model: model, check: .devices, feedback: feedback)
                    .accountSetupStepBack(.backToSetup { model.endReview() }, isEnabled: !model.isBusy)
            case .keyPackage:
                AccountSetupCheckStep(model: model, check: .secureMessaging, feedback: feedback)
                    .accountSetupStepBack(.backToSetup { model.endReview() }, isEnabled: !model.isBusy)
            case .follows:
                AccountSetupCheckStep(model: model, check: .follows, feedback: feedback)
                    .accountSetupStepBack(.backToSetup { model.endReview() }, isEnabled: !model.isBusy)
            }
        }
        .environment(\.accountSetupStepProgress, AccountSetupStepProgressContext(guide: feedback.guide, step: step))
        .environment(\.setupStepFeedback, feedback)
        .accessibilityIdentifier("onboarding.account-setup.step")
    }
}

/// What a step's screen opens with, instead of its beginning. Nothing in the app sets it.
struct AccountSetupStepStart {
    var relayMode: AccountSetupRelayStep.Mode = .overview
    var photo: SignUpProfileImage?
    var photoError: String?
}

/// A step screen's way back: the card header's ‹, ⌘[ and Escape, all running the one action, and
/// all off while MarmotKit works. A screen holding edits passes an action that asks before
/// dropping them, so no key leaves by a route the header control would have stopped.
///
/// It also gives the step its biggest capsule controls, on the step's content under the header,
/// so the header's ‹ keeps its own size (see `onboardingPaneControls()`).
struct AccountSetupStepBackControl: ViewModifier {
    @Environment(\.setupStepFeedback) private var feedback
    @Environment(\.locale) private var locale
    let exit: OnboardingExitControl
    let isEnabled: Bool
    @Environment(\.accountSetupStepProgress) private var progress

    func body(content: Content) -> some View {
        VStack(spacing: 0) {
            OnboardingCardHeader(exit: exit, isExitEnabled: isEnabled)
                .padding(.horizontal, OnboardingLayout.cardEdgeInset)
            Group {
                // A relay editor's Back leads to its overview. Never replace the editor or
                // bypass its discard prompt if a new snapshot changes the available actions.
                if case .backToSetup = exit, isEnabled, let feedback, feedback.recovery != nil {
                    AccountSetupStepLayout(step: feedback.step) {
                        feedback.context(locale: locale)
                        AccountSetupNoActionLines(step: feedback.step, snapshot: feedback.snapshot)
                    } actions: {
                        OnboardingActionButton(title: L10n.string(exit.helpKey, locale: locale), action: exit.action)
                            .keyboardShortcut(.defaultAction)
                    }
                } else {
                    content
                }
            }
            .onboardingPaneControls()
        }
        .overlayPreferenceValue(ScrolledStepTitle.self, alignment: .top) { title in
            if let title, let progress {
                HStack(spacing: OnboardingLayout.itemSpacing) {
                    Text(title)
                        .font(.headline)
                        .accessibilityAddTraits(.isHeader)
                    AccountSetupStepProgress(guide: progress.guide, step: progress.step)
                        .layoutPriority(1)
                }
                .lineLimit(1)
                .frame(width: OnboardingLayout.contentWidth, height: MessagesLayout.circleControlSize)
                .allowsHitTesting(false)
            }
        }
        .padding(.top, OnboardingLayout.cardEdgeInset)
        .onExitCommand(perform: isEnabled ? exit.action : nil)
    }
}

extension View {
    func accountSetupStepBack(_ exit: OnboardingExitControl, isEnabled: Bool) -> some View {
        modifier(AccountSetupStepBackControl(exit: exit, isEnabled: isEnabled))
    }
}

/// Where the open step stands in the setup, as one line over the step's heading: "Step 2 of 6".
///
/// The checklist this screen returns to runs top to bottom, so the screen does not redraw the
/// setup as a row of segments — a horizontal stepper over a vertical one reads as two different
/// lists. Which steps are finished is the checklist's job, one back control away; the screen only
/// has to say which stop on it this is. Plain secondary text: it is a fact about the screen, not a
/// control, so it draws nothing that could be taken for one.
struct AccountSetupStepProgress: View {
    @Environment(\.locale) private var locale
    let guide: AccountSetupGuide
    let step: OnboardingStepFfi

    var body: some View {
        if let position = Self.position(of: step, in: guide) {
            Text(
                String(
                    format: L10n.string("Step %lld of %lld", locale: locale),
                    locale: locale,
                    Int64(position.number),
                    Int64(position.count)
                )
            )
            .font(.subheadline.monospacedDigit())
            .foregroundStyle(Color(nsColor: .secondaryLabelColor))
            .accessibilityIdentifier("onboarding.account-setup.progress")
        }
    }

    /// The step's one-based place among the checklist's steps, or nil when it is not among them.
    static func position(of step: OnboardingStepFfi, in guide: AccountSetupGuide) -> (number: Int, count: Int)? {
        guard let index = guide.steps.firstIndex(where: { $0.step == step }) else { return nil }
        return (index + 1, guide.steps.count)
    }
}

/// The step and the guide used to show its progress with both the inline and scrolled title.
struct AccountSetupStepProgressContext: Equatable {
    let guide: AccountSetupGuide
    let step: OnboardingStepFfi
}

extension EnvironmentValues {
    @Entry var accountSetupStepStart: AccountSetupStepStart? = nil
    /// Set by `AccountSetupStepScreen`; nil for a column drawn on its own, as in a preview.
    @Entry var accountSetupStepProgress: AccountSetupStepProgressContext?
    @Entry var setupStepFeedback: AccountSetupStepFeedback?
}

/// The step supplies its actual heading, which can change when an editor opens.
private struct ScrolledStepTitle: PreferenceKey {
    static let defaultValue: String? = nil
    static func reduce(value: inout String?, nextValue: () -> String?) {
        value = nextValue() ?? value
    }
}

/// The title a step screen stands under, where Sign In has the mark and Sign Up the avatar.
struct AccountSetupStepTitle: View {
    @Environment(\.locale) private var locale
    @Environment(\.accountSetupStepProgress) private var progress
    @Environment(\.onboardingHeaderIsScrolled) private var hasScrolled
    let step: OnboardingStepFfi
    /// A heading other than the step's name, as the profile form's "Add Your Profile".
    var headingKey: String?

    var body: some View {
        let title = L10n.string(headingKey ?? AccountSetupGuide.headingKey(step), locale: locale)
        let inHeader = hasScrolled && progress != nil
        VStack(spacing: AccountSetupStepLayoutMetrics.progressToHeroSpacing) {
            if let progress {
                AccountSetupStepProgress(guide: progress.guide, step: progress.step)
            }
            Text(title)
                .font(.title3.weight(.semibold))
                .foregroundStyle(Color(nsColor: .labelColor))
                .multilineTextAlignment(.center)
                .frame(maxWidth: .infinity)
                .accessibilityAddTraits(.isHeader)
        }
        // Preserve the document height and scroll offset when the title moves beside Back.
        .opacity(inHeader ? 0 : 1)
        .allowsHitTesting(!inHeader)
        .accessibilityHidden(inHeader)
        .preference(key: ScrolledStepTitle.self, value: inHeader ? title : nil)
    }
}

enum AccountSetupStepLayoutMetrics {
    /// Between "Step N of M" and the heading it belongs to: close, so the two read as one label.
    static let progressToHeroSpacing: CGFloat = 4
    static let sectionSpacing: CGFloat = 16
    /// The smallest window (`ContentView`'s minimum), which every step screen's `#Preview` draws in.
    static let previewSize = CGSize(width: 940, height: 620)
}

/// A step screen's body: a hero, the step's content and its actions, in the onboarding column,
/// in the card — Sign Up's layout. The column scrolls when the card reaches its height limit.
struct AccountSetupStepLayout<Hero: View, Content: View, Actions: View>: View {
    @ViewBuilder var hero: Hero
    @ViewBuilder var content: Content
    @ViewBuilder var actions: Actions

    var body: some View {
        OnboardingCardScroll { viewportHeight in
            AccountSetupStepColumn(
                viewportHeight: viewportHeight, hero: { hero }, content: { content }, actions: { actions }
            )
            .frame(maxWidth: .infinity)
        }
    }
}

extension AccountSetupStepLayout where Hero == AccountSetupStepTitle {
    /// The layout under the step's own title.
    init(
        step: OnboardingStepFfi,
        @ViewBuilder content: () -> Content,
        @ViewBuilder actions: () -> Actions
    ) {
        self.init(hero: { AccountSetupStepTitle(step: step) }, content: content, actions: actions)
    }
}

/// The column itself, unscrolled, so a test can measure what a step asks of the window.
struct AccountSetupStepColumn<Hero: View, Content: View, Actions: View>: View {
    var viewportHeight: CGFloat = 0
    @ViewBuilder var hero: Hero
    @ViewBuilder var content: Content
    @ViewBuilder var actions: Actions

    var body: some View {
        Group {
            hero

            VStack(alignment: .leading, spacing: AccountSetupStepLayoutMetrics.sectionSpacing) {
                content
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .onboardingActions(viewportHeight: viewportHeight) { actions }
    }
}

/// A step screen's actions, stacked under its content as Sign Up stacks its one, at the same
/// width.
struct AccountSetupActionColumn<Actions: View>: View {
    @ViewBuilder var actions: Actions

    var body: some View {
        VStack(spacing: OnboardingLayout.actionSpacing) {
            actions
        }
        // The column's width (M-108): every field, container and button shares it.
        .frame(width: OnboardingLayout.actionWidth)
    }
}

/// A setup notice with a symbol and an optional heading. A submission error that already
/// names the problem can stand on its own above the actions.
///
/// Drawn as `WNCallout` draws a notice — a fill with no outline, neutral unless the step failed —
/// so it reads as a note about the screen, apart from the outlined lists the user acts on.
struct AccountSetupCallout<Lines: View>: View {
    @Environment(\.locale) private var locale
    @Environment(\.wnNoteFill) private var noteFill
    let titleKey: String?
    let symbol: String
    var isError = false
    var isLoading = false
    @ViewBuilder var lines: Lines

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Group {
                if isLoading {
                    ProgressView().controlSize(.small)
                } else {
                    Image(systemName: isError ? "exclamationmark.circle" : symbol)
                        .font(.body.weight(.semibold))
                        .foregroundStyle(
                            isError ? WNColor.intentionErrorContent : Color(nsColor: .labelColor)
                        )
                }
            }
            .frame(width: 22)
            .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 6) {
                if let titleKey {
                    Text(L10n.string(titleKey, locale: locale))
                        .font(.headline)
                        .foregroundStyle(isError ? WNColor.intentionErrorContent : Color(nsColor: .labelColor))
                        .accessibilityAddTraits(.isHeader)
                }
                VStack(alignment: .leading, spacing: 6) {
                    lines
                }
                .font(.subheadline)
                .foregroundStyle(isError ? WNColor.textPrimary.opacity(0.85) : Color(nsColor: .secondaryLabelColor))
            }
            .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .frame(maxWidth: .infinity, alignment: .leading)
        // A note box on the card takes the card's note fill (M-108); an error keeps its own.
        .background(
            isError ? WNCalloutIntent.error.background : noteFill,
            in: .rect(cornerRadius: WNInputMetrics.multilineCornerRadius, style: .continuous)
        )
        .accessibilityElement(children: .combine)
    }
}

/// What MarmotKit found wrong with a step, one line each, with the relay it was about — or, for a
/// failed step that names nothing, a generic line. Findings that are not faults (a relay that
/// answered) are left out, so they never read as errors.
struct AccountSetupFindingLines: View {
    @Environment(\.locale) private var locale
    @Environment(\.setupStepFeedback) private var feedback
    let findings: [OnboardingFindingFfi]
    var isFailure = false
    var canResumePublication = false
    var actionError: String?

    /// A failed action can carry its own recovery instructions. Keep the publication
    /// checkpoint without telling the user to retry twice, or to press a missing button.
    static func problems(
        in findings: [OnboardingFindingFfi], feedback: AccountSetupStepFeedback? = nil,
        canResumePublication: Bool = false, hasRetryError: Bool = false
    ) -> [(key: String, endpoint: String?)] {
        findings.compactMap { finding in
            // Only a retry of this step supersedes its signer result. A session error can
            // arrive independently, for example while subscribing to checkpoint updates.
            if hasRetryError, [.signerRejected, .signerUnavailable].contains(finding.issue) { return nil }
            let key = reasonKey(for: finding.issue, feedback: feedback, canResumePublication: canResumePublication)
            return key.map { ($0, finding.endpoint) }
        }
    }

    /// On a blocked step, only the checklist can offer a way forward. Its instruction
    /// follows the findings, so each finding here should explain only what happened.
    private static func reasonKey(
        for issue: OnboardingIssueFfi, feedback: AccountSetupStepFeedback?, canResumePublication: Bool
    ) -> String? {
        switch (feedback?.step, issue) {
        case (.profile, .missing): "We couldn’t get your profile details."
        case (.profile, .malformed): "We found profile information, but couldn’t read it."
        case (.profile, .unreachable): "We couldn’t connect to the service that provides your profile."
        case (.profile, .timedOut), (.follows, .timedOut): "The service we checked took too long to respond."
        case (.singleDevice, .discoveryIncomplete): "Other sign-ins could not be checked."
        case (_, .rateLimited) where feedback?.recovery != nil: "A relay is limiting requests."
        case (_, .recordChanged) where feedback?.recovery != nil: "The published settings changed."
        case (_, .futureDated) where feedback?.recovery != nil: "The published settings have a future date."
        case (_, .publicationFailed):
            canResumePublication
                ? "Publishing didn’t finish. Try again to continue where you left off."
                : "Publishing didn’t finish. Your progress is saved."
        default: AccountSetupGuide.issueKey(issue)
        }
    }

    var body: some View {
        let problems = Self.problems(
            in: findings, feedback: feedback, canResumePublication: canResumePublication && actionError == nil,
            hasRetryError: actionError != nil && feedback?.retryError != nil)
        if let actionError { Text(actionError) }
        if isFailure, problems.isEmpty, actionError == nil {
            Text(L10n.string("Couldn’t finish this step. Try again.", locale: locale))
        }
        let visible = problems.filter { $0.endpoint != nil || L10n.string($0.key, locale: locale) != actionError }
        ForEach(Array(visible.enumerated()), id: \.offset) { _, problem in
            VStack(alignment: .leading, spacing: 2) {
                let message = L10n.string(problem.key, locale: locale)
                if message != actionError { Text(message) }
                if let endpoint = problem.endpoint {
                    Text(String(endpoint.prefix(200)))
                        .font(.caption)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .textSelection(.enabled)
                }
            }
        }
    }
}

/// Keep validation at its field. A failed submission belongs above the actions.
struct AccountSetupErrorLine: View {
    @Environment(\.setupStepFeedback) private var feedback
    let message: String?

    var body: some View {
        let isProfile = feedback?.step == .profile
        let actionError = isProfile ? feedback?.actionError : feedback?.error
        if let message, message != actionError || feedback?.isWorking != true {
            if isProfile, message == actionError, AccountSetupProfilePlan(snapshot: feedback?.snapshot).canEdit {
                AccountSetupCallout(titleKey: nil, symbol: "exclamationmark.circle", isError: true) {
                    Text(message)
                }
            } else {
                Text(message)
                    .font(.subheadline)
                    .foregroundStyle(WNColor.intentionErrorContent)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

/// A step retains its settled result while a command runs. Show the result again only
/// after the new command has finished, including when it threw without a new snapshot.
struct AccountSetupStepFeedback: Equatable {
    let step: OnboardingStepFfi
    let snapshot: OnboardingSnapshotFfi?
    let guide: AccountSetupGuide
    let error: String?
    /// A repeated checkpoint can clear the checklist error without resolving this step's retry.
    let retryError: String?
    var actionError: String? { retryError ?? error }
    let isWorking: Bool
    let isExternalSigner: Bool
    enum Recovery { case retry, cancelSignIn }
    let recovery: Recovery?
    let blockedRelays: AccountSetupRelayPlan?

    init(model: OnboardingCoordinator, step: OnboardingStepFfi) {
        self.step = step
        snapshot = model.settledSnapshot
        guide = AccountSetupGuide(
            snapshot: snapshot, recoveryRequired: model.recoveryRequired,
            acknowledgesSingleDeviceAutomatically: model.offersLinkingAfterSetup
        )
        error = step == .profile ? model.profileCommandError : model.error
        retryError = model.retryError(for: step)
        isExternalSigner = model.isExternalSigner
        isWorking = model.isBusy || model.signerAuthChallenge != nil
        if !model.canStartSessionCommand || isWorking || model.recoveryRequired || snapshot?.ready != false {
            recovery = nil
        } else if error != nil, guide.reviewStep == nil, model.currentStep?.step == step,
            AccountSetupNoActionLines.offersNoAction(step, in: snapshot)
        {
            // A failed automatic check can leave this step pending. Only the checklist can restart it.
            recovery = .retry
        } else {
            let keys = AccountSetupNoActionLines.messageKeys(step, in: snapshot, isExternalSigner: isExternalSigner)
            recovery = keys.isEmpty ? nil : .cancelSignIn
        }
        blockedRelays =
            recovery != nil && (step == .relays || step == .inboxRelays)
            ? AccountSetupRelayPlan(model: model, step: step) : nil
    }

    @ViewBuilder func context(locale: Locale) -> some View {
        if let plan = blockedRelays {
            let issues = plan.issueLists.details
            if issues.count > 1 {
                AccountSetupRelayWarning(issues: issues, titleKey: plan.statusTitleKey, isWorking: false)
            } else if issues.count == 1 {
                AccountSetupRelayIssues(issues: issues)
            }
            if plan.proposal != nil, let list = plan.addressList(defaultRelays: [], searchRelays: []) {
                AccountSetupRelayAddressList(headerKey: list.headerKey, entries: list.entries, isProposal: true)
            }
        }
        if step == .keyPackage || step == .singleDevice || step == .inboxRelays {
            Text(L10n.string(AccountSetupGuide.descriptionKey(step), locale: locale))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

/// The reason the step stopped and the way out. Cancellation still belongs to the checklist.
struct AccountSetupNoActionLines: View {
    @Environment(\.locale) private var locale
    @Environment(\.setupStepFeedback) private var feedback
    let step: OnboardingStepFfi
    let snapshot: OnboardingSnapshotFfi?

    var body: some View {
        if let feedback, let recovery = feedback.recovery, let state = snapshot?.steps.first(where: { $0.step == step })
        {
            let title = recovery == .retry ? "Setup Didn’t Finish" : Self.unsupportedKey
            AccountSetupCallout(titleKey: title, symbol: "exclamationmark.circle", isError: true) {
                if snapshot?.proposal?.step == step, step == .profile {
                    Text(L10n.string("Your Profile Update Didn’t Finish", locale: locale))
                } else if snapshot?.proposal?.step == step, step == .relays || step == .inboxRelays {
                    Text(L10n.string("Your Relay Update Didn’t Finish", locale: locale))
                }
                if state.status == .waitingForSigner, feedback.actionError == nil,
                    !state.findings.contains(where: { [.signerRejected, .signerUnavailable].contains($0.issue) })
                {
                    let key = Self.signingFailureKey(isExternalSigner: feedback.isExternalSigner)
                    Text(L10n.string(key, locale: locale))
                }
                if feedback.blockedRelays == nil {
                    AccountSetupFindingLines(findings: state.findings, actionError: feedback.actionError)
                } else if let error = feedback.actionError {
                    // The same signer response can arrive both as a finding and a thrown error.
                    // Keep the error visible when the finding is inside Details.
                    let issues = feedback.blockedRelays?.issueLists.details
                    let inlineKey =
                        issues?.count == 1 ? issues?.groups.first?.reasons.first : issues?.publicationStatusKey
                    if inlineKey.map({ L10n.string($0, locale: locale) }) != error {
                        Text(error)
                    }
                }
                let next =
                    recovery == .retry
                    ? "Go back to setup and choose Try Again." : "Go back to setup and choose Cancel Sign-In (×)."
                Text(L10n.string(next, locale: locale))
            }
        }
    }

    static let unsupportedKey = "Can’t Finish This Step on This Mac"
    static let signerKey = "Your signer is unavailable."
    static func signingFailureKey(isExternalSigner: Bool) -> String {
        isExternalSigner ? signerKey : "Couldn’t access your private key"
    }

    /// The lines, as catalog keys, or none while the step offers something to press — or is not
    /// waiting on the user at all, as while it is being checked again.
    static func messageKeys(
        _ step: OnboardingStepFfi, in snapshot: OnboardingSnapshotFfi?, isExternalSigner: Bool = false
    ) -> [String] {
        guard let state = snapshot?.steps.first(where: { $0.step == step }),
            [.needsInput, .retryableFailure, .waitingForSigner].contains(state.status),
            offersNoAction(step, in: snapshot)
        else { return [] }
        guard state.status == .waitingForSigner else { return [unsupportedKey] }
        return [signingFailureKey(isExternalSigner: isExternalSigner), unsupportedKey]
    }

    /// Whether `step`'s screen would draw no action button: the same conditions each screen
    /// uses to draw its buttons.
    static func offersNoAction(_ step: OnboardingStepFfi, in snapshot: OnboardingSnapshotFfi?) -> Bool {
        let actions = snapshot?.steps.first { $0.step == step }?.actions ?? []
        switch step {
        case .profile:
            return AccountSetupProfilePlan(snapshot: snapshot).offersNoAction
        case .relays, .inboxRelays:
            return AccountSetupRelayPlan(snapshot: snapshot, step: step).offersNoAction
        case .singleDevice:
            return !actions.contains(.continueAnyway) && !actions.contains(.retry)
                && !actions.contains(.reconnectSigner)
        case .keyPackage:
            return !actions.contains(.retry) && !actions.contains(.reconnectSigner)
        case .follows:
            return !actions.contains(.retry) && !actions.contains(.continueWithout)
                && !actions.contains(.cancelRepair) && !actions.contains(.reconnectSigner)
        }
    }
}

/// One of a step screen's actions. Spins while its own action runs, and every action on the
/// screen is disabled while any MarmotKit call is in flight.
///
/// `isDefault` gives the screen's single primary action Return; `isCancel` gives a Cancel that
/// closes an editor inside the screen Escape, which then never reaches the screen's own way back.
/// Neither holds a key while the button is disabled, so a disabled action cannot run from the
/// keyboard.
struct AccountSetupStepButton: View {
    @Environment(\.pendingPhotoImport) private var pendingPhotoImport
    @Environment(\.locale) private var locale
    let titleKey: String
    var tier: OnboardingActionTier = .primary
    let model: OnboardingCoordinator
    @Binding var active: String?
    var isEnabled = true
    var isDefault = false
    var isCancel = false
    var progressKey: String?
    let action: () async -> Void

    private var canRun: Bool {
        pendingPhotoImport == nil && isEnabled && !model.isBusy && active == nil
    }

    private var shortcut: KeyboardShortcut? {
        guard canRun else { return nil }
        if isDefault { return .defaultAction }
        if isCancel { return .cancelAction }
        return nil
    }

    var body: some View {
        let isLoading = active == titleKey
        OnboardingActionButton(
            title: L10n.string(isLoading ? progressKey ?? titleKey : titleKey, locale: locale),
            tier: tier, isLoading: isLoading
        ) {
            guard canRun else { return }
            active = titleKey
            Task {
                await action()
                active = nil
            }
        }
        .disabled(!canRun)
        .keyboardShortcut(shortcut)
    }
}

// MARK: - Setup checks

/// Checks that need no editor. Keep the working button in this view so a signer approval
/// can temporarily take its place without losing which action is running.
struct AccountSetupCheckStep: View {
    @Environment(\.locale) private var locale
    let model: OnboardingCoordinator
    let check: Check
    let feedback: AccountSetupStepFeedback
    @State private var active: String?

    struct Check {
        let step: OnboardingStepFfi
        let failureKey: String
        let progressKey: String

        static let devices = Check(
            step: .singleDevice, failureKey: "Couldn’t Check for Other Devices",
            progressKey: "Checking for Other Devices…")
        static let secureMessaging = Check(
            step: .keyPackage, failureKey: "Couldn’t Prepare Secure Messaging", progressKey: "Preparing…")
        static let follows = Check(
            step: .follows, failureKey: "Couldn’t Check Who You Follow", progressKey: "Checking…")
    }

    private var isWorking: Bool { model.isBusy || active != nil }

    var body: some View {
        if let challenge = model.signerAuthChallenge {
            AccountSetupSignerApproval(model: model, challenge: challenge)
        } else {
            let state = model.settledSnapshot?.steps.first { $0.step == check.step }
            AccountSetupStepLayout(step: check.step) {
                guidance()
                if let state { result(state) }
            } actions: {
                if model.isBusy && active == nil {
                    // Reconnection started a new check. The old choices no longer apply.
                    OnboardingActionButton(title: L10n.string(check.progressKey, locale: locale), isLoading: true) {}
                        .disabled(true)
                } else if let state {
                    buttons(state.actions)
                }
            }
        }
    }

    private func guidance() -> some View {
        Group {
            if check.step == .singleDevice {
                let notice = model.settledSnapshot?.singleDeviceNotice
                Text(L10n.string(AccountSetupGuide.descriptionKey(.singleDevice), locale: locale))
                if model.offersLinkingAfterSetup, notice?.discovery != .noneFound {
                    Text(
                        L10n.string(
                            "If you already use White Noise on another device, you can link this Mac to it after setup.",
                            locale: locale))
                }
            } else if check.step == .keyPackage {
                Text(L10n.string(AccountSetupGuide.descriptionKey(check.step), locale: locale))
            }
        }
        .font(.body)
        .foregroundStyle(.secondary)
        .fixedSize(horizontal: false, vertical: true)
    }

    private func choiceKey(_ actions: [OnboardingActionFfi]) -> String? {
        if check.step == .singleDevice, actions.contains(.continueAnyway) {
            return AccountSetupGuide.deviceNoticeKey(model.settledSnapshot?.singleDeviceNotice?.discovery ?? .unknown)
        }
        guard check.step == .follows else { return nil }
        if actions.contains(.continueWithout) { return AccountSetupGuide.descriptionKey(.follows) }
        return actions.contains(.cancelRepair) ? "You can discard the proposed changes to who you follow." : nil
    }

    @ViewBuilder private func result(_ state: OnboardingStepStateFfi) -> some View {
        let error = feedback.actionError
        let choice = choiceKey(state.actions)
        let problems = AccountSetupFindingLines.problems(in: state.findings, feedback: feedback)
        let hasReason = !problems.isEmpty
        let failed =
            state.status == .retryableFailure || state.status == .waitingForSigner
            || (check.step == .follows && hasReason)
        let showFailure = !isWorking && (failed || error != nil)
        // When a check supplied no reason, explain the available choice in the notice itself.
        let explainChoice = showFailure && !hasReason && error == nil && choice != nil
        // Keep the finding and its relay when the notice already explains the choice.
        let choiceInFindings = showFailure && problems.contains { $0.key == choice }
        if let choice, !explainChoice, !choiceInFindings {
            Text(L10n.string(choice, locale: locale)).foregroundStyle(.secondary)
        }
        if showFailure {
            let title = failed ? check.failureKey : "Setup Didn’t Finish"
            let canRetry = state.actions.contains(.retry) && !state.actions.contains(.continueAnyway)
            let deviceCheckOnly =
                check.step == .singleDevice && error == nil && hasReason
                && problems.allSatisfy { $0.key == AccountSetupGuide.deviceNoticeKey(.unknown) }
            // The device failure heading already explains an incomplete check. Keep
            // any named relay and the new error that explains why the check failed.
            let findings =
                check.step == .singleDevice && failed && error != nil
                ? state.findings.filter { $0.issue != .discoveryIncomplete || $0.endpoint != nil }
                : state.findings
            AccountSetupCallout(
                titleKey: deviceCheckOnly ? nil : title, symbol: "exclamationmark.circle", isError: true
            ) {
                AccountSetupFindingLines(
                    findings: findings, canResumePublication: canRetry, actionError: error)
                if let choice, explainChoice {
                    Text(L10n.string(choice, locale: locale))
                } else if error == nil, state.actions.contains(.reconnectSigner) {
                    let key = canRetry ? "Reconnect your signer or try again." : "Reconnect your signer to continue."
                    Text(L10n.string(key, locale: locale))
                } else if error == nil, canRetry, !hasReason {
                    Text(L10n.string("Try again to continue.", locale: locale))
                }
            }
        }
    }

    @ViewBuilder private func buttons(_ actions: [OnboardingActionFfi]) -> some View {
        let retry = actions.contains(.retry)
        let consent = check.step == .singleDevice && actions.contains(.continueAnyway)
        let reconnect = actions.contains(.reconnectSigner)
        if check.step == .follows, actions.contains(.cancelRepair) {
            AccountSetupStepButton(titleKey: "Discard Changes", tier: .secondary, model: model, active: $active) {
                await model.cancelRepair()
            }
        }
        if check.step == .follows, actions.contains(.continueWithout) {
            let primary = !retry && !reconnect
            AccountSetupStepButton(
                titleKey: "Continue", tier: primary ? .primary : .secondary, model: model, active: $active,
                isDefault: primary, progressKey: "Finishing…"
            ) { await model.skip(.follows) }
        }
        if reconnect {
            let primary = !retry && !consent
            AccountSetupStepButton(
                titleKey: "Reconnect Signer", tier: primary ? .primary : .secondary, model: model, active: $active,
                isDefault: primary
            ) { model.beginReconnectSigner(for: check.step) }
        }
        if consent {
            AccountSetupStepButton(
                titleKey: AccountSetupGuide.deviceActionKey(model.settledSnapshot?.singleDeviceNotice?.discovery),
                model: model, active: $active, progressKey: "Finishing…"
            ) { await model.acknowledgeSingleDevice() }
        } else if retry {
            AccountSetupStepButton(
                titleKey: "Try Again", model: model, active: $active, isDefault: true, progressKey: check.progressKey
            ) { await model.retry(check.step) }
        }
    }
}

#Preview("Single device") {
    let model = OnboardingCoordinator.preview(
        steps: [
            OnboardingStepStateFfi(
                step: .singleDevice, status: .needsInput, findings: [], actions: [.continueAnyway], checkedAt: nil
            )
        ],
        singleDeviceNotice: OnboardingSingleDeviceNoticeFfi(
            discovery: .otherInstallationPossible, otherPackages: [], discoveryComplete: true, acknowledgedAt: nil
        )
    )
    AccountSetupStepScreen(model: model, step: .singleDevice)
}

#Preview("Secure messaging") {
    let model = OnboardingCoordinator.preview(steps: [
        OnboardingStepStateFfi(
            step: .keyPackage, status: .retryableFailure,
            findings: [.preview(issue: .publicationFailed, endpoint: nil)], actions: [.retry], checkedAt: nil
        )
    ])
    AccountSetupStepScreen(model: model, step: .keyPackage)
}

#Preview("Follows") {
    let model = OnboardingCoordinator.preview(steps: [
        OnboardingStepStateFfi(
            step: .follows, status: .retryableFailure,
            findings: [.preview(issue: .unreachable, endpoint: "wss://relay.example.com")],
            actions: [.retry, .continueWithout], checkedAt: nil
        )
    ])
    AccountSetupStepScreen(model: model, step: .follows)
}
