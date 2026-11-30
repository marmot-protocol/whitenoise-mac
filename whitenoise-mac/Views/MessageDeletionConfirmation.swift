//
//  MessageDeletionConfirmation.swift
//  whitenoise-mac
//
//  The unified delete-confirmation surface: one alert sheet offering only the scopes the local
//  account may perform on the pending message. It is a native `NSAlert` because the scope is a
//  deliberate choice: no button answers Return, Escape cancels, and only Delete for Everyone
//  carries the destructive style (M-31). SwiftUI's dialogs always make a button the default.
//

import AppKit
import SwiftUI

private struct MessageDeletionConfirmationModifier: ViewModifier {
    @Environment(WorkspaceState.self) private var workspace
    @Environment(\.locale) private var locale
    @State private var presenter = MessageDeletionAlertPresenter()

    func body(content: Content) -> some View {
        content
            .background(MessageDeletionAlertWindowReader(presenter: presenter))
            .onChange(of: workspace.messagePendingDeletion, initial: true) { _, target in
                if let target {
                    present(target)
                } else {
                    presenter.dismiss()
                }
            }
    }

    private func present(_ target: MessageDeletionTarget) {
        let capability = workspace.messageDeletionCapability(target)
        var buttons: [MessageDeletionAlertPresenter.Choice] = []
        if capability.canDeleteForMe {
            // Hides the message here alone, so it stays a plain button (M-1).
            buttons.append(
                .init(title: L10n.string("Delete for Me", locale: locale), isDestructive: false) {
                    [workspace] in workspace.deleteForMe(target)
                })
        }
        if capability.canDeleteForEveryone {
            buttons.append(
                .init(title: L10n.string("Delete for Everyone", locale: locale), isDestructive: true) {
                    [workspace] in Task { await workspace.deleteForEveryone(target) }
                })
        }
        // The body names the scopes in the order their buttons stand.
        let message =
            capability.canDeleteForMe && capability.canDeleteForEveryone
            ? L10n.string(
                "Delete for Me hides it only on this device. Delete for Everyone removes it for all members.",
                locale: locale)
            : workspace.messageDeletionScopeExplanation(target)
        presenter.present(
            target: target,
            title: L10n.string("Delete Message?", locale: locale),
            message: message,
            choices: buttons,
            cancelTitle: L10n.string("Cancel", locale: locale)
        ) { [workspace] in
            if workspace.messagePendingDeletion == target { workspace.messagePendingDeletion = nil }
        }
    }
}

/// Runs the deletion alert as a sheet on the conversation's window.
@MainActor
private final class MessageDeletionAlertPresenter {
    struct Choice {
        let title: String
        let isDestructive: Bool
        let action: () -> Void
    }

    weak var window: NSWindow?
    private var alert: NSAlert?
    private var target: MessageDeletionTarget?

    func present(
        target: MessageDeletionTarget,
        title: String,
        message: String,
        choices: [Choice],
        cancelTitle: String,
        onEnd: @escaping () -> Void
    ) {
        guard self.target != target else { return }
        dismiss()
        guard let window = window ?? NSApp.keyWindow else {
            onEnd()
            return
        }
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = message
        for choice in choices {
            let button = alert.addButton(withTitle: choice.title)
            // No scope answers Return: the user picks one deliberately.
            button.keyEquivalent = ""
            button.hasDestructiveAction = choice.isDestructive
        }
        let cancel = alert.addButton(withTitle: cancelTitle)
        cancel.keyEquivalent = "\u{1b}"
        self.alert = alert
        self.target = target
        alert.beginSheetModal(for: window) { [weak self] response in
            let index = response.rawValue - NSApplication.ModalResponse.alertFirstButtonReturn.rawValue
            if self?.alert === alert {
                self?.alert = nil
                self?.target = nil
            }
            if choices.indices.contains(index) { choices[index].action() }
            onEnd()
        }
    }

    /// Takes the alert down when the pending message goes away without an answer (another chat,
    /// another account); the sheet's handler then runs as a Cancel.
    func dismiss() {
        guard let alert else { return }
        self.alert = nil
        target = nil
        alert.window.sheetParent?.endSheet(alert.window, returnCode: .cancel)
    }
}

/// Hands the presenter the window the conversation is in.
private struct MessageDeletionAlertWindowReader: NSViewRepresentable {
    let presenter: MessageDeletionAlertPresenter

    func makeNSView(context: Context) -> NSView {
        WindowReportingView(presenter: presenter)
    }

    func updateNSView(_ nsView: NSView, context: Context) {}

    private final class WindowReportingView: NSView {
        let presenter: MessageDeletionAlertPresenter

        init(presenter: MessageDeletionAlertPresenter) {
            self.presenter = presenter
            super.init(frame: .zero)
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) {
            fatalError("init(coder:) is not supported")
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if let window { presenter.window = window }
        }
    }
}

extension View {
    func messageDeletionConfirmation() -> some View {
        modifier(MessageDeletionConfirmationModifier())
    }
}
