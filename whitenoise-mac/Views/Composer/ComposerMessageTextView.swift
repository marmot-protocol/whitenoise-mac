import AppKit
import SwiftUI

nonisolated enum ComposerReturnKeyAction: Equatable {
    case send
    case insertLineBreak
    case deferToSystem
}

nonisolated enum ComposerKeyboardShortcutPolicy {
    static func returnKeyAction(for modifierFlags: NSEvent.ModifierFlags) -> ComposerReturnKeyAction {
        let meaningfulFlags =
            modifierFlags
            .intersection(.deviceIndependentFlagsMask)
            .intersection([.shift, .control, .option, .command])
        if meaningfulFlags.isEmpty {
            return .send
        }
        if meaningfulFlags == .shift {
            return .insertLineBreak
        }
        return .deferToSystem
    }
}

struct ComposerMessageTextViewRepresentable: NSViewRepresentable {
    @Environment(\.sidebarSelectionEscape) private var sidebarSelectionEscape
    @Binding var text: String
    @Binding var measuredHeight: CGFloat
    let emojiInsertion: ComposerEmojiInsertion?
    var validateInsertion: (ComposerEmojiInsertion, String) -> Bool = { _, _ in true }
    let onEmojiInsertionConsumed: (UUID) -> Void
    let mentionInsertion: ComposerMentionInsertion?
    let onMentionInsertionConsumed: (UUID) -> Void
    @Binding var mentionSelections: [ComposerMentionSelection]
    let mentionContextScope: WorkspaceState.ComposerDraftKey?
    let onMentionContextChange: (ComposerMentionContext?) -> Void
    /// Applies a picker key to the open "@query". Returns whether it was handled, so Tab, Return
    /// and the arrows keep their ordinary meaning when there is nothing to complete.
    let onMentionCommand: (ComposerMentionCommand) -> Bool
    var onSlashContextChange: (ComposerSlashCommandContext?) -> Void = { _ in }
    var onSlashCommand: (ComposerMentionCommand) -> Bool = { _ in false }
    var onEditCommand: (ComposerEditCommand) -> Bool = { _ in false }
    let onPasteMedia: ([OutgoingMediaPasteboardAttachment]) -> Void
    let onSend: () -> Void
    /// A pending request moves keyboard focus into the text view, caret at the end of the draft,
    /// then is reported through `onFocusRequestConsumed` so the owner can retire it.
    var focusRequestID: UUID?
    var onFocusRequestConsumed: (UUID) -> Void = { _ in }
    var caret: ComposerCaretTracker?
    var scroll: ComposerTextScroll?
    var maxHeight: CGFloat = ComposerMessageInputMetrics.maxHeight
    /// Native macOS semantic body font shared by displayed text, placeholder, and height
    /// measurement (F04, T08).
    static var typingFont: NSFont {
        NSFont.preferredFont(forTextStyle: .body, options: [:])
    }

    /// Bold face at the typing font's own size, so a mention token and the words around it stay
    /// on one baseline and one measure.
    static var mentionFont: NSFont {
        NSFont.systemFont(ofSize: typingFont.pointSize, weight: .bold)
    }

    /// Attributes typed text should carry when it is not part of a mention token. Reapplied after a
    /// mention is inserted so the token's chip and identity markers cannot bleed into what follows.
    static var plainTypingAttributes: [NSAttributedString.Key: Any] {
        [
            .font: Self.typingFont,
            .foregroundColor: WNNSColor.textPrimary,
        ]
    }

    func makeCoordinator() -> Coordinator {
        Coordinator(
            text: $text,
            measuredHeight: $measuredHeight,
            mentionSelections: $mentionSelections,
            mentionContextScope: mentionContextScope,
            onPasteMedia: onPasteMedia,
            onSend: onSend,
            onMentionContextChange: onMentionContextChange,
            onMentionCommand: onMentionCommand,
            onSlashContextChange: onSlashContextChange,
            onSlashCommand: onSlashCommand,
            onEditCommand: onEditCommand
        )
    }

