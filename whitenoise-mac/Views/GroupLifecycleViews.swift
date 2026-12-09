//
//  GroupLifecycleViews.swift
//  whitenoise-mac
//
//  How a group that is being ended, or has ended, reads outside its inspector: in place of the
//  composer, and (while it is ending) as a capsule on its sidebar row.
//

import SwiftUI

/// Replaces the composer while a group is ending and after it has ended. The core blocks every
/// send in both states, so no input is offered; the transcript stays readable.
struct GroupLifecycleComposerNotice: View {
    let lifecycle: GroupLifecycle

    var body: some View {
        // The same unboxed, centred footer as a membership that ended: either way nothing can be
        // sent here any more.
        ComposerEndedFooter(title: lifecycle.composerNotice ?? "", systemImage: lifecycle.symbolName)
            .accessibilityIdentifier("composer.groupLifecycle")
    }
}

/// "Ending" on a sidebar row: a neutral `WNBadge` status word, like the leave badge (M-24). An
/// ended group wears none: its row's preview line says "Group ended" instead.
struct GroupLifecycleBadge: View {
    let lifecycle: GroupLifecycle

    var body: some View {
        WNBadge(text: lifecycle.sidebarBadgeLabel ?? "", emphasis: .neutral)
            .help(lifecycle.composerNotice ?? "")
    }
}

#Preview("Composer notice") {
    VStack(spacing: 12) {
        GroupLifecycleComposerNotice(lifecycle: .ending)
        GroupLifecycleComposerNotice(lifecycle: .ended)
    }
    .padding()
    .frame(width: 480)
}

#Preview("Sidebar badge") {
    GroupLifecycleBadge(lifecycle: .ending)
        .padding()
}
