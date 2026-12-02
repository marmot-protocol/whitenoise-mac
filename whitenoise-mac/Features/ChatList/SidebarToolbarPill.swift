import SwiftUI

/// The glass controls over the chat list, drawn by the sidebar itself in the window's titlebar
/// strip, where a toolbar item would sit: one glass capsule holding Filter and Search, then New
/// Chat as a round glass button on its trailing side, ending on the chat rows' trailing inset and
/// centred on the traffic lights' row. Search opens the sidebar's one search field for chats and
/// messages as its own row under the strip (`SidebarSearchField`); while it is open the capsule
/// drops the loupe and keeps Filter, and New Chat stays where it is.
///
/// Drawn by the sidebar rather than the toolbar so the capsule and the filter panel can be one
/// piece of glass: while `isFilterPanelOpen`, the whole capsule morphs into `filterPanel`, just
/// under the strip, and back into the capsule when it closes, as the profile switcher's bar does
/// into its panel. On macOS 26 and later the shapes share one `GlassEffectContainer` and Liquid
/// Glass identities; macOS 15.6 shows the same controls on material shapes that fade.
///
/// The empty part of the strip still moves the window. The window keeps a toolbar of its own
/// (`SidebarToolbarAnchor`), so the traffic lights and the strip's height stay where they are.
struct SidebarToolbarPill<FilterControl: View, FilterPanel: View>: View {
    /// Whether the search field is open under the strip: the capsule then shows Filter alone.
    let isSearchShown: Bool
    /// Whether the filter panel is open in the capsule's place.
    let isFilterPanelOpen: Bool
    let onSearch: () -> Void
    let onNewChat: () -> Void
    /// The chat-list filter control, the capsule's first control.
    let filterControl: FilterControl
    /// The open filter panel's content. The strip draws its glass, so the capsule can morph into it.
    let filterPanel: FilterPanel

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Namespace private var glassNamespace

    init(
        isSearchShown: Bool,
        isFilterPanelOpen: Bool,
        onSearch: @escaping () -> Void,
        onNewChat: @escaping () -> Void,
        @ViewBuilder filterControl: () -> FilterControl,
        @ViewBuilder filterPanel: () -> FilterPanel
    ) {
        self.isSearchShown = isSearchShown
        self.isFilterPanelOpen = isFilterPanelOpen
        self.onSearch = onSearch
        self.onNewChat = onNewChat
        self.filterControl = filterControl()
        self.filterPanel = filterPanel()
    }