    func makeNSView(context: Context) -> NSScrollView {
        let scrollView = NSScrollView()
        scrollView.drawsBackground = false
        scrollView.borderType = .noBorder
        // No system scroller: the field draws its own knob on its trailing edge. The
        // draft still scrolls with the wheel, the trackpad and the caret.
        scrollView.hasVerticalScroller = false
        scrollView.contentView.postsBoundsChangedNotifications = true
        scrollView.contentView.postsFrameChangedNotifications = true
        NotificationCenter.default.addObserver(
            context.coordinator, selector: #selector(Coordinator.clipViewChanged(_:)),
            name: NSView.boundsDidChangeNotification, object: scrollView.contentView)
        NotificationCenter.default.addObserver(
            context.coordinator, selector: #selector(Coordinator.clipViewChanged(_:)),
            name: NSView.frameDidChangeNotification, object: scrollView.contentView)

        let textView = ComposerPasteInterceptingTextView()
        textView.delegate = context.coordinator
        textView.drawsBackground = false
        textView.isEditable = true
        textView.isSelectable = true
        textView.isRichText = false
        textView.importsGraphics = false
        textView.allowsUndo = true
        textView.font = Self.typingFont
        textView.textColor = WNNSColor.textPrimary
        textView.insertionPointColor = WNNSColor.textPrimary
        // Plain text is the baseline; only a mention marker adds attributes on top of it.
        textView.typingAttributes = Self.plainTypingAttributes
        textView.textContainerInset = NSSize(width: 0, height: 1)
        textView.textContainer?.lineFragmentPadding = 0
        textView.textContainer?.widthTracksTextView = true
        textView.isHorizontallyResizable = false
        textView.isVerticallyResizable = true
        textView.autoresizingMask = [.width]
        textView.minSize = NSSize(width: 0, height: ComposerMessageInputMetrics.minHeight)
        textView.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        configureHandlers(for: textView, coordinator: context.coordinator)

        scrollView.documentView = textView
        DispatchQueue.main.async {
            context.coordinator.updateMeasuredHeight(for: textView)
        }
        return scrollView
    }

    func updateNSView(_ scrollView: NSScrollView, context: Context) {
        context.coordinator.text = $text
        context.coordinator.measuredHeight = $measuredHeight
        context.coordinator.onPasteMedia = onPasteMedia
        context.coordinator.onSend = onSend
        context.coordinator.onEmojiInsertionConsumed = onEmojiInsertionConsumed
        context.coordinator.onFocusRequestConsumed = onFocusRequestConsumed
        context.coordinator.onMentionInsertionConsumed = onMentionInsertionConsumed
        context.coordinator.mentionSelections = $mentionSelections
        context.coordinator.onMentionContextChange = onMentionContextChange
        context.coordinator.onMentionCommand = onMentionCommand
        context.coordinator.onSlashContextChange = onSlashContextChange
        context.coordinator.onSlashCommand = onSlashCommand
        context.coordinator.caret = caret
        caret?.textView = scrollView.documentView as? NSTextView
        context.coordinator.scroll = scroll
        context.coordinator.maxHeight = maxHeight

        guard let textView = scrollView.documentView as? ComposerPasteInterceptingTextView else { return }
        configureHandlers(for: textView, coordinator: context.coordinator)
        // No `textView.font =` here: the setter re-fonts the whole storage, which strips a draft
        // mention's bold on every SwiftUI update. `makeNSView` sets the typing font once.
        if ComposerEditorText(textView.string) != ComposerEditorText(text) {
            textView.string = text
        }
        context.coordinator.scheduleMentionSynchronization(
            scope: mentionContextScope,
            insertion: mentionInsertion,
            in: textView
        )
        context.coordinator.scheduleEmojiInsertion(emojiInsertion, into: textView, validate: validateInsertion)
        context.coordinator.scheduleFocus(focusRequestID, in: textView)
        DispatchQueue.main.async {
            context.coordinator.updateMeasuredHeight(for: textView)
        }
    }

    private func configureHandlers(for textView: ComposerPasteInterceptingTextView, coordinator: Coordinator) {
        sidebarSelectionEscape?.editor.view = textView
        coordinator.sidebarSelectionEditor = sidebarSelectionEscape?.editor
        coordinator.onEditCommand = { [onEditCommand, sidebarSelectionEscape] command in
            if onEditCommand(command) { return true }
            return command == .cancelEdit && sidebarSelectionEscape?.afterComposer() == true
        }
        textView.mediaPasteHandler = { [weak coordinator] in
            coordinator?.handleMediaPaste() ?? false
        }
        textView.returnKeySendHandler = { [weak coordinator, weak textView] in
            guard let coordinator, let textView else { return }
            coordinator.handleReturnKeySend(in: textView)
        }
        textView.windowResizeHandler = { [weak coordinator, weak textView] in
            guard let coordinator, let textView, coordinator.maxHeight > ComposerMessageInputMetrics.maxHeight else {
                return
            }
            coordinator.updateMeasuredHeight(for: textView)
        }
        textView.windowAttachHandler = { [weak coordinator, weak textView] in
            guard let coordinator, let textView else { return }
            coordinator.retryPendingFocus(in: textView)
        }
    }

