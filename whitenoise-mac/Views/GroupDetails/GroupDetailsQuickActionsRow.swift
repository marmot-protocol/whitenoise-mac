//
//  GroupDetailsQuickActionsRow.swift
//  whitenoise-mac
//
//  The quick actions under Chat Info's identity header, as clear glass icon circles with a caption
//  under each, as iOS's (M-159): Mute opens a native menu, Disappearing messages opens its menu out
//  of its own glass (`ChatInfoActionMorph`) and, while a timer is set, is a filled circle captioned
//  with it, Archive asks first, Edit opens the profile editor, and
//  a direct chat's Follow follows the person. No Search: the conversation toolbar has it.
//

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
    let canEditGroup: Bool
    let morphHost: ChatInfoActionMorphHost
    var onEditProfile: (() -> Void)? = nil
    /// A direct chat's peer, once their follow state can be shown; nil draws no Follow circle.
    var followAccountIdHex: String? = nil

    @State private var isCustomDurationPresented = false
    @State private var showArchiveConfirmation = false

    private var isGroupCommitInFlight: Bool {
        GroupCommitGuard.isInFlight(
            workspace: workspace, endingGroupIds: endingGroupIds, isBulkLeavingChats: isBulkLeavingChats)
    }

    var body: some View {
        // Equal columns, so the circles stay evenly spaced whatever their captions measure.
        ChatInfoQuickActionsLayout {
            // Muted: one click unmutes, as the labelled button did. Not muted: the durations' menu,
            // a native one, so it draws as the system's own glass menu.
            ChatInfoQuickAction(caption: L10n.string(chat.muted ? "Unmute" : "Mute", locale: locale)) {
                Group {
                    if chat.muted {
                        ChatInfoGlassIconButton(symbol: "bell.slash", help: L10n.string("Unmute", locale: locale)) {
                            Task { await workspace.clearChatMuted(chat) }
                        }
                    } else {
                        ChatInfoGlassMenu(symbol: "bell", help: L10n.string("Mute", locale: locale)) {
                            ChatMuteMenuItems { interval in
                                Task { await workspace.setChatMuted(chat, duration: interval) }
                            }
                        }
                    }
                }
                .disabled(workspace.isMutatingChatPreferences(chat))
                .accessibilityIdentifier("inspector.action.mute")
            }

            // Off: the clear circle, captioned "Disappearing". On: a filled circle captioned with
            // the timer, so the row says what is set without opening the menu.
            let isDisappearingOn = disappearingMessageSecs > 0
            let disappearingLabel = DisappearingCustomDurationUnit.durationLabel(seconds: disappearingMessageSecs)
            ChatInfoQuickAction(
                caption: isDisappearingOn ? disappearingLabel : L10n.string("Disappearing", locale: locale)
            ) {
                ChatInfoGlassMenuButton(
                    id: "disappearing",
                    symbol: "timer",
                    help: isDisappearingOn
                        ? String(format: L10n.string("Disappearing messages: %@", locale: locale), disappearingLabel)
                        : L10n.string("Disappearing messages", locale: locale),
                    isFilled: isDisappearingOn,
                    host: morphHost,
                    sections: disappearingSections
                )
                .disabled(isGroupCommitInFlight)
                .sheet(isPresented: $isCustomDurationPresented) {
                    DisappearingCustomDurationSheet(currentSeconds: disappearingMessageSecs) { seconds in
                        isCustomDurationPresented = false
                        setDisappearing(seconds)
                    }
                    // A sheet is hosted outside this hierarchy; hand the app-language locale over again.
                    .environment(\.locale, locale)
                }
                .accessibilityIdentifier("inspector.action.disappearing")
            }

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
                    .accessibilityIdentifier("details.topbar.edit")
                }
            }

            if let followAccountIdHex {
                ChatInfoFollowButton(accountIdHex: followAccountIdHex)
            }
        }
        // The custom-duration sheet belongs to the chat it opened over; another chat closes it.
        .onChange(of: chat.id) { _, _ in isCustomDurationPresented = false }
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

    // MARK: Disappearing messages

    /// The presets with the current one checked, then Custom…. Whoever may not change the timer
    /// sees the same list read-only, so the circle still tells them what is set.
    private var disappearingSections: [[ChatInfoMenuItem]] {
        let current = disappearingMessageSecs
        let canEdit = canEditGroup
        let presets = DisappearingMessageOption.options(for: current).map { option in
            ChatInfoMenuItem(
                id: "\(option.seconds)",
                // The same words as the circle's caption, so a 60-day timer reads "2 months" in both.
                title: DisappearingCustomDurationUnit.durationLabel(seconds: option.seconds),
                isChecked: option.seconds == current,
                isEnabled: canEdit
            ) {
                // Choosing the duration already in force changes nothing.
                if option.seconds != current { setDisappearing(option.seconds) }
            }
        }
        guard canEdit else { return [presets] }
        return [
            presets,
            // A checkmarked choice list: only Custom…, the one command, carries a symbol.
            [
                ChatInfoMenuItem(id: "custom", title: L10n.string("Custom…"), systemImage: "slider.horizontal.3") {
                    isCustomDurationPresented = true
                }
            ],
        ]
    }

    private func setDisappearing(_ seconds: UInt64) {
        Task {
            await workspace.setDisappearingMessages(
                groupIdHex: groupIdHex, seconds: seconds,
                advisory: session.accountScope?.groupChangeAdvisory)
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

    /// The circle opens a confirmation, so its name carries an ellipsis; the confirming button's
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
        canEditGroup: true,
        morphHost: ChatInfoActionMorphHost(),
        onEditProfile: {}
    )
    .environment(WorkspaceState.preview())
    .environment(SessionState())
    .padding()
}
