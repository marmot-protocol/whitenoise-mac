//
//  RelayDetailSettingsView.swift
//  whitenoise-mac
//
//  One relay: what it is, what this account uses it for, and the way to stop using it.
//
//  `wn-ios-prototype`'s `RelayDetailView`, which the Settings window reaches as a step of the
//  Relays page (`SettingsStep.relay`): the window title names the relay, the sidebar keeps Relays
//  selected, and the toolbar's Back returns to the list.
//
//  Two rules from `docs/screens/settings.md` are the whole design here:
//
//  * "Relay Details is the sole role-editing surface" — the overview names a relay and its URL,
//    and this page is where `Use for` is decided.
//  * "Relay-detail role changes apply immediately" — each toggle publishes its list on the spot.
//
//  Where it departs: the prototype confirms turning off a role's last relay and then permits the
//  degraded state. The core refuses to publish an empty relay list, so that confirmation would
//  be a promise the next call breaks. The toggle is disabled instead and its subtitle says what to
//  do — add another relay first. Removal follows the same rule, and its confirmation is the
//  prototype's consequence-aware alert for every relay that *can* be removed.
//

import SwiftUI

struct RelayDetailSettingsView: View {
    let model: RelaySettingsViewModel
    let relay: RelayEndpointItem
    /// Returns to the list without a way back here, once this relay is being removed.
    let onBack: () -> Void

    @State private var isRemovePresented = false

    /// The roles that have no other relay, which is what disables both the toggle and Remove.
    private var lockedRoles: [RelayRole] {
        model.settings.rolesDependingOnly(on: relay.url)
    }

    var body: some View {
        // The relay's name is the window title, so the prototype's `Name` row is not repeated
        // underneath it — the title is that row. `URL` and `Status` are what remain of its
        // details section.
        SettingsScaffold(title: relay.displayName) {
            SettingsSection(
                footer: relay.isInsecure
                    ? L10n.string(
                        "This relay uses cleartext ws://, so the metadata this account sends it is not "
                            + "encrypted in transit.")
                    : nil
            ) {
                SettingsValueRow(
                    title: L10n.string("URL"),
                    value: relay.url,
                    truncatesMiddle: true,
                    isSelectable: true
                )
                LabeledContent(L10n.string("Status")) {
                    RelayPublishStateLabel(state: relay.publishState)
                }
            }

            // One `Use For` section, one switch per role, each explaining itself in its subtitle
            // (M-33). Removal ends the section as its trailing footer action. A note above it says
            // only why it is unavailable; the confirmation states what removing costs.
            SettingsSection(title: L10n.string("Use For"), footer: removalFooter, keepsFooterBelowControls: true) {
                ForEach(RelayRole.allCases) { role in
                    RelayRoleToggle(
                        model: model,
                        relay: relay,
                        role: role,
                        isLocked: lockedRoles.contains(role)
                    )
                }
            } footerActions: {
                Button {
                    isRemovePresented = true
                } label: {
                    Text(L10n.string("Remove Relay…"))
                }
                .disabled(!lockedRoles.isEmpty || model.isSaving)
            }

            if let error = model.error?.message {
                SettingsSection {
                    Text(error)
                        .font(.subheadline)
                        .foregroundStyle(WNColor.intentionErrorContent)
                        .textSelection(.enabled)
                }
            }
        }
        .confirmationDialog(
            String(format: L10n.string("Remove %@?"), relay.displayName),
            isPresented: $isRemovePresented,
            titleVisibility: .visible
        ) {
            Button(L10n.string("Remove Relay"), role: .destructive) {
                // Back to the list first: this page is a view of a relay that is about to stop
                // existing, and the removal itself is a round trip. Returning now means the
                // reader watches the list they acted on rather than a detail page for something
                // being deleted — the prototype's "confirmation first dismisses the alert and
                // returns to Relays, then removes the endpoint".
                onBack()
                Task { await model.removeRelay(relay.url) }
            }
            Button(L10n.string("Cancel"), role: .cancel) {}
        } message: {
            Text(L10n.string("This account will stop using this relay."))
        }
    }

    /// Why Remove is unavailable, or nil when it is available.
    private var removalFooter: String? {
        guard !lockedRoles.isEmpty else { return nil }
        return String(
            format: L10n.string(
                "This is the only relay for %@. Add another relay before removing this one."),
            ListFormatter.localizedString(byJoining: lockedRoles.map(\.label))
        )
    }
}

/// One role's switch, with the role's own explanation as its subtitle (M-33). No glyph: settings
/// switches wear none.
struct RelayRoleToggle: View {
    let model: RelaySettingsViewModel
    let relay: RelayEndpointItem
    let role: RelayRole
    /// Whether this is the role's only relay, which makes turning it off impossible rather than
    /// merely consequential.
    let isLocked: Bool

    var body: some View {
        WNToggle(
            isOn: Binding(
                get: { relay.roles.contains(role) },
                set: { isEnabled in
                    Task {
                        await model.setRole(role, isEnabled: isEnabled, forRelay: relay.url)
                    }
                }
            )
        ) {
            SettingsToggleLabel(title: role.label, subtitle: subtitle)
        }
        .disabled(isDisabled)
    }

    /// A locked toggle is only disabled while it is *on*: the state it cannot leave. Assigning
    /// the role stays available, which is what makes a second relay for it reachable at all.
    private var isDisabled: Bool {
        model.isSaving || (isLocked && relay.roles.contains(role))
    }

    private var subtitle: String {
        guard isLocked, relay.roles.contains(role) else { return role.explanation }
        return role.explanation + " "
            + String(
                format: L10n.string("%@ needs at least one relay, and this is the only one."),
                role.label
            )
    }
}

/// The relay's publish state, spelled out beside `Status`.
struct RelayPublishStateLabel: View {
    let state: RelayPublishState

    var body: some View {
        // Monochrome (M-22): the symbol and the word carry the state. The symbol leads the word
        // 4 pt apart, not at a label's default gap, and the word is the row's value size, like
        // the URL above it (M-140).
        HStack(spacing: 4) {
            Image(systemName: state.symbol)
                .accessibilityHidden(true)
            Text(state.label)
        }
        .foregroundStyle(WNColor.backgroundContentSecondary)
    }
}

#Preview("Relay detail") {
    let model = RelaySettingsViewModel(accountRef: "preview", runtime: nil)
    if let first = model.endpoints.first {
        RelayDetailSettingsView(model: model, relay: first) {}
            .environment(WorkspaceState.preview())
            .frame(width: 760, height: 640)
    }
}
