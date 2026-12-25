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
        static let all: [DebugPart] = [DebugOnboarding.part, DebugRecovery.part, DebugLinking.part]
    }

    struct DebugPart {
        let title: String
        let sections: [DebugSection]
        /// Made-up values to paste while trying this part.
        var valuesToPaste: [DebugPasteValue] = []
        /// Whether its sheets can also be shown as real sheets, over a dimmed window.
        var hasSheets = false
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

    /// One state. Its name, such as "Sign In: wrong key", is what screenshots and issues call it, so
    /// every name is used once.
    struct DebugScreen: Identifiable {
        let title: String
        /// When someone would see it.
        let note: String
        /// The id the design council's state list uses for the same state.
        private(set) var councilID: String?
        private(set) var name: String
        let stage: @MainActor () -> AnyView
        var id: String { name }

        init<Content: View>(
            _ title: String, _ note: String, @ViewBuilder content: @escaping @MainActor () -> Content
        ) {
            self.title = title
            self.note = note
            name = title
            stage = { AnyView(content()) }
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

    extension EnvironmentValues {
        /// Whether a part that `hasSheets` shows them as real sheets.
        @Entry var debugUsesRealSheets = false
    }
#endif
