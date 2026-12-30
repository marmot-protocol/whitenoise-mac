import MarmotKit
import SwiftUI

/// The guided account setup that follows Sign In: MarmotKit's durable onboarding checkpoint as a
/// vertical checklist, on the same scaffold as the sign-in pane.
///
/// This is `whitenoise-ios`'s `AccountSetupView`: every step is a named row with its state, and
/// the one step that needs the user — the first unfinished one — is a row with a chevron that
/// opens that step's own screen, as does the pane's Review and Continue button. The screen takes
/// the card, as Sign In and Sign Up do, rather than opening as a sheet over it, and its card
/// header's Back keeps the way back to this checklist. Each screen offers what the step actually needs rather
/// than a bare retry: the profile step Sign Up's photo, name and description form; the relay steps
/// their defaults, an editor and a search; the single-device step its consent. See
/// `AccountSetupStepScreen`.
///
/// The snapshot is authoritative: every button runs an action the step advertises, and the pane
/// survives termination because no progress is held only in SwiftUI state. See
/// `AccountSetupGuide` for what is derived from it.
struct AccountSetupView: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let model: OnboardingCoordinator
    @State private var acknowledgesRecoveryRisk = false

    private var guide: AccountSetupGuide {
        AccountSetupGuide(
            snapshot: model.snapshot,
            recoveryRequired: model.recoveryRequired,
            acknowledgesSingleDeviceAutomatically: model.offersLinkingAfterSetup,
            isClosingSignIn: model.isClosingSignIn,
            hasFailure: model.visibleChecklistFailure != nil
        )
    }

    var body: some View {
        Group {
            if let step = model.reconnectingStep {
                OnboardingRemoteSignerReconnectView(coordinator: model, step: step)
            } else if let step = model.reviewingStep {
                AccountSetupStepScreen(model: model, step: step)
            } else {
                AccountSetupChecklistPane(
                    model: model, guide: guide, acknowledgesRecoveryRisk: $acknowledgesRecoveryRisk
                )
            }
        }
        .environment(\.isAccountSetupApproval, model.reconnectingStep == nil)
        .animation(reduceMotion ? nil : .smooth(duration: 0.2), value: model.reviewingStep)
        .animation(reduceMotion ? nil : .smooth(duration: 0.2), value: model.reconnectingStep)
        .accessibilityIdentifier("onboarding.account-setup")
    }
}

