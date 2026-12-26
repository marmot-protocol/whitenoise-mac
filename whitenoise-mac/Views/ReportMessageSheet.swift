import MarmotKit
import SwiftUI

/// Reports one message: to the group's members, privately to the White Noise team, or both.
/// What goes where is `ReportMessageViewModel`'s; this view only lays it out.
///
/// Laid straight on the sheet in the Settings vocabulary: the reason is a name with the native
/// pop-up trailing, the explanation is Profile's About box, and each disclosure is the note under
/// what it describes (M-81, M-142).
struct ReportMessageSheet: View {
    let model: ReportMessageViewModel
    let dismiss: () -> Void
    /// The pop-up opens on a placeholder, so nothing is reported until the reporter picks a reason.
    @State private var chosenReason: ReportReasonFfi?
    @Environment(\.initialReportReason) private var initialReason

    var body: some View {
        @Bindable var model = model
        VStack(alignment: .leading, spacing: 0) {
            Text(L10n.string("Report Message"))
                .font(.title3.weight(.semibold))
                .foregroundStyle(WNColor.textPrimary)
                .accessibilityAddTraits(.isHeader)
                .frame(maxWidth: .infinity, alignment: .leading)
                // The fields' leading margin, so the title sits on their edge.
                .padding(.horizontal, 20)
                .padding(.top, 20)

            // The fields sit straight on the sheet, with no grouped box around them: the
            // explanation is already a bordered field, and a box around it read as a box in a box.
            VStack(alignment: .leading, spacing: 16) {
                ReportReasonPicker(reason: $chosenReason)
                    .onAppear { if let initialReason { chosenReason = initialReason } }
                    .disabled(model.isLocked)
                    .onChange(of: chosenReason) { _, reason in
                        if let reason { model.reason = reason }
                    }

                // The explanation and the note on who reads it stay together, 8 pt apart, with
                // the sheet's 16 pt rhythm between this group and the reason above.
                VStack(alignment: .leading, spacing: 8) {
                    ReportExplanationField(text: $model.explanation, isEnabled: !model.isLocked)
                    if let firstGroupFootnote {
                        SettingsFooterText(firstGroupFootnote)
                    }
                }

                // The team copy is a choice only where the group also gets the report; in a
                // direct chat it is the only destination, so its note sits under the fields.
                if model.reportsToGroup && model.canReportToTeam {
                    VStack(alignment: .leading, spacing: 8) {
                        WNToggle(
                            L10n.string("Send to White Noise"),
                            isOn: $model.sendsToTeam,
                            presentation: .checkbox
                        )
                        .disabled(model.isLocked)
                        if model.reportsToTeam {
                            SettingsFooterText(Self.teamFootnote)
                        }
                    }
                }

                if model.error != nil {
                    SettingsErrorView(error: model.error)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 20)
            .padding(.top, 16)
            .padding(.bottom, 4)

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
                    model.beginSubmit(onSubmitted: { dismiss() })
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

/// The reason: its name leading, the native pop-up trailing, as Settings › Appearance › Language
/// draws it.
private struct ReportReasonPicker: View {
    @Binding var reason: ReportReasonFfi?

    var body: some View {
        // Outside a form a menu picker puts its pop-up right after the label, so the row is laid
        // out by hand: the name leading, the pop-up trailing.
        HStack {
            Text(L10n.string("Reason"))
                .accessibilityHidden(true)
            Spacer(minLength: 12)
            Picker(L10n.string("Reason"), selection: $reason) {
                Text(L10n.string("Choose a Reason")).tag(ReportReasonFfi?.none)
                ForEach(ReportPresentation.reasons, id: \.self) { reason in
                    Text(ReportPresentation.title(reason)).tag(ReportReasonFfi?.some(reason))
                }
            }
            .pickerStyle(.menu)
            .labelsHidden()
            .fixedSize()
        }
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

            // The name shows once, above the field: no placeholder repeating it inside. The
            // title stays the field's accessible name.
            TextField(L10n.string("Explanation (optional)"), text: $text, prompt: Text(verbatim: ""), axis: .vertical)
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
    ReportReasonPicker(reason: $reason)
        .padding(20)
        .frame(width: 460)
}

extension EnvironmentValues { @Entry var initialReportReason: ReportReasonFfi? = nil }
