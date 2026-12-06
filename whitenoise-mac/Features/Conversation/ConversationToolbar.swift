import MarmotKit
import SwiftUI

/// Pure eligibility helpers for the conversation toolbar (#1038).
nonisolated enum ConversationToolbarEligibility {
    /// Matches `GroupDetailsPermissions`: only active groups the user can compose in AND edit
    /// (per MDK's `canEditGroup` capability, falling back to `isSelfAdmin` before the header loads).
    static func canSetGroupImage(
        for chat: ChatItem,
        capabilities: ConversationCapabilitiesFfi? = nil,
        metadata: ConversationMetadata? = nil
    ) -> Bool {
        guard !chat.isDirect, chat.canUseComposer, chat.lifecycle == .active else { return false }
        return capabilities?.canEditGroup ?? metadata?.isSelfAdmin ?? false
    }
}

/// Moves the conversation title, subtitle, compact disappearing-message timer, Catching up state,
/// Find, Chat Info, More menu, and message-selection contextual controls into the native macOS
/// window `.toolbar` (N04, N05, T11, K01–K06, #1038).
///
/// Reuses `MessengerCommandContext` for target-identity revalidation and `ConversationMenuItems`
/// for the More menu so menu-bar and toolbar actions stay in lockstep.
struct ConversationToolbarModifier: ViewModifier {
    @Environment(\.locale) private var locale
    @Environment(\.endingGroupIds) private var endingGroupIds
    @Environment(\.isBulkLeavingChats) private var isBulkLeavingChats
    let messenger: MessengerCommandContext
    let chat: ChatItem
    let model: ConversationViewModel
    let metadata: ConversationMetadata?
    let isCatchingUp: Bool
    let isGroupDetailsPresented: Bool
    let isDetailsPanePresented: Bool
    let blockedUsersModel: BlockedUsersViewModel
    let isGroupImagePickerPresented: Binding<Bool>
    let onSearch: () -> Void
    /// Whether Escape ends message selection. Off while chat-list selection is active so only one
    /// Escape target is installed: chat-list selection ends first, then message selection, then
    /// in-conversation search.
    let escapeEndsMessageSelection: Bool

    /// The message selection the open Delete confirmation describes (M-1). Hosted here rather than
    /// on the toolbar button, which leaves the window when selection mode ends or overflows.
    @State private var pendingSelectionDeletion: SelectedMessagesDeletion?
    /// True from a confirmed bulk delete until it finishes, so it cannot be started twice. Owned by
    /// the shell so it outlives this toolbar, which Settings replaces.
    @Binding var isDeletingSelection: Bool

    private var toolbarTitle: String {
        if messenger.workspace.isTimelineSelectionMode {
            return L10n.plural(
                "%lld selected", Int64(messenger.workspace.selectedTimelineMessageIds.count), locale: locale)
        }
        return chat.title
    }

    private var toolbarSubtitle: String {
        guard !messenger.workspace.isTimelineSelectionMode else { return "" }
        if isCatchingUp {
            return L10n.string("Catching up…", locale: locale)
        }
        let baseSubtitle = metadata?.subtitle ?? chat.subtitle
        if let durationSeconds = metadata?.disappearingMessageSecs, durationSeconds > 0 {
            let duration = DisappearingMessageOption.option(for: durationSeconds).label
            let retentionSummary = String(format: L10n.string("Disappearing messages: %@", locale: locale), duration)
            if baseSubtitle.isEmpty {
                return retentionSummary
            }
            return "\(baseSubtitle) · \(retentionSummary)"
        }
        return baseSubtitle
    }

    private func toggleChatInfo() {
        let workspace = messenger.workspace
        guard let currentChat = messenger.activeChat(matching: chat.id) else { return }
        if isDetailsPanePresented {
            workspace.closeGroupDetails()
        } else {
            Task {
                guard let refreshedChat = messenger.activeChat(matching: currentChat.id) else {
                    return
                }
                await workspace.showGroupDetails(for: refreshedChat)
            }
        }
    }

