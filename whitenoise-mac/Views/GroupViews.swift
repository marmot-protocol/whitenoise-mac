//
//  GroupViews.swift
//  whitenoise-mac
//
//  Group management UI: member rows, diagnostics rows, the follow control, and the
//  group-image picker. Group info lives in `GroupDetails/`, a contact's profile in
//  `ContactDetails/`.
//

import MarmotKit
import SwiftUI
import UniformTypeIdentifiers

struct GroupDiagnosticsValueRow: View {
    let title: String
    let value: String
    var lineLimit = 2
    var copyable = true
    /// The title's style. Diagnostics use a compact medium weight; a row among ordinary form rows
    /// passes `.body` so its title matches its neighbours'.
    var titleFont: Font = .subheadline.weight(.medium)

    private var displayValue: String {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? L10n.string("None") : trimmed
    }

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                Text(title)
                    .font(titleFont)

                Text(displayValue)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(lineLimit)
                    // Keys and ids are told apart by both ends, so an overlong one loses its middle.
                    .truncationMode(.middle)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }

            // A quiet trailing glyph that confirms the copy in place, as the profile's npub does.
            if copyable && !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                CopyToClipboardButton(
                    value: value, actionDescription: String(format: L10n.string("Copy %@"), title)
                ) { isConfirming in
                    Image(systemName: isConfirming ? "checkmark" : "doc.on.doc")
                        .font(.callout)
                        .foregroundStyle(
                            isConfirming ? WNColor.intentionSuccessContent : WNColor.backgroundContentSecondary)
                }
                .buttonStyle(.borderless)
            }
        }
    }
}

/// One person in Chat Info's roster. Clicking another member's row pushes their profile page, the
/// same page a transcript avatar or an invitation's inviter opens (M-158); the trailing ⋯ and a
/// right-click keep their commands in one menu. Your own row is only a label: there is nothing to
/// do to yourself here.
struct GroupMemberRow: View {
    @Environment(WorkspaceState.self) private var workspace
    @Environment(\.endingGroupIds) private var endingGroupIds
    @Environment(\.isBulkLeavingChats) private var isBulkLeavingChats
    @Environment(SessionState.self) private var session
    @State private var showRemoveConfirmation = false
    /// The Block / Unblock question waiting for an answer, as `ContactBlockingSection` holds it.
    @State private var pendingBlockIntent: Bool?
    @State private var blockFailure: String?
    let member: GroupMemberItem
    var avatar = GroupMemberAvatar()
    /// The account's live block list, for Block User / Unblock User. Nil leaves them out.
    var blockedUsersModel: BlockedUsersViewModel? = nil

    private var isMutating: Bool {
        workspace.mutatingGroupMemberId == member.id
    }

    private var isGroupCommitInFlight: Bool {
        GroupCommitGuard.isInFlight(
            workspace: workspace, endingGroupIds: endingGroupIds, isBulkLeavingChats: isBulkLeavingChats)
    }

    /// Another profile on this Mac, or yourself: no Message, Follow or Block, as on a profile.
    private var isLocalProfile: Bool {
        member.isSelf || workspace.isLocalAccount(accountIdHex: member.id)
    }

    private var isBlocked: Bool {
        blockedUsersModel?.isBlocked(accountID: member.id) == true
    }

    /// The row's menu and its context menu offer exactly the same commands.
    private var actionItems: GroupMemberActionItems {
        GroupMemberActionItems(
            member: member,
            onMessage: isLocalProfile || isBlocked ? nil : { Task { await workspace.messageContact(recipient) } },
            isMessageEnabled: !workspace.isCreatingChat,
            follow: followItem,
            block: blockItem,
            onPromote: {
                Task {
                    await workspace.promoteGroupMember(member, advisory: session.accountScope?.groupChangeAdvisory)
                }
            },
            onDemote: {
                Task {
                    await workspace.demoteGroupMember(member, advisory: session.accountScope?.groupChangeAdvisory)
                }
            },
            onRemove: { showRemoveConfirmation = true }
        )
    }

    /// Follow or Unfollow once the relationship is known; nothing while it is not, since the
    /// toggle needs to know which way it goes.
    private var followItem: GroupMemberActionItems.Follow? {
        guard !isLocalProfile, !isBlocked, workspace.canOfferFollow(accountIdHex: member.id),
            case .known(let isFollowing) = workspace.contactFollowStatus(accountIdHex: member.id)
        else { return nil }
        return GroupMemberActionItems.Follow(
            isFollowing: isFollowing,
            isEnabled: !workspace.isTogglingFollow
        ) { [workspace, member] in
            Task { await workspace.toggleFollow(accountIdHex: member.id) }
        }
    }

