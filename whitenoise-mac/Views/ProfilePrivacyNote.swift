//
//  ProfilePrivacyNote.swift
//  whitenoise-mac
//
//  What publishing a profile means, said where the button that publishes it is.
//

import SwiftUI

/// `whitenoise-ios`'s `WNProfilePrivacyNote`: an eye, two short lines, and a `Learn more` link, in a
/// gray, borderless card at the top of the form, where the old public-profile notice stood.
///
/// Sign Up and the account-setup profile step draw the card directly above the Name field.
/// In Settings → Profile the grouped form's own card holds the note, a
/// group of its own under the Name / Nostr address / About group, before Save and Cancel. On iOS
/// `Learn more` opens `WNProfilePrivacyDetailsView` as a sheet; a sheet over a pane this small
/// would cover the form it is explaining, so here the card opens in place and shows the details'
/// two paragraphs under the summary. The strings are iOS's, translations included, except that
/// they name the About field by its label here rather than calling it a bio.
///
/// `Learn more` opens it; once open, the link gives way to a chevron in the top-right corner that
/// closes it again. Each card state has exactly one control. See `ProfilePrivacyDisclosure`.
///
/// Opening the card makes the form taller, so every screen that draws it has to scroll once it
/// outgrows its window — Sign Up through the onboarding card's scroll, the setup step through
/// `AccountSetupStepLayout`, Settings through its grouped form. Opening it leaves the scroll
/// position where it is.
struct ProfilePrivacyNote: View {
    @State private var disclosure: ProfilePrivacyDisclosure

    init(isExpanded: Bool = false) {
        _disclosure = State(initialValue: ProfilePrivacyDisclosure(isExpanded: isExpanded))
    }

    var body: some View {
        ProfilePrivacyNoteContent(disclosure: $disclosure, showsContainer: true)
    }
}

/// Settings owns the disclosure above its conditional Save and Cancel footer.
struct ProfilePrivacyNoteContent: View {
    @Environment(\.locale) private var locale
    @Environment(\.wnNoteFill) private var noteFill
    @Binding var disclosure: ProfilePrivacyDisclosure
    let showsContainer: Bool

    var body: some View {
        if showsContainer {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Image(systemName: "eye")
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(WNColor.backgroundContentPrimary)
                    .accessibilityHidden(true)

                VStack(alignment: .leading, spacing: 6) {
                    Text(L10n.string(ProfilePrivacyNote.summaryKey, locale: locale))
                        .fixedSize(horizontal: false, vertical: true)

                    if disclosure.isExpanded {
                        ForEach(Array(ProfilePrivacyNote.detailKeys.enumerated()), id: \.element) { index, key in
                            Text(L10n.string(key, locale: locale))
                                // iOS's details view draws the first paragraph primary and the
                                // second secondary.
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
            .padding(.horizontal, 14)
            .padding(.vertical, 12)
            // Fill only: a stroked box above two stroked fields reads as one more field.
            .background(noteFill, in: .rect(cornerRadius: WNInputMetrics.multilineCornerRadius, style: .continuous))
        } else {
            // Settings: the content of a form card of its own, under the fields' group. The eye
            // sits in its own column, and the summary is one paragraph that spans the card's
            // width and wraps, instead of breaking where the onboarding card does.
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
    /// The summary as one paragraph: the onboarding card breaks it into two lines, the Settings
    /// card lets it wrap. A break after a full-width stop (Chinese) closes up; any other becomes a
    /// space.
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

#Preview("Collapsed") {
    ProfilePrivacyNote()
        .frame(width: OnboardingLayout.contentWidth)
        .padding()
}

#Preview("Expanded") {
    ProfilePrivacyNote(isExpanded: true)
        .frame(width: OnboardingLayout.contentWidth)
        .padding()
}

extension EnvironmentValues {
    /// The fill of a note or status box. The secondary background by default; the onboarding card
    /// names the fields' fill instead, because the secondary background is darker than the card
    /// in Dark and the box read as a black hole there (M-108).
    @Entry var wnNoteFill: Color = WNColor.backgroundSecondary
}
