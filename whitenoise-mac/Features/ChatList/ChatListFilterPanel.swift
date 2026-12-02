import AppKit
import SwiftUI

/// Whether the chat-list filter panel is open, shared by the Filter control in the toolbar, which
/// opens it, and the sidebar, which draws it (`chatListFilterPanelHost(selection:)`).
///
/// The two sit in different hosting views: a toolbar item cannot draw or take clicks past the
/// toolbar, so the panel is drawn by the sidebar under the control, placed from both views' window
/// frames. For the same reason the panel cannot share a Liquid Glass identity with the control (the
/// profile switcher's bar and panel share one because both live in the sidebar); it materializes
/// out of the control's position instead.
@MainActor @Observable
final class ChatListFilterPanelViewModel {
    private(set) var isOpen = false
    /// The Filter control's frame in window coordinates (AppKit's, origin at the bottom left), taken
    /// when the panel opened.
    private(set) var controlFrame: CGRect = .zero
    /// Changes each time the panel closes in a way that hands keyboard focus back to the Filter
    /// control, as a pop-up button gets focus back when its menu closes.
    private(set) var controlFocusRequest = 0
    /// The top of the window's content area below the toolbar (`contentLayoutRect.maxY`), in the
    /// same coordinates: where the sidebar's content, and so the panel's host, begins. Used when the
    /// host's own frame cannot be read; the sidebar is the window's leading column.
    private(set) var contentTop: CGFloat?

    func open(from controlFrame: CGRect, contentTop: CGFloat? = nil) {
        self.controlFrame = controlFrame
        self.contentTop = contentTop
        isOpen = true
    }

    /// Closes the panel. `returningFocus` asks the Filter control to take keyboard focus back:
    /// after a choice, Escape or a click outside, but not when the window stops being key or focus
    /// has already moved to another control.
    func close(returningFocus: Bool) {
        guard isOpen else { return }
        isOpen = false
        if returningFocus { controlFocusRequest &+= 1 }
    }
}

extension View {
    /// Draws the chat-list filter panel over this view, under the Filter control in its toolbar,
    /// and hands the panel's state to that control through the environment. `selection` is the
    /// chat-list filter the panel shows and sets, unchanged from the menu it replaces.
    func chatListFilterPanelHost(selection: Binding<ChatListFilter>) -> some View {
        modifier(ChatListFilterPanelHost(selection: selection))
    }
}

/// The panel's shape: the profile switcher's panel radius and inset, so the sidebar's two glass
/// panels read as one family; a row's highlight is the panel's corners less the inset, concentric.
private enum ChatListFilterPanelMetrics {
    static let cornerRadius: CGFloat = 20
    static let inset: CGFloat = 4
    /// Between the Filter control's bottom edge and the panel, as a toolbar pull-down leaves.
    static let gap: CGFloat = 4
    /// One column for the filters' symbols, which differ in width, so every name starts together.
    static let symbolColumnWidth: CGFloat = 20
}

private struct ChatListFilterPanelHost: ViewModifier {
    @Binding var selection: ChatListFilter

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var model = ChatListFilterPanelViewModel()
    /// This view's AppKit frame, to place the panel under the control.
    @State private var container = ChatListFilterFrameAnchor()
    /// The panel's natural size, from a hidden copy, so it is placed right on its first frame.
    @State private var panelSize: CGSize = .zero

