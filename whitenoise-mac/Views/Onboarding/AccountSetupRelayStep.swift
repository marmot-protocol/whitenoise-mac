import MarmotKit
import SwiftUI

/// A relay step's screen — the relays step or the message inbox step. `whitenoise-ios`'s
/// `AccountSetupRelayStepView`: it says where the step stands, lists the addresses in play (a
/// proposal under review, the defaults, or the relays a search would look on), and offers what
/// MarmotKit allows — use the defaults, save or discard a proposal, edit the list, search another
/// relay for existing settings, or retry. iOS opens the editor and the search as sheets of their
/// own; here they replace the screen's column, with Cancel — or Escape — back to the overview. The
/// toolbar's Back and ⌘[ go back to the overview from there too. Every way out of the editor except
/// a successful Review Changes asks first when the list holds an address leaving would lose — one
/// typed there, or one of a proposal withdrawn to edit it; only from the overview do Back and ⌘[
/// leave the step.
struct AccountSetupRelayStep: View {
    @Environment(\.locale) private var locale
    let model: OnboardingCoordinator
    let step: OnboardingStepFfi

    enum Mode: Equatable { case overview, editing, searching }

    @State private var mode: Mode
    @State private var draft: AccountSetupRelayDraft
    /// What leaving the editor keeps, to tell a draft with something to lose from an untouched
    /// one: an empty list, since a proposal opened for editing has already been withdrawn and
    /// lives only in the draft.
    @State private var draftOrigin: AccountSetupRelayDraft
    /// Set while the Discard Changes confirmation is on screen.
    @State private var pendingDiscard: PendingDiscard?

    private struct PendingDiscard: Equatable {}

    /// `initialMode` opens the editor or the search directly, for a preview; the screen always
    /// starts on the overview.
    init(model: OnboardingCoordinator, step: OnboardingStepFfi, initialMode: Mode = .overview) {
        self.model = model
        self.step = step
        _mode = State(initialValue: initialMode)
        let draft =
            initialMode == .editing ? AccountSetupRelayDraft(proposal: nil, step: step) : AccountSetupRelayDraft()
        _draft = State(initialValue: draft)
        _draftOrigin = State(initialValue: draft)
    }

    private var exit: OnboardingExitControl {
        mode == .overview ? .backToSetup { model.endReview() } : .back(back)
    }

    var body: some View {
        Group {
            switch mode {
            case .overview:
                AccountSetupRelayOverview(model: model, step: step) { proposal in
                    draft = AccountSetupRelayDraft(proposal: proposal, step: step)
                    draftOrigin = AccountSetupRelayDraft(proposal: nil, step: step)
                    mode = .editing
                } search: {
                    mode = .searching
                }
            case .editing:
                AccountSetupRelayEditorPane(
                    model: model, step: step, draft: $draft, reviewed: { mode = .overview }, cancel: back)
            case .searching:
                AccountSetupRelaySearchPane(model: model, step: step) { mode = .overview }
            }
        }
        .accountSetupStepBack(exit, isEnabled: !model.isBusy)
        // Neither button answers Return, which must not discard; a SwiftUI alert would make one
        // of them the default.
        .noDefaultConfirmation(item: $pendingDiscard) { _ in
            NoDefaultConfirmationContent(
                title: L10n.string("Discard Changes?", locale: locale),
                message: L10n.string("Your changes to the relay list won’t be saved.", locale: locale),
                choices: [
                    NoDefaultConfirmationChoice(title: L10n.string("Discard", locale: locale)) {
                        guard mode == .editing, !model.isBusy else { return }
                        mode = .overview
                    }
                ],
                cancelTitle: L10n.string("Cancel", locale: locale)
            )
        }
        // The editor's way out is off while MarmotKit works, so the question it asked goes too.
        .onChange(of: mode == .editing && !model.isBusy) { _, canLeave in
            if !canLeave { pendingDiscard = nil }
        }
    }

    /// From the editor or the search back to the overview, asking first if the list was edited.
    private func back() {
        if mode == .editing, !draft.hasSameRelays(as: draftOrigin) {
            pendingDiscard = PendingDiscard()
        } else {
            mode = .overview
        }
    }
}

/// Where the relay step stands, the addresses in play, and the step's actions.
private struct AccountSetupRelayOverview: View {
    @Environment(\.locale) private var locale
    let model: OnboardingCoordinator
    let step: OnboardingStepFfi
    /// Opens the editor, seeded with the proposal that was withdrawn to edit it, if any.
    let edit: (OnboardingRepairProposalFfi?) -> Void
    let search: () -> Void
    @State private var active: AccountSetupRelayPlan.Action?
    /// A checkpoint can clear the error or retry context before the save finishes.
    /// Keep the starting presentation for findings and guidance only.
    @State private var defaultsContext: AccountSetupRelayPlan?
    /// Asking before saving a proposal built on an inconclusive check.
    @State private var pendingApproval: AccountSetupRelayPlan?

    private var defaultRelays: [String] {
        step == .inboxRelays ? MarmotClient.seedRelays : MarmotClient.accountRelays
    }

    private var isWorking: Bool { model.isBusy || active != nil }
    private var showSettledDetails: Bool { !isWorking || active == .approve || active == .useDefaults }

