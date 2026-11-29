import AppKit
import SwiftUI

/// The glass pill over the chat list: Filter, New Chat and Search. Search morphs the pill into the
/// sidebar's one search field for chats and messages, at the same height; Escape, or clearing the
/// field, morphs it back. A query still in the field keeps it open.
///
/// On macOS 26 and later the two shapes share one Liquid Glass identity, so the system morphs one
/// into the other. `searchToolbarBehavior(.minimize)` would be the native way, but it is not
/// available on macOS. macOS 15.6 shows the same controls on a material capsule and cross-fades.
struct SidebarToolbarPill<FilterMenu: View>: View {
    @Binding var searchText: String
    @Binding var isSearchExpanded: Bool
    let isSearchFocused: FocusState<Bool>.Binding
    let onNewChat: () -> Void
    /// After Escape or the clear button has put the field away.
    let onSearchDismissed: () -> Void
    /// The chat-list filter menu, the pill's first control.
    let filterMenu: FilterMenu

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Namespace private var glassNamespace

    init(
        searchText: Binding<String>,
        isSearchExpanded: Binding<Bool>,
        isSearchFocused: FocusState<Bool>.Binding,
        onNewChat: @escaping () -> Void,
        onSearchDismissed: @escaping () -> Void,
        @ViewBuilder filterMenu: () -> FilterMenu
    ) {
        _searchText = searchText
        _isSearchExpanded = isSearchExpanded
        self.isSearchFocused = isSearchFocused
        self.onNewChat = onNewChat
        self.onSearchDismissed = onSearchDismissed
        self.filterMenu = filterMenu()
    }

    private var showsSearchField: Bool {
        isSearchExpanded || !searchText.isEmpty
    }

    var body: some View {
        SidebarToolbarGlassContainer {
            if showsSearchField {
                SidebarToolbarSearchField(
                    text: $searchText,
                    isFocused: isSearchFocused,
                    onDismiss: dismissSearch
                )
                .sidebarToolbarGlass(in: glassNamespace)
            } else {
                SidebarToolbarPillButtons(onNewChat: onNewChat, onSearch: openSearch) { filterMenu }
                    .sidebarToolbarGlass(in: glassNamespace)
            }
        }
        .frame(height: MessagesLayout.sidebarToolbarPillHeight)
        .animation(reduceMotion ? nil : .smooth(duration: 0.25), value: showsSearchField)
    }

    private func openSearch() {
        // The field takes focus itself once it is on screen (`SidebarToolbarSearchField.onAppear`):
        // focusing it from here would land before the field exists and leave the caret elsewhere.
        isSearchExpanded = true
    }

    private func dismissSearch() {
        searchText = ""
        isSearchExpanded = false
        isSearchFocused.wrappedValue = false
        onSearchDismissed()
    }
}

/// Filter, New Chat and Search as unframed template glyphs inside the pill (M-20). All three are
/// equally available, so they share one treatment: the same frame, weight, scale and primary
/// color (a borderless button otherwise draws its glyph dimmer than a menu's).
private struct SidebarToolbarPillButtons<FilterMenu: View>: View {
    let onNewChat: () -> Void
    let onSearch: () -> Void
    @ViewBuilder let filterMenu: FilterMenu

    @Environment(\.locale) private var locale

    var body: some View {
        HStack(spacing: 8) {
            filterMenu
                .sidebarPillGlyph()
            // Plain buttons: a borderless button draws its glyph dimmer at rest than the filter
            // menu's, which made two available actions look disabled. The pill's interactive
            // glass gives the press feedback.
            Button(action: onNewChat) {
                // The same symbol as New Message on iOS.
                Label(L10n.string("New chat", locale: locale), systemImage: "plus.bubble")
                    .sidebarPillGlyph()
            }
            .buttonStyle(.plain)
            .help(L10n.string("New chat", locale: locale))
            Button(action: onSearch) {
                Label(L10n.string("Search", locale: locale), systemImage: "magnifyingglass")
                    .sidebarPillGlyph()
            }
            .buttonStyle(.plain)
            .help(L10n.string("Search", locale: locale))
            .accessibilityIdentifier("chat.list.search.open")
        }
        .labelStyle(.iconOnly)
        .menuStyle(.button)
        .buttonStyle(.borderless)
        .padding(.horizontal, 8)
        .frame(maxHeight: .infinity)
    }
}

private extension View {
    /// One glyph treatment for every control in the pill.
    func sidebarPillGlyph() -> some View {
        self
            .imageScale(.large)
            .fontWeight(.regular)
            .symbolRenderingMode(.monochrome)
            .foregroundStyle(.primary)
            .frame(width: MessagesLayout.circleControlSize, height: MessagesLayout.circleControlSize)
            .contentShape(Rectangle())
    }
}