    func body(content: Content) -> some View {
        content
            .environment(model)
            .background(ChatListFilterFrameAnchorView(anchor: container))
            .overlay(alignment: .topLeading) {
                ChatListFilterPanelGlassContainer {
                    ZStack(alignment: .topLeading) {
                        ChatListFilterPanelContent(
                            selection: selection,
                            highlighted: nil,
                            onHover: { _, _ in },
                            onChoose: { _ in }
                        )
                        .fixedSize()
                        .hidden()
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                        .onGeometryChange(for: CGSize.self) {
                            $0.size
                        } action: {
                            panelSize = $0
                        }

                        if model.isOpen {
                            let placement = panelPlacement
                            ChatListFilterPanel(
                                selection: selection,
                                onChoose: { filter in
                                    selection = filter
                                    model.close(returningFocus: true)
                                },
                                onDismiss: { model.close(returningFocus: true) },
                                onResign: { model.close(returningFocus: false) }
                            )
                            .chatListFilterPanelSurface()
                            .fixedSize()
                            // Lifted off the list like the profile switcher's panel, so its edge
                            // reads over the rows rather than as a cut through them.
                            .shadow(color: Color(nsColor: .shadowColor).opacity(0.18), radius: 16, y: 4)
                            // Grows out of the Filter control, as a menu drops from its control.
                            .transition(
                                reduceMotion
                                    ? .opacity
                                    : .scale(scale: 0.6, anchor: placement.anchor).combined(with: .opacity)
                            )
                            .offset(x: placement.origin.x, y: placement.origin.y)
                        }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                }
                .animation(reduceMotion ? nil : .smooth(duration: 0.3), value: model.isOpen)
                // Closed, the overlay never stands between the pointer and the list.
                .allowsHitTesting(model.isOpen)
            }
    }

    /// Where the panel goes in this view: its leading edge on the control's, clamped inside the
    /// sidebar's row insets, its top just under the control; and the point it grows from, the
    /// control's centre on the panel's top edge.
    private var panelPlacement: (origin: CGPoint, anchor: UnitPoint) {
        let control = model.controlFrame
        // The host's frame; failing that, the sidebar column under the toolbar, from the window's
        // content area (the column starts at the window's leading edge).
        guard
            let frame = container.frameInWindow
                ?? model.contentTop.map({
                    CGRect(x: 0, y: 0, width: MessagesLayout.chatListColumnWidth, height: $0)
                })
        else { return (.zero, .top) }
        let inset = MessagesLayout.sidebarListRowInset
        var x = control.minX - frame.minX
        if panelSize.width > 0 {
            x = min(x, frame.width - panelSize.width - inset)
        }
        x = max(inset, x)
        // AppKit's window coordinates grow upward: this view's top is `maxY`, the control's bottom
        // edge `minY`. Never above this view's top, where the toolbar takes the clicks.
        let y = max(0, frame.maxY - control.minY + ChatListFilterPanelMetrics.gap)
        let anchorX =
            panelSize.width > 0 ? min(1, max(0, (control.midX - frame.minX - x) / panelSize.width)) : 0.5
        return (CGPoint(x: x, y: y), UnitPoint(x: anchorX, y: 0))
    }
}

/// The open filter panel: a menu of the five chat-list filters drawn as a glass panel. It keeps a
/// menu's keyboard: it opens with the filter in use highlighted, ↑ / ↓ move the highlight, Return
/// or Space chooses, a letter jumps to the next filter starting with it, and Escape or a click
/// outside closes it. A click outside only closes the panel, as it only closes a menu.
struct ChatListFilterPanel: View {
    let selection: ChatListFilter
    let onChoose: (ChatListFilter) -> Void
    /// Escape or a click outside: close and give focus back to the Filter control.
    let onDismiss: () -> Void
    /// The window stopped being key, or focus left the panel for another control: close without
    /// moving focus.
    let onResign: () -> Void

    @Environment(\.locale) private var locale
    @State private var highlighted: ChatListFilter?
    @FocusState private var isFocused: Bool

