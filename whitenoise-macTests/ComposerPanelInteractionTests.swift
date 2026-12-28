import AppKit
import MarmotKit
import SwiftUI
import Testing

@testable import whitenoise_mac

/// Exercise the composer panels in an isolated unit-test window.
@Suite(.serialized) @MainActor struct ComposerPanelInteractionTests {
    @Test func attachmentKeysChooseOnlyAvailableActionsAndLeaveModifiedReturnForTyping() async throws {
        guard #available(macOS 26, *) else { return }
        let state = AttachmentMenuState()
        let size = CGSize(width: 240, height: 180)
        let host = HostedViewWindow(AttachmentMenuFixture(state: state), size: size)
        defer { host.close() }
        let open = CGPoint(x: size.width / 2, y: size.height - 18)

        host.click(at: open)
        #expect(await host.settle { state.options != nil })
        #expect(state.options == [.files, .customEmoji, .poll])
        let menu = try #require(Self.subview(ComposerSurfaceEventMonitor.MonitorView.self, in: host.window.contentView))
        let down = try Self.key(125, "\u{F701}", in: host.window)
        let enter = try Self.key(36, "\r", in: host.window)
        #expect(menu.onKeyDown(down))
        #expect(state.highlight == .files)
        #expect(menu.onKeyDown(down))
        #expect(state.highlight == .customEmoji)
        #expect(menu.onKeyDown(enter))
        #expect(await host.settle { state.actions == [.customEmoji] && state.options == nil })
        #expect(state.chosen == nil)

        for modifier: NSEvent.ModifierFlags in [.shift, .option, .control, .command] {
            host.click(at: open)
            #expect(await host.settle { state.options != nil })
            let reopened = try #require(
                Self.subview(ComposerSurfaceEventMonitor.MonitorView.self, in: host.window.contentView))
            #expect(reopened.onKeyDown(down))
            #expect(!reopened.onKeyDown(try Self.key(36, "\r", modifiers: modifier, in: host.window)))
            #expect(await host.settle { state.options == nil })
            #expect(state.actions == [.customEmoji])
        }
    }

    @Test func aMessageMenuDismissesTheAttachmentPanelOnlyInItsOwnWindow() async throws {
        guard #available(macOS 26, *) else { return }
        let state = AttachmentMenuState()
        let host = HostedViewWindow(AttachmentMenuFixture(state: state), size: CGSize(width: 240, height: 180))
        defer { host.close() }
        state.options = [.files]
        try #require(
            await host.settle {
                Self.subview(ComposerSurfaceEventMonitor.MonitorView.self, in: host.window.contentView) != nil
            })

        NotificationCenter.default.post(name: .messageContextMenuWillOpen, object: NSWindow())
        #expect(state.options == [.files])
        NotificationCenter.default.post(name: .messageContextMenuWillOpen, object: host.window)
        #expect(await host.settle { state.options == nil })
        #expect(state.actions.isEmpty)
    }

    @Test func aMessageMenuDismissesTheGlassPickerOnlyAfterItsConfirmationEnds() async throws {
        let state = EmojiPanelState()
        let host = HostedViewWindow(
            EmojiPanelFixture(state: state) { Text(verbatim: "Picker").frame(width: 120, height: 60) },
            size: CGSize(width: 700, height: 600))
        defer { host.close() }
        state.isOpen = true
        try #require(await host.settle { host.window.childWindows?.isEmpty == false })
        let panel = try #require(host.window.childWindows?.first)

        NotificationCenter.default.post(name: .messageContextMenuWillOpen, object: NSWindow())
        #expect(state.isOpen)
        let sheet = OffscreenTestWindow.beginPanelSheet(on: panel)
        defer { if panel.attachedSheet === sheet { panel.endSheet(sheet) } }
        try #require(await host.settle { panel.attachedSheet === sheet })
        NotificationCenter.default.post(name: .messageContextMenuWillOpen, object: host.window)
        #expect(state.isOpen)
        #expect(panel.attachedSheet === sheet)

        panel.endSheet(sheet)
        try #require(await host.settle { panel.attachedSheet == nil })
        #expect(state.isOpen)
        NotificationCenter.default.post(name: .messageContextMenuWillOpen, object: host.window)
        #expect(await host.settle { !state.isOpen && host.window.childWindows?.isEmpty != false })
    }

    @Test func closingGlassPickerEndsItsAttachedConfirmationSheetAndReleasesContent() async throws {
        let state = EmojiPanelState()
        let host = HostedViewWindow(
            EmojiPanelFixture(state: state) { Text(verbatim: "Picker").frame(width: 120, height: 60) },
            size: CGSize(width: 700, height: 600))
        defer { host.close() }
        state.isOpen = true
        try #require(await host.settle { host.window.childWindows?.isEmpty == false })
        let panel = try #require(host.window.childWindows?.first)

        let sheet = OffscreenTestWindow.beginPanelSheet(on: panel)
        defer { if panel.attachedSheet === sheet { panel.endSheet(sheet) } }
        try #require(await host.settle { panel.attachedSheet === sheet })
        // Watch through the picker's fade-in. AppKit can move all three windows onto the desktop.
        let screens = NSScreen.screens.map(\.frame)
        let exposed = await host.settle(timeout: .milliseconds(300)) {
            [sheet, panel, host.window].contains { window in
                (window.alphaValue > 0 || !window.ignoresMouseEvents)
                    && screens.contains { $0.intersects(window.frame) }
            }
        }
        #expect(!exposed)
        #expect(panel.attachedSheet === sheet)

        state.isOpen = false
        #expect(
            await host.settle {
                panel.attachedSheet == nil && panel.sheets.isEmpty && panel.contentView == nil
                    && host.window.childWindows?.isEmpty != false
            })
    }

    @Test func aMessagePickerInASmallWindowKeepsItsFullContentsReachable() async throws {
        let state = EmojiPanelState()
        let host = HostedViewWindow(
            SmallMessagePanelFixture(state: state), size: CGSize(width: 240, height: 200))
        defer { host.close() }
        state.isOpen = true
        try #require(await host.settle { host.window.childWindows?.first != nil })
        let panel = try #require(host.window.childWindows?.first)
        let available = host.window.convertToScreen(host.window.contentLayoutRect)
        #expect(available.contains(panel.frame))
        let scroll = try #require(Self.subview(NSScrollView.self, in: panel.contentView))
        let document = try #require(scroll.documentView)
        #expect(document.frame.width > panel.frame.width)
        #expect(document.frame.height > panel.frame.height)

        // Reach the opposite corners of the same picker without moving the popup over another pane.
        for corner in [
            CGRect(x: document.bounds.minX, y: document.bounds.minY, width: 1, height: 1),
            CGRect(x: document.bounds.maxX - 1, y: document.bounds.maxY - 1, width: 1, height: 1),
        ] {
            document.scrollToVisible(corner)
            #expect(scroll.documentVisibleRect.contains(corner))
        }
        #expect(state.isOpen)
    }

    @Test func detachingARetainedMessageAnchorClearsItsPresentation() async throws {
        let host = HostedViewWindow(Text(verbatim: "Conversation"), size: CGSize(width: 400, height: 300))
        defer { host.close() }
        let anchor = ComposerGlassWindow<Text>.AnchorView(frame: CGRect(x: 40, y: 80, width: 100, height: 30))
        let coordinator = ComposerGlassWindow<Text>.Coordinator()
        var isOpen = true
        coordinator.onOutsideClick = { isOpen = false }
        coordinator.messagePlacement = .beside(.trailing)
        coordinator.closesOnScroll = true
        anchor.coordinator = coordinator
        let scroll = TranscriptScrollView(frame: CGRect(x: 0, y: 0, width: 400, height: 300))
        scroll.documentView = NSView(frame: scroll.bounds)
        host.window.contentView?.addSubview(scroll)
        scroll.documentView?.addSubview(anchor)
        scroll.setKnobBand(top: 0, bottom: 110)

        coordinator.show(
            AnyView(Text(verbatim: "Picker").frame(width: 200, height: 220)), from: anchor, pageOpacity: 0.9)
        let panel = try #require(host.window.childWindows?.first)
        // The fallback transcript has no fade wrapper. The visible panel ends above its composer.
        let bottom = host.window.convertToScreen(scroll.convert(scroll.bounds, to: nil)).minY + 110
        #expect(panel.frame.minY >= bottom)
        anchor.removeFromSuperview()
        #expect(await host.settle { !isOpen && host.window.childWindows?.contains(panel) != true })
    }

    @Test func floatingEmojiPickerClearsSearchBeforeDismissingWithoutAnInsertion() async throws {
        let state = EmojiPanelState()
        let size = CGSize(width: 700, height: 600)
        let host = HostedViewWindow(
            EmojiPanelFixture(state: state) {
                ChatEmojiPicker(quickReactions: ["🐾"], onEditQuickReactions: {}, onDismiss: { state.isOpen = false }) {
                    state.insertions.append($0)
                }
            }, size: size)
        defer { host.close() }

        state.isOpen = true
        #expect(await host.settle { host.window.childWindows?.isEmpty == false })
        let panel = try #require(host.window.childWindows?.first)
        #expect(panel.parent === host.window)
        #expect(host.window.frame.insetBy(dx: -1, dy: -1).contains(panel.frame))
        let escape = try Self.key(53, "\u{1B}", in: panel)
        #expect(await host.settle { panel.firstResponder is NSTextView })
        let search = try #require(panel.firstResponder as? NSTextView)
        search.insertText("party", replacementRange: search.selectedRange())
        #expect(search.string == "party")
        NSApp.sendEvent(escape)
        #expect(
            await host.settle {
                guard let currentSearch = Self.subview(NSTextField.self, in: panel.contentView),
                    let editor = panel.firstResponder as? NSTextView, currentSearch.currentEditor() === editor
                else { return false }
                return currentSearch.stringValue.isEmpty && editor.string.isEmpty
            })
        #expect(state.isOpen)

        NSApp.sendEvent(escape)
        #expect(await host.settle { !state.isOpen })
        #expect(host.window.childWindows?.isEmpty != false)
        #expect(state.insertions.isEmpty)
    }

    @Test func emojiSetsKeepsAddressFocusWhenClearingSearchAndFocusesTheGridOnReturn() async throws {
        let library = EmojiSetLibrary(accountRef: "account", runtime: nil)
        let state = EmojiPanelState()
        let host = HostedViewWindow(
            EmojiPanelFixture(state: state) {
                ChatEmojiPicker(
                    custom: CustomEmojiPickerContent(sendables: { [] }, emojiSets: library, chatImages: nil),
                    onDismiss: { state.isOpen = false }, onPick: { state.insertions.append($0) }
                )
            },
            size: CGSize(width: 700, height: 600)
        )
        defer { host.close() }
        state.isOpen = true
        #expect(await host.settle { host.window.childWindows?.isEmpty == false })
        let panel = try #require(host.window.childWindows?.first)
        let bounds = try #require(panel.contentView?.bounds)
        #expect(await host.settle { panel.firstResponder is NSTextView })
        // The Emoji Sets button is at the trailing end of the bottom rail.
        host.click(at: CGPoint(x: bounds.width - 22.5, y: bounds.height - 20.5), in: panel)
        #expect(
            await host.settle {
                Self.subview(NSTextField.self, in: panel.contentView) {
                    $0.placeholderString == L10n.string("Emoji set address")
                } != nil
            })
        let search = try #require(
            Self.subview(NSTextField.self, in: panel.contentView) {
                $0.placeholderString == L10n.string("Search emoji sets or paste an npub")
            })
        let address = try #require(
            Self.subview(NSTextField.self, in: panel.contentView) {
                $0.placeholderString == L10n.string("Emoji set address")
            })
        #expect(panel.makeFirstResponder(search))
        let searchEditor = try #require(search.currentEditor() as? NSTextView)
        searchEditor.insertText("party", replacementRange: searchEditor.selectedRange())
        #expect(panel.makeFirstResponder(address))
        #expect(search.stringValue == "party")
        let addressEditor = try #require(address.currentEditor() as? NSTextView)
        addressEditor.insertText("my unfinished address", replacementRange: addressEditor.selectedRange())

        let escape = try Self.key(53, "\u{1B}", in: panel)
        NSApp.sendEvent(escape)
        #expect(
            await host.settle {
                Self.subview(NSTextField.self, in: panel.contentView) {
                    $0.placeholderString == L10n.string("Search emoji sets or paste an npub")
                }?.stringValue == ""
            })
        #expect(state.isOpen)
        #expect(panel.firstResponder === addressEditor)
        #expect(addressEditor.string == "my unfinished address")

        let emptyWidth = search.bounds.width
        #expect(panel.makeFirstResponder(search))
        let activeSearch = try #require(search.currentEditor() as? NSTextView)
        activeSearch.insertText("party", replacementRange: activeSearch.selectedRange())
        #expect(await host.settle { search.bounds.width < emptyWidth })
        #expect(panel.makeFirstResponder(address))
        Self.clickClearSearch(nextTo: search, in: panel, host: host)
        #expect(await host.settle { search.bounds.width == emptyWidth })
        #expect(search.stringValue.isEmpty)
        let refocused = try #require(search.currentEditor() as? NSTextView)
        #expect(panel.firstResponder === refocused)
        #expect(refocused.string.isEmpty)
        #expect(address.stringValue == "my unfinished address")
        NSApp.sendEvent(escape)
        #expect(
            await host.settle {
                guard
                    let gridSearch = Self.subview(
                        NSTextField.self, in: panel.contentView,
                        matching: {
                            $0.placeholderString == L10n.string("Search emoji")
                        }), let editor = panel.firstResponder as? NSTextView
                else { return false }
                return gridSearch.currentEditor() === editor
            })
        #expect(state.isOpen)
    }

    @Test func stagedRecordingIgnoresReturnAndOnlySendsOnItsOwnButton() async throws {
        var sent = 0
        var discarded = 0
        let take = PendingMediaAttachment(
            fileName: "voice-note.m4a", mediaType: "audio/mp4", data: Data([0]), dim: nil,
            durationSeconds: 4, waveformSamples: [0.2, 0.7, 0.4], isVoiceMessage: true)
        let size = CGSize(width: 440, height: 56)
        let host = HostedViewWindow(
            VoiceMessageDraftComposerView(
                attachment: take, isSending: false, canSend: true, sendHelp: L10n.string("Send"),
                onDiscard: { discarded += 1 }, onSend: { sent += 1 }
            )
            .frame(width: size.width), size: size)
        defer { host.close() }
        host.window.makeFirstResponder(host.window.contentView)
        let enter = try Self.key(36, "\r", in: host.window)
        #expect(!host.window.performKeyEquivalent(with: enter))
        #expect(sent == 0)
        host.click(at: CGPoint(x: size.width - 18, y: size.height / 2))
        #expect(await host.settle { sent == 1 })
        #expect(discarded == 0)
    }

    @Test func choosingBetweenTwoMembersNamedAlexInsertsTheSelectedAccount() async throws {
        let candidates = ["1", "2"].map { id in
            ComposerMentionCandidate(
                details: GroupMemberDetailsFfi(
                    memberIdHex: String(repeating: id, count: 64), account: nil, local: false,
                    isAdmin: false, isSelf: false, npub: "npub1-member-\(id)", displayName: "Alex"))
        }
        let editor = NSTextView()
        editor.string = "Hi @Al"
        let scope = WorkspaceState.ComposerDraftKey(accountId: "account", chatId: "group")
        let context = ComposerMentionContext(query: "Al", tokenRange: NSRange(location: 3, length: 3))
        let coordinator = ComposerMessageTextViewRepresentable.Coordinator(
            text: .constant(editor.string), measuredHeight: .constant(0), mentionSelections: .constant([]),
            mentionContextScope: scope, onPasteMedia: { _ in }, onSend: {})
        let size = CGSize(width: 300, height: ComposerMentionPickerMetrics.height(forRows: 2))
        let host = HostedViewWindow(
            ComposerMentionPicker(candidates: candidates, highlightedIndex: 0, onHighlight: { _ in }) { candidate in
                coordinator.insertMentionIfNeeded(
                    ComposerMentionInsertion(scope: scope, context: context, candidate: candidate), into: editor)
            }, size: size)
        defer { host.close() }
        host.click(at: CGPoint(x: 90, y: size.height - ComposerMentionPickerMetrics.rowHeight / 2))
        #expect(await host.settle { editor.string == "Hi @Alex " })
        #expect(ComposerMentionMarkerStore.selections(in: editor).map(\.npub) == [candidates[1].npub])
    }

    private static func clickClearSearch(nextTo field: NSTextField, in panel: NSWindow, host: HostedViewWindow) {
        let frame = field.convert(field.bounds, to: nil)
        // The trailing clear glyph follows the field, with six points of spacing.
        host.click(at: CGPoint(x: frame.maxX + 12, y: panel.frame.height - frame.midY), in: panel)
    }

    private static func key(
        _ code: UInt16, _ text: String, modifiers: NSEvent.ModifierFlags = [], in window: NSWindow
    ) throws -> NSEvent {
        try #require(
            NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: modifiers,
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                context: nil, characters: text, charactersIgnoringModifiers: text, isARepeat: false, keyCode: code))
    }

    private static func subview<T: NSView>(
        _ type: T.Type, in root: NSView?, matching predicate: @escaping (T) -> Bool = { _ in true }
    ) -> T? {
        guard let root else { return nil }
        if let match = root as? T, predicate(match) { return match }
        return root.subviews.lazy.compactMap { subview(type, in: $0, matching: predicate) }.first
    }
}

