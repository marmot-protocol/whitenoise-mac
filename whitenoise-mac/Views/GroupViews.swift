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
    @Environment(WorkspaceState.self) private var workspace
    let title: String
    let value: String
    var lineLimit = 2
    var copyable = true

    private var displayValue: String {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? L10n.string("None") : trimmed
    }

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                Text(title)
                    .font(.subheadline.weight(.medium))

                Text(displayValue)
                    .font(.system(.caption, design: .monospaced))
                    .foregroundStyle(.secondary)
                    .lineLimit(lineLimit)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }

            if copyable && !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                Button {
                    workspace.copyText(value)
                } label: {
                    Image(systemName: "doc.on.doc")
                        .frame(width: 24, height: 24)
                }
                .wnSecondaryButtonStyle()
                .controlSize(.small)
                .help(String(format: L10n.string("Copy %@"), title))
            }
        }
    }
}

struct GroupMemberRow: View {
    @Environment(WorkspaceState.self) private var workspace
    @Environment(\.endingGroupIds) private var endingGroupIds
    @Environment(\.isBulkLeavingChats) private var isBulkLeavingChats
    @Environment(SessionState.self) private var session
    @State private var showRemoveConfirmation = false
    let member: GroupMemberItem
    var avatar = GroupMemberAvatar()

    private var isMutating: Bool {
        workspace.mutatingGroupMemberId == member.id
    }

    private var hasActions: Bool {
        member.canPromote || member.canDemote || member.canRemove
    }

    private var isGroupCommitInFlight: Bool {
        GroupCommitGuard.isInFlight(
            workspace: workspace, endingGroupIds: endingGroupIds, isBulkLeavingChats: isBulkLeavingChats)
    }

    var body: some View {
        HStack(spacing: 10) {
            Button {
                Task { await workspace.showContactDetails(for: member) }
            } label: {
                HStack(spacing: 10) {
                    ProfileImageAvatarView(
                        seed: member.id,
                        initials: member.initials,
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

                    Spacer()
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(
                String(format: L10n.string("View contact %@"), member.displayName)
            )

            if isMutating {
                ProgressView()
                    .controlSize(.small)
            }

            if hasActions {
                Menu {
                    Group {
                        if member.canPromote {
                            Button {
                                Task {
                                    await workspace.promoteGroupMember(
                                        member, advisory: session.accountScope?.groupChangeAdvisory)
                                }
                            } label: {
                                Label(L10n.string("Make Admin"), systemImage: "star")
                            }
                        }

                        if member.canDemote {
                            Button {
                                Task {
                                    await workspace.demoteGroupMember(
                                        member, advisory: session.accountScope?.groupChangeAdvisory)
                                }
                            } label: {
                                Label(
                                    member.isSelf ? L10n.string("Demote Myself") : L10n.string("Remove Admin"),
                                    systemImage: "star.slash"
                                )
                            }
                        }

                        if member.canRemove {
                            Button(role: .destructive) {
                                showRemoveConfirmation = true
                            } label: {
                                Label(L10n.string("Remove from Group"), systemImage: "person.badge.minus")
                            }
                        }
                    }
                    .menuLabelIcons()
                } label: {
                    Image(systemName: "ellipsis.circle")
                        .frame(width: 28, height: 28)
                }
                .menuStyle(.borderlessButton)
                .disabled(isGroupCommitInFlight)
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
    }
}

/// Follow/unfollow for one contact. The control keeps its place in the row through all three
/// states — reading, known, and failed — so a relationship that cannot be read reads as a
/// problem to retry rather than as a feature that isn't there.
///
/// Every state fills the width it is given, so it reads as a primary action in the profile's
/// action row and as a full-width row in chat info, rather than as a chip trailing a label.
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
    @State private var actionError: String?
    @State private var isDismissed = false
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
            hostError: actionError,
            onCancel: { workspace.closeGroupImagePicker() },
            onNext: { result in
                actionError = nil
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
                    onChooseFile: {
                        actionError = nil
                        isFileImporterPresented = true
                    },
                    onRemove: {
                        actionError = nil
                        // Keep the commit uncancelled if the sheet closes mid-flight so an
                        // approved advisory retry or two-step URL + image clear finishes; only
                        // drop late local error state once the sheet is gone.
                        Task {
                            let error = await workspace.clearGroupImage(advisory: clearAdvisory)
                            guard !isDismissed else { return }
                            actionError = error
                        }
                    }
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
                actionError = UserFacingError.message(for: error)
            }
        }
        .avatarCropSheet($cropModel, advisory: cropAdvisory)
        .groupChangeAdvisoryAlert(clearAdvisory)
        .onDisappear {
            isDismissed = true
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
