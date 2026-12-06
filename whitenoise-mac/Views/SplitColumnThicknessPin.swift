import AppKit
import ObjectiveC
import SwiftUI

/// Pins the enclosing `NavigationSplitView` sidebar column to one width in AppKit. On macOS 26 and
/// later `navigationSplitViewColumnWidth` does not reach the split view item (the sidebar opened at
/// 372 pt with a 140 pt minimum and no maximum), so the item's own thickness limits are set here.
/// M-19.
struct SplitColumnThicknessPin: NSViewRepresentable {
    /// The sidebar needs an explicit width. Chat Info owns its own width and only locks its divider.
    var width: CGFloat?

    func makeNSView(context: Context) -> PinView { PinView(frame: .zero) }

    func updateNSView(_ view: PinView, context: Context) {
        view.width = width
        view.pin()
    }

    /// Pins again whenever it joins a window, so a split view AppKit attaches after the first
    /// SwiftUI update is still found.
    final class PinView: NSView {
        var width: CGFloat?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            pin()
        }

        func pin() {
            DispatchQueue.main.async { [weak self] in
                guard let self, self.window != nil else { return }
                var ancestor = self.superview
                while let current = ancestor {
                    if let split = current as? NSSplitView,
                        let controller = split.delegate as? NSSplitViewController
                    {
                        SplitDividerLock.lock(controller, splitView: split)
                        guard let width = self.width, let item = controller.splitViewItems.first else { return }
                        if item.isCollapsed { item.isCollapsed = false }
                        if item.canCollapse { item.canCollapse = false }
                        if item.minimumThickness != width || item.maximumThickness != width {
                            item.minimumThickness = width
                            item.maximumThickness = width
                            if split.arrangedSubviews.count > 1 {
                                split.setPosition(width, ofDividerAt: 0)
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

/// Turns off every divider of the window's split view: no resize pointer over it, no drag, and no
/// double-click back to a default width. The columns have one width each (M-19, M-148), and AppKit
/// otherwise still offers to resize a column whose minimum and maximum are equal.
///
/// SwiftUI owns the split view controller, the split view's delegate, so its divider hit area
/// cannot be set through API. The controller is moved to a subclass, made once per class, whose
/// `splitView(_:effectiveRect:forDrawnRect:ofDividerAt:)` returns an empty rect: the delegate
/// method AppKit asks for each divider's clickable and pointer area.
enum SplitDividerLock {
    private static let prefix = "WNLockedDividers_"
    private static let selector = #selector(
        NSSplitViewDelegate.splitView(_:effectiveRect:forDrawnRect:ofDividerAt:))

    @MainActor
    static func lock(_ controller: NSSplitViewController, splitView: NSSplitView) {
        guard let base = object_getClass(controller) else { return }
        let baseName = NSStringFromClass(base)
        guard !baseName.hasPrefix(prefix) else { return }
        guard let locked = lockedClass(for: base, named: prefix + baseName) else { return }
        object_setClass(controller, locked)
        splitView.window?.invalidateCursorRects(for: splitView)
    }

    private static func lockedClass(for base: AnyClass, named name: String) -> AnyClass? {
        if let existing = NSClassFromString(name) { return existing }
        guard let subclass = objc_allocateClassPair(base, name, 0) else { return nil }
        let block: @convention(block) (AnyObject, NSSplitView, NSRect, NSRect, Int) -> NSRect = { _, _, _, _, _ in
            .zero
        }
        let types =
            class_getInstanceMethod(base, selector).flatMap { method_getTypeEncoding($0) }
            ?? ("{CGRect={CGPoint=dd}{CGSize=dd}}@:@{CGRect={CGPoint=dd}{CGSize=dd}}{CGRect={CGPoint=dd}{CGSize=dd}}q"
            as NSString).utf8String
        class_addMethod(subclass, selector, imp_implementationWithBlock(block), types)
        objc_registerClassPair(subclass)
        return subclass
    }
}

#Preview {
    // Outside a split view there is nothing to pin: the view draws nothing and changes nothing.
    SplitColumnThicknessPin(width: 300)
        .frame(width: 300, height: 40)
}
