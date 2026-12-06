import AppKit
import QuartzCore
import SwiftUI

extension View {
    /// Masks a `List`'s rows: hidden under the toolbar (above the scroll view's top content inset),
    /// then opaque down to `fadeHeight + coveredHeight` above the list's bottom edge, fading out to
    /// transparent over the last `coveredHeight`.
    ///
    /// Under the toolbar the controls sit on a clean band, and the system's top scroll edge effect
    /// still shows its soft tail just below it. The mask is a layer mask on the list's clip view
    /// (the rows), not a SwiftUI `mask` over the whole list: the edge effect is drawn beside the clip
    /// view, and masking the list loses it, leaving a hard cut.
    func sidebarRowFade(fadeHeight: CGFloat, coveredHeight: CGFloat) -> some View {
        background(SidebarRowFadeInstaller(fadeHeight: fadeHeight, coveredHeight: coveredHeight))
    }
}

private struct SidebarRowFadeInstaller: NSViewRepresentable {
    let fadeHeight: CGFloat
    let coveredHeight: CGFloat

    func makeNSView(context: Context) -> Probe { Probe() }

    func updateNSView(_ view: Probe, context: Context) {
        view.fadeHeight = fadeHeight
        view.coveredHeight = coveredHeight
        view.install()
    }

    final class Probe: NSView {
        var fadeHeight: CGFloat = 0
        var coveredHeight: CGFloat = 0
        private weak var clipView: NSClipView?
        private let fade = CAGradientLayer()
        private var observers: [NSObjectProtocol] = []

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            install()
        }

        func install() {
            // After this layout pass, once the list's scroll view beside it exists.
            DispatchQueue.main.async { [weak self] in self?.apply() }
        }

        private func apply() {
            guard let clipView = clipView ?? findScrollView()?.contentView else { return }
            if clipView !== self.clipView {
                attach(to: clipView)
            }
            layoutFade()
        }

        private func attach(to clipView: NSClipView) {
            detach()
            self.clipView = clipView
            clipView.wantsLayer = true
            let clear = NSColor.clear.cgColor
            let black = NSColor.black.cgColor
            fade.colors = [clear, clear, black, black, clear, clear]
            clipView.layer?.mask = fade
            // The mask lives in the clip view's bounds, which move as the list scrolls.
            clipView.postsBoundsChangedNotifications = true
            clipView.postsFrameChangedNotifications = true
            for name in [NSView.boundsDidChangeNotification, NSView.frameDidChangeNotification] {
                observers.append(
                    NotificationCenter.default.addObserver(forName: name, object: clipView, queue: .main) {
                        [weak self] _ in
                        MainActor.assumeIsolated { self?.layoutFade() }
                    }
                )
            }
        }

        private func detach() {
            observers.forEach(NotificationCenter.default.removeObserver)
            observers = []
            if let clipView, clipView.layer?.mask === fade { clipView.layer?.mask = nil }
            clipView = nil
        }

        private func layoutFade() {
            guard let clipView else { return }
            let bounds = clipView.bounds
            guard bounds.height > 0 else { return }
            // The toolbar's lower edge: the top content inset the scroll view keeps rows clear of.
            let toolbarHeight = (clipView.superview as? NSScrollView)?.contentInsets.top ?? clipView.contentInsets.top
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            fade.frame = bounds
            // Locations run from the top of the visible rows; a flipped clip view's layer has y
            // growing downward, so its gradient runs top to bottom, otherwise bottom to top.
            let clearStart = max(0, min(1, (bounds.height - coveredHeight) / bounds.height))
            let fadeStart = max(0, min(clearStart, (bounds.height - coveredHeight - fadeHeight) / bounds.height))
            let shownStart = max(0, min(fadeStart, toolbarHeight / bounds.height))
            fade.locations = [0, shownStart, shownStart, fadeStart, clearStart, 1].map { NSNumber(value: Double($0)) }
            fade.startPoint = CGPoint(x: 0.5, y: clipView.isFlipped ? 0 : 1)
            fade.endPoint = CGPoint(x: 0.5, y: clipView.isFlipped ? 1 : 0)
            CATransaction.commit()
        }

        /// The scroll view whose frame holds this view's centre, searched from the nearest ancestor
        /// out (a background sits beside a list's scroll view, not inside it).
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

        override func removeFromSuperview() {
            detach()
            super.removeFromSuperview()
        }

        deinit {
            observers.forEach(NotificationCenter.default.removeObserver)
        }
    }
}

#Preview("Sidebar row fade") {
    List(0..<40, id: \.self) { Text("Row \($0)") }
        .listStyle(.sidebar)
        .sidebarRowFade(fadeHeight: 24, coveredHeight: 56)
        .frame(width: 300, height: 400)
}
