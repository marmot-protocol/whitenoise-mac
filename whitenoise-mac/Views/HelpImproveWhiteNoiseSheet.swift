//
//  HelpImproveWhiteNoiseSheet.swift
//  whitenoise-mac
//
//  The one-time data-sharing choice, offered over Chats the first time an identity gets there on
//  a Mac that has not answered it yet.
//
//  Worded and behaving as iOS's `DiagnosticsConsentSheet` does: the two switches first, each saying
//  what it shares, then a footer that says the choice covers every account on this device and where
//  to change it, with a "What’s shared" link to the full disclosure. The choices apply the moment
//  they are flipped, so there is no Save and no Cancel — only closing, which records "leave both
//  off" as a decline when nothing was chosen, so MarmotKit's receipt stops being pending and a
//  second account signed up on this Mac is not asked again. Done stays up if that write fails;
//  Escape closes regardless, leaving the receipt pending, so the sheet can always be dismissed.
//  Back and Done are the visible actions in the normal sheet (board round 2026-12-04f).
//  If Done cannot record the decline, the header also offers Close while Done can retry.
//
//  The two switches are `DataSharingToggleRows`, the same rows Privacy & Security shows, so this
//  offers exactly the settings it claims to and cannot drift from them.
//

import SwiftUI

struct HelpImproveWhiteNoiseSheet: View {
    let model: DiagnosticsSettingsViewModel
    let onClose: () -> Void

    @State private var showsSharingDetails = false
    @State private var isFinishing = false
    @State private var didFailToFinish = false

    var body: some View {
        VStack(spacing: 0) {
            HelpImproveWhiteNoiseHeader(
                showsSharingDetails: showsSharingDetails,
                showsClose: didFailToFinish && model.isPromptPending && model.error != nil,
                isCloseDisabled: isFinishing || !model.canFinishPrompt,
                onBack: { showsSharingDetails = false },
                onClose: { finish(dismissingAfterFailure: true) }
            )
            Divider()
            if showsSharingDetails {
                DiagnosticsSharingDetailsView()
            } else {
                HelpImproveWhiteNoiseChoices(
                    model: model,
                    onShowSharingDetails: { showsSharingDetails = true }
                )
            }
            Divider()
            HelpImproveWhiteNoiseFooter(
                isDisabled: isFinishing || !model.canFinishPrompt,
                onDone: { finish(dismissingAfterFailure: false) }
            )
        }
        .frame(width: 480, height: 460)
        .onChange(of: model.error) { _, error in
            if error == nil { didFailToFinish = false }
        }
        .task {
            if model.settings == nil { await model.load() }
        }
    }

    /// Done leaves a failed decline open for retry. Escape and the header Close may dismiss it.
    private func finish(dismissingAfterFailure: Bool) {
        guard !isFinishing else { return }
        isFinishing = true
        Task {
            let canClose =
                if dismissingAfterFailure { await model.dismissPrompt() } else { await model.finishPrompt() }
            isFinishing = false
            if canClose {
                onClose()
            } else if !dismissingAfterFailure {
                didFailToFinish = model.isPromptPending && model.error != nil
                if didFailToFinish { showsSharingDetails = false }
            }
        }
    }
}

/// The title — or "What’s shared" with a Back chevron while the disclosure is up.
///
/// Escape can dismiss the normal prompt. After a failed Done, the same action is also visible.
private struct HelpImproveWhiteNoiseHeader: View {
    let showsSharingDetails: Bool
    let showsClose: Bool
    /// While a write is in flight the prompt cannot close, and Back is just
    /// navigation inside the sheet.
    let isCloseDisabled: Bool
    let onBack: () -> Void
    let onClose: () -> Void

    var body: some View {
        HStack(spacing: 8) {
            if showsSharingDetails {
                GlassCircleCloseButton(symbol: "chevron.left", help: "Back", appearance: .outline, action: onBack)
                Text(L10n.string("What’s shared"))
                    .font(.headline)
            } else {
                Text(L10n.string("Help Improve White Noise"))
                    .font(.headline)
            }
            Spacer()
            if showsClose {
                GlassCircleCloseButton(appearance: .outline, action: onClose)
                    .accessibilityLabel(L10n.string("Close"))
                    .disabled(isCloseDisabled)
            }
        }
        .background {
            Button(L10n.string("Close"), action: onClose)
                .keyboardShortcut(.cancelAction)
                .disabled(isCloseDisabled)
                .opacity(0)
                .frame(width: 0, height: 0)
                .accessibilityHidden(true)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
    }
}

private struct HelpImproveWhiteNoiseChoices: View {
    let model: DiagnosticsSettingsViewModel
    let onShowSharingDetails: () -> Void

    var body: some View {
        Form {
            Section {
                DataSharingToggleRows(model: model)
            } footer: {
                VStack(alignment: .leading, spacing: 8) {
                    if let explanation = model.promptExplanation {
                        Text(explanation)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Text(
                        L10n.string(
                            "These choices apply to all accounts on this device. You can change them anytime in Settings → Privacy & Security → Diagnostics & Improvements."
                        )
                    )
                    .fixedSize(horizontal: false, vertical: true)
                    Button(action: onShowSharingDetails) {
                        Text(L10n.string("What’s shared")).underline()
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(WNColor.backgroundContentPrimary)
                }
                .font(.caption)
                .foregroundStyle(WNColor.backgroundContentSecondary)
                .frame(maxWidth: .infinity, alignment: .leading)
            }

            // A build with no telemetry or audit credentials refuses the write and reports why.
            // Without this the switch would spring back under the pointer with no explanation.
            SettingsErrorView(error: model.error?.message)
        }
        .formStyle(.grouped)
        .scrollContentBackground(.hidden)
    }
}

private struct HelpImproveWhiteNoiseFooter: View {
    let isDisabled: Bool
    let onDone: () -> Void

    var body: some View {
        HStack {
            Spacer()
            Button(L10n.string("Done"), action: onDone)
                .wnPrimaryButtonStyle()
                .keyboardShortcut(.defaultAction)
                .disabled(isDisabled)
        }
        .wnSheetFooterButtons()
        .padding(.horizontal, 20)
        .padding(.vertical, 12)
    }
}

#Preview {
    HelpImproveWhiteNoiseSheet(model: .preview(), onClose: {})
}
