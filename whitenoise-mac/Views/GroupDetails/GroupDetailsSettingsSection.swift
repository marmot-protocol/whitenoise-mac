//
//  GroupDetailsSettingsSection.swift
//  whitenoise-mac
//
//  Group info's Settings: the disappearing-message timer, the expired-message prune, and
//  archiving. Ported from the iOS client's `settingsSection`.
//

import SwiftUI

struct GroupDetailsSettingsSection: View {
    @Environment(WorkspaceState.self) private var workspace
    @Environment(\.endingGroupIds) private var endingGroupIds
    @Environment(\.isBulkLeavingChats) private var isBulkLeavingChats
    @Environment(SessionState.self) private var session
    @State private var isTimerPresented = false
    @State private var showArchiveConfirmation = false
    var isDirect = false
    let snapshot: GroupDetailsSnapshot
    let permissions: GroupDetailsPermissions

    private var isGroupCommitInFlight: Bool {
        GroupCommitGuard.isInFlight(
            workspace: workspace, endingGroupIds: endingGroupIds, isBulkLeavingChats: isBulkLeavingChats)
    }

    var body: some View {
        SettingsSection(
            title: L10n.string(isDirect ? "Chat Actions" : "Settings"),
            footer: L10n.string("Archiving hides the chat from your main list. It doesn't notify anyone.")
        ) {
            DetailsDisclosureRow(
                title: L10n.string("Disappearing messages"),
                systemImage: "timer",
                value: DisappearingMessageOption.option(for: snapshot.disappearingMessageSecs).label,
                action: permissions.canEditGroup ? { isTimerPresented = true } : nil
            )
            .disabled(isGroupCommitInFlight)
            .popover(isPresented: $isTimerPresented, arrowEdge: .trailing) {
                DisappearingTimerPopover(currentSeconds: snapshot.disappearingMessageSecs) { seconds in
                    isTimerPresented = false
                    Task {
                        await workspace.setDisappearingMessages(
                            groupIdHex: snapshot.groupIdHex, seconds: seconds,
                            advisory: session.accountScope?.groupChangeAdvisory)
                    }
                }
                .environment(\.locale, workspace.preferredLocale)
            }

            // A local prune, not a group commit — so it stays available to a former member whose
            // history still holds expired messages.
            if snapshot.disappearingMessagesEnabled {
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

            // Reversible, and drawn neutral in both directions — the other clients build it as
            // `outline`, not `destructive` (`group_info_screen.dart`).
            Button {
                showArchiveConfirmation = true
            } label: {
                Label(archiveTitle, systemImage: snapshot.archived ? "tray.and.arrow.up" : "archivebox")
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .disabled(workspace.isArchivingGroup)
        }
        .confirmationDialog(
            archiveQuestion,
            isPresented: $showArchiveConfirmation,
            titleVisibility: .visible
        ) {
            // No destructive role: archiving is reversible and notifies no one (M-31).
            Button(archiveActionTitle) {
                Task { await workspace.setSelectedGroupArchived(!snapshot.archived) }
            }
            Button(L10n.string("Cancel"), role: .cancel) {}
        } message: {
            // The explanation is about archiving; unarchiving needs none.
            if !snapshot.archived {
                Text(
                    L10n.string(
                        isDirect
                            ? "Archived chats are hidden from the active chat list."
                            : "Archived groups are hidden from the active chat list."
                    )
                )
            }
        }
    }

    /// A direct chat is a chat, not a group, in every archive label (M-8).
    private var archiveActionTitle: String {
        switch (isDirect, snapshot.archived) {
        case (true, true): L10n.string("Unarchive Chat")
        case (true, false): L10n.string("Archive Chat")
        case (false, true): L10n.string("Unarchive Group")
        case (false, false): L10n.string("Archive Group")
        }
    }

    private var archiveQuestion: String {
        switch (isDirect, snapshot.archived) {
        case (true, true): L10n.string("Unarchive this chat?")
        case (true, false): L10n.string("Archive this chat?")
        case (false, true): L10n.string("Unarchive this group?")
        case (false, false): L10n.string("Archive this group?")
        }
    }

    private var archiveTitle: String {
        if workspace.isArchivingGroup {
            return L10n.string(snapshot.archived ? "Unarchiving..." : "Archiving...")
        }
        return archiveActionTitle
    }
}
