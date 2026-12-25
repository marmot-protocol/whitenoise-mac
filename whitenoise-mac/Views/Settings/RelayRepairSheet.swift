import MarmotKit
import SwiftUI

/// The fix MDK proposes for the inbox relays: what it removes and adds, and why. Nothing is published
/// until Apply Fix, and the sheet stays open until that has finished.
struct RelayRepairSheet: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.locale) private var locale
    let model: RelaySettingsViewModel
    let relayHealth: RelayHealthViewModel
    /// The fix on screen. It is replaced only after a failed attempt, never while someone reads it.
    @State private var repair: RelayRepairProposalFfi
    /// False once a failed attempt left no fix to try again.
    @State private var hasFix = true
    @State private var isApplying = false
    @State private var error: String?

    init(model: RelaySettingsViewModel, relayHealth: RelayHealthViewModel, repair: RelayRepairProposalFfi) {
        self.model = model
        self.relayHealth = relayHealth
        _repair = State(initialValue: repair)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 4) {
                Text(L10n.string("Suggested Relay Fix", locale: locale))
                    .font(.title3.weight(.semibold))
                    .foregroundStyle(WNColor.textPrimary)
                    .accessibilityAddTraits(.isHeader)
                Text(
                    L10n.string(
                        "Review the changes to your inbox relays. Nothing is published until you click Apply Fix.",
                        locale: locale)
                )
                .font(.subheadline)
                .foregroundStyle(WNColor.backgroundContentSecondary)
                .fixedSize(horizontal: false, vertical: true)
            }

            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    RelayRepairGroup(title: L10n.string("Will Be Removed", locale: locale), relays: repair.removing)
                    RelayRepairGroup(title: L10n.string("Will Be Added", locale: locale), relays: repair.adding)
                    RelayRepairGroup(title: L10n.string("Unchanged", locale: locale), relays: repair.retaining)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .scrollBounceBehavior(.basedOnSize)
            .frame(maxHeight: 320)

            SettingsErrorView(error: error)

            RelayRepairSheetFooter(
                canApply: canApply,
                isApplying: isApplying,
                onCancel: { dismiss() },
                onApply: apply
            )
        }
        .padding(20)
        .frame(minWidth: 440, idealWidth: 460)
        .fixedSize(horizontal: false, vertical: true)
        .interactiveDismissDisabled(isApplying)
    }

    private var canApply: Bool {
        hasFix && !isApplying && !model.isLoading && !model.isSaving && model.settings != nil
    }

    private func apply() {
        guard canApply else { return }
        error = nil
        isApplying = true
        Task {
            let isPublished = await model.applyRepair(repair) { error = $0.message }
            await relayHealth.refresh()
            guard !isPublished else { return dismiss() }
            // The lists or the relays may have changed since this fix was worked out, so the one MDK
            // proposes now has to be confirmed again.
            hasFix = relayHealth.inboxRepair != nil
            repair = relayHealth.inboxRepair ?? repair
            isApplying = false
        }
    }
}

/// The relays one part of the fix is about: each one's name, address and the reason.
private struct RelayRepairGroup: View {
    @Environment(\.locale) private var locale
    let title: String
    let relays: [RelayRepairEntryFfi]

    var body: some View {
        if !relays.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                Text(title)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(WNColor.textPrimary)
                    .accessibilityAddTraits(.isHeader)
                ForEach(relays, id: \.url) { relay in
                    VStack(alignment: .leading, spacing: 2) {
                        let name = RelayDisplayName.forRelay(relay.url)
                        Text(name)
                        // In full: this is what the reader confirms.
                        if name != relay.url {
                            Text(relay.url)
                                .font(.caption)
                                .foregroundStyle(WNColor.backgroundContentSecondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        if let reason = relay.reason {
                            Text(RelayWarningPresentation.reason(reason, locale: locale))
                                .font(.caption)
                                .foregroundStyle(WNColor.backgroundContentSecondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    .accessibilityElement(children: .combine)
                }
            }
        }
    }
}

private struct RelayRepairSheetFooter: View {
    @Environment(\.locale) private var locale
    let canApply: Bool
    let isApplying: Bool
    let onCancel: () -> Void
    let onApply: () -> Void

    var body: some View {
        HStack {
            Spacer()

            Button(role: .cancel, action: onCancel) {
                Text(L10n.string("Cancel", locale: locale)).frame(minWidth: 72)
            }
            .wnSecondaryButtonStyle()
            .keyboardShortcut(.cancelAction)
            // Closing mid-publication would leave the change running out of sight.
            .disabled(isApplying)

            Button(action: onApply) {
                // The same label width either way, so the button keeps its size while publishing.
                ZStack {
                    Text(L10n.string("Apply Fix", locale: locale)).opacity(isApplying ? 0 : 1)
                    if isApplying {
                        ProgressView().controlSize(.small)
                    }
                }
                .frame(minWidth: 72)
            }
            .accessibilityLabel(L10n.string("Apply Fix", locale: locale))
            .wnPrimaryButtonStyle()
            .keyboardShortcut(.defaultAction)
            .disabled(!canApply)
        }
        .wnButtonShape(.capsule)
        .buttonBorderShape(.capsule)
        .controlSize(.large)
    }
}

#Preview {
    RelayRepairSheet(
        model: .preview(),
        relayHealth: RelayHealthViewModel(accountRef: "preview", accountIdHex: "preview", runtime: nil),
        repair: RelayRepairProposalFfi(
            scope: .inboxOnly, mode: .applicable, proposalId: "preview", baseInboxEventId: nil,
            baseNip65EventId: nil, baseInboxCreatedAt: nil, baseNip65CreatedAt: nil, inboxChanges: [],
            nip65Changes: [],
            adding: [
                RelayRepairEntryFfi(
                    url: "wss://relay.eu.whitenoise.chat", roles: [.inbox], reason: .restoresMinimumRedundancy)
            ],
            removing: [
                RelayRepairEntryFfi(url: "wss://relay.example.com", roles: [.inbox], reason: .eventLimitTooSmall)
            ],
            retaining: [RelayRepairEntryFfi(url: "wss://inbox.example.com", roles: [.inbox], reason: nil)])
    )
}
