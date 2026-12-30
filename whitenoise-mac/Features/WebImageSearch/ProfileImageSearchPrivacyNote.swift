//
//  ProfileImageSearchPrivacyNote.swift
//  whitenoise-mac
//
//  What the web image search sends where, said before the results.
//

import SwiftUI

/// The quiet sentence about where a search goes, said before the results rather than under them.
struct ProfileImageSearchPrivacyNote: View {
    private let intent = WNCalloutIntent.primary

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: "hand.raised")
                .font(.body.weight(.semibold))
                .foregroundStyle(intent.accent)
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 3) {
                Text(L10n.string("Search Privacy"))
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(intent.accent)

                Text(
                    L10n.string("Search terms are sent to Openverse. Selected images are copied to Blossom before use.")
                )
                .font(.subheadline)
                .foregroundStyle(intent.detail)
                .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.horizontal, WNPillFieldMetrics.horizontalPadding)
        .padding(.vertical, 12)
        // Fill only, like every other note in the app: no outline (M-137).
        .background(
            WNColor.fillSecondary, in: .rect(cornerRadius: WNInputMetrics.multilineCornerRadius, style: .continuous)
        )
        .accessibilityElement(children: .combine)
    }
}

#Preview("Search privacy note") {
    ProfileImageSearchPrivacyNote()
        .padding()
        .frame(width: 584)
}
