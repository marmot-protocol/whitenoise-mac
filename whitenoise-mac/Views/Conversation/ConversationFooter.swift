import AppKit
import MarmotKit
import SwiftUI

/// What the conversation footer shows and where, shared with the views that float beside it.
enum ConversationFooterLayout {
    /// From the conversation's sides to the composer and the notices that replace it: the
    /// conversation's 16 pt side line, which the header's avatar and the transcript keep too.
    static let horizontalInset: CGFloat = 16
    /// From the window's bottom edge to the composer: the same as its sides, so it sits evenly in
    /// the conversation's bottom corners.
    static let bottomInset: CGFloat = horizontalInset
    /// The footer's coordinate space, for controls that place something relative to its edges.
    nonisolated static let coordinateSpace = "conversationFooter"

    /// Whether the footer holds the composer rather than a notice in its place. Mirrors the
    /// order of the footer's notices in `ConversationView.body`.
    static func showsComposer(for chat: ChatItem, isBlockedDirectPeer: Bool) -> Bool {
        chat.lifecycle.allowsMessaging && !chat.isNoLongerMember && !isBlockedDirectPeer
            && !chat.pendingConfirmation
            && !BlockedLeavePresentation.isBlocked(
                leaveRequestPending: chat.leaveRequestPending, leaveBlocked: chat.leaveBlocked)
    }
}

/// Whether the conversation uses the system's bottom scroll edge (macOS 26 and later). Then the
/// footer is hosted in the transcript's bottom split-item accessory, so AppKit draws its scroll
/// edge behind it (M-3, M-17). Before 26 the footer floats over the transcript as it always has.
enum ConversationScrollEdges {
    static var areNative: Bool {
        if #available(macOS 26, *) { return true }
        return false
    }
}

/// The conversation footer: the "receiving earlier messages" notice, then the composer or the
/// notice that replaces it. Reports its height, which the transcript's foot row reserves so the
/// newest message rests above it on every system.
struct ConversationFooter<Composer: View>: View {
    @Environment(WorkspaceState.self) private var workspace
    @Environment(SessionState.self) private var session
    let chat: ChatItem
    let model: ConversationViewModel
    let deviceLinking: DeviceLinkingViewModel
    let blockedUsersModel: BlockedUsersViewModel
    let moderationReporter: ModerationReporter?
    let isSelectionMode: Bool
    let isBlockedDirectPeer: Bool
    /// Declines this chat's invitation where the footer offers it without the invite prompt (a
    /// direct chat whose inviter was blocked).
    let declineInvite: (_ confirmAdminStepDown: @escaping @MainActor () async -> Bool) async -> Void
    /// That decline is waiting on the core.
    let isDecliningInvite: Bool
    /// An invitation is being accepted, which holds every decline until it finishes.
    let isAcceptingInvite: Bool
    @Binding var measuredHeight: CGFloat
    /// Message selection's bar, which takes the composer's place and margins while selecting (M-20).
    let selectionBar: ConversationSelectionBar?
    let composer: Composer

    init(
        chat: ChatItem,
        model: ConversationViewModel,
        deviceLinking: DeviceLinkingViewModel,
        blockedUsersModel: BlockedUsersViewModel,
        moderationReporter: ModerationReporter?,
        isSelectionMode: Bool,
        isBlockedDirectPeer: Bool,
        declineInvite: @escaping (_ confirmAdminStepDown: @escaping @MainActor () async -> Bool) async -> Void,
        isDecliningInvite: Bool,
        isAcceptingInvite: Bool,
        measuredHeight: Binding<CGFloat>,
        selectionBar: ConversationSelectionBar? = nil,
        @ViewBuilder composer: () -> Composer
    ) {
        self.chat = chat
        self.model = model
        self.deviceLinking = deviceLinking
        self.blockedUsersModel = blockedUsersModel
        self.moderationReporter = moderationReporter
        self.isSelectionMode = isSelectionMode
        self.isBlockedDirectPeer = isBlockedDirectPeer
        self.declineInvite = declineInvite
        self.isDecliningInvite = isDecliningInvite
        self.isAcceptingInvite = isAcceptingInvite
        self._measuredHeight = measuredHeight
        self.selectionBar = selectionBar
        // Built by the caller's body, so the state the composer reads is that view's dependency
        // wherever the footer is hosted.
        self.composer = composer()
    }

