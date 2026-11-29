import MarmotKit
import SwiftUI

/// Group details' actionable nudge to let each member's own linked devices join this chat.
/// Shown near identity while MDK answers `eligible` (to an admin, when every device in the chat
/// supports it), so even if an admin dismissed the conversation's top banner, Turn On stays
/// immediately reachable.
struct GroupLinkedDevicesSection: View {
    let model: GroupAccountDevicesViewModel
    @State private var confirming = false

    var body: some View {
        if model.isAvailable, model.activation == .eligible {
            Section {
                Button {
                    confirming = true
                } label: {
                    SettingsBusyLabel(
                        title: L10n.string("Turn On Linked Devices"),
                        systemImage: "laptopcomputer.and.iphone",
                        isBusy: model.isEnabling
                    )
                }
                .disabled(model.isEnabling)
                if let error = model.error {
                    Text(error)
                        .font(.callout)
                        .foregroundStyle(WNColor.backgroundContentDestructive)
                }
            } header: {
                Text(L10n.string("Linked Devices Are Ready"))
            } footer: {
                Text(GroupAccountDevicesPresentation.detailMessage(for: .eligible))
            }
            .confirmationDialog(L10n.string("Turn on linked devices for this chat?"), isPresented: $confirming) {
                Button(L10n.string("Turn On")) {
                    Task { await model.enable() }
                }
            } message: {
                Text(
                    L10n.string(
                        "Each member’s own linked devices can then join this chat without an admin. This can’t be turned off."
                    ))
            }
        }
    }
}

/// Quiet informational Linked Devices status row for all non-eligible states (On, Waiting for
/// updates, Admin required, Not supported), shown to every member in Group Info so anyone can
/// check whether the chat supports linked devices or why it is still waiting.
struct GroupLinkedDevicesStatusSection: View {
    let model: GroupAccountDevicesViewModel

    var body: some View {
        if model.isAvailable, let activation = model.activation, activation != .eligible {
            Section {
                LabeledContent {
                    Text(GroupAccountDevicesPresentation.statusLabel(for: activation))
                        .foregroundStyle(.secondary)
                } label: {
                    Label(L10n.string("Linked devices"), systemImage: "laptopcomputer.and.iphone")
                }
            } footer: {
                Text(GroupAccountDevicesPresentation.detailMessage(for: activation))
            }
        }
    }
}

#Preview("Eligible") {
    Form {
        GroupLinkedDevicesSection(model: .preview(.eligible))
    }
    .formStyle(.grouped)
    .frame(width: 480, height: 180)
}

#Preview("Informational statuses") {
    Form {
        GroupLinkedDevicesStatusSection(model: .preview(.alreadyEnabled))
        GroupLinkedDevicesStatusSection(model: .preview(.membersNeedUpdate))
        GroupLinkedDevicesStatusSection(model: .preview(.notAdmin))
        GroupLinkedDevicesStatusSection(model: .preview(.legacyGroup))
    }
    .formStyle(.grouped)
    .frame(width: 480, height: 360)
}
