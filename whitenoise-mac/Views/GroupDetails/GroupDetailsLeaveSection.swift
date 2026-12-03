//
//  GroupDetailsLeaveSection.swift
//  whitenoise-mac
//
//  The foot of group info: one destructive section for leaving or removing the chat, an admin's
//  local delete, ending the group, and last, blocking a direct chat's person. Each row carries its
//  own explanation beneath it.
//

import SwiftUI

struct GroupDetailsLeaveSection: View {
    @Environment(WorkspaceState.self) private var workspace
    @Environment(\.endingGroupIds) private var endingGroupIds
    @Environment(\.isBulkLeavingChats) private var isBulkLeavingChats
    @Environment(SessionState.self) private var session
    @State private var showEndGroupConfirmation = false
    let chat: ChatItem
    let snapshot: GroupDetailsSnapshot
    /// The open conversation's model, which runs a blocked leave's cancel.
    var conversationModel: ConversationViewModel?
    let disbandModel: GroupDisbandViewModel
    /// Set for an admin: the model behind Delete Local Group, which joins this section.
    var localDeleteModel: GroupSafetyViewModel? = nil
    /// Resets the local delete's alert, progress and error for a new chat or account.
    var localDeleteIdentity = ""
    /// Runs after MDK confirms the local delete, to close the pane.
    var onLocalGroupForgotten: () -> Void = {}
    /// A direct chat's Block User, drawn last in this section (built with `drawsWithoutSection`).
    /// Left nil once the person is blocked: the neutral Unblock then has a section of its own.
    var blockControl: ContactBlockingSection? = nil

    /// The snapshot's disband state, with an End Group MDK accepted but has not projected yet.
    private var disband: GroupDisbandState { disbandModel.reconciled(snapshot.disband) }

    /// This group's End Group run is in flight. The scope's set as well as the model's flag: leaving
    /// the chat mid-run re-creates the model, and the run it started is still going.
    private var isEndingThisGroup: Bool {
        disbandModel.isEnding || endingGroupIds.contains(snapshot.groupIdHex)
    }

    private var isLeaving: Bool { workspace.leavingChatId == snapshot.groupIdHex }
    private var isRemoving: Bool { workspace.deletingChatId == snapshot.groupIdHex }

    private var isGroupCommitInFlight: Bool {
        GroupCommitGuard.isInFlight(
            workspace: workspace, endingGroupIds: endingGroupIds, isBulkLeavingChats: isBulkLeavingChats)
    }

    /// Under Leave or Remove From This Device: what the leave still needs, or what removing an
    /// ended chat does. Sourced from the shared policy so it and the row menu's alert cannot drift
    /// apart. `leaveGuidance` rather than `leaveBlocker` because the sole admin of a group with
    /// someone to promote is not blocked — they are one extra step from leaving, and this says
    /// which step.
    private var leaveCaption: String? {
        if disband.lifecycle == .ended {
            return L10n.string("Deletes this chat's local history from this device.")
        }
        guard !snapshot.pendingConfirmation else { return nil }
        return snapshot.leaveGuidance(disband: disband)?.message
    }

    /// End Group appears when it can run, while it runs, or disabled with the reason it cannot —
    /// members on old clients. A disabled row with nothing beneath it would explain nothing.
    private var showsEndGroup: Bool {
        guard disband.showsEndGroup, !chat.isDirect else { return false }
        return disband.canEndGroup || disband.blockerMessage(members: snapshot.members) != nil || isEndingThisGroup
    }

