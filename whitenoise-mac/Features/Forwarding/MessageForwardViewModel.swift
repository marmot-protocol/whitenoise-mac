//
//  MessageForwardViewModel.swift
//  whitenoise-mac
//
//  One open "Forward To" sheet. Fetches every attachment the forwarded messages carry before
//  anything is sent, asks before leaving any unavailable file behind, then sends each message to
//  the chosen chat the way that chat's own composer would. What is refused waits there as not
//  delivered: that chat owns the retry, and the sheet only says so.
//

import Foundation
import MarmotKit
import Observation

/// What the forward sheet needs from the rest of the app, as closures so the model can be built
/// without a workspace in previews and tests.
struct MessageForwardDependencies {
    /// The decrypted bytes for one attachment of a source message, or nil when they cannot be had.
    var fetchAttachment: @MainActor (MessageMediaAttachment, MessageItem) async -> MessageMediaDownload?
    /// Sends one message through `chat`'s ordinary send and waits for the core to accept or refuse
    /// it. False when it was refused, which leaves it in `chat` as not delivered, with Retry.
    var send: @MainActor (_ message: ForwardedMessage, _ chat: ChatItem) async -> Bool
    /// Closes the sheet and ends the message selection.
    var finish: @MainActor () -> Void
    /// Shows `chat` in the window.
    var openChat: @MainActor (_ chat: ChatItem) -> Void
}

/// Files a forward could not fetch, shown to the user before anything is sent.
struct MessageForwardUnavailableFiles: Equatable {
    let chat: ChatItem
    let plan: MessageForwardPlan

    /// Whether anything is left to send once the unavailable files are left out.
    var canForwardRemainder: Bool {
        plan.hasContent
    }

    var fileList: String {
        plan.unavailableFileNames.joined(separator: "\n")
    }

    var message: String {
        let format =
            canForwardRemainder
            ? L10n.string("These files aren’t available and will be left out:\n%@")
            : L10n.string("These files aren’t available, so there is nothing to forward:\n%@")
        return String(format: format, fileList)
    }
}

@MainActor
@Observable
final class MessageForwardViewModel: Identifiable {
    enum Phase: Equatable {
        case choosing
        /// Fetching the attachments of the messages being forwarded to `chatId`.
        case preparing(chatId: String)
        case confirmingUnavailableFiles(MessageForwardUnavailableFiles)
        case sending(chatId: String)
        /// The forward is over, but not everything went out. The rest waits in the chat.
        case partlySent(to: ChatItem)
    }

    struct SkippedMessage: Identifiable, Equatable {
        enum Preview: Equatable {
            case deleted
            case text(String)
        }

        let id: String
        let senderName: String
        let sentAt: Date
        let preview: Preview?

        init(_ message: MessageItem, includeCurrent: Bool) {
            id = message.id
            senderName = message.senderName
            sentAt = message.sentAt
            preview = includeCurrent ? (message.isDeleted ? .deleted : .text(message.replyPreviewText)) : nil
        }
    }

    let id = UUID()
    /// The messages being forwarded, in transcript order.
    private(set) var messages: [MessageItem]
    private(set) var skippedMessages: [SkippedMessage]
    private(set) var phase: Phase = .choosing

    private let requested: [SkippedMessage]
    @ObservationIgnored private let currentSelection: () -> [MessageItem]?
    @ObservationIgnored private let dependencies: MessageForwardDependencies
    /// The one forward in flight. The sheet blocks user dismissal while `.sending` so a batch is
    /// not abandoned half-delivered; `cancel()` still stops before the next send if the host tears
    /// down the sheet (for example on an account switch).
    @ObservationIgnored private var task: Task<Void, Never>?

    init(
        messages: [MessageItem], currentSelection: (() -> [MessageItem]?)? = nil,
        dependencies: MessageForwardDependencies
    ) {
        self.currentSelection = currentSelection ?? { messages }
        let now = Date.now
        self.messages = messages.filter { $0.canForward(at: now) }
        self.skippedMessages = messages.filter { !$0.canForward(at: now) }.map {
            SkippedMessage($0, includeCurrent: true)
        }
        requested = messages.map { SkippedMessage($0, includeCurrent: false) }
        self.dependencies = dependencies
    }

    enum SelectionChange: Equatable {
        case sourceUnavailable
        case eligibility(displayed: [String], current: [String])
        case skipped(displayed: [SkippedMessage], current: [SkippedMessage])
    }