@MainActor @Observable private final class AttachmentMenuState {
    var options: [ComposerAttachmentOption]?
    var chosen: ComposerAttachmentOption?
    var highlight: ComposerAttachmentOption?
    var actions: [ComposerAttachmentOption] = []

    func close() {
        highlight = nil
        options = nil
    }
}

private struct AttachmentMenuFixture: View {
    @Bindable var state: AttachmentMenuState

    var body: some View {
        VStack(spacing: 0) {
            Spacer()
            if let options = state.options {
                ComposerAttachmentPanel(
                    options: options, highlighted: $state.highlight,
                    onSelect: {
                        state.close()
                        state.chosen = $0
                    }, onClose: state.close)
            }
            ComposerAttachmentMenu(
                giphyAPIKey: nil, isDisabled: false, onAttachFiles: { state.actions.append(.files) }, sendGIF: { _ in },
                onCustomEmoji: { state.actions.append(.customEmoji) }, onCreatePoll: { state.actions.append(.poll) },
                menuRequest: $state.options, chosenOption: $state.chosen, closeMenu: state.close)
        }
        .frame(width: 240, height: 180)
    }
}

@MainActor @Observable private final class EmojiPanelState {
    var isOpen = false
    var insertions: [String] = []
}

private struct SmallMessagePanelFixture: View {
    let state: EmojiPanelState

    var body: some View {
        Text(verbatim: "Message")
            .messageGlassPanel(
                isPresented: state.isOpen, isOutgoing: false,
                onClose: { state.isOpen = false },
                content: { ChatEmojiPicker(onPick: { state.insertions.append($0) }) }
            )
    }
}

private struct EmojiPanelFixture<Content: View>: View {
    let state: EmojiPanelState
    @ViewBuilder let content: () -> Content

    var body: some View {
        VStack {
            Spacer()
            ComposerGlassWindow(isPresented: state.isOpen, pageOpacity: 0.9, onOutsideClick: { state.isOpen = false }) {
                content()
            }
            .frame(width: 330, height: 350)
        }
        .frame(width: 700, height: 600)
    }
}
