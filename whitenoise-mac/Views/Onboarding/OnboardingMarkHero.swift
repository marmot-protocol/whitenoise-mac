//
//  OnboardingMarkHero.swift
//  whitenoise-mac
//
//  The mark, and the title that says what the pane is.
//

import SwiftUI

/// The welcome and sign-in panes' hero: the White Noise mark, a title under it, and one secondary
/// line that says what the app is or what the pane wants.
///
/// The Add Profile sheet drops this hero (the sheet has its own title), which is why it is a type
/// of its own: `OnboardingScaffold` recognises it by type and leaves it out of the sheet, while a
/// pane's own hero (the sign-up avatar) stays.
struct OnboardingMarkHero: View {
    var markWidth: CGFloat = OnboardingLayout.markWidth
    var title: String?
    var titleFont: Font = .largeTitle.weight(.semibold)
    var subtitle: String?

    var body: some View {
        VStack(spacing: 0) {
            WhiteNoiseMarkView(width: markWidth)
                .accessibilityHidden(title != nil)

            if let title {
                Text(title)
                    .font(titleFont)
                    .foregroundStyle(WNColor.textPrimary)
                    .accessibilityAddTraits(.isHeader)
                    .padding(.top, OnboardingLayout.heroMarkToTitleSpacing)
            }

            if let subtitle {
                Text(subtitle)
                    .font(.body)
                    .foregroundStyle(Color(nsColor: .secondaryLabelColor))
                    .padding(.top, OnboardingLayout.heroTitleToSubtitleSpacing)
            }
        }
        .multilineTextAlignment(.center)
        .fixedSize(horizontal: false, vertical: true)
        .frame(maxWidth: .infinity)
    }
}

#Preview("Welcome") {
    OnboardingMarkHero(
        title: L10n.string("White Noise"),
        subtitle: L10n.string("End-to-end encrypted group messaging.")
    )
    .frame(width: 500)
    .padding()
}

#Preview("Sign In") {
    OnboardingMarkHero(
        markWidth: OnboardingLayout.smallMarkWidth,
        title: L10n.string("Sign In"),
        titleFont: OnboardingLayout.paneHeadingFont,
        subtitle: L10n.string("Use the private key of a profile you already have.")
    )
    .frame(width: 500)
    .padding()
}
