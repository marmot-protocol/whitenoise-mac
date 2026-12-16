import AppKit
import MarmotKit
import SwiftUI
import Testing

@testable import whitenoise_mac

@MainActor
@Suite(.serialized)
struct ChatInfoTimerPanelTests {
    @Test(arguments: [UInt64(8 * 86_400), 90, .max])
    func openingAnExistingCustomTimerPreservesItsExactDuration(seconds: UInt64) {
        #expect(DisappearingCustomDuration(seconds: seconds).seconds == seconds)
    }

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
        let host = HostedViewWindow(Text("Owner"), size: CGSize(width: 320, height: 70))
        let panel = ChatInfoFloatingPanel()
        defer {
            panel.close()
            host.close()
        }
        let anchor = ChatInfoPanelAnchorBox()
        anchor.view = host.window.contentView
        let locale = Locale(identifier: "en_US")
        // NSHostingMenu materializes the actual SwiftUI commands in an NSMenu. Invoke Custom…
        // directly so the offscreen unit-test window does not need a tracked mouse or key focus.
        let menu = NSHostingMenu(
            rootView: DisappearingMenuItems(
                currentSeconds: snapshot.disappearingMessageSecs,
                timer: ChatInfoTimerAction(
                    workspace: state, session: SessionState(), accountID: state.activeAccountId, groupID: chat.id,
                    capabilities: { nil }),
                disappearingAnchor: anchor, customDurationPanel: panel
            ).environment(\.locale, locale))
        menu.update()
        let index = menu.indexOfItem(withTitle: L10n.string("Custom…", locale: locale))
        try #require(index >= 0)
        menu.performActionForItem(at: index)
        try #require(await host.settle { host.window.childWindows?.isEmpty == false })
        let child = try #require(host.window.childWindows?.first)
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

    @Test func retainedCustomTimerCannotSubmitAfterLosingGroupEditPermission() async throws {
        let account = desktopAccount()
        let runtime = FakeMarmotRuntime(accounts: [account])
        let details = groupDetailsFixture(selfAccountIdHex: account.accountIdHex)
        runtime.installGroupDetails(details)
        let state = WorkspaceState(clientFactory: { runtime })
        await state.bootstrap()
        let chat = try #require(state.activeChats.first { $0.id == details.group.groupIdHex })
        state.selectChat(chat)
        await state.showGroupDetails(for: chat)
        let host = HostedViewWindow(Text("Owner"), size: CGSize(width: 320, height: 70))
        let panel = ChatInfoFloatingPanel()
        defer {
            panel.close()
            host.close()
        }
        let anchor = ChatInfoPanelAnchorBox()
        anchor.view = host.window.contentView
        let locale = Locale(identifier: "en_US")
        let menu = NSHostingMenu(
            rootView: DisappearingMenuItems(
                currentSeconds: 0,
                timer: ChatInfoTimerAction(
                    workspace: state, session: SessionState(), accountID: state.activeAccountId, groupID: chat.id,
                    capabilities: { nil }),
                disappearingAnchor: anchor, customDurationPanel: panel
            ).environment(\.locale, locale))
        menu.update()
        let index = menu.indexOfItem(withTitle: L10n.string("Custom…", locale: locale))
        try #require(index >= 0)
        menu.performActionForItem(at: index)
        try #require(await host.settle { panel.isOpen })
        let editor = try #require(host.window.childWindows?.first)
        runtime.installGroupDetails(groupDetailsFixture(selfAccountIdHex: account.accountIdHex, selfIsAdmin: false))
        await state.loadGroupDetails(groupIdHex: chat.id)
        try #require(state.groupDetailsSnapshot?.isSelfAdmin == false)

        try pressKey("\r", code: 36, in: editor)
        #expect(await host.settle { !panel.isOpen })
        let submitted = await host.settle(timeout: .milliseconds(500)) { runtime.updateMessageRetentionCallCount > 0 }
        #expect(!submitted)
    }

