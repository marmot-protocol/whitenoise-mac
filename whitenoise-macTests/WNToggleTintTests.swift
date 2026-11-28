//
//  WNToggleTintTests.swift
//  whitenoise-macTests
//

import AppKit
import ObjectiveC
import SwiftUI
import Testing

@testable import whitenoise_mac

/// The switch draws its own track, with no ambient tint to lean on.
///
/// A bare `Toggle` takes its "on" track from the environment, and the app's only source of that
/// tint is `ContentView`'s `.tint(WNColor.fillPrimary)`. Settings sits under that root and drew
/// correctly; the "Help Improve White Noise" sheet is a separate presentation that inherits none
/// of it — same trap as `\.locale` — so its two switches fell back to the system accent and drew
/// **blue**, the one hue the palette reserves for links and search hits.
///
/// Every case below is deliberately given **no** tint, because that is the condition a sheet
/// actually presents under. A harness that helpfully supplied one is how the defect shipped
/// looking correct — the same note `WNPrimaryButtonTintTests` carries, for the same reason.
///
/// **Why this reads a property instead of pixels.** The obvious test — rasterize and sample the
/// track — cannot work here, and failed in three different ways before this one: `ImageRenderer`
/// does not draw a macOS switch at all (it paints a flat yellow placeholder and ignores `.tint`
/// entirely, so it can distinguish neither tinted from untinted nor Light from Dark), and
/// `NSHostingView.cacheDisplay` does draw one but only ever in its *inactive* appearance, because
/// a window in the test host never becomes key — and an inactive control deliberately drops its
/// accent for grey. Both harnesses therefore render an untinted switch and a correctly tinted one
/// as the same pixels. `NSSwitch.trackColor` is what the tint actually lands on, so it is what
/// these read.
///
/// `.serialized` and `@MainActor` because these switch `NSAppearance` to resolve colours:
/// `performAsCurrentDrawingAppearance` off the main thread takes the test host down with it.
@Suite(.serialized) @MainActor struct WNToggleTintTests {

    /// The switch track uses `switchOnTint` with no ambient tint — near-black in Light and a
    /// dark-safe neutral gray in Dark so the native white `NSSwitch` thumb stays clearly visible.
    @Test(arguments: [NSAppearance.Name.aqua, NSAppearance.Name.darkAqua])
    func theSwitchNamesSwitchOnTintWithNoAmbientTint(appearance: NSAppearance.Name) throws {
        let track = try #require(
            Self.trackColor(of: WNToggle("Anonymous Telemetry", isOn: .constant(true)), in: appearance),
            "The switch left its track to the environment — the blue-in-a-sheet defect."
        )
        let expected = try #require(Self.resolve(WNNSColor.switchOnTint, in: appearance))

        #expect(Self.distance(track, expected) < 0.01)

        // …and specifically not a coloured system accent, which is what an untinted switch takes.
        // Under Multicolor the live accent is now the app's own black/white AccentColor, so it
        // can't tell tinted from untinted on such a host; Blue stands in for any coloured accent.
        let colouredAccent = try #require(Self.resolve(.systemBlue, in: appearance))
        #expect(Self.distance(track, colouredAccent) > 0.3)

