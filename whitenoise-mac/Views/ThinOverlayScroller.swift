import AppKit
import SwiftUI

/// A thin scroll knob, drawn like the composer's (`ComposerScrollKnob`): a gray capsule 4 pt in from
/// the edge, with no track. It stays that thin when the pointer is over it, where the system knob
/// widens and shows a pale rail. AppKit still runs everything else: the knob appears while
/// scrolling and fades after, and dragging it or clicking where it runs scrolls. The transcript
/// and the chat list use it.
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
        // The system overlay knob's contrast: black at half in Light, white at half in Dark, so it
        // reads on the sidebar's gray as well as on the transcript's white.
        NSColor.labelColor.withAlphaComponent(0.5).setFill()
        NSBezierPath(roundedRect: capsule, xRadius: Self.knobWidth / 2, yRadius: Self.knobWidth / 2).fill()
    }
}

extension View {
    /// The thin knob for a scroll view SwiftUI draws through AppKit, such as the chat list's `List`:
    /// always the overlay style, no rail, and no widening on hover.
    func thinOverlayScroller() -> some View {
        background(ThinOverlayScrollerInstaller())
    }
}

/// Finds the scroll view drawn under it (a background sits beside a list's scroll view, not inside
/// it) and gives it a `ThinOverlayScroller`, keeping the overlay style when the system's "Show
/// scroll bars" setting changes.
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
            if !(scrollView.verticalScroller is ThinOverlayScroller) {
                scrollView.verticalScroller = ThinOverlayScroller()
            }
            scrollView.scrollerStyle = .overlay
        }

        /// The scroll view whose frame holds this view's centre, searched from the nearest ancestor
        /// out.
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

#Preview("Thin overlay scroller") {
    let scrollView = NSScrollView(frame: NSRect(x: 0, y: 0, width: 320, height: 240))
    scrollView.drawsBackground = false
    scrollView.hasVerticalScroller = true
    scrollView.verticalScroller = ThinOverlayScroller()
    scrollView.scrollerStyle = .overlay
    scrollView.documentView = NSView(frame: NSRect(x: 0, y: 0, width: 320, height: 1200))
    return scrollView
}
