//
//  ChatInfoFloatingPanel.swift
//  whitenoise-mac
//
//  A small panel, in the menu's material, that drops from a Chat Info quick action, as its menu does, with no popover
//  tail (M-164). Used for Disappearing's Custom….
//

import AppKit
import SwiftUI

/// Shows one panel at a time under an anchor view. `NSPopover` always draws an arrow and has no
/// public way to hide it, so the panel is a borderless child window placed just below the anchor,
/// wearing the menu material. It becomes key so its default and cancel buttons answer Return and
/// Escape, and closes on a click anywhere outside it or when its window stops being key, as a
/// transient popover would. Not on the panel losing key: its own pop-up buttons' menus take it.
@MainActor
final class ChatInfoFloatingPanel {
    private var panel: NSPanel?
    private var monitor: Any?
    private var observers: [NSObjectProtocol] = []

    var isOpen: Bool { panel != nil }

    isolated deinit { close() }

    /// Opens `content` centred under `anchor`. Does nothing when the anchor isn't in a window.
    func open(below anchor: NSView?, locale: Locale, @ViewBuilder content: () -> some View) {
        close()
        guard let anchor, let parent = anchor.window, parent.attachedSheet == nil, NSApp.modalWindow == nil else {
            return
        }
        let anchorFrame = parent.convertToScreen(anchor.convert(anchor.bounds, to: nil))

        let hosting = NSHostingView(
            rootView: content()
                .environment(\.locale, locale)
                .fixedSize()
        )
        let size = hosting.fittingSize
        let anchorScreen =
            NSScreen.screens.first {
                $0.frame.contains(CGPoint(x: anchorFrame.midX, y: anchorFrame.midY))
            } ?? parent.screen.flatMap { $0.frame.intersects(parent.frame) ? $0 : nil }
        let frame = Self.frame(for: size, at: anchorFrame, visibleFrame: anchorScreen?.visibleFrame)

        let panel = ChatInfoFloatingPanelWindow(contentRect: frame)
        panel.appearance = parent.effectiveAppearance
        // The menu's own material, blended with whatever is behind the window, as the system's
        // menus are. SwiftUI's glass only refracts what is inside its own window, and this window
        // is otherwise empty, so it drew a flat sheet.
        hosting.frame = NSRect(origin: .zero, size: frame.size)
        hosting.autoresizingMask = [.width, .height]
        if #available(macOS 26.0, *) {
            let glass = NSGlassEffectView(frame: hosting.frame)
            glass.cornerRadius = ChatInfoActionMorphMetrics.panelCornerRadius
            glass.contentView = hosting
            panel.contentView = glass
        } else {
            let surface = NSVisualEffectView(frame: hosting.frame)
            surface.material = .menu
            surface.blendingMode = .behindWindow
            surface.state = .active
            surface.maskImage = Self.roundedMask(radius: ChatInfoActionMorphMetrics.panelCornerRadius)
            surface.addSubview(hosting)
            panel.contentView = surface
        }

