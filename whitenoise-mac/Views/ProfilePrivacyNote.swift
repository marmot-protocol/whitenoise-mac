//
//  ProfilePrivacyNote.swift
//  whitenoise-mac
//
//  What publishing a profile means, said where the button that publishes it is.
//

import SwiftUI

/// Sign Up and Setup keep the public-profile explanation visible under About.
struct ProfilePrivacyNote: View {
    var body: some View {
        ProfilePrivacyNoteContent(disclosure: .constant(ProfilePrivacyDisclosure()), showsContainer: true)
    }
}

/// Settings owns the disclosure above its conditional Save and Cancel footer.
struct ProfilePrivacyNoteContent: View {
    @Environment(\.locale) private var locale
    @Binding var disclosure: ProfilePrivacyDisclosure
    @Environment(\.wnNoteFill) private var noteFill
    /// Settings provides its own section.
    let showsContainer: Bool

    var body: some View {
        if showsContainer {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Image(systemName: "info.circle")
                    .font(.body)
                    .help(L10n.string(ProfilePrivacyNote.onboardingKey, locale: locale))

                Text(L10n.string(ProfilePrivacyNote.onboardingSummaryKey, locale: locale))
                    .font(.callout)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .foregroundStyle(Color(nsColor: .secondaryLabelColor))
            .padding(.horizontal, WNInputMetrics.horizontalPadding)
            .padding(.vertical, 12)
            .background(noteFill, in: .rect(cornerRadius: WNInputMetrics.multilineCornerRadius, style: .continuous))
            .accessibilityIdentifier("profile.privacy-summary")
        } else {
            // Settings: the content of a form card of its own, under the fields' group. The eye
            // sits in its own column, and the summary wraps to the available width.
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Image(systemName: "eye")
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(WNColor.backgroundContentPrimary)
                    .accessibilityHidden(true)

                VStack(alignment: .leading, spacing: 4) {
                    Text(ProfilePrivacyNote.singleParagraph(L10n.string(ProfilePrivacyNote.summaryKey, locale: locale)))
                        .fixedSize(horizontal: false, vertical: true)

                    if disclosure.isExpanded {
                        ForEach(Array(ProfilePrivacyNote.detailKeys.enumerated()), id: \.element) { index, key in
                            Text(L10n.string(key, locale: locale))
                                .foregroundStyle(
                                    index == 0 ? WNColor.backgroundContentPrimary : WNColor.backgroundContentSecondary
                                )
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        .transition(.opacity)
                    }

                    if disclosure.showsLearnMore {
                        Button {
                            withAnimation(.easeOut(duration: 0.2)) { disclosure.expand() }
                        } label: {
                            Text(L10n.string("Learn more", locale: locale))
                                .underline()
                                .foregroundStyle(WNColor.backgroundContentPrimary)
                        }
                        .buttonStyle(.plain)
                        .pointerStyle(.link)
                        .accessibilityIdentifier("profile.privacy-learn-more")
                    }
                }
                .font(.callout)
                .foregroundStyle(WNColor.backgroundContentSecondary)
                .frame(maxWidth: .infinity, alignment: .leading)

                if disclosure.showsChevron {
                    ProfilePrivacyChevron {
                        withAnimation(.easeOut(duration: 0.2)) { disclosure.collapse() }
                    }
                    .transition(.opacity)
                }
            }
        }
    }
}

extension ProfilePrivacyNote {
    static let onboardingSummaryKey =
        "Your name, photo, and About are public. Photos may stay online after removal."
    static let onboardingKey =
        "Your name, photo, and About are public, even in other apps on this network. You can use a nickname. Uploaded photos may stay online after removal."

    /// Let the Settings summary wrap naturally. A break after a full-width stop needs no space.
    static func singleParagraph(_ text: String) -> String {
        text.replacingOccurrences(of: "。\n", with: "。")
            .replacingOccurrences(of: "\n", with: " ")
    }

    /// iOS's catalog keys with "bio" read as the field's label, About; shared literals so tests
    /// measure the strings the card draws.
    static let summaryKey = "Your name, photo, and About are public.\nShare only what you’re comfortable with."
    static let detailKeys = [
        "Anyone can see your name, photo, and About, including people using other apps on the same network. You can use a nickname instead of your real name.",
        "Share only what you’re comfortable making public. Photos may stay online even after you remove them from your profile.",
    ]
}

/// The open card's way back: an up chevron, labelled and tooltipped with what pressing it does.
struct ProfilePrivacyChevron: View {
    @Environment(\.locale) private var locale
    let action: () -> Void

    var body: some View {
        let label = L10n.string(ProfilePrivacyDisclosure.collapseLabelKey, locale: locale)
        Button(action: action) {
            Image(systemName: ProfilePrivacyDisclosure.chevronSymbol)
                .font(.caption.weight(.semibold))
                .foregroundStyle(WNColor.backgroundContentSecondary)
                .frame(width: 12)
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .pointerStyle(.link)
        .help(label)
        .accessibilityLabel(label)
        .accessibilityIdentifier("profile.privacy-disclosure")
    }
}

#Preview("Onboarding") {
    ProfilePrivacyNote()
        .frame(width: OnboardingLayout.contentWidth)
        .padding()
}

#Preview("Settings") {
    @Previewable @State var disclosure = ProfilePrivacyDisclosure(isExpanded: true)
    ProfilePrivacyNoteContent(disclosure: $disclosure, showsContainer: false)
        .frame(width: OnboardingLayout.contentWidth)
        .padding()
}

extension EnvironmentValues {
    /// The fill of a note or status box. The secondary background by default; the onboarding card
    /// names the fields' fill instead, because the secondary background is darker than the card
    /// in Dark and the box read as a black hole there (M-108).
    @Entry var wnNoteFill: Color = WNColor.backgroundSecondary
}
