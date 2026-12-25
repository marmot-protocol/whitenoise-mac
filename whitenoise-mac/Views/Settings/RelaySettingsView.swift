//
//  RelaySettingsView.swift
//  whitenoise-mac
//
//  The Relays page: one list of every relay this account uses, a step into any of them, and
//  the two actions that change the set — add one, or go back to the defaults.
//
//  Ported from `wn-ios-prototype`'s `RelaysPrototypeView` (`docs/screens/settings.md` §Relays),
//  which settles four things this page used to do differently:
//
//  * **One union list, not a list per kind.** The page opened on a `Picker` that swapped the
//    rows between the NIP-65 list and the inbox list, so half the account's relays were always
//    invisible and a relay in both lists looked like two relays. The prototype's rule: "A
//    native `Form` presents one union list of configured relay endpoints. The main list is the
//    complete overview."
//  * **Roles live in the detail.** "Every collapsed relay row uses the same restrained two-line
//    hierarchy: relay name, then the complete URL" — role assignment stays out of the overview
//    and `RelayDetailSettingsView` is the only place it is edited.
//  * **No Save button.** Adding, removing and role changes apply immediately, each publishing
//    the list it touches. The old draft-plus-Save flow could not survive its own edit window:
//    see the comment it needed about an edit made while a save was in flight.
//  * **Consequences up front.** Removal and Restore Defaults both confirm, and both say what
//    they cost.
//
//  Where this page departs from the prototype, it is because the core cannot back it: there is
//  no per-relay connection state and no read-only relay here (see `RelayConfiguration.swift`),
//  and an empty relay list is refused, so the last relay of a role is not something the reader
//  is offered a confirmation for — the affordance is disabled and the reason is given.
//

import MarmotKit
import SwiftUI

struct RelaySettingsView: View {
    @Environment(SettingsWindowCoordinator.self) private var settings: SettingsWindowCoordinator?
    let model: RelaySettingsViewModel
    var relayHealth: RelayHealthViewModel?

    /// The relay whose detail is open, from the window's history (`SettingsStep.relay`). Held
    /// there as an id rather than as the item so the detail always re-reads the live snapshot
    /// after a role change, and falls back to the list when the relay it was showing is gone.
    private var openRelay: RelayEndpointItem? {
        guard case .relay(let id, _)? = settings?.step else { return nil }
        return model.endpoints.first { $0.id == id }
    }

    var body: some View {
        Group {
            if let openRelay {
                RelayDetailSettingsView(model: model, relay: openRelay) {
                    settings?.leaveStep()
                }
            } else {
                RelayListSettingsView(model: model, relayHealth: relayHealth) { relay in
                    settings?.show(.relay(id: relay.id, name: relay.displayName))
                }
            }
        }
        .task(id: ObjectIdentifier(model)) { await model.load() }
        // On opening, and after a change made here: MDK announces one only while the account's worker runs.
        .task(id: model.settings) { await relayHealth?.refresh() }
        // The window resolves relay steps in its history against this list, so a relay removed
        // here (or by Restore Defaults) is never shown again under its own title.
        .onChange(of: model.settings.map { Set($0.endpoints.map(\.id)) }, initial: true) { _, ids in
            if let ids { settings?.relaysDidChange(listing: ids) }
        }
    }
}

/// The overview: what needs attention, every endpoint, and the two set-level actions.
struct RelayListSettingsView: View {
    @Environment(\.locale) private var locale
    let model: RelaySettingsViewModel
    var relayHealth: RelayHealthViewModel?
    @State private var isAddRelayPresented = false
    @State private var isRestoreDefaultsPresented = false
    @State private var repairToConfirm: RelayRepairProposalFfi?
    let openRelay: (RelayEndpointItem) -> Void

    private var endpoints: [RelayEndpointItem] {
        model.endpoints
    }