    var body: some View {
        // An issue list belongs to one checkpoint. Never put it over a signer prompt.
        content()
            .onChange(of: !isWorking && model.signerAuthChallenge == nil ? model.settledSnapshot : nil) {
                pendingApproval = nil
            }
    }

    @ViewBuilder
    private func content() -> some View {
        // The proposal and in-flight action survive approval. Only the signer owns controls
        // and progress until the challenge clears.
        if let challenge = model.signerAuthChallenge {
            AccountSetupSignerApproval(model: model, challenge: challenge)
        } else {
            overview(AccountSetupRelayPlan(model: model, step: step))
        }
    }

    private func overview(_ plan: AccountSetupRelayPlan) -> some View {
        let context = defaultsContext ?? plan
        let issues = context.issueLists
        // Keep a failed check below the defaults during a save and after refusal.
        // Signer and search reasons still lead into their recovery instructions.
        let belowDefaults = context.primaryAction == .useDefaults && context.signerReasonKey == nil
        // Saving defaults doesn't retry the check. Keep its notice in place if it only
        // reports the finding, so the button stays put while the save runs.
        let keepCheckNotice =
            active == .useDefaults && belowDefaults && issues.cause.count == 1
            && context.error == nil && context.checkHintKey == nil
        let showPlainCause =
            showSettledDetails && !context.isInterrupted && !keepCheckNotice && issues.cause.count > 0
            && (context.error != nil || active == .useDefaults)
        let showAdvisory =
            plan.primaryAction == .approve && plan.proposal?.inconclusive == true
            && (showSettledDetails || isWithdrawingProposal(in: plan))
        let cause = AccountSetupRelayIssues(issues: issues.cause)
        return AccountSetupStepLayout {
            AccountSetupStepTitle(step: step, headingKey: plan.headingKey(isBusy: model.isBusy, active: active))
        } content: {
            if showSettledDetails, issues.details.count > 1 {
                AccountSetupRelayWarning(issues: issues.details, titleKey: context.statusTitleKey, isWorking: isWorking)
            } else if showSettledDetails, issues.details.count == 1 {
                AccountSetupRelayIssues(issues: issues.details)
                    // The step column supplies 16 pt of the 24 pt gap before guidance.
                    .padding(.bottom, context.contextKeys.isEmpty ? 0 : 8)
            }
            if showPlainCause, !belowDefaults { cause }
            guidance(context)
            if let list = plan.addressList(defaultRelays: defaultRelays, searchRelays: MarmotClient.seedRelays) {
                AccountSetupRelayAddressList(
                    headerKey: list.headerKey, entries: list.entries, isProposal: plan.proposal != nil
                )
            }
            if showPlainCause, belowDefaults { cause }
            if showAdvisory {
                Text(L10n.string("The check was incomplete. Some relays may have newer settings.", locale: locale))
                    .font(.body)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if !isWorking {
                AccountSetupNoActionLines(step: step, snapshot: model.settledSnapshot)
            }
            if !isWorking || keepCheckNotice {
                failure(context, issues: issues.cause)
            }
        } actions: {
            if !model.isBusy || active != nil {
                AccountSetupRelayActions(plan: plan, model: model, active: active) { action in
                    start(action, plan: plan)
                }
            }
        }
        .noDefaultConfirmation(item: $pendingApproval) { reviewedPlan in
            NoDefaultConfirmationContent(
                title: L10n.string("Save Relays Anyway?", locale: locale),
                message: L10n.string(
                    "White Noise couldn’t finish checking for newer relay settings. Saving now may replace settings you made elsewhere.",
                    locale: locale
                ),
                choices: [
                    NoDefaultConfirmationChoice(title: L10n.string("Save Anyway", locale: locale)) {
                        start(.approve, plan: reviewedPlan, confirmed: true)
                    }
                ],
                cancelTitle: L10n.string("Cancel", locale: locale)
            )
        }
    }

    private func isWithdrawingProposal(in plan: AccountSetupRelayPlan) -> Bool {
        active == .discard || (active == .edit && plan.proposal != nil)
    }

    private func guidance(_ plan: AccountSetupRelayPlan) -> some View {
        Group {
            if model.isBusy, active == nil {
                HStack {
                    ProgressView().controlSize(.small)
                    Text(L10n.string(plan.progressKey(.retry), locale: locale))
                }
            } else if isWithdrawingProposal(in: plan) {
                Text(L10n.string("These changes haven’t been shared yet.", locale: locale))
            } else if !plan.isInterrupted || plan.offersNoAction {
                messages(isWorking ? plan.contextKeys : plan.messageKeys, signerReasonKey: plan.signerReasonKey)
            }
        }
        .font(.body)
        .foregroundStyle(.secondary)
        .fixedSize(horizontal: false, vertical: true)
    }

    private func messages(_ keys: [String], signerReasonKey: String?) -> some View {
        ForEach(keys, id: \.self) { key in
            let line = Text(L10n.string(key, locale: locale))
            if key == signerReasonKey {
                line.foregroundStyle(Color(nsColor: .labelColor))
            } else {
                line
            }
        }
    }

    @ViewBuilder
    private func failure(_ plan: AccountSetupRelayPlan, issues: AccountSetupRelayPlan.Issues) -> some View {
        if plan.isInterrupted && plan.showsFailureNotice {
            AccountSetupCallout(titleKey: plan.statusTitleKey, symbol: "network", isError: true) {
                AccountSetupRelayIssues(issues: issues, addressStyle: .primary)
                messages(plan.messageKeys, signerReasonKey: nil)
                if let error = plan.error { Text(error) }
            }
        } else if let error = plan.error {
            AccountSetupCallout(titleKey: plan.errorTitleKey, symbol: "network", isError: true) {
                Text(error)
            }
        } else if plan.showsFailureNotice {
            AccountSetupCallout(titleKey: plan.statusTitleKey, symbol: "network", isError: true) {
                AccountSetupRelayIssues(issues: issues, addressStyle: .primary)
                if let hint = plan.checkHintKey { Text(L10n.string(hint, locale: locale)) }
            }
        }
    }

    private func start(_ action: AccountSetupRelayPlan.Action, plan: AccountSetupRelayPlan, confirmed: Bool = false) {
        guard !isWorking else { return }
        // Opening the alert is not a save. Only Save Anyway starts the confirmed operation.
        if action == .approve, plan.proposal?.inconclusive == true, !confirmed {
            pendingApproval = plan
            return
        }
        active = action
        defaultsContext = action == .useDefaults ? plan : nil
        Task {
            defer {
                defaultsContext = nil
                active = nil
            }
            await perform(action, plan: plan, confirmed: confirmed)
        }
    }

    private func perform(_ action: AccountSetupRelayPlan.Action, plan: AccountSetupRelayPlan, confirmed: Bool) async {
        switch action {
        case .approve: await plan.approveIfCurrent(using: model, confirmed: confirmed)
        case .useDefaults: await model.useRecommendedRelays(step: step)
        case .retry: await model.retry(step)
        case .reconnectSigner: model.beginReconnectSigner(for: step)
        case .discard: await model.cancelRepair()
        case .searchDefaults: await model.searchDefaultRelays()
        case .discovery: search()
        case .edit:
            // Editing a proposal withdraws it first, keeping its addresses in the draft; nothing
            // is published until the edited list is reviewed and saved.
            if plan.proposal != nil {
                await model.cancelRepair()
                guard model.error == nil else { return }
            }
            edit(plan.proposal)
        }
    }
}

/// The same grouped details remain available when the only way out is Back to Setup.
struct AccountSetupRelayWarning: View {
    @Environment(\.locale) private var locale
    @Environment(\.setupStepFeedback) private var feedback
    @State private var showsIssues = false
    let issues: AccountSetupRelayPlan.Issues
    let titleKey: String
    let isWorking: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if let status = issues.publicationStatusKey {
                Text(L10n.string(status, locale: locale))
                    .font(.body)
                    .fixedSize(horizontal: false, vertical: true)
            }

