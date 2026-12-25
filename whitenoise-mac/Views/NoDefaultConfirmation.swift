//
//  NoDefaultConfirmation.swift
//  whitenoise-mac
//
//  A destructive confirmation shown as a native `NSAlert` sheet in which no button answers
//  Return and Escape cancels (M-31). SwiftUI's `.alert` and `.confirmationDialog` always make one
//  of their buttons the default on macOS, so a stray Return would carry out the action. A question
//  that belongs to no window (quitting the app) runs the same alert on its own.
//

import AppKit
import SwiftUI

/// One action button of a `noDefaultConfirmation` alert.
struct NoDefaultConfirmationChoice {
    let title: String
    var isDestructive = true
    let action: () -> Void
}

/// What a `noDefaultConfirmation` alert says for one pending item.
struct NoDefaultConfirmationContent {
    let title: String
    let message: String
    /// The action buttons, first one rightmost (or topmost when stacked), as `NSAlert` orders them.
    let choices: [NoDefaultConfirmationChoice]
    let cancelTitle: String

    @MainActor
    fileprivate func makeAlert() -> (alert: NSAlert, cancel: NSButton) {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = message
        for choice in choices {
            let button = alert.addButton(withTitle: choice.title)
            // No action answers Return: the user picks it deliberately.
            button.keyEquivalent = ""
            button.hasDestructiveAction = choice.isDestructive
        }
        let cancel = alert.addButton(withTitle: cancelTitle)
        cancel.keyEquivalent = "\u{1b}"
        return (alert, cancel)
    }

    /// Asks in an alert of its own, for a question that belongs to no window, and returns once it is
    /// answered and the chosen action has run.
    @MainActor
    func runModal(_ run: (NSAlert) -> NSApplication.ModalResponse = { $0.runModal() }) {
        let (alert, cancel) = makeAlert()
        let window = alert.window
        window.initialFirstResponder = cancel
        // As in `focusCancel`: AppKit focuses the first button once the alert is up.
        DispatchQueue.main.async { window.makeFirstResponder(cancel) }
        let index = run(alert).rawValue - NSApplication.ModalResponse.alertFirstButtonReturn.rawValue
        if choices.indices.contains(index) { choices[index].action() }
    }
}

extension View {
    /// Shows an alert sheet on this view's window while `item` is set, and clears `item` when the
    /// alert is answered. Clearing `item` from elsewhere takes the alert down as a Cancel; a
    /// different item replaces it.
    func noDefaultConfirmation<Item: Equatable>(
        item: Binding<Item?>,
        content: @escaping (Item) -> NoDefaultConfirmationContent
    ) -> some View {
        background {
            if let pending = item.wrappedValue {
                NoDefaultConfirmationHost(item: pending, isCurrent: { item.wrappedValue == pending }, content: content)
                { ended in
                    if item.wrappedValue == ended { item.wrappedValue = nil }
                }
                .onDisappear {
                    if item.wrappedValue == pending { item.wrappedValue = nil }
                }
            }
        }
    }
}

/// Lives only while an item is pending, so the alert's lifetime follows the item's.
private struct NoDefaultConfirmationHost<Item: Equatable>: NSViewRepresentable {
    let item: Item
    let isCurrent: () -> Bool
    let content: (Item) -> NoDefaultConfirmationContent
    let onEnd: (Item) -> Void

    func makeCoordinator() -> Presenter {
        Presenter()
    }

    func makeNSView(context: Context) -> NoDefaultConfirmationWindowView {
        let view = NoDefaultConfirmationWindowView()
        view.onWindow = { [presenter = context.coordinator] window in
            presenter.windowDidChange(window)
        }
        return view
    }

    func updateNSView(_ nsView: NoDefaultConfirmationWindowView, context: Context) {
        context.coordinator.update(
            item: item, isCurrent: isCurrent, content: content(item), onEnd: onEnd, window: nsView.window)
    }

    static func dismantleNSView(_ nsView: NoDefaultConfirmationWindowView, coordinator: Presenter) {
        coordinator.dismiss()
    }

    @MainActor
    final class Presenter {
        private struct Request {
            let item: Item
            let isCurrent: () -> Bool
            let content: NoDefaultConfirmationContent
            let onEnd: (Item) -> Void
        }

