//
//  MessageMediaViews.swift
//  whitenoise-mac
//
//  Message rendering and media subsystem: message rows, MessageBubble,
//  visual-media grids/tiles, attachment rows, audio/video players, the
//  image gallery overlay, and inline message actions/reactions. Extracted
//  verbatim from MessengerShellView.swift (no behavior change).
//

import AVFoundation
import AVKit
import AppKit
import MarmotKit
import SwiftUI
import UniformTypeIdentifiers

/// Oversample factor applied to media thumbnails over their display-point size.
/// Because tiles use `scaledToFill` (which crops to the center square), a source
/// whose aspect ratio is `r:1` needs `r×` the display pixels on its shorter side
/// to stay crisp. 1.5 keeps the common 4:3/3:2 photo ratios sharp while decoding
/// ~44% fewer pixels than the previous 2× factor, which also lets ~2× more tiles
/// fit in the cost-bounded decoded-image cache.
private let mediaThumbnailOversample: CGFloat = 1.5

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
        guard let cell = ancestor as? TranscriptHostingCell,
            let messageID = cell.rowId,
            let isMenuTarget = menuTargets[messageID],
            hit === cell.host.view || hit.isDescendant(of: cell.host.view),
            let menu = cell.host.view.menu(for: event),
            !menu.items.isEmpty
        else { return false }
        guard pendingMenu == nil else { return true }
        pendingMenu = (messageID, menu)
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
            guard let window, host.window === window, window.attachedSheet == nil, NSApp.modalWindow == nil
            else { return }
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
    var conversationHoverSelectionCoordinator: ConversationHoverSelectionCoordinator {
        get { self[ConversationHoverSelectionCoordinatorKey.self] }
        set { self[ConversationHoverSelectionCoordinatorKey.self] = newValue }
    }
}