            HStack(spacing: 8) {
                Image(systemName: "exclamationmark.triangle")
                    .font(.subheadline)
                    .accessibilityHidden(true)
                Text(L10n.plural("%lld relay issues", Int64(issues.count), locale: locale))
                    .font(.body)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)

                Button(L10n.string("Details…", locale: locale)) {
                    showsIssues = true
                }
                .wnSecondaryButtonStyle()
                .wnSettingsRowButton()
                .fixedSize()
                .disabled(isWorking)
            }
        }
        .onChange(of: isWorking ? nil : feedback?.snapshot) { showsIssues = false }
        .sheet(isPresented: $showsIssues) {
            issueSheet()
                .environment(\.locale, locale)
        }
    }

    private func issueSheet() -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(L10n.string(titleKey, locale: locale))
                .font(.title3.weight(.semibold))
                .accessibilityAddTraits(.isHeader)
                .padding([.horizontal, .top], OnboardingLayout.cardEdgeInset)

            FittedSheetScrollView(maximumHeight: OnboardingLayout.cardHeight / 2) {
                VStack(alignment: .leading, spacing: AccountSetupStepLayoutMetrics.sectionSpacing) {
                    AccountSetupRelayIssues(issues: issues)
                }
                .padding(OnboardingLayout.cardEdgeInset)
            }

            ReadOnlySheetFooter { showsIssues = false }
        }
        .frame(width: OnboardingLayout.contentWidth + 2 * OnboardingLayout.cardEdgeInset)
        .presentationSizing(.fitted)
        .onExitCommand { showsIssues = false }
    }
}

/// One issue appears in the step. The sheet uses the same rows for all issues, grouped by address.
struct AccountSetupRelayIssues: View {
    @Environment(\.locale) private var locale
    let issues: AccountSetupRelayPlan.Issues
    var addressStyle: HierarchicalShapeStyle = .secondary

    var body: some View {
        ForEach(issues.groups) { group in
            reasons(group)
        }
    }

    private func reasons(_ group: AccountSetupRelayPlan.Issues.Group) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            if let endpoint = group.endpoint {
                Text(verbatim: endpoint)
                    .font(issues.count > 1 ? .subheadline.weight(.semibold) : .caption)
                    .lineLimit(issues.count == 1 ? 1 : nil)
                    .truncationMode(.middle)
                    .foregroundStyle(addressStyle)
                    .textSelection(.enabled)
            }
            VStack(alignment: .leading, spacing: 8) {
                ForEach(Array(group.reasons.enumerated()), id: \.offset) { _, key in
                    Text(L10n.string(key, locale: locale))
                }
            }
        }
        .fixedSize(horizontal: false, vertical: true)
    }
}

