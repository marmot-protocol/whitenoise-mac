//
//  GroupLifecycleViews.swift
//  whitenoise-mac
//
//  How a group that is being ended, or has ended, reads outside its inspector: in place of the
//  composer, and (while it is ending) as a capsule on its sidebar row.
//

import MarmotKit
import SwiftUI

/// Replaces the composer while a group is ending, after it has ended, and once it has been
/// reinitialized to a post-quantum successor. The core blocks every send in these states, so no
/// input is offered; the transcript stays readable.
struct GroupLifecycleComposerNotice: View {
    let lifecycle: GroupLifecycle
    var reinitSuccessorStatus: ReInitSuccessorStatusFfi?
    var isDismissingReinitNotice = false
    var dismissReinitNoticeFailure: String?
    var onDismissReinitNotice: (() -> Void)?

    var body: some View {
        if lifecycle == .reinitialized, reinitSuccessorStatus == .notReceived {
            VStack(spacing: 8) {
                Label(
                    L10n.string("Upgraded chat didn’t arrive"),
                    systemImage: "exclamationmark.triangle"
                )
                .font(.subheadline.weight(.medium))
                .foregroundStyle(.primary)

                Text(
                    L10n.string(
                        "This chat was upgraded to quantum-safe encryption, but the upgraded chat didn’t arrive on this Mac. Dismiss this notice to keep this chat as read-only history; a new invitation can bring you back."
                    )
                )
                .font(.footnote)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 460)

                if let dismissReinitNoticeFailure {
                    Text(dismissReinitNoticeFailure)
                        .font(.footnote)
                        .foregroundStyle(WNColor.intentionErrorContent)
                        .multilineTextAlignment(.center)
                }

                if let onDismissReinitNotice {
                    Button(L10n.string("Dismiss"), action: onDismissReinitNotice)
                        .wnSecondaryButtonStyle()
                        .disabled(isDismissingReinitNotice)
                        .accessibilityIdentifier("composer.reinitSuccessorNotReceived.dismiss")
                }
            }
            .padding(.vertical, 12)
            .frame(maxWidth: .infinity)
            .accessibilityIdentifier("composer.reinitSuccessorNotReceived")
        } else {
            // The same unboxed, centred footer as a membership that ended: either way nothing can
            // be sent here any more.
            ComposerEndedFooter(title: footerTitle, systemImage: lifecycle.symbolName)
                .accessibilityIdentifier("composer.groupLifecycle")
        }
    }

    private var footerTitle: String {
        if lifecycle == .reinitialized, reinitSuccessorStatus == .awaiting {
            return L10n.string(
                "This chat is upgrading to quantum-safe encryption. Waiting for the upgraded chat to arrive…"
            )
        }
        return lifecycle.composerNotice ?? ""
    }
}

/// "Ending" or "Upgrading" on a sidebar row: a neutral `WNBadge` status word, like the leave badge
/// (M-24). An ended group wears none: its row's preview line says "Group ended" instead.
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
        GroupLifecycleComposerNotice(lifecycle: .reinitialized, reinitSuccessorStatus: .awaiting)
        GroupLifecycleComposerNotice(
            lifecycle: .reinitialized,
            reinitSuccessorStatus: .notReceived,
            onDismissReinitNotice: {}
        )
        GroupLifecycleComposerNotice(lifecycle: .reinitialized, reinitSuccessorStatus: .dismissed)
    }
    .padding()
    .frame(width: 480)
}

#Preview("Sidebar badge") {
    HStack(spacing: 8) {
        GroupLifecycleBadge(lifecycle: .ending)
        GroupLifecycleBadge(lifecycle: .reinitialized)
    }
    .padding()
}
