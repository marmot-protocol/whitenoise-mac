//
//  ProfileImageSearchPrivacyNote.swift
//  whitenoise-mac
//
//  What the web image search sends where, said before the results.
//

import SwiftUI

/// The quiet sentence about where a search goes, said before the results rather than under them.
struct ProfileImageSearchPrivacyNote: View {
    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "hand.raised")
                .font(.body)
                .foregroundStyle(WNColor.fillContentTertiary)
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 2) {
                Text(L10n.string("Search privacy"))
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(WNColor.fillContentSecondary)

                Text(
                    L10n.string("Search terms are sent to Openverse. Selected images are copied to Blossom before use.")
                )
                .font(.caption)
                .foregroundStyle(WNColor.fillContentTertiary)
                .fixedSize(horizontal: false, vertical: true)
            }

            Spacer(minLength: 0)
        }
        .padding(10)
        .background(WNColor.fillSecondary, in: .rect(cornerRadius: 8))
        .overlay {
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .strokeBorder(WNColor.borderTertiary)
        }
        .accessibilityElement(children: .combine)
    }
}

#Preview("Search privacy note") {
    ProfileImageSearchPrivacyNote()
        .padding()
        .frame(width: 584)
}
