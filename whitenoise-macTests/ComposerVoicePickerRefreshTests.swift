import AppKit
import MarmotKit
import SwiftUI
import Testing

@testable import whitenoise_mac

/// Focused behavioral and interaction checks for the native macOS composer, voice/dictation, and
/// picker refresh (#1102, #1103, #1118).
///
/// `.serialized` and `@MainActor` because hosting drives AppKit windows and key equivalents.
@Suite(.serialized) @MainActor struct ComposerVoicePickerRefreshTests {
    // MARK: - Composer typography & mentions (#1102)

    @Test func composerTextViewUsesNativeBodyTypographyAndBoldMentions() {
        let bodyFont = NSFont.preferredFont(forTextStyle: .body, options: [:])
        let typingFont = ComposerMessageTextViewRepresentable.typingFont
        let mentionFont = ComposerMessageTextViewRepresentable.mentionFont

        #expect(typingFont == bodyFont)
        #expect(mentionFont.pointSize == typingFont.pointSize)
        #expect(
            NSFontManager.shared.weight(of: mentionFont) > NSFontManager.shared.weight(of: typingFont),
            "mention tokens must remain heavier than plain body typing"
        )

        let plainColor = ComposerMessageTextViewRepresentable.plainTypingAttributes[.foregroundColor] as? NSColor
        #expect(plainColor == WNNSColor.textPrimary)
    }

    @Test func unfocusedComposerKeepsNativeSelectionAttributesAndLayoutManager() async throws {
        var draft = "First line.\n\nSecond line."
        var measuredHeight: CGFloat = 22
        var mentionSelections: [ComposerMentionSelection] = []
        let caret = ComposerCaretTracker()
        let host = HostedViewWindow(
            ComposerMessageTextViewRepresentable(
                text: Binding(get: { draft }, set: { draft = $0 }),
                measuredHeight: Binding(get: { measuredHeight }, set: { measuredHeight = $0 }),
                emojiInsertion: nil,
                onEmojiInsertionConsumed: { _ in },
                mentionInsertion: nil,
                onMentionInsertionConsumed: { _ in },
                mentionSelections: Binding(get: { mentionSelections }, set: { mentionSelections = $0 }),
                mentionContextScope: nil,
                onMentionContextChange: { _ in },
                onMentionCommand: { _ in false },
                onPasteMedia: { _ in },
                onSend: {},
                caret: caret
            )
            .frame(width: 360, height: 80),
            size: CGSize(width: 360, height: 80)
        )
        defer { host.close() }

        #expect(await host.settle { caret.textView != nil })
        let textView = try #require(caret.textView)
        let nativeDefaults = NSTextView().selectedTextAttributes

        #expect(
            textView.selectedTextAttributes[.backgroundColor] as? NSColor
                == nativeDefaults[.backgroundColor] as? NSColor
        )
        #expect(
            textView.selectedTextAttributes[.foregroundColor] as? NSColor
                == nativeDefaults[.foregroundColor] as? NSColor
        )
        #expect(textView.layoutManager.map { type(of: $0) == NSLayoutManager.self } == true)
    }

    @Test func replyContextCancelButtonInvokesCancelCallback() async throws {
        var didCancel = false
        let size = CGSize(width: 420, height: 64)
        let host = HostedViewWindow(
            ReplyComposerContextView(
                context: MessageReplyContext(targetMessageId: "m1", senderName: "Alice", body: "Quoted message"),
                cancel: { didCancel = true }
            )
            .frame(width: size.width, height: size.height, alignment: .top),
            size: size
        )
        defer { host.close() }

        // The ✕ disc sits in the card's top trailing corner, 4 pt in: a 24 pt hit target flush with
        // the corner.
        host.click(at: CGPoint(x: size.width - 12, y: 12))
        #expect(await host.settle { didCancel })
    }

    // MARK: - Voice recording (#1103)

    @Test func voiceRecordingBarDrawsAndSendsWhenSendIsClicked() async throws {
        var didSend = false
        var didCancel = false
        let size = CGSize(width: 440, height: 56)
        let host = HostedViewWindow(
            VoiceRecordingComposerView(
                samples: [0.3, 0.7, 0.5, 0.9, 0.4],
                durationSeconds: 5.0,
                onCancel: { didCancel = true },
                onSend: { didSend = true }
            )
            .frame(width: size.width),
            size: size
        )
        defer { host.close() }

        let drawn = try #require(await host.steadyDrawing())
        #expect(DrawnText.contains("0:05", in: drawn), "read: \(DrawnText.recognized(in: drawn))")

        // Send is the trailing capsule; Cancel stands to its left.
        host.click(at: CGPoint(x: size.width - 20, y: size.height / 2))
        #expect(await host.settle { didSend })
        #expect(!didCancel)
    }

    @Test func voiceRecordingEscapeMonitorStopsRecordingOnBareEscapeOnly() async throws {
        var stops = 0
        let host = HostedViewWindow(
            VoiceRecordingComposerView(
                samples: [0.3, 0.7],
                durationSeconds: 2.0,
                claimsEscape: true,
                onStop: { stops += 1 },
                onCancel: {},
                onSend: {}
            )
            .frame(width: 440),
            size: CGSize(width: 440, height: 56)
        )
        defer { host.close() }

        let monitor = try #require(
            Self.firstSubview(of: WindowEscapeKeyMonitor.MonitorView.self, in: host.window.contentView))
        let bareEscape = try #require(
            NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: host.window.windowNumber, context: nil, characters: "\u{1B}",
                charactersIgnoringModifiers: "\u{1B}", isARepeat: false, keyCode: ComposerSurfaceKey.escape))
        let cmdEscape = try #require(
            NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: .command,
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: host.window.windowNumber, context: nil,
                characters: "\u{1B}", charactersIgnoringModifiers: "\u{1B}", isARepeat: false,
                keyCode: ComposerSurfaceKey.escape))

        #expect(!monitor.handle(cmdEscape))
        #expect(stops == 0)

        let sheet = NSPanel(contentRect: .zero, styleMask: [.titled], backing: .buffered, defer: false)
        sheet.animationBehavior = .none
        host.window.beginSheet(sheet, completionHandler: nil)
        defer { if host.window.attachedSheet === sheet { host.window.endSheet(sheet) } }
        try #require(await host.settle { host.window.attachedSheet === sheet })
        #expect(!monitor.handle(bareEscape))
        #expect(stops == 0)

        host.window.endSheet(sheet)
        try #require(await host.settle { host.window.attachedSheet == nil })
        let overlayToken = WindowEscapeKeyMonitor.registerTransientOverlay(in: host.window)
        #expect(!monitor.handle(bareEscape))
        #expect(stops == 0)
        WindowEscapeKeyMonitor.unregisterTransientOverlay(overlayToken, in: host.window)

        #expect(monitor.handle(bareEscape))
        #expect(stops == 1)
    }

    private static func firstSubview<T: NSView>(of type: T.Type, in root: NSView?) -> T? {
        guard let root else { return nil }
        if let match = root as? T { return match }
        for child in root.subviews {
            if let match = firstSubview(of: type, in: child) { return match }
        }
        return nil
    }

    @Test func emojiPickerModelTracksCompletedQueryToAvoidPrematureEmptyState() async {
        let model = ChatEmojiPickerModel()
        #expect(model.completedQuery.isEmpty)

        await model.load()
        await model.search(query: "  fire  ")
        #expect(model.completedQuery == "fire")

        await model.search(query: "   ")
        #expect(model.completedQuery.isEmpty)
        #expect(model.searchResults.isEmpty)
    }

    @Test func giphySearchViewDisplaysDisclosureAndPoweredByAttribution() async throws {
        let model = GiphySearchViewModel(search: { _ in [] }, send: { _ in })
        let size = CGSize(width: 400, height: 460)
        let host = HostedViewWindow(GiphySearchView(model: model, onDismiss: {}), size: size)
        defer { host.close() }

        let drawn = try #require(await host.steadyDrawing())
        #expect(
            DrawnText.contains("Your search and IP address are sent to GIPHY", in: drawn),
            "read: \(DrawnText.recognized(in: drawn))"
        )
        #expect(
            DrawnText.contains("Powered by", in: drawn),
            "read: \(DrawnText.recognized(in: drawn))"
        )
    }

    /// Pressing Escape clears a non-empty GIPHY query first even when focus is not in the search
    /// field, and only dismisses once the query is empty (C13).
    @Test func giphyEscapeClearsQueryFirstEvenWithoutSearchFieldFocusThenDismisses() async throws {
        var didDismiss = false
        let model = GiphySearchViewModel(search: { _ in [] }, send: { _ in })
        model.query = "marmot"

        let size = CGSize(width: 400, height: 460)
        let host = HostedViewWindow(
            GiphySearchView(model: model, onDismiss: { didDismiss = true }),
            size: size
        )
        defer { host.close() }

        // Move first responder away from the text field onto the window content view.
        host.window.makeFirstResponder(host.window.contentView)
        _ = await host.settle(timeout: .milliseconds(100)) { false }

        let escapeEvent = try #require(
            NSEvent.keyEvent(
                with: .keyDown,
                location: .zero,
                modifierFlags: [],
                timestamp: 0,
                windowNumber: host.window.windowNumber,
                context: nil,
                characters: "\u{1b}",
                charactersIgnoringModifiers: "\u{1b}",
                isARepeat: false,
                keyCode: 53
            )
        )

        #expect(host.window.performKeyEquivalent(with: escapeEvent))
        #expect(await host.settle { model.query.isEmpty })
        #expect(!didDismiss)

        #expect(host.window.performKeyEquivalent(with: escapeEvent))
        #expect(await host.settle { didDismiss })
    }

    /// Submitting an invalid poll displays the validation explanation visibly above the Send
    /// footer even when the form sections could scroll away.
    @Test func pollComposerInvalidSendShowsVisibleValidationMessageAboveFooter() async throws {
        var didSend = false
        let size = CGSize(width: 440, height: 460)
        let host = HostedViewWindow(
            PollComposerSheet(onSend: { _ in didSend = true }, onCancel: {}),
            size: size
        )
        defer { host.close() }

        let returnEvent = try #require(
            NSEvent.keyEvent(
                with: .keyDown,
                location: .zero,
                modifierFlags: [],
                timestamp: 0,
                windowNumber: host.window.windowNumber,
                context: nil,
                characters: "\r",
                charactersIgnoringModifiers: "\r",
                isARepeat: false,
                keyCode: 36
            )
        )

        _ = host.window.performKeyEquivalent(with: returnEvent)
        let drawn = try #require(await host.steadyDrawing())
        #expect(!didSend)
        #expect(
            DrawnText.contains(L10n.string("Enter a question."), in: drawn),
            "read: \(DrawnText.recognized(in: drawn))"
        )
    }
}
