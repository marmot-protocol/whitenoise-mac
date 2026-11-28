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

    var body: some View {
        SettingsScaffold(
            title: L10n.string("Key Packages"),
            back: .developerMode
        ) {
            SettingsSection(title: L10n.string("Key Packages")) {
                if model.isLoading && model.inventory.isEmpty {
                    ProgressView()
                        .controlSize(.small)
                        .frame(maxWidth: .infinity)
                } else if model.inventory.isEmpty {
                    // One line, no art (M-33); Refresh sits in the footer.
                    Text(L10n.string("No key packages"))
                        .foregroundStyle(WNColor.backgroundContentSecondary)
                } else {
                    ForEach(model.inventory, id: \.stableDisplayID) { entry in
                        KeyPackageInventoryRow(entry: entry)
                    }
                }
            } footerActions: {
                // Refresh reads the relays for both lists; it trails the first one (M-33), as
                // text — the busy label's glyph is for its spinner, not for the button at rest.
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

            SettingsSection(title: L10n.string("Relay Event History")) {
                if model.relayEvents.isEmpty {
                    // Relay events arrive only with Refresh, so the empty list says how to fill it
                    // rather than claiming the relays have none.
                    Text(L10n.string("Relay events appear after Refresh."))
                        .foregroundStyle(WNColor.backgroundContentSecondary)
                } else {
                    ForEach(model.relayEvents, id: \.eventIdHex) { event in
                        KeyPackageRelayEventRow(event: event)
                    }
                }
            }

            if let error = model.error {
                SettingsSection {
                    Text(error.message)
                        .font(.subheadline)
                        .foregroundStyle(WNColor.intentionErrorContent)
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .task(id: ObjectIdentifier(model)) {
            await model.loadLocalInventory()
        }
    }
}

struct KeyPackageInventoryRow: View {
    let entry: AccountKeyPackageInventoryEntryFfi

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                KeyPackageTag(text: entry.localState.displayLabel)
                Spacer(minLength: 0)
                Text(
                    ByteCountFormatter.string(
                        fromByteCount: Int64(clamping: entry.record.keyPackageBytes),
                        countStyle: .file
                    )
                )
                .font(.caption)
                .monospacedDigit()
                .foregroundStyle(WNColor.backgroundContentSecondary)
            }

            KeyPackageValueRow(title: L10n.string("Event"), value: entry.record.eventIdHex)
            KeyPackageValueRow(title: "KeyPackageRef", value: entry.record.keyPackageRefHex)
            KeyPackageValueRow(title: L10n.string("Slot"), value: entry.record.keyPackageId)

            if !entry.record.sourceRelays.isEmpty {
                KeyPackageRelayList(relays: entry.record.sourceRelays)
            }
        }
        .padding(.vertical, 4)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(entry.localState.accessibilityLabel)
    }
}

struct KeyPackageRelayEventRow: View {
    let event: AccountKeyPackageRelayEventFfi

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                KeyPackageTag(text: event.isCurrent ? L10n.string("Current") : L10n.string("Superseded"))

                Text(KeyPackageDisplay.date(event.createdAt))
                    .font(.caption)
                    .foregroundStyle(WNColor.backgroundContentSecondary)

                Spacer(minLength: 0)

                Text(
                    ByteCountFormatter.string(
                        fromByteCount: Int64(clamping: event.keyPackageBytes),
                        countStyle: .file
                    )
                )
                .font(.caption)
                .monospacedDigit()
                .foregroundStyle(WNColor.backgroundContentSecondary)
            }

            KeyPackageValueRow(title: L10n.string("Event"), value: event.eventIdHex)
            KeyPackageValueRow(title: "KeyPackageRef", value: event.keyPackageRefHex)

            if !event.sourceRelays.isEmpty {
                KeyPackageRelayList(relays: event.sourceRelays)
            }
        }
        .padding(.vertical, 4)
        .accessibilityElement(children: .combine)
    }
}

/// A neutral word tag — a key package's state, or whether a relay event is current. Monochrome
/// (M-22) and drawn like Devices' "This Mac" tag, so a status word looks the same across Settings.
struct KeyPackageTag: View {
    let text: String

    var body: some View {
        Text(text)
            .font(.caption.weight(.medium))
            .foregroundStyle(WNColor.backgroundContentSecondary)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(WNColor.fillSecondary, in: Capsule())
    }
}

struct KeyPackageValueRow: View {
    let title: String
    let value: String

    var body: some View {
        LabeledContent {
            Text(value.isEmpty ? L10n.string("Unknown") : DisplayText.short(value, head: 12, tail: 10))
                .font(.system(.caption, design: .monospaced))
                .foregroundStyle(WNColor.backgroundContentSecondary)
                .textSelection(.enabled)
        } label: {
            Text(title)
                .font(.caption.weight(.medium))
                .foregroundStyle(WNColor.backgroundContentSecondary)
        }
    }
}

struct KeyPackageRelayList: View {
    let relays: [String]

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(L10n.string("Source relays"))
                .font(.caption.weight(.medium))
                .foregroundStyle(WNColor.backgroundContentSecondary)
            ForEach(relays, id: \.self) { relay in
                Text(relay)
                    .font(.system(.caption, design: .monospaced))
                    .foregroundStyle(WNColor.backgroundContentSecondary)
                    .textSelection(.enabled)
            }
        }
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
        case .current: L10n.string("Current on this device")
        case .pendingReplacement: L10n.string("Pending replacement on this device")
        case .retainedPrivateMaterial: L10n.string("Retained on this device")
        case .otherOwned: L10n.string("Owned by this device")
        }
    }

    var accessibilityLabel: String { displayLabel }
}

#Preview("Key Packages") {
    KeyPackageSettingsView(model: .preview())
        .environment(WorkspaceState.preview())
        .frame(width: 760, height: 640)
}

#Preview("Key Package Inventory Row") {
    KeyPackageInventoryRow(
        entry: AccountKeyPackageInventoryEntryFfi(record: .preview, localState: .current)
    )
    .padding()
    .frame(width: 520)
}

#Preview("Key Package Tags") {
    HStack {
        KeyPackageTag(text: "Current")
        KeyPackageTag(text: "Superseded")
        KeyPackageTag(text: "Pending replacement on this device")
    }
    .padding()
}

#Preview("Key Package Relay Event") {
    KeyPackageRelayEventRow(
        event: AccountKeyPackageRelayEventFfi(
            accountIdHex: "abcdef",
            keyPackageId: "slot-1",
            keyPackageRefHex: "0123456789abcdef",
            eventIdHex: "fedcba9876543210",
            createdAt: 1_700_000_000,
            keyPackageBytes: 512,
            sourceRelays: ["wss://relay.example.com"],
            isCurrent: true
        )
    )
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