struct ConversationMessageRow: View {
    @Environment(WorkspaceState.self) private var workspace
    /// The pointer is over this row while messages are being selected.
    @State private var isSelectionHovering = false
    let message: MessageItem
    let safetyModel: GroupSafetyViewModel
    let conversationModel: ConversationViewModel
    /// Whether this account can vote here; mirrors whether the composer is usable.
    var canVoteInPolls = false
    var showsDebugMetadata = false
    var timestampReferenceDate = Date()
    var timestampLocale = AppLanguage.currentLocale
    /// Where the row sits in its run of messages from one person.
    var cluster: MessageClusterPosition = .standalone
    /// The reader opened this long message with "Read more" (`ConversationViewModel.expandedBodies`).
    var isBodyExpanded = false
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
                actions: conversationModel.agents.actions(
                    memberCount: conversationModel.snapshot?.header.memberCount,
                    isDirect: workspace.selectedChat?.isDirect ?? false,
                    copyText: { workspace.copyText($0) }
                )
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
        } else if message.presentation == .poll, let poll = message.poll {
            // Pass MDK's confirmed `poll` directly so bars, vote counts, and "Final results" never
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
                deliveryIndicator: message.pollDeliveryIndicator,
                timeHelp: message.timestampHelp(locale: timestampLocale),
                senderAvatar: pollSenderAvatar,
                isSelecting: workspace.isTimelineSelectionMode,
                retention: MessageRetentionCountdown(message: message).map {
                    PollFooterRetention(
                        countdown: $0, help: message.retentionExpirationLabel(locale: timestampLocale))
                }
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
        cluster.startsCluster && MessageBubble.showsSenderIdentity(for: message, in: workspace.selectedChat)
    }

    /// An incoming group poll's avatar gutter, matching a bubble's: every row of a run keeps it,
    /// only the run's last row shows the avatar.
    fileprivate var pollSenderAvatar: PollSenderAvatar? {
        guard MessageBubble.showsSenderIdentity(for: message, in: workspace.selectedChat) else { return nil }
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
        { [workspace, conversationModel, message] optionId in
            Task {
                do {
                    try await conversationModel.votePoll(option: optionId, messageIdHex: message.id, poll: poll)
                } catch {
                    workspace.reportUserActionError(
                        "\(L10n.string("Vote failed")): \(UserFacingError.message(for: error))"
                    )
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

/// The reaction details popover's body. It is the only view that reads
/// `conversationModel.reactionDetails`, so opening or closing one message's popover cannot widen
/// the observation of every bubble with reactions.
private struct MessageReactionDetailsPopoverContent: View {
    let conversationModel: ConversationViewModel
    let message: MessageItem
    @Binding var selectedEmoji: String?
    let dependencies: MessageReactionDetailsDependencies

    var body: some View {
        if let model = conversationModel.reactionDetails, model.messageIdHex == message.id {
            MessageReactionDetailsView(
                model: model,
                projected: MessageReactionDetails(projectedFrom: message),
                selectedEmoji: $selectedEmoji,
                dependencies: dependencies
            )
        }
    }
}

/// A reaction removal held for confirmation, with the details model whose complete list it was
/// resolved against (nil for a hover-strip or context-menu pick), so confirming re-validates it
/// against the same reactions.
private struct PendingReactionRemoval: Equatable {
    /// Each request is its own confirmation, even for the same pick.
    let id = UUID()
    let pick: MessageReactionPick
    let completeRead: MessageReactionsViewModel?

    static func == (lhs: Self, rhs: Self) -> Bool { lhs.id == rhs.id }
}

struct MessageBubble: View {
    @Environment(WorkspaceState.self) private var workspace
    /// Whether this row sits in a faded band (under the toolbar or above the composer).
    @Environment(\.transcriptCellVisibility) private var cellVisibility
    @Environment(\.conversationHoverSelectionCoordinator) private var hoverSelectionCoordinator
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.messageSearchHighlight) private var searchHighlight
    /// Hover and the hover strip's open popover. See `MessageInlineActionPresentation`.
    @State private var inlineActionPresentation = MessageInlineActionPresentation()
    /// The hover strip's own width, measured. See `inlineActions`.
    @State private var inlineActionWidth: CGFloat = 0
    /// The row's whole width and its content's, measured only for a row with media, whose strip
    /// may carry Download. See `foldsDownloadIntoMenu`.
    @State private var rowWidth: CGFloat = 0
    @State private var contentWidth: CGFloat = 0
    @State private var isSelectable = false
    /// The message menu is open on this row; see `ConversationHoverSelectionCoordinator`.
    @State private var isMenuTarget = false
    /// Owned here, above the selection gate, so the link geometry the body text recorded
    /// survives the gate's branch flip on hover. See `MessageLinkRegions`.
    @State private var linkRegions = MessageLinkRegions()
    /// Whether the message collapses behind Read more, decided once per message value rather than
    /// on every hover pass (`MessageBodyCollapseMemo`).
    @State private var bodyCollapse = MessageBodyCollapseMemo()
    @State private var isReactionViewerPresented = false
    @State private var reactionViewerEmoji: String?
    /// Clock the delivery marker is resolved against, advanced once this row's send has been
    /// unconfirmed long enough to stop reading as "Sending". Separate from the shared
    /// `timestampReferenceDate`, which only moves on calendar-day changes.
    @State private var deliveryClock = Date.now
    /// The open Report Message sheet's model, built when Report is picked.
    @State private var reportModel: ReportMessageViewModel?
    /// The author a picked Block is waiting on confirmation for.
    @State private var blockTarget: MessageBlockTarget?
    /// A picked removal that would also retract the account's other reactions, held for
    /// confirmation. Owned here because the context menu that picks it is gone by the time the
    /// dialog shows.
    @State private var reactionPendingRemoval: PendingReactionRemoval?
    let message: MessageItem
    let safetyModel: GroupSafetyViewModel
    let customEmojiImages: CustomEmojiImageStore
    /// Owns the reaction details popover's model, so its read follows the conversation's window.
    let conversationModel: ConversationViewModel
    let showsDebugMetadata: Bool
    let timestampReferenceDate: Date
    let timestampLocale: Locale
    /// Where the row sits in its run of messages from one person: the sender's name heads the run,
    /// their avatar and the routine timestamp close it.
    var cluster: MessageClusterPosition = .standalone
    /// The reader opened this long message with "Read more". Owned by the conversation, not the
    /// bubble: a table cell is rebuilt when its row scrolls away, and the choice must outlive it.
    var isBodyExpanded = false
    let onOpenImageGallery: (MessageImageGalleryPresentation) -> Void
    let onNavigateToMessage: (String) -> Void

    /// Gap between the row's stacked parts — sender name, media, bubble, reactions.
    private static let contentSpacing: CGFloat = 6

    var body: some View {
        // Alignment is done with a fill-frame + opposite-side padding rather than the old
        // `HStack { Spacer(minLength: 72); … }`. Two flexible `Spacer`s plus the nested
        // `maxWidth` frames formed an underdetermined flexible-width system that SwiftUI
        // re-solved on every `sizeThatFits` — and the transcript's lazy stack issues dozens
        // of those per row while resolving the bottom scroll anchor. Frame-alignment is a
        // single deterministic pass with the same result: bubble pinned to its side, the strip's reserve
        // gutter opposite. See whitenoise-mac#205 (scroll-layout hangs).
        MessageRowContentStack(
            isOutgoing: message.isOutgoing, spacing: Self.contentSpacing,
            hasSurfaceForReactions: hasSurfaceForReactions
        ) {
            if showsSenderIdentity, cluster.startsCluster {
                if showsSenderContactLink {
                    Button {
                        Task { await workspace.showContactDetails(for: message) }
                    } label: {
                        Text(message.senderName)
                            .font(MessageTypography.senderName)
                            .foregroundStyle(WNColor.messageReceivedSecondaryContent)
                            .padding(.horizontal, 4)
                    }
                    .buttonStyle(.plain)
                    .pointerStyle(.link)
                    .accessibilityLabel(
                        String(format: L10n.string("View contact %@"), message.senderName)
                    )
                } else {
                    Text(message.senderName)
                        .font(MessageTypography.senderName)
                        .foregroundStyle(WNColor.messageReceivedSecondaryContent)
                        .padding(.horizontal, 4)
                }
            }

            ForEach(media.detached) { attachment in
                MessageMediaAttachmentView(
                    downloadState: workspace.mediaDownloadStateStore(for: message, attachment: attachment),
                    message: message,
                    attachment: attachment,
                    isOutgoing: message.isOutgoing
                )
                .layoutValue(key: MessageRowBodyKey.self, value: true)
            }

            // A sticker stands alone, above any caption or quote that came with it.
            if let sticker = message.sticker, let stickers = conversationModel.stickers {
                MessageStickerView(
                    library: stickers, loadingPreference: .shared, sticker: sticker,
                    isOutgoing: message.isOutgoing
                )
                .padding(.horizontal, 4)
                .layoutValue(key: MessageRowBodyKey.self, value: true)
            }

            if usesBubbleSurface {
                // The stack caps the bubble's width itself, so the bubble reports the width it
                // draws and reactions hang from its real edge.
                bubbleContent
                    .layoutValue(key: MessageRowMaxWidthKey.self, value: Self.maxBubbleWidth)
                    .layoutValue(key: MessageRowBodyKey.self, value: true)
            }

            if message.supportsChatActions && !displayedReactions.isEmpty {
                MessageReactionChips(
                    reactions: displayedReactions,
                    omittedKinds: message.omittedReactionKinds,
                    emojiImages: reactionEmojiImages
                ) { emoji in
                    reactionViewerEmoji = emoji
                    // The read starts before the popover's first frame, so a truncated preview
                    // shows the read in flight rather than an empty list.
                    conversationModel.showReactionDetails(messageIdHex: message.id)
                    isReactionViewerPresented = true
                }
                .task(id: message.reactions) {
                    customEmojiImages.loadReactions(message.reactions)
                }
                // Over the bubble's bottom edge, toward the middle of the transcript, as on iOS
                // (`MessageRowContentStack`, M-195).
                // Sideways into the open transcript, as every other reaction popover opens, so it
                // covers neither the message nor the ones around it.
                .popover(
                    isPresented: $isReactionViewerPresented, arrowEdge: message.isOutgoing ? .leading : .trailing
                ) {
                    MessageReactionDetailsPopoverContent(
                        conversationModel: conversationModel,
                        message: message,
                        selectedEmoji: $reactionViewerEmoji,
                        dependencies: reactionDetailsDependencies
                    )
                }
                .onChange(of: isReactionViewerPresented) { _, isPresented in
                    if !isPresented {
                        conversationModel.dismissReactionDetails(messageIdHex: message.id)
                    }
                }
                // A transcript cell can be recycled or torn down with its popover up, and then no
                // `false` is ever observed; the model would keep re-reading on every revision.
                // Dismissal is guarded by message id, so running it twice is harmless.
                .onDisappear {
                    isReactionViewerPresented = false
                    conversationModel.dismissReactionDetails(messageIdHex: message.id)
                }
                .layoutValue(key: MessageRowReactionsKey.self, value: true)
            }

            // Every kind of message carries its status, time and Edited on one line under it, on
            // its outer side, as on iOS (M-196): never inside the bubble or on a photo's corner.
            if showsBubbleMetadata || showsRetryAction {
                compactMetadata()
                    .layoutValue(key: MessageRowFooterKey.self, value: true)
            }
        }
        .onGeometryChange(for: CGFloat.self) { [measuresGutter = self.measuresGutter] proxy in
            measuresGutter ? proxy.size.width : 0
        } action: { width in
            contentWidth = width
        }
        // Level with the sticker itself, not the middle of its name, reactions and footer.
        .overlay(
            alignment: Alignment(horizontal: message.isOutgoing ? .leading : .trailing, vertical: .messageRowBodyCenter)
        ) {
            if !usesBubbleSurface {
                inlineActions
            }
        }
        .animation(reduceMotion ? nil : .smooth(duration: 0.12), value: showsInlineActions)
        // The full emoji picker the message menu's last palette slot opens. Anchored here, on the
        // row's own content, rather than on the hover strip: the strip is only mounted while the
        // pointer is on the row, and a menu that has just closed leaves it unmounted, so a popover
        // aimed at it had nothing to open from. It opens sideways into the open transcript beside
        // the message — past a received bubble's trailing edge, a sent one's leading edge — because
        // the picker is taller than most rows: above or below, it covers the neighbouring messages,
        // and from a received bubble it reaches back across the sidebar.
        .popover(
            isPresented: isFullEmojiPickerPresented,
            arrowEdge: message.isOutgoing ? .leading : .trailing
        ) {
            // Opened from the menu's quick reactions, so Recently Used leaves those out.
            ChatEmojiPicker(
                custom: .conversation(conversationModel), recentExclusions: Set(workspace.quickReactions)
            ) { [message] emoji in
                guard inlineActionPresentation.acceptsReactionPick(for: message.id) else { return }
                inlineActionPresentation.setPresented(false, .fullEmojiPicker, for: message.id)
                pickReaction(emoji)
            }
        }
        // A message a menu or a reaction picker is acting on stays marked on
        // its own surface: a bubble takes its fill's next step (`BubbleBackground`); a row with no
        // bubble (a sticker, an album, a file) takes a quiet rounded fill around its content.
        .background {
            if !drawsBubbleFill, isActionTarget {
                RoundedRectangle(cornerRadius: MessageBubbleShape.cornerRadius, style: .continuous)
                    .fill(WNColor.fillSecondaryHover)
                    .padding(-4)
                    .allowsHitTesting(false)
            }
        }
        .frame(maxWidth: 660, alignment: message.isOutgoing ? .trailing : .leading)
        .frame(maxWidth: .infinity, alignment: message.isOutgoing ? .trailing : .leading)
        // The open side keeps room for the hover strip's React, Reply and More (reaching into the
        // side margin), so a full-width bubble in a narrow pane never has the strip drawn over it.
        .padding(message.isOutgoing ? .leading : .trailing, Self.openSideReserve)
        // A sent bubble ends on the side line at rest and steps in while selecting, clear of
        // selection mode's mark column.
        .padding(
            .trailing,
            message.isOutgoing
                ? MessageSelectionMark.contentClearance(isSelecting: workspace.isTimelineSelectionMode) : 0
        )
        // Sender avatar in a leading gutter for incoming group messages (never DMs or own). Every
        // row of a run keeps the gutter so its bubbles line up; only the run's last row fills it.
        .padding(.leading, showsSenderIdentity ? 36 : 0)
        .onGeometryChange(for: CGFloat.self) { [measuresGutter = self.measuresGutter] proxy in
            measuresGutter ? proxy.size.width : 0
        } action: { width in
            rowWidth = width
        }
        // Selection mode's marks share one column inside the selection band's leading end, level
        // with the middle of the message itself rather than of its name and reactions.
        .overlay(alignment: Alignment(horizontal: .leading, vertical: .messageRowBodyCenter)) {
            if showsSelectionMark {
                MessageSelectionMark(isSelected: workspace.selectedTimelineMessageIds.contains(message.id))
                    .offset(x: MessageSelectionMark.leadingOffset)
            }
        }
        // Level with the bottom of the message itself, not of the reactions hanging under it.
        .overlay(alignment: Alignment(horizontal: .leading, vertical: .messageRowContentBottom)) {
            if showsSenderIdentity, cluster.endsCluster {
                Button {
                    Task { await workspace.showContactDetails(for: message) }
                } label: {
                    ProfileImageAvatarView(
                        seed: message.senderAccountIdHex,
                        initials: message.senderName,
                        sanitizedPictureURL: message.senderSanitizedPictureURL,
                        localImagePayload: message.senderImagePayload,
                        size: 28,
                        isSelected: false
                    )
                }
                .buttonStyle(.plain)
                .pointerStyle(.link)
                .accessibilityLabel(
                    String(format: L10n.string("View contact %@"), message.senderName)
                )
                .allowsHitTesting(!workspace.isTimelineSelectionMode)
                .padding(.bottom, 2)
            }
        }
        .contentShape(Rectangle())
        .contextMenu {
            if !workspace.isTimelineSelectionMode {
                MessageContextMenuItems(
                    message: message,
                    onReactionPick: pickReaction,
                    onShowReactionPicker: showReactionPicker,
                    moderation: moderationActions,
                    discardFailedSend: discardFailedSend
                )
            }
        }
        .messageModerationPresentations(
            report: $reportModel,
            blockTarget: $blockTarget,
            reporter: safetyModel.moderation
        )
        // Remove All answers no Return; Escape cancels (M-31).
        .noDefaultConfirmation(item: $reactionPendingRemoval) { pending in
            NoDefaultConfirmationContent(
                title: L10n.string("Remove All Your Reactions?"),
                message: L10n.string("Removing a reaction removes every reaction you added to this message."),
                choices: [
                    .init(title: L10n.string("Remove All")) {
                        // The reactions may have changed while the alert was open.
                        guard let removal = confirmedRemoval(of: pending) else { return }
                        Task { await removal.perform(on: message, in: workspace) }
                    }
                ],
                cancelTitle: L10n.string("Cancel")
            )
        }
        .onAppear {
            hoverSelectionCoordinator.register(
                messageID: message.id, isSelectable: $isSelectable, isMenuTarget: $isMenuTarget,
                resetHover: { [$inlineActionPresentation] in
                    $inlineActionPresentation.wrappedValue.isHoveringRow = false
                    $inlineActionPresentation.wrappedValue.isHoveringStrip = false
                })
        }
        .onDisappear {
            hoverSelectionCoordinator.unregister(messageID: message.id)
        }
        // A recycled row, a deleted message, or selection mode closes a popover the row no
        // longer offers instead of leaving it aimed at whatever the row now shows.
        .onChange(of: inlineActionEligibility, initial: true) { previous, eligibility in
            inlineActionPresentation.reconcile(with: eligibility)
            if previous.messageID != eligibility.messageID {
                conversationModel.dismissReactionDetails(messageIdHex: previous.messageID)
                isReactionViewerPresented = false
            } else if eligibility.isSelectionMode {
                isReactionViewerPresented = false
            }
        }
        .onHover { hovering in
            inlineActionPresentation.isHoveringRow = hovering
        }
        // Make this the active (selectable) bubble once the pointer rests on it, not as it passes
        // over: turning selection on redraws the text, which blinked under a pointer crossing the
        // transcript. Not cleared on exit, so the selection survives moving the cursor toward ⌘C
        // or the menu bar.
        .task(id: inlineActionPresentation.isHoveringRow) {
            guard inlineActionPresentation.isHoveringRow else { return }
            try? await Task.sleep(for: Self.selectionHoverDwell)
            guard !Task.isCancelled, inlineActionPresentation.isHoveringRow else { return }
            hoverSelectionCoordinator.activate(messageID: message.id)
        }
        // Keyed on the delivery-relevant fields only: a new reaction or a resolved sender name
        // must not restart a grace window that is already counting down.
        .task(id: message.deliverySignature) {
            deliveryClock = .now
            guard let remaining = message.pendingDeliveryGraceRemaining(at: deliveryClock) else { return }
            try? await Task.sleep(for: .seconds(remaining))
            guard !Task.isCancelled else { return }
            deliveryClock = .now
        }
    }

    private var showsInlineActions: Bool {
        // The row's context menu already offers every action the strip would, and the strip
        // would sit beside the open menu as a second, unreachable set of controls.
        if isMenuTarget || (isUndeliveredSend && workspace.isRetryingDelivery(of: message)) { return false }
        // Not offered on a row faded out under the toolbar or above the composer, unless one of
        // its popovers is already open there.
        if cellVisibility?.isObscured == true, !inlineActionPresentation.isPresentingAny(for: message.id) {
            return false
        }
        return inlineActionPresentation.showsStrip(
            supportsChatActions: message.supportsChatActions,
            isSelectionMode: workspace.isTimelineSelectionMode
        )
    }

    private var inlineActionEligibility: MessageInlineActionPresentation.Eligibility {
        MessageInlineActionPresentation.Eligibility(
            messageID: message.id,
            supportsChatActions: message.supportsChatActions,
            // An undelivered own send takes no reaction: a picker already open when the grace
            // window runs out closes, since `reconcile` sees this turn false.
            canReact: message.canReact && !message.isUndeliveredSend(at: deliveryClock),
            isSelectionMode: workspace.isTimelineSelectionMode
        )
    }

    /// Remove for a failed own send: discarded on this device and never published, because a
    /// delete would tell the group about a message nobody received. `nil` for every other row.
    private var discardFailedSend: (() -> Void)? {
        guard message.isLocalPublishFailure else { return nil }
        return { [conversationModel, workspace, message] in
            Task { await FailedSendDiscard.run(message, model: conversationModel, workspace: workspace) }
        }
    }

    /// Report and Block for the context menu and the hover strip's overflow. Resolved against the
    /// open conversation: a direct chat has no group report, and the White Noise copy and Block and
    /// Report depend on this build's reports key. An unknown chat is treated as direct, so a report
    /// is never shared with members the reporter cannot see.
    private var moderationActions: MessageModerationActions {
        let eligibility = safetyModel.moderationEligibility(
            for: message,
            isDirectChat: workspace.selectedChat?.isDirect ?? true
        )
        return MessageModerationActions(
            eligibility: eligibility,
            report: {
                reportModel = ReportMessageViewModel(
                    eligibility: eligibility,
                    dependencies: .live(
                        messageId: message.id,
                        authorAccountIdHex: eligibility.authorAccountIdHex,
                        safety: safetyModel,
                        reporter: safetyModel.moderation
                    )
                )
            },
            block: {
                guard let author = eligibility.authorAccountIdHex else { return }
                blockTarget = MessageBlockTarget(accountIdHex: author)
            }
        )
    }

    /// Opens the full emoji picker from the message menu, anchored on the row's content: the
    /// menu's palette already offered the quick reactions. On the next turn, so the menu has
    /// closed before the popover opens.
    private func showReactionPicker() {
        guard !message.isUndeliveredSend(at: .now) else { return }
        let messageID = message.id
        Task { @MainActor in
            inlineActionPresentation.setPresented(true, .fullEmojiPicker, for: messageID)
        }
    }

    /// Sends a hover-strip or context-menu pick. Those menus only have the window preview, so the
    /// pick is resolved against it.
    private func pickReaction(_ emoji: String) {
        handleReactionPick(MessageReactionPick.resolve(emoji: emoji, reactions: message.reactions), completeRead: nil)
    }

    /// Sends a pick, or holds it for confirmation when retracting the picked emoji would retract
    /// the account's other reactions with it. `completeRead` is the details popover's model when
    /// the pick was resolved against its complete list.
    private func handleReactionPick(_ pick: MessageReactionPick, completeRead: MessageReactionsViewModel?) {
        // Re-checked at the pick: a picker opened during the grace window may still be on screen
        // for the turn in which the send turned undelivered.
        guard !message.isUndeliveredSend(at: .now) else { return }
        // A custom emoji goes out with its image, so clients without it still draw it.
        if case .add(let emoji) = pick,
            let sendable = CustomEmojiSendCatalog.sendable(
                forReaction: emoji, in: conversationModel.customEmojiSendables)
        {
            Task { [conversationModel, message] in
                await conversationModel.customEmojiSender.react(with: sendable, to: message.id)
            }
            return
        }
        guard pick.needsConfirmation(on: message) else {
            Task { await pick.perform(on: message, in: workspace) }
            return
        }
        let pending = PendingReactionRemoval(pick: pick, completeRead: completeRead)
        guard completeRead != nil else {
            reactionPendingRemoval = pending
            return
        }
        // A pick from the details popover: a dialog presented while that transient popover is up
        // may not show, or show behind it. Close the popover, then present on the next turn. The
        // pending removal keeps the model, so its last complete read still re-validates the pick.
        isReactionViewerPresented = false
        Task { @MainActor in reactionPendingRemoval = pending }
    }

    /// The removal "Remove All" still sends, re-resolved against the same source the pick came
    /// from: a pick from the complete read may name an emoji the preview left out, and checking it
    /// against the preview would quietly send nothing.
    private func confirmedRemoval(of pending: PendingReactionRemoval) -> MessageReactionPick? {
        let current =
            pending.completeRead?.content(projected: MessageReactionDetails(projectedFrom: message))
            .listedReactions ?? message.reactions
        return pending.pick.confirmedRemoval(in: current)
    }

    /// This message's details model, while its popover owns one.
    private var reactionDetailsModel: MessageReactionsViewModel? {
        conversationModel.reactionDetails.flatMap { $0.messageIdHex == message.id ? $0 : nil }
    }

    /// Whether a quote is of the viewer's own message, which it then attributes to "You".
    private func quotesViewer(_ context: MessageReplyContext) -> Bool {
        guard let author = context.senderAccountIdHex?.lowercased(), !author.isEmpty,
            let viewer = workspace.activeAccount?.accountIdHex.lowercased()
        else { return false }
        return author == viewer
    }

    /// The full emoji picker's `isPresented`, read from and written to this row's presentation.
    private var isFullEmojiPickerPresented: Binding<Bool> {
        let presentation = $inlineActionPresentation
        let messageID = message.id
        return Binding(
            get: { presentation.wrappedValue.isPresented(.fullEmojiPicker, for: messageID) },
            set: { presentation.wrappedValue.setPresented($0, .fullEmojiPicker, for: messageID) }
        )
    }

    /// The message a menu or a reaction picker is acting on.
    private var isActionTarget: Bool {
        isMenuTarget || isReactionViewerPresented || inlineActionPresentation.isPresentingAny(for: message.id)
    }

    private var usesBubbleSurface: Bool {
        showsDebugMetadata || message.hasBubbleContent || media.fillsShell
    }

    /// How the message's attachments divide between the bubble's media shell and the row.
    private var media: MessageBubbleMedia {
        MessageBubbleMedia(message.contentMediaAttachments)
    }

    /// Whether the message draws a bubble fill: a lone emoji is drawn large with none.
    private var drawsBubbleFill: Bool {
        usesBubbleSurface && stickerEmoji == nil && customStickerEmoji == nil
    }

    /// Reactions follow the last visible part: a caption, a standalone sticker, or a media tile.
    private var hasSurfaceForReactions: Bool {
        if usesBubbleSurface { return drawsBubbleFill }
        return message.sticker == nil || conversationModel.stickers == nil
    }

    /// A bubble holding a quote or media hugs it at `MessageReplyMediaLayout.outerInset` on every
    /// side, as iOS's bubbles do (M-197), and moves its text back in by the difference, so the text
    /// keeps the plain bubble's insets: a caption sits under the media on the text column.
    private var usesInsetShell: Bool {
        media.fillsShell || message.replyContext != nil || message.remoteGiphyMedia != nil
    }

    /// The bubble's padding: the inset shell's, or the plain text bubble's.
    private var bubbleHorizontalInset: CGFloat {
        usesInsetShell ? MessageReplyMediaLayout.outerInset : 12
    }

    private var bubbleVerticalInset: CGFloat {
        usesInsetShell ? MessageReplyMediaLayout.outerInset : 8
    }

    private var textHorizontalInset: CGFloat {
        12 - bubbleHorizontalInset
    }

    private var textBottomInset: CGFloat {
        8 - bubbleVerticalInset
    }

    /// Replies, media captions, deleted messages, and debug rows retain the normal bubble
    /// because they contain additional visual context that needs a shared surface.
    private var stickerEmoji: String? {
        guard !showsDebugMetadata,
            !message.isDeleted,
            message.replyContext == nil,
            message.contentMediaAttachments.isEmpty
        else { return nil }
        return message.singleEmoji
    }

    /// A message that is exactly one custom emoji takes the same bubble-free treatment, unless its
    /// image failed to load and it falls back to the literal `:shortcode:` in a bubble.
    private var customStickerEmoji: (shortcode: String, attachment: MessageMediaAttachment)? {
        guard !showsDebugMetadata,
            !message.isDeleted,
            message.replyContext == nil,
            message.contentMediaAttachments.isEmpty,
            let shortcode = CustomEmojiText.soleEmoji(
                in: message.trimmedBody, shortcodes: Set(message.customEmoji.keys)),
            let attachment = message.customEmoji[shortcode],
            !customEmojiImages.isUnavailable(attachment.reference)
        else { return nil }
        return (shortcode, attachment)
    }

    private var reactionDetailsDependencies: MessageReactionDetailsDependencies {
        MessageReactionDetailsDependencies(
            reactor: { [workspace] in workspace.reactionReactorDisplay(accountIdHex: $0) },
            emojiImage: { [customEmojiImages] in customEmojiImages.reactionImage(for: $0) },
            loadEmojiImages: { [customEmojiImages] in customEmojiImages.loadReactions($0) },
            requestProfiles: { [workspace] in workspace.requestPeerProfileRefresh($0) },
            // The same pick as the React control, so one popover has one removal rule: taking
            // back a reaction that retracts the others too is confirmed either way.
            removeOwnReaction: { reaction in
                handleReactionPick(.remove(reaction), completeRead: reactionDetailsModel)
            },
            quickReactions: workspace.quickReactions,
            customEmoji: .conversation(conversationModel),
            // The popover resolves the pick against its complete list; the bubble only confirms
            // and sends it, so a selected emoji is taken back rather than re-sent as a no-op.
            react: message.canReact ? { pick in handleReactionPick(pick, completeRead: reactionDetailsModel) } : nil
        )
    }

    /// Custom emoji reactions this device is still sending to this message.
    private var pendingCustomReactions: [CustomEmojiSendable] {
        conversationModel.customEmojiSender.pendingReactions(on: message.id)
    }

    /// The window's reactions plus the custom emoji reactions still being sent, so a pick shows at
    /// once instead of after its image uploads.
    private var displayedReactions: [MessageReaction] {
        PendingCustomEmojiReactions.merge(message.reactions, pending: pendingCustomReactions)
    }

    /// A pending reaction's image stands in until the window's own reaction resolves its artwork,
    /// so the chip never falls back to its literal `:shortcode:` in between.
    private var reactionEmojiImages: [String: NSImage] {
        var images: [String: NSImage] = [:]
        for emoji in pendingCustomReactions {
            images[emoji.token] = customEmojiImages.pendingReactionImage(for: emoji)
        }
        for reaction in message.reactions {
            if let image = customEmojiImages.reactionImage(for: reaction) { images[reaction.emoji] = image }
        }
        return images
    }

    /// Incoming messages in a group carry the sender's name above the bubble and their avatar in a
    /// leading gutter; DMs and the local account's own messages carry neither, since there is only
    /// one person the message can be from. Shared with poll rows so the two never disagree.
    static func showsSenderIdentity(for message: MessageItem, in chat: ChatItem?) -> Bool {
        !message.isOutgoing && !(chat?.isDirect ?? true)
    }

    private var showsSenderIdentity: Bool {
        Self.showsSenderIdentity(for: message, in: workspace.selectedChat)
    }

    private var showsSenderContactLink: Bool {
        showsSenderIdentity && !workspace.isTimelineSelectionMode
    }

    /// The widest a bubble draws; `MessageRowContentStack` proposes no more than this to it.
    static let maxBubbleWidth: CGFloat = 540

    private var showsSelectionMark: Bool {
        workspace.isTimelineSelectionMode
            && (ConversationMessageRow.isSelectable(message)
                || workspace.selectedTimelineMessageIds.contains(message.id))
    }

    /// Only a row with an attachment can offer Download, so only its widths are measured.
    private var measuresGutter: Bool {
        !message.visualMediaAttachments.isEmpty || !message.nonvisualMediaAttachments.isEmpty
    }

    /// Whether Download moves from the hover strip into its More menu: when the strip with all its
    /// controls would not fit the room beside the message, as on a full-width photo in a narrow
    /// pane. React, Reply and More stay.
    private var foldsDownloadIntoMenu: Bool {
        guard measuresGutter, rowWidth > 0, contentWidth > 0 else { return false }
        let avatarGutter: CGFloat = !message.isOutgoing && showsSenderIdentity ? 36 : 0
        let gutter = rowWidth - avatarGutter - contentWidth + Self.inlineActionMarginReach
        let controlCount =
            [message.canReact, message.canReply, true, message.supportsChatActions].filter { $0 }.count
        return gutter < MessageInlineActions.width(controlCount: controlCount) + Self.inlineActionBubbleGap
    }

    /// How far into the transcript's side margin the hover strip may reach, keeping clear of the
    /// window edge and the overlay scroller.
    private static let inlineActionMarginReach = TranscriptRowHighlight.transcriptSideMargin

    @ViewBuilder
    private var inlineActions: some View {
        if showsInlineActions {
            MessageInlineActions(
                presentation: $inlineActionPresentation,
                message: message,
                onReactionPick: pickReaction,
                moderation: moderationActions,
                discardFailedSend: discardFailedSend,
                customEmoji: .conversation(conversationModel),
                foldsDownloadIntoMenu: foldsDownloadIntoMenu,
                isUndeliveredSend: isUndeliveredSend,
                onRetry: showsRetryAction ? { Task { await workspace.retryDelivery(of: message) } } : nil
            )
            // The strip is an overlay on the bubble's edge, pushed clear of it by the width
            // SwiftUI measured — not by a count of the controls kept in step with the row's `if`
            // ladder by hand, which is a mirror that goes stale the next time a control is added.
            //
            // `.alignmentGuide` would say this without the state, but an explicit guide does not
            // survive the `ViewBuilder` conditionals between here and the overlay that consumes
            // it: the guide is dropped and the strip renders on top of the bubble. `.offset` is a
            // draw-time transform, so it does not care what it is nested in.
            .onGeometryChange(for: CGFloat.self) { proxy in
                proxy.size.width
            } action: { width in
                inlineActionWidth = width
            }
            // Inside the offset, so the strip's drawn position is what meets the jump button.
            .transcriptFloatingControlClearance(isExempt: inlineActionPresentation.isPresentingAny(for: message.id))
            .offset(x: message.isOutgoing ? -inlineActionOffset : inlineActionOffset)
            // Hidden for the frame between first layout and the width arriving, so the strip is
            // never seen at a position derived from a width of zero.
            .opacity(inlineActionWidth > 0 ? 1 : 0)
            .transition(
                .opacity.combined(
                    with: .scale(
                        scale: 0.96,
                        anchor: message.isOutgoing ? .trailing : .leading
                    )))
        }
    }

    /// Retry on the hover strip of a failed own send, in place of every other control: nobody
    /// received the message, so reacting, replying or forwarding would act on nothing. Only where
    /// the core can re-drive the send (`offersDeliveryRetry`).
    ///
    /// Gated on `deliveryIndicator`, which reads `.sending` again while a retry runs — so this
    /// stands down for that window and the footer shows the same clock a first attempt shows.
    private var showsRetryAction: Bool {
        message.offersDeliveryRetry(at: deliveryClock) && deliveryIndicator == .failed
            && !workspace.isTimelineSelectionMode
    }

    /// A send nobody received: the hover strip, the hold bar and the menu drop everything that
    /// would answer it.
    private var isUndeliveredSend: Bool {
        message.isUndeliveredSend(at: deliveryClock)
    }

    /// Breathing room between the hover strip and the bubble edge.
    private static let inlineActionBubbleGap: CGFloat = 8
    /// How long the pointer rests on a bubble before its text becomes selectable: longer than a
    /// pointer crossing the transcript takes, shorter than reaching for a word to select.
    static let selectionHoverDwell: Duration = .milliseconds(250)

    /// The room a bubble leaves on its open side: the strip's three standing controls and their
    /// gap, less what the strip may borrow from the side margin.
    static let openSideReserve: CGFloat =
        MessageInlineActions.width(controlCount: 3) + inlineActionBubbleGap - inlineActionMarginReach

    private var inlineActionOffset: CGFloat {
        inlineActionWidth + Self.inlineActionBubbleGap
    }

    @ViewBuilder
    private var bubbleContent: some View {
        Group {
            if let stickerEmoji {
                stickerContent(
                    Text(verbatim: stickerEmoji)
                        .font(MessageTypography.loneEmoji)
                        .lineLimit(1)
                )
            } else if let customStickerEmoji {
                stickerContent(
                    CustomEmojiSticker(
                        shortcode: customStickerEmoji.shortcode,
                        image: customEmojiImages.image(for: customStickerEmoji.attachment.reference),
                        plaintextSha256: customStickerEmoji.attachment.reference.plaintextSha256
                    )
                )
            } else {
                standardBubbleContent
                    .environment(
                        \.customEmojiGlyphs, CustomEmojiGlyphs.value(for: message, store: customEmojiImages))
            }
        }
        .task(id: message.customEmoji.values.map(\.id).sorted()) {
            for attachment in message.customEmoji.values {
                customEmojiImages.load(attachment.reference)
            }
        }
    }

    private func stickerContent(_ glyph: some View) -> some View {
        glyph
            .padding(.horizontal, 4)
            .textSelectable(isSelectable)
            .overlay(alignment: message.isOutgoing ? .leading : .trailing) {
                inlineActions
            }
    }

    /// Press and hold on the bubble's background or text for the quick-reaction bar. Applied to the
    /// bubble's own surface, inside its positioning frame, so the bar points at the bubble and not
    /// at the width the row could have taken.
    private var reactionHold: MessageReactionHoldModifier {
        MessageReactionHoldModifier(
            presentation: $inlineActionPresentation,
            message: message,
            isEnabled: message.supportsChatActions && message.canReact && !workspace.isTimelineSelectionMode
                && !isUndeliveredSend,
            customEmoji: .conversation(conversationModel),
            onReactionPick: pickReaction
        )
    }

    private var standardBubbleContent: some View {
        let collapsedBody = collapsedBody
        return MessageBubbleColumn(
            spacing: usesInsetShell ? MessageReplyMediaLayout.outerInset : 8, maxWidth: media.fileShellMaxWidth
        ) {
            if showsDebugMetadata {
                MessageDebugMetadataView(message: message, isOutgoing: message.isOutgoing)
            }

            if let replyContext = message.replyContext {
                // Over media the quote sits at the media's inset, not the text's, on purpose: it
                // lines up with the grid under it, as the iOS rich-media bubble does. It spans the
                // bubble, whichever of the quote and the message under it is wider.
                MessageReplyContextView(
                    context: replyContext,
                    isOutgoing: message.isOutgoing,
                    quotesViewer: quotesViewer(replyContext),
                    fillsWidth: true,
                    onOpen: { onNavigateToMessage(replyContext.targetMessageId) }
                )
                .textSelectable(isSelectable)
                .layoutValue(key: MessageBubbleFillsWidthKey.self, value: true)
            }

            if !media.album.isEmpty {
                MessageVisualMediaGrid(
                    message: message,
                    attachments: media.album,
                    isOutgoing: message.isOutgoing,
                    onOpenImageGallery: onOpenImageGallery
                )
            }

            // Under the album in the message's own order, as iOS's inline rows: a GIF as its own
            // tile, a file as a card spanning the shell.
            ForEach(media.inline) { attachment in
                if media.isGIF(attachment) {
                    MessageGIFAttachmentTile(
                        message: message,
                        attachment: attachment,
                        isOutgoing: message.isOutgoing,
                        onOpenImageGallery: onOpenImageGallery
                    )
                } else {
                    MessageMediaAttachmentView(
                        downloadState: workspace.mediaDownloadStateStore(for: message, attachment: attachment),
                        message: message,
                        attachment: attachment,
                        isOutgoing: message.isOutgoing
                    )
                    // Under photos or a GIF the card spans the shell they set. A bubble of files
                    // alone hugs its widest part instead — the file name, the caption or the quote —
                    // between `fileCardMinWidth` and the album's width, so no empty fill sits beside
                    // a short name. The card's own width comes from the message's file name, never
                    // from what the card shows now, so loading, ready and staged agree.
                    .frame(
                        idealWidth: media.isFilesOnly
                            ? MessageBubbleMedia.fileCardWidth(fileName: attachment.fileName)
                            : MessageVisualMediaGrid.width,
                        maxWidth: .infinity,
                        alignment: .leading
                    )
                    .layoutValue(key: MessageBubbleFillsWidthKey.self, value: true)
                }
            }

            // Nothing for media alone: an empty block would still add its inset and a gap.
            if message.remoteGiphyMedia != nil || !message.trimmedBody.isEmpty {
                // One container, so the insets wrap the text block rather than each line of it.
                VStack(alignment: .leading, spacing: 8) {
                    if let giphyMedia = message.remoteGiphyMedia {
                        RemoteGiphyMediaView(
                            media: giphyMedia,
                            mayLoadAutomatically: message.isOutgoing,
                            loadingPreference: .shared
                        )
                    } else if !message.trimmedBody.isEmpty {
                        if let linkPreviewURL {
                            LinkPreviewCard(url: linkPreviewURL, loader: .shared)
                                .id(linkPreviewURL)
                        }

                        if let nostrEventReference {
                            NostrEventPreviewCard(
                                reference: nostrEventReference, store: conversationModel.nostrEventPreviews
                            )
                            .id(nostrEventReference)
                        }

                        MarkdownMessageView(message: message, excerpt: collapsedBody)
                            .font(MessageTypography.body)
                            .foregroundStyle(bodyColor)
                            // A mention is a link run without a color, so the tint is what it draws in: the
                            // bubble's own content, as on iOS. Real links take the bubble's link role per run
                            // (`MessageLinkStyle`).
                            .tint(bodyColor)
                            .multilineTextAlignment(.leading)
                            // The text is most of what a bubble shows, so a hold on it opens the bar too.
                            .modifier(
                                MessageReactionHoldGesture(
                                    presentation: $inlineActionPresentation,
                                    messageID: message.id,
                                    isEnabled: reactionHold.isEnabled
                                )
                            )
                            // The hover-gated selection gate sits on the text alone (and on the quote
                            // above): the switch between selectable and not rebuilds what it wraps, so
                            // around the bubble it reloaded photos, link and event previews and GIFs on
                            // every pass of the pointer and they blinked. Only the active bubble
                            // (`isSelectable`) is backed by a selection NSView. See whitenoise-mac#205.
                            .textSelectable(isSelectable)

                        if collapsedBody != nil {
                            MessageReadMoreButton(polarity: bubblePolarity) {
                                conversationModel.expandBody(messageIdHex: message.id)
                            }
                        }
                    }
                }
                // A GIPHY tile sits at the shell's inset like any media; its credit line keeps
                // the text column itself.
                .padding(.horizontal, message.remoteGiphyMedia == nil ? textHorizontalInset : 0)
                .padding(.bottom, textBottomInset)
            }
        }
        // Media sets the bubble's width: the quote and file cards stretch to it and the caption
        // wraps inside it.
        .frame(width: media.shellWidth, alignment: .leading)
        // Stated, not inherited: the app enables selection globally (ContentView), and the media
        // must never carry a selection NSView (whitenoise-mac#205).
        .textSelection(.disabled)
        .environment(\.messageTextSelectable, isSelectable)
        .environment(\.messageLinkRegions, linkRegions)
        // Quotes, links and Markdown's quieter runs take the bubble's own foreground set.
        .environment(\.messageBubblePolarity, bubblePolarity)
        .padding(.horizontal, bubbleHorizontalInset)
        .padding(.vertical, bubbleVerticalInset)
        // Between the padding and the fill: the hold layer covers the whole bubble, in front of
        // the fill and behind the content; the text carries its own hold (see
        // `MessageReactionHoldModifier`).
        .modifier(reactionHold)
        .background { BubbleBackground(polarity: bubblePolarity, isHighlighted: isActionTarget) }
        .modifier(
            HiddenMessageMetadata(
                label: showsBubbleMetadata ? nil : footerMetadataLabel,
                help: showsClusterFooter ? "" : hiddenMetadataHelp)
        )
        // The width cap is the row stack's (`MessageRowMaxWidthKey`), so these controls sit on
        // the visible bubble edge.
        .overlay(alignment: message.isOutgoing ? .leading : .trailing) {
            inlineActions
        }
    }

    /// Whether the row draws its routine timestamp/delivery footer: a run of messages shows the
    /// routine time once, on its last row (`MessageClusterPosition.showsFooter`).
    private var showsClusterFooter: Bool {
        Self.footerVisibility(cluster: cluster, message: message, indicator: footerIndicator).showsClusterFooter
    }

    /// Whether the footer slot renders at all: either the grouped timestamp footer or this
    /// message's own disappearing countdown (T11, #1040). Keeping the countdown independent of
    /// `showsClusterFooter` ensures earlier messages in a run keep their own expiry indicator
    /// without re-showing grouped timestamps.
    private var showsBubbleMetadata: Bool {
        Self.footerVisibility(cluster: cluster, message: message, indicator: footerIndicator).showsAnyMetadata
    }

    /// Per-row footer visibility split into grouped timestamp/status vs per-message disappearing
    /// countdown, so grouped messages keep timestamp grouping while each disappearing message
    /// shows its own expiry pie.
    nonisolated struct FooterVisibility: Equatable {
        let showsClusterFooter: Bool
        let showsRetentionCountdown: Bool

        var showsAnyMetadata: Bool {
            showsClusterFooter || showsRetentionCountdown
        }
    }

    static func footerVisibility(
        cluster: MessageClusterPosition,
        message: MessageItem,
        indicator: MessageDeliveryIndicator
    ) -> FooterVisibility {
        FooterVisibility(
            showsClusterFooter: cluster.showsFooter(
                isDeleted: message.isDeleted,
                isEdited: message.isEdited,
                hasReports: message.hasReports,
                indicator: indicator
            ),
            showsRetentionCountdown: MessageRetentionCountdown(message: message) != nil
        )
    }

    /// The marker the footer draws. A deleted message keeps its time but carries no delivery
    /// state: there is nothing left of it to deliver.
    private var footerIndicator: MessageDeliveryIndicator {
        message.isDeleted ? .none : deliveryIndicator
    }

    /// A send that did not go out says so where its time would be; the Retry link under the bubble
    /// is the action. An edited or reported failure keeps its time beside the notice.
    private var showsFailureNotice: Bool {
        showsClusterFooter && footerIndicator == .failed
    }

    private var showsFooterTime: Bool {
        showsClusterFooter && (!showsFailureNotice || message.isEdited || message.hasReports)
    }

    private var showsEditedLabel: Bool {
        showsClusterFooter && message.isEdited && !message.isDeleted
    }

    private var bubblePolarity: MessageBubblePolarity {
        MessageBubblePolarity(isOutgoing: message.isOutgoing)
    }

    /// The deleted label is quieter than a message, as on iOS, in the bubble's own secondary role.
    private var bodyColor: Color {
        message.isDeleted ? bubblePolarity.secondaryContent : bubblePolarity.content
    }

    /// The full spoken metadata, including on grouped rows that show only an expiry pie.
    private var footerMetadataLabel: String {
        message.metadataLabel(at: timestampReferenceDate, indicator: footerIndicator, locale: timestampLocale)
    }

    /// The hidden footer's hover tooltip: the same full date (and expiry) a visible footer time
    /// gives on hover, then the footer's status, one per line.
    private var hiddenMetadataHelp: String {
        var lines = [message.timestampHelp(locale: timestampLocale)]
        if message.isEdited, !message.isDeleted {
            lines.append(L10n.string("Edited"))
        }
        if message.hasReports {
            lines.append(L10n.string("Report submitted"))
        }
        if let status = message.statusLabel(for: footerIndicator) {
            lines.append(status)
        }
        return lines.joined(separator: "\n")
    }

    /// The first fetchable link in the message, while "Show Link Previews" is on.
    private var linkPreviewURL: URL? {
        guard !message.isDeleted, LinkPreviewPreference.shared.showsPreviews else { return nil }
        return LinkPreviewMetadata.previewURL(in: message.contentMarkdown)
    }

    /// The first public Nostr event the message links, while "Show Link Previews" is on: loading
    /// it asks relays the sender chose, the same cost a web preview has.
    private var nostrEventReference: String? {
        guard !message.isDeleted, LinkPreviewPreference.shared.showsPreviews else { return nil }
        return NostrEventPreview.previewReference(in: message.contentMarkdown)
    }

    /// What the bubble shows of a long message until the reader opens it with Read more; nil when
    /// the body is drawn whole (`MessageBodyCollapse.excerpt(for:isExpanded:isSearchMatch:)`).
    private var collapsedBody: MessageBodyCollapse.Excerpt? {
        bodyCollapse.excerpt(for: message, isExpanded: isBodyExpanded, isSearchMatch: searchHighlight != nil)
    }

    private static func deliveryMarkerColor(
        for indicator: MessageDeliveryIndicator,
        isOutgoing: Bool,
        otherwise: Color
    ) -> Color {
        switch indicator {
        case .failed:
            WNColor.backgroundContentDestructiveSecondary
        case .warning:
            // The sent bubble is `fillPrimary`, which the plain warning token does not clear in Dark.
            isOutgoing ? WNColor.intentionWarningContentOnFill : WNColor.intentionWarningContent
        case .none, .sending, .delivered:
            otherwise
        }
    }

    private var deliveryIndicator: MessageDeliveryIndicator {
        workspace.deliveryIndicator(for: message, at: deliveryClock)
    }

    /// Hover text for the failure and warning glyphs. The bubble keeps the message's own text now,
    /// so the glyph is the only visible thing saying something went wrong — the tooltip carries
    /// the reason the old tombstone body spelled out: "Not delivered" (an own send that did not go
    /// out) or "May not have reached everyone" (convergence retired it). Empty in every other
    /// state, which shows no tooltip.
    private var deliveryMarkerHelp: String {
        guard deliveryIndicator == .failed || deliveryIndicator == .warning else { return "" }
        return message.statusLabel(for: deliveryIndicator) ?? ""
    }

    /// The transcript footer (T13/M-196) shows delivery, time or failure, expiry, reports and
    /// edited status. An eligible failed send also offers Retry beside its status.
    private func compactMetadata() -> some View {
        let tint = WNColor.messageReceivedSecondaryContent
        return HStack(spacing: 6) {
            footerMetadata(tint: tint)
            if showsRetryAction {
                MessageSendFailureActions { Task { await workspace.retryDelivery(of: message) } }
            }
        }
        .font(MessageTypography.footer)
    }

    @ViewBuilder
    private func footerMetadata(tint: Color) -> some View {
        let metadata = HStack(spacing: 3) {
            if showsClusterFooter, MessageDeliveryMarker.systemImage(for: footerIndicator) != nil {
                MessageDeliveryMarker(indicator: footerIndicator)
                    // Only a real failure earns the alarm color, and a message some members may lack
                    // the warning color; an in-flight send stays in the metadata's own tint.
                    .foregroundStyle(
                        Self.deliveryMarkerColor(
                            for: footerIndicator,
                            isOutgoing: false,
                            otherwise: tint
                        )
                    )
                    .help(deliveryMarkerHelp)
            }
            if showsFailureNotice {
                Text(L10n.string("Not delivered"))
                    .foregroundStyle(
                        Self.deliveryMarkerColor(for: .failed, isOutgoing: false, otherwise: tint)
                    )
            }
            if showsFooterTime {
                Text(message.timeLabel(at: timestampReferenceDate, locale: timestampLocale))
                    .monospacedDigit()
                    .help(message.timestampHelp(locale: timestampLocale))
            }
            if let countdown = MessageRetentionCountdown(message: message) {
                MessageRetentionIndicator(countdown: countdown)
                    .help(message.retentionExpirationLabel(locale: timestampLocale) ?? "")
            }
            if showsClusterFooter, message.hasReports {
                Image(systemName: "exclamationmark.bubble")
                    .help(L10n.string("Report submitted"))
            }
            if showsEditedLabel {
                if showsFooterTime || MessageRetentionCountdown(message: message) != nil {
                    Text(verbatim: "·")
                }
                // The timeline counts the accepted versions held on this Mac, including the current one.
                MessageEditedLabel(hasEarlierVersions: message.editCount > 1) {
                    workspace.messagePendingEditHistory = message
                }
                .id(message.id)
            }
        }
        .foregroundStyle(tint)

        if !showsClusterFooter && showsBubbleMetadata {
            // The expiry pie is decorative. In a grouped row it is the footer's only child.
            metadata.accessibilityRepresentation { Text(verbatim: footerMetadataLabel) }
        } else {
            metadata.accessibilityLabel(footerMetadataLabel)
        }
    }
}

/// A message with a previous version opens the existing history sheet; otherwise the footer
/// explains why earlier versions are unavailable on this Mac.
private struct MessageEditedLabel: View {
    let hasEarlierVersions: Bool
    let onShowHistory: () -> Void
    @State private var isHovering = false

    var body: some View {
        if hasEarlierVersions {
            Button(L10n.string("Edited"), action: onShowHistory)
                .buttonStyle(.plain)
                .underline(isHovering)
                .pointerStyle(.link)
                .onHover { isHovering = $0 }
                .help(L10n.string("View edit history"))
        } else {
            Text(L10n.string("Edited"))
                .help(L10n.string("Earlier versions aren’t available on this Mac."))
        }
    }
}

#Preview("Edited label") {
    VStack(alignment: .trailing, spacing: 8) {
        MessageEditedLabel(hasEarlierVersions: true, onShowHistory: {})
        MessageEditedLabel(hasEarlierVersions: false, onShowHistory: {})
    }
    .font(MessageTypography.footer)
    .padding()
}

/// Keeps a run's hidden timestamp reachable: VoiceOver still reads it, and hovering the bubble
/// shows it as a tooltip — the pointer's answer to a footer only the run's last row draws.
private struct HiddenMessageMetadata: ViewModifier {
    /// A visible footer already supplies the spoken label, even when it shows only the expiry pie.
    let label: String?
    /// Shown on hover.
    let help: String

    // No `if` around `content`: a run gaining a row flips the row above it, and a branch would
    // rebuild that bubble's whole subtree instead of updating it.
    func body(content: Content) -> some View {
        content
            .help(help)
            .overlay(alignment: .bottomTrailing) {
                if let label {
                    Color.clear
                        .frame(width: 1, height: 1)
                        .accessibilityRepresentation { Text(label) }
                        .allowsHitTesting(false)
                }
            }
    }
}

nonisolated extension MessageTypography {
    /// A message that is a single emoji, drawn large on the transcript as Messages does: the
    /// system font at a fixed size, since no text style reaches it.
    static let loneEmoji: Font = .system(size: 60)
}

/// The non-visual attachment card's shape: in the bubble's radius family, a step under its 18 pt so
/// a short single-line card does not round into a capsule.
enum AttachmentRowMetrics {
    static let cornerRadius: CGFloat = 14
}

private extension View {
    /// Enable text selection only when `enabled`. `.textSelection(.enabled)` and `.disabled`
    /// are distinct types, so a ternary won't type-check. The inactive case states `.disabled`
    /// rather than leaving the bubble to inherit: the app enables selection globally
    /// (ContentView), so a bubble that applied nothing would pick up a selection NSView from
    /// the environment — exactly what whitenoise-mac#205 forbids across the transcript.
    @ViewBuilder
    func textSelectable(_ enabled: Bool) -> some View {
        if enabled {
            textSelection(.enabled)
        } else {
            textSelection(.disabled)
        }
    }

    /// Chrome shared by every non-visual attachment presentation: the audio player, the
    /// download/failed status rows, and the document row. See `AttachmentRowPalette` for why the
    /// outgoing fill is the opaque accent rather than a wash over whatever sits behind the row.
    func attachmentRowChrome(isOutgoing: Bool) -> some View {
        foregroundStyle(AttachmentRowPalette.content(isOutgoing: isOutgoing))
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .frame(width: 260, alignment: .leading)
            .background {
                // The bubble's radius family, so a file or voice card beside a bubble reads as
                // the same kind of surface.
                RoundedRectangle(cornerRadius: AttachmentRowMetrics.cornerRadius, style: .continuous)
                    .fill(AttachmentRowPalette.fill(isOutgoing: isOutgoing))
            }
    }

    /// The circular well behind an audio row's control. Shared by the placeholder's spinner and
    /// retry icon and by the player's play/stop icon, so a finished download swaps the glyph
    /// without moving anything around it.
    func audioRowControlChrome(isOutgoing: Bool) -> some View {
        frame(width: 30, height: 30)
            .background {
                Circle()
                    .fill(AttachmentRowPalette.controlFill(isOutgoing: isOutgoing))
            }
    }

    /// The pill behind an audio row's playback-speed label, a capsule counterpart to
    /// `audioRowControlChrome`. Its width is fixed rather than hugging the label because the three
    /// labels are not the same width: at the 10pt rung `1x` lays out at 12pt and `1.5x` at 22pt, so
    /// a self-sizing pill would shove the waveform sideways on every click of the badge.
    func audioRowSpeedChrome(isOutgoing: Bool) -> some View {
        frame(width: 34, height: 22)
            .background {
                Capsule()
                    .fill(AttachmentRowPalette.controlFill(isOutgoing: isOutgoing))
            }
    }

    func autoDownloadMediaAttachment(
        _ downloadState: MediaDownloadStateStore,
        attachment: MessageMediaAttachment,
        message: MessageItem,
        requiresScrollVisibility: Bool = true
    ) -> some View {
        modifier(
            AutomaticMediaDownloadModifier(
                downloadState: downloadState,
                attachment: attachment,
                message: message,
                requiresScrollVisibility: requiresScrollVisibility
            )
        )
    }
}

private struct AutomaticMediaDownloadModifier: ViewModifier {
    @Environment(WorkspaceState.self) private var workspace
    let downloadState: MediaDownloadStateStore
    let attachment: MessageMediaAttachment
    let message: MessageItem
    let requiresScrollVisibility: Bool
    @State private var isVisibleInScrollView = false
    @State private var automaticDownloadTask: Task<Void, Never>?

    func body(content: Content) -> some View {
        Group {
            if requiresScrollVisibility {
                content
                    // A tiny non-zero threshold means eager, non-lazy transcript rows do not
                    // auto-download until at least part of the tile intersects the ScrollView.
                    .onTranscriptVisibilityChange(threshold: 0.01) { isVisible in
                        isVisibleInScrollView = isVisible
                        if isVisible {
                            startAutomaticDownloadIfNeeded()
                        } else {
                            cancelAutomaticDownload()
                        }
                    }
            } else {
                content
                    .onAppear {
                        startAutomaticDownloadIfNeeded()
                    }
            }
        }
        .onChange(of: attachment.id) { _, _ in
            cancelAutomaticDownload()
            if shouldStartForCurrentVisibility {
                startAutomaticDownloadIfNeeded()
            }
        }
        .onChange(of: downloadState.shouldStartAutomaticDownload) { _, shouldStart in
            if shouldStart, shouldStartForCurrentVisibility {
                startAutomaticDownloadIfNeeded()
            }
        }
        .onDisappear {
            cancelAutomaticDownload()
        }
    }

    private var shouldStartForCurrentVisibility: Bool {
        !requiresScrollVisibility || isVisibleInScrollView
    }

    private func startAutomaticDownloadIfNeeded() {
        guard downloadState.shouldStartAutomaticDownload else { return }
        automaticDownloadTask?.cancel()
        automaticDownloadTask = Task {
            await workspace.loadMediaAttachment(attachment, for: message)
        }
    }

    private func cancelAutomaticDownload() {
        automaticDownloadTask?.cancel()
        automaticDownloadTask = nil
    }
}

/// The chat bubble's fill, in `MessageBubbleShape` — symmetric, and a capsule once the message is
/// short enough that half its height is the smaller radius.
///
/// The sent fill is the opaque inverted `fillPrimary`. The received fill is the native
/// `secondarySystemFill`, which always composites over the transcript's own opaque surface, so it
/// reads the same on every row. Neither carries a stroke. See `MessageBubblePolarity`.
///
/// The message a menu or reaction picker is acting on takes a clearly darker step of its fill, on
/// the bubble's own shape, so the target reads without a band across the transcript.
struct BubbleBackground: View {
    let polarity: MessageBubblePolarity
    var isHighlighted = false

    var body: some View {
        // One shape in every state, only its colors change: a switch between differently built
        // fills swapped the view, and the swap faded the bubble out for a moment when it became
        // the target (a reaction pill's click, a menu).
        MessageBubbleShape()
            // Sent: two steps up the ramp, not the hover step: a menu covers most of a short
            // bubble, so the edge left showing has to read as marked at a glance.
            .fill(isHighlighted && polarity == .sent ? Self.sentHighlightFill : polarity.fill)
            .overlay {
                // Received: the system fill ladder's next step is too close to the resting gray to
                // read as the target, so the bubble takes a wash of the label color over its own
                // fill: darker in light appearance, lighter in dark, on the bubble only.
                MessageBubbleShape()
                    .fill(isHighlighted && polarity == .received ? Self.receivedHighlightWash : Color.clear)
            }
    }

    static let receivedHighlightWash = Color(nsColor: .labelColor).opacity(0.08)
    static let sentHighlightFill = Color(
        nsColor: .wnDynamic("wn.sentBubbleActionTarget", light: WNColorRamp.neutral700, dark: WNColorRamp.neutral300))
}

/// A bubble's parts stacked at its leading edge, as a leading `VStack` would, except that a part
/// marked `MessageBubbleFillsWidthKey` (the reply quote) is stretched to the widest part. The quote
/// then spans the bubble whether the message under it is longer or shorter, without a short message
/// being pushed out to the bubble's maximum width. One deterministic pass with no measured state,
/// like `MessageRowContentStack` (whitenoise-mac#205).
struct MessageBubbleColumn: Layout {
    let spacing: CGFloat
    /// Caps the width the column hands its parts, so a shell that follows its content (files
    /// alone) still stops at the album's width. Nil leaves the offer as it is.
    var maxWidth: CGFloat? = nil

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let offered = cappedWidth(proposal.width)
        let width = Self.columnWidth(of: subviews, offeredWidth: offered)
        let height = subviews.map {
            $0.sizeThatFits(Self.proposal(for: $0, columnWidth: width, offeredWidth: offered)).height
        }
        .reduce(0, +)
        return CGSize(width: width, height: height + spacing * CGFloat(max(0, subviews.count - 1)))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var y = bounds.minY
        let offered = cappedWidth(proposal.width)
        for subview in subviews {
            let offer = Self.proposal(for: subview, columnWidth: bounds.width, offeredWidth: offered)
            subview.place(at: CGPoint(x: bounds.minX, y: y), anchor: .topLeading, proposal: offer)
            y += subview.sizeThatFits(offer).height + spacing
        }
    }

    private func cappedWidth(_ offered: CGFloat?) -> CGFloat? {
        guard let maxWidth else { return offered }
        return offered.map { min($0, maxWidth) } ?? maxWidth
    }

    /// A stretched part is offered the column's width; every other part the width the column was.
    private static func proposal(
        for subview: LayoutSubview, columnWidth: CGFloat, offeredWidth: CGFloat?
    ) -> ProposedViewSize {
        ProposedViewSize(width: subview[MessageBubbleFillsWidthKey.self] ? columnWidth : offeredWidth, height: nil)
    }

    /// The widest part. A stretched part counts at its natural width, capped by the offer, since
    /// it reports any width it is offered.
    private static func columnWidth(of subviews: Subviews, offeredWidth: CGFloat?) -> CGFloat {
        subviews.map { subview in
            guard subview[MessageBubbleFillsWidthKey.self] else {
                return subview.sizeThatFits(ProposedViewSize(width: offeredWidth, height: nil)).width
            }
            let natural = subview.sizeThatFits(.unspecified).width
            return offeredWidth.map { min(natural, $0) } ?? natural
        }
        .max() ?? 0
    }
}

/// Marks a part a `MessageBubbleColumn` stretches to the column's width.
nonisolated struct MessageBubbleFillsWidthKey: LayoutValueKey {
    static let defaultValue = false
}

/// The media shell: one bubble holding the quote, then the media, then the caption — the iOS
/// client's rich-media bubble (M-197). Every part sits 6 pt in from the bubble's edge.
nonisolated enum MessageReplyMediaLayout {
    /// The gap between the bubble's edge and the media it wraps.
    static let outerInset: CGFloat = 6

    /// The wrapped media's corner radius: concentric with the bubble's, so the rim of bubble fill
    /// around the media is as thick at the corners as along the edges.
    static let innerCornerRadius = MessageBubbleShape.cornerRadius - outerInset
}

/// A message's attachments, split the way iOS's media bubble draws them: photos and videos as one
/// album, then GIFs and files in their own rows, all inside the bubble's 6 pt shell. Audio keeps its
/// own row beside the bubble.
struct MessageBubbleMedia {
    /// Photos and videos, drawn by `MessageVisualMediaGrid`.
    let album: [MessageMediaAttachment]
    /// GIFs and files, under the album.
    let inline: [MessageMediaAttachment]
    /// Attachments drawn as their own rows beside the bubble.
    let detached: [MessageMediaAttachment]

    init(_ attachments: [MessageMediaAttachment]) {
        var album: [MessageMediaAttachment] = []
        var inline: [MessageMediaAttachment] = []
        var detached: [MessageMediaAttachment] = []
        for attachment in attachments {
            switch attachment.kind {
            case .image where AttachmentGIF.isGIF(mediaType: attachment.mediaType): inline.append(attachment)
            case .image, .video: album.append(attachment)
            case .file: inline.append(attachment)
            case .audio: detached.append(attachment)
            }
        }
        self.album = album
        self.inline = inline
        self.detached = detached
    }

    func isGIF(_ attachment: MessageMediaAttachment) -> Bool {
        attachment.kind == .image && AttachmentGIF.isGIF(mediaType: attachment.mediaType)
    }

    /// Whether the bubble wraps media at all, so draws even with no text.
    var fillsShell: Bool {
        !album.isEmpty || !inline.isEmpty
    }

    /// Files and nothing visual: the shell follows its widest part rather than the album's width.
    var isFilesOnly: Bool {
        album.isEmpty && !inline.isEmpty && !inline.contains(where: isGIF)
    }

    /// The narrowest a file card gets, so a short name still reads as a card, not a chip.
    static let fileCardMinWidth: CGFloat = 200

    /// A files-only card's width, from the message's file name alone: the card's insets, symbol,
    /// gaps and the trailing slot every state reserves, around the name in the card's semibold
    /// body, between `fileCardMinWidth` and the album's width. Narrower panes still offer less,
    /// and the card then takes what it is offered.
    static func fileCardWidth(fileName: String) -> CGFloat {
        let font = NSFont.systemFont(
            ofSize: NSFont.preferredFont(forTextStyle: .body).pointSize, weight: .semibold)
        let nameWidth = (fileName as NSString).size(withAttributes: [.font: font]).width.rounded(.up)
        let chrome =
            MessageAttachmentStatusRow.horizontalPadding * 2 + MessageAttachmentStatusRow.symbolWidth
            + MessageAttachmentStatusRow.spacing * 2 + MessageAttachmentStatusRow.trailingSlotWidth
        return min(max(nameWidth + chrome, fileCardMinWidth), MessageVisualMediaGrid.width)
    }

    /// The widest a files-only shell's content grows: the album's width, as every other shell.
    var fileShellMaxWidth: CGFloat? {
        isFilesOnly ? MessageVisualMediaGrid.width : nil
    }

    /// The shell's content width: a lone photo or video at its own width, as iOS's
    /// `MessageVisualMediaBubblePresentation.contentWidth`, else the album's full width. Nil for a
    /// bubble with no media, which hugs its text.
    var shellWidth: CGFloat? {
        guard fillsShell, !isFilesOnly else { return nil }
        // A GIF or file under a lone photo spans the album's width, so the photo does not narrow it.
        if album.count == 1, inline.isEmpty {
            return MessageVisualMediaGrid.layout(for: album).size.width
        }
        return MessageVisualMediaGrid.width
    }
}

struct MessageImageGalleryPresentation: Identifiable, Equatable {
    let id: String
    let message: MessageItem
    /// The message's photos, or for a video's Full Screen button that video alone.
    let imageAttachments: [MessageMediaAttachment]
    let initialIndex: Int
    /// Remains playing until the shell has a viewer ready for this exact video.
    private(set) weak var inlineVideoPlayer: AVPlayer?

    init?(message: MessageItem, initialAttachment: MessageMediaAttachment) {
        let imageAttachments = message.contentMediaAttachments.filter { $0.kind == .image }
        guard !imageAttachments.isEmpty else { return nil }
        self.id = "\(message.id)-image-gallery"
        self.message = message
        self.imageAttachments = imageAttachments
        self.initialIndex = imageAttachments.firstIndex(of: initialAttachment) ?? 0
    }

    /// A video's Full Screen button: the viewer opened on that video alone. The shell routes it
    /// like a photo, so the chat's shared media opens positioned on the video.
    init(message: MessageItem, video: MessageMediaAttachment, inlineVideoPlayer: AVPlayer? = nil) {
        self.inlineVideoPlayer = inlineVideoPlayer
        self.id = "\(message.id)-video-\(video.id)"
        self.message = message
        self.imageAttachments = [video]
        self.initialIndex = 0
    }
}

enum MessageVisualMediaTileTapAction: Equatable {
    case retryDownload
    case openImageGallery
    case none
}

enum MessageVisualMediaTileInteraction {
    static func tapAction(
        downloadState: MediaDownloadState,
        attachmentKind: MessageMediaKind,
        hasOverflowImage: Bool = false
    ) -> MessageVisualMediaTileTapAction {
        if hasOverflowImage { return .openImageGallery }
        if case .failed = downloadState { return .retryDownload }
        return attachmentKind == .image ? .openImageGallery : .none
    }

    static func accessibilityLabel(for action: MessageVisualMediaTileTapAction, isGIF: Bool = false) -> String? {
        switch action {
        case .retryDownload:
            return L10n.string("Retry download")
        case .openImageGallery:
            return isGIF ? L10n.string("Open GIF") : L10n.string("Open image")
        case .none:
            return nil
        }
    }
}

enum MessageVideoAttachmentPlayerAccessibility {
    static func label(isPreparingPlayback: Bool, didFail: Bool) -> String {
        if didFail {
            return L10n.string("Retry video")
        }
        if isPreparingPlayback {
            return L10n.string("Cancel video loading")
        }
        return L10n.string("Play video")
    }
}

/// A message's photos and videos as one album inside its bubble: the iOS gallery frames at the
/// Mac's width, 2 pt seams, and one 12 pt clip concentric with the bubble (M-197).
struct MessageVisualMediaGrid: View {
    @Environment(WorkspaceState.self) private var workspace
    let message: MessageItem
    let attachments: [MessageMediaAttachment]
    let isOutgoing: Bool
    let onOpenImageGallery: (MessageImageGalleryPresentation) -> Void

    /// The widest an album draws; a bubble holding media takes it as its content width.
    static let width: CGFloat = 360

    static func layout(for attachments: [MessageMediaAttachment]) -> MessageMediaGridLayout {
        MessageMediaGridPresentation.layout(
            totalCount: attachments.count, width: width, singleItemDim: attachments.first?.reference.dim)
    }

    var body: some View {
        let layout = Self.layout(for: attachments)
        let visible = Array(attachments.prefix(layout.frames.count))
        // The "+N" tile opens the album at the first hidden photo when it is a video itself, so
        // the count never promises photos its click cannot reach.
        let firstHiddenImage = attachments.dropFirst(visible.count).first { $0.kind == .image }
        ZStack(alignment: .topLeading) {
            ForEach(Array(visible.enumerated()), id: \.element.id) { index, attachment in
                let frame = layout.frames[index]
                MessageVisualMediaTile(
                    downloadState: workspace.mediaDownloadStateStore(for: message, attachment: attachment),
                    message: message,
                    attachment: attachment,
                    isOutgoing: isOutgoing,
                    size: frame.size,
                    hiddenCount: index == visible.count - 1 ? layout.overflowCount : 0,
                    overflowImage: index == visible.count - 1 ? firstHiddenImage : nil,
                    onOpenImageGallery: onOpenImageGallery
                )
                .position(x: frame.midX, y: frame.midY)
            }
        }
        .frame(width: layout.size.width, height: layout.size.height, alignment: .topLeading)
        .clipShape(.rect(cornerRadius: MessageReplyMediaLayout.innerCornerRadius, style: .continuous))
    }
}

/// An animated GIF attachment: its own tile under the album rather than one of its cells, as on
/// iOS (`tile(item, size: CGSize(width: maxWidth, height: 188))` at 256 pt, so 360 × 264 here).
/// It opens in the viewer like any image.
struct MessageGIFAttachmentTile: View {
    @Environment(WorkspaceState.self) private var workspace
    let message: MessageItem
    let attachment: MessageMediaAttachment
    let isOutgoing: Bool
    let onOpenImageGallery: (MessageImageGalleryPresentation) -> Void

    static let size = CGSize(width: MessageVisualMediaGrid.width, height: 264)

    var body: some View {
        MessageVisualMediaTile(
            downloadState: workspace.mediaDownloadStateStore(for: message, attachment: attachment),
            message: message,
            attachment: attachment,
            isOutgoing: isOutgoing,
            size: Self.size,
            hiddenCount: 0,
            onOpenImageGallery: onOpenImageGallery
        )
        .clipShape(.rect(cornerRadius: MessageReplyMediaLayout.innerCornerRadius, style: .continuous))
    }
}

struct MessageVisualMediaTile: View {
    @Environment(WorkspaceState.self) private var workspace
    @Environment(\.displayScale) private var displayScale
    let downloadState: MediaDownloadStateStore
    let message: MessageItem
    let attachment: MessageMediaAttachment
    let isOutgoing: Bool
    let size: CGSize
    let hiddenCount: Int
    /// On the "+N" tile, the first photo it hides: where the album opens when this tile is a video.
    var overflowImage: MessageMediaAttachment? = nil
    let onOpenImageGallery: (MessageImageGalleryPresentation) -> Void

    /// Only a GIF reads this: an off-screen tile stops animating.
    @State private var isVisible = false

    var body: some View {
        let tapAction = self.tapAction
        Group {
            if tapAction == .none {
                tileBody
            } else {
                Button(action: performPrimaryAction) {
                    tileBody
                }
                .buttonStyle(.plain)
                .pointerStyle(.link)
                .accessibilityLabel(
                    MessageVisualMediaTileInteraction.accessibilityLabel(
                        for: tapAction, isGIF: AttachmentGIF.isGIF(mediaType: attachment.mediaType)) ?? ""
                )
                .accessibilityValue(
                    hiddenCount > 0 && tapAction == .openImageGallery
                        ? Text(verbatim: "+\(hiddenCount)") : Text(verbatim: "")
                )
            }
        }
        .accessibilityIdentifier("message.media.visualTile.\(attachment.id)")
        .onTranscriptVisibilityChange(threshold: 0.01) { isVisible = $0 }
    }

    private var tileBody: some View {
        ZStack {
            if overflowImage != nil, case .failed = downloadState.state {
                WNColor.backgroundTertiary
            } else {
                content
            }

            if hiddenCount > 0 && tapAction == .openImageGallery {
                // Chrome over media: `overlayTertiary` is the palette's scrim, and content on it
                // takes `fillContentQuaternary` — white in both appearances, because the scrim is
                // dark in both. iOS's 22 pt medium count, which is the Mac's `.title`.
                WNColor.overlayTertiary
                Text(verbatim: "+\(hiddenCount)")
                    .font(.title.weight(.medium))
                    .foregroundStyle(WNColor.fillContentQuaternary)
            } else if hiddenCount > 0 {
                // Keep the count clear of the tile’s playback or retry control.
                Text(verbatim: "+\(hiddenCount)")
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(WNColor.fillContentQuaternary)
                    .padding(.horizontal, 5)
                    .background(WNColor.overlayTertiary, in: .capsule)
                    .padding(4)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                    .allowsHitTesting(false)
            } else if showsGIFBadge {
                MessageGIFBadge()
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
            }
        }
        .frame(width: size.width, height: size.height)
        .contentShape(Rectangle())
        .clipped()
        .autoDownloadMediaAttachment(
            downloadState,
            attachment: attachment,
            message: message
        )
    }

    /// iOS labels a GIF once it has loaded, never over its placeholder.
    private var showsGIFBadge: Bool {
        guard AttachmentGIF.isGIF(mediaType: attachment.mediaType), case .loaded = downloadState.state else {
            return false
        }
        return true
    }

    private var tapAction: MessageVisualMediaTileTapAction {
        MessageVisualMediaTileInteraction.tapAction(
            downloadState: downloadState.state,
            attachmentKind: attachment.kind, hasOverflowImage: overflowImage != nil
        )
    }

    /// Full Screen on a video. Nil while MDK holds no slot for it (an own send still going out):
    /// the viewer pages through the chat's shared media and would not find it there.
    private var openVideoViewer: ((AVPlayer?) -> Void)? {
        guard attachment.localTarget(in: message) != nil else { return nil }
        let message = message
        let attachment = attachment
        let open = onOpenImageGallery
        return { open(MessageImageGalleryPresentation(message: message, video: attachment, inlineVideoPlayer: $0)) }
    }

    private func performPrimaryAction() {
        switch tapAction {
        case .retryDownload:
            Task { await workspace.loadMediaAttachment(attachment, for: message) }
        case .openImageGallery:
            let initial: MessageMediaAttachment
            if let overflowImage, case .failed = downloadState.state {
                initial = overflowImage
            } else {
                initial = attachment.kind == .image ? attachment : (overflowImage ?? attachment)
            }
            if let gallery = MessageImageGalleryPresentation(message: message, initialAttachment: initial) {
                onOpenImageGallery(gallery)
            }
        case .none:
            break
        }
    }

    @ViewBuilder
    private var content: some View {
        switch downloadState.state {
        case .idle, .loading:
            placeholder(systemImage: attachment.kind == .video ? "play.rectangle" : "photo", isLoading: true)
        case .failed:
            MessageMediaDownloadFailedPlaceholder(isVideo: attachment.kind == .video)
        case .loaded(let download):
            switch attachment.kind {
            case .image:
                DownsampledDataImage(
                    payload: download.payload,
                    maxPixelSize: max(size.width, size.height) * max(1, displayScale) * mediaThumbnailOversample
                ) { image in
                    AttachmentGIFPlayback(
                        contentID: download.payload.id,
                        data: AttachmentGIF.isGIF(mediaType: attachment.mediaType) ? download.payload.data : nil,
                        isActive: isVisible
                    ) { frame in
                        (frame ?? image)
                            .resizable()
                            .scaledToFill()
                            .frame(width: size.width, height: size.height)
                            .clipped()
                            .accessibilityLabel(attachment.fileName)
                    }
                } placeholder: {
                    placeholder(systemImage: "photo", isLoading: false)
                }
            case .video:
                if overflowImage != nil {
                    MessageVideoPoster(download: download, attachment: attachment, size: size)
                        .id(download.payload.id)
                } else {
                    MessageVideoAttachmentPlayer(
                        download: download,
                        attachment: attachment,
                        isOutgoing: isOutgoing,
                        size: size,
                        onOpenViewer: openVideoViewer
                    )
                }
            case .audio, .file:
                placeholder(systemImage: attachment.kind.systemImageName, isLoading: false)
            }
        }
    }

    /// A spinner while loading and the media glyph when no preview is available.
    private func placeholder(systemImage: String, isLoading: Bool) -> some View {
        ZStack {
            WNColor.backgroundTertiary
            if isLoading {
                ProgressView()
                    .controlSize(.small)
            } else {
                Image(systemName: systemImage)
                    .font(.title2)
                    .foregroundStyle(WNColor.messageReceivedSecondaryContent)
            }
        }
    }
}

/// A photo or video that would not download: what went wrong, then Retry, on the tile's own
/// placeholder fill and in its fixed frame, so the row keeps its height. The whole tile retries
/// (`MessageVisualMediaTileTapAction.retryDownload`); the small Retry capsule says where to click
/// without being a second target.
struct MessageMediaDownloadFailedPlaceholder: View {
    let isVideo: Bool

    var body: some View {
        ZStack {
            WNColor.backgroundTertiary
            VStack(spacing: 8) {
                Text(isVideo ? L10n.string("Couldn't download video") : L10n.string("Couldn't download photo"))
                    .font(.subheadline)
                    .foregroundStyle(WNColor.messageReceivedSecondaryContent)
                    .multilineTextAlignment(.center)
                Label(L10n.string("Retry"), systemImage: "arrow.clockwise")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(WNColor.textPrimary)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 4)
                    // The page colour on the tile's tertiary fill: `fillTertiary` is transparent at rest.
                    .background(WNColor.backgroundPrimary, in: .capsule)
            }
            .padding(12)
        }
    }
}

