//
//  GroupsInCommonViewModel.swift
//  whitenoise-mac
//
//  The groups somebody shares with you, as a direct chat's info and a person's profile list them.
//

import Foundation
import MarmotKit
import Observation

/// Pure decisions shared by every "Groups in Common" list.
enum GroupsInCommon {
    /// The groups that could be shared with someone, newest first. A direct chat is not a group
    /// you share with them (M-52), so its roster is never read, and a failure to read it never
    /// reports the list as incomplete.
    ///
    /// `excludingGroupIdHex` drops the conversation the list was opened from: the group whose
    /// details are already on screen is not a group "in common", it is the group you are in.
    static func candidates(from chats: [ChatItem], excludingGroupIdHex: String?) -> [ChatItem] {
        let excludedGroupId = excludingGroupIdHex?.nilIfBlank?.lowercased()
        return
            chats
            .filter {
                !$0.isDirect
                    && !$0.pendingConfirmation
                    && $0.selfMembership == .member
                    && $0.id.lowercased() != excludedGroupId
            }
            .sorted {
                let lhsDate = $0.updatedAt ?? .distantPast
                let rhsDate = $1.updatedAt ?? .distantPast
                if lhsDate != rhsDate { return lhsDate > rhsDate }
                return $0.title.localizedCaseInsensitiveCompare($1.title) == .orderedAscending
            }
    }

    /// The other person in a direct chat: the roster's one other member, else the chat row's peer.
    ///
    /// The roster is the authority on who is in the conversation; the row only knows its peer
    /// once chat-list enrichment has resolved them, and is nil before that. (It used to be read
    /// out of the avatar seed, which an MDK-presented row fills with a cache key — searching
    /// rosters for that found nobody, and chat info read "No groups in common".)
    static func directPeerAccountIdHex(
        resolvedPeerAccountIdHex: String?,
        members: [GroupMemberItem]
    ) -> String? {
        let others = members.filter { !$0.isSelf }
        if others.count == 1, let peer = others[0].id.nilIfBlank { return peer }
        return resolvedPeerAccountIdHex?.nilIfBlank
    }
}

/// Where a "Groups in Common" lookup reads from.
struct GroupsInCommonSource {
    /// Every conversation of the active account, archived ones included.
    let conversations: @MainActor () -> [ChatItem]
    /// Who is in each of these groups now, by group id. A group that could not be read is missing.
    let members: @MainActor (_ groupIdsHex: [String]) async -> [String: AppGroupMemberIdsFfi]
}

extension GroupsInCommonSource {
    static func workspace(_ workspace: WorkspaceState) -> Self {
        Self(
            conversations: { [weak workspace] in
                guard let workspace, let accountId = workspace.activeAccountId else { return [] }
                return (workspace.chatsByAccount[accountId] ?? [])
                    + (workspace.archivedChatsByAccount[accountId] ?? [])
            },
            members: { [weak workspace] groupIdsHex in
                guard let workspace, let client = workspace.client, let account = workspace.activeAccount
                else { return [:] }
                return await GroupMemberIds.read(
                    runtime: client, accountRef: account.accountRef, groupIdsHex: groupIdsHex)
            }
        )
    }
}

/// When a pane reads its Groups in Common: when it opens for a person, and again once whatever covered the
/// list is gone, because groups may have been joined or left there.
struct GroupsInCommonLoadKey: Equatable {
    let contactIdHex: String
    /// A person's profile or a sheet is on screen over the list.
    let isCovered: Bool
}

/// The groups shared with one person, as the pane that owns this lists them.
@MainActor
@Observable
final class GroupsInCommonViewModel {
    private(set) var groups: [ChatItem] = []
    /// True until somebody's groups have been read: only then may the list say there are none.
    private(set) var isLoading = true
    private(set) var hadFailures = false
    /// The lookup the list answers, so that reading it again leaves it on screen meanwhile.
    @ObservationIgnored private var shownLookup: String?

    /// Lists the groups shared with `contactIdHex` now.
    ///
    /// Driven by `.task(id:)`: a superseded load is cancelled, so it checks cancellation after its
    /// await instead of carrying a generation counter.
    func load(contactIdHex: String, excludingGroupIdHex: String?, from source: GroupsInCommonSource) async {
        let contactId = contactIdHex.lowercased()
        let lookup = "\(contactId)|\(excludingGroupIdHex?.lowercased() ?? "")"
        if shownLookup != lookup {
            shownLookup = lookup
            groups = []
            hadFailures = false
            isLoading = true
        }

        let candidates = GroupsInCommon.candidates(
            from: source.conversations(),
            excludingGroupIdHex: excludingGroupIdHex
        )
        let members = await source.members(candidates.map(\.id))
        guard !Task.isCancelled else { return }
        groups = candidates.filter { chat in
            members[chat.id]?.memberIdsHex.contains { $0.lowercased() == contactId } == true
        }
        hadFailures = candidates.contains { members[$0.id] == nil }
        isLoading = false
    }
}
