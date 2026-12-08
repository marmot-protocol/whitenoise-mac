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

/// Each sidebar owns its menu anchors. A keyboard or accessibility request targets the same row
/// as a secondary click, without consulting the table's last clicked row.
@MainActor
@Observable
final class ChatRowMenus {
    private(set) var targetID: String?
    private let anchors = NSMapTable<NSString, ChatRowMenuView>.strongToWeakObjects()

    func register(_ view: ChatRowMenuView, for id: String) {
        anchors.setObject(view, forKey: id as NSString)
    }

    @discardableResult
    func show(for id: String?, event: NSEvent? = nil) -> Bool {
        guard let id, let view = anchors.object(forKey: id as NSString), view.chatID == id,
            view.window != nil, !view.visibleRect.isEmpty, targetID == nil, let menu = view.makeMenu?()
        else { return false }

        targetID = id
        view.trackingMenu = menu
        defer {
            view.trackingMenu = nil
            targetID = nil
        }
        if let event {
            NSMenu.popUpContextMenu(menu, with: event, for: view)
        } else {
            let visible = view.visibleRect
            menu.popUp(positioning: nil, at: NSPoint(x: visible.midX, y: visible.midY), in: view)
        }
        return true
    }
}

/// The overlay takes secondary clicks only. AppKit presents a menu owned by the row's overlay,
/// so the table never draws a second context-menu outline. Normal clicks and arrow keys stay
/// with the SwiftUI button and List.
final class ChatRowMenuView: NSView {
    var chatID: String?
    weak var menus: ChatRowMenus?
    weak var trackingMenu: NSMenu?
    var makeMenu: (() -> NSMenu)?
    private let rowHitArea = ChatRowMenuHitArea()

    override func hitTest(_ point: NSPoint) -> NSView? {
        // In batch selection a secondary click still belongs here. It must not reach the
        // underlying button and change the set of selected chats when there are no menu actions.
        guard let event = NSApp.currentEvent,
            event.type == .rightMouseDown || (event.type == .leftMouseDown && event.modifierFlags.contains(.control))
        else { return nil }
        return super.hitTest(point)
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool {
        guard let event else { return false }
        return event.type == .rightMouseDown || (event.type == .leftMouseDown && event.modifierFlags.contains(.control))
    }

    override func rightMouseDown(with event: NSEvent) {
        menus?.show(for: chatID, event: event)
    }

    override func mouseDown(with event: NSEvent) {
        if event.modifierFlags.contains(.control) {
            menus?.show(for: chatID, event: event)
        } else {
            super.mouseDown(with: event)
        }
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window == nil {
            trackingMenu?.cancelTrackingWithoutAnimation()
            removeRowHitArea()
        }
        suppressNativeSelection()
    }

    override func viewDidMoveToSuperview() {
        super.viewDidMoveToSuperview()
        suppressNativeSelection()
    }

    override func layout() {
        super.layout()
        suppressNativeSelection()
    }

    override func viewWillDraw() {
        super.viewWillDraw()
        suppressNativeSelection()
    }

    func removeRowHitArea() {
        rowHitArea.removeFromSuperview()
    }

    func suppressNativeSelection() {
        var ancestor = superview
        while let view = ancestor {
            if let row = view as? NSTableRowView {
                // The selection extends beyond the hosting cell, so its edges must receive
                // secondary clicks at row level before the cell clips hit testing to its bounds.
                if window != nil, rowHitArea.superview !== row {
                    rowHitArea.removeFromSuperview()
                    rowHitArea.anchor = self
                    rowHitArea.frame = row.bounds
                    rowHitArea.autoresizingMask = [.width, .height]
                    row.addSubview(rowHitArea, positioned: .above, relativeTo: nil)
                }
                if row.selectionHighlightStyle != .none { row.selectionHighlightStyle = .none }
                return
            }
            if view is NSTableView { break }
            ancestor = view.superview
        }
        removeRowHitArea()
    }
}

/// Routes only the painted part of this row, including what extends beyond its cell.
private final class ChatRowMenuHitArea: NSView {
    weak var anchor: ChatRowMenuView?

