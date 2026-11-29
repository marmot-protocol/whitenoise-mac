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

    /// The intent's default glyph, which a reader learns together with its hue. A call site may
    /// override it only to carry severity in the shape on the neutral palette (`primary` with a
    /// warning triangle, as the sidebar's monochrome notices do); a tinted intent keeps its own
    /// glyph, since a different shape in its hue (a question mark in amber) would be two signals
    /// disagreeing.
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

/// The one action a notice may carry (Dismiss, Open Devices), drawn inside the callout's box, trailing
/// under the text, so the action reads as part of the notice it acts on.
struct WNCalloutAction {
    let title: String
    var isDisabled = false
    var accessibilityIdentifier: String?
    let perform: () -> Void
}

/// Where a callout sits. In the chat-list sidebar its glyph and text sit on the rows' avatar and
/// title columns, so a notice reads as one of the list's rows; elsewhere it keeps its own compact
/// geometry.
enum WNCalloutPlacement {
    case standard
    case sidebarRow
}

private struct WNCalloutPlacementKey: EnvironmentKey {
    static let defaultValue: WNCalloutPlacement = .standard
}

extension EnvironmentValues {
    var wnCalloutPlacement: WNCalloutPlacement {
        get { self[WNCalloutPlacementKey.self] }
        set { self[WNCalloutPlacementKey.self] = newValue }
    }
}

/// A titled notice with a line of detail under it.
///
/// The detail is always shown. There is no fold: a notice worth putting on the page is worth
/// reading, and a disclosure arrow only teaches the reader to leave it closed.
struct WNCallout: View {
    let title: String
    let message: String
    var intent: WNCalloutIntent = .primary
    /// A glyph other than the intent's own. Sidebar warnings use the neutral surface with a
    /// primary-color warning triangle (M-22: monochrome; severity is carried by the shape).
    var systemImage: String?
    var action: WNCalloutAction?

    @Environment(\.wnCalloutPlacement) private var placement

    var body: some View {
        let isSidebarRow = placement == .sidebarRow
        HStack(alignment: .top, spacing: isSidebarRow ? MessagesLayout.chatRowAvatarTextSpacing : 10) {
            Image(systemName: systemImage ?? intent.systemImage)
                .font(.body.weight(.semibold))
                .foregroundStyle(intent.accent)
                .frame(width: isSidebarRow ? MessagesLayout.chatRowAvatarSize : 22, height: 22)

            VStack(alignment: .leading, spacing: 3) {
                // Both lines wrap in full and claim their height: a list row (the sidebar's notices)
                // otherwise sizes them to one truncated line, cutting the title and the reassurance.
                Text(title)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(intent.accent)
                    .lineLimit(nil)
                    .fixedSize(horizontal: false, vertical: true)

                Text(message)
                    .font(.subheadline)
                    .foregroundStyle(intent.detail)
                    .lineLimit(nil)
                    .fixedSize(horizontal: false, vertical: true)

                if let action {
                    // A capsule, as the column's other buttons (Done, Cancel, Continue).
                    Button(action.title, action: action.perform)
                        .wnSecondaryButtonStyle()
                        .wnButtonShape(.capsule)
                        .controlSize(.small)
                        .disabled(action.isDisabled)
                        .accessibilityIdentifier(action.accessibilityIdentifier ?? "")
                        // In the sidebar it sits on the text column right under the body, so the
                        // notice is no taller than it needs to be; elsewhere, trailing.
                        .frame(maxWidth: .infinity, alignment: isSidebarRow ? .leading : .trailing)
                        .padding(.top, isSidebarRow ? 2 : 4)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.horizontal, isSidebarRow ? MessagesLayout.chatRowSelectionPadding : 14)
        // In the sidebar, the chat rows' own 8 pt: the notice rows add no padding of their own.
        .padding(.vertical, isSidebarRow ? 8 : 12)
        // Fill only, with the chat rows' selection corners, so the callout reads as one of the
        // column's own surfaces rather than a bordered card. In the sidebar there is no fill at all:
        // the selection's gray in the selection's shape read as a second selected row; the glyph,
        // title and button carry the notice, as the catching-up row does.
        .background(
            isSidebarRow ? AnyShapeStyle(Color.clear) : AnyShapeStyle(intent.background),
            in: .rect(cornerRadius: MessagesLayout.chatRowSelectionCornerRadius, style: .continuous)
        )
    }
}

#Preview("Callout intents") {
    VStack(spacing: 10) {
        WNCallout(title: "Primary", message: "Neutral explanatory callout.", intent: .primary)
        WNCallout(title: "Warning", message: "History may be incomplete.", intent: .warning)
        WNCallout(title: "Error", message: "Someone else may have your private key.", intent: .error)
    }
    .padding()
    .frame(width: 340)
}
