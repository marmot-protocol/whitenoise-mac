//
//  WNCallout.swift
//  whitenoise-mac
//
//  The banner that explains a surface without interrupting it: a glyph, a
//  title, and a line of detail in a rounded, tinted box. The macOS twin of
//  `WnCallout` on the other clients, including its set of intents.
//

import SwiftUI

/// What a `WNCallout` is saying, which is what picks its colors and its default glyph.
///
/// Mirrors `CalloutType` on the other clients. `primary` is their `neutral`: the callout
/// takes the surface's own content color rather than a hue, which is what an explanatory
/// notice wants — it belongs to the page it sits on rather than interrupting it.
enum WNCalloutIntent {
    case primary
    case info
    case success
    case warning
    case error

    var background: Color {
        switch self {
        case .primary: Color(nsColor: .quaternarySystemFill)
        case .info: WNColor.intentionInfoBackground
        case .success: WNColor.intentionSuccessBackground
        case .warning: WNColor.intentionWarningBackground
        case .error: WNColor.intentionErrorBackground
        }
    }

    /// The glyph and the title. Paired with `background` by construction — never mix one
    /// intent's background with another's accent.
    var accent: Color {
        switch self {
        case .primary: WNColor.backgroundContentPrimary
        case .info: WNColor.intentionInfoContent
        case .success: WNColor.intentionSuccessContent
        case .warning: WNColor.intentionWarningContent
        case .error: WNColor.intentionErrorContent
        }
    }

    /// The detail text. The tinted intents need a color that holds up over a hue, which is what
    /// `backgroundContentQuaternary` is for — it is an alpha of the opposite extreme rather than
    /// a ramp step. `primary` sits on a neutral surface, so it takes the ordinary supporting color.
    var detail: Color {
        switch self {
        case .primary: WNColor.backgroundContentSecondary
        case .info, .success, .warning, .error: WNColor.backgroundContentQuaternary
        }
    }

    /// The glyph follows the intent rather than the call site: a reader learns the hue and the
    /// shape together, so a triangle in the neutral palette (or a question mark in amber) would
    /// be two signals disagreeing.
    var systemImage: String {
        switch self {
        case .primary: "questionmark.circle.fill"
        case .info: "info.circle.fill"
        case .success: "checkmark.circle.fill"
        case .warning: "exclamationmark.triangle.fill"
        case .error: "exclamationmark.octagon.fill"
        }
    }
}

/// A notice: an optional title with a line of detail under it.
///
/// Untitled, it is a one-line note in the same card — a promise or an explanation that needs no
/// heading, such as the nickname sheet's privacy line. The detail is always shown. There is no fold: a notice worth putting on the page is worth
/// reading, and a disclosure arrow only teaches the reader to leave it closed.
struct WNCallout: View {
    var title: String? = nil
    let message: String
    var intent: WNCalloutIntent = .primary
    /// Replaces the intent's glyph when the note has a more exact one (the nickname's lock); the
    /// intent still sets the colours.
    var systemImage: String? = nil

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: systemImage ?? intent.systemImage)
                .font(.body.weight(.semibold))
                .foregroundStyle(intent.accent)
                .frame(width: 22, height: 22)

            VStack(alignment: .leading, spacing: 3) {
                if let title {
                    Text(title)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(intent.accent)
                }

                // Avoid vertical `fixedSize`: `NavigationSplitView` probes column min-height at
                // zero width, where vertical `fixedSize` wraps one character per line and expands
                // the entire split view past the window bounds.
                Text(message)
                    .font(.subheadline)
                    .foregroundStyle(intent.detail)
                    .layoutPriority(1)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .background(intent.background, in: .rect(cornerRadius: 8, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .stroke(Color(nsColor: .separatorColor).opacity(0.6), lineWidth: 1)
        }
    }
}

#Preview("Callout intents") {
    VStack(spacing: 10) {
        WNCallout(title: "Primary", message: "Neutral explanatory callout.", intent: .primary)
        WNCallout(title: "Warning", message: "History may be incomplete.", intent: .warning)
        WNCallout(title: "Error", message: "Someone else may have your private key.", intent: .error)
        WNCallout(message: "Untitled note in the neutral card.")
    }
    .padding()
    .frame(width: 340)
}
