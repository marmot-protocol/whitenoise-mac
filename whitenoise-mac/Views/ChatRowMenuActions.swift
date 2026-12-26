import MarmotKit
import SwiftUI

/// One action in a chat row's right-click menu — the Mac's counterpart to the iOS chat list's
/// swipe actions.
///
/// Only the most-used actions carry a symbol (M-30): read state, Pin, Mute and Archive. They are
/// plain SF Symbols, which a menu draws as templates in its own monochrome (M-11, M-22). Select,
/// Leave and Delete are text only.
///
/// The conversation's `⋯` menu and the menu bar's Conversation menu use the same labels for the
/// actions they share with the row menu (K03, #1418).
nonisolated enum ChatRowMenuAction: String, CaseIterable, Identifiable, Sendable {
    case markRead
    case markUnread
    case clearUnread
    case mute
    case unmute
    case pin
    case unpin
    case archive
    case unarchive
    case leave
    case deleteLocally

    var id: String { rawValue }

    /// `nil` for a text-only item.
    var systemImage: String? {
        switch self {
        case .markRead: "message"
        case .markUnread: "message.badge"
        case .clearUnread: "message"
        case .mute: "bell.slash"
        case .unmute: "bell"
        case .pin: "pin"
        case .unpin: "pin.slash"
        case .archive: "archivebox"
        case .unarchive: "tray.and.arrow.up"
        case .leave, .deleteLocally: nil
        }
    }

    var titleKey: String {
        switch self {
        case .markRead: "Mark as Read"
        case .markUnread: "Mark as Unread"
        case .clearUnread: "Clear Unread Reminder"
        case .mute: "Mute"
        case .unmute: "Unmute"
        case .pin: "Pin"
        case .unpin: "Unpin"
        case .archive: "Archive"
        case .unarchive: "Unarchive"
        // Both open an alert (or, for a sole admin leaving, the handoff sheet) before anything
        // changes, hence the ellipsis (M-30).
        case .leave: "Leave Chat…"
        case .deleteLocally: "Delete From This Device…"
        }
    }
}

/// A menu item's label: the action's title, beside its template symbol when it has one.
///
/// `locale` is for menus built outside the window's view hierarchy (the menu bar), whose
/// environment locale is the system's, not the app's.
///
/// The label asks for its symbol explicitly: a menu in the window's toolbar draws a `Label` as its
/// title only, so the conversation's `⋯` menu showed no symbol without it (#1418).
struct ChatRowMenuLabel: View {
    @Environment(\.locale) private var environmentLocale
    let action: ChatRowMenuAction
    var locale: Locale? = nil

    var body: some View {
        let locale = locale ?? environmentLocale
        if let systemImage = action.systemImage {
            Label(L10n.string(action.titleKey, locale: locale), systemImage: systemImage)
                .labelStyle(.titleAndIcon)
        } else {
            Text(L10n.string(action.titleKey, locale: locale))
        }
    }
}

#Preview("ChatRowMenuLabel") {
    VStack(alignment: .leading, spacing: 8) {
        ForEach(ChatRowMenuAction.allCases) { action in
            ChatRowMenuLabel(action: action)
                .labelStyle(.titleAndIcon)
        }
    }
    .padding()
}

/// Shared account and chat operations for the clicked row and the selected conversation.
struct ChatMenuActions {
    let workspace: WorkspaceState
    let chat: ChatItem

    var canChangePreferences: Bool { !workspace.isMutatingChatPreferences(chat) }
    var canArchive: Bool { workspace.archivingChatId == nil }

    func setArchived(_ archived: Bool) async {
        guard canArchive else { return }
        guard await !workspace.setChatArchived(chat, archived: archived) else { return }
        // Chat Info draws `lastError` beside its own Archive button; a menu has only the banner.
        workspace.setBackgroundStatus(workspace.lastError)
    }

    func canPerformDestructive(_ action: ChatDestructiveActions.Action, endingGroupIDs: Set<String>) -> Bool {
        switch action {
        case .leave:
            workspace.leavingChatId == nil
                && workspace.preparingChatLeaveId == nil
                && workspace.handingOffAdminChatId == nil
                && !endingGroupIDs.contains(chat.id)
        case .deleteLocally:
            !workspace.isDeletingGroupLocally
        }
    }

