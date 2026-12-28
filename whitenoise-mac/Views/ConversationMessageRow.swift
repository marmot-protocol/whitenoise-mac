import AppKit
import MarmotKit
import SwiftUI

/// Per-conversation hover-selection gate. Bubbles register a local `isSelectable` binding;
/// `activate` flips only the previous and newly active bubble so hover does not invalidate
/// the non-lazy transcript `ForEach` parent (whitenoise-mac#397). SwiftUI calls this from
/// main-thread view lifecycle / hover callbacks; it intentionally publishes no observable
/// state back to `ConversationView`.
///
/// It also owns the transcript's secondary click. The hovered bubble's text is backed by an
/// AppKit selection view, and AppKit hands a right-click to the deepest view under the pointer,
/// so on that bubble's words the text view's own Copy / Look Up menu used to open instead of the
/// message menu. While any bubble registers a menu target, a local monitor sends a secondary click
/// on a bubble row to the row's hosting view instead, which resolves the bubble's own
/// `.contextMenu`, adds Copy Selection for the current text selection beside the message's own
/// Copy Text, and marks the bubble as the menu's target for as long as the menu is open.
final class ConversationHoverSelectionCoordinator {
    private var activeMessageID: String?
    private var registrations: [String: Binding<Bool>] = [:]
    private var menuTargets: [String: Binding<Bool>] = [:]
    /// Clears a row's hover strip. A menu's tracking loop delivers no hover exits, so a row the
    /// pointer last crossed would keep its strip beside the open menu as a second set of controls.
    private var hoverResets: [String: () -> Void] = [:]
    private var secondaryClickMonitor: Any?
    private var pendingMenu: (messageID: String, menu: NSMenu)?

    isolated deinit {
        if let secondaryClickMonitor { NSEvent.removeMonitor(secondaryClickMonitor) }
    }

    func register(
        messageID: String,
        isSelectable: Binding<Bool>,
        isMenuTarget: Binding<Bool>? = nil,
        resetHover: (() -> Void)? = nil
    ) {
        registrations[messageID] = isSelectable
        isSelectable.wrappedValue = activeMessageID == messageID
        if let resetHover { hoverResets[messageID] = resetHover }
        if let isMenuTarget {
            menuTargets[messageID] = isMenuTarget
            installSecondaryClickMonitorIfNeeded()
        }
    }

    func unregister(messageID: String) {
        if pendingMenu?.messageID == messageID {
            menuTargets[messageID]?.wrappedValue = false
            pendingMenu = nil
        }
        if activeMessageID == messageID {
            activeMessageID = nil
        }
        registrations.removeValue(forKey: messageID)
        menuTargets.removeValue(forKey: messageID)
        hoverResets.removeValue(forKey: messageID)
        if menuTargets.isEmpty, let secondaryClickMonitor {
            NSEvent.removeMonitor(secondaryClickMonitor)
            self.secondaryClickMonitor = nil
        }
    }

    func activate(messageID: String) {
        guard activeMessageID != messageID else { return }
        if let previousID = activeMessageID {
            registrations[previousID]?.wrappedValue = false
        }
        activeMessageID = messageID
        registrations[messageID]?.wrappedValue = true
    }

    func reset() {
        if let pendingMenu { menuTargets[pendingMenu.messageID]?.wrappedValue = false }
        pendingMenu = nil
        if let activeMessageID {
            registrations[activeMessageID]?.wrappedValue = false
        }
        activeMessageID = nil
    }

    private func installSecondaryClickMonitorIfNeeded() {
        guard secondaryClickMonitor == nil else { return }
        secondaryClickMonitor = NSEvent.addLocalMonitorForEvents(matching: [.rightMouseDown, .leftMouseDown]) {
            [weak self] event in
            let handled = MainActor.assumeIsolated { self?.presentMessageMenu(for: event) ?? false }
            return handled ? nil : event
        }
    }

    private static func canPresentMessageMenu(in window: NSWindow) -> Bool {
        // A confirmation can belong to the message's child picker instead of the conversation.
        NSApp.modalWindow == nil && window.attachedSheet == nil
            && window.childWindows?.contains(where: { $0.attachedSheet != nil }) != true
    }