    override func hitTest(_ point: NSPoint) -> NSView? {
        guard let anchor, anchor.window != nil, anchor.window === window,
            anchor.acceptsFirstMouse(for: NSApp.currentEvent),
            anchor.bounds.contains(anchor.convert(point, from: superview))
        else { return nil }
        return self
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool {
        anchor?.acceptsFirstMouse(for: event) == true
    }

    override func rightMouseDown(with event: NSEvent) {
        anchor?.rightMouseDown(with: event)
    }

    override func mouseDown(with event: NSEvent) {
        anchor?.mouseDown(with: event)
    }
}

private struct ChatRowMenuAnchor<Items: View>: NSViewRepresentable {
    let id: String
    let menus: ChatRowMenus
    let enabled: Bool
    let items: Items

    func makeNSView(context: Context) -> ChatRowMenuView {
        ChatRowMenuView()
    }

    func updateNSView(_ view: ChatRowMenuView, context: Context) {
        if view.chatID != id || !enabled { view.trackingMenu?.cancelTrackingWithoutAnimation() }
        view.chatID = id
        view.menus = menus
        let environment = context.environment
        view.makeMenu = enabled ? { NSHostingMenu(rootView: items.environment(\.self, environment)) } : nil
        menus.register(view, for: id)
        view.suppressNativeSelection()
    }

    static func dismantleNSView(_ view: ChatRowMenuView, coordinator: ()) {
        view.trackingMenu?.cancelTrackingWithoutAnimation()
        view.makeMenu = nil
        view.removeRowHitArea()
    }
}

extension View {
    func chatRowContextMenu<Items: View>(
        for id: String,
        menus: ChatRowMenus,
        accountID: String? = nil,
        enabled: Bool = true,
        @ViewBuilder items: () -> Items
    ) -> some View {
        overlay {
            ChatRowMenuAnchor(id: id, menus: menus, enabled: enabled, items: items())
                .id(accountID)
                .padding(.horizontal, -MessagesLayout.chatRowFillOutset)
                .accessibilityHidden(true)
        }
        .accessibilityAction(.showMenu) { menus.show(for: id) }
        .chatRowMenuShortcut { menus.show(for: id) }
    }

    /// A focused row handles the shortcut itself. With focus on the List, its handler uses
    /// the selected row. Caps Lock and keypad state do not change the shortcut.
    func chatRowMenuShortcut(_ showMenu: @escaping () -> Void) -> some View {
        onKeyPress(.return, phases: .down) { press in
            let shortcuts: EventModifiers = [.command, .option, .control, .shift]
            guard press.modifiers.intersection(shortcuts) == .control else { return .ignored }
            showMenu()
            return .handled
        }
    }

    /// Keep the native list's selection and keyboard focus while drawing the row's own fill.
    func chatRowSelectionChrome(_ appearance: ChatRowSelectionAppearance) -> some View {
        padding(.horizontal, MessagesLayout.chatRowSelectionPadding)
            .contentShape(Rectangle())
            .background { ChatRowSelectionBackground(appearance: appearance) }
            .padding(.horizontal, -MessagesLayout.chatRowFillOutset)
    }
}

/// A selectable sidebar list built like the chat list: click a row, use the arrow keys, or open a
/// row's context menu to see the quiet fill.
private struct ChatRowSelectionPreviewList: View {
    @State private var openChatId: String? = ChatItem.samples.first?.id
    @State private var menus = ChatRowMenus()

    var body: some View {
        let chats = Array(ChatItem.samples.prefix(4))
        List(selection: $openChatId) {
            ForEach(chats) { chat in
                let appearance = ChatRowSelectionAppearance.resolve(
                    isOpen: chat.id == openChatId,
                    isContextMenuTarget: chat.id == menus.targetID
                )
                ChatRowContent(chat: chat)
                    .chatRowSelectionChrome(appearance)
                    .chatRowContextMenu(for: chat.id, menus: menus) {
                        Button(String("Pin")) {}
                    }
                    .tag(chat.id)
                    .listRowInsets(EdgeInsets())
                    .listRowSeparator(.hidden)
            }
        }
        .listStyle(.sidebar)
        .chatRowMenuShortcut { menus.show(for: openChatId) }
    }
}

#Preview("Chat row selection") {
    ChatRowSelectionPreviewList()
        .frame(width: MessagesLayout.chatListColumnWidth)
}
