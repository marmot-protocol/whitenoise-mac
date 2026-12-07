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
        // The toolbar becomes usable before the previous panel finishes fading away. Another
        // toolbar action can remove it and reopen the menu while that completion is pending.
        let previousPanel = try #require(window.window.childWindows?.first)
        try #require(await window.settle { !host.isHandedOff })
        menu.dismissImmediately()
        try #require(
            menu.open(host: host, selection: .unread, locale: Locale(identifier: "fi"), reduceMotion: true) {
                choices.append($0)
            })
        let replacement = try #require(window.window.childWindows?.first)
        #expect(previousPanel !== replacement)

        // Give the old fade its full interval before interacting with the replacement.
        try await Task.sleep(for: .milliseconds(350))
        #expect(host.isHandedOff)
        #expect(window.window.childWindows?.first === replacement)
        #expect(choices == [.unread])
        try sendKey("\u{F701}", code: 125, to: window)
        try sendKey("\r", code: 36, to: window)
        #expect(await window.settle { window.window.childWindows?.isEmpty != false })
        #expect(choices == [.unread, .invites])
        withExtendedLifetime(previousPanel) {}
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
