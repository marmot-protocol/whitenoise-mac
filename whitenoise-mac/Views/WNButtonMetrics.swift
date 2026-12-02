//
//  WNButtonMetrics.swift
//  whitenoise-mac
//
//  The one shape the native push-button tiers draw, so a primary button and the
//  secondary or destructive one beside it cannot disagree about their outline.
//  The tiers are `.wnPrimaryButtonStyle()`, `.wnSecondaryButtonStyle()`, and
//  `.wnDestructiveButtonStyle()`.
//

import SwiftUI

/// The outline a push button's ground is cut to.
///
/// Two shapes rather than a free radius, because the choice is not per-button taste: it is which
/// *screen* a button is standing on. Everything inside the app's chrome draws `rounded` — a
/// sheet's confirm, an invite's `Accept`, a row's action — because that is `WnButton`
/// (`lib/widgets/wn_button.dart`), and those buttons sit among cards and fields that are all cut
/// the same way.
///
/// `capsule` is the onboarding shape, and it comes from `wn-ios-prototype`'s `WelcomeView`, which
/// reaches for `.buttonStyle(.glass)` and `.glassProminent` and then names **no**
/// `buttonBorderShape` at all. That omission is the design: Liquid Glass's own default border
/// shape is a capsule, so the prototype's two welcome actions are pills. The mac pane used to
/// override that back to a 12pt rounded rectangle, which is the whole of the mismatch.
///
/// Not `nonisolated` on purpose — see `WNButtonMetrics` below.
enum WNButtonShape: Sendable {
    /// The app's default: a rounded rectangle at `WNButtonMetrics.cornerRadius(for:)`.
    case rounded
    /// A pill. The onboarding pane, and anywhere else a button stands alone on a bare surface.
    case capsule
    /// A circle. Icon-only controls in the composer, voice recording, and dictation bars.
    case circle
}

private struct WNButtonShapeKey: EnvironmentKey {
    static let defaultValue: WNButtonShape = .capsule  // C15, M-80: every push button is a pill.
}

extension EnvironmentValues {
    /// Which outline the push-button tiers in this subtree draw.
    ///
    /// In the environment rather than passed per button for the same reason `controlSize` is: a
    /// pane sets it once and *every* tier under it reads the same value, so a stacked pair cannot
    /// come out one pill and one rounded rectangle. Setting it on a single button works too and is
    /// what a one-off wants.
    var wnButtonShape: WNButtonShape {
        get { self[WNButtonShapeKey.self] }
        set { self[WNButtonShapeKey.self] = newValue }
    }
}

extension View {
    /// Cuts every push button in this subtree to `shape`.
    ///
    /// Reach for it on the container — the pane, the row, the toolbar — not on one of two buttons
    /// that are meant to match.
    func wnButtonShape(_ shape: WNButtonShape) -> some View {
        environment(\.wnButtonShape, shape)
    }
}

/// Metrics shared by the push-button tiers.
///
/// The shape lives here rather than in any one tier because the tiers are almost always seen
/// *together*: an invite is answered with `Accept` beside `Decline`, a contact's profile leads
/// with `Follow` beside `Message`, and onboarding stacks `Sign In` over `Sign Up`. Each tier used
/// to name its own radius, and primary buttons that previously bypassed `WNButtonMetrics` picked up
/// an unmatched capsule beside an 8pt rounded rectangle in the same row.
///
/// `controlSize` and `wnButtonShape` are both read from the environment because that is the one
/// place a pair genuinely shares: they are set on the row, not on either button.
///
/// Not `nonisolated`: `ControlSize` inherits the module's MainActor default. Asserting these
/// values still needs nothing but the main actor.
enum WNButtonMetrics {
    /// `WnButton` (`lib/widgets/wn_button.dart`) uses 8 at every size but `xsmall`, which the mac
    /// app has no use for. `.large` opens it up to 12: the radius that reads as an 8 on a 28pt
    /// control reads as a hairline crease on a 44pt one.
    ///
    /// Only consulted for `WNButtonShape.rounded`. A capsule has no radius of its own — it is
    /// always half its own height, which is what keeps a pill a pill as the control grows.
    static func cornerRadius(for controlSize: ControlSize) -> CGFloat {
        controlSize == .large ? 12 : 8
    }

    /// The ground the views that draw their own background fill, stroke, and hit-test against
    /// (such as `WNInput` and `OnboardingKeyField`) cut to.
    ///
    /// One `AnyShape` for all three uses rather than three literals, because the three have to
    /// agree: a fill cut to a capsule under a hit region cut to a rounded rectangle is a control
    /// with dead corners.
    static func backgroundShape(_ shape: WNButtonShape, for controlSize: ControlSize) -> AnyShape {
        switch shape {
        case .rounded:
            AnyShape(RoundedRectangle(cornerRadius: cornerRadius(for: controlSize), style: .continuous))
        case .capsule:
            AnyShape(Capsule(style: .continuous))
        case .circle:
            AnyShape(Circle())
        }
    }

