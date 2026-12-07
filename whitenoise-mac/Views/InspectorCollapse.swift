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

/// The binding and transcript share the shown state. A temporary hide finishes laying out the
/// native split before a quick return can narrow the transcript again.
@MainActor
@Observable
final class ConversationInspectorPresentation {
    private(set) var isShown = false
    @ObservationIgnored private var reveal: DispatchWorkItem?

    /// AppKit can report the last collapse while a fresh reveal is waiting for its turn.
    func dismissVisibleInspector(in window: NSWindow?, workspace: WorkspaceState) {
        guard isShown else { return }
        InspectorCollapse.closeChatInfo(in: window, workspace: workspace)
    }

    func update(from wasWanted: Bool, to wants: Bool, in window: NSWindow?) {
        reveal?.cancel()
        reveal = nil
        guard wants else {
            isShown = false
            if wasWanted { InspectorCollapse.collapseNow(in: window) }
            return
        }
        guard !wasWanted else {
            isShown = true
            return
        }
        // Give the window its new minimum before AppKit starts opening the split (M-148).
        let work = DispatchWorkItem { [weak self] in MainActor.assumeIsolated { self?.isShown = true } }
        reveal = work
        DispatchQueue.main.async(execute: work)
    }
}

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
            contentView.layoutSubtreeIfNeeded()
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
