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

/// Shared push-button shapes (C15). Text buttons use capsules by default.
enum WNButtonShape: Sendable {
    /// An explicit rounded rectangle at `WNButtonMetrics.cornerRadius(for:)`.
    case rounded
    /// The standard shape for a text button.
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
/// *together*: an invite is answered with `Decline` beside `Accept`, a contact's profile leads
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

/// A Settings row's text button (M-4): a regular-size capsule, neutral or primary alike.
///
/// Sets the shape and size the push-button tiers read rather than a style, so it goes on the
/// button itself (or on the row that holds only buttons) and leaves the switch or picker beside
/// it alone. The Settings scaffolds already cut every tier under them to a capsule; this is for a
/// Settings-style button standing anywhere else, and for a row that overrides the size.
struct WNSettingsRowButton: ViewModifier {
    func body(content: Content) -> some View {
        content
            .wnButtonShape(.capsule)
            // Also the native shape, so a plain `.bordered` button gets the capsule without a WN
            // style; the WN styles read `wnButtonShape` and agree with it.
            .buttonBorderShape(.capsule)
            .controlSize(.regular)
    }
}

extension View {
    /// A sheet's footer action row: large native capsules, so Cancel and the task verb beside it
    /// share one height and shape (M-4, M-31). Apply to the row, not to one of its buttons; each
    /// button keeps its own tier (`wnPrimaryButtonStyle()` and so on), and a plain `Button` in the
    /// row draws as the neutral `.bordered` capsule. macOS 15.6 keeps native push-button geometry.
    func wnSheetFooterButtons() -> some View {
        modifier(WNSheetFooterButtons())
    }

    /// Apply directly to a Settings row's text button, leaving its neighboring controls alone.
    func wnSettingsRowButton() -> some View {
        modifier(WNSettingsRowButton())
    }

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
    /// confirmed irreversible actions (C04). Use with `Button(role: .destructive)`. Disabled, it
    /// draws the neutral bezel with a dimmed label, as the primary tier does.
    func wnDestructiveButtonStyle() -> some View {
        modifier(WNDestructiveButtonChrome())
    }
}

/// Large native capsules for a sheet's footer row (M-4, M-31); see `wnSheetFooterButtons()`.
private struct WNSheetFooterButtons: ViewModifier {
    func body(content: Content) -> some View {
        content
            .buttonStyle(.bordered)
            .buttonBorderShape(.capsule)
            .wnButtonShape(.capsule)
            .controlSize(.large)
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

/// Applies native neutral `.bordered` chrome, using the shape selected by `\.wnButtonShape`.
private struct WNSecondaryButtonChrome: ViewModifier {
    @Environment(\.controlSize) private var controlSize
    @Environment(\.wnButtonShape) private var shape

    func body(content: Content) -> some View {
        content
            .buttonBorderShape(WNButtonMetrics.borderShape(shape, for: controlSize))
            .buttonStyle(WNPushButtonStyle(tier: .secondary))
    }
}

/// The push-button tiers, decided per button rather than per container.
///
/// A style rather than a modifier because the tiers are often set on a container (a footer's row
/// of actions, a sheet's button bar) while `.disabled` sits on one button inside it. Only a
/// button style's body sees that button's own `isEnabled`.
private struct WNPushButtonStyle: PrimitiveButtonStyle {
    enum Tier {
        case primary
        case secondary
        case destructive
    }

    let tier: Tier

    func makeBody(configuration: Configuration) -> some View {
        WNPushButtonBody(configuration: configuration, tier: tier)
    }
}

/// One push button of any tier.
///
/// Enabled, each tier is the plain native style it always was. Disabled, all draw the neutral
/// `.bordered` bezel with the disabled label colour: a disabled primary never keeps full ink
/// (`.borderedProminent` greys a white Dark-appearance fill to a light capsule that out-contrasts
/// an enabled secondary beside it), and the disabled label is dimmed but stays legible, which the
/// native disabled label is not (white on a washed-out red, for a destructive one). The colour goes
/// on the label, inside the button: set outside it, the native style dims it a second time, down to
/// about 1.2:1 in Light.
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
        if tier == .destructive && isEnabled {
            Button(configuration)
                .tint(WNColor.statusError)
                .buttonStyle(.borderedProminent)
        } else if tier == .primary && isEnabled && appearsActive {
            Button(configuration)
                .tint(WNColor.fillPrimary)
                .buttonStyle(.borderedProminent)
        } else if isEnabled {
            // Leave the native label alone, including the colour of a destructive role.
            Button(configuration)
                .buttonStyle(.bordered)
        } else {
            Button(role: configuration.role, action: configuration.trigger) {
                configuration.label.foregroundStyle(WNColor.fillContentDisabled)
            }
            .buttonStyle(.bordered)
        }
    }
}

/// Applies native destructive prominent chrome (`.borderedProminent` tinted `statusError`) so
/// macOS owns hover, pressed, focus ring, and non-key dimming. Disabled, it draws the neutral bezel
/// the other tiers do (see `WNPushButtonBody`).
private struct WNDestructiveButtonChrome: ViewModifier {
    @Environment(\.controlSize) private var controlSize
    @Environment(\.wnButtonShape) private var shape

    func body(content: Content) -> some View {
        content
            .buttonBorderShape(WNButtonMetrics.borderShape(shape, for: controlSize))
            .buttonStyle(WNPushButtonStyle(tier: .destructive))
    }
}

#Preview("Settings row buttons") {
    Form {
        LabeledContent {
            HStack {
                Button {
                } label: {
                    Text(verbatim: "Clear…")
                }
                .wnSecondaryButtonStyle()
                Button {
                } label: {
                    Text(verbatim: "Save")
                }
                .wnPrimaryButtonStyle()
            }
            .wnSettingsRowButton()
        } label: {
            Text(verbatim: "Cache")
        }
    }
    .formStyle(.grouped)
    .frame(width: 480)
}
