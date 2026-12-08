import MarmotKit
import SwiftUI

/// The actions available on a message row, gated by message and conversation capabilities.
/// Centralised here so both presentations — the native
/// `.contextMenu` (`MessageContextMenuItems`) and the inline hover popover
/// (`MessageOverflowPopover`) — share one source of truth for which actions exist and what
/// they do, while each keeps its own button styling.
struct MessageRowAction: Identifiable {
    enum Kind { case retry, info, select, forward, edit, copy, report, block, delete }

    let kind: Kind
    let title: String
    let systemImage: String
    let role: ButtonRole?
    let run: () -> Void

    var id: Kind { kind }

    /// `now` resolves the delivery-grace-sensitive actions. Both presentations build their list when
    /// the menu opens and throw it away when it closes, so reading the clock here is exact rather
    /// than a snapshot that could go stale under a long-lived view.
    @MainActor
    static func all(
        for message: MessageItem,
        workspace: WorkspaceState,
        now: Date = .now,
        moderation: MessageModerationActions? = nil,
        discardFailedSend: (() -> Void)? = nil,
        focusComposer: @escaping () -> Void = {},
        dismiss: @escaping () -> Void = {}
    ) -> [MessageRowAction] {
        var actions: [MessageRowAction] = []
        // Dropped rather than disabled while a retry is already running, so this list agrees with
        // the bubble's own recovery row — which trades Retry for a progress line for that window.
        // `retryDelivery` would refuse the second call anyway; the point is not to offer a click
        // that does nothing.
        if message.canRetryDelivery(at: now), !workspace.isRetryingDelivery(of: message) {
            actions.append(
                MessageRowAction(
                    kind: .retry,
                    title: L10n.string("Retry"),
                    systemImage: "arrow.clockwise",
                    role: nil
                ) {
                    Task { await workspace.retryDelivery(of: message) }
                    dismiss()
                })
        }
        actions.append(
            MessageRowAction(kind: .info, title: L10n.string("Message Info"), systemImage: "info.circle", role: nil) {
                workspace.showMessageInfo(message)
                dismiss()
            })
        actions.append(
            MessageRowAction(kind: .select, title: L10n.string("Select"), systemImage: "checkmark.circle", role: nil) {
                workspace.beginMessageSelection(message)
                dismiss()
            })
        if message.canForward {
            actions.append(
                MessageRowAction(
                    kind: .forward, title: L10n.string("Forward"), systemImage: "arrowshape.turn.up.right", role: nil
                ) {
                    workspace.startForwarding([message])
                    dismiss()
                })
        }
        if message.canEdit {
            actions.append(
                MessageRowAction(kind: .edit, title: L10n.string("Edit"), systemImage: "pencil", role: nil) {
                    workspace.startEditingMessage(message)
                    dismiss()
                    focusComposer()
                })
        }
        if message.canCopyText {
            actions.append(
                MessageRowAction(kind: .copy, title: L10n.string("Copy Text"), systemImage: "doc.on.doc", role: nil) {
                    workspace.copyText(of: message)
                    dismiss()
                })
        }
        if let moderation, moderation.eligibility.canReport {
            actions.append(
                MessageRowAction(
                    kind: .report,
                    title: L10n.string("Report"),
                    systemImage: "exclamationmark.bubble",
                    role: nil
                ) {
                    dismiss()
                    moderation.report()
                })
        }
        if let moderation, moderation.eligibility.canBlockAuthor {
            actions.append(
                MessageRowAction(
                    kind: .block,
                    title: L10n.string("Block User"),
                    systemImage: "hand.raised",
                    role: .destructive
                ) {
                    dismiss()
                    moderation.block()
                })
        }
        if message.isLocalPublishFailure, let discardFailedSend {
            // "Remove", as for a staged send that never got out: nobody received this message, so
            // it is discarded here without a delete for everyone and without that confirmation.
            actions.append(
                MessageRowAction(kind: .delete, title: L10n.string("Remove"), systemImage: "trash", role: .destructive)
                {
                    dismiss()
                    discardFailedSend()
                })
        } else if workspace.canDeleteMessage(message) {
            actions.append(
                MessageRowAction(kind: .delete, title: L10n.string("Delete"), systemImage: "trash", role: .destructive)
                {
                    dismiss()
                    workspace.messagePendingDeletion = workspace.messageDeletionTarget(for: message)
                })
        }
        return actions
    }