/// A signer request temporarily replaces the checklist and its actions on the same scaffold.
private struct AccountSetupChecklistPane: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.locale) private var locale
    let model: OnboardingCoordinator
    let guide: AccountSetupGuide
    @Binding var acknowledgesRecoveryRisk: Bool
    /// Set while the Cancel Sign-In confirmation is on screen.
    @State private var pendingCancel: PendingCancelSignIn?

    private struct PendingCancelSignIn: Equatable {}

    /// Hidden, not disabled, while a command runs or the cancellation finishes, since there is
    /// nothing for the control to do; and once setup is ready, where Open Chats is the only way on
    /// and cancelling would sign a finished profile back out.
    private var exit: OnboardingExitControl? {
        guard !model.isClosingSignIn, Self.canCancelSignIn(model) else { return nil }
        return .cancelSignIn { pendingCancel = PendingCancelSignIn() }
    }

    /// Read from the model rather than this view's `guide`, so the alert's button, which runs
    /// after the view was drawn, sees where setup stands now.
    private static func canCancelSignIn(_ model: OnboardingCoordinator) -> Bool {
        let guide = AccountSetupGuide(
            snapshot: model.snapshot,
            recoveryRequired: model.recoveryRequired,
            acknowledgesSingleDeviceAutomatically: model.offersLinkingAfterSetup
        )
        return model.canStartSessionCommand && guide.phase != .ready
    }

    var body: some View {
        let showsApprovalHeading = model.signerAuthChallenge != nil && !model.hasAcknowledgedSignerAuth
        OnboardingScaffold(
            exit: exit,
            maximumHeroToContentSpacing: showsApprovalHeading
                ? OnboardingLayout.heroMarkToTitleSpacing : OnboardingLayout.accountSetupHeroToContentSpacing,
            hero: {
                if model.signerAuthChallenge != nil {
                    OnboardingMarkHero(markWidth: OnboardingLayout.accountSetupMarkWidth)
                } else {
                    AccountSetupHeader(guide: guide)
                }
            },
            content: {
                if model.signerAuthChallenge == nil {
                    if guide.phase == .recovery {
                        AccountSetupRecoveryCard(
                            acknowledgesRisk: $acknowledgesRecoveryRisk,
                            isEnabled: !model.isBusy,
                            isExternalSigner: model.isExternalSigner
                        )
                    } else if !guide.steps.isEmpty {
                        AccountSetupChecklist(
                            guide: guide,
                            isEnabled: !model.isBusy,
                            review: { model.review($0) }
                        )
                    }
                }
            },
            actions: {
                if let challenge = model.signerAuthChallenge {
                    RemoteSignerAuthChallengeCard(
                        challenge: challenge,
                        hasAcknowledged: model.hasAcknowledgedSignerAuth,
                        onAcknowledge: { model.acknowledgeSignerAuthChallenge() },
                        onCancel: { model.cancelSignerAuthChallenge() }
                    )
                } else {
                    AccountSetupPaneActions(
                        guide: guide,
                        model: model,
                        acknowledgesRecoveryRisk: acknowledgesRecoveryRisk,
                        review: { model.review($0) }
                    )
                }
            }
        )
        .animation(reduceMotion ? nil : .smooth(duration: 0.2), value: guide)
        // Cancelling signs the profile out and drops the setup so far, so it asks first. Neither
        // button answers Return, which must not cancel; a SwiftUI alert would make one of them the
        // default.
        .noDefaultConfirmation(item: $pendingCancel) { _ in
            NoDefaultConfirmationContent(
                title: L10n.string("Cancel Sign-In?", locale: locale),
                message: L10n.string(
                    "This profile won’t be signed in on this Mac, and changes already made to it are kept.",
                    locale: locale
                ),
                choices: [
                    NoDefaultConfirmationChoice(title: L10n.string("Cancel Sign-In", locale: locale)) {
                        // Checked again where it runs: a checkpoint that arrives between the answer
                        // and this task (setup reaching ready, say) leaves nothing to cancel.
                        Task {
                            guard Self.canCancelSignIn(model) else { return }
                            await model.cancel()
                        }
                    }
                ],
                cancelTitle: L10n.string("Keep Setting Up", locale: locale)
            )
        }
        // Once there is nothing left to cancel (setup reached ready, a command started, or a
        // cancellation is already finishing), the question goes away with the header control
        // that asked it.
        .onChange(of: Self.canCancelSignIn(model)) { _, canCancel in
            if !canCancel { pendingCancel = nil }
        }
    }
}

// MARK: - Header

/// The pane's hero: the mark with the heading and its line under it, grouped and spaced as Sign
/// In's are, so the gap before the checklist is the wider one. Its own type rather than an
/// `OnboardingMarkHero` passed straight in, so its width and heading font are the setup's own.
private struct AccountSetupHeader: View {
    @Environment(\.locale) private var locale
    let guide: AccountSetupGuide

    var body: some View {
        OnboardingMarkHero(
            markWidth: OnboardingLayout.accountSetupMarkWidth,
            title: L10n.string(guide.titleKey, locale: locale),
            titleFont: OnboardingLayout.paneHeadingFont,
            subtitle: guide.subtitleKey.map { L10n.string($0, locale: locale) }
        )
        .frame(maxWidth: OnboardingLayout.contentWidth)
    }
}

// MARK: - Checklist

/// Every step, top to bottom, as a named row with its state — iOS's list, drawn free on the card
/// with no outline or dividers between rows (M-108). The step to review is the only row that is a
/// button, and its hover fill is the only shape drawn.
struct AccountSetupChecklist: View {
    @Environment(\.locale) private var locale
    let guide: AccountSetupGuide
    var isEnabled = true
    let review: (OnboardingStepFfi) -> Void

