//
//  SupportChatViewModel.swift
//  whitenoise-mac
//
//  Settings → Support: the direct chat with the White Noise Support account, as on iOS
//  (`SupportChatEntryModel` / `SupportChatViewModel`). Opening the page selects an existing chat.
//  A new one is created only when the person presses Start Chat.
//

import Foundation
import MarmotKit
import Observation

/// Where Support reads conversations from and what its actions do in the main window's workspace.
struct SupportChatSource {
    /// The account Support is acting for right now.
    let activeAccountId: @MainActor () -> String?
    /// The active account's conversations, active and archived.
    let conversations: @MainActor () -> (active: [ChatItem], archived: [ChatItem])
    /// The conversation the workspace has open, if any.
    let selectedChatId: @MainActor () -> String?
    /// Opens a conversation of the active account by id, exactly as selecting it in the chat list
    /// does. Answers false when the account has no such conversation any more.
    let selectChat: @MainActor (_ chatId: String) -> Bool
    /// The app's direct-chat start: reuses the canonical direct chat with the person or founds one
    /// (`startDirectConversation`), then opens it. Nothing is created when the active account is
    /// no longer the given one.
    let startDirectChat: @MainActor (NewChatRecipient, _ accountId: String) async -> String?
}

extension SupportChatSource {
    static func workspace(_ workspace: WorkspaceState) -> Self {
        let accountId = workspace.activeAccountId
        return Self(
            activeAccountId: { [weak workspace] in workspace?.activeAccountId == accountId ? accountId : nil },
            conversations: { [weak workspace] in
                guard let workspace, let accountId, workspace.activeAccountId == accountId else { return ([], []) }
                return (
                    workspace.chatsByAccount[accountId] ?? [],
                    workspace.archivedChatsByAccount[accountId] ?? []
                )
            },
            selectedChatId: { [weak workspace] in workspace?.selectedChat?.id },
            selectChat: { [weak workspace] chatId in
                guard let workspace, let accountId, workspace.activeAccountId == accountId,
                    let chat = workspace.chatItem(accountId: accountId, chatId: chatId)
                else { return false }
                workspace.selectChat(chat)
                return true
            },
            startDirectChat: { [weak workspace] recipient, accountId in
                guard let workspace, workspace.activeAccountId == accountId else { return nil }
                return await workspace.startDirectChat(
                    with: recipient, expectedAccountId: accountId, reportingErrors: false)
            }
        )
    }
}

@MainActor
@Observable
final class SupportChatViewModel {
    /// The support account as MDK reads the build's key; nil until resolved, and for good when
    /// `isUnavailable`.
    private(set) var contact: MemberRefFfi?
    /// No key in this build, or one MDK cannot read: Support shows its links alone.
    private(set) var isUnavailable: Bool
    /// True while Start Chat is creating or opening the conversation.
    private(set) var isStarting = false
    /// Start Chat did not end in the support chat. Cleared by dismissing the alert.
    var showsFailure = false
    /// The support chat this appearance of the page opened on its own, so it opens it once and a
    /// later move to another conversation is not undone behind the person's back.
    private(set) var openedChatId: String?
    /// The chat Start Chat opened, for as long as this account's Settings live.
    private(set) var startedChatId: String?

    /// Leaving the page invalidates its pending presentation, while the explicit chat start
    /// continues through the ordinary workspace action.
    @ObservationIgnored private var visitID = UUID()
    @ObservationIgnored private let pubkey: String?
    @ObservationIgnored private let runtime: (any MarmotRuntime)?
    /// The conversation that was open before Support opened its chat, and under which account, so
    /// leaving Support puts the chat list back where the person left it.
    @ObservationIgnored private var restoreTarget: (accountId: String, chatId: String?)?

    init(pubkey: String?, runtime: (any MarmotRuntime)?) {
        self.pubkey = pubkey
        self.runtime = runtime
        isUnavailable = pubkey == nil || runtime == nil
    }

    /// For previews: a page whose support account is already known.
    init(resolvedContact: MemberRefFfi) {
        pubkey = resolvedContact.memberRef
        runtime = nil
        contact = resolvedContact
        isUnavailable = false
    }

