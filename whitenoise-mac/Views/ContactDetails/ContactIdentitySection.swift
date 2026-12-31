//
//  ContactIdentitySection.swift
//  whitenoise-mac
//
//  The top of a person's profile page: the same header as a direct chat's Chat Info (M-158), with
//  Message and Follow as its captioned circles in place of the chat's own actions.
//

import SwiftUI

/// The person's avatar, name, key pill, then Message and Follow as glass circles. Message is left
/// out for yourself, another profile on this Mac, or someone you blocked; Follow hides itself for
/// any identity on this device (`ChatInfoFollowButton`).
///
/// iOS's Verified Nostr Address line is left out: checking it means fetching the peer's own
/// domain, which tells that domain who is looking.
struct ContactIdentitySection: View {
    @Environment(\.officialAccounts) private var officialAccounts
    let contact: NewChatRecipient
    /// Nil draws no Message circle.
    let onMessage: (() -> Void)?
    let isMessageEnabled: Bool
    var isLoading = false
    var showsBlockedNotice = false

    var body: some View {
        ChatInfoIdentityHeader(
            title: contact.title,
            subtitle: publishedNameCaption,
            publicKey: contact.npub.isEmpty ? contact.accountIdHex : contact.npub,
            // By key alone: a nickname, a copied name or avatar, or a profile still loading changes
            // nothing.
            isOfficial: officialAccounts.isOfficial(contact)
        ) {
            ProfileImageAvatarView(
                seed: contact.accountIdHex,
                initials: contact.title,
                sanitizedPictureURL: contact.sanitizedPictureURL,
                localImagePayload: contact.imagePayload,
                profileID: contact.accountIdHex,
                size: MessagesLayout.groupDetailsAvatarSize,
                isSelected: false
            )
            .overlay(alignment: .bottomTrailing) {
                if isLoading {
                    ProgressView()
                        .controlSize(.small)
                        .padding(3)
                        .background(.regularMaterial, in: Circle())
                }
            }
        } actions: {
            if showsBlockedNotice {
                BlockedContactNotice()
            } else {
                ChatInfoQuickActionsLayout {
                    if let onMessage {
                        ChatInfoMessageButton(isEnabled: isMessageEnabled, onMessage: onMessage)
                    }
                    ChatInfoFollowButton(accountIdHex: contact.accountIdHex)
                }
            }
        }
    }

    /// A nickname replaces the name everywhere, so the header is where the published one has to
    /// stay readable — never let a private label pass for what they call themselves.
    private var publishedNameCaption: String? {
        contact.publishedDisplayName.map {
            String(format: L10n.string("Name from profile: %@"), PeerDisplayText.templateFragment($0))
        }
    }
}

#Preview("Contact with a nickname") {
    Form {
        ContactIdentitySection(
            contact: NewChatRecipient(
                sourceQuery: "alice",
                memberRef: "npub1alice",
                accountIdHex: "a1ce",
                npub: "npub1a1cea1cea1cea1cea1cea1cea1cea1cea1cea1cea1cea1cea1cea1cea1ce",
                displayName: "Ali",
                publishedDisplayName: "Alice Cooper",
                pictureURL: nil,
                about: "Designer. Writes about type, color, and very small cameras."
            ),
            onMessage: {},
            isMessageEnabled: true
        )
    }
    .formStyle(.grouped)
    .frame(width: 380, height: 420)
    .environment(WorkspaceState.preview())
}

#Preview("Official, loading") {
    let whiteNoiseNpub = OfficialAccountsBuildConfig.current().whiteNoisePubkey ?? ""
    Form {
        ContactIdentitySection(
            contact: NewChatRecipient(
                sourceQuery: whiteNoiseNpub,
                memberRef: whiteNoiseNpub,
                accountIdHex: OfficialAccounts.canonicalHex(whiteNoiseNpub) ?? "",
                npub: whiteNoiseNpub,
                displayName: "White Noise",
                pictureURL: nil
            ),
            onMessage: {},
            isMessageEnabled: true,
            isLoading: true
        )
    }
    .formStyle(.grouped)
    .frame(width: 380, height: 420)
    .environment(WorkspaceState.preview())
}

#Preview("Blocked") {
    Form {
        ContactIdentitySection(
            contact: NewChatRecipient(
                sourceQuery: "bob",
                memberRef: "npub1bob",
                accountIdHex: "b0b",
                npub: "npub1sg6plzptd64u62a878hep2kev88swjh3tw00gjsfl8f237lmu63q0uf63m",
                displayName: "Bob",
                pictureURL: nil
            ),
            onMessage: nil,
            isMessageEnabled: true,
            showsBlockedNotice: true
        )
    }
    .formStyle(.grouped)
    .frame(width: 380, height: 420)
    .environment(WorkspaceState.preview())
}
