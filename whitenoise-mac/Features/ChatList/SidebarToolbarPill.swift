import SwiftUI

/// The glass controls over the chat list, on the column's trailing edge: one glass capsule holding
/// Filter and Search, then New Chat as a round glass button on its trailing side. Search opens the
/// sidebar's one search field for chats and messages as its own row under the toolbar
/// (`SidebarSearchField`); while it is open the capsule drops the loupe and keeps Filter, and New
/// Chat stays where it is.
///
/// On macOS 26 and later the shapes share one `GlassEffectContainer` and keep their Liquid Glass
/// identities, so the capsule's glass shrinks and grows with its content. macOS 15.6 shows the same
/// controls on material shapes.
struct SidebarToolbarPill<FilterMenu: View>: View {
    /// Whether the search field is open under the toolbar: the capsule then shows Filter alone.
    let isSearchShown: Bool
    let onSearch: () -> Void
    let onNewChat: () -> Void
    /// The chat-list filter menu, the capsule's first control.
    let filterMenu: FilterMenu

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Namespace private var glassNamespace
    /// Where the Filter control's morph into its menu starts, and the switch that hides these
    /// controls while the morph's child window draws them (M-106).
    @State private var morphHost = SidebarToolbarMorphHost()
    /// The toolbar item's leading edge in window coordinates (the sidebar starts at the window's
    /// leading edge), measured once laid out. `nil` until then.
    @State private var leadingX: CGFloat?

    init(
        isSearchShown: Bool,
        onSearch: @escaping () -> Void,
        onNewChat: @escaping () -> Void,
        @ViewBuilder filterMenu: () -> FilterMenu
    ) {
        self.isSearchShown = isSearchShown
        self.onSearch = onSearch
        self.onNewChat = onNewChat
        self.filterMenu = filterMenu()
    }

    /// From where the toolbar actually put the item to the rows' trailing inset, so the controls end
    /// on the inset in the pinned 300 pt column (M-19), where the selection fills and the search
    /// field end. A fixed width, not an ideal one: the toolbar trims an item's ideal width by a few
    /// points.
    private var toolbarWidth: CGFloat {
        // A toolbar item can report its x in its own hosting view (≈ 0) rather than the window; a width
        // from that overflows the toolbar. Trust only an x past the traffic lights and inside the
        // column, and stay within a few points of the expected slot.
        let fallback = MessagesLayout.sidebarToolbarWidth
        guard let leadingX,
            (MessagesLayout.windowTrafficLightZoneWidth...MessagesLayout.chatListColumnWidth / 2).contains(leadingX)
        else { return fallback }
        return min(fallback + 4, max(fallback - 4, MessagesLayout.sidebarToolbarTrailingX - leadingX))
    }

    var body: some View {
        SidebarToolbarGlassContainer {
            HStack(spacing: MessagesLayout.sidebarToolbarControlSpacing) {
                SidebarToolbarPillButtons(showsSearch: !isSearchShown, onSearch: onSearch) { filterMenu }
                    .background(SidebarToolbarMorphAnchor(host: morphHost, shape: .capsule))
                    .sidebarToolbarGlass(in: Capsule(), id: GlassID.capsule, namespace: glassNamespace)
                SidebarToolbarNewChatButton(action: onNewChat)
                    .background(SidebarToolbarMorphAnchor(host: morphHost, shape: .newChat))
                    .sidebarToolbarGlass(in: Circle(), id: GlassID.newChat, namespace: glassNamespace)
            }
        }
        .environment(\.sidebarToolbarMorphHost, morphHost)
        // The morph's child window draws stand-ins exactly here, so the swap is instant both ways.
        .opacity(morphHost.isHandedOff ? 0 : 1)
        .transaction(value: morphHost.isHandedOff) { $0.animation = nil }
        .allowsHitTesting(!morphHost.isHandedOff)
        // The controls sit on the trailing edge, New Chat last.
        .frame(width: toolbarWidth, height: MessagesLayout.sidebarToolbarPillHeight, alignment: .trailing)
        .onGeometryChange(for: CGFloat.self) {
            $0.frame(in: .global).minX
        } action: { x in
            // The leading edge doesn't move with the width, so this settles after one pass.
            if leadingX.map({ abs($0 - x) > 0.5 }) ?? true { leadingX = x }
        }
        // The same timing as the search field's row under the toolbar, so the capsule shrinks as
        // the field comes in.
        .animation(reduceMotion ? nil : .smooth(duration: 0.25), value: isSearchShown)
        .onChange(of: isSearchShown, initial: true) { _, shown in morphHost.showsSearch = !shown }
    }
}

/// The toolbar shapes' Liquid Glass identities, so the container keeps each shape's glass as its
/// content changes. Outside the generic pill, which cannot hold static storage.
private enum GlassID {
    static let newChat = "sidebarToolbarNewChat"
    static let capsule = "sidebarToolbarPill"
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
/// search field is open under the toolbar the loupe steps out and Filter stays.
private struct SidebarToolbarPillButtons<FilterMenu: View>: View {
    let showsSearch: Bool
    let onSearch: () -> Void
    @ViewBuilder let filterMenu: FilterMenu

    @Environment(\.locale) private var locale

    var body: some View {
        HStack(spacing: 8) {
            filterMenu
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

/// One `GlassEffectContainer` around every shape, so their glass blends and resizes together; its
/// spacing is the gap between the capsule and New Chat.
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
    /// shape before macOS 26.
    @ViewBuilder
    func sidebarToolbarGlass(in shape: some Shape, id: String, namespace: Namespace.ID) -> some View {
        if #available(macOS 26.0, *) {
            glassEffect(.regular.interactive(), in: shape)
                .glassEffectID(id, in: namespace)
        } else {
            background(.regularMaterial, in: shape)
        }
    }
}

#Preview("Sidebar toolbar") {
    @Previewable @State var isSearchShown = false

    SidebarToolbarPill(
        isSearchShown: isSearchShown,
        onSearch: { isSearchShown = true },
        onNewChat: { isSearchShown = false }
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
