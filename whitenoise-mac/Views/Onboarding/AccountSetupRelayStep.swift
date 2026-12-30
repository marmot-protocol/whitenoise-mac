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
    @State private var active: String?
    /// Asking before saving a proposal built on an inconclusive check.
    @State private var confirmsInconclusive = false

    private var defaultRelays: [String] {
        step == .inboxRelays ? MarmotClient.seedRelays : MarmotClient.accountRelays
    }

    var body: some View {
        let plan = AccountSetupRelayPlan(snapshot: model.settledSnapshot, step: step)

        AccountSetupStepLayout(step: step) {
            AccountSetupCallout(
                titleKey: plan.statusTitleKey,
                symbol: "network",
                isError: plan.isInterrupted || model.error != nil,
                isLoading: model.isBusy && active == nil
            ) {
                ForEach(plan.messageKeys, id: \.self) { Text(L10n.string($0, locale: locale)) }
                if plan.proposal == nil, !AccountSetupFindingLines.problems(in: plan.listedFindings).isEmpty {
                    Divider()
                    AccountSetupFindingLines(findings: plan.listedFindings)
                }
            }

            if let list = plan.addressList(defaultRelays: defaultRelays, searchRelays: MarmotClient.seedRelays) {
                AccountSetupRelayAddressList(
                    headerKey: list.headerKey, entries: list.entries, isProposal: plan.proposal != nil
                )
            }

            if let challenge = model.signerAuthChallenge {
                RemoteSignerAuthChallengeCard(
                    challenge: challenge,
                    hasAcknowledged: model.hasAcknowledgedSignerAuth,
                    onAcknowledge: { model.acknowledgeSignerAuthChallenge() },
                    onCancel: { model.cancelSignerAuthChallenge() }
                )
            }

            AccountSetupNoActionLines(step: step, snapshot: model.settledSnapshot)
            AccountSetupErrorLine(message: model.error)
        } actions: {
            AccountSetupRelayActions(plan: plan, model: model, active: $active) { action in
                await perform(action, plan: plan)
            }
        }
        .alert(L10n.string("Save Relays Anyway?", locale: locale), isPresented: $confirmsInconclusive) {
            Button(L10n.string("Save Anyway", locale: locale), role: .destructive) {
                Task { await model.approveRepair(acceptingInconclusiveCheck: true) }
            }
            Button(L10n.string("Cancel", locale: locale), role: .cancel) {}
        } message: {
            Text(
                L10n.string(
                    "Some relays didn’t answer, so White Noise couldn’t check them for newer relay settings. Saving now may replace settings you made elsewhere.",
                    locale: locale))
        }
    }

    private func perform(_ action: AccountSetupRelayPlan.Action, plan: AccountSetupRelayPlan) async {
        switch action {
        case .approve:
            // MDK asks for an at-your-own-risk confirmation before a proposal built on an
            // inconclusive check is saved.
            if plan.proposal?.inconclusive == true {
                confirmsInconclusive = true
            } else {
                await model.approveRepair()
            }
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

/// A relay step's buttons, stacked at the card's focused width: the alternatives first, and the
/// primary action — usually Use Default Relays — at the bottom, where the eye ends (M-108).
struct AccountSetupRelayActions: View {
    let plan: AccountSetupRelayPlan
    let model: OnboardingCoordinator
    @Binding var active: String?
    let perform: (AccountSetupRelayPlan.Action) async -> Void

    var body: some View {
        AccountSetupRelaySecondaryButtons(
            plan: plan, actions: plan.secondaryActions, model: model, active: $active, perform: perform)
        if let primary = plan.primaryAction {
            AccountSetupStepButton(
                titleKey: plan.titleKey(primary, isPrimary: true), model: model, active: $active, isDefault: true
            ) {
                await perform(primary)
            }
        }
    }
}

/// The secondary buttons themselves, laid out by whatever contains them.
private struct AccountSetupRelaySecondaryButtons: View {
    let plan: AccountSetupRelayPlan
    let actions: [AccountSetupRelayPlan.Action]
    let model: OnboardingCoordinator
    @Binding var active: String?
    let perform: (AccountSetupRelayPlan.Action) async -> Void

    var body: some View {
        ForEach(actions, id: \.self) { action in
            AccountSetupStepButton(
                titleKey: plan.titleKey(action, isPrimary: false),
                tier: .secondary,
                model: model,
                active: $active
            ) { await perform(action) }
        }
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
    @State private var rowProblems: [UUID: AccountSetupRelayDraft.Problem] = [:]
    @State private var listProblem: AccountSetupRelayDraft.Problem?
    @State private var requestedReview = false

    var body: some View {
        ScrollViewReader { proxy in
            AccountSetupRelayForm(
                model: model, step: step, headingKey: step == .inboxRelays ? "Edit Inbox Relays" : "Edit Relays",
                titleKey: "Review Changes", progressKey: "Reviewing…",
                hasInput: { draft.hasAddress }, failureTitleKey: "Couldn’t Review Relay Changes",
                failure: requestedReview ? model.error : nil,
                revealFailure: { proxy.scrollTo(AccountSetupRelayFormTarget.submit, anchor: .bottom) },
                cancel: cancel, submit: { await review(using: proxy) }
            ) { idle in
                VStack(alignment: .leading, spacing: OnboardingLayout.actionSpacing) {
                    Text(
                        L10n.string(
                            step == .inboxRelays
                                ? "Inbox relays receive invitations to new chats and groups."
                                : "Choose at least one write relay so your profile can publish information.",
                            locale: locale))
                    Text(
                        L10n.string(
                            step == .inboxRelays
                                ? "Saving replaces your inbox relay list. Relays you leave out will be removed. Nothing is published until you review and approve the list."
                                : "Saving replaces your public relay list. Relays you leave out will be removed. Nothing is published until you review and approve the list.",
                            locale: locale))
                }
                .font(.body)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

                AccountSetupRelayDraftEditor(
                    draft: $draft, showsRoles: step != .inboxRelays, isEnabled: idle,
                    rowProblems: rowProblems, listProblem: listProblem
                )
                .onChange(of: draft, draftChanged)
            }
        }
    }

    private func draftChanged(from previous: AccountSetupRelayDraft, to current: AccountSetupRelayDraft) {
        if requestedReview || listProblem != nil, !current.hasSameRelays(as: previous) {
            requestedReview = false
            listProblem = nil
        }
        // Edits to another row or to Read/Write don't correct a bad URL.
        rowProblems = rowProblems.filter { id, issue in
            guard let row = current.entries.first(where: { $0.id == id }) else { return false }
            if issue == .invalidAddress {
                return previous.entries.first(where: { $0.id == id })?.address == row.address
            }
            return row.needsCorrection(for: issue)
        }
    }

    private func review(using proxy: ScrollViewProxy) async {
        switch draft.selection(for: step) {
        case .failure(let found):
            let rows = draft.entries.filter { $0.needsCorrection(for: found) }
            rowProblems = Dictionary(uniqueKeysWithValues: rows.map { ($0.id, found) })
            listProblem = rows.isEmpty ? found : nil
            // A long list can put the first field that needs attention well above the button.
            if let row = rows.first {
                proxy.scrollTo(row.id, anchor: .center)
            } else {
                proxy.scrollTo(AccountSetupRelayFormTarget.submit, anchor: .bottom)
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

            VStack(alignment: .leading, spacing: OnboardingLayout.actionSpacing) {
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
        let result = model.settledSnapshot?.steps.first { $0.step == step }
        let connectionFailed = result?.findings.contains { $0.issue == .unreachable || $0.issue == .timedOut } == true
        if model.error == nil, result?.status != .retryableFailure {
            close()
        } else if model.error == UserFacingError.message(for: MarmotKitError.TransportClosed)
            || (model.error == nil && connectionFailed)
        {
            // A thrown error only carries localized copy. Use findings for a returned failure,
            // never to override a more specific error with advice from an earlier snapshot.
            searchError = L10n.string("Please check your connection and try again.", locale: locale)
        } else {
            searchError =
                model.error
                ?? L10n.string(
                    "Try again or enter another relay address you’ve used with this profile.", locale: locale)
        }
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

    private var idle: Bool { !model.isBusy && active == nil }
    private var canSubmit: Bool { hasInput() && idle }

    var body: some View {
        let working = active == titleKey
        AccountSetupStepLayout {
            AccountSetupStepTitle(step: step, headingKey: headingKey)
        } content: {
            content(idle)
                .onSubmit(submitIfEnabled)
        } actions: {
            // Cancel can open a discard confirmation. Keep the notice in place behind it so
            // the form only scrolls when the failure appears after a review.
            if !model.isBusy, !working, let failure {
                AccountSetupCallout(titleKey: failureTitleKey, symbol: "network", isError: true) {
                    Text(failure)
                }
                .onAppear(perform: revealFailure)
            }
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
        active = titleKey
        Task {
            await submit()
            active = nil
        }
    }
}

/// A proposal shows every relay’s role before publication. Shared roles appear once in the
/// proposal heading; mixed roles appear beside their addresses.
struct AccountSetupRelayAddressList: View {
    @Environment(\.locale) private var locale
    let headerKey: String
    let entries: [AccountSetupRelayPlan.Entry]
    let isProposal: Bool

    var body: some View {
        let sharedRoleKey = AccountSetupRelayPlan.sharedRoleKey(entries)
        VStack(alignment: .leading, spacing: 6) {
            VStack(alignment: .leading, spacing: 2) {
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
                    VStack(alignment: .leading, spacing: 2) {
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
            .modifier(AccountSetupCardChrome(padding: 0))
        }
    }
}

private extension AccountSetupRelayDraft {
    var hasAddress: Bool { entries.contains { !$0.normalizedAddress.isEmpty } }
}

private extension AccountSetupRelayDraft.Entry {
    func needsCorrection(for problem: AccountSetupRelayDraft.Problem) -> Bool {
        guard !normalizedAddress.isEmpty else { return false }
        switch problem {
        case .invalidAddress: return !isValidAddress
        case .missingUse: return !reads && !writes
        case .empty, .noWriteRelay, .tooMany: return false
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
    var rowProblems: [UUID: AccountSetupRelayDraft.Problem] = [:]
    var listProblem: AccountSetupRelayDraft.Problem?
    /// The field that takes the caret as the editor opens: the first one still empty, so opening
    /// the editor on an empty list starts typing without a click. Settled once, on appearance, so
    /// filling that field never hands focus on to the next empty one.
    @State private var initialFocusID: AccountSetupRelayDraft.Entry.ID?

    var body: some View {
        let empty = !draft.hasAddress
        let addressRows = VStack(alignment: .leading, spacing: 24) {
            ForEach($draft.entries) { $entry in
                let rowProblem = rowProblems[entry.id]
                VStack(alignment: .leading, spacing: OnboardingLayout.actionSpacing) {
                    HStack(alignment: .bottom, spacing: OnboardingLayout.actionSpacing) {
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
                            let id = entry.id
                            draft.entries.removeAll { $0.id == id }
                        } label: {
                            Image(systemName: "trash").font(.title3)
                        }
                        .buttonBorderShape(.circle)
                        .onboardingActionTier(.secondary)
                        .wnButtonShape(.circle)
                        .frame(width: WNInputMetrics.singleLineHeight, height: WNInputMetrics.singleLineHeight)
                        .help(L10n.string("Remove", locale: locale))
                        .accessibilityLabel(L10n.string("Remove", locale: locale))
                        .disabled(draft.entries.count == 1)
                    }
                    // Keep messages and roles outside the row so the trash stays centred on the field.
                    if empty, entry.id == draft.entries.first?.id {
                        OnboardingMessageLine(
                            message: nil, hint: L10n.string("Enter at least one relay address.", locale: locale),
                            minimumHeight: 0
                        )
                        .padding(.leading, WNInputMetrics.horizontalPadding)
                    } else if let rowProblem, rowProblem == .invalidAddress {
                        AccountSetupErrorLine(message: L10n.string(rowProblem.messageKey, locale: locale))
                            .padding(.leading, WNInputMetrics.horizontalPadding)
                    }
                    if showsRoles {
                        HStack(spacing: OnboardingLayout.actionSpacing) {
                            WNToggle(L10n.string("Read", locale: locale), isOn: $entry.reads, presentation: .checkbox)
                            WNToggle(L10n.string("Write", locale: locale), isOn: $entry.writes, presentation: .checkbox)
                        }
                        .controlSize(.regular)
                        .padding(.leading, WNInputMetrics.horizontalPadding)
                        if let rowProblem, rowProblem == .missingUse {
                            AccountSetupErrorLine(message: L10n.string(rowProblem.messageKey, locale: locale))
                                .padding(.leading, WNInputMetrics.horizontalPadding)
                        }
                    }
                }
                .id(entry.id)
            }
        }

        VStack(alignment: .leading, spacing: OnboardingLayout.actionSpacing) {
            addressRows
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
                    draft.entries.append(AccountSetupRelayDraft.Entry())
                }
            }
        }
        .disabled(!isEnabled)
        .onAppear {
            initialFocusID = draft.entries.first { $0.normalizedAddress.isEmpty }?.id
        }
    }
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
            showsRoles: true, isEnabled: idle)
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