    /// The same outline in the vocabulary the native `.bordered` and `.borderedProminent` styles
    /// speak — they build their own AppKit ground and take a `ButtonBorderShape` rather than a
    /// `Shape`.
    ///
    /// **macOS 15.6 fallback:** SwiftUI honors `.capsule`, `.circle`, and `.roundedRectangle(radius:)`
    /// on bordered push buttons starting on macOS 26. On the macOS 15.6 deployment floor, AppKit
    /// standard bordered buttons intentionally fall back to native macOS 15 push-button geometry
    /// rather than substituting custom-drawn chrome (see `docs/macos-ui-patterns.md` C01/C02).
    static func borderShape(_ shape: WNButtonShape, for controlSize: ControlSize) -> ButtonBorderShape {
        switch shape {
        case .rounded: .roundedRectangle(radius: cornerRadius(for: controlSize))
        case .capsule: .capsule
        case .circle: .circle
        }
    }
}

extension View {
    /// Native primary push button (`.borderedProminent`) with scoped monochrome tint (C01). Disabled,
    /// it draws the secondary tier's neutral bezel with a dimmed label, never full ink; in a window
    /// that is not key, the neutral bezel with the primary label, like Apple's default button.
    func wnPrimaryButtonStyle() -> some View {
        modifier(WNPrimaryButtonChrome())
    }

    /// Native neutral secondary push button (`.bordered`), letting AppKit own hover, pressed,
    /// focus ring, and non-key window appearance (C02). Disabled, its label takes
    /// `WNColor.fillContentDisabled` so it reads dimmed yet legible in both appearances.
    func wnSecondaryButtonStyle() -> some View {
        modifier(WNSecondaryButtonChrome())
    }

    /// Native prominent destructive push button (`.borderedProminent` tinted `statusError`) for
    /// confirmed irreversible actions (C04). Use with `Button(role: .destructive)`.
    func wnDestructiveButtonStyle() -> some View {
        modifier(WNDestructiveButtonChrome())
    }
}

/// Applies native primary monochrome chrome with scoped `.tint(WNColor.fillPrimary)`.
private struct WNPrimaryButtonChrome: ViewModifier {
    @Environment(\.controlSize) private var controlSize
    @Environment(\.wnButtonShape) private var shape

    func body(content: Content) -> some View {
        content
            .buttonBorderShape(WNButtonMetrics.borderShape(shape, for: controlSize))
            .buttonStyle(WNPushButtonStyle(tier: .primary))
    }
}

/// Applies native neutral `.bordered` chrome, matching `\.wnButtonShape` when a pane requests
/// capsules (e.g. onboarding) while letting macOS own hover, pressed, focus and non-key states.
private struct WNSecondaryButtonChrome: ViewModifier {
    @Environment(\.controlSize) private var controlSize
    @Environment(\.wnButtonShape) private var shape

    func body(content: Content) -> some View {
        content
            .buttonBorderShape(WNButtonMetrics.borderShape(shape, for: controlSize))
            .buttonStyle(WNPushButtonStyle(tier: .secondary))
    }
}

/// The primary and secondary tiers, decided per button rather than per container.
///
/// A style rather than a modifier because the tiers are often set on a container (a footer's row
/// of actions, a sheet's button bar) while `.disabled` sits on one button inside it. Only a
/// button style's body sees that button's own `isEnabled`.
private struct WNPushButtonStyle: PrimitiveButtonStyle {
    enum Tier {
        case primary
        case secondary
    }

    let tier: Tier

    func makeBody(configuration: Configuration) -> some View {
        WNPushButtonBody(configuration: configuration, tier: tier)
    }
}

/// One push button of either tier.
///
/// Enabled, each tier is the plain native style it always was. Disabled, both draw the neutral
/// `.bordered` bezel with the disabled label colour: a disabled primary never keeps full ink
/// (`.borderedProminent` greys a white Dark-appearance fill to a light capsule that out-contrasts
/// an enabled secondary beside it), and the disabled label is dimmed but stays legible, which the
/// native Dark disabled label is not.
///
/// In a window that is not key, an enabled primary also draws the neutral `.bordered` bezel with
/// the primary label, the way Apple's default button stops being accent-filled in an inactive
/// window. Left to itself, `.borderedProminent` tinted ink fades to a light grey capsule with a
/// white label there, which is barely legible. It turns ink again as soon as the window is key.
private struct WNPushButtonBody: View {
    let configuration: PrimitiveButtonStyleConfiguration
    let tier: WNPushButtonStyle.Tier

    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.appearsActive) private var appearsActive

    var body: some View {
        if !isEnabled {
            Button(configuration)
                .foregroundStyle(WNColor.fillContentDisabled)
                .buttonStyle(.bordered)
        } else {
            switch tier {
            case .primary where appearsActive:
                Button(configuration)
                    .tint(WNColor.fillPrimary)
                    .buttonStyle(.borderedProminent)
            case .primary, .secondary:
                Button(configuration)
                    .buttonStyle(.bordered)
            }
        }
    }
}

/// Applies native destructive prominent chrome (`.borderedProminent` tinted `statusError`) so
/// macOS owns hover, pressed, disabled greying, focus ring, and non-key dimming.
private struct WNDestructiveButtonChrome: ViewModifier {
    @Environment(\.controlSize) private var controlSize
    @Environment(\.wnButtonShape) private var shape

    func body(content: Content) -> some View {
        content
            .buttonBorderShape(WNButtonMetrics.borderShape(shape, for: controlSize))
            .tint(WNColor.statusError)
            .buttonStyle(.borderedProminent)
    }
}