    @MainActor
    final class Coordinator: NSObject, NSTextViewDelegate {
        var text: Binding<String>
        var measuredHeight: Binding<CGFloat>
        var mentionSelections: Binding<[ComposerMentionSelection]>
        private var mentionContextScope: WorkspaceState.ComposerDraftKey?
        var onPasteMedia: ([OutgoingMediaPasteboardAttachment]) -> Void
        var onSend: () -> Void
        var onEmojiInsertionConsumed: (UUID) -> Void
        var onMentionInsertionConsumed: (UUID) -> Void
        var onMentionContextChange: (ComposerMentionContext?) -> Void
        var onMentionCommand: (ComposerMentionCommand) -> Bool
        var onSlashContextChange: (ComposerSlashCommandContext?) -> Void
        var onSlashCommand: (ComposerMentionCommand) -> Bool
        weak var sidebarSelectionEditor: SidebarSelectionComposerEditor?
        var onEditCommand: (ComposerEditCommand) -> Bool
        var caret: ComposerCaretTracker?
        var scroll: ComposerTextScroll?
        var maxHeight: CGFloat = ComposerMessageInputMetrics.maxHeight
        private var lastEmojiInsertionID: UUID?
        /// Dedupes the focus attempt already queued for this update pass; cleared when it runs,
        /// so a request that could not be applied is retried on the next update.
        private var inFlightFocusRequestID: UUID?
        /// The request the last update pass carried, kept so entering a window can retry it.
        private var latestFocusRequestID: UUID?
        var onFocusRequestConsumed: (UUID) -> Void = { _ in }
        private var lastMentionInsertionID: UUID?
        private var lastMentionContext: ComposerMentionContext?
        private var lastSlashContext: ComposerSlashCommandContext?
        private var mentionSynchronizationGeneration: UInt64 = 0

        init(
            text: Binding<String>,
            measuredHeight: Binding<CGFloat>,
            mentionSelections: Binding<[ComposerMentionSelection]>,
            mentionContextScope: WorkspaceState.ComposerDraftKey?,
            onPasteMedia: @escaping ([OutgoingMediaPasteboardAttachment]) -> Void,
            onSend: @escaping () -> Void,
            onEmojiInsertionConsumed: @escaping (UUID) -> Void = { _ in },
            onMentionInsertionConsumed: @escaping (UUID) -> Void = { _ in },
            onMentionContextChange: @escaping (ComposerMentionContext?) -> Void = { _ in },
            onMentionCommand: @escaping (ComposerMentionCommand) -> Bool = { _ in false },
            onSlashContextChange: @escaping (ComposerSlashCommandContext?) -> Void = { _ in },
            onSlashCommand: @escaping (ComposerMentionCommand) -> Bool = { _ in false },
            onEditCommand: @escaping (ComposerEditCommand) -> Bool = { _ in false }
        ) {
            self.text = text
            self.measuredHeight = measuredHeight
            self.mentionSelections = mentionSelections
            self.mentionContextScope = mentionContextScope
            self.onPasteMedia = onPasteMedia
            self.onSend = onSend
            self.onEmojiInsertionConsumed = onEmojiInsertionConsumed
            self.onMentionInsertionConsumed = onMentionInsertionConsumed
            self.onMentionContextChange = onMentionContextChange
            self.onMentionCommand = onMentionCommand
            self.onSlashContextChange = onSlashContextChange
            self.onSlashCommand = onSlashCommand
            self.onEditCommand = onEditCommand
        }