    var body: some View {
        Section {
            if BlockedLeavePresentation.isBlocked(
                leaveRequestPending: snapshot.leaveRequestPending, leaveBlocked: snapshot.leaveBlocked)
            {
                BlockedLeaveNotice(
                    canCancel: snapshot.canCancelLeave && conversationModel != nil,
                    isCancelling: conversationModel?.isCancellingLeave == true,
                    failure: conversationModel?.cancelLeaveFailure,
                    onCancel: {
                        Task {
                            await conversationModel?.cancelBlockedLeave {
                                await workspace.loadGroupDetails(groupIdHex: snapshot.groupIdHex)
                            }
                        }
                    }
                )
            }

            // Leave / Delete come from the same policy the sidebar row menu uses, so the two
            // surfaces cannot disagree on which is legal. Membership is very nearly the whole
            // rule: a member is offered the leave even when eligibility will block it, and
            // `prepareSelectedChatLeave` either explains the block or resolves it — with the
            // successor picker for a sole admin who has someone to promote. The one exception is
            // an account alone in a chat it cannot leave, which this pane can see from the roster
            // and so offers the local delete outright.
            // Read against the reconciled state: an accepted End Group the snapshot has not
            // caught up with already rules the leave out.
            switch snapshot.destructiveAction(disband: disband) {
            // An invitation not yet accepted is answered under the conversation, not left from here.
            case .leave where snapshot.pendingConfirmation:
                EmptyView()

            case .leave:
                DetailsDestructiveRow(
                    title: isLeaving
                        ? L10n.string("Leaving…") : L10n.string(chat.isDirect ? "Leave Chat…" : "Leave Group…"),
                    systemImage: "rectangle.portrait.and.arrow.right",
                    isInProgress: isLeaving,
                    caption: leaveCaption
                ) {
                    Task { await workspace.prepareSelectedChatLeave() }
                }
                .disabled(
                    workspace.leavingChatId != nil
                        || workspace.preparingChatLeaveId != nil
                        || workspace.handingOffAdminChatId != nil
                        || endingGroupIds.contains(snapshot.groupIdHex))

            case .deleteLocally:
                DetailsDestructiveRow(
                    title: isRemoving ? L10n.string("Removing…") : L10n.string("Remove From This Device…"),
                    systemImage: "trash.slash",
                    isInProgress: isRemoving,
                    caption: leaveCaption
                ) {
                    workspace.requestSelectedChatLocalDelete()
                }
                // Progress is per-chat, but the guard in `deleteGroupLocally` is global, so the
                // affordance stays disabled for any in-flight delete.
                .disabled(workspace.isDeletingGroupLocally)
                .help(L10n.string("Delete this conversation locally without notifying the group"))

            case nil:
                EmptyView()
            }

            if let localDeleteModel {
                DeleteLocalGroupRow(
                    model: localDeleteModel, groupName: snapshot.customName, onForgotten: onLocalGroupForgotten
                )
                // A new chat or account starts with no alert, progress or error left over.
                .id(localDeleteIdentity)
            }

            // Ending the group is the most destructive action and sits last. Offered to a group's
            // admins only, never in a direct chat, and stays on screen (disabled) when members on
            // old clients hold it back, so the row can say who has to update.
            if showsEndGroup {
                DetailsDestructiveRow(
                    title: isEndingThisGroup ? L10n.string("Ending Group…") : L10n.string("End Group…"),
                    systemImage: "xmark.circle",
                    isInProgress: isEndingThisGroup,
                    caption: disband.blockerMessage(members: snapshot.members)
                ) {
                    showEndGroupConfirmation = true
                }
                .disabled(
                    !disband.canEndGroup || disbandModel.isBusy || isGroupCommitInFlight)
            }

            // A direct chat's person comes after the chat itself, the order the pushed profile
            // uses: what happens to this conversation first, then what happens to them.
            if let blockControl {
                blockControl
            }
        }
        .onChange(of: snapshot.disband, initial: true) { _, reported in
            disbandModel.snapshotDidChange(reported)
        }
        .confirmationDialog(
            GroupDisbandPresentation.confirmationTitle,
            isPresented: $showEndGroupConfirmation,
            titleVisibility: .visible
        ) {
            Button(L10n.string("End Group"), role: .destructive) {
                // The model owns the whole run — the in-flight guard, both commits and the
                // read-back — so this surface only asks.
                Task {
                    await disbandModel.endGroup(
                        disband, advisory: session.accountScope?.groupChangeAdvisory)
                }
            }
            Button(L10n.string("Cancel"), role: .cancel) {}
        } message: {
            Text(GroupDisbandPresentation.confirmationMessage)
        }
        .alert(
            disbandModel.alert?.title ?? "",
            isPresented: Binding(
                get: { disbandModel.alert != nil },
                set: { presented in
                    if !presented { disbandModel.alert = nil }
                }
            ),
            presenting: disbandModel.alert
        ) { _ in
            Button(L10n.string("OK"), role: .cancel) {}
        } message: { alert in
            Text(alert.message)
        }
        // The leave and local-delete confirmations are not declared here: both actions are also
        // offered from the sidebar row menu, and they share the one dialog installed by
        // `chatDestructiveActionsConfirmation()` in `ContentView` so each has a single wording.
    }
}
