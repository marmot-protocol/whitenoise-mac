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
    var opener: ComposerControlAnchor? = nil
    /// A key press. Return true to consume it.
    var onKeyDown: (NSEvent) -> Bool = { _ in false }

    func makeNSView(context: Context) -> MonitorView {
        let view = MonitorView()
        view.opener = opener
        view.onOutsideClick = onOutsideClick
        view.onKeyDown = onKeyDown
        return view
    }

    func updateNSView(_ view: MonitorView, context: Context) {
        view.opener = opener
        view.onOutsideClick = onOutsideClick
        view.onKeyDown = onKeyDown
    }

    static func dismantleNSView(_ view: MonitorView, coordinator: ()) {
        view.stopMonitoring()
    }

    final class MonitorView: NSView {
        var onOutsideClick: () -> Void = {}
        var onKeyDown: (NSEvent) -> Bool = { _ in false }
        var opener: ComposerControlAnchor?
        private var monitor: Any?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            stopMonitoring()
            guard let window else { return }
            NotificationCenter.default.addObserver(
                self, selector: #selector(windowResignedKey), name: NSWindow.didResignKeyNotification, object: window)
            monitor = NSEvent.addLocalMonitorForEvents(
                matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown, .keyDown]
            ) { [weak self] event in
                guard let self, let window = self.window, event.window === window else { return event }
                if event.type == .keyDown {
                    return self.onKeyDown(event) ? nil : event
                }
                let point = self.convert(event.locationInWindow, from: nil)
                if !self.bounds.contains(point), self.opener?.contains(event) != true {
                    // Let the clicked control handle its event before dismissing the panel.
                    DispatchQueue.main.async { self.onOutsideClick() }
                }
                return event
            }
        }

        @objc private func windowResignedKey() {
            onOutsideClick()
        }

        func stopMonitoring() {
            NotificationCenter.default.removeObserver(self, name: NSWindow.didResignKeyNotification, object: nil)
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
struct ComposerGlassPanel: ViewModifier {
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

extension EnvironmentValues {
    @Entry var isInComposerPanel = false
}

/// A floating composer surface in a window of its own, over the conversation, in AppKit's glass:
/// the material of the Chat Info Custom… panel and the system's menus. SwiftUI's glass,
/// drawn inside the conversation, bends whatever lies right under its rim, so the transcript's dark
/// bubbles showed as jagged dark lines along the panel's edge; a window's glass blends with what
/// is behind the window instead. Before macOS 26, the menu material.
///
/// Put it where the surface's bottom trailing corner goes, at zero size. The window opens while
/// `isPresented`, takes key so the surface's own field types, closes on a click outside it (the
/// click still lands) or when the conversation's window stops being key, and hands key back to the
/// conversation's window when it closes, so the composer types on.
struct ComposerGlassWindow<Content: View>: NSViewRepresentable {
    let isPresented: Bool
    /// A near-opaque page of the window's background under the content, inside the glass, for a
    /// dense surface (the emoji grid): dark bubbles behind it would otherwise show through as bands
    /// between the rows. The glass keeps its rim and shadow around it.
    var pageOpacity: Double = 0
    var opener: ComposerControlAnchor? = nil
    let onOutsideClick: () -> Void
    @ViewBuilder let content: () -> Content

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> AnchorView {
        let view = AnchorView()
        view.coordinator = context.coordinator
        return view
    }

    func updateNSView(_ view: AnchorView, context: Context) {
        let coordinator = context.coordinator
        coordinator.opener = opener
        coordinator.onOutsideClick = onOutsideClick
        if isPresented {
            let shape = RoundedRectangle(cornerRadius: ComposerGlassPanel.cornerRadius, style: .continuous)
            coordinator.show(
                AnyView(
                    content()
                        .background(Color(nsColor: .windowBackgroundColor).opacity(pageOpacity), in: shape)
                        .clipShape(shape)
                        .environment(\.isInComposerPanel, true)
                        .environment(\.self, context.environment)
                ),
                from: view
            )
        } else {
            coordinator.close()
        }
    }

    static func dismantleNSView(_ view: AnchorView, coordinator: Coordinator) {
        coordinator.close()
    }

    final class AnchorView: NSView {
        weak var coordinator: Coordinator?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if window == nil { coordinator?.close() }
        }

        override func layout() {
            super.layout()
            coordinator?.reposition()
        }

        // The field growing or shrinking moves the anchor up or down.
        override func setFrameOrigin(_ newOrigin: NSPoint) {
            super.setFrameOrigin(newOrigin)
            coordinator?.reposition()
        }

        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }

    @MainActor
    final class Coordinator {
        var onOutsideClick: () -> Void = {}
        var opener: ComposerControlAnchor?
        private var panel: NSPanel?
        private var hosting: NSHostingView<AnyView>?
        private weak var anchor: NSView?
        private var monitor: Any?
        private var observers: [NSObjectProtocol] = []

        func show(_ root: AnyView, from anchor: NSView) {
            self.anchor = anchor
            if let hosting {
                hosting.rootView = root
                reposition()
                return
            }
            guard let parent = anchor.window else { return }
            let hosting = NSHostingView(rootView: root)
            hosting.frame = NSRect(origin: .zero, size: hosting.fittingSize)
            hosting.autoresizingMask = [.width, .height]

            let panel = ComposerGlassPanelWindow(contentRect: hosting.frame)
            panel.appearance = parent.effectiveAppearance
            if #available(macOS 26.0, *) {
                let glass = NSGlassEffectView(frame: hosting.frame)
                glass.cornerRadius = ComposerGlassPanel.cornerRadius
                glass.contentView = hosting
                glass.autoresizingMask = [.width, .height]
                // Clipped to the panel's shape: unclipped, the glass left a faint square in the
                // window's corners, which the window's shadow then outlined.
                let container = NSView(frame: hosting.frame)
                container.wantsLayer = true
                container.layer?.cornerRadius = ComposerGlassPanel.cornerRadius
                container.layer?.cornerCurve = .continuous
                container.layer?.masksToBounds = true
                container.addSubview(glass)
                panel.contentView = container
            } else {
                let surface = NSVisualEffectView(frame: hosting.frame)
                surface.material = .menu
                surface.blendingMode = .behindWindow
                surface.state = .active
                surface.maskImage = Self.roundedMask(radius: ComposerGlassPanel.cornerRadius)
                surface.addSubview(hosting)
                panel.contentView = surface
            }
            self.hosting = hosting
            self.panel = panel
            reposition()

            panel.alphaValue = 0
            parent.addChildWindow(panel, ordered: .above)
            panel.makeKey()
            panel.invalidateShadow()
            NSAnimationContext.runAnimationGroup { context in
                context.duration = 0.15
                panel.animator().alphaValue = 1
            } completionHandler: { [weak panel] in
                // Measured again once the glass has drawn, so the shadow follows its rounded
                // corners rather than the window's square frame.
                panel?.invalidateShadow()
            }

            monitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown]) {
                [weak self] event in
                MainActor.assumeIsolated {
                    guard let self, let panel = self.panel, let target = event.window,
                        target !== panel, target.sheetParent !== panel, target.parent !== panel,
                        panel.attachedSheet == nil, target.level.rawValue < NSWindow.Level.popUpMenu.rawValue,
                        self.opener?.contains(event) != true
                    else { return }
                    // Let the clicked control handle its event before dismissing the panel.
                    DispatchQueue.main.async { self.onOutsideClick() }
                }
                return event
            }
            for window in [parent, panel] {
                observers.append(
                    NotificationCenter.default.addObserver(
                        forName: NSWindow.didResignKeyNotification, object: window, queue: .main
                    ) { [weak self, weak panel, weak parent] _ in
                        DispatchQueue.main.async {
                            guard let self, let panel, self.panel === panel, panel.attachedSheet == nil,
                                NSApp.keyWindow !== panel, NSApp.keyWindow !== parent,
                                NSApp.keyWindow?.sheetParent !== panel, NSApp.keyWindow?.parent !== panel
                            else { return }
                            self.onOutsideClick()
                        }
                    })
            }
            observers.append(
                NotificationCenter.default.addObserver(
                    forName: NSWindow.didResizeNotification, object: parent, queue: .main
                ) { [weak self] _ in
                    MainActor.assumeIsolated { self?.reposition() }
                })
        }

        /// Keeps the window's bottom trailing corner on the anchor.
        func reposition() {
            guard let panel, let hosting, let anchor, let parent = anchor.window else { return }
            let size = hosting.fittingSize
            let point = parent.convertPoint(
                toScreen: anchor.convert(NSPoint(x: anchor.bounds.maxX, y: anchor.bounds.maxY), to: nil))
            let bounds = parent.screen.map { parent.frame.intersection($0.visibleFrame) } ?? parent.frame
            guard !bounds.isNull, !bounds.isEmpty else { return }
            let width = min(size.width, bounds.width)
            let height = min(size.height, bounds.height)
            let frame = NSRect(
                x: max(bounds.minX, min(point.x - width, bounds.maxX - width)),
                y: max(bounds.minY, min(point.y, bounds.maxY - height)),
                width: width, height: height
            ).integral
            if panel.frame != frame {
                panel.setFrame(frame, display: true)
                panel.invalidateShadow()
            }
        }

        func close() {
            if let monitor { NSEvent.removeMonitor(monitor) }
            monitor = nil
            for observer in observers { NotificationCenter.default.removeObserver(observer) }
            observers = []
            guard let panel else { return }
            let parent = panel.parent
            let wasKey = panel.isKeyWindow
            self.panel = nil
            hosting = nil
            parent?.removeChildWindow(panel)
            panel.orderOut(nil)
            // The composer types on.
            if wasKey { parent?.makeKey() }
        }

        /// A stretchable rounded rectangle, the window's shape before macOS 26.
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
}

/// A borderless window that can take key, for `ComposerGlassWindow`.
private final class ComposerGlassPanelWindow: NSPanel {
    weak var escapeAction: ComposerPanelEscapeAction.ActionView?

    override func sendEvent(_ event: NSEvent) {
        if event.type == .keyDown, event.keyCode == ComposerSurfaceKey.escape,
            event.modifierFlags.intersection([.command, .control, .option, .shift]).isEmpty,
            (firstResponder as? NSTextView)?.hasMarkedText() != true,
            let escapeAction, escapeAction.window === self
        {
            escapeAction.perform()
        } else {
            super.sendEvent(event)
        }
    }

    init(contentRect: NSRect) {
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

/// A standalone panel hosts the picker inside AppKit glass, outside the conversation's SwiftUI
/// keyboard-shortcut scope. Route Escape to the currently mounted search, list or detail page.
struct ComposerPanelEscapeAction: NSViewRepresentable {
    let action: () -> Void

    final class ActionView: NSView {
        var perform: () -> Void = {}

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            (window as? ComposerGlassPanelWindow)?.escapeAction = self
        }
    }

    func makeNSView(context: Context) -> ActionView { ActionView() }

    func updateNSView(_ view: ActionView, context: Context) {
        view.perform = action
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
