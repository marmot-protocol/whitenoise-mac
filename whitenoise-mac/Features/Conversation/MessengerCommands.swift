import AppKit
import MarmotKit
import SwiftUI

/// Commands are published by the main messenger scene. Capture the owning account and revalidate
/// it against the live workspace at invocation, including after a command starts an async task.
struct MessengerCommandContext {
    let workspace: WorkspaceState
    let accountID: String
    var selectedConversation: () -> ConversationViewModel? = { nil }
    var onSearchAllMessages: () -> Void = {}
    /// Whether the sidebar search (`⇧⌘F`) is in front of an open New Chat / New Group draft.
    var isComposerCovered: () -> Bool = { false }
    /// Puts that covering search away so the draft is in view again.
    var onUncoverComposer: () -> Void = {}

    let isMessengerWindowTarget: () -> Bool

    var isAvailable: Bool {
        workspace.showsMessengerChrome && workspace.activeAccountId == accountID && isMessengerWindowTarget()
    }

    static func acceptsCommandsInKeyWindow() -> Bool {
        acceptsCommands(
            keyWindow: NSApp.keyWindow,
            messengerWindow: ConversationWindowIdentity.window,
            modalWindow: NSApp.modalWindow
        )
    }

    static func acceptsCommands(keyWindow: NSWindow?, messengerWindow: NSWindow?, modalWindow: NSWindow?) -> Bool {
        guard let keyWindow else { return false }
        return keyWindow === messengerWindow && keyWindow.attachedSheet == nil && modalWindow == nil
    }

    func activeChat(matching chatID: String) -> ChatItem? {
        guard isAvailable, let chat = workspace.selectedChat, chat.id == chatID else { return nil }
        return chat
    }

    var isInspectorOpen: Bool {
        workspace.isGroupDetailsPresented || workspace.contactDetailsTarget != nil
    }

    /// Menu commands request the destination explicitly. The native inspector binding also
    /// receives automatic split-view reveals caused by resizing, which must leave Chat Info closed.
    func toggleInspector(for chatID: String) {
        guard activeChat(matching: chatID) != nil, !workspace.isTimelineSelectionMode else { return }
        if isInspectorOpen {
            InspectorCollapse.closeChatInfo(in: ConversationWindowIdentity.window, workspace: workspace)
        } else {
            Task {
                guard let chat = activeChat(matching: chatID), !workspace.isTimelineSelectionMode else { return }
                await workspace.showGroupDetails(for: chat)
            }
        }
    }

    func newChat() {
        guard isAvailable else { return }
        guard !workspace.isNewChatComposerVisible else {
            // A draft is already open, perhaps behind the sidebar search: show it, never reset it.
            if isComposerCovered() { onUncoverComposer() }
            return
        }
        workspace.showNewChat()
    }

    func searchAllMessages() {
        guard isAvailable else { return }
        onSearchAllMessages()
    }
}

/// Pure eligibility and routing policy for Edit › Find commands (K01, K04, N09, #1042, #1043).
/// Kept out of the SwiftUI `Commands` body so unit tests can assert enablement and direction
/// directly without driving AppKit menus.
@MainActor
enum ConversationFindCommandPolicy {
    static func canUseConversation(
        messenger: MessengerCommandContext?,
        conversation: ConversationSearchCommand?
    ) -> Bool {
        guard let conversation, let messenger, conversation.accountID == messenger.accountID else {
            return false
        }
        // Details now live in a native trailing `.inspector` beside the transcript rather than
        // overlaying it, so Find (`⌘F` / `⌘G` / `⇧⌘G` / `⌘E`) stays available while Chat Info is open.
        return messenger.activeChat(matching: conversation.chatID) != nil
    }

    /// Find in Conversation opens the Find bar only where the header's Find button is enabled: an
    /// empty chat has nothing to search.
    static func canOpenFind(
        messenger: MessengerCommandContext?,
        conversation: ConversationSearchCommand?
    ) -> Bool {
        canUseConversation(messenger: messenger, conversation: conversation) && conversation?.hasMessages == true
    }

