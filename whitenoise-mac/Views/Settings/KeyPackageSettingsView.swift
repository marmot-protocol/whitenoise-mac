//
//  KeyPackageSettingsView.swift
//  whitenoise-mac
//
//  Local KeyPackage slots, other relay packages, and relay event history observed
//  by an explicit refresh. MarmotKit owns lifecycle/provenance; this screen formats
//  the typed records with PQ vs Classical badges and key details.
//

import MarmotKit
import SwiftUI

struct KeyPackageSettingsView: View {
    let model: KeyPackageSettingsViewModel
    @State private var requestedModel: ObjectIdentifier?

    var body: some View {
        let activeSlots = model.activeSlots
        let otherInventory = model.otherRelayInventory
        let hasAnyPackages = !activeSlots.isEmpty || !otherInventory.isEmpty

        SettingsScaffold(
            title: L10n.string("Key Packages"),
            back: .developerMode
        ) {
            if !hasAnyPackages {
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
                if !activeSlots.isEmpty {
                    ForEach(Array(activeSlots.enumerated()), id: \.element.stableSlotID) { index, slot in
                        SettingsSection(
                            title: index == 0 ? L10n.string("Current on this Mac") : nil
                        ) {
                            KeyPackageActiveSlotRows(
                                slot: slot,
                                matchingEntry: model.matchingInventoryEntry(for: slot)
                            )
                        }
                    }
                }

                if !otherInventory.isEmpty {
                    ForEach(Array(otherInventory.enumerated()), id: \.element.stableDisplayID) { index, entry in
                        SettingsSection(
                            title: index == 0
                                ? (activeSlots.isEmpty
                                    ? entry.localState.displayLabel
                                    : L10n.string("Other Key Packages on Relays"))
                                : (activeSlots.isEmpty ? entry.localState.displayLabel : nil)
                        ) {
                            KeyPackageInventoryRows(
                                entry: entry,
                                isPostQuantum: model.isPostQuantum(
                                    eventIdHex: entry.record.eventIdHex,
                                    keyPackageId: entry.record.keyPackageId,
                                    keyPackageBytes: entry.record.keyPackageBytes
                                ),
                                showsOwnershipStatus: !activeSlots.isEmpty
                            )
                        }
                    }
                }
            }

            // A failure with the list already shown keeps the list and reports underneath it;
            // with nothing to show, the group above already carries the error.
            if let error = model.error, hasAnyPackages {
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
            let activeEventIDs = model.activeSlotEventIDs
            ForEach(Array(model.relayEvents.enumerated()), id: \.element.eventIdHex) { index, event in
                let isCurrent =
                    event.isCurrent
                    || activeEventIDs.contains(
                        event.eventIdHex.trimmingCharacters(in: .whitespacesAndNewlines).lowercased())
                SettingsSection(
                    title: index == 0 ? L10n.string("Relay Event History") : nil,
                    showsFooterActions: index == model.relayEvents.count - 1
                ) {
                    KeyPackageRelayEventRows(
                        event: event,
                        isPostQuantum: model.isPostQuantum(
                            eventIdHex: event.eventIdHex,
                            keyPackageId: event.keyPackageId,
                            keyPackageBytes: event.keyPackageBytes
                        ),
                        isCurrent: isCurrent
                    )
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

/// Pill badge distinguishing Post-Quantum vs Classical key packages.
struct KeyPackageTypeBadge: View {
    let isPostQuantum: Bool

    var body: some View {
        Label(
            isPostQuantum ? L10n.string("Post-Quantum") : L10n.string("Classical"),
            systemImage: isPostQuantum ? "checkmark.shield.fill" : "key"
        )
        .font(.caption.weight(.medium))
        .foregroundStyle(isPostQuantum ? WNColor.intentionSuccessContent : WNColor.backgroundContentSecondary)
        .padding(.horizontal, 8)
        .padding(.vertical, 3)
        .background(
            isPostQuantum
                ? WNColor.intentionSuccessBackground
                : Color(nsColor: .quaternaryLabelColor).opacity(0.45),
            in: Capsule()
        )
    }
}

/// One active KeyPackage slot on this device (from `DeviceSecurityStatusFfi`).
struct KeyPackageActiveSlotRows: View {
    let slot: KeyPackageSlotStatusFfi
    let matchingEntry: AccountKeyPackageInventoryEntryFfi?

    private var isPostQuantum: Bool {
        PostQuantumPresentation.isPostQuantumCiphersuite(slot.ciphersuite)
    }

    private var statusText: String {
        if slot.replacementPending {
            L10n.string("Updating…")
        } else if slot.published {
            L10n.string("Published")
        } else {
            L10n.string("Not published")
        }
    }

    var body: some View {
        HStack(spacing: 8) {
            KeyPackageTypeBadge(isPostQuantum: isPostQuantum)
            Spacer(minLength: 8)
            Text(statusText)
                .font(.callout)
                .foregroundStyle(WNColor.backgroundContentSecondary)
        }

        SettingsValueRow(
            title: L10n.string("Ciphersuite"),
            value: PostQuantumPresentation.ciphersuiteSummary(slot.ciphersuite),
            isSelectable: true
        )

        if let slotId = slot.slotIdHex?.trimmingCharacters(in: .whitespacesAndNewlines), !slotId.isEmpty {
            KeyPackageShortIdentifierRow(title: "d-tag", value: slotId)
        }

        if let eventId = slot.eventIdHex?.trimmingCharacters(in: .whitespacesAndNewlines), !eventId.isEmpty {
            KeyPackageShortIdentifierRow(title: L10n.string("Event"), value: eventId)
        }

        if let pqKey = slot.accountPqKeyHashHex?.trimmingCharacters(in: .whitespacesAndNewlines), !pqKey.isEmpty {
            KeyPackageShortIdentifierRow(title: L10n.string("PQ Key"), value: pqKey)
        }

        if let publishedAt = slot.publishedAt ?? matchingEntry?.record.publishedAt, publishedAt > 0 {
            SettingsValueRow(title: L10n.string("Published"), value: KeyPackageDisplay.date(publishedAt))
        }

        if let entry = matchingEntry {
            KeyPackageSizeRow(bytes: entry.record.keyPackageBytes)
            if !entry.record.sourceRelays.isEmpty {
                KeyPackageRelayList(relays: entry.record.sourceRelays)
            }
        }
    }
}

/// One other relay key package's rows.
struct KeyPackageInventoryRows: View {
    let entry: AccountKeyPackageInventoryEntryFfi
    var isPostQuantum: Bool = false
    var showsOwnershipStatus: Bool = true

    var body: some View {
        HStack(spacing: 8) {
            KeyPackageTypeBadge(isPostQuantum: isPostQuantum)
            if showsOwnershipStatus {
                Spacer(minLength: 8)
                Text(entry.localState.displayLabel)
                    .font(.callout)
                    .foregroundStyle(WNColor.backgroundContentSecondary)
            }
        }

        if !entry.record.keyPackageId.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            KeyPackageShortIdentifierRow(title: "d-tag", value: entry.record.keyPackageId)
        }
        KeyPackageShortIdentifierRow(title: L10n.string("Event"), value: entry.record.eventIdHex)

        if entry.record.publishedAt > 0 {
            SettingsValueRow(title: L10n.string("Published"), value: KeyPackageDisplay.date(entry.record.publishedAt))
        }

        KeyPackageSizeRow(bytes: entry.record.keyPackageBytes)

        if !entry.record.sourceRelays.isEmpty {
            KeyPackageRelayList(relays: entry.record.sourceRelays)
        }
    }
}

/// One relay event's rows, under the Relay Event History groups.
struct KeyPackageRelayEventRows: View {
    let event: AccountKeyPackageRelayEventFfi
    var isPostQuantum: Bool = false
    var isCurrent: Bool? = nil

    var body: some View {
        let current = isCurrent ?? event.isCurrent
        HStack(spacing: 8) {
            KeyPackageTypeBadge(isPostQuantum: isPostQuantum)
            Spacer(minLength: 8)
            Text(current ? L10n.string("Current") : L10n.string("Previous key"))
                .font(.callout)
                .foregroundStyle(WNColor.backgroundContentSecondary)
        }

        if !event.keyPackageId.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            KeyPackageShortIdentifierRow(title: "d-tag", value: event.keyPackageId)
        }
        KeyPackageShortIdentifierRow(title: L10n.string("Event"), value: event.eventIdHex)
        SettingsValueRow(title: L10n.string("Published"), value: KeyPackageDisplay.date(event.createdAt))
        KeyPackageSizeRow(bytes: event.keyPackageBytes)

        if !event.sourceRelays.isEmpty {
            KeyPackageRelayList(relays: event.sourceRelays)
        }
    }
}

/// A shortened monospaced identifier with a quiet trailing copy button that copies the full value.
struct KeyPackageShortIdentifierRow: View {
    let title: String
    let value: String

    private var trimmed: String {
        value.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var body: some View {
        SettingsSingleLineValueRow(title: title) {
            HStack(spacing: 6) {
                Text(trimmed.isEmpty ? L10n.string("Unknown") : DisplayText.short(trimmed, head: 8, tail: 8))
                    .font(.callout.monospaced())
                    .foregroundStyle(WNColor.backgroundContentSecondary)
                    .lineLimit(1)
                    .textSelection(.enabled)

                if !trimmed.isEmpty {
                    CopyToClipboardButton(
                        value: trimmed,
                        actionDescription: String(format: L10n.string("Copy %@"), title)
                    ) { isConfirming in
                        Image(systemName: isConfirming ? "checkmark" : "doc.on.doc")
                            .font(.caption)
                            .foregroundStyle(
                                isConfirming
                                    ? WNColor.intentionSuccessContent : WNColor.backgroundContentSecondary)
                    }
                    .buttonStyle(.borderless)
                }
            }
        }
        .accessibilityElement(children: .combine)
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

private extension KeyPackageSlotStatusFfi {
    var stableSlotID: String {
        [String(ciphersuite), slotIdHex ?? "", eventIdHex ?? ""].joined(separator: ":")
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
            KeyPackageActiveSlotRows(
                slot: KeyPackageSlotStatusFfi(
                    ciphersuite: 0x0020,
                    primary: false,
                    slotIdHex: "a1b2c3d4e5f60718293a4b5c6d7e8f90",
                    published: true,
                    eventIdHex: "fedcba9876543210fedcba9876543210fedcba9876543210fedcba9876543210",
                    publishedAt: 1_700_000_000,
                    replacementPending: false,
                    accountPqKeyHashHex: "0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef"
                ),
                matchingEntry: AccountKeyPackageInventoryEntryFfi(record: .preview, localState: .current)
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
                ),
                isPostQuantum: false,
                isCurrent: true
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
        keyPackageBytes: 5120,
        sourceRelays: ["wss://relay.example.com"],
        local: true,
        relay: true
    )
}