        private weak var window: NSWindow?
        private var request: Request?
        /// The item last put on screen. Kept after the alert ends, so the update that follows the
        /// answer does not show the same item again.
        private var presentedItem: Item?
        private weak var presentingWindow: NSWindow?
        private var alert: NSAlert?
        /// The open alert's actions as of the latest update. The item stays the same while what an
        /// action should act on can move on (a message's reactions changing under the alert), so
        /// an answer runs the newest closures for the buttons on screen.
        private var activeRequest: Request?

        func update(
            item: Item,
            isCurrent: @escaping () -> Bool,
            content: NoDefaultConfirmationContent,
            onEnd: @escaping (Item) -> Void,
            window: NSWindow?
        ) {
            self.window = window
            let next = Request(item: item, isCurrent: isCurrent, content: content, onEnd: onEnd)
            if presentedItem == item {
                guard let activeRequest else { return }
                let previous = activeRequest.content.choices
                guard
                    previous.elementsEqual(
                        content.choices,
                        by: {
                            $0.title == $1.title && $0.isDestructive == $1.isDestructive
                        })
                else {
                    cancel(next)
                    return
                }
                self.activeRequest = next
                return
            }
            guard !content.choices.isEmpty else {
                cancel(next)
                return
            }
            request = next
            presentIfPossible()
        }

        func windowDidChange(_ window: NSWindow?) {
            self.window = window
            if let activeRequest, window !== presentingWindow {
                cancel(activeRequest)
            } else {
                presentIfPossible()
            }
        }

        private func cancel(_ request: Request) {
            presentedItem = request.item
            dismiss()
            // A representable update can invalidate the choice while SwiftUI is rebuilding its view.
            // Clear the binding on the next turn, provided it still describes the same request.
            DispatchQueue.main.async {
                if request.isCurrent() { request.onEnd(request.item) }
            }
        }

        private func presentIfPossible() {
            guard let request, let window else { return }
            self.request = nil
            dismiss()
            presentedItem = request.item
            let (alert, cancel) = request.content.makeAlert()
            presentingWindow = window
            self.alert = alert
            activeRequest = request
            alert.beginSheetModal(for: window) { [weak self] response in
                guard let self, self.alert === alert, let request = self.activeRequest else { return }
                let choices = request.content.choices
                self.alert = nil
                self.presentingWindow = nil
                self.activeRequest = nil
                guard request.isCurrent() else { return }
                let index = response.rawValue - NSApplication.ModalResponse.alertFirstButtonReturn.rawValue
                if choices.indices.contains(index) { choices[index].action() }
                request.onEnd(request.item)
            }
            focusCancel(cancel, of: alert)
        }

        /// `NSAlert` focuses its first button, which here is an action: with full keyboard access
        /// on, Space would carry it out. Start on Cancel instead. AppKit may settle the sheet's
        /// focus after `beginSheetModal` returns, so set it again on the next turn.
        private func focusCancel(_ cancel: NSButton, of alert: NSAlert) {
            let window = alert.window
            window.initialFirstResponder = cancel
            window.makeFirstResponder(cancel)
            DispatchQueue.main.async { [weak self, weak cancel] in
                guard let self, self.alert === alert, let cancel, window.firstResponder !== cancel else { return }
                window.makeFirstResponder(cancel)
            }
        }

        /// End the sheet on its original window, including when another sheet is ahead of it.
        func dismiss() {
            request = nil
            guard let alert else { return }
            self.alert = nil
            activeRequest = nil
            let parent = presentingWindow
            presentingWindow = nil
            if let parent, parent.sheets.contains(alert.window) {
                parent.endSheet(alert.window, returnCode: .cancel)
            }
        }
    }
}

/// Reports the window it is placed in, which the alert sheet attaches to.
final class NoDefaultConfirmationWindowView: NSView {
    var onWindow: (@MainActor (NSWindow?) -> Void)?

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        onWindow?(window)
    }
}

#Preview("No-default confirmation") {
    @Previewable @State var pending: String? = "Theo"
    Button("Block Theo…") { pending = "Theo" }
        .padding(40)
        .noDefaultConfirmation(item: $pending) { _ in
            NoDefaultConfirmationContent(
                title: L10n.string("Block This User?"),
                message: L10n.string("You won't see their messages."),
                choices: [.init(title: L10n.string("Block User")) {}],
                cancelTitle: L10n.string("Cancel")
            )
        }
}