        func scheduleEmojiInsertion(
            _ insertion: ComposerEmojiInsertion?, into textView: NSTextView,
            validate: @escaping (ComposerEmojiInsertion, String) -> Bool = { _, _ in true }
        ) {
            guard let insertion, insertion.id != lastEmojiInsertionID else { return }
            lastEmojiInsertionID = insertion.id
            DispatchQueue.main.async { [self] in
                guard validate(insertion, textView.string) else { return }
                let length = (textView.string as NSString).length
                let selectedRange =
                    insertion.range.flatMap { NSMaxRange($0) <= length ? $0 : nil }
                    ?? textView.selectedRange()
                // Reset typing attributes before inserting so prepending ahead of an existing
                // mention at location 0 never smears the mention's bold/identity attributes onto
                // the inserted prefix.
                textView.typingAttributes = ComposerMessageTextViewRepresentable.plainTypingAttributes
                textView.insertText(insertion.emoji, replacementRange: selectedRange)
                if let restored = insertion.restoredMentions {
                    ComposerMentionMarkerStore.replaceAll(with: restored, in: textView)
                }
                if let added = insertion.addedMention {
                    let anchored = ComposerMentionSelection(
                        range: NSRange(
                            location: selectedRange.location + added.location,
                            length: added.length
                        ),
                        displayText: added.displayText,
                        npub: added.npub
                    )
                    ComposerMentionMarkerStore.add(anchored, to: textView)
                    textView.typingAttributes = ComposerMessageTextViewRepresentable.plainTypingAttributes
                }
                text.wrappedValue = textView.string
                publishMentionSelections(for: textView)
                updateMeasuredHeight(for: textView)
                if insertion.requestsFocus { textView.window?.makeFirstResponder(textView) }
                onEmojiInsertionConsumed(insertion.id)
            }
        }

        func scheduleFocus(_ requestID: UUID?, in textView: NSTextView) {
            latestFocusRequestID = requestID
            guard let requestID, requestID != inFlightFocusRequestID else { return }
            inFlightFocusRequestID = requestID
            // Deferred past the update pass: the text view may not be in a window yet when the
            // composer is rebuilt by the same change that asked for focus, and consuming the
            // request writes observable state that must not change during a view update.
            DispatchQueue.main.async { [self] in
                inFlightFocusRequestID = nil
                guard let window = textView.window else { return }
                // An action finishing while Settings is in front must not move the background
                // conversation's insertion point; any other non-key moment focuses as before.
                guard !SettingsWindowIdentity.isKey else {
                    if latestFocusRequestID == requestID { latestFocusRequestID = nil }
                    onFocusRequestConsumed(requestID)
                    return
                }
                guard window.makeFirstResponder(textView) else { return }
                let end = (textView.string as NSString).length
                textView.setSelectedRange(NSRange(location: end, length: 0))
                if latestFocusRequestID == requestID { latestFocusRequestID = nil }
                onFocusRequestConsumed(requestID)
            }
        }

        /// A focus attempt that ran before the text view had a window gave up without consuming
        /// its request; nothing else re-runs it unless SwiftUI happens to update the view again.
        func retryPendingFocus(in textView: NSTextView) {
            guard textView.window != nil else { return }
            scheduleFocus(latestFocusRequestID, in: textView)
        }

        func scheduleMentionSynchronization(
            scope: WorkspaceState.ComposerDraftKey?,
            insertion: ComposerMentionInsertion?,
            in textView: NSTextView
        ) {
            mentionSynchronizationGeneration &+= 1
            let generation = mentionSynchronizationGeneration
            DispatchQueue.main.async { [self] in
                guard generation == mentionSynchronizationGeneration else { return }
                synchronizeMentionMarkers(in: textView)
                synchronizeMentionContextScope(scope, in: textView)
                insertMentionIfNeeded(insertion, into: textView)
            }
        }

