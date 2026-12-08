//
//  AppKitResponderTeardown.swift
//  whitenoise-mac
//
//  Keeps torn-down AppKit panels and custom first-responder views alive across the next display
//  cycle so AppKit's `NSTouchBarFinder` never unregisters KVO observers against freed memory.
//

import AppKit

/// Coordinates safe teardown of custom `NSPanel` windows and `acceptsFirstResponder` `NSView`
/// subclasses.
///
/// AppKit's `NSTouchBarFinder` KVO-observes responders in the key window's chain using unretained
/// pointers and only removes those observations on the next `NSDisplayCycleFlush`. Resigning
/// first responder and deallocating the responder on the same runloop turn leaves a dangling
/// pointer that crashes in `-[_NSTouchBarFinderObservation invalidate]` on the next focus change
/// or alert sheet.
@MainActor
enum AppKitResponderTeardown {
    /// Holds already-detached AppKit objects inert past the next display-cycle flush before
    /// letting ARC deallocate them.
    static func retainAcrossDisplayCycle(_ objects: [AnyObject?]) {
        let retained = objects.compactMap { $0 }
        guard !retained.isEmpty else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(100)) {
            withExtendedLifetime(retained) {}
        }
    }

    /// Convenience overload for single or varargs AppKit objects.
    static func retainAcrossDisplayCycle(_ objects: AnyObject?...) {
        retainAcrossDisplayCycle(objects)
    }

    /// Resigns first responder on `panel` (and any attached sheets), ends attached sheets,
    /// detaches and hides the panel, clears its `contentView`, and keeps the torn-down AppKit
    /// objects alive across the next display cycle.
    static func closePanel(_ panel: NSPanel, restoreParentKey: Bool) {
        let parent = panel.parent
        let sheets = panel.sheets
        for sheet in sheets.reversed() {
            sheet.makeFirstResponder(nil)
            panel.endSheet(sheet, returnCode: .cancel)
        }
        panel.makeFirstResponder(nil)
        parent?.removeChildWindow(panel)
        panel.orderOut(nil)
        let contentView = panel.contentView
        panel.contentView = nil
        if restoreParentKey, parent?.isVisible == true {
            parent?.makeKey()
        }
        retainAcrossDisplayCycle([panel, contentView] + sheets)
    }
}
