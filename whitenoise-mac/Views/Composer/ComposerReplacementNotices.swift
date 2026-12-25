import AppKit
import SwiftUI

/// Replaces the composer for a group the local account left or was removed from:
/// the transcript stays readable, but the core would reject any send
/// (`invalid_transition`), so no input is offered.
struct MembershipEndedComposerNotice: View {
    let membership: ChatSelfMembership

    var body: some View {
        ComposerEndedFooter(
            title: membership.endedDescription ?? "",
            systemImage: membership.endedSymbolName,
            detail: ChatSelfMembership.endedHistoryExplanation
        )
        .accessibilityIdentifier("composer.membershipEnded")
    }
}

/// The footer that stands in for the composer once this account can no longer send in a chat: a
/// centred headline, and a line on what still works when there is one. It has no card of its
/// own, like the pending invite (M-6): the footer's surface keeps scrolled messages out from
/// under it.
struct ComposerEndedFooter: View {
    let title: String
    let systemImage: String?
    var detail: String? = nil

    var body: some View {
        // At the empty states' sizes (M-186), still a content-height footer at the bottom so the
        // last messages stay readable above it.
        ComposerReplacementHeader(systemImage: systemImage, title: { Text(title) }, detail: detail)
            .padding(.top, 16)
            .padding(.bottom, 12)
            .frame(maxWidth: .infinity)
    }
}

#Preview("Ended footer") {
    VStack(spacing: 12) {
        ComposerEndedFooter(
            title: ChatSelfMembership.left.endedDescription ?? "",
            systemImage: ChatSelfMembership.left.endedSymbolName,
            detail: ChatSelfMembership.endedHistoryExplanation
        )
        ComposerEndedFooter(
            title: GroupLifecycle.ended.composerNotice ?? "",
            systemImage: GroupLifecycle.ended.symbolName
        )
    }
    .padding()
    .frame(width: 480)
}

/// Replaces the composer until the user accepts or declines a pending invite (M-6).
///
/// The inviter line and envelope sit centered above the bounded Decline / Accept row. Blocking the
/// inviter is not offered here: the inviter line opens their profile, where Block User lives.
struct PendingGroupInviteComposerNotice: View {
    @Environment(WorkspaceState.self) private var workspace
    @Environment(SessionState.self) private var session
    @Environment(\.locale) private var locale
    let chat: ChatItem
    let conversation: ConversationViewModel

    /// Whether the conversation footer shows this prompt for `chat`: the order the footer checks
    /// in, where an ended group, an ended membership or a blocked direct peer outranks the invite.
    /// Shared so whatever else depends on "this invite is still being answered" agrees with it.
    static func isShown(for chat: ChatItem, isBlockedDirectPeer: Bool) -> Bool {
        chat.lifecycle.allowsMessaging && !chat.isNoLongerMember && !isBlockedDirectPeer
            && chat.pendingConfirmation
    }

