//
//  GroupDetailsQuickActionsRow.swift
//  whitenoise-mac
//
//  The quick actions under Chat Info's identity header, as clear glass icon pills with a caption
//  under each (M-159, M-174): Mute and Disappearing messages open native menus, and a muted chat's
//  Unmute and a set timer's Disappearing are filled pills, Archive asks first, Edit opens the profile editor, and
//  a direct chat's Follow follows the person. No Search: the conversation toolbar has it.
//

import MarmotKit
import SwiftUI

struct GroupDetailsQuickActionsRow: View {
    @Environment(WorkspaceState.self) private var workspace
    @Environment(SessionState.self) private var session
    @Environment(\.endingGroupIds) private var endingGroupIds
    @Environment(\.isBulkLeavingChats) private var isBulkLeavingChats
    @Environment(\.locale) private var locale
    let chat: ChatItem
    let groupIdHex: String
    let isArchived: Bool
    let disappearingMessageSecs: UInt64
    /// May change the disappearing timer; everyone else sees it read-only.
    let timerCapabilities: () -> ConversationCapabilitiesFfi?
    var onEditProfile: (() -> Void)? = nil
    /// A direct chat's peer, once their follow state can be shown; nil draws no Follow pill.
    var followAccountIdHex: String? = nil

    @State private var showArchiveConfirmation = false
    @State private var customDurationPanel = ChatInfoFloatingPanel()
    @State private var disappearingAnchor = ChatInfoPanelAnchorBox()

    private var isGroupCommitInFlight: Bool {
        GroupCommitGuard.isInFlight(
            workspace: workspace, endingGroupIds: endingGroupIds, isBulkLeavingChats: isBulkLeavingChats)
    }