    /// Opens the message menu for a secondary click on a registered bubble's row, wherever on the
    /// row it lands. Returns false, leaving the event to AppKit, for anything else: another row,
    /// another window's content, or a row whose menu is empty (selection mode).
    private func presentMessageMenu(for event: NSEvent) -> Bool {
        let isSecondaryClick =
            event.type == .rightMouseDown
            || (event.type == .leftMouseDown && event.modifierFlags.contains(.control))
        guard isSecondaryClick, let window = event.window, let contentView = window.contentView else { return false }
        // A window with a sheet or alert attached, or under an app-modal panel, takes no clicks:
        // leave the event to AppKit, which refuses it, rather than open the menu behind the sheet.
        guard window.attachedSheet == nil, NSApp.modalWindow == nil else { return false }
        let point = contentView.superview?.convert(event.locationInWindow, from: nil) ?? event.locationInWindow
        guard let hit = contentView.hitTest(point) else { return false }
        var ancestor: NSView? = hit
        while let view = ancestor, !(view is TranscriptHostingCell) {
            ancestor = view.superview
        }
        guard let cell = ancestor as? TranscriptHostingCell else { return false }
        // A sheet on the child picker does not disable the parent window in AppKit. Consume the
        // row event here so its native text or SwiftUI context menu cannot bypass that sheet.
        guard Self.canPresentMessageMenu(in: window) else { return true }
        guard let messageID = cell.rowId,
            let isMenuTarget = menuTargets[messageID],
            hit === cell.host.view || hit.isDescendant(of: cell.host.view),
            let menu = cell.host.view.menu(for: event),
            !menu.items.isEmpty
        else { return false }
        guard pendingMenu == nil else { return true }
        pendingMenu = (messageID, menu)
        NotificationCenter.default.post(name: .messageContextMenuWillOpen, object: window)
        isMenuTarget.wrappedValue = true
        for (otherID, resetHover) in hoverResets where otherID != messageID { resetHover() }
        // The menu opens a frame later, not from inside this event: SwiftUI commits the target's
        // fill on a later pass of the run loop, and the menu's modal tracking loop would start
        // before that pass ran, leaving the row unmarked for as long as the menu is open.
        let host = cell.host.view
        Task { @MainActor [weak self, weak cell, weak window] in
            try? await Task.sleep(for: Self.menuTargetCommitDelay)
            // The row was recycled for another message in between: no menu for a row that moved.
            guard let self, pendingMenu?.menu === menu else { return }
            defer {
                if pendingMenu?.menu === menu {
                    isMenuTarget.wrappedValue = false
                    pendingMenu = nil
                }
            }
            guard let cell, cell.rowId == messageID, menuTargets[messageID] != nil else { return }
            // A sheet or modal panel that arrived during the wait takes the click, as it would
            // have at the click itself.
            guard let window, host.window === window, Self.canPresentMessageMenu(in: window) else { return }
            host.layoutSubtreeIfNeeded()
            host.displayIfNeeded()
            guard let currentMenu = host.menu(for: event), !currentMenu.items.isEmpty else { return }
            if let copySelection = Self.copySelectionItem(in: host, window: window) {
                // Just above Copy Text, so the reaction palette stays the menu's first row and the
                // two copy scopes sit together.
                let copyTextTitle = L10n.string("Copy Text")
                if let copyTextIndex = currentMenu.items.firstIndex(where: { $0.title == copyTextTitle }) {
                    currentMenu.insertItem(copySelection, at: copyTextIndex)
                } else {
                    currentMenu.addItem(.separator())
                    currentMenu.addItem(copySelection)
                }
            }
            NSMenu.popUpContextMenu(currentMenu, with: event, for: host)
        }
        return true
    }

    /// About one display frame: long enough for the run loop to commit the target's fill, short
    /// enough that the menu still opens under the click.
    private static let menuTargetCommitDelay: Duration = .milliseconds(16)

    /// Copy for text selected inside the clicked row, offered beside the message's own Copy Text
    /// (which copies the whole message). Nil when nothing in that row is selected, or when the
    /// selection view cannot hand over its text without writing it to the general pasteboard.
    private static func copySelectionItem(in host: NSView, window: NSWindow) -> NSMenuItem? {
        guard let responder = window.firstResponder as? NSView,
            responder.isDescendant(of: host),
            let text = selectedText(of: responder), !text.isEmpty
        else { return nil }
        let copier = ConcealedSelectionCopier(text: text)
        let item = NSMenuItem(
            title: L10n.string("Copy Selection"), action: #selector(ConcealedSelectionCopier.copySelection(_:)),
            keyEquivalent: "")
        // A menu item holds its target weakly; the represented object keeps the copier alive.
        item.target = copier
        item.representedObject = copier
        return item
    }

