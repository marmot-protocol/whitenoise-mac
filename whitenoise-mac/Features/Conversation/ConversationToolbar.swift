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
    let isGroupImagePickerPresented: Binding<Bool>
    let onSearch: () -> Void
    /// Closes the Find bar, as its Done button and Escape do.
    let onCloseSearch: () -> Void
    /// Whether the transcript has anything to find; Find is disabled on an empty chat.
    let canSearch: Bool
    /// Whether Escape ends message selection. Off while chat-list selection is active so only one
    /// Escape target is installed: chat-list selection ends first, then message selection, then
    /// in-conversation search.
    let escapeEndsMessageSelection: Bool

    /// The conversation column's width, so the header can be held inside it (below).
    @State private var paneWidth: CGFloat = 0

    /// The widest the header may be. The toolbar sizes an item to its whole title, so a very long
    /// chat name would push Find, More and Chat Info's ✕ into the overflow menu; held to the
    /// column, the title truncates instead. While Chat Info is open its ✕ and the Find and More
    /// pill sit over the pane, so the header may use the column; otherwise the pill takes the
    /// column's trailing end.
    private var headerMaxWidth: CGFloat? {
        guard paneWidth > 0 else { return nil }
        let reserved = showsChatInfoClose
            ? ChatInfoToolbarMetrics.headerTrailingRoom
            : ChatInfoToolbarMetrics.headerTrailingRoom + ChatInfoToolbarMetrics.findMorePillWidth
        return max(0, paneWidth - reserved)
    }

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
        return ConversationHeaderSubtitle.text(chat: chat, metadata: metadata)
    }

    /// The disappearing-message timer shown after the subtitle, as the compact "⏱ 1d" rather than
    /// a spelled-out sentence; none while selecting or catching up, which replace the subtitle.
    private var toolbarDisappearingSeconds: UInt64? {
        guard !messenger.workspace.isTimelineSelectionMode, !isCatchingUp else { return nil }
        return metadata?.disappearingMessageSecs
    }

    private func toggleChatInfo() {
        let workspace = messenger.workspace
        guard let currentChat = messenger.activeChat(matching: chat.id) else { return }
        if isDetailsPanePresented {
            // At once, not sliding: the pane's content is gone on the first frame of a slide (M-148).
            var transaction = Transaction(animation: nil)
            transaction.disablesAnimations = true
            InspectorCollapse.collapseNow(in: NSApp.keyWindow)
            withTransaction(transaction) { workspace.closeGroupDetails() }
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
            isDetailsPanePresented ? "Hide Chat Info" : "Show Chat Info",
            locale: locale
        )

        content
            .onGeometryChange(for: CGFloat.self, of: { $0.size.width }) { paneWidth = $0 }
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

                    // Symbol actions in one group, the text completion action apart from them (M-20).
                    ToolbarItemGroup(placement: .primaryAction) {
                        ConversationSelectionToolbarActions(
                            messenger: messenger,
                            chatId: chat.id,
                            conversationModel: model
                        )
                    }

                    if #available(macOS 26.0, *) {
                        ToolbarSpacer(.fixed, placement: .primaryAction)
                    }

                    ToolbarItem(placement: .primaryAction) {
                        ConversationSelectionDoneButton(
                            workspace: workspace,
                            escapeEndsMessageSelection: escapeEndsMessageSelection
                        )
                    }
                } else {
                    ToolbarItem(placement: .navigation) {
                        Button(action: toggleChatInfo) {
                            // The header opens Chat Info and, clicked again, closes it (M-147).
                            ConversationToolbarHeaderLabel(
                                chat: chat,
                                subtitle: toolbarSubtitle,
                                disappearingSeconds: toolbarDisappearingSeconds
                            )
                        }
                        .buttonStyle(.plain)
                        .pointerStyle(.link)
                        .help(infoTitle)
                        .accessibilityLabel(chat.title)
                        .accessibilityHint(infoTitle)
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
                        ToolbarItem(placement: .primaryAction) {
                            ChatInfoToolbarPageTitle(title: pushedChatInfoPage?.title)
                        }
                        .sharedBackgroundVisibilityIfAvailable(.hidden)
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
                        .disabled(!canSearch)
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
            }
            .messageDeletionConfirmation()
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

/// A page pushed inside Chat Info, as the toolbar shows it: a back chevron in place of the ✕, and
/// the page's title beside it (M-161).
struct ChatInfoPushedPage {
    /// The page's name; nil for a person's profile, whose hero already names them.
    let title: String?
    /// Pops the page, as its Escape does.
    let onBack: () -> Void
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
                    .accessibilityAddTraits(.isHeader)
                    .padding(.leading, ChatInfoToolbarMetrics.pageTitleLeadingInset)
            } else {
                Color.clear
                    .frame(height: 1)
                    .accessibilityHidden(true)
            }
        }
        .frame(width: ChatInfoToolbarMetrics.closeToPillGap, alignment: .leading)
    }
}

