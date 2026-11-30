import MarmotKit
import SwiftUI

/// Reports one message: to the group's members, privately to the White Noise team, or both.
/// What goes where is `ReportMessageViewModel`'s; this view only lays it out.
struct ReportMessageSheet: View {
    let model: ReportMessageViewModel
    let dismiss: () -> Void
    /// The pop-up opens on a placeholder, so nothing is reported until the reporter picks a reason.
    @State private var chosenReason: ReportReasonFfi?

    var body: some View {
        @Bindable var model = model
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 16) {
                Text(L10n.string("Report Message"))
                    .font(.title3.weight(.semibold))
                    .foregroundStyle(WNColor.textPrimary)

                ReportReasonPicker(reason: $chosenReason)
                    .disabled(model.isLocked)
                    .onChange(of: chosenReason) { _, reason in
                        if let reason { model.reason = reason }
                    }

                // The app's filled input with its label above, as the other sheets' fields are,
                // rather than a white bordered box with its label as a placeholder.
                WNInput(
                    label: L10n.string("Explanation (optional)"),
                    prompt: "",
                    text: $model.explanation,
                    lineLimit: 3,
                    isEnabled: !model.isLocked
                )
                // Ink caret instead of the system accent.
                .tint(WNColor.fillPrimary)

                if model.reportsToGroup {
                    ReportSheetFootnote(
                        text: L10n.string(
                            "Reports are shared inside this encrypted group. Group members can read your report and explanation."
                        )
                    )
                }

                if model.canReportToTeam {
                    VStack(alignment: .leading, spacing: 6) {
                        if model.reportsToGroup {
                            WNToggle(
                                L10n.string("Send to White Noise"),
                                isOn: $model.sendsToTeam,
                                presentation: .checkbox
                            )
                            .disabled(model.isLocked)
                        }
                        if model.reportsToTeam {
                            ReportSheetFootnote(
                                text: L10n.string(
                                    "Your report and the sender’s public key are sent privately to the White Noise team. The message itself isn’t shared, and the sender isn’t notified."
                                )
                            )
                        }
                    }
                }

                if let error = model.error {
                    ReportSheetErrorText(message: error)
                }
            }
            .padding(20)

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
            // The form above ends in its own 20 pt padding, so the buttons sit 20 pt from it and
            // from the sheet's bottom edge, as they do from the sides.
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
}

/// The reason with its label above a native pop-up as wide as the explanation field below it.
/// The label repeats `WNInput`'s own label (font, colour and spacing), so the sheet's two fields
/// read as one column.
private struct ReportReasonPicker: View {
    @Binding var reason: ReportReasonFfi?

    var body: some View {
        VStack(alignment: .leading, spacing: WNInputMetrics.labelSpacing) {
            Text(L10n.string("Reason"))
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(WNColor.textPrimary)
                .accessibilityHidden(true)
            ReportReasonPopUp(reason: $reason)
        }
    }
}

/// The reason pop-up, filling the column. From macOS 26 a menu picker hugs its title unless asked
/// to size flexibly; earlier releases already stretch it across the frame.
private struct ReportReasonPopUp: View {
    @Binding var reason: ReportReasonFfi?

    var body: some View {
        let picker = Picker(L10n.string("Reason"), selection: $reason) {
            Text(L10n.string("Choose a Reason")).tag(ReportReasonFfi?.none)
            ForEach(ReportPresentation.reasons, id: \.self) { reason in
                Text(ReportPresentation.title(reason)).tag(ReportReasonFfi?.some(reason))
            }
        }
        .pickerStyle(.menu)
        .labelsHidden()
        if #available(macOS 26, *) {
            picker
                .buttonSizing(.flexible)
                .frame(maxWidth: .infinity)
        } else {
            picker
                .frame(maxWidth: .infinity)
        }
    }
}

private struct ReportSheetFootnote: View {
    let text: String

    var body: some View {
        Text(text)
            .font(.caption)
            .foregroundStyle(WNColor.messageReceivedSecondaryContent)
            .fixedSize(horizontal: false, vertical: true)
    }
}

private struct ReportSheetErrorText: View {
    let message: String

    var body: some View {
        Text(message)
            .font(.subheadline)
            .foregroundStyle(WNColor.intentionErrorContent)
            .textSelection(.enabled)
            .fixedSize(horizontal: false, vertical: true)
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

#Preview("Reason pop-up") {
    @Previewable @State var reason: ReportReasonFfi? = nil
    ReportReasonPicker(reason: $reason)
        .padding(20)
        .frame(width: 460)
}
