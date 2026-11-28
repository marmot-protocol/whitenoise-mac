import AppKit
import SwiftUI

/// How a chat row shows that its chat is the open one. White Noise draws this itself, in
/// monochrome, rather than letting the sidebar paint the system accent (M-22).
nonisolated enum ChatRowSelectionAppearance: Equatable, Sendable {
    /// Not the open chat.
    case unselected
    /// The open chat while the chat list has keyboard focus in the key window: an ink fill
    /// (`fillPrimary`, black in Light and white in Dark) with the row's content inverted on it.
    case emphasized
    /// The open chat while focus is elsewhere (the composer, search, chat info) or the window is
    /// in the background: a quiet neutral fill, the row's content in its usual colors.
    case unemphasized

    /// Batch selection keeps the open chat quiet: its checkmarks are drawn in the same ink, and
    /// on an ink row they would disappear.
    static func resolve(
        isOpen: Bool,
        isListFocused: Bool,
        isWindowActive: Bool,
        isBatchSelectionActive: Bool
    ) -> Self {
        guard isOpen else { return .unselected }
        return isListFocused && isWindowActive && !isBatchSelectionActive ? .emphasized : .unemphasized
    }

    /// Whether the row's content sits on the ink fill and takes the paired content color.
    var isOnInk: Bool { self == .emphasized }
}

/// The open chat's rounded fill behind its row.
struct ChatRowSelectionBackground: View {
    let appearance: ChatRowSelectionAppearance

    var body: some View {
        switch appearance {
        case .unselected:
            Color.clear
        case .emphasized:
            RoundedRectangle(cornerRadius: MessagesLayout.chatRowSelectionCornerRadius, style: .continuous)
                .fill(WNColor.fillPrimary)
        case .unemphasized:
            // The system's own quiet selection gray, which is already neutral.
            RoundedRectangle(cornerRadius: MessagesLayout.chatRowSelectionCornerRadius, style: .continuous)
                .fill(Color(nsColor: .unemphasizedSelectedContentBackgroundColor))
        }
    }
}

/// Turns off the sidebar list's own selection drawing for the row it sits in, so the system
/// accent never shows under `ChatRowSelectionBackground`.
///
/// SwiftUI has no modifier for a `List`'s selection highlight on macOS, and the list's selection
/// has to stay: it owns arrow-key navigation (`ChatListRowClickPolicy`). The highlight is drawn by
/// the AppKit row view hosting the row, so this sets that row view's `selectionHighlightStyle` to
/// `.none`, which keeps selection and keyboard navigation and only stops the drawing. The table
/// itself is left alone: its style also decides the sidebar's row geometry. Each row carries one,
/// so a row view the table reuses is switched off again when the row lands in it.
struct NativeListSelectionHighlightSuppressor: NSViewRepresentable {
    func makeNSView(context: Context) -> SuppressingView {
        SuppressingView()
    }

    func updateNSView(_ nsView: SuppressingView, context: Context) {
        nsView.suppressEnclosingRowHighlight()
    }

    final class SuppressingView: NSView {
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            suppressEnclosingRowHighlight()
        }

        override func viewDidMoveToSuperview() {
            super.viewDidMoveToSuperview()
            suppressEnclosingRowHighlight()
        }

        /// A row view the table reuses, or parents after this view arrived, can have the table's
        /// style put back on it without this view moving, and `updateNSView` has no inputs to
        /// change. Layout runs whenever the row is placed or resized, so it re-checks there.
        override func layout() {
            super.layout()
            suppressEnclosingRowHighlight()
        }

        override func viewWillDraw() {
            super.viewWillDraw()
            suppressEnclosingRowHighlight()
        }

        /// Never takes a click: the row's button underneath does.
        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        func suppressEnclosingRowHighlight() {
            var ancestor = superview
            while let view = ancestor {
                if let rowView = view as? NSTableRowView {
                    if rowView.selectionHighlightStyle != .none {
                        rowView.selectionHighlightStyle = .none
                    }
                    return
                }
                if view is NSTableView { return }
                ancestor = view.superview
            }
        }
    }
}

extension View {
    /// A chat row's selection chrome: the inner padding, a whole-row click target, the app-drawn
    /// selection fill and, under it, the switch that keeps the list's own highlight off (M-22).
    func chatRowSelectionChrome(_ appearance: ChatRowSelectionAppearance) -> some View {
        padding(.horizontal, MessagesLayout.chatRowSelectionPadding)
            .contentShape(Rectangle())
            .background {
                ChatRowSelectionBackground(appearance: appearance)
                    .background { NativeListSelectionHighlightSuppressor() }
            }
    }
}

/// A selectable sidebar list built like the chat list: click a row or use the arrow keys with the
/// list focused for the ink fill, and click elsewhere for the quiet one.
private struct ChatRowSelectionPreviewList: View {
    @Environment(\.appearsActive) private var appearsActive
    @FocusState private var isListFocused: Bool
    @State private var openChatId: String? = ChatItem.samples.first?.id

    var body: some View {
        let chats = Array(ChatItem.samples.prefix(4))
        List(selection: $openChatId) {
            ForEach(chats) { chat in
                ChatRowContent(
                    chat: chat,
                    selectionAppearance: .resolve(
                        isOpen: chat.id == openChatId,
                        isListFocused: isListFocused,
                        isWindowActive: appearsActive,
                        isBatchSelectionActive: false
                    ),
                    showsSeparator: chat.id != openChatId && chat.id != chats.last?.id
                )
                .chatRowSelectionChrome(
                    .resolve(
                        isOpen: chat.id == openChatId,
                        isListFocused: isListFocused,
                        isWindowActive: appearsActive,
                        isBatchSelectionActive: false
                    )
                )
                .tag(chat.id)
                .listRowInsets(EdgeInsets())
                .listRowSeparator(.hidden)
            }
        }
        .listStyle(.sidebar)
        .focused($isListFocused)
    }
}

#Preview("Chat row selection") {
    ChatRowSelectionPreviewList()
        .frame(width: MessagesLayout.chatListColumnWidth)
}