        parent.addChildWindow(panel, ordered: .above)
        panel.makeKey()
        // The window's shadow follows the mask's rounded corners once it is drawn.
        panel.invalidateShadow()
        self.panel = panel
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown]) {
            [weak self] event in
            MainActor.assumeIsolated {
                guard let self, let panel = self.panel,
                    Self.shouldDismissOnMouseDown(target: event.window, panel: panel)
                else { return }
                // Let the clicked control handle its event before dismissing the panel.
                DispatchQueue.main.async { [weak self, weak panel] in
                    guard let self, let panel, self.panel === panel else { return }
                    self.close()
                }
            }
            return event
        }
        observers.append(
            NotificationCenter.default.addObserver(
                forName: NSWindow.didBecomeKeyNotification, object: nil, queue: .main
            ) { [weak self] notification in
                MainActor.assumeIsolated {
                    guard let self, let panel = self.panel, let window = notification.object as? NSWindow,
                        !Self.isDescendantOrSelf(window, of: panel), window !== panel.parent,
                        window.canBecomeMain || window.isSheet || window.styleMask.contains(.titled)
                    else { return }
                    // A menu tracking the unit or amount is transient and belongs to the editor.
                    self.close()
                }
            })
        for (name, object, restoreKey) in [
            (NSWindow.willBeginSheetNotification, parent as AnyObject, false),
            (NSWindow.willCloseNotification, parent as AnyObject, false),
            (NSApplication.didResignActiveNotification, NSApplication.shared as AnyObject, false),
        ] {
            observers.append(
                NotificationCenter.default.addObserver(forName: name, object: object, queue: .main) { [weak self] _ in
                    MainActor.assumeIsolated { self?.close(restoreParentKey: restoreKey) }
                })
        }
    }

    /// Opens below the control by default. When that space is occupied by the Dock or the screen
    /// edge, prefer the space above, keeping the editor's controls within the usable display.
    static func frame(for size: CGSize, at anchor: CGRect, visibleFrame: CGRect?) -> CGRect {
        let gap = ChatInfoActionMorphMetrics.panelGap
        var frame = CGRect(
            x: anchor.midX - size.width / 2, y: anchor.minY - gap - size.height,
            width: size.width, height: size.height
        ).integral
        guard let visibleFrame else { return frame }
        if frame.minY < visibleFrame.minY { frame.origin.y = anchor.maxY + gap }
        frame.origin.x = max(visibleFrame.minX, min(frame.minX, visibleFrame.maxX - frame.width))
        frame.origin.y = max(visibleFrame.minY, min(frame.minY, visibleFrame.maxY - frame.height))
        return frame
    }

    /// A pop-up menu tracking the unit or amount runs in its own menu-level window and must not
    /// dismiss the panel when the user clicks one of its items.
    static func shouldDismissOnMouseDown(target: NSWindow?, panel: NSWindow) -> Bool {
        guard let target else { return false }
        if isDescendantOrSelf(target, of: panel) { return false }
        return target.level.rawValue < NSWindow.Level.popUpMenu.rawValue
    }

    private static func isDescendantOrSelf(_ candidate: NSWindow, of panel: NSWindow) -> Bool {
        var current: NSWindow? = candidate
        while let window = current {
            if window === panel { return true }
            current = window.sheetParent ?? window.parent
        }
        return false
    }

    func close(restoreParentKey: Bool = true) {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        for observer in observers { NotificationCenter.default.removeObserver(observer) }
        observers = []
        guard let panel else { return }
        let hadKey = restoreParentKey && (panel.isKeyWindow || panel.sheets.contains(where: { $0.isKeyWindow }))
        self.panel = nil
        AppKitResponderTeardown.closePanel(panel, restoreParentKey: hadKey)
    }

    /// A stretchable rounded rectangle, the panel's shape.
    private static func roundedMask(radius: CGFloat) -> NSImage {
        let side = radius * 2 + 1
        let image = NSImage(size: NSSize(width: side, height: side), flipped: false) { rect in
            NSColor.black.setFill()
            NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius).fill()
            return true
        }
        image.capInsets = NSEdgeInsets(top: radius, left: radius, bottom: radius, right: radius)
        image.resizingMode = .stretch
        return image
    }
}

private final class ChatInfoFloatingPanelWindow: NSPanel {
    init(contentRect: CGRect) {
        super.init(contentRect: contentRect, styleMask: [.borderless], backing: .buffered, defer: false)
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        isReleasedWhenClosed = false
        hidesOnDeactivate = true
        collectionBehavior = [.fullScreenAuxiliary, .transient, .ignoresCycle]
    }

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}

/// Hands the AppKit view behind a SwiftUI view to whoever needs its place on screen.
struct ChatInfoPanelAnchor: NSViewRepresentable {
    let box: ChatInfoPanelAnchorBox

    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        box.view = view
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        box.view = nsView
        context.environment.durationPanelAnchor?.view = nsView
    }
}

@MainActor
final class ChatInfoPanelAnchorBox {
    weak var view: NSView?
}

extension EnvironmentValues { @Entry var durationPanelAnchor: ChatInfoPanelAnchorBox? = nil }
