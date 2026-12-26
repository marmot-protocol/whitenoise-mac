import MarmotKit
import SwiftUI

/// The fix MDK proposes for the inbox relays, for the reader to confirm: every relay it removes, adds
/// and keeps, with its address in full. Stays open until the fix is published, so a failure shows here.
struct RelayRepairSheet: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.locale) private var locale
    let model: RelaySettingsViewModel
    let relayHealth: RelayHealthViewModel
    /// Replaced only after a failed attempt, never while someone reads it. Nil when none is left to try.
    @State private var repair: RelayRepairProposalFfi?
    /// Remains true through dismissal after a successful publication.
    @State private var isSaving = false
    @State private var error: String?

    init(model: RelaySettingsViewModel, relayHealth: RelayHealthViewModel, repair: RelayRepairProposalFfi?) {
        self.model = model
        self.relayHealth = relayHealth
        _repair = State(initialValue: repair)
    }

    private var canSave: Bool {
        !isSaving && !model.isLoading && !model.isSaving
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(L10n.string("Proposed Inbox Relays", locale: locale))
                .font(.title3.weight(.semibold))
                .foregroundStyle(WNColor.textPrimary)
                .accessibilityAddTraits(.isHeader)

            FittedSheetScrollView(maximumHeight: 320) {
                if let repair {
                    VStack(alignment: .leading, spacing: 16) {
                        RelayRepairGroup(title: L10n.string("Remove", locale: locale), relays: repair.removing)
                        RelayRepairGroup(title: L10n.string("Add", locale: locale), relays: repair.adding)
                        RelayRepairGroup(title: L10n.string("Keep", locale: locale), relays: repair.retaining)
                    }
                }
            }

            SettingsErrorView(error: error)

            HStack {
                Spacer()

                Button(role: .cancel) {
                    dismiss()
                } label: {
                    Text(L10n.string(repair == nil ? "Done" : "Cancel", locale: locale)).frame(minWidth: 72)
                }
                .wnSecondaryButtonStyle()
                .keyboardShortcut(.cancelAction)
                // Closing mid-publication would leave the change running out of sight.
                .disabled(isSaving)

                if let repair {
                    Button {
                        save(repair)
                    } label: {
                        // The same label width either way, so the button keeps its size while publishing.
                        ZStack {
                            Text(L10n.string("Save", locale: locale)).opacity(isSaving ? 0 : 1)
                            if isSaving {
                                ProgressView().controlSize(.small)
                            }
                        }
                        .frame(minWidth: 72)
                    }
                    .accessibilityLabel(L10n.string("Save", locale: locale))
                    .wnPrimaryButtonStyle()
                    .keyboardShortcut(.defaultAction)
                    .disabled(!canSave)
                }
            }
            .wnSheetFooterButtons()
        }
        .padding(20)
        .frame(width: 460)
        .presentationSizing(.fitted)
        .interactiveDismissDisabled(isSaving)
    }

    private func save(_ repair: RelayRepairProposalFfi) {
        guard canSave else { return }
        error = nil
        isSaving = true
        Task {
            let failure = await model.applyRepair(repair)
            await relayHealth.refresh()
            guard let failure else { return dismiss() }
            error = failure.message
            // The lists or the relays may have changed since, so what MDK proposes now is confirmed anew.
            // Without the lists nothing can be saved: the page behind this sheet offers to read them again.
            self.repair = model.settings == nil ? nil : relayHealth.inboxRepair
            isSaving = false
        }
    }
}

/// The relays one part of the fix is about, each with the reason for the change.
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
                        Text(relay.url)
                        if let reason = relay.reason {
                            Text(RelayWarningPresentation.reason(reason, locale: locale))
                                .font(.caption)
                                .foregroundStyle(WNColor.backgroundContentSecondary)
                        }
                    }
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityElement(children: .combine)
                }
            }
        }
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
                RelayRepairEntryFfi(url: "wss://new.example.com", roles: [.inbox], reason: .restoresMinimumRedundancy)
            ],
            removing: [
                RelayRepairEntryFfi(url: "wss://small.example.com", roles: [.inbox], reason: .eventLimitTooSmall)
            ],
            retaining: [RelayRepairEntryFfi(url: "wss://kept.example.com", roles: [.inbox], reason: nil)])
    )
}