    /// The picker needs one wake-up for the first source message that can age out without an update.
    var nextDeliveryDeadline: Date? {
        guard !isBusy, let current = currentSelection() else { return nil }
        let now = Date.now
        return current.lazy.filter { $0.isPendingDelivery && $0.canForward(at: now) }.map {
            $0.sentAt.addingTimeInterval(MessageItem.pendingDeliveryGrace)
        }.min()
    }

    /// Include both sides so consecutive changes before the next draw remain distinguishable.
    var selectionChange: SelectionChange? {
        guard !isBusy else { return nil }
        guard let selection = forwardableSelection() else {
            return messages.isEmpty && skippedMessages.isEmpty ? nil : .sourceUnavailable
        }
        let eligibleIDs = selection.eligible.map(\.id)
        let displayedIDs = messages.map(\.id)
        if eligibleIDs != displayedIDs { return .eligibility(displayed: displayedIDs, current: eligibleIDs) }
        return skippedMessages == selection.skipped
            ? nil : .skipped(displayed: skippedMessages, current: selection.skipped)
    }

    func refreshPresentedSelection() {
        guard !isBusy else { return }
        if !refreshForwardableSelection(), unavailableFiles != nil { phase = .choosing }
    }

    var isBusy: Bool {
        switch phase {
        case .choosing, .confirmingUnavailableFiles: false
        case .preparing, .sending, .partlySent: true
        }
    }

    /// The currently running forward task, exposed so tests can capture and await it synchronously
    /// before cancellation clears the handle.
    var activeTask: Task<Void, Never>? { task }

    var isSending: Bool {
        if case .sending = phase { return true }
        return false
    }

    /// The chat whose row should show progress.
    var busyChatId: String? {
        switch phase {
        case .preparing(let chatId), .sending(let chatId): chatId
        case .choosing, .confirmingUnavailableFiles, .partlySent: nil
        }
    }

    var unavailableFiles: MessageForwardUnavailableFiles? {
        guard case .confirmingUnavailableFiles(let files) = phase else { return nil }
        return files
    }

    /// The chat holding what this forward could not send, while the user is being told.
    var chatWithUnsentMessages: ChatItem? {
        guard case .partlySent(let chat) = phase else { return nil }
        return chat
    }

    /// Fetches what the messages carry, then forwards to `chat` straight away when every file is
    /// available, or stops to ask when some are not.
    func forward(to chat: ChatItem) {
        guard phase == .choosing, chat.canUseComposer else { return }
        guard refreshForwardableSelection() else { return }
        phase = .preparing(chatId: chat.id)
        task = Task { [weak self] in
            guard let self else { return }
            let plan = await MessageForwardPlan.make(
                messages: messages,
                fetch: dependencies.fetchAttachment
            )
            guard !Task.isCancelled else { return }
            if plan.isComplete {
                await send(plan, to: chat)
            } else if refreshForwardableSelection() {
                phase = .confirmingUnavailableFiles(MessageForwardUnavailableFiles(chat: chat, plan: plan))
            } else {
                phase = .choosing
            }
        }
    }

    /// The user accepted leaving the unavailable files out.
    func forwardAvailableFiles() {
        guard let files = unavailableFiles, files.canForwardRemainder else {
            dismissUnavailableFiles()
            return
        }
        // Moves out of `.confirmingUnavailableFiles` synchronously, so the alert's own dismissal,
        // which lands after this action, cannot reset a forward that has already started.
        phase = .sending(chatId: files.chat.id)
        task = Task { [weak self] in
            await self?.send(files.plan, to: files.chat)
        }
    }

    /// The user declined (or there was nothing left to send): back to the chat list.
    func dismissUnavailableFiles() {
        guard case .confirmingUnavailableFiles = phase else { return }
        phase = .choosing
    }

    /// The user has been told that some of it was not sent. The sheet closes either way: choosing a
    /// chat again would send what did go out a second time.
    func finishPartlySent(openingChat: Bool) {
        guard let chat = chatWithUnsentMessages else { return }
        phase = .choosing
        dependencies.finish()
        if openingChat { dependencies.openChat(chat) }
    }

    /// The sheet is closing.
    func cancel() {
        task?.cancel()
        task = nil
    }

    /// Waits for the forward in flight, if any. For tests.
    func waitUntilIdle() async {
        await task?.value
    }

    /// A delivery can fail or be confirmed while the picker, attachment fetch or file
    /// confirmation is open. A changed set needs a fresh destination choice before sending.
    private func refreshForwardableSelection() -> Bool {
        guard let selection = forwardableSelection() else {
            messages = []
            skippedMessages = []
            return false
        }
        let changed = selection.eligible.map(\.id) != messages.map(\.id)
        messages = selection.eligible
        skippedMessages = selection.skipped
        return !changed && !messages.isEmpty
    }

