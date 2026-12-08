import AppKit
import ObjectiveC
import Testing

@testable import whitenoise_mac

@MainActor
@Suite(.serialized)
struct SplitDividerLockTests {
    /// Locking a split view controller that AppKit is already observing via KVO (such as
    /// `NSTouchBarFinder` observing `touchBar`) must preserve its `NSKVONotifying_` isa so later
    /// observer removal does not jump to null inside `_NSKeyValueRetainedObservationInfoForObject`.
    @Test func lockingKVOObservedSplitViewControllerPreservesKVOAndLocksOnlyThatInstance() throws {
        let locked = NSSplitViewController()
        let unlocked = NSSplitViewController()
        let proposed = NSRect(x: 300, y: 0, width: 6, height: 400)

        let observer = NSObject()
        // `_NSTouchBarFinderObservation` observes both `nextResponder` and `touchBar` via KVO,
        // isa-swizzling the controller to `NSKVONotifying_NSSplitViewController`.
        locked.addObserver(observer, forKeyPath: "nextResponder", options: [], context: nil)
        locked.addObserver(observer, forKeyPath: "touchBar", options: [], context: nil)
        let kvoClassBefore: AnyClass = try #require(object_getClass(locked))
        #expect(NSStringFromClass(kvoClassBefore).hasPrefix("NSKVONotifying_"))

        SplitDividerLock.lock(locked, splitView: locked.splitView)

        let kvoClassAfter: AnyClass = try #require(object_getClass(locked))
        #expect(kvoClassAfter === kvoClassBefore)
        #expect(
            locked.splitView(locked.splitView, effectiveRect: proposed, forDrawnRect: proposed, ofDividerAt: 0)
                == .zero)
        #expect(
            unlocked.splitView(unlocked.splitView, effectiveRect: proposed, forDrawnRect: proposed, ofDividerAt: 0)
                != .zero)

        // Removing the KVO observers crashed with SIGSEGV at 0x0 when `SplitDividerLock` subclassed
        // `NSKVONotifying_*` via `object_setClass`.
        locked.removeObserver(observer, forKeyPath: "touchBar", context: nil)
        locked.removeObserver(observer, forKeyPath: "nextResponder", context: nil)
    }
}
