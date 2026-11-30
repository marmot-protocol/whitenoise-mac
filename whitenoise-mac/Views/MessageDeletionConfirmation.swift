//
//  MessageDeletionConfirmation.swift
//  whitenoise-mac
//
//  The unified delete-confirmation surface: one alert sheet offering only the scopes the local
//  account may perform on the pending message. It is a native `NSAlert` because the scope is a
//  deliberate choice: no button answers Return, Escape cancels, and only Delete for Everyone
//  carries the destructive style (M-31). SwiftUI's dialogs always make a button the default.
//

import SwiftUI

private struct MessageDeletionConfirmationModifier: ViewModifier {
    @Environment(WorkspaceState.self) private var workspace
    @Environment(\.locale) private var locale

    func body(content: Content) -> some View {
        @Bindable var workspace = workspace

        // The alert lives only while a message is pending and this view is on screen: leaving the
        // chat clears the target or removes the view, and either takes the alert down as a Cancel,
        // so a stale alert cannot act on a message from another chat.
        content.noDefaultConfirmation(item: $workspace.messagePendingDeletion) { target in
            confirmation(for: target)
        }
    }

    private func confirmation(for target: MessageDeletionTarget) -> NoDefaultConfirmationContent {
        let capability = workspace.messageDeletionCapability(target)
        var choices: [NoDefaultConfirmationChoice] = []
        if capability.canDeleteForMe {
            // Hides the message here alone, so it stays a plain button (M-1).
            choices.append(
                .init(title: L10n.string("Delete for Me", locale: locale), isDestructive: false) {
                    [workspace] in workspace.deleteForMe(target)
                })
        }
        if capability.canDeleteForEveryone {
            choices.append(
                .init(title: L10n.string("Delete for Everyone", locale: locale)) {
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
        return NoDefaultConfirmationContent(
            title: L10n.string("Delete Message?", locale: locale),
            message: message,
            choices: choices,
            cancelTitle: L10n.string("Cancel", locale: locale)
        )
    }
}

extension View {
    func messageDeletionConfirmation() -> some View {
        modifier(MessageDeletionConfirmationModifier())
    }
}
