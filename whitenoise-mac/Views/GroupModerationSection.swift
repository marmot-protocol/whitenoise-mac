import MarmotKit
import SwiftUI

/// An admin's Reports row: a navigation row with the open report count, opening the review sheet
/// (M-8, M-27).
struct GroupModerationSection: View {
    @Environment(\.locale) private var locale
    let model: GroupSafetyViewModel
    let memberName: (_ accountIdHex: String) -> String
    @State private var isPresented = false

    /// Open reports, as the sheet lists them. With another page still unloaded the count is a
    /// lower bound ("12+"); with none open the row shows no value.
    private var openReportsValue: String {
        let openCount = model.openReports.count
        guard openCount > 0 else { return "" }
        let count = openCount.formatted()
        return model.nextReportCursor == nil ? count : String(format: L10n.string("%@+", locale: locale), count)
    }

    var body: some View {
        Section {
            DetailsDisclosureRow(
                title: L10n.string("Reports", locale: locale),
                systemImage: "exclamationmark.bubble",
                value: openReportsValue
            ) {
                isPresented = true
            }
        }
        .sheet(isPresented: $isPresented) {
            // A sheet's window starts from the system locale, not the app language the presenter
            // was given, and every string in the sheet reads `\.locale`.
            GroupModerationSheet(model: model, memberName: memberName, dismiss: { isPresented = false })
                .environment(\.locale, locale)
        }
    }
}

extension GroupSafetyViewModel {
    /// The reports still waiting for review: what the Reports row counts and the sheet lists.
    fileprivate var openReports: [ContentReportFfi] {
        reports.filter { !$0.dismissed }
    }
}

struct GroupModerationSheet: View {
    @Environment(\.locale) private var locale
    let model: GroupSafetyViewModel
    let memberName: (_ accountIdHex: String) -> String
    let dismiss: () -> Void
    @State private var dismissingReport: ContentReportFfi?
    @State private var actionError: String?

    var body: some View {
        VStack(spacing: 0) {
            Text(L10n.string("Reports", locale: locale))
                .font(.headline)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 20)
                .padding(.top, 16)
                .padding(.bottom, 12)

            Divider()

            FittedSheetScrollView(maximumHeight: FittedSheetSize.moderationMaximumScrollHeight) {
                let openReports = model.openReports
                LazyVStack(alignment: .leading, spacing: 12) {
                    // The list and its empty state read the same open reports; empty only once
                    // there is nothing more to load.
                    if openReports.isEmpty, !model.isLoadingReports, model.nextReportCursor == nil {
                        Text(L10n.string("No reports to review.", locale: locale))
                            .font(.subheadline)
                            .foregroundStyle(WNColor.backgroundContentSecondary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }

                    ForEach(openReports, id: \.reportIdHex) { report in
                        GroupModerationReportCard(
                            report: report,
                            reporterName: memberName(report.reporter),
                            dismiss: { dismissingReport = report }
                        )
                    }

                    if model.nextReportCursor != nil {
                        Button(L10n.string("Load more", locale: locale)) {
                            Task { await model.loadMoreReports() }
                        }
                        .disabled(model.isLoadingReports || model.isModerating)
                    }

                    if model.isLoadingReports {
                        ProgressView()
                            .frame(maxWidth: .infinity)
                    }

                    if let actionError {
                        SettingsErrorView(error: actionError)
                    }
                }
                .padding(20)
            }

            Divider()

            HStack {
                Spacer()
                Button(L10n.string("Done", locale: locale), action: dismiss)
                    .wnSecondaryButtonStyle()
                    .keyboardShortcut(.cancelAction)
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 12)
        }
        .frame(width: FittedSheetSize.moderationWidth)
        .presentationSizing(.fitted)
        .interactiveDismissDisabled(model.isModerating)
        .confirmationDialog(
            L10n.string("Dismiss Report", locale: locale),
            isPresented: Binding(
                get: { dismissingReport != nil },
                set: { if !$0 { dismissingReport = nil } }
            ),
            titleVisibility: .visible,
            presenting: dismissingReport
        ) { report in
            Button(L10n.string("Dismiss", locale: locale)) {
                dismissingReport = nil
                Task { await dismiss(report) }
            }
            Button(L10n.string("Cancel", locale: locale), role: .cancel) {}
        }
    }

    private func dismiss(_ report: ContentReportFfi) async {
        do {
            try await model.dismiss(reportIDs: [report.reportIdHex], explanation: "")
            actionError = nil
        } catch {
            actionError = UserFacingError.message(for: error)
        }
    }
}

private struct GroupModerationReportCard: View {
    @Environment(\.locale) private var locale
    let report: ContentReportFfi
    let reporterName: String
    let dismiss: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline) {
                Label(ReportPresentation.title(report.reason, locale: locale), systemImage: "exclamationmark.bubble")
                    .font(.subheadline.weight(.semibold))
                Spacer()
                Text(Date(timeIntervalSince1970: TimeInterval(report.reportedAt)), style: .date)
                    .font(.caption)
                    .foregroundStyle(WNColor.backgroundContentSecondary)
            }
            Text(
                String(
                    format: L10n.string("Reported by %@", locale: locale),
                    PeerDisplayText.templateFragment(reporterName)
                )
            )
            .font(.callout)
            .foregroundStyle(WNColor.backgroundContentSecondary)
            if !report.explanation.isEmpty {
                Text(String(report.explanation.prefix(1_000)))
                    .textSelection(.enabled)
            }
            SettingsValueRow(
                title: L10n.string("Message ID", locale: locale),
                value: DisplayText.short(report.messageIdHex, head: 12, tail: 8),
                isSelectable: true
            )
            HStack {
                Spacer()
                Button(L10n.string("Dismiss Report", locale: locale), action: dismiss)
                    .buttonStyle(.bordered)
            }
        }
        .padding(16)
        .background(WNColor.fillSecondary, in: RoundedRectangle(cornerRadius: 14))
    }
}

#Preview {
    GroupModerationReportCard(
        report: ContentReportFfi(
            reportIdHex: "report",
            messageIdHex: "message-id",
            messageAuthor: "author",
            reporter: "reporter",
            reason: .spam,
            explanation: "Repeated unsolicited messages",
            reportedAt: 1_700_000_000,
            dismissed: false
        ),
        reporterName: "Alice",
        dismiss: {}
    )
    .padding()
    .frame(width: 620)
}
