import AppKit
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
    @Environment(\.officialAccounts) private var officialAccounts
    let messenger: MessengerCommandContext
    let chat: ChatItem
    let model: ConversationViewModel
    let metadata: ConversationMetadata?
    let isCatchingUp: Bool
    let isGroupDetailsPresented: Bool
    let isDetailsPanePresented: Bool
    /// Chat Info is open and has finished sliding in: only then does its ✕ show (M-148), so the
    /// ✕ and the gap that places it never crowd the toolbar before the pane is there to hold them.
    let showsChatInfoClose: Bool
    /// A page pushed inside Chat Info (a person's profile, Shared Media): the ✕ becomes its back
    /// chevron, with the page's title beside it (M-161).
    let pushedChatInfoPage: ChatInfoPushedPage?
    let blockedUsersModel: BlockedUsersViewModel
    @Environment(\.groupImageSearchModel) private var imageSearchModel
    let isGroupImagePickerPresented: Binding<Bool>
    let onSearch: () -> Void
    /// Closes the Find bar, as its Done button and Escape do.
    let onCloseSearch: () -> Void
    /// Whether the transcript has anything to find; Find is disabled on an empty chat.
    let canSearch: Bool
    /// The message selection the open Delete confirmation describes (M-1). Owned by the
    /// conversation, whose selection bar asks for it, and hosted here so the alert stays put
    /// when that bar leaves with selection mode.
    @Binding var pendingSelectionDeletion: SelectedMessagesDeletion?
    /// True from a confirmed bulk delete until it finishes, so it cannot be started twice. Owned by
    /// the shell so it outlives this toolbar.
    @Binding var isDeletingSelection: Bool

    /// The conversation column's width, so the header can be held inside it (below).
    @State private var paneWidth: CGFloat = 0

    /// The widest the header may be. The toolbar sizes an item to its whole title, so a very long
    /// chat name would push Find, More and Chat Info's ✕ into the overflow menu; held to the
    /// column, the title truncates instead. While Chat Info is open its ✕ and the Find and More
    /// pill sit over the pane, so the header may use the column; otherwise the pill takes the
    /// column's trailing end.
    private var headerMaxWidth: CGFloat? {
        guard paneWidth > 0 else { return nil }
        let reserved =
            showsChatInfoClose
            ? ChatInfoToolbarMetrics.headerTrailingRoom
            : ChatInfoToolbarMetrics.headerTrailingRoom + ChatInfoToolbarMetrics.findMorePillWidth
        return max(0, paneWidth - reserved)
    }

    private var toolbarSubtitle: String {
        if isCatchingUp {
            return L10n.string("Catching up…", locale: locale)
        }
        return ConversationHeaderSubtitle.text(chat: chat, metadata: metadata)
    }

    /// The disappearing-message timer shown after the subtitle, as the compact "⏱ 1d" rather than
    /// a spelled-out sentence; none while catching up, which replaces the subtitle.
    private var toolbarDisappearingSeconds: UInt64? {
        guard !isCatchingUp else { return nil }
        return metadata?.disappearingMessageSecs
    }

    private func toggleChatInfo() {
        messenger.toggleInspector(for: chat.id)
    }

    func body(content: Content) -> some View {
        let workspace = messenger.workspace
        let infoTitle = L10n.string(
            isDetailsPanePresented ? "Hide Chat Info" : "Show Chat Info",
            locale: locale
        )

        content
            .onGeometryChange(for: CGFloat.self, of: { $0.size.width }) { paneWidth = $0 }
            // Keep window title updated for Window menu / Mission Control while hosting a clickable
            // avatar+title+subtitle in the leading toolbar slot (no pill chrome) and Search + More
            // on the far trailing right.
            .navigationTitle(chat.title)
            .toolbar(removing: .title)
            .toolbarBackgroundVisibility(.hidden, for: .windowToolbar)
            .toolbar {
                ToolbarItem(placement: .navigation) {
                    Button(action: toggleChatInfo) {
                        // The header opens Chat Info and, clicked again, closes it (M-147).
                        ConversationToolbarHeaderLabel(
                            chat: chat,
                            subtitle: toolbarSubtitle,
                            disappearingSeconds: toolbarDisappearingSeconds,
                            isOfficial: officialAccounts.isOfficialDirectChat(chat)
                        )
                    }
                    // No pressed dimming: a click opens or closes Chat Info, and the header stays still.
                    .buttonStyle(ConversationHeaderButtonStyle())
                    // While selecting, the header only names the chat: no link pointer, tooltip or
                    // hint promising the Chat Info it won't open.
                    .disabled(workspace.isTimelineSelectionMode)
                    .allowsHitTesting(!workspace.isTimelineSelectionMode)
                    .pointerStyle(workspace.isTimelineSelectionMode ? .default : .link)
                    .help(workspace.isTimelineSelectionMode ? "" : infoTitle)
                    // The label replaces the header's own, so it names the badge too.
                    .accessibilityLabel(
                        ConversationToolbarHeaderLabel.accessibilityTitle(
                            chat: chat, isOfficial: officialAccounts.isOfficialDirectChat(chat), locale: locale)
                    )
                    .accessibilityHint(workspace.isTimelineSelectionMode ? "" : infoTitle)
                    .accessibilityIdentifier("conversation.info.open")
                    .modifier(ToolbarHuggingWidth(maxWidth: headerMaxWidth))
                }
                .sharedBackgroundVisibilityIfAvailable(.hidden)

                if #available(macOS 26.0, *) {
                    ToolbarSpacer(.flexible, placement: .primaryAction)
                }

                // While Chat Info is open, its ✕ leads the trailing cluster, which the toolbar
                // sets over the pane: the ✕ at the pane's leading edge, Find and More at its
                // trailing edge, on one line (M-147). The toolbar draws it, so it takes clicks
                // in the toolbar band, which a view inside the pane cannot. While a page is
                // pushed inside Chat Info, the same circle is its back chevron, and the gap
                // after it carries the page's title (M-161).
                if showsChatInfoClose {
                    ToolbarItem(placement: .primaryAction) {
                        if let pushedChatInfoPage {
                            Button(action: pushedChatInfoPage.onBack) {
                                Label(L10n.string("Back", locale: locale), systemImage: "chevron.left")
                            }
                            .help(L10n.string("Back", locale: locale))
                            .accessibilityIdentifier("conversation.info.back")
                        } else {
                            Button(action: toggleChatInfo) {
                                Label(L10n.string("Hide Chat Info", locale: locale), systemImage: "xmark")
                            }
                            .help(L10n.string("Hide Chat Info", locale: locale))
                            .accessibilityIdentifier("conversation.info.close")
                        }
                    }
                    if #available(macOS 26, *) {
                        ToolbarItem(placement: .primaryAction) {
                            ChatInfoToolbarPageTitle(title: pushedChatInfoPage?.title)
                                .frame(width: ChatInfoToolbarMetrics.closeToPillGap, alignment: .leading)
                        }
                        .sharedBackgroundVisibility(.hidden)
                    } else if let title = pushedChatInfoPage?.title {
                        ToolbarItem(placement: .primaryAction) {
                            ChatInfoToolbarPageTitle(title: title)
                        }
                    }
                }

                // Find and More: one trailing group of unframed template symbols (M-20). No
                // Info button: the header opens and closes Chat Info, the pane has its own ✕,
                // and More and the Conversation menu name it (M-147).
                ToolbarItemGroup(placement: .primaryAction) {
                    // No "on" state: the open Find bar already shows it is open. Clicked while
                    // the bar is open, it closes it, as Done and Escape do (M-147).
                    Button {
                        if model.search.isActive { onCloseSearch() } else { onSearch() }
                    } label: {
                        Label(L10n.string("Find", locale: locale), systemImage: "magnifyingglass")
                    }
                    .help(L10n.string("Find in Conversation…", locale: locale))
                    .disabled(!canSearch && !model.search.isActive)
                    .accessibilityIdentifier("conversation.search.open")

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
            .messageDeletionConfirmation(in: model)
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
                GroupImagePickerSheet(searchClient: workspace.groupImageSearchClient, model: imageSearchModel)
                    .environment(\.endingGroupIds, endingGroupIds)
                    .environment(\.isBulkLeavingChats, isBulkLeavingChats)
            }
    }
}