/// The sidebar search field the pill morphs into: a plain native text field on the pill's glass.
private struct SidebarToolbarSearchField: View {
    @Binding var text: String
    let isFocused: FocusState<Bool>.Binding
    let onDismiss: () -> Void

    @Environment(\.locale) private var locale
    /// Set when the field opens empty: hands it AppKit's first responder once it is in a window.
    @State private var wantsInitialFocus = false
    /// Whether AppKit's first responder is this field (or its field editor). The focus ring follows
    /// this, not SwiftUI's `FocusState`, which never learns about focus taken through the bridge.
    @State private var isEditing = false
    /// The field's leading edge in window coordinates (the sidebar starts at the window's leading
    /// edge), measured once laid out. `nil` until then.
    @State private var leadingX: CGFloat?

    /// Ends the field exactly on the rows' trailing inset, from where the toolbar actually put it.
    /// A fixed width, not an ideal one: the toolbar trims an item's ideal width by a few points.
    private var fieldWidth: CGFloat {
        // A toolbar item can report its x in its own hosting view (≈ 0) rather than the window; a width
        // from that overflows the toolbar. Trust only an x past the traffic lights and inside the
        // column, and never exceed the slot by more than a few points.
        let fallback = MessagesLayout.sidebarToolbarSearchFieldWidth
        guard let leadingX,
            (MessagesLayout.windowTrafficLightZoneWidth...MessagesLayout.chatListColumnWidth / 2).contains(leadingX)
        else { return fallback }
        return min(
            fallback + 4,
            max(MessagesLayout.circleControlSize * 3, MessagesLayout.sidebarToolbarSearchFieldTrailingX - leadingX))
    }

    private var closeLabel: String {
        L10n.string(text.isEmpty ? "Close Search" : "Clear and Close Search", locale: locale)
    }

    var body: some View {
        HStack(spacing: 4) {
            Image(systemName: "magnifyingglass")
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
            TextField(L10n.string("Search", locale: locale), text: $text)
                .textFieldStyle(.plain)
                .focused(isFocused)
                // SwiftUI focus inside a toolbar item is set before the item reaches the key
                // window and is then lost to the composer; the bridge makes the field AppKit's
                // first responder once it is attached.
                .background(
                    SidebarSearchFirstResponderBridge(
                        wantsInitialFocus: wantsInitialFocus,
                        onEditingChanged: { editing in
                            // SwiftUI's focus follows AppKit's both ways: set when editing begins,
                            // cleared when it ends, so key routing and the empty-field collapse
                            // never act on focus the field no longer has.
                            if editing {
                                isFocused.wrappedValue = true
                            } else if isEditing {
                                isFocused.wrappedValue = false
                            }
                            isEditing = editing
                        }
                    )
                )
                // Escape clears the search and puts the field away, as clearing it does.
                .onExitCommand(perform: onDismiss)
                .accessibilityIdentifier("chat.list.search")
            // Always there while the field is: with an empty query it is the mouse's way back to
            // the pill, as Escape is the keyboard's.
            Button(action: onDismiss) {
                Image(systemName: "xmark.circle.fill")
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.borderless)
            // It always puts the field away; with a query it clears that too.
            .help(closeLabel)
            .accessibilityLabel(closeLabel)
        }
        .padding(.horizontal, 12)
        // From the field's measured leading edge to the rows' trailing inset in the pinned 300 pt
        // column (M-19), so the field ends where the selection fills and the foot end.
        .frame(width: fieldWidth)
        .frame(maxHeight: .infinity)
        .onGeometryChange(for: CGFloat.self) {
            $0.frame(in: .global).minX
        } action: { x in
            // The leading edge doesn't move with the width, so this settles after one pass.
            if leadingX.map({ abs($0 - x) > 0.5 }) ?? true { leadingX = x }
        }
        // The plain field draws no focus ring of its own on the glass: the shared soft monochrome
        // halo says where typing goes, as Mail's and Messages' search fields do (M-22).
        .capsuleFocusHalo(isEditing)
        // Focus once the field exists. Opening the field with a query already in it (a search
        // restored from elsewhere) leaves focus where it is.
        .onAppear {
            SidebarSearchPresence.isExpanded = true
            if text.isEmpty {
                wantsInitialFocus = true
                isFocused.wrappedValue = true
            }
        }
        .onDisappear {
            SidebarSearchPresence.isExpanded = false
            wantsInitialFocus = false
            isEditing = false
        }
    }
}

/// Whether the sidebar search field is on screen. Read by the composer, which otherwise takes
/// focus when a chat opens and would pull the caret out of a search the person just opened.
@MainActor
enum SidebarSearchPresence {
    static var isExpanded = false
}

