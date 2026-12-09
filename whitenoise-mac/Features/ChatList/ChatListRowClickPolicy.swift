import AppKit
import Foundation

/// Action produced by clicking a row in the chat sidebar while keeping the open chat distinct from
/// a multi-selection (`ChatListSelectionViewModel`).
nonisolated enum ChatListRowClickAction: Equatable, Sendable {
    /// A plain click: open the chat, ending any multi-selection.
    case openChat
    /// ⌘-click with nothing selected: select the open chat and this one.
    case beginSelection
    /// ⌘-click inside a selection: add or remove this chat.
    case toggleSelection
    case extendSelection(defaultAnchor: String?)
}

/// Pure click and native `List(selection:)` routing rules for the chat sidebar (N03, M-47).
///
/// The chat list selects as Finder and Mail do: a plain click opens one chat, ⌘-click adds or
/// removes a chat, and ⇧-click selects the range from the open chat (or the last clicked row).
/// There is no separate selection mode: a plain click, or Escape, puts the list back to one open
/// chat. SwiftUI's single-selection `List(selection: Binding<String?>)` cannot do the ⌘ and ⇧
/// clicks on macOS, so row clicks route through this policy while `List(selection:)` owns
/// keyboard arrow navigation when nothing is multi-selected. The row draws the selection itself
/// (M-22).
nonisolated enum ChatListRowClickPolicy {
    static func action(
        modifiers: NSEvent.ModifierFlags,
        isBatchSelectionActive: Bool,
        openChatId: String?
    ) -> ChatListRowClickAction {
        if modifiers.contains(.shift) {
            return .extendSelection(defaultAnchor: openChatId)
        }
        if modifiers.contains(.command) {
            return isBatchSelectionActive ? .toggleSelection : .beginSelection
        }
        return .openChat
    }

    /// Whether a native `List(selection:)` update (such as arrow-key navigation or a plain click)
    /// should open a chat. Suppressed while batch selection is active, while Command or Shift is
    /// held (so modifier-clicks never open a chat or overwrite the Shift range anchor before the
    /// row handler runs), or when the list attempts to clear selection to `nil`.
    static func shouldApplyNativeListSelection(
        newId: String?,
        currentOpenChatId: String?,
        isBatchSelectionActive: Bool,
        modifiers: NSEvent.ModifierFlags = []
    ) -> Bool {
        guard !isBatchSelectionActive,
            !modifiers.contains(.command),
            !modifiers.contains(.shift),
            let newId,
            newId != currentOpenChatId
        else { return false }
        return true
    }

    /// Preserves sidebar keyboard focus when opening a chat via arrow-key navigation in the
    /// sidebar `List`, while still focusing the composer for pointer clicks and explicit opens.
    ///
    /// Decided on the input event that opened the chat, not only on the first responder: the
    /// rows handle clicks themselves, so a click on a row leaves the sidebar table first
    /// responder after earlier arrow-key navigation, and a responder check alone would keep the
    /// caret out of the composer for every later click. Only a keyboard open while a
    /// non-transcript table holds focus (arrowing through the list) keeps it there.
    ///
    /// A chat opened while a single-line field is being edited (the sidebar search, the New Chat
    /// picker, Find) leaves the caret in that field (M-42); explicit Reply and Edit still focus.
    @MainActor
    static func shouldFocusComposerOnChatOpen(
        firstResponder: NSResponder?,
        openingEventType: NSEvent.EventType?
    ) -> Bool {
        if let editor = firstResponder as? NSTextView, editor.isFieldEditor { return false }
        guard let openingEventType, isKeyboard(openingEventType) else { return true }
        guard let tableView = firstResponder as? NSTableView else { return true }
        return tableView.accessibilityIdentifier() == "conversation.transcript"
    }

    /// Whether an event is a keystroke rather than a pointer action. Key-up counts too: the
    /// opening can be observed after the key that caused it is released.
    static func isKeyboard(_ type: NSEvent.EventType) -> Bool {
        type == .keyDown || type == .keyUp
    }
}
