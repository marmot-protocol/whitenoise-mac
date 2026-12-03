import AppKit
import SwiftUI

/// Pins the enclosing `NavigationSplitView` sidebar column to one width in AppKit. On macOS 26 and
/// later `navigationSplitViewColumnWidth` does not reach the split view item (the sidebar opened at
/// 372 pt with a 140 pt minimum and no maximum), so the item's own thickness limits are set here.
/// M-19.
struct SplitColumnThicknessPin: NSViewRepresentable {
    let width: CGFloat

    func makeNSView(context: Context) -> PinView { PinView(frame: .zero) }

    func updateNSView(_ view: PinView, context: Context) {
        view.width = width
        view.pin()
    }

    /// Pins again whenever it joins a window, so a split view AppKit attaches after the first
    /// SwiftUI update is still found.
    final class PinView: NSView {
        var width: CGFloat = 0

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            pin()
        }

        func pin() {
            guard width > 0 else { return }
            DispatchQueue.main.async { [weak self] in
                guard let self, self.window != nil else { return }
                var ancestor = self.superview
                while let current = ancestor {
                    if let split = current as? NSSplitView,
                        let controller = split.delegate as? NSSplitViewController,
                        let item = controller.splitViewItems.first
                    {
                        if item.minimumThickness != self.width || item.maximumThickness != self.width {
                            item.minimumThickness = self.width
                            item.maximumThickness = self.width
                            if split.arrangedSubviews.count > 1 {
                                split.setPosition(self.width, ofDividerAt: 0)
                            }
                        }
                        return
                    }
                    ancestor = current.superview
                }
            }
        }
    }
}

#Preview {
    // Outside a split view there is nothing to pin: the view draws nothing and changes nothing.
    SplitColumnThicknessPin(width: 300)
        .frame(width: 300, height: 40)
}
