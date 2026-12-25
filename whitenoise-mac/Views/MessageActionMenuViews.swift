import AppKit
import SwiftUI

/// The actions available on a message row, gated by message and conversation capabilities.
/// Centralised here so both presentations — the native
/// `.contextMenu` (`MessageContextMenuItems`) and the hover strip's ⋯ menu
/// (`MessageOverflowMenuItems`) — share one source of truth for which actions exist and what
/// they do, while each keeps its own button styling.
struct MessageRowAction: Identifiable {
    enum Kind { case retry, info, select, forward, edit, copy, translate, readAloud, report, block, delete }

    /// The menu group an action sits in, in menu order: groups run from the most used to the
    /// irreversible, which stands alone at the end with the destructive role (M-30, K02).
    nonisolated enum MenuSection: CaseIterable {
        /// Retry for a send that failed: the one thing a failed row is for.
        case recovery
        /// Reply (menu only), Copy Text, Translate, Read Aloud, Forward and Edit: the everyday actions.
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
        case .copy, .translate, .readAloud, .forward, .edit: .compose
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
        translation: MessageTranslationViewModel? = nil,
        readAloud: ReadAloudViewModel? = nil,
        discardFailedSend: (() -> Void)? = nil,
        retryDelivery: (() -> Void)? = nil,
        focusComposer: @escaping () -> Void = {},
        dismiss: @escaping () -> Void = {}
    ) -> [MessageRowAction] {
        var actions: [MessageRowAction] = []
        let isUndelivered = message.isUndeliveredSend(at: now) || message.pollDeliveryIndicator == .failed
        // Dropped rather than disabled while a retry is already running, so this list agrees with
        // the hover strip's Retry, which stands down for that window too. `retryDelivery` would
        // refuse the second call anyway; the point is not to offer a click that does nothing.
        if let retryDelivery, message.offersDeliveryRetry(at: now), !workspace.isRetryingDelivery(of: message) {
            actions.append(
                MessageRowAction(
                    kind: .retry,
                    title: L10n.string("Retry"),
                    systemImage: nil,
                    role: nil
                ) {
                    retryDelivery()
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
        if let translation,
            let action = translateAction(for: message, translation: translation, now: now, dismiss: dismiss)
        {
            actions.append(action)
        }
        if let readAloud,
            let action = readAloudAction(
                for: message, readAloud: readAloud, translation: translation, now: now, dismiss: dismiss)
        {
            actions.append(action)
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
        } else if let target = workspace.messageDeletionTarget(for: message),
            workspace.messageDeletionCapability(target).canDelete
        {
            actions.append(
                MessageRowAction(kind: .delete, title: L10n.string("Delete…"), systemImage: "trash", role: .destructive)
                {
                    dismiss()
                    if let current = target.currentConfirmationTarget(in: workspace) {
                        workspace.messagePendingDeletion = current
                    }
                })
        }
        return actions
    }

    /// Translate, Show Original or Show Translation for a received message with words in it. Nil
    /// for an own message, a deleted or undelivered one, one with no words to translate (no text, a
    /// GIF, a single emoji, only links and mentions), while its translation is on its way (the
    /// bubble shows that), and where Apple Translation is not offered at all.
    @MainActor
    static func translateAction(
        for message: MessageItem,
        translation: MessageTranslationViewModel,
        now: Date = .now,
        dismiss: @escaping () -> Void = {}
    ) -> MessageRowAction? {
        guard message.presentation == .chat, message.canCopyText, !message.isOutgoing, !message.isDeleted,
            !message.isUndeliveredSend(at: now), message.pollDeliveryIndicator != .failed,
            translation.isAvailable,
            let text = MessageTranslationText.translatable(message)
        else { return nil }
        let messageId = message.id
        switch translation.phase(for: messageId) {
        case .queued, .translating:
            return nil
        case .translated:
            return MessageRowAction(
                kind: .translate, title: L10n.string("Show Original"), systemImage: "globe", role: nil
            ) {
                translation.showOriginal(messageId: messageId)
                dismiss()
            }
        case .showingOriginal:
            return MessageRowAction(
                kind: .translate, title: L10n.string("Show Translation"), systemImage: "globe", role: nil
            ) {
                translation.showTranslation(messageId: messageId)
                dismiss()
            }
        case .failed, nil:
            let request = MessageTranslationRequest(
                messageId: messageId,
                text: text,
                sourceDigest: MessageTranslationSource.digest(of: message.wireBody)
            )
            return MessageRowAction(
                kind: .translate, title: L10n.string("Translate"), systemImage: "globe", role: nil
            ) {
                translation.request(request)
                dismiss()
            }
        }
    }

    /// Read Aloud, or Stop Reading for the message being read. Offered for a delivered message with
    /// words in it, own or received; it reads what the bubble shows, so a message showing its
    /// translation is read in the translation's language. Left out while the microphone records or
    /// dictates, when reading would only be heard by the take.
    @MainActor
    static func readAloudAction(
        for message: MessageItem,
        readAloud: ReadAloudViewModel,
        translation: MessageTranslationViewModel? = nil,
        now: Date = .now,
        dismiss: @escaping () -> Void = {}
    ) -> MessageRowAction? {
        guard message.presentation == .chat, message.canCopyText, !message.isDeleted,
            !message.isUndeliveredSend(at: now), message.pollDeliveryIndicator != .failed
        else { return nil }
        if readAloud.isReading(messageId: message.id) {
            return MessageRowAction(
                kind: .readAloud, title: L10n.string("Stop Reading"), systemImage: "speaker.slash", role: nil
            ) {
                readAloud.stop()
                dismiss()
            }
        }
        guard !readAloud.isMicrophoneBusy else { return nil }
        var request: ReadAloudRequest?
        let sourceDigest = MessageTranslationSource.digest(of: message.wireBody)
        if case .translated(let translated, _) = translation?.phase(for: message.id) {
            // The bubble shows the translation: read that or nothing, never the original behind it.
            guard let text = ReadAloudText.speakable(translated) else { return nil }
            request = ReadAloudRequest(
                messageId: message.id, text: text, sourceDigest: sourceDigest,
                language: translation?.target.minimalIdentifier)
        } else if let speakable = ReadAloudText.speakable(message) {
            request = ReadAloudRequest(
                messageId: message.id, text: speakable.text, sourceDigest: sourceDigest,
                languageSample: speakable.languageSample)
        }
        guard var request else { return nil }
        if message.hasFiniteRetentionExpiry, let expiresAt = message.retentionExpiresAt {
            request.expiresAt = Date(timeIntervalSince1970: TimeInterval(expiresAt))
        }
        return MessageRowAction(
            kind: .readAloud, title: L10n.string("Read Aloud"), systemImage: "speaker.wave.2", role: nil
        ) {
            readAloud.start(request)
            dismiss()
        }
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
/// device through the conversation model, with its own decrypted media dropped from the host cache.
/// Returns the message to show when the send could not be discarded, or `nil`.
@MainActor
enum FailedSendDiscard {
    static func run(_ message: MessageItem, model: ConversationViewModel, workspace: WorkspaceState) async -> String? {
        await model.discardFailedSend(messageIdHex: message.id) { [cache = workspace.mediaDiskCache] in
            await cache.purgeEntries(accountId: model.account.id, ciphertextSha256s: $0)
        }
    }
}

/// The hover strip's ⋯ menu for a committed message: its `MessageRowAction`s, built when the menu
/// opens.
struct MessageOverflowMenuItems: View {
    @Environment(WorkspaceState.self) private var workspace
    @Environment(\.composerFocusRequester) private var composerFocusRequester
    let message: MessageItem
    let moderation: MessageModerationActions
    var translation: MessageTranslationViewModel?
    var readAloud: ReadAloudViewModel?
    var discardFailedSend: (() -> Void)?
    /// Download, when the hover strip had no room to show it as a control of its own.
    var download: MessageMediaDownloadAction?

    var body: some View {
        MessageOverflowMenu(
            actions: MessageRowAction.all(
                for: message,
                workspace: workspace,
                moderation: moderation,
                translation: translation,
                readAloud: readAloud,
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
    @Environment(\.mediaDownloadNotices) private var mediaDownloadNotices
    let message: MessageItem
    /// Receives the picked emoji; the bubble decides whether it reacts, retracts or confirms.
    let onReactionPick: (String) -> Void
    /// Opens the full emoji picker, the palette's last slot. Nil leaves the palette at the quick
    /// reactions alone.
    var onShowReactionPicker: (() -> Void)? = nil
    let moderation: MessageModerationActions
    var translation: MessageTranslationViewModel?
    var readAloud: ReadAloudViewModel?
    var discardFailedSend: (() -> Void)?
    var retryDelivery: (() -> Void)?

    var body: some View {
        let sections = MessageRowActionGrouping.sections(
            MessageRowAction.all(
                for: message,
                workspace: workspace,
                moderation: moderation,
                translation: translation,
                readAloud: readAloud,
                discardFailedSend: discardFailedSend,
                retryDelivery: retryDelivery,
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
        let download =
            isUndelivered
            ? nil : MessageMediaDownloadAction(message: message, workspace: workspace, notices: mediaDownloadNotices)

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
