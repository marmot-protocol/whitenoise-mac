//
//  AddRelaySheet.swift
//  whitenoise-mac
//
//  Adding a relay: a URL, what the account should use it for, and one press that publishes both.
//
//  `wn-ios-prototype`'s `AddRelaySheet`, kept whole: "a URL field, the helper ... and a `Use For`
//  selection. Every new relay role starts selected. Add remains system-disabled for a duplicate,
//  malformed, or empty URL and for an empty role selection." Add applies immediately — nothing is
//  staged, which is why this sheet has no Save of its own and closes on the press.
//
//  The one difference is the rule the helper states. The prototype accepts `wss://` only; this app
//  also accepts cleartext `ws://` on a loopback host so a local development relay is usable, and
//  says so — `RelayURLValidator` is the authority, and the helper is its sentence.
//

import SwiftUI

struct AddRelaySheet: View {
    let model: RelaySettingsViewModel
    @Environment(\.dismiss) private var dismiss

    @State private var relayURL = ""
    /// "Every new relay role starts selected."
    @State private var selectedRoles = Set(RelayRole.allCases)

    /// The URL as it would be stored: trimmed, with any trailing slash dropped.
    private var normalizedURL: String {
        RelayURLValidator.normalized(relayURL)
    }

    private var isDuplicate: Bool {
        let key = RelayURLValidator.identity(normalizedURL)
        guard !key.isEmpty else { return false }
        return model.endpoints.contains { $0.id == key }
    }

    /// Malformed only once something has been typed, so an untouched field is not scolded.
    private var isMalformed: Bool {
        !normalizedURL.isEmpty && !RelayURLValidator.isAcceptable(normalizedURL)
    }

    private var canAdd: Bool {
        !normalizedURL.isEmpty
            && !isMalformed
            && !isDuplicate
            && !selectedRoles.isEmpty
            && !model.isSaving
    }

    var body: some View {
        VStack(spacing: 0) {
            AddRelaySheetHeader()
            Divider()
            AddRelaySheetForm(
                relayURL: $relayURL,
                selectedRoles: $selectedRoles,
                validationError: validationError,
                onSubmit: add
            )
            Divider()
            AddRelaySheetFooter(
                canAdd: canAdd,
                onCancel: { dismiss() },
                onAdd: add
            )
        }
        // One short-editor column that sizes to its content (M-31). The validation line replaces
        // the helper line under the field, so the sheet grows by at most a line when it wraps.
        .frame(minWidth: 440, idealWidth: 460)
        .fixedSize(horizontal: false, vertical: true)
    }

    private var validationError: String? {
        if isDuplicate {
            return L10n.string("This account already uses this relay.")
        }
        if isMalformed {
            return L10n.string("Relay URLs must use wss:// (cleartext ws:// is allowed only for localhost).")
        }
        return nil
    }

    private func add() {
        guard canAdd else { return }
        let relay = normalizedURL
        let roles = selectedRoles
        dismiss()
        Task { await model.addRelay(relay, roles: roles) }
    }
}

private struct AddRelaySheetHeader: View {
    var body: some View {
        HStack {
            Text(L10n.string("Add Relay"))
                .font(.title3.weight(.semibold))
                .foregroundStyle(WNColor.textPrimary)
                .accessibilityAddTraits(.isHeader)
            Spacer()
        }
        .padding(.horizontal, 20)
        .padding(.top, 16)
        .padding(.bottom, 12)
    }
}

private struct AddRelaySheetForm: View {
    @Binding var relayURL: String
    @Binding var selectedRoles: Set<RelayRole>
    let validationError: String?
    let onSubmit: () -> Void

    var body: some View {
        Form {
            SettingsSection(
                title: L10n.string("Relay URL"),
                footer: validationError == nil ? L10n.string("Enter a relay URL beginning with wss://.") : nil
            ) {
                TextField(
                    L10n.string("Relay URL"),
                    text: $relayURL,
                    prompt: Text(L10n.string("wss://relay.example.com"))
                )
                .labelsHidden()
                .textFieldStyle(.roundedBorder)
                // Not focused when the sheet opens (M-31); Tab reaches it first.
                .onSubmit(onSubmit)

                if let validationError {
                    Text(validationError)
                        .font(.caption)
                        .foregroundStyle(WNColor.intentionErrorContent)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            // The same `Use for` section `RelayDetailSettingsView` draws, so the choice made here
            // and the choice edited later are visibly the same choice: one switch per role, each
            // explained in its subtitle, no glyphs (M-33).
            SettingsSection(title: L10n.string("Use for")) {
                ForEach(RelayRole.allCases) { role in
                    WNToggle(
                        isOn: Binding(
                            get: { selectedRoles.contains(role) },
                            set: { isSelected in
                                if isSelected {
                                    selectedRoles.insert(role)
                                } else {
                                    selectedRoles.remove(role)
                                }
                            }
                        )
                    ) {
                        SettingsToggleLabel(title: role.label, subtitle: role.explanation)
                    }
                }
            }
        }
        .formStyle(.grouped)
        .scrollContentBackground(.hidden)
        .scrollDisabled(true)
    }
}

private struct AddRelaySheetFooter: View {
    let canAdd: Bool
    let onCancel: () -> Void
    let onAdd: () -> Void

    var body: some View {
        HStack {
            Spacer()

            Button(L10n.string("Cancel"), action: onCancel)
                .wnSecondaryButtonStyle()
                .keyboardShortcut(.cancelAction)

            Button(L10n.string("Add"), action: onAdd)
                .wnPrimaryButtonStyle()
                .keyboardShortcut(.defaultAction)
                .disabled(!canAdd)
        }
        // Large capsules of one height in a sheet footer (M-4, M-31), set on the footer itself so
        // they do not depend on what the presenting Settings page sets.
        .wnButtonShape(.capsule)
        .buttonBorderShape(.capsule)
        .controlSize(.large)
        .padding(.horizontal, 20)
        .padding(.vertical, 12)
    }
}

#Preview {
    AddRelaySheet(model: RelaySettingsViewModel(accountRef: "preview", runtime: nil))
}
