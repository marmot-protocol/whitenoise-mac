import SwiftUI

/// The glass controls over the chat list, on the column's trailing edge: New Chat as a round glass
/// button, then one glass capsule holding Filter and Search. Search morphs the capsule into the
/// sidebar's one search field for chats and messages, at the same height and across the whole
/// toolbar width, while New Chat folds away; Escape, or clearing the field, morphs it back. A query
/// still in the field keeps it open.
///
/// On macOS 26 and later the shapes share one `GlassEffectContainer` and the capsule and the field
/// one Liquid Glass identity, so the system morphs one into the other. `searchToolbarBehavior
/// (.minimize)` would be the native way, but it is not available on macOS. macOS 15.6 shows the same
/// controls on material shapes and cross-fades.
struct SidebarToolbarPill<FilterMenu: View>: View {
    @Binding var searchText: String
    @Binding var isSearchExpanded: Bool
    let isSearchFocused: FocusState<Bool>.Binding
    /// A pending request to put the caret in the field (Search, `⇧⌘F`), honoured whether or not the
    /// field already holds a query, then cleared. A field opened with a restored query and no
    /// request leaves focus where it is.
    @Binding var searchFocusRequest: UUID?
    let onNewChat: () -> Void
    /// After Escape or the clear button has put the field away.
    let onSearchDismissed: () -> Void
    /// The chat-list filter menu, the pill's first control.
    let filterMenu: FilterMenu

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Namespace private var glassNamespace
    /// The toolbar item's leading edge in window coordinates (the sidebar starts at the window's
    /// leading edge), measured once laid out. `nil` until then.
    @State private var leadingX: CGFloat?

    init(
        searchText: Binding<String>,
        isSearchExpanded: Binding<Bool>,
        isSearchFocused: FocusState<Bool>.Binding,
        searchFocusRequest: Binding<UUID?>,
        onNewChat: @escaping () -> Void,
        onSearchDismissed: @escaping () -> Void,
        @ViewBuilder filterMenu: () -> FilterMenu
    ) {
        _searchText = searchText
        _isSearchExpanded = isSearchExpanded
        self.isSearchFocused = isSearchFocused
        _searchFocusRequest = searchFocusRequest
        self.onNewChat = onNewChat
        self.onSearchDismissed = onSearchDismissed
        self.filterMenu = filterMenu()
    }

    private var showsSearchField: Bool {
        isSearchExpanded || !searchText.isEmpty
    }

    /// From where the toolbar actually put the item to the rows' trailing inset, so the controls and
    /// the field end on the inset in the pinned 300 pt column (M-19), where the selection fills and
    /// the foot end. A fixed width, not an ideal one: the toolbar trims an item's ideal width by a
    /// few points.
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
                if showsSearchField {
                    SidebarToolbarSearchField(
                        text: $searchText,
                        isFocused: isSearchFocused,
                        focusRequest: searchFocusRequest,
                        onFocusRequestHandled: { handled in
                            if searchFocusRequest == handled { searchFocusRequest = nil }
                        },
                        onDismiss: dismissSearch
                    )
                    .sidebarToolbarGlass(in: Capsule(), id: GlassID.capsule, namespace: glassNamespace)
                } else {
                    SidebarToolbarNewChatButton(action: onNewChat)
                        .sidebarToolbarGlass(in: Circle(), id: GlassID.newChat, namespace: glassNamespace)
                    SidebarToolbarPillButtons(onSearch: openSearch) { filterMenu }
                        .sidebarToolbarGlass(in: Capsule(), id: GlassID.capsule, namespace: glassNamespace)
                }
            }
        }
        // The controls sit on the trailing edge; the field takes the whole width.
        .frame(width: toolbarWidth, height: MessagesLayout.sidebarToolbarPillHeight, alignment: .trailing)
        .onGeometryChange(for: CGFloat.self) {
            $0.frame(in: .global).minX
        } action: { x in
            // The leading edge doesn't move with the width, so this settles after one pass.
            if leadingX.map({ abs($0 - x) > 0.5 }) ?? true { leadingX = x }
        }
        .animation(reduceMotion ? nil : .smooth(duration: 0.25), value: showsSearchField)
    }

    private func openSearch() {
        // The field takes focus itself once it is on screen, through its first-responder bridge:
        // focusing it from here would land before the field exists and leave the caret elsewhere.
        isSearchExpanded = true
        searchFocusRequest = UUID()
    }

    private func dismissSearch() {
        searchText = ""
        isSearchExpanded = false
        isSearchFocused.wrappedValue = false
        searchFocusRequest = nil
        onSearchDismissed()
    }
}

