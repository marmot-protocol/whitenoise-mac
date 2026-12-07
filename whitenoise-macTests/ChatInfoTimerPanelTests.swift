import AppKit
import MarmotKit
import SwiftUI
import Testing

@testable import whitenoise_mac

@MainActor
@Suite(.serialized)
struct ChatInfoTimerPanelTests {
    @Test func choosingAShorterRangeClampsTheAmountAndPublishesTheDisplayedTimer() async throws {
        let account = desktopAccount()
        let runtime = FakeMarmotRuntime(accounts: [account])
        var details = groupDetailsFixture(selfAccountIdHex: account.accountIdHex)
        details.group.disappearingMessageSecs = 23 * 3_600
        runtime.installGroupDetails(details)
        let state = WorkspaceState(clientFactory: { runtime })
        await state.bootstrap()
        let chat = try #require(state.activeChats.first { $0.id == details.group.groupIdHex })
        state.selectChat(chat)
        await state.showGroupDetails(for: chat)
        let snapshot = try #require(state.groupDetailsSnapshot)
        let host = HostedViewWindow(
            GroupDetailsQuickActionsRow(
                chat: chat, groupIdHex: chat.id, isArchived: false,
                disappearingMessageSecs: snapshot.disappearingMessageSecs, canEditGroup: true
            )
            .environment(state)
            .environment(SessionState())
            .environment(\.locale, Locale(identifier: "en_US")),
            size: CGSize(width: 320, height: 70))
        defer { host.close() }
        let child = try await openCustomTimer(in: host)
        let root = try #require(child.contentView)
        let controls = popups(in: root)
        let amount = try #require(controls.first { $0.titleOfSelectedItem == "23" })
        let unit = try #require(controls.first { $0 !== amount })
        #expect(unit.titleOfSelectedItem == L10n.string("Hours"))

        unit.selectItem(withTitle: L10n.string("Weeks"))
        #expect(unit.sendAction(unit.action, to: unit.target))
        #expect(
            await host.settle {
                amount.itemTitles == ["1", "2", "3", "4"] && amount.titleOfSelectedItem == "4"
            })
        #expect(runtime.updateMessageRetentionCallCount == 0)
        try pressKey("\r", code: 36, in: child)
        #expect(await host.settle { runtime.lastRetentionSecs == 28 * 86_400 })
        #expect(runtime.updateMessageRetentionCallCount == 1)
        #expect(child.parent == nil)
    }

    @Test func escapeCancelsTheEditorAndClosingItsOwnerReleasesThePanel() async throws {
        let host = HostedViewWindow(Text("Owner"), size: CGSize(width: 500, height: 400))
        let panel = ChatInfoFloatingPanel()
        defer {
            panel.close()
            if host.window.isVisible { host.close() }
        }
        var cancels = 0
        func openEditor() {
            panel.open(below: host.window.contentView, locale: Locale(identifier: "en_US")) {
                DisappearingCustomDurationPanel(currentSeconds: 2 * 604_800) {
                    cancels += 1
                    panel.close()
                } onSet: { _ in
                    Issue.record("Cancelling the duration editor submitted a new timer.")
                }
            }
        }

        openEditor()
        let first = try #require(host.window.childWindows?.first)
        try pressKey("\u{1b}", code: 53, in: first)
        #expect(await host.settle { cancels == 1 && !panel.isOpen })
        openEditor()
        #expect(panel.isOpen)
        host.close()
        #expect(!panel.isOpen)
        #expect(cancels == 1)
    }

    @Test func timerPanelFitsTheAnchorsDisplayAndPrefersBelowTheControl() {
        let display = CGRect(x: -1_440, y: 80, width: 1_440, height: 900)
        let panel = CGSize(width: 240, height: 160)
        let middle = CGRect(x: -800, y: 500, width: 80, height: 30)
        let bottomLeft = CGRect(x: display.minX, y: display.minY + 2, width: 60, height: 30)
        let topRight = CGRect(x: display.maxX - 60, y: display.maxY - 30, width: 60, height: 30)

        let centered = ChatInfoFloatingPanel.frame(for: panel, at: middle, visibleFrame: display)
        #expect(centered.midX == middle.midX)
        #expect(centered.maxY < middle.minY)
        let above = ChatInfoFloatingPanel.frame(for: panel, at: bottomLeft, visibleFrame: display)
        #expect(above.minY > bottomLeft.maxY)
        #expect(display.contains(above))
        let below = ChatInfoFloatingPanel.frame(for: panel, at: topRight, visibleFrame: display)
        #expect(below.maxY < topRight.minY)
        #expect(display.contains(below))
    }

    private func popups(in view: NSView) -> [NSPopUpButton] {
        if let popup = view as? NSPopUpButton { return [popup] }
        return view.subviews.flatMap { popups(in: $0) }
    }

    private func pressKey(_ characters: String, code: UInt16, in window: NSWindow) throws {
        let event = try #require(
            NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: window.windowNumber, context: nil, characters: characters,
                charactersIgnoringModifiers: characters, isARepeat: false, keyCode: code))
        #expect(window.performKeyEquivalent(with: event))
    }

    private func openCustomTimer(in host: HostedViewWindow) async throws -> NSWindow {
        // The group offers Mute, Disappearing and Archive. Click the middle menu, then invoke its
        // actual Custom… item without moving the pointer into the offscreen unit-test window.
        let localizedTitle = L10n.string("Custom…", locale: Locale(identifier: "en_US"))
        let currentTimer = DisappearingCustomDurationUnit.durationLabel(seconds: 23 * 3_600)
        var selectedCustom = false
        let token = NotificationCenter.default.addObserver(
            forName: NSMenu.didBeginTrackingNotification, object: nil, queue: .main
        ) { notification in
            MainActor.assumeIsolated {
                guard let menu = notification.object as? NSMenu else { return }
                let index = menu.indexOfItem(withTitle: localizedTitle)
                guard index >= 0, menu.item(withTitle: currentTimer) != nil, !selectedCustom else { return }
                selectedCustom = true
                DispatchQueue.main.async {
                    menu.cancelTracking()
                    menu.performActionForItem(at: index)
                }
            }
        }
        defer { NotificationCenter.default.removeObserver(token) }
        // AppKit can ignore a synthetic click just after another menu dismissed. Stop sending
        // clicks as soon as its native command is selected, so the timer is requested once.
        let deadline = ContinuousClock.now + .seconds(3)
        while !selectedCustom, ContinuousClock.now < deadline {
            host.click(at: CGPoint(x: host.window.frame.width / 2, y: 26))
            _ = await host.settle(timeout: .seconds(NSEvent.doubleClickInterval)) { selectedCustom }
        }
        try #require(selectedCustom)
        try #require(await host.settle { host.window.childWindows?.isEmpty == false })
        return try #require(host.window.childWindows?.first)
    }
}