        func insertMentionIfNeeded(_ insertion: ComposerMentionInsertion?, into textView: NSTextView) {
            guard let insertion, insertion.id != lastMentionInsertionID else { return }
            lastMentionInsertionID = insertion.id
            guard insertion.scope == mentionContextScope else {
                onMentionInsertionConsumed(insertion.id)
                return
            }
            let bounds = NSRange(location: 0, length: (textView.string as NSString).length)
            // The token range was captured on an earlier text snapshot; drop it if the text has
            // since shrunk past it rather than inserting at a stale offset.
            guard NSMaxRange(insertion.range) <= bounds.length else {
                onMentionInsertionConsumed(insertion.id)
                return
            }
            guard (textView.string as NSString).substring(with: insertion.range) == insertion.expectedText else {
                onMentionInsertionConsumed(insertion.id)
                return
            }
            textView.insertText(insertion.replacement, replacementRange: insertion.range)
            let mentionRange = NSRange(
                location: insertion.range.location,
                length: (insertion.displayText as NSString).length
            )
            ComposerMentionMarkerStore.add(
                ComposerMentionSelection(
                    range: mentionRange,
                    displayText: insertion.displayText,
                    npub: insertion.npub
                ),
                to: textView
            )
            // The caret is left just past the token, so pin the attributes the next keystroke
            // continues with: without this, NSTextView carries on with whatever it derived at the
            // insertion point and the first character typed after a mention could pick up the
            // chip and the identity markers with it. (A chip smeared on by clicking into an
            // existing token instead is undone by the repair pass in
            // `ComposerMentionMarkerStore.selections(in:)`.)
            textView.typingAttributes = ComposerMessageTextViewRepresentable.plainTypingAttributes
            text.wrappedValue = textView.string
            publishMentionSelections(for: textView)
            updateMeasuredHeight(for: textView)
            textView.window?.makeFirstResponder(textView)
            publishMentionContext(for: textView)
            onMentionInsertionConsumed(insertion.id)
        }

        func textDidChange(_ notification: Notification) {
            guard let textView = notification.object as? NSTextView else { return }
            text.wrappedValue = textView.string
            publishMentionSelections(for: textView)
            updateMeasuredHeight(for: textView)
            publishMentionContext(for: textView)
            publishSlashContext(for: textView)
        }

        func textViewDidChangeSelection(_ notification: Notification) {
            guard let textView = notification.object as? NSTextView else { return }
            caret?.update(selection: textView.selectedRange(), textLength: (textView.string as NSString).length)
            publishMentionContext(for: textView)
            publishSlashContext(for: textView)
        }

        private static let mentionCommands: [Selector: ComposerMentionCommand] = [
            #selector(NSResponder.insertTab(_:)): .accept,
            #selector(NSResponder.moveUp(_:)): .moveUp,
            #selector(NSResponder.moveDown(_:)): .moveDown,
        ]

        /// Tab completes an open "@query" with the highlighted candidate, and Up and Down move the
        /// highlight. Only when the picker is showing is the key consumed; otherwise Up in an empty
        /// composer edits the user's latest message, and every other key inserts its tab or moves
        /// the caret as before. Arrives as a command, so it never fires mid-composition — the input
        /// context keeps these keys while text is marked.
        ///
        /// Escape takes one step per press, innermost first: a marked composition finishes in the
        /// input context, then an open mention picker closes, then the owner ends the edit or the
        /// reply (`ComposerEditCommand.cancelEdit`).
        func textView(_ textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
            // A key that ended a composition was the input context's, not a picker or edit command.
            let isFromComposition =
                (textView as? ComposerPasteInterceptingTextView)?.isHandlingKeyFromComposition == true
            guard !isFromComposition, !textView.hasMarkedText() else { return false }
            if commandSelector == #selector(NSResponder.cancelOperation(_:)) {
                if sidebarSelectionEditor?.dismissForegroundViewer(in: textView.window) == true { return true }
                if applyMentionCommand(.dismiss, in: textView) { return true }
                return onEditCommand(.cancelEdit)
            }
            if let command = Self.mentionCommands[commandSelector], applyMentionCommand(command, in: textView) {
                return true
            }
            switch commandSelector {
            case #selector(NSResponder.moveUp(_:)):
                // Only an empty composer: with a draft, Up moves the caret between its lines.
                guard textView.string.isEmpty else { return false }
                return onEditCommand(.editLastMessage)
            default:
                return false
            }
        }

        /// The send shortcut. While an "@query" is open and has a candidate, Return completes the
        /// mention instead — a lone "@" must not go out as the message. Otherwise it sends.
        func handleReturnKeySend(in textView: NSTextView) {
            guard !applyMentionCommand(.accept, in: textView) else { return }
            onSend()
        }

        private func applyMentionCommand(_ command: ComposerMentionCommand, in textView: NSTextView) -> Bool {
            publishMentionContext(for: textView)
            if lastMentionContext != nil, onMentionCommand(command) {
                return true
            }
            publishSlashContext(for: textView)
            if lastSlashContext != nil, onSlashCommand(command) {
                return true
            }
            return false
        }