    var body: some View {
        VStack(spacing: 4) {
            ForEach(guide.steps, id: \.step) { step in
                if guide.reviewStep == step.step {
                    Button {
                        review(step.step)
                    } label: {
                        AccountSetupChecklistRow(step: step, isReviewable: true, state: guide.rowState(step))
                    }
                    .buttonStyle(.plain)
                    .disabled(!isEnabled)
                    .accessibilityHint(L10n.string("Show options for this check", locale: locale))
                } else {
                    AccountSetupChecklistRow(step: step, isReviewable: false, state: guide.rowState(step))
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct AccountSetupChecklistRow: View {
    @Environment(\.locale) private var locale
    // Keep the icon and title centered when an interrupted check loses its status line.
    @ScaledMetric(relativeTo: .headline) private var twoLineHeight: CGFloat = 32
    let step: OnboardingStepStateFfi
    let isReviewable: Bool
    let state: AccountSetupGuide.CheckState?
    @State private var isHovered = false

    var body: some View {
        HStack(spacing: 12) {
            AccountSetupCheckIcon(state: state ?? .pending)
                .frame(width: 24)
            VStack(alignment: .leading, spacing: 2) {
                Text(L10n.string(AccountSetupGuide.titleKey(step.step), locale: locale))
                    .font(.headline)
                    .foregroundStyle(Color(nsColor: .labelColor))
                if let state {
                    Text(L10n.string(state.subtitleKey, locale: locale))
                        .font(.subheadline)
                        .foregroundStyle(Color(nsColor: .secondaryLabelColor))
                }
            }
            Spacer(minLength: 0)
            if isReviewable {
                Image(systemName: "chevron.right")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(Color(nsColor: .tertiaryLabelColor))
                    .accessibilityHidden(true)
            }
        }
        .frame(minHeight: twoLineHeight)
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(
            isReviewable && isHovered ? WNColor.fillTertiaryHover : .clear,
            in: .rect(cornerRadius: 10, style: .continuous)
        )
        .contentShape(.rect)
        .onHover { hovering in
            isHovered = hovering
        }
        .accessibilityElement(children: .combine)
    }
}

struct AccountSetupCheckIcon: View {
    let state: AccountSetupGuide.CheckState

    var body: some View {
        Group {
            if state == .checking {
                ProgressView().controlSize(.small)
            } else {
                Image(systemName: state.symbol)
                    .font(.title3)
                    .foregroundStyle(color)
            }
        }
        .accessibilityHidden(true)
    }

    /// Monochrome, as every other state mark in the app: the symbol's shape tells the states
    /// apart, ink says done or waiting on the user, and only a step that blocks setup is red.
    private var color: Color {
        switch state {
        case .passed, .optionalReview, .acknowledgment: Color(nsColor: .labelColor)
        case .requiredFix: WNColor.intentionErrorContent
        case .pending, .checking, .skipped: Color(nsColor: .tertiaryLabelColor)
        }
    }
}

/// The card chrome the recovery card and a relay step's address list share: a
/// native content container using `controlBackgroundColor` and `separatorColor` so grouped items
/// read crisply on the window background in both Light and Dark mode. Status notices are not
/// cards; see `AccountSetupCallout`.
struct AccountSetupCardChrome: ViewModifier {
    var padding: CGFloat = 16

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: WNInputMetrics.multilineCornerRadius, style: .continuous)
        content
            .padding(padding)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color(nsColor: .controlBackgroundColor), in: shape)
            // A row's hover fill follows the card's corners instead of squaring them off.
            .clipShape(shape)
            .overlay(shape.strokeBorder(Color(nsColor: .separatorColor)))
    }
}

struct AccountSetupRecoveryCard: View {
    @Environment(\.locale) private var locale
    @Binding var acknowledgesRisk: Bool
    /// Off while the recovery runs, so the acknowledgment cannot be withdrawn under it.
    var isEnabled = true
    var isExternalSigner = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(
                L10n.string(
                    isExternalSigner
                        ? "Recovery signs this profile out and replaces its unreadable setup checkpoint. Only the latest recovery evidence is retained. It does not undo earlier relay publications. You will need to connect your remote signer again to start a new sign-in; no publication is approved by this action."
                        : "Recovery signs this profile out and replaces its unreadable setup checkpoint. Only the latest recovery evidence is retained. It does not undo earlier relay publications. You will need the private key to start a new sign-in; no publication is approved by this action.",
                    locale: locale
                )
            )
            .font(.subheadline)
            .foregroundStyle(Color(nsColor: .secondaryLabelColor))
            .fixedSize(horizontal: false, vertical: true)
            WNToggle(isOn: $acknowledgesRisk, presentation: .checkbox) {
                Text(L10n.string("Recover Sign-In Setup?", locale: locale))
                    .font(.headline)
                    .foregroundStyle(Color(nsColor: .labelColor))
            }
            .disabled(!isEnabled)
        }
        .modifier(AccountSetupCardChrome())
    }
}

// MARK: - Actions

/// The pane's one button, as on iOS: Review and Continue while a step needs the user, Open Chats
/// once setup is done, Try Again after the checkpoint stopped answering. During checks the
/// button keeps its label and shows a spinner only when the active row has none.
///
/// Return presses it while it is enabled, except for Recover Sign-In Setup: that signs the
/// profile out, so it takes a deliberate click.
private struct AccountSetupPaneActions: View {
    @Environment(\.locale) private var locale
    let guide: AccountSetupGuide
    let model: OnboardingCoordinator
    let acknowledgesRecoveryRisk: Bool
    let review: (OnboardingStepFfi) -> Void