    /// The selected text, read without the responder's own Copy: that would publish the excerpt
    /// on the general pasteboard without the concealed marker, where a clipboard manager can
    /// keep it before the marked copy replaces it.
    private static func selectedText(of responder: NSView) -> String? {
        if let textView = responder as? NSTextView {
            let string = textView.string as NSString
            let parts = textView.selectedRanges.map(\.rangeValue)
                .filter { $0.length > 0 && NSMaxRange($0) <= string.length }
                .map { string.substring(with: $0) }
            return parts.isEmpty ? nil : parts.joined(separator: "\n")
        }
        // Other selection views hand their selection over through a uniquely named pasteboard
        // that only this call knows, released as soon as it is read.
        guard let requestor = responder as? NSServicesMenuRequestor else { return nil }
        let scratch = NSPasteboard.withUniqueName()
        defer { scratch.releaseGlobally() }
        scratch.clearContents()
        guard requestor.writeSelection?(to: scratch, types: [.string]) == true else { return nil }
        return scratch.string(forType: .string)
    }
}

/// Copy Selection's action: the excerpt and the concealed marker Copy Text uses, which keeps it
/// out of clipboard history, published together as one pasteboard item, so no reader ever sees
/// the text without the marker.
private final class ConcealedSelectionCopier: NSObject {
    private let text: String

    init(text: String) {
        self.text = text
    }

    @MainActor @objc func copySelection(_ sender: Any?) {
        let item = NSPasteboardItem()
        item.setString(text, forType: .string)
        item.setString(text, forType: WorkspaceState.concealedPasteboardType)
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.writeObjects([item])
    }
}

private struct ConversationHoverSelectionCoordinatorKey: EnvironmentKey {
    static let defaultValue = ConversationHoverSelectionCoordinator()
}

extension EnvironmentValues {
    @Entry var initialRowHover: String? = nil
    var conversationHoverSelectionCoordinator: ConversationHoverSelectionCoordinator {
        get { self[ConversationHoverSelectionCoordinatorKey.self] }
        set { self[ConversationHoverSelectionCoordinatorKey.self] = newValue }
    }
}

struct ConversationMessageRow: View {
    @Environment(WorkspaceState.self) private var workspace
    @Environment(\.initialRowHover) private var initialRowHover
    /// The pointer is over this row while messages are being selected.
    @State private var isSelectionHovering = false
    let message: MessageItem
    let safetyModel: GroupSafetyViewModel
    let conversationModel: ConversationViewModel
    /// Whether this conversation is a direct chat. Passed by value from `TranscriptRowContext` so
    /// visible rows never observe `workspace.selectedChat` (which changes with every update of the
    /// open chat). Required so callers cannot silently fail open on agent secret answers or
    /// misclassify group moderation and sender chrome.
    let isDirect: Bool
    /// The person a direct chat is with; a message from anyone else in it names its sender.
    let directPeerAccountIdHex: String?
    /// Whether this account can vote here; mirrors whether the composer is usable.
    var canVoteInPolls = false
    /// Whether in-chat Find is currently open.
    var isSearchActive = false
    var showsDebugMetadata = false
    var timestampReferenceDate = Date()
    var timestampLocale = AppLanguage.currentLocale
    /// Where the row sits in its run of messages from one person.
    var cluster: MessageClusterPosition = .standalone
    /// The reader opened this long message with "Read more" (`ConversationViewModel.expandedBodies`).
    var isBodyExpanded = false
    /// Shared agent row actions configured once by `ConversationView` with the live transcript's
    /// capabilities (`canInterrupt`, slash-command insertion, thread navigation).
    let agentActions: AgentRowActions
    let onOpenImageGallery: (MessageImageGalleryPresentation) -> Void
    let onNavigateToMessage: (String) -> Void

