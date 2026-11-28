import MarmotKit
import SwiftUI

/// The two device-wide diagnostics decisions share one feature model on both the settings page
/// and the first-run prompt. MarmotKit owns the usage consent receipt; audit-log recording remains
/// an independent choice because it controls durable group diagnostics on this Mac.
///
/// Each switch says what it shares in its own row, in the words iOS uses, so the reader does not
/// have to find the explanation in a footer that describes both at once.
struct DataSharingToggleRows: View {
    let model: DiagnosticsSettingsViewModel
    /// How much the usage switch says about itself. The first-run prompt keeps it to one line;
    /// Settings gives the full explanation, including what is never included, under the switch.
    var usageExplanation: UsageExplanation = .brief

    enum UsageExplanation {
        case brief
        case full

        var text: String {
            switch self {
            case .brief:
                L10n.string("Automatically shares feature-use counts and app performance with White Noise.")
            case .full:
                L10n.string(
                    "Shares anonymous reliability, performance, and feature-use data to help improve White Noise. Messages, media, contacts, profile details, and keys are never included."
                )
            }
        }
    }
    /// Settings rows carry no glyph (M-33); the first-run prompt keeps them.
    var showsSymbols = true

    var body: some View {
        WNToggle(
            isOn: Binding(
                get: { model.settings?.decision == .granted },
                set: { enabled in Task { await model.setEnabled(enabled) } }
            )
        ) {
            SettingsToggleLabel(
                title: L10n.string("Share usage and telemetry"),
                subtitle: usageExplanation.text,
                systemImage: showsSymbols ? "waveform.path.ecg" : nil
            )
        }
        .disabled(model.settings == nil || model.isLoading || model.isSavingUsage)

        WNToggle(
            isOn: Binding(
                get: { model.auditSettings?.enabled == true },
                set: { enabled in Task { await model.setAuditEnabled(enabled) } }
            )
        ) {
            SettingsToggleLabel(
                title: L10n.string("Share group diagnostic logs"),
                subtitle: L10n.string(
                    "Automatically shares technical group logs, including group and message identifiers. May include logs already on this device."
                ),
                systemImage: showsSymbols ? "doc.text.magnifyingglass" : nil
            )
        }
        .disabled(model.auditSettings == nil || model.isLoading || model.isSavingAudit)

        if model.isSavingUsage || model.isSavingAudit {
            HStack(spacing: 10) {
                ProgressView()
                    .controlSize(.small)
                Text(L10n.string("Saving…"))
                    .foregroundStyle(WNColor.backgroundContentSecondary)
            }
        }
    }
}

#Preview {
    Form {
        DataSharingToggleRows(model: .preview())
    }
    .frame(width: 520, height: 240)
}

#Preview("Full usage explanation") {
    Form {
        DataSharingToggleRows(model: .preview(), usageExplanation: .full)
    }
    .formStyle(.grouped)
    .frame(width: 520, height: 320)
}
