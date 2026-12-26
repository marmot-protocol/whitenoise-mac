//
//  FollowsGroupChanges.swift
//  whitenoise-mac
//

import MarmotKit
import SwiftUI

/// Which state of its group a chat shows, from MarmotKit's live header. It differs after every
/// change to the group, whoever made it: someone joined or left, or the admins, the timer or a
/// member's devices changed. A key for `.task(id:)` and `.onChange(of:)`.
struct GroupVersion: Equatable {
    let chatId: String
    let epoch: UInt64?
    let memberCount: UInt64?

    init(chatId: String, header: ConversationHeaderFfi?) {
        self.chatId = chatId
        epoch = header?.epoch
        memberCount = header?.memberCount
    }
}

/// Reads the open chat's group again whenever it changes, for what the app shows from its own reads:
/// the member count and timer in the header, Delete for Everyone for admins, the "@" list, and an
/// open Chat Info.
struct FollowsGroupChanges: ViewModifier {
    let workspace: WorkspaceState
    let chat: ChatItem
    let model: ConversationViewModel

    private struct ChatInfoKey: Equatable {
        let version: GroupVersion
        let isChanging: Bool
    }

    func body(content: Content) -> some View {
        let version = GroupVersion(chatId: chat.id, header: model.snapshot?.header)
        content
            .task(id: version) {
                await workspace.refreshConversationMetadata(for: chat)
            }
            // While a change of the user's own is running, Chat Info waits for it to end: a read
            // started meanwhile takes over from the change, whose result and error are then dropped.
            .onChange(of: ChatInfoKey(version: version, isChanging: workspace.hasInFlightGroupCommit)) {
                Task {
                    guard workspace.isGroupDetailsPresented, !workspace.hasInFlightGroupCommit else { return }
                    await workspace.loadGroupDetails(groupIdHex: chat.id)
                }
            }
    }
}
