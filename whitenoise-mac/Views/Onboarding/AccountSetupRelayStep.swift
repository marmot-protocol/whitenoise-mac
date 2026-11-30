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
                AccountSetupRelayAddressList(headerKey: list.headerKey, entries: list.entries)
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

/// A relay step's buttons: its primary action, the only full-width one, then the secondary ones
/// under it — two alternatives side by side at equal widths when both titles fit, stacked when
/// they do not or when there are more of them.
struct AccountSetupRelayActions: View {
    let plan: AccountSetupRelayPlan
    let model: OnboardingCoordinator
    @Binding var active: String?
    let perform: (AccountSetupRelayPlan.Action) async -> Void

    var body: some View {
        if let primary = plan.primaryAction {
            AccountSetupStepButton(
                titleKey: plan.titleKey(primary, isPrimary: true), model: model, active: $active, isDefault: true
            ) {
                await perform(primary)
            }
        }
        let secondaries = plan.secondaryActions
        if secondaries.count == 2 {
            ViewThatFits(in: .horizontal) {
                AccountSetupEqualWidthRow(spacing: OnboardingLayout.actionSpacing) {
                    AccountSetupRelaySecondaryButtons(
                        plan: plan, actions: secondaries, model: model, active: $active, perform: perform)
                }
                VStack(spacing: OnboardingLayout.actionSpacing) {
                    AccountSetupRelaySecondaryButtons(
                        plan: plan, actions: secondaries, model: model, active: $active, perform: perform)
                }
            }
        } else {
            AccountSetupRelaySecondaryButtons(
                plan: plan, actions: secondaries, model: model, active: $active, perform: perform)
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

/// Lays its subviews out in one row of equal widths. Its ideal width is that of the widest subview
/// times their number, so `ViewThatFits` picks the row only when every title fits at that width.
struct AccountSetupEqualWidthRow: Layout {
    var spacing: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard !subviews.isEmpty else { return .zero }
        let gaps = spacing * CGFloat(subviews.count - 1)
        let ideal = subviews.map { $0.sizeThatFits(.unspecified) }
        let width = proposal.width ?? (ideal.map(\.width).max() ?? 0) * CGFloat(subviews.count) + gaps
        let column = max(0, (width - gaps) / CGFloat(subviews.count))
        let height = subviews.map { $0.sizeThatFits(ProposedViewSize(width: column, height: nil)).height }.max() ?? 0
        return CGSize(width: width, height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard !subviews.isEmpty else { return }
        let gaps = spacing * CGFloat(subviews.count - 1)
        let column = max(0, (bounds.width - gaps) / CGFloat(subviews.count))
        for (index, subview) in subviews.enumerated() {
            subview.place(
                at: CGPoint(x: bounds.minX + CGFloat(index) * (column + spacing), y: bounds.minY),
                proposal: ProposedViewSize(width: column, height: bounds.height)
            )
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

/// A heading over the addresses a relay step shows, each with the uses it would have — said once
/// beside the heading when every address has the same ones.
struct AccountSetupRelayAddressList: View {
    @Environment(\.locale) private var locale
    let headerKey: String
    let entries: [AccountSetupRelayPlan.Entry]

    var body: some View {
        let sharedRoleKey = AccountSetupRelayPlan.sharedRoleKey(entries)
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline) {
                Text(L10n.string(headerKey, locale: locale))
                    .font(.subheadline.weight(.semibold))
                    .accessibilityAddTraits(.isHeader)
                Spacer(minLength: 8)
                if let sharedRoleKey {
                    Text(L10n.string(sharedRoleKey, locale: locale))
                        .font(.subheadline)
                }
            }
            .foregroundStyle(Color(nsColor: .secondaryLabelColor))
            VStack(alignment: .leading, spacing: 0) {
                ForEach(Array(entries.enumerated()), id: \.element.id) { index, entry in
                    // Inset at the leading edge only, as the checklist's are, under the addresses.
                    if index > 0 { Divider().padding(.leading, 12) }
                    VStack(alignment: .leading, spacing: 2) {
                        Text(verbatim: entry.address)
                            .font(.callout.monospaced())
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
                    // of a row instead of adding the card's own padding to it.
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .accessibilityElement(children: .combine)
                }
            }
            .modifier(AccountSetupCardChrome(padding: 0))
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
