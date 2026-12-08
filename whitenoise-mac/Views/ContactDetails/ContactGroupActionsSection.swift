//
//  ContactGroupActionsSection.swift
//  whitenoise-mac
//
//  A member's group commands on their profile opened from group info: Make Admin or Remove Admin
//  in a neutral section named after the group, and Remove from Group as a row of the profile's
//  terminal destructive section. Ported from the iOS client's `ProfileContentView.moderationSection`.
//

import SwiftUI

/// The neutral role change, under the name of the group it applies to, since the profile above
/// lists other groups the person shares.
struct ContactGroupActionsSection: View {
    let member: GroupMemberItem
    /// The open group's name, or a generic heading when it has none.
    let title: String
    let isBusy: Bool
    let isMutating: Bool
    let onPromote: () -> Void
    let onDemote: () -> Void

    /// The command this section started, so the spinner lands on its row: `isMutating` only says
    /// that *some* commit for this member is running, and a removal sets it too.
    @State private var pendingAction: ContactGroupAction?

    var body: some View {
        let actions = ContactGroupAction.actions(for: member)
        if actions.contains(.promote) || actions.contains(.demote) {
            SettingsSection(
                title: title,
                footer: member.isAdmin ? L10n.string("This person is a group admin.") : nil
            ) {
                if actions.contains(.promote) {
                    ContactGroupActionRow(
                        title: L10n.string("Make Admin"),
                        systemImage: "star",
                        isInProgress: isMutating && pendingAction == .promote,
                        action: { start(.promote, onPromote) }
                    )
                    .disabled(isBusy)
                }

                if actions.contains(.demote) {
                    ContactGroupActionRow(
                        title: L10n.string("Remove Admin"),
                        systemImage: "star.slash",
                        isInProgress: isMutating && pendingAction == .demote,
                        action: { start(.demote, onDemote) }
                    )
                    .disabled(isBusy)
                }
            }
            .onChange(of: isMutating) { _, isMutating in
                if !isMutating { pendingAction = nil }
            }
        }
    }

    private func start(_ action: ContactGroupAction, _ perform: () -> Void) {
        pendingAction = action
        perform()
    }
}

/// Remove from Group behind its confirmation, as a row of the profile's terminal destructive
/// section. The caller shows it only when the member's actions include removal.
struct ContactGroupRemoveRow: View {
    let member: GroupMemberItem
    let isBusy: Bool
    let isMutating: Bool
    let onRemove: () -> Void

    @State private var isConfirmingRemoval = false
    /// This row started the running commit, so the spinner is its own.
    @State private var isRemoving = false

    var body: some View {
        DetailsDestructiveRow(
            title: L10n.string("Remove from Group…"),
            systemImage: "minus.circle",
            isInProgress: isMutating && isRemoving
        ) {
            isConfirmingRemoval = true
        }
        .disabled(isBusy)
        .confirmationDialog(
            GroupMemberRemovalCopy.title(memberName: member.displayName),
            isPresented: $isConfirmingRemoval,
            titleVisibility: .visible
        ) {
            Button(L10n.string("Remove from Group"), role: .destructive) {
                isRemoving = true
                onRemove()
            }
            .disabled(isBusy)
            Button(L10n.string("Cancel"), role: .cancel) {}
        } message: {
            Text(
                String(
                    format: L10n.string("This removes %@ from the group."),
                    PeerDisplayText.templateFragment(member.displayName)))
        }
        .onChange(of: isMutating) { _, isMutating in
            if !isMutating { isRemoving = false }
        }
    }
}

/// The removal confirmation's title names the member (M-31), falling back to the generic question
/// when the name sanitizes to nothing. Shared with the member row's menu in group info.
enum GroupMemberRemovalCopy {
    static func title(memberName: String) -> String {
        let name = PeerDisplayText.templateFragment(memberName)
        guard !name.isEmpty else { return L10n.string("Remove this member?") }
        return String(format: L10n.string("Remove %@?"), name)
    }
}

/// A role change drawn as a plain form row, the way `GroupMembersSection` draws Add members.
private struct ContactGroupActionRow: View {
    let title: String
    let systemImage: String
    let isInProgress: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                Label(title, systemImage: systemImage)
                Spacer(minLength: 0)
                if isInProgress {
                    ProgressView()
                        .controlSize(.small)
                }
            }
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
    }
}

#Preview {
    let member = { (isAdmin: Bool) in
        GroupMemberItem(
            id: isAdmin ? "admin" : "member",
            displayName: isAdmin ? "Alice" : "Bob",
            publishedDisplayName: nil,
            profileName: isAdmin ? "Alice" : "Bob",
            npub: "npub1example",
            accountLabel: nil,
            isLocal: false,
            isAdmin: isAdmin,
            isSelf: false,
            canRemove: true,
            canPromote: !isAdmin,
            canDemote: isAdmin
        )
    }

    Form {
        ContactGroupActionsSection(
            member: member(false), title: "River Loop Weekend", isBusy: false, isMutating: false,
            onPromote: {}, onDemote: {}
        )
        ContactGroupActionsSection(
            member: member(true), title: "River Loop Weekend", isBusy: true, isMutating: true,
            onPromote: {}, onDemote: {}
        )
        Section {
            ContactGroupRemoveRow(member: member(false), isBusy: false, isMutating: false, onRemove: {})
        }
    }
    .formStyle(.grouped)
    .frame(width: 420, height: 420)
}
