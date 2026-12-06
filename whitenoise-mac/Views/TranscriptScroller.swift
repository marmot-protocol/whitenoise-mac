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

extension View {
    /// The transcript's thin knob for a SwiftUI scroll view AppKit draws, such as the chat list's
    /// `List`: always the overlay style, no rail, and no widening on hover.
    func thinOverlayScroller() -> some View {
        background(ThinOverlayScrollerInstaller())
    }
}

/// Finds the scroll view drawn beside it (a background sits next to the list's scroll view, not
/// inside it) and gives it a `TranscriptScroller`, keeping the overlay style when the system's
/// "Show scroll bars" setting changes.
private struct ThinOverlayScrollerInstaller: NSViewRepresentable {
    func makeNSView(context: Context) -> Probe { Probe() }

    func updateNSView(_ view: Probe, context: Context) {
        view.install()
    }

    final class Probe: NSView {
        private weak var scrollView: NSScrollView?
        private var styleObserver: NSObjectProtocol?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            install()
        }

        func install() {
            // After this layout pass, once the scroll view beside it exists.
            DispatchQueue.main.async { [weak self] in self?.apply() }
            guard styleObserver == nil else { return }
            styleObserver = NotificationCenter.default.addObserver(
                forName: NSScroller.preferredScrollerStyleDidChangeNotification, object: nil, queue: .main
            ) { [weak self] _ in
                // AppKit resets the style in answer to the same notification; set it back after.
                DispatchQueue.main.async { MainActor.assumeIsolated { self?.apply() } }
            }
        }

        private func apply() {
            guard let scrollView = scrollView ?? findScrollView() else { return }
            self.scrollView = scrollView
            if !(scrollView.verticalScroller is TranscriptScroller) {
                scrollView.verticalScroller = TranscriptScroller()
            }
            scrollView.scrollerStyle = .overlay
        }

        /// The scroll view whose frame holds this view's centre, searched from the nearest
        /// ancestor out.
        private func findScrollView() -> NSScrollView? {
            guard window != nil else { return nil }
            let centre = convert(NSPoint(x: bounds.midX, y: bounds.midY), to: nil)
            var ancestor = superview
            while let current = ancestor {
                if let found = Self.scrollView(in: current, containing: centre, excluding: self) { return found }
                ancestor = current.superview
            }
            return nil
        }

        private static func scrollView(in view: NSView, containing point: NSPoint, excluding probe: NSView)
            -> NSScrollView?
        {
            for subview in view.subviews where subview !== probe {
                if let scrollView = subview as? NSScrollView,
                    scrollView.convert(scrollView.bounds, to: nil).contains(point)
                {
                    return scrollView
                }
                if let found = scrollView(in: subview, containing: point, excluding: probe) { return found }
            }
            return nil
        }

        deinit {
            if let styleObserver { NotificationCenter.default.removeObserver(styleObserver) }
        }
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
