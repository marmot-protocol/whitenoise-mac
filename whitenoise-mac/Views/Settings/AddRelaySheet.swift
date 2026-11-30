//
//  AddRelaySheet.swift
//  whitenoise-mac
//
//  Adding a relay: a URL, what the account should use it for, and one press that publishes both.
//
//  `wn-ios-prototype`'s `AddRelaySheet`, kept whole: "a URL field, the helper ... and a `Use For`
//  selection. Every new relay role starts selected. Add remains system-disabled for a duplicate,
//  malformed, or empty URL and for an empty role selection." Add applies immediately — nothing is
//  staged, which is why this sheet has no Save of its own. It stays open while the relay lists are
//  published, so a failure is shown here with the URL and roles still in place, and closes once
//  publication succeeds.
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
    /// True from the press of Add until publication finishes.
    @State private var isAdding = false
    /// The last attempt's failure, kept until the next attempt.
    @State private var addError: String?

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
            && !isAdding
    }

    var body: some View {
        VStack(spacing: 0) {
            // No hairlines under the title or over the buttons: the form's own spacing separates
            // them, as in the other short-editor sheets (M-31).
            AddRelaySheetHeader()
            AddRelaySheetForm(
                relayURL: $relayURL,
                selectedRoles: $selectedRoles,
                validationError: validationError,
                addError: addError,
                isAdding: isAdding,
                onSubmit: add
            )
            AddRelaySheetFooter(
                canAdd: canAdd,
                isAdding: isAdding,
                onCancel: { dismiss() },
                onAdd: add
            )
        }
        // One short-editor column that sizes to its content (M-31). The validation line replaces
        // the helper line under the field, so the sheet grows by at most a line when it wraps.
        .frame(minWidth: 440, idealWidth: 460)
        .fixedSize(horizontal: false, vertical: true)
        // AppKit would put the caret in the URL field as the sheet opens; M-31 leaves it to the
        // person, and Tab still reaches the field first.
        .opensWithoutFieldFocus()
    }

    private var validationError: String? {
        // While publishing, the list already holds the new relay, which would read as a duplicate.
        guard !isAdding else { return nil }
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
        addError = nil
        isAdding = true
        Task {
            let added = await model.addRelay(relay, roles: roles)
            isAdding = false
            if added {
                dismiss()
            } else {
                addError =
                    model.error?.message
                    ?? String(format: L10n.string("Couldn’t add %@. Try again in a moment."), relay)
            }
        }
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
        // The form's own top inset is the gap to the first row.
        .padding(.top, 16)
    }
}

private struct AddRelaySheetForm: View {
    @Binding var relayURL: String
    @Binding var selectedRoles: Set<RelayRole>
    let validationError: String?
    let addError: String?
    let isAdding: Bool
    let onSubmit: () -> Void

    var body: some View {
        Form {
            SettingsSection(
                title: L10n.string("Relay URL"),
                footer: validationError == nil ? L10n.string("Enter a relay URL that starts with “wss://”.") : nil
            ) {
                TextField(
                    L10n.string("Relay URL"),
                    text: $relayURL,
                    prompt: Text(L10n.string("wss://relay.example.com"))
                )
                .labelsHidden()
                // A bordered field across the row, so it reads as editable rather than as a value.
                .textFieldStyle(.roundedBorder)
                .frame(maxWidth: .infinity)
                .onSubmit(onSubmit)

                if let validationError {
                    Text(validationError)
                        .font(.caption)
                        .foregroundStyle(WNColor.intentionErrorContent)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            // The same `Use For` section `RelayDetailSettingsView` draws, so the choice made here
            // and the choice edited later are visibly the same choice: one switch per role, each
            // explained in its subtitle, no glyphs (M-33).
            SettingsSection(
                title: L10n.string("Use For"),
                // Add is unavailable with no role chosen; this says why.
                footer: selectedRoles.isEmpty ? L10n.string("Choose at least one use for this relay.") : nil
            ) {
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

            // Last, so the failure sits just above the buttons that retry it.
            if addError != nil {
                SettingsSection {
                    SettingsErrorView(error: addError)
                }
            }
        }
        .disabled(isAdding)
        .formStyle(.grouped)
        .scrollContentBackground(.hidden)
        .scrollDisabled(true)
    }
}

private struct AddRelaySheetFooter: View {
    let canAdd: Bool
    let isAdding: Bool
    let onCancel: () -> Void
    let onAdd: () -> Void

    var body: some View {
        HStack {
            Spacer()

            // One minimum for both, so the pair reads as matched capsules.
            Button(role: .cancel, action: onCancel) {
                Text(L10n.string("Cancel")).frame(minWidth: 72)
            }
            .wnSecondaryButtonStyle()
            .keyboardShortcut(.cancelAction)

            Button(action: onAdd) {
                // The same label width either way, so the button keeps its size while publishing.
                ZStack {
                    Text(L10n.string("Add")).opacity(isAdding ? 0 : 1)
                    if isAdding {
                        ProgressView().controlSize(.small)
                    }
                }
                .frame(minWidth: 72)
            }
            .accessibilityLabel(L10n.string("Add"))
            .wnPrimaryButtonStyle()
            .keyboardShortcut(.defaultAction)
            .disabled(!canAdd)
        }
        // Large capsules of one height in a sheet footer (M-4, M-31), set on the footer itself so
        // they do not depend on what the presenting Settings page sets.
        .wnButtonShape(.capsule)
        .buttonBorderShape(.capsule)
        .controlSize(.large)
        // As far from the bottom edge as from the trailing one; the form's own bottom inset is
        // the gap above.
        .padding(.horizontal, 20)
        .padding(.bottom, 20)
    }
}

#Preview {
    AddRelaySheet(model: RelaySettingsViewModel(accountRef: "preview", runtime: nil))
}
