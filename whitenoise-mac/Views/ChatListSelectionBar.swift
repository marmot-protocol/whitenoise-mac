import MarmotKit
import SwiftUI

/// The bar under the chat list in selection mode: what can be done to every selected chat — the
/// Mac's counterpart to iOS's `ChatListSelectionBar`. Which actions it offers follows
/// `ChatListSelection`: Unarchive only when every selected chat is archived, Unmute only when every
/// one is muted, Leave whenever at least one can still be left, and Delete in Leave's place when
/// every selected chat is one already left (or whose group ended). Each of those choices is read
/// from the selected rows, so every action stays disabled until each selected id has resolved to
/// a row.
struct ChatListSelectionBar: View {
    @Environment(\.locale) private var locale
    @Environment(\.endingGroupIds) private var endingGroupIds
    let model: ChatListSelectionViewModel
    /// Resolves a selected id to its row, including chats outside the loaded window. The bar acts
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

        // The count and the busy spinner sit in the Select All row at the top of the list. The
        // actions are named, not bare symbols, so Leave never reads as another Archive. Borderless
        // text on the bar's one glass surface: no capsules inside the capsule.
        HStack(spacing: 0) {
            ChatListSelectionActionButton(
                title: L10n.string(archiveAction == .archive ? "Archive" : "Unarchive", locale: locale),
                systemImage: archiveAction == .archive ? "archivebox" : "tray.and.arrow.up",
                identifier: "chat.selection.archive"
            ) {
                model.setArchived(archiveAction == .archive, groupIds: ids)
            }
            .disabled(!allResolved)

            if mutes {
                ChatListSelectionMuteButton { duration in
                    model.setMuted(duration, groupIds: ids)
                }
                .disabled(!allResolved)
            } else {
                ChatListSelectionActionButton(
                    title: L10n.string("Unmute", locale: locale),
                    systemImage: "bell",
                    identifier: "chat.selection.unmute"
                ) {
                    model.setMuted(nil, groupIds: ids)
                }
                .disabled(!allResolved)
            }

            if canDelete {
                ChatListSelectionActionButton(
                    // A confirmation follows, so the name ends in an ellipsis (M-30).
                    title: L10n.string("Delete…", locale: locale),
                    systemImage: "trash",
                    identifier: "chat.selection.delete"
                ) {
                    model.requestDelete(selected)
                }
            } else {
                ChatListSelectionActionButton(
                    title: L10n.string("Leave…", locale: locale),
                    systemImage: "rectangle.portrait.and.arrow.right",
                    identifier: "chat.selection.leave"
                ) {
                    model.requestLeave(selected)
                }
                .disabled(!canLeave)
            }
        }
        .frame(maxWidth: .infinity)
        .disabled(model.isBusy)
        .padding(.horizontal, MessagesLayout.chatRowSelectionPadding)
        // The switcher's own surface, height and insets: it takes the profile switcher's foot slot
        // while selecting, so the slot keeps one silhouette and material, and rows scrolling under
        // the foot never show through the actions. The bar has no vertical padding of its own: each
        // control fills the bar's full height, so a click anywhere on a visible cell lands on it.
        .sidebarFootGlass()
        .padding(.horizontal, MessagesLayout.sidebarListRowInset)
        .padding(.top, 8)
        .padding(.bottom, SidebarProfileSwitcherView.footBottomPadding)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("chat.selection.bar")
    }
}

/// Borderless text button for a bulk action in the chat-list selection bar, sharing the bar's
/// width equally with the others so longer names (Unarchive, Unmute, Delete…) keep their room. Leave
/// and Delete are neutral here, as in a row's menu; the confirmation that follows carries the red
/// destructive button (M-22, M-31).
private struct ChatListSelectionActionButton: View {
    let title: String
    let systemImage: String
    let identifier: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Label(title, systemImage: systemImage)
                .labelStyle(.titleOnly)
                .lineLimit(1)
                // The bar's full height inside the hit area, not around it.
                .frame(maxWidth: .infinity, minHeight: MessagesLayout.sidebarFootBarHeight)
                .contentShape(Rectangle())
        }
        .buttonStyle(.borderless)
        .foregroundStyle(.primary)
        .controlSize(.regular)
        .frame(maxWidth: .infinity)
        .accessibilityIdentifier(identifier)
    }
}

/// Native Mute duration menu in the chat-list selection bar, matching a row's Mute submenu.
private struct ChatListSelectionMuteButton: View {
    @Environment(\.locale) private var locale
    let mute: (ChatMuteDuration) -> Void

    var body: some View {
        Menu {
            ForEach(ChatMuteDuration.allCases) { duration in
                Button {
                    mute(duration)
                } label: {
                    Label(L10n.string(duration.titleKey, locale: locale), systemImage: duration.systemImage)
                }
            }
        } label: {
            // Primary ink and the whole cell, like Archive and Leave…: the borderless menu style
            // dimmed the title to secondary and took clicks only on its own label. The chevron is
            // the visible indicator that it opens the durations rather than muting at once.
            HStack(spacing: 4) {
                Text(L10n.string("Mute", locale: locale))
                    .lineLimit(1)
                Image(systemName: "chevron.down")
                    .font(.caption2.weight(.semibold))
                    .accessibilityHidden(true)
            }
            .foregroundStyle(.primary)
            // The bar's full height inside the hit area, like Archive and Leave….
            .frame(maxWidth: .infinity, minHeight: MessagesLayout.sidebarFootBarHeight)
            .contentShape(Rectangle())
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .controlSize(.regular)
        .frame(maxWidth: .infinity)
        .accessibilityIdentifier("chat.selection.mute")
    }
}

#Preview("ChatListSelectionBar") {
    let model = ChatListSelectionViewModel(accountRef: "preview", runtime: nil)
    ChatListSelectionBar(model: model, chat: { _ in nil }, archivedIds: [])
        .frame(width: 280)
}

#Preview("ChatListSelectionBar — left chats") {
    let model = ChatListSelectionViewModel(accountRef: "preview", runtime: nil)
    let left = ChatItem(
        id: "left",
        title: "Book club",
        subtitle: "",
        preview: "",
        updatedAt: nil,
        avatarSeed: "left",
        pictureURL: nil,
        unreadCount: 0,
        selfMembership: .left
    )
    model.begin(with: left.id)
    return ChatListSelectionBar(model: model, chat: { $0 == left.id ? left : nil }, archivedIds: [])
        .frame(width: 280)
}
