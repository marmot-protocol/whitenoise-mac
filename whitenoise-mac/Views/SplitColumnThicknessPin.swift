import AppKit
import SwiftUI

/// Pins the enclosing `NavigationSplitView` sidebar column to one width in AppKit. On macOS 26 and
/// later `navigationSplitViewColumnWidth` does not reach the split view item (the sidebar opened at
/// 372 pt with a 140 pt minimum and no maximum), so the item's own thickness limits are set here.
/// M-19.
struct SplitColumnThicknessPin: NSViewRepresentable {
    let width: CGFloat

    func makeNSView(context: Context) -> NSView { NSView(frame: .zero) }

    func updateNSView(_ view: NSView, context: Context) {
        let width = width
        DispatchQueue.main.async {
            var ancestor = view.superview
            while let current = ancestor {
                if let split = current as? NSSplitView,
                    let controller = split.delegate as? NSSplitViewController,
                    let item = controller.splitViewItems.first
                {
                    if item.minimumThickness != width || item.maximumThickness != width {
                        item.minimumThickness = width
                        item.maximumThickness = width
                        split.setPosition(width, ofDividerAt: 0)
                    }
                    return
                }
                ancestor = current.superview
            }
        }
    }
}