    func body(content: Content) -> some View {
        let workspace = messenger.workspace
        let infoTitle = L10n.string(
            isDetailsPanePresented ? "Hide Info" : "Info",
            locale: locale
        )

        content
            // Keep window title updated for Window menu / Mission Control while hosting a clickable
            // avatar+title+subtitle in the leading toolbar slot (no pill chrome) and Search + More
            // on the far trailing right.
            .navigationTitle(toolbarTitle)
            .toolbar(removing: .title)
            .toolbarBackgroundVisibility(.hidden, for: .windowToolbar)
            .toolbar {
                if workspace.isTimelineSelectionMode {
                    ToolbarItem(placement: .navigation) {
                        ConversationSelectionToolbarTitle(count: workspace.selectedTimelineMessageIds.count)
                    }
                    .sharedBackgroundVisibilityIfAvailable(.hidden)

                    if #available(macOS 26.0, *) {
                        ToolbarSpacer(.flexible, placement: .primaryAction)
                    }

                    ToolbarItemGroup(placement: .primaryAction) {
                        ConversationSelectionToolbarActions(
                            messenger: messenger,
                            chat: chat,
                            isDeletingSelection: isDeletingSelection,
                            escapeEndsMessageSelection: escapeEndsMessageSelection,
                            requestDeletion: { pendingSelectionDeletion = $0 }
                        )
                    }
                } else {
                    ToolbarItem(placement: .navigation) {
                        Button(action: toggleChatInfo) {
                            ConversationToolbarHeaderLabel(chat: chat, subtitle: toolbarSubtitle)
                        }
                        .buttonStyle(.plain)
                        .pointerStyle(.link)
                        .help(infoTitle)
                        .accessibilityLabel(chat.title)
                        .accessibilityHint(infoTitle)
                        .accessibilityIdentifier("conversation.info.open")
                    }
                    .sharedBackgroundVisibilityIfAvailable(.hidden)

                    if #available(macOS 26.0, *) {
                        ToolbarSpacer(.flexible, placement: .primaryAction)
                    }

                    ToolbarItemGroup(placement: .primaryAction) {
                        Button(action: onSearch) {
                            Label(L10n.string("Search messages", locale: locale), systemImage: "magnifyingglass")
                        }
                        .help(L10n.string("Find in Conversation…", locale: locale))
                        .accessibilityIdentifier("conversation.search.open")

                        Button(action: toggleChatInfo) {
                            Label(
                                infoTitle,
                                systemImage: isDetailsPanePresented ? "chevron.right.2" : "info.circle"
                            )
                            .contentTransition(.symbolEffect(.replace))
                        }
                        .help(infoTitle)
                        .accessibilityLabel(infoTitle)
                        .accessibilityIdentifier("conversation.info.toggle")

                        Menu {
                            ConversationMenuItems(
                                messenger: messenger,
                                conversation: model,
                                chat: chat,
                                locale: locale,
                                endingGroupIDs: endingGroupIds,
                                onSetGroupImage: {
                                    workspace.showGroupImagePicker(for: chat)
                                }
                            )
                        } label: {
                            Label(L10n.string("More", locale: locale), systemImage: "ellipsis")
                        }
                        .menuIndicator(.hidden)
                        .help(L10n.string("More", locale: locale))
                        .accessibilityIdentifier("conversation.more.menu")
                    }
                }
            }
            .messageDeletionConfirmation()
            .modifier(
                SelectedMessagesDeletionConfirmation(
                    messenger: messenger,
                    conversationModel: model,
                    pendingDeletion: $pendingSelectionDeletion,
                    isDeleting: $isDeletingSelection
                )
            )
            .messageEditHistory(model: model)
            .pollVotesSheet(
                model: model,
                blockedUsersModel: blockedUsersModel,
                voterDisplay: { workspace.reactionReactorDisplay(accountIdHex: $0) }
            )
            .sheet(isPresented: isGroupImagePickerPresented) {
                GroupImagePickerSheet(searchClient: workspace.groupImageSearchClient)
                    .environment(\.endingGroupIds, endingGroupIds)
                    .environment(\.isBulkLeavingChats, isBulkLeavingChats)
            }
    }
}

