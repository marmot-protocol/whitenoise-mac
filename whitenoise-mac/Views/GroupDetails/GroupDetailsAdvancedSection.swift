//
//  GroupDetailsAdvancedSection.swift
//  whitenoise-mac
//
//  Group info's Advanced: the relays the group publishes to, and its id.
//

import SwiftUI

/// The two pieces of technical detail iOS keeps on its details page — the group's relays and
/// its id — without the developer section's full diagnostic dump.
struct GroupDetailsAdvancedSection: View {
    let relays: [String]
    let groupIdHex: String
    @State private var showsRelays = false

    var body: some View {
        // One row style: body-weight titles from the same text edge, with Relays' disclosure on
        // the trailing edge like the section's other openable rows rather than a leading triangle.
        Section(L10n.string("Advanced")) {
            Button {
                withAnimation(.smooth(duration: 0.2)) { showsRelays.toggle() }
            } label: {
                LabeledContent {
                    HStack(spacing: 6) {
                        Text(relays.count, format: .number)
                            .foregroundStyle(.secondary)
                        Image(systemName: "chevron.right")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(.tertiary)
                            .rotationEffect(.degrees(showsRelays ? 90 : 0))
                    }
                } label: {
                    Text(L10n.string("Relays"))
                }
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .disabled(relays.isEmpty)
            // The rotating chevron says whether the list is open; VoiceOver hears it with the count.
            .accessibilityValue(
                "\(relays.count.formatted()), \(showsRelays ? L10n.string("Expanded") : L10n.string("Collapsed"))"
            )

            if showsRelays {
                ForEach(relays, id: \.self) { relay in
                    Text(relay)
                        .font(.system(.callout, design: .monospaced))
                        .foregroundStyle(WNColor.backgroundContentSecondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .textSelection(.enabled)
                }
            }

            GroupDiagnosticsValueRow(title: L10n.string("Group ID"), value: groupIdHex, titleFont: .body)
        }
    }
}

#Preview {
    Form {
        GroupDetailsAdvancedSection(
            relays: ["wss://relay.damus.io", "wss://nos.lol"],
            groupIdHex: "8f3c1a0b9e2d4c6f8a1b3c5d7e9f0a2b4c6d8e0f1a3b5c7d9e1f3a5b7c9d1e3f"
        )
    }
    .formStyle(.grouped)
    .environment(WorkspaceState.preview())
    .frame(width: 480, height: 260)
}