    private var blockItem: GroupMemberActionItems.Block? {
        guard !isLocalProfile, let blockedUsersModel else { return nil }
        return GroupMemberActionItems.Block(
            accountID: member.id, model: blockedUsersModel,
            onConfirm: { pendingBlockIntent = $0 }, onFailure: { blockFailure = $0 }
        )
    }

    /// The member as the direct-chat flow takes them: the same nickname-first label the profile
    /// used to hand Message before its own read resolved.
    private var recipient: NewChatRecipient {
        let nickname = workspace.activeContactNicknames.nickname(forContactAccountIdHex: member.id)
        return NewChatRecipient(
            sourceQuery: member.id,
            memberRef: member.npub.isEmpty ? member.id : member.npub,
            accountIdHex: member.id,
            npub: member.npub,
            displayName: nickname ?? member.profileName,
            publishedDisplayName: WorkspaceState.publishedContactName(member.profileName, overriddenBy: nickname),
            displayNameIsPrivate: WorkspaceState.nicknameIsPrivate(nickname, over: member.profileName),
            pictureURL: nil
        )
    }

    var body: some View {
        let items = actionItems
        Group {
            if member.isSelf {
                // Nothing to open: a plain label, with no pointer or hover affordance.
                GroupMemberRowLabel(member: member, avatar: avatar, isMutating: isMutating)
            } else {
                HStack(spacing: 4) {
                    Button {
                        Task { await workspace.showContactDetails(for: member) }
                    } label: {
                        GroupMemberRowLabel(member: member, avatar: avatar, isMutating: isMutating)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(member.displayName)
                    .accessibilityHint(L10n.string("View Profile"))
                    .accessibilityIdentifier("group.member.row")

                    if items.hasItems, !isMutating {
                        GroupMemberMoreMenu(items: items)
                    }
                }
                // The same commands on a right-click anywhere on the row (M-30).
                .contextMenu {
                    if items.hasItems { items }
                }
            }
        }
        .confirmationDialog(
            L10n.string("Remove this member?"),
            isPresented: $showRemoveConfirmation,
            titleVisibility: .visible
        ) {
            Button(L10n.string("Remove from Group"), role: .destructive) {
                Task {
                    await workspace.removeGroupMember(member, advisory: session.accountScope?.groupChangeAdvisory)
                }
            }
            .disabled(isGroupCommitInFlight)
            Button(L10n.string("Cancel"), role: .cancel) {}
        } message: {
            Text(
                String(
                    format: L10n.string("This removes %@ from the group."),
                    PeerDisplayText.templateFragment(member.displayName)))
        }
        .contactBlockConfirmation(
            intent: $pendingBlockIntent,
            model: blockedUsersModel,
            accountID: member.id,
            reporter: session.accountScope?.moderationReporter,
            onFailure: { blockFailure = $0 }
        )
        .alert(
            L10n.string("Something went wrong"),
            isPresented: Binding(
                get: { blockFailure != nil },
                set: { if !$0 { blockFailure = nil } }
            ),
            presenting: blockFailure
        ) { _ in
            Button(L10n.string("OK"), role: .cancel) {}
        } message: { message in
            Text(message)
        }
    }
}

/// A roster row's face: the avatar, the name with its badges, the key or account under it, and a
/// spinner while a change to this member runs.
private struct GroupMemberRowLabel: View {
    let member: GroupMemberItem
    let avatar: GroupMemberAvatar
    let isMutating: Bool

    var body: some View {
        HStack(spacing: 10) {
            // The display name, not precomputed initials: the avatar derives its own, so the
            // roster draws the same two letters as the member picker.
            ProfileImageAvatarView(
                seed: member.id,
                initials: member.displayName,
                sanitizedPictureURL: avatar.sanitizedPictureURL,
                localImagePayload: avatar.imagePayload,
                size: 36,
                isSelected: false
            )

            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(member.displayName)
                        .font(.body.weight(.medium))
                        .lineLimit(1)

                    if member.isSelf {
                        GroupMemberBadge(kind: .you)
                    }

                    if member.isAdmin {
                        GroupMemberBadge(kind: .admin)
                    }
                }

                // Your own row already says "You" in its badge, so it shows the key the
                // others see instead of saying it twice.
                Text(member.isSelf ? DisplayText.short(member.npub, head: 12, tail: 8) : member.detailLabel)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }

