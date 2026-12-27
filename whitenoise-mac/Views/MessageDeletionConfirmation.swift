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
    let conversation: ConversationViewModel

    func body(content: Content) -> some View {
        @Bindable var workspace = workspace
        let pending = workspace.messagePendingDeletion
        let scopesChanged = pending.map { !$0.hasCurrentConfirmationScopes(in: workspace) } ?? false

        // The alert lives only while a message is pending and this view is on screen: leaving the
        // chat clears the target or removes the view, and either takes the alert down as a Cancel,
        // so a stale alert cannot act on a message from another chat.
        content
            .noDefaultConfirmation(item: $workspace.messagePendingDeletion) { target in
                confirmation(for: target)
            }
            .onChange(of: scopesChanged, initial: true) { _, changed in
                if changed, workspace.messagePendingDeletion == pending {
                    workspace.messagePendingDeletion = nil
                }
            }
    }

    private func confirmation(for target: MessageDeletionTarget) -> NoDefaultConfirmationContent {
        let capability = workspace.messageDeletionCapability(target)
        var choices: [NoDefaultConfirmationChoice] = []
        if capability.canDeleteForMe {
            // Hides the message here alone, so it stays a plain button (M-1).
            choices.append(
                .init(title: L10n.string("Delete From This Device", locale: locale), isDestructive: false) {
                    [workspace] in workspace.deleteForMe([target])
                })
        }
        if capability.canDeleteForEveryone {
            choices.append(
                .init(title: L10n.string("Delete for Everyone", locale: locale)) {
                    [workspace, conversation] in
                    Task { await conversation.attempt { await target.confirmDeletionForEveryone(in: workspace) } }
                })
        }
        // The body names the scopes in the order their buttons stand.
        let message =
            capability.canDeleteForMe && capability.canDeleteForEveryone
            ? L10n.string(
                "Delete From This Device hides it only on this Mac. Delete for Everyone removes it for all members.",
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

extension MessageDeletionTarget {
    /// Resolve the row's scopes again from the current account and conversation, without retargeting it.
    @MainActor
    func currentConfirmationTarget(in workspace: WorkspaceState) -> Self? {
        guard let current = workspace.messageDeletionTarget(for: message),
            current.accountId == accountId, current.groupIdHex == groupIdHex
        else { return nil }
        return current
    }

    @MainActor
    func hasCurrentConfirmationScopes(in workspace: WorkspaceState) -> Bool {
        guard let current = currentConfirmationTarget(in: workspace) else { return false }
        return workspace.messageDeletionCapability(current) == workspace.messageDeletionCapability(self)
    }

    /// Returns the message to show when the deletion failed, or `nil`.
    @MainActor
    @discardableResult
    func confirmDeletionForEveryone(in workspace: WorkspaceState) async -> String? {
        guard hasCurrentConfirmationScopes(in: workspace) else { return nil }
        return await workspace.deleteForEveryone(self)
    }
}

extension View {
    func messageDeletionConfirmation(in conversation: ConversationViewModel) -> some View {
        modifier(MessageDeletionConfirmationModifier(conversation: conversation))
    }
}
