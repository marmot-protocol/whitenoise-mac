//
//  ComposeKeyboardNavigation.swift
//  whitenoise-mac
//
//  ↑ / ↓ / Return from a search field through its results, shared by the new-chat flow and the
//  draft translation's language chooser.
//

import AppKit
import SwiftUI

/// A key the compose field hands to its results while it has focus.
enum ComposeKeyboardKey {
    case up
    case down
    case enter
}

/// One row the compose field's ↑ / ↓ can reach, in on-screen order, with the action a click on
/// it runs.
struct ComposeKeyboardEntry {
    let id: String
    let action: () -> Void
}

/// ↑ / ↓ / Return from the compose field ("Name or npub") through its results, the way the
/// sidebar search moves through its matches: ↓ from the field reaches the first row, ↑ from the
/// first row gives the highlight back to the field, Return runs the reached row's own action. A key
/// with nothing to act on goes on to the field.
enum ComposeKeyboardNavigation {
    static func handle(
        _ key: ComposeKeyboardKey,
        entries: [ComposeKeyboardEntry],
        highlighted: inout String?
    ) -> Bool {
        let index = highlighted.flatMap { id in entries.firstIndex { $0.id == id } }
        if index == nil { highlighted = nil }
        switch key {
        case .down:
            guard !entries.isEmpty else { return false }
            let next = index.map { min($0 + 1, entries.count - 1) } ?? 0
            highlighted = entries[next].id
            return true
        case .up:
            guard let index else { return false }
            highlighted = index == 0 ? nil : entries[index - 1].id
            return true
        case .enter:
            guard let index else { return false }
            entries[index].action()
            return true
        }
    }
}

extension View {
    /// Let the field editor submit Return and keypad Enter, including after IME composition.
    /// Modified arrows and an input method’s candidate list keep their native key handling.
    func composeKeyboardKeys(_ handle: @escaping (ComposeKeyboardKey) -> Bool) -> some View {
        onKeyPress(keys: [.upArrow, .downArrow], phases: .down) { press in
            guard press.modifiers.intersection([.shift, .control, .option, .command]).isEmpty,
                (NSApp.keyWindow?.firstResponder as? NSTextView)?.hasMarkedText() != true
            else { return .ignored }
            return handle(press.key == .upArrow ? .up : .down) ? .handled : .ignored
        }
        .onSubmit { _ = handle(.enter) }
    }
}

extension EnvironmentValues {
    /// The compose row the field's ↑ / ↓ reached; it wears a thin outline.
    @Entry var composeKeyboardHighlightID: String?
}