    private func forwardableSelection() -> (eligible: [MessageItem], skipped: [SkippedMessage])? {
        guard let current = currentSelection() else { return nil }
        let now = Date.now
        let eligible = current.filter { $0.canForward(at: now) }
        let currentByID = Dictionary(current.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let skipped = requested.compactMap { reference -> SkippedMessage? in
            guard let message = currentByID[reference.id] else { return reference }
            return message.canForward(at: now) ? nil : SkippedMessage(message, includeCurrent: true)
        }
        return (eligible, skipped)
    }

    private func send(_ plan: MessageForwardPlan, to chat: ChatItem) async {
        guard !Task.isCancelled else { return }
        guard refreshForwardableSelection() else {
            phase = .choosing
            return
        }
        phase = .sending(chatId: chat.id)
        // One message at a time, in transcript order: each send is settled before the next
        // starts, so the forwarded copies keep the order the originals had.
        var sentEverything = true
        for message in plan.messages {
            let sent = await dependencies.send(message, chat)
            guard !Task.isCancelled else { return }
            if !sent { sentEverything = false }
        }
        guard sentEverything else {
            phase = .partlySent(to: chat)
            return
        }
        phase = .choosing
        dependencies.finish()
    }
}

extension MessageForwardViewModel {
    /// The model for the forward the workspace has open, or nil when none is open or no account is.
    static func live(workspace: WorkspaceState) -> MessageForwardViewModel? {
        guard workspace.isForwardPickerPresented,
            let client = workspace.client,
            let account = workspace.activeAccount
        else { return nil }
        let ids = Set(workspace.forwardingMessageIds)
        let messages = workspace.transcript.messages.filter { ids.contains($0.id) }
        let sourceChatId = workspace.selectedChat?.id
        let model = MessageForwardViewModel(
            messages: messages,
            currentSelection: { [weak workspace] in
                guard let workspace, workspace.activeAccountId == account.id, workspace.selectedChat?.id == sourceChatId
                else { return nil }
                return workspace.transcript.messages.filter { ids.contains($0.id) }
            },
            dependencies: .live(workspace: workspace, account: account, client: client)
        )
        return model.messages.isEmpty ? nil : model
    }
}

extension MessageForwardDependencies {
    static func live(
        workspace: WorkspaceState,
        account: AccountItem,
        client: any MarmotRuntime
    ) -> MessageForwardDependencies {
        MessageForwardDependencies(
            fetchAttachment: { [weak workspace] attachment, message in
                await workspace?.resolvedMediaDownload(attachment, for: message, accountId: account.id)
            },
            send: { [weak workspace] message, chat in
                // A profile switched away or signed out takes its unsent messages with it. It is
                // marked signed out a moment before it stops being the active one.
                guard let workspace, let active = workspace.activeAccount, active.id == account.id, !active.signedOut
                else { return false }
                let draftKey = WorkspaceState.ComposerDraftKey(accountId: account.id, chatId: chat.id)
                guard message.attachments.isEmpty else {
                    let pending = PendingOutgoingMediaMessage(
                        attachments: message.attachments, caption: message.text)
                    workspace.beginPendingOutgoingMediaSend(pending, for: draftKey, account: account, client: client)
                    await workspace.pendingOutgoingMediaSendTasks[pending.id]?.value
                    let left = workspace.pendingOutgoingMediaMessagesByConversation.values.joined()
                    return !left.contains { $0.id == pending.id && $0.state == .failed }
                }
                let pending = PendingOutgoingTextMessage(text: message.text)
                workspace.beginPendingOutgoingTextSend(pending, for: draftKey, account: account, client: client)
                await workspace.outgoingTextSendTasks[draftKey]?.value
                let left = workspace.pendingOutgoingTextMessagesByConversation.values.joined()
                return !left.contains { $0.id == pending.id && $0.state == .failed }
            },
            finish: { [weak workspace] in
                workspace?.cancelForwarding()
                workspace?.cancelMessageSelection()
            },
            openChat: { [weak workspace] chat in
                workspace?.selectChat(chat)
            }
        )
    }

    /// Fetches nothing and sends nothing. For previews.
    static let inert = MessageForwardDependencies(
        fetchAttachment: { _, _ in nil },
        send: { _, _ in true },
        finish: {},
        openChat: { _ in }
    )
}
