import AppKit
import SwiftUI
import Testing

@testable import whitenoise_mac

@Suite(.serialized) @MainActor struct SignerApprovalInputTests {
    enum Input: CaseIterable {
        case returnKey, click
    }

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
        try send(input, repeating: false, in: host.window)
        try #require(
            await host.settle {
                if case .reviewPermissions = model.step { return true }
                return false
            })
        try #require(await host.steadyDrawing() != nil)
        try send(input, repeating: true, in: host.window)
        let approvedEarly = await host.settle(timeout: .milliseconds(300)) { approvals != 0 }
        #expect(!approvedEarly)
        try send(input, repeating: false, in: host.window)
        #expect(await host.settle { approvals == 1 })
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
            try dispatch(key, matching: .keyDown)
        case .click:
            let content = try #require(window.contentView)
            let button = try #require(primaryButton(in: content))
            let center = button.convert(CGPoint(x: button.bounds.midX, y: button.bounds.midY), to: nil)
            func mouse(_ type: NSEvent.EventType) throws -> NSEvent {
                try #require(
                    NSEvent.mouseEvent(
                        with: type, location: center, modifierFlags: [], timestamp: time,
                        windowNumber: window.windowNumber, context: nil, eventNumber: repeating ? 2 : 1,
                        clickCount: repeating ? 2 : 1, pressure: 1))
            }
            let down = try mouse(.leftMouseDown)
            let up = try mouse(.leftMouseUp)
            // A native button can consume the release synchronously while tracking the press.
            NSApp.postEvent(up, atStart: true)
            try dispatch(down, matching: .leftMouseDown)
            let next = NSApp.nextEvent(matching: .leftMouseUp, until: .distantPast, inMode: .default, dequeue: false)
            if next?.windowNumber == window.windowNumber, next?.eventNumber == up.eventNumber,
                let release = NSApp.nextEvent(
                    matching: .leftMouseUp, until: .distantPast, inMode: .default, dequeue: true)
            {
                NSApp.sendEvent(release)
            }
        }
    }

    private func primaryButton(in view: NSView) -> NSButton? {
        if let button = view as? NSButton, button.bounds.width > OnboardingLayout.actionWidth / 2 {
            return button
        }
        return view.subviews.lazy.compactMap { primaryButton(in: $0) }.first
    }

    private func dispatch(_ event: NSEvent, matching mask: NSEvent.EventTypeMask) throws {
        NSApp.postEvent(event, atStart: true)
        let next = try #require(NSApp.nextEvent(matching: mask, until: .distantPast, inMode: .default, dequeue: true))
        try #require(next.windowNumber == event.windowNumber)
        NSApp.sendEvent(next)
    }
}