            Spacer(minLength: 0)

            if isMutating {
                ProgressView()
                    .controlSize(.small)
            }
        }
        .contentShape(Rectangle())
    }
}

/// The trailing ⋯ of another member's row: their commands as a menu, with no indicator (S06).
private struct GroupMemberMoreMenu: View {
    let items: GroupMemberActionItems

    var body: some View {
        Menu {
            items
        } label: {
            Image(systemName: "ellipsis")
                .foregroundStyle(.secondary)
                .frame(width: 28, height: 28)
                .contentShape(Rectangle())
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
        .help(L10n.string("More"))
        .accessibilityLabel(L10n.string("More"))
        .accessibilityIdentifier("group.member.more")
    }
}

/// A member's commands, shared by the row's menu and its context menu so the two can never
/// differ: each with the symbol the app uses for that action elsewhere — Message and Follow first, then the role changes, then Remove from Group
/// and Block User together after a divider. Removal and blocking ask first, so their titles
/// carry an ellipsis and their actions only open the question.
struct GroupMemberActionItems: View {
    struct Follow {
        let isFollowing: Bool
        let isEnabled: Bool
        let action: () -> Void
    }

    struct Block {
        let retrySectionTitle: String?
        let title: String
        let symbol: String
        let role: ButtonRole?
        let isEnabled: Bool
        let action: () -> Void

        init(
            accountID: String, model: BlockedUsersViewModel,
            onConfirm: @escaping (Bool) -> Void, onFailure: @escaping (String) -> Void
        ) {
            isEnabled = model.canMutate(accountID: accountID)
            let blocked = model.isBlocked(accountID: accountID)
            if let pending = model.uncertainIntent, pending.accountID == accountID.lowercased(),
                pending.blocked == blocked
            {
                // A projection can already show the desired state while its publication is uncertain.
                // Only the user's Retry may send the same previously confirmed change again.
                retrySectionTitle = L10n.string(pending.blocked ? "Block User" : "Unblock User")
                title = L10n.string("Retry")
                symbol = "arrow.clockwise"
                role = nil
                action = {
                    Task {
                        guard model.uncertainIntent == pending else { return }
                        await model.setBlocked(pending.blocked, accountID: pending.accountID)
                        if model.uncertainIntent == pending, let error = model.error { onFailure(error) }
                    }
                }
            } else {
                retrySectionTitle = nil
                // Until the projection changes, its normal confirmation still offers Block and Report.
                title = blocked ? L10n.string("Unblock User…") : L10n.string("Block User…")
                symbol = blocked ? "person.crop.circle.badge.checkmark" : "hand.raised"
                role = blocked ? nil : .destructive
                action = { onConfirm(!blocked) }
            }
        }
    }

    let member: GroupMemberItem
    /// Nil for no Message: one of this Mac's own profiles, or someone blocked.
    var onMessage: (() -> Void)? = nil
    var isMessageEnabled = true
    var follow: Follow? = nil
    var block: Block? = nil
    let onPromote: () -> Void
    let onDemote: () -> Void
    let onRemove: () -> Void

    private var hasContactItems: Bool { onMessage != nil || follow != nil }
    private var hasRoleItems: Bool { member.canPromote || member.offersRemoveAdmin }
    private var hasFinalItems: Bool { member.canRemove || block != nil }

    /// Whether the menu would list anything at all.
    var hasItems: Bool { hasContactItems || hasRoleItems || hasFinalItems }