    var body: some View {
        if let failure = model.visibleChecklistFailure {
            HStack(alignment: .firstTextBaseline, spacing: OnboardingLayout.actionSpacing) {
                Image(systemName: "exclamationmark.circle")
                    .font(.title3)
                    .foregroundStyle(WNCalloutIntent.error.accent)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 4) {
                    if failure.isCancellation {
                        Text(L10n.string("Couldn’t Cancel Sign-In", locale: locale))
                            .font(.headline)
                            .foregroundStyle(WNCalloutIntent.error.accent)
                    }
                    Text(failure.message)
                        .foregroundStyle(WNColor.textPrimary.opacity(0.85))
                }
                .fixedSize(horizontal: false, vertical: true)
            }
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                WNCalloutIntent.error.background,
                in: .rect(cornerRadius: WNInputMetrics.multilineCornerRadius, style: .continuous)
            )
            .accessibilityElement(children: .combine)
        }
        if guide.phase == .recovery {
            OnboardingActionButton(
                title: L10n.string("Recover Sign-In Setup", locale: locale),
                isLoading: model.isBusy
            ) {
                Task { await model.recover(acknowledgeLatestOnlyEvidence: true) }
            }
            .disabled(!acknowledgesRecoveryRisk || model.isBusy)
        } else if guide.phase == .ready {
            OnboardingActionButton(
                title: L10n.string(model.hasConfirmedOpenChats ? "Opening Chats…" : "Open Chats", locale: locale),
                isLoading: model.hasConfirmedOpenChats
            ) {
                model.openChats()
            }
            .disabled(model.hasConfirmedOpenChats)
            .keyboardShortcut(model.hasConfirmedOpenChats ? nil : .defaultAction)
            .accessibilityIdentifier("onboarding.open-chats")
        } else if let step = guide.reviewStep {
            OnboardingActionButton(title: L10n.string("Review and Continue", locale: locale)) {
                review(step)
            }
            .disabled(model.isBusy)
            .keyboardShortcut(model.isBusy ? nil : .defaultAction)
            .accessibilityIdentifier("onboarding.review-step")
        } else if guide.phase == .stopped {
            OnboardingActionButton(title: L10n.string("Try Again", locale: locale)) {
                model.start()
            }
            .disabled(model.isBusy)
            .keyboardShortcut(model.isBusy ? nil : .defaultAction)
        } else {
            OnboardingActionButton(
                title: L10n.string(guide.phase == .cancelling ? "Closing Sign-In…" : "Checking…", locale: locale),
                isLoading: guide.checkingStep == nil
            ) {}
            .disabled(true)
        }
    }
}

#Preview("Needs attention") {
    let snapshot = OnboardingSnapshotFfi(
        accountIdHex: "preview",
        recoveryEpoch: nil,
        revision: 1,
        ready: false,
        steps: [
            OnboardingStepStateFfi(step: .profile, status: .passed, findings: [], actions: [], checkedAt: nil),
            OnboardingStepStateFfi(step: .follows, status: .skipped, findings: [], actions: [], checkedAt: nil),
            OnboardingStepStateFfi(
                step: .relays,
                status: .retryableFailure,
                findings: [.preview(issue: .unreachable, endpoint: "wss://relay.example.com")],
                actions: [.retry, .useRecommendedRelays, .editDiscoveryRelays],
                checkedAt: nil
            ),
            OnboardingStepStateFfi(step: .inboxRelays, status: .checking, findings: [], actions: [], checkedAt: nil),
            OnboardingStepStateFfi(step: .singleDevice, status: .pending, findings: [], actions: [], checkedAt: nil),
            OnboardingStepStateFfi(step: .keyPackage, status: .pending, findings: [], actions: [], checkedAt: nil),
        ],
        proposal: nil,
        singleDeviceNotice: nil,
        cancellationPending: false
    )
    let guide = AccountSetupGuide(snapshot: snapshot, recoveryRequired: false)
    VStack(spacing: 16) {
        AccountSetupHeader(guide: guide)
        AccountSetupChecklist(guide: guide, review: { _ in })
    }
    .padding(40)
    .frame(width: 440)
}

#Preview("Recovery") {
    AccountSetupRecoveryCard(acknowledgesRisk: .constant(false))
        .padding(40)
        .frame(width: 440)
}
