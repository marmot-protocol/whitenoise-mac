import AppKit
import SwiftUI

/// Owns the responder/selection revision token and `.focusedSceneValue(\.conversationSearch, ...)`
/// in its own modifier scope so caret moves and AppKit focus notifications re-validate Edit ▸ Find
/// menu items without invalidating `ConversationView.body` or rebuilding the transcript rows.
struct ConversationSearchCommandModifier: ViewModifier {
    let accountID: String
    let chatID: String
    let model: ConversationSearchViewModel
    let open: () -> Void
    var hasMessages: Bool = true
    let useSelectionForFind: (String) -> Void

    @State private var selectionRevision = 0

    func body(content: Content) -> some View {
        content
            .focusedSceneValue(
                \.conversationSearch,
                ConversationSearchCommand(
                    accountID: accountID,
                    chatID: chatID,
                    model: model,
                    open: open,
                    hasMessages: hasMessages,
                    selectionRevision: selectionRevision,
                    selectedTextForFind: {
                        ConversationFindSelection.selectedQuery(from: NSApp.keyWindow?.firstResponder)
                    },
                    useSelectionForFind: useSelectionForFind
                )
            )
            .onReceive(NotificationCenter.default.publisher(for: NSTextView.didChangeSelectionNotification)) { _ in
                selectionRevision &+= 1
            }
            .onReceive(NotificationCenter.default.publisher(for: NSText.didBeginEditingNotification)) { _ in
                selectionRevision &+= 1
            }
            .onReceive(NotificationCenter.default.publisher(for: NSText.didEndEditingNotification)) { _ in
                selectionRevision &+= 1
            }
            .onReceive(NotificationCenter.default.publisher(for: NSWindow.didBecomeKeyNotification)) { _ in
                selectionRevision &+= 1
            }
            .onChange(of: chatID) { _, _ in
                selectionRevision &+= 1
            }
            .onChange(of: accountID) { _, _ in
                selectionRevision &+= 1
            }
    }
}