/// A page pushed inside Chat Info, as the toolbar shows it: a back chevron in place of the ✕, and
/// the page's title beside it (M-161).
struct ChatInfoPushedPage {
    /// The page's name; nil for a person's profile, whose hero already names them.
    let title: String?
    /// Pops the page, as its Escape does.
    let onBack: () -> Void

    /// A profile takes precedence over Shared Media. Opened without Chat Info, it is the root
    /// and the toolbar keeps its Close button.
    static func current(in workspace: WorkspaceState, sharedMedia: Binding<Bool>, locale: Locale) -> Self? {
        guard workspace.isGroupDetailsPresented else { return nil }
        if workspace.contactDetailsTarget != nil {
            return Self(title: nil) { workspace.closeContactDetails() }
        }
        if sharedMedia.wrappedValue {
            return Self(title: L10n.string("Shared Media", locale: locale)) { sharedMedia.wrappedValue = false }
        }
        return nil
    }
}

/// The room between Chat Info's ✕ (or back chevron) and the Find and More pill, holding a pushed
/// page's title on its leading edge (M-161).
struct ChatInfoToolbarPageTitle: View {
    let title: String?

    var body: some View {
        Group {
            if let title {
                Text(title)
                    .font(.headline)
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                    .textSelection(.disabled)
                    .accessibilityAddTraits(.isHeader)
                    .padding(.leading, ChatInfoToolbarMetrics.pageTitleLeadingInset)
            } else {
                Color.clear
                    .frame(height: 1)
                    .accessibilityHidden(true)
            }
        }
        // Pointer events in this title and its empty space belong to the window’s title bar.
        .allowsHitTesting(false)
    }
}

