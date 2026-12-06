import AppKit
import SwiftUI

/// How a chat row shows that its chat is the open one. White Noise draws this itself, as one
/// quiet neutral fill, rather than letting the sidebar paint the system accent (M-22). The fill does
/// not change with focus: the open chat looks the same whether the list, the composer or another
/// window is active.
nonisolated enum ChatRowSelectionAppearance: Equatable, Sendable {
    /// Neither the open chat nor the row whose context menu is showing.
    case unselected
    /// The open chat.
    case selected
    /// The row a context menu was opened on, while that menu is showing: the selection's fill at
    /// half strength, so the menu's row is plainly marked without passing for the open chat
    /// (board round 2026-12-03d).
    case contextMenuTarget

    static func resolve(isOpen: Bool, isContextMenuTarget: Bool) -> Self {
        if isOpen { return .selected }
        return isContextMenuTarget ? .contextMenuTarget : .unselected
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
            RoundedRectangle(cornerRadius: MessagesLayout.chatRowSelectionCornerRadius, style: .continuous)
                .fill(Color(nsColor: Self.fill))
        case .contextMenuTarget:
            RoundedRectangle(cornerRadius: MessagesLayout.chatRowSelectionCornerRadius, style: .continuous)
                .fill(Color(nsColor: Self.fill).opacity(Self.contextMenuTargetOpacity))
        }
    }

    /// Half the selection's gray, as the owner asked for the row a menu is open on.
    static let contextMenuTargetOpacity: Double = 0.5

    /// A translucent tint rather than a solid gray, so the sidebar's glass and the rows scrolling
    /// under the toolbar show through it. On the sidebar it reads as the system's quiet selection
    /// gray (`unemphasizedSelectedContentBackgroundColor`): black at 7% in Light, white at 12% in
    /// Dark, where that gray is lighter than the sidebar.
    static let fill = NSColor(name: "ChatRowSelectionFill") { appearance in
        appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
            ? NSColor.white.withAlphaComponent(0.12)
            : NSColor.black.withAlphaComponent(0.07)
    }
}

/// A chat row's button: the label as it is, with no pressed state. The plain style dims the whole
/// label while the mouse is down, so a click made the row's title, preview, avatar and time blink;
/// the selection fill is the click's only feedback.
struct ChatRowButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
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
            guard let rowView = enclosingRowView else { return }
            if let tableView = rowView.superview as? NSTableView {
                TableContextMenuOutline.suppress(in: tableView)
            }
            guard rowView.selectionHighlightStyle != .none else { return }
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

/// Keeps AppKit's outline off the row a context menu was opened on. The row wears the quiet
/// selection fill for that instead (`ChatRowSelectionAppearance`), and the outline, drawn in the
/// accent over it, read as a focus ring on a list that never shows one.
///
/// AppKit has no switch for it: the table draws it in `drawContextMenuHighlightForRow:`. So the
/// list's own table gets a subclass, made once per table class at runtime, in which that method
/// draws nothing; every other table in the app is left as it is. If AppKit stops calling the
/// method, the outline comes back and nothing else changes. A table another observer has already
/// subclassed this way (key-value observing) is left alone.
@MainActor
private enum TableContextMenuOutline {
    private static let prefix = "WNNoContextMenuOutline_"
    private static let selector = NSSelectorFromString("drawContextMenuHighlightForRow:")

    /// Tables already looked at, so the row views' layout and draw passes that call this skip the
    /// class lookup after the first.
    private static let handled = NSHashTable<NSTableView>.weakObjects()

    static func suppress(in tableView: NSTableView) {
        guard !handled.contains(tableView) else { return }
        guard let current = object_getClass(tableView) else { return }
        let currentName = NSStringFromClass(current)
        if currentName.hasPrefix(prefix) {
            handled.add(tableView)
            return
        }
        // Under key-value observing the table is not marked handled, so a later pass tries again
        // once observation ends.
        guard !currentName.hasPrefix("NSKVONotifying_"), let method = class_getInstanceMethod(current, selector)
        else { return }
        guard let subclass = subclass(of: current, named: prefix + currentName, method: method) else { return }
        object_setClass(tableView, subclass)
        handled.add(tableView)
    }

    private static func subclass(of base: AnyClass, named name: String, method: Method) -> AnyClass? {
        if let existing = NSClassFromString(name) { return existing }
        guard let made = objc_allocateClassPair(base, name, 0) else { return nil }
        let drawNothing: @convention(block) (AnyObject, Int) -> Void = { _, _ in }
        class_addMethod(made, selector, imp_implementationWithBlock(drawNothing), method_getTypeEncoding(method))
        // `-class` still names the table's own class, as key-value observing's subclasses do, so
        // nothing that asks the table what it is sees the swap.
        let classSelector = NSSelectorFromString("class")
        if let classMethod = class_getInstanceMethod(base, classSelector) {
            let reportBase: @convention(block) (AnyObject) -> AnyClass = { _ in base }
            class_addMethod(made, classSelector, imp_implementationWithBlock(reportBase), method_getTypeEncoding(classMethod))
        }
        objc_registerClassPair(made)
        return made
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
            // Past the sidebar list's own row inset on both sides, so the avatar starts on the
            // traffic lights' leading edge and the fill keeps its padding outside that line.
            .padding(.horizontal, -MessagesLayout.chatRowFillOutset)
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
