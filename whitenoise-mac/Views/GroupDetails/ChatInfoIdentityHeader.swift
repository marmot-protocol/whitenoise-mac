//
//  ChatInfoIdentityHeader.swift
//  whitenoise-mac
//
//  The identity that opens Chat Info and a person's profile page: the hero, a person's key as a
//  copyable pill, and the captioned glass circles beneath (M-158, M-159).
//

import SwiftUI

/// The hero, the key pill and the quick actions, on the pane's own background rather than in a
/// card — the clear row iOS gives them. A direct chat's Chat Info and a person's profile page draw
/// the same header, so a person looks the same wherever they are opened from (M-158).
///
/// A macOS grouped `Form` ignores `listRowBackground`, so a row always draws a card. The header
/// goes in an empty section's *header* instead, which draws none. The empty footer is
/// load-bearing: a section with no content and no footer lets the next section's header collapse
/// into the small grey footer style, so the next heading read as a caption under the actions.
struct ChatInfoIdentityHeader<Avatar: View, Actions: View>: View {
    let title: String
    /// One line of context under the name; `nil` draws none.
    let subtitle: String?
    let description: String
    /// Set when the reader may change the group image; the avatar becomes its button.
    var onEditImage: (() -> Void)?
    /// A person's npub, drawn as a copyable pill under the name; empty draws none.
    let publicKey: String
    /// Draws the Official badge beside the name (`OfficialAccounts`).
    let isOfficial: Bool
    /// Disables the hero alone (a group image change while another commit runs), not the actions.
    let isHeroDisabled: Bool
    let avatar: Avatar
    let actions: Actions

    init(
        title: String,
        subtitle: String?,
        description: String = "",
        onEditImage: (() -> Void)? = nil,
        publicKey: String = "",
        isOfficial: Bool = false,
        isHeroDisabled: Bool = false,
        @ViewBuilder avatar: () -> Avatar,
        @ViewBuilder actions: () -> Actions
    ) {
        self.title = title
        self.subtitle = subtitle
        self.description = description
        self.onEditImage = onEditImage
        self.publicKey = publicKey
        self.isOfficial = isOfficial
        self.isHeroDisabled = isHeroDisabled
        self.avatar = avatar()
        self.actions = actions()
    }

    var body: some View {
        Section {
        } header: {
            VStack(spacing: 12) {
                // The hero keeps 8 pt below the name, so 4 more sets the key as far under the name
                // as the name sits under the avatar.
                VStack(spacing: 4) {
                    GroupDetailsHero(
                        title: title,
                        subtitle: subtitle,
                        description: description,
                        onEditImage: onEditImage,
                        isOfficial: isOfficial
                    ) {
                        avatar
                    }
                    .disabled(isHeroDisabled)

                    if !publicKey.isEmpty {
                        WNCopyCard(
                            displayText: DisplayText.short(publicKey, head: 14, tail: 4),
                            value: publicKey,
                            actionDescription: L10n.string("Copy npub"),
                            style: .pill
                        )
                    }
                }

                actions
            }
            .frame(maxWidth: .infinity)
            .padding(.bottom, 4)
        } footer: {
            Color.clear.frame(height: 1)
        }
    }
}

/// Message, as a captioned glass circle: opens (or starts) the direct chat with the person.
struct ChatInfoMessageButton: View {
    @Environment(\.locale) private var locale
    let isEnabled: Bool
    let onMessage: () -> Void

    var body: some View {
        ChatInfoQuickAction(caption: L10n.string("Message", locale: locale)) {
            ChatInfoGlassIconButton(symbol: "message", help: L10n.string("Message", locale: locale), action: onMessage)
                .disabled(!isEnabled)
                .accessibilityIdentifier("inspector.action.message")
        }
    }
}

#Preview("Person") {
    Form {
        ChatInfoIdentityHeader(
            title: "Alice",
            subtitle: "Name from profile: Alice Cooper",
            publicKey: "npub1a1cea1cea1cea1cea1cea1cea1cea1cea1cea1cea1cea1cea1cea1cea1ce"
        ) {
            AvatarView(
                seed: "alice", initials: "Alice", size: MessagesLayout.groupDetailsAvatarSize, isSelected: false)
        } actions: {
            ChatInfoQuickActionsLayout {
                ChatInfoMessageButton(isEnabled: true, onMessage: {})
                ChatInfoQuickAction(caption: "Follow") {
                    ChatInfoGlassIconButton(symbol: "person.badge.plus", help: "Follow", action: {})
                }
            }
        }
    }
    .formStyle(.grouped)
    .frame(width: 380, height: 420)
}
