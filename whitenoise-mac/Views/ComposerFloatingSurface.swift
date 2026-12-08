//
//  ComposerFloatingSurface.swift
//  whitenoise-mac
//
//  The pieces the composer's floating surfaces share: the `+` menu's panel above its circle
//  and the emoji panel above the field. Both stand over the transcript instead of in a popover:
//  a popover always draws a tail, and the owner wants none (M-178). A message's reaction pickers
//  and reaction details open in the same glass window (`messageGlassPanel`).
//

import AppKit
import SwiftUI

extension Notification.Name {
    /// The transcript consumed a contextual click in the sending window before other local
    /// event monitors could see it.
    static let messageContextMenuWillOpen = Notification.Name("messageContextMenuWillOpen")
}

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
                self, selector: #selector(dismissSurface), name: NSWindow.didResignKeyNotification, object: window)
            NotificationCenter.default.addObserver(
                self, selector: #selector(dismissSurface), name: .messageContextMenuWillOpen, object: window)
            monitor = NSEvent.addLocalMonitorForEvents(
                matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown, .keyDown]
            ) { [weak self] event in
                guard let self, let window = self.window, event.window === window else { return event }
                if event.type == .keyDown {
                    return self.onKeyDown(event) ? nil : event
                }
                let point = self.convert(event.locationInWindow, from: nil)
                if !self.bounds.contains(point), self.opener?.handles(event) != true {
                    // Let the clicked control handle its event before dismissing the panel.
                    DispatchQueue.main.async { self.onOutsideClick() }
                }
                return event
            }
        }

        @objc private func dismissSurface() {
            onOutsideClick()
        }

        func stopMonitoring() {
            NotificationCenter.default.removeObserver(self, name: NSWindow.didResignKeyNotification, object: nil)
            NotificationCenter.default.removeObserver(self, name: .messageContextMenuWillOpen, object: nil)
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
/// Put it where the surface's bottom trailing corner goes, at zero size, or behind the view it
/// opens beside (`messagePlacement`). The window opens while `isPresented`, takes key so the surface's own
/// field types, asks to close on a click outside it (the click still lands), on Escape
/// the content leaves unhandled, or when the conversation's window stops being key, and hands key
/// back to the conversation's window when it closes, so the composer types on.
struct ComposerGlassWindow<Content: View>: NSViewRepresentable {
    let isPresented: Bool
    /// The composer uses its trailing anchor. Message panels supply an alignment within the transcript.
    var messagePlacement: ComposerGlassPlacement?
    /// A near-opaque page of the window's background under the content, inside the glass, for a
    /// dense surface (the emoji grid): dark bubbles behind it would otherwise show through as bands
    /// between the rows. The glass keeps its rim and shadow around it.
    var pageOpacity: Double = 0
    /// Scrolling anywhere in the conversation's window asks to close it too: a surface opened from
    /// a message, which the scroll carries away.
    var closesOnScroll = false
    /// The window's corner radius. A one-row surface (the quick reactions) passes half its height,
    /// for a true capsule; the window, its glass and its mask all take it.
    var cornerRadius: CGFloat = ComposerGlassPanel.cornerRadius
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
        coordinator.messagePlacement = messagePlacement
        coordinator.closesOnScroll = closesOnScroll
        coordinator.opener = opener
        coordinator.onOutsideClick = onOutsideClick
        if isPresented {
            let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
            coordinator.cornerRadius = cornerRadius
            coordinator.show(
                AnyView(
                    Group {
                        if messagePlacement == nil {
                            content()
                                .background(Color(nsColor: .windowBackgroundColor).opacity(pageOpacity), in: shape)
                                .clipShape(shape)
                        } else {
                            content()
                        }
                    }
                    .environment(\.isInComposerPanel, true)
                    .environment(\.self, context.environment)
                ),
                from: view, pageOpacity: pageOpacity
            )
        } else {
            view.showOnAttach = nil
            coordinator.close()
        }
    }

    static func dismantleNSView(_ view: AnchorView, coordinator: Coordinator) {
        view.showOnAttach = nil
        view.coordinator = nil
        coordinator.close()
    }

    final class AnchorView: NSView {
        weak var coordinator: Coordinator?
        var showOnAttach: (() -> Void)?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if window == nil {
                coordinator?.anchorDetached(self)
            } else if let showOnAttach {
                self.showOnAttach = nil
                showOnAttach()
            }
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
        var messagePlacement: ComposerGlassPlacement?
        var closesOnScroll = false
        var cornerRadius = ComposerGlassPanel.cornerRadius
        private var panel: ComposerGlassPanelWindow?
        private var hosting: ComposerGlassHostingView?
        private weak var anchor: NSView?
        private var monitor: Any?
        private var observers: [NSObjectProtocol] = []

        func show(_ root: AnyView, from anchor: AnchorView, pageOpacity: Double) {
            self.anchor = anchor
            guard let parent = anchor.window else {
                // A message mounts its anchor only while the panel is requested. SwiftUI can
                // update that anchor before AppKit has attached it to the conversation window.
                anchor.showOnAttach = { [weak self, weak anchor] in
                    guard let anchor else { return }
                    self?.show(root, from: anchor, pageOpacity: pageOpacity)
                }
                return
            }
            anchor.showOnAttach = nil
            if let hosting {
                (hosting.enclosingScrollView as? MessagePanelScrollView)?.setChrome(
                    radius: cornerRadius, pageOpacity: pageOpacity)
                hosting.rootView = root
                reposition()
                return
            }
            let hosting = ComposerGlassHostingView(rootView: root)
            hosting.frame = NSRect(origin: .zero, size: hosting.fittingSize)
            // The full picker and reaction rows have fixed-size controls. When a message panel
            // cannot fit their preferred size, keep every control reachable in a native scroll view.
            let contentView: NSView
            if messagePlacement != nil {
                let scroll = MessagePanelScrollView(frame: hosting.frame)
                scroll.setChrome(radius: cornerRadius, pageOpacity: pageOpacity)
                scroll.hasHorizontalScroller = true
                scroll.hasVerticalScroller = true
                scroll.autohidesScrollers = true
                // The viewport moves only as far as its controls, even when a trackpad scrolls
                // a strip that already fits. The emoji grid retains its own scrolling behavior.
                scroll.verticalScrollElasticity = .none
                scroll.horizontalScrollElasticity = .none
                scroll.scrollerStyle = .overlay
                scroll.documentView = hosting
                contentView = scroll
            } else {
                contentView = hosting
            }
            contentView.autoresizingMask = [.width, .height]
            // Content that changes size once open (a list that finishes loading) resizes the window.
            hosting.onIntrinsicSizeChange = { [weak self] in
                DispatchQueue.main.async { self?.reposition() }
            }

            let panel = ComposerGlassPanelWindow(contentRect: hosting.frame)
            panel.appearance = parent.effectiveAppearance
            panel.onCancel = { [weak self] in self?.onOutsideClick() }
            if #available(macOS 26.0, *) {
                let glass = NSGlassEffectView(frame: hosting.frame)
                glass.cornerRadius = cornerRadius
                glass.contentView = contentView
                glass.autoresizingMask = [.width, .height]
                // Clipped to the panel's shape: unclipped, the glass left a faint square in the
                // window's corners, which the window's shadow then outlined.
                let container = NSView(frame: hosting.frame)
                container.wantsLayer = true
                container.layer?.cornerRadius = cornerRadius
                container.layer?.cornerCurve = .continuous
                container.layer?.masksToBounds = true
                container.addSubview(glass)
                panel.contentView = container
            } else {
                let surface = NSVisualEffectView(frame: hosting.frame)
                surface.material = .menu
                surface.blendingMode = .behindWindow
                surface.state = .active
                surface.maskImage = Self.roundedMask(radius: cornerRadius)
                surface.addSubview(contentView)
                panel.contentView = surface
            }
            self.hosting = hosting
            self.panel = panel
            guard positionPanel() else {
                // The transcript can have no readable area during layout. Never order a new
                // panel at its initial screen origin, and dismiss outside the view update.
                DispatchQueue.main.async { [weak self, weak panel] in
                    guard let self, let panel, self.panel === panel else { return }
                    self.onOutsideClick()
                }
                return
            }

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

            var events: NSEvent.EventTypeMask = [.leftMouseDown, .rightMouseDown, .otherMouseDown]
            if closesOnScroll { events.insert(.scrollWheel) }
            monitor = NSEvent.addLocalMonitorForEvents(matching: events) { [weak self] event in
                MainActor.assumeIsolated {
                    guard let self, let panel = self.panel, let target = event.window,
                        !Self.belongsToPanel(target, panel: panel),
                        panel.attachedSheet == nil, target.level.rawValue < NSWindow.Level.popUpMenu.rawValue
                    else { return }
                    if self.opener?.handles(event) == true {
                        if self.messagePlacement != nil, event.type == .leftMouseDown {
                            // Selecting another reaction chip makes the parent key. After its
                            // button acts, restore Escape and keyboard navigation to a surviving panel.
                            DispatchQueue.main.async { [weak self, weak panel] in
                                guard let self, let panel, self.panel === panel, panel.attachedSheet == nil,
                                    let parent = panel.parent, NSApp.keyWindow === parent
                                else { return }
                                panel.makeKey()
                            }
                        }
                        return
                    }
                    // Let the clicked control handle its event before dismissing the panel.
                    DispatchQueue.main.async { [weak self, weak panel] in
                        guard let self, let panel, self.panel === panel, panel.attachedSheet == nil else { return }
                        self.onOutsideClick()
                    }
                }
                return event
            }
            observers.append(
                NotificationCenter.default.addObserver(
                    forName: .messageContextMenuWillOpen, object: parent, queue: .main
                ) { [weak self, weak panel] _ in
                    MainActor.assumeIsolated {
                        guard let self, let panel, self.panel === panel, panel.attachedSheet == nil else { return }
                        self.onOutsideClick()
                    }
                })
            for window in [parent, panel] {
                observers.append(
                    NotificationCenter.default.addObserver(
                        forName: NSWindow.didResignKeyNotification, object: window, queue: .main
                    ) { [weak self, weak panel, weak parent] _ in
                        DispatchQueue.main.async {
                            guard let self, let panel, self.panel === panel, panel.attachedSheet == nil,
                                NSApp.keyWindow !== parent,
                                !Self.belongsToPanel(NSApp.keyWindow, panel: panel)
                            else { return }
                            self.onOutsideClick()
                        }
                    })
            }
            observers.append(
                NotificationCenter.default.addObserver(
                    forName: NSWindow.willCloseNotification, object: parent, queue: .main
                ) { [weak self] _ in
                    MainActor.assumeIsolated { self?.onOutsideClick() }
                })
            observers.append(
                NotificationCenter.default.addObserver(
                    forName: NSApplication.didResignActiveNotification, object: NSApp, queue: .main
                ) { [weak self, weak panel] _ in
                    MainActor.assumeIsolated {
                        guard let self, let panel, self.panel === panel, panel.attachedSheet == nil else { return }
                        self.onOutsideClick()
                    }
                })
            observers.append(
                NotificationCenter.default.addObserver(
                    forName: NSWindow.didResizeNotification, object: parent, queue: .main
                ) { [weak self] _ in
                    MainActor.assumeIsolated { self?.reposition() }
                })
            // A message the surface opened from moves when the transcript scrolls under it; one
            // scrolled out of sight (a jump, a scroller drag) takes the surface with it.
            if let clip = anchor.enclosingScrollView?.contentView {
                observers.append(
                    NotificationCenter.default.addObserver(
                        forName: NSView.boundsDidChangeNotification, object: clip, queue: .main
                    ) { [weak self, weak clip, weak panel] _ in
                        // Scrolling during a transcript update posts this notification inline.
                        DispatchQueue.main.async {
                            guard let self, let panel, self.panel === panel, panel.attachedSheet == nil,
                                let clip, let anchor = self.anchor, anchor.enclosingScrollView?.contentView === clip
                            else { return }
                            if self.closesOnScroll,
                                !clip.documentVisibleRect.intersects(
                                    anchor.convert(anchor.bounds, to: clip.documentView))
                            {
                                self.onOutsideClick()
                            } else {
                                self.reposition()
                            }
                        }
                    })
            }
        }

        /// Sheets and nested pickers belong to the panel that opened them.
        private static func belongsToPanel(_ window: NSWindow?, panel: NSWindow) -> Bool {
            var current = window
            while let child = current {
                if child === panel { return true }
                current = child.sheetParent ?? child.parent
            }
            return false
        }

        /// The transcript's readable area in window coordinates: its scroll view, less the band the
        /// toolbar hides and fades at the top and the footer (composer or selection bar) and its fade
        /// at the bottom, as `TranscriptEdgeFadeContainer` masks them. The scroll view alone when it
        /// is not a transcript's.
        private static func readableRect(of scroll: NSScrollView) -> NSRect {
            let frame = scroll.convert(scroll.bounds, to: nil)
            let top: CGFloat
            let bottom: CGFloat
            if let fade = sequence(first: scroll as NSView, next: { $0.superview })
                .lazy.compactMap({ $0 as? TranscriptEdgeFadeContainer }).first
            {
                top = fade.topHiddenHeight + fade.topRampHeight
                bottom = fade.bottomFadeEnd
            } else if let transcript = scroll as? TranscriptScrollView {
                // On macOS 15 the footer overlays the transcript without a fade container.
                // Its scroll knob already tracks the unobscured band on both edges.
                top = transcript.scrollerInsets.top
                bottom = transcript.scrollerInsets.bottom
            } else {
                return frame
            }
            let height = max(0, frame.height - top - bottom)
            // Window coordinates run upward: the bottom band raises the origin.
            return NSRect(x: frame.minX, y: frame.minY + bottom, width: frame.width, height: height)
        }

        /// Repositions the panel when its anchor moves or its content resizes.
        func reposition() {
            guard let panel, panel.parent != nil, !positionPanel(), closesOnScroll else { return }
            // A resize may collapse the readable area of an already visible message panel.
            // Recheck after layout before dismissing, allowing an attached confirmation to finish.
            DispatchQueue.main.async { [weak self, weak panel] in
                guard let self, let panel, self.panel === panel, panel.attachedSheet == nil,
                    !self.positionPanel()
                else { return }
                self.onOutsideClick()
            }
        }

        private func positionPanel() -> Bool {
            guard let panel, let hosting, let anchor, let parent = anchor.window else { return false }
            let size = hosting.fittingSize
            let anchorRect = anchor.convert(anchor.bounds, to: nil)
            let frame: NSRect
            switch messagePlacement {
            case nil:
                let point = parent.convertPoint(
                    toScreen: anchor.convert(NSPoint(x: anchor.bounds.maxX, y: anchor.bounds.maxY), to: nil))
                let screen = NSScreen.screens.first { $0.frame.contains(point) } ?? parent.screen
                let bounds = screen?.visibleFrame ?? parent.frame
                guard !bounds.isNull, !bounds.isEmpty else { return false }
                let width = min(size.width, bounds.width)
                let height = min(size.height, bounds.height)
                frame =
                    NSRect(
                        x: max(bounds.minX, min(point.x - width, bounds.maxX - width)),
                        y: max(bounds.minY, min(point.y, bounds.maxY - height)),
                        width: width, height: height
                    ).integral
            case .some(let placement):
                // The outermost window's content area, so a surface opened from another one is kept
                // inside the conversation's window rather than inside its opener.
                let root = sequence(first: parent, next: { $0.parent }).reduce(parent) { $1 }
                var bounds = root.convertToScreen(root.contentLayoutRect)
                // A message's surface stays over the transcript it opened from, never over the
                // sidebar beside it (M-200).
                if closesOnScroll, parent === root, let scroll = anchor.enclosingScrollView {
                    bounds = bounds.intersection(parent.convertToScreen(Self.readableRect(of: scroll)))
                }
                if hosting.frame.size != size {
                    hosting.setFrameSize(size)
                }
                frame = placement.clampedFrame(
                    size: size,
                    anchor: parent.convertToScreen(anchorRect),
                    isLeftToRight: anchor.userInterfaceLayoutDirection == .leftToRight,
                    bounds: bounds
                )
            }
            guard !frame.isEmpty else { return false }
            if panel.frame != frame {
                panel.setFrame(frame, display: true)
                panel.invalidateShadow()
            }
            return true
        }

        func anchorDetached(_ view: AnchorView) {
            let dismiss = messagePlacement != nil && panel != nil ? onOutsideClick : nil
            close()
            guard let dismiss else { return }
            // A cell may be retained offscreen without SwiftUI dismantling its anchor. Clear that
            // presentation after layout, unless it was dismantled or another panel replaced it.
            DispatchQueue.main.async { [weak view, self] in
                guard view?.coordinator === self, panel == nil else { return }
                dismiss()
            }
        }

        func close() {
            if let monitor { NSEvent.removeMonitor(monitor) }
            monitor = nil
            for observer in observers { NotificationCenter.default.removeObserver(observer) }
            observers = []
            guard let panel else { return }
            let hadKey = Self.belongsToPanel(NSApp.keyWindow, panel: panel)
            self.panel = nil
            hosting = nil
            // The composer types on.
            AppKitResponderTeardown.closePanel(panel, restoreParentKey: hadKey)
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

/// Where a message’s glass panel stands against its anchor in the transcript.
enum ComposerGlassPlacement: Equatable {
    /// Beside the anchor on `edge`, centred on it vertically, and kept inside the window's content
    /// area: a message's pickers, opening toward the middle of the transcript.
    case beside(HorizontalEdge)
    /// Above the anchor with its `edge` side flush with the anchor's, flipping below when the
    /// readable area above is too short, and kept inside it: a message's quick reactions, held over
    /// the message's open side as Signal holds them.
    ///
    /// `lift` raises the bar over a line drawn above the anchor that it must not cover — the
    /// sender's name over the first message of a run; the flip below ignores it.
    case aboveAligned(HorizontalEdge, lift: CGFloat = 0)
    /// Centred over the anchor, `tightGap` above it, flipping below when the readable area above is
    /// too short: the quick reactions, over the hover strip's React button.
    case aboveCentered

    static let anchorGap: CGFloat = 8
    static let tightGap: CGFloat = 4
    static let windowMargin: CGFloat = 8

    /// The frame, in screen coordinates, of a window of `size` placed against `anchor` and kept
    /// inside `bounds`.
    func clampedFrame(size preferredSize: NSSize, anchor: NSRect, isLeftToRight: Bool, bounds: NSRect) -> NSRect {
        let gap = Self.anchorGap
        let inner = bounds.insetBy(dx: Self.windowMargin, dy: Self.windowMargin)
        guard !inner.isNull, !inner.isEmpty else { return .zero }
        let size = NSSize(
            width: min(preferredSize.width, bounds.width),
            height: min(preferredSize.height, inner.height)
        )
        let x: CGFloat
        let y: CGFloat
        switch self {
        case .beside(let edge):
            let leftward = (edge == .leading) == isLeftToRight
            x = leftward ? anchor.minX - gap - size.width : anchor.maxX + gap
            y = anchor.midY - size.height / 2
        case .aboveCentered:
            x = anchor.midX - size.width / 2
            let above = anchor.maxY + Self.tightGap
            let below = anchor.minY - Self.tightGap - size.height
            y = above + size.height > inner.maxY && below >= inner.minY ? below : above
        case .aboveAligned(let edge, let lift):
            let alignsLeft = (edge == .leading) == isLeftToRight
            x = alignsLeft ? anchor.minX : anchor.maxX - size.width
            let above = anchor.maxY + lift + gap
            let below = anchor.minY - gap - size.height
            if above + size.height <= inner.maxY {
                y = above
            } else if below >= inner.minY {
                y = below
            } else {
                // Neither side has the room (a bubble taller than the view): the roomier side,
                // clamped into view below.
                y = inner.maxY - anchor.maxY >= anchor.minY - inner.minY ? above : below
            }
        }
        // A bar wider than the readable area less its margins (a transcript near its narrowest)
        // gives up the side margins before it leaves the transcript.
        let horizontal = size.width > inner.width ? bounds : inner
        return NSRect(
            x: min(max(x, horizontal.minX), max(horizontal.minX, horizontal.maxX - size.width)),
            y: min(max(y, inner.minY), max(inner.minY, inner.maxY - size.height)),
            width: size.width,
            height: size.height
        ).integral.intersection(bounds)
    }
}

extension View {
    /// Opens `content` beside this view in a tail-less glass window, toward the middle of the
    /// transcript: before a sent message's leading edge, past a received one's trailing edge. For a
    /// message's reaction pickers and reaction details (no popover tail, M-178).
    func messageGlassPanel<Panel: View>(
        isPresented: Bool,
        isOutgoing: Bool,
        isDense: Bool = true,
        opener: ComposerControlAnchor? = nil,
        onClose: @escaping () -> Void,
        @ViewBuilder content: @escaping () -> Panel
    ) -> some View {
        messageGlassPanel(
            isPresented: isPresented, placement: .beside(isOutgoing ? .leading : .trailing), isDense: isDense,
            opener: opener, onClose: onClose, content: content)
    }

    /// Places a message surface against its opener. The hover React strip, full picker and details
    /// have a near-opaque backing page. The press-and-hold strip passes `isDense: false` for clear glass.
    func messageGlassPanel<Panel: View>(
        isPresented: Bool,
        placement: ComposerGlassPlacement,
        isDense: Bool = true,
        cornerRadius: CGFloat = ComposerGlassPanel.cornerRadius,
        opener: ComposerControlAnchor? = nil,
        onClose: @escaping () -> Void,
        @ViewBuilder content: @escaping () -> Panel
    ) -> some View {
        background {
            if isPresented {
                ComposerGlassWindow(
                    isPresented: true,
                    messagePlacement: placement,
                    pageOpacity: isDense ? 0.9 : 0,
                    closesOnScroll: true,
                    cornerRadius: cornerRadius,
                    opener: opener,
                    onOutsideClick: onClose,
                    content: content
                )
            }
        }
    }
}

/// Keeps the message panel’s fill, rounded clip and thin outline on its viewport while a
/// short or narrow transcript lets the document inside it scroll.
private final class MessagePanelScrollView: NSScrollView {
    func setChrome(radius: CGFloat, pageOpacity: Double) {
        wantsLayer = true
        layer?.masksToBounds = true
        layer?.cornerCurve = .continuous
        layer?.cornerRadius = radius
        layer?.borderWidth = 0.5
        updateBorderColor()
        drawsBackground = pageOpacity > 0
        backgroundColor = NSColor.windowBackgroundColor.withAlphaComponent(pageOpacity)
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateBorderColor()
    }

    private func updateBorderColor() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            layer?.borderColor = NSColor.separatorColor.cgColor
        }
    }
}

/// Tells `ComposerGlassWindow` when its content asks for another size.
private final class ComposerGlassHostingView: NSHostingView<AnyView> {
    var onIntrinsicSizeChange: () -> Void = {}

    override func invalidateIntrinsicContentSize() {
        super.invalidateIntrinsicContentSize()
        onIntrinsicSizeChange()
    }
}

/// A borderless window that can take key, for `ComposerGlassWindow`.
private final class ComposerGlassPanelWindow: NSPanel {
    /// Escape that nothing in the content handled.
    var onCancel: () -> Void = {}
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

    override func cancelOperation(_ sender: Any?) { onCancel() }

    // With no control focused, Escape reaches the window as a plain key press.
    override func keyDown(with event: NSEvent) {
        if event.keyCode == ComposerSurfaceKey.escape { onCancel() } else { super.keyDown(with: event) }
    }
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
