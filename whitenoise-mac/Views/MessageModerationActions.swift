import SwiftUI

/// Report and Block for one message row, shared by the context menu and the hover strip's overflow
/// so both offer the same actions (`MessageRowAction.all`).
struct MessageModerationActions {
    let eligibility: MessageModerationEligibility
    let report: () -> Void
    let block: () -> Void
}

/// The author a picked Block is waiting on confirmation for.
struct MessageBlockTarget: Identifiable, Hashable {
    let accountIdHex: String
    let reporterID: ObjectIdentifier

    init(accountIdHex: String, reporter: ModerationReporter) {
        self.accountIdHex = accountIdHex
        reporterID = ObjectIdentifier(reporter)
    }

    var id: Self { self }
}

extension View {
    /// The Report Message sheet and the Block confirmation a message row opens. Owned by the row
    /// because the menu that picked them is gone by the time either shows.
    func messageModerationPresentations(
        report: Binding<ReportMessageViewModel?>,
        blockTarget: Binding<MessageBlockTarget?>,
        reporter: ModerationReporter?
    ) -> some View {
        modifier(
            MessageModerationPresentations(report: report, blockTarget: blockTarget, reporter: reporter)
        )
    }
}

private struct MessageModerationPresentations: ViewModifier {
    @Binding var report: ReportMessageViewModel?
    @Binding var blockTarget: MessageBlockTarget?
    let reporter: ModerationReporter?

    func body(content: Content) -> some View {
        content
            .sheet(item: $report) { model in
                ReportMessageSheet(model: model, dismiss: { report = nil })
            }
            .blockUserConfirmation(target: $blockTarget, reporter: reporter)
    }
}

extension View {
    /// "Block This User?" with Block User and — when this build can reach the White Noise team —
    /// Block and Report. The report is sent only after the block is confirmed. Neither answers
    /// Return; Escape cancels (M-31).
    func blockUserConfirmation(
        target: Binding<MessageBlockTarget?>,
        reporter: ModerationReporter?
    ) -> some View {
        noDefaultConfirmation(item: target) { target in
            var choices: [NoDefaultConfirmationChoice] = []
            if let reporter, ObjectIdentifier(reporter) == target.reporterID {
                if reporter.isAvailable {
                    choices.append(
                        .init(title: L10n.string("Block and Report")) {
                            reporter.startBlocking(accountIdHex: target.accountIdHex, reporting: true)
                        })
                }
                choices.append(
                    .init(title: L10n.string("Block User")) {
                        reporter.startBlocking(accountIdHex: target.accountIdHex, reporting: false)
                    })
            }
            return NoDefaultConfirmationContent(
                title: L10n.string("Block This User?"),
                message: BlockUserConfirmationMessage.text(reportsToTeam: reporter?.isAvailable == true),
                choices: choices,
                cancelTitle: L10n.string("Cancel")
            )
        }
    }
}

struct BlockUserConfirmationMessage: View {
    let reportsToTeam: Bool

    static func text(reportsToTeam: Bool) -> String {
        reportsToTeam
            ? L10n.string("You won't see their messages. Block and Report also notifies the White Noise team.")
            : L10n.string("You won't see their messages.")
    }

    var body: some View {
        Text(Self.text(reportsToTeam: reportsToTeam))
    }
}

#Preview("Block confirmation message") {
    VStack(alignment: .leading, spacing: 12) {
        BlockUserConfirmationMessage(reportsToTeam: true)
        BlockUserConfirmationMessage(reportsToTeam: false)
    }
    .padding()
    .frame(width: 360)
}
