//
//  PickerSearchField.swift
//  whitenoise-mac
//
//  Shared search bar for composer pickers (emoji, GIFs, emoji sets, and sticker packs).
//

import SwiftUI

/// Capsule search field with the magnifying glass and an inline clear button inside it, and
/// optional focus-on-appear: the same quiet filled capsule as the sidebar and pane search fields
/// (M-22, M-42). Focus shows as the pill family's soft halo (C15), not the system's accent ring.
///
/// Escape handling intentionally lives on the enclosing picker or browser page rather than on this
/// text field so pressing Escape still clears a non-empty query first even after keyboard focus
/// moves to a result or button (C13).
struct PickerSearchField: View {
    let prompt: String
    @Binding var text: String
    var focusOnAppear = false
    var focusInPanelOnAppear = false
    var clearRequest: UUID?
    var accessibilityIdentifier: String? = nil

    @Environment(\.isInComposerPanel) private var isInComposerPanel
    @FocusState private var isFocused: Bool
    @State private var editorClear: PickerSearchEditor.Clear?

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass")
                .font(.callout)
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
            TextField(prompt, text: $text)
                .textFieldStyle(.plain)
                .font(.body)
                .focused($isFocused)
                .autocorrectionDisabled()
                // Ink, not the accent: the caret and selection stay monochrome like the composer's.
                .tint(WNColor.textPrimary)
                .accessibilityIdentifier(accessibilityIdentifier ?? "")
                .background {
                    PickerSearchEditor(clearRequest: editorClear, focusOnMount: focusInPanelOnAppear)
                }
            if !text.isEmpty {
                Button {
                    text = ""
                    if isInComposerPanel {
                        editorClear = .init(id: UUID(), focusesSearch: true)
                    } else {
                        isFocused = true
                    }
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.borderless)
                .help(L10n.string("Clear search"))
                .accessibilityLabel(L10n.string("Clear search"))
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background {
            MessagesSearchFieldBackground()
        }
        .wnFocusHalo(isFocused)
        .onChange(of: clearRequest) { _, request in
            if let request { editorClear = .init(id: request, focusesSearch: false) }
        }
        .onAppear {
            if focusOnAppear {
                isFocused = true
            }
        }
    }
}

/// The panel manages its own keyboard focus. Clear the search field in its window without
/// replacing the editor, and restore focus there when the emoji grid returns from its browser.
private struct PickerSearchEditor: NSViewRepresentable {
    struct Clear {
        let id: UUID
        let focusesSearch: Bool
    }

    let clearRequest: Clear?
    let focusOnMount: Bool

    final class Anchor: NSView {
        var handledRequest: UUID?
        var focusOnMount = false

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            guard focusOnMount, let window else { return }
            // Wait until the returning picker and its field have joined the child panel.
            DispatchQueue.main.async { [weak self, weak window] in
                guard let self, let window, self.window === window,
                    let root = window.contentView, let field = self.searchField(in: root)
                else { return }
                window.makeFirstResponder(field)
            }
        }

        /// SwiftUI places this anchor behind the search TextField. Resolve that control even if
        /// its window's shared field editor has moved to the separate emoji-set address field.
        func searchField(in view: NSView) -> NSTextField? {
            if let field = view as? NSTextField, field.isEditable,
                field.bounds.contains(field.convert(NSPoint(x: bounds.midX, y: bounds.midY), from: self))
            {
                return field
            }
            for child in view.subviews where !child.isHidden {
                if let field = searchField(in: child) { return field }
            }
            return nil
        }
    }

    func makeNSView(context: Context) -> Anchor {
        let anchor = Anchor()
        anchor.handledRequest = clearRequest?.id
        anchor.focusOnMount = focusOnMount
        return anchor
    }

    func updateNSView(_ anchor: Anchor, context: Context) {
        guard let clearRequest, anchor.handledRequest != clearRequest.id else { return }
        anchor.handledRequest = clearRequest.id
        guard let window = anchor.window, let root = window.contentView, let field = anchor.searchField(in: root) else {
            return
        }
        if clearRequest.focusesSearch { window.makeFirstResponder(field) }
        let editor = field.currentEditor() as? NSTextView
        guard editor?.hasMarkedText() != true else { return }
        field.stringValue = ""
        editor?.string = ""
    }
}

extension View {
    /// Handles Escape anywhere inside a picker popover or sub-page regardless of which control
    /// currently holds keyboard focus (C13). Safe inside popover windows because the shortcut is
    /// scoped to the popover's own window rather than the main conversation window.
    func pickerEscapeHandler(_ action: @escaping () -> Void) -> some View {
        background {
            ComposerPanelEscapeAction(action: action)
                .frame(width: 0, height: 0)
                .accessibilityHidden(true)
            Button(action: action) { EmptyView() }
                .buttonStyle(.plain)
                .keyboardShortcut(.cancelAction)
                .opacity(0)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
        .onExitCommand(perform: action)
    }

    /// An opaque system page behind a picker popover's content, so the transcript's high-contrast
    /// bubbles never read through the grid as bands.
    ///
    /// The page sits inside the popover, inset from its rounded edge, so the system popover keeps
    /// its own material, rim and shadow around it. A presentation background is deliberately not
    /// used: it replaces the popover's chrome, which left a white picker with no visible boundary
    /// over a white transcript. The page has no stroke of its own: the rim is the popover's, and a
    /// second outline drew double corners and a line across the arrow.
    func pickerContentBackground() -> some View {
        background {
            RoundedRectangle(cornerRadius: PickerPopoverMetrics.pageCornerRadius, style: .continuous)
                .inset(by: PickerPopoverMetrics.pageInset)
                .fill(Color(nsColor: .windowBackgroundColor))
        }
    }

    /// Fades a picker grid's scrolling content out over a few points at its top and bottom edges,
    /// so a row passing under the search field or the rail dissolves instead of being cut in half.
    /// Matching content margins keep the first and last rows clear of the fade at rest; content
    /// that already carries that much padding of its own passes `reservesMargins: false`.
    func pickerScrollEdgeFade(top: CGFloat = 6, bottom: CGFloat = 8, reservesMargins: Bool = true) -> some View {
        contentMargins(.top, reservesMargins ? top : 0, for: .scrollContent)
            .contentMargins(.bottom, reservesMargins ? bottom : 0, for: .scrollContent)
            .mask {
                VStack(spacing: 0) {
                    LinearGradient(colors: [.clear, .black], startPoint: .top, endPoint: .bottom)
                        .frame(height: top)
                    Rectangle()
                    LinearGradient(colors: [.black, .clear], startPoint: .top, endPoint: .bottom)
                        .frame(height: bottom)
                }
            }
    }
}

enum PickerPopoverMetrics {
    /// Roughly the popover's own corner radius, so the inset page follows its outline instead of
    /// drawing a tighter corner inside it. macOS 26 popovers are rounder than earlier ones.
    static var pageCornerRadius: CGFloat {
        if #available(macOS 26.0, *) {
            return 22
        }
        return 16
    }
    /// Keeps the content's page off the popover's rim.
    static let pageInset: CGFloat = 1
}

#Preview("PickerSearchField") {
    @Previewable @State var query = "wave"
    PickerSearchField(prompt: L10n.string("Search emoji"), text: $query)
        .padding()
        .frame(width: 360)
}