    static func canFindNext(
        messenger: MessengerCommandContext?,
        conversation: ConversationSearchCommand?
    ) -> Bool {
        canUseConversation(messenger: messenger, conversation: conversation)
            && conversation?.model.canGoToNewerMatch == true
    }

    static func canFindPrevious(
        messenger: MessengerCommandContext?,
        conversation: ConversationSearchCommand?
    ) -> Bool {
        canUseConversation(messenger: messenger, conversation: conversation)
            && conversation?.model.canGoToOlderMatch == true
    }

    static func selectedQueryForFind(
        messenger: MessengerCommandContext?,
        conversation: ConversationSearchCommand?
    ) -> String? {
        guard canOpenFind(messenger: messenger, conversation: conversation), let conversation else {
            return nil
        }
        return conversation.selectedTextForFind()
    }

    static func findNext(
        messenger: MessengerCommandContext?,
        conversation: ConversationSearchCommand?
    ) {
        guard canFindNext(messenger: messenger, conversation: conversation) else { return }
        conversation?.model.goToNewerMatch()
    }

    static func findPrevious(
        messenger: MessengerCommandContext?,
        conversation: ConversationSearchCommand?
    ) {
        guard canFindPrevious(messenger: messenger, conversation: conversation) else { return }
        conversation?.model.goToOlderMatch()
    }

    static func useSelectionForFind(
        messenger: MessengerCommandContext?,
        conversation: ConversationSearchCommand?
    ) {
        guard let conversation, let query = selectedQueryForFind(messenger: messenger, conversation: conversation)
        else { return }
        conversation.useSelectionForFind(query)
    }
}

extension FocusedValues {
    @Entry var messengerCommands: MessengerCommandContext?
    @Entry var sidebarSearchFocus: SidebarSearchFocus?
}

struct SidebarSearchFocus {
    let request: () -> Void
}

struct MessengerCommands: Commands {
    @FocusedValue(\.messengerCommands) private var messenger
    @FocusedValue(\.conversationSearch) private var conversation
    @FocusedValue(\.sidebarSearchFocus) private var sidebarSearchFocus
    let locale: Locale
    let endingGroupIDs: Set<String>
    var isLocked: Bool = false
    /// The account's Read Aloud, whichever chat it is reading from.
    var readAloud: ReadAloudViewModel?

    private var canUseMessenger: Bool { !isLocked && messenger?.isAvailable == true }
    private var canOpenFind: Bool {
        !isLocked && ConversationFindCommandPolicy.canOpenFind(messenger: messenger, conversation: conversation)
    }
    private var canFindNext: Bool {
        !isLocked && ConversationFindCommandPolicy.canFindNext(messenger: messenger, conversation: conversation)
    }
    private var canFindPrevious: Bool {
        !isLocked && ConversationFindCommandPolicy.canFindPrevious(messenger: messenger, conversation: conversation)
    }
    private var canUseSelectionForFind: Bool {
        !isLocked
            && ConversationFindCommandPolicy.selectedQueryForFind(messenger: messenger, conversation: conversation)
                != nil
    }

