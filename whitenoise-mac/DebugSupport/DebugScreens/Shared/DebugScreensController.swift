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
        var search = ""
        /// The app on screen. None in between two states.
        private(set) var app: DebugApp?
        /// The app's main window, and the list's.
        @ObservationIgnored weak var window: NSWindow?
        @ObservationIgnored weak var picker: NSWindow?

        /// The next state starts in the appearance and the language of the last one, and the first in
        /// White Noise Dev's.
        private var chosenAppearance: AppearancePreference
        @ObservationIgnored private var language: AppLanguage
        /// Where Next and Previous go on from, also after the app window was closed.
        @ObservationIgnored private var position: String?
        @ObservationIgnored private var openWindow: OpenWindowAction?
        @ObservationIgnored private var opening: Task<Void, Never>?
        @ObservationIgnored private var tidying: Task<Void, Never>?
        /// Its own, because a view stops listening once its window is closed.
        @ObservationIgnored private var closing: AnyCancellable?
        @ObservationIgnored private weak var appOnScreen: DebugApp?

        init() {
            // Only read: these are White Noise Dev's own.
            let defaults = UserDefaults.standard
            chosenAppearance =
                defaults.string(forKey: AppPreferencesStore.Key.appearancePreference)
                .flatMap(AppearancePreference.init(rawValue:)) ?? .system
            language = AppLanguage.resolved(rawValue: defaults.string(forKey: AppLanguage.storageKey))
        }

        var appearance: AppearancePreference {
            get { app?.workspace.appearancePreference ?? chosenAppearance }
            set {
                chosenAppearance = newValue
                app?.workspace.appearancePreference = newValue
            }
        }

        // MARK: - The list

        /// The parts, narrowed to the states whose name or note has every word searched for.
        var shownParts: [DebugPart] {
            let words = search.split(separator: " ")
            guard !words.isEmpty else { return DebugParts.all }
            return DebugParts.all.compactMap { part -> DebugPart? in
                let sections = part.sections.compactMap { section -> DebugSection? in
                    let screens = section.screens.filter { screen in
                        words.allSatisfy {
                            "\(part.title) \(screen.name) \(screen.councilID ?? "") \(screen.note)"
                                .localizedStandardContains($0)
                        }
                    }
                    return screens.isEmpty ? nil : DebugSection(section.title, screens)
                }
                return sections.isEmpty ? nil : DebugPart(title: part.title, sections: sections)
            }
        }

        var selectedPart: DebugPart? {
            DebugParts.all.first { $0.sections.contains { $0.screens.contains { $0.id == selection } } }
        }

        var selectedScreen: DebugScreen? {
            selectedPart?.sections.lazy.flatMap(\.screens).first { $0.id == selection }
        }

        // MARK: - Choosing a state

        func select(_ id: String?) {
            guard let id, id != selection else { return }
            selection = id
            position = id
            startOver()
        }

        func move(_ offset: Int) {
            let ids = shownParts.flatMap(\.sections).flatMap(\.screens).map(\.id)
            guard !ids.isEmpty else { return }
            let current = position.flatMap { ids.firstIndex(of: $0) }
            select(ids[current.map { ($0 + offset + ids.count) % ids.count } ?? 0])
        }

        /// Opens the chosen state from its beginning.
        func startOver() {
            guard let scenario = selectedScreen?.scenario else { return }
            // Moving through the list with the arrow keys: they go on moving through it.
            let keepsPickerKey = picker?.isKeyWindow == true && NSApp.currentEvent?.type == .keyDown
            let previous = opening
            previous?.cancel()
            opening = Task {
                await previous?.value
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
            openWindow?(id: whitenoise_macApp.mainWindowID)
            await waitUntilSettled(next)
            if case .launching(failure: nil) = next.scenario.start {
                // The app keeps its window unseen for the first second of a launch without a profile.
                try? await Task.sleep(for: .seconds(1))
            }
            guard !Task.isCancelled, app === next else { return }
            setVisible(true)
            if keepingPickerKey {
                window?.orderFront(nil)
            } else {
                window?.makeKeyAndOrderFront(nil)
            }
            if let page = next.scenario.settingsPage { next.settings.open(at: page) }
            next.begin()
            // A sheet or Settings takes the keys as it opens, some a moment later than others.
            for _ in 0..<8 where keepingPickerKey {
                try? await Task.sleep(for: .milliseconds(150))
                let wasClicked = NSApp.currentEvent?.type == .leftMouseDown || NSApp.currentEvent?.type == .leftMouseUp
                guard !Task.isCancelled, NSApp.isActive, !wasClicked else { return }
                picker?.makeKey()
            }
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
            move(0)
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
                if let app { closeOtherWindows(of: app) }
                app?.finish()
                app = nil
                selection = nil
            }
            guard closed === window || closed === picker else { return }
            Task {
                // Closing has to end first. A window in the Dock isn't visible, but it is open.
                await Task.yield()
                let isOpen = [window, picker].contains { $0?.isVisible == true || $0?.isMiniaturized == true }
                if !isOpen { NSApp.terminate(nil) }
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
            guard app.settings.isPresented, let window = SettingsWindowIdentity.window else { return }
            if let sheet = window.attachedSheet { window.endSheet(sheet) }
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
