//
//  SettingsToggleLabel.swift
//  whitenoise-mac
//

import SwiftUI

/// A settings switch's label (M-33): what the switch is called and, when the name alone does not
/// say it, one sentence on what turning it on does. The optional glyph keeps a row in a column of
/// switches that already wear one.
struct SettingsToggleLabel: View {
    let title: String
    var subtitle: String?
    var systemImage: String?

    var body: some View {
        if let systemImage {
            Label {
                SettingsToggleLabelText(title: title, subtitle: subtitle)
            } icon: {
                Image(systemName: systemImage)
            }
        } else {
            SettingsToggleLabelText(title: title, subtitle: subtitle)
        }
    }
}

/// The title over its subtitle, shared by both shapes of `SettingsToggleLabel`.
///
/// A disabled row recedes as a whole, words included: the grouped form dims only the control, so
/// a dependent switch whose precondition is off would otherwise still read as live.
private struct SettingsToggleLabelText: View {
    @Environment(\.isEnabled) private var isEnabled

    let title: String
    let subtitle: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title)
                .foregroundStyle(isEnabled ? WNColor.backgroundContentPrimary : WNColor.backgroundContentTertiary)
            if let subtitle {
                Text(subtitle)
                    .font(.caption)
                    .foregroundStyle(isEnabled ? WNColor.backgroundContentSecondary : WNColor.backgroundContentTertiary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

#Preview {
    Form {
        Toggle(isOn: .constant(true)) {
            SettingsToggleLabel(
                title: "Share usage and telemetry",
                subtitle: "Automatically shares feature-use counts and app performance with White Noise.",
                systemImage: "waveform.path.ecg"
            )
        }
        Toggle(isOn: .constant(false)) {
            SettingsToggleLabel(
                title: "Send read receipts",
                subtitle: "Lets people in a chat see when you have read their messages."
            )
        }
        Toggle(isOn: .constant(true)) {
            SettingsToggleLabel(title: "Show link previews")
        }
        Toggle(isOn: .constant(true)) {
            SettingsToggleLabel(
                title: "Native push",
                subtitle: "Disabled: the label recedes with the switch."
            )
        }
        .disabled(true)
    }
    .formStyle(.grouped)
    .frame(width: 480)
}