        // In Dark appearance the track must stay distinct from the white switch thumb; pure white
        // (`fillPrimary`) would erase the thumb on the track.
        if appearance == .darkAqua {
            #expect(track.brightnessComponent < 0.6)
        }
    }

    /// Checkbox presentation opts out of a switch even inside a grouped `Form` where macOS
    /// defaults every toggle to an `NSSwitch`.
    ///
    /// Hosting both controls inside the same grouped `Form` acts as a positive control: if
    /// `.checkbox` accidentally fell back to the form's default style (or to `.switch`), it would
    /// produce an `NSSwitch` just like `defaultInForm` does. The backing view type for a checkbox
    /// varies across macOS versions (`NSButton`, a SwiftUI `AppKitPlatformViewHost<...Checkbox>`,
    /// or `nil` on macOS 27's native drawing), so — as in `theComponentIsASwitchEvenOutsideAForm()`
    /// — the invariant is that it never produces an `NSSwitch`.
    @Test func checkboxPresentationDoesNotForceASwitch() throws {
        let defaultInForm = try #require(
            Self.platformView(
                of: Form {
                    Toggle("Default", isOn: .constant(true))
                }
                .formStyle(.grouped)
                .frame(width: 280, height: 80)
            ),
            "Expected a grouped Form's default Toggle to produce an AppKit switch."
        )
        #expect(defaultInForm is NSSwitch)

        let checkboxInForm = Self.platformView(
            of: Form {
                WNToggle("Subordinate option", isOn: .constant(true), presentation: .checkbox)
            }
            .formStyle(.grouped)
            .frame(width: 280, height: 80)
        )
        #expect(!(checkboxInForm is NSSwitch))
    }

    /// The negative control, and the reason the test above means anything.
    ///
    /// An untinted switch reports `trackColor == nil` — it has nothing of its own and takes the
    /// accent. Without this case a `trackColor` that had quietly stopped being populated at all
    /// would read as a passing `nil` everywhere, and both tests would agree on nothing.
    @Test func anUntintedSwitchHasNoTrackColourOfItsOwn() throws {
        let bare = Self.trackColor(
            of: Toggle("Anonymous Telemetry", isOn: .constant(true)).toggleStyle(.switch),
            in: .aqua
        )
        #expect(bare == nil)
    }

    /// The glyph init is the shape settings uses, and the one the improvements sheet's pair of
    /// switches reaches the component through, so it has to be tinted identically.
    @Test func theGlyphLabelledSwitchIsTintedIdentically() throws {
        let plain = try #require(
            Self.trackColor(of: WNToggle("Audit Logging", isOn: .constant(true)), in: .aqua))
        let withGlyph = try #require(
            Self.trackColor(
                of: WNToggle("Audit Logging", systemImage: "doc.text.magnifyingglass", isOn: .constant(true)),
                in: .aqua))

        #expect(Self.distance(plain, withGlyph) < 0.01)
    }

    /// `.switch` is named by the component rather than inherited, and this is what that buys.
    ///
    /// Inside a grouped `Form` macOS already resolves the default toggle style to a switch, which
    /// is why settings looked right either way. Outside one it resolves to a **checkbox** — so
    /// without the named style a `WNToggle` would silently change shape depending on what happened
    /// to enclose it. The bare control is asserted alongside so this records the actual default
    /// rather than assuming it.
    ///
    /// The bare control is checked as "not a switch" rather than "is a checkbox" because only the
    /// switch is guaranteed an AppKit view to find. Up to macOS 26 SwiftUI backed a checkbox with
    /// an `NSButton`; macOS 27 draws it natively, leaving nothing but a focus-ring view under the
    /// host — the same tree an explicit `.checkbox` produces.
    @Test func theComponentIsASwitchEvenOutsideAForm() throws {
        let component = try #require(Self.platformView(of: WNToggle("Audit Logging", isOn: .constant(true))))
        let bare = Self.platformView(of: Toggle("Audit Logging", isOn: .constant(true)))

        #expect(component is NSSwitch)
        #expect(!(bare is NSSwitch))
    }

    // MARK: - Helpers

    /// Hosts `content` in `appearance`, finds the AppKit switch SwiftUI made for it, and reads the
    /// track colour the tint landed on.
    ///
    /// `trackColor` is read by key rather than by property because `NSSwitch` does not expose it
    /// in its public interface. The key's existence is checked first: `value(forKey:)` on a
    /// missing key raises an Objective-C exception, which Swift cannot catch and which would take
    /// the whole host down instead of failing one test.
    private static func trackColor(of content: some View, in appearance: NSAppearance.Name) -> NSColor? {
        guard let view = platformView(of: content, in: appearance) else { return nil }
        guard class_getProperty(type(of: view), "trackColor") != nil else {
            Issue.record("NSSwitch no longer has a `trackColor` property — this suite needs a new observable.")
            return nil
        }
        var color: NSColor?
        NSAppearance(named: appearance)?.performAsCurrentDrawingAppearance {
            color = (view.value(forKey: "trackColor") as? NSColor)?.usingColorSpace(.sRGB)
        }
        return color
    }

    /// The AppKit view SwiftUI backs the toggle with — a `PlatformSwitch` for a switch, a button
    /// for a checkbox before macOS 27 (which draws checkboxes natively, so this returns `nil` for
    /// one). `labelsHidden` so the control is the whole frame and the walk cannot land
    /// on the label's own backing view.
    private static func platformView(
        of content: some View,
        in appearance: NSAppearance.Name = .aqua
    ) -> NSView? {
        let scheme: ColorScheme = appearance == .darkAqua ? .dark : .light
        let host = NSHostingView(
            rootView: AnyView(content.labelsHidden().environment(\.colorScheme, scheme)))
        host.appearance = NSAppearance(named: appearance)
        host.frame = CGRect(origin: .zero, size: host.fittingSize)
        host.layoutSubtreeIfNeeded()
        return leaf(of: host)
    }

    /// The deepest AppKit control under the host — SwiftUI wraps its platform views a couple of
    /// layers down, and the wrapper's own type name says nothing about which control it is.
    private static func leaf(of view: NSView) -> NSView? {
        for sub in view.subviews {
            let name = String(describing: type(of: sub))
            if name.contains("PlatformSwitch") || name.contains("Checkbox") || name.contains("NSButton") {
                return sub
            }
            if let found = leaf(of: sub) { return found }
        }
        return nil
    }

    private static func resolve(_ color: NSColor, in appearance: NSAppearance.Name) -> NSColor? {
        var resolved: NSColor?
        NSAppearance(named: appearance)?.performAsCurrentDrawingAppearance {
            resolved = color.usingColorSpace(.sRGB)
        }
        return resolved
    }

    private static func distance(_ lhs: NSColor, _ rhs: NSColor) -> CGFloat {
        let dr = lhs.redComponent - rhs.redComponent
        let dg = lhs.greenComponent - rhs.greenComponent
        let db = lhs.blueComponent - rhs.blueComponent
        return sqrt(dr * dr + dg * dg + db * db)
    }
}
