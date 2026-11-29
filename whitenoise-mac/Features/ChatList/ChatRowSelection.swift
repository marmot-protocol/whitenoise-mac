import AppKit
import SwiftUI

/// How a chat row shows that its chat is the open one. White Noise draws this itself, as one
/// quiet neutral fill, rather than letting the sidebar paint the system accent (M-22). The fill does
/// not change with focus: the open chat looks the same whether the list, the composer or another
/// window is active.
nonisolated enum ChatRowSelectionAppearance: Equatable, Sendable {
    /// Neither the open chat nor the row whose context menu is showing.
    case unselected
    /// The open chat, or the row a context menu was opened on while that menu is showing.
    case selected

    static func resolve(isOpen: Bool, isContextMenuTarget: Bool) -> Self {
        isOpen || isContextMenuTarget ? .selected : .unselected
    }
}

/// The open chat's rounded fill behind its row.
struct ChatRowSelectionBackground: View {
    let appearance: ChatRowSelectionAppearance

    var body: some View {
        switch appearance {
        case .unselected:
            Color.clear
        case .selected:
            // The system's own quiet selection gray, which is already neutral.
            RoundedRectangle(cornerRadius: MessagesLayout.chatRowSelectionCornerRadius, style: .continuous)
                .fill(Color(nsColor: .unemphasizedSelectedContentBackgroundColor))
        }
    }
}

/// Turns off the sidebar list's own selection drawing for the row it sits in, so the system
/// accent never shows under `ChatRowSelectionBackground`, and reports when a context menu is
/// showing for that row, so the row can wear the same quiet fill instead of the list's accent
/// outline.
///
/// SwiftUI has no modifier for a `List`'s selection highlight on macOS, and the list's selection
/// has to stay: it owns arrow-key navigation (`ChatListRowClickPolicy`). The highlight is drawn by
/// the AppKit row view hosting the row, so this sets that row view's `selectionHighlightStyle` to
/// `.none`, which keeps selection and keyboard navigation and only stops the drawing. The table
/// itself is left alone: its style also decides the sidebar's row geometry. Each row carries one,
/// so a row view the table reuses is switched off again when the row lands in it.
///
/// SwiftUI has no callback for a context menu opening either. While a row's context menu is up,
/// the table reports that row as its `clickedRow`, so this watches menus begin and end tracking and
/// compares that row with its own.
struct NativeListSelectionHighlightSuppressor: NSViewRepresentable {
    /// Called with `true` when a context menu opens on this row and `false` when it closes.
    var onContextMenuTargetChange: (Bool) -> Void = { _ in }

    func makeNSView(context: Context) -> SuppressingView {
        let view = SuppressingView()
        view.onContextMenuTargetChange = onContextMenuTargetChange
        return view
    }

    func updateNSView(_ nsView: SuppressingView, context: Context) {
        nsView.onContextMenuTargetChange = onContextMenuTargetChange
        nsView.suppressEnclosingRowHighlight()
    }

    final class SuppressingView: NSView {
        var onContextMenuTargetChange: ((Bool) -> Void)?
        private var isContextMenuTarget = false
        private var menuObservers: [NSObjectProtocol] = []

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            suppressEnclosingRowHighlight()
            if window == nil {
                stopObservingMenus()
                setContextMenuTarget(false)
            } else if menuObservers.isEmpty {
                startObservingMenus()
            }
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

        isolated deinit {
            stopObservingMenus()
        }

        func suppressEnclosingRowHighlight() {
            guard let rowView = enclosingRowView, rowView.selectionHighlightStyle != .none else { return }
            rowView.selectionHighlightStyle = .none
        }

        private var enclosingRowView: NSTableRowView? {
            var ancestor = superview
            while let view = ancestor {
                if let rowView = view as? NSTableRowView { return rowView }
                if view is NSTableView { return nil }
                ancestor = view.superview
            }
            return nil
        }

        private func startObservingMenus() {
            let center = NotificationCenter.default
            menuObservers = [
                center.addObserver(forName: NSMenu.didBeginTrackingNotification, object: nil, queue: .main) {
                    [weak self] _ in
                    MainActor.assumeIsolated { self?.menuDidBeginTracking() }
                },
                center.addObserver(forName: NSMenu.didEndTrackingNotification, object: nil, queue: .main) {
                    [weak self] _ in
                    MainActor.assumeIsolated { self?.setContextMenuTarget(false) }
                },
            ]
        }

        private func stopObservingMenus() {
            menuObservers.forEach(NotificationCenter.default.removeObserver)
            menuObservers = []
        }

        /// Only a menu opened by a secondary click counts, so a toolbar or filter menu opened while
        /// the table still remembers an earlier click never marks a row.
        private func menuDidBeginTracking() {
            guard let event = NSApp.currentEvent,
                event.type == .rightMouseDown
                    || (event.type == .leftMouseDown && event.modifierFlags.contains(.control)),
                let rowView = enclosingRowView,
                let tableView = rowView.superview as? NSTableView
            else { return }
            let row = tableView.row(for: rowView)
            setContextMenuTarget(row >= 0 && row == tableView.clickedRow)
        }

        private func setContextMenuTarget(_ isTarget: Bool) {
            guard isTarget != isContextMenuTarget else { return }
            isContextMenuTarget = isTarget
            onContextMenuTargetChange?(isTarget)
        }
    }
}

extension View {
    /// A chat row's selection chrome: the inner padding, a whole-row click target, the app-drawn
    /// selection fill and, under it, the switch that keeps the list's own highlight off (M-22).
    func chatRowSelectionChrome(
        _ appearance: ChatRowSelectionAppearance,
        onContextMenuTargetChange: @escaping (Bool) -> Void = { _ in }
    ) -> some View {
        padding(.horizontal, MessagesLayout.chatRowSelectionPadding)
            .contentShape(Rectangle())
            .background {
                ChatRowSelectionBackground(appearance: appearance)
                    .background {
                        NativeListSelectionHighlightSuppressor(
                            onContextMenuTargetChange: onContextMenuTargetChange
                        )
                    }
            }
    }
}

/// A selectable sidebar list built like the chat list: click a row, use the arrow keys, or open a
/// row's context menu to see the quiet fill.
private struct ChatRowSelectionPreviewList: View {
    @State private var openChatId: String? = ChatItem.samples.first?.id
    @State private var contextMenuChatId: String?

    var body: some View {
        let chats = Array(ChatItem.samples.prefix(4))
        List(selection: $openChatId) {
            ForEach(chats) { chat in
                let appearance = ChatRowSelectionAppearance.resolve(
                    isOpen: chat.id == openChatId,
                    isContextMenuTarget: chat.id == contextMenuChatId
                )
                ChatRowContent(chat: chat)
                    .chatRowSelectionChrome(appearance) { isTarget in
                        if isTarget {
                            contextMenuChatId = chat.id
                        } else if contextMenuChatId == chat.id {
                            contextMenuChatId = nil
                        }
                    }
                    .contextMenu {
                        Button(String("Pin")) {}
                    }
                    .tag(chat.id)
                    .listRowInsets(EdgeInsets())
                    .listRowSeparator(.hidden)
            }
        }
        .listStyle(.sidebar)
    }
}

#Preview("Chat row selection") {
    ChatRowSelectionPreviewList()
        .frame(width: MessagesLayout.chatListColumnWidth)
}
