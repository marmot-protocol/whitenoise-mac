//
//  InspectorCollapse.swift
//  whitenoise-mac
//
//  Closes a window's inspector column in the same event that asks for it (M-148). SwiftUI takes
//  the inspector's content away at once but collapses its split item a few frames later, so for
//  those frames the window shows an empty strip beside a chat still laid out narrow. Collapsing
//  the item here first makes the pane and the narrow chat go in one frame.
//

import AppKit
import SwiftUI

enum InspectorCollapse {
    @MainActor
    static func closeChatInfo(in window: NSWindow?, workspace: WorkspaceState) {
        var transaction = Transaction(animation: nil)
        transaction.disablesAnimations = true
        collapseNow(in: window)
        withTransaction(transaction) { workspace.closeGroupDetails() }
    }

    @MainActor
    static func collapseNow(in window: NSWindow?) {
        guard let contentView = window?.contentView, let item = inspectorItem(in: contentView) else { return }
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0
            context.allowsImplicitAnimation = false
            item.isCollapsed = true
        }
    }

    @MainActor
    private static func inspectorItem(in view: NSView) -> NSSplitViewItem? {
        if let split = view as? NSSplitView, let controller = split.delegate as? NSSplitViewController,
            let item = controller.splitViewItems.first(where: { $0.behavior == .inspector && !$0.isCollapsed })
        {
            return item
        }
        for subview in view.subviews {
            if let item = inspectorItem(in: subview) { return item }
        }
        return nil
    }
}
