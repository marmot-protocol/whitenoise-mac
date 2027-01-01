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

    /// The steps the checklist behind this screen shows, counted the same way: on a device-group
    /// build "Chats on this Mac" has no row there, so it is not counted here either.
    private var guide: AccountSetupGuide {
        AccountSetupGuide(
            snapshot: model.settledSnapshot,
            recoveryRequired: model.recoveryRequired,
            acknowledgesSingleDeviceAutomatically: model.offersLinkingAfterSetup
        )
    }

    var body: some View {
        Group {
            switch step {
            case .profile:
                AccountSetupProfileStep(model: model, avatar: start?.photo, photoError: start?.photoError)
            case .relays, .inboxRelays:
                AccountSetupRelayStep(model: model, step: step, initialMode: start?.relayMode ?? .overview)
            case .singleDevice:
                AccountSetupDeviceStep(model: model)
                    .accountSetupStepBack(.backToSetup { model.endReview() }, isEnabled: !model.isBusy)
            case .keyPackage:
                AccountSetupSecureMessagingStep(model: model)
                    .accountSetupStepBack(.backToSetup { model.endReview() }, isEnabled: !model.isBusy)
            case .follows:
                AccountSetupFollowsStep(model: model)
                    .accountSetupStepBack(.backToSetup { model.endReview() }, isEnabled: !model.isBusy)
            }
        }
        .environment(\.accountSetupStepProgress, AccountSetupStepProgressContext(guide: guide, step: step))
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
    let exit: OnboardingExitControl
    let isEnabled: Bool
    @Environment(\.accountSetupStepProgress) private var progress

    func body(content: Content) -> some View {
        VStack(spacing: 0) {
            OnboardingCardHeader(exit: exit, isExitEnabled: isEnabled)
                .padding(.horizontal, OnboardingLayout.cardEdgeInset)
            content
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

/// The status box at the top of a step screen — iOS's `AccountSetupRecoveryCallout`: a symbol, a
/// title saying where the step stands, and the lines explaining it.
///
/// Drawn as `WNCallout` draws a notice — a fill with no outline, neutral unless the step failed —
/// so it reads as a note about the screen, apart from the outlined lists the user acts on.
struct AccountSetupCallout<Lines: View>: View {
    @Environment(\.locale) private var locale
    @Environment(\.wnNoteFill) private var noteFill
    let titleKey: String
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
                Text(L10n.string(titleKey, locale: locale))
                    .font(.headline)
                    .foregroundStyle(isError ? WNColor.intentionErrorContent : Color(nsColor: .labelColor))
                    .accessibilityAddTraits(.isHeader)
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
    let findings: [OnboardingFindingFfi]
    var isFailure = false

    /// The findings that print a line: each with its copy and the relay it was about.
    static func problems(in findings: [OnboardingFindingFfi]) -> [(key: String, endpoint: String?)] {
        findings.compactMap { finding in AccountSetupGuide.issueKey(finding.issue).map { ($0, finding.endpoint) } }
    }

    var body: some View {
        let problems = Self.problems(in: findings)
        if isFailure, problems.isEmpty {
            Text(L10n.string("Couldn’t finish this step. Try again.", locale: locale))
        }
        ForEach(Array(problems.enumerated()), id: \.offset) { _, problem in
            VStack(alignment: .leading, spacing: 2) {
                Text(L10n.string(problem.key, locale: locale))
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

/// The error the last action pressed on a step screen ended with.
struct AccountSetupErrorLine: View {
    let message: String?

    var body: some View {
        if let message {
            Text(message)
                .font(.subheadline)
                .foregroundStyle(WNColor.intentionErrorContent)
                .frame(maxWidth: .infinity, alignment: .leading)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

/// What a step screen says when MarmotKit offers no action the Mac supports — only, say,
/// reconnecting a signer or editing follows, as after an npub sign-in, which cannot sign. Without
/// it the screen is a callout over a lone Close, under a checklist row that says "Fix to continue".
struct AccountSetupNoActionLines: View {
    @Environment(\.locale) private var locale
    let step: OnboardingStepFfi
    let snapshot: OnboardingSnapshotFfi?

    var body: some View {
        let keys = Self.messageKeys(step, in: snapshot)
        if !keys.isEmpty {
            VStack(alignment: .leading, spacing: 4) {
                ForEach(keys, id: \.self) { Text(L10n.string($0, locale: locale)) }
            }
            .font(.subheadline)
            .foregroundStyle(WNColor.intentionErrorContent)
            .frame(maxWidth: .infinity, alignment: .leading)
            .fixedSize(horizontal: false, vertical: true)
        }
    }

    static let unsupportedKey = "This step can’t be finished on this Mac yet. Cancel sign-in and try again."
    static let signerKey = "Couldn’t access your private key"

    /// The lines, as catalog keys, or none while the step offers something to press — or is not
    /// waiting on the user at all, as while it is being checked again.
    static func messageKeys(_ step: OnboardingStepFfi, in snapshot: OnboardingSnapshotFfi?) -> [String] {
        guard let state = snapshot?.steps.first(where: { $0.step == step }),
            [.needsInput, .retryableFailure, .waitingForSigner].contains(state.status),
            offersNoAction(step, in: snapshot)
        else { return [] }
        return state.status == .waitingForSigner ? [signerKey, unsupportedKey] : [unsupportedKey]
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
        OnboardingActionButton(
            title: L10n.string(titleKey, locale: locale), tier: tier, isLoading: active == titleKey
        ) {
            guard active == nil else { return }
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

// MARK: - Single device

/// iOS's `AccountSetupDeviceView`: the single-device notice and its consent.
struct AccountSetupDeviceStep: View {
    @Environment(\.locale) private var locale
    let model: OnboardingCoordinator
    @State private var active: String?

    private var step: OnboardingStepStateFfi? {
        model.settledSnapshot?.steps.first { $0.step == .singleDevice }
    }

    private var failureFindings: [OnboardingFindingFfi]? {
        guard let step, step.status == .retryableFailure else { return nil }
        return step.findings
    }

    var body: some View {
        let notice = model.settledSnapshot?.singleDeviceNotice
        let hasFailure = failureFindings != nil
        let showsNotice = notice != nil && (!hasFailure || step?.actions.contains(.continueAnyway) == true)

        AccountSetupStepLayout(step: .singleDevice) {
            AccountSetupCallout(
                titleKey: hasFailure ? "Couldn’t Check for Other Devices" : AccountSetupGuide.headingKey(.singleDevice),
                symbol: "laptopcomputer",
                isError: hasFailure,
                isLoading: model.isBusy && active == nil
            ) {
                if let failureFindings {
                    AccountSetupFindingLines(findings: failureFindings, isFailure: true)
                }
                if showsNotice, let notice {
                    Text(L10n.string(AccountSetupGuide.deviceNoticeKey(notice.discovery), locale: locale))
                }
                if hasFailure || showsNotice { Divider() }
                Text(L10n.string(AccountSetupGuide.descriptionKey(.singleDevice), locale: locale))
                if model.offersLinkingAfterSetup, notice?.discovery != .noneFound {
                    Text(
                        L10n.string(
                            "When setup finishes, you can link this Mac to your other device.", locale: locale))
                }
            }
            if let challenge = model.signerAuthChallenge {
                RemoteSignerAuthChallengeCard(
                    challenge: challenge,
                    hasAcknowledged: model.hasAcknowledgedSignerAuth,
                    onAcknowledge: { model.acknowledgeSignerAuthChallenge() },
                    onCancel: { model.cancelSignerAuthChallenge() }
                )
            }
            AccountSetupNoActionLines(step: .singleDevice, snapshot: model.settledSnapshot)
            AccountSetupErrorLine(message: model.error)
        } actions: {
            if let step {
                if step.actions.contains(.reconnectSigner) {
                    AccountSetupStepButton(
                        titleKey: "Reconnect Signer",
                        tier: step.actions.contains(.continueAnyway) || step.actions.contains(.retry)
                            ? .secondary : .primary,
                        model: model,
                        active: $active,
                        isDefault: !step.actions.contains(.continueAnyway) && !step.actions.contains(.retry)
                    ) { model.beginReconnectSigner(for: .singleDevice) }
                }
                if step.actions.contains(.continueAnyway) {
                    AccountSetupStepButton(
                        titleKey: AccountSetupGuide.deviceActionKey(notice?.discovery),
                        model: model,
                        active: $active
                    ) { await model.acknowledgeSingleDevice() }
                } else if step.actions.contains(.retry) {
                    AccountSetupStepButton(titleKey: "Try Again", model: model, active: $active, isDefault: true) {
                        await model.retry(.singleDevice)
                    }
                }
            }
        }
    }
}

// MARK: - Secure messaging

/// iOS's `AccountSetupSecureMessagingView`: the key package has to be published before chats open.
struct AccountSetupSecureMessagingStep: View {
    @Environment(\.locale) private var locale
    let model: OnboardingCoordinator
    @State private var active: String?

    private var step: OnboardingStepStateFfi? {
        model.settledSnapshot?.steps.first { $0.step == .keyPackage }
    }

    var body: some View {
        let failed = step.map { $0.status == .retryableFailure || $0.status == .waitingForSigner } ?? false

        AccountSetupStepLayout(step: .keyPackage) {
            AccountSetupCallout(
                titleKey: failed && !model.isBusy
                    ? "Couldn’t Prepare Secure Messaging" : AccountSetupGuide.headingKey(.keyPackage),
                symbol: "lock.shield",
                isError: failed && !model.isBusy,
                isLoading: model.isBusy
            ) {
                if model.isBusy {
                    Text(L10n.string("Preparing secure messaging…", locale: locale))
                } else if failed, let step {
                    AccountSetupFindingLines(findings: step.findings, isFailure: true)
                }
                Divider()
                Text(L10n.string(AccountSetupGuide.descriptionKey(.keyPackage), locale: locale))
            }
            if let challenge = model.signerAuthChallenge {
                RemoteSignerAuthChallengeCard(
                    challenge: challenge,
                    hasAcknowledged: model.hasAcknowledgedSignerAuth,
                    onAcknowledge: { model.acknowledgeSignerAuthChallenge() },
                    onCancel: { model.cancelSignerAuthChallenge() }
                )
            }
            AccountSetupNoActionLines(step: .keyPackage, snapshot: model.settledSnapshot)
            AccountSetupErrorLine(message: model.error)
        } actions: {
            if step?.actions.contains(.reconnectSigner) == true {
                AccountSetupStepButton(
                    titleKey: "Reconnect Signer",
                    tier: step?.actions.contains(.retry) == true ? .secondary : .primary,
                    model: model,
                    active: $active,
                    isDefault: step?.actions.contains(.retry) != true
                ) {
                    model.beginReconnectSigner(for: .keyPackage)
                }
            }
            if step?.actions.contains(.retry) == true {
                AccountSetupStepButton(titleKey: "Try Again", model: model, active: $active, isDefault: true) {
                    await model.retry(.keyPackage)
                }
            }
        }
    }
}

// MARK: - Follows

/// The follows step, which the coordinator normally settles on its own (see
/// `OnboardingCoordinator.automaticFollowsAction`). Shown only when that could not happen.
struct AccountSetupFollowsStep: View {
    @Environment(\.locale) private var locale
    let model: OnboardingCoordinator
    @State private var active: String?

    private var step: OnboardingStepStateFfi? {
        model.settledSnapshot?.steps.first { $0.step == .follows }
    }

    var body: some View {
        AccountSetupStepLayout(step: .follows) {
            AccountSetupCallout(
                titleKey: AccountSetupGuide.headingKey(.follows),
                symbol: "person.2",
                isLoading: model.isBusy
            ) {
                Text(L10n.string(AccountSetupGuide.descriptionKey(.follows), locale: locale))
                AccountSetupFindingLines(findings: step?.findings ?? [])
            }
            if let challenge = model.signerAuthChallenge {
                RemoteSignerAuthChallengeCard(
                    challenge: challenge,
                    hasAcknowledged: model.hasAcknowledgedSignerAuth,
                    onAcknowledge: { model.acknowledgeSignerAuthChallenge() },
                    onCancel: { model.cancelSignerAuthChallenge() }
                )
            }
            AccountSetupNoActionLines(step: .follows, snapshot: model.settledSnapshot)
            AccountSetupErrorLine(message: model.error)
        } actions: {
            if let step {
                if step.actions.contains(.reconnectSigner) {
                    AccountSetupStepButton(
                        titleKey: "Reconnect Signer",
                        tier: step.actions.contains(.retry) ? .secondary : .primary,
                        model: model,
                        active: $active,
                        isDefault: !step.actions.contains(.retry)
                    ) { model.beginReconnectSigner(for: .follows) }
                }
                if step.actions.contains(.retry) {
                    AccountSetupStepButton(titleKey: "Try Again", model: model, active: $active, isDefault: true) {
                        await model.retry(.follows)
                    }
                }
                if step.actions.contains(.continueWithout) {
                    AccountSetupStepButton(
                        titleKey: "Continue",
                        tier: step.actions.contains(.retry) ? .secondary : .primary,
                        model: model,
                        active: $active,
                        isDefault: !step.actions.contains(.retry)
                    ) { await model.skip(.follows) }
                }
                if step.actions.contains(.cancelRepair) {
                    AccountSetupStepButton(titleKey: "Back", tier: .secondary, model: model, active: $active) {
                        await model.cancelRepair()
                    }
                }
            }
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
