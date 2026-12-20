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
        let previousPanel = try #require(window.window.childWindows?.first)
        var replacement: NSWindow?
        var attemptedReopen = false
        // Observe the toolbar hand-back itself. Queue the new action for the next main-queue
        // turn, after the old fade starts, rather than polling for its short duration.
        withObservationTracking {
            _ = host.isHandedOff
        } onChange: {
            DispatchQueue.main.async {
                attemptedReopen = true
                guard !host.isHandedOff, previousPanel.parent === window.window else { return }
                let opened = menu.open(
                    host: host, selection: .unread, locale: Locale(identifier: "fi"), reduceMotion: true
                ) { choices.append($0) }
                guard opened else { return }
                replacement = window.window.childWindows?.first
            }
        }
        try sendKey("\r", code: 36, to: window)
        try #require(await window.settle { attemptedReopen })
        let reopenedPanel = try #require(replacement)
        #expect(previousPanel !== reopenedPanel)

        // Give the old fade its full interval before interacting with the replacement.
        try await Task.sleep(for: .milliseconds(350))
        #expect(host.isHandedOff)
        #expect(window.window.childWindows?.first === reopenedPanel)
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
        let child = try #require(window.window.childWindows?.first)
        // A resign-key or Command-W begins folding before the window posts willClose.
        menu.close()
        window.close()
        #expect(child.parent == nil)
        #expect(!host.isHandedOff)
        #expect(choices.isEmpty)
    }

    @available(macOS 26, *)
    @Test func stalledCollapseAndFadeCompletionsStillDismissThePanel() async throws {
        let host = SidebarToolbarMorphHost()
        let window = toolbar(with: host)
        // Simulate a non-compositing display where neither SwiftUI's `.removed` animation
        // completion nor AppKit's `NSAnimationContext` fade completion fires.
        let menu = ChatListFilterMorphPresenter(
            closeDriver: .init(
                collapse: { _, changes, _ in changes() },
                fadeOut: { _, _, _ in },
                fallbackGrace: .milliseconds(20)
            )
        )
        defer {
            menu.dismissImmediately()
            window.close()
        }
        var choices: [ChatListFilter] = []
        try #require(
            menu.open(host: host, selection: .active, locale: Locale(identifier: "en"), reduceMotion: true) {
                choices.append($0)
            }
        )
        // Let the open pass expand the model so closing takes the asynchronous collapse path.
        try await Task.sleep(for: .milliseconds(30))
        try sendKey("\u{F701}", code: 125, to: window)
        try sendKey("\r", code: 36, to: window)
        let committedDismissed = await window.settle(timeout: .seconds(2)) {
            !host.isHandedOff && window.window.childWindows?.isEmpty != false
        }
        try #require(committedDismissed)
        #expect(choices == [.unread])

        try #require(
            menu.open(host: host, selection: .unread, locale: Locale(identifier: "en"), reduceMotion: true) {
                choices.append($0)
            }
        )
        try sendKey("\u{F701}", code: 125, to: window)
        try sendKey("\u{1B}", code: 53, to: window)
        let cancelledDismissed = await window.settle(timeout: .seconds(2)) {
            !host.isHandedOff && window.window.childWindows?.isEmpty != false
        }
        try #require(cancelledDismissed)
        #expect(choices == [.unread])
    }

    @available(macOS 26, *)
    @Test func reopeningDuringAStalledFadeCancelsOldTeardownAndIgnoresLateCompletion() async throws {
        let host = SidebarToolbarMorphHost()
        let window = toolbar(with: host)
        var capturedFadeCompletions: [@MainActor @Sendable () -> Void] = []
        let menu = ChatListFilterMorphPresenter(
            closeDriver: .init(
                collapse: { _, changes, completion in
                    changes()
                    completion()
                },
                fadeOut: { _, _, completion in
                    capturedFadeCompletions.append(completion)
                },
                fallbackGrace: .milliseconds(20)
            )
        )
        defer {
            menu.dismissImmediately()
            window.close()
        }
        var choices: [ChatListFilter] = []
        try #require(
            menu.open(host: host, selection: .active, locale: Locale(identifier: "en"), reduceMotion: true) {
                choices.append($0)
            }
        )
        let previousPanel = try #require(window.window.childWindows?.first)
        var replacement: NSWindow?
        var attemptedReopen = false
        withObservationTracking {
            _ = host.isHandedOff
        } onChange: {
            DispatchQueue.main.async {
                attemptedReopen = true
                guard !host.isHandedOff, previousPanel.parent === window.window else { return }
                let opened = menu.open(
                    host: host, selection: .unread, locale: Locale(identifier: "en"), reduceMotion: true
                ) { choices.append($0) }
                guard opened else { return }
                replacement = window.window.childWindows?.first
            }
        }
        try sendKey("\u{F701}", code: 125, to: window)
        try sendKey("\r", code: 36, to: window)
        try #require(await window.settle { attemptedReopen })
        let reopenedPanel = try #require(replacement)
        #expect(previousPanel !== reopenedPanel)
        try #require(capturedFadeCompletions.count == 1)

        // Wait past the old panel's fallback deadline and also deliver its stale fade completion.
        try await Task.sleep(for: .milliseconds(200))
        capturedFadeCompletions[0]()
        #expect(host.isHandedOff)
        #expect(window.window.childWindows?.first === reopenedPanel)
        #expect(choices == [.unread])

        try sendKey("\u{F701}", code: 125, to: window)
        try sendKey("\r", code: 36, to: window)
        let dismissed = await window.settle(timeout: .seconds(2)) {
            !host.isHandedOff && window.window.childWindows?.isEmpty != false
        }
        try #require(dismissed)
        #expect(choices == [.unread, .invites])
    }

    @available(macOS 26, *)
    @Test func closingAHiddenPanelDismissesWithoutWaitingForFade() async throws {
        let host = SidebarToolbarMorphHost()
        let window = toolbar(with: host)
        var fadeOutCalled = false
        let menu = ChatListFilterMorphPresenter(
            closeDriver: .init(
                collapse: { _, changes, completion in
                    changes()
                    completion()
                },
                fadeOut: { _, _, _ in
                    fadeOutCalled = true
                },
                fallbackGrace: .seconds(5)
            )
        )
        defer {
            menu.dismissImmediately()
            window.close()
        }
        try #require(
            menu.open(host: host, selection: .active, locale: Locale(identifier: "en"), reduceMotion: true) { _ in }
        )
        let child = try #require(window.window.childWindows?.first)
        // Mirrors AppKit hiding the non-activating panel (`hidesOnDeactivate`) before close runs.
        child.orderOut(nil)
        try sendKey("\u{1B}", code: 53, to: window)
        #expect(!host.isHandedOff)
        #expect(window.window.childWindows?.isEmpty != false)
        #expect(!fadeOutCalled)
    }

    @Test func selectedFilterHugsItsNameAndStaysWithinTheToolbarWidthBudget() {
        let available = CGSize(width: MessagesLayout.chatListColumnWidth, height: 40)
        let short = ChatListFilterLabel(filter: .unread).environment(\.locale, Locale(identifier: "zh-Hans"))
        let inToolbar = NSHostingController(rootView: short).sizeThatFits(in: available)
        let standIn = NSHostingController(rootView: short.fixedSize()).sizeThatFits(in: available)
        #expect(inToolbar.width == standIn.width)
        let long = ChatListFilterLabel(filter: .unread).environment(\.locale, Locale(identifier: "fi"))
        #expect(NSHostingController(rootView: long).sizeThatFits(in: available).width <= available.width / 3)
    }

    private func toolbar(with host: SidebarToolbarMorphHost) -> HostedViewWindow {
        HostedViewWindow(
            HStack {
                SidebarToolbarMorphAnchor(host: host, shape: .capsule).frame(width: 72, height: 32)
                SidebarToolbarMorphAnchor(host: host, shape: .newChat).frame(width: 32, height: 32)
            }
            // Pin the content to the window's size so NSHostingView does not shrink the window
            // asynchronously and post a spurious `NSWindow.didResizeNotification` mid-test.
            .frame(width: 250, height: 72),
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