/// A relay step's buttons, stacked at the card's focused width: the alternatives first, and the
/// primary action at the bottom (S08).
struct AccountSetupRelayActions: View {
    @Environment(\.locale) private var locale
    let plan: AccountSetupRelayPlan
    let model: OnboardingCoordinator
    let active: AccountSetupRelayPlan.Action?
    let perform: (AccountSetupRelayPlan.Action) -> Void

    private var canRun: Bool { !model.isBusy && active == nil }

    var body: some View {
        ForEach(plan.secondaryActions, id: \.self) { action in
            button(action, primary: false)
        }
        if let primary = plan.primaryAction {
            button(primary, primary: true)
        }
    }

    private func button(_ action: AccountSetupRelayPlan.Action, primary: Bool) -> some View {
        let loading = active == action
        let key = loading ? plan.progressKey(action) : plan.titleKey(action, isPrimary: primary)
        return OnboardingActionButton(
            title: L10n.string(key, locale: locale), tier: primary ? .primary : .secondary,
            isLoading: loading
        ) {
            guard canRun else { return }
            perform(action)
        }
        .disabled(!canRun)
        .keyboardShortcut(canRun && primary ? .defaultAction : nil)
    }
}

/// The relay list editor: Review Changes proposes the edited list, which the overview then shows
/// for approval.
struct AccountSetupRelayEditorPane: View {
    @Environment(\.locale) private var locale
    let model: OnboardingCoordinator
    let step: OnboardingStepFfi
    @Binding var draft: AccountSetupRelayDraft
    /// Back to the overview once the edited list has been proposed for review.
    let reviewed: () -> Void
    /// Cancel and Escape: back to the overview, asking first if the list was edited.
    let cancel: () -> Void
    @State private var rowProblems: [UUID: AccountSetupRelayDraft.Problem] = [:]
    @State private var listProblem: AccountSetupRelayDraft.Problem?
    @State private var requestedReview = false
    @State private var pendingFocusID: UUID?

    var body: some View {
        ScrollViewReader { proxy in
            AccountSetupRelayForm(
                model: model, step: step, headingKey: step == .inboxRelays ? "Edit Inbox Relays" : "Edit Relays",
                titleKey: "Review Changes", progressKey: "Reviewing…",
                hasInput: { draft.hasAddress }, failureTitleKey: "Couldn’t Review Relay Changes",
                failure: requestedReview ? model.error : nil,
                revealFailure: { proxy.scrollTo(AccountSetupRelayFormTarget.submit, anchor: .center) },
                cancel: cancel, submit: { await review(using: proxy) }
            ) { idle in
                if !draft.entries.isEmpty { editorGuidance() }

                AccountSetupRelayDraftEditor(
                    draft: $draft, showsRoles: step != .inboxRelays, pendingFocusID: $pendingFocusID,
                    isEnabled: idle,
                    rowProblems: rowProblems, listProblem: listProblem
                )
                .onChange(of: draft, draftChanged)
            }
        }
    }

    private func editorGuidance() -> some View {
        VStack(alignment: .leading, spacing: OnboardingLayout.actionSpacing) {
            if step == .inboxRelays {
                Text(L10n.string("Inbox relays receive invitations to new chats and groups.", locale: locale))
            } else {
                Text(L10n.string("To publish updates, select Write for at least one relay.", locale: locale))
            }
            Text(
                L10n.string(
                    step == .inboxRelays
                        ? "Saving replaces your inbox relay list. Relays you leave out will be removed. Nothing is published until you review and approve the list."
                        : "Saving replaces your public relay list. Relays you leave out will be removed. Review and approve to publish.",
                    locale: locale))
        }
        .font(.body)
        .foregroundStyle(.secondary)
        .fixedSize(horizontal: false, vertical: true)
    }

    private func draftChanged(from previous: AccountSetupRelayDraft, to current: AccountSetupRelayDraft) {
        if requestedReview || listProblem != nil, !current.hasSameRelays(as: previous) {
            requestedReview = false
            listProblem = nil
        }
        // Keep each error with its row until that issue is resolved or the row is removed.
        rowProblems = rowProblems.filter { id, issue in
            current.entries.first(where: { $0.id == id })?.problem(for: step) == issue
        }
    }

    private func review(using proxy: ScrollViewProxy) async {
        switch draft.selection(for: step) {
        case .failure(let found):
            // A missing role can precede a malformed URL. Reveal the first problem in screen order.
            let rows = draft.entries.compactMap { entry in
                entry.problem(for: step).map { (entry.id, $0) }
            }
            rowProblems = Dictionary(uniqueKeysWithValues: rows)
            listProblem = rows.isEmpty ? found : nil
            // A missing role needs a checkbox, not a text insertion point.
            pendingFocusID = rows.first.flatMap { id, issue in issue == .invalidAddress ? id : nil }
            if let (id, _) = rows.first {
                proxy.scrollTo(id, anchor: .center)
            } else {
                proxy.scrollTo(AccountSetupRelayFormTarget.submit, anchor: .center)
            }
        case .success(let selection):
            requestedReview = true
            await model.proposeRelays(step: step, read: selection.reads, write: selection.writes)
            if model.error == nil { reviewed() }
        }
    }
}