    var body: some View {
        let alertsModel = session.accountScope?.peerPqKeyAlerts
        let welcomeAlerts = alertsModel?.welcomeAlerts(forGroupIdHex: chat.id) ?? []
        let acceptBlockedByKeyAlert = !welcomeAlerts.isEmpty

        // At the empty states' sizes (M-186): the envelope, the invitation and its consequence,
        // then the answer row a step further off.
        VStack(spacing: 20) {
            if let alertsModel, !welcomeAlerts.isEmpty {
                PeerPqKeyAlertsBanner(
                    alerts: welcomeAlerts,
                    model: alertsModel,
                    displayName: { accountIdHex in
                        alertsModel.displayName(
                            forAccountIdHex: accountIdHex, nicknames: workspace.activeContactNicknames)
                    }
                )
                .frame(maxWidth: 460)
            }

            ComposerReplacementHeader(
                systemImage: "envelope",
                title: {
                    PendingInviteInviterLine(
                        message: inviteMessage,
                        inviterName: inviterName,
                        onOpenProfile: openInviterProfile
                    )
                },
                detail: acceptBlockedByKeyAlert
                    ? L10n.string(
                        "Accepting this invitation is blocked until you confirm the changed security key above.",
                        locale: locale
                    )
                    : L10n.string(
                        "If you decline, this chat will be removed from your chat list.", locale: locale)
            )

            PendingInviteActionButtons(
                accept: { await conversation.attempt { await workspace.acceptGroupInvite(for: chat) } },
                decline: { confirm in
                    await conversation.attempt {
                        await workspace.declineGroupInvite(
                            for: chat, confirmAdminStepDown: confirm,
                            advisory: session.accountScope?.groupChangeAdvisory)
                    }
                },
                isAccepting: workspace.isAcceptingGroupInvite,
                isDeclining: workspace.isDecliningGroupInvite,
                isAcceptDisabled: acceptBlockedByKeyAlert,
                usesGlass: true
            )
            // M-4: the largest capsules here, where the row stands alone like a sheet footer.
            .controlSize(.extraLarge)
        }
        .multilineTextAlignment(.center)
        .fixedSize(horizontal: false, vertical: true)
        .padding(.top, 16)
        .padding(.bottom, 12)
        .frame(maxWidth: .infinity)
        // The footer's background is drawn by the host, edge to edge (M-17).
        // `.contain` keeps the identifier on the prompt: applied to the bare stack it overrode every
        // child's, so Accept and Decline both answered to "composer.pendingGroupInvite".
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("composer.pendingGroupInvite")
        // This prompt replaces the composer, so the roster (and with it the inviter) has no
        // other reason to load for the chat that most needs it.
        .task(id: chat.id) {
            workspace.ensureGroupInviterLoaded(forGroupIdHex: chat.id)
        }
    }

    /// Opens the inviter's profile once they resolve; nil until then, so the line stays plain text.
    private var openInviterProfile: (() -> Void)? {
        guard let inviter = workspace.pendingInviteInviterIdentity(for: chat) else { return nil }
        let name = inviterName
        return { [workspace, chat] in
            Task { await workspace.showContactDetails(for: inviter, named: name, invitedTo: chat) }
        }
    }

    private var inviteMessage: String {
        String(
            format: L10n.string("%@ invited you to a secure chat.", locale: locale),
            PeerDisplayText.templateFragment(inviterName)
        )
    }

    /// Who to name as the inviter, best source first.
    ///
    /// The group record's welcome sender is the only authoritative answer — a chat-list row
    /// carries no welcomer, which is why this used to guess from the preview and land on
    /// "Someone" for the case an invite is most often seen in: a direct chat with no messages
    /// yet, whose preview is empty. `directPeerName` covers a record that kept no welcome
    /// sender: a one-to-one has exactly one other member, so they are the inviter.
    private var inviterName: String {
        workspace.inviterDisplayName(forGroupIdHex: chat.id)
            ?? directPeerName
            ?? previewSenderName
            ?? workspace.inviterIdentifierLabel(forGroupIdHex: chat.id)
            ?? L10n.string("Someone", locale: locale)
    }

    /// The other party in a direct chat, and only once a peer has actually resolved — a title
    /// standing in for an unresolved peer is the shortened group id, which names nobody.
    private var directPeerName: String? {
        guard chat.isDirect, chat.directPeerAccountIdHex != nil else { return nil }
        return chat.title.nilIfBlank
    }

    private var previewSenderName: String? {
        let preview = chat.preview.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let separator = preview.firstIndex(of: ":") else { return nil }
        let candidate = String(preview[..<separator]).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !candidate.isEmpty,
            candidate != L10n.string("You", locale: locale),
            candidate != chat.title
        else { return nil }
        return candidate
    }
}

