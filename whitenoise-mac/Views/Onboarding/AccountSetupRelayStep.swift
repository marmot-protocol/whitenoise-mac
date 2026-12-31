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
    @State private var showsIssues = false
    /// Asking before saving a proposal built on an inconclusive check.
    @State private var confirmsInconclusive = false

    private var defaultRelays: [String] {
        step == .inboxRelays ? MarmotClient.seedRelays : MarmotClient.accountRelays
    }

    private var isWorking: Bool { model.isBusy || active != nil }
    private var showSettledDetails: Bool { !isWorking || active == .approve || active == .useDefaults }

    var body: some View {
        // An issue list belongs to one checkpoint. Never put it over a signer prompt.
        content()
            .onChange(of: !isWorking && model.signerAuthChallenge == nil ? model.settledSnapshot : nil) {
                showsIssues = false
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
                issueWarning(issues.details, titleKey: context.statusTitleKey)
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
        .alert(L10n.string("Save Relays Anyway?", locale: locale), isPresented: $confirmsInconclusive) {
            Button(L10n.string("Save Anyway", locale: locale), role: .destructive) {
                start(.approve, plan: plan, confirmed: true)
            }
            Button(L10n.string("Cancel", locale: locale), role: .cancel) {}
        } message: {
            Text(
                L10n.string(
                    "White Noise couldn’t finish checking for newer relay settings. Saving now may replace settings you made elsewhere.",
                    locale: locale))
        }
    }

    private func issueWarning(_ issues: AccountSetupRelayPlan.Issues, titleKey: String) -> some View {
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
        .sheet(isPresented: $showsIssues) {
            issueSheet(issues, titleKey: titleKey)
                .environment(\.locale, locale)
        }
    }

    private func issueSheet(_ issues: AccountSetupRelayPlan.Issues, titleKey: String) -> some View {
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
                AccountSetupRelayIssues(issues: issues)
                messages(plan.messageKeys, signerReasonKey: plan.signerReasonKey)
                if let error = plan.error { Text(error) }
            }
        } else if let error = plan.error {
            AccountSetupCallout(titleKey: plan.errorTitleKey, symbol: "network", isError: true) {
                Text(error)
            }
        } else if plan.showsFailureNotice {
            AccountSetupCallout(titleKey: plan.statusTitleKey, symbol: "network", isError: true) {
                AccountSetupRelayIssues(issues: issues)
                if let hint = plan.checkHintKey { Text(L10n.string(hint, locale: locale)) }
            }
        }
    }

    private func start(_ action: AccountSetupRelayPlan.Action, plan: AccountSetupRelayPlan, confirmed: Bool = false) {
        guard !isWorking else { return }
        // Opening the alert is not a save. Only Save Anyway starts the confirmed operation.
        if action == .approve, plan.proposal?.inconclusive == true, !confirmed {
            confirmsInconclusive = true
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
        case .approve: await model.approveRepair(acceptingInconclusiveCheck: confirmed)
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

/// One issue appears in the step. The sheet uses the same rows for all issues, grouped by address.
private struct AccountSetupRelayIssues: View {
    @Environment(\.locale) private var locale
    let issues: AccountSetupRelayPlan.Issues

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
                    .foregroundStyle(Color(nsColor: .secondaryLabelColor))
                    .textSelection(.enabled)
            }
            VStack(alignment: .leading, spacing: 8) {
                ForEach(Array(group.reasons.enumerated()), id: \.offset) { _, key in
                    Text(L10n.string(key, locale: locale))
                        .foregroundStyle(Color(nsColor: .labelColor))
                }
            }
        }
        .fixedSize(horizontal: false, vertical: true)
    }
}

/// A relay step's buttons, stacked at the card's focused width: the alternatives first, and the
/// primary action — usually Use Default Relays — at the bottom, where the eye ends (M-108).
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
private struct AccountSetupRelayEditorPane: View {
    @Environment(\.locale) private var locale
    let model: OnboardingCoordinator
    let step: OnboardingStepFfi
    @Binding var draft: AccountSetupRelayDraft
    /// Back to the overview once the edited list has been proposed for review.
    let reviewed: () -> Void
    /// Cancel and Escape: back to the overview, asking first if the list was edited.
    let cancel: () -> Void
    @State private var problem: AccountSetupRelayDraft.Problem?
    @State private var active: String?