    var body: some Commands {
        CommandGroup(after: .newItem) {
            Button(L10n.string("New Chat…", locale: locale)) {
                messenger?.newChat()
            }
            .keyboardShortcut("n", modifiers: .command)
            .disabled(
                !canUseMessenger
                    || (messenger?.workspace.isNewChatComposerVisible == true
                        && messenger?.isComposerCovered() != true)
            )
        }
        CommandGroup(after: .textEditing) {
            Menu(L10n.string("Find", locale: locale)) {
                Button(L10n.string("Find in Conversation…", locale: locale)) {
                    guard canOpenFind else { return }
                    conversation?.open()
                }
                .keyboardShortcut("f", modifiers: .command)
                .disabled(!canOpenFind)

                Button(L10n.string("Find Next", locale: locale)) {
                    ConversationFindCommandPolicy.findNext(messenger: messenger, conversation: conversation)
                }
                .keyboardShortcut("g", modifiers: .command)
                .disabled(!canFindNext)

                Button(L10n.string("Find Previous", locale: locale)) {
                    ConversationFindCommandPolicy.findPrevious(messenger: messenger, conversation: conversation)
                }
                .keyboardShortcut("g", modifiers: [.command, .shift])
                .disabled(!canFindPrevious)

                Button(L10n.string("Use Selection for Find", locale: locale)) {
                    ConversationFindCommandPolicy.useSelectionForFind(
                        messenger: messenger,
                        conversation: conversation
                    )
                }
                .keyboardShortcut("e", modifiers: .command)
                .disabled(!canUseSelectionForFind)

                Divider()

                Button(L10n.string("Search All Messages…", locale: locale)) {
                    messenger?.searchAllMessages()
                }
                .keyboardShortcut("f", modifiers: [.command, .shift])
                .disabled(!canUseMessenger)

                Button(L10n.string("Focus Sidebar Search", locale: locale)) {
                    guard canUseMessenger else { return }
                    sidebarSearchFocus?.request()
                }
                .keyboardShortcut("f", modifiers: [.command, .option])
                .disabled(!canUseMessenger || sidebarSearchFocus == nil)
            }
        }
        // No SidebarCommands: the chat list can't be hidden for now (M-19), so View › Hide Sidebar
        // would be a command with nothing to do.
        CommandGroup(after: .sidebar) {
            let chatID = messenger?.workspace.selectedChat?.id
            Button(
                L10n.string(messenger?.isInspectorOpen == true ? "Hide Inspector" : "Show Inspector", locale: locale)
            ) {
                if let chatID { messenger?.toggleInspector(for: chatID) }
            }
            .keyboardShortcut("i", modifiers: [.control, .command])
            .disabled(!canUseMessenger || chatID == nil || messenger?.workspace.isTimelineSelectionMode == true)
        }
        CommandMenu(L10n.string("Conversation", locale: locale)) {
            if !isLocked, let messenger, let conversation, conversation.accountID == messenger.accountID,
                let chat = messenger.activeChat(matching: conversation.chatID)
            {
                ConversationMenuItems(
                    messenger: messenger,
                    conversation: messenger.selectedConversation(),
                    chat: chat,
                    locale: locale,
                    endingGroupIDs: endingGroupIDs
                )
            } else {
                Button(L10n.string("Mark as Unread", locale: locale)) {}.disabled(true)
                Button(L10n.string("Mute", locale: locale)) {}.disabled(true)
                Button(L10n.string("Archive", locale: locale)) {}.disabled(true)
                Button(L10n.string("Show Chat Info", locale: locale)) {}.disabled(true)
                // What is being read may be from a chat that is no longer open, or play on with only
                // Settings in front: it stays in reach.
                if !isLocked, let readAloud { ReadAloudMenuItems(model: readAloud, locale: locale) }
            }
        }
    }
}

/// Which read-state action the Conversation menu offers for the active chat.
enum ConversationUnreadMenuAction: Equatable {
    case markRead
    case clearUnreadReminder
    case markUnread

    /// The row menu's action for the same state change, so both menus share its title and symbol.
    var menuAction: ChatRowMenuAction {
        switch self {
        case .markRead: .markRead
        case .clearUnreadReminder: .clearUnread
        case .markUnread: .markUnread
        }
    }

    var titleKey: String { menuAction.titleKey }

    static func resolve(for chat: ChatItem) -> Self {
        if chat.unreadCount > 0 {
            return .markRead
        }
        return chat.manuallyMarkedUnread ? .clearUnreadReminder : .markUnread
    }

    static func isEnabled(
        action: Self,
        canChangePreferences: Bool,
        hasConversationSnapshot: Bool
    ) -> Bool {
        guard canChangePreferences else { return false }
        switch action {
        case .markRead:
            return hasConversationSnapshot
        case .clearUnreadReminder, .markUnread:
            return true
        }
    }
}

struct ConversationMenuItems: View {
    let messenger: MessengerCommandContext
    let conversation: ConversationViewModel?
    let chat: ChatItem
    let locale: Locale
    let endingGroupIDs: Set<String>
    var onSetGroupImage: (() -> Void)? = nil

