//
//  GroupAddMembersSheet.swift
//  whitenoise-mac
//
//  A staging picker for inviting people to a group. It runs the same people search as the
//  compose flow's Choose members — contacts by name, people discovered through your network, or a
//  pasted NIP-05 / npub / profile link — then invites everyone staged in one commit.
//

import SwiftUI

struct GroupAddMembersSheet: View {
    @Environment(WorkspaceState.self) private var workspace
    @Environment(\.endingGroupIds) private var endingGroupIds
    @Environment(\.isBulkLeavingChats) private var isBulkLeavingChats
    @Environment(\.dismiss) private var dismiss
    /// Owned and hosted here: the window cannot show an alert from under this sheet.
    @State private var advisory = GroupChangeAdvisoryPrompter()
    /// The member picker's keyboard route (↑ / ↓ / Return from the search field), this sheet's own.
    @State private var keyboard = ComposePickerKeyboard()

    let existingMemberIds: Set<String>
    /// Whether the account blocked this account id hex. A blocked person is refused at Invite.
    let isBlocked: (String) -> Bool

    @State private var staged: [NewChatRecipient] = []
    @State private var inviteError: String?
    /// Who the core refused, said once, under the chips that show them dimmed.
    @State private var unreachableNotice: String?
    /// Invite is resolving a typed identifier. The fold-in resolves off the field's own lookup, so
    /// `isResolvingNewChat` doesn't cover it; this keeps a second press from inviting twice.
    @State private var isFoldingIdentifier = false
    /// This sheet's own Invite press, from resolving a typed identifier through the commit.
    @State private var isSubmitting = false
    /// The Invite press in flight. Cancelled when the sheet goes away: a press resolving an
    /// identifier outlives the sheet, and must not commit for a user who pressed Cancel or Escape
    /// meanwhile. Once `inviteMembers` is running the commit is already on its way, and the
    /// cancellation doesn't stop it.
    @State private var inviteTask: Task<Void, Never>?

    private var lockedMemberIds: Set<String> {
        Set(existingMemberIds.map { $0.lowercased() })
    }

    private var isGroupCommitInFlight: Bool {
        GroupCommitGuard.isInFlight(
            workspace: workspace, endingGroupIds: endingGroupIds, isBulkLeavingChats: isBulkLeavingChats)
    }

    /// This sheet's Invite is resolving a pasted identifier or committing. The recipients are
    /// fixed meanwhile, so the people shown are the people being invited. Group changes started
    /// elsewhere only disable Invite.
    private var isInviteInFlight: Bool {
        isSubmitting
    }

    /// Past the identifier lookup the commit is on its way and can't be called back, so the sheet
    /// stays up until it finishes.
    private var isCommitting: Bool {
        isSubmitting && !isFoldingIdentifier
    }

