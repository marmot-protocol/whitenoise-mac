//
//  WNPrimaryButtonTintTests.swift
//  whitenoise-macTests
//

import AppKit
import SwiftUI
import Testing

@testable import whitenoise_mac

/// The primary tier draws its own ground, with no ambient tint to lean on.
///
/// `.borderedProminent` carries no colour and tints from the environment. Sheets and popovers are
/// separate presentations that inherit no window-level tint — and we no longer set a window-wide
/// tint — so an untinted prominent button would fall back to the system accent and draw **blue**,
/// the one hue the palette reserves for links and search hits.
///
/// Every render below is deliberately given **no** tint, because that is the condition a sheet
/// actually presents under. A harness that helpfully supplied one is how the defect shipped
/// looking correct.
///
/// `.serialized` and `@MainActor` because these switch `NSAppearance` to rasterize:
/// `performAsCurrentDrawingAppearance` off the main thread takes the test host down with it.
@Suite(.serialized) @MainActor struct WNPrimaryButtonTintTests {

    /// Asserted as **neutral, not a hue** rather than against a colour constant. Native
    /// `.borderedProminent` composites over its backing and applies system bezel shading, so an
    /// exact hex match against the ramp is brittle. What actually separates right from wrong here
    /// is chroma: every value `fillPrimary` resolves to is a neutral, and the accent it used to
    /// fall back to is saturated blue.
    @Test(arguments: [NSAppearance.Name.aqua, NSAppearance.Name.darkAqua])
    func thePrimaryDrawsFillPrimaryWithNoAmbientTint(appearance: NSAppearance.Name) throws {
        let fill = try Self.fillOfButton(appearance: appearance) {
            WNPrimaryButton(size: .large) {
                // Nothing to do: these tests measure the chrome, never the action.
            } label: {
                Text("Done").frame(minWidth: 96)
            }
            .wnButtonShape(.capsule)
        }

        #expect(Self.chroma(fill) < 0.06)

        // The specific regression: an untinted `.borderedProminent` falls back to the control
        // accent, which on a default install is blue — the one hue this palette reserves for links.
        let accent = try #require(NSColor.controlAccentColor.usingColorSpace(.sRGB))
        #expect(Self.chroma(accent) > 0.2)
        #expect(Self.distance(fill, accent) > 0.3)

        // …and on the correct side of the ramp for the appearance: near-black in Light, white in
        // Dark. A neutral alone would still pass if the tier inverted.
        if appearance == .darkAqua {
            #expect(fill.brightnessComponent > 0.7)
        } else {
            #expect(fill.brightnessComponent < 0.4)
        }
    }

    /// `.wnPrimaryButtonStyle()` is the other route to the same tier — it is what
    /// `OnboardingActionButton` and the invite actions use — so it has to be tinted too.
    @Test func theStyleModifierRouteAlsoDrawsFillPrimary() throws {
        let fill = try Self.fillOfButton(appearance: .aqua) {
            Button {
            } label: {
                Text("Done").frame(minWidth: 96).padding(8)
            }
            .wnPrimaryButtonStyle()
            .controlSize(.large)
        }

        #expect(Self.chroma(fill) < 0.06)
        #expect(fill.brightnessComponent < 0.4)
    }

    /// Native `.wnSecondaryButtonStyle()` draws a visible neutral bezel distinct from the
    /// surrounding pane (no system-accent blue bleed and not collapsed to `.plain`) in both
    /// appearances with no ambient tint.
    @Test(arguments: [NSAppearance.Name.aqua, NSAppearance.Name.darkAqua])
    func nativeSecondaryButtonDrawsNeutralChrome(appearance: NSAppearance.Name) throws {
        let (fill, pane) = try Self.fillAndPaneOfButton(appearance: appearance) {
            Button {
            } label: {
                Text("Cancel").frame(minWidth: 96).padding(8)
            }
            .wnSecondaryButtonStyle()
            .controlSize(.large)
        }

        #expect(Self.distance(fill, pane) > 0.03, "secondary bezel is indistinguishable from the pane")
        #expect(Self.chroma(fill) < 0.06)
    }