/// Where Chat Info's ✕ sits in the toolbar (M-147).
enum ChatInfoToolbarMetrics {
    /// Added to the toolbar's own spacing (about 6 pt) after the back chevron, so a pushed page's
    /// title sits as far from it as System Settings' title from its back and forward buttons,
    /// measured at 12 pt on macOS 26 (M-175).
    static let pageTitleLeadingInset: CGFloat = 6
    /// What the ✕, the Find and More pill, the toolbar's inset at each edge and its item spacing
    /// take of the pane's width, measured on macOS 26.
    static let occupiedWidth: CGFloat = 136
    /// The clear room between the ✕ and the pill, so the ✕ sits as far in from the pane's leading
    /// edge as the pill from its trailing edge.
    static let closeToPillGap: CGFloat = MessagesLayout.chatInfoColumnWidth - occupiedWidth
    /// The Find and More pill with the toolbar's spacing before it, measured on macOS 26.
    static let findMorePillWidth: CGFloat = 96
    /// Clear room kept between the header and whatever the toolbar sets after it.
    static let headerTrailingRoom: CGFloat = 24
}

/// Shared leading header content (chat avatar + title + subtitle) used by both the live
/// conversation toolbar and the 1-frame switching placeholder so chat switches never flash.
/// The avatar is the iOS header size, with room on every side, so the header reads as the chat's
/// identity rather than a cramped toolbar glyph.
struct ConversationToolbarHeaderLabel: View {
    /// Between the avatar and the title.
    static let avatarSpacing: CGFloat = 12

    let chat: ChatItem
    let subtitle: String
    /// The chat's disappearing-message timer, drawn after the subtitle in its compact form.
    var disappearingSeconds: UInt64? = nil
    /// A direct chat with one of White Noise's own accounts: the Official badge after the name.
    /// Decided per chat by the caller, so opening another chat — a look-alike name, a nickname,
    /// a group — draws the header without it.
    var isOfficial = false

    /// What VoiceOver reads for the header button, whose label replaces the one drawn here.
    static func accessibilityTitle(chat: ChatItem, isOfficial: Bool, locale: Locale) -> String {
        guard isOfficial else { return chat.title }
        return "\(chat.title), \(L10n.string("Official verified account", locale: locale))"
    }

