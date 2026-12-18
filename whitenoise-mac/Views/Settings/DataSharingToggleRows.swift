import MarmotKit
import SwiftUI

/// The two device-wide diagnostics decisions share one feature model on both the settings page
/// and the first-run prompt. MarmotKit owns the usage consent receipt; audit-log recording remains
/// an independent choice because it controls durable group diagnostics on this Mac.
///
/// Each switch says what it shares in its own row, in the words iOS uses, so the reader does not
/// have to find the explanation in a footer that describes both at once.
struct DataSharingToggleRows: View {
    /// Which of the two switches to draw. Settings draws them one at a time so the usage
    /// switch's status rows can sit directly under it; the first-run prompt shows both together.
    enum Rows {
        case both
        case usage
        case groupLogs
    }

    let model: DiagnosticsSettingsViewModel
    /// Settings rows carry no glyph (M-33); the first-run prompt keeps them.
    var showsSymbols = true
    /// Both the first-run prompt and Settings use the brief usage subtitle. Settings puts the full
    /// usage explanation in the section footer. Only the preview shows it beneath the switch.
    var usageExplanation: UsageExplanation = .brief
    var rows: Rows = .both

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

    private var showsUsage: Bool { rows != .groupLogs }
    private var showsGroupLogs: Bool { rows != .usage }

    private var isSaving: Bool {
        (showsUsage && model.isSavingUsage) || (showsGroupLogs && model.isSavingAudit)
    }

    var body: some View {
        if showsUsage {
            UsageSharingToggle(model: model, showsSymbols: showsSymbols, explanation: usageExplanation)
        }

        if showsGroupLogs {
            GroupLogSharingToggle(model: model, showsSymbols: showsSymbols)
        }

        if isSaving {
            HStack(spacing: 10) {
                ProgressView()
                    .controlSize(.small)
                Text(L10n.string("Saving…"))
                    .foregroundStyle(WNColor.backgroundContentSecondary)
            }
        }
    }
}

private struct UsageSharingToggle: View {
    let model: DiagnosticsSettingsViewModel
    let showsSymbols: Bool
    let explanation: DataSharingToggleRows.UsageExplanation

    var body: some View {
        WNToggle(
            isOn: Binding(
                get: { model.settings?.decision == .granted },
                set: { enabled in Task { await model.setEnabled(enabled) } }
            )
        ) {
            SettingsToggleLabel(
                title: L10n.string("Share usage and telemetry"),
                subtitle: explanation.text,
                systemImage: showsSymbols ? "waveform.path.ecg" : nil
            )
        }
        .disabled(model.settings == nil || model.isLoading || model.isSavingUsage)
        .settingsSearchTarget(.usageSharing)
    }
}

private struct GroupLogSharingToggle: View {
    let model: DiagnosticsSettingsViewModel
    let showsSymbols: Bool

    var body: some View {
        WNToggle(
            isOn: Binding(
                get: { model.auditSettings?.enabled == true },
                set: { enabled in Task { await model.setAuditEnabled(enabled) } }
            )
        ) {
            SettingsToggleLabel(
                title: L10n.string("Share group diagnostic logs"),
                subtitle: L10n.string(
                    "Automatically shares technical group logs, including group and message identifiers. May include logs already on this Mac."
                ),
                systemImage: showsSymbols ? "doc.text.magnifyingglass" : nil
            )
        }
        .disabled(model.auditSettings == nil || model.isLoading || model.isSavingAudit)
        .settingsSearchTarget(.groupDiagnosticLogs)
    }
}

#Preview {
    Form {
        DataSharingToggleRows(model: .preview())
    }
    .frame(width: 520, height: 240)
}

#Preview("Settings rows") {
    Form {
        Section {
            DataSharingToggleRows(model: .preview(), showsSymbols: false, usageExplanation: .full, rows: .usage)
            DataSharingToggleRows(model: .preview(), showsSymbols: false, rows: .groupLogs)
        }
    }
    .formStyle(.grouped)
    .frame(width: 520, height: 320)
}