#Preview("Media download failed") {
    MessageMediaDownloadFailedPlaceholder(isVideo: false)
        .frame(width: 360, height: 240)
        .clipShape(.rect(cornerRadius: 10))
        .padding()
}

/// The "GIF" label at a loaded GIF's bottom-leading corner: iOS's 12 pt caption (the Mac's
/// `.callout`), 7 × 3 pt padding, white on black at 0.6, 7 pt in from the corner.
struct MessageGIFBadge: View {
    var body: some View {
        Text(verbatim: "GIF")
            .font(.callout)
            .padding(.horizontal, 7)
            .padding(.vertical, 3)
            .foregroundStyle(WNColor.fillContentQuaternary)
            .background(Color.black.opacity(0.6), in: .capsule)
            .padding(7)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}

#Preview("GIF badge") {
    MessageGIFBadge()
        .frame(width: 180, height: 132, alignment: .bottomLeading)
        .background(Color.gray)
}

#Preview("GIF tile and file card glyphs") {
    let gif = MessageMediaAttachment(
        id: "gif",
        reference: MediaAttachmentReferenceFfi(
            locators: [], ciphertextSha256: "", plaintextSha256: "", nonceHex: "", fileName: "loop.gif",
            mediaType: "image/gif", version: .v2, sourceEpoch: 0, dim: "480x352", thumbhash: nil)
    )
    VStack(alignment: .leading, spacing: 6) {
        MessageGIFAttachmentTile(
            message: MessageItem(
                id: "preview", senderName: "Avery", body: "", sentAt: Date(), isOutgoing: false,
                mediaAttachments: [gif]),
            attachment: gif,
            isOutgoing: false,
            onOpenImageGallery: { _ in }
        )
        HStack {
            MessageAttachmentTrailingGlyph(systemName: "chevron.right")
            MessageAttachmentTrailingGlyph(systemName: "arrow.clockwise")
        }
    }
    .padding()
    .environment(WorkspaceState.preview())
}