    var body: some View {
        // Reads the titlebar strip's height from the top safe area it reaches into; never shorter
        // than the controls (a preview has no strip).
        GeometryReader { proxy in
            let stripHeight = max(proxy.safeAreaInsets.top, MessagesLayout.sidebarToolbarPillHeight)
            SidebarToolbarGlassContainer {
                ZStack(alignment: .topTrailing) {
                    SidebarTitlebarDragArea()
                        .frame(height: stripHeight)

                    HStack(spacing: MessagesLayout.sidebarToolbarControlSpacing) {
                        if !isFilterPanelOpen {
                            SidebarToolbarPillButtons(showsSearch: !isSearchShown, onSearch: onSearch) {
                                filterControl
                            }
                            .frame(height: MessagesLayout.sidebarToolbarPillHeight)
                            .sidebarToolbarGlass(in: Capsule(), id: GlassID.filter, namespace: glassNamespace)
                        }
                        SidebarToolbarNewChatButton(action: onNewChat)
                            .sidebarToolbarGlass(in: Circle(), id: GlassID.newChat, namespace: glassNamespace)
                    }
                    .frame(height: stripHeight)
                    .padding(.trailing, MessagesLayout.sidebarListRowInset)

                    if isFilterPanelOpen {
                        filterPanel
                            .sidebarFilterPanelGlass(id: GlassID.filter, namespace: glassNamespace)
                            .fixedSize()
                            // Lifted off the list like the profile switcher's panel, so its edge
                            // reads over the rows rather than as a cut through them.
                            .shadow(color: Color(nsColor: .shadowColor).opacity(0.18), radius: 16, y: 4)
                            // Just under the strip, on the rows' trailing inset, as a toolbar
                            // pull-down drops from its control.
                            .padding(.top, stripHeight + 4)
                            .padding(.trailing, MessagesLayout.sidebarListRowInset)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
            }
        }
        .ignoresSafeArea(.container, edges: .top)
        // The same timing as the search field's row under the strip, so the capsule shrinks as the
        // field comes in; the panel keeps the profile switcher's.
        .animation(reduceMotion ? nil : .smooth(duration: 0.25), value: isSearchShown)
        .animation(reduceMotion ? nil : .smooth(duration: 0.3), value: isFilterPanelOpen)
    }
}

extension SidebarToolbarPill where FilterPanel == EmptyView {
    /// A filter control that opens its own menu, with no panel to morph into.
    init(
        isSearchShown: Bool,
        onSearch: @escaping () -> Void,
        onNewChat: @escaping () -> Void,
        @ViewBuilder filterControl: () -> FilterControl
    ) {
        self.init(
            isSearchShown: isSearchShown,
            isFilterPanelOpen: false,
            onSearch: onSearch,
            onNewChat: onNewChat,
            filterControl: filterControl,
            filterPanel: { EmptyView() }
        )
    }
}

/// The strip's glass identities, so the container keeps each shape's glass as its content changes
/// and morphs the capsule into the filter panel. Outside the generic view, which cannot hold static
/// storage.
private enum GlassID {
    static let newChat = "sidebarToolbarNewChat"
    /// The Filter and Search capsule, and the filter panel it becomes.
    static let filter = "sidebarToolbarFilter"
}

/// The titlebar strip behind the controls: dragging it moves the window, as the toolbar's empty
/// space did, also while the window is not key.
private struct SidebarTitlebarDragArea: View {
    var body: some View {
        Color.clear
            .contentShape(Rectangle())
            .gesture(WindowDragGesture())
            .allowsWindowActivationEvents(true)
            .accessibilityHidden(true)
    }
}

#Preview("Titlebar drag area") {
    SidebarTitlebarDragArea()
        .frame(width: MessagesLayout.chatListColumnWidth, height: MessagesLayout.sidebarToolbarPillHeight)
        .background(.quaternary)
}

/// Keeps the window's toolbar while the sidebar draws its own controls in the titlebar strip:
/// without a toolbar macOS moves the traffic lights up and left and the strip loses its height.
/// The item draws nothing and has no shared glass behind it.
struct SidebarToolbarAnchor: View {
    var body: some View {
        Color.clear
            .frame(width: 1, height: 1)
            .accessibilityHidden(true)
    }
}

#Preview("Toolbar anchor") {
    SidebarToolbarAnchor()
        .padding()
}

/// New Chat on its own round glass button, the height of the capsule beside it: the one action that
/// starts something, set apart from the two that find something.
private struct SidebarToolbarNewChatButton: View {
    let action: () -> Void

    @Environment(\.locale) private var locale

    var body: some View {
        // Plain, like the capsule's glyphs: a borderless button draws its glyph dimmer at rest. The
        // interactive glass gives the press feedback.
        Button(action: action) {
            // The same symbol as New Message on iOS.
            Label(L10n.string("New chat", locale: locale), systemImage: "plus.bubble")
                .labelStyle(.iconOnly)
                .sidebarPillGlyphStyle()
                .frame(width: MessagesLayout.sidebarToolbarPillHeight, height: MessagesLayout.sidebarToolbarPillHeight)
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .help(L10n.string("New chat", locale: locale))
    }
}

#Preview("New chat glass button") {
    SidebarToolbarNewChatButton(action: {})
        .background(.regularMaterial, in: Circle())
        .padding()
}

/// Filter and Search as unframed template glyphs inside the capsule (M-20). Both are equally
/// available, so they share one treatment: the same frame, weight, scale and primary color (a
/// borderless button otherwise draws its glyph dimmer than a menu's). A filter in use widens its
/// control into a labelled ink capsule, which the cell's minimum width leaves room for. While the
/// search field is open under the strip the loupe steps out and Filter stays.
private struct SidebarToolbarPillButtons<FilterControl: View>: View {
    let showsSearch: Bool
    let onSearch: () -> Void
    @ViewBuilder let filterControl: FilterControl

    @Environment(\.locale) private var locale

