import Foundation
import MarmotKit
import SwiftUI

/// What MDK's sign-out-and-wipe left undone, worded for the user. Shown after the account is gone,
/// so the shell hosts it: the sign-out sheet and the Delete Profile page leave with the account.
///
/// Nil when there is nothing to say: everything was handed off or left and the local copy is gone.
/// `siblingsNotReached` is always said, even when everything else was clean, because the other
/// devices may still list this one until the user removes it from one of them.
nonisolated struct AccountWipeReport: Identifiable, Equatable {
    let id = UUID()
    let lines: [String]

    init?(outcome: WipeOutcomeFfi) {
        var lines: [String] = []
        if outcome.siblingsNotReached {
            lines.append(
                L10n.string(
                    "Your other devices couldn’t be reached. They may still list this device until you remove it from one of them."
                ))
        }
        if outcome.groupsLeftToSiblings > 0 {
            lines.append(
                String(
                    format: L10n.string("Chats left to your other devices to finish: %lld."),
                    Int64(outcome.groupsLeftToSiblings)))
        }
        if !outcome.groupLeaveFailures.isEmpty {
            lines.append(
                String(
                    format: L10n.string("Chats this device couldn’t leave: %lld."),
                    Int64(outcome.groupLeaveFailures.count)))
        }
        if !outcome.keyPackageFailures.isEmpty {
            lines.append(L10n.string("Some key packages couldn’t be removed from relays."))
        }
        if !outcome.localCleanup.completed {
            lines.append(L10n.string("Some of this profile’s data couldn’t be removed from this device."))
        }
        guard !lines.isEmpty else { return nil }
        self.lines = lines
    }

    static func == (lhs: AccountWipeReport, rhs: AccountWipeReport) -> Bool { lhs.id == rhs.id }
}

extension View {
    /// `isEnabled` false leaves the report to another host, such as a sheet over this view.
    func accountWipeReportAlert(_ session: SessionState, isEnabled: Bool = true) -> some View {
        let report = isEnabled ? session.wipeReportToShow : nil
        return alert(
            L10n.string("Signed Out"),
            isPresented: Binding(
                get: { isEnabled && session.wipeReportToShow != nil },
                set: { presented in
                    // Hidden by an unlink notice isn't read: it shows once the notice is answered.
                    if isEnabled, !presented, session.deviceUnlinks.notice == nil, session.wipeReport == report {
                        session.dismissWipeReport()
                    }
                }
            ),
            presenting: report
        ) { shown in
            Button(L10n.string("OK"), role: .cancel) {
                if session.wipeReport == shown { session.dismissWipeReport() }
            }
        } message: { report in
            Text(report.lines.joined(separator: "\n\n"))
        }
    }
}

/// What wiping a profile with other linked devices does, said before the user confirms: MDK hands
/// this device's removal to them in the chats they share (a device linked without "Add to all my
/// chats" isn't in every one), and leaves every chat itself if it can't reach them. A catalog
/// key, localized where it is drawn.
nonisolated enum LinkedDeviceHandOff {
    static let note =
        "Your other devices keep the chats they’re in and will finish removing this one from them. This can take about 30 seconds. If they can’t be reached, this device leaves your chats instead."
}
