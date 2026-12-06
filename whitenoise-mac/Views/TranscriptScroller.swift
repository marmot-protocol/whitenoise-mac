import AppKit
import SwiftUI

/// The transcript's scroll view: always the overlay scroller style, whatever the system's "Show
/// scroll bars" setting asks for, so the scroller never takes a column beside the messages, and
/// its vertical scroller is a `TranscriptScroller`.
final class TranscriptScrollView: NSScrollView {
    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        verticalScroller = TranscriptScroller()
        scrollerStyle = .overlay
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    // AppKit sets the style again when the system preference changes; the transcript keeps the
    // overlay knob.
    override var scrollerStyle: NSScroller.Style {
        get { .overlay }
        set { super.scrollerStyle = .overlay }
    }

    /// Keeps the knob's travel inside the readable band: `top` below the toolbar (and the fade
    /// under it), `bottom` above the footer (and the fade above it).
    func setKnobBand(top: CGFloat, bottom: CGFloat) {
        let top = max(0, top)
        let bottom = max(0, bottom)
        guard scrollerInsets.top != top || scrollerInsets.bottom != bottom else { return }
        scrollerInsets = NSEdgeInsets(top: top, left: 0, bottom: bottom, right: 0)
    }
}

/// The transcript's scroll knob, drawn like the composer's (`ComposerScrollKnob`): a thin gray
/// capsule 4 pt in from the edge, with no track. It stays that thin when the pointer is over it,
/// where the system knob widens and shows a pale rail. AppKit still runs everything else: the
/// knob appears while scrolling and fades after, and dragging it or clicking where it runs scrolls.
final class TranscriptScroller: NSScroller {
    static let knobWidth: CGFloat = 4
    static let edgeInset: CGFloat = 4
    /// The gap kept between the knob's lowest point and the footer: the band above the composer
    /// where rows fade out.
    static let footerClearance: CGFloat = 20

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
        NSColor.labelColor.withAlphaComponent(0.25).setFill()
        NSBezierPath(roundedRect: capsule, xRadius: Self.knobWidth / 2, yRadius: Self.knobWidth / 2).fill()
    }
}

#Preview("Transcript scroller") {
    let scrollView = TranscriptScrollView(frame: NSRect(x: 0, y: 0, width: 320, height: 240))
    scrollView.drawsBackground = false
    scrollView.hasVerticalScroller = true
    scrollView.autohidesScrollers = true
    scrollView.documentView = NSView(frame: NSRect(x: 0, y: 0, width: 320, height: 1200))
    scrollView.setKnobBand(top: 24, bottom: 48)
    return scrollView
}
