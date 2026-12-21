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

/// The width the window's content asks for. The window's minimum is 940 pt (the chat list, a
/// transcript and Chat Info). While Chat Info shows, SwiftUI hosts the pane beside the content, so
/// the content asks for 940 minus the pane's 340 pt (M-148).
enum ChatInfoWindowMinimum {
    static let fullWidth: CGFloat = 940

    /// The reduced width also holds while a close settles (`holdsReducedMinimum`), whichever chat
    /// or account is selected by then: the pane is leaving either way (#1419).
    static func contentWidth(
        showsMessengerChrome: Bool, holdsReducedMinimum: Bool, wantsChatInfoPane: Bool,
        paneBelongsToSelectedChat: Bool
    ) -> CGFloat {
        guard showsMessengerChrome,
            holdsReducedMinimum || (wantsChatInfoPane && paneBelongsToSelectedChat)
        else { return fullWidth }
        return fullWidth - MessagesLayout.chatInfoColumnWidth
    }
}

/// Keeps the window's reduced minimum width for a few run-loop turns after Chat Info closes.
///
/// While Chat Info shows, the window's content gives the 340 pt pane its room and asks for 600 pt
/// instead of 940 (`ContentView.minimumContentWidth`). Asking for 940 again in the same moment as
/// the close makes AppKit's last collapse step check that minimum while the pane still counts, so
/// the window grows by the pane's width (#1419). The minimum comes back once the pane is gone.
@MainActor
@Observable
final class ReducedMinimumHold {
    /// Main run-loop turns that cover the pane's removal: the presentation state change, SwiftUI's
    /// own collapse of the split item and the layout pass that follows it. Measured, not derived:
    /// nothing public reports when SwiftUI's `_setCollapsed` is done. The split item is already
    /// collapsed by `collapseNow`, so the split view's own notifications fire before the step that
    /// grows the window, and a probe on the pane's state would answer too early. Too few turns bring
    /// back the growth of #1419; too many only leave the window draggable below 940 pt a moment.
    static let settleTurns = 3

    private(set) var isHolding = false

    /// Tells a hold's own turns from an older hold's. Cancelling a `Task` cannot do this job: the
    /// hold waits whole turns of the main run loop, which a `Task` cannot wait for (`Task.yield()`
    /// is not a turn, and a clock sleep is the timer this replaces), and a turn already queued
    /// cannot be recalled. So an older hold's last turn can still arrive after a newer `begin`;
    /// only the turns of the latest `generation` count.
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private let schedule: (@escaping () -> Void) -> Void

    /// `schedule` runs its work on a later turn of the main run loop.
    init(schedule: @escaping (@escaping () -> Void) -> Void = ReducedMinimumHold.scheduleOnMain) {
        self.schedule = schedule
    }

    nonisolated static func scheduleOnMain(_ work: @escaping () -> Void) {
        DispatchQueue.main.async(execute: work)
    }

    /// Starts holding. A hold started while another runs replaces it, so the older hold's turns
    /// never release the newer one.
    func begin(afterTurns turns: Int = ReducedMinimumHold.settleTurns) {
        generation += 1
        isHolding = true
        release(generation: generation, turnsLeft: turns)
    }

    private func release(generation: Int, turnsLeft: Int) {
        schedule { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.generation == generation else { return }
                if turnsLeft > 1 {
                    self.release(generation: generation, turnsLeft: turnsLeft - 1)
                } else {
                    self.isHolding = false
                }
            }
        }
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
