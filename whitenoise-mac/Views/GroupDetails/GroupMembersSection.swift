//
//  GroupMembersSection.swift
//  whitenoise-mac
//
//  The roster in group info: Add Members, a search once the group is large, the first six
//  people, and "See all" for the rest. Ported from the iOS client's `membersSection`. Headed only
//  "Members": the hero above already gives the count.
//

import SwiftUI

struct GroupMembersSection: View {
    @Environment(WorkspaceState.self) private var workspace
    let members: [GroupMemberItem]
    /// Keyed by member id; a member without an entry draws initials.
    var avatars: [String: GroupMemberAvatar] = [:]
    let canInvite: Bool
    /// The account's live block list, for each row's Block User / Unblock User.
    var blockedUsersModel: BlockedUsersViewModel? = nil
    let onAddMembers: () -> Void

    @State private var query = ""
    @State private var isExpanded = false

    var body: some View {
        let list = GroupMemberList(members: members, query: query, isExpanded: isExpanded)

        SettingsSection(title: L10n.string("Members")) {
            if canInvite {
                Button(action: onAddMembers) {
                    Label(L10n.string("Add Members…"), systemImage: "person.badge.plus")
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .contentShape(.rect)
                }
                .buttonStyle(.plain)
            }

            if list.showsSearchField {
                MessagesSearchField(
                    text: $query,
                    accessibilityIdentifier: "group.details.members.search",
                    placeholder: L10n.string("Search members")
                )
            }

            if members.isEmpty {
                ContentUnavailableView(L10n.string("No members"), systemImage: "person.2.slash")
                    .frame(minHeight: 120)
            } else if list.visible.isEmpty {
                Text(L10n.string("No members match your search."))
                    .foregroundStyle(WNColor.backgroundContentSecondary)
            } else {
                ForEach(list.visible) { member in
                    GroupMemberRow(
                        member: member,
                        avatar: avatars[member.id] ?? GroupMemberAvatar(),
                        blockedUsersModel: blockedUsersModel
                    )
                }
                if list.isTruncated {
                    Button {
                        isExpanded = true
                    } label: {
                        Text(L10n.plural("See all %lld members", Int64(list.matching.count)))
                            .font(.callout.weight(.semibold))
                            .foregroundStyle(WNColor.backgroundContentPrimary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        // Each row's menu offers Follow or Unfollow only once the relationship is known. The same
        // network-free read of the account's follow list New Chat makes settles every member at
        // once, where the profile used to read one person as it opened.
        .task { await workspace.refreshFollowedAccounts() }
    }
}

#Preview {
    let members = (1...9).map { index in
        GroupMemberItem(
            id: "member-\(index)",
            displayName: index == 1 ? "You" : "Member \(index)",
            publishedDisplayName: nil,
            profileName: index == 1 ? "You" : "Member \(index)",
            npub: "npub1member\(index)",
            accountLabel: nil,
            isLocal: index == 1,
            isAdmin: index <= 2,
            isSelf: index == 1,
            canRemove: false,
            canPromote: false,
            canDemote: false
        )
    }

    Form {
        GroupMembersSection(members: members, canInvite: true, onAddMembers: {})
    }
    .formStyle(.grouped)
    .environment(WorkspaceState.preview())
    .environment(SessionState())
    .frame(width: 480, height: 620)
}