        /// Recompute the open mention query left of the caret and forward it upward when it
        /// changes, so the picker tracks both typing and caret moves.
        private func publishMentionContext(for textView: NSTextView) {
            let context = Self.mentionContext(in: textView)
            guard context != lastMentionContext else { return }
            lastMentionContext = context
            onMentionContextChange(context)
        }

        /// Recompute the open leading `/command` query when the caret sits inside it.
        private func publishSlashContext(for textView: NSTextView) {
            let context = Self.slashContext(in: textView)
            guard context != lastSlashContext else { return }
            lastSlashContext = context
            onSlashContextChange(context)
        }

        func synchronizeMentionContextScope(
            _ scope: WorkspaceState.ComposerDraftKey?,
            in textView: NSTextView
        ) {
            guard mentionContextScope != scope else { return }
            mentionContextScope = scope
            lastMentionContext = nil
            lastSlashContext = nil
            publishMentionContext(for: textView)
            publishSlashContext(for: textView)
        }

        private static func slashContext(in textView: NSTextView) -> ComposerSlashCommandContext? {
            let selection = textView.selectedRange()
            guard selection.length == 0 else { return nil }
            let full = textView.string
            guard let caret = Range(NSRange(location: selection.location, length: 0), in: full)?.lowerBound,
                let session = AgentSlashCommandQuery.active(in: full, upTo: caret)
            else { return nil }
            return ComposerSlashCommandContext(
                query: session.query,
                tokenRange: NSRange(session.tokenRange, in: full),
                followedByWhitespace: session.followedByWhitespace
            )
        }

        private static func mentionContext(in textView: NSTextView) -> ComposerMentionContext? {
            let selection = textView.selectedRange()
            guard selection.length == 0 else { return nil }
            let full = textView.string
            guard let caret = Range(NSRange(location: selection.location, length: 0), in: full)?.lowerBound,
                let session = ComposerMentionQuery.active(in: full, upTo: caret),
                !ComposerMentionQuery.looksLikeCompleteNpub(session.query)
            else { return nil }
            return ComposerMentionContext(query: session.query, tokenRange: NSRange(session.range, in: full))
        }

        func synchronizeMentionMarkers(in textView: NSTextView) {
            let desired = mentionSelections.wrappedValue
            guard ComposerMentionMarkerStore.selections(in: textView) != desired else { return }
            ComposerMentionMarkerStore.replaceAll(with: desired, in: textView)
            publishMentionSelections(for: textView)
        }

        private func publishMentionSelections(for textView: NSTextView) {
            let selections = ComposerMentionMarkerStore.selections(in: textView)
            if mentionSelections.wrappedValue != selections {
                mentionSelections.wrappedValue = selections
            }
        }

        func handleMediaPaste() -> Bool {
            let attachments = OutgoingMediaPasteboardReader.attachments(from: .general)
            guard !attachments.isEmpty else { return false }
            onPasteMedia(attachments)
            return true
        }

        @objc func clipViewChanged(_ notification: Notification) {
            guard let clip = notification.object as? NSClipView,
                let scrollView = clip.enclosingScrollView ?? (clip.superview as? NSScrollView)
            else { return }
            if notification.name == NSView.frameDidChangeNotification,
                let textView = scrollView.documentView as? NSTextView
            {
                // SwiftUI has applied the new viewport. Remeasure at its width and reconcile the
                // document height after the field shrinks, outside the representable update.
                DispatchQueue.main.async { [weak self, weak textView] in
                    guard let self, let textView else { return }
                    self.updateMeasuredHeight(for: textView)
                }
            } else {
                scroll?.update(from: scrollView)
            }
        }