    var body: some View {
        // Menus draw their symbols only when asked to (K03, M-166).
        Group {
            if let onMessage {
                Button(L10n.string("Message"), systemImage: "message", action: onMessage)
                    .disabled(!isMessageEnabled)
            }

            if let follow {
                Button(
                    follow.isFollowing ? L10n.string("Unfollow") : L10n.string("Follow"),
                    systemImage: follow.isFollowing ? "person.badge.minus" : "person.badge.plus",
                    action: follow.action
                )
                .disabled(!follow.isEnabled)
            }

            if hasContactItems && hasRoleItems {
                Divider()
            }

            if member.canPromote {
                Button(L10n.string("Make Admin"), systemImage: "star", action: onPromote)
            }

            if member.offersRemoveAdmin {
                Button(L10n.string("Remove Admin"), systemImage: "star.slash", action: onDemote)
            }

            if hasFinalItems && (hasContactItems || hasRoleItems) {
                Divider()
            }

            if let block {
                let button = Button(block.title, systemImage: block.symbol, role: block.role, action: block.action)
                    .disabled(!block.isEnabled)
                if let title = block.retrySectionTitle {
                    Section(title) { button }
                } else {
                    button
                }
            }

            if member.canRemove {
                Button(
                    L10n.string("Remove from Group…"), systemImage: "minus.circle", role: .destructive, action: onRemove
                )
            }
        }
        .menuLabelIcons()
    }
}

extension GroupMemberItem {
    /// Whether the member menu offers Remove Admin. Your own admin role is given up only through
    /// Step Down as Admin, which asks first, so your own row never offers it.
    fileprivate var offersRemoveAdmin: Bool {
        canDemote && !isSelf
    }
}

#Preview("Member actions") {
    let member = GroupMemberItem(
        id: "member-2",
        displayName: "Ivo Linden",
        publishedDisplayName: nil,
        profileName: "Ivo Linden",
        npub: "npub1member2",
        accountLabel: nil,
        isLocal: false,
        isAdmin: false,
        isSelf: false,
        canRemove: true,
        canPromote: true,
        canDemote: false
    )
    Form {
        Section {
            GroupMemberRow(member: member)
        }
    }
    .formStyle(.grouped)
    .environment(WorkspaceState.preview())
    .environment(SessionState())
    .frame(width: 320, height: 140)
}

/// Follow/unfollow for one contact. The control keeps its place in the row through all three
/// states — reading, known, and failed — so a relationship that cannot be read reads as a
/// problem to retry rather than as a feature that isn't there.
///
/// Every state fills the width it is given, so it reads as a primary action in the profile's
/// action row rather than as a chip trailing a label. Chat Info draws its own glass circle
/// (`ChatInfoFollowButton`) over the same follow state.
struct ContactFollowControl: View {
    @Environment(WorkspaceState.self) private var workspace
    let accountIdHex: String

    var body: some View {
        // Never offer to follow another identity on this device, not just the active one.
        if !workspace.canOfferFollow(accountIdHex: accountIdHex) {
            EmptyView()
        } else {
            switch workspace.contactFollowStatus(accountIdHex: accountIdHex) {
            case .loading:
                HStack(spacing: 6) {
                    ProgressView()
                        .controlSize(.small)
                    Text(L10n.string("Checking…"))
                        .foregroundStyle(WNColor.backgroundContentSecondary)
                }
                .frame(maxWidth: .infinity)
                .accessibilityIdentifier("contact.details.follow.loading")

            case .known(let isFollowing):
                Button {
                    Task { await workspace.toggleFollow(accountIdHex: accountIdHex) }
                } label: {
                    if workspace.isTogglingFollow {
                        ProgressView()
                            .controlSize(.small)
                            .frame(maxWidth: .infinity)
                    } else {
                        Label(
                            isFollowing ? L10n.string("Unfollow") : L10n.string("Follow"),
                            systemImage: isFollowing ? "person.badge.minus" : "person.badge.plus"
                        )
                        .frame(maxWidth: .infinity)
                    }
                }
                .wnSecondaryButtonStyle()
                .disabled(workspace.isTogglingFollow)
                .accessibilityLabel(isFollowing ? L10n.string("Unfollow") : L10n.string("Follow"))
                .accessibilityIdentifier("contact.details.follow")

            case .unavailable:
                Button {
                    Task { await workspace.refreshFollowStatus(forContactIdHex: accountIdHex) }
                } label: {
                    Label(L10n.string("Retry"), systemImage: "arrow.clockwise")
                        .frame(maxWidth: .infinity)
                }
                .wnSecondaryButtonStyle()
                .help(L10n.string("Couldn't check whether you follow this person."))
                .accessibilityIdentifier("contact.details.follow.retry")
            }
        }
    }
}

