import AppKit
import Testing

@MainActor
struct AppWindowHostTests {
    // scripts/test-fast.sh supplies /dev/null in place of Xcode's test configuration.
    @Test(
        .disabled(
            if: ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] == "/dev/null",
            "The direct runner bypasses the SwiftUI app initializer."))
    func unitTestHostKeepsWindowsOffTheDesktop() {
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
