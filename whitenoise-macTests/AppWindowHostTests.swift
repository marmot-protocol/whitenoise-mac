import AppKit
import Testing

/// Requires the SwiftUI app host. The headless test-fast runner uses its own entry point.
@MainActor
struct AppWindowHostTests {
    @Test func unitTestHostKeepsWindowsOffTheDesktop() {
        #expect(NSApplication.shared.activationPolicy() == .accessory)
        let screens = NSScreen.screens.map(\.frame)
        let visible = NSApplication.shared.windows.filter { window in
            // Ordered sheets can overlap a display. They must neither draw nor intercept the pointer.
            window.isVisible && (window.alphaValue > 0 || !window.ignoresMouseEvents)
                && screens.contains { $0.intersects(window.frame) }
        }.map { "\(type(of: $0)) at \($0.frame)" }
        #expect(visible.isEmpty)
    }
}
