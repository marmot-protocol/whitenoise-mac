//
//  AddRelaySheet.swift
//  whitenoise-mac
//
//  Adding a relay: a URL, and one press that publishes it to both of the account's relay lists.
//
//  `wn-ios-prototype`'s `AddRelaySheet` without its `Use For` selection: every new relay role
//  started selected there, and here every new relay simply takes both — Profile and Inbox — so the
//  sheet asks only for the URL. Which lists a relay is on is still edited afterwards, on the
//  relay's own page. Add remains system-disabled for a duplicate, malformed, or empty URL. Add
//  applies immediately — nothing is staged, which is why this sheet has no Save of its own. It
//  stays open while the relay lists are published, so a failure is shown here with the URL still
//  in place, and closes once publication succeeds.
//
//  The field suggests a secure URL. The validator also accepts cleartext `ws://` on a
//  loopback host and the validation message explains that exception.
//

import SwiftUI

struct AddRelaySheet: View {
    let model: RelaySettingsViewModel
    @Environment(\.dismiss) private var dismiss

    @State private var relayURL = ""
    /// Remains true through dismissal after a successful publication.
    @State private var isAdding = false
    /// The last attempt's failure, kept until the next attempt.
    @State private var addError: String?
    /// The relay this sheet last tried to add, by `RelayURLValidator.identity`.
    @State private var attemptedKey: String?
    /// Relays this sheet added to some but not all requested lists.
    @State private var partialAdditions = PartialRelayAdditions()

    /// The URL as it would be stored: trimmed, with any trailing slash dropped.
    private var normalizedURL: String {
        RelayURLValidator.normalized(relayURL)
    }

    /// What Add asks for: every use, so a new relay joins both the Profile and the Inbox list.
    private static let requestedRoles = Set(RelayRole.allCases)

    private var isDuplicate: Bool {
        partialAdditions.isDuplicate(normalizedURL, endpoints: model.endpoints)
    }

    /// Malformed only once something has been typed, so an untouched field is not scolded.
    private var isMalformed: Bool {
        !normalizedURL.isEmpty && !RelayURLValidator.isAcceptable(normalizedURL)
    }

    private var canAdd: Bool {
        !normalizedURL.isEmpty
            && !isMalformed
            && !isDuplicate
            && !model.isSaving
            && !isAdding
    }

    var body: some View {
        VStack(spacing: 0) {
            // No hairlines under the title or over the buttons: the form's spacing separates them,
            // as in the other short-editor sheets (M-31).
            AddRelaySheetHeader()
            AddRelaySheetForm(
                relayURL: $relayURL,
                validationError: validationError,
                addError: attemptedKey == RelayURLValidator.identity(normalizedURL) ? addError : nil,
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
        // Stays open until publication finishes, so the outcome is shown here (M-61).
        .interactiveDismissDisabled(isAdding)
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
        let roles = Self.requestedRoles
        addError = nil
        attemptedKey = RelayURLValidator.identity(relay)
        isAdding = true
        Task {
            let added = await model.addRelay(relay, roles: roles) { addError = $0.message }
            if added {
                dismiss()
            } else {
                partialAdditions.recordFailure(for: relay, endpoints: model.endpoints)
                isAdding = false
                if addError == nil { addError = L10n.string("Relay update failed") }
            }
        }
    }
}

/// Only a relay partially added during this presentation can be submitted again.
struct PartialRelayAdditions {
    private var keys: Set<String> = []

    func isDuplicate(_ url: String, endpoints: [RelayEndpointItem]) -> Bool {
        let key = RelayURLValidator.identity(url)
        guard let endpoint = endpoints.first(where: { $0.id == key }) else { return false }
        return !keys.contains(key) || Set(RelayRole.allCases).isSubset(of: endpoint.roles)
    }

    mutating func recordFailure(for url: String, endpoints: [RelayEndpointItem]) {
        let key = RelayURLValidator.identity(url)
        if let endpoint = endpoints.first(where: { $0.id == key }),
            !Set(RelayRole.allCases).isSubset(of: endpoint.roles)
        {
            keys.insert(key)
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
        // The form's top inset is the gap to the field's label.
        .padding(.top, 16)
    }
}

/// The URL field on the sheet itself, not in a grouped card: its label above, the field, and the
/// helper — or what is wrong with the typed URL — under it.
private struct AddRelaySheetForm: View {
    @Binding var relayURL: String
    let validationError: String?
    let addError: String?
    let isAdding: Bool
    let onSubmit: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(L10n.string("Relay URL"))
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(WNColor.textPrimary)
                .accessibilityHidden(true)

            TextField(
                L10n.string("Relay URL"),
                text: $relayURL,
                prompt: Text(L10n.string("wss://relay.example.com"))
            )
            .labelsHidden()
            // Apple's rounded field across the sheet, so it reads as editable (C15).
            .wnRoundedField()
            .frame(maxWidth: .infinity)
            .onSubmit(onSubmit)

            // The helper, replaced by the complaint while there is one, so the sheet grows by at
            // most a line.
            Text(validationError ?? L10n.string("Enter a relay URL that starts with “wss://”."))
                .font(.caption)
                .foregroundStyle(
                    validationError == nil ? WNColor.backgroundContentSecondary : WNColor.intentionErrorContent
                )
                .fixedSize(horizontal: false, vertical: true)

            // Last, so the failure sits just above the buttons that retry it.
            if let addError {
                SettingsErrorView(error: addError)
                    .padding(.top, 4)
            }
        }
        .disabled(isAdding)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 20)
        .padding(.top, 16)
        .padding(.bottom, 20)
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
            // Closing mid-publication would leave the change running out of sight.
            .disabled(isAdding)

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
        // As far from the bottom edge as from the trailing one; the form's bottom inset is the gap
        // above.
        .padding(.horizontal, 20)
        .padding(.bottom, 20)
    }
}

#Preview {
    AddRelaySheet(model: RelaySettingsViewModel(accountRef: "preview", runtime: nil))
}