/// Searching one relay the user names for the profile's existing settings. Publishes nothing.
private struct AccountSetupRelaySearchPane: View {
    @Environment(\.locale) private var locale
    let model: OnboardingCoordinator
    let step: OnboardingStepFfi
    let close: () -> Void
    @State private var relay = ""
    @State private var invalidAddress = false
    @State private var searchError: String?

    private var trimmedRelay: String {
        relay.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var body: some View {
        let hasAddress = { !trimmedRelay.isEmpty }
        AccountSetupRelayForm(
            model: model, step: step, headingKey: step == .inboxRelays ? "Find My Inbox Relays" : "Find My Relays",
            titleKey: "Search Relay", progressKey: "Searching…",
            hasInput: hasAddress, failureTitleKey: "Relay Search Didn’t Finish",
            failure: searchError, cancel: close, submit: search
        ) { idle in
            VStack(alignment: .leading, spacing: OnboardingLayout.actionSpacing) {
                Text(
                    L10n.string(
                        step == .relays
                            ? "Enter a relay address from another app where you use this profile. We’ll look there for your existing relay settings."
                            : "Enter a relay address you’ve used with this profile. We’ll look there for your inbox relay list.",
                        locale: locale))
                Text(
                    L10n.string(
                        "Searching won’t publish changes to your profile or replace your relay list.", locale: locale))
            }
            .font(.body)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)

            VStack(alignment: .leading, spacing: WNInputMetrics.labelSpacing) {
                WNInput(
                    label: L10n.string("Relay URL", locale: locale),
                    prompt: "wss://relay.example.com",
                    text: $relay,
                    isEnabled: idle,
                    disablesAutocorrection: true,
                    focusOnAppear: true
                )
                .tint(WNColor.textPrimary)
                .onChange(of: relay) { _, _ in
                    invalidAddress = false
                    searchError = nil
                }
                if invalidAddress {
                    AccountSetupErrorLine(
                        message: L10n.string(AccountSetupRelayDraft.Problem.invalidAddress.messageKey, locale: locale)
                    )
                    .padding(.leading, WNInputMetrics.horizontalPadding)
                }
            }
        }
    }

    private func search() async {
        let trimmed = trimmedRelay
        guard RelayURLValidator.classify(trimmed).isAcceptable else {
            invalidAddress = true
            return
        }
        await model.setDiscoveryRelays([trimmed])
        // A thrown error leaves the last snapshot in place. Its findings belong to an earlier check.
        if let error = model.error {
            searchError =
                error == UserFacingError.message(for: MarmotKitError.TransportClosed)
                ? L10n.string("Please check your connection and try again.", locale: locale) : error
        } else if let result = model.settledSnapshot?.steps.first(where: { $0.step == step }),
            result.status == .retryableFailure
        {
            searchError = L10n.string(searchFailureKey(result.findings), locale: locale)
        } else {
            close()
        }
    }

    private func searchFailureKey(_ findings: [OnboardingFindingFfi]) -> String {
        // Only explain a lookup failure here. A problem with a published list or a previous
        // repair does not describe the search the user just made.
        let issues = findings.filter {
            ($0.context == .recordDiscovery || $0.context == .unknown)
                && $0.purpose != .eventPublication && $0.outcome != .success
        }.map(\.issue)
        if issues.contains(.rateLimited) {
            return "Too many requests. Try searching again in a moment."
        }
        if issues.contains(.authenticationRequired) {
            return "A relay requires authentication. Try a different relay address."
        }
        if issues.contains(.paymentRequired) {
            return "A relay requires payment. Try a different relay address."
        }
        if issues.contains(.accessRestricted) {
            return "A relay restricted access. Try a different relay address."
        }
        return "Try again or enter another relay address you’ve used with this profile."
    }
}

private enum AccountSetupRelayFormTarget: Hashable { case submit }

/// The URL field's Return and the primary button submit through the same guard. Keep the active
/// action's identity separate from its progress title so only the pressed button spins.
private struct AccountSetupRelayForm<Content: View>: View {
    @Environment(\.locale) private var locale
    let model: OnboardingCoordinator
    let step: OnboardingStepFfi
    let headingKey: String
    let titleKey: String
    let progressKey: String
    let hasInput: () -> Bool
    let failureTitleKey: String
    let failure: String?
    var revealFailure: (() -> Void)?
    let cancel: () -> Void
    let submit: () async -> Void
    @ViewBuilder var content: (Bool) -> Content
    @State private var active: String?
    @State private var retryFailure: String?

    private var idle: Bool { !model.isBusy && active == nil }
    private var canSubmit: Bool { hasInput() && idle }

