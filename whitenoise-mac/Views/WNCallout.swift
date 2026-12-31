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

/// An action a notice carries (Dismiss, Open Devices). Elsewhere it is a capsule inside the
/// callout's box, trailing under the text; in the sidebar, a small text button under the text, or
/// the × in the top trailing corner when it is the notice's dismissal.
struct WNCalloutAction {
    let title: String
    var isDisabled = false
    var accessibilityIdentifier: String?
    let perform: () -> Void
}

/// Where a callout sits. In the chat-list sidebar it is a filled box inside the rows' margins, with
/// its dismissal as a × in the corner; elsewhere it keeps its own compact geometry.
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

/// A notice: an optional title with a line of detail under it.
///
/// Untitled, it is a one-line note in the same card — a promise or an explanation that needs no
/// heading, such as the nickname sheet's privacy line. The detail is always shown. There is no fold: a notice worth putting on the page is worth
/// reading, and a disclosure arrow only teaches the reader to leave it closed.
struct WNCallout: View {
    var title: String? = nil
    let message: String
    var intent: WNCalloutIntent = .primary
    /// A glyph other than the intent's own. Sidebar warnings use the neutral surface with a
    /// primary-color warning triangle (M-22: monochrome; severity is carried by the shape).
    var systemImage: String?
    var action: WNCalloutAction?
    /// The notice's dismissal. In the sidebar it is the × in the top trailing corner; elsewhere it
    /// is drawn as the callout's action button (when there is no other action).
    var dismiss: WNCalloutAction?

    @Environment(\.wnCalloutPlacement) private var placement

    var body: some View {
        switch placement {
        case .sidebarRow:
            WNSidebarCallout(
                title: title,
                message: message,
                intent: intent,
                systemImage: systemImage ?? intent.systemImage,
                action: action,
                dismiss: dismiss
            )
        case .standard:
            WNStandardCallout(
                title: title,
                message: message,
                intent: intent,
                systemImage: systemImage ?? intent.systemImage,
                action: action ?? dismiss
            )
        }
    }
}

/// The callout outside the sidebar: a tinted box with its action as a trailing capsule.
private struct WNStandardCallout: View {
    let title: String?
    let message: String
    let intent: WNCalloutIntent
    let systemImage: String
    let action: WNCalloutAction?

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: systemImage)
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

                if let action {
                    // A capsule, as the column's other buttons (Done, Cancel, Continue).
                    Button(action.title, action: action.perform)
                        .wnSecondaryButtonStyle()
                        .wnButtonShape(.capsule)
                        .controlSize(.small)
                        .disabled(action.isDisabled)
                        .accessibilityIdentifier(action.accessibilityIdentifier ?? "")
                        .frame(maxWidth: .infinity, alignment: .trailing)
                        .padding(.top, 4)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        // Fill only, with the chat rows' selection corners, so the callout reads as one of the
        // column's own surfaces rather than a bordered card.
        .background(
            intent.background,
            in: .rect(cornerRadius: MessagesLayout.chatRowSelectionCornerRadius, style: .continuous)
        )
    }
}

/// The callout in the chat-list sidebar: a filled box inside the rows' margins, in the input
/// fields' fill and with no stroke, so it reads as a notice set into the list rather than as a row
/// or a selection. The glyph and title carry the intent's accent (primary, or the error color for a
/// security alarm); the detail is the ordinary secondary color on the neutral fill. A real action
/// is a small text button under the text; the dismissal is a × in the top trailing corner.
struct WNSidebarCallout: View {
    let title: String?
    let message: String
    let intent: WNCalloutIntent
    let systemImage: String
    var showsProgress = false
    var action: WNCalloutAction?
    var dismiss: WNCalloutAction?

    /// The box's inner padding.
    static let padding: CGFloat = 12
    /// Where the text starts inside the box, for a line set under it (the dismissal error).
    static let textColumnLeading = padding + WNInlineCallout.glyphWidth + WNInlineCallout.glyphTextSpacing
    /// Above and below the box, so stacked notices stand apart and clear the first chat row.
    static let verticalMargin: CGFloat = 4

    var body: some View {
        WNInlineCallout(
            title: title, message: message, intent: intent, systemImage: systemImage,
            showsProgress: showsProgress, action: action, dismiss: dismiss
        )
        .padding(Self.padding)
        .background(
            Self.fill,
            in: .rect(cornerRadius: MessagesLayout.chatRowSelectionCornerRadius, style: .continuous)
        )
        // Out to the chat rows' fills, past the list's row inset, as their fills are.
        .padding(.horizontal, -MessagesLayout.chatRowFillOutset)
        .padding(.vertical, Self.verticalMargin)
    }

    /// The fields' fill in Light. Dark steps one shade up: `fillSecondary` is neutral 800 there,
    /// the sidebar's own shade, which would leave the box invisible.
    private static let fill = Color(
        nsColor: .wnDynamic(
            "wn.sidebarCalloutFill", light: WNColorRamp.neutral100, dark: WNColorRamp.neutral750))
}