struct MessageMediaAttachmentView: View {
    @Environment(WorkspaceState.self) private var workspace
    @Environment(\.displayScale) private var displayScale
    let downloadState: MediaDownloadStateStore
    let message: MessageItem
    let attachment: MessageMediaAttachment
    let isOutgoing: Bool

    var body: some View {
        if let rejectionMessage = attachment.rejectionMessage {
            MessageAttachmentStatusRow(
                systemImage: "exclamationmark.triangle",
                title: L10n.string("Attachment"),
                detail: rejectionMessage,
                isOutgoing: isOutgoing,
                isLoading: false
            )
            .accessibilityIdentifier("message.media.attachment.\(attachment.id)")
        } else {
            Group {
                switch downloadState.state {
                case .idle, .loading:
                    // Audio keeps the player's shell while it downloads so the row does not reflow
                    // when the payload lands; every other kind still names the file it is fetching.
                    if attachment.kind == .audio {
                        MessageAudioAttachmentPlaceholder(
                            isOutgoing: isOutgoing,
                            accessibilityLabel: attachment.previewLabel
                        )
                    } else {
                        MessageAttachmentStatusRow(
                            systemImage: fileSymbol,
                            title: attachment.fileName,
                            detail: AttachmentContentType.kindLabel(
                                mediaType: attachment.mediaType,
                                fileName: attachment.fileName
                            ),
                            isOutgoing: isOutgoing,
                            isLoading: true
                        )
                    }
                case .loaded(let download):
                    loadedContent(download)
                case .failed:
                    if attachment.kind == .audio {
                        MessageAudioAttachmentPlaceholder(
                            isOutgoing: isOutgoing,
                            accessibilityLabel: L10n.string("Attachment unavailable")
                        ) {
                            Task { await workspace.loadMediaAttachment(attachment, for: message) }
                        }
                    } else {
                        MessageAttachmentStatusRow(
                            systemImage: fileSymbol,
                            title: attachment.fileName,
                            detail: L10n.string("Attachment unavailable"),
                            isOutgoing: isOutgoing,
                            isLoading: false
                        ) {
                            Task { await workspace.loadMediaAttachment(attachment, for: message) }
                        }
                    }
                }
            }
            .autoDownloadMediaAttachment(
                downloadState,
                attachment: attachment,
                message: message
            )
            .accessibilityIdentifier("message.media.attachment.\(attachment.id)")
        }
    }