    // Receives the resolved MessageItem by value (not via a shared @Observable lookup),
    // so SwiftUI diffs each row by value and only re-runs the rows that actually changed
    // instead of invalidating every visible row on each page load / streaming update.
    var body: some View {
        // `mediaDownloads` is observation-ignored to keep unrelated timeline rows isolated. This
        // narrow token is the explicit invalidation path when Storage clears every attachment.
        let _ = workspace.mediaCacheGeneration
        // Only chat bubbles are selectable; `toggleMessageSelection` ignores system/notice rows,
        // so they must not show a checkbox or carry button semantics in selection mode. A deleted
        // message has nothing left to forward, copy or delete, so it is skipped too.
        let isSelected = workspace.selectedTimelineMessageIds.contains(message.id)
        // A message deleted after it was selected keeps its mark until it is deselected, so the
        // count in the toolbar never includes a row the reader cannot take back.
        if workspace.isTimelineSelectionMode, Self.isSelectable(message) || isSelected {
            // The bubble draws its mark inside the band's leading end
            // (`MessageSelectionMark`); the row only adds the quiet selection fill. While
            // selecting, the row is the only click target: a click on a reaction, a quote, a link
            // or an attachment selects the message instead of acting on it. The target reaches as
            // far as the fill does, so the mark out in the margin selects its row too, and the
            // pointer's row takes a quieter band, which ties a mark far from a short bubble to it.
            // The hit shape, tap and hover belong to the widened clear layer itself, before the
            // negative padding: applied after it, they would take the padding's frame, which is
            // the row's own width, and a click on the mark would land outside it.
            content
                .allowsHitTesting(false)
                .padding(.leading, TranscriptRowHighlight.contentStepIn)
                .background {
                    TranscriptRowHighlight(isVisible: isSelected, isHovered: isSelectionHovering)
                }
                .overlay {
                    Color.clear
                        .contentShape(Rectangle())
                        .onTapGesture { toggleSelection() }
                        .onAppear { if initialRowHover != nil { isSelectionHovering = true } }
                        .onHover { isSelectionHovering = $0 }
                        .onDisappear { isSelectionHovering = false }
                        .padding(.horizontal, -TranscriptRowHighlight.horizontalReach)
                        .padding(.vertical, -TranscriptRowHighlight.verticalSelectionPadding)
                }
                .accessibilityElement(children: .combine)
                .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
                .accessibilityLabel(
                    isSelected ? L10n.string("Deselect message") : L10n.string("Select message")
                )
                .accessibilityAction { toggleSelection() }
        } else if workspace.isTimelineSelectionMode {
            // Rows selection mode skips (polls, notices, deleted messages) take no clicks until
            // Done, so a click meant to select cannot vote or open anything. They step in with
            // the rest, so every row keeps its line.
            content
                .allowsHitTesting(false)
                .padding(.leading, TranscriptRowHighlight.contentStepIn)
        } else {
            content
        }
    }

    private func toggleSelection() {
        guard Self.isSelectable(message) || workspace.selectedTimelineMessageIds.contains(message.id) else { return }
        workspace.toggleMessageSelection(message)
    }

    /// Whether selection mode offers this row: a chat bubble that still has its message, and not an
    /// own send nobody received, whose own menu offers no Select either. A row already selected
    /// keeps its mark (the caller checks `isSelected` too), so it can still be taken back.
    static func isSelectable(_ message: MessageItem, at now: Date = .now) -> Bool {
        message.presentation.isChatBubble && !message.isDeleted && !message.isUndeliveredSend(at: now)
    }

    @ViewBuilder
    private var content: some View {
        if let item = message.agent?.item {
            AgentItemRow(
                message: message,
                item: item,
                timeLabel: message.timeLabel(at: timestampReferenceDate, locale: timestampLocale),
                actions: agentActions
            )
        } else if message.presentation.isChatBubble, message.isDeleted, message.deletionSource == .admin {
            // An admin's removal reads as an event in the chat, like a system message, rather
            // than as something the author still says: no bubble, nothing to select, and only
            // Message Info in its menu.
            AdminDeletedMessageRow(
                message: message, showsDebugMetadata: showsDebugMetadata, timestampLocale: timestampLocale,
                showsSelectedMark: workspace.isTimelineSelectionMode
                    && workspace.selectedTimelineMessageIds.contains(message.id),
                onShowInfo: { workspace.showMessageInfo(message) })
        } else if message.presentation.isChatBubble {
            MessageBubble(
                message: message,
                safetyModel: safetyModel,
                customEmojiImages: conversationModel.customEmojiImages,
                conversationModel: conversationModel,
                isDirect: isDirect,
                directPeerAccountIdHex: directPeerAccountIdHex,
                isSearchActive: isSearchActive,
                isReadOnly: !canVoteInPolls,
                showsDebugMetadata: showsDebugMetadata,
                timestampReferenceDate: timestampReferenceDate,
                timestampLocale: timestampLocale,
                cluster: cluster,
                isBodyExpanded: isBodyExpanded,
                onOpenImageGallery: onOpenImageGallery,
                onNavigateToMessage: onNavigateToMessage
            )
            // The agent's remark made while it works: quieter than its answer, and never alerts.
            .opacity(message.agent?.isCommentary == true ? 0.62 : 1)
            // A voice message played here pauses Read Aloud, and Read Aloud stops it.
            .environment(\.messagePlaybackFocus, conversationModel.playbackFocus)
        } else if message.presentation == .poll, let poll = message.poll {
            // Pass MDK's confirmed `poll` directly so bars, vote counts, and "Poll closed" never
            // claim an unconfirmed optimistic tally; `pendingSelection` only marks in-flight changes
            // while the poll is still open.
            PollMessageRow(
                poll: poll,
                isOutgoing: message.isOutgoing,
                senderName: showsSenderName ? message.senderName : nil,
                timeLabel: message.timeLabel(at: timestampReferenceDate, locale: timestampLocale),
                pendingSelection: conversationModel.pendingPollSelections[message.id],
                onVote: canVoteInPolls && message.invalidationStatus == nil ? vote(for: poll) : nil,
                onViewVotes: poll.participants > 0 ? viewVotes(for: poll) : nil,
                menuActions: { [workspace, message, conversationModel] in
                    // Remove for a poll that never went out, as a bubble's failed send offers it.
                    let discard: (() -> Void)? =
                        message.isLocalPublishFailure
                        ? {
                            Task {
                                await conversationModel.attempt {
                                    await FailedSendDiscard.run(message, model: conversationModel, workspace: workspace)
                                }
                            }
                        }
                        : nil
                    return MessageRowAction.all(for: message, workspace: workspace, discardFailedSend: discard)
                },
                deliveryIndicator: message.pollDeliveryIndicator,
                timeHelp: message.timestampHelp(locale: timestampLocale),
                senderAvatar: pollSenderAvatar,
                isSelecting: workspace.isTimelineSelectionMode
            )
        } else if let event = message.unsupportedEvent {
            VStack(alignment: message.isOutgoing ? .trailing : .leading, spacing: 4) {
                UnsupportedEventRow(
                    event: event,
                    isOutgoing: message.isOutgoing,
                    senderName: showsSenderName ? message.senderName : nil,
                    timeLabel: message.timeLabel(at: timestampReferenceDate, locale: timestampLocale),
                    onCopyJSON: { [workspace] json in workspace.copyText(json) }
                )
                if showsDebugMetadata {
                    MessageDebugMetadataView(message: message, isOutgoing: message.isOutgoing)
                }
            }
            // An own event keeps the same trailing edge as a sent bubble.
            .padding(
                .trailing,
                message.isOutgoing
                    ? MessageSelectionMark.contentClearance(isSelecting: workspace.isTimelineSelectionMode) : 0
            )
        } else {
            TimelineNoticeRow(message: message, showsDebugMetadata: showsDebugMetadata)
        }
    }
}

