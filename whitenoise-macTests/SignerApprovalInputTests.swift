import AppKit
import SwiftUI
import Testing

@testable import whitenoise_mac

@Suite(.serialized) @MainActor struct SignerApprovalInputTests {
    enum Input: CaseIterable {
        case returnKey, click
    }

    private let attempts = 10

    /// Continue and Approve occupy the same action column. A repeat arriving on the new step
    /// must not grant consent. Send fresh input by the same route to rule out a missed button.
    @Test(arguments: Input.allCases)
    func signerApprovalRequiresFreshInput(_ input: Input) async throws {
        let runtime = FakeMarmotRuntime(accounts: [])
        let pasteboard = NSPasteboard(name: NSPasteboard.Name("signer-input-\(UUID().uuidString)"))
        defer { pasteboard.releaseGlobally() }
        let scrubber = RemoteSignerClipboardScrubber(pasteboard: SystemRemoteSignerPasteboard(pasteboard: pasteboard))
        let model = RemoteSignerSignInModel(clipboardScrubber: scrubber)
        model.bunkerLink =
            "bunker://\(String(repeating: "a", count: 64))?relay=wss%3A%2F%2Frelay.example.com&secret=test"
        var approvals = 0
        let pane = RemoteSignerFlowPane(
            model: model, titleKey: "Sign In", showsWelcomeHero: true, isExternalBusy: false,
            runtimeProvider: { runtime }, onExitFlow: {}, onApproveAndConnect: { approvals += 1 })
        let host = HostedViewWindow(
            pane.environment(\.locale, Locale(identifier: "en")),
            size: CGSize(width: OnboardingLayout.cardWidth, height: OnboardingLayout.cardHeight))
        defer { host.close() }

        try #require(await host.steadyDrawing() != nil)
        // A drawing can look steady before the button takes input, so the first press can miss it.
        // Pressing again is safe: Continue ignores input while it works, and the step is checked
        // right before each press.
        var reviewing = false
        for _ in 0..<attempts where !reviewing {
            try send(input, repeating: false, in: host.window)
            reviewing = await host.settle(timeout: .milliseconds(500)) {
                if case .reviewPermissions = model.step { return true }
                return false
            }
        }
        try #require(reviewing)
        try #require(await host.steadyDrawing() != nil)
        // Fresh input follows each repeat at the same spot. If it misses, the repeat may have missed
        // too, so try the pair again.
        for _ in 0..<attempts where approvals == 0 {
            try send(input, repeating: true, in: host.window)
            let approvedEarly = await host.settle(timeout: .milliseconds(300)) { approvals != 0 }
            try #require(!approvedEarly)
            try send(input, repeating: false, in: host.window)
            _ = await host.settle(timeout: .milliseconds(500)) { approvals != 0 }
        }
        #expect(approvals == 1)
    }

    private func send(_ input: Input, repeating: Bool, in window: NSWindow) throws {
        let time = ProcessInfo.processInfo.systemUptime
        switch input {
        case .returnKey:
            let key = try #require(
                NSEvent.keyEvent(
                    with: .keyDown, location: .zero, modifierFlags: [], timestamp: time,
                    windowNumber: window.windowNumber, context: nil, characters: "\r",
                    charactersIgnoringModifiers: "\r", isARepeat: repeating, keyCode: 36))
            // The borderless host cannot become key. Route its queued Return to its
            // own shortcuts while AppKit still has that event as the current one.
            try dispatch(key, matching: .keyDown) { event in
                _ = window.performKeyEquivalent(with: event)
            }
        case .click:
            // Both steps have one bottom action. Glass buttons need not have an NSButton
            // backing view. Click the same spot in the footer, measured from the bottom.
            let content = try #require(window.contentView)
            let point = CGPoint(x: content.bounds.midX, y: OnboardingLayout.cardBottomInset + 16)
            func mouse(_ type: NSEvent.EventType) throws -> NSEvent {
                try #require(
                    NSEvent.mouseEvent(
                        with: type, location: point, modifierFlags: [], timestamp: time,
                        windowNumber: window.windowNumber, context: nil, eventNumber: repeating ? 2 : 1,
                        clickCount: repeating ? 2 : 1, pressure: 1))
            }
            // AppKit tracks native buttons against the physical pointer, which cannot
            // be in our offscreen window. As in HostedViewWindow.click, activate the
            // hit-tested button on release. SwiftUI handles both events itself.
            let button = try nativeButton(at: point, in: content)
            for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                try dispatch(mouse(type), matching: type == .leftMouseDown ? .leftMouseDown : .leftMouseUp) { event in
                    if let button {
                        if event.type == .leftMouseUp && button.isEnabled { button.performClick(nil) }
                    } else {
                        window.sendEvent(event)
                    }
                }
            }
        }
    }

    private func nativeButton(at point: CGPoint, in content: NSView) throws -> NSButton? {
        var hit = content.hitTest(content.superview?.convert(point, from: nil) ?? point)
        while let view = hit {
            if let button = view as? NSButton { return button }
            if NSStringFromClass(type(of: view)).contains("HostingView") { break }
            // Do not enter synchronous mouse tracking if a field replaces the footer.
            try #require(!(view is NSControl || view is NSText))
            hit = view.superview
        }
        return nil
    }

    private func dispatch(
        _ event: NSEvent, matching mask: NSEvent.EventTypeMask, route: @escaping @MainActor (NSEvent) -> Void
    ) throws {
        NSApp.postEvent(event, atStart: true)
        let next = try #require(NSApp.nextEvent(matching: mask, until: .distantPast, inMode: .default, dequeue: true))
        try #require(next.windowNumber == event.windowNumber)
        let monitor = try #require(
            NSEvent.addLocalMonitorForEvents(matching: mask) { received in
                guard received === next else { return received }
                MainActor.assumeIsolated { route(received) }
                return nil
            })
        defer { NSEvent.removeMonitor(monitor) }
        NSApp.sendEvent(next)
    }
}
