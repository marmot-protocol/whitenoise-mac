import SwiftUI

/// The dictation switch and the state of the speech model it needs. Lives in
/// `PreferencesSettingsView`, offered only where `SpeechAnalyzer` exists (macOS 26).
@available(macOS 26.0, *)
struct DictationSettingsSection: View {
    @Environment(SettingsWindowCoordinator.self) private var settings: SettingsWindowCoordinator?
    let preference: DictationPreference
    let installer: DictationModelInstaller
    /// The languages the model is checked for; read from the Mac by default.
    var languages: @MainActor () -> [String] = { DictationLanguages.candidates }

    var body: some View {
        SettingsSection(
            title: L10n.string("Dictation"),
            footer: L10n.string(
                "Click the waveform button in the message field and speak; your words appear in the field for you to check and send. macOS turns your speech into text on this Mac and downloads its speech model from Apple. The audio isn't saved or sent."
            )
        ) {
            WNToggle(
                L10n.string("Dictate Messages"),
                isOn: Binding(
                    get: { preference.isEnabled },
                    set: { preference.setEnabled($0) }
                )
            )
            .settingsSearchTarget(.dictation)

            // The model's row depends on the switch (M-33): it stays on screen while dictation
            // is off, dimmed, rather than the group changing shape under the switch.
            DictationSpeechModelRow(
                status: settings?.speechModelStatus ?? installer.status,
                isDictationEnabled: preference.isEnabled
            ) {
                guard settings?.speechModelStatus == nil else { return }
                installer.install(localeIdentifiers: languages())
            }
            .disabled(!preference.isEnabled)
        }
        .task(id: preference.isEnabled) {
            guard preference.isEnabled, settings?.speechModelStatus == nil else { return }
            await installer.refresh(localeIdentifiers: languages())
        }
    }
}

/// The speech model's status, and the download when macOS offers one, as one row: the status
/// trails the name, with the button beside it (M-4).
///
/// The status is only read while dictation is on — turning the switch off cancels the check — so
/// with dictation off a status nobody has read yet shows as a dash rather than a "Checking…"
/// that would never finish.
@available(macOS 26.0, *)
private struct DictationSpeechModelRow: View {
    @Environment(\.isEnabled) private var isEnabled

    let status: DictationModelStatus
    let isDictationEnabled: Bool
    let download: () -> Void

    var body: some View {
        LabeledContent {
            HStack(spacing: 8) {
                Text(statusText)
                    .foregroundStyle(isEnabled ? WNColor.backgroundContentSecondary : WNColor.backgroundContentTertiary)

                if status.offersDownload {
                    Button(L10n.string("Download"), action: download)
                        .wnSecondaryButtonStyle()
                        .accessibilityLabel(L10n.string("Download Speech Model"))
                }
            }
        } label: {
            // Recedes with the row while dictation is off, like `SettingsToggleLabel`: the form
            // dims only the controls, so the name would otherwise still read as live.
            Text(L10n.string("Speech Model"))
                .foregroundStyle(isEnabled ? WNColor.backgroundContentPrimary : WNColor.backgroundContentTertiary)
        }
    }

    private var statusText: String {
        switch status {
        case .unknown, .checking:
            isDictationEnabled ? status.label : "—"
        default:
            status.label
        }
    }
}

#Preview("Dictation settings") {
    if #available(macOS 26.0, *) {
        Form {
            DictationSettingsSection(
                preference: DictationPreference(defaults: UserDefaults(suiteName: "dictation-settings-preview")!),
                installer: DictationModelInstaller()
            )
        }
        .formStyle(.grouped)
        .frame(width: 520)
    }
}
