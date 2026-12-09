//
//  SupportChatViewModel.swift
//  whitenoise-mac
//
//  Settings → Support: the direct chat with the White Noise Support account, as on iOS
//  (`SupportChatEntryModel` / `SupportChatViewModel`). Opening the page offers an existing chat.
//  A new one is created only when the person presses Start Chat.
//

import Foundation
import MarmotKit
import Observation

/// A pending Start may open its result only while the user is still waiting at the same destination.
struct SupportChatNavigation: Equatable {
    let selection: WorkspaceSelection?
    let selectedMessageIDs: Set<String>
    let composePane: ComposePane?
    let lookupRevision: UInt64
    let query: String
    let members: [String]
    let name: String
    let description: String
    let retention: UInt64
    let messageDraftRevision: UInt64?
    let recordingRevision: UInt64
    let isRecording: Bool

    init(_ workspace: WorkspaceState) {
        selection = workspace.selection
        selectedMessageIDs = workspace.selectedTimelineMessageIds
        composePane = workspace.isNewChatComposerVisible ? workspace.composePane : nil
        lookupRevision = workspace.newChatLookupGeneration
        query = workspace.newChatQuery
        members = workspace.newChatRecipients.map(\.accountIdHex)
        name = workspace.newChatName
        description = workspace.newChatDescription
        retention = workspace.groupDraftRetentionSecs
        messageDraftRevision = workspace.selectedComposerDraftKey.flatMap {
            workspace.composerDraftMutationGenerations[$0]
        }
        recordingRevision = workspace.voiceRecordingPreparationGeneration
        isRecording = workspace.isRecordingVoiceMessage || workspace.isPreparingVoiceRecording
    }
}

/// The Settings visit and the account's main-window actions.
struct SupportChatSource {
    let activeAccountId: @MainActor () -> String?
    let conversations: @MainActor () -> (active: [ChatItem], archived: [ChatItem])
    let navigation: @MainActor () -> SupportChatNavigation?
    let isVisiting: @MainActor () -> Bool
    let selectChat: @MainActor (_ chatId: String) -> Bool
    let startDirectChat: @MainActor (NewChatRecipient, _ accountId: String) async -> String?

    static func workspace(
        _ workspace: WorkspaceState,
        isVisiting: @escaping @MainActor () -> Bool = { true },
        showMain: @escaping @MainActor () -> Void = {}
    ) -> Self {
        let accountId = workspace.activeAccountId
        return Self(
            activeAccountId: { [weak workspace] in workspace?.activeAccountId == accountId ? accountId : nil },
            conversations: { [weak workspace] in
                guard let workspace, let accountId, workspace.activeAccountId == accountId else { return ([], []) }
                return (workspace.chatsByAccount[accountId] ?? [], workspace.archivedChatsByAccount[accountId] ?? [])
            },
            navigation: { [weak workspace] in workspace.map(SupportChatNavigation.init) },
            isVisiting: isVisiting,
            selectChat: { [weak workspace] chatId in
                guard let workspace, let accountId, workspace.activeAccountId == accountId,
                    let chat = workspace.chatItem(accountId: accountId, chatId: chatId)
                else { return false }
                if workspace.selection != .chat(chatId) || workspace.isNewChatComposerVisible
                    || workspace.isGroupDetailsPresented || workspace.contactDetailsTarget != nil
                {
                    workspace.selectChat(chat)
                }
                showMain()
                return true
            },
            startDirectChat: { [weak workspace] recipient, accountId in
                guard let workspace, workspace.activeAccountId == accountId else { return nil }
                return await workspace.startDirectChat(
                    with: recipient, expectedAccountId: accountId, presentResult: false)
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
    /// The chat Start Chat opened, for as long as this account's Settings live.
    private(set) var startedChatId: String?

    /// Leaving the page invalidates its pending presentation, while the explicit chat start
    /// continues through the ordinary workspace action.
    @ObservationIgnored private var visitID = UUID()
    @ObservationIgnored private let pubkey: String?
    @ObservationIgnored private let runtime: (any MarmotRuntime)?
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

    /// Offer the newest eligible direct conversation, including archived conversations.
    func supportChatId(from source: SupportChatSource) -> String? {
        guard let contact else { return nil }
        let conversations = source.conversations()
        if let newest = DirectChatChoices.existing(
            withPeer: contact.accountIdHex, active: conversations.active, archived: conversations.archived
        ).first {
            return newest.id
        }
        guard let startedChatId,
            let row = conversations.active.first(where: { $0.id == startedChatId })
                ?? conversations.archived.first(where: { $0.id == startedChatId }),
            !row.isAuthoritativeGroup, row.selfMembership == .member, row.directPeerAccountIdHex == nil
        else { return nil }
        return row.id
    }

    func open(_ chatId: String, from source: SupportChatSource) {
        guard source.isVisiting(), supportChatId(from: source) == chatId else { return }
        _ = source.selectChat(chatId)
    }

    func start(from source: SupportChatSource) async {
        guard source.isVisiting(), let contact, let accountId = source.activeAccountId(), !isStarting else { return }
        let visit = visitID
        let navigation = source.navigation()
        isStarting = true
        showsFailure = false
        defer { isStarting = false }

        let chatId = await source.startDirectChat(Self.recipient(for: contact), accountId)

        guard source.activeAccountId() == accountId else { return }
        if let chatId { startedChatId = chatId }
        guard !Task.isCancelled, visit == visitID, source.isVisiting(), source.navigation() == navigation else {
            return
        }
        if let chatId {
            _ = source.selectChat(chatId)
        } else {
            showsFailure = true
        }
    }

    func leave() {
        visitID = UUID()
        showsFailure = false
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