extension ConversationMessageRow {
    /// A poll or unsupported-event card names its sender only at the start of a run, like a bubble.
    fileprivate var showsSenderName: Bool {
        cluster.startsCluster && showsSenderIdentity
    }

    private var showsSenderIdentity: Bool {
        MessageBubble.showsSenderIdentity(
            for: message, isDirect: isDirect, directPeerAccountIdHex: directPeerAccountIdHex)
    }

    /// An incoming poll's avatar gutter, matching a bubble's: every row of a run keeps it,
    /// only the run's last row shows the avatar.
    fileprivate var pollSenderAvatar: PollSenderAvatar? {
        guard showsSenderIdentity else { return nil }
        var showContact: (() -> Void)?
        if !workspace.isTimelineSelectionMode {
            showContact = { [workspace, message] in
                Task { await workspace.showContactDetails(for: message) }
            }
        }
        return PollSenderAvatar(
            seed: message.senderAccountIdHex,
            name: message.senderName,
            sanitizedPictureURL: message.senderSanitizedPictureURL,
            imagePayload: message.senderImagePayload,
            isVisible: cluster.endsCluster,
            onShowContact: showContact
        )
    }

    /// `poll` is MDK's tally, not the in-flight overlay: the sheet lists what MDK projected.
    fileprivate func viewVotes(for poll: MessagePoll) -> () -> Void {
        { [conversationModel, message] in
            conversationModel.showPollVotes(messageIdHex: message.id, poll: poll)
        }
    }

    fileprivate func vote(for poll: MessagePoll) -> (String) -> Void {
        { [conversationModel, message] optionId in
            Task {
                await conversationModel.attempt {
                    do {
                        try await conversationModel.votePoll(option: optionId, messageIdHex: message.id, poll: poll)
                        return nil
                    } catch {
                        return "\(L10n.string("Vote failed")): \(UserFacingError.message(for: error))"
                    }
                }
            }
        }
    }
}

struct TimelineNoticeRow: View {
    @Environment(WorkspaceState.self) private var workspace
    let message: MessageItem
    let showsDebugMetadata: Bool

    // Plain centered secondary text, as iOS draws a system event: no capsule, glyph or time.
    var body: some View {
        HStack {
            Spacer(minLength: 24)

            VStack(spacing: 4) {
                Text(message.body)
                    .font(.caption)
                    .lineLimit(3)
                    .multilineTextAlignment(.center)

                if showsDebugMetadata {
                    MessageDebugMetadataView(message: message, isOutgoing: false)
                }
            }
            .foregroundStyle(.secondary)
            .padding(.vertical, 4)
            .frame(maxWidth: 520)
            .contextMenu {
                Button {
                    workspace.copyText(of: message)
                } label: {
                    Label(L10n.string("Copy Text"), systemImage: "doc.on.doc")
                }
            }

            Spacer(minLength: 24)
        }
    }
}

