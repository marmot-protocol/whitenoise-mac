import MarmotKit
import SwiftUI

struct GroupModerationSection: View {
    @Environment(\.locale) private var locale
    let model: GroupSafetyViewModel
    let canModerate: Bool
    let onForgotten: () -> Void
    @State private var isPresented = false

    var body: some View {
        if canModerate {
            Section(L10n.string("Moderation", locale: locale)) {
                Button {
                    isPresented = true
                } label: {
                    HStack {
                        Label(L10n.string("Reports", locale: locale), systemImage: "exclamationmark.bubble")
                        Spacer()
                        if !model.reports.isEmpty {
                            Text(String(model.reports.count))
                                .foregroundStyle(WNColor.backgroundContentSecondary)
                        }
                    }
                }
            }
            .sheet(isPresented: $isPresented) {
                GroupModerationSheet(
                    model: model,
                    dismiss: { isPresented = false },
                    onForgotten: {
                        isPresented = false
                        onForgotten()
                    }
                )
                .environment(\.locale, locale)
            }
        }
    }
}

private struct GroupModerationSheet: View {
    @Environment(\.locale) private var locale
    let model: GroupSafetyViewModel
    let dismiss: () -> Void
    let onForgotten: () -> Void
    @State private var dismissingReport: ContentReportFfi?
    @State private var showsForgetConfirmation = false
    @State private var actionError: String?

    var body: some View {
        VStack(spacing: 0) {
            Text(L10n.string("Moderation", locale: locale))
                .font(.headline)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 20)
                .padding(.top, 16)
                .padding(.bottom, 12)

            Divider()

            FittedSheetScrollView(maximumHeight: FittedSheetSize.moderationMaximumScrollHeight) {
                VStack(alignment: .leading, spacing: 12) {
                    if model.reports.isEmpty, !model.isLoadingReports {
                        Text(L10n.string("No reports to review.", locale: locale))
                            .font(.subheadline)
                            .foregroundStyle(WNColor.backgroundContentSecondary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }

                    ForEach(model.reports.filter { !$0.dismissed }, id: \.reportIdHex) { report in
                        GroupModerationReportCard(
                            report: report,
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

                    Divider()
                        .padding(.top, 8)

                    Button(L10n.string("Delete Local Group", locale: locale), role: .destructive) {
                        showsForgetConfirmation = true
                    }
                    .disabled(model.isModerating)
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
        .confirmationDialog(
            L10n.string("Delete local group?", locale: locale),
            isPresented: $showsForgetConfirmation,
            titleVisibility: .visible
        ) {
            Button(L10n.string("Delete Local Group", locale: locale), role: .destructive) {
                Task { await forgetGroup() }
            }
            Button(L10n.string("Cancel", locale: locale), role: .cancel) {}
        } message: {
            Text(
                L10n.string(
                    "This deletes this group’s local history and state without leaving or ending the group for other members. Downloaded media caches on this device are also cleared. Old invitations cannot restore it; ask a member to send a fresh invitation after the reset.",
                    locale: locale
                )
            )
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

    private func forgetGroup() async {
        do {
            if try await model.forgetLocally() {
                onForgotten()
            }
        } catch {
            actionError = UserFacingError.message(for: error)
        }
    }
}

private struct GroupModerationReportCard: View {
    @Environment(\.locale) private var locale
    let report: ContentReportFfi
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
                    DisplayText.short(report.reporter, head: 12, tail: 8)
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
        dismiss: {}
    )
    .padding()
    .frame(width: 620)
}