    var body: some View {
        AccountSetupStepLayout(step: step) {
            AccountSetupCallout(titleKey: "Choose Your Relay List", symbol: "network") {
                Text(
                    L10n.string(
                        step == .inboxRelays
                            ? "Inbox relays receive invitations to new chats and groups."
                            : "Add the relays you want to use. Keep at least one write relay so your profile can publish information.",
                        locale: locale
                    )
                )
                Text(
                    L10n.string(
                        step == .inboxRelays
                            ? "This replaces your message inbox relay list, including entries you leave out. Nothing is published until you review and approve it."
                            : "This will replace your public relay list, including entries you leave out. You’ll review the full list before anything is published.",
                        locale: locale
                    )
                )
            }

            AccountSetupRelayDraftEditor(
                draft: $draft,
                showsRoles: step != .inboxRelays,
                isEnabled: !model.isBusy && active == nil
            )
            .onChange(of: draft) { _, _ in problem = nil }

            AccountSetupErrorLine(message: problem.map { L10n.string($0.messageKey, locale: locale) } ?? model.error)
        } actions: {
            AccountSetupStepButton(titleKey: "Review Changes", model: model, active: $active, isDefault: true) {
                switch draft.selection(for: step) {
                case .failure(let found):
                    problem = found
                case .success(let selection):
                    await model.proposeRelays(step: step, read: selection.reads, write: selection.writes)
                    if model.error == nil { reviewed() }
                }
            }
            AccountSetupStepButton(
                titleKey: "Cancel", tier: .secondary, model: model, active: $active, isCancel: true
            ) {
                cancel()
            }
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
    @State private var searchError: String?
    @State private var active: String?

    private static let searchKey = "Search Relay"

    private var trimmedRelay: String {
        relay.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var body: some View {
        AccountSetupStepLayout(step: step) {
            AccountSetupCallout(
                titleKey: searchError == nil
                    ? "Search a Relay You’ve Used Before" : "Couldn’t Find Your Relay Settings",
                symbol: "magnifyingglass",
                isError: searchError != nil,
                isLoading: model.isBusy
            ) {
                if let searchError {
                    Text(searchError)
                } else {
                    Text(
                        L10n.string(
                            step == .relays
                                ? "Enter a relay address from another app where you use this profile. We’ll look there for your existing relay settings."
                                : "Choose a relay you’ve used with this profile. We’ll look there for your existing settings without publishing anything.",
                            locale: locale
                        )
                    )
                }
                Divider()
                Text(
                    L10n.string(
                        "Searching won’t publish changes to your profile or replace your relay list.", locale: locale
                    )
                )
            }

            WNInput(
                label: L10n.string("Relay URL", locale: locale),
                prompt: "wss://relay.example.com",
                text: $relay,
                isEnabled: !model.isBusy && active == nil,
                disablesAutocorrection: true,
                focusOnAppear: true
            )
            .tint(WNColor.textPrimary)
            .onChange(of: relay) { _, _ in searchError = nil }
            // Return in the field searches, as the Search Relay button does, under the same
            // conditions that enable it.
            .onSubmit(submitFromField)
        } actions: {
            AccountSetupStepButton(
                titleKey: Self.searchKey,
                model: model,
                active: $active,
                isEnabled: !trimmedRelay.isEmpty,
                isDefault: true
            ) {
                await search()
            }
            AccountSetupStepButton(
                titleKey: "Cancel", tier: .secondary, model: model, active: $active, isCancel: true
            ) {
                close()
            }
        }
    }

    private func submitFromField() {
        guard !trimmedRelay.isEmpty, !model.isBusy, active == nil else { return }
        active = Self.searchKey
        Task {
            await search()
            active = nil
        }
    }

    private func search() async {
        let trimmed = trimmedRelay
        guard RelayURLValidator.classify(trimmed).isAcceptable else {
            searchError = L10n.string("Enter a valid relay URL, like wss://relay.example.com.", locale: locale)
            return
        }
        await model.setDiscoveryRelays([trimmed])
        let status = model.settledSnapshot?.steps.first { $0.step == step }?.status
        if model.error == nil, status != .retryableFailure {
            close()
        } else {
            searchError =
                model.error
                ?? L10n.string("Couldn’t find your settings. Try another relay.", locale: locale)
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
                    VStack(alignment: .leading, spacing: 4) {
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

/// The relay list being edited: one address field per relay with its Read and Write uses, a
/// remove button, and Add Relay under them.
struct AccountSetupRelayDraftEditor: View {
    @Environment(\.locale) private var locale
    @Binding var draft: AccountSetupRelayDraft
    let showsRoles: Bool
    var isEnabled = true
    /// The field that takes the caret as the editor opens: the first one still empty, so opening
    /// the editor on an empty list starts typing without a click. Settled once, on appearance, so
    /// filling that field never hands focus on to the next empty one.
    @State private var initialFocusID: AccountSetupRelayDraft.Entry.ID?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            ForEach($draft.entries) { $entry in
                VStack(alignment: .leading, spacing: 6) {
                    HStack(alignment: .bottom, spacing: 8) {
                        WNInput(
                            label: L10n.string("Relay URL", locale: locale),
                            prompt: "wss://relay.example.com",
                            text: $entry.address,
                            isEnabled: isEnabled,
                            disablesAutocorrection: true,
                            focusOnAppear: entry.id == initialFocusID
                        )
                        .tint(WNColor.textPrimary)
                        Button {
                            draft.entries.removeAll { $0.id == entry.id }
                        } label: {
                            Image(systemName: "minus.circle")
                        }
                        .buttonStyle(.plain)
                        .foregroundStyle(Color(nsColor: .secondaryLabelColor))
                        .help(L10n.string("Remove", locale: locale))
                        .accessibilityLabel(L10n.string("Remove", locale: locale))
                        .disabled(draft.entries.count == 1)
                        .padding(.bottom, 10)
                    }
                    if showsRoles {
                        HStack(spacing: 16) {
                            WNToggle(L10n.string("Read", locale: locale), isOn: $entry.reads, presentation: .checkbox)
                            WNToggle(L10n.string("Write", locale: locale), isOn: $entry.writes, presentation: .checkbox)
                        }
                        .font(.subheadline)
                    }
                }
            }
            Button {
                draft.entries.append(AccountSetupRelayDraft.Entry())
            } label: {
                Label(L10n.string("Add Relay", locale: locale), systemImage: "plus")
            }
            .wnSecondaryButtonStyle()
            .controlSize(.regular)
            .disabled(draft.entries.count >= AccountSetupRelayDraft.selectionLimit)
        }
        .disabled(!isEnabled)
        .onAppear {
            initialFocusID = draft.entries.first { $0.normalizedAddress.isEmpty }?.id
        }
    }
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
