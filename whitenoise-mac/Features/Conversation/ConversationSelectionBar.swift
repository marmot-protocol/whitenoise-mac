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
    let chat: ChatItem
    /// A confirmed bulk delete is still running.
    let isDeletingSelection: Bool
    let escapeEndsMessageSelection: Bool
    /// Opens the Delete confirmation, hosted by the toolbar, for this snapshot of the selection (M-1).
    let requestDeletion: (SelectedMessagesDeletion) -> Void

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
            .help(L10n.string("Cancel selection", locale: locale))
            .accessibilityLabel(L10n.string("Cancel selection", locale: locale))
            .accessibilityIdentifier("conversation.selection.cancel")

            ConversationSelectionCount(count: workspace.selectedTimelineMessageIds.count)

            Spacer(minLength: 8)

            ConversationSelectionActions(
                messenger: messenger,
                chat: chat,
                isDeletingSelection: isDeletingSelection,
                requestDeletion: requestDeletion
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
    let chat: ChatItem
    let isDeletingSelection: Bool
    let requestDeletion: (SelectedMessagesDeletion) -> Void

    var body: some View {
        let workspace = messenger.workspace
        let messages = workspace.selectedTimelineMessagesForAction
        let deliveryDeadlines = messages.filter(\.isPendingDelivery).map {
            $0.sentAt.addingTimeInterval(MessageItem.pendingDeliveryGrace)
        }
        let deletion = SelectedMessagesDeletion(workspace: workspace, chat: chat)
        // Delete acts on the whole selection or not at all: one message the user cannot delete
        // for everyone disables it. Counted against every selected id, so a selected row that has
        // scrolled out of the loaded window counts as one that can't go.
        let canDelete =
            deletion.hasEligibleMessages
            && deletion.sharedIds.count + deletion.unsentIds.count == deletion.selectedIds.count
            && !isDeletingSelection

        HStack(spacing: 8) {
            TimelineView(.explicit(([Date.distantPast] + deliveryDeadlines).sorted())) { context in
                let now = max(context.date, Date.now)
                let canForward = messages.contains { message in
                    message.canForward && !(message.isOutgoing && message.deliveryIndicator(at: now) == .failed)
                }
                Button {
                    guard messenger.activeChat(matching: chat.id) != nil else { return }
                    workspace.startForwarding(workspace.selectedTimelineMessagesForAction)
                } label: {
                    ConversationSelectionBarIcon(systemName: "arrowshape.turn.up.right")
                }
                .buttonStyle(.plain)
                .help(L10n.string("Forward", locale: locale))
                .accessibilityLabel(L10n.string("Forward", locale: locale))
                .disabled(!canForward)
                .opacity(canForward ? 1 : 0.45)
                .accessibilityIdentifier("conversation.selection.forward")
            }

            Button {
                guard messenger.activeChat(matching: chat.id) != nil else { return }
                requestDeletion(deletion)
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
