//
//  NoDefaultConfirmationTests.swift
//  whitenoise-macTests
//
//  The no-default destructive confirmation (`noDefaultConfirmation(item:)`): its real `NSAlert`
//  sheet must start keyboard focus on Cancel, never on an action.
//

import AppKit
import SwiftUI
import Testing

@testable import whitenoise_mac

@MainActor
struct NoDefaultConfirmationTests {
    private struct Host: View {
        @State var pending: String? = "Theo"

        var body: some View {
            Color.clear
                .noDefaultConfirmation(item: $pending) { _ in
                    NoDefaultConfirmationContent(
                        title: "Block This User?",
                        message: "You won't see their messages.",
                        choices: [
                            .init(title: "Block and Report") {},
                            .init(title: "Block User") {},
                        ],
                        cancelTitle: "Cancel"
                    )
                }
        }
    }

    private func buttons(in view: NSView) -> [NSButton] {
        let own = (view as? NSButton).map { [$0] } ?? []
        return own + view.subviews.flatMap { buttons(in: $0) }
    }

    @Test func alertStartsKeyboardFocusOnCancel() async throws {
        let host = HostedViewWindow(Host(), size: CGSize(width: 520, height: 360))
        defer {
            if let sheet = host.window.attachedSheet {
                host.window.endSheet(sheet, returnCode: .cancel)
            }
            host.close()
        }

        try #require(await host.settle { host.window.attachedSheet != nil })
        let sheet = try #require(host.window.attachedSheet)
        let content = try #require(sheet.contentView)
        let all = buttons(in: content)
        let cancel = try #require(all.first { $0.title == "Cancel" })
        let actions = all.filter { ["Block and Report", "Block User"].contains($0.title) }
        #expect(actions.count == 2)
        // Neither action answers Return; only Cancel has a key equivalent, and it is Escape.
        #expect(actions.allSatisfy { $0.keyEquivalent.isEmpty })
        #expect(cancel.keyEquivalent == "\u{1b}")

        // Past the turn on which AppKit could still move the sheet's focus.
        _ = await host.settle { sheet.firstResponder === cancel }
        #expect(sheet.initialFirstResponder === cancel)
        #expect(sheet.firstResponder === cancel)
        #expect(!actions.contains { sheet.firstResponder === $0 })
    }

    /// A question that belongs to no window keeps the rules, and only its own button runs the action.
    @Test func alertWithoutAWindowRunsTheActionOnlyForItsButton() {
        func runsAction(answering button: Int) -> Bool {
            var ran = false
            NoDefaultConfirmationContent(
                title: "Quit with Unsent Messages?", message: "", choices: [.init(title: "Quit") { ran = true }],
                cancelTitle: "Cancel"
            )
            .runModal { alert in
                #expect(alert.buttons.map(\.title) == ["Quit", "Cancel"])
                #expect(alert.buttons.map(\.keyEquivalent) == ["", "\u{1b}"])
                return .init(NSApplication.ModalResponse.alertFirstButtonReturn.rawValue + button)
            }
            return ran
        }

        #expect(runsAction(answering: 0))
        #expect(!runsAction(answering: 1))
    }
}
