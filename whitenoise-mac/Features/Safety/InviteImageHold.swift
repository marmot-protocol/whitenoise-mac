//
//  InviteImageHold.swift
//  whitenoise-mac
//
//  Pictures in a pending invitation wait for a click, as Signal does for a message request.
//

import Observation
import SwiftUI

/// The pending invitations whose pictures the user chose to load, for one signed-in account.
///
/// Whoever sends an invitation picks its group image and their own profile picture, so until the
/// invitation is accepted the app neither decodes those images nor asks for them over the network
/// itself: every avatar in the invitation (its chat row, the header, Chat Info, the transcript)
/// draws the initials disc with a tap mark instead, and one click loads the invitation's pictures.
/// Accepting the invitation lifts the hold for good.
///
/// Kept in memory only: an invitation still pending after a relaunch asks again.
@MainActor
@Observable
final class InviteImageReveals {
    private(set) var revealedChatIDs: Set<String> = []
    /// Asks MDK for the pictures of the chat just loaded. MDK fetches nothing of a pending
    /// invitation's until asked, so lifting the hold alone would leave the initials. Set by the
    /// account's scope (`AccountScope.loadInvitationPictures`).
    @ObservationIgnored var loadPictures: @MainActor (String) -> Void = { _ in }

    func reveal(chatID: String) {
        guard revealedChatIDs.insert(chatID).inserted else { return }
        loadPictures(chatID)
    }

    /// Whether the pictures of the chat `chatID` wait for a click.
    func holdsImages(chatID: String, isPendingInvitation: Bool) -> Bool {
        isPendingInvitation && !revealedChatIDs.contains(chatID)
    }
}

/// What an avatar draws under a hold: no picture, and a click that loads the invitation's pictures.
struct AvatarImageHold {
    let reveal: @MainActor () -> Void

    /// The hold a view inside the chat `chatID` is under, if any. With no `reveals` (previews, a
    /// window with no signed-in account) a pending invitation is still held, and the click does
    /// nothing.
    @MainActor
    static func hold(
        chatID: String, isPendingInvitation: Bool, reveals: InviteImageReveals?
    ) -> AvatarImageHold? {
        guard isPendingInvitation else { return nil }
        if let reveals, !reveals.holdsImages(chatID: chatID, isPendingInvitation: true) { return nil }
        return AvatarImageHold { [weak reveals] in reveals?.reveal(chatID: chatID) }
    }
}

extension EnvironmentValues {
    /// The signed-in account's revealed invitations. `nil` with no account, and in previews.
    @Entry var inviteImageReveals: InviteImageReveals?
    /// Set inside a pending invitation whose pictures have not been loaded. Read by
    /// `ProfileImageAvatarView`; set only through `holdingInviteImages(chatID:isPendingInvitation:)`.
    @Entry var avatarImageHold: AvatarImageHold?
}

extension View {
    /// Holds every avatar below this view while the chat `chatID` is a pending invitation whose
    /// pictures the user has not loaded. Outside an invitation it clears any hold from above.
    func holdingInviteImages(chatID: String, isPendingInvitation: Bool) -> some View {
        modifier(InviteImageHoldModifier(chatID: chatID, isPendingInvitation: isPendingInvitation))
    }
}

private struct InviteImageHoldModifier: ViewModifier {
    @Environment(\.inviteImageReveals) private var reveals
    let chatID: String
    let isPendingInvitation: Bool

    func body(content: Content) -> some View {
        content.environment(
            \.avatarImageHold,
            AvatarImageHold.hold(chatID: chatID, isPendingInvitation: isPendingInvitation, reveals: reveals))
    }
}

/// An avatar whose picture waits for a click: its initials disc with a hand in place of the
/// letters, which loads the invitation's pictures when clicked.
struct HeldAvatarImageButton: View {
    let seed: String
    let size: CGFloat
    let isSelected: Bool
    var helpText: String? = nil
    var accessibilityLabelText: String? = nil
    let reveal: @MainActor () -> Void
    @Environment(\.locale) private var locale

    func resolvedHelpText(locale: Locale) -> String {
        helpText ?? L10n.string("Load photos in this invitation", locale: locale)
    }

    func resolvedAccessibilityLabel(locale: Locale) -> String {
        accessibilityLabelText ?? L10n.string("Load Photos", locale: locale)
    }

    var body: some View {
        let colors = AvatarPalette.colors(for: seed)
        Button(action: reveal) {
            Image(systemName: "hand.tap.fill")
                .font(.system(size: size * 0.42, weight: .medium))
                .foregroundStyle(colors.content)
                .frame(width: size, height: size)
                .background(colors.fill, in: Circle())
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .modifier(AvatarChromeModifier(isSelected: isSelected, ringColor: colors.border))
        .help(resolvedHelpText(locale: locale))
        .accessibilityLabel(resolvedAccessibilityLabel(locale: locale))
    }
}

#Preview("Held invitation avatars") {
    HStack(spacing: 16) {
        HeldAvatarImageButton(seed: "a1b2", size: 28, isSelected: false, reveal: {})
        HeldAvatarImageButton(seed: "c3d4", size: MessagesLayout.chatRowAvatarSize, isSelected: false, reveal: {})
        HeldAvatarImageButton(
            seed: "e5f6", size: MessagesLayout.conversationHeaderAvatarSize, isSelected: true, reveal: {})
        HeldAvatarImageButton(seed: "0789", size: MessagesLayout.groupDetailsAvatarSize, isSelected: false, reveal: {})
    }
    .padding()
}