    @ViewBuilder
    private func loadedContent(_ download: MessageMediaDownload) -> some View {
        switch attachment.kind {
        case .image:
            DownsampledDataImage(
                payload: download.payload,
                maxPixelSize: 260 * max(1, displayScale) * mediaThumbnailOversample
            ) { image in
                image
                    .resizable()
                    .scaledToFill()
                    .frame(width: 260, height: 260)
                    .clipped()
                    .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                    .accessibilityLabel(attachment.fileName)
            } placeholder: {
                MessageAttachmentStatusRow(
                    systemImage: "photo",
                    title: download.fileName.nilIfBlank ?? attachment.fileName,
                    detail: mediaDetail(download),
                    isOutgoing: isOutgoing
                )
            }
        case .audio:
            MessageAudioAttachmentPlayer(
                download: download,
                isOutgoing: isOutgoing
            )
        case .video:
            MessageVideoAttachmentPlayer(
                download: download,
                attachment: attachment,
                isOutgoing: isOutgoing,
                size: CGSize(width: 260, height: 260)
            )
        case .file:
            MessageDocumentAttachmentRow(
                download: download,
                attachment: attachment,
                isOutgoing: isOutgoing,
                openHandoff: documentHandoff
            )
        }
    }

    /// MDK's leased copy of this document's original slot, so another app opens a file with the
    /// attachment's real name rather than the host's own scratch export. Nil when MDK holds no slot
    /// for it — an own send still going out, or a record MDK did not resolve — and the row then
    /// opens the bytes it already has.
    private func documentHandoff(control: MediaFileTransferControlFfi) async throws -> AttachmentHandoffLease? {
        guard let target = attachment.localTarget(in: message),
            let runtime = workspace.client,
            let accountRef = workspace.activeAccount?.accountRef
        else { return nil }
        let workspace = workspace
        // Released through whichever runtime is open by then, not the one captured here.
        let releaser = LiveRuntimeHandoffReleaser { @MainActor [weak workspace] in
            workspace?.client.map { RuntimeHandoffReleaser(runtime: $0) }
        }
        return try await AttachmentHandoffOpening.openLease(
            runtime: runtime,
            accountRef: accountRef,
            groupIdHex: message.groupIdHex,
            target: target,
            control: control,
            releaser: releaser,
            hostHasBytes: true
        )
    }

    private func mediaDetail(_ download: MessageMediaDownload) -> String {
        download.detailText(fallbackMediaType: attachment.mediaType, fallbackFileName: attachment.fileName)
    }

    private var fileSymbol: String {
        AttachmentFileSymbol.name(mediaType: attachment.mediaType, fileName: attachment.fileName)
    }
}

/// Resolves a native macOS file-type icon via `UTType` and `NSWorkspace.shared.icon(for:)` (D02),
/// for Shared Media's file list. A file in the transcript uses `AttachmentFileSymbol` instead.
nonisolated enum AttachmentFileTypeIcon {
    static func contentType(mediaType: String, fileName: String) -> UTType {
        AttachmentContentType.resolve(mediaType: mediaType, fileName: fileName)
    }

    static func icon(mediaType: String, fileName: String) -> NSImage {
        NSWorkspace.shared.icon(for: contentType(mediaType: mediaType, fileName: fileName))
    }
}

struct MessageDocumentAttachmentRow: View {
    let download: MessageMediaDownload
    let attachment: MessageMediaAttachment
    let isOutgoing: Bool
    /// Opens MDK's handoff lease for this document; nil when MDK has no slot for it.
    var openHandoff: (MediaFileTransferControlFfi) async throws -> AttachmentHandoffLease? = { _ in nil }

    @State private var isOpening = false
    @State private var handoffControl: MediaFileTransferControlFfi?

    var body: some View {
        let resolvedFileName = download.fileName.nilIfBlank ?? attachment.fileName
        let resolvedMediaType = download.mediaType.nilIfBlank ?? attachment.mediaType
        // A finished document opens on click of the whole row — no trailing retry/download glyph
        // (the file is already in hand, especially for our own sends). A `Button` (not a tap
        // gesture) keeps it reachable by keyboard/VoiceOver.
        Button {
            guard !isOpening else { return }
            Task { await openAttachment() }
        } label: {
            MessageAttachmentStatusRow(
                systemImage: AttachmentFileSymbol.name(mediaType: resolvedMediaType, fileName: resolvedFileName),
                title: resolvedFileName,
                detail: mediaDetail,
                isOutgoing: isOutgoing,
                isLoading: isOpening,
                showsDisclosure: true
            )
        }
        .buttonStyle(.plain)
        .pointerStyle(.link)
        .help(L10n.string("Open"))
        // A copy still being written for a row that scrolled away is cancelled through its control,
        // never by cancelling the task awaiting it — that could drop a finished lease.
        .onDisappear { handoffControl?.cancel() }
    }

    private var mediaDetail: String {
        download.detailText(fallbackMediaType: attachment.mediaType, fallbackFileName: attachment.fileName)
    }

    @MainActor
    private func openAttachment() async {
        isOpening = true
        let control = MediaFileTransferControlFfi()
        handoffControl = control
        defer {
            isOpening = false
            if handoffControl === control { handoffControl = nil }
        }
        do {
            if let lease = try await openHandoff(control) {
                Self.open(lease)
                return
            }
        } catch is CancellationError {
            return
        } catch {
            // Fall through to the bytes this row already holds: the document is on screen, so the
            // host export still opens it even when MDK's copy could not be made.
        }
        await openHostExport()
    }

    /// `open` returns once LaunchServices accepts the handoff; the receiving app may still be
    /// reading the file. Release shortly after so the plaintext copy does not linger, while giving
    /// the app a window to read it. MDK wipes any copy still leased on the next launch.
    @MainActor
    private static func open(_ lease: AttachmentHandoffLease) {
        guard NSWorkspace.shared.open(lease.url) else {
            lease.release()
            return
        }
        let delay = Duration.seconds(cleanupDelaySeconds)
        Task.detached(priority: .utility) {
            try? await Task.sleep(for: delay)
            lease.release()
        }
    }

    @MainActor
    private func openHostExport() async {
        guard
            let url = await MessageMediaPlaybackFileStore.handoffFileURL(
                attachment: attachment,
                download: download
            )
        else { return }
        // Delete shortly after so we don't leave decrypted plaintext on disk, while giving the
        // app a brief window to read the bytes. The whole handoff directory goes, so anything
        // the app wrote beside the file (Archive Utility's expanded `.zip`) goes with it.
        let didOpen = NSWorkspace.shared.open(url)
        let cleanupDelay: TimeInterval = didOpen ? Self.cleanupDelaySeconds : 0
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + cleanupDelay) {
            MediaPlaybackTempStore.removeHandoff(at: url)
        }
    }

    private static let cleanupDelaySeconds: TimeInterval = 30
}

/// A file inside the bubble, as iOS's document card: the kind's SF Symbol, the name over "PDF •
/// 1.2 MB", and at the trailing end a chevron to open it, a spinner while it loads, or Retry. A
/// 12 pt card in the bubble's own ink at 0.16 on a sent bubble and 0.09 on a received one,
/// spanning the media shell.
struct MessageAttachmentStatusRow: View {
    let systemImage: String
    let title: String
    let detail: String
    let isOutgoing: Bool
    var isLoading = false
    /// A loaded document that opens on click shows the chevron.
    var showsDisclosure = false
    var retryAction: (() -> Void)?

    static let horizontalPadding: CGFloat = 10
    static let symbolWidth: CGFloat = 24
    static let spacing: CGFloat = 8
    /// The trailing glyph's 20 × 24 slot and its 4 pt inset, reserved in every state — chevron,
    /// spinner, Retry or nothing — so a card never changes width as a file loads or lands.
    static let trailingSlotWidth: CGFloat = 24

    var body: some View {
        HStack(spacing: Self.spacing) {
            Image(systemName: systemImage)
                .font(.title2.weight(.medium))
                .frame(width: Self.symbolWidth, alignment: .leading)
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(MessageTypography.bodySemibold)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Text(detail)
                    .font(.subheadline)
                    .foregroundStyle(AttachmentRowPalette.detailContent(isOutgoing: isOutgoing))
                    .lineLimit(1)
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            Group {
                if isLoading {
                    ProgressView()
                        .controlSize(.small)
                        .tint(AttachmentRowPalette.content(isOutgoing: isOutgoing))
                } else if let retryAction {
                    Button(action: retryAction) {
                        MessageAttachmentTrailingGlyph(systemName: "arrow.clockwise")
                    }
                    .buttonStyle(.plain)
                    .help(L10n.string("Retry"))
                    .accessibilityLabel(L10n.string("Retry"))
                } else if showsDisclosure {
                    MessageAttachmentTrailingGlyph(systemName: "chevron.right")
                }
            }
            .frame(width: Self.trailingSlotWidth, alignment: .leading)
        }
        .foregroundStyle(AttachmentRowPalette.content(isOutgoing: isOutgoing))
        // Clear of the card's 12 pt corners on both sides.
        .padding(.horizontal, Self.horizontalPadding)
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            MessageBubblePolarity(isOutgoing: isOutgoing).cardFill,
            in: .rect(cornerRadius: MessageReplyMediaLayout.innerCornerRadius, style: .continuous)
        )
    }
}

/// A file card's trailing glyph, in iOS's 20 × 24 slot 4 pt in from the card's edge.
private struct MessageAttachmentTrailingGlyph: View {
    let systemName: String

    var body: some View {
        Image(systemName: systemName)
            .font(.caption.weight(.semibold))
            .frame(width: 20, height: 24)
            .padding(.trailing, 4)
    }
}

/// The monochrome SF Symbol for a file's kind, by extension, as iOS's document card picks it.
nonisolated enum AttachmentFileSymbol {
    static func name(mediaType: String, fileName: String) -> String {
        let nameExtension = (fileName as NSString).pathExtension.lowercased()
        let ext =
            nameExtension.isEmpty
            ? AttachmentContentType.fileExtensionKind(mediaType: mediaType, fileName: fileName)?.lowercased()
            : nameExtension
        switch ext {
        case "pdf": return "doc.richtext"
        case "doc", "docx", "txt": return "doc.text"
        case "xls", "xlsx": return "tablecells"
        case "zip": return "archivebox"
        case "vcf", "vcard": return "person.crop.circle"
        default: return "doc"
        }
    }
}

/// The geometry every audio attachment row shares, whatever its download state: a circular
/// control, then the waveform with the duration beneath it.
///
/// The placeholder and the loaded player both render through this so the row cannot reflow as a
/// download finishes — only the control's glyph changes. Nothing here shows the file name; an
/// audio attachment is almost always a voice recording whose name the sender never chose.
struct MessageAudioRow<Control: View, SpeedControl: View>: View {
    static var waveformHeight: CGFloat { 24 }

    let bars: [ComposerAudioWaveformBar]
    let progress: CGFloat
    let durationLabel: String
    let isOutgoing: Bool
    @ViewBuilder let control: Control
    @ViewBuilder let speedControl: SpeedControl

    var body: some View {
        // Aligned on the waveform's own midline rather than on the row box. The duration label
        // hangs below the bars, so the box's centre sits about half a line lower than they do —
        // enough that a centred play button read as riding low against the waveform beside it.
        // Only the middle column needs to state its guide; the control and the badge fall back to
        // their own centres, which is exactly where they should meet the bars.
        HStack(alignment: .audioRowWaveformCenter, spacing: 10) {
            control

            VStack(alignment: .leading, spacing: 5) {
                ComposerAudioWaveformView(
                    bars: bars,
                    progress: progress,
                    barColor: AttachmentRowPalette.waveformBar(isOutgoing: isOutgoing),
                    playedColor: AttachmentRowPalette.waveformPlayedBar(isOutgoing: isOutgoing)
                )
                .frame(height: Self.waveformHeight)

                Text(durationLabel)
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(AttachmentRowPalette.detailContent(isOutgoing: isOutgoing))
                    .lineLimit(1)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .alignmentGuide(.audioRowWaveformCenter) { _ in Self.waveformHeight / 2 }

            speedControl
        }
        .attachmentRowChrome(isOutgoing: isOutgoing)
    }
}

/// `nonisolated` because `AlignmentID.defaultValue` is: the module defaults to MainActor
/// isolation, which would otherwise isolate the conformance and the alignment constant with it.
nonisolated extension VerticalAlignment {
    /// The midline of an audio row's waveform, so the play control and the speed badge sit level
    /// with the bars instead of with the box the bars and their duration label share.
    private enum AudioRowWaveformCenter: AlignmentID {
        static func defaultValue(in context: ViewDimensions) -> CGFloat {
            context[VerticalAlignment.center]
        }
    }

    static let audioRowWaveformCenter = VerticalAlignment(AudioRowWaveformCenter.self)
}

/// The `1x` / `1.5x` / `2x` pill at the trailing edge of an audio row.
///
/// Rendered by `MessageAudioAttachmentPlayer` as a button's label and by
/// `MessageAudioAttachmentPlaceholder` as inert text, so a finished download turns the badge live
/// without moving anything around it — the same reason both rows share `MessageAudioRow` itself.
struct MessageAudioSpeedBadge: View {
    let speed: AudioPlaybackSpeed
    let isOutgoing: Bool
    // Read here rather than passed in so the badge re-renders on a language switch: the decimal
    // separator in `1.5x` is language-specific, and the environment locale is the only form of the
    // preference SwiftUI tracks as a dependency.
    @Environment(\.locale) private var locale

    var body: some View {
        Text(speed.label(locale: locale))
            .font(.caption2.weight(.bold))
            .lineLimit(1)
            .audioRowSpeedChrome(isOutgoing: isOutgoing)
    }
}

/// An audio attachment with no payload to play yet — one still downloading, or one still on its
/// way out.
///
/// It stands in for `MessageAudioAttachmentPlayer` at exactly the same size, which is the whole
/// point: the spinner sits in the well the play button lands in, so the row swaps a glyph rather
/// than reflowing when the payload arrives. A download defaults to flat fallback bars and a `--:--`
/// duration because neither the real waveform nor the real duration is known before it lands — the
/// mac's imeta reference carries only `dim` and `thumbhash`. A send passes both in: the sender
/// recorded the audio, so this client already knows them.
///
/// Audio deliberately does not fall back to `MessageAttachmentStatusRow`: that row leads with the
/// file name and the raw media type, which is the wrong thing to show for a voice message and
/// reflows the bubble once playback is ready.
struct MessageAudioAttachmentPlaceholder: View {
    let isOutgoing: Bool
    let accessibilityLabel: String
    var bars: [ComposerAudioWaveformBar] = ComposerAudioWaveformPresentation.fallbackPlaybackBars
    var showsProgress = true
    var durationLabel: String = MediaDurationLabel.placeholder
    /// `nil` while the payload is still in flight; set once it has failed and can be retried.
    var retryAction: (() -> Void)?
    /// What the retry control's tooltip says. A download is retried; a send that never left is not.
    var retryHelp: String = L10n.string("Retry download")

    var body: some View {
        MessageAudioRow(
            bars: bars,
            progress: 0,
            durationLabel: durationLabel,
            isOutgoing: isOutgoing,
            control: {
                if let retryAction {
                    Button(action: retryAction) {
                        Image(systemName: "arrow.clockwise")
                            .font(.subheadline.weight(.bold))
                            .audioRowControlChrome(isOutgoing: isOutgoing)
                    }
                    .buttonStyle(.plain)
                    .pointerStyle(.link)
                    .help(retryHelp)
                } else if showsProgress {
                    ProgressView()
                        .controlSize(.small)
                        .tint(AttachmentRowPalette.content(isOutgoing: isOutgoing))
                        .audioRowControlChrome(isOutgoing: isOutgoing)
                } else {
                    Image(systemName: "waveform")
                        .audioRowControlChrome(isOutgoing: isOutgoing)
                }
            },
            // Inert until the payload arrives: there is no player to set a rate on yet, and the
            // badge is here so the finished download does not reflow the row around it.
            speedControl: {
                MessageAudioSpeedBadge(speed: .initial, isOutgoing: isOutgoing)
            }
        )
        .accessibilityElement(children: .combine)
        .accessibilityLabel(accessibilityLabel)
    }
}

struct PreparedMessageAudioPlayer: @unchecked Sendable {
    let player: AVAudioPlayer
}

@MainActor
final class MessageAudioPlayerDelegate: NSObject, AVAudioPlayerDelegate {
    var onDidFinishPlaying: (() -> Void)?

    func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
        player.currentTime = 0
        onDidFinishPlaying?()
    }
}

struct MessageAudioAttachmentPlayer: View {
    let download: MessageMediaDownload
    let isOutgoing: Bool
    @Environment(\.locale) private var locale
    @State private var player: AVAudioPlayer?
    @State private var isPlaying = false
    @State private var playbackPreparationID: UUID?
    @State private var playbackProgress: CGFloat = 0
    @State private var metadata: MediaWaveformAnalyzer.Metadata?
    @State private var metadataPayloadID: String?
    @State private var waveformBars = ComposerAudioWaveformPresentation.fallbackPlaybackBars
    @State private var playbackMonitor: Task<Void, Never>?
    @State private var audioPlayerDelegate = MessageAudioPlayerDelegate()
    /// Per-row, like the iOS client's bubble: the speed a listener picked for one voice note is
    /// their reading of that note, not a preference to carry across the transcript.
    @State private var speed = AudioPlaybackSpeed.initial

    private var isPreparingPlayback: Bool {
        playbackPreparationID != nil
    }