    var body: some View {
        MemberSearchResults(
            listAccessibilityIdentifier: "addMembers.list",
            keyboard: keyboard,
            isSelected: { hex in staged.contains { $0.accountIdHex == hex } },
            isLocked: { [lockedMemberIds] in lockedMemberIds.contains($0.lowercased()) },
            onToggle: toggle
        )
        .disabled(isInviteInFlight)
        .interactiveDismissDisabled(isCommitting)
        // The sheet's chrome sits in the list's safe area rather than stacked around it, so rows
        // stay crisp at rest and soften only once they actually scroll under the search field or
        // the footer, with no rule boxing the list in.
        .safeAreaInset(edge: .top, spacing: 0) {
            VStack(spacing: 0) {
                // The title sits on the sheet's own background; no hairline turns it into a title bar.
                GroupAddMembersHeader(onCancel: { dismiss() })
                VStack(spacing: 10) {
                    // Off `lastError`: the group details pane behind the sheet renders it for its own
                    // actions, so the search field must not paint a red line there, nor wipe one.
                    // Invite itself still goes through `inviteMembers`, which does both; that goes
                    // away with `lastError` as a global channel.
                    // Opening the sheet does not focus a field (M-31): the person clicks into it. The
                    // window's own automatic first responder is cleared too (`opensWithoutFieldFocus`).
                    MemberSearchField(
                        accessibilityIdentifier: "addMembers.search", keyboard: keyboard, reportsErrors: false,
                        showsPaste: true, autofocus: false,
                        onSubmitWithoutHighlight: {
                            if returnInvites { beginInvite() }
                        }
                    )
                    // The large pill (C15, M-81), the same "Name or npub" field New Chat and New
                    // Group show, with its Paste button.
                    .controlSize(.large)
                    // Invite has committed to the text it is resolving; an edit now would be
                    // ambiguous between "invite that one too" and "not that one". Focus comes back
                    // when the resolve ends, so an error can be fixed in place.
                    .disabled(isInviteInFlight)
                    // Absent, not reserved, while nothing is picked: the results list starts right
                    // under the field and the first chip eases the list down when it arrives.
                    if !staged.isEmpty {
                        SelectedMemberChips(members: staged, isDimmed: isUnreachable) { member in
                            staged.removeAll { $0.accountIdHex == member.accountIdHex }
                        }
                        .disabled(isInviteInFlight)
                        .transition(.opacity)
                    }
                }
                .animation(.snappy(duration: 0.2), value: staged.isEmpty)
                .padding(.horizontal, 20)
                // The results list's own top inset and section header supply the gap to Contacts.
                .padding(.bottom, 4)
                if let inviteError {
                    Text(inviteError)
                        .font(.caption)
                        .foregroundStyle(WNColor.backgroundContentDestructive)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 20)
                        .padding(.bottom, 6)
                }
                // Deliberately not the destructive style, and never shown alongside a red line saying
                // something different: who can't be added is an answer, not an error.
                if let unreachableNotice {
                    Text(unreachableNotice)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 20)
                        .padding(.bottom, 6)
                        .accessibilityIdentifier("addMembers.notOnWhiteNoise")
                }
            }
            .addMembersChromeBackground(edge: .top)
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            GroupAddMembersFooter(
                inviteLabel: inviteLabel,
                returnInvites: returnInvites,
                isInFlight: isInviteInFlight,
                isCancelDisabled: isCommitting,
                isDisabled: isInviteDisabled,
                onCancel: { dismiss() },
                onInvite: beginInvite
            )
            .addMembersChromeBackground(edge: .bottom)
        }
        .addMembersSoftScrollEdges()
        // A fixed height rather than one that follows the list: the results change with every
        // keystroke, and a sheet that resized as the person typed would move Invite under the
        // pointer. Sized for a handful of rows, so a short contact list leaves little empty space.
        .frame(width: 420, height: 460)
        .opensWithoutFieldFocus()
        // A fresh staging session asks the core again rather than inheriting marks from the last
        // sheet, which may have been a different group or a different day. The search starts empty
        // and is released on close, so no traversal outlives the sheet.
        .task {
            workspace.resetInviteRefusals()
            workspace.clearComposeSearch(preservingLastError: true)
            await workspace.refreshComposeContacts()
        }
        .groupChangeAdvisoryAlert(advisory)
        .onDisappear {
            advisory.cancelPending()
            inviteTask?.cancel()
            workspace.clearComposeSearch(preservingLastError: true)
        }
        // The error was about the text it was raised for; editing that text retires it.
        .onChange(of: workspace.newChatQuery) { inviteError = nil }
    }

    /// Staged people the core hasn't refused — the roster an invite would actually carry.
    private var reachableStaged: [NewChatRecipient] {
        workspace.reachableInviteRecipients(staged)
    }

    /// A pasted npub / NIP-05 / profile link / hex key still in the field. Invite folds it in, so
    /// one press works without clicking the resolved row first. A name search is not one: there is
    /// nothing to resolve, so it never enables Invite on its own.
    private var pendingIdentifier: String? {
        let query = workspace.newChatQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        return !query.isEmpty && workspace.looksLikeMemberRef(query) ? query : nil
    }

    private var isInviteDisabled: Bool {
        (reachableStaged.isEmpty && pendingIdentifier == nil) || isGroupCommitInFlight
            || workspace.isResolvingNewChat || isInviteInFlight
    }

    private func beginInvite() {
        guard !isInviteDisabled, inviteTask == nil else { return }
        inviteTask = Task {
            defer { inviteTask = nil }
            await inviteStaged()
        }
    }

    private var returnInvites: Bool {
        let query = workspace.newChatQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        return GroupInviteStaging.returnInvites(
            query: query, isIdentifier: pendingIdentifier != nil, hasHighlightedRow: keyboard.highlightedID != nil)
    }

    private var inviteLabel: String {
        let pendingAddsOne = GroupInviteStaging.pendingIdentifierAddsOne(
            isIdentifier: pendingIdentifier != nil,
            resolved: workspace.resolvedNewChatRecipient,
            to: staged,
            lockedMemberIds: lockedMemberIds,
            isBlocked: isBlocked
        )
        let count = reachableStaged.count + (pendingAddsOne && !reachableStaged.isEmpty ? 1 : 0)
        return count <= 1 ? L10n.string("Invite") : String(format: L10n.string("Invite %lld"), count)
    }

    private func isUnreachable(_ recipient: NewChatRecipient) -> Bool {
        workspace.unreachableInviteMemberIdHexes.contains(recipient.accountIdHex.lowercased())
    }

    private func toggle(_ recipient: NewChatRecipient) {
        if staged.contains(where: { $0.accountIdHex == recipient.accountIdHex }) {
            staged.removeAll { $0.accountIdHex == recipient.accountIdHex }
        } else {
            staged.append(recipient)
            // As `toggleComposeMember` does: the field is ready for the next paste.
            workspace.clearComposeSearch(preservingLastError: true)
        }
    }

    /// Fold in an identifier still typed in the field, then commit. Dismiss only on success.
    private func inviteStaged() async {
        let query = workspace.newChatQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        let isIdentifier = pendingIdentifier != nil
        guard !isFoldingIdentifier, !isSubmitting else { return }
        isSubmitting = true
        defer { isSubmitting = false }
        if isIdentifier { inviteError = nil }
        isFoldingIdentifier = true
        // Pressed inside the field's 250 ms debounce, this resolve and the field's own lookup both
        // run for the same text: two `refreshProfile` round-trips. Deliberate. Invalidating the
        // field's lookup wouldn't stop it (the debounced lookup hasn't started, so it starts after
        // the invalidate), and resolving through the field's generation would let that lookup
        // steal it and fold in nobody.
        let outcome = await GroupInviteStaging.foldPending(
            query: query,
            isIdentifier: isIdentifier,
            resolved: workspace.resolvedNewChatRecipient,
            // Leaves the field's lookup state and `lastError` alone.
            resolve: { try? await workspace.resolveNewChatRecipient(for: $0) },
            into: { staged },
            lockedMemberIds: lockedMemberIds,
            isBlocked: isBlocked,
            shouldCommit: { !Task.isCancelled }
        )
        isFoldingIdentifier = false
        guard case .staged(let roster) = outcome else {
            inviteError = outcome.errorMessage
            return
        }
        if isIdentifier {
            staged = roster
            // The field is disabled while the identifier resolves, but a result row picked meanwhile
            // clears it; only clear the text this press folded in.
            if workspace.newChatQuery.trimmingCharacters(in: .whitespacesAndNewlines) == query {
                workspace.clearComposeSearch(preservingLastError: true)
            }
        }
        guard !reachableStaged.isEmpty else { return }
        inviteError = nil
        unreachableNotice = nil
        // `inviteMembers` can refuse before it clears `lastError`, which may still hold the group
        // pane's own error; only an error this press raised is the sheet's to show.
        let errorBefore = workspace.lastError
        if await workspace.inviteMembers(staged, advisory: advisory) {
            dismiss()
            return
        }
        // One press learns every refusal, so this names all of them at once — and the plain error
        // line is kept for failures that aren't about who these people are.
        let refused = workspace.unreachableInviteRecipients(staged)
        unreachableNotice = unreachableMessage(for: refused)
        if unreachableNotice == nil {
            let raised = workspace.lastError != errorBefore ? workspace.lastError : nil
            inviteError = raised ?? L10n.string("Couldn't add members.")
        }
    }

    private func unreachableMessage(for refused: [NewChatRecipient]) -> String? {
        if refused.count > 1 {
            return L10n.plural(
                "%lld people here aren't on White Noise yet, so they can't be added.", Int64(refused.count))
        }
        if let only = refused.first {
            return String(
                format: L10n.string("%@ isn't on White Noise yet, so they can't be added."), only.title)
        }
        guard workspace.hasUnnamedInviteRefusal else { return nil }
        return L10n.string("Someone you picked isn't on White Noise yet, so they can't be added.")
    }
}

