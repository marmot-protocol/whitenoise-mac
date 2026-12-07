import AppKit
import SwiftUI

/// A 4 pt overlay knob with no track or hover widening. AppKit handles dragging and fading.
/// Stock vertical scroll views receive it through the app-wide tile hook below.
class ThinOverlayScroller: NSScroller {
    static let knobWidth: CGFloat = 4
    static let edgeInset: CGFloat = 4

    override class var isCompatibleWithOverlayScrollers: Bool { true }

    override func draw(_ dirtyRect: NSRect) {
        drawKnob()
    }

    override func drawKnobSlot(in slotRect: NSRect, highlight flag: Bool) {}

    override func drawKnob() {
        let knob = rect(for: .knob)
        guard knob.height > 0 else { return }
        let x =
            userInterfaceLayoutDirection == .rightToLeft
            ? bounds.minX + Self.edgeInset
            : bounds.maxX - Self.edgeInset - Self.knobWidth
        let capsule = NSRect(x: x, y: knob.minY, width: Self.knobWidth, height: knob.height)
        // Label colour at 30%: black in Light, white in Dark, quiet on the transcript's white and
        // still visible on the sidebar's gray.
        NSColor.labelColor.withAlphaComponent(0.3).setFill()
        NSBezierPath(roundedRect: capsule, xRadius: Self.knobWidth / 2, yRadius: Self.knobWidth / 2).fill()
    }
}

extension ThinOverlayScroller {
    /// Gives every scroll view in the app the thin knob and the overlay style (Chat Info, Settings,
    /// sheets), so none shows the system's widening knob and pale rail. Runs once, at launch.
    static func installAppWide() {
        _ = swizzleTile
    }

    private static let swizzleTile: Void = {
        guard
            let original = class_getInstanceMethod(NSScrollView.self, #selector(NSScrollView.tile)),
            let replacement = class_getInstanceMethod(NSScrollView.self, #selector(NSScrollView.wn_thinKnobTile))
        else { return }
        method_exchangeImplementations(original, replacement)
    }()
}

extension NSScrollView {
    /// Runs in place of `tile` once `ThinOverlayScroller.installAppWide()` has swapped them; the
    /// call to itself below is the original `tile`. A scroll view that brings its own scroller
    /// subclass keeps it. AppKit resets the style when the system's "Show scroll bars" setting
    /// changes and tiles again, so this puts the overlay style back.
    @objc fileprivate func wn_thinKnobTile() {
        wn_thinKnobTile()
        guard hasVerticalScroller else { return }
        if let scroller = verticalScroller, type(of: scroller) == NSScroller.self {
            verticalScroller = ThinOverlayScroller()
        }
        if verticalScroller is ThinOverlayScroller, scrollerStyle != .overlay {
            scrollerStyle = .overlay
        }
    }
}

#Preview("Thin overlay scroller") {
    let scrollView = NSScrollView(frame: NSRect(x: 0, y: 0, width: 320, height: 240))
    scrollView.drawsBackground = false
    scrollView.hasVerticalScroller = true
    scrollView.verticalScroller = ThinOverlayScroller()
    scrollView.scrollerStyle = .overlay
    scrollView.documentView = NSView(frame: NSRect(x: 0, y: 0, width: 320, height: 1200))
    return scrollView
}
