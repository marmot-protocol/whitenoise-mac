import MarmotKit
import SwiftUI

/// Reports one message: to the group's members, privately to the White Noise team, or both.
/// What goes where is `ReportMessageViewModel`'s; this view only lays it out.
///
/// One grouped form, written in the Settings vocabulary: the reason is the menu row Settings ›
/// Appearance › Language uses, the explanation is Profile's About box, and each disclosure is the
/// note under its group (M-81, M-142).
struct ReportMessageSheet: View {
    let model: ReportMessageViewModel
    let dismiss: () -> Void
    /// The pop-up opens on a placeholder, so nothing is reported until the reporter picks a reason.
    @State private var chosenReason: ReportReasonFfi?

    var body: some View {
        @Bindable var model = model
        VStack(alignment: .leading, spacing: 0) {
            Text(L10n.string("Report Message"))
                .font(.title3.weight(.semibold))
                .foregroundStyle(WNColor.textPrimary)
                .accessibilityAddTraits(.isHeader)
                .frame(maxWidth: .infinity, alignment: .leading)
                // The grouped form's own leading margin, so the title sits on the groups' edge.
                .padding(.horizontal, 20)
                .padding(.top, 20)

            Form {
                SettingsSection(footer: firstGroupFootnote) {
                    ReportReasonPicker(reason: $chosenReason)
                        .disabled(model.isLocked)
                        .onChange(of: chosenReason) { _, reason in
                            if let reason { model.reason = reason }
                        }

                    ReportExplanationField(text: $model.explanation, isEnabled: !model.isLocked)
                }

                // The team copy is a choice only where the group also gets the report; in a
                // direct chat it is the only destination, so its note sits under the first group.
                if model.reportsToGroup && model.canReportToTeam {
                    SettingsSection(footer: model.reportsToTeam ? Self.teamFootnote : nil) {
                        WNToggle(
                            L10n.string("Send to White Noise"),
                            isOn: $model.sendsToTeam,
                            presentation: .checkbox
                        )
                        .disabled(model.isLocked)
                    }
                }

                if model.error != nil {
                    Section {
                        SettingsErrorView(error: model.error)
                    }
                }
            }
            .formStyle(.grouped)
            .scrollContentBackground(.hidden)
            // Fitted: the form is as tall as its groups, never a scroll view inside a sheet.
            .scrollDisabled(true)

            HStack {
                Spacer()
                if model.isSending {
                    ProgressView()
                        .controlSize(.small)
                }
                // One minimum for both, so the pair reads as matched capsules.
                Button {
                    guard !model.isSending else { return }
                    dismiss()
                } label: {
                    Text(L10n.string("Cancel")).frame(minWidth: 72)
                }
                .wnSecondaryButtonStyle()
                .disabled(model.isSending)
                .keyboardShortcut(.cancelAction)
                Button {
                    model.beginSubmit(onSubmitted: dismiss)
                } label: {
                    Text(L10n.string("Report")).frame(minWidth: 72)
                }
                .wnPrimaryButtonStyle()
                // No Return default: Return in the explanation field would send an irreversible
                // report. Live only once a reason is chosen.
                .disabled(!model.canSubmit || chosenReason == nil)
            }
            .wnSheetFooterButtons()
            .padding(.horizontal, 20)
            .padding(.bottom, 20)
        }
        .frame(width: 460)
        .opensWithoutFieldFocus()
        .interactiveDismissDisabled(model.isSending)
        .onDisappear {
            model.cancelSubmissionTask()
        }
    }

    /// The note under the reason and explanation: who can read them.
    private var firstGroupFootnote: String? {
        if model.reportsToGroup {
            return L10n.string(
                "Reports are shared inside this encrypted group. Group members can read your report and explanation."
            )
        }
        return model.reportsToTeam ? Self.teamFootnote : nil
    }

    private static var teamFootnote: String {
        L10n.string(
            "Your report and the sender’s public key are sent privately to the White Noise team. The message itself isn’t shared, and the sender isn’t notified."
        )
    }
}

/// The reason as a Settings menu row: its name leading, the native pop-up trailing, as
/// Settings › Appearance › Language draws it.
private struct ReportReasonPicker: View {
    @Binding var reason: ReportReasonFfi?

    var body: some View {
        Picker(L10n.string("Reason"), selection: $reason) {
            Text(L10n.string("Choose a Reason")).tag(ReportReasonFfi?.none)
            ForEach(ReportPresentation.reasons, id: \.self) { reason in
                Text(ReportPresentation.title(reason)).tag(ReportReasonFfi?.some(reason))
            }
        }
        .pickerStyle(.menu)
    }
}

/// The explanation as Profile's About box: its name above and Apple's rounded field below,
/// three lines at rest and growing to six. Return inserts a newline.
private struct ReportExplanationField: View {
    @Binding var text: String
    let isEnabled: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(L10n.string("Explanation (optional)"))
                .accessibilityHidden(true)

            TextField(L10n.string("Explanation (optional)"), text: $text, axis: .vertical)
                .labelsHidden()
                .multilineTextAlignment(.leading)
                .lineLimit(3...6)
                .wnRoundedField()
                // Ink caret instead of the system accent.
                .tint(WNColor.fillPrimary)
                .frame(maxWidth: .infinity, alignment: .leading)
                .disabled(!isEnabled)
        }
    }
}

#Preview("Group and White Noise") {
    ReportMessageSheet(
        model: ReportMessageViewModel(
            eligibility: MessageModerationEligibility(
                reportsToGroup: true,
                reportsToTeam: true,
                canBlockAuthor: true,
                authorAccountIdHex: String(repeating: "a", count: 64)
            ),
            dependencies: .inert
        ),
        dismiss: {}
    )
}

#Preview("Direct chat") {
    ReportMessageSheet(
        model: ReportMessageViewModel(
            eligibility: MessageModerationEligibility(
                reportsToGroup: false,
                reportsToTeam: true,
                canBlockAuthor: true,
                authorAccountIdHex: String(repeating: "a", count: 64)
            ),
            dependencies: .inert
        ),
        dismiss: {}
    )
}

#Preview("Reason row") {
    @Previewable @State var reason: ReportReasonFfi? = nil
    Form {
        Section {
            ReportReasonPicker(reason: $reason)
        }
    }
    .formStyle(.grouped)
    .frame(width: 460, height: 120)
}
