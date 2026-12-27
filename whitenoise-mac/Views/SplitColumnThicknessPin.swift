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
    /// SwiftUI update is still found. Pins at once there too: any later, the sidebar is drawn at
    /// AppKit's own width first and then slides the pane beside it across.
    final class PinView: NSView {
        var width: CGFloat?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            pinNow()
            pin()
        }

        func pin() {
            DispatchQueue.main.async { [weak self] in self?.pinNow() }
        }

        private func pinNow() {
            guard window != nil else { return }
            var ancestor = superview
            while let current = ancestor {
                if let split = current as? NSSplitView,
                    let controller = split.delegate as? NSSplitViewController
                {
                    SplitDividerLock.lock(controller, splitView: split)
                    guard let width, let item = controller.splitViewItems.first else { return }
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

/// Turns off every divider of the window's split view: no resize pointer over it, no drag, and no
/// double-click back to a default width. The columns have one width each (M-19, M-148), and AppKit
/// otherwise still offers to resize a column whose minimum and maximum are equal.
///
/// SwiftUI owns the split view controller, the split view's delegate, so its divider hit area
/// cannot be set through API. Rather than isa-swizzling the controller instance (which breaks
/// Foundation KVO when AppKit's `NSTouchBarFinder` already observes `NSKVONotifying_*`), this
/// marks the instance with an associated object and installs one wrapper on its real non-KVO class
/// for `splitView(_:effectiveRect:forDrawnRect:ofDividerAt:)`.
@MainActor
enum SplitDividerLock {
    private nonisolated(unsafe) static var lockedKey: UInt8 = 0
    private static var installedClasses: Set<ObjectIdentifier> = []
    private static let selector = #selector(
        NSSplitViewDelegate.splitView(_:effectiveRect:forDrawnRect:ofDividerAt:))
    private static let fallbackTypeEncoding =
        "{CGRect={CGPoint=dd}{CGSize=dd}}@:@{CGRect={CGPoint=dd}{CGSize=dd}}{CGRect={CGPoint=dd}{CGSize=dd}}q"

    private typealias EffectiveRectIMP =
        @convention(c) (
            AnyObject, Selector, NSSplitView, NSRect, NSRect, Int
        ) -> NSRect

    static func lock(_ controller: NSSplitViewController, splitView: NSSplitView) {
        objc_setAssociatedObject(controller, &lockedKey, true, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
        installIfNeeded(on: realClass(of: controller))
        splitView.window?.invalidateCursorRects(for: splitView)
    }

    /// Walks past any `NSKVONotifying_` runtime class so KVO's isa-swizzled class is never mutated
    /// or subclassed.
    static func realClass(of object: AnyObject) -> AnyClass {
        var current: AnyClass = object_getClass(object) ?? type(of: object)
        while NSStringFromClass(current).hasPrefix("NSKVONotifying_"),
            let superClass = class_getSuperclass(current)
        {
            current = superClass
        }
        return current
    }

    private static func installIfNeeded(on cls: AnyClass) {
        let id = ObjectIdentifier(cls)
        guard !installedClasses.contains(id) else { return }
        installedClasses.insert(id)

        let method = class_getInstanceMethod(cls, selector)
        let existingIMP = method.map { method_getImplementation($0) }
        let types =
            method.flatMap { method_getTypeEncoding($0) }
            ?? (fallbackTypeEncoding as NSString).utf8String
        let selector = Self.selector
        let block: @convention(block) (AnyObject, NSSplitView, NSRect, NSRect, Int) -> NSRect = {
            target, splitView, proposed, drawn, dividerIndex in
            if objc_getAssociatedObject(target, &SplitDividerLock.lockedKey) != nil {
                return .zero
            }
            if let existingIMP {
                let fn = unsafeBitCast(existingIMP, to: EffectiveRectIMP.self)
                return fn(target, selector, splitView, proposed, drawn, dividerIndex)
            }
            return proposed
        }
        let newIMP = imp_implementationWithBlock(block)
        if !class_addMethod(cls, selector, newIMP, types), let method {
            method_setImplementation(method, newIMP)
        }
    }
}

#Preview {
    // Outside a split view there is nothing to pin: the view draws nothing and changes nothing.
    SplitColumnThicknessPin(width: 300)
        .frame(width: 300, height: 40)
}