    var body: some View {
        HStack(spacing: 8) {
            filterControl
                .sidebarPillGlyph(flexibleWidth: true)
            if showsSearch {
                // Plain: a borderless button draws its glyph dimmer at rest than the filter menu's,
                // which made an available action look disabled. The capsule's interactive glass
                // gives the press feedback.
                Button(action: onSearch) {
                    Label(L10n.string("Search", locale: locale), systemImage: "magnifyingglass")
                        .sidebarPillGlyph()
                }
                .buttonStyle(.plain)
                .help(L10n.string("Search", locale: locale))
                .accessibilityIdentifier("chat.list.search.open")
                .transition(.opacity)
            }
        }
        .labelStyle(.iconOnly)
        .menuStyle(.button)
        .buttonStyle(.borderless)
        // The 28 pt cells sit 4 pt inside the 36 pt capsule on every side, so a filter's ink capsule
        // is concentric with the glass around it.
        .padding(.horizontal, 4)
        .frame(maxHeight: .infinity)
    }
}

private extension View {
    /// One glyph look for every control over the chat list.
    func sidebarPillGlyphStyle() -> some View {
        self
            .imageScale(.large)
            .fontWeight(.regular)
            .symbolRenderingMode(.monochrome)
            .foregroundStyle(.primary)
    }

    /// A capsule control's glyph cell. `flexibleWidth` lets a control grow past the square cell (the
    /// filter naming the filter in use) without moving its neighbour's cell.
    func sidebarPillGlyph(flexibleWidth: Bool = false) -> some View {
        self
            .sidebarPillGlyphStyle()
            .frame(
                minWidth: MessagesLayout.circleControlSize,
                idealWidth: flexibleWidth ? nil : MessagesLayout.circleControlSize,
                maxWidth: flexibleWidth ? nil : MessagesLayout.circleControlSize
            )
            .frame(height: MessagesLayout.circleControlSize)
            .contentShape(Rectangle())
    }
}

/// One `GlassEffectContainer` around every shape, so their glass blends, resizes and morphs
/// together; its spacing is the gap between the capsule and New Chat.
private struct SidebarToolbarGlassContainer<Content: View>: View {
    @ViewBuilder let content: Content

    var body: some View {
        if #available(macOS 26.0, *) {
            GlassEffectContainer(spacing: MessagesLayout.sidebarToolbarControlSpacing) { content }
        } else {
            content
        }
    }
}

private extension View {
    /// Interactive glass in `shape`, with an identity the container tracks the shape by; a material
    /// shape that fades before macOS 26.
    @ViewBuilder
    func sidebarToolbarGlass(in shape: some Shape, id: String, namespace: Namespace.ID) -> some View {
        if #available(macOS 26.0, *) {
            glassEffect(.regular.interactive(), in: shape)
                .glassEffectID(id, in: namespace)
        } else {
            background(.regularMaterial, in: shape)
                .transition(.opacity)
        }
    }

    /// The filter panel's surface, the profile switcher panel's: Liquid Glass tinted with the window
    /// background, about as dense as a system menu so the rows under it don't read through its
    /// labels, sharing the capsule's identity so one morphs into the other (macOS 26 and later); a
    /// thick material that fades (macOS 15.6).
    @ViewBuilder
    func sidebarFilterPanelGlass(id: String, namespace: Namespace.ID) -> some View {
        let shape = RoundedRectangle(cornerRadius: MessagesLayout.sidebarFilterPanelCornerRadius, style: .continuous)
        if #available(macOS 26.0, *) {
            glassEffect(.regular.tint(Color(nsColor: .windowBackgroundColor).opacity(0.6)), in: shape)
                .glassEffectID(id, in: namespace)
        } else {
            background(.thickMaterial, in: shape)
                .transition(.opacity)
        }
    }
}

#Preview("Sidebar toolbar") {
    @Previewable @State var isSearchShown = false
    @Previewable @State var isFilterPanelOpen = false

    SidebarToolbarPill(
        isSearchShown: isSearchShown,
        isFilterPanelOpen: isFilterPanelOpen,
        onSearch: { isSearchShown = true },
        onNewChat: { isSearchShown = false }
    ) {
        Button {
            isFilterPanelOpen = true
        } label: {
            Label("Filter chats", systemImage: "line.3.horizontal.decrease")
        }
        .buttonStyle(.plain)
    } filterPanel: {
        VStack(alignment: .leading, spacing: 8) {
            Button("Chats") { isFilterPanelOpen = false }
            Button("Unread") { isFilterPanelOpen = false }
        }
        .buttonStyle(.plain)
        .padding(12)
    }
    .frame(width: MessagesLayout.chatListColumnWidth, height: 240)
}
