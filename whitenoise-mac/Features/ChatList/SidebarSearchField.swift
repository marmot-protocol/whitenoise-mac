import SwiftUI

/// The sidebar's one search field for chats and messages, as its own full-width row under the
/// toolbar at the top of the chat list, the way Mail's and Notes' sidebars place theirs. The toolbar
/// capsule's loupe opens it; Escape or the close button clears the search and puts it away.
///
/// A plain native text field on a large pill (`sidebarToolbarPillHeight`, 12 pt inside): Liquid
/// Glass on macOS 26 and later, so it reads on the grey sidebar like the toolbar's glass controls;
/// a white control-background capsule with a hairline edge on macOS 15.6.
struct SidebarSearchField: View {
    @Binding var text: String
    var hasActiveFilters = false
    let isFocused: FocusState<Bool>.Binding
    /// A pending request to put the caret in the field (Search, `⇧⌘F`), honoured whether or not the
    /// field already holds a query, then cleared through `onFocusRequestHandled`. A field opened with
    /// a restored query and no request leaves focus where it is.
    let focusRequest: UUID?
    let onFocusRequestHandled: (UUID) -> Void
    let onDismiss: () -> Void

    @Environment(\.locale) private var locale
    /// Set when the field opens empty: hands it AppKit's first responder once it is in a window.
    @State private var wantsInitialFocus = false
    /// Whether AppKit's first responder is this field (or its field editor). The focus line follows
    /// this, not SwiftUI's `FocusState`, which never learns about focus taken through the bridge.
    @State private var isEditing = false

    private var closeLabel: String {
        L10n.string(text.isEmpty && !hasActiveFilters ? "Close Search" : "Clear and Close Search", locale: locale)
    }

    var body: some View {
        HStack(spacing: 4) {
            Image(systemName: "magnifyingglass")
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
            TextField(L10n.string("Search", locale: locale), text: $text)
                .textFieldStyle(.plain)
                .focused(isFocused)
                // SwiftUI focus alone loses to the open chat's composer, which already holds the
                // caret; the bridge makes the field AppKit's first responder once it is attached,
                // and again on each focus request.
                .background(
                    SearchFieldFirstResponderBridge(
                        wantsInitialFocus: wantsInitialFocus,
                        focusRequest: focusRequest,
                        onFocusRequestHandled: onFocusRequestHandled,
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
            // Always there while the field is: with an empty query it is the mouse's way to put
            // the field away, as Escape is the keyboard's.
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
        .frame(maxWidth: .infinity)
        .frame(height: MessagesLayout.sidebarToolbarPillHeight)
        .background { SidebarSearchFieldBackground() }
        .contentShape(Capsule())
        // The plain field draws no focus ring of its own: the shared monochrome focus line says
        // where typing goes, as Mail's and Messages' search fields do (M-22).
        .capsuleFocusHalo(isEditing)
        // Focus once the field exists. Opening the field with a query already in it (a search
        // restored from elsewhere) leaves focus where it is.
        .onAppear {
            if text.isEmpty && !hasActiveFilters {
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

/// The search field's pill: Liquid Glass on macOS 26 and later, a white control-background capsule
/// with a hairline separator edge on macOS 15.6.
private struct SidebarSearchFieldBackground: View {
    var body: some View {
        if #available(macOS 26.0, *) {
            Color.clear
                .glassEffect(.regular, in: Capsule())
        } else {
            Capsule()
                .fill(Color(nsColor: .controlBackgroundColor))
                .overlay {
                    Capsule()
                        .strokeBorder(Color(nsColor: .separatorColor), lineWidth: 1)
                }
        }
    }
}

#Preview("Sidebar search field") {
    @Previewable @State var text = ""
    @Previewable @FocusState var isFocused: Bool

    SidebarSearchField(
        text: $text,
        isFocused: $isFocused,
        focusRequest: nil,
        onFocusRequestHandled: { _ in },
        onDismiss: { text = "" }
    )
    .padding(MessagesLayout.sidebarListRowInset)
    .frame(width: MessagesLayout.chatListColumnWidth)
}
