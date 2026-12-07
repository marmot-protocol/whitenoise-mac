import AppKit
import SwiftUI
import Testing

@testable import whitenoise_mac

@MainActor
@Suite(.serialized)
struct ChatListFilterMenuTests {
    @available(macOS 26, *)
    @Test func typeSelectUsesTheMenuLanguageAndCommitsTheChoiceOnce() async throws {
        let host = SidebarToolbarMorphHost()
        let window = toolbar(with: host)
        let menu = ChatListFilterMorphPresenter()
        defer {
            menu.dismissImmediately()
            window.close()
        }
        var choices: [ChatListFilter] = []
        let opened = menu.open(host: host, selection: .invites, locale: Locale(identifier: "fi"), reduceMotion: true) {
            choices.append($0)
        }
        try #require(opened)

        // The Unread filter is "Lukemattomat" in Finnish. The key must be interpreted in the
        // menu's language, and must move only the highlight until the user commits it.
        try sendKey("l", code: 37, to: window)
        #expect(choices.isEmpty)
        try sendKey("\r", code: 36, to: window)
        // Another toolbar action can tear the closing menu down immediately.
        menu.dismissImmediately()

        #expect(choices == [.unread])
        #expect(!host.isHandedOff)
        #expect(window.window.childWindows?.isEmpty != false)
    }

    @available(macOS 26, *)
    @Test func cancellingOrClosingTheWindowDoesNotApplyTheHighlightedFilter() async throws {
        let host = SidebarToolbarMorphHost()
        let window = toolbar(with: host)
        let menu = ChatListFilterMorphPresenter()
        defer {
            menu.dismissImmediately()
            if window.window.isVisible { window.close() }
        }
        var choices: [ChatListFilter] = []
        func open() -> Bool {
            menu.open(host: host, selection: .active, locale: Locale(identifier: "en"), reduceMotion: true) {
                choices.append($0)
            }
        }

        try #require(open())
        try sendKey("\u{F701}", code: 125, to: window)
        try sendKey("\u{1B}", code: 53, to: window)
        let dismissed = await window.settle {
            !host.isHandedOff && window.window.childWindows?.isEmpty != false
        }
        try #require(dismissed)
        #expect(choices.isEmpty)

        try #require(open())
        try #require(host.isHandedOff)
        window.close()
        #expect(!host.isHandedOff)
        #expect(choices.isEmpty)
    }

    private func toolbar(with host: SidebarToolbarMorphHost) -> HostedViewWindow {
        HostedViewWindow(
            HStack {
                SidebarToolbarMorphAnchor(host: host, shape: .capsule).frame(width: 72, height: 32)
                SidebarToolbarMorphAnchor(host: host, shape: .newChat).frame(width: 32, height: 32)
            },
            size: CGSize(width: 250, height: 72)
        )
    }

    private func sendKey(_ characters: String, code: UInt16, to window: HostedViewWindow) throws {
        let event = try #require(
            NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: window.window.windowNumber, context: nil, characters: characters,
                charactersIgnoringModifiers: characters, isARepeat: false, keyCode: code
            )
        )
        NSApp.sendEvent(event)
    }
}