    var body: some View {
        ChatListFilterPanelContent(
            selection: selection,
            highlighted: highlighted,
            onHover: hover,
            onChoose: onChoose
        )
        .background {
            ChatListFilterPanelClickMonitor(onOutsideClick: onDismiss, onWindowResignKey: onResign)
        }
        .focusable()
        .focusEffectDisabled()
        .focused($isFocused)
        .onChange(of: isFocused) { wasFocused, focused in
            if wasFocused && !focused { onResign() }
        }
        .onKeyPress(.downArrow) {
            moveHighlight(by: 1)
            return .handled
        }
        .onKeyPress(.upArrow) {
            moveHighlight(by: -1)
            return .handled
        }
        .onKeyPress(.return) { chooseHighlighted() }
        .onKeyPress(.space) { chooseHighlighted() }
        .onKeyPress(.escape) {
            onDismiss()
            return .handled
        }
        .onKeyPress(characters: .letters, phases: .down, action: typeSelect)
        .onExitCommand(perform: onDismiss)
        .onAppear {
            highlighted = selection
            isFocused = true
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(L10n.string("Filter chats", locale: locale))
        .accessibilityAddTraits(.isModal)
        .accessibilityIdentifier("chat.list.filter.panel")
    }

    private func hover(_ filter: ChatListFilter, _ hovering: Bool) {
        if hovering {
            highlighted = filter
        } else if highlighted == filter {
            highlighted = nil
        }
    }

    private func moveHighlight(by step: Int) {
        let filters = ChatListFilter.allCases
        guard let highlighted, let index = filters.firstIndex(of: highlighted) else {
            self.highlighted = step > 0 ? filters.first : filters.last
            return
        }
        self.highlighted = filters[(index + step + filters.count) % filters.count]
    }

    private func chooseHighlighted() -> KeyPress.Result {
        guard let highlighted else { return .ignored }
        onChoose(highlighted)
        return .handled
    }

    /// Type-select, as in a menu: the next filter after the highlighted one whose name starts with
    /// the typed letter, ignoring case and accents.
    private func typeSelect(_ press: KeyPress) -> KeyPress.Result {
        guard press.modifiers.subtracting(.shift).isEmpty else { return .ignored }
        let filters = ChatListFilter.allCases
        let start = highlighted.flatMap { filters.firstIndex(of: $0) }.map { $0 + 1 } ?? 0
        let ordered = Array(filters[start...]) + Array(filters[..<start])
        let match = ordered.first { filter in
            filter.title.range(
                of: press.characters,
                options: [.anchored, .caseInsensitive, .diacriticInsensitive],
                locale: locale
            ) != nil
        }
        guard let match else { return .ignored }
        highlighted = match
        return .handled
    }
}

/// The panel's rows: Chats, Unread and Invites narrow the main list; Archived and Left Chats are
/// buckets of their own, so a separator keeps the two kinds apart, as it did in the menu.
private struct ChatListFilterPanelContent: View {
    let selection: ChatListFilter
    let highlighted: ChatListFilter?
    let onHover: (ChatListFilter, Bool) -> Void
    let onChoose: (ChatListFilter) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(ChatListFilter.allCases, id: \.self) { filter in
                ChatListFilterPanelRow(
                    filter: filter,
                    isSelected: filter == selection,
                    isHighlighted: filter == highlighted,
                    onHover: { onHover(filter, $0) },
                    action: { onChoose(filter) }
                )
                if filter == .invites {
                    Divider()
                        .padding(.vertical, 4)
                        .padding(.horizontal, 8)
                }
            }
        }
        .padding(ChatListFilterPanelMetrics.inset)
    }
}

/// One filter: a checkmark column (the filter in use), the filter's monochrome symbol, its name.
/// The whole row is the button, with the profile switcher rows' quiet fill while the pointer or the
/// arrow keys are on it.
private struct ChatListFilterPanelRow: View {
    let filter: ChatListFilter
    let isSelected: Bool
    let isHighlighted: Bool
    let onHover: (Bool) -> Void
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                // Kept in place but hidden on other rows, so every symbol and name shares a column.
                Image(systemName: "checkmark")
                    .fontWeight(.semibold)
                    .opacity(isSelected ? 1 : 0)
                    .accessibilityHidden(true)
                Image(systemName: filter.systemImage)
                    .symbolRenderingMode(.monochrome)
                    .frame(width: ChatListFilterPanelMetrics.symbolColumnWidth)
                    .accessibilityHidden(true)
                Text(filter.title)
                    .lineLimit(1)
                Spacer(minLength: 0)
            }
            .font(.body)
            .foregroundStyle(.primary)
            .padding(.leading, 8)
            .padding(.trailing, 16)
            .padding(.vertical, 4)
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
            .background {
                if isHighlighted {
                    RoundedRectangle(
                        cornerRadius: ChatListFilterPanelMetrics.cornerRadius - ChatListFilterPanelMetrics.inset,
                        style: .continuous
                    )
                    .fill(Color(nsColor: .unemphasizedSelectedContentBackgroundColor))
                }
            }
        }
        .buttonStyle(.plain)
        // The panel holds keyboard focus and moves the highlight, as a menu does; a row taking focus
        // itself would read as focus leaving the panel and close it.
        .focusable(false)
        .onHover(perform: onHover)
        .accessibilityLabel(filter.title)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