/// Shared leading header content (28pt chat avatar + title + subtitle) used by both the live
/// conversation toolbar and the 1-frame switching placeholder so chat switches never flash.
struct ConversationToolbarHeaderLabel: View {
    let chat: ChatItem
    let subtitle: String

    var body: some View {
        HStack(spacing: 8) {
            ProfileImageAvatarView(
                seed: chat.avatarSeed,
                initials: chat.title,
                sanitizedPictureURL: chat.sanitizedPictureURL,
                localImagePayload: chat.groupImagePayload,
                size: 28,
                isSelected: false
            )

            VStack(alignment: .leading, spacing: 1) {
                Text(chat.title)
                    .font(.headline)
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                    .truncationMode(.tail)
                if !subtitle.isEmpty {
                    Text(subtitle)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
            }
        }
        .padding(.horizontal, 4)
        .frame(minWidth: 0, alignment: .leading)
        .layoutPriority(-1)
        .contentShape(Rectangle())
    }
}

/// Holds the conversation toolbar layout steady during the brief async frame while a newly
/// selected chat's `ConversationViewModel` binds, preventing a flash back to the default window
/// titlebar.
struct ConversationSwitchingPlaceholderView: View {
    @Environment(\.locale) private var locale
    let chat: ChatItem
    let metadata: ConversationMetadata?

    private var subtitle: String {
        let baseSubtitle = metadata?.subtitle ?? chat.subtitle
        if let durationSeconds = metadata?.disappearingMessageSecs, durationSeconds > 0 {
            let duration = DisappearingMessageOption.option(for: durationSeconds).label
            let retentionSummary = String(format: L10n.string("Disappearing messages: %@", locale: locale), duration)
            if baseSubtitle.isEmpty { return retentionSummary }
            return "\(baseSubtitle) · \(retentionSummary)"
        }
        return baseSubtitle
    }

    var body: some View {
        Color.clear
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .navigationTitle(chat.title)
            .toolbar(removing: .title)
            .toolbarBackgroundVisibility(.hidden, for: .windowToolbar)
            .toolbar {
                ToolbarItem(placement: .navigation) {
                    ConversationToolbarHeaderLabel(chat: chat, subtitle: subtitle)
                }
                .sharedBackgroundVisibilityIfAvailable(.hidden)

                if #available(macOS 26.0, *) {
                    ToolbarSpacer(.flexible, placement: .primaryAction)
                }

                ToolbarItemGroup(placement: .primaryAction) {
                    Button {
                    } label: {
                        Label(L10n.string("Search messages", locale: locale), systemImage: "magnifyingglass")
                    }
                    .disabled(true)

                    Button {
                    } label: {
                        Label(L10n.string("Info", locale: locale), systemImage: "info.circle")
                    }
                    .disabled(true)

                    Button {
                    } label: {
                        Label(L10n.string("More", locale: locale), systemImage: "ellipsis")
                    }
                    .disabled(true)
                }
            }
    }
}

extension ToolbarContent {
    @ToolbarContentBuilder
    func sharedBackgroundVisibilityIfAvailable(_ visibility: Visibility) -> some ToolbarContent {
        if #available(macOS 26.0, *) {
            sharedBackgroundVisibility(visibility)
        } else {
            self
        }
    }
}

extension View {
    func conversationToolbar(
        messenger: MessengerCommandContext,
        chat: ChatItem,
        model: ConversationViewModel,
        metadata: ConversationMetadata?,
        isCatchingUp: Bool,
        isGroupDetailsPresented: Bool,
        isDetailsPanePresented: Bool,
        blockedUsersModel: BlockedUsersViewModel,
        isGroupImagePickerPresented: Binding<Bool>,
        onSearch: @escaping () -> Void,
        escapeEndsMessageSelection: Bool,
        isDeletingSelection: Binding<Bool>
    ) -> some View {
        modifier(
            ConversationToolbarModifier(
                messenger: messenger,
                chat: chat,
                model: model,
                metadata: metadata,
                isCatchingUp: isCatchingUp,
                isGroupDetailsPresented: isGroupDetailsPresented,
                isDetailsPanePresented: isDetailsPanePresented,
                blockedUsersModel: blockedUsersModel,
                isGroupImagePickerPresented: isGroupImagePickerPresented,
                onSearch: onSearch,
                escapeEndsMessageSelection: escapeEndsMessageSelection,
                isDeletingSelection: isDeletingSelection
            )
        )
    }
}