    var body: some View {
        let workspace = messenger.workspace
        let actions = ChatMenuActions(workspace: workspace, chat: chat)
        // Not `archivedChatItem`, whose index is not observed.
        let isArchived = workspace.archivedChatsByAccount[messenger.accountID]?.contains { $0.id == chat.id } == true
        let unreadAction = ConversationUnreadMenuAction.resolve(for: chat)

        let capabilities = conversation?.snapshot?.header.capabilities
        let metadata = workspace.conversationMetadataByChat[chat.id]
        if let onSetGroupImage,
            ConversationToolbarEligibility.canSetGroupImage(
                for: chat,
                capabilities: capabilities,
                metadata: metadata
            )
        {
            Button {
                guard let currentChat = messenger.activeChat(matching: chat.id),
                    ConversationToolbarEligibility.canSetGroupImage(
                        for: currentChat,
                        capabilities: conversation?.snapshot?.header.capabilities,
                        metadata: workspace.conversationMetadataByChat[currentChat.id]
                    )
                else { return }
                onSetGroupImage()
            } label: {
                Label(L10n.string("Set group image", locale: locale), systemImage: "photo.badge.plus")
            }

            Divider()
        }

        Button {
            Task {
                guard isCurrent() else { return }
                switch unreadAction {
                case .markRead:
                    guard let conversation else { return }
                    await actions.markAsRead(conversation: conversation)
                case .clearUnreadReminder:
                    await workspace.setChatManuallyUnread(chat, manuallyUnread: false)
                case .markUnread:
                    await workspace.setChatManuallyUnread(chat, manuallyUnread: true)
                }
            }
        } label: {
            ChatRowMenuLabel(action: unreadAction.menuAction, locale: locale)
        }
        .disabled(
            !ConversationUnreadMenuAction.isEnabled(
                action: unreadAction,
                canChangePreferences: actions.canChangePreferences,
                hasConversationSnapshot: conversation?.snapshot != nil
            )
        )

        ChatMuteMenu(actions: actions, locale: locale, isCurrent: isCurrent)

        Button {
            Task {
                guard isCurrent() else { return }
                await actions.setArchived(!isArchived)
            }
        } label: {
            ChatRowMenuLabel(action: isArchived ? .unarchive : .archive, locale: locale)
        }
        .disabled(!actions.canArchive)

        Button(L10n.string(messenger.isInspectorOpen ? "Hide Chat Info" : "Show Chat Info", locale: locale)) {
            messenger.toggleInspector(for: chat.id)
        }
        .disabled(workspace.isTimelineSelectionMode)

        if let readAloud = conversation?.readAloud {
            if !chat.pendingConfirmation {
                Toggle(
                    L10n.string("Auto-Read New Messages", locale: locale),
                    isOn: Binding(
                        get: { readAloud.isAutoReadOn(groupIdHex: chat.id) },
                        set: { isOn in
                            guard isCurrent() else { return }
                            readAloud.setAutoRead(isOn, groupIdHex: chat.id)
                        }
                    )
                )
            }
            ReadAloudMenuItems(model: readAloud, locale: locale)
        }

        if let destructive = ChatDestructiveActions.action(for: chat) {
            Divider()
            let item: ChatRowMenuAction = destructive == .leave ? .leave : .deleteLocally
            Button(L10n.string(item.titleKey, locale: locale), role: .destructive) {
                switch destructive {
                case .deleteLocally:
                    guard isCurrent() else { return }
                    actions.requestDeleteLocally(endingGroupIDs: endingGroupIDs)
                case .leave:
                    Task {
                        guard isCurrent() else { return }
                        await actions.requestLeave(endingGroupIDs: endingGroupIDs)
                    }
                }
            }
            .disabled(!actions.canPerformDestructive(destructive, endingGroupIDs: endingGroupIDs))
        }
    }

    private func isCurrent() -> Bool {
        messenger.activeChat(matching: chat.id) != nil
    }
}

#Preview("Conversation menu commands") {
    let workspace = WorkspaceState.preview()
    if let accountID = workspace.activeAccountId, let chat = workspace.selectedChat {
        VStack {
            ConversationMenuItems(
                messenger: MessengerCommandContext(
                    workspace: workspace, accountID: accountID, isMessengerWindowTarget: { true }),
                conversation: nil, chat: chat, locale: .current, endingGroupIDs: []
            )
        }
        .padding()
    }
}
