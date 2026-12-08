//
//  GroupMemberListViewModel.swift
//  whitenoise-mac
//
//  Group info's developer-mode Copy Member List: one copy at a time, its progress and its result.
//

import Foundation

/// Copies the open group's member list to the pasteboard as CSV (`GroupMemberListCSV`).
///
/// Group info owns one for as long as it shows a group. Closing it, or switching to another
/// group or account, calls `reset()`, which cancels a running copy so a result built for the
/// earlier group never reaches the pasteboard or the status line.
@MainActor
@Observable
final class GroupMemberListViewModel {
    private(set) var isCopying = false
    /// True after a copy reached the pasteboard, until the next copy or `reset()`.
    private(set) var didCopy = false
    /// Why the last copy failed. Nothing was copied.
    private(set) var errorMessage: String?
    @ObservationIgnored private var copyTask: Task<Void, Never>?

    /// Copies `snapshot`'s roster from group info. The workspace can change before group info's
    /// `reset()` runs, so the write is skipped unless group info still shows this group for the
    /// same account.
    func copy(snapshot: GroupDetailsSnapshot, workspace: WorkspaceState) {
        guard let client = workspace.client else { return }
        let accountId = workspace.activeAccountId
        let groupIdHex = snapshot.groupIdHex
        copy(
            members: snapshot.members.map {
                GroupMemberListMember(id: $0.id, npub: $0.npub, isAdmin: $0.isAdmin)
            },
            client: client,
            copyText: { [weak workspace] csv in
                guard let workspace, workspace.activeAccountId == accountId,
                    workspace.isGroupDetailsPresented,
                    workspace.groupDetailsSnapshot?.groupIdHex == groupIdHex
                else { return false }
                workspace.copyText(csv)
                return true
            }
        )
    }

    /// Reads each member's stored kind 0 profile (never a nickname) on the FFI queue, then hands
    /// the CSV to `copyText`, which returns whether it reached the pasteboard. A failed read stops
    /// the copy and sets `errorMessage`. Ignored while a copy is running or before the roster has
    /// loaded.
    func copy(
        members: [GroupMemberListMember],
        client: any MarmotRuntime,
        copyText: @escaping @MainActor (String) -> Bool
    ) {
        guard copyTask == nil, !members.isEmpty else { return }
        isCopying = true
        didCopy = false
        errorMessage = nil
        copyTask = Task {
            do {
                let csv = try await GroupMemberListCSV.csv(members: members) { id in
                    try await FFIExecutor.run { try client.userProfile(accountIdHex: id) }
                }
                try Task.checkCancellation()
                didCopy = copyText(csv)
            } catch {
                if !Task.isCancelled { errorMessage = UserFacingError.message(for: error) }
            }
            // After `reset()` this task no longer owns the state.
            guard !Task.isCancelled else { return }
            isCopying = false
            copyTask = nil
        }
    }

    /// Cancels a running copy without touching the pasteboard and clears the status.
    func reset() {
        copyTask?.cancel()
        copyTask = nil
        isCopying = false
        didCopy = false
        errorMessage = nil
    }
}