    var body: some View {
        VStack(spacing: 6) {
            if let alertsModel = session.accountScope?.peerPqKeyAlerts {
                let memberIds = Set(
                    (workspace.groupMemberDetailsCache[chat.id]?.map(\.memberIdHex) ?? [])
                        + (chat.directPeerAccountIdHex.map { [$0] } ?? [])
                )
                let chatAlerts = alertsModel.alerts(forGroupIdHex: chat.id, memberAccountIds: memberIds)
                    .filter { !(chat.pendingConfirmation && $0.source == .welcome) }
                if !chatAlerts.isEmpty {
                    PeerPqKeyAlertsBanner(
                        alerts: chatAlerts,
                        model: alertsModel,
                        displayName: { accountIdHex in
                            alertsModel.displayName(
                                forAccountIdHex: accountIdHex, nicknames: workspace.activeContactNicknames)
                        }
                    )
                    .padding(.horizontal, ConversationFooterLayout.horizontalInset)
                }
            }

            ChatHistoryReceivingNotice(model: deviceLinking, groupIdHex: chat.id)
                .padding(.horizontal, ConversationFooterLayout.horizontalInset)

            if isSelectionMode, let selectionBar {
                // Selecting hides the composer, not the voice: the passage stays reachable to
                // pause or stop it.
                ReadAloudFooterItems(model: model.readAloud)
                    .padding(.horizontal, ConversationFooterLayout.horizontalInset)
                selectionBar
                    .padding(.horizontal, 16)
                    // Align the bar with the composer's bottom inset.
                    .padding(.bottom, 16)
            } else if !isSelectionMode {
                VStack(spacing: 8) {
                    // Above the composer and above whatever notice replaces it: a message in a
                    // chat that can no longer be written to can still be read aloud, and the
                    // passage has to stay reachable to pause or stop it.
                    ReadAloudFooterItems(model: model.readAloud)
                    if let failure = model.actionFailure {
                        ComposerNotice(message: failure, onDismiss: { model.actionFailure = nil })
                    }
                    // The core rejects sends to a group the local account left or was
                    // removed from (`invalid_transition`), so the whole composer —
                    // reply/media drafts included — gives way to an explanatory notice.
                    if !chat.lifecycle.allowsMessaging {
                        // A disband or ReInit ends messaging on this group id for everyone,
                        // members included, so it outranks where this account stood in it.
                        GroupLifecycleComposerNotice(
                            lifecycle: chat.lifecycle,
                            reinitSuccessorStatus: model.reinitSuccessorStatus,
                            isDismissingReinitNotice: model.isDismissingReinitNotice,
                            dismissReinitNoticeFailure: model.dismissReinitNoticeFailure,
                            onDismissReinitNotice: { Task { await model.dismissReinitSuccessorNotice() } }
                        )
                    } else if chat.isNoLongerMember {
                        MembershipEndedComposerNotice(membership: chat.selfMembership)
                    } else if isBlockedDirectPeer {
                        BlockedConversationComposerNotice()
                        // The invitation is answered here (M-6); blocking its sender must not
                        // leave it without a way to decline.
                        if chat.pendingConfirmation {
                            BlockedPendingInviteDecline(
                                decline: declineInvite, isDeclining: isDecliningInvite, isAccepting: isAcceptingInvite)
                        }
                    } else if chat.pendingConfirmation {
                        PendingGroupInviteComposerNotice(chat: chat, conversation: model)
                    } else if BlockedLeavePresentation.isBlocked(
                        leaveRequestPending: chat.leaveRequestPending, leaveBlocked: chat.leaveBlocked)
                    {
                        BlockedLeaveNotice(
                            canCancel: model.canCancelBlockedLeave,
                            isCancelling: model.isCancellingLeave,
                            failure: model.cancelLeaveFailure,
                            onCancel: { Task { await model.cancelBlockedLeave() } }
                        )
                    } else {
                        composer
                    }
                }
                .padding(.horizontal, ConversationFooterLayout.horizontalInset)
                .padding(.bottom, ConversationFooterLayout.bottomInset)
                // M-17: the centered invite prompt (and the ended-membership, ended-group and
                // blocked footers beside it) has no field or card of its own, so the footer's
                // standard surface runs to the conversation's sides and bottom and keeps scrolled
                // messages out from under its text. Inside the measured footer, so the reserved
                // height still covers it.
                .background {
                    if PendingGroupInviteComposerNotice.isShown(for: chat, isBlockedDirectPeer: isBlockedDirectPeer)
                        || !chat.lifecycle.allowsMessaging || chat.isNoLongerMember || isBlockedDirectPeer
                    {
                        MessagesComposerBarBackground()
                            .ignoresSafeArea(edges: .bottom)
                    }
                }
            }
        }
        .coordinateSpace(.named(ConversationFooterLayout.coordinateSpace))
        .onGeometryChange(for: CGFloat.self) { proxy in
            ceil(proxy.size.height)
        } action: { newHeight in
            guard abs(newHeight - measuredHeight) > 1 else { return }
            measuredHeight = newHeight
        }
    }
}

#if DEBUG
    #Preview("Conversation footer") {
        @Previewable @State var height: CGFloat = 0
        let runtime = FakeMarmotRuntime(accounts: [], storageRootPath: NSTemporaryDirectory())
        let chat = ChatItem.samples[0]
        ConversationFooter(
            chat: chat,
            model: ConversationViewModel(account: AccountItem.samples[0], groupIdHex: chat.id, runtime: runtime),
            deviceLinking: .preview(),
            blockedUsersModel: BlockedUsersViewModel(accountRef: "preview", runtime: runtime),
            moderationReporter: nil,
            isSelectionMode: false,
            isBlockedDirectPeer: false,
            declineInvite: { _ in },
            isDecliningInvite: false,
            isAcceptingInvite: false,
            measuredHeight: $height
        ) {
            Text(verbatim: "Composer")
                .frame(maxWidth: .infinity, minHeight: 36)
                .background { MessagesComposerFieldBackground() }
        }
        .environment(WorkspaceState.preview())
        .environment(SessionState())
        .frame(width: 480)
    }
#endif
