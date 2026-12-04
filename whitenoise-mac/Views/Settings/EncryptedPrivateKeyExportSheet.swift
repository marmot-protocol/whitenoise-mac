//
//  EncryptedPrivateKeyExportSheet.swift
//  whitenoise-mac
//
//  Backing up the active account's private key: one sheet for both ways (M-134). "Protect with a
//  password" is on by default and sets the password for a NIP-49 (`ncryptsec1`) export; turned off,
//  the fields go and Export… asks first, with the warning the page used to show for its own
//  no-password button, before the plain key is saved. Either way the save panel follows.
//

import SwiftUI

struct EncryptedPrivateKeyExportSheet: View {
    @Environment(WorkspaceState.self) private var workspace
    @Environment(SettingsWindowCoordinator.self) private var settings: SettingsWindowCoordinator?
    @Environment(\.dismiss) private var dismiss

    /// Saves the key without a password; runs only after the warning is accepted.
    let exportWithoutPassword: @MainActor () async -> Void

    @State private var protectsWithPassword = true
    @State private var isConfirmingRawExport = false
    @State private var password = ""
    @State private var confirmation = ""

    private var isReady: Bool {
        !protectsWithPassword || PrivateKeyExportPasswordEntry.isReady(password: password, confirmation: confirmation)
    }

    private var showsMismatch: Bool {
        PrivateKeyExportPasswordEntry.showsMismatch(password: password, confirmation: confirmation)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(L10n.string("Back Up Private Key"))
                .font(.title3.weight(.semibold))
                .accessibilityAddTraits(.isHeader)

            // An option of this one backup, not a setting, so a checkbox (C06–C09).
            WNToggle(isOn: $protectsWithPassword, presentation: .checkbox) {
                Text(L10n.string("Protect with a password"))
            }
            .disabled(workspace.isExportingPrivateKey)

            if protectsWithPassword {
                VStack(alignment: .leading, spacing: 8) {
                    SecureField(L10n.string("Password"), text: $password)
                        .textFieldStyle(.roundedBorder)
                    SecureField(L10n.string("Confirm Password"), text: $confirmation)
                        .textFieldStyle(.roundedBorder)

                    if showsMismatch {
                        SettingsStatusNote(
                            text: L10n.string("Passwords don't match."),
                            intention: .failure,
                            systemImage: "exclamationmark.circle.fill"
                        )
                    } else {
                        Text(
                            L10n.string(
                                "Use a long, unique password. You'll need it to open the encrypted backup. White Noise never stores it."
                            )
                        )
                        .font(.subheadline)
                        .foregroundStyle(WNColor.backgroundContentSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                    }
                }

                if !password.isEmpty {
                    PasswordStrengthReadout(strength: .evaluate(password))
                }
            }

            // Above the footer, so the buttons stay the sheet's last row.
            if let error = settings?.lastError {
                SettingsErrorView(error: error)
            }

            // The sheet footer (M-4, M-31): large capsules, Cancel then the task verb, trailing.
            HStack {
                Spacer()

                if workspace.isExportingPrivateKey {
                    ProgressView()
                        .controlSize(.small)
                }

                // One minimum for both, so the pair reads as matched capsules.
                Button {
                    dismiss()
                } label: {
                    Text(L10n.string("Cancel")).frame(minWidth: 72)
                }
                .wnSecondaryButtonStyle()
                .keyboardShortcut(.cancelAction)
                .disabled(workspace.isExportingPrivateKey)

                Button {
                    if protectsWithPassword {
                        Task { await export() }
                    } else {
                        isConfirmingRawExport = true
                    }
                } label: {
                    // With an ellipsis when the warning follows.
                    Text(L10n.string(protectsWithPassword ? "Export" : "Export…")).frame(minWidth: 72)
                }
                .wnPrimaryButtonStyle()
                .keyboardShortcut(.defaultAction)
                .disabled(!isReady || workspace.isExportingPrivateKey)
            }
            .wnButtonShape(.capsule)
            .controlSize(.large)

        }
        .padding(20)
        .frame(width: 420)
        .interactiveDismissDisabled(workspace.isExportingPrivateKey)
        // No field takes focus when the sheet opens (M-31). Password is the first field in the key
        // loop, so Tab still reaches it first.
        .opensWithoutFieldFocus()
        .onAppear {
            workspace.setSettingsError(nil)
        }
        .onChange(of: protectsWithPassword) { _, protects in
            if !protects {
                password = ""
                confirmation = ""
            }
        }
        .confirmationDialog(
            L10n.string("Export Without a Password?"),
            isPresented: $isConfirmingRawExport,
            titleVisibility: .visible
        ) {
            Button(L10n.string("Export Key"), role: .destructive) {
                Task {
                    await exportWithoutPassword()
                    dismiss()
                }
            }
            Button(L10n.string("Cancel"), role: .cancel) {}
        } message: {
            Text(
                L10n.string(
                    "We recommend exporting with a password to protect your private key. Without one, anyone with the exported key can use your profile. Keep it safe and don't share it."
                ))
        }
    }

    private func export() async {
        if await workspace.exportActiveAccountPrivateKey(.encrypted, passphrase: password) {
            dismiss()
        }
    }
}

/// The strength rating: the word, then the bar.
private struct PasswordStrengthReadout: View {
    let strength: PrivateKeyExportPasswordStrength

    private var intention: SettingsStatusNote.Intention {
        switch strength {
        case .low: .failure
        case .fair: .warning
        case .strong: .success
        }
    }

    var body: some View {
        HStack(spacing: 12) {
            Text(L10n.string("Strength"))
                .font(.subheadline)
                .foregroundStyle(WNColor.backgroundContentSecondary)

            Text(L10n.string(strength.labelKey))
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(intention.color)

            Spacer(minLength: 8)

            ProgressView(
                value: Double(strength.rawValue),
                total: PrivateKeyExportPasswordStrength.scale
            )
            .tint(intention.color)
            .frame(width: 120)
            .accessibilityHidden(true)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(L10n.string("Strength")))
        .accessibilityValue(Text(L10n.string(strength.labelKey)))
    }
}

#Preview("Encrypted private key export") {
    EncryptedPrivateKeyExportSheet(exportWithoutPassword: {})
        .environment(WorkspaceState.preview())
}
