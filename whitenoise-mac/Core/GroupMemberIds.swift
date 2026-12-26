//
//  GroupMemberIds.swift
//  whitenoise-mac
//
//  Who is in many groups at once, read inside the limits the core enforces.
//

import MarmotKit

/// The members and admins of the account's groups, for the lists that look through all of them.
///
/// Nothing tells the app when a group changes whose chat is not open, so these lists ask each time they
/// are shown instead of keeping a copy. The core answers from memory and looks up nobody's profile.
nonisolated enum GroupMemberIds {
    /// `MAX_GROUP_MEMBER_IDS_PAGE_SIZE` in mdk's `marmot-app`. A longer page is refused whole.
    static let maxPageGroups = 100

    /// Answers by the group id asked for. A group that cannot be read is left out.
    static func read(
        runtime: any MarmotRuntime, accountRef: String, groupIdsHex: [String]
    ) async -> [String: AppGroupMemberIdsFfi] {
        var found: [String: AppGroupMemberIdsFfi] = [:]
        for start in stride(from: 0, to: groupIdsHex.count, by: maxPageGroups) where !Task.isCancelled {
            let page = Array(groupIdsHex[start..<min(start + maxPageGroups, groupIdsHex.count)])
            if let answers = try? await runtime.groupMemberIdsPage(accountRef: accountRef, groupIdsHex: page) {
                for (groupIdHex, members) in zip(page, answers) { found[groupIdHex] = members }
                continue
            }
            // One group the core no longer holds fails its whole page, so ask for each on its own.
            for groupIdHex in page where !Task.isCancelled {
                found[groupIdHex] = try? await runtime.groupMemberIdsPage(
                    accountRef: accountRef, groupIdsHex: [groupIdHex]
                ).first
            }
        }
        return found
    }
}
