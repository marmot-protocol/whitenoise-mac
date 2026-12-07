//
//  KeyPackageSettingsView.swift
//  whitenoise-mac
//
//  Local KeyPackage inventory and the relay history observed by an explicit refresh.
//  MarmotKit owns lifecycle/provenance; this screen only formats the typed records.
//

import MarmotKit
import SwiftUI

struct KeyPackageSettingsView: View {
    let model: KeyPackageSettingsViewModel
    @State private var requestedModel: ObjectIdentifier?

    var body: some View {
        SettingsScaffold(
            title: L10n.string("Key Packages"),
            back: .developerMode
        ) {
            // One group per package, named by its state, so the state reads as the heading it is
            // and each package's rows are divided like any other settings group. Without packages
            // a single headerless group says why: the window title already names the list.
            if model.inventory.isEmpty {
                SettingsSection {
                    let awaitingFirstRead =
                        !model.hasLoadedInventory && model.error == nil
                        && requestedModel != ObjectIdentifier(model)
                    if model.isLoading || awaitingFirstRead || (!model.hasLoadedInventory && model.isRefreshing) {
                        ProgressView()
                            .controlSize(.small)
                            .frame(maxWidth: .infinity)
                    } else if let error = model.error {
                        KeyPackageErrorText(message: error.message)
                    } else if model.hasLoadedInventory {
                        Text(L10n.string("No key packages"))
                            .foregroundStyle(WNColor.backgroundContentSecondary)
                    } else {
                        Button(L10n.string("Retry Loading")) {
                            Task {
                                guard !model.isRefreshing else { return }
                                await model.loadLocalInventory()
                            }
                        }
                        .wnSecondaryButtonStyle()
                    }
                }
            } else {
                ForEach(model.inventory, id: \.stableDisplayID) { entry in
                    SettingsSection(title: entry.localState.displayLabel) {
                        KeyPackageInventoryRows(entry: entry)
                    }
                }
            }

            // A failure with the list already shown keeps the list and reports underneath it;
            // with nothing to show, the group above already carries the error.
            if let error = model.error, !model.inventory.isEmpty {
                SettingsSection {
                    KeyPackageErrorText(message: error.message)
                }
            }

            KeyPackageRelayHistorySections(model: model)
        }
        .task(id: ObjectIdentifier(model)) {
            await model.loadLocalInventory()
            if !Task.isCancelled { requestedModel = ObjectIdentifier(model) }
        }
    }
}

/// What the relays returned on the last Refresh, one group per event. The first group carries the
/// list's name; Refresh trails the last group, because the relay history is what it fills (M-33).
struct KeyPackageRelayHistorySections: View {
    let model: KeyPackageSettingsViewModel

    var body: some View {
        if model.relayEvents.isEmpty {
            SettingsSection(title: L10n.string("Relay Event History")) {
                if model.hasReadRelays {
                    Text(L10n.string("No relay events"))
                        .foregroundStyle(WNColor.backgroundContentSecondary)
                } else {
                    // Relay events arrive only with Refresh, so until one succeeds the empty list
                    // says how to fill it rather than claiming the relays have none.
                    Text(L10n.string("Relay events appear after Refresh"))
                        .foregroundStyle(WNColor.backgroundContentSecondary)
                }
            } footerActions: {
                KeyPackageRefreshButton(model: model)
            }
        } else {
            ForEach(Array(model.relayEvents.enumerated()), id: \.element.eventIdHex) { index, event in
                SettingsSection(
                    title: index == 0 ? L10n.string("Relay Event History") : nil,
                    showsFooterActions: index == model.relayEvents.count - 1
                ) {
                    KeyPackageRelayEventRows(event: event)
                } footerActions: {
                    KeyPackageRefreshButton(model: model)
                }
            }
        }
    }
}

/// Refresh reads the relays for both lists, as text: the busy label's glyph is for its spinner,
/// not for the button at rest.
struct KeyPackageRefreshButton: View {
    let model: KeyPackageSettingsViewModel

    var body: some View {
        Button {
            Task { await model.refresh() }
        } label: {
            SettingsBusyLabel(
                title: L10n.string("Refresh"),
                systemImage: "arrow.clockwise",
                isBusy: model.isRefreshing
            )
        }
        .labelStyle(.titleOnly)
        .disabled(model.isRefreshing)
    }
}

/// A failed read of the key packages, in the error ink, selectable so it can be copied.
struct KeyPackageErrorText: View {
    let message: String

    var body: some View {
        Text(message)
            .foregroundStyle(WNColor.intentionErrorContent)
            .textSelection(.enabled)
            .fixedSize(horizontal: false, vertical: true)
    }
}

/// One local key package's rows; its state is the group's header.
struct KeyPackageInventoryRows: View {
    let entry: AccountKeyPackageInventoryEntryFfi