    var body: some View {
        SettingsScaffold(title: L10n.string("Relays")) {
            if let settings = model.settings, settings.relaysNeedAttention {
                SettingsSection {
                    RelayAttentionRow(summary: settings.relayAttentionSummary)
                }
            }

            // Every warning, those dismissed from the sidebar included: this is where they are fixed.
            if let relayHealth, !relayHealth.warnings.isEmpty {
                SettingsSection(showsFooterActions: relayHealth.inboxRepair != nil) {
                    ForEach(relayHealth.warnings, id: \.self) { warning in
                        RelayAttentionRow(
                            title: RelayWarningPresentation.title(for: warning.kind, locale: locale),
                            summary: RelayWarningPresentation.detail(
                                for: warning, affectsInbox: relayHealth.affectsInbox(warning), locale: locale),
                            systemImage: warning.severity == .notice
                                ? "info.circle.fill" : "exclamationmark.triangle.fill"
                        )
                    }
                } footerActions: {
                    Button {
                        repairToConfirm = relayHealth.inboxRepair
                    } label: {
                        Text(L10n.string("Suggest a Fix…", locale: locale))
                    }
                    .disabled(model.isLoading || model.isSaving || model.settings == nil)
                }
            }

            // The list, named and explained the way System Settings introduces a group, and the
            // two actions that change it, which sit trailing under it (M-33). The explanation is
            // the page's only one, so the page has no purpose line of its own.
            SettingsSection(
                title: L10n.string("Account Relays"),
                description: L10n.string(
                    "Relays let this account publish its profile and receive invitations to new chats.")
            ) {
                if model.settings == nil {
                    if let error = model.error?.message {
                        SettingsRetryRow(message: error) { Task { await model.load() } }
                    } else {
                        SettingsLoadingRow()
                    }
                } else if endpoints.isEmpty {
                    Text(L10n.string("No relays"))
                        .font(.subheadline)
                        .foregroundStyle(WNColor.backgroundContentSecondary)
                } else {
                    ForEach(endpoints) { relay in
                        RelayEndpointRow(relay: relay) {
                            openRelay(relay)
                        }
                    }
                }

                if model.isSaving {
                    HStack(spacing: 8) {
                        ProgressView()
                            .controlSize(.small)
                        Text(L10n.string("Publishing relay lists…"))
                            .font(.subheadline)
                            .foregroundStyle(WNColor.backgroundContentSecondary)
                    }
                }
            } footerActions: {
                Button {
                    isRestoreDefaultsPresented = true
                } label: {
                    Text(L10n.string("Restore Defaults…"))
                }
                .help(L10n.string("Restores the relays a new account starts on."))
                .disabled(
                    model.isSaving || (model.settings?.isDefaultRelayConfiguration ?? true)
                )

                Button {
                    isAddRelayPresented = true
                } label: {
                    Text(L10n.string("Add Relay…"))
                }
                .disabled(model.isSaving || model.settings == nil)
                .settingsSearchTarget(.addRelay)
            }

            if model.settings != nil, let error = model.error?.message {
                SettingsSection {
                    Text(error)
                        .font(.subheadline)
                        .foregroundStyle(WNColor.intentionErrorContent)
                        .textSelection(.enabled)
                }
            }
        }
        .sheet(isPresented: $isAddRelayPresented) {
            AddRelaySheet(model: model)
                .id(ObjectIdentifier(model))
        }
        .confirmationDialog(
            L10n.string("Proposed Inbox Relays", locale: locale),
            isPresented: Binding(get: { repairToConfirm != nil }, set: { if !$0 { repairToConfirm = nil } }),
            titleVisibility: .visible,
            presenting: repairToConfirm
        ) { repair in
            Button(L10n.string("Save Relay Changes", locale: locale)) {
                Task {
                    await model.applyRepair(repair)
                    // A refused fix leaves the lists as they were, but MDK may propose another now.
                    await relayHealth?.refresh()
                }
            }
            Button(L10n.string("Cancel", locale: locale), role: .cancel) {}
        } message: { repair in
            Text(RelayWarningPresentation.summary(of: repair, locale: locale))
        }
        .confirmationDialog(
            L10n.string("Restore default relays?"),
            isPresented: $isRestoreDefaultsPresented,
            titleVisibility: .visible
        ) {
            Button(L10n.string("Restore Defaults"), role: .destructive) {
                Task { await model.restoreDefaults() }
            }
            Button(L10n.string("Cancel"), role: .cancel) {}
        } message: {
            Text(
                L10n.string(
                    "This replaces both relay lists for this account with the defaults. Relays you added "
                        + "will be removed."
                )
            )
        }
    }
}

#Preview {
    RelaySettingsView(
        model: .preview()
    )
    .environment(WorkspaceState.preview())
    .frame(width: 760, height: 640)
}

/// The notice above the list when a role has no usable relay, or for one of MDK's relay warnings.
///
/// The prototype's inline callout, drawn as a row rather than as a `WNCallout`: it sits inside
/// the same grouped `Form` the relays do, and a callout brings its own box — a second card
/// inside the first. A glyph, a title, and the detail underneath is what the prototype's `Label`
/// is, and it is what this is. The glyph is a primary-colour template symbol (M-22): the triangle
/// and the words carry the state, not a hue.
struct RelayAttentionRow: View {
    var title = L10n.string("Relays need attention")
    let summary: String
    var systemImage = "exclamationmark.triangle.fill"

