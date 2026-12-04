//
//  GroupDetailsAdvancedSection.swift
//  whitenoise-mac
//
//  Group info's Advanced: the relays the group publishes to, folded away until asked for.
//

import SwiftUI

/// The relays, the one piece of technical detail iOS keeps on its details page, without the
/// developer section's diagnostic dump. The group's id is with the developer details.
struct GroupDetailsAdvancedSection: View {
    let relays: [String]
    @State private var showsRelays = false

    var body: some View {
        Section(L10n.string("Advanced")) {
            DetailsExpandableRow(title: L10n.string("Relays"), isExpanded: $showsRelays) {
                Text(relays.count, format: .number)
            }
            .disabled(relays.isEmpty)

            if showsRelays {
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
    }
}

/// A row that folds rows away under it: a body-weight title, an optional value, and a trailing
/// chevron that turns down while open — the trailing disclosure the section's other openable rows
/// use, rather than a leading triangle.
struct DetailsExpandableRow<Value: View>: View {
    let title: String
    @Binding var isExpanded: Bool
    @ViewBuilder var value: Value

    var body: some View {
        Button {
            withAnimation(.smooth(duration: 0.2)) { isExpanded.toggle() }
        } label: {
            LabeledContent {
                HStack(spacing: 6) {
                    value
                        .foregroundStyle(.secondary)
                    Image(systemName: "chevron.right")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.tertiary)
                        .rotationEffect(.degrees(isExpanded ? 90 : 0))
                }
            } label: {
                Text(title)
            }
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        // The rotating chevron says whether the rows are open; VoiceOver hears it as the value.
        .accessibilityValue(isExpanded ? L10n.string("Expanded") : L10n.string("Collapsed"))
    }
}

extension DetailsExpandableRow where Value == EmptyView {
    init(title: String, isExpanded: Binding<Bool>) {
        self.init(title: title, isExpanded: isExpanded) { EmptyView() }
    }
}

#Preview {
    Form {
        GroupDetailsAdvancedSection(relays: ["wss://relay.damus.io", "wss://nos.lol"])
    }
    .formStyle(.grouped)
    .environment(WorkspaceState.preview())
    .frame(width: 480, height: 260)
}
