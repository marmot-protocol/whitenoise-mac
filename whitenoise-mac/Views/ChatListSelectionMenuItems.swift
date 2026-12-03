import MarmotKit
import SwiftUI

/// The context menu of a chat that is part of a multi-selection (⌘-click, ⇧-click): what can be
/// done to every selected chat, as Finder and Mail act on a selection from its menu. Which actions
/// it offers follows `ChatListSelection`: Unarchive only when every selected chat is archived,
/// Unmute only when every one is muted, Leave whenever at least one can still be left, and Delete
/// in Leave's place when every selected chat is one already left (or whose group ended). Each of
/// those choices is read from the selected rows, so every action stays disabled until each
/// selected id has resolved to a row. Leave and Delete open the same confirmations as before
/// (`ChatListSelectionDialogs`).
struct ChatListSelectionMenuItems: View {
    @Environment(\.locale) private var locale
    @Environment(\.endingGroupIds) private var endingGroupIds
    let model: ChatListSelectionViewModel
    /// Resolves a selected id to its row, including chats outside the loaded window. The menu acts
    /// on every selected id; the rows only decide which actions it offers.
    let chat: (String) -> ChatItem?
    let archivedIds: Set<String>

    var body: some View {
        let ids = model.orderedSelection
        let selected = ids.compactMap(chat)
        let archiveAction = ChatListSelection.bulkArchiveAction(
            archivedFlags: selected.map { archivedIds.contains($0.id) }
        )
        let mutes = ChatListSelection.bulkMuteMutes(mutedFlags: selected.map(\.muted))
        // Archive/Unarchive, Mute/Unmute and Leave are chosen from the rows; until every selected
        // id has one, the choice would rest on part of the selection.
        let allResolved = !ids.isEmpty && selected.count == ids.count
        let leavable = ChatListSelection.leaveTargets(selected, endingGroupIds: endingGroupIds)
        let canLeave = allResolved && !leavable.isEmpty
        let canDelete = allResolved && ChatListSelection.canDeleteLocally(selected)

        // The count heads the menu, so it is plain which chats the actions reach.
        Section(L10n.plural("%lld selected", Int64(ids.count), locale: locale)) {
            Button {
                model.setArchived(archiveAction == .archive, groupIds: ids)
            } label: {
                ChatRowMenuLabel(action: archiveAction == .archive ? .archive : .unarchive)
            }
            .disabled(!allResolved)

            if mutes {
                Menu {
                    ForEach(ChatMuteDuration.allCases) { duration in
                        Button {
                            model.setMuted(duration, groupIds: ids)
                        } label: {
                            Label(L10n.string(duration.titleKey, locale: locale), systemImage: duration.systemImage)
                        }
                    }
                } label: {
                    ChatRowMenuLabel(action: .mute)
                }
                .disabled(!allResolved)
            } else {
                Button {
                    model.setMuted(nil, groupIds: ids)
                } label: {
                    ChatRowMenuLabel(action: .unmute)
                }
                .disabled(!allResolved)
            }

            Divider()

            // A confirmation follows either, so the names end in an ellipsis (M-30).
            if canDelete {
                Button(role: .destructive) {
                    model.requestDelete(selected)
                } label: {
                    Label { Text(L10n.string("Delete…", locale: locale)) } icon: { Image(nsImage: ChatRowMenuAction.deleteLocally.menuIcon) }
                }
            } else {
                Button(role: .destructive) {
                    model.requestLeave(selected)
                } label: {
                    Label { Text(L10n.string("Leave…", locale: locale)) } icon: { Image(nsImage: ChatRowMenuAction.leave.menuIcon) }
                }
                .disabled(!canLeave)
            }
        }
        .disabled(model.isBusy)
        .menuLabelIcons()
    }
}

#Preview("ChatListSelectionMenuItems") {
    let model = ChatListSelectionViewModel(accountRef: "preview", runtime: nil)
    let chats = Array(ChatItem.samples.prefix(3))
    model.updateVisibleChats(chats.map(\.id))
    model.begin(with: chats[0].id)
    model.toggle(chats[1].id)
    return Text(verbatim: "Right-click")
        .padding(40)
        .contextMenu {
            ChatListSelectionMenuItems(
                model: model,
                chat: { id in chats.first { $0.id == id } },
                archivedIds: []
            )
        }
}