    var body: some View {
        let working = active == titleKey
        AccountSetupStepLayout {
            AccountSetupStepTitle(step: step, headingKey: headingKey)
        } content: {
            VStack(alignment: .leading, spacing: 24) {
                content(idle)
                if let message = working ? retryFailure : failure {
                    let notice = AccountSetupCallout(titleKey: failureTitleKey, symbol: "network", isError: true) {
                        Text(message)
                    }
                    if working {
                        // Keep the previous notice's natural height so the pressed button stays put.
                        notice.hidden().allowsHitTesting(false).accessibilityHidden(true)
                    } else if !model.isBusy {
                        // Reveal even a repeated failure. Asking to discard keeps this notice mounted.
                        notice.onAppear(perform: revealFailure)
                    }
                }
            }
            .onSubmit(submitIfEnabled)
        } actions: {
            AccountSetupStepButton(
                titleKey: "Cancel", tier: .secondary, model: model, active: $active, isCancel: true
            ) {
                cancel()
            }
            OnboardingActionButton(
                title: L10n.string(working ? progressKey : titleKey, locale: locale),
                isLoading: working, action: submitIfEnabled
            )
            .disabled(!canSubmit)
            .keyboardShortcut(canSubmit ? .defaultAction : nil)
            .id(AccountSetupRelayFormTarget.submit)
        }
    }

    private func submitIfEnabled() {
        guard canSubmit else { return }
        retryFailure = failure
        active = titleKey
        Task {
            await submit()
            retryFailure = nil
            active = nil
        }
    }
}

/// A proposal shows every relay’s role before publication. Shared roles appear once in the
/// proposal heading; mixed roles appear beside their addresses.
struct AccountSetupRelayAddressList: View {
    @Environment(\.locale) private var locale
    @Environment(\.wnNoteFill) private var noteFill
    let headerKey: String
    let entries: [AccountSetupRelayPlan.Entry]
    let isProposal: Bool

    var body: some View {
        let sharedRoleKey = AccountSetupRelayPlan.sharedRoleKey(entries)
        VStack(alignment: .leading, spacing: OnboardingLayout.actionSpacing) {
            VStack(alignment: .leading, spacing: 4) {
                Text(L10n.string(headerKey, locale: locale))
                    .font(.subheadline.weight(.semibold))
                    .accessibilityAddTraits(.isHeader)
                if isProposal, let sharedRoleKey {
                    Text(L10n.string(sharedRoleKey, locale: locale))
                        .font(.caption)
                }
            }
            .foregroundStyle(Color(nsColor: .secondaryLabelColor))
            .padding(.leading, 12)
            VStack(alignment: .leading, spacing: 0) {
                ForEach(Array(entries.enumerated()), id: \.element.id) { index, entry in
                    // Inset at the leading edge only, as the checklist's are, under the addresses.
                    if index > 0 { Divider().padding(.leading, 12) }
                    VStack(alignment: .leading, spacing: 8) {
                        // The text face Settings → Relays lists addresses in, not a code face.
                        Text(verbatim: entry.address)
                            .font(.body)
                            .foregroundStyle(Color(nsColor: .labelColor))
                            .lineLimit(1)
                            .truncationMode(.middle)
                            .textSelection(.enabled)
                        if sharedRoleKey == nil, let roleKey = entry.roleKey {
                            Text(L10n.string(roleKey, locale: locale))
                                .font(.caption)
                                .foregroundStyle(Color(nsColor: .secondaryLabelColor))
                        }
                    }
                    // Each row carries the card's whole inset, so the top and bottom match the sides
                    // of a row instead of adding the card's own padding to it. At least a field's
                    // height, as System Settings' grouped rows are, so the list keeps the column's
                    // rhythm rather than packing its addresses tight.
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                    .frame(
                        maxWidth: .infinity, minHeight: WNInputMetrics.singleLineHeight,
                        alignment: .leading
                    )
                    .accessibilityElement(children: .combine)
                }
            }
            .background(noteFill, in: .rect(cornerRadius: WNInputMetrics.multilineCornerRadius, style: .continuous))
        }
    }
}

private extension AccountSetupRelayDraft {
    var hasAddress: Bool { entries.contains { !$0.normalizedAddress.isEmpty } }
}

private extension AccountSetupRelayDraft.Entry {
    func problem(for step: OnboardingStepFfi) -> AccountSetupRelayDraft.Problem? {
        guard !normalizedAddress.isEmpty else { return nil }
        if !isValidAddress { return .invalidAddress }
        if step != .inboxRelays, !reads, !writes { return .missingUse }
        return nil
    }
}

/// Add Relay opens a field and puts the caret there. Removing the last row leaves an empty draft.
struct AccountSetupRelayDraftEditor: View {
    @Environment(\.locale) private var locale
    @Binding var draft: AccountSetupRelayDraft
    let showsRoles: Bool
    @Binding var pendingFocusID: UUID?
    var isEnabled = true
    var rowProblems: [UUID: AccountSetupRelayDraft.Problem] = [:]
    var listProblem: AccountSetupRelayDraft.Problem?

