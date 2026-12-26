import AppKit
import SwiftUI

/// A key the sidebar search hands to its results while its field has focus.
enum SidebarSearchKey {
    case up
    case down
    case enter
}

extension EnvironmentValues { @Entry var sidebarSearchKey: SidebarSearchKey? }

extension View {
    /// Routes ↑, ↓ and Return from the sidebar's search field to its message results.
    ///
    /// The field sits in its own row above the list (`SidebarSearchField`), outside it, so
    /// `onKeyPress` on the list never sees a key typed into it. While
    /// `isActive` (the field has focus) a local key-down monitor reads plain ↑ / ↓ / Return in the
    /// window that had focus, and passes each to `handle`; a key `handle` declines goes on to the
    /// field as usual.
    func sidebarSearchKeyRouting(isActive: Bool, handle: @escaping (SidebarSearchKey) -> Bool) -> some View {
        modifier(SidebarSearchKeyRouting(isActive: isActive, handle: handle))
    }
}

private struct SidebarSearchKeyRouting: ViewModifier {
    let isActive: Bool
    let handle: (SidebarSearchKey) -> Bool
    @Environment(\.sidebarSearchKey) private var key
    @State private var router = SidebarSearchKeyRouter()

    func body(content: Content) -> some View {
        // The monitor outlives this evaluation; it reads the latest handler through the router.
        router.handle = handle
        return
            content
            .onChange(of: isActive, initial: true) { _, active in
                if active {
                    router.start(in: NSApp.keyWindow)
                } else {
                    router.stop()
                }
            }
            .onChange(of: key) { _, key in if isActive, let key { _ = handle(key) } }
            .onDisappear { router.stop() }
    }
}

@MainActor
private final class SidebarSearchKeyRouter {
    var handle: ((SidebarSearchKey) -> Bool)?
    private var monitor: Any?
    private weak var window: NSWindow?

    func start(in window: NSWindow?) {
        stop()
        guard let window else { return }
        self.window = window
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            let consumed = MainActor.assumeIsolated {
                guard let self, let key = self.key(for: event) else { return false }
                return self.handle?(key) == true
            }
            return consumed ? nil : event
        }
    }

    func stop() {
        if let monitor {
            NSEvent.removeMonitor(monitor)
        }
        monitor = nil
        window = nil
    }

    /// Plain arrows and Return in the search's own window only: Shift-↓ still selects text, a key
    /// typed in another window is never taken, and while an input method is composing (marked text)
    /// the keys stay with its candidate list.
    private func key(for event: NSEvent) -> SidebarSearchKey? {
        guard event.window === window,
            event.modifierFlags.intersection([.shift, .control, .option, .command]).isEmpty,
            (event.window?.firstResponder as? NSTextView)?.hasMarkedText() != true
        else { return nil }
        switch event.keyCode {
        case 125: return .down
        case 126: return .up
        case 36, 76: return .enter
        default: return nil
        }
    }
}