    var body: some View {
        KeyPackageIdentifierRow(title: L10n.string("Event"), value: entry.record.eventIdHex)
        KeyPackageIdentifierRow(title: "KeyPackageRef", value: entry.record.keyPackageRefHex)
        KeyPackageIdentifierRow(title: L10n.string("Slot"), value: entry.record.keyPackageId)

        if !entry.record.sourceRelays.isEmpty {
            KeyPackageRelayList(relays: entry.record.sourceRelays)
        }

        KeyPackageSizeRow(bytes: entry.record.keyPackageBytes)
    }
}

/// One relay event's rows, under the Relay Event History groups.
struct KeyPackageRelayEventRows: View {
    let event: AccountKeyPackageRelayEventFfi

    var body: some View {
        SettingsValueRow(
            title: L10n.string("Status"),
            value: event.isCurrent ? L10n.string("Current") : L10n.string("Superseded")
        )
        SettingsValueRow(title: L10n.string("Published"), value: KeyPackageDisplay.date(event.createdAt))
        KeyPackageIdentifierRow(title: L10n.string("Event"), value: event.eventIdHex)
        KeyPackageIdentifierRow(title: "KeyPackageRef", value: event.keyPackageRefHex)

        if !event.sourceRelays.isEmpty {
            KeyPackageRelayList(relays: event.sourceRelays)
        }

        KeyPackageSizeRow(bytes: event.keyPackageBytes)
    }
}

/// An identifier on one line, cut in the middle by layout rather than in the string, so selecting
/// and copying it copies the real value.
struct KeyPackageIdentifierRow: View {
    let title: String
    let value: String

    var body: some View {
        SettingsValueRow(
            title: title,
            value: value.isEmpty ? L10n.string("Unknown") : value,
            truncatesMiddle: true,
            isSelectable: !value.isEmpty
        )
    }
}

struct KeyPackageSizeRow: View {
    let bytes: UInt64

    var body: some View {
        SettingsValueRow(
            title: L10n.string("Size"),
            value: ManageStoragePresentation.byteText(bytes)
        )
    }
}

/// The relays a package or event was read from: the name once, each relay on its own line,
/// middle-truncated so its host and path both stay readable.
struct KeyPackageRelayList: View {
    let relays: [String]

    var body: some View {
        SettingsSingleLineValueRow(title: L10n.string("Source relays")) {
            VStack(alignment: .trailing, spacing: 2) {
                ForEach(relays, id: \.self) { relay in
                    Text(relay)
                        .font(.callout)
                        .foregroundStyle(WNColor.backgroundContentSecondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .textSelection(.enabled)
                }
            }
        }
        .accessibilityElement(children: .combine)
    }
}

private enum KeyPackageDisplay {
    static func date(_ timestamp: UInt64) -> String {
        Date(timeIntervalSince1970: TimeInterval(Int64(clamping: timestamp)))
            .formatted(date: .abbreviated, time: .shortened)
    }
}

private extension AccountKeyPackageInventoryEntryFfi {
    var stableDisplayID: String {
        [record.keyPackageRefHex, record.eventIdHex, record.keyPackageId].joined(separator: ":")
    }
}

private extension AccountKeyPackageLocalStateFfi {
    var displayLabel: String {
        switch self {
        case .notLocal: L10n.string("Observed on relays")
        case .current: L10n.string("Current on this Mac")
        case .pendingReplacement: L10n.string("Pending replacement on this Mac")
        case .retainedPrivateMaterial: L10n.string("Retained on this Mac")
        case .otherOwned: L10n.string("Owned by this Mac")
        }
    }
}

#Preview("Key Packages") {
    KeyPackageSettingsView(model: .preview())
        .environment(WorkspaceState.preview())
        .frame(width: 760, height: 640)
}

#Preview("Key Package Groups") {
    Form {
        SettingsSection(title: "Current on this Mac") {
            KeyPackageInventoryRows(
                entry: AccountKeyPackageInventoryEntryFfi(record: .preview, localState: .current)
            )
        }
        SettingsSection(title: "Relay Event History") {
            KeyPackageRelayEventRows(
                event: AccountKeyPackageRelayEventFfi(
                    accountIdHex: "abcdef",
                    keyPackageId: "slot-1",
                    keyPackageRefHex: "0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef",
                    eventIdHex: "fedcba9876543210fedcba9876543210fedcba9876543210fedcba9876543210",
                    createdAt: 1_700_000_000,
                    keyPackageBytes: 512,
                    sourceRelays: ["wss://relay.example.com", "wss://nos.lol"],
                    isCurrent: true
                )
            )
        }
    }
    .formStyle(.grouped)
    .frame(width: 520, height: 560)
}

#Preview("Key Package Error") {
    KeyPackageErrorText(message: "The relays could not be reached.")
        .padding()
        .frame(width: 520)
}

private extension AccountKeyPackageFfi {
    static let preview = AccountKeyPackageFfi(
        accountRef: "preview",
        accountIdHex: "abcdef",
        keyPackageId: "slot-1",
        keyPackageRefHex: "0123456789abcdef",
        eventIdHex: "fedcba9876543210",
        publishedAt: 1_700_000_000,
        keyPackageBytes: 512,
        sourceRelays: ["wss://relay.example.com"],
        local: true,
        relay: true
    )
}
