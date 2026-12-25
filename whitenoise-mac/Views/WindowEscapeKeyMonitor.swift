import AppKit
import SwiftUI

/// Captures bare Escape on its own window while `isActive` is true, yielding to sheets, modal
/// windows, open in-window transient menus (Profile Switcher, Filter menu), and active IME
/// composition.
struct WindowEscapeKeyMonitor: NSViewRepresentable {
    let isActive: Bool
    let onEscape: () -> Void

    /// Active in-window transient Escape owners (such as the Profile Switcher or non-key Filter
    /// menu) keyed by window ID so this monitor deterministically yields regardless of AppKit's
    /// local-monitor dispatch order.
    @MainActor private static var transientOverlays: [ObjectIdentifier: Set<UUID>] = [:]

    @MainActor
    static func registerTransientOverlay(in window: NSWindow) -> UUID {
        let token = UUID()
        transientOverlays[ObjectIdentifier(window), default: []].insert(token)
        return token
    }

    @MainActor
    static func unregisterTransientOverlay(_ token: UUID?, in window: NSWindow?) {
        guard let token else { return }
        if let window {
            let key = ObjectIdentifier(window)
            transientOverlays[key]?.remove(token)
            if transientOverlays[key]?.isEmpty == true { transientOverlays.removeValue(forKey: key) }
            return
        }
        for key in Array(transientOverlays.keys) {
            transientOverlays[key]?.remove(token)
            if transientOverlays[key]?.isEmpty == true { transientOverlays.removeValue(forKey: key) }
        }
    }

    @MainActor
    static func hasTransientOverlay(in window: NSWindow) -> Bool {
        transientOverlays[ObjectIdentifier(window)]?.isEmpty == false
    }

    final class MonitorView: NSView {
        var isActive = false
        var onEscape: () -> Void = {}
        private var monitor: Any?

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        isolated deinit { stopMonitoring() }

        override func viewWillMove(toWindow newWindow: NSWindow?) {
            if window !== newWindow { stopMonitoring() }
            super.viewWillMove(toWindow: newWindow)
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            syncMonitor()
        }

        func syncMonitor() {
            guard isActive, window != nil else {
                stopMonitoring()
                return
            }
            guard monitor == nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
                guard let self else { return event }
                let handled = MainActor.assumeIsolated { self.handle(event) }
                return handled ? nil : event
            }
        }

        func stopMonitoring() {
            if let monitor { NSEvent.removeMonitor(monitor) }
            monitor = nil
        }

        /// Returns `true` when Escape was handled and consumed.
        func handle(_ event: NSEvent) -> Bool {
            guard isActive, let window, event.window === window,
                window.attachedSheet == nil, NSApp.modalWindow == nil,
                !WindowEscapeKeyMonitor.hasTransientOverlay(in: window),
                event.type == .keyDown, event.keyCode == ComposerSurfaceKey.escape,
                event.modifierFlags.intersection([.command, .option, .control, .shift]).isEmpty,
                (window.firstResponder as? NSTextView)?.hasMarkedText() != true
            else { return false }
            onEscape()
            return true
        }
    }

    func makeNSView(context: Context) -> MonitorView {
        let view = MonitorView()
        view.isActive = isActive
        view.onEscape = onEscape
        return view
    }

    func updateNSView(_ view: MonitorView, context: Context) {
        view.isActive = isActive
        view.onEscape = onEscape
        view.syncMonitor()
    }

    static func dismantleNSView(_ view: MonitorView, coordinator: ()) {
        view.stopMonitoring()
    }
}