    var body: some View {
        MessageAudioRow(
            bars: visibleWaveformBars,
            progress: playbackProgress,
            durationLabel: durationLabel,
            isOutgoing: isOutgoing,
            control: {
                Button {
                    Task { await togglePlayback() }
                } label: {
                    Image(systemName: isPlaying || isPreparingPlayback ? "stop.fill" : "play.fill")
                        .font(.subheadline.weight(.bold))
                        .audioRowControlChrome(isOutgoing: isOutgoing)
                }
                .buttonStyle(.plain)
                .pointerStyle(.link)
                .help(isPlaying || isPreparingPlayback ? L10n.string("Stop") : L10n.string("Play"))
            },
            speedControl: {
                Button(action: cycleSpeed) {
                    MessageAudioSpeedBadge(speed: speed, isOutgoing: isOutgoing)
                }
                .buttonStyle(.plain)
                .pointerStyle(.link)
                .help(L10n.string("Playback speed"))
                .accessibilityLabel(L10n.string("Playback speed"))
                .accessibilityValue(speed.label(locale: locale))
            }
        )
        // Transcript rows are intentionally eager, so scrolling this tile out of the viewport
        // does not trigger onDisappear. Stop playback here as well so the AVAudioPlayer and
        // progress monitor do not keep running offscreen.
        .onTranscriptVisibilityChange(threshold: 0.01) { isVisible in
            guard !isVisible else { return }
            stopPlayback()
        }
        .onDisappear {
            stopPlayback()
        }
        // The prepared `AVAudioPlayer` is built from a specific payload's bytes; if this
        // view's identity outlives a change of `download.payload.id` (e.g. an edited or
        // progressively updated attachment), drop the stale player so `startPlayback`
        // rebuilds it for the new payload instead of replaying the previous one. See #339.
        .onChange(of: download.payload.id) { _, _ in
            stopPlayback()
            player = nil
        }
        .task(id: download.payload.id) {
            let payloadID = download.payload.id
            if metadataPayloadID != payloadID {
                metadata = nil
                waveformBars = ComposerAudioWaveformPresentation.fallbackPlaybackBars
            }
            let loaded = await MessageAudioMetadataCache.shared.metadata(for: download)
            let loadedWaveformBars = ComposerAudioWaveformPresentation.bars(for: loaded.samples)
            guard !Task.isCancelled else { return }
            metadata = loaded
            metadataPayloadID = payloadID
            waveformBars = loadedWaveformBars
        }
    }

    private var visibleMetadata: MediaWaveformAnalyzer.Metadata? {
        metadataPayloadID == download.payload.id ? metadata : nil
    }

    private var visibleWaveformBars: [ComposerAudioWaveformBar] {
        ComposerAudioWaveformPresentation.visiblePlaybackBars(
            loadedBars: waveformBars,
            metadataPayloadID: metadataPayloadID,
            currentPayloadID: download.payload.id
        )
    }

    private var durationLabel: String {
        if let durationSeconds = visibleMetadata?.durationSeconds {
            return MediaDurationLabel.string(for: durationSeconds)
        }
        return download.sizeLabel
    }

    private func togglePlayback() async {
        if isPlaying || isPreparingPlayback {
            stopPlayback()
        } else {
            await startPlayback()
        }
    }

    private func startPlayback() async {
        var preparationID: UUID?
        do {
            if player == nil {
                let data = download.payload.data
                let nextPreparationID = UUID()
                preparationID = nextPreparationID
                playbackPreparationID = nextPreparationID
                let preparedPlayer = try await Task.detached(priority: .userInitiated) {
                    let audioPlayer = try AVAudioPlayer(data: data)
                    // `rate` is only honoured when rate control is armed before the player
                    // prepares its buffers, so the speed badge has to be enabled here — doing it
                    // on the first click of the badge is too late and leaves playback at 1x.
                    audioPlayer.enableRate = true
                    audioPlayer.prepareToPlay()
                    return PreparedMessageAudioPlayer(player: audioPlayer)
                }.value.player
                guard playbackPreparationID == nextPreparationID else { return }
                playbackPreparationID = nil
                player = preparedPlayer
                preparedPlayer.delegate = audioPlayerDelegate
            }
            audioPlayerDelegate.onDidFinishPlaying = handlePlaybackFinished
            applyPlaybackSpeed()
            player?.play()
            applyPlaybackSpeed()
            isPlaying = true
            updatePlaybackProgress()
            monitorPlaybackProgress()
        } catch {
            if preparationID == nil || playbackPreparationID == preparationID {
                playbackPreparationID = nil
                isPlaying = false
            }
        }
    }

    /// Advance the badge one step, wrapping 2x back to 1x, and make the new rate audible at once.
    ///
    /// Nothing is loaded on the first click of a row that has never played, and that is fine: the
    /// selection is remembered in `speed` and `startPlayback` applies it to the player it prepares.
    private func cycleSpeed() {
        speed = speed.next
        applyPlaybackSpeed()
        guard isPlaying else { return }
        // A rate assigned to an already-playing `AVAudioPlayer` does not always take until the
        // player is told to play again, and `play()` in turn can reset the rate to 1 — so the new
        // speed is applied on both sides of the call. Without this the change is inaudible until
        // the listener stops and restarts the note.
        player?.play()
        applyPlaybackSpeed()
    }

    private func applyPlaybackSpeed() {
        player?.rate = speed.rate
    }

    private func stopPlayback() {
        playbackPreparationID = nil
        audioPlayerDelegate.onDidFinishPlaying = nil
        player?.stop()
        player?.currentTime = 0
        finishPlayback()
    }

    private func handlePlaybackFinished() {
        finishPlayback()
    }

    private func finishPlayback() {
        playbackMonitor?.cancel()
        playbackMonitor = nil
        isPlaying = false
        playbackProgress = 0
    }

    private func monitorPlaybackProgress() {
        playbackMonitor?.cancel()
        playbackMonitor = Task { @MainActor in
            while !Task.isCancelled, isPlaying {
                updatePlaybackProgress()
                try? await Task.sleep(nanoseconds: 200_000_000)
            }
        }
    }

    private func updatePlaybackProgress() {
        guard let player, player.duration > 0 else {
            playbackProgress = 0
            return
        }
        playbackProgress = min(1, max(0, CGFloat(player.currentTime / player.duration)))
    }
}

/// A passive first frame for both playable tiles and gallery overflow tiles.
private struct MessageVideoPoster: View {
    @Environment(\.displayScale) private var displayScale
    let download: MessageMediaDownload
    let attachment: MessageMediaAttachment
    let size: CGSize

    @State private var frame: NSImage?
    @State private var isVisible = false

    var body: some View {
        Group {
            if let frame {
                Image(nsImage: frame)
                    .resizable()
                    .scaledToFill()
                    .frame(width: size.width, height: size.height)
                    .clipped()
            } else {
                WNColor.overlayTertiary
            }
        }
        .accessibilityHidden(true)
        .onTranscriptVisibilityChange { isVisible = $0 }
        .task(id: isVisible) { await loadPoster() }
    }

    /// Reads the first frame from a scratch copy of the video made for it alone, deleted as soon
    /// as the frame is read (or the read is cancelled), so the poster leaves no plaintext behind.
    private func loadPoster() async {
        guard isVisible, frame == nil else { return }
        guard let url = await MessageMediaPlaybackFileStore.fileURL(attachment: attachment, download: download)
        else { return }
        defer { MessageMediaPlaybackFileStore.remove(at: url) }
        guard !Task.isCancelled else { return }
        let maxPixelSize = max(size.width, size.height) * max(1, displayScale) * mediaThumbnailOversample
        let frame = await RetainedVideoPoster.firstFrame(of: url, maxPixelSize: maxPixelSize)
        guard !Task.isCancelled else { return }
        self.frame = frame
    }
}

#Preview("Video poster before a frame is available") {
    let attachment = MessageMediaAttachment(
        id: "preview",
        reference: MediaAttachmentReferenceFfi(
            locators: [], ciphertextSha256: "", plaintextSha256: "", nonceHex: "", fileName: "clip.mp4",
            mediaType: "video/mp4", version: .v2, sourceEpoch: 0, dim: nil, thumbhash: nil))
    MessageVideoPoster(
        download: MessageMediaDownload(data: Data(), fileName: "clip.mp4", mediaType: "video/mp4", sizeBytes: 0),
        attachment: attachment, size: CGSize(width: 180, height: 112)
    )
    .frame(width: 180, height: 112)
}

struct MessageVideoAttachmentPlayer: View {
    let download: MessageMediaDownload
    let attachment: MessageMediaAttachment
    let isOutgoing: Bool
    let size: CGSize
    /// Opens the video in the full-window viewer. Nil draws no Full Screen button.
    var onOpenViewer: ((AVPlayer?) -> Void)? = nil

    @State private var player: AVPlayer?
    @State private var playbackURL: URL?
    @State private var isLoading = false
    @State private var didFail = false
    @State private var playbackPreparationID: UUID?
    @State private var playbackTask: Task<Void, Never>?
    @State private var endOfPlaybackObserver: NSObjectProtocol?
    @State private var isHovering = false

    private var isPreparingPlayback: Bool {
        playbackPreparationID != nil
    }

    var body: some View {
        ZStack {
            // Keep the first frame mounted while AVKit is playing. Scrolling the player off and
            // back on screen can then restore the poster without reading the video a second time.
            MessageVideoPoster(download: download, attachment: attachment, size: size)
                .id(download.payload.id)
            if let player {
                VideoPlayer(player: player)
                    .frame(width: size.width, height: size.height)
                    .background(WNColor.shadow)
                VideoHoverPlayPauseButton(player: player, isHovering: isHovering)
            } else {
                Button(action: activatePlayback) {
                    playbackPlaceholder
                }
                .buttonStyle(.plain)
                .pointerStyle(.link)
                .accessibilityLabel(
                    MessageVideoAttachmentPlayerAccessibility.label(
                        isPreparingPlayback: isPreparingPlayback,
                        didFail: didFail
                    )
                )
            }
        }
        .frame(width: size.width, height: size.height)
        // Top-right, opposite where AVKit's own buttons start, and shown with them on hover.
        .overlay(alignment: .topTrailing) {
            if let onOpenViewer {
                MessageVideoFullScreenButton {
                    onOpenViewer(player)
                }
                .padding(8)
                .opacity(isHovering ? 1 : 0)
                .allowsHitTesting(isHovering)
                .animation(.easeOut(duration: 0.12), value: isHovering)
            }
        }
        .contentShape(Rectangle())
        .onHover { isHovering = $0 }
        // Transcript rows are intentionally eager, so scrolling this tile out of the viewport
        // does not trigger onDisappear. Tear down here as well to release the player and delete
        // its decrypted playback scratch file as soon as the tile is no longer visible.
        .onTranscriptVisibilityChange(threshold: 0.01) { isVisible in
            guard !isVisible else { return }
            tearDownPlayback()
        }
        .onDisappear {
            tearDownPlayback()
        }
        // If this view's identity outlives a change of the attachment it renders (e.g. a
        // media grid slot flips to a different attachment, or the download's decrypted
        // payload changes), tear the player down so playback and the scratch-file cleanup
        // can never target the previous attachment's `playbackURL`. See #339.
        .onChange(of: attachment.id) { _, _ in
            resetForAttachmentChange()
        }
        .onChange(of: download.payload.id) { _, _ in
            resetForAttachmentChange()
        }
    }

    // Chrome that sits over a video frame, so it follows the other clients' media pairing rather
    // than the app surface's: the first frame where it has been read, else `overlayTertiary` for
    // the scrim (black at 50% in both appearances, since a video frame is not light or dark in a
    // way the palette can know), and `fillContentQuaternary` for everything drawn on it.
    private var playbackPlaceholder: some View {
        ZStack {
            VideoPlaybackDisc(systemName: didFail ? "arrow.clockwise" : "play.fill")

            if isLoading {
                ProgressView()
                    .controlSize(.small)
                    .tint(WNColor.fillContentQuaternary)
                    .frame(width: 42, height: 42)
                    .background(WNColor.overlayTertiary, in: Circle())
            }
        }
        .frame(width: size.width, height: size.height)
        .contentShape(Rectangle())
    }

    private func activatePlayback() {
        if isPreparingPlayback {
            tearDownPlayback()
        } else {
            playbackTask?.cancel()
            playbackTask = Task { await togglePlayback() }
        }
    }

    private func tearDownPlayback() {
        playbackTask?.cancel()
        playbackTask = nil
        stopPlayback()
    }

    private func resetForAttachmentChange() {
        didFail = false
        tearDownPlayback()
    }

    @MainActor
    private func togglePlayback() async {
        guard !Task.isCancelled else { return }

        if isPreparingPlayback {
            stopPlayback()
            return
        }

        await startPlayback()
    }

    @MainActor
    private func startPlayback() async {
        guard !Task.isCancelled else { return }

        let nextPreparationID = UUID()
        playbackPreparationID = nextPreparationID
        isLoading = true
        didFail = false
        defer {
            if playbackPreparationID == nextPreparationID {
                playbackPreparationID = nil
                isLoading = false
            }
        }

        let resolvedURL: URL?
        if let playbackURL {
            resolvedURL = playbackURL
        } else {
            resolvedURL = await MessageMediaPlaybackFileStore.fileURL(
                attachment: attachment,
                download: download
            )
        }
        guard playbackPreparationID == nextPreparationID, !Task.isCancelled else {
            // Preparation was superseded or cancelled after `fileURL` materialized a fresh
            // decrypted scratch file. `playbackURL` is still unset on this path, so the
            // teardown paths can't reclaim it — delete it here to avoid leaking plaintext.
            if let resolvedURL, resolvedURL != playbackURL {
                MessageMediaPlaybackFileStore.remove(at: resolvedURL)
            }
            return
        }
        guard let url = resolvedURL else {
            didFail = true
            return
        }
        playbackURL = url
        let next = AVPlayer.attachmentPlayer(url: url)
        player = next
        observeEndOfPlayback(for: next)
        next.play()
    }

    /// Seeks the playhead back to the start when the item plays to completion so the next tap
    /// restarts playback instead of no-op-ing on the final frame. Mirrors the audio replay fix
    /// (#118) for the separate `AVPlayer` video code path.
    private func observeEndOfPlayback(for player: AVPlayer) {
        removeEndOfPlaybackObserver()
        endOfPlaybackObserver = NotificationCenter.default.addObserver(
            forName: AVPlayerItem.didPlayToEndTimeNotification,
            object: player.currentItem,
            queue: .main
        ) { _ in
            player.seek(to: .zero)
        }
    }

    private func removeEndOfPlaybackObserver() {
        if let endOfPlaybackObserver {
            NotificationCenter.default.removeObserver(endOfPlaybackObserver)
            self.endOfPlaybackObserver = nil
        }
    }

    /// Cancels in-flight preparation, releases the player, and deletes the decrypted scratch
    /// file. Ordered so `AVPlayer` no longer references the file before it is removed.
    private func stopPlayback() {
        playbackPreparationID = nil
        isLoading = false
        removeEndOfPlaybackObserver()
        player?.pause()
        player = nil
        if let url = playbackURL {
            MessageMediaPlaybackFileStore.remove(at: url)
            playbackURL = nil
        }
    }
}

/// A bubble video's Full Screen button: opens the video in the full-window viewer, not the
/// window's native full screen. A small dark glass disc like AVKit's own inline buttons.
struct MessageVideoFullScreenButton: View {
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: "arrow.up.left.and.arrow.down.right")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(WNColor.fillContentQuaternary)
                .frame(width: 28, height: 28)
                .contentShape(Circle())
                .wnFloatingGlass(in: Circle(), interactive: true)
        }
        .buttonStyle(.plain)
        .environment(\.colorScheme, .dark)
        .help(L10n.string("Full Screen"))
        .accessibilityLabel(L10n.string("Full Screen"))
    }
}

#Preview("Video Full Screen button") {
    MessageVideoFullScreenButton {}
        .padding(24)
        .background(Color.gray)
}

enum MessageMediaPlaybackFileStore {
    /// Materializes decrypted attachment plaintext into the sandboxed playback scratch
    /// directory. Callers own the returned URL and must delete it via `remove(at:)` once
    /// the consuming action (open/playback) finishes.
    @MainActor
    static func fileURL(attachment: MessageMediaAttachment, download: MessageMediaDownload) async -> URL? {
        await materialize(attachment: attachment, download: download, forHandoff: false)
    }

    /// Like `fileURL`, but for a file handed to another app: it lives in its own directory,
    /// which the caller deletes with `MediaPlaybackTempStore.removeHandoff(at:)`.
    @MainActor
    static func handoffFileURL(attachment: MessageMediaAttachment, download: MessageMediaDownload) async -> URL? {
        await materialize(attachment: attachment, download: download, forHandoff: true)
    }

    @MainActor
    private static func materialize(
        attachment: MessageMediaAttachment,
        download: MessageMediaDownload,
        forHandoff: Bool
    ) async -> URL? {
        let resolvedFileName = download.fileName.nilIfBlank ?? attachment.fileName
        let resolvedMediaType = download.mediaType.nilIfBlank ?? attachment.mediaType
        let attachmentID = attachment.id
        let data = download.payload.data

        return await Task.detached(priority: .utility) {
            do {
                let directory = try MediaPlaybackTempStore.directoryURL()
                if forHandoff {
                    return try MediaPlaybackTempStore.materializeHandoff(
                        data: data,
                        id: attachmentID,
                        mediaType: resolvedMediaType,
                        fileName: resolvedFileName,
                        directory: directory
                    )
                }
                return try MediaPlaybackTempStore.materialize(
                    data: data,
                    id: attachmentID,
                    mediaType: resolvedMediaType,
                    fileName: resolvedFileName,
                    directory: directory
                )
            } catch {
                return nil
            }
        }.value
    }

    static func remove(at url: URL) {
        MediaPlaybackTempStore.remove(at: url)
    }
}

struct MessageImageGalleryOverlay: View {
    @Environment(WorkspaceState.self) private var workspace
    let presentation: MessageImageGalleryPresentation
    let onClose: () -> Void
    @State private var selectedIndex: Int
    @State private var zoom = ImageZoomState()

    init(presentation: MessageImageGalleryPresentation, onClose: @escaping () -> Void) {
        self.presentation = presentation
        self.onClose = onClose
        _selectedIndex = State(initialValue: presentation.initialIndex)
    }

    private var selectedAttachment: MessageMediaAttachment {
        presentation.imageAttachments[min(max(0, selectedIndex), presentation.imageAttachments.count - 1)]
    }

    private var canNavigate: Bool {
        presentation.imageAttachments.count > 1
    }

    var body: some View {
        // Re-resolve the selected attachment's ignored state store after a manual cache clear.
        let _ = workspace.mediaCacheGeneration
        GeometryReader { geometry in
            ZStack {
                // The full-bleed viewer backdrop. `shadow` is the palette's black — the only pure
                // black it defines, and black in both appearances — held at viewer strength rather
                // than `overlayTertiary`'s 50%, which would leave the transcript legible behind the
                // photo.
                WNColor.shadow.opacity(0.92)
                    .onTapGesture(perform: onClose)

                imageContent
                    .frame(
                        maxWidth: max(1, geometry.size.width - 104),
                        maxHeight: max(1, geometry.size.height - 120)
                    )

                VStack {
                    HStack(spacing: 12) {
                        Text(selectedAttachment.fileName)
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(WNColor.fillContentQuaternary)
                            .lineLimit(1)

                        Spacer()

                        if canNavigate {
                            Text(verbatim: "\(selectedIndex + 1) / \(presentation.imageAttachments.count)")
                                .font(.caption.weight(.semibold).monospacedDigit())
                                .foregroundStyle(WNColor.fillContentQuaternary.opacity(0.72))
                        }

                        // Downloads the photo on screen, not the whole message: the bubble's own
                        // action is the one that takes every attachment.
                        if let download = MessageMediaDownloadAction(
                            message: presentation.message,
                            attachments: [selectedAttachment],
                            workspace: workspace
                        ) {
                            Button(action: download.perform) {
                                Group {
                                    if download.isInFlight {
                                        ProgressView()
                                            .controlSize(.small)
                                            .tint(WNColor.fillContentQuaternary)
                                    } else {
                                        Image(systemName: "square.and.arrow.down")
                                            .font(.body.weight(.semibold))
                                    }
                                }
                                .frame(width: 34, height: 34)
                                .background(
                                    WNColor.fillContentQuaternary.opacity(0.14), in: Circle())
                            }
                            .buttonStyle(.plain)
                            .foregroundStyle(WNColor.fillContentQuaternary)
                            .disabled(download.isInFlight)
                            .help(download.title)
                            .accessibilityLabel(download.title)
                        }

                        Button(action: onClose) {
                            Image(systemName: "xmark")
                                .font(.body.weight(.semibold))
                                .frame(width: 34, height: 34)
                                .background(
                                    WNColor.fillContentQuaternary.opacity(0.14), in: Circle())
                        }
                        .buttonStyle(.plain)
                        .foregroundStyle(WNColor.fillContentQuaternary)
                        .help(L10n.string("Close"))
                        .accessibilityLabel(L10n.string("Close"))
                    }
                    .padding(.horizontal, 22)
                    .padding(.top, 18)

                    Spacer()
                }

                if canNavigate {
                    HStack {
                        navigationButton(
                            systemName: "chevron.left",
                            accessibilityLabel: L10n.string("Previous image"),
                            isEnabled: selectedIndex > 0 && !zoom.isZoomed
                        ) {
                            selectedIndex = max(0, selectedIndex - 1)
                        }
                        .keyboardShortcut(.leftArrow, modifiers: [])

                        Spacer()

                        navigationButton(
                            systemName: "chevron.right",
                            accessibilityLabel: L10n.string("Next image"),
                            isEnabled: selectedIndex < presentation.imageAttachments.count - 1
                                && !zoom.isZoomed
                        ) {
                            selectedIndex = min(presentation.imageAttachments.count - 1, selectedIndex + 1)
                        }
                        .keyboardShortcut(.rightArrow, modifiers: [])
                    }
                    .padding(.horizontal, 22)
                }
            }
        }
        .onExitCommand(perform: onClose)
        // Paging out of a magnified photo would drop the next one in at someone else's
        // zoom, so each image starts fitted. Flutter suppresses paging entirely while
        // zoomed; the chevrons above disable for the same reason.
        .onChange(of: selectedIndex) { zoom.reset() }
    }