/// Conversation avatar, title, and secondary status (Catching up or compact `#1088` disappearing
/// timer + member count) inside the native toolbar. Title presentation stays separate from the
/// Chat Info action (N04) and truncates gracefully before trailing toolbar commands disappear.
struct ConversationToolbarIdentity: View {
    @Environment(\.locale) private var locale
    let chat: ChatItem
    let metadata: ConversationMetadata?
    let isCatchingUp: Bool

    var body: some View {
        HStack(spacing: 8) {
            ProfileImageAvatarView(
                seed: chat.avatarSeed,
                initials: chat.title,
                sanitizedPictureURL: chat.sanitizedPictureURL,
                localImagePayload: chat.groupImagePayload,
                size: 28,
                isSelected: false
            )

            VStack(alignment: .leading, spacing: 1) {
                Text(chat.title)
                    .font(.headline)
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                    .truncationMode(.tail)

                if isCatchingUp {
                    CatchingUpLabel(text: L10n.string("Catching up…", locale: locale))
                        .font(.caption)
                        .lineLimit(1)
                } else {
                    let subtitle = metadata?.subtitle ?? chat.subtitle
                    let durationSeconds = metadata?.disappearingMessageSecs
                    if !subtitle.isEmpty || (durationSeconds ?? 0) > 0 {
                        DisappearingMessageHeaderSubtitle(
                            durationSeconds: durationSeconds,
                            subtitle: subtitle
                        )
                        .font(.caption)
                        .lineLimit(1)
                    }
                }
            }
            .layoutPriority(-1)
        }
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("conversation.toolbar.identity")
    }
}

private struct ConversationSelectionToolbarTitle: View {
    @Environment(\.locale) private var locale
    let count: Int

    var body: some View {
        Text(L10n.plural("%lld selected", Int64(count), locale: locale))
            .font(.headline)
            .monospacedDigit()
            .contentTransition(.numericText())
            .accessibilityIdentifier("conversation.selection.count")
    }
}

private struct ConversationSelectionToolbarActions: View {
    @Environment(\.locale) private var locale
    let messenger: MessengerCommandContext
    let chat: ChatItem
    let isDeletingSelection: Bool
    let escapeEndsMessageSelection: Bool
    /// Opens the Delete confirmation for this snapshot of the selection.
    let requestDeletion: (SelectedMessagesDeletion) -> Void

    var body: some View {
        let workspace = messenger.workspace
        let messages = workspace.selectedTimelineMessagesForAction
        let canForward = messages.contains(where: \.canForward)
        let deletion = SelectedMessagesDeletion(workspace: workspace, chat: chat)

        Button {
            guard messenger.activeChat(matching: chat.id) != nil else { return }
            workspace.startForwarding(messages)
        } label: {
            Label(L10n.string("Forward", locale: locale), systemImage: "arrowshape.turn.up.right")
        }
        .help(L10n.string("Forward", locale: locale))
        .disabled(!canForward)
        .accessibilityIdentifier("conversation.selection.forward")

        Button(role: .destructive) {
            guard messenger.activeChat(matching: chat.id) != nil else { return }
            requestDeletion(deletion)
        } label: {
            Label(L10n.string("Delete", locale: locale), systemImage: "trash")
        }
        .help(L10n.string("Delete", locale: locale))
        .disabled(!deletion.hasEligibleMessages || isDeletingSelection)
        .accessibilityIdentifier("conversation.selection.delete")

        Button(L10n.string("Cancel", locale: locale)) {
            workspace.cancelMessageSelection()
        }
        .keyboardShortcut(escapeEndsMessageSelection ? .cancelAction : nil)
        .help(L10n.string("Cancel selection", locale: locale))
        .accessibilityIdentifier("conversation.selection.cancel")
    }
}

