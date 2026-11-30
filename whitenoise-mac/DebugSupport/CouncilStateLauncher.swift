// coverage:ignore-file
//  Design-council tooling (DEBUG only, never shipped): launch arguments that put the showcase demo
//  straight into one state of a surface, so the council's screenshots need no UI scripting:
//  `-councilState <id>`, `-councilAppearance light|dark`, `-councilWindowSize WxH`,
//  `-councilWindowIdFile <path>`. State ids per surface are listed in the `wn-design-council`
//  skill (`surfaces/<surface>.md`); a new surface adds its cases to `apply` below.

#if DEBUG
    import AppKit
    import MarmotKit
    import Observation
    import SwiftUI

    enum CouncilLaunch {
        static let stateId: String? = value(after: "-councilState")
        static let appearance: String? = value(after: "-councilAppearance")
        static let windowSize: String? = value(after: "-councilWindowSize")
        /// Where to write the main window's number, which `screencapture -l` takes.
        static let windowIdFile: String? = value(after: "-councilWindowIdFile")

        static func `is`(_ ids: String...) -> Bool { stateId.map(ids.contains) ?? false }

        /// The search text a search state starts with; nil when the state shows no search.
        static var searchText: String? {
            switch stateId {
            case "search-open", "search-focused": ""
            case "search-results": "trail"
            case "search-none": "zzqx"
            default: nil
            }
        }

        static var opensSwitcher: Bool { self.is("switcher-open", "switcher-highlight") }

        private static func value(after flag: String) -> String? {
            let arguments = ProcessInfo.processInfo.arguments
            guard let index = arguments.firstIndex(of: flag), index + 1 < arguments.count else { return nil }
            return arguments[index + 1]
        }
    }

    @MainActor
    enum CouncilStateDriver {
        private static var hasApplied = false

        /// Runs once, after the active account's scope is online, and only for a launch that asked
        /// for a council state: an ordinary Debug launch never has its window moved or resized.
        static func apply(workspace: WorkspaceState, scope: AccountScope?) async {
            guard let id = CouncilLaunch.stateId else { return }
            applyWindow()
            guard !hasApplied, let scope else { return }
            // Let the chat list's first window land. A profile switch cancels this task; the
            // state is then applied by the next account's task instead.
            guard await pause(milliseconds: 900) else { return }
            hasApplied = true
            applyWindow()
            selectKnownChat(id: id, workspace: workspace, scope: scope)
            switch id {
            case "filter-unread": workspace.chatListFilter = .unread
            case "filter-invites": workspace.chatListFilter = .invites
            case "filter-archived", "filter-empty": workspace.chatListFilter = .archived
            case "filter-left": workspace.chatListFilter = .left
            case "search-open", "search-focused", "search-results", "search-none":
                workspace.searchText = CouncilLaunch.searchText ?? ""
                SidebarGlobalSearchViewModel.open(in: workspace, globalSearch: scope.globalMessageSearch)
            case "info-open", "info-open-bottom":
                // Chat Info beside the known chat, opened by a click on the toolbar's Info button.
                // Only over the showcase chat: without the fixture it would open whatever the
                // development app restored.
                guard workspace.selection == .chat(riverLoopId) else { return }
                guard await pause(milliseconds: 1500) else { return }
                if let window = mainWindow { click(atTop: NSPoint(x: window.frame.width - 63, y: 26)) }
                if id == "info-open-bottom" {
                    guard await pause(milliseconds: 2000) else { return }
                    scrollInspectorToEnd()
                }
            case "new-chat":
                workspace.showNewChat()
            case "new-group":
                workspace.showNewChat()
                workspace.composeShowChooseMembers()
                // The picker's own contacts, as clicking two rows would.
                for _ in 0..<20 where workspace.composeContacts.count < 2 {
                    guard await pause(milliseconds: 150) else { return }
                }
                for contact in workspace.composeContacts
                where ["Theo Alder", "June Calder"].contains(contact.displayName ?? "") {
                    workspace.toggleComposeMember(contact.recipient)
                }
            case "batch-select", "batch-menus", "batch-mute-menu":
                let ids = scope.chatListModel.presentedRows.map(\.row.groupIdHex).filter { !$0.isEmpty }
                if let first = ids.first {
                    scope.chatListSelection.begin(with: first)
                    if ids.count > 2 { scope.chatListSelection.toggle(ids[2]) }
                }
            default:
                break
            }
            guard await pause(milliseconds: 300) else { return }
            applyWindow()
            guard await pause(milliseconds: 1200) else { return }
            if id.hasSuffix("menu") || id.hasSuffix("menus") {
                reportOwnWindowsWhenMenuOpens { openMenu(id) }
                openMenu(id)
            }
            if CouncilLaunch.opensSwitcher {
                // The profile switcher at the sidebar's foot, opened as a click would.
                openSwitcher()
                guard await pause(milliseconds: 600) else { return }
            }
            switch id {
            case "switcher-highlight":
                // The panel closes when the window stops being active, and arrow keys only reach a
                // key window: activate first, then move the highlight with two ↓ presses (the second
                // profile, whether the panel opens with no highlight or on the active profile), then
                // hold the window active until the capture has run.
                for _ in 0..<3 {
                    reactivate()
                    guard await pause(milliseconds: 400) else { return }
                }
                key(code: 125)
                key(code: 125)
                for _ in 0..<16 {
                    guard await pause(milliseconds: 500) else { return }
                    reactivate()
                }
            default: break
            }
        }

        /// Sleeps, then reports whether the task is still wanted.
        private static func pause(milliseconds: Int) async -> Bool {
            try? await Task.sleep(for: .milliseconds(milliseconds))
            return !Task.isCancelled
        }

        private static let riverLoopId = "showcase-mara-river-loop-weekend"

        /// The development app may restore its last chat; each state opens a known one.
        private static func selectKnownChat(id: String, workspace: WorkspaceState, scope: AccountScope) {
            if CouncilLaunch.is("list", "list-row-kinds", "switcher-closed", "empty-account", "filter-empty") {
                workspace.selection = nil
            } else if workspace.selection != .chat(riverLoopId),
                let chat = scope.chatListModel.chatItem(
                    groupIdHex: riverLoopId, nicknames: workspace.activeContactNicknames)
            {
                workspace.selectChat(chat)
            }
        }

        private static var mainWindow: NSWindow? {
            NSApp.windows.first(where: { $0.isVisible && $0.canBecomeMain })
        }

        /// A click posted into the app's own event queue (no Accessibility permission), at a point
        /// measured from the window's top-left corner in points.
        private static func click(atTop point: NSPoint, right: Bool = false) {
            guard let window = mainWindow else { return }
            let location = NSPoint(x: point.x, y: window.frame.height - point.y)
            let down: NSEvent.EventType = right ? .rightMouseDown : .leftMouseDown
            let up: NSEvent.EventType = right ? .rightMouseUp : .leftMouseUp
            for type in [down, up] {
                if let event = NSEvent.mouseEvent(
                    with: type, location: location, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                    windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1
                ) {
                    NSApp.postEvent(event, atStart: false)
                }
            }
        }

        /// Clicks the profile switcher's bar at the foot of the sidebar (its avatar column, 32 pt
        /// above the window's bottom edge).
        private static func openSwitcher() {
            guard let window = mainWindow else { return }
            click(atTop: NSPoint(x: 80, y: window.frame.height - 32))
        }

        private static func openMenu(_ id: String) {
            switch id {
            case "filter-menu": click(atTop: NSPoint(x: 116, y: 26))
            case "row-menu": contextMenu(atTop: NSPoint(x: 150, y: 212))
            case "batch-menus": click(atTop: NSPoint(x: 295, y: 73))
            case "batch-mute-menu": click(atTop: NSPoint(x: 149, y: 788))
            default: break
            }
        }

        /// Menu states: once the menu is open, write every on-screen window this app owns (the main
        /// window first) next to the window-id file. It runs on a background thread because the
        /// menu's tracking loop holds the main thread, and asks the main thread to open the menu
        /// again while none shows. Own windows need no screen-recording permission, and capturing
        /// them by number never takes in another app's pixels.
        private static func reportOwnWindowsWhenMenuOpens(retry: @escaping @MainActor () -> Void) {
            guard let path = CouncilLaunch.windowIdFile, let main = mainWindow else { return }
            let mainNumber = main.windowNumber
            let pid = ProcessInfo.processInfo.processIdentifier
            Thread.detachNewThread {
                var lines: [String] = []
                for attempt in 0..<10 {
                    Thread.sleep(forTimeInterval: 1.5)
                    lines = ownWindows(pid: pid, mainNumber: mainNumber)
                    if lines.count > 1 { break }
                    if attempt < 9 { DispatchQueue.main.async { MainActor.assumeIsolated { retry() } } }
                }
                try? lines.joined(separator: "\n").write(toFile: path + ".windows", atomically: true, encoding: .utf8)
            }
        }

        nonisolated private static func ownWindows(pid: Int32, mainNumber: Int) -> [String] {
            let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] ?? []
            var lines: [String] = []
            for info in list where (info[kCGWindowOwnerPID as String] as? Int32) == pid {
                guard let number = info[kCGWindowNumber as String] as? Int,
                    let bounds = info[kCGWindowBounds as String] as? [String: Double]
                else { continue }
                let rect = [bounds["X"], bounds["Y"], bounds["Width"], bounds["Height"]]
                    .map { String(Int($0 ?? 0)) }.joined(separator: " ")
                if number == mainNumber {
                    lines.insert("\(number) \(rect)", at: 0)
                } else if (info[kCGWindowLayer as String] as? Int ?? 0) > 0 {
                    lines.append("\(number) \(rect)")
                }
            }
            return lines
        }

        /// Pops up the context menu the view under the point offers, the way a right-click would.
        private static func contextMenu(atTop point: NSPoint) {
            guard let window = mainWindow, let content = window.contentView else { return }
            let location = NSPoint(x: point.x, y: window.frame.height - point.y)
            guard
                let event = NSEvent.mouseEvent(
                    with: .rightMouseDown, location: location, modifierFlags: [],
                    timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                    context: nil, eventNumber: 0, clickCount: 1, pressure: 1
                )
            else { return }
            var view = content.hitTest(content.convert(location, from: nil))
            while let current = view {
                if let menu = current.menu(for: event) {
                    NSMenu.popUpContextMenu(menu, with: event, for: current)
                    return
                }
                view = current.superview
            }
        }

        /// Scrolls the trailing inspector's scroll view to its end, as a person scrolling down would.
        private static func scrollInspectorToEnd() {
            guard let window = mainWindow, let root = window.contentView else { return }
            var found: [NSScrollView] = []
            func walk(_ view: NSView) {
                if let scroll = view as? NSScrollView {
                    let frame = scroll.convert(scroll.bounds, to: nil)
                    if frame.minX > window.frame.width - 340 { found.append(scroll) }
                }
                view.subviews.forEach(walk)
            }
            walk(root)
            for scroll in found {
                guard let document = scroll.documentView else { continue }
                let maxY = max(0, document.frame.height - scroll.contentView.bounds.height)
                let target = document.isFlipped ? maxY : 0
                scroll.contentView.scroll(to: NSPoint(x: 0, y: target))
                scroll.reflectScrolledClipView(scroll.contentView)
            }
        }

        /// Brings the app and its main window to the front without moving first responder.
        private static func reactivate() {
            NSApp.activate(ignoringOtherApps: true)
            if let window = mainWindow, !window.isKeyWindow { window.makeKeyAndOrderFront(nil) }
        }

        private static func key(code: UInt16) {
            guard let window = mainWindow else { return }
            for type in [NSEvent.EventType.keyDown, .keyUp] {
                if let event = NSEvent.keyEvent(
                    with: type, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                    windowNumber: window.windowNumber, context: nil, characters: "\u{F701}",
                    charactersIgnoringModifiers: "\u{F701}", isARepeat: false, keyCode: code
                ) {
                    NSApp.postEvent(event, atStart: false)
                }
            }
        }

        static func applyWindow() {
            switch CouncilLaunch.appearance {
            case "dark": NSApp.appearance = NSAppearance(named: .darkAqua)
            case "light": NSApp.appearance = NSAppearance(named: .aqua)
            default: break
            }
            guard let window = mainWindow else { return }
            var size = NSSize(width: 1280, height: 820)
            if CouncilLaunch.is("narrow-window", "onb-narrow") {
                size = NSSize(width: window.minSize.width, height: 820)
            } else if let raw = CouncilLaunch.windowSize {
                let parts = raw.split(separator: "x").compactMap { Double($0) }
                if parts.count == 2 { size = NSSize(width: parts[0], height: parts[1]) }
            }
            let screen = window.screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
            let origin = NSPoint(x: screen.minX + 40, y: screen.maxY - size.height - 40)
            window.setFrame(NSRect(origin: origin, size: size), display: true)
            // Captured as the active window, as a person using it sees it.
            NSApp.activate(ignoringOtherApps: true)
            window.makeKeyAndOrderFront(nil)
            if let path = CouncilLaunch.windowIdFile {
                // Window number, then its frame in screen points from the top-left (`screencapture -R`).
                let primaryHeight = NSScreen.screens.first?.frame.height ?? window.frame.maxY
                let frame = window.frame
                let line =
                    "\(window.windowNumber) \(Int(frame.minX)),\(Int(primaryHeight - frame.maxY)),\(Int(frame.width)),\(Int(frame.height))"
                try? line.write(toFile: path, atomically: true, encoding: .utf8)
                // Layout probe: every split view's panes and, where AppKit owns it, each item's limits.
                DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
                    var lines: [String] = []
                    func walk(_ view: NSView, depth: Int) {
                        if let split = view as? NSSplitView {
                            let owner =
                                (split.delegate as? NSSplitViewController).map { controller in
                                    controller.splitViewItems.map {
                                        "item min=\($0.minimumThickness) max=\($0.maximumThickness) behavior=\($0.behavior.rawValue) collapsed=\($0.isCollapsed)"
                                    }.joined(separator: " | ")
                                } ?? "no controller"
                            let panes = split.arrangedSubviews.map { "\(Int($0.frame.minX))+\(Int($0.frame.width))" }
                            lines.append(
                                "\(depth) \(type(of: split)) vertical=\(split.isVertical) panes=\(panes) \(owner)")
                        }
                        for child in view.subviews { walk(child, depth: depth + 1) }
                    }
                    if let root = window.contentView?.superview { walk(root, depth: 0) }
                    try? lines.joined(separator: "\n").write(
                        toFile: path + ".layout", atomically: true, encoding: .utf8)
                }
            }
        }
    }

    /// `-councilState onb…`: lets the demo's Sign In and Sign Up get past their own screens on the
    /// fake runtime, which otherwise has no account to add and never moves a setup step on. Only
    /// existing fake-runtime knobs are used.
    ///
    /// - Sign Up and Sign In add `account`, a new profile with no chats.
    /// - Sign In accepts a well-formed private key (`nsec1` and 58 bech32 characters, such as
    ///   `demoKey`) and refuses anything else, as the core would. The first accepted sign-in is
    ///   held for `signInHold`, so its progress can be captured.
    /// - Sign In then opens the account setup guide on a checkpoint that asks for the profile; Not
    ///   Now or Save there moves it to the relays; any relay action (Use Default Relays) makes it
    ///   ready, with Open Chats. Sign Up enters the chats directly, as it does for real.
    enum CouncilOnboardingScript {
        /// A demo key derived from a public phrase; it only ever reaches the fake runtime.
        static let demoKey = "nsec130hghf03l2m0enlk4wgrrt0krmez57sm2fupxuqj99fd0j4y8plshvz4hp"
        static let signInHold: Duration = .seconds(6)

        private enum Stage { case profile, relays, ready }

        static func install(on runtime: FakeMarmotRuntime, workspace: WorkspaceState, account: AccountSummaryFfi) {
            runtime.createdAccount = account
            // Without its own entry the account would list every installed chat.
            runtime.windowChatListRowsByAccountRef[AccountItem(summary: account).accountRef] = []
            runtime.onboardingState = checkpoint(.profile, account: account, revision: 1)
            runtime.loginGateEnabled = true
            refuseMalformedKeys(runtime: runtime, workspace: workspace)
            Task { await holdFirstSignIn(runtime: runtime) }
            Task { await walkSetupGuide(runtime: runtime, account: account) }
        }

        static func isWellFormedKey(_ text: String) -> Bool {
            let key = text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            let bech32 = Set("qpzry9x8gf2tvdw0s3jn54khce6mua7l")
            return key.count == 63 && key.hasPrefix("nsec1") && key.dropFirst(5).allSatisfy(bech32.contains)
        }

        /// Keeps the fake's sign-in refusal in step with the key field, so "nsec1invalid" still fails.
        private static func refuseMalformedKeys(runtime: FakeMarmotRuntime, workspace: WorkspaceState) {
            withObservationTracking {
                runtime.beginOnboardingError =
                    isWellFormedKey(workspace.loginIdentity) ? nil : FakeMarmotRuntimeError.unused
            } onChange: {
                Task { @MainActor in refuseMalformedKeys(runtime: runtime, workspace: workspace) }
            }
        }

        private static func holdFirstSignIn(runtime: FakeMarmotRuntime) async {
            while !runtime.didReachLoginGate {
                guard await pause(milliseconds: 100) else { return }
            }
            try? await Task.sleep(for: signInHold)
            runtime.releaseLoginGate()
        }

        /// The fake answers every setup command with the checkpoint it holds, one revision on. So
        /// while a stage is on screen it holds the next stage (carrying the proposal a Save checks
        /// for), and once a command has taken it, the clean next stage is delivered to the guide.
        private static func walkSetupGuide(runtime: FakeMarmotRuntime, account: AccountSummaryFfi) async {
            // The new profile's scope restores the checkpoint, then subscribes to it.
            while runtime.onboardingSubscription == nil {
                guard await pause(milliseconds: 150) else { return }
            }
            guard await pause(milliseconds: 300), var shown = runtime.onboardingState?.revision else { return }
            var stage = Stage.profile
            let profilesProposed = runtime.proposedOnboardingProfiles.count
            runtime.onboardingState = answer(to: stage, account: account, revision: shown)
            var profileStatus = OnboardingStatusFfi.passed
            while stage != .ready {
                guard await pause(milliseconds: 150), let revision = runtime.onboardingState?.revision else { return }
                guard revision != shown else { continue }
                // A Save proposes, then approves: let both land first.
                guard await pause(milliseconds: 400), let settled = runtime.onboardingState?.revision else { return }
                if stage == .profile {
                    profileStatus = runtime.proposedOnboardingProfiles.count > profilesProposed ? .passed : .skipped
                    stage = .relays
                } else {
                    stage = .ready
                }
                shown = settled + 1
                let next = checkpoint(stage, profile: profileStatus, account: account, revision: shown)
                runtime.onboardingState = stage == .ready ? next : answer(to: stage, account: account, revision: shown)
                runtime.onboardingSubscription?.deliver(next)
            }
        }

        /// The checkpoint the guide shows at `stage`.
        private static func checkpoint(
            _ stage: Stage, profile: OnboardingStatusFfi = .passed, account: AccountSummaryFfi, revision: UInt64
        ) -> OnboardingSnapshotFfi {
            func row(
                _ step: OnboardingStepFfi, _ status: OnboardingStatusFfi, _ actions: [OnboardingActionFfi] = [],
                findings: [OnboardingFindingFfi] = []
            ) -> OnboardingStepStateFfi {
                OnboardingStepStateFfi(step: step, status: status, findings: findings, actions: actions, checkedAt: nil)
            }
            let steps: [OnboardingStepStateFfi] =
                switch stage {
                case .profile:
                    [
                        row(.profile, .needsInput, [.editProfile, .continueWithout]),
                        row(.follows, .pending), row(.relays, .pending), row(.inboxRelays, .pending),
                        row(.singleDevice, .pending), row(.keyPackage, .pending),
                    ]
                case .relays:
                    [
                        row(.profile, profile), row(.follows, .skipped),
                        row(
                            .relays, .needsInput, [.useRecommendedRelays, .editRelays, .editDiscoveryRelays, .retry],
                            findings: [.preview(issue: .missing, endpoint: nil)]),
                        row(.inboxRelays, .pending), row(.singleDevice, .pending), row(.keyPackage, .pending),
                    ]
                case .ready:
                    [
                        row(.profile, profile), row(.follows, .skipped), row(.relays, .passed),
                        row(.inboxRelays, .passed), row(.singleDevice, .passed), row(.keyPackage, .passed),
                    ]
                }
            return OnboardingSnapshotFfi(
                accountIdHex: account.accountIdHex, recoveryEpoch: nil, revision: revision, ready: stage == .ready,
                steps: steps, proposal: nil, singleDeviceNotice: nil, cancellationPending: false
            )
        }

        /// What the fake holds while `stage` is on screen: the stage after it, with the step on
        /// screen offering approval of a proposal at the revision its propose call will return, so
        /// Save and Use Default Relays pass the coordinator's check and approve it.
        private static func answer(to stage: Stage, account: AccountSummaryFfi, revision: UInt64)
            -> OnboardingSnapshotFfi
        {
            let finished: OnboardingStepFfi = stage == .profile ? .profile : .relays
            var next = checkpoint(stage == .profile ? .relays : .ready, account: account, revision: revision)
            if let index = next.steps.firstIndex(where: { $0.step == finished }) {
                next.steps[index].actions = [.approveRepair]
            }
            next.proposal = OnboardingRepairProposalFfi(
                step: finished, revision: revision + 1, previousEventId: nil,
                readRelays: finished == .relays ? MarmotClient.accountRelays : [],
                writeRelays: finished == .relays ? MarmotClient.accountRelays : [],
                profile: nil, follows: nil, relayRepair: nil
            )
            return next
        }

        /// Sleeps, then reports whether the task is still wanted.
        private static func pause(milliseconds: Int) async -> Bool {
            try? await Task.sleep(for: .milliseconds(milliseconds))
            return !Task.isCancelled
        }
    }
#endif