    func requestDeleteLocally(endingGroupIDs: Set<String>) {
        guard canPerformDestructive(.deleteLocally, endingGroupIDs: endingGroupIDs) else { return }
        workspace.requestChatLocalDelete(for: chat)
    }

    func requestLeave(endingGroupIDs: Set<String>) async {
        guard canPerformDestructive(.leave, endingGroupIDs: endingGroupIDs) else { return }
        await workspace.prepareChatLeave(for: chat)
    }

    /// Explicitly marks `chat` as read from the Conversation menu using `conversation`'s
    /// authoritative tail snapshot, advancing MDK's read position and clearing any manual unread
    /// reminder. Surfaces fetch and commit failures in the messenger's status banner.
    func markAsRead(conversation: ConversationViewModel) async {
        guard let client = workspace.client,
            let activeAccount = workspace.activeAccount,
            canChangePreferences
        else { return }
        let accountId = activeAccount.id
        workspace.mutatingChatPreferenceIds.insert(chat.id)
        defer { workspace.mutatingChatPreferenceIds.remove(chat.id) }
        do {
            if conversation.snapshot?.hasMoreAfter == true {
                await conversation.returnToLatest()
                guard workspace.activeAccountId == accountId else { return }
            }
            guard let snapshot = conversation.snapshot, !snapshot.hasMoreAfter else {
                let message: String? =
                    switch conversation.error {
                    case .unavailable(let text):
                        text
                    case .staleWindow:
                        UserFacingError.message(for: MarmotKitError.ConversationWindowStale)
                    case nil:
                        nil
                    }
                if let message {
                    workspace.setBackgroundStatus(message)
                }
                return
            }

            let marker = snapshot.latestReadableActivityMarker(inAuthoritativeGroup: chat.isAuthoritativeGroup)
            var updatedRow: ChatListRowFfi?
            if let marker {
                updatedRow = try await workspace.commitReadMarker(
                    marker,
                    groupIdHex: chat.id,
                    account: activeAccount,
                    client: client
                )
                guard workspace.activeAccountId == accountId else { return }
            }

            if chat.manuallyMarkedUnread {
                let row = try await FFIExecutor.run {
                    try client.setChatManuallyUnread(
                        accountRef: activeAccount.accountRef,
                        groupIdHex: chat.id,
                        manuallyUnread: false
                    )
                }
                guard workspace.activeAccountId == accountId else { return }
                updatedRow = row ?? updatedRow
            }

            if let updatedRow {
                await workspace.applyChatRow(updatedRow, account: activeAccount, shouldEnrich: false)
            } else {
                await workspace.reloadChats(forceFreshSnapshot: true)
            }
        } catch {
            guard workspace.activeAccountId == accountId else { return }
            workspace.setBackgroundStatus(UserFacingError.message(for: error))
        }
    }
}

struct ChatMuteMenu: View {
    let actions: ChatMenuActions
    let locale: Locale
    let isCurrent: () -> Bool

    var body: some View {
        Group {
            if actions.chat.muted {
                Button {
                    Task {
                        guard isCurrent() else { return }
                        await actions.workspace.clearChatMuted(actions.chat)
                    }
                } label: {
                    ChatRowMenuLabel(action: .unmute, locale: locale)
                }
            } else {
                Menu {
                    ForEach(ChatMuteDuration.allCases) { duration in
                        Button {
                            Task {
                                guard isCurrent() else { return }
                                await actions.workspace.setChatMuted(actions.chat, duration: duration.interval)
                            }
                        } label: {
                            // Durations are text only; the Mute item itself carries the symbol (M-30).
                            Text(L10n.string(duration.titleKey, locale: locale))
                        }
                    }
                } label: {
                    ChatRowMenuLabel(action: .mute, locale: locale)
                }
            }
        }
        .disabled(!actions.canChangePreferences)
    }
}

#Preview("Mute commands") {
    ChatMuteMenu(
        actions: ChatMenuActions(workspace: .preview(), chat: ChatItem.samples[0]),
        locale: .current, isCurrent: { true }
    )
}
