//
//  MessageDeletionConfirmation.swift
//  whitenoise-mac
//
//  The unified delete-confirmation surface: one adaptive dialog offering only the scopes the
//  local account may perform on the pending message. A native confirmationDialog carries the
//  platform's semantic destructive styling, VoiceOver, keyboard, and RTL handling.
//

import SwiftUI

private struct MessageDeletionConfirmationModifier: ViewModifier {
    @Environment(WorkspaceState.self) private var workspace
    @Environment(\.locale) private var locale

    func body(content: Content) -> some View {
        @Bindable var workspace = workspace

        content.confirmationDialog(
            L10n.string("Delete message?", locale: locale),
            isPresented: Binding(
                get: { workspace.messagePendingDeletion != nil },
                set: { presented in
                    if !presented { workspace.messagePendingDeletion = nil }
                }
            ),
            titleVisibility: .visible,
            presenting: workspace.messagePendingDeletion
        ) { target in
            let capability = workspace.messageDeletionCapability(target)
            if capability.canDeleteForEveryone {
                Button(L10n.string("Delete for Everyone", locale: locale), role: .destructive) {
                    Task { await workspace.deleteForEveryone(target) }
                }
            }
            if capability.canDeleteForMe {
                Button(L10n.string("Delete for Me", locale: locale), role: .destructive) {
                    workspace.deleteForMe(target)
                }
            }
            Button(L10n.string("Cancel", locale: locale), role: .cancel) {}
        } message: { target in
            Text(workspace.messageDeletionScopeExplanation(target))
        }
    }
}

extension View {
    func messageDeletionConfirmation() -> some View {
        modifier(MessageDeletionConfirmationModifier())
    }
}