        func updateMeasuredHeight(for textView: NSTextView) {
            guard let layoutManager = textView.layoutManager,
                let textContainer = textView.textContainer
            else { return }

            layoutManager.ensureLayout(for: textContainer)
            let usedHeight = layoutManager.usedRect(for: textContainer).height
            let insetHeight = textView.textContainerInset.height * 2
            let contentHeight = ceil(usedHeight + insetHeight)
            let exceedsCollapsedHeight = contentHeight > ComposerMessageInputMetrics.maxHeight
            if let scroll, scroll.exceedsCollapsedHeight != exceedsCollapsedHeight {
                scroll.exceedsCollapsedHeight = exceedsCollapsedHeight
            }
            // An overflowing draft can expand up to 16 lines or half the window (T08, M-190).
            let isExpandedField = maxHeight > ComposerMessageInputMetrics.maxHeight
            var cap = maxHeight
            if isExpandedField, let window = textView.window {
                cap = max(ComposerMessageInputMetrics.maxHeight, min(maxHeight, window.contentLayoutRect.height / 2))
            }
            let height = min(cap, max(ComposerMessageInputMetrics.minHeight, contentHeight))
            if abs(measuredHeight.wrappedValue - height) > 0.5 {
                measuredHeight.wrappedValue = height
            }
            // Past the cap the draft scrolls inside the field, and the field's knob says there is
            // more above or below.
            if let scrollView = textView.enclosingScrollView {
                let documentHeight = max(contentHeight, scrollView.contentView.bounds.height)
                if abs(textView.frame.height - documentHeight) > 0.5 {
                    textView.setFrameSize(NSSize(width: textView.frame.width, height: documentHeight))
                }
                scroll?.update(from: scrollView)
            }
        }
    }
}

@MainActor
enum ComposerMentionMarkerStore {
    private struct Repair {
        let oldRange: NSRange
        let selection: ComposerMentionSelection
    }

    static func add(_ selection: ComposerMentionSelection, to textView: NSTextView) {
        guard isExact(selection, in: textView.string), let storage = textView.textStorage else { return }
        storage.addAttribute(.composerMentionNpub, value: selection.npub, range: selection.range)
        storage.addAttribute(.composerMentionDisplayText, value: selection.displayText, range: selection.range)
        // The same treatment a rendered mention gets — bold, in the surrounding content color —
        // so a token looks the same while you are typing it as it will once it is sent.
        storage.addAttribute(
            .foregroundColor,
            value: WNNSColor.textPrimary,
            range: selection.range
        )
        storage.addAttribute(
            .font,
            value: ComposerMessageTextViewRepresentable.mentionFont,
            range: selection.range
        )
    }

    static func replaceAll(with selections: [ComposerMentionSelection], in textView: NSTextView) {
        guard let storage = textView.textStorage else { return }
        let fullRange = NSRange(location: 0, length: (textView.string as NSString).length)
        removeMarkers(in: fullRange, from: storage)
        for selection in selections {
            add(selection, to: textView)
        }
    }

    /// Reverts a range to plain typed text: the identity markers come off, and the styling `add`
    /// laid over them is *restored to the plain values* rather than removed.
    ///
    /// Restoring rather than removing is the whole point. With no `.foregroundColor` attribute at
    /// all, TextKit draws the run in opaque black — it does not fall back to the text view's
    /// `textColor` — which is invisible on the composer's `backgroundPrimary` field in dark
    /// appearance and fine in light, so the damage only shows in one of the two. `replaceAll`
    /// sweeps the *entire* storage before re-adding tokens, so one mention anywhere in a draft was
    /// enough to blank every character of it.
    ///
    /// The styling is still never maintained on its own: it is written only by `add` and reset
    /// wherever the markers are dropped, so it cannot drift from identity. Resetting these keys is
    /// safe over any range because the composer text view is plain text (`isRichText = false`), so
    /// the plain attributes are what every unstyled character already carries.
    private static func removeMarkers(in range: NSRange, from storage: NSTextStorage) {
        storage.removeAttribute(.composerMentionNpub, range: range)
        storage.removeAttribute(.composerMentionDisplayText, range: range)
        guard range.length > 0 else { return }
        storage.addAttributes(ComposerMessageTextViewRepresentable.plainTypingAttributes, range: range)
    }

    static func selections(in textView: NSTextView) -> [ComposerMentionSelection] {
        guard let storage = textView.textStorage else { return [] }
        let text = textView.string
        let fullRange = NSRange(location: 0, length: (text as NSString).length)
        guard fullRange.length > 0 else { return [] }
        var selections: [ComposerMentionSelection] = []
        var invalidRanges: [NSRange] = []
        var repairs: [Repair] = []
        storage.enumerateAttribute(.composerMentionNpub, in: fullRange) { value, range, _ in
            guard let npub = value as? String,
                let displayText = storage.attribute(
                    .composerMentionDisplayText,
                    at: range.location,
                    effectiveRange: nil
                ) as? String,
                let normalizedRange = normalizedRange(
                    for: displayText,
                    within: range,
                    in: text
                )
            else {
                invalidRanges.append(range)
                return
            }
            let selection = ComposerMentionSelection(
                range: normalizedRange,
                displayText: displayText,
                npub: npub
            )
            selections.append(selection)
            if normalizedRange != range {
                repairs.append(Repair(oldRange: range, selection: selection))
            }
        }
        guard !invalidRanges.isEmpty || !repairs.isEmpty else {
            return selections.sorted { $0.location < $1.location }
        }
        storage.beginEditing()
        for range in invalidRanges + repairs.map(\.oldRange) {
            removeMarkers(in: range, from: storage)
        }
        for repair in repairs {
            add(repair.selection, to: textView)
        }
        storage.endEditing()
        return selections.sorted { $0.location < $1.location }
    }

