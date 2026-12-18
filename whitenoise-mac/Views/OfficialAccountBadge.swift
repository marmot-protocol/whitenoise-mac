//
//  OfficialAccountBadge.swift
//  whitenoise-mac
//
//  The Official mark for White Noise's own accounts (`OfficialAccounts`), ported from Android's
//  verified badge (whitenoise-android #5138) in the Mac's monochrome badge shapes.
//

import SwiftUI

extension EnvironmentValues {
    /// Which keys carry the Official badge. The build's own accounts unless a preview or test
    /// substitutes others.
    @Entry var officialAccounts: OfficialAccounts = .current
}

/// "Official" beside the name of an official account. `.label` is a neutral capsule with a seal
/// and the word, for a profile's name and the conversation header; `.compact` is the seal alone,
/// for a chat row whose title has to keep the narrow sidebar's room. Both read "Official verified
/// account" to VoiceOver and on hover, so the compact mark is never a glyph without words.
struct OfficialAccountBadge: View {
    enum Style {
        case label
        case compact
    }

    @Environment(\.locale) private var locale
    var style = Style.label

    static let symbolName = "checkmark.seal.fill"

    var body: some View {
        let description = L10n.string("Official verified account", locale: locale)
        Group {
            switch style {
            case .label:
                OfficialAccountBadgeLabel(title: L10n.string("Official", locale: locale))
            case .compact:
                Image(systemName: Self.symbolName)
                    .font(.caption)
                    .foregroundStyle(.primary)
            }
        }
        .fixedSize()
        .help(description)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(description)
        .accessibilityIdentifier("officialAccount.badge")
    }
}

/// The seal and "Official" on the neutral badge capsule, its words in the fill's own content color
/// rather than the neutral badge's quieter gray: it names who someone is, not a passing state.
private struct OfficialAccountBadgeLabel: View {
    let title: String

    var body: some View {
        HStack(spacing: 3) {
            Image(systemName: OfficialAccountBadge.symbolName)
            Text(title)
        }
        .font(.caption2.weight(.medium))
        .lineLimit(1)
        .foregroundStyle(WNColor.fillContentSecondary)
        .padding(.horizontal, WNBadge.Metrics.horizontalPadding)
        .padding(.vertical, WNBadge.Metrics.verticalPadding)
        .background(WNColor.fillSecondary, in: Capsule())
        .overlay {
            Capsule().strokeBorder(WNColor.borderTertiary, lineWidth: WNBadge.Metrics.neutralBorderWidth)
        }
    }
}

#Preview("Label and compact") {
    VStack(alignment: .leading, spacing: 12) {
        HStack(alignment: .firstTextBaseline) {
            Text(verbatim: "White Noise Support").font(.title3.weight(.semibold))
            OfficialAccountBadge()
        }
        HStack(alignment: .firstTextBaseline) {
            Text(verbatim: "White Noise").font(.headline)
            OfficialAccountBadge(style: .compact)
        }
    }
    .padding()
}

#Preview("Dark") {
    HStack(alignment: .firstTextBaseline) {
        Text(verbatim: "White Noise Support").font(.title3.weight(.semibold))
        OfficialAccountBadge()
        OfficialAccountBadge(style: .compact)
    }
    .padding()
    .preferredColorScheme(.dark)
}