    var body: some View {
        let timer = ChatInfoTimerAction(
            workspace: workspace, session: session, accountID: workspace.activeAccountId, groupID: groupIdHex,
            capabilities: timerCapabilities)
        // Equal columns, each filled by its pill, so the pills share one width and one gap (M-174).
        ChatInfoQuickActionsLayout {
            // One native menu either way: All, Only Direct Mentions, and Mute durations; while muted
            // the pill is filled and the menu leads with Off, which unmutes (M-172).
            let notificationModes: AccountChatNotificationModes? = {
                guard let activeAccount = workspace.activeAccount,
                    let modes = session.accountScope?.chatNotificationModes,
                    modes.accountIdHex == ChatNotificationModeStore.normalized(activeAccount.accountIdHex)
                else { return nil }
                return modes
            }()
            let notificationMode = notificationModes?.mode(for: chat.id) ?? .all
            let muteCaption =
                chat.muted
                ? L10n.string("Unmute", locale: locale)
                : L10n.string(notificationMode == .directMentionsOnly ? "Mentions" : "Mute", locale: locale)
            let muteSymbol =
                chat.muted ? "bell.slash" : (notificationMode == .directMentionsOnly ? "bell.badge" : "bell")
            let muteHelp =
                chat.muted
                ? L10n.string("Unmute", locale: locale)
                : L10n.string(notificationMode == .directMentionsOnly ? "Only Direct Mentions" : "Mute", locale: locale)
            ChatInfoQuickAction(caption: muteCaption) {
                ChatInfoGlassMenu(
                    symbol: muteSymbol,
                    help: muteHelp,
                    isFilled: chat.muted || notificationMode == .directMentionsOnly
                ) {
                    ChatMuteMenuItems(
                        onMute: { interval in
                            Task {
                                await ChatNotificationActions.mute(
                                    chat: chat, duration: interval, workspace: workspace)
                            }
                        },
                        onUnmute: chat.muted
                            ? { Task { await ChatNotificationActions.unmute(chat: chat, workspace: workspace) } } : nil,
                        selectedMode: notificationMode,
                        isMuted: chat.muted,
                        onSelectAll: {
                            Task {
                                await ChatNotificationActions.selectAll(
                                    chat: chat, workspace: workspace, notificationModes: notificationModes)
                            }
                        },
                        onSelectDirectMentionsOnly: {
                            Task {
                                await ChatNotificationActions.selectDirectMentionsOnly(
                                    chat: chat, workspace: workspace, notificationModes: notificationModes)
                            }
                        }
                    )
                }
                .disabled(workspace.isMutatingChatPreferences(chat))
                .accessibilityIdentifier("inspector.action.mute")
            }

            // Always captioned "Disappearing"; a set timer fills the pill, and the header and the
            // menu's checkmark say which (M-165).
            let isDisappearingOn = disappearingMessageSecs > 0
            ChatInfoQuickAction(caption: L10n.string("Disappearing", locale: locale)) {
                ChatInfoGlassMenu(
                    symbol: "timer",
                    help: isDisappearingOn
                        ? String(
                            format: L10n.string("Disappearing messages: %@", locale: locale),
                            DisappearingCustomDurationUnit.durationLabel(seconds: disappearingMessageSecs))
                        : L10n.string("Disappearing messages", locale: locale),
                    isFilled: isDisappearingOn
                ) {
                    DisappearingMenuItems(
                        currentSeconds: disappearingMessageSecs,
                        timer: timer,
                        disappearingAnchor: disappearingAnchor, customDurationPanel: customDurationPanel
                    )
                }
                .disabled(isGroupCommitInFlight)
                .accessibilityIdentifier("inspector.action.disappearing")
            }
            // Custom… drops a panel under the circle and its caption, where the menu was (M-164).
            .background(ChatInfoPanelAnchor(box: disappearingAnchor))

            // Reversible, and asked about first, as the row it replaces was (M-31).
            ChatInfoQuickAction(caption: L10n.string(isArchived ? "Unarchive" : "Archive", locale: locale)) {
                ChatInfoGlassIconButton(
                    symbol: isArchived ? "tray.and.arrow.up" : "archivebox",
                    help: archiveTitle
                ) {
                    showArchiveConfirmation = true
                }
                .disabled(workspace.isArchivingGroup)
                .accessibilityIdentifier("inspector.action.archive")
            }

            if let onEditProfile {
                ChatInfoQuickAction(caption: L10n.string("Edit", locale: locale)) {
                    ChatInfoGlassIconButton(
                        symbol: "pencil",
                        help: L10n.string("Edit Group Info", locale: locale),
                        action: onEditProfile
                    )
                    .disabled(isGroupCommitInFlight)
                    .accessibilityIdentifier("details.topbar.edit")
                }
            }

            if let followAccountIdHex {
                ChatInfoFollowButton(accountIdHex: followAccountIdHex)
            }
        }
        // Another chat, or Chat Info closing, takes the Custom… panel with it.
        .onDisappear { customDurationPanel.close() }
        .onChange(of: timer.canSet) { _, canSet in
            if !canSet { customDurationPanel.close() }
        }
        .confirmationDialog(archiveQuestion, isPresented: $showArchiveConfirmation, titleVisibility: .visible) {
            // No destructive role: archiving is reversible and notifies no one (M-31).
            Button(archiveActionTitle) {
                Task { await workspace.setSelectedGroupArchived(!isArchived) }
            }
            Button(L10n.string("Cancel"), role: .cancel) {}
        } message: {
            // The explanation is about archiving; unarchiving needs none.
            if !isArchived {
                Text(
                    L10n.string(
                        chat.isDirect
                            ? "Archived chats are hidden from the active chat list."
                            : "Archived groups are hidden from the active chat list."
                    )
                )
            }
        }
    }

    // MARK: Archive

    /// A direct chat is a chat, not a group, in every archive label (M-8).
    private var archiveActionTitle: String {
        switch (chat.isDirect, isArchived) {
        case (true, true): L10n.string("Unarchive Chat")
        case (true, false): L10n.string("Archive Chat")
        case (false, true): L10n.string("Unarchive Group")
        case (false, false): L10n.string("Archive Group")
        }
    }

    private var archiveQuestion: String {
        switch (chat.isDirect, isArchived) {
        case (true, true): L10n.string("Unarchive this chat?")
        case (true, false): L10n.string("Archive this chat?")
        case (false, true): L10n.string("Unarchive this group?")
        case (false, false): L10n.string("Archive this group?")
        }
    }

    /// The pill opens a confirmation, so its name carries an ellipsis; the confirming button's
    /// does not.
    private var archiveTitle: String {
        if workspace.isArchivingGroup {
            return L10n.string(isArchived ? "Unarchiving…" : "Archiving…")
        }
        switch (chat.isDirect, isArchived) {
        case (true, true): return L10n.string("Unarchive Chat…")
        case (true, false): return L10n.string("Archive Chat…")
        case (false, true): return L10n.string("Unarchive Group…")
        case (false, false): return L10n.string("Archive Group…")
        }
    }
}

#Preview {
    GroupDetailsQuickActionsRow(
        chat: ChatItem.samples[0],
        groupIdHex: "8f3c",
        isArchived: false,
        disappearingMessageSecs: 86_400,
        timerCapabilities: { nil },
        onEditProfile: {}
    )
    .environment(WorkspaceState.preview())
    .environment(SessionState())
    .padding()
}