/// Finds the nearest text field in the same toolbar item once the item is in a window. When asked,
/// it makes that field AppKit's first responder (a few short retries cover the toolbar attaching the
/// item after SwiftUI's update). It also watches the window's first responder (KVO-compliant) and
/// reports whether the field is being edited, so the focus ring follows AppKit's real focus whether
/// it came from the bridge, a click or the keyboard.
private struct SidebarSearchFirstResponderBridge: NSViewRepresentable {
    let wantsInitialFocus: Bool
    let onEditingChanged: (Bool) -> Void

    func makeNSView(context: Context) -> NSView { NSView(frame: .zero) }

    func updateNSView(_ view: NSView, context: Context) {
        let coordinator = context.coordinator
        coordinator.onEditingChanged = onEditingChanged
        if !wantsInitialFocus { coordinator.didFocus = false }
        coordinator.wantsInitialFocus = wantsInitialFocus
        coordinator.attach(from: view, remaining: 8)
    }

    static func dismantleNSView(_ view: NSView, coordinator: Coordinator) {
        coordinator.stopObserving()
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    @MainActor
    final class Coordinator {
        var didFocus = false
        var wantsInitialFocus = false
        var onEditingChanged: (Bool) -> Void = { _ in }
        private weak var field: NSTextField?
        private var observation: NSKeyValueObservation?
        private var lastReported: Bool?
        private var isAttaching = false

        func attach(from view: NSView, remaining: Int) {
            if let field, field.window != nil {
                focusIfWanted()
                return
            }
            guard !isAttaching else { return }
            isAttaching = true
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { [weak self, weak view] in
                guard let self else { return }
                self.isAttaching = false
                guard let view else { return }
                if let window = view.window, let field = Self.nearestTextField(to: view) {
                    self.field = field
                    self.observe(window)
                    self.focusIfWanted()
                } else if remaining > 0 {
                    self.attach(from: view, remaining: remaining - 1)
                }
            }
        }

        func stopObserving() {
            observation?.invalidate()
            observation = nil
        }

        private func focusIfWanted() {
            guard wantsInitialFocus, !didFocus, let field, let window = field.window else {
                report()
                return
            }
            if field.currentEditor() != nil || window.makeFirstResponder(field) {
                didFocus = true
            }
            report()
        }

        private func observe(_ window: NSWindow) {
            observation?.invalidate()
            observation = window.observe(\.firstResponder, options: [.new]) { [weak self] _, _ in
                DispatchQueue.main.async { self?.report() }
            }
        }

        private func report() {
            let editing = isEditing
            guard editing != lastReported else { return }
            lastReported = editing
            onEditingChanged(editing)
        }

        /// The field is being edited when it, or the field editor working for it, is first responder.
        private var isEditing: Bool {
            guard let field, let responder = field.window?.firstResponder else { return false }
            if responder === field { return true }
            if let editor = responder as? NSTextView, editor.delegate === field { return true }
            return false
        }

        private static func nearestTextField(to view: NSView) -> NSTextField? {
            var ancestor = view.superview
            var depth = 0
            while let current = ancestor, depth < 8 {
                if let field = firstEditableTextField(in: current) { return field }
                ancestor = current.superview
                depth += 1
            }
            return nil
        }

        private static func firstEditableTextField(in view: NSView) -> NSTextField? {
            if let field = view as? NSTextField, field.isEditable { return field }
            for child in view.subviews {
                if let field = firstEditableTextField(in: child) { return field }
            }
            return nil
        }
    }
}

/// One `GlassEffectContainer` around both shapes, so their glass morphs between them.
private struct SidebarToolbarGlassContainer<Content: View>: View {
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
    /// Interactive glass capsule sharing one identity across the pill's two shapes; a material
    /// capsule before macOS 26.
    @ViewBuilder
    func sidebarToolbarGlass(in namespace: Namespace.ID) -> some View {
        if #available(macOS 26.0, *) {
            glassEffect(.regular.interactive(), in: Capsule())
                .glassEffectID("sidebarToolbarPill", in: namespace)
        } else {
            background(.regularMaterial, in: Capsule())
        }
    }
}

#Preview("Sidebar toolbar pill") {
    @Previewable @State var text = ""
    @Previewable @State var isExpanded = false
    @Previewable @FocusState var isFocused: Bool

    SidebarToolbarPill(
        searchText: $text,
        isSearchExpanded: $isExpanded,
        isSearchFocused: $isFocused,
        onNewChat: {},
        onSearchDismissed: {}
    ) {
        Menu {
            Button("Unread") {}
        } label: {
            Label("Filter chats", systemImage: "line.3.horizontal.decrease")
        }
        .menuIndicator(.hidden)
    }
    .padding()
    .frame(width: MessagesLayout.chatListColumnWidth)
}
