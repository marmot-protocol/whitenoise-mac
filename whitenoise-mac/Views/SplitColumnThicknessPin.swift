import AppKit
import ObjectiveC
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
                        SplitDividerLock.lock(controller, splitView: split)
                        if item.minimumThickness != self.width || item.maximumThickness != self.width {
                            item.minimumThickness = self.width
                            item.maximumThickness = self.width
                            if split.arrangedSubviews.count > 1 {
                                split.setPosition(self.width, ofDividerAt: 0)
                            }
                        }
                        // Chat info's inspector is a split view of its own, inside the detail
                        // column: lock every one in the window.
                        if let root = self.window?.contentView { SplitDividerLock.lockAll(in: root) }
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

    /// Locks every split view controller in `root`'s tree.
    @MainActor
    static func lockAll(in root: NSView) {
        if let split = root as? NSSplitView, let controller = split.delegate as? NSSplitViewController {
            lock(controller, splitView: split)
        }
        for subview in root.subviews { lockAll(in: subview) }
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
