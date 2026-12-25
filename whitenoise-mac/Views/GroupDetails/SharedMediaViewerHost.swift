//
//  SharedMediaViewerHost.swift
//  whitenoise-mac
//
//  Where the shared-media viewer is drawn: over the whole window — chat list, conversation, Chat
//  Info and the window's own toolbar and buttons — rather than inside the pane that opened it.
//  Chat Info asks for it; the window's root shell draws it and hides the window chrome under it.
//

import AppKit
import MarmotKit
import SwiftUI

/// Who sent a photo or video, as the viewer's top bar names them.
struct SharedMediaViewerSender: Hashable {
    let accountIdHex: String
    let displayName: String
    let pictureURL: URL?
}

extension SharedMediaViewerSender {
    /// Someone known from their cached profile.
    init(accountIdHex: String, profile: WorkspaceState.ResolvedPeerFFI, nicknames: ContactNicknames) {
        let name = nicknames.displayName(
            forContactAccountIdHex: accountIdHex, published: PublishedName.resolve(profile))
        self.init(
            accountIdHex: accountIdHex,
            displayName: name ?? DisplayText.short(accountIdHex),
            pictureURL: RemoteImageURLPolicy.sanitizedURL(from: profile.profilePicture)
        )
    }

    /// Everyone the app can already name, by lowercased account id.
    static func known(
        profiles: [String: WorkspaceState.CachedPeerProfile], nicknames: ContactNicknames
    ) -> [String: SharedMediaViewerSender] {
        var senders: [String: SharedMediaViewerSender] = [:]
        for accountID in nicknames.contactAccountIdsHex {
            senders[accountID] = SharedMediaViewerSender(
                accountIdHex: accountID, profile: .init(), nicknames: nicknames)
        }
        for (accountID, cached) in profiles {
            senders[accountID.lowercased()] = SharedMediaViewerSender(
                accountIdHex: accountID, profile: cached.resolved, nicknames: nicknames)
        }
        return senders
    }
}

/// The viewer that is open in one messenger window, if any. Owned by the window's root shell, which
/// draws it above the split view; the conversation opens and closes it.
@MainActor
@Observable
final class SharedMediaViewerHost {
    struct Content: Identifiable {
        let presentation: SharedMediaViewerPresentation
        let model: any RetainedAttachmentProviding
        /// Senders known when the viewer opened, keyed by account id hex.
        let senders: [String: SharedMediaViewerSender]
        let onShowInChat: ((RetainedAttachmentItem) -> Void)?

        var id: String { presentation.id }
    }

    private(set) var content: Content?
    @ObservationIgnored fileprivate weak var windowButtons: SharedMediaViewerWindowButtons.ButtonsView?

    func present(
        _ presentation: SharedMediaViewerPresentation,
        model: any RetainedAttachmentProviding,
        senders: [String: SharedMediaViewerSender],
        onShowInChat: ((RetainedAttachmentItem) -> Void)? = nil
    ) {
        // Capture the editing control and selection before the shell disables the background.
        if content == nil { windowButtons?.setConcealed(true) }
        content = Content(
            presentation: presentation,
            model: model,
            senders: senders,
            onShowInChat: onShowInChat
        )
    }

    func dismiss() {
        guard content != nil else { return }
        windowButtons?.endPresentation()
        content = nil
    }
}

extension SharedMediaViewerPresentation {
    /// How many further history pages a bubble click reads looking for its attachment before it
    /// gives up, so a very long chat cannot turn one click into an unbounded walk.
    private static let maxPagesSearched = 20

    static func loaded(
        _ target: AttachmentLocalTargetFfi,
        in model: AttachmentViewModel
    ) -> SharedMediaViewerPresentation? {
        let items = model.items
        guard let item = items.first(where: { $0.target == target }) else { return nil }
        return SharedMediaViewerPresentation(items: items, initial: item, origin: .transcript)
    }

    /// Find a bubble video's Full Screen target in the chat's attachment history.
    static func opening(
        _ target: AttachmentLocalTargetFfi,
        in model: AttachmentViewModel
    ) async -> SharedMediaViewerPresentation? {
        // A read already under way (Chat Info just opened, or an earlier click's search) would
        // make `refreshHistory` and `loadMore` return at once, so each waits that read out first.
        await waitWhileLoading(model)
        if let presentation = loaded(target, in: model) { return presentation }
        guard !Task.isCancelled else { return nil }
        await model.refreshHistory()
        var pages = 0
        while !Task.isCancelled {
            await waitWhileLoading(model)
            if let presentation = loaded(target, in: model) { return presentation }
            guard model.hasMore, pages < maxPagesSearched else { return nil }
            await model.loadMore()
            pages += 1
        }
        return nil
    }

