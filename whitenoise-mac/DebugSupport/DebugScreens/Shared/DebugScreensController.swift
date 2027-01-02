// coverage:ignore-file
//
//  DebugScreensController.swift
//
//  Which state is chosen, and taking the app window from one to the next.
//

#if DEBUG
    import AppKit
    import Combine
    import SwiftUI

    @Observable
    final class DebugScreensController {
        private(set) var selection: String?
        let versions = DebugVersions()
        private var handoff = DebugHandoff.incoming()
        private(set) var choosingInitialState = true
        var changingVersion: Bool { choosingInitialState || handoff != nil || versions.switching }
        private(set) var visibleState: String?
        @ObservationIgnored private weak var presentedWindow: NSWindow?

        var visibleForReview: String? {
            guard let visibleState, let presentedWindow, presentedWindow.isVisible, !presentedWindow.isMiniaturized,
                presentedWindow.alphaValue > 0, presentedWindow.attachedSheet == nil,
                presentedWindow.occlusionState.contains(.visible)
            else { return nil }
            return visibleState
        }
        let board: DebugReviewBoard
        let annotations: DebugAnnotationSession
        var locked: Bool { changingVersion || annotations.busy }
        var browser: DebugBrowser { board.browser }
        var theme: String {
            switch appearance {
            case .dark: return "dark"
            case .light: return "light"
            case .system:
                return NSApp.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? "dark" : "light"
            }
        }

        func toggleAppearance() {
            guard !locked else { return }
            appearance = theme == "dark" ? .light : .dark
        }
        /// The app on screen. None in between two states.
        private(set) var app: DebugApp?
        /// The app's main window, and the list's.
        @ObservationIgnored weak var window: NSWindow?
        @ObservationIgnored weak var picker: NSWindow?

        /// The next state starts in the appearance and the language of the last one, and the first in
        /// White Noise Dev's.
        private var chosenAppearance: AppearancePreference
        @ObservationIgnored private var language: AppLanguage
        @ObservationIgnored private var openWindow: OpenWindowAction?
        @ObservationIgnored private let cover = DebugFixtureCover()
        @ObservationIgnored private var readiness: Task<Void, Never>?
        @ObservationIgnored private var opening: Task<Void, Never>?
        @ObservationIgnored private var tidying: Task<Void, Never>?
        /// Its own, because a view stops listening once its window is closed.
        @ObservationIgnored private var closing: AnyCancellable?
        @ObservationIgnored private weak var appOnScreen: DebugApp?

        init() {
            board = DebugReviewBoard(root: DebugDesignFiles.root, build: versions.current)
            annotations = DebugAnnotationSession(board: board)
            // Only read: these are White Noise Dev's own.
            let defaults = UserDefaults.standard
            chosenAppearance =
                defaults.string(forKey: AppPreferencesStore.Key.appearancePreference)
                .flatMap(AppearancePreference.init(rawValue:)) ?? .system
            language = AppLanguage.resolved(rawValue: defaults.string(forKey: AppLanguage.storageKey))
            if let raw = handoff?.language { language = AppLanguage.resolved(rawValue: raw) }
            if let raw = handoff?.appearance, let choice = AppearancePreference(rawValue: raw) {
                chosenAppearance = choice
            }
            browser.configureChanges(from: versions)
            browser.onSelect = { [weak self] in self?.select($0) }
            board.refresh()
        }

        var sessionLanguage: AppLanguage {
            guard let app, app.workspace.languagePreference != app.scenario.language else { return language }
            return app.workspace.languagePreference
        }

        var appearance: AppearancePreference {
            get { app?.workspace.appearancePreference ?? chosenAppearance }
            set {
                chosenAppearance = newValue
                app?.workspace.appearancePreference = newValue
                if app == nil, DebugDesignFiles.root != nil { NativeAppearanceController.apply(newValue) }
            }
        }

        // MARK: - The list

        var selectedPart: DebugPart? {
            DebugParts.all.first { $0.sections.contains { $0.screens.contains { $0.id == selection } } }
        }

        var selectedScreen: DebugScreen? {
            selectedPart?.sections.lazy.flatMap(\.screens).first { $0.id == selection }
        }

        // MARK: - Choosing a state

        func select(_ id: String?) {
            guard !versions.switching, handoff == nil || selection == nil, let id, id != selection else { return }
            annotations.detach()
            selection = id
            if browser.active != id { browser.reveal(id) }
            guard selectedScreen != nil else {
                resetReadiness()
                let previous = opening
                previous?.cancel()
                opening = Task {
                    await previous?.value
                    await leave()
                    if !Task.isCancelled {
                        cover.clear()
                        window?.orderOut(nil)
                    }
                }
                return
            }
            startOver()
        }

        func move(_ offset: Int) {
            guard !locked else { return }
            browser.move(offset)
        }

        // Start Over may keep the same name while the old fixture is still settling.
        private func resetReadiness() {
            readiness?.cancel()
            readiness = nil
            visibleState = nil
            presentedWindow = nil
        }

        /// Opens the chosen state from its beginning.
        func startOver() {
            guard !versions.switching, let scenario = selectedScreen?.scenario else { return }
            // A fresh click must not acknowledge a handoff for a state that never appeared.
            if let target = handoff?.state, target != selection,
                DebugParts.all.flatMap(\.sections).flatMap(\.screens).contains(where: { $0.id == target })
            {
                return
            }
            // Moving through the list with the arrow keys: they go on moving through it.
            annotations.detach()
            let keepsPickerKey = picker?.isKeyWindow == true
            resetReadiness()
            let previous = opening
            previous?.cancel()
            opening = Task {
                await previous?.value
                guard !Task.isCancelled else { return }
                // Rapid arrow presses reuse the same cover. The last selection owns its removal.
                if let window, let app {
                    await cover.hold(window, settings: app.settingsWindow, media: app.mediaLibraryWindow)
                    guard !Task.isCancelled else { return }
                    setVisible(false)
                }
                guard !Task.isCancelled else { return }
                await leave()
                guard !Task.isCancelled else { return }
                let next = DebugApp(scenario, appearance: chosenAppearance, language: language)
                // Words made outside a view follow the open app's language, as `AppLaunchConfiguration`
                // sets it up.
                AppLanguage.setDefaults(next.workspace.preferences.defaults)
                await next.open()
                guard !Task.isCancelled else {
                    next.finish()
                    return
                }
                // The appearance command stays available while the new fixture opens.
                if next.workspace.appearancePreference != chosenAppearance {
                    next.workspace.appearancePreference = chosenAppearance
                }
                await show(next, keepingPickerKey: keepsPickerKey)
            }
        }

        private func leave() async {
            // Not the caller's own task, which another choice may have cancelled: this always ends.
            await Task {
                guard let app else { return }
                setVisible(false)
                closeOtherWindows(of: app)
                chosenAppearance = app.workspace.appearancePreference
                // A state in a language of its own doesn't choose it for the next one.
                if app.workspace.languagePreference != app.scenario.language {
                    language = app.workspace.languagePreference
                }
                self.app = nil
                // The next state's sheet can't open while this one's is still there.
                for _ in 0..<40 {
                    try? await Task.sleep(for: .milliseconds(40))
                    if window?.attachedSheet == nil { break }
                }
                if let window, let sheet = window.attachedSheet { window.endSheet(sheet) }
                if let window, let size = app.sizeBefore {
                    let top = window.frame.maxY
                    window.setContentSize(size)
                    window.setFrameTopLeftPoint(NSPoint(x: window.frame.minX, y: top))
                }
                app.finish()
            }.value
        }

        private func show(_ next: DebugApp, keepingPickerKey: Bool) async {
            setVisible(false)
            app = next
            // Reopening a visible window orders it in front of the outgoing picture.
            if window?.isVisible != true || window?.isMiniaturized == true {
                openWindow?(id: whitenoise_macApp.mainWindowID)
            }
            await waitUntilSettled(next)
            guard !Task.isCancelled, app === next else { return }
            if case .launching(failure: nil) = next.scenario.start {
                // The splash can restore its own alpha. Take the settled window off screen
                // until the normal reveal below, so it cannot show around a smaller cover.
                window?.orderOut(nil)
                try? await Task.sleep(for: .seconds(1))
                // A replacement should reuse this window without openWindow taking the picker's keys.
                if Task.isCancelled, app === next, selectedScreen != nil {
                    setVisible(false)
                    window?.order(.below, relativeTo: 0)
                }
            }
            guard !Task.isCancelled, app === next else { return }
            // Keep the messenger behind the picture until Settings opens.
            setVisible(false)
            if keepingPickerKey, let picker, picker.isVisible, !picker.isMiniaturized {
                window?.orderFront(nil)
                picker.makeKey()
            } else {
                window?.makeKeyAndOrderFront(nil)
            }
            window?.displayIfNeeded()
            if let page = next.scenario.settingsPage {
                next.settings.open(at: page)
                for _ in 0..<20 where next.settingsWindow?.isVisible != true {
                    try? await Task.sleep(for: .milliseconds(16))
                    guard !Task.isCancelled, app === next else { return }
                    setVisible(false)
                }
            }
            setVisible(true)
            cover.clear()
            next.begin()
            readiness = Task { [weak self, weak next] in
                guard let self, let next else { return }
                await self.waitForFixture(next)
            }
            // A sheet or Settings takes the keys as it opens, some a moment later than others.
            for _ in 0..<8 where keepingPickerKey {
                try? await Task.sleep(for: .milliseconds(150))
                guard !Task.isCancelled, NSApp.isActive, let picker, picker.isVisible, !picker.isMiniaturized
                else { return }
                if let event = NSApp.currentEvent, event.window !== picker,
                    [.leftMouseDown, .leftMouseUp, .rightMouseDown, .rightMouseUp].contains(event.type)
                {
                    return
                }
                // Some fixtures explicitly focus the main window to present a transient
                // filter or a search field. Taking focus back would dismiss that state.
                guard let key = NSApp.keyWindow else { continue }
                if key.sheetParent != nil || key === next.settingsWindow || key === next.mediaLibraryWindow {
                    picker.makeKey()
                }
            }
        }

        /// Some fixtures deliberately hold an operation forever. Wait for its visible result once,
        /// then let the designer use the window freely.
        private func waitForFixture(_ next: DebugApp) async {
            guard let screen = selectedScreen else { return }
            let section = selectedPart?.sections.first { $0.screens.contains { $0.id == screen.name } }?.title ?? ""
            let check = DebugReadiness.check(for: screen, in: section)
            var steady = 0
            for _ in 0..<400 {
                try? await Task.sleep(for: .milliseconds(50))
                guard !Task.isCancelled, app === next, screen.name == selection, isVisible, !next.isFinished else {
                    return
                }
                let presented =
                    switch check.place {
                    case .card, .window, .windowOfAnySize: window?.attachedSheet == nil
                    case .sheet, .cardWithAlert: window?.attachedSheet != nil
                    case .cardWithConfirmation: true  // The state checks for the active confirmation control.
                    case .settings: next.settingsWindow?.isVisible == true && next.settingsWindow?.attachedSheet == nil
                    case .settingsSheet: next.settingsWindow?.attachedSheet != nil
                    }
                steady = window?.isVisible == true && presented && check.isReached(next) ? steady + 1 : 0
                if steady >= 6 {
                    let target: NSWindow?
                    switch check.place {
                    case .sheet, .cardWithAlert: target = window?.attachedSheet
                    case .settings: target = next.settingsWindow
                    case .settingsSheet: target = next.settingsWindow?.attachedSheet
                    default: target = next.mediaLibrary.isPresented ? next.mediaLibraryWindow : window
                    }
                    guard let target, target.isVisible else { continue }
                    var front = target
                    while let sheet = front.attachedSheet { front = sheet }
                    presentedWindow = front
                    visibleState = screen.name
                    handoff?.acknowledge()
                    handoff = nil
                    return
                }
            }
            let message = "This state didn’t finish opening. Try Start Over."
            versions.notice = message
            handoff?.fail(message)
        }

        /// The window takes the card's size, or gets the chats' back, over a few layout passes.
        private func waitUntilSettled(_ next: DebugApp) async {
            var frame = NSRect.null
            var steadyLooks = 0
            for _ in 0..<150 where steadyLooks < 10 {
                try? await Task.sleep(for: .milliseconds(16))
                guard !Task.isCancelled else { return }
                // The app shows its window itself as it opens.
                setVisible(false)
                guard let window, appOnScreen === next else { continue }
                steadyLooks = window.frame == frame ? steadyLooks + 1 : 0
                frame = window.frame
            }
        }

        // MARK: - The windows

        /// The main window is on screen, at launch or again after it was closed.
        func windowDidAppear(openWindow: OpenWindowAction) {
            let isLaunch = self.openWindow == nil
            self.openWindow = openWindow
            guard isLaunch else { return }
            openWindow(id: DebugPickerView.id)
            tidying = Task { await keepWindowsTidy() }
            closing = NotificationCenter.default.publisher(for: NSWindow.willCloseNotification)
                .sink { [weak self] in self?.windowWillClose($0.object as? NSWindow) }
            Task {
                if !board.notes.fixCommits.isEmpty {
                    await versions.refresh(fixes: board.notes.fixCommits, initial: true)
                    board.refresh(included: versions.list?.included)
                }
                chooseInitialState()
                choosingInitialState = false
            }
        }

        private func chooseInitialState() {
            let names = DebugParts.all.flatMap(\.sections).flatMap(\.screens).map(\.name)
            var known = Set<String>()
            if let duplicate = names.first(where: { !known.insert($0).inserted }) {
                let message = "Two states have the same name: \(duplicate). Check the branch fixtures."
                versions.notice = message
                handoff?.fail(message)
                return
            }
            defer {
                if let handoff {
                    browser.search = handoff.search ?? ""
                    browser.selectedAreas = (handoff.areas ?? []).intersection(browser.areas)
                    browser.comments = handoff.comments ?? .all
                    if let reviews = handoff.reviews {
                        browser.reviews = reviews
                    } else if handoff.filter == "Ready to Check" {
                        browser.reviews = [.ready]
                    } else if handoff.filter == "What’s Left" {
                        browser.reviews = [.unreviewed, .needsWork, .ready]
                    }
                    browser.changedOnly = browser.changed != nil && handoff.changedOnly == true
                    board.thisBranchOnly = handoff.thisBranchOnly == true
                    if let selection, browser.ordered.contains(selection) { browser.reveal(selection) }
                }
            }
            if let target = handoff?.state {
                if known.contains(target) {
                    select(target)
                    return
                }
                versions.notice = "“\(target)” isn’t in this version."
                let section = target.prefix { $0 != ":" } + ": "
                if let nearby = names.first(where: { $0.hasPrefix(section) }) {
                    select(nearby)
                    return
                }
            }
            let first = browser.ordered.first { known.contains($0) && browser.rows[$0]?.settled != true }
            if let name = first ?? names.first { select(name) }
        }

        func appDidAppear(_ app: DebugApp) {
            appOnScreen = app
            app.window = window
            // The app shows its window itself as it opens.
            setVisible(isVisible)
        }

        private func windowWillClose(_ closed: NSWindow?) {
            guard let closed else { return }
            if closed === window {
                opening?.cancel()
                cover.clear()
                if let app { closeOtherWindows(of: app) }
                app?.finish()
                app = nil
                selection = nil
                browser.selected = []
                resetReadiness()
            }
            guard closed === window || closed === picker else { return }
            annotations.detach()
            Task {
                // Closing has to end first. A window in the Dock isn't visible, but it is open.
                await Task.yield()
                let isOpen = [window, picker].contains { $0?.isVisible == true || $0?.isMiniaturized == true }
                // The selected launch window can also be ordered out briefly while it opens.
                if !isOpen, selectedScreen == nil { NSApp.terminate(nil) }
            }
        }

        /// Whether the app window can be seen, which it can't while it goes from one state to the next.
        @ObservationIgnored private var isVisible = true

        private func setVisible(_ isVisible: Bool) {
            self.isVisible = isVisible
            guard let window else { return }
            for window in sequence(first: window, next: \.attachedSheet) { window.alphaValue = isVisible ? 1 : 0 }
        }

        private func closeOtherWindows(of app: DebugApp) {
            app.mediaLibrary.close()
            app.removeDeviceSheetAnchor()
            guard app.settings.isPresented, let window = SettingsWindowIdentity.window else { return }
            if let sheet = window.attachedSheet {
                if let confirmation = sheet.attachedSheet { sheet.endSheet(confirmation) }
                window.endSheet(sheet)
            }
            window.close()
        }

        private func keepWindowsTidy() async {
            while !Task.isCancelled {
                for window in NSApp.windows where window.sharingType == .none {
                    // The app keeps the codes in the link sheet out of screenshots. Here they are made up,
                    // and screenshots are the point.
                    window.sharingType = .readOnly
                }
                if let settings = SettingsWindowIdentity.window { Self.leaveNoPlace(of: settings) }
                try? await Task.sleep(for: .milliseconds(250))
            }
        }

        /// Settings has no id of its own to keep its place under, unlike the other windows: macOS would move
        /// White Noise Dev's.
        static func leaveNoPlace(of settings: NSWindow) {
            if !settings.frameAutosaveName.isEmpty { settings.setFrameAutosaveName("") }
        }
    }
#endif
