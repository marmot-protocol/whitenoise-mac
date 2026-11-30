//
//  GroupDetailsHero.swift
//  whitenoise-mac
//
//  The identity block that opens group info: a large avatar, the name, one line of context,
//  and the description. Ported from the iOS client's `groupIdentitySection`.
//

import SwiftUI

/// The centred identity block at the top of group info, and of a contact's profile.
///
/// It draws no avatar of its own: the caller hands one in, so this view depends on nothing but
/// the values it is given and the avatar keeps whatever image policy its own view enforces.
/// An empty description draws nothing; whoever may edit it reaches it through the Edit quick
/// action beneath.
struct GroupDetailsHero<Avatar: View, TitleAccessory: View>: View {
    let title: String
    /// One line of context under the name; `nil` draws none.
    let subtitle: String?
    let description: String
    /// Set when the reader may change the group image; the avatar becomes its button.
    var onEditImage: (() -> Void)?
    /// Controls drawn just past the name's trailing edge — a contact's nickname actions.
    let titleAccessory: TitleAccessory
    let avatar: Avatar

    init(
        title: String,
        subtitle: String?,
        description: String,
        onEditImage: (() -> Void)? = nil,
        @ViewBuilder titleAccessory: () -> TitleAccessory,
        @ViewBuilder avatar: () -> Avatar
    ) {
        self.title = title
        self.subtitle = subtitle
        self.description = description
        self.onEditImage = onEditImage
        self.titleAccessory = titleAccessory()
        self.avatar = avatar()
    }

    var body: some View {
        VStack(spacing: 12) {
            if let onEditImage {
                Button(action: onEditImage) {
                    avatar
                }
                .buttonStyle(.plain)
                .help(L10n.string("Set group image"))
                .accessibilityLabel(L10n.string("Set group image"))
            } else {
                avatar
            }

            VStack(spacing: 4) {
                // A hidden copy of the accessory balances the real one, so the name stays centred
                // under the avatar without measuring anything.
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    titleAccessory
                        .hidden()
                        .accessibilityHidden(true)
                    Text(title)
                        .font(.title3.weight(.semibold))
                        .foregroundStyle(.primary)
                        .multilineTextAlignment(.center)
                        // Long names wrap rather than cut off the part that tells groups apart;
                        // the tooltip covers anything longer still.
                        .lineLimit(4)
                        .fixedSize(horizontal: false, vertical: true)
                        .help(title)
                    titleAccessory
                }

                if let subtitle {
                    Text(subtitle)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                }
            }

            if !description.isEmpty {
                Text(description)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .lineLimit(4)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
                    // The whole of a description longer than four lines.
                    .help(description)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 8)
    }
}

extension GroupDetailsHero where TitleAccessory == EmptyView {
    init(
        title: String,
        subtitle: String?,
        description: String,
        onEditImage: (() -> Void)? = nil,
        @ViewBuilder avatar: () -> Avatar
    ) {
        self.init(
            title: title,
            subtitle: subtitle,
            description: description,
            onEditImage: onEditImage,
            titleAccessory: { EmptyView() },
            avatar: avatar
        )
    }
}

#Preview("Member") {
    GroupDetailsHero(
        title: "Design Crew",
        subtitle: "Group · 8 members",
        description: "Where the mockups go to be argued about."
    ) {
        AvatarView(
            seed: "design-crew", initials: "Design Crew", size: MessagesLayout.groupDetailsAvatarSize, isSelected: false
        )
    }
    .padding()
    .frame(width: 420)
}

#Preview("Admin, no description") {
    GroupDetailsHero(
        title: "Design Crew",
        subtitle: "Group · 8 members",
        description: "",
        onEditImage: {}
    ) {
        AvatarView(
            seed: "design-crew", initials: "Design Crew", size: MessagesLayout.groupDetailsAvatarSize, isSelected: false
        )
    }
    .padding()
    .frame(width: 420)
}
