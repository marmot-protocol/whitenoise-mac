import AppKit
import SwiftUI
import Testing

@testable import whitenoise_mac

/// An invalid field draws its edge in `borderDestructivePrimary`, focused or not, so the box says
/// what the message under it says. Rasterized, since the test host builds no accessibility tree,
/// and compared against a swatch of the token rendered the same way: `ImageRenderer` shifts some
/// tokens off their ramp value, so the ramp constant is not what the field draws.
///
/// `.serialized` and `@MainActor` because rasterizing switches `NSAppearance`, which off the main
/// thread takes the test host down.
@Suite(.serialized) @MainActor struct WNInputOutlineRenderTests {
    private static let scale: CGFloat = 2
    private static let tolerance: CGFloat = 0.03

    @Test(arguments: [NSAppearance.Name.aqua, NSAppearance.Name.darkAqua])
    func anInvalidFieldDrawsADestructiveEdge(appearance: NSAppearance.Name) throws {
        let red = try Self.destructiveSwatch(in: appearance)

        let invalid = try Self.rasterize(Self.field(validationMessage: "Wrong"), in: appearance)
        let valid = try Self.rasterize(Self.field(validationMessage: nil), in: appearance)

        // The trailing column is the box's right edge: neither the label nor the short message
        // reaches it, so only the outline can ink it.
        let invalidRows = Self.matchingRows(of: red, inColumn: invalid.pixelsWide - 1, of: invalid)
        let validRows = Self.matchingRows(of: red, inColumn: valid.pixelsWide - 1, of: valid)

        #expect(invalidRows >= 4, "the invalid field's edge matched the red swatch in \(invalidRows) rows")
        // The control: the probe must not find red on a field that has nothing to complain about.
        #expect(validRows == 0, "a valid field's edge matched the red swatch in \(validRows) rows")
    }

    /// Invalid wins over focus in both focus styles: the outline style would otherwise step to
    /// `borderPrimary`, and the halo style must not drop the red edge under its halo.
    @Test(arguments: [WNInputFocusStyle.outline, WNInputFocusStyle.halo])
    func invalidWinsOverFocus(style: WNInputFocusStyle) throws {
        let red = try Self.destructiveSwatch(in: .aqua)

        func box(isInvalid: Bool) -> some View {
            WNColor.fillSecondary
                .frame(width: 80, height: 40)
                .wnInputFocusIndicator(AnyShape(Rectangle()), isFocused: true, isInvalid: isInvalid)
                .wnInputFocusStyle(style)
                .padding(10)
        }
        // The outline is drawn inside the box, so the box's first point column (pixels 20–21 at
        // scale 2) is the edge; the halo, if any, lies outside it.
        let column = Int(10 * Self.scale) + 1
        let invalid = try Self.rasterize(box(isInvalid: true), in: .aqua)
        let focusedOnly = try Self.rasterize(box(isInvalid: false), in: .aqua)

        #expect(Self.matchingRows(of: red, inColumn: column, of: invalid) >= 40)
        #expect(Self.matchingRows(of: red, inColumn: column, of: focusedOnly) == 0)
    }

    @Test func theOutlineColorPrefersInvalidToFocus() {
        #expect(WNInputMetrics.outlineColor(isFocused: true, isInvalid: true) == WNColor.borderDestructivePrimary)
        #expect(WNInputMetrics.outlineColor(isFocused: false, isInvalid: true) == WNColor.borderDestructivePrimary)
        #expect(WNInputMetrics.outlineColor(isFocused: true, isInvalid: false) == WNColor.borderPrimary)
        #expect(WNInputMetrics.outlineColor(isFocused: false, isInvalid: false) == WNColor.borderTertiary)
    }

    // MARK: - Helpers

    private static func field(validationMessage: String?) -> some View {
        WNInput(
            label: "Relay",
            prompt: "wss://",
            text: .constant(""),
            validationMessage: validationMessage
        )
        .wnButtonShape(.capsule)
        .frame(width: 320)
    }

    private static func destructiveSwatch(in appearance: NSAppearance.Name) throws -> NSColor {
        let swatch = try rasterize(
            Rectangle().fill(WNColor.borderDestructivePrimary).frame(width: 8, height: 8),
            in: appearance
        )
        return try #require(swatch.colorAt(x: 8, y: 8)?.usingColorSpace(.sRGB))
    }

    private static func matchingRows(of color: NSColor, inColumn column: Int, of rep: NSBitmapImageRep) -> Int {
        (0..<rep.pixelsHigh).filter { row in
            guard let pixel = rep.colorAt(x: column, y: row)?.usingColorSpace(.sRGB),
                pixel.alphaComponent > 0.95
            else { return false }
            return channelDistance(pixel, color) < tolerance
        }.count
    }

    private static func channelDistance(_ lhs: NSColor, _ rhs: NSColor) -> CGFloat {
        max(
            abs(lhs.redComponent - rhs.redComponent),
            abs(lhs.greenComponent - rhs.greenComponent),
            abs(lhs.blueComponent - rhs.blueComponent)
        )
    }

    private static func rasterize(_ view: some View, in appearance: NSAppearance.Name) throws -> NSBitmapImageRep {
        let scheme: ColorScheme = appearance == .darkAqua ? .dark : .light
        let renderer = ImageRenderer(content: view.environment(\.colorScheme, scheme))
        renderer.scale = scale

        var image: NSImage?
        NSAppearance(named: appearance)?.performAsCurrentDrawingAppearance {
            image = renderer.nsImage
        }
        let tiff = try #require(image?.tiffRepresentation)
        return try #require(NSBitmapImageRep(data: tiff))
    }
}