/// The destructive alert in front of the selection toolbar's Delete (M-1, M-31). It acts only on
/// the selection it describes: it closes as soon as the account, chat, selection or any message's
/// eligibility changes, and the confirm checks the live selection again before deleting.
private struct SelectedMessagesDeletionConfirmation: ViewModifier {
    @Environment(\.locale) private var locale
    let messenger: MessengerCommandContext
    let conversationModel: ConversationViewModel
    @Binding var pendingDeletion: SelectedMessagesDeletion?
    @Binding var isDeleting: Bool

    /// The selection as it stands now, read only while the alert is open so the transcript's
    /// updates do not re-render the toolbar otherwise.
    private var liveDeletion: SelectedMessagesDeletion? {
        guard let pendingDeletion, let chat = messenger.activeChat(matching: pendingDeletion.chatId) else {
            return nil
        }
        return SelectedMessagesDeletion(workspace: messenger.workspace, chat: chat)
    }

    func body(content: Content) -> some View {
        content
            // Delete answers no Return; Escape cancels (M-31).
            .noDefaultConfirmation(item: $pendingDeletion) { confirmed in
                NoDefaultConfirmationContent(
                    title: confirmed.title(locale: locale),
                    message: confirmed.message(locale: locale),
                    choices: [.init(title: confirmed.actionTitle(locale: locale)) { confirm(confirmed) }],
                    cancelTitle: L10n.string("Cancel", locale: locale)
                )
            }
            .onChange(of: liveDeletion) { _, live in
                if let pendingDeletion, live != pendingDeletion {
                    self.pendingDeletion = nil
                }
            }
            .onChange(of: messenger.workspace.isTimelineSelectionMode) { _, isSelecting in
                if !isSelecting { pendingDeletion = nil }
            }
    }

    private func confirm(_ confirmed: SelectedMessagesDeletion) {
        guard !isDeleting else { return }
        isDeleting = true
        let workspace = messenger.workspace
        Task { @MainActor in
            defer { isDeleting = false }
            await confirmed.deleteIfCurrent(in: messenger) { message in
                await FailedSendDiscard.run(message, model: conversationModel, workspace: workspace)
            }
        }
    }
}

/// What the selection toolbar's Delete would do right now (M-1). Sorts the selected messages the
/// same way as `WorkspaceState.deleteSelectedMessages`: only those the user may delete for
/// everyone are acted on, and failed sends among them are discarded on this device instead.
struct SelectedMessagesDeletion: Equatable {
    let accountId: String?
    let chatId: String
    let subject: ChatConfirmationSubject
    /// Delivered messages that will be deleted for everyone.
    let sharedIds: Set<String>
    /// Failed sends nobody received, discarded on this device only.
    let unsentIds: Set<String>
    /// Selected messages the delete leaves alone.
    let skippedCount: Int

    init(workspace: WorkspaceState, chat: ChatItem) {
        let messages = workspace.selectedTimelineMessagesForAction
        let eligible = messages.filter { workspace.messageDeletionCapability($0).canDeleteForEveryone }
        accountId = workspace.activeAccountId
        chatId = chat.id
        subject = chat.confirmationSubject
        sharedIds = Set(eligible.filter { !$0.isLocalPublishFailure }.map(\.id))
        unsentIds = Set(eligible.filter(\.isLocalPublishFailure).map(\.id))
        skippedCount = messages.count - eligible.count
    }

    var hasEligibleMessages: Bool { !sharedIds.isEmpty || !unsentIds.isEmpty }

    /// Apply the answer only while it still describes this window's active selection.
    func deleteIfCurrent(in messenger: MessengerCommandContext, discardFailedSend: (MessageItem) async -> Void) async {
        guard let chat = messenger.activeChat(matching: chatId),
            Self(workspace: messenger.workspace, chat: chat) == self
        else { return }
        await messenger.workspace.deleteSelectedMessages(discardFailedSend: discardFailedSend)
    }

