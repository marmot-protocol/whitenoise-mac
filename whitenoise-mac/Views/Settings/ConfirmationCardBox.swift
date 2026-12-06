//
//  ConfirmationCardBox.swift
//  whitenoise-mac
//
//  The gray box a small confirmation card (Sign Out, Delete Profile) groups its warning or its
//  option in (M-146): the fields' fill, no stroke, rounded like the Settings groups, so it reads
//  as part of the card rather than as another card on it.
//

import SwiftUI

enum ConfirmationCardBoxMetrics {
    static let padding: CGFloat = 12
    static let cornerRadius: CGFloat = 12
    static let glyphTextSpacing: CGFloat = 8
}

extension View {
    /// Sets the content in the card's gray box, full width.
    func confirmationCardBox() -> some View {
        padding(ConfirmationCardBoxMetrics.padding)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                WNColor.fillSecondary,
                in: .rect(cornerRadius: ConfirmationCardBoxMetrics.cornerRadius, style: .continuous)
            )
    }
}

/// What cannot be undone, in the gray box with a warning triangle in the text colour, as the
/// sidebar's warnings draw it (M-22: monochrome; the shape carries the severity).
struct ConfirmationWarningNote: View {
    let text: String

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: ConfirmationCardBoxMetrics.glyphTextSpacing) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(WNColor.backgroundContentPrimary)
                .accessibilityHidden(true)
            Text(text)
                .foregroundStyle(WNColor.backgroundContentSecondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .font(.callout)
        .confirmationCardBox()
    }
}

/// The hint under a pill field, started over the field's text rather than at its edge.
struct PillFieldNote: View {
    let text: String

    var body: some View {
        SettingsFooterText(text)
            .padding(.horizontal, WNPillFieldMetrics.horizontalPadding)
    }
}

#Preview("Confirmation card box") {
    VStack(spacing: 12) {
        ConfirmationWarningNote(
            text: "Removes this account and all of its local data from this Mac. This can’t be undone.")
        PillFieldNote(text: "Type “Mara Vale” to confirm.")
    }
    .padding(20)
    .frame(width: 380)
}
