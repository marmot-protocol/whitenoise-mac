//
//  GroupDetailsHero.swift
//  whitenoise-mac
//
//  The identity block that opens group info: a large avatar, the name, one line of context,
//  and the description. Ported from the iOS client's `groupIdentitySection`.
//

import SwiftUI

/// The centred identity block at the top of group info, and of a person's profile.
///
/// It draws no avatar of its own: the caller hands one in, so this view depends on nothing but
/// the values it is given and the avatar keeps whatever image policy its own view enforces.
/// An empty description draws nothing; whoever may edit it reaches it through the Edit quick
/// action beneath.
struct GroupDetailsHero<Avatar: View>: View {
    let title: String
    /// One line of context under the name; `nil` draws none.
    let subtitle: String?
    let description: String
    /// Set when the reader may change the group image; the avatar becomes its button.
    var onEditImage: (() -> Void)?
    /// Draws the Official badge beside the name: a person whose key is one of White Noise's own.
    let isOfficial: Bool
    let avatar: Avatar

    init(
        title: String,
        subtitle: String?,
        description: String,
        onEditImage: (() -> Void)? = nil,
        isOfficial: Bool = false,
        @ViewBuilder avatar: () -> Avatar
    ) {
        self.title = title
        self.subtitle = subtitle
        self.description = description
        self.onEditImage = onEditImage
        self.isOfficial = isOfficial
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
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(title)
                        .font(.title3.weight(.semibold))
                        .foregroundStyle(.primary)
                        .multilineTextAlignment(.center)
                        // Long names wrap rather than cut off the part that tells groups apart;
                        // the tooltip covers anything longer still.
                        .lineLimit(4)
                        .fixedSize(horizontal: false, vertical: true)
                        .help(title)

                    if isOfficial {
                        OfficialAccountBadge()
                    }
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

#Preview("Official person") {
    GroupDetailsHero(
        title: "White Noise Support",
        subtitle: nil,
        description: "",
        isOfficial: true
    ) {
        AvatarView(
            seed: "support", initials: "White Noise Support", size: MessagesLayout.groupDetailsAvatarSize,
            isSelected: false
        )
    }
    .padding()
    .frame(width: 320)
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
