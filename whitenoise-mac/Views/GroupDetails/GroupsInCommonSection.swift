//
//  GroupsInCommonSection.swift
//  whitenoise-mac
//
//  The groups you share with a contact, each opening that group. Shown on a contact's profile
//  and in a direct chat's info.
//

import SwiftUI

struct GroupsInCommonSection: View {
    let groups: [ChatItem]
    let isLoading: Bool
    let hadFailures: Bool
    let onOpen: (ChatItem) -> Void
    /// Opens Add to Group; nil hides the row (your own profile, a blocked person, no account).
    var onAddToGroup: (() -> Void)? = nil

    /// The row's second line, or nil when it would be blank or only repeat the group's name, so a
    /// shared group's name shows once (M-8).
    static func visibleSubtitle(of group: ChatItem) -> String? {
        let subtitle = group.subtitle.trimmingCharacters(in: .whitespacesAndNewlines)
        let title = group.title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !subtitle.isEmpty, subtitle.localizedCaseInsensitiveCompare(title) != .orderedSame else {
            return nil
        }
        return subtitle
    }

    var body: some View {
        // `GroupsInCommon.candidates` already leaves direct chats out, so the rows and the
        // failure state describe the same conversations.
        let shown = groups
        Section(L10n.string("Groups in Common")) {
            if isLoading && shown.isEmpty {
                HStack(spacing: 8) {
                    ProgressView()
                        .controlSize(.small)
                    Text(L10n.string("Checking shared groups…"))
                        .foregroundStyle(WNColor.backgroundContentSecondary)
                }
            } else if shown.isEmpty && !hadFailures {
                // Only a lookup that checked every group may say there are none.
                Label(L10n.string("No groups in common"), systemImage: "person.2.slash")
                    .foregroundStyle(WNColor.backgroundContentSecondary)
            } else if !shown.isEmpty {
                ForEach(shown) { commonGroup in
                    Button {
                        onOpen(commonGroup)
                    } label: {
                        HStack(spacing: 10) {
                            ProfileImageAvatarView(
                                seed: commonGroup.avatarSeed,
                                initials: commonGroup.title,
                                sanitizedPictureURL: commonGroup.sanitizedPictureURL,
                                localImagePayload: commonGroup.groupImagePayload,
                                asset: commonGroup.avatarAsset,
                                size: 34,
                                isSelected: false
                            )
                            // Another chat, shown inside an open one (perhaps an invitation): held by its own state.
                            .holdingInviteImages(
                                chatID: commonGroup.id, isPendingInvitation: commonGroup.pendingConfirmation)
                            VStack(alignment: .leading, spacing: 2) {
                                // The member rows' title style, so a person's groups read like the
                                // group's people.
                                Text(commonGroup.title)
                                    .font(.body.weight(.medium))
                                    .foregroundStyle(WNColor.backgroundContentPrimary)
                                    .lineLimit(1)
                                if let subtitle = Self.visibleSubtitle(of: commonGroup) {
                                    Text(subtitle)
                                        .font(.caption)
                                        .foregroundStyle(WNColor.backgroundContentSecondary)
                                        .lineLimit(1)
                                }
                            }
                            Spacer()
                            Image(systemName: "chevron.right")
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(.tertiary)
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }

            if hadFailures {
                Text(L10n.string("Some groups could not be checked."))
                    .font(.caption)
                    .foregroundStyle(WNColor.backgroundContentSecondary)
            }

            // Drawn as group info's Add Members… row.
            if let onAddToGroup {
                Button(action: onAddToGroup) {
                    Label(L10n.string("Add to Group…"), systemImage: "person.2.badge.plus")
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .help(L10n.string("You can add people only to groups where you’re an admin."))
            }
        }
    }
}

#Preview {
    Form {
        GroupsInCommonSection(
            groups: [
                ChatItem(
                    id: "book-club",
                    title: "Book club",
                    subtitle: "Book club",
                    preview: "",
                    updatedAt: nil,
                    avatarSeed: "book-club",
                    pictureURL: nil,
                    unreadCount: 0
                )
            ],
            isLoading: false,
            hadFailures: true,
            onOpen: { _ in },
            onAddToGroup: {}
        )
        GroupsInCommonSection(groups: [], isLoading: true, hadFailures: false, onOpen: { _ in })
    }
    .formStyle(.grouped)
    .frame(width: 520, height: 320)
}
