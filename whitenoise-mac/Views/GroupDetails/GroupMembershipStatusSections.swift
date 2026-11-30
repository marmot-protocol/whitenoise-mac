//
//  GroupMembershipStatusSections.swift
//  whitenoise-mac
//
//  Where the reader stands in the group when that is not simply "a member": an invitation still
//  waiting for an answer, or a membership that has ended.
//

import SwiftUI

struct GroupMembershipStatusSections: View {
    @Environment(WorkspaceState.self) private var workspace
    let snapshot: GroupDetailsSnapshot

    var body: some View {
        // The invitation is answered where the conversation shows it (M-6); here it is only a
        // status, so the pane does not offer a second Accept and Decline.
        if snapshot.pendingConfirmation {
            Section(L10n.string("Invitation")) {
                Text(invitationStatus)
                    .foregroundStyle(WNColor.backgroundContentSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }

        if let endedDescription = snapshot.selfMembership.endedDescription {
            Section(L10n.string("Membership")) {
                Label {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(endedDescription)
                            .font(.callout.weight(.semibold))

                        Text(ChatSelfMembership.endedHistoryExplanation)
                            .font(.callout)
                            .foregroundStyle(WNColor.backgroundContentSecondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                } icon: {
                    Image(systemName: snapshot.selfMembership.endedSymbolName ?? "")
                        .foregroundStyle(WNColor.backgroundContentSecondary)
                }
            }
        }
    }

    /// Who sent the invitation when that is known, else that one is pending.
    private var invitationStatus: String {
        guard let inviter = workspace.inviterDisplayName(forGroupIdHex: snapshot.groupIdHex) else {
            return L10n.string("Invite pending")
        }
        return String(
            format: L10n.string("%@ invited you to a secure chat."), PeerDisplayText.templateFragment(inviter))
    }
}
