//
//  InviteImageHold.swift
//  whitenoise-mac
//
//  Local holds for pending invitations. MDK handles policy for remote avatar assets.
//

import Observation
import SwiftUI

/// Session reveal for invitation placeholders without an MDK asset. Retained pictures
/// use their own target and MDK's durable state, independent of this presentation flag.
@MainActor
@Observable
final class InviteImageReveals {
    private(set) var revealedChatIDs: Set<String> = []

    func reveal(chatID: String) {
        revealedChatIDs.insert(chatID)
    }

    /// Whether the pictures of the chat `chatID` wait for a click.
    func holdsImages(chatID: String, isPendingInvitation: Bool) -> Bool {
        isPendingInvitation && !revealedChatIDs.contains(chatID)
    }
}

/// Session reveal for pictures without an MDK target.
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
    /// Supplies the invitation context to avatars. Outside an invitation it clears any hold from above.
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

/// The hand replaces the initials while a picture waits for a deliberate load.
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
