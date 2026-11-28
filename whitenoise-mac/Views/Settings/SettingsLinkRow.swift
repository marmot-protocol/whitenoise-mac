//
//  SettingsLinkRow.swift
//  whitenoise-mac
//

import SwiftUI

/// A row that opens something outside White Noise — a web page, or a new message in Mail.
///
/// The whole row is the link (M-33), drawn like `SettingsNavigationRow`: the name in the row's
/// own type, no leading symbol, and a trailing arrow where a page link has its chevron, saying the
/// row leaves the app rather than going deeper into Settings. Monochrome (M-22), not link blue.
struct SettingsLinkRow: View {
    let title: String
    let destination: URL

    var body: some View {
        Link(destination: destination) {
            HStack(spacing: 8) {
                Text(title)
                    .foregroundStyle(WNColor.backgroundContentPrimary)

                Spacer(minLength: 0)

                Image(systemName: "arrow.up.right")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(WNColor.backgroundContentTertiary)
                    .accessibilityHidden(true)
            }
            // The whole row is the target, as on `SettingsNavigationRow`.
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .pointerStyle(.link)
    }
}

#Preview {
    Form {
        SettingsSection {
            SettingsLinkRow(title: "Website", destination: URL(string: "https://example.com")!)
            SettingsLinkRow(title: "Email Support", destination: URL(string: "mailto:support@example.com")!)
        }
    }
    .formStyle(.grouped)
    .frame(width: 520, height: 200)
}