/// Where Chat Info's ✕ sits in the toolbar (M-147).
enum ChatInfoToolbarMetrics {
    /// Added to the toolbar's own spacing (about 6 pt) after the back chevron, so a pushed page's
    /// title sits as far from it as System Settings' title from its back and forward buttons,
    /// measured at 12 pt on macOS 26 (M-175).
    static let pageTitleLeadingInset: CGFloat = 6
    /// Chat info's fixed width: `MessagesLayout.chatInfoColumnWidth`, which lives on the chat info
    /// branch this one does not build on. Converge on that one when both land.
    static let chatInfoColumnWidth: CGFloat = 380
    /// What the ✕, the Find and More pill, the toolbar's inset at each edge and its item spacing
    /// take of the pane's width, measured on macOS 26.
    static let occupiedWidth: CGFloat = 136
    /// The clear room between the ✕ and the pill, so the ✕ sits as far in from the pane's leading
    /// edge as the pill from its trailing edge.
    static let closeToPillGap: CGFloat = chatInfoColumnWidth - occupiedWidth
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
    /// Where the title starts, from the item's leading edge: the inset, the avatar and the gap.
    static var titleLeadingOffset: CGFloat {
        MessagesLayout.conversationHeaderLeadingInset + MessagesLayout.conversationHeaderAvatarSize + avatarSpacing
    }

    let chat: ChatItem
    let subtitle: String
    /// The chat's disappearing-message timer, drawn after the subtitle in its compact form.
    var disappearingSeconds: UInt64? = nil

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
                Text(chat.title)
                    .font(.headline)
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    // The full name over the title itself, which a narrow header truncates; the
                    // rest of the button keeps its own Show / Hide Chat Info help.
                    .help(chat.title)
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
                        disappearingSeconds: metadata?.disappearingMessageSecs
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
        escapeEndsMessageSelection: Bool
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
                escapeEndsMessageSelection: escapeEndsMessageSelection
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

private struct ConversationSelectionToolbarTitle: View {
    @Environment(\.locale) private var locale
    let count: Int

    var body: some View {
        Text(L10n.plural("%lld selected", Int64(count), locale: locale))
            .font(.headline)
            .monospacedDigit()
            .contentTransition(.numericText())
            // On the conversation title's column, so the header does not jump sideways into the
            // sidebar's edge when selection starts.
            .padding(.leading, ConversationToolbarHeaderLabel.titleLeadingOffset)
            .accessibilityIdentifier("conversation.selection.count")
    }
}

private struct ConversationSelectionToolbarActions: View {
    @Environment(\.locale) private var locale
    let messenger: MessengerCommandContext
    let chatId: String
    let conversationModel: ConversationViewModel

    var body: some View {
        let workspace = messenger.workspace
        let messages = workspace.selectedTimelineMessagesForAction
        let canForward = messages.contains(where: \.canForward)
        // Must match `WorkspaceState.deleteSelectedMessages`: bulk deletion acts only on messages
        // the user may delete for everyone (never silently mixing in local hides).
        let canDelete = messages.contains { workspace.messageDeletionCapability($0).canDeleteForEveryone }

        Button {
            guard messenger.activeChat(matching: chatId) != nil else { return }
            workspace.startForwarding(messages)
        } label: {
            Label(L10n.string("Forward", locale: locale), systemImage: "arrowshape.turn.up.right")
        }
        .help(L10n.string("Forward", locale: locale))
        .disabled(!canForward)
        .accessibilityIdentifier("conversation.selection.forward")

        Button(role: .destructive) {
            Task {
                guard messenger.activeChat(matching: chatId) != nil else { return }
                await workspace.deleteSelectedMessages { message in
                    await FailedSendDiscard.run(message, model: conversationModel, workspace: workspace)
                }
            }
        } label: {
            Label(L10n.string("Delete", locale: locale), systemImage: "trash")
        }
        .help(L10n.string("Delete", locale: locale))
        .disabled(!canDelete)
        .accessibilityIdentifier("conversation.selection.delete")
    }
}

/// The one prominent completion action trailing message selection (M-20): ends selection, as
/// Escape does, with the monochrome primary chrome.
private struct ConversationSelectionDoneButton: View {
    @Environment(\.locale) private var locale
    let workspace: WorkspaceState
    let escapeEndsMessageSelection: Bool

    var body: some View {
        Button(L10n.string("Done", locale: locale)) {
            workspace.cancelMessageSelection()
        }
        .wnPrimaryButtonStyle()
        // Toolbar buttons are capsules on macOS 26; the default rounded shape would square this one
        // off beside them. macOS 15.6 keeps native push-button geometry either way.
        .wnButtonShape(.capsule)
        .keyboardShortcut(escapeEndsMessageSelection ? .cancelAction : nil)
        .accessibilityIdentifier("conversation.selection.cancel")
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

#Preview("Conversation header label — disappearing messages") {
    ConversationToolbarHeaderLabel(chat: ChatItem.samples[0], subtitle: "4 members", disappearingSeconds: 86_400)
        .padding()
}

#Preview("Chat Info page title") {
    ChatInfoToolbarPageTitle(title: "Shared Media")
        .padding()
}

#Preview("Selection toolbar title") {
    ConversationSelectionToolbarTitle(count: 4)
        .padding()
}

#Preview("Selection Done button") {
    ConversationSelectionDoneButton(workspace: WorkspaceState.preview(), escapeEndsMessageSelection: true)
        .padding()
}

/// The header's line under the title. A direct chat's header names the person and nothing more,
/// so it drops the "Direct message" label; its timer and Catching up still show (M-152).
enum ConversationHeaderSubtitle {
    static func text(chat: ChatItem, metadata: ConversationMetadata?) -> String {
        chat.isDirect ? "" : (metadata?.subtitle ?? chat.subtitle)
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
        let width = min(ideal.width, maxWidth ?? .infinity)
        return CGSize(width: width, height: subview.sizeThatFits(ProposedViewSize(width: width, height: proposal.height)).height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        subviews.first?.place(
            at: bounds.origin, anchor: .topLeading,
            proposal: ProposedViewSize(width: bounds.width, height: bounds.height))
    }
}
