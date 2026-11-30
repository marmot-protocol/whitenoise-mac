//
//  GroupViews.swift
//  whitenoise-mac
//
//  Group management UI: member rows, diagnostics rows, the follow control, and the
//  group-image picker/results. Group info lives in `GroupDetails/`, a contact's profile in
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
                    .font(.system(.caption, design: .monospaced))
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
        member.canPromote || member.offersRemoveAdmin || member.canRemove
    }

    private var isGroupCommitInFlight: Bool {
        GroupCommitGuard.isInFlight(
            workspace: workspace, endingGroupIds: endingGroupIds, isBulkLeavingChats: isBulkLeavingChats)
    }

    /// The row's trailing menu and its context menu offer exactly the same commands.
    private var memberActionItems: GroupMemberActionItems {
        GroupMemberActionItems(
            member: member,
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

    var body: some View {
        HStack(spacing: 10) {
            Button {
                Task { await workspace.showContactDetails(for: member) }
            } label: {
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
                    memberActionItems
                } label: {
                    Image(systemName: "ellipsis")
                        .frame(width: 28, height: 28)
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()
                .help(L10n.string("More"))
                .accessibilityLabel(L10n.string("More"))
                .disabled(isGroupCommitInFlight)
            }
        }
        // The same commands on a right-click anywhere on the row (M-30).
        .contextMenu {
            if hasActions && !isGroupCommitInFlight {
                memberActionItems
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

/// A member's commands, shared by the row's trailing menu and its context menu so the two can
/// never differ: text only, the role changes first, then removal on its own after a divider.
/// Removal asks first, so its title carries an ellipsis and `onRemove` only opens the question.
struct GroupMemberActionItems: View {
    let member: GroupMemberItem
    let onPromote: () -> Void
    let onDemote: () -> Void
    let onRemove: () -> Void

    var body: some View {
        if member.canPromote {
            Button(L10n.string("Make Admin"), action: onPromote)
        }

        if member.offersRemoveAdmin {
            Button(L10n.string("Remove Admin"), action: onDemote)
        }

        if member.canRemove {
            if member.canPromote || member.offersRemoveAdmin {
                Divider()
            }
            Button(L10n.string("Remove from Group…"), role: .destructive, action: onRemove)
        }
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
/// action row and as a full-width row in chat info, rather than as a chip trailing a label.
struct ContactFollowControl: View {
    @Environment(WorkspaceState.self) private var workspace
    let accountIdHex: String
    /// Draws the control as a settings row instead: "Follow" on the leading edge and a switch,
    /// progress or Retry trailing. Chat info's Contact section uses it; the profile keeps the button.
    var drawsAsRow = false

    var body: some View {
        // Never offer to follow another identity on this device, not just the active one.
        if !workspace.canOfferFollow(accountIdHex: accountIdHex) {
            EmptyView()
        } else if drawsAsRow {
            ContactFollowRow(
                status: workspace.contactFollowStatus(accountIdHex: accountIdHex),
                isToggling: workspace.isTogglingFollow,
                onToggle: { [workspace, accountIdHex] in await workspace.toggleFollow(accountIdHex: accountIdHex) },
                onRetry: { [workspace, accountIdHex] in
                    Task { await workspace.refreshFollowStatus(forContactIdHex: accountIdHex) }
                }
            )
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

/// Follow as a grouped-form row: a switch while the relationship is known, progress while it is
/// read, and a Retry when it could not be. The switch runs the same toggle as the profile's
/// button and is disabled while that toggle is in flight; it holds the value it was flipped to
/// until the toggle settles, so it does not spring back for the length of the round trip.
private struct ContactFollowRow: View {
    let status: ContactFollowStatus
    /// A follow change is in flight, for this contact or another.
    let isToggling: Bool
    let onToggle: () async -> Void
    let onRetry: () -> Void
    @State private var pendingValue: Bool?

    var body: some View {
        switch status {
        case .loading:
            LabeledContent(L10n.string("Follow")) {
                ProgressView()
                    .controlSize(.small)
                    .accessibilityLabel(L10n.string("Checking…"))
            }
            .accessibilityIdentifier("contact.details.follow.loading")

        case .known(let isFollowing):
            WNToggle(
                isOn: Binding(
                    get: { pendingValue ?? isFollowing },
                    set: { newValue in
                        guard newValue != isFollowing, !isToggling else { return }
                        pendingValue = newValue
                        Task {
                            await onToggle()
                            pendingValue = nil
                        }
                    }
                )
            ) {
                Text(L10n.string("Follow"))
            }
            .disabled(isToggling)
            .accessibilityIdentifier("contact.details.follow")

        case .unavailable:
            LabeledContent(L10n.string("Follow")) {
                Button(L10n.string("Retry"), action: onRetry)
                    .wnSecondaryButtonStyle()
                    .wnButtonShape(.capsule)
                    .buttonBorderShape(.capsule)
                    .controlSize(.regular)
                    .help(L10n.string("Couldn't check whether you follow this person."))
                    .accessibilityIdentifier("contact.details.follow.retry")
            }
        }
    }
}

#Preview("Follow row") {
    Form {
        Section {
            ContactFollowControl(accountIdHex: "peer", drawsAsRow: true)
        }
    }
    .formStyle(.grouped)
    .environment(WorkspaceState.preview())
    .frame(width: 320, height: 120)
}

struct GroupImagePickerSheet: View {
    @Environment(WorkspaceState.self) private var workspace
    @Environment(\.endingGroupIds) private var endingGroupIds
    @Environment(\.isBulkLeavingChats) private var isBulkLeavingChats
    @State private var isFileImporterPresented = false
    @State private var cropModel: AvatarCropViewModel?
    /// One prompter per host: Clear asks from this sheet, a crop commit from the crop sheet over it.
    @State private var clearAdvisory = GroupChangeAdvisoryPrompter()
    @State private var cropAdvisory = GroupChangeAdvisoryPrompter()

    private let columns = [
        GridItem(.adaptive(minimum: 132, maximum: 168), spacing: 12)
    ]

    private var isGroupCommitInFlight: Bool {
        GroupCommitGuard.isInFlight(
            workspace: workspace, endingGroupIds: endingGroupIds, isBulkLeavingChats: isBulkLeavingChats)
    }

    var body: some View {
        @Bindable var workspace = workspace

        VStack(spacing: 0) {
            if let chat = workspace.selectedChat {
                HStack(spacing: 12) {
                    ProfileImageAvatarView(
                        seed: chat.avatarSeed,
                        initials: chat.title,
                        sanitizedPictureURL: chat.sanitizedPictureURL,
                        localImagePayload: chat.groupImagePayload,
                        size: 46,
                        isSelected: false
                    )

                    VStack(alignment: .leading, spacing: 2) {
                        Text(chat.title)
                            .font(.headline)
                            .lineLimit(1)
                        Text(L10n.string("Group image"))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }

                    Spacer()

                    Button(L10n.string("Close"), role: .cancel) {
                        workspace.closeGroupImagePicker()
                    }
                    .wnSecondaryButtonStyle()
                    .controlSize(.small)
                    .keyboardShortcut(.cancelAction)
                }
                .padding(.horizontal, 18)
                .padding(.vertical, 16)

                Divider()

                VStack(spacing: 12) {
                    HStack {
                        Button {
                            isFileImporterPresented = true
                        } label: {
                            Label(L10n.string("Choose from Mac"), systemImage: "photo.badge.plus")
                        }
                        .disabled(isGroupCommitInFlight)

                        Text(L10n.string("or search the web"))
                            .font(.caption)
                            .foregroundStyle(.secondary)

                        Spacer()
                    }

                    HStack(spacing: 8) {
                        TextField(L10n.string("Search images"), text: $workspace.groupImageSearchQuery)
                            .textFieldStyle(.roundedBorder)
                            .onSubmit {
                                Task { await workspace.searchGroupImages() }
                            }

                        if workspace.isSearchingGroupImages {
                            ProgressView()
                                .controlSize(.small)
                        }

                        Button {
                            Task { await workspace.searchGroupImages() }
                        } label: {
                            Label(L10n.string("Search"), systemImage: "magnifyingglass")
                        }
                        .wnPrimaryButtonStyle()
                        .disabled(
                            workspace.groupImageSearchQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                                || workspace.isSearchingGroupImages
                        )
                        .help(L10n.string("Search"))
                    }

                    Text(L10n.string("Search terms are sent to Openverse."))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)

                    HStack {
                        SettingsErrorView(error: workspace.lastError)
                        Spacer()

                        if chat.pictureURL != nil || chat.groupImageHashHex != nil {
                            Button(role: .destructive) {
                                Task { await workspace.clearGroupImage(advisory: clearAdvisory) }
                            } label: {
                                Label(L10n.string("Clear"), systemImage: "xmark.circle")
                            }
                            .controlSize(.small)
                            .disabled(isGroupCommitInFlight)
                        }
                    }
                    .frame(minHeight: 24)

                    ScrollView {
                        if workspace.groupImageResults.isEmpty {
                            ContentUnavailableView(
                                workspace.isSearchingGroupImages
                                    ? L10n.string("Searching") : L10n.string("No images"),
                                systemImage: "photo.on.rectangle.angled"
                            )
                            .frame(maxWidth: .infinity, minHeight: 300)
                        } else {
                            LazyVGrid(columns: columns, spacing: 12) {
                                ForEach(workspace.groupImageResults) { result in
                                    Button {
                                        let loader = workspace.groupImageSourceLoader
                                        crop { try await AvatarImageCropSource.data(for: result, using: loader) }
                                    } label: {
                                        GroupImageResultTile(result: result)
                                    }
                                    .buttonStyle(.plain)
                                    .disabled(isGroupCommitInFlight)
                                }
                            }
                            .padding(.vertical, 2)
                        }
                    }
                }
                .padding(18)
            }
        }
        .frame(width: 620, height: 560)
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

    /// Opens the crop editor on whichever source was picked. Committing the crop closes this sheet
    /// too, through `finishGroupImageUpdate`.
    private func crop(loadData: @escaping @MainActor () async throws -> Data) {
        cropModel = AvatarCropViewModel(
            loadData: loadData,
            commit: { [workspace, cropAdvisory] data in
                try await workspace.setGroupImage(croppedImageData: data, advisory: cropAdvisory)
            }
        )
    }
}

struct GroupImageResultTile: View {
    let result: GroupImageSearchResult

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            ZStack {
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(WNColor.fillSecondary)

                if let imageURL = result.previewURL {
                    DownsampledAsyncImage(url: imageURL, maxPixelSize: 320) { image in
                        image
                            .resizable()
                            .scaledToFill()
                    } placeholder: {
                        Image(systemName: "photo")
                            .font(.title2)
                            .foregroundStyle(.secondary)
                    }
                } else {
                    Image(systemName: "photo")
                        .font(.title2)
                        .foregroundStyle(.secondary)
                }
            }
            .aspectRatio(1.18, contentMode: .fit)
            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))

            Text(result.title)
                .font(.caption.weight(.semibold))
                .lineLimit(2)
                .multilineTextAlignment(.leading)
                .frame(maxWidth: .infinity, alignment: .leading)

            Text(result.creditLine)
                .font(.caption2)
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(8)
        .background(WNColor.backgroundPrimary, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(WNColor.borderTertiary, lineWidth: 1)
        }
        .contentShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
    }
}