    /// The chat's name is part of the snapshot only when the alert quotes it: the Remove alert for
    /// unsent messages never names the chat, so a rename must not close it.
    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.accountId == rhs.accountId && lhs.chatId == rhs.chatId
            && lhs.sharedIds == rhs.sharedIds && lhs.unsentIds == rhs.unsentIds
            && lhs.skippedCount == rhs.skippedCount
            && (lhs.sharedIds.isEmpty || lhs.subject == rhs.subject)
    }

    func title(locale: Locale) -> String {
        if !sharedIds.isEmpty {
            return L10n.plural("Delete %lld Messages for Everyone?", Int64(sharedIds.count), locale: locale)
        }
        return L10n.plural("Remove %lld Unsent Messages?", Int64(unsentIds.count), locale: locale)
    }

    func actionTitle(locale: Locale) -> String {
        L10n.string(sharedIds.isEmpty ? "Remove" : "Delete for Everyone", locale: locale)
    }

    /// One consequence sentence, then at most one note about the rest of the selection (M-31).
    func message(locale: Locale) -> String {
        [consequence(locale: locale), note(locale: locale)].compactMap { $0 }.joined(separator: " ")
    }

    private func consequence(locale: Locale) -> String {
        guard !sharedIds.isEmpty else {
            return L10n.string(
                unsentIds.count == 1
                    ? "Nobody received it, so it’s removed from this device only."
                    : "Nobody received them, so they’re removed from this device only.",
                locale: locale
            )
        }
        let isOne = sharedIds.count == 1
        switch subject {
        case .namedGroup(let name):
            let format = L10n.string(
                isOne ? "It’ll be removed for everyone in “%@”." : "They’ll be removed for everyone in “%@”.",
                locale: locale
            )
            return String(format: format, PeerDisplayText.templateFragment(name))
        case .directChat(let peerName):
            let format = L10n.string(
                isOne ? "It’ll be removed for you and %@." : "They’ll be removed for you and %@.",
                locale: locale
            )
            return String(format: format, PeerDisplayText.templateFragment(peerName))
        case .unnamedGroup:
            return L10n.string(
                isOne
                    ? "It’ll be removed for everyone in this group."
                    : "They’ll be removed for everyone in this group.",
                locale: locale
            )
        case .unnamedChat:
            return L10n.string(
                isOne
                    ? "It’ll be removed for everyone in this chat."
                    : "They’ll be removed for everyone in this chat.",
                locale: locale
            )
        }
    }

    private func note(locale: Locale) -> String? {
        // The unsent messages are the consequence itself when nothing else is deleted.
        let unsentCount = sharedIds.isEmpty ? 0 : unsentIds.count
        switch (unsentCount > 0, skippedCount > 0) {
        case (true, true):
            return L10n.plural(
                "%lld unsent messages will be removed from this device only, and the rest of the selection will stay.",
                Int64(unsentCount),
                locale: locale
            )
        case (true, false):
            return L10n.plural(
                "%lld unsent messages will be removed from this device only.", Int64(unsentCount), locale: locale)
        case (false, true):
            return L10n.plural("%lld other selected messages will stay.", Int64(skippedCount), locale: locale)
        case (false, false):
            return nil
        }
    }
}

#Preview("Conversation toolbar identity — timer") {
    ConversationToolbarIdentity(
        chat: ChatItem.samples[0],
        metadata: ConversationMetadata(memberCount: 3, disappearingMessageSecs: 86_400, isSelfAdmin: true),
        isCatchingUp: false
    )
    .environment(WorkspaceState.preview())
    .padding()
}

#Preview("Conversation toolbar identity — catching up") {
    ConversationToolbarIdentity(
        chat: ChatItem.samples[0],
        metadata: ConversationMetadata(memberCount: 3, disappearingMessageSecs: 0, isSelfAdmin: false),
        isCatchingUp: true
    )
    .environment(WorkspaceState.preview())
    .padding()
}

#Preview("Selection toolbar title") {
    ConversationSelectionToolbarTitle(count: 4)
        .padding()
}