    var body: some View {
        let needsAddress = !draft.hasAddress
        VStack(alignment: .leading, spacing: OnboardingLayout.actionSpacing) {
            if draft.entries.isEmpty {
                WNEmptyStateView(
                    title: L10n.string("No relays added", locale: locale),
                    description: L10n.string("Add a relay before continuing.", locale: locale),
                    systemImage: showsRoles ? "network" : "tray"
                )
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity)
            } else {
                VStack(alignment: .leading, spacing: WNInputMetrics.labelSpacing) {
                    Text(L10n.string("Relay URLs", locale: locale))
                        .font(.subheadline.weight(.semibold))
                        .padding(.leading, WNInputMetrics.horizontalPadding)
                    VStack(alignment: .leading, spacing: 16) {
                        ForEach($draft.entries) { $entry in
                            let id = entry.id
                            AccountSetupRelayDraftRow(
                                entry: $entry, pendingFocusID: $pendingFocusID, showsRoles: showsRoles,
                                showHint: needsAddress && id == draft.entries.first?.id, problem: rowProblems[id]
                            ) {
                                if pendingFocusID == id { pendingFocusID = nil }
                                draft.entries.removeAll { $0.id == id }
                            }
                            .id(id)
                        }
                    }
                }
            }
            if let listProblem {
                AccountSetupErrorLine(message: L10n.string(listProblem.messageKey, locale: locale))
                    .padding(.leading, WNInputMetrics.horizontalPadding)
            }
            if draft.entries.count >= AccountSetupRelayDraft.selectionLimit {
                Text(
                    String(
                        format: L10n.string("You can have up to %lld relays.", locale: locale),
                        locale: locale, Int64(AccountSetupRelayDraft.selectionLimit))
                )
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .padding(.leading, WNInputMetrics.horizontalPadding)
            } else {
                OnboardingActionButton(title: L10n.string("Add Relay", locale: locale), tier: .secondary) {
                    let entry = AccountSetupRelayDraft.Entry()
                    draft.entries.append(entry)
                    pendingFocusID = entry.id
                }
            }
        }
        .disabled(!isEnabled)
        .onChange(of: isEnabled) { _, enabled in
            if !enabled { pendingFocusID = nil }
        }
    }
}

/// The list shares a single label. Use the sign-in field's inline accessory layout so the
/// remove target has its own space even when the URL scrolls horizontally.
private struct AccountSetupRelayDraftRow: View {
    @Environment(\.locale) private var locale
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.wnButtonShape) private var buttonShape
    @Binding var entry: AccountSetupRelayDraft.Entry
    @Binding var pendingFocusID: UUID?
    let showsRoles: Bool
    let showHint: Bool
    let problem: AccountSetupRelayDraft.Problem?
    let remove: () -> Void
    @State private var hasShownRoles = false
    @FocusState private var isFocused: Bool

    var body: some View {
        let shape = WNButtonMetrics.backgroundShape(buttonShape, for: .large)
        let valid = entry.isValidAddress
        let removeColor = Color(nsColor: isEnabled ? .secondaryLabelColor : .disabledControlTextColor)
        VStack(alignment: .leading, spacing: 8) {
            VStack(alignment: .leading, spacing: WNInputMetrics.labelSpacing) {
                HStack(spacing: WNInputMetrics.accessorySpacing) {
                    TextField(text: $entry.address, prompt: Text(verbatim: "wss://relay.example.com")) {
                        Text(L10n.string("Relay URL", locale: locale))
                    }
                    .labelsHidden()
                    .textFieldStyle(.plain)
                    .font(.body)
                    .lineLimit(1)
                    .tint(WNColor.textPrimary)
                    .autocorrectionDisabled()
                    .focused($isFocused)
                    // The new field can join the window after the draft changes. As in WNInput,
                    // let AppKit take focus once the field is attached.
                    .background {
                        if isEnabled, let request = pendingFocusID, request == entry.id {
                            SearchFieldFirstResponderBridge(
                                wantsInitialFocus: false,
                                focusRequest: request,
                                onFocusRequestHandled: { handled in
                                    if pendingFocusID == handled { pendingFocusID = nil }
                                },
                                onEditingChanged: { editing in
                                    if editing { isFocused = true }
                                }
                            )
                        }
                    }
                    .accessibilityValue(Text(entry.address))

                    Button(action: remove) {
                        Image(systemName: "trash")
                            .font(.body)
                            .foregroundStyle(removeColor)
                            .frame(width: WNInputMetrics.singleLineHeight, height: WNInputMetrics.singleLineHeight)
                            .contentShape(.circle)
                    }
                    .buttonStyle(.borderless)
                    .controlSize(.regular)
                    .help(L10n.string("Remove", locale: locale))
                    .accessibilityLabel(L10n.string("Remove", locale: locale))
                }
                .padding(.leading, WNInputMetrics.horizontalPadding)
                .background { shape.fill(WNColor.fillSecondary) }
                .clipShape(shape)
                .wnInputFocusIndicator(shape, isFocused: isFocused)

                if showHint {
                    OnboardingMessageLine(
                        message: nil, hint: L10n.string("Enter at least one relay address.", locale: locale),
                        minimumHeight: 0
                    )
                    .padding(.leading, WNInputMetrics.horizontalPadding)
                } else if let problem, problem == .invalidAddress {
                    AccountSetupErrorLine(message: L10n.string(problem.messageKey, locale: locale))
                        .padding(.leading, WNInputMetrics.horizontalPadding)
                }
            }
            if showsRoles, valid || hasShownRoles {
                VStack(alignment: .leading, spacing: WNInputMetrics.labelSpacing) {
                    HStack(spacing: OnboardingLayout.actionSpacing) {
                        WNToggle(L10n.string("Read", locale: locale), isOn: $entry.reads, presentation: .checkbox)
                        WNToggle(L10n.string("Write", locale: locale), isOn: $entry.writes, presentation: .checkbox)
                    }
                    .controlSize(.regular)
                    .disabled(!valid)
                    if let problem, problem == .missingUse {
                        AccountSetupErrorLine(message: L10n.string(problem.messageKey, locale: locale))
                    }
                }
                .padding(.leading, WNInputMetrics.horizontalPadding)
                // Once revealed, keep the choices in place during edits, even through a typo.
                .onAppear { hasShownRoles = true }
            }
        }
    }
}