/// The toolbar shapes' Liquid Glass identities: the capsule and the search field share one, so the
/// system morphs one into the other. Outside the generic pill, which cannot hold static storage.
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
/// control into a labelled ink capsule, which the cell's minimum width leaves room for.
private struct SidebarToolbarPillButtons<FilterMenu: View>: View {
    let onSearch: () -> Void
    @ViewBuilder let filterMenu: FilterMenu

    @Environment(\.locale) private var locale

    var body: some View {
        HStack(spacing: 8) {
            filterMenu
                .sidebarPillGlyph(flexibleWidth: true)
            // Plain: a borderless button draws its glyph dimmer at rest than the filter menu's,
            // which made an available action look disabled. The capsule's interactive glass gives
            // the press feedback.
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

/// The sidebar search field the pill morphs into: a plain native text field on the pill's glass.
private struct SidebarToolbarSearchField: View {
    @Binding var text: String
    let isFocused: FocusState<Bool>.Binding
    let focusRequest: UUID?
    let onFocusRequestHandled: (UUID) -> Void
    let onDismiss: () -> Void

    @Environment(\.locale) private var locale
    /// Set when the field opens empty: hands it AppKit's first responder once it is in a window.
    @State private var wantsInitialFocus = false
    /// Whether AppKit's first responder is this field (or its field editor). The focus ring follows
    /// this, not SwiftUI's `FocusState`, which never learns about focus taken through the bridge.
    @State private var isEditing = false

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
                // first responder once it is attached, and again on each focus request.
                .background(
                    SearchFieldFirstResponderBridge(
                        wantsInitialFocus: wantsInitialFocus,
                        focusRequest: focusRequest,
                        onFocusRequestHandled: onFocusRequestHandled,
                        // The field sits deeper in the toolbar item's hosting views than an
                        // inline search field does.
                        ancestorSearchDepth: 8,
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
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.borderless)
            // It always puts the field away; with a query it clears that too.
            .help(closeLabel)
            .accessibilityLabel(closeLabel)
        }
        .padding(.horizontal, 12)
        // The whole toolbar width, which the pill measures to end on the rows' trailing inset.
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        // The plain field draws no focus ring of its own on the glass: the shared soft monochrome
        // halo says where typing goes, as Mail's and Messages' search fields do (M-22).
        .capsuleFocusHalo(isEditing)
        // Focus once the field exists. Opening the field with a query already in it (a search
        // restored from elsewhere) leaves focus where it is.
        .onAppear {
            if text.isEmpty {
                wantsInitialFocus = true
                isFocused.wrappedValue = true
            }
        }
        .onDisappear {
            wantsInitialFocus = false
            isEditing = false
        }
    }
}

/// One `GlassEffectContainer` around every shape, so their glass morphs between them; its spacing is
/// the gap between New Chat and the capsule.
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
    /// Interactive glass in `shape`, with an identity the container morphs by (the capsule and the
    /// search field share one); a material shape before macOS 26.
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
    @Previewable @State var text = ""
    @Previewable @State var isExpanded = false
    @Previewable @FocusState var isFocused: Bool
    @Previewable @State var focusRequest: UUID?

    SidebarToolbarPill(
        searchText: $text,
        isSearchExpanded: $isExpanded,
        isSearchFocused: $isFocused,
        searchFocusRequest: $focusRequest,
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