    var body: some View {
        HStack(spacing: Self.avatarSpacing) {
            ProfileImageAvatarView(
                seed: chat.avatarSeed,
                initials: chat.title,
                sanitizedPictureURL: chat.sanitizedPictureURL,
                localImagePayload: chat.groupImagePayload,
                size: MessagesLayout.conversationHeaderAvatarSize,
                isSelected: false
            )

            VStack(alignment: .leading, spacing: 0) {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(chat.title)
                        .font(.headline)
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                        .truncationMode(.tail)
                        // The full name over the title itself, which a narrow header truncates; the
                        // rest of the button keeps its own Show / Hide Chat Info help.
                        .help(chat.title)
                    // Fixed size, so a narrow header truncates the name and keeps the badge whole.
                    if isOfficial {
                        OfficialAccountBadge()
                    }
                }
                if !subtitle.isEmpty || (disappearingSeconds ?? 0) > 0 {
                    DisappearingMessageHeaderSubtitle(durationSeconds: disappearingSeconds, subtitle: subtitle)
                        .font(.subheadline)
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
            }
        }
        .padding([.top, .bottom, .trailing], MessagesLayout.conversationHeaderInset)
        .padding(.leading, MessagesLayout.conversationHeaderLeadingInset)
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
    @Environment(\.officialAccounts) private var officialAccounts
    let chat: ChatItem
    let metadata: ConversationMetadata?

    var body: some View {
        Color.clear
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .navigationTitle(chat.title)
            .toolbar(removing: .title)
            .toolbarBackgroundVisibility(.hidden, for: .windowToolbar)
            .toolbar {
                ToolbarItem(placement: .navigation) {
                    ConversationToolbarHeaderLabel(
                        chat: chat,
                        subtitle: ConversationHeaderSubtitle.text(chat: chat, metadata: metadata),
                        disappearingSeconds: metadata?.disappearingMessageSecs,
                        isOfficial: officialAccounts.isOfficialDirectChat(chat)
                    )
                }
                .sharedBackgroundVisibilityIfAvailable(.hidden)

                if #available(macOS 26.0, *) {
                    ToolbarSpacer(.flexible, placement: .primaryAction)
                }

                ToolbarItemGroup(placement: .primaryAction) {
                    Button {
                    } label: {
                        Label(L10n.string("Find", locale: locale), systemImage: "magnifyingglass")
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
        showsChatInfoClose: Bool,
        pushedChatInfoPage: ChatInfoPushedPage?,
        blockedUsersModel: BlockedUsersViewModel,
        isGroupImagePickerPresented: Binding<Bool>,
        onSearch: @escaping () -> Void,
        onCloseSearch: @escaping () -> Void,
        canSearch: Bool,
        pendingSelectionDeletion: Binding<SelectedMessagesDeletion?>,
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
                showsChatInfoClose: showsChatInfoClose,
                pushedChatInfoPage: pushedChatInfoPage,
                blockedUsersModel: blockedUsersModel,
                isGroupImagePickerPresented: isGroupImagePickerPresented,
                onSearch: onSearch,
                onCloseSearch: onCloseSearch,
                canSearch: canSearch,
                pendingSelectionDeletion: pendingSelectionDeletion,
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
                    let subtitle = ConversationHeaderSubtitle.text(chat: chat, metadata: metadata)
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

/// The destructive alert in front of the selection bar's Delete (M-1, M-31). It offers the scopes
/// the whole selection allows, as the single-message confirmation does for one row: Delete From This Device
/// always, and Delete for Everyone only when every selected message can go for everyone. It acts
/// only on the selection it describes: it closes as soon as the account, chat, selection or any
/// message's eligibility changes, and the confirm checks the live selection again before deleting.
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
                    choices: confirmed.choices.map { choice in
                        .init(title: choice.title(locale: locale), isDestructive: choice.isDestructive) {
                            confirm(confirmed, scope: choice.scope)
                        }
                    },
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

    private func confirm(_ confirmed: SelectedMessagesDeletion, scope: MessageDeletionScope) {
        guard !isDeleting else { return }
        isDeleting = true
        let workspace = messenger.workspace
        Task { @MainActor in
            defer { isDeleting = false }
            await conversationModel.attempt {
                await confirmed.deleteIfCurrent(scope: scope, in: messenger) { message in
                    if let failure = await FailedSendDiscard.run(
                        message, model: conversationModel, workspace: workspace)
                    {
                        conversationModel.actionFailure = failure
                    }
                }
            }
        }
    }
}

/// What the selection bar's Delete would do right now (M-1). Delete acts on the whole selection or
/// not at all, in one scope the user picks: every selected message must be one the user may at
/// least delete for themselves, and a selected row that has scrolled out of the loaded window
/// counts as one that can't go. Delete for Everyone is offered only when every selected message
/// allows it (all the user's own, or an admin in a group); otherwise only Delete From This Device is. Failed
/// sends among them are discarded on this device in either scope, as `deleteSelectedMessages` does.
struct SelectedMessagesDeletion: Equatable {
    /// One button of the confirmation, first one rightmost, as `NoDefaultConfirmationContent`
    /// orders its choices.
    struct Choice: Equatable {
        let scope: MessageDeletionScope
        let titleKey: String
        let isDestructive: Bool

        func title(locale: Locale) -> String { L10n.string(titleKey, locale: locale) }
    }

    let accountId: String?
    let chatId: String
    /// Who loses the messages under Delete for Everyone, named in the alert (M-1).
    let subject: ChatConfirmationSubject
    /// Messages others received: hidden here for Delete From This Device, retracted for Delete for Everyone.
    let deliveredIds: Set<String>
    /// Failed sends nobody received, discarded on this device only.
    let unsentIds: Set<String>
    /// Every selected id, including ones the action could not act on. Replacing any of them
    /// requires a new confirmation.
    let selectedIds: Set<String>
    /// Every selected message may be deleted for everyone.
    let canDeleteForEveryone: Bool

    init(workspace: WorkspaceState, chat: ChatItem) {
        let capabilities = workspace.selectedTimelineMessagesForAction.map {
            (message: $0, capability: workspace.messageDeletionCapability($0))
        }
        let deletable = capabilities.filter(\.capability.canDelete)
        accountId = workspace.activeAccountId
        chatId = chat.id
        subject = chat.confirmationSubject
        deliveredIds = Set(deletable.filter { !$0.message.isLocalPublishFailure }.map(\.message.id))
        unsentIds = Set(deletable.filter(\.message.isLocalPublishFailure).map(\.message.id))
        selectedIds = workspace.selectedTimelineMessageIds
        canDeleteForEveryone = deletable.allSatisfy(\.capability.canDeleteForEveryone)
    }

    /// The selection bar's Delete is on: the selection is non-empty and every message in it can go.
    var canDelete: Bool {
        let actionable = deliveredIds.count + unsentIds.count
        return actionable > 0 && actionable == selectedIds.count
    }

    var choices: [Choice] {
        guard !deliveredIds.isEmpty else {
            // Unsent messages are discarded the same way in either scope.
            return [Choice(scope: .forMe, titleKey: "Remove", isDestructive: true)]
        }
        // Hides the messages here alone, so it stays a plain button, as for one message (M-1).
        var choices = [Choice(scope: .forMe, titleKey: "Delete From This Device", isDestructive: false)]
        if canDeleteForEveryone {
            choices.append(Choice(scope: .forEveryone, titleKey: "Delete for Everyone", isDestructive: true))
        }
        return choices
    }

    /// Apply the answer only while it still describes this window's active selection. Returns the
    /// message to show when a deletion failed, or `nil`.
    @discardableResult
    func deleteIfCurrent(
        scope: MessageDeletionScope,
        in messenger: MessengerCommandContext,
        discardFailedSend: (MessageItem) async -> Void
    ) async -> String? {
        guard canDelete, let chat = messenger.activeChat(matching: chatId),
            Self(workspace: messenger.workspace, chat: chat) == self
        else { return nil }
        guard scope == .forMe || canDeleteForEveryone else { return nil }
        return await messenger.workspace.deleteSelectedMessages(scope: scope, discardFailedSend: discardFailedSend)
    }

    /// The chat's name is part of the snapshot only when the alert quotes it: only Delete for
    /// Everyone names who loses the messages, so a rename must not close an alert without it.
    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.accountId == rhs.accountId && lhs.chatId == rhs.chatId
            && lhs.deliveredIds == rhs.deliveredIds && lhs.unsentIds == rhs.unsentIds
            && lhs.selectedIds == rhs.selectedIds && lhs.canDeleteForEveryone == rhs.canDeleteForEveryone
            && (!lhs.namesSubject || lhs.subject == rhs.subject)
    }

    private var namesSubject: Bool { canDeleteForEveryone && !deliveredIds.isEmpty }

    func title(locale: Locale) -> String {
        if deliveredIds.isEmpty {
            return L10n.plural("Remove %lld Unsent Messages?", Int64(unsentIds.count), locale: locale)
        }
        // Counts the messages the scopes act on; the unsent ones are counted in the body (M-1).
        return L10n.plural("Delete %lld Messages?", Int64(deliveredIds.count), locale: locale)
    }

    /// One sentence naming what each offered scope does, then the note about unsent messages (M-31).
    func message(locale: Locale) -> String {
        guard !deliveredIds.isEmpty else {
            return L10n.string(
                unsentIds.count == 1
                    ? "Nobody received it, so it’s removed from this device only."
                    : "Nobody received them, so they’re removed from this device only.",
                locale: locale
            )
        }
        let isOne = deliveredIds.count == 1
        let scopes: String
        if canDeleteForEveryone {
            // The body names the scopes in the order their buttons stand, and who loses the
            // messages under Delete for Everyone (M-1).
            scopes = Self.bothScopesExplanation(subject: subject, isOne: isOne, locale: locale)
        } else {
            scopes = L10n.string(
                isOne
                    ? "This message will be hidden on this Mac only."
                    : "These messages will be hidden on this Mac only.",
                locale: locale
            )
        }
        guard !unsentIds.isEmpty else { return scopes }
        let note = L10n.plural(
            "%lld unsent messages will be removed from this device only.", Int64(unsentIds.count), locale: locale)
        return "\(scopes) \(note)"
    }

    private static func bothScopesExplanation(
        subject: ChatConfirmationSubject,
        isOne: Bool,
        locale: Locale
    ) -> String {
        switch subject {
        case .namedGroup(let name):
            let format = L10n.string(
                isOne
                    ? "Delete From This Device hides it only on this Mac. Delete for Everyone removes it for everyone in “%@”."
                    : "Delete From This Device hides them only on this Mac. Delete for Everyone removes them for everyone in “%@”.",
                locale: locale
            )
            return String(format: format, PeerDisplayText.templateFragment(name))
        case .directChat(let peerName):
            let format = L10n.string(
                isOne
                    ? "Delete From This Device hides it only on this Mac. Delete for Everyone removes it for you and %@."
                    : "Delete From This Device hides them only on this Mac. Delete for Everyone removes them for you and %@.",
                locale: locale
            )
            return String(format: format, PeerDisplayText.templateFragment(peerName))
        case .unnamedGroup:
            return L10n.string(
                isOne
                    ? "Delete From This Device hides it only on this Mac. Delete for Everyone removes it for everyone in this group."
                    : "Delete From This Device hides them only on this Mac. Delete for Everyone removes them for everyone in this group.",
                locale: locale
            )
        case .unnamedChat:
            return L10n.string(
                isOne
                    ? "Delete From This Device hides it only on this Mac. Delete for Everyone removes it for everyone in this chat."
                    : "Delete From This Device hides them only on this Mac. Delete for Everyone removes them for everyone in this chat.",
                locale: locale
            )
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

#Preview("Conversation header label") {
    ConversationToolbarHeaderLabel(chat: ChatItem.samples[0], subtitle: "3 members")
        .padding()
}

#Preview("Conversation header label — official") {
    ConversationToolbarHeaderLabel(chat: ChatItem.samples[0], subtitle: "", isOfficial: true)
        .padding()
}

#Preview("Conversation header label — disappearing messages") {
    ConversationToolbarHeaderLabel(chat: ChatItem.samples[0], subtitle: "4 members", disappearingSeconds: 86_400)
        .padding()
}

#Preview("Chat Info page title") {
    ChatInfoToolbarPageTitle(title: "Shared Media")
        .padding()
}

/// The header's line under the title. A direct chat's header names the person and nothing more,
/// so it drops the "Direct message" label; its timer and Catching up still show (M-152).
enum ConversationHeaderSubtitle {
    static func text(chat: ChatItem, metadata: ConversationMetadata?) -> String {
        chat.isDirect ? "" : (metadata?.subtitle ?? chat.subtitle)
    }
}

/// A plain button that does not dim while pressed, so the header does not blink on each click.
private struct ConversationHeaderButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
    }
}

/// Caps a toolbar item's width without making it stretchable. A plain `.frame(maxWidth:)` gives the
/// item a range of widths, so the toolbar grows it to fill the row, and its empty part takes the
/// clicks that should move the window. This reports one width, its content's, up to the cap, so the
/// row past the content stays the toolbar's own space (M-177).
struct ToolbarHuggingWidth: ViewModifier {
    let maxWidth: CGFloat?

    func body(content: Content) -> some View {
        HuggingWidthLayout(maxWidth: maxWidth) { content }
    }
}

private struct HuggingWidthLayout: Layout {
    let maxWidth: CGFloat?

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard let subview = subviews.first else { return .zero }
        let ideal = subview.sizeThatFits(.unspecified)
        let width = min(ideal.width, maxWidth ?? .infinity, proposal.width ?? .infinity)
        return CGSize(
            width: width, height: subview.sizeThatFits(ProposedViewSize(width: width, height: proposal.height)).height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        subviews.first?.place(
            at: bounds.origin, anchor: .topLeading,
            proposal: ProposedViewSize(width: bounds.width, height: bounds.height))
    }
}

extension EnvironmentValues { @Entry var groupImageSearchModel: WebImageSearchViewModel? = nil }