/// `WebImageSearchSheet` for the selected group's picture, from chat info or the conversation
/// menu, with the group's other two sources — a file, or no picture — in the row under the search.
///
/// Every source goes through the crop editor, and committing the crop closes this sheet through
/// `finishGroupImageUpdate`.
struct GroupImagePickerSheet: View {
    @Environment(WorkspaceState.self) private var workspace
    @Environment(\.endingGroupIds) private var endingGroupIds
    @Environment(\.isBulkLeavingChats) private var isBulkLeavingChats
    @State private var model: WebImageSearchViewModel
    @State private var isFileImporterPresented = false
    @State private var cropModel: AvatarCropViewModel?
    /// One prompter per host: Remove asks from this sheet, a crop commit from the crop sheet over it.
    @State private var clearAdvisory = GroupChangeAdvisoryPrompter()
    @State private var cropAdvisory = GroupChangeAdvisoryPrompter()

    /// One search model per presentation, so reopening the sheet starts a fresh search.
    init(searchClient: any GroupImageSearchClient) {
        _model = State(initialValue: WebImageSearchViewModel(client: searchClient))
    }

    private var isGroupCommitInFlight: Bool {
        GroupCommitGuard.isInFlight(
            workspace: workspace, endingGroupIds: endingGroupIds, isBulkLeavingChats: isBulkLeavingChats)
    }

    var body: some View {
        WebImageSearchSheet(
            model: model,
            isCommitting: workspace.isSavingGroupImage || isGroupCommitInFlight,
            hostError: workspace.lastError,
            onCancel: { workspace.closeGroupImagePicker() },
            onNext: { result in
                let loader = workspace.groupImageSourceLoader
                crop { try await AvatarImageCropSource.data(for: result, using: loader) }
            },
            header: {
                WebImageSearchHeader(
                    title: workspace.selectedChat?.title ?? L10n.string("Group image"),
                    subtitle: L10n.string("Group image"),
                    onClose: { workspace.closeGroupImagePicker() }
                ) {
                    if let chat = workspace.selectedChat {
                        ProfileImageAvatarView(
                            seed: chat.avatarSeed,
                            initials: chat.title,
                            sanitizedPictureURL: chat.sanitizedPictureURL,
                            localImagePayload: chat.groupImagePayload,
                            size: 46,
                            isSelected: false
                        )
                    }
                }
            },
            sources: {
                GroupImageOtherSources(
                    hasImage: workspace.selectedChat.map { $0.pictureURL != nil || $0.groupImageHashHex != nil }
                        ?? false,
                    isDisabled: isGroupCommitInFlight,
                    onChooseFile: { isFileImporterPresented = true },
                    onRemove: { Task { await workspace.clearGroupImage(advisory: clearAdvisory) } }
                )
            }
        )
        .fileImporter(
            isPresented: $isFileImporterPresented,
            allowedContentTypes: [.image],
            allowsMultipleSelection: false
        ) { result in
            switch result {
            case .success(let urls):
                guard let url = urls.first else { return }
                crop { try await AvatarImageCropSource.data(fromFileURL: url) }
            case .failure(let error):
                workspace.reportUserActionError(UserFacingError.message(for: error))
            }
        }
        .avatarCropSheet($cropModel, advisory: cropAdvisory)
        .groupChangeAdvisoryAlert(clearAdvisory)
        .onDisappear {
            clearAdvisory.cancelPending()
            cropAdvisory.cancelPending()
        }
    }

    /// Opens the crop editor on whichever source was picked.
    private func crop(loadData: @escaping @MainActor () async throws -> Data) {
        cropModel = AvatarCropViewModel(
            loadData: loadData,
            commit: { [workspace, cropAdvisory] data in
                try await workspace.setGroupImage(croppedImageData: data, advisory: cropAdvisory)
            }
        )
    }
}

/// The group's sources besides the web: a file from this Mac, and taking the picture away.
private struct GroupImageOtherSources: View {
    let hasImage: Bool
    let isDisabled: Bool
    let onChooseFile: () -> Void
    let onRemove: () -> Void

    var body: some View {
        HStack(spacing: 8) {
            Button(action: onChooseFile) {
                Label(L10n.string("Choose from Files"), systemImage: "folder")
            }

            if hasImage {
                Button(role: .destructive, action: onRemove) {
                    Label(L10n.string("Remove photo"), systemImage: "xmark.circle")
                }
            }

            Spacer(minLength: 0)
        }
        .wnSecondaryButtonStyle()
        .controlSize(.small)
        .disabled(isDisabled)
    }
}

#Preview("Group image sources") {
    GroupImageOtherSources(hasImage: true, isDisabled: false, onChooseFile: {}, onRemove: {})
        .padding()
        .frame(width: 584)
}