    var body: some View {
        Label {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)

                Text(summary)
                    .font(.caption)
                    .foregroundStyle(WNColor.backgroundContentSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        } icon: {
            Image(systemName: systemImage)
                .foregroundStyle(WNColor.backgroundContentPrimary)
        }
        .accessibilityElement(children: .combine)
    }
}

/// One relay in the overview: its name, its complete URL, and how the lists it belongs to are
/// doing. Pressing it opens the relay's detail.
///
/// The prototype's `relayRow`, with the chevron a macOS row needs to read as a way in — the
/// drawer has no navigation stack to draw one for us. Two lines and nothing else: the roles are
/// deliberately absent here (see this file's header).
struct RelayEndpointRow: View {
    let relay: RelayEndpointItem
    let action: () -> Void

    /// The row's only hover feedback. A grouped `Form` row cannot be given a hover fill without
    /// fighting its own insets, and the chevron is the part that says "this goes somewhere" —
    /// so the chevron is what answers the pointer.
    @State private var isHovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text(relay.displayName)

                        if relay.isInsecure {
                            RelayInsecureTag()
                        }
                    }

                    Text(relay.url)
                        .font(.caption)
                        .foregroundStyle(WNColor.backgroundContentSecondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }

                Spacer(minLength: 8)

                RelayPublishStateBadge(state: relay.publishState)

                Image(systemName: "chevron.right")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(
                        isHovering ? WNColor.backgroundContentSecondary : WNColor.backgroundContentTertiary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .onHover { isHovering = $0 }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text("\(relay.displayName), \(relay.url)"))
        .accessibilityValue(Text(accessibilityValue))
        .accessibilityAddTraits(.isButton)
        .accessibilityHint(Text(L10n.string("Opens this relay's details.")))
    }

    private var accessibilityValue: String {
        var values = [relay.publishState.label]
        if relay.isInsecure {
            values.append(L10n.string("Insecure"))
        }
        return ListFormatter.localizedString(byJoining: values)
    }
}

/// Whether the lists a relay belongs to have reached the network, as a glyph and a word.
///
/// This is the honest replacement for the prototype's Connected / Reconnecting / Disconnected
/// dot: nothing here can see a socket, but the core does say which relay lists it has managed
/// to publish. Everything normal is one quiet check; the state worth reading is named. Both are
/// monochrome (M-22): the symbol and the word tell the states apart.
struct RelayPublishStateBadge: View {
    let state: RelayPublishState

    var body: some View {
        switch state {
        case .published:
            // The check alone carries the state, so it names it on hover and to assistive
            // technologies; the row also folds the word into its accessibility value.
            Image(systemName: state.symbol)
                .foregroundStyle(WNColor.backgroundContentSecondary)
                .help(state.label)
                .accessibilityLabel(Text(state.label))
        case .notPublished:
            Label(state.label, systemImage: state.symbol)
                .font(.caption.weight(.medium))
                .foregroundStyle(WNColor.backgroundContentSecondary)
                .accessibilityHidden(true)
        }
    }
}

/// The word "Insecure" beside a cleartext `ws://` relay's name, as a neutral tag: no colour and no
/// glyph (M-22, M-24). Drawn like Devices' "This Mac" tag, the sibling in the same role, until the
/// Mac `WNBadge` exists to take both. The row folds it into its accessibility value.
struct RelayInsecureTag: View {
    var body: some View {
        Text(L10n.string("Insecure"))
            .font(.caption.weight(.medium))
            .foregroundStyle(WNColor.backgroundContentSecondary)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(WNColor.fillSecondary, in: Capsule())
            .accessibilityHidden(true)
    }
}

#Preview("Relay row states") {
    Form {
        Section {
            RelayEndpointRow(
                relay: RelayEndpointItem(
                    id: "wss://relay.example.com",
                    displayName: "relay.example.com",
                    url: "wss://relay.example.com",
                    roles: [.profile, .inbox],
                    isInsecure: false,
                    publishState: .published
                )
            ) {}
            RelayEndpointRow(
                relay: RelayEndpointItem(
                    id: "ws://localhost:7777",
                    displayName: "localhost",
                    url: "ws://localhost:7777",
                    roles: [.inbox],
                    isInsecure: true,
                    publishState: .notPublished
                )
            ) {}
        }
    }
    .formStyle(.grouped)
    .frame(width: 520, height: 200)
}