/// Groups the panel's glass so it materializes on macOS 26 and later; a plain container before.
private struct ChatListFilterPanelGlassContainer<Content: View>: View {
    @ViewBuilder let content: Content

    var body: some View {
        if #available(macOS 26.0, *) {
            GlassEffectContainer { content }
        } else {
            content
        }
    }
}

private extension View {
    /// The profile switcher panel's surface: Liquid Glass tinted with the window background, about
    /// as dense as a system menu so the rows under it don't read through its labels (macOS 26 and
    /// later), or a thick material (macOS 15.6).
    @ViewBuilder
    func chatListFilterPanelSurface() -> some View {
        let shape = RoundedRectangle(cornerRadius: ChatListFilterPanelMetrics.cornerRadius, style: .continuous)
        if #available(macOS 26.0, *) {
            glassEffect(.regular.tint(Color(nsColor: .windowBackgroundColor).opacity(0.6)), in: shape)
                .glassEffectTransition(.materialize)
        } else {
            background(.thickMaterial, in: shape)
        }
    }
}

/// A view's AppKit frame in its window, read when needed: the Filter control's in the toolbar and
/// the sidebar's, so the panel can be placed under the control across their hosting views.
@MainActor
final class ChatListFilterFrameAnchor {
    weak var view: NSView?

    /// In window coordinates (origin at the bottom left); `nil` until the view is in a window.
    var frameInWindow: CGRect? {
        guard let view, view.window != nil else { return nil }
        return view.convert(view.bounds, to: nil)
    }
}

/// A zero-content view that hands its AppKit view to an anchor.
struct ChatListFilterFrameAnchorView: NSViewRepresentable {
    let anchor: ChatListFilterFrameAnchor

    func makeNSView(context: Context) -> NSView {
        let view = NSView(frame: .zero)
        anchor.view = view
        return view
    }

    func updateNSView(_ view: NSView, context: Context) {
        anchor.view = view
    }
}

/// Closes the panel like a menu. A click outside it in its window only closes it (the click is
/// consumed, as a menu consumes it, so it doesn't also act on what it landed on); a click in
/// another window closes it and goes through; the window no longer being key closes it too.
private struct ChatListFilterPanelClickMonitor: NSViewRepresentable {
    let onOutsideClick: () -> Void
    let onWindowResignKey: () -> Void

    func makeNSView(context: Context) -> MonitorView {
        let view = MonitorView()
        view.onOutsideClick = onOutsideClick
        view.onWindowResignKey = onWindowResignKey
        return view
    }

    func updateNSView(_ view: MonitorView, context: Context) {
        view.onOutsideClick = onOutsideClick
        view.onWindowResignKey = onWindowResignKey
    }

    static func dismantleNSView(_ view: MonitorView, coordinator: ()) {
        view.stopMonitoring()
    }

    final class MonitorView: NSView {
        var onOutsideClick: () -> Void = {}
        var onWindowResignKey: () -> Void = {}
        private var monitor: Any?
        private var resignKeyObserver: NSObjectProtocol?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            stopMonitoring()
            guard let window else { return }
            resignKeyObserver = NotificationCenter.default.addObserver(
                forName: NSWindow.didResignKeyNotification,
                object: window,
                queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated { self?.onWindowResignKey() }
            }
            monitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) {
                [weak self] event in
                guard let self else { return event }
                let isSameWindow = event.window === self.window
                if isSameWindow, self.bounds.contains(self.convert(event.locationInWindow, from: nil)) {
                    return event
                }
                self.onOutsideClick()
                return isSameWindow ? nil : event
            }
        }

        func stopMonitoring() {
            if let monitor { NSEvent.removeMonitor(monitor) }
            monitor = nil
            if let resignKeyObserver { NotificationCenter.default.removeObserver(resignKeyObserver) }
            resignKeyObserver = nil
        }
    }
}

#Preview("Filter panel") {
    @Previewable @State var selection = ChatListFilter.unread

    ChatListFilterPanel(selection: selection, onChoose: { selection = $0 }, onDismiss: {}, onResign: {})
        .chatListFilterPanelSurface()
        .fixedSize()
        .padding(MessagesLayout.sidebarListRowInset)
        .frame(width: MessagesLayout.chatListColumnWidth)
}