    @ViewBuilder
    private var imageContent: some View {
        MessageImageGalleryContent(
            downloadState: workspace.mediaDownloadStateStore(for: presentation.message, attachment: selectedAttachment),
            message: presentation.message,
            attachment: selectedAttachment,
            zoom: $zoom
        )
    }

    private func navigationButton(
        systemName: String,
        accessibilityLabel: String,
        isEnabled: Bool,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Image(systemName: systemName)
                .font(.title.weight(.semibold))
                .frame(width: 54, height: 54)
                .background(
                    WNColor.fillContentQuaternary.opacity(isEnabled ? 0.16 : 0.06), in: Circle())
        }
        .buttonStyle(.plain)
        .foregroundStyle(WNColor.fillContentQuaternary.opacity(isEnabled ? 0.96 : 0.28))
        .disabled(!isEnabled)
        .help(accessibilityLabel)
        .accessibilityLabel(accessibilityLabel)
    }
}

struct MessageImageGalleryContent: View {
    @Environment(WorkspaceState.self) private var workspace
    let downloadState: MediaDownloadStateStore
    let message: MessageItem
    let attachment: MessageMediaAttachment
    @Binding var zoom: ImageZoomState

    var body: some View {
        Group {
            switch downloadState.state {
            case .idle, .loading:
                ProgressView()
                    .controlSize(.regular)
                    .tint(WNColor.fillContentQuaternary)
            case .failed:
                VStack(spacing: 10) {
                    Image(systemName: "exclamationmark.triangle")
                        .font(.title3)
                    Text(L10n.string("Image unavailable"))
                        .font(.subheadline.weight(.semibold))
                    Button {
                        Task { await workspace.loadMediaAttachment(attachment, for: message) }
                    } label: {
                        Label(L10n.string("Retry"), systemImage: "arrow.clockwise")
                    }
                    .wnSecondaryButtonStyle()
                }
                .foregroundStyle(WNColor.fillContentQuaternary)
            case .loaded(let download):
                DownsampledMessageGalleryImage(download: download, attachment: attachment, zoom: $zoom)
            }
        }
        .autoDownloadMediaAttachment(
            downloadState,
            attachment: attachment,
            message: message,
            requiresScrollVisibility: false
        )
    }
}

struct DownsampledMessageGalleryImage: View {
    let download: MessageMediaDownload
    let attachment: MessageMediaAttachment
    @Binding var zoom: ImageZoomState

    var body: some View {
        ZoomableMediaImage(
            payload: download.payload,
            zoom: $zoom,
            accessibilityLabel: attachment.fileName
        ) {
            Text(L10n.string("Image unavailable"))
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(WNColor.fillContentQuaternary)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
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

struct MessageInlineActions: View {
    @Environment(WorkspaceState.self) private var workspace
    @Environment(\.composerFocusRequester) private var composerFocusRequester
    /// Owned by the bubble, so an open popover outlives this strip being rebuilt. See
    /// `MessageInlineActionPresentation`.
    @Binding var presentation: MessageInlineActionPresentation
    let message: MessageItem
    /// Receives the picked emoji; the bubble decides whether it reacts, retracts or confirms.
    let onReactionPick: (String) -> Void
    let moderation: MessageModerationActions
    var discardFailedSend: (() -> Void)?
    var customEmoji: CustomEmojiPickerContent?
    /// The room beside the message is too narrow for every control: Download moves into More.
    var foldsDownloadIntoMenu = false
    /// A send nobody received: the strip shows Retry alone, or nothing when the core cannot
    /// re-drive it (the menu still offers Copy Text and Remove).
    var isUndeliveredSend = false
    var onRetry: (() -> Void)?

    static let spacing: CGFloat = 4

    /// The strip's width with `controlCount` controls.
    static func width(controlCount: Int) -> CGFloat {
        CGFloat(controlCount) * MessageInlineActionIcon.size + CGFloat(max(0, controlCount - 1)) * spacing
    }

    var body: some View {
        let download = MessageMediaDownloadAction(message: message, workspace: workspace)
        HStack(spacing: Self.spacing) {
            if isUndeliveredSend {
                if let onRetry {
                    Button(action: onRetry) {
                        MessageInlineActionIcon(systemName: "arrow.clockwise", label: L10n.string("Retry"))
                    }
                    .buttonStyle(.plain)
                    .help(L10n.string("Retry"))
                }
                // The menu's own Remove (or Delete…, which confirms first) one click away, so a send
                // nobody received can be cleared from the row itself.
                if let removal = MessageRowAction.all(
                    for: message, workspace: workspace, moderation: moderation, discardFailedSend: discardFailedSend
                ).first(where: { $0.kind == .delete }) {
                    Button(action: removal.run) {
                        MessageInlineActionIcon(systemName: "trash", label: removal.title)
                    }
                    .buttonStyle(.plain)
                    .help(removal.title)
                }
            } else {
                if message.canReact {
                    Button {
                        presentation.setPresented(true, .reactionPicker, for: message.id)
                    } label: {
                        MessageInlineActionIcon(systemName: "face.smiling", label: L10n.string("React"))
                    }
                    .buttonStyle(.plain)
                    // Sideways into the open transcript, as the full picker opens: past a received
                    // message's trailing edge, a sent one's leading edge. Above, it would cover the
                    // previous message and this one's sender name. AppKit moves it to another edge
                    // only when that side lacks the room.
                    .popover(
                        isPresented: isPresented(.reactionPicker),
                        arrowEdge: message.isOutgoing ? .leading : .trailing
                    ) {
                        MessageEmojiPickerPopover(
                            selectedEmojis: MessageReactionPick.selectedEmojis(in: message.reactions),
                            customEmoji: customEmoji,
                            onMoreEmoji: {
                                $presentation.handOffToFullEmojiPicker(from: .reactionPicker, for: message.id)
                            }
                        ) { [message] emoji in
                            // Only the message that opened the picker takes its pick.
                            guard presentation.acceptsReactionPick(for: message.id) else { return }
                            presentation.setPresented(false, .reactionPicker, for: message.id)
                            onReactionPick(emoji)
                        }
                    }
                    .help(L10n.string("React"))
                }

                if message.canReply {
                    Button {
                        workspace.startReply(to: message)
                        composerFocusRequester.request()
                    } label: {
                        MessageInlineActionIcon(systemName: "arrowshape.turn.up.left", label: L10n.string("Reply"))
                    }
                    .buttonStyle(.plain)
                    .help(L10n.string("Reply"))
                }

                // Sits beside the overflow control rather than inside it: with media on the message
                // this is the action people reach for, and burying it one popover deep is the same
                // mistake the retry affordance made.
                if let download, !foldsDownloadIntoMenu {
                    MessageInlineDownloadButton(download: download)
                }

                if message.supportsChatActions {
                    // A native menu, so the actions read, group and take the keyboard as the
                    // right-click menu does (M-30).
                    Menu {
                        MessageOverflowMenuItems(
                            message: message,
                            moderation: moderation,
                            discardFailedSend: discardFailedSend,
                            download: foldsDownloadIntoMenu ? download : nil
                        )
                    } label: {
                        MessageInlineActionIcon(systemName: "ellipsis", label: L10n.string("More"))
                    }
                    .menuStyle(.button)
                    .buttonStyle(.plain)
                    .menuIndicator(.hidden)
                    .fixedSize()
                    .help(L10n.string("More"))
                }
            }
        }
        .fixedSize(horizontal: true, vertical: true)
        // The strip can overhang a short bubble's row; pointing at that part keeps it up too.
        .onHover { presentation.isHoveringStrip = $0 }
        // Only the hover flag: an open popover belongs to the bubble and survives the strip.
        .onDisappear { presentation.isHoveringStrip = false }
    }

    /// A popover's `isPresented`, read from and written to the bubble's presentation for this
    /// message only.
    private func isPresented(_ popover: MessageInlineActionPresentation.Popover) -> Binding<Bool> {
        let presentation = $presentation
        let messageID = message.id
        return Binding(
            get: { presentation.wrappedValue.isPresented(popover, for: messageID) },
            set: { presentation.wrappedValue.setPresented($0, popover, for: messageID) }
        )
    }
}

struct MessageInlineActionIcon: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isHovering = false
    let systemName: String
    let label: String

    /// About a one-line bubble's height, so the strip centres on it (M-198); the reaction bar's More
    /// circle is the same size.
    static let size: CGFloat = 32

    var body: some View {
        Image(systemName: systemName)
            .font(.title3)
            .symbolRenderingMode(.monochrome)
            .foregroundStyle(
                isHovering ? WNColor.textPrimary : WNColor.messageReceivedSecondaryContent
            )
            // The disc is the whole target, so the strip sits tight against the bubble and centres
            // on a single-line one.
            .frame(width: Self.size, height: Self.size)
            .background {
                Circle()
                    .fill(isHovering ? WNColor.fillTertiaryHover : WNColor.fillTertiary)
            }
            .contentShape(Circle())
            .accessibilityLabel(label)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.08), value: isHovering)
            .onHover { isHovering = $0 }
    }
}

/// The hover strip's Download, which reports in place (E06): a spinner while the files are
/// fetched and written, then a checkmark — or a cross when any failed — for two seconds before it
/// is Download again. There is no notice elsewhere, so this is the whole of the feedback; once the
/// pointer leaves the row the strip goes, and with it any outcome still showing.
struct MessageInlineDownloadButton: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let download: MessageMediaDownloadAction
    /// The finished gesture's outcome while it shows: true saved, false failed.
    @State private var outcome: Bool?
    @State private var isRunning = false
    @State private var feedbackTask: Task<Void, Never>?

    static let outcomeDuration: Duration = .seconds(2)

    var body: some View {
        let inFlight = isRunning || download.isInFlight
        Button(action: start) {
            Group {
                if inFlight {
                    ProgressView()
                        .controlSize(.small)
                        .frame(width: MessageInlineActionIcon.size, height: MessageInlineActionIcon.size)
                        .background(Circle().fill(WNColor.fillTertiary))
                        .accessibilityLabel(L10n.string("Downloading…"))
                } else {
                    // One icon whose symbol changes, so it keeps its hover fill and the symbol
                    // morphs rather than a new disc replacing the old.
                    MessageInlineActionIcon(systemName: symbolName, label: label)
                        .contentTransition(.symbolEffect(.replace))
                }
            }
            .animation(reduceMotion ? nil : .easeOut(duration: 0.15), value: inFlight)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.15), value: outcome)
        }
        .buttonStyle(.plain)
        // A checkmark is a report, not a second Download: clicking it would save another copy.
        .disabled(inFlight || outcome == true)
        .help(label)
        // Only the feedback timer: the save itself runs to the end even when the strip goes.
        .onDisappear {
            feedbackTask?.cancel()
            outcome = nil
        }
    }

    private var symbolName: String {
        switch outcome {
        case true?: "checkmark"
        case false?: "xmark"
        case nil: "square.and.arrow.down"
        }
    }

    private var label: String {
        outcome == false ? L10n.string("Couldn't download") : download.title
    }

    private func start() {
        feedbackTask?.cancel()
        outcome = nil
        isRunning = true
        // Unstructured and never cancelled: leaving the row, or moving to a Save panel, takes the
        // strip away, and that must not abandon a download the user started.
        let save = Task { @MainActor [run = download.run] in await run() }
        feedbackTask = Task { @MainActor in
            let result = await save.value
            isRunning = false
            guard let result, !Task.isCancelled else { return }
            outcome = result
            try? await Task.sleep(for: Self.outcomeDuration)
            guard !Task.isCancelled else { return }
            outcome = nil
        }
    }
}

/// The quick reactions, with the ones the viewing account already holds marked as selected.
/// Picking a selected emoji takes the reaction back (`MessageReactionPick`), so the mark is also
/// what tells the user a second click removes it.
struct QuickReactionButtons<Label: View>: View {
    enum Presentation {
        /// Plain buttons the caller styles; the label draws the selection.
        case palette
        /// Native menu items: a selected emoji carries the menu's own checkmark.
        case menu
    }

    let emojis: [String]
    let selectedEmojis: Set<String>
    let presentation: Presentation
    let onPick: (String) -> Void
    let label: (_ emoji: String, _ isSelected: Bool) -> Label

    init(
        emojis: [String],
        selectedEmojis: Set<String>,
        presentation: Presentation = .palette,
        onPick: @escaping (String) -> Void,
        @ViewBuilder label: @escaping (_ emoji: String, _ isSelected: Bool) -> Label
    ) {
        self.emojis = emojis
        self.selectedEmojis = selectedEmojis
        self.presentation = presentation
        self.onPick = onPick
        self.label = label
    }

    var body: some View {
        ForEach(emojis, id: \.self) { emoji in
            let isSelected = selectedEmojis.contains(emoji)
            Group {
                switch presentation {
                case .palette:
                    Button {
                        onPick(emoji)
                    } label: {
                        label(emoji, isSelected)
                    }
                case .menu:
                    Toggle(
                        isOn: Binding(get: { isSelected }, set: { _ in onPick(emoji) })
                    ) {
                        label(emoji, isSelected)
                    }
                }
            }
            // A selected emoji's control takes the reaction back, so it says so before activation.
            .accessibilityLabel(
                String(
                    format: isSelected ? L10n.string("Remove %@ reaction") : L10n.string("React with %@"),
                    emoji
                )
            )
            .accessibilityAddTraits(isSelected ? .isSelected : [])
        }
    }
}

extension MessageReactionPick {
    /// Sends the pick: a new reaction, or the retraction of one the account already holds.
    @MainActor
    func perform(on message: MessageItem, in workspace: WorkspaceState) async {
        switch self {
        case .add(let emoji):
            await workspace.react(to: message, emoji: emoji)
        case .remove(let reaction):
            await workspace.removeReaction(reaction, from: message)
        }
    }
}

struct MessageEmojiPickerPopover: View {
    @Environment(WorkspaceState.self) private var workspace
    /// The emoji the viewing account already reacted with, drawn selected.
    let selectedEmojis: Set<String>
    var customEmoji: CustomEmojiPickerContent?
    /// Hands More Emoji to the message's own full picker (`QuickReactionPicker.onMoreEmoji`).
    var onMoreEmoji: (() -> Void)?
    let onPick: (String) -> Void

    var body: some View {
        QuickReactionPicker(
            emojis: workspace.quickReactions, selectedEmojis: selectedEmojis,
            customEmoji: customEmoji, onMoreEmoji: onMoreEmoji, onPick: onPick)
    }
}

extension Binding where Value == MessageInlineActionPresentation {
    /// More Emoji in a message's quick reactions: closes `popover` and, on the next turn so it has
    /// gone, opens the full picker the message itself anchors, which opens sideways from the
    /// message rather than stacked on the quick reactions.
    @MainActor
    func handOffToFullEmojiPicker(from popover: MessageInlineActionPresentation.Popover, for messageID: String) {
        wrappedValue.setPresented(false, popover, for: messageID)
        let presentation = self
        Task { @MainActor in
            presentation.wrappedValue.setPresented(true, .fullEmojiPicker, for: messageID)
        }
    }
}

/// Press and hold on a bubble shows the quick-reaction bar above it, as in Messages (M-29, T06).
///
/// The hold starts on the bubble's own background and padding, from a clear layer behind the
/// content, and on its text, which carries `MessageReactionHoldGesture` alongside its own
/// gestures. A hold that moves is not a hold, so dragging across the text still selects it, and a
/// right-click still opens the menu. The reply quote, preview cards and media tiles act on a click
/// of their own, which a hold would also fire on release, so they keep their mouse-downs. A message
/// whose visible content is only a media tile or a sticker has no background to hold, so it gets
/// no bar; it keeps the hover React control and the right-click palette.
///
/// Apply it after the bubble's padding and before its fill, so the layer covers the whole bubble
/// and sits in front of the fill. The bar is the hover strip's picker in a popover anchored on the
/// bubble, sharing the strip's presentation, so only one of the two is open and a pick reaches only
/// the message that opened it.
struct MessageReactionHoldModifier: ViewModifier {
    @Binding var presentation: MessageInlineActionPresentation
    let message: MessageItem
    /// Off in selection mode, and for a message that cannot take a reaction.
    let isEnabled: Bool
    var customEmoji: CustomEmojiPickerContent?
    /// Receives the picked emoji; the bubble decides whether it reacts, retracts or confirms.
    let onReactionPick: (String) -> Void

    func body(content: Content) -> some View {
        content
            .background {
                Color.clear
                    .contentShape(MessageBubbleShape())
                    .gesture(
                        MessageReactionHoldGesture.gesture(presentation: $presentation, messageID: message.id),
                        including: isEnabled ? .all : []
                    )
            }
            // Sideways from the bubble, as the hover strip's picker and the full picker open, so
            // the bar covers neither the previous message nor this one's sender name.
            .popover(isPresented: isBarPresented, arrowEdge: message.isOutgoing ? .leading : .trailing) {
                MessageEmojiPickerPopover(
                    selectedEmojis: MessageReactionPick.selectedEmojis(in: message.reactions),
                    customEmoji: customEmoji,
                    onMoreEmoji: {
                        $presentation.handOffToFullEmojiPicker(from: .reactionBar, for: message.id)
                    }
                ) { [message] emoji in
                    // Only the message that opened the bar takes its pick.
                    guard presentation.isPresented(.reactionBar, for: message.id) else { return }
                    presentation.setPresented(false, .reactionBar, for: message.id)
                    onReactionPick(emoji)
                }
            }
    }

    private var isBarPresented: Binding<Bool> {
        let presentation = $presentation
        let messageID = message.id
        return Binding(
            get: { presentation.wrappedValue.isPresented(.reactionBar, for: messageID) },
            set: { presentation.wrappedValue.setPresented($0, .reactionBar, for: messageID) }
        )
    }
}

/// The press-and-hold that opens the quick-reaction bar, recognised beside the gestures of the
/// content it is attached to (text selection, links) rather than instead of them. It fails as soon
/// as the pointer moves a few points, so a drag stays a text selection.
struct MessageReactionHoldGesture: ViewModifier {
    @Binding var presentation: MessageInlineActionPresentation
    let messageID: String
    let isEnabled: Bool

    /// Further than a hand resting on a trackpad drifts, nearer than any deliberate drag.
    static let maximumDistance: CGFloat = 3

    static func gesture(
        presentation: Binding<MessageInlineActionPresentation>, messageID: String
    ) -> some Gesture {
        LongPressGesture(minimumDuration: 0.5, maximumDistance: maximumDistance).onEnded { _ in
            presentation.wrappedValue.setPresented(true, .reactionBar, for: messageID)
        }
    }

    func body(content: Content) -> some View {
        content.simultaneousGesture(
            Self.gesture(presentation: $presentation, messageID: messageID),
            including: isEnabled ? .all : .subviews
        )
    }
}

/// The quick-reaction strip with its More Emoji control, taking the configured reactions as a
/// value so a view that cannot read the workspace — the reaction details popover — can offer the
/// same picker the hover React control does.
struct QuickReactionPicker: View {
    @Environment(\.dismiss) private var dismiss
    @State private var isFullPickerPresented = false
    @State private var isMoreHovering = false
    let emojis: [String]
    /// The emoji the viewing account already reacted with, drawn selected. Required, so no caller
    /// can offer the picker without the mark that tells a second click takes the reaction back.
    let selectedEmojis: Set<String>
    /// The conversation's custom emoji, offered in the full picker.
    var customEmoji: CustomEmojiPickerContent?
    /// Opens the full picker somewhere other than on this strip: a message's quick reactions hand
    /// it to the message, which opens it sideways. Nil opens it from the strip's More Emoji.
    var onMoreEmoji: (() -> Void)?
    let onPick: (String) -> Void

