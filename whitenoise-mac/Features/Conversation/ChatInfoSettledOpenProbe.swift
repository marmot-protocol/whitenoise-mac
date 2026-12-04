//
//  ChatInfoSettledOpenProbe.swift
//  whitenoise-mac
//
//  Tells the conversation when Chat Info has finished sliding in, so the toolbar's ✕ that closes
//  it appears with the pane in place rather than ahead of it (M-148). The inspector lays its
//  content out at full width from the first frame and its split view reveals it, so the content's
//  own size says nothing; what changes is how much of it the pane shows. The probe sits behind the
//  content and watches that.
//

import AppKit
import SwiftUI

struct ChatInfoSettledOpenProbe: NSViewRepresentable {
    /// Called once each time the pane is fully revealed.
    let onSettledOpen: () -> Void

    func makeNSView(context: Context) -> ProbeView {
        let view = ProbeView()
        view.onSettledOpen = onSettledOpen
        return view
    }

    func updateNSView(_ view: ProbeView, context: Context) {
        view.onSettledOpen = onSettledOpen
        view.evaluate()
    }

    final class ProbeView: NSView {
        var onSettledOpen: (() -> Void)?
        private var observers: [NSObjectProtocol] = []
        /// The inspector's pane: the enclosing split view's arranged subview holding the probe.
        private weak var pane: NSView?
        private var didReport = false

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            observers.forEach(NotificationCenter.default.removeObserver)
            observers = []
            didReport = false
            guard window != nil else { return }
            var child: NSView = self
            while let parent = child.superview {
                if let split = parent as? NSSplitView {
                    pane = child
                    child.postsFrameChangedNotifications = true
                    let center = NotificationCenter.default
                    for (name, object) in [
                        (NSSplitView.didResizeSubviewsNotification, split as NSView),
                        (NSView.frameDidChangeNotification, child),
                    ] {
                        observers.append(
                            center.addObserver(forName: name, object: object, queue: .main) { [weak self] _ in
                                MainActor.assumeIsolated { self?.evaluate() }
                            })
                    }
                    break
                }
                child = parent
            }
            evaluate()
        }

        override func setFrameSize(_ newSize: NSSize) {
            super.setFrameSize(newSize)
            evaluate()
        }

        /// Reports once the whole content is on screen: inside the pane and the window, and drawn
        /// there, since the pane's layer lags its frame by a frame while it slides. Once it is
        /// partly hidden again (the pane closing while still mounted), the next reveal reports anew.
        func evaluate() {
            guard let window, let pane, let contentView = window.contentView, bounds.width > 0 else { return }
            // Before its first layout the pane sits at the split's leading edge; Chat Info trails.
            guard pane.frame.minX > 0 else { return }
            let shown = convert(bounds, to: nil)
                .intersection(pane.convert(pane.bounds, to: nil))
                .intersection(contentView.convert(contentView.bounds, to: nil))
            guard shown.width >= bounds.width - 1 else {
                didReport = false
                return
            }
            if let layer = pane.layer, let drawn = layer.presentation()?.frame.width,
                drawn < bounds.width - 1, drawn != layer.frame.width
            {
                // The last frame change has landed but not yet been drawn: look again next frame.
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.0 / 60) { [weak self] in self?.evaluate() }
                return
            }
            guard !didReport else { return }
            didReport = true
            // Not inside the layout pass that revealed it.
            DispatchQueue.main.async { [weak self] in self?.onSettledOpen?() }
        }
    }
}

#Preview {
    // Outside an inspector there is no pane to watch: it draws nothing and reports nothing.
    ChatInfoSettledOpenProbe(onSettledOpen: {})
        .frame(width: 200, height: 40)
}
