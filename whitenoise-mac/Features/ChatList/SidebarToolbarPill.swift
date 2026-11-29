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
        isSearchExpanded = true
        // The field exists once the expansion is applied; focus it then.
        Task { isSearchFocused.wrappedValue = true }
    }

    private func dismissSearch() {
        searchText = ""
        isSearchExpanded = false
        isSearchFocused.wrappedValue = false
        onSearchDismissed()
    }
}

/// Filter, New Chat and Search as unframed template glyphs inside the pill (M-20).
private struct SidebarToolbarPillButtons<FilterMenu: View>: View {
    let onNewChat: () -> Void
    let onSearch: () -> Void
    @ViewBuilder let filterMenu: FilterMenu

    @Environment(\.locale) private var locale

    var body: some View {
        HStack(spacing: 0) {
            filterMenu
                .padding(.horizontal, 8)
            Button(action: onNewChat) {
                // The same symbol as New Message on iOS.
                Label(L10n.string("New chat", locale: locale), systemImage: "plus.bubble")
            }
            .padding(.horizontal, 8)
            .help(L10n.string("New chat", locale: locale))
            Button(action: onSearch) {
                Label(L10n.string("Search", locale: locale), systemImage: "magnifyingglass")
            }
            .padding(.horizontal, 8)
            .help(L10n.string("Search", locale: locale))
            .accessibilityIdentifier("chat.list.search.open")
        }
        .labelStyle(.iconOnly)
        .menuStyle(.button)
        .buttonStyle(.borderless)
        .imageScale(.large)
        .padding(.horizontal, 4)
        .frame(maxHeight: .infinity)
    }
}

/// The sidebar search field the pill morphs into: a plain native text field on the pill's glass.
private struct SidebarToolbarSearchField: View {
    @Binding var text: String
    let isFocused: FocusState<Bool>.Binding
    let onDismiss: () -> Void

    @Environment(\.locale) private var locale

    var body: some View {
        HStack(spacing: 4) {
            Image(systemName: "magnifyingglass")
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
            TextField(L10n.string("Search", locale: locale), text: $text)
                .textFieldStyle(.plain)
                .focused(isFocused)
                // Escape clears the search and puts the field away, as clearing it does.
                .onExitCommand(perform: onDismiss)
                .accessibilityIdentifier("chat.list.search")
            if !text.isEmpty {
                Button(action: onDismiss) {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.borderless)
                .help(L10n.string("Clear", locale: locale))
                .accessibilityLabel(L10n.string("Clear", locale: locale))
            }
        }
        .padding(.horizontal, 12)
        .frame(width: MessagesLayout.sidebarToolbarSearchFieldWidth)
        .frame(maxHeight: .infinity)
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