/// Decline for a direct chat that is still an invitation from someone you have since blocked.
/// The blocked notice takes the footer, so without this the invitation could only be answered
/// after unblocking them. Accept is not offered: the chat would open with sending blocked.
struct BlockedPendingInviteDecline: View {
    @Environment(\.locale) private var locale
    /// Declines the chat's invitation (`PendingInviteActionButtons.decline`).
    let decline: (_ confirmAdminStepDown: @escaping @MainActor () async -> Bool) async -> Void
    /// The decline is waiting on the core.
    let isDeclining: Bool
    /// Another invitation is being accepted; the decline waits for it.
    let isAccepting: Bool

    var body: some View {
        VStack(spacing: 8) {
            Text(L10n.string("If you decline, this chat will be removed from your chat list.", locale: locale))
                .font(.caption)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)

            PendingInviteActionButtons(
                accept: nil, decline: decline, isAccepting: isAccepting, isDeclining: isDeclining
            )
            .controlSize(.large)
        }
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("composer.blockedPendingInvite")
    }
}

/// The invite's sentence beside an envelope, centered over the answer buttons.
///
/// Once the inviter resolves, the line opens their profile — the invitee's chance to check who
/// this is, npub included, and to block them, before answering. It is a plain button with the
/// system link pointer and a tooltip, the treatment the transcript's link cards use, so the
/// sentence reads as text rather than as a third button beside Decline and Accept.
///
/// The whole sentence is the target rather than only the name: SwiftUI's in-text links draw in the
/// tint with no hover underline and leave the keyboard focus loop, so a name-only link would be
/// harder to see and reach than this.
private struct PendingInviteInviterLine: View {
    @Environment(\.locale) private var locale
    let message: String
    /// The name inside `message`, for the tooltip and VoiceOver hint.
    let inviterName: String
    /// Opens the inviter's profile; nil while the inviter is unresolved.
    let onOpenProfile: (() -> Void)?

    var body: some View {
        if let onOpenProfile {
            Button(action: onOpenProfile) {
                PendingInviteMessageLabel(message: message)
            }
            .buttonStyle(.plain)
            .pointerStyle(.link)
            .help(viewContactLabel)
            .accessibilityHint(viewContactLabel)
            .accessibilityIdentifier("composer.pendingGroupInvite.inviter")
        } else {
            PendingInviteMessageLabel(message: message)
        }
    }

    private var viewContactLabel: String {
        String(format: L10n.string("View contact %@", locale: locale), inviterName)
    }
}

/// The invite sentence, in the header's title type; the envelope stands above it (M-186).
private struct PendingInviteMessageLabel: View {
    let message: String

    var body: some View {
        Text(message)
    }
}

#Preview("Membership ended notice") {
    VStack(spacing: 12) {
        MembershipEndedComposerNotice(membership: .left)
        MembershipEndedComposerNotice(membership: .removed)
    }
    .padding()
    .frame(width: 480)
}

#if DEBUG
    #Preview("Pending invite notice") {
        let chat = ChatItem.samples[0]
        PendingGroupInviteComposerNotice(
            chat: chat,
            conversation: ConversationViewModel(
                account: AccountItem.samples[0], groupIdHex: chat.id,
                runtime: FakeMarmotRuntime(accounts: [], storageRootPath: NSTemporaryDirectory()))
        )
        .environment(WorkspaceState.preview())
        .environment(SessionState())
        .padding()
        .frame(width: 520)
    }
#endif

#Preview("Blocked pending invite") {
    VStack(spacing: 8) {
        BlockedConversationComposerNotice()
        BlockedPendingInviteDecline(decline: { _ in }, isDeclining: false, isAccepting: false)
    }
    .padding()
    .frame(width: 520)
}

#Preview("Pending invite inviter line") {
    VStack(spacing: 12) {
        // Resolved: the line opens the inviter's profile.
        PendingInviteInviterLine(
            message: "Alice invited you to a secure chat.",
            inviterName: "Alice",
            onOpenProfile: {}
        )
        // Unresolved: plain text.
        PendingInviteInviterLine(
            message: "Someone invited you to a secure chat.",
            inviterName: "Someone",
            onOpenProfile: nil
        )
    }
    .multilineTextAlignment(.center)
    .padding()
}
