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

    /// Only groups: a direct chat with someone is not a group you share with them, so it is
    /// left out of the list (and of the empty state's count).
    static func sharedGroups(in chats: [ChatItem]) -> [ChatItem] {
        chats.filter { !$0.isDirect }
    }

    var body: some View {
        let shown = Self.sharedGroups(in: groups)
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
                                size: 34,
                                isSelected: false
                            )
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
            onOpen: { _ in }
        )
        GroupsInCommonSection(groups: [], isLoading: true, hadFailures: false, onOpen: { _ in })
    }
    .formStyle(.grouped)
    .frame(width: 520, height: 320)
}
