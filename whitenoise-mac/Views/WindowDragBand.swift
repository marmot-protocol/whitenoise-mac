//
//  WindowDragBand.swift
//  whitenoise-mac
//
//  Lets the window be moved from the empty toolbar space over content that scrolls under the
//  toolbar (the transcript and Chat Info on macOS 26), as it is everywhere else in the toolbar.
//

import AppKit
import SwiftUI

/// Laid over content that runs under the window's toolbar. In a full-size content window a click
/// on empty toolbar space goes to whatever content lies under it, so a table or list there takes
/// the click and the window cannot be moved. The band claims only the toolbar's strip (above the
/// window's content layout rect) and lets every other click through; toolbar items sit above
/// content, so they keep their clicks. In the strip a drag moves the window (by following the pointer) and a double-click
/// does what the person chose for a title bar's double-click, and scrolling reaches the content.
struct WindowDragBand: NSViewRepresentable {
    func makeNSView(context: Context) -> WindowDragBandView { WindowDragBandView() }

    func updateNSView(_ nsView: WindowDragBandView, context: Context) {}
}

final class WindowDragBandView: NSView {
    /// Set while finding the view under the band, so the band does not find itself.
    private var isPassingThrough = false

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        setAccessibilityElement(false)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override var isOpaque: Bool { false }

    override func hitTest(_ point: NSPoint) -> NSView? {
        guard !isPassingThrough, !isHidden, let window, frame.contains(point) else { return nil }
        let pointInWindow = superview?.convert(point, to: nil) ?? point
        // Window coordinates run upward: above the content layout rect is the toolbar.
        return pointInWindow.y > window.contentLayoutRect.maxY ? self : nil
    }

    /// The strip moves an inactive window on the first click, as a title bar does.
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func mouseDown(with event: NSEvent) {
        guard let window else { return }
        if event.clickCount == 2 {
            Self.performTitleBarDoubleClick(in: window)
        } else {
            Self.trackMove(of: window)
        }
    }

    /// Moves the window with the pointer until the button is released. `performDrag(with:)` does
    /// nothing here: the click reaches the band only after the toolbar has passed it on, and the
    /// window server no longer starts a move for it.
    private static func trackMove(of window: NSWindow) {
        let startMouse = NSEvent.mouseLocation
        let startOrigin = window.frame.origin
        while let next = window.nextEvent(matching: [.leftMouseDragged, .leftMouseUp]),
            next.type == .leftMouseDragged
        {
            let mouse = NSEvent.mouseLocation
            var frame = window.frame
            frame.origin = NSPoint(
                x: startOrigin.x + mouse.x - startMouse.x,
                y: startOrigin.y + mouse.y - startMouse.y)
            window.setFrameOrigin(window.constrainFrameRect(frame, to: window.screen).origin)
        }
    }

    override func scrollWheel(with event: NSEvent) {
        guard let contentView = window?.contentView else { return }
        isPassingThrough = true
        defer { isPassingThrough = false }
        let point = contentView.superview?.convert(event.locationInWindow, from: nil) ?? event.locationInWindow
        if let target = contentView.hitTest(point), target !== self {
            target.scrollWheel(with: event)
        }
    }

    /// System Settings › Desktop & Dock › "Double-click a window's title bar to", which AppKit keeps
    /// in the global defaults: minimise, do nothing, or zoom (also used for Fill, which has no
    /// public call).
    private static func performTitleBarDoubleClick(in window: NSWindow) {
        switch UserDefaults.standard.string(forKey: "AppleActionOnDoubleClick") {
        case "Minimize": window.performMiniaturize(nil)
        case "None": break
        default: window.performZoom(nil)
        }
    }
}

#Preview("Window drag band") {
    // Invisible by design: it draws nothing and only claims clicks in a window's toolbar strip.
    Text(verbatim: "Content")
        .frame(width: 240, height: 120)
        .overlay { WindowDragBand() }
}