    @Test func releasingTheEditorOrPresentingASheetDetachesTheChildWindow() async throws {
        let host = HostedViewWindow(Text("Owner"), size: CGSize(width: 320, height: 70))
        defer { host.close() }
        var editor: ChatInfoFloatingPanel? = ChatInfoFloatingPanel()
        editor?.open(below: host.window.contentView, locale: .current) { Text("Duration") }
        let child = try #require(host.window.childWindows?.first)
        editor = nil
        #expect(await host.settle { child.parent == nil && !child.isVisible })

        let next = ChatInfoFloatingPanel()
        defer { next.close() }
        next.open(below: host.window.contentView, locale: .current) { Text("Duration") }
        try #require(next.isOpen)
        let sheet = NSPanel(contentRect: .zero, styleMask: [.titled], backing: .buffered, defer: false)
        sheet.animationBehavior = .none
        host.window.beginSheet(sheet, completionHandler: nil)
        defer { host.window.endSheet(sheet) }
        #expect(await host.settle { !next.isOpen })
        try #require(host.window.attachedSheet === sheet)
        // A queued Custom command arriving after the sheet attached must also yield to it.
        next.open(below: host.window.contentView, locale: .current) { Text("Duration") }
        #expect(!next.isOpen)
        #expect(host.window.childWindows?.allSatisfy { $0 === sheet } != false)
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

    @Test func popupMenuClicksDoNotCloseTheCustomDurationPanel() async throws {
        let host = HostedViewWindow(Text("Owner"), size: CGSize(width: 320, height: 120))
        let panel = ChatInfoFloatingPanel()
        defer {
            panel.close()
            host.close()
        }
        panel.open(below: host.window.contentView, locale: Locale(identifier: "en_US")) {
            Text("Duration")
        }
        try #require(await host.settle { host.window.childWindows?.isEmpty == false })
        let child = try #require(host.window.childWindows?.first)
        let menuWindow = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 120, height: 80), styleMask: [.borderless],
            backing: .buffered, defer: false)
        menuWindow.level = .popUpMenu
        let sheet = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 160, height: 90), styleMask: [.titled],
            backing: .buffered, defer: false)
        sheet.animationBehavior = .none
        child.beginSheet(sheet, completionHandler: nil)
        defer { if child.attachedSheet === sheet { child.endSheet(sheet) } }
        try #require(await host.settle { child.attachedSheet === sheet })
        NotificationCenter.default.post(name: NSWindow.didBecomeKeyNotification, object: sheet)
        #expect(panel.isOpen)
        #expect(child.attachedSheet === sheet)

        #expect(!ChatInfoFloatingPanel.shouldDismissOnMouseDown(target: nil, panel: child))
        #expect(!ChatInfoFloatingPanel.shouldDismissOnMouseDown(target: child, panel: child))
        #expect(!ChatInfoFloatingPanel.shouldDismissOnMouseDown(target: sheet, panel: child))
        #expect(!ChatInfoFloatingPanel.shouldDismissOnMouseDown(target: menuWindow, panel: child))
        #expect(ChatInfoFloatingPanel.shouldDismissOnMouseDown(target: host.window, panel: child))
    }

    /// #1370: whoever may change the timer reads the caveat before choosing, timer off included;
    /// everyone else reads it beside an active timer only.
    @Test(arguments: [
        (true, UInt64(0), true), (true, UInt64(3_600), true), (false, UInt64(86_400), true),
        (false, UInt64(0), false),
    ])
    func offlineNoticeShowsWhereATimerCanBeSetOrIsActive(canSet: Bool, seconds: UInt64, shown: Bool) {
        #expect(DisappearingMessagesNotice.isShown(canSetTimer: canSet, currentSeconds: seconds) == shown)
    }

    /// The panel is sized to fit, so the notice must wrap to the controls' width rather than
    /// stretch the panel to its one-line length (#1370).
    @Test func customDurationPanelWrapsTheOfflineNoticeToTheControlsWidth() {
        let locale = Locale(identifier: "en_US")
        let notice = L10n.string(DisappearingMessagesNotice.key, locale: locale)
        let oneLine = (notice as NSString).size(withAttributes: [
            .font: NSFont.preferredFont(forTextStyle: .footnote)
        ])
        let hosting = NSHostingView(
            rootView: DisappearingCustomDurationPanel(currentSeconds: 3_600, onCancel: {}, onSet: { _ in })
                .environment(\.locale, locale)
                .fixedSize())
        let size = hosting.fittingSize
        #expect(size.width < oneLine.width / 2)
        #expect(size.height > oneLine.height * 3)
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
}
