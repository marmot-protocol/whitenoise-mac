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
    private var dragStart: (mouse: NSPoint, origin: NSPoint)?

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
        dragStart = nil
        guard let window, !window.styleMask.contains(.fullScreen) else { return }
        if event.clickCount == 2 {
            Self.performTitleBarDoubleClick(in: window)
        } else if window.isMovable {
            dragStart = (NSEvent.mouseLocation, window.frame.origin)
        }
    }

    /// The toolbar has already passed on this click, so `performDrag(with:)` cannot start a
    /// window-server drag. Let AppKit deliver each drag event through its regular event loop.
    override func mouseDragged(with event: NSEvent) {
        guard let dragStart, let window, window.isMovable, !window.styleMask.contains(.fullScreen) else { return }
        let mouse = NSEvent.mouseLocation
        window.setFrameOrigin(
            NSPoint(
                x: dragStart.origin.x + mouse.x - dragStart.mouse.x,
                y: dragStart.origin.y + mouse.y - dragStart.mouse.y))
    }

    override func mouseUp(with event: NSEvent) {
        defer { dragStart = nil }
        guard let dragStart, let window, window.isMovable, !window.styleMask.contains(.fullScreen),
            window.frame.origin != dragStart.origin
        else { return }
        // Let a drag cross display edges freely. On release keep the toolbar reachable, including
        // when the window is taller than the destination display.
        let mouse = NSEvent.mouseLocation
        let top = NSPoint(x: mouse.x, y: window.frame.maxY - 1)
        let screens = NSScreen.screens
        let screen =
            screens.first { $0.frame.contains(top) }
            ?? screens.first { NSMouseInRect(mouse, $0.frame, false) } ?? window.screen
        if let screen, window.frame.maxY > screen.visibleFrame.maxY {
            window.setFrameTopLeftPoint(NSPoint(x: window.frame.minX, y: screen.visibleFrame.maxY))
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
