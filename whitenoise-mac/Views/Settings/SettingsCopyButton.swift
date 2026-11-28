//
//  SettingsCopyButton.swift
//  whitenoise-mac
//

import SwiftUI

/// A Settings row's text copy button (M-4): "Copy" — or a more specific title — that reads
/// "Copied" for the confirmation window, in the same neutral tier (M-22, no green checkmark).
///
/// Both titles are always laid out and one is hidden, so the capsule keeps the width of the
/// longer one instead of resizing under the pointer when the confirmation flips. VoiceOver reads
/// `actionDescription`, and `CopyToClipboardButton` announces the copy itself.
struct SettingsCopyButton: View {
    let title: String
    /// The full value written to the pasteboard.
    let value: String
    /// Localized description of the action, e.g. "Copy npub", for the help tag and VoiceOver.
    let actionDescription: String
    /// See `CopyToClipboardButton.concealed`.
    var concealed = true

    var body: some View {
        CopyToClipboardButton(
            value: value,
            actionDescription: actionDescription,
            concealed: concealed
        ) { isConfirming in
            ZStack {
                Text(title)
                    .opacity(isConfirming ? 0 : 1)
                Text(L10n.string("Copied"))
                    .opacity(isConfirming ? 1 : 0)
            }
        }
        .wnSecondaryButtonStyle()
    }
}

#Preview {
    Form {
        SettingsSection {
            HStack(spacing: 8) {
                SettingsValueRow(title: "npub", value: "npub1example…", monospaced: true)
                SettingsCopyButton(
                    title: "Copy",
                    value: "npub1example",
                    actionDescription: "Copy npub",
                    concealed: false
                )
            }
        }
    }
    .formStyle(.grouped)
    .wnButtonShape(.capsule)
    .environment(WorkspaceState.preview())
    .frame(width: 520, height: 160)
}