/// A message an admin deleted: the mapped "deleted by an admin" line as plain centered secondary
/// caption text, the way a system message is drawn (M-40). Offers only Message Info in its menu.
struct AdminDeletedMessageRow: View {
    let message: MessageItem
    var showsDebugMetadata = false
    var timestampLocale = AppLanguage.currentLocale
    /// The message was selected before an admin removed it and is still selected: the caption
    /// keeps the checked mark until it is deselected, and is never offered for selection again.
    var showsSelectedMark = false
    /// Opens Message Info, the one action the caption's menu keeps; nil offers no menu.
    var onShowInfo: (() -> Void)? = nil

    var body: some View {
        VStack(spacing: 4) {
            Text(message.body)
                .font(.caption)
                .lineLimit(3)
                .multilineTextAlignment(.center)
                // The caption carries no time of its own; the full date is on hover, as on a bubble's.
                .help(message.timestampHelp(locale: timestampLocale))

            if showsDebugMetadata {
                MessageDebugMetadataView(message: message, isOutgoing: false)
            }
        }
        .foregroundStyle(.secondary)
        .padding(.vertical, 4)
        .frame(maxWidth: 520)
        .frame(maxWidth: .infinity)
        .padding(.horizontal, 24)
        // In the same column as a bubble's mark, inside the selection band's leading end.
        .overlay(alignment: .leading) {
            if showsSelectedMark {
                MessageSelectionMark(isSelected: true)
                    .offset(x: MessageSelectionMark.leadingOffset)
            }
        }
        .contextMenu {
            if let onShowInfo {
                Button(L10n.string("Message Info…"), action: onShowInfo)
            }
        }
    }
}

/// The quiet rounded fill behind a row selected in selection mode: the lighter secondary fill
/// step, so a gray received bubble keeps a visible edge against it. Like the sidebar's selected
/// row, it is inset from the transcript's edges with continuous corners, and it holds the
/// selection mark drawn in its leading end. A message whose menu or reaction picker is open marks
/// its bubble instead (`BubbleBackground`).
struct TranscriptRowHighlight: View {
    let isVisible: Bool
    /// The pointer is over an unselected row while selecting: the quieter tertiary step, so the
    /// row under the pointer reads as the one a click selects without looking selected already.
    var isHovered = false

    /// The transcript rows' side margin (`TranscriptRowCell`'s horizontal padding), which the band
    /// reaches into: the conversation's 16 pt side line, so avatars, received bubbles in a direct
    /// chat and sent bubbles stand on the same lines as the header's avatar and the composer.
    static let transcriptSideMargin: CGFloat = 16
    /// How far the band stays in from the transcript's edges, so it reaches as far past the row's
    /// content as the sidebar's selected row does past its own (`MessagesLayout.chatRowFillOutset`,
    /// 4 pt, on the chat-list branch).
    static let edgeInset: CGFloat = transcriptSideMargin - 4
    /// How far the fill reaches past the row's content on each side.
    static let horizontalReach: CGFloat = transcriptSideMargin - edgeInset
    /// The rounded rectangle the system sidebar draws for its selected row (M-22).
    static let cornerRadius: CGFloat = 10
    /// The band's padding at its sides: before the selection mark at its leading end, and after a
    /// sent bubble at its trailing end (M-213). Rows step in on entering selection mode to make
    /// that room (`contentStepIn`), so checking a row moves nothing.
    static let selectionPadding: CGFloat = 10
    /// The band's padding above and below the message: tighter than at the sides, so a run of
    /// selected messages reads as a list rather than as boxes (M-213).
    nonisolated static let verticalSelectionPadding: CGFloat = 4
    /// How far every row's content steps in from the leading side line while selecting, so the
    /// band, which keeps its place, holds the mark column at its leading end before the avatar or
    /// bubble.
    static let contentStepIn: CGFloat = selectionPadding + MessageSelectionMark.columnWidth - horizontalReach
    /// The least room a row keeps above and below its content while selecting: the band's padding
    /// and a hairline gap from the next row's band.
    nonisolated static let selectionRowInset: CGFloat = verticalSelectionPadding + 2

    private var fillColor: Color {
        if isVisible { return WNColor.fillSecondaryHover }
        return isHovered ? WNColor.fillTertiary : .clear
    }