    var body: some View {
        HStack(spacing: 4) {
            QuickReactionButtons(emojis: emojis, selectedEmojis: selectedEmojis, onPick: onPick) { emoji, isSelected in
                QuickReactionButtonLabel(emoji: emoji, isSelected: isSelected)
            }
            .buttonStyle(.plain)

            Button {
                if let onMoreEmoji {
                    onMoreEmoji()
                } else {
                    isFullPickerPresented = true
                }
            } label: {
                Image(systemName: "plus")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(WNColor.fillContentSecondary)
                    .frame(width: 32, height: 32)
                    .background(isMoreHovering ? WNColor.fillSecondaryHover : WNColor.fillSecondary, in: Circle())
                    .frame(width: 36, height: 36)
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .onHover { isMoreHovering = $0 }
            .help(L10n.string("More Emoji"))
            .accessibilityLabel(L10n.string("More Emoji"))
            // Used where the strip has no message to hand the picker to (the reaction details):
            // above, as that strip opens, so the full picker never drops over the messages below.
            .popover(isPresented: $isFullPickerPresented, arrowEdge: .top) {
                // Recently Used leaves out the quick reactions this strip already shows.
                ChatEmojiPicker(custom: customEmoji, recentExclusions: Set(emojis)) { emoji in
                    isFullPickerPresented = false
                    onPick(emoji)
                }
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
        // An opaque page, as the full picker has, so the message under the popover never reads
        // through the emoji.
        .messagePopoverPageBackground()
        // Escape closes this strip; the full picker above it, when open, takes Escape first in its
        // own popover window.
        .pickerEscapeHandler { dismiss() }
    }
}

private struct QuickReactionButtonLabel: View {
    @State private var isHovering = false
    let emoji: String
    let isSelected: Bool

    var body: some View {
        Text(emoji)
            .font(.title2)
            .frame(width: 36, height: 36)
            .background {
                if isSelected {
                    // The quiet fill your own reaction chip under the bubble takes, with no
                    // outline, so the strip and the chip agree about which emoji is yours.
                    Circle()
                        .fill(WNColor.reactionChipOwnFill)
                } else if isHovering {
                    Circle()
                        .fill(WNColor.fillTertiaryHover)
                }
            }
            .contentShape(Circle())
            .onHover { isHovering = $0 }
    }
}

/// The actions available on a message row, gated by message and conversation capabilities.
/// Centralised here so both presentations — the native
/// `.contextMenu` (`MessageContextMenuItems`) and the hover strip's ⋯ menu
/// (`MessageOverflowMenuItems`) — share one source of truth for which actions exist and what
/// they do, while each keeps its own button styling.
struct MessageRowAction: Identifiable {
    enum Kind { case retry, info, select, forward, edit, copy, report, block, delete }

    /// The menu group an action sits in, in menu order: groups run from the most used to the
    /// irreversible, which stands alone at the end with the destructive role (M-30, K02).
    nonisolated enum MenuSection: CaseIterable {
        /// Retry for a send that failed: the one thing a failed row is for.
        case recovery
        /// Reply (menu only), Copy Text, Forward and Edit: the everyday actions.
        case compose
        /// Download (menu only), Message Info and Select.
        case manage
        /// Report and Block: rare, each confirmed before anything happens.
        case moderation
        /// Delete or Remove.
        case destructive
    }

    let kind: Kind
    let title: String
    /// Only the most used actions carry a symbol (M-30); the rest are text only.
    let systemImage: String?
    let role: ButtonRole?
    let run: () -> Void

    var id: Kind { kind }

    nonisolated var menuSection: MenuSection {
        switch kind {
        case .retry: .recovery
        case .copy, .forward, .edit: .compose
        case .info, .select: .manage
        case .report, .block: .moderation
        case .delete: .destructive
        }
    }

    /// `now` resolves the delivery-grace-sensitive actions. Both presentations build their list when
    /// the menu opens and throw it away when it closes, so reading the clock here is exact rather
    /// than a snapshot that could go stale under a long-lived view.
    ///
    /// Listed in menu order (`MenuSection`). A title ends in an ellipsis only when a sheet or an
    /// alert follows: Forward opens the forward sheet, Report the report sheet, Block and Delete a
    /// confirmation. Remove, for a send nobody received, goes without one.
    @MainActor
    static func all(
        for message: MessageItem,
        workspace: WorkspaceState,
        now: Date = .now,
        moderation: MessageModerationActions? = nil,
        discardFailedSend: (() -> Void)? = nil,
        focusComposer: @escaping () -> Void = {},
        dismiss: @escaping () -> Void = {}
    ) -> [MessageRowAction] {
        var actions: [MessageRowAction] = []
        let isUndelivered = message.isUndeliveredSend(at: now)
        // Dropped rather than disabled while a retry is already running, so this list agrees with
        // the hover strip's Retry, which stands down for that window too. `retryDelivery` would
        // refuse the second call anyway; the point is not to offer a click that does nothing.
        if message.offersDeliveryRetry(at: now), !workspace.isRetryingDelivery(of: message) {
            actions.append(
                MessageRowAction(
                    kind: .retry,
                    title: L10n.string("Retry"),
                    systemImage: nil,
                    role: nil
                ) {
                    Task { await workspace.retryDelivery(of: message) }
                    dismiss()
                })
        }
        if message.canCopyText {
            actions.append(
                MessageRowAction(kind: .copy, title: L10n.string("Copy Text"), systemImage: "doc.on.doc", role: nil) {
                    workspace.copyText(of: message)
                    dismiss()
                })
        }
        // An undelivered send keeps only what still works on it: Retry, Copy Text, and Delete or
        // Remove. Forwarding, editing, inspecting or selecting a message the group never had would
        // all act on something nobody received.
        if message.canForward(at: now) {
            actions.append(
                MessageRowAction(
                    kind: .forward, title: L10n.string("Forward…"), systemImage: "arrowshape.turn.up.right", role: nil
                ) {
                    workspace.startForwarding([message])
                    dismiss()
                })
        }
        if !isUndelivered, message.canEdit {
            actions.append(
                MessageRowAction(kind: .edit, title: L10n.string("Edit"), systemImage: "pencil", role: nil) {
                    workspace.startEditingMessage(message)
                    dismiss()
                    focusComposer()
                })
        }
        if !isUndelivered {
            actions.append(
                MessageRowAction(kind: .info, title: L10n.string("Message Info…"), systemImage: nil, role: nil) {
                    workspace.showMessageInfo(message)
                    dismiss()
                })
        }
        // Offered only where selection mode would offer the row, so a deleted message never
        // starts a selection it cannot be part of.
        if !isUndelivered, ConversationMessageRow.isSelectable(message, at: now) {
            actions.append(
                MessageRowAction(kind: .select, title: L10n.string("Select"), systemImage: nil, role: nil) {
                    workspace.beginMessageSelection(message)
                    dismiss()
                })
        }
        if !isUndelivered, let moderation, moderation.eligibility.canReport {
            actions.append(
                MessageRowAction(
                    kind: .report,
                    title: L10n.string("Report…"),
                    systemImage: nil,
                    role: nil
                ) {
                    dismiss()
                    moderation.report()
                })
        }
        if !isUndelivered, let moderation, moderation.eligibility.canBlockAuthor {
            // Not destructive: a block is confirmed first and can be undone, so it stays out of
            // the last group, which is for what cannot be taken back (M-30).
            actions.append(
                MessageRowAction(
                    kind: .block,
                    title: L10n.string("Block User…"),
                    systemImage: nil,
                    role: nil
                ) {
                    dismiss()
                    moderation.block()
                })
        }
        if message.isLocalPublishFailure, let discardFailedSend {
            // "Remove", as for a staged send that never got out: nobody received this message, so
            // it is discarded here without a delete for everyone and without that confirmation.
            actions.append(
                MessageRowAction(kind: .delete, title: L10n.string("Remove"), systemImage: nil, role: .destructive) {
                    dismiss()
                    discardFailedSend()
                })
        } else if workspace.canDeleteMessage(message) {
            actions.append(
                MessageRowAction(kind: .delete, title: L10n.string("Delete…"), systemImage: "trash", role: .destructive)
                {
                    dismiss()
                    workspace.messagePendingDeletion = workspace.messageDeletionTarget(for: message)
                })
        }
        return actions
    }

    /// The same two recovery actions for a media message that never reached the core: the bubble
    /// the transcript renders while a send is on its way out, once that send has failed.
    ///
    /// Deliberately the same type the committed rows build, so both open `MessageOverflowMenu` and
    /// a failed row's actions live in one place whichever half of the send it is stranded in. The
    /// list is empty until then — the core has no cancellation story for a publish in flight, so
    /// neither action would do anything.
    @MainActor
    static func all(
        for message: PendingOutgoingMediaMessage,
        workspace: WorkspaceState,
        dismiss: @escaping () -> Void = {}
    ) -> [MessageRowAction] {
        guard message.state == .failed else { return [] }
        var actions = [
            MessageRowAction(kind: .retry, title: L10n.string("Retry"), systemImage: nil, role: nil) {
                dismiss()
                workspace.retryPendingOutgoingMediaMessage(message.id)
            }
        ]
        // A caption is the words of a send that never got out, as a staged text's are.
        let caption = resolvedMentions(in: message.caption, workspace: workspace)
        if !caption.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            actions.append(
                MessageRowAction(kind: .copy, title: L10n.string("Copy Text"), systemImage: "doc.on.doc", role: nil) {
                    dismiss()
                    workspace.copyText(caption)
                })
        }
        actions.append(
            // "Remove", not "Delete": nothing has been committed anywhere yet, so dropping the
            // bubble takes the message with it rather than hiding a message the group has. It also
            // skips the deletion confirmation the committed rows go through, for the same reason.
            MessageRowAction(kind: .delete, title: L10n.string("Remove"), systemImage: nil, role: .destructive) {
                dismiss()
                workspace.discardPendingOutgoingMediaMessage(message.id)
            })
        return actions
    }

    /// Wire-form mention tokens read back as the names the bubble shows, so Copy Text copies what
    /// the reader sees rather than `@npub1…`.
    @MainActor
    private static func resolvedMentions(in text: String, workspace: WorkspaceState) -> String {
        guard let groupIdHex = workspace.selectedChat?.id else { return text }
        return MentionDisplayResolver.resolve(
            in: text, mentionNames: workspace.cachedMentionNames(groupIdHex: groupIdHex))
    }

    /// The same two recovery actions again, for a text message that never got out. Text reaches this
    /// state two ways media cannot: queued behind a send that is still timing out, or rolled back by
    /// the core after its own publish failed.
    @MainActor
    static func all(
        for message: PendingOutgoingTextMessage,
        workspace: WorkspaceState,
        dismiss: @escaping () -> Void = {}
    ) -> [MessageRowAction] {
        guard message.state == .failed else { return [] }
        return [
            MessageRowAction(kind: .retry, title: L10n.string("Retry"), systemImage: nil, role: nil) {
                dismiss()
                workspace.retryPendingOutgoingTextMessage(message.id)
            },
            // The words are all the user has of a send that never got out; let them take them.
            MessageRowAction(kind: .copy, title: L10n.string("Copy Text"), systemImage: "doc.on.doc", role: nil) {
                dismiss()
                workspace.copyText(resolvedMentions(in: message.text, workspace: workspace))
            },
            MessageRowAction(kind: .delete, title: L10n.string("Remove"), systemImage: nil, role: .destructive) {
                dismiss()
                workspace.discardPendingOutgoingTextMessage(message.id)
            },
        ]
    }
}

/// Removes a failed own send for the row menu and the selection toolbar alike: discarded on this
/// device through the conversation model, with its own decrypted media dropped from the host cache
/// and any failure on the error line.
@MainActor
enum FailedSendDiscard {
    static func run(_ message: MessageItem, model: ConversationViewModel, workspace: WorkspaceState) async {
        let failure = await model.discardFailedSend(messageIdHex: message.id) { [cache = workspace.mediaDiskCache] in
            await cache.purgeEntries(accountId: model.account.id, ciphertextSha256s: $0)
        }
        if let failure { workspace.reportUserActionError(failure) }
    }
}

/// The hover strip's ⋯ menu for a committed message: its `MessageRowAction`s, built when the menu
/// opens.
struct MessageOverflowMenuItems: View {
    @Environment(WorkspaceState.self) private var workspace
    @Environment(\.composerFocusRequester) private var composerFocusRequester
    let message: MessageItem
    let moderation: MessageModerationActions
    var discardFailedSend: (() -> Void)?
    /// Download, when the hover strip had no room to show it as a control of its own.
    var download: MessageMediaDownloadAction?

    var body: some View {
        MessageOverflowMenu(
            actions: MessageRowAction.all(
                for: message,
                workspace: workspace,
                moderation: moderation,
                discardFailedSend: discardFailedSend,
                focusComposer: composerFocusRequester.request
            ),
            download: download
        )
    }
}

/// Splits message actions into their menu groups (`MessageRowAction.MenuSection`), in menu order,
/// keeping the relative order within each group and leaving out empty groups (K02, K03, M-30).
nonisolated enum MessageRowActionGrouping {
    static func sections(
        _ actions: [MessageRowAction]
    ) -> [(section: MessageRowAction.MenuSection, actions: [MessageRowAction])] {
        MessageRowAction.MenuSection.allCases.compactMap { section in
            let members = actions.filter { $0.menuSection == section }
            return members.isEmpty ? nil : (section, members)
        }
    }
}

/// The items behind a ⋯ control, for a native `Menu`: `MessageRowAction`s in their menu groups,
/// with the symbol only on the actions that carry one (M-30).
///
/// Shared with the staged-send bubbles (`PendingOutgoingOverflowControl`), which build their
/// actions from a message the core has never seen: a failed row is a failed row, and the two menus
/// must not drift into different shapes.
struct MessageOverflowMenu: View {
    let actions: [MessageRowAction]
    /// Download, leading the manage group as it does in the right-click menu; nil leaves it out.
    var download: MessageMediaDownloadAction?

    var body: some View {
        let sections = MessageRowActionGrouping.sections(actions)
        ForEach(MessageRowAction.MenuSection.allCases, id: \.self) { section in
            let members = sections.first { $0.section == section }?.actions ?? []
            let sectionDownload = section == .manage ? download : nil
            if sectionDownload != nil || !members.isEmpty {
                Section {
                    if let sectionDownload {
                        Button(sectionDownload.menuTitle, action: sectionDownload.perform)
                            .disabled(sectionDownload.isInFlight)
                    }
                    ForEach(members) { action in
                        MessageOverflowMenuButton(action: action)
                    }
                }
            }
        }
        .menuLabelIcons()
    }
}

private struct MessageOverflowMenuButton: View {
    let action: MessageRowAction

    var body: some View {
        Button(role: action.role, action: action.run) {
            if let systemImage = action.systemImage {
                Label(action.title, systemImage: systemImage)
            } else {
                Text(action.title)
            }
        }
    }
}

/// The right-click menu for a chat bubble, laid out as in Messages: the quick reactions as a
/// palette row at the top (M-29), then the actions in groups ordered by use, the irreversible one
/// alone at the end (M-30). The palette and the hover strip's picker both render
/// `QuickReactionButtons` from the workspace preference, while the remaining actions mirror the
/// hover bar's overflow (`MessageRowAction.all`).
///
/// Reply and Download are built here rather than in `MessageRowAction.all`: both also sit in the
/// hover bar as controls of their own, and `.all` backs the bar's ⋯ menu, so routing
/// them through it would show each of them twice, inches apart.
struct MessageContextMenuItems: View {
    @Environment(WorkspaceState.self) private var workspace
    @Environment(\.composerFocusRequester) private var composerFocusRequester
    let message: MessageItem
    /// Receives the picked emoji; the bubble decides whether it reacts, retracts or confirms.
    let onReactionPick: (String) -> Void
    /// Opens the full emoji picker, the palette's last slot. Nil leaves the palette at the quick
    /// reactions alone.
    var onShowReactionPicker: (() -> Void)? = nil
    let moderation: MessageModerationActions
    var discardFailedSend: (() -> Void)?

    var body: some View {
        let sections = MessageRowActionGrouping.sections(
            MessageRowAction.all(
                for: message,
                workspace: workspace,
                moderation: moderation,
                discardFailedSend: discardFailedSend,
                focusComposer: composerFocusRequester.request
            )
        )
        // The hover bar's download button is revealed by pointing at the row, which leaves the
        // right-click menu as the only path to it for a document or an audio file — neither of
        // which opens a viewer with a save control of its own. Same action value as the bar's, so
        // the two cannot disagree about when it is offered.
        // A send nobody received keeps only its recovery actions (`MessageRowAction.all`): no
        // reactions, Reply or Download to answer a message the group never had.
        let isUndelivered = message.isUndeliveredSend(at: .now)
        let download = isUndelivered ? nil : MessageMediaDownloadAction(message: message, workspace: workspace)

        Group {
            if message.canReact, !isUndelivered {
                Section {
                    // A native menu palette, the Mac form of the iOS reaction row. Each emoji is
                    // drawn as a non-template image so it keeps its own colors, and a reaction the
                    // account already holds shows the palette's own selection.
                    ControlGroup {
                        QuickReactionButtons(
                            emojis: workspace.quickReactions,
                            selectedEmojis: MessageReactionPick.selectedEmojis(in: message.reactions),
                            presentation: .menu,
                            onPick: onReactionPick
                        ) { emoji, _ in
                            Label {
                                Text(verbatim: emoji)
                            } icon: {
                                Image(nsImage: MessageReactionMenuGlyph.image(for: emoji))
                            }
                        }
                        // The way on to every emoji: opens the full picker, since this row already
                        // is the quick reactions. A plus, like the quick strip's own, so it never
                        // reads as a seventh emoji.
                        if let onShowReactionPicker {
                            Button(action: onShowReactionPicker) {
                                Label {
                                    Text(L10n.string("More Emoji"))
                                } icon: {
                                    Image(
                                        nsImage: MessageReactionMenuGlyph.moreImage(
                                            accessibilityDescription: L10n.string("More Emoji")))
                                }
                            }
                            .help(L10n.string("More Emoji"))
                        }
                    }
                    .controlGroupStyle(.palette)
                    .labelStyle(.iconOnly)
                    // The selection mark in monochrome, scoped to the palette, as `WNToggle` does
                    // (M-22). The emoji images are not templates, so they keep their own colors.
                    .tint(WNColor.switchOnTint)
                }
            }

            ForEach(MessageRowAction.MenuSection.allCases, id: \.self) { section in
                let actions = sections.first { $0.section == section }?.actions ?? []
                // The hover bar's Reply is only there while the pointer is on the row; the menu is
                // the path that does not depend on hovering (keyboard, VoiceOver, a trackpad
                // right-click).
                let showsReply = section == .compose && message.canReply && !isUndelivered
                let sectionDownload = section == .manage ? download : nil
                if showsReply || sectionDownload != nil || !actions.isEmpty {
                    Section {
                        if showsReply {
                            Button {
                                workspace.startReply(to: message)
                                composerFocusRequester.request()
                            } label: {
                                Label(L10n.string("Reply"), systemImage: "arrowshape.turn.up.left")
                            }
                        }
                        if let sectionDownload {
                            Button(sectionDownload.menuTitle, action: sectionDownload.perform)
                                .disabled(sectionDownload.isInFlight)
                        }
                        ForEach(actions) { action in
                            Button(role: action.role, action: action.run) {
                                if let systemImage = action.systemImage {
                                    Label(action.title, systemImage: systemImage)
                                } else {
                                    Text(action.title)
                                }
                            }
                        }
                    }
                }
            }
        }
        .menuLabelIcons()
    }
}

/// An emoji drawn into an image for the context menu's reaction palette. A menu palette shows its
/// items' images, and a template image would lose the emoji's colors, so this one is not a template.
nonisolated enum MessageReactionMenuGlyph {
    /// Large enough to read as an emoji rather than a symbol, as the palette in Messages does.
    static let textStyle: NSFont.TextStyle = .title2

    static func image(for emoji: String) -> NSImage {
        let attributes: [NSAttributedString.Key: Any] = [.font: NSFont.preferredFont(forTextStyle: textStyle)]
        let size = NSAttributedString(string: emoji, attributes: attributes).size()
        let imageSize = NSSize(width: size.width.rounded(.up), height: size.height.rounded(.up))
        let image = NSImage(size: imageSize, flipped: false) { rect in
            NSAttributedString(
                string: emoji,
                attributes: [.font: NSFont.preferredFont(forTextStyle: MessageReactionMenuGlyph.textStyle)]
            )
            .draw(in: rect)
            return true
        }
        image.isTemplate = false
        image.accessibilityDescription = emoji
        return image
    }

    /// The palette's More Emoji plus in the menu's enabled label color. As a template it would take
    /// the palette's monochrome selection tint, which nearly vanishes on dark menu glass and reads
    /// as a disabled item. Drawn when the menu draws, so it follows the menu's appearance.
    static func moreImage(accessibilityDescription: String) -> NSImage {
        let configuration = NSImage.SymbolConfiguration(textStyle: .body, scale: .large)
        guard
            let symbol = NSImage(systemSymbolName: "plus", accessibilityDescription: accessibilityDescription)?
                .withSymbolConfiguration(configuration)
        else { return NSImage() }
        let image = NSImage(size: symbol.size, flipped: false) { rect in
            symbol.draw(in: rect)
            NSColor.labelColor.set()
            rect.fill(using: .sourceAtop)
            return true
        }
        image.isTemplate = false
        image.accessibilityDescription = accessibilityDescription
        return image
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
