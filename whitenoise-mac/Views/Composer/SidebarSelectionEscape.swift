import AppKit
import SwiftUI

/// The window's selection fallback can hand Escape to the same editor even when the sidebar
/// or inspector has focus. The window owns the reference and the composer owns the text view.
@MainActor
final class SidebarSelectionComposerEditor {
    weak var view: ComposerPasteInterceptingTextView?
    weak var composerSurface: NSView?
    weak var foregroundViewer: SidebarSelectionViewerAnchor.AnchorView?

    func dismissForegroundViewer(in window: NSWindow?) -> Bool {
        guard let window, window === NSApp.keyWindow, window.attachedSheet == nil, window.sheetParent == nil,
            let foregroundViewer, foregroundViewer.window === window
        else { return false }
        return foregroundViewer.dismiss()
    }

    var isVisible: Bool {
        guard let composerSurface, let window = composerSurface.window else { return false }
        return window === NSApp.keyWindow && !composerSurface.isHiddenOrHasHiddenAncestor
    }
}

struct SidebarSelectionEscape {
    let editor: SidebarSelectionComposerEditor
    let afterComposer: @MainActor () -> Bool

    @MainActor func perform() {
        guard let window = NSApp.keyWindow, window.attachedSheet == nil, window.sheetParent == nil else { return }
        if (window.firstResponder as? ComposerPasteInterceptingTextView)?.isHandlingKeyFromComposition == true {
            return
        }
        if let textView = window.firstResponder as? NSTextView, textView.hasMarkedText() {
            if let event = NSApp.currentEvent, event.type == .keyDown, event.keyCode == 53 {
                textView.interpretKeyEvents([event])
            }
            return
        }
        if editor.dismissForegroundViewer(in: window) { return }
        if editor.isVisible, let view = editor.view, view.window === window, !view.isHiddenOrHasHiddenAncestor {
            if view.delegate?.textView?(view, doCommandBy: #selector(NSResponder.cancelOperation(_:))) == true {
                return
            }
        }
        _ = afterComposer()
    }
}

extension EnvironmentValues {
    @Entry var sidebarSelectionEscape: SidebarSelectionEscape?
}

/// Keep track of the rendered composer even while a recording or dictation bar replaces its
/// text field. An unmounted composer leaves its per-chat draft alone.
struct SidebarSelectionComposerSurface: NSViewRepresentable {
    @Environment(\.sidebarSelectionEscape) private var escape

    func makeNSView(context: Context) -> NSView { NSView() }

    func updateNSView(_ view: NSView, context: Context) {
        escape?.editor.composerSurface = view
    }
}

/// Lets the sidebar’s window command and the composer’s responder dismiss the same foreground viewer.
struct SidebarSelectionViewerAnchor: NSViewRepresentable {
    @Environment(\.sidebarSelectionEscape) private var escape
    var dismiss: () -> Bool

    final class AnchorView: NSView {
        var dismiss: () -> Bool = { false }
    }

    func makeNSView(context: Context) -> AnchorView { AnchorView() }

    func updateNSView(_ view: AnchorView, context: Context) {
        view.dismiss = dismiss
        escape?.editor.foregroundViewer = view
    }
}