extension View {
    /// The native soft scroll edges under the sheet's chrome on macOS 26 and later.
    @ViewBuilder
    fileprivate func addMembersSoftScrollEdges() -> some View {
        if #available(macOS 26.0, *) {
            scrollEdgeEffectStyle(.soft, for: [.top, .bottom])
        } else {
            self
        }
    }

    /// Earlier systems draw no scroll edge effect, so the chrome takes the sheet's own background
    /// to keep rows from showing through it, and the list gets a rule under the search field.
    @ViewBuilder
    fileprivate func addMembersChromeBackground(edge: VerticalEdge) -> some View {
        if #available(macOS 26.0, *) {
            self
        } else {
            background(Color(nsColor: .windowBackgroundColor))
                .overlay(alignment: .bottom) {
                    if edge == .top { Divider() }
                }
        }
    }
}

private struct GroupAddMembersHeader: View {
    let onCancel: () -> Void

    var body: some View {
        HStack {
            Text(L10n.string("Add Members"))
                .font(.headline)
            Spacer()
        }
        .padding(.horizontal, 20)
        .padding(.top, 16)
        .padding(.bottom, 12)
    }
}

private struct GroupAddMembersFooter: View {
    let inviteLabel: String
    let returnInvites: Bool
    /// Shows a small spinner beside the buttons while Invite resolves or commits.
    let isInFlight: Bool
    let isCancelDisabled: Bool
    let isDisabled: Bool
    let onCancel: () -> Void
    let onInvite: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            Spacer()
            if isInFlight {
                ProgressView()
                    .controlSize(.small)
            }
            // One minimum for both, so the pair reads as matched capsules; it also keeps Invite from
            // jumping as its label grows with the count ("Invite 3").
            Button(role: .cancel, action: onCancel) {
                Text(L10n.string("Cancel")).frame(minWidth: 72)
            }
            .wnSecondaryButtonStyle()
            .keyboardShortcut(.cancelAction)
            .disabled(isCancelDisabled)

            Button(action: onInvite) {
                Text(inviteLabel).frame(minWidth: 72)
            }
            .keyboardShortcut(returnInvites ? .defaultAction : nil)
            .wnPrimaryButtonStyle()
            .disabled(isDisabled)
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 12)
    }
}

#Preview {
    GroupAddMembersSheet(existingMemberIds: [], isBlocked: { _ in false })
        .environment(WorkspaceState.preview())
        .environment(SessionState())
}
