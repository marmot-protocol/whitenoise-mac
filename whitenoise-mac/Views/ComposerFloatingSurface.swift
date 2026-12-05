//
//  ComposerFloatingSurface.swift
//  whitenoise-mac
//
//  The pieces the composer's floating surfaces share: the `+` menu's panel above its circle
//  and the emoji panel above the field. Both are drawn in the conversation's own view tree, over
//  the transcript, instead of in a popover: a popover always draws a tail, and the owner wants
//  none (M-178).
//

import AppKit
import SwiftUI

/// Watches the window's mouse and key events while a floating surface is open, the way a menu
/// does: a click outside the surface closes it (the click still lands), and keys can be claimed
/// before the field under the surface sees them. Put it in the surface's background, so its own
/// view marks the surface's frame.
struct ComposerSurfaceEventMonitor: NSViewRepresentable {
    /// A click anywhere in the window outside this view's frame.
    let onOutsideClick: () -> Void
    /// A key press. Return true to consume it.
    var onKeyDown: (NSEvent) -> Bool = { _ in false }

    func makeNSView(context: Context) -> MonitorView {
        let view = MonitorView()
        view.onOutsideClick = onOutsideClick
        view.onKeyDown = onKeyDown
        return view
    }

    func updateNSView(_ view: MonitorView, context: Context) {
        view.onOutsideClick = onOutsideClick
        view.onKeyDown = onKeyDown
    }

    static func dismantleNSView(_ view: MonitorView, coordinator: ()) {
        view.stopMonitoring()
    }

    final class MonitorView: NSView {
        var onOutsideClick: () -> Void = {}
        var onKeyDown: (NSEvent) -> Bool = { _ in false }
        private var monitor: Any?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            stopMonitoring()
            guard window != nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(
                matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown, .keyDown]
            ) { [weak self] event in
                guard let self, let window = self.window, event.window === window else { return event }
                if event.type == .keyDown {
                    return self.onKeyDown(event) ? nil : event
                }
                let point = self.convert(event.locationInWindow, from: nil)
                if !self.bounds.contains(point) {
                    // After the event, so a click on the control that opened the surface is not
                    // read as a second open.
                    DispatchQueue.main.async { self.onOutsideClick() }
                }
                return event
            }
        }

        func stopMonitoring() {
            if let monitor {
                NSEvent.removeMonitor(monitor)
            }
            monitor = nil
        }

        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }
}

/// Reports the pointer entering and leaving its frame through an AppKit tracking area. For a
/// region that is an AppKit view (the composer's text view): SwiftUI's `onHover` loses the
/// pointer once it is over the hosted view, and a tracking area reports it whatever is on top.
/// Put it in the region's background, and only behind the AppKit view: over SwiftUI controls it
/// takes their own hover away. It takes no clicks.
struct ComposerHoverTracker: NSViewRepresentable {
    let onHover: (Bool) -> Void

    func makeNSView(context: Context) -> TrackingView {
        let view = TrackingView()
        view.onHover = onHover
        return view
    }

    func updateNSView(_ view: TrackingView, context: Context) {
        view.onHover = onHover
    }

    final class TrackingView: NSView {
        var onHover: (Bool) -> Void = { _ in }
        private var isInside = false

        override func updateTrackingAreas() {
            super.updateTrackingAreas()
            trackingAreas.forEach(removeTrackingArea)
            addTrackingArea(
                NSTrackingArea(
                    rect: .zero,
                    options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
                    owner: self
                )
            )
        }

        override func mouseEntered(with event: NSEvent) { report(true) }
        override func mouseExited(with event: NSEvent) { report(false) }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if window == nil { report(false) }
        }

        private func report(_ inside: Bool) {
            guard inside != isInside else { return }
            isInside = inside
            onHover(inside)
        }

        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }
}

/// The glass every floating composer surface stands in: the `+` menu and the emoji panel (M-191,
/// M-192). Glass on macOS 26, which draws its own edge and shadow; material and a shadow before it.
/// A dense surface (the emoji grid) lays a near-opaque page over the glass, so dark bubbles behind
/// it never show through as bands between the rows, while the glass keeps its edge and shadow.
private struct ComposerGlassPanel: ViewModifier {
    static let cornerRadius: CGFloat = 18
    let pageOpacity: Double

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: Self.cornerRadius, style: .continuous)
        if #available(macOS 26.0, *) {
            content
                .background(Color(nsColor: .windowBackgroundColor).opacity(pageOpacity), in: shape)
                .glassEffect(.regular, in: shape)
        } else {
            content
                .background(.regularMaterial, in: shape)
                .clipShape(shape)
                .shadow(color: .black.opacity(0.18), radius: 16, y: 6)
        }
    }
}

extension View {
    func composerGlassPanel(pageOpacity: Double = 0) -> some View {
        modifier(ComposerGlassPanel(pageOpacity: pageOpacity))
    }
}

/// Key codes the floating surfaces read.
enum ComposerSurfaceKey {
    static let escape: UInt16 = 53
    static let returnKey: UInt16 = 36
    static let enter: UInt16 = 76
    static let upArrow: UInt16 = 126
    static let downArrow: UInt16 = 125
}

extension View {
    /// The quiet circular wash a composer control shows under the pointer, and holds while what
    /// it opened is showing: the emoji picker rail's own highlight (M-181).
    func composerControlHighlight(isHovering: Bool, isActive: Bool) -> some View {
        background(
            Color.primary.opacity(isActive ? 0.12 : isHovering ? 0.07 : 0),
            in: Circle()
        )
    }
}

#Preview("Composer control highlight") {
    HStack(spacing: 8) {
        Image(systemName: "face.smiling")
            .composerInlineControlLabel()
            .composerControlHighlight(isHovering: false, isActive: false)
        Image(systemName: "face.smiling")
            .composerInlineControlLabel()
            .composerControlHighlight(isHovering: true, isActive: false)
        Image(systemName: "face.smiling")
            .composerInlineControlLabel()
            .composerControlHighlight(isHovering: false, isActive: true)
    }
    .padding()
}