#Preview("Relay draft row") {
    @Previewable @State var entry = AccountSetupRelayDraft.Entry(address: "wss://relay.example.com")
    AccountSetupRelayDraftRow(
        entry: $entry, pendingFocusID: .constant(nil), showsRoles: true, showHint: false, problem: nil, remove: {}
    )
    .frame(width: OnboardingLayout.contentWidth)
}

#Preview("Relay form: review failed") {
    AccountSetupRelayForm(
        model: .preview(steps: []), step: .relays, headingKey: "Edit Relays",
        titleKey: "Review Changes", progressKey: "Reviewing…",
        hasInput: { true }, failureTitleKey: "Couldn’t Review Relay Changes",
        failure: L10n.string("Couldn’t reach your relays. Check your connection and try again."),
        cancel: {}, submit: {}
    ) { idle in
        AccountSetupRelayDraftEditor(
            draft: .constant(.init(entries: [.init(address: "wss://relay.example.com")])),
            showsRoles: true, pendingFocusID: .constant(nil), isEnabled: idle)
    }
    .onboardingPaneControls()
}

#Preview("Relays: use defaults") {
    let model = OnboardingCoordinator.preview(steps: [
        OnboardingStepStateFfi(
            step: .relays, status: .needsInput,
            findings: [.preview(issue: .missing, endpoint: nil)],
            actions: [.useRecommendedRelays, .editRelays, .editDiscoveryRelays, .retry], checkedAt: nil
        )
    ])
    AccountSetupStepScreen(model: model, step: .relays)
}

#Preview("Relays: issues by address") {
    let model = OnboardingCoordinator.preview(steps: [
        OnboardingStepStateFfi(
            step: .relays, status: .needsInput,
            findings: [
                .preview(issue: .noUsableRoute, endpoint: "wss://relay.example.org"),
                .preview(issue: .paymentRequired, endpoint: "wss://relay.example.org"),
                .preview(issue: .unreachable, endpoint: "wss://another.example.org"),
            ],
            actions: [.retry, .editRelays, .editDiscoveryRelays], checkedAt: nil
        )
    ])
    AccountSetupStepScreen(model: model, step: .relays)
}

#Preview("Blocked inbox relay issues") {
    let model = OnboardingCoordinator.preview(steps: [
        OnboardingStepStateFfi(
            step: .inboxRelays, status: .retryableFailure,
            findings: [
                .preview(issue: .unreachable, endpoint: "wss://relay.example.org"),
                .preview(issue: .rateLimited, endpoint: "wss://another.example.org"),
            ],
            actions: [], checkedAt: nil
        )
    ])
    AccountSetupStepScreen(model: model, step: .inboxRelays)
}

#Preview("Relays: review proposal") {
    let model = OnboardingCoordinator.preview(
        steps: [
            OnboardingStepStateFfi(
                step: .relays, status: .needsInput, findings: [],
                actions: [.approveRepair, .cancelRepair], checkedAt: nil
            )
        ],
        proposal: OnboardingRepairProposalFfi(
            step: .relays, revision: 1, previousEventId: nil,
            readRelays: ["wss://relay.example.com", "wss://read.example.com"],
            writeRelays: ["wss://relay.example.com"], profile: nil, follows: nil, relayRepair: nil
        )
    )
    AccountSetupStepScreen(model: model, step: .relays)
}

#Preview("Relays: edit") {
    let model = OnboardingCoordinator.preview(steps: [
        OnboardingStepStateFfi(
            step: .relays, status: .needsInput, findings: [],
            actions: [.editRelays, .editDiscoveryRelays], checkedAt: nil
        )
    ])
    AccountSetupRelayStep(model: model, step: .relays, initialMode: .editing)
        .frame(
            width: AccountSetupStepLayoutMetrics.previewSize.width,
            height: AccountSetupStepLayoutMetrics.previewSize.height
        )
        .background(Color(nsColor: .windowBackgroundColor))
        .controlSize(.large)
        .wnButtonShape(.capsule)
}

#Preview("Relays: search") {
    let model = OnboardingCoordinator.preview(steps: [
        OnboardingStepStateFfi(
            step: .inboxRelays, status: .retryableFailure, findings: [],
            actions: [.retry, .editDiscoveryRelays], checkedAt: nil
        )
    ])
    AccountSetupRelayStep(model: model, step: .inboxRelays, initialMode: .searching)
        .frame(
            width: AccountSetupStepLayoutMetrics.previewSize.width,
            height: AccountSetupStepLayoutMetrics.previewSize.height
        )
        .background(Color(nsColor: .windowBackgroundColor))
        .controlSize(.large)
        .wnButtonShape(.capsule)
}
