import MarmotKit
import SwiftUI

/// One action in a chat row's right-click menu — the Mac's counterpart to the iOS chat list's
/// swipe actions.
///
/// Only the most-used actions carry a symbol (M-30): read state, Pin, Mute and Archive. They are
/// plain SF Symbols, which a menu draws as templates in its own monochrome (M-11, M-22). Select,
/// Leave and Delete are text only.
nonisolated enum ChatRowMenuAction: String, CaseIterable, Identifiable, Sendable {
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
struct ChatRowMenuLabel: View {
    @Environment(\.locale) private var locale
    let action: ChatRowMenuAction

    var body: some View {
        if let systemImage = action.systemImage {
            Label(L10n.string(action.titleKey, locale: locale), systemImage: systemImage)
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
            if let marker {
                try await workspace.commitReadMarker(
                    marker,
                    groupIdHex: chat.id,
                    account: activeAccount,
                    client: client
                )
                guard workspace.activeAccountId == accountId else { return }
            }

            if chat.manuallyMarkedUnread {
                _ = try await FFIExecutor.run {
                    try client.setChatManuallyUnread(
                        accountRef: activeAccount.accountRef,
                        groupIdHex: chat.id,
                        manuallyUnread: false
                    )
                }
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
    var showsRowIcon = false
    var notifications: ChatNotificationSettingsController? = nil
    let isCurrent: () -> Bool

    private var groupNotifications: ChatNotificationSettingsController? {
        ChatNotificationMode.isSupported(for: actions.chat) ? notifications : nil
    }

    private var isDisabled: Bool {
        !actions.canChangePreferences || groupNotifications?.isMutating(groupIdHex: actions.chat.id) == true
    }

    var body: some View {
        Group {
            if let notifications = groupNotifications {
                let currentMode = notifications.mode(for: actions.chat.id)
                Menu {
                    ForEach(ChatNotificationMode.allCases) { mode in
                        Button {
                            Task {
                                guard isCurrent() else { return }
                                await notifications.setMode(
                                    mode,
                                    for: actions.chat.id,
                                    clearMuteIfNeeded: actions.chat.muted
                                )
                            }
                        } label: {
                            let isSelected = !actions.chat.muted && currentMode == mode
                            if isSelected {
                                Label(L10n.string(mode.titleKey, locale: locale), systemImage: "checkmark")
                            } else {
                                Text(L10n.string(mode.titleKey, locale: locale))
                            }
                        }
                    }

                    Divider()

                    if actions.chat.muted {
                        Button {
                            Task {
                                guard isCurrent() else { return }
                                let version = notifications.currentMutationVersion(for: actions.chat.id)
                                if let updated = await actions.workspace.clearChatMuted(actions.chat) {
                                    notifications.record(updated, expectedVersion: version)
                                }
                            }
                        } label: {
                            Text(L10n.string(ChatRowMenuAction.unmute.titleKey, locale: locale))
                        }

                        Divider()
                    }

                    ForEach(ChatMuteDuration.allCases) { duration in
                        Button {
                            Task {
                                guard isCurrent() else { return }
                                let version = notifications.currentMutationVersion(for: actions.chat.id)
                                if let updated = await actions.workspace.setChatMuted(
                                    actions.chat, duration: duration.interval)
                                {
                                    notifications.record(updated, expectedVersion: version)
                                }
                            }
                        } label: {
                            // Durations are text only; the parent Notifications item carries the symbol (M-30).
                            Text(L10n.string(duration.titleKey, locale: locale))
                        }
                    }
                } label: {
                    notificationsLabel()
                }
            } else if actions.chat.muted {
                Button {
                    Task {
                        guard isCurrent() else { return }
                        await actions.workspace.clearChatMuted(actions.chat)
                    }
                } label: {
                    label(.unmute)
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
                    label(.mute)
                }
            }
        }
        .disabled(isDisabled)
    }

    @ViewBuilder
    private func notificationsLabel() -> some View {
        let title = L10n.string("Notifications", locale: locale)
        if showsRowIcon {
            Label(title, systemImage: actions.chat.muted ? "bell.slash" : "bell")
        } else {
            Text(title)
        }
    }

    @ViewBuilder
    private func label(_ action: ChatRowMenuAction) -> some View {
        if showsRowIcon {
            ChatRowMenuLabel(action: action)
        } else {
            Text(L10n.string(action.titleKey, locale: locale))
        }
    }
}

#Preview("Mute commands") {
    ChatMuteMenu(
        actions: ChatMenuActions(workspace: .preview(), chat: ChatItem.samples[0]),
        locale: .current, isCurrent: { true }
    )
}
