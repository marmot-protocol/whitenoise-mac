//
//  GroupDetailsSettingsSection.swift
//  whitenoise-mac
//
//  Group info's Settings: the expired-message prune. The disappearing-message timer and archiving
//  are quick actions under the identity header (`GroupDetailsQuickActionsRow`).
//

import SwiftUI

struct GroupDetailsSettingsSection: View {
    @Environment(WorkspaceState.self) private var workspace
    let snapshot: GroupDetailsSnapshot

    var body: some View {
        // A local prune, not a group commit — so it stays available to a former member whose
        // history still holds expired messages. Only while the timer is on.
        if snapshot.disappearingMessagesEnabled {
            Section(L10n.string("Settings")) {
                Button {
                    Task { await workspace.secureDeleteExpiredMessages(groupIdHex: snapshot.groupIdHex) }
                } label: {
                    Label(L10n.string("Delete expired now"), systemImage: "trash")
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .disabled(workspace.isSecureDeletingExpired)
                .help(L10n.string("Securely prune already-expired messages on this device"))
            }
        }
    }
}