    private static func normalizedRange(
        for displayText: String,
        within attributedRange: NSRange,
        in text: String
    ) -> NSRange? {
        let nsText = text as NSString
        guard attributedRange.location >= 0,
            attributedRange.length > 0,
            NSMaxRange(attributedRange) <= nsText.length
        else { return nil }
        if nsText.substring(with: attributedRange) == displayText,
            ComposerMentionCanonicalizer.isValidVisibleMention(attributedRange, in: text)
        {
            return attributedRange
        }
        let first = nsText.range(of: displayText, options: [], range: attributedRange)
        guard first.location != NSNotFound,
            ComposerMentionCanonicalizer.isValidVisibleMention(first, in: text)
        else { return nil }
        let remainingLocation = NSMaxRange(first)
        if remainingLocation < NSMaxRange(attributedRange) {
            let remaining = NSRange(
                location: remainingLocation,
                length: NSMaxRange(attributedRange) - remainingLocation
            )
            guard nsText.range(of: displayText, options: [], range: remaining).location == NSNotFound else {
                return nil
            }
        }
        return first
    }

    private static func isExact(_ selection: ComposerMentionSelection, in text: String) -> Bool {
        selection.location >= 0
            && selection.length > 0
            && NSMaxRange(selection.range) <= (text as NSString).length
            && (text as NSString).substring(with: selection.range) == selection.displayText
            && ComposerMentionCanonicalizer.isValidVisibleMention(selection.range, in: text)
    }
}

private extension NSAttributedString.Key {
    static let composerMentionNpub = NSAttributedString.Key("whitenoise.composerMentionNpub")
    static let composerMentionDisplayText = NSAttributedString.Key("whitenoise.composerMentionDisplayText")
}

final class ComposerPasteInterceptingTextView: NSTextView {
    var mediaPasteHandler: (() -> Bool)?
    var returnKeySendHandler: (() -> Void)?
    var windowAttachHandler: (() -> Void)?
    var windowResizeHandler: (() -> Void)?
    /// Whether the key being handled arrived while text was marked. The input context ends the
    /// composition before the key's command reaches the delegate, so `hasMarkedText()` is
    /// already false by then.
    private(set) var isHandlingKeyFromComposition = false

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        NotificationCenter.default.removeObserver(self, name: NSWindow.didResizeNotification, object: nil)
        if let window {
            NotificationCenter.default.addObserver(
                self, selector: #selector(windowResized), name: NSWindow.didResizeNotification, object: window)
        }
        windowAttachHandler?()
    }

    @objc private func windowResized() {
        windowResizeHandler?()
    }

    override func paste(_ sender: Any?) {
        if mediaPasteHandler?() == true {
            return
        }
        super.paste(sender)
    }

    override func keyDown(with event: NSEvent) {
        isHandlingKeyFromComposition = hasMarkedText()
        defer { isHandlingKeyFromComposition = false }
        guard event.charactersIgnoringModifiers == "\r" || event.charactersIgnoringModifiers == "\n" else {
            super.keyDown(with: event)
            return
        }

        // While a composition is marked, Return belongs to the input context — it commits the
        // pending candidate, so forwarding it must win over the send shortcut.
        if hasMarkedText() {
            super.keyDown(with: event)
            return
        }

        switch ComposerKeyboardShortcutPolicy.returnKeyAction(for: event.modifierFlags) {
        case .send:
            returnKeySendHandler?()
        case .insertLineBreak:
            insertNewlineIgnoringFieldEditor(nil)
        case .deferToSystem:
            super.keyDown(with: event)
        }
    }
}
