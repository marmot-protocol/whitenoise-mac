import SwiftUI

/// Message selection's bar, in the composer's place while selecting (M-20): a secondary ✕ circle
/// that ends selection and the count on the leading side, Forward and Delete as glass circles on
/// the trailing side. The toolbar above keeps the chat's own header, as it does outside selection.
///
/// The controls are the composer's 36 pt height on its 16 pt side margins, so the transcript's
/// tail and Jump to Latest clear the bar the same way they clear the composer.
struct ConversationSelectionBar: View {
    @Environment(\.locale) private var locale
    let messenger: MessengerCommandContext
    let chatId: String
    let conversationModel: ConversationViewModel
    let escapeEndsMessageSelection: Bool

    static let controlSize: CGFloat = 36

    var body: some View {
        let workspace = messenger.workspace
        HStack(spacing: 8) {
            Button {
                workspace.cancelMessageSelection()
            } label: {
                ConversationSelectionBarIcon(systemName: "xmark")
            }
            .buttonStyle(.plain)
            .keyboardShortcut(escapeEndsMessageSelection ? .cancelAction : nil)
            .help(L10n.string("Done", locale: locale))
            .accessibilityLabel(L10n.string("Done", locale: locale))
            .accessibilityIdentifier("conversation.selection.cancel")

            ConversationSelectionCount(count: workspace.selectedTimelineMessageIds.count)

            Spacer(minLength: 8)

            ConversationSelectionActions(
                messenger: messenger,
                chatId: chatId,
                conversationModel: conversationModel
            )
        }
    }
}

private struct ConversationSelectionCount: View {
    @Environment(\.locale) private var locale
    let count: Int

    var body: some View {
        Text(L10n.plural("%lld selected", Int64(count), locale: locale))
            .font(.headline)
            .monospacedDigit()
            .contentTransition(.numericText())
            .lineLimit(1)
            .padding(.leading, 4)
            .accessibilityIdentifier("conversation.selection.count")
    }
}

/// One glass circle at the composer's control height.
private struct ConversationSelectionBarIcon: View {
    let systemName: String

    var body: some View {
        Image(systemName: systemName)
            .font(.callout.weight(.semibold))
            .foregroundStyle(.primary)
            .frame(width: ConversationSelectionBar.controlSize, height: ConversationSelectionBar.controlSize)
            .contentShape(Circle())
            .wnFloatingGlass(in: Circle(), interactive: true)
    }
}

/// Forward and Delete for the selected messages, each off when no selected message allows it.
private struct ConversationSelectionActions: View {
    @Environment(\.locale) private var locale
    let messenger: MessengerCommandContext
    let chatId: String
    let conversationModel: ConversationViewModel

    var body: some View {
        let workspace = messenger.workspace
        let messages = workspace.selectedTimelineMessagesForAction
        let canForward = messages.contains(where: \.canForward)
        // Must match `WorkspaceState.deleteSelectedMessages`: bulk deletion acts only on messages
        // the user may delete for everyone (never silently mixing in local hides).
        let canDelete = messages.contains { workspace.messageDeletionCapability($0).canDeleteForEveryone }

        HStack(spacing: 8) {
            Button {
                guard messenger.activeChat(matching: chatId) != nil else { return }
                workspace.startForwarding(messages)
            } label: {
                ConversationSelectionBarIcon(systemName: "arrowshape.turn.up.right")
            }
            .buttonStyle(.plain)
            .help(L10n.string("Forward", locale: locale))
            .accessibilityLabel(L10n.string("Forward", locale: locale))
            .disabled(!canForward)
            .opacity(canForward ? 1 : 0.45)
            .accessibilityIdentifier("conversation.selection.forward")

            Button {
                Task {
                    guard messenger.activeChat(matching: chatId) != nil else { return }
                    await workspace.deleteSelectedMessages { message in
                        await FailedSendDiscard.run(message, model: conversationModel, workspace: workspace)
                    }
                }
            } label: {
                ConversationSelectionBarIcon(systemName: "trash")
            }
            .buttonStyle(.plain)
            .help(L10n.string("Delete", locale: locale))
            .accessibilityLabel(L10n.string("Delete", locale: locale))
            .disabled(!canDelete)
            .opacity(canDelete ? 1 : 0.45)
            .accessibilityIdentifier("conversation.selection.delete")
        }
    }
}

#Preview("Selection bar count") {
    ConversationSelectionCount(count: 3)
        .padding()
}

#Preview("Selection bar icon") {
    ConversationSelectionBarIcon(systemName: "trash")
        .padding()
}