/// A notice with an optional corner dismissal. Its host supplies the surface and outer insets.
struct WNInlineCallout: View {
    static let glyphWidth: CGFloat = 20
    static let glyphTextSpacing: CGFloat = 10

    let title: String?
    let message: String
    let intent: WNCalloutIntent
    let systemImage: String
    var showsProgress = false
    var action: WNCalloutAction?
    var dismiss: WNCalloutAction?
    var alignment: VerticalAlignment = .top
    var detailColor: Color = WNColor.backgroundContentSecondary

    var body: some View {
        HStack(alignment: alignment, spacing: Self.glyphTextSpacing) {
            Image(systemName: systemImage)
                .font(.body.weight(.semibold))
                .foregroundStyle(intent.accent)
                .frame(width: Self.glyphWidth)
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 2) {
                // Both lines wrap in full and claim their height: a list row otherwise sizes them
                // to one truncated line, cutting the title and the reassurance.
                if let title {
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Text(title)
                            .font(.headline)
                            .foregroundStyle(intent.accent)
                            .lineLimit(nil)
                            .fixedSize(horizontal: false, vertical: true)
                        if showsProgress {
                            ProgressView()
                                .controlSize(.small)
                        }
                    }
                }

                Text(message)
                    .font(.subheadline)
                    .foregroundStyle(detailColor)
                    .lineLimit(nil)
                    .fixedSize(horizontal: false, vertical: true)

                if let action {
                    WNSidebarCalloutActionButton(action: action)
                        .padding(.top, 4)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            if let dismiss {
                WNCalloutDismissButton(dismiss: dismiss)
            }
        }
    }
}

/// A sidebar callout's action (Open Devices): a small borderless text button, monochrome.
private struct WNSidebarCalloutActionButton: View {
    let action: WNCalloutAction

    var body: some View {
        Button(action.title, action: action.perform)
            .buttonStyle(.borderless)
            .controlSize(.small)
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(WNColor.backgroundContentPrimary)
            .disabled(action.isDisabled)
            .accessibilityIdentifier(action.accessibilityIdentifier ?? "")
    }
}

/// An inline callout’s dismissal: a small × in the box's top trailing corner, named for its action.
private struct WNCalloutDismissButton: View {
    let dismiss: WNCalloutAction

    var body: some View {
        Button(action: dismiss.perform) {
            Image(systemName: "xmark")
                .font(.caption.weight(.semibold))
                .frame(width: 18, height: 18)
                .contentShape(Rectangle())
        }
        .buttonStyle(.borderless)
        .foregroundStyle(WNColor.backgroundContentSecondary)
        // Tucked toward the corner, so the × sits level with the title without widening the box.
        .padding(.top, -1)
        .padding(.trailing, -4)
        .disabled(dismiss.isDisabled)
        .help(dismiss.title)
        .accessibilityLabel(dismiss.title)
        .accessibilityIdentifier(dismiss.accessibilityIdentifier ?? "")
    }
}

#Preview("Inline callout") {
    WNInlineCallout(
        title: "Chat Link", message: "Sign in or sign up to start this chat.",
        intent: .primary, systemImage: "link", dismiss: WNCalloutAction(title: "Dismiss") {}
    )
    .padding()
}

#Preview("Callout intents") {
    VStack(spacing: 10) {
        WNCallout(title: "Primary", message: "Neutral explanatory callout.", intent: .primary)
        WNCallout(title: "Warning", message: "History may be incomplete.", intent: .warning)
        WNCallout(title: "Error", message: "Someone else may have your private key.", intent: .error)
        WNCallout(message: "Untitled note in the neutral card.", systemImage: "lock.fill")
    }
    .padding()
    .frame(width: 340)
}

#Preview("Sidebar callouts") {
    VStack(spacing: 0) {
        WNSidebarCallout(
            title: "History May Be Incomplete",
            message: "Some messages may not have reached this device.",
            intent: .primary,
            systemImage: "exclamationmark.triangle",
            dismiss: WNCalloutAction(title: "Dismiss", perform: {})
        )
        WNSidebarCallout(
            title: "Devices Out of Sync",
            message: "Reset this Mac’s copy of your device list, then link it again.",
            intent: .primary,
            systemImage: "exclamationmark.triangle",
            action: WNCalloutAction(title: "Open Devices", perform: {})
        )
        WNSidebarCallout(
            title: "Someone Else May Have Your Private Key",
            message: "An unrecognized sign-in appeared on another device.",
            intent: .error,
            systemImage: WNCalloutIntent.error.systemImage,
            action: WNCalloutAction(title: "Open Devices", perform: {})
        )
    }
    .padding(.horizontal, 10)
    .frame(width: 300)
}