    /// The same two recovery actions for a media message that never reached the core: the bubble
    /// the transcript renders while a send is on its way out, once that send has failed.
    ///
    /// Deliberately the same type the committed rows build, so both open `MessageOverflowMenu` and
    /// a failed row's actions live in one place whichever half of the send it is stranded in. The
    /// list is empty until then — the core has no cancellation story for a publish in flight, so
    /// neither action would do anything.
    @MainActor
    static func all(
        for message: PendingOutgoingMediaMessage,
        workspace: WorkspaceState,
        dismiss: @escaping () -> Void = {}
    ) -> [MessageRowAction] {
        guard message.state == .failed else { return [] }
        return [
            MessageRowAction(kind: .retry, title: L10n.string("Retry"), systemImage: "arrow.clockwise", role: nil) {
                dismiss()
                workspace.retryPendingOutgoingMediaMessage(message.id)
            },
            // "Remove", not "Delete": nothing has been committed anywhere yet, so dropping the
            // bubble takes the message with it rather than hiding a message the group has. It also
            // skips the deletion confirmation the committed rows go through, for the same reason.
            MessageRowAction(kind: .delete, title: L10n.string("Remove"), systemImage: "trash", role: .destructive) {
                dismiss()
                workspace.discardPendingOutgoingMediaMessage(message.id)
            },
        ]
    }

    /// The same two recovery actions again, for a text message that never got out. Text reaches this
    /// state two ways media cannot: queued behind a send that is still timing out, or rolled back by
    /// the core after its own publish failed.
    @MainActor
    static func all(
        for message: PendingOutgoingTextMessage,
        workspace: WorkspaceState,
        dismiss: @escaping () -> Void = {}
    ) -> [MessageRowAction] {
        guard message.state == .failed else { return [] }
        return [
            MessageRowAction(kind: .retry, title: L10n.string("Retry"), systemImage: "arrow.clockwise", role: nil) {
                dismiss()
                workspace.retryPendingOutgoingTextMessage(message.id)
            },
            MessageRowAction(kind: .delete, title: L10n.string("Remove"), systemImage: "trash", role: .destructive) {
                dismiss()
                workspace.discardPendingOutgoingTextMessage(message.id)
            },
        ]
    }
}

/// Removes a failed own send for the row menu and the selection toolbar alike: discarded on this
/// device through the conversation model, with its own decrypted media dropped from the host cache
/// and any failure on the error line.
@MainActor
enum FailedSendDiscard {
    static func run(_ message: MessageItem, model: ConversationViewModel, workspace: WorkspaceState) async {
        let failure = await model.discardFailedSend(messageIdHex: message.id) { [cache = workspace.mediaDiskCache] in
            await cache.purgeEntries(accountId: model.account.id, ciphertextSha256s: $0)
        }
        if let failure { workspace.reportUserActionError(failure) }
    }
}

struct MessageOverflowPopover: View {
    @Environment(WorkspaceState.self) private var workspace
    @Environment(\.composerFocusRequester) private var composerFocusRequester
    let message: MessageItem
    let moderation: MessageModerationActions
    var discardFailedSend: (() -> Void)?
    let dismiss: () -> Void

    var body: some View {
        MessageOverflowMenu(
            actions: MessageRowAction.all(
                for: message,
                workspace: workspace,
                moderation: moderation,
                discardFailedSend: discardFailedSend,
                focusComposer: composerFocusRequester.request,
                dismiss: dismiss
            )
        )
    }
}

/// The popover body behind the ⋯ control: a list of `MessageRowAction`s in the transcript's own
/// menu chrome.
///
/// Split from `MessageOverflowPopover` so the staged-media bubble
/// (`PendingOutgoingMessageOverflowButton`) opens the same menu rather than a lookalike — it
/// builds its actions from a message the core has never seen, but a failed row is a failed row and
/// the two must not drift into different shapes.
/// Partitions message actions into non-destructive and destructive groups while preserving relative
/// order within each group (K02, K03).
nonisolated enum MessageRowActionGrouping {
    static func split(_ actions: [MessageRowAction]) -> (standard: [MessageRowAction], destructive: [MessageRowAction])
    {
        (
            standard: actions.filter { $0.role != .destructive },
            destructive: actions.filter { $0.role == .destructive }
        )
    }
}

struct MessageOverflowMenu: View {
    let actions: [MessageRowAction]