    /// A primary action in an inactive window uses the same neutral bezel as its secondary action.
    @Test(arguments: [NSAppearance.Name.aqua, NSAppearance.Name.darkAqua])
    func inactivePrimaryUsesTheNeutralBezel(appearance: NSAppearance.Name) throws {
        let primary = try Self.fillOfButton(appearance: appearance) {
            Button {
            } label: {
                Text("Save").frame(minWidth: 96).padding(8)
            }
            .wnPrimaryButtonStyle()
            .environment(\.appearsActive, false)
        }
        let secondary = try Self.fillOfButton(appearance: appearance) {
            Button {
            } label: {
                Text("Save").frame(minWidth: 96).padding(8)
            }
            .wnSecondaryButtonStyle()
            .environment(\.appearsActive, false)
        }

        #expect(Self.distance(primary, secondary) < 0.06)
    }

    /// Native `.wnDestructiveButtonStyle()` renders systemRed when enabled and dims when disabled
    /// so a gated destructive confirmation never reads as armed before its gate is cleared.
    @Test(arguments: [NSAppearance.Name.aqua, NSAppearance.Name.darkAqua])
    func nativeDestructiveButtonDrawsSystemRedAndDimsWhenDisabled(appearance: NSAppearance.Name) throws {
        let enabled = try Self.fillOfButton(appearance: appearance) {
            Button(role: .destructive) {
            } label: {
                Text("Delete").frame(minWidth: 96).padding(8)
            }
            .wnDestructiveButtonStyle()
            .controlSize(.large)
        }
        let disabled = try Self.fillOfButton(appearance: appearance) {
            Button(role: .destructive) {
            } label: {
                Text("Delete").frame(minWidth: 96).padding(8)
            }
            .wnDestructiveButtonStyle()
            .controlSize(.large)
            .disabled(true)
        }

        #expect(enabled.redComponent > 0.7)
        #expect(enabled.redComponent > enabled.blueComponent + 0.3)
        #expect(Self.distance(enabled, disabled) > 0.15)
    }

    // MARK: - Helpers

    /// Rasterizes `content` on a `backgroundPrimary` ground and samples its *fill*.
    ///
    /// Two things this gets right that the obvious version does not. The ground matters: with
    /// nothing behind it the glass composites to transparent and every sample reads
    /// `rgba(0,0,0,0)`, which looks like a passing black. And the sample is taken at 18% of the
    /// width, not the centre — a centred label puts its own glyph under the middle pixel, so
    /// sampling there measures the *text* colour and reports the fill as its near-opposite.
    private static func fillOfButton<Content: View>(
        appearance: NSAppearance.Name,
        @ViewBuilder content: () -> Content
    ) throws -> NSColor {
        try fillAndPaneOfButton(appearance: appearance, content: content).fill
    }

    private static func fillAndPaneOfButton<Content: View>(
        appearance: NSAppearance.Name,
        @ViewBuilder content: () -> Content
    ) throws -> (fill: NSColor, pane: NSColor) {
        let scheme: ColorScheme = appearance == .darkAqua ? .dark : .light
        let renderer = ImageRenderer(
            content: content()
                .padding(8)
                .background(WNColor.backgroundPrimary)
                .environment(\.colorScheme, scheme)
                .environment(\.appearsActive, true)
        )
        renderer.scale = 2

        var image: NSImage?
        NSAppearance(named: appearance)?.performAsCurrentDrawingAppearance {
            image = renderer.nsImage
        }
        let tiff = try #require(image?.tiffRepresentation)
        let rep = try #require(NSBitmapImageRep(data: tiff))
        let fill = try #require(
            rep.colorAt(x: Int(Double(rep.pixelsWide) * 0.18), y: rep.pixelsHigh / 2)?
                .usingColorSpace(.sRGB)
        )
        let pane = try #require(rep.colorAt(x: 0, y: 0)?.usingColorSpace(.sRGB))
        // A transparent sample means the control never drew; assert rather than compare against it.
        #expect(fill.alphaComponent > 0.99)
        return (fill, pane)
    }

    /// How far the three channels spread — 0 for any neutral, large for a saturated hue.
    private static func chroma(_ color: NSColor) -> CGFloat {
        let channels = [color.redComponent, color.greenComponent, color.blueComponent]
        guard let low = channels.min(), let high = channels.max() else { return 0 }
        return high - low
    }

    private static func distance(_ lhs: NSColor, _ rhs: NSColor) -> CGFloat {
        let dr = lhs.redComponent - rhs.redComponent
        let dg = lhs.greenComponent - rhs.greenComponent
        let db = lhs.blueComponent - rhs.blueComponent
        return sqrt(dr * dr + dg * dg + db * db)
    }
}
