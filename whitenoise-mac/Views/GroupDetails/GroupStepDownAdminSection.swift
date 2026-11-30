//
//  GroupStepDownAdminSection.swift
//  whitenoise-mac
//
//  Giving up your own admin rights, as a neutral row beside the other admin tools rather than
//  among the destructive actions at the foot of group info.
//

import SwiftUI

/// Step Down as Admin, behind its confirmation. Another admin can restore the role, so the row
/// stays neutral: `group_member_screen.dart` builds "remove admin role" as `outline` and keeps
/// `destructive` for removing someone from the group. The caller decides when it applies (an
/// admin of an active group, never a direct chat); the last admin sees it disabled, with the reason.
struct GroupStepDownAdminSection: View {
    @Environment(WorkspaceState.self) private var workspace
    @Environment(\.endingGroupIds) private var endingGroupIds
    @Environment(\.isBulkLeavingChats) private var isBulkLeavingChats
    @Environment(SessionState.self) private var session
    @State private var showsConfirmation = false
    let isLastAdmin: Bool

    private var isGroupCommitInFlight: Bool {
        GroupCommitGuard.isInFlight(
            workspace: workspace, endingGroupIds: endingGroupIds, isBulkLeavingChats: isBulkLeavingChats)
    }

    var body: some View {
        Section {
            Button {
                showsConfirmation = true
            } label: {
                Label(L10n.string("Step Down as Admin…"), systemImage: "star.slash")
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .disabled(isGroupCommitInFlight || isLastAdmin)
        } footer: {
            // The one lasting reason the row is dimmed, said beside it.
            if isLastAdmin {
                SettingsFooterText(L10n.string("Make another member an admin before stepping down."))
            }
        }
        .confirmationDialog(
            L10n.string("Step down as admin?"),
            isPresented: $showsConfirmation,
            titleVisibility: .visible
        ) {
            Button(L10n.string("Step Down"), role: .destructive) {
                Task {
                    await workspace.selfDemoteSelectedGroupAdmin(advisory: session.accountScope?.groupChangeAdvisory)
                }
            }
            .disabled(isGroupCommitInFlight)
            Button(L10n.string("Cancel"), role: .cancel) {}
        } message: {
            Text(L10n.string("You'll stay in the group, but another admin will need to restore your admin status."))
        }
    }
}

#Preview {
    Form {
        GroupStepDownAdminSection(isLastAdmin: false)
        GroupStepDownAdminSection(isLastAdmin: true)
    }
    .formStyle(.grouped)
    .environment(WorkspaceState.preview())
    .environment(SessionState())
    .frame(width: 320, height: 220)
}