    var body: some View {
        let grouped = MessageRowActionGrouping.split(actions)
        VStack(spacing: 2) {
            ForEach(grouped.standard) { action in
                MessageOverflowMenuItem(action: action)
            }
            if !grouped.standard.isEmpty, !grouped.destructive.isEmpty {
                Divider()
                    .padding(.vertical, 4)
                    .padding(.horizontal, 6)
            }
            ForEach(grouped.destructive) { action in
                MessageOverflowMenuItem(action: action)
            }
        }
        .padding(6)
        .frame(width: 196)
    }
}

private struct MessageOverflowMenuItem: View {
    @State private var isHovering = false
    let action: MessageRowAction

    var body: some View {
        Button(role: action.role, action: action.run) {
            HStack(spacing: 10) {
                Image(systemName: action.systemImage)
                    .frame(width: 18)
                Text(action.title)
                Spacer(minLength: 0)
            }
            .font(.body)
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .background(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(isHovering ? WNColor.fillTertiaryHover : .clear)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .foregroundStyle(
            action.role == .destructive
                ? WNColor.intentionErrorContent : WNColor.textPrimary
        )
        .onHover { isHovering = $0 }
    }
}

/// The right-click menu for a chat bubble. The reaction submenu and hover popover both render
/// `QuickReactionButtons` from the workspace preference, while the remaining actions mirror the
/// hover bar's overflow (`MessageRowAction.all`).
///
/// React, Reply and Download are built here rather than in `MessageRowAction.all`: all three also sit in the
/// hover bar as controls of their own, and `.all` backs the bar's overflow popover, so routing
/// them through it would show each of them twice, inches apart.
struct MessageContextMenuItems: View {
    @Environment(WorkspaceState.self) private var workspace
    @Environment(\.composerFocusRequester) private var composerFocusRequester
    let message: MessageItem
    /// Receives the picked emoji; the bubble decides whether it reacts, retracts or confirms.
    let onReactionPick: (String) -> Void
    let moderation: MessageModerationActions
    var discardFailedSend: (() -> Void)?

    var body: some View {
        Group {
            if let download = MessageMediaDownloadAction(message: message, workspace: workspace) {
                // The hover bar's download button is revealed by pointing at the row, which leaves
                // the right-click menu as the only path to it for a document or an audio file —
                // neither of which opens a viewer with a save control of its own. Same action
                // value as the bar's, so the two cannot disagree about when it is offered.
                Button(action: download.perform) {
                    Label(download.title, systemImage: "square.and.arrow.down")
                }
                .disabled(download.isInFlight)

                Divider()
            }

            if message.canReact {
                Menu {
                    QuickReactionButtons(
                        emojis: workspace.quickReactions,
                        selectedEmojis: MessageReactionPick.selectedEmojis(in: message.reactions),
                        presentation: .menu,
                        onPick: onReactionPick
                    ) { emoji, _ in
                        Text(emoji)
                    }
                } label: {
                    Label(L10n.string("React"), systemImage: "face.smiling")
                }
            }

            // The hover bar's Reply is only there while the pointer is on the row; the menu is the
            // path that does not depend on hovering (keyboard, VoiceOver, a trackpad right-click).
            // Deliberately not a `MessageRowAction`: the hover bar's overflow popover sits beside
            // its own Reply button and would offer it twice.
            if message.canReply {
                Button {
                    workspace.startReply(to: message)
                    composerFocusRequester.request()
                } label: {
                    Label(L10n.string("Reply"), systemImage: "arrowshape.turn.up.left")
                }
            }

            if message.canReact || message.canReply {
                Divider()
            }

            let grouped = MessageRowActionGrouping.split(
                MessageRowAction.all(
                    for: message,
                    workspace: workspace,
                    moderation: moderation,
                    discardFailedSend: discardFailedSend,
                    focusComposer: composerFocusRequester.request
                )
            )

            ForEach(grouped.standard) { action in
                Button(role: action.role, action: action.run) {
                    Label(action.title, systemImage: action.systemImage)
                }
            }

            if !grouped.standard.isEmpty, !grouped.destructive.isEmpty {
                Divider()
            }

            ForEach(grouped.destructive) { action in
                Button(role: action.role, action: action.run) {
                    Label(action.title, systemImage: action.systemImage)
                }
            }
        }
        .menuLabelIcons()
    }
}
