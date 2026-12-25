// coverage:ignore-file
//
//  DebugScreensController.swift
//
//  Which state is chosen, and taking the app window from one to the next.
//

#if DEBUG
    import AppKit
    import SwiftUI

    @Observable
    final class DebugScreensController {
        private(set) var selection: String?
        var search = ""
        /// Follows White Noise Dev's own until it is changed here.
        var appearance: AppearancePreference = .system {
            didSet { app?.workspace.appearancePreference = appearance }
        }
        /// What the app window shows. Nothing in between two states.
        private(set) var app: DebugApp?
        /// The app the Settings window belongs to, while it is open.
        private(set) var settingsApp: DebugApp?

        /// Where Next and Previous go on from, also after the app window was closed.
        @ObservationIgnored private var position: String?
        @ObservationIgnored private var openWindow: OpenWindowAction?
        @ObservationIgnored private var opening: Task<Void, Never>?
        @ObservationIgnored private weak var appOnScreen: DebugApp?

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

        func pickerDidAppear(openWindow: OpenWindowAction) {
            if self.openWindow == nil { appearance = Self.ownAppearance }
            self.openWindow = openWindow
        }

        var canChoose: Bool { openWindow != nil }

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
            let keepsPickerKey = DebugWindows.picker?.isKeyWindow == true && NSApp.currentEvent?.type == .keyDown
            let previous = opening
            previous?.cancel()
            opening = Task {
                await previous?.value
                await leave()
                guard !Task.isCancelled else { return }
                let next = DebugApp(scenario, appearance: appearance)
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
                DebugWindows.isAppHidden = true
                closeSettings()
                self.app = nil
                // The next state's sheet can't open while this one's is still there.
                for _ in 0..<40 {
                    try? await Task.sleep(for: .milliseconds(40))
                    if DebugWindows.app?.attachedSheet == nil { break }
                }
                if let window = DebugWindows.app, let sheet = window.attachedSheet { window.endSheet(sheet) }
                app.finish()
            }.value
        }

        private func show(_ next: DebugApp, keepingPickerKey: Bool) async {
            DebugWindows.isAppHidden = true
            app = next
            openWindow?(id: DebugAppWindow.id)
            await waitUntilSettled(next)
            guard !Task.isCancelled, app === next else { return }
            DebugWindows.isAppHidden = false
            DebugWindows.app?.makeKeyAndOrderFront(nil)
            installWindowActions(for: next)
            if let page = next.scenario.settingsPage { next.settings.open(at: page) }
            next.begin()
            guard keepingPickerKey else { return }
            try? await Task.sleep(for: .milliseconds(150))
            if !Task.isCancelled { DebugWindows.picker?.makeKey() }
        }

        /// The window takes the card's size, or gets the chats' back, over a few layout passes.
        private func waitUntilSettled(_ next: DebugApp) async {
            var frame = NSRect.null
            var steadyLooks = 0
            for _ in 0..<60 where steadyLooks < 4 {
                try? await Task.sleep(for: .milliseconds(40))
                guard !Task.isCancelled else { return }
                guard let window = DebugWindows.app, appOnScreen === next else { continue }
                steadyLooks = window.frame == frame ? steadyLooks + 1 : 0
                frame = window.frame
            }
        }

        // MARK: - The windows

        func appDidAppear(_ app: DebugApp) {
            appOnScreen = app
            app.window = DebugWindows.app
            // The app shows its window itself as it opens.
            DebugWindows.applyAppVisibility()
        }

        /// The app opens its windows by their usual ids, which are White Noise Dev's own.
        private func installWindowActions(for app: DebugApp) {
            app.settings.installPresentationActions(
                showSettings: { [weak self, weak app] in
                    guard let self, let app, self.app === app else { return }
                    settingsApp = app
                    openWindow?(id: DebugSettingsWindow.id)
                },
                showMain: { [weak self, weak app] in
                    guard let self, let app, self.app === app else { return }
                    openWindow?(id: DebugAppWindow.id)
                }
            )
        }

        func windowWillClose(_ window: NSWindow?) {
            guard let window else { return }
            if window === DebugWindows.settings { settingsApp = nil }
            guard window === DebugWindows.app else { return }
            opening?.cancel()
            closeSettings()
            app?.finish()
            app = nil
            selection = nil
            DebugWindows.appWindowDidClose()
            NativeAppearanceController.apply(Self.ownAppearance)
        }

        private func closeSettings() {
            guard let window = DebugWindows.settings, window.isVisible else { return }
            if let sheet = window.attachedSheet { window.endSheet(sheet) }
            window.close()
        }

        /// Undoes two things the app does as its views appear, whenever that is. It installs its usual
        /// window actions, and it hides the link-request sheet from screenshots. Here the codes are made
        /// up, and screenshots are the point.
        func keepWindowsReady() async {
            while !Task.isCancelled {
                if let app { installWindowActions(for: app) }
                for window in NSApp.windows where window.sharingType == .none && DebugWindows.owns(window) {
                    window.sharingType = .readOnly
                }
                try? await Task.sleep(for: .milliseconds(250))
            }
        }

        private static var ownAppearance: AppearancePreference {
            AppPreferencesStore.makeDefaultForCurrentProcess().appearancePreference
        }
    }
#endif