    var body: some View {
        RoundedRectangle(cornerRadius: Self.cornerRadius, style: .continuous)
            .fill(fillColor)
            .padding(.horizontal, -Self.horizontalReach)
            .padding(.vertical, -Self.verticalSelectionPadding)
            .allowsHitTesting(false)
    }
}

/// Selection mode's mark, drawn in one fixed column inside the selection band's leading end, so
/// every row's mark lines up at the window's left, sent and received alike (M-213). Every row
/// steps in by `TranscriptRowHighlight.contentStepIn` to make room for the column; sent bubbles,
/// which end on the trailing side line at rest, step in by `contentClearance` so the band keeps
/// its padding after them.
struct MessageSelectionMark: View {
    let isSelected: Bool

    static let size: CGFloat = 18
    /// Breathing room between the mark and the row's avatar or bubble.
    static let gap: CGFloat = 8
    /// The mark and its gap: the room the column takes beside its neighbours.
    static let columnWidth: CGFloat = size + gap
    /// Where the mark sits from the leading edge of the row's (stepped-in) content: one column
    /// before it.
    static let leadingOffset: CGFloat = -columnWidth
    /// How far a sent bubble stands in from the row's trailing edge: none at rest, so it ends on
    /// the side line, and the band's side padding while selecting.
    static func contentClearance(isSelecting: Bool) -> CGFloat {
        isSelecting ? TranscriptRowHighlight.selectionPadding - TranscriptRowHighlight.horizontalReach : 0
    }

    var body: some View {
        Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
            .font(.body)
            .foregroundStyle(isSelected ? WNColor.textPrimary : WNColor.backgroundContentTertiary)
            .frame(width: Self.size, height: Self.size)
            .accessibilityHidden(true)
    }
}

struct MessageDebugMetadataView: View {
    let message: MessageItem
    let isOutgoing: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(message.debugTitle)
                .font(.caption2.weight(.semibold))
            Text(message.debugDetail)
                .font(.caption2)
                .lineLimit(1)
        }
        .foregroundStyle(WNColor.backgroundContentTertiary)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct MessageReplyContextView: View {
    let context: MessageReplyContext
    let isOutgoing: Bool
    /// The quoted message is the viewer's own: the quote names "You", as a reply on iOS does,
    /// rather than the viewer's own display name.
    var quotesViewer = false
    /// Stretch the card to the width it is offered, so the quote spans the bubble instead of
    /// hugging its text. The bubble offers it only the width of its widest part
    /// (`MessageBubbleColumn`), so a short quote never widens the bubble to its maximum.
    var fillsWidth = false
    let onOpen: () -> Void

    private var polarity: MessageBubblePolarity {
        MessageBubblePolarity(isOutgoing: isOutgoing)
    }

    /// The quoted message's first paragraph with its soft line breaks joined, so a quote of a
    /// message that opens with one line and a blank line hugs that line instead of spending its
    /// second line on the gap.
    nonisolated static func excerpt(of body: String) -> String {
        // Any line break counts (LF, CRLF, a line or paragraph separator), and a line of only
        // spaces is a paragraph break, as an empty one is.
        var collected: [String] = []
        for line in body.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline) {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty {
                if collected.isEmpty { continue }
                break
            }
            collected.append(trimmed)
        }
        return collected.isEmpty ? body : collected.joined(separator: " ")
    }

    var body: some View {
        Button(action: onOpen) {
            HStack(spacing: 8) {
                RoundedRectangle(cornerRadius: 2, style: .continuous)
                    .fill(polarity.secondaryContent)
                    .frame(width: 3)

                VStack(alignment: .leading, spacing: 2) {
                    // The quoted author at full strength and the quoted words one step down, so
                    // the quote reads as someone else's message and not as part of this one.
                    Text(quotesViewer ? L10n.string("You") : context.senderName)
                        .font(MessageTypography.quoteSender)
                        .foregroundStyle(polarity.content)
                        .lineLimit(1)

                    Text(Self.excerpt(of: context.body))
                        .font(MessageTypography.quoteBody)
                        .foregroundStyle(polarity.secondaryContent)
                        .lineLimit(2)
                        .multilineTextAlignment(.leading)
                }
            }
            .multilineTextAlignment(.leading)
            .frame(maxWidth: fillsWidth ? .infinity : nil, alignment: .leading)
            // A plain button hit-tests only the pixels its label draws, so without this the gaps
            // between the lines and beside a short name miss — on every quote, not only a
            // stretched one.
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .pointerStyle(.link)
        .help(L10n.string("Show replied-to message"))
        // iOS's quote card: its bar clear of the rounded corner, a two-line quote clear of the
        // trailing one, 6 pt above and below (M-197).
        .padding(.leading, MessageReplyMediaLayout.innerCornerRadius)
        .padding(.trailing, 10)
        .padding(.vertical, MessageReplyMediaLayout.outerInset)
        // An inset one step into the bubble it sits in, not a window-colored card: on the sent
        // bubble that is the opposite polarity from the window, so the quote's text takes the
        // bubble's own pair rather than a generic label color (T02, T07). Concentric with the
        // bubble around it.
        .background {
            RoundedRectangle(cornerRadius: MessageReplyMediaLayout.innerCornerRadius, style: .continuous)
                .fill(polarity.quoteFill)
        }
    }
}

