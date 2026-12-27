//
//  ReinitSuccessors.swift
//  whitenoise-mac
//
//  MDK upgrades a chat's encryption by replacing its group (a ReInit). The old id leaves the chat
//  list, and the chat goes on under its successor's, with the old messages in it.
//

import MarmotKit

nonisolated extension MarmotRuntime {
    /// The successors of those chats that MDK has replaced: it answers for an old id with the chat
    /// that took its place. A chat that is gone, or set aside in quarantine, has none. The ones in
    /// `unresolved` are to be asked about again: they could not be read, or MDK has them under their
    /// own id and the list they are missing from is older.
    func reinitSuccessors(
        ofChats groupIds: Set<String>, accountRef: String
    ) async -> (successors: [String: String], unresolved: Set<String>) {
        var successors: [String: String] = [:]
        var unresolved: Set<String> = []
        for groupId in groupIds {
            do {
                let answer = try await presentedChatListRow(accountRef: accountRef, groupIdHex: groupId)
                guard let currentId = answer?.row.groupIdHex else { continue }
                if currentId == groupId {
                    unresolved.insert(groupId)
                } else {
                    successors[groupId] = currentId
                }
            } catch {
                unresolved.insert(groupId)
            }
        }
        return (successors, unresolved)
    }
}