    /// Returns once `model` has no history read in flight. Every read clears `isLoading` when it
    /// ends, cancelled or not, so this cannot outlast the read it waits for.
    private static func waitWhileLoading(_ model: AttachmentViewModel) async {
        while model.isLoading, !Task.isCancelled {
            await withCheckedContinuation { continuation in
                withObservationTracking {
                    _ = model.isLoading
                } onChange: {
                    continuation.resume()
                }
            }
        }
    }
}

/// The window-level layer the root shell puts over everything: empty until a viewer opens.
struct SharedMediaViewerLayer: View {
    let host: SharedMediaViewerHost

    var body: some View {
        ZStack {
            if let content = host.content {
                SharedMediaViewerOverlay(
                    presentation: content.presentation,
                    model: content.model,
                    senders: content.senders,
                    onShowInChat: content.onShowInChat,
                    onClose: host.dismiss
                )
                .id(content.id)
                // It cuts in rather than fading: the window's toolbar goes in the same update, and
                // a fade would show the panes moving up into the space it leaves. Closing fades,
                // over the panes already back in place.
                .transition(.asymmetric(insertion: .identity, removal: .opacity))
            }
        }
        .animation(.smooth(duration: 0.18), value: host.content?.id)
    }
}

extension View {
    /// Hides the window's toolbar and its close, minimise and zoom buttons while `host` shows a
    /// viewer, so nothing of the app is drawn over the viewer's black, and puts them back — with
    /// keyboard focus where it was — when it closes.
    func sharedMediaViewerWindowChrome(_ host: SharedMediaViewerHost) -> some View {
        let isConcealed = host.content != nil
        return
            self
            .toolbarVisibility(isConcealed ? .hidden : .automatic, for: .windowToolbar)
            .background { SharedMediaViewerWindowButtons(host: host, isConcealed: isConcealed) }
    }
}

/// The window's standard buttons, which SwiftUI has no modifier for: hidden through the hosting
/// window while the viewer is up, and only the ones this hid are shown again.
private struct SharedMediaViewerWindowButtons: NSViewRepresentable {
    let host: SharedMediaViewerHost
    let isConcealed: Bool

    func makeNSView(context: Context) -> ButtonsView {
        ButtonsView()
    }

    func updateNSView(_ nsView: ButtonsView, context: Context) {
        host.windowButtons = nsView
        nsView.onEscape = { [weak host] in host?.dismiss() }
        nsView.applyRenderedConcealment(isConcealed)
    }

    static func dismantleNSView(_ nsView: ButtonsView, coordinator: ()) {
        nsView.stopEscapeMonitor()
        nsView.setConcealed(false)
    }

    final class ButtonsView: NSView {
        var onEscape: (() -> Void)?
        private var wantsConcealed = false
        private var renderedConcealed = false
        /// The window whose buttons are hidden, while they are.
        private weak var concealedWindow: NSWindow?
        private var hiddenButtons: [NSButton] = []
        /// What had keyboard focus when the viewer opened, given back when it closes in case
        /// hiding the toolbar moved it.
        private weak var focusedResponder: NSResponder?
        private var fieldSelection: NSRange?
        private weak var closingResponder: NSResponder?
        private var restoreFocusTask: Task<Void, Never>?
        private var escapeMonitor: Any?

        override var acceptsFirstResponder: Bool { wantsConcealed }

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        isolated deinit { stopEscapeMonitor() }

        override func cancelOperation(_ sender: Any?) {
            guard wantsConcealed, let window = concealedWindow ?? window,
                window.attachedSheet == nil, NSApp.modalWindow == nil
            else { return }
            onEscape?()
        }

        func handleEscapeKey(_ event: NSEvent) -> Bool {
            guard wantsConcealed, let window = concealedWindow, event.window === window,
                window.attachedSheet == nil, NSApp.modalWindow == nil,
                event.type == .keyDown, event.keyCode == ComposerSurfaceKey.escape,
                event.modifierFlags.intersection([.command, .option, .control, .shift]).isEmpty,
                (window.firstResponder as? NSTextView)?.hasMarkedText() != true
            else { return false }
            onEscape?()
            return true
        }

        func stopEscapeMonitor() {
            if let escapeMonitor { NSEvent.removeMonitor(escapeMonitor) }
            escapeMonitor = nil
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            apply()
        }