/// A day's inline header: plain centered secondary text, as on iOS. Once it scrolls away, the
/// transcript's floating date (`TranscriptPinnedDateView`) carries the day instead.
///
/// It heads the day, so it sits closer to the day's first item than to the one before it, and it
/// is a step heavier than the regular system lines it can sit beside, so the two never read as
/// one list of equals.
struct TimelineDayHeaderView: View {
    let title: String

    /// Extra room above the header, past the gap between two runs.
    static let leadingSpace: CGFloat = 8
    /// Added to the cell's 12 pt gap under the header, so the day's first item sits as far below
    /// the date as the previous day's last item sits above it.
    static let trailingSpace: CGFloat = 12

    var body: some View {
        Text(title)
            .font(MessageTypography.dayDivider.weight(.semibold))
            .foregroundStyle(.secondary)
            .multilineTextAlignment(.center)
            .frame(maxWidth: .infinity)
            .padding(.top, Self.leadingSpace)
            .padding(.bottom, Self.trailingSpace)
            .accessibilityAddTraits(.isHeader)
    }
}

#if DEBUG
    #Preview("Attachment rows – Polarities") {
        VStack(alignment: .leading, spacing: 12) {
            MessageAttachmentStatusRow(
                systemImage: "doc.richtext",
                title: "architecture.pdf",
                detail: "PDF • 2.4 MB",
                isOutgoing: false,
                showsDisclosure: true
            )
            MessageAttachmentStatusRow(
                systemImage: "tablecells",
                title: "budget.xlsx",
                detail: "XLSX • 48 KB",
                isOutgoing: true,
                showsDisclosure: true
            )
            MessageAttachmentStatusRow(
                systemImage: "archivebox",
                title: "missing.zip",
                detail: L10n.string("Attachment unavailable"),
                isOutgoing: false,
                retryAction: {}
            )
            MessageAudioAttachmentPlaceholder(
                isOutgoing: true,
                accessibilityLabel: "Voice message"
            )
        }
        .frame(width: 360)
        .padding()
        .background(WNColor.backgroundPrimary)
    }

    #Preview("Admin-deleted message") {
        AdminDeletedMessageRow(
            message: MessageItem(
                id: "preview", senderName: "Avery", body: "This message was deleted by an admin.",
                sentAt: Date(), isDeleted: true, deletionSource: .admin, isOutgoing: false)
        )
        .padding()
        .frame(width: 480)
    }

    #Preview("Selection mark and row fill") {
        VStack(spacing: 12) {
            HStack {
                MessageSelectionMark(isSelected: false)
                Text(verbatim: "Not selected")
                Spacer()
            }
            HStack {
                MessageSelectionMark(isSelected: false)
                Text(verbatim: "Under the pointer")
                Spacer()
            }
            .background { TranscriptRowHighlight(isVisible: false, isHovered: true) }
            HStack {
                MessageSelectionMark(isSelected: true)
                Text(verbatim: "Selected")
                Spacer()
            }
            .background { TranscriptRowHighlight(isVisible: true) }
        }
        .padding(28)
        .frame(width: 420)
    }

    #Preview("Message actions & quick reactions") {
        VStack(spacing: 16) {
            QuickReactionPicker(
                emojis: ChatReactionDefaults.quick,
                selectedEmojis: ["👍"],
                onMoreEmoji: {},
                onPick: { _ in }
            )
            Menu {
                MessageOverflowMenu(
                    actions: [
                        MessageRowAction(kind: .info, title: "Message Info…", systemImage: nil, role: nil) {},
                        MessageRowAction(kind: .copy, title: "Copy Text", systemImage: "doc.on.doc", role: nil) {},
                        MessageRowAction(kind: .delete, title: "Delete…", systemImage: "trash", role: .destructive) {},
                    ]
                )
            } label: {
                MessageInlineActionIcon(systemName: "ellipsis", label: "More")
            }
            .menuStyle(.button)
            .buttonStyle(.plain)
            .menuIndicator(.hidden)
            .fixedSize()
        }
        .padding()
    }
#endif
