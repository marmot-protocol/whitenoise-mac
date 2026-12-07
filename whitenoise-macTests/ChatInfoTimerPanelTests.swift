import AppKit
import SwiftUI
import Testing

@testable import whitenoise_mac

@MainActor
@Suite(.serialized)
struct ChatInfoTimerPanelTests {
    @Test func choosingAShorterRangeClampsTheAmountAndCommitsTheDisplayedTimer() async throws {
        let host = HostedViewWindow(Text("Owner"), size: CGSize(width: 500, height: 400))
        let panel = ChatInfoFloatingPanel()
        defer {
            panel.close()
            host.close()
        }

        var committed: [UInt64] = []
        panel.open(below: host.window.contentView, locale: Locale(identifier: "en_US")) {
            DisappearingCustomDurationPanel(currentSeconds: 23 * 3_600, onCancel: panel.close) { seconds in
                committed.append(seconds)
                panel.close()
            }
        }
        let child = try #require(host.window.childWindows?.first)
        let root = try #require(child.contentView)
        #expect(await host.settle { popups(in: root).count == 2 })
        let controls = popups(in: root)
        let amount = try #require(controls.first { $0.titleOfSelectedItem == "23" })
        let unit = try #require(controls.first { $0 !== amount })
        #expect(unit.titleOfSelectedItem == L10n.string("Hours"))

        unit.selectItem(withTitle: L10n.string("Weeks"))
        #expect(unit.sendAction(unit.action, to: unit.target))
        #expect(await host.settle { amount.itemTitles == ["1", "2", "3", "4"] && amount.titleOfSelectedItem == "4" })
        #expect(committed.isEmpty)
        let enter = try #require(keyEvent("\r", code: 36, window: child))
        #expect(child.performKeyEquivalent(with: enter))
        #expect(await host.settle { committed == [28 * 86_400] })
        #expect(!panel.isOpen)
    }

    @Test func cancellingOrClosingTheOwnerDiscardsTheCustomTimer() async throws {
        let host = HostedViewWindow(Text("Owner"), size: CGSize(width: 500, height: 400))
        let panel = ChatInfoFloatingPanel()
        defer {
            panel.close()
            if host.window.isVisible { host.close() }
        }
        var committed: [UInt64] = []
        var cancels = 0
        func openEditor() {
            panel.open(below: host.window.contentView, locale: Locale(identifier: "en_US")) {
                DisappearingCustomDurationPanel(currentSeconds: 2 * 604_800) {
                    cancels += 1
                    panel.close()
                } onSet: {
                    committed.append($0)
                }
            }
        }

        openEditor()
        let child = try #require(host.window.childWindows?.first)
        let escape = try #require(keyEvent("\u{1b}", code: 53, window: child))
        #expect(child.performKeyEquivalent(with: escape))
        #expect(await host.settle { cancels == 1 && !panel.isOpen })
        openEditor()
        #expect(panel.isOpen)
        host.close()
        #expect(!panel.isOpen)
        #expect(committed.isEmpty)
        #expect(cancels == 1)
    }

    private func popups(in view: NSView) -> [NSPopUpButton] {
        if let popup = view as? NSPopUpButton { return [popup] }
        return view.subviews.flatMap { popups(in: $0) }
    }

    private func keyEvent(_ characters: String, code: UInt16, window: NSWindow) -> NSEvent? {
        NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: window.windowNumber, context: nil, characters: characters,
            charactersIgnoringModifiers: characters, isARepeat: false, keyCode: code)
    }
}
