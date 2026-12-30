// coverage:ignore-file
//
//  DebugParts.swift
//
//  What Debug Screens lists: parts of the app, each made of sections, each made of states. A part
//  lives in its own folder; `DebugParts.all` is the only line that knows every part.
//

#if DEBUG
    import SwiftUI

    enum DebugParts {
        static let baseParts: [DebugPart] = [
            DebugOnboarding.part, DebugSidebarPart.part, DebugChatPart.part, DebugAgentsPart.part,
            DebugComposerPart.part, DebugChatInfoPart.part, DebugSheetsPart.part, DebugSettingsPart.part,
            DebugRecovery.part, DebugLinking.part, DebugLockPart.part,
        ]
        #if !DEBUG_SCREENS_MIX
            static let all = baseParts
        #endif
    }

    struct DebugPart {
        let title: String
        let sections: [DebugSection]
        /// Made-up values to paste while trying this part.
        var valuesToPaste: [DebugPasteValue] = []
    }

    struct DebugPasteValue: Identifiable {
        let title: String
        let value: String
        var id: String { title }
    }

    struct DebugSection {
        let title: String
        let screens: [DebugScreen]

        init(_ title: String, _ screens: [DebugScreen]) {
            self.title = title
            self.screens = screens.map { $0.named(in: title) }
        }
    }

    /// Where a state shows.
    enum DebugPlace {
        /// The window is the onboarding card.
        case card
        /// The card, with an alert on it.
        case cardWithAlert
        /// The recovery confirmation can be inline or in an alert, depending on the app version.
        case cardWithConfirmation
        /// The app's main window, with nothing over it but popovers and menus.
        case window
        /// The same, at the chats' size or the card's: going from one to the other takes the real window.
        case windowOfAnySize
        /// A sheet or an alert over the main window.
        case sheet
        /// The Settings window.
        case settings
        /// A sheet or an alert over the Settings window.
        case settingsSheet
    }

    struct DebugCheck {
        let place: DebugPlace
        let isReached: @MainActor (DebugApp) -> Bool
    }

    /// One state. Its name, such as "Sign In: wrong key", is what screenshots and issues call it, so
    /// every name is used once.
    struct DebugScreen: Identifiable {
        let title: String
        /// When someone would see it.
        let note: String
        /// What the app window shows for it.
        let scenario: DebugScenario
        /// Where it shows, and how to tell that the app is in it.
        private(set) var check: DebugCheck?
        /// The id the design council's state list uses for the same state.
        private(set) var councilID: String?
        private(set) var name: String
        var id: String { name }

        init(_ title: String, _ note: String, _ scenario: DebugScenario) {
            self.title = title
            self.note = note
            self.scenario = scenario
            name = title
        }

        /// Shows in `place` once `isReached` holds. The tests open the state and wait for both.
        func shows(
            in place: DebugPlace = .window, when isReached: @escaping @MainActor (DebugApp) -> Bool
        ) -> DebugScreen {
            var screen = self
            screen.check = DebugCheck(place: place, isReached: isReached)
            return screen
        }

        /// Wait for the failure before trying again. By default it stays on screen. A pane that
        /// hides it during the new attempt can check the retained failure in its model instead.
        func askingAgain(
            _ title: String, _ note: String, in place: DebugPlace = .window,
            failed: (@MainActor (DebugApp) -> Bool)? = nil,
            retainedFailure: (@MainActor (DebugApp) -> Bool)? = nil,
            asking: @escaping @MainActor (DebugApp) async -> Void,
            isAsking: @escaping @MainActor (DebugApp) -> Bool
        ) -> DebugScreen {
            var scene = scenario
            let hasFailed = failed ?? check?.isReached ?? { _ in false }
            scene.act = { [act = scenario.act] app in
                await act(app)
                await app.wait { hasFailed(app) }
                await asking(app)
            }
            let stillFailed = retainedFailure ?? hasFailed
            return DebugScreen(title, note, scene).shows(in: check?.place ?? place) { stillFailed($0) && isAsking($0) }
        }

        func council(_ id: String) -> DebugScreen {
            var screen = self
            screen.councilID = id
            return screen
        }

        fileprivate func named(in section: String) -> DebugScreen {
            var screen = self
            screen.name = "\(section): \(title)"
            return screen
        }
    }
#endif