        override func viewWillMove(toWindow newWindow: NSWindow?) {
            if newWindow !== concealedWindow { restore() }
            if let window, newWindow !== window {
                if window.firstResponder === self { window.makeFirstResponder(nil) }
                AppKitResponderTeardown.retainAcrossDisplayCycle(self)
            }
            super.viewWillMove(toWindow: newWindow)
        }

        func applyRenderedConcealment(_ concealed: Bool) {
            renderedConcealed = concealed
            setConcealed(concealed)
        }

        func setConcealed(_ concealed: Bool) {
            wantsConcealed = concealed
            apply()
        }

        func endPresentation() {
            // A native playback or keyboard control can keep focus throughout the closing fade.
            // Remember it now so a later click into the restored panes always wins.
            closingResponder = concealedWindow?.firstResponder
            wantsConcealed = false
            restore(awaitingBackgroundUpdate: renderedConcealed)
        }

        private func apply() {
            if wantsConcealed, let window, concealedWindow == nil {
                conceal(in: window)
            } else if !wantsConcealed {
                restore()
            }
        }

        private func conceal(in window: NSWindow) {
            restoreFocusTask?.cancel()
            concealedWindow = window
            ConversationWindowIdentity.coveredByViewer.add(window)
            let responder = window.firstResponder
            // A close and reopen can run before the previous field has regained focus.
            if focusedResponder == nil || (responder != nil && responder !== window && responder !== closingResponder) {
                focusedResponder = responder
                fieldSelection = nil
                if let editor = responder as? NSTextView, editor.isFieldEditor,
                    let field = editor.delegate as? NSTextField, field.window === window
                {
                    focusedResponder = field
                    fieldSelection = editor.selectedRange()
                }
            }
            closingResponder = nil
            window.makeFirstResponder(self)
            stopEscapeMonitor()
            escapeMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
                guard let self else { return event }
                let handled = MainActor.assumeIsolated { self.handleEscapeKey(event) }
                return handled ? nil : event
            }
            for type in [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton] {
                guard let button = window.standardWindowButton(type), !button.isHidden else { continue }
                button.isHidden = true
                hiddenButtons.append(button)
            }
        }

        private func restore(awaitingBackgroundUpdate: Bool = false) {
            stopEscapeMonitor()
            if let window = concealedWindow {
                ConversationWindowIdentity.coveredByViewer.remove(window)
                concealedWindow = nil
                for button in hiddenButtons { button.isHidden = false }
                hiddenButtons = []
                if window.firstResponder === self { window.makeFirstResponder(nil) }
            }
            // An already-rendered viewer has a pending SwiftUI update that re-enables the panes
            // and restores the toolbar. Return focus after that update, for every kind of control.
            // A coalesced open and close never disabled the panes and needs no further update.
            guard !awaitingBackgroundUpdate, let window, let responder = focusedResponder else { return }
            restoreFocusTask?.cancel()
            restoreFocusTask = Task { @MainActor [weak self, weak window, weak responder] in
                guard !Task.isCancelled, let self, let window, self.window === window, !wantsConcealed else { return }
                let field = responder as? NSTextField
                let selection = fieldSelection
                focusedResponder = nil
                fieldSelection = nil
                let previous = closingResponder
                closingResponder = nil
                guard let responder, let view = responder as? NSView, view.window === window,
                    (view as? NSControl)?.isEnabled != false
                else { return }
                let current = window.firstResponder
                let editor = field?.currentEditor()
                guard
                    current == nil || current === window || current === previous
                        || current === responder || current === editor
                else { return }
                guard
                    current === responder || (editor != nil && current === editor)
                        || window.makeFirstResponder(responder)
                else { return }
                if let selection, let editor = field?.currentEditor() as? NSTextView, window.firstResponder === editor {
                    // Focusing an NSTextField selects its contents. Restore the previous caret
                    // or selection, bounded by the text the field holds now.
                    let count = (editor.string as NSString).length
                    let location = min(selection.location, count)
                    editor.setSelectedRange(
                        NSRange(location: location, length: min(selection.length, count - location)))
                }
            }
        }
    }
}

#Preview("Window buttons") {
    Color.clear.background { SharedMediaViewerWindowButtons(host: SharedMediaViewerHost(), isConcealed: false) }
}

#Preview("Closed") {
    SharedMediaViewerLayer(host: SharedMediaViewerHost())
        .frame(width: 720, height: 480)
}