    /// Reads the build's support key through MDK. A local decode: nothing is fetched or created.
    func resolveContact() async {
        guard contact == nil, !isUnavailable else { return }
        guard let pubkey, let runtime else {
            isUnavailable = true
            return
        }
        do {
            let member = try await FFIExecutor.run { try runtime.normalizeMemberRef(memberRef: pubkey) }
            contact = member
        } catch {
            isUnavailable = true
        }
    }

    /// Keep the displayed Support conversation while it is selected and still eligible. Otherwise
    /// offer the newest direct chat, including archived chats, as New Chat and “Message” do.
    func supportChatId(from source: SupportChatSource) -> String? {
        guard let contact else { return nil }
        let conversations = source.conversations()
        var chatIds = DirectChatChoices.existing(
            withPeer: contact.accountIdHex,
            active: conversations.active,
            archived: conversations.archived
        ).map(\.id)
        // The returned direct chat can appear before its row has a peer or a conversation kind.
        if let startedChatId,
            let row = conversations.active.first(where: { $0.id == startedChatId })
                ?? conversations.archived.first(where: { $0.id == startedChatId }),
            !row.isAuthoritativeGroup, row.selfMembership == .member, row.directPeerAccountIdHex == nil
        {
            chatIds.append(startedChatId)
        }
        if let openedChatId, source.selectedChatId() == openedChatId, chatIds.contains(openedChatId) {
            return openedChatId
        }
        return chatIds.first
    }

    /// A chat that was already selected when Support appeared counts as shown for this visit.
    func didShow(_ chatId: String) {
        openedChatId = chatId
    }

    /// Only the first Support conversation shown during a visit opens automatically.
    var shouldOpenAutomatically: Bool {
        openedChatId == nil
    }

    /// Opens the existing support chat. Never creates a chat, sends anything, or unarchives one:
    /// an archived support chat opens where it is, as any archived chat does.
    func open(_ chatId: String, from source: SupportChatSource) {
        guard supportChatId(from: source) == chatId else { return }
        openedChatId = chatId
        guard source.selectedChatId() != chatId else { return }
        rememberRestoreTarget(from: source)
        _ = source.selectChat(chatId)
    }

    /// Start Chat: the person's explicit go-ahead to create the support chat, through the app's
    /// ordinary direct-chat start, as iOS does.
    func start(from source: SupportChatSource) async {
        guard let contact, let accountId = source.activeAccountId(), !isStarting else { return }
        let visit = visitID
        isStarting = true
        showsFailure = false
        defer { isStarting = false }
        rememberRestoreTarget(from: source)

        let chatId = await source.startDirectChat(Self.recipient(for: contact), accountId)

        guard !Task.isCancelled, source.activeAccountId() == accountId else { return }
        // A just-founded chat may still have no projected peer when the person next opens Support.
        if let chatId { startedChatId = chatId }
        guard visit == visitID else { return }
        if let chatId {
            openedChatId = chatId
        } else {
            // MDK's reason stays out of it, as on iOS: support is a destination, not a contact the
            // person picked, so "not on White Noise" or a relay detail would not help them.
            showsFailure = true
        }
    }

    /// The page went away: put back the conversation that was open before Support opened its
    /// chat, unless the person has since moved on to another one or another account.
    func leave(from source: SupportChatSource) {
        defer {
            visitID = UUID()
            restoreTarget = nil
            openedChatId = nil
            showsFailure = false
        }
        guard let restoreTarget, let openedChatId,
            source.activeAccountId() == restoreTarget.accountId,
            source.selectedChatId() == openedChatId,
            let previous = restoreTarget.chatId, previous != openedChatId
        else { return }
        _ = source.selectChat(previous)
    }

    private func rememberRestoreTarget(from source: SupportChatSource) {
        guard restoreTarget == nil, let accountId = source.activeAccountId() else { return }
        restoreTarget = (accountId, source.selectedChatId())
    }

    static func recipient(for contact: MemberRefFfi) -> NewChatRecipient {
        NewChatRecipient(
            sourceQuery: contact.memberRef,
            memberRef: contact.memberRef,
            accountIdHex: contact.accountIdHex,
            npub: contact.npub,
            displayName: L10n.string("White Noise Support"),
            pictureURL: nil
        )
    }
}
