//
//  SignOutSheet.swift
//  whitenoise-mac
//
//  The one way out of an account, and the one place that decides whether its local data
//  goes with it.
//

import SwiftUI

/// Signing out of the active account, with or without wiping it off this Mac.
struct SignOutSheet: View {
    /// Which teardown is running, once one is.
    private enum Stage: Equatable {
        case signingOut
        case wiping

        var labelKey: String {
            switch self {
            case .signingOut: "Signing out…"
            case .wiping: "Signing out and wiping data…"
            }
        }
    }

    @Environment(WorkspaceState.self) private var workspace
    @Environment(SessionState.self) private var session
    @Environment(SettingsWindowCoordinator.self) private var settings: SettingsWindowCoordinator?
    @Environment(\.dismiss) private var dismiss

    let account: AccountItem

    /// Off by default so signing out preserves local data unless the user explicitly opts in and
    /// clears the type-to-confirm gate.
    @State private var wipesLocalData = false
    @State private var confirmationInput = ""
    @State private var stage: Stage?

    private var challenge: String {
        AccountWipeConfirmation.challenge(
            displayName: account.displayName,
            accountRef: account.accountRef,
            fallback: L10n.string("WIPE")
        )
    }

    private var isConfirmed: Bool {
        AccountWipeConfirmation.matches(confirmationInput, challenge: challenge)
    }

    /// This account has other linked devices here, so a wipe first hands this device's removal to
    /// them. Known only for the account whose scope is open, which is the one this sheet signs out.
    private var handsOffToLinkedDevices: Bool {
        guard let scope = session.accountScope, scope.account.id == account.id else { return false }
        return !scope.deviceLinking.otherDevices.isEmpty
    }

    private var canSignOut: Bool {
        stage == nil && (!wipesLocalData || isConfirmed)
    }

    var body: some View {
        // A small version of the onboarding card (M-108): the glass ✕ in the header row, the
        // profile centred under it, the one option, then one large action at the bottom.
        VStack(spacing: 20) {
            SignOutSheetHeader(isBusy: stage != nil, onClose: { dismiss() })

            SignOutAccountIdentity(account: account)

            VStack(alignment: .leading, spacing: 12) {
                // An option of this one sign-out, not a setting, so a checkbox rather than a switch,
                // worded like the explanation under it and the red button it turns on. The
                // explanation is part of the checkbox's label, so it lines up with the label's text
                // rather than with the box, and the tint stays monochrome (M-22). It describes what
                // checking the box does and stays the same either way; the button title already
                // shows the state.
                WNToggle(isOn: $wipesLocalData, presentation: .checkbox) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(L10n.string("Erase data from this Mac"))

                        SettingsFooterText(
                            L10n.string(
                                "Removes this account and all of its local data from this Mac. This can’t be undone.")
                        )
                        if wipesLocalData, handsOffToLinkedDevices {
                            SettingsFooterText(L10n.string(LinkedDeviceHandOff.note))
                        }
                    }
                }
                .disabled(stage != nil)

                if wipesLocalData {
                    SignOutWipeConfirmationField(
                        challenge: challenge,
                        confirmationInput: $confirmationInput,
                        isDisabled: stage != nil
                    )
                }

                // Above the button, so the action stays the sheet's last row.
                if let error = settings?.lastError {
                    SettingsErrorView(error: error)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            // The one action, full width at the onboarding buttons' size (M-108). No Cancel: the
            // ✕ and Escape close the sheet.
            SignOutConfirmButton(
                wipesLocalData: wipesLocalData,
                isBusy: stage != nil,
                busyLabel: stage.map { L10n.string($0.labelKey) },
                action: { Task { await signOut() } }
            )
            .disabled(stage == nil && !canSignOut)
            .wnButtonShape(.capsule)
            .controlSize(.extraLarge)
        }
        .padding(20)
        .frame(width: 380)
        .interactiveDismissDisabled(stage != nil)
        .onAppear {
            workspace.setSettingsError(nil)
        }
        .onChange(of: wipesLocalData) { _, wipesLocalData in
            if !wipesLocalData { confirmationInput = "" }
        }
        .onChange(of: account.id) {
            wipesLocalData = false
            confirmationInput = ""
        }
    }

    private func signOut() async {
        guard canSignOut else { return }
        // Captured before the teardown: once it succeeds the host may hand this sheet another
        // account, and `.onChange(of: account.id)` resets the toggle under the await.
        let wipes = wipesLocalData
        if wipes {
            stage = .wiping
            session.reportWipe(await workspace.removeAccount(account))
        } else {
            stage = .signingOut
            await workspace.signOutAccount(account)
        }
        stage = nil
        // Dismiss only when the teardown actually ran, read off the account list it left behind —
        // the rule `DeleteProfileRemoval` follows — and never off `lastError`. There are three
        // outcomes, and `lastError` cannot tell the last two apart:
        //  - Nothing was torn down (the core refused, or another account change held the gate):
        //    the account is still signed in. The sheet stays, so the error it draws in its
        //    `SettingsErrorView` is read rather than dismissed with it.
        //  - The exit ran and the app moved on, to the profile chooser or onboarding: dismissing
        //    covers the first, and is harmless in the second, which takes the sheet with it.
        //  - The exit ran and the app switched straight into the only profile left, whose
        //    settings then failed to load. That error is the survivor's and stays on `lastError`
        //    for its settings page; it is no reason to keep this sheet up. The host re-renders it
        //    for the now-active survivor, so staying would put a Sign Out button for the wrong
        //    identity under the reader's cursor.
        guard Self.exitSucceeded(for: account, wipedLocalData: wipes, in: workspace.accounts) else {
            return
        }
        dismiss()
    }

    /// Whether the exit this sheet ran went through for `account`, judged from the account list
    /// the workspace holds afterwards. A wipe succeeded when the account is gone from this Mac; a
    /// sign-out when it is gone or still listed but signed out.
    static func exitSucceeded(for account: AccountItem, wipedLocalData: Bool, in accounts: [AccountItem]) -> Bool {
        guard let remaining = accounts.first(where: { $0.id == account.id }) else { return true }
        return !wipedLocalData && remaining.signedOut
    }
}

/// The sheet's header row, as the onboarding card draws its own (M-108): the glass ✕ leading,
/// which Escape also presses, and the sheet's name centred over the row.
private struct SignOutSheetHeader: View {
    let isBusy: Bool
    let onClose: () -> Void

    var body: some View {
        HStack {
            GlassCircleCloseButton(appearance: .glass, action: onClose)
                .keyboardShortcut(.cancelAction)
                .accessibilityLabel(Text(L10n.string("Close")))
                // A running teardown cannot be walked away from; the sheet also refuses
                // interactive dismissal then.
                .disabled(isBusy)
            Spacer(minLength: 0)
        }
        .frame(height: MessagesLayout.circleControlSize)
        .overlay {
            Text(L10n.string("Sign Out"))
                .font(.headline)
                .accessibilityAddTraits(.isHeader)
        }
    }
}

/// The sheet's task button. Signing out keeps this Mac's data and can be undone by signing in
/// again, so it is the prominent action with Return, drawn like onboarding's primary button;
/// only a wipe, which cannot be undone, turns it red and takes Return away (M-22, M-31).
private struct SignOutConfirmButton: View {
    let wipesLocalData: Bool
    let isBusy: Bool
    /// What is running, read out as the button's value while it runs.
    let busyLabel: String?
    let action: () -> Void

    var body: some View {
        if wipesLocalData {
            Button(role: .destructive, action: action) {
                SignOutConfirmLabel(title: L10n.string("Sign Out and Erase Data"), isBusy: isBusy)
            }
            .accessibilityValue(Text(busyLabel ?? ""))
            .wnDestructiveButtonStyle()
        } else {
            Button(action: action) {
                SignOutConfirmLabel(title: L10n.string("Sign Out"), isBusy: isBusy)
            }
            .accessibilityValue(Text(busyLabel ?? ""))
            .modifier(SignOutPrimaryChrome())
            .keyboardShortcut(.defaultAction)
        }
    }
}

/// Onboarding's primary tier (M-108): prominent glass in the monochrome fill on macOS 26, whose
/// label takes the fill's content ink; the native prominent button before it.
private struct SignOutPrimaryChrome: ViewModifier {
    func body(content: Content) -> some View {
        if #available(macOS 26.0, *) {
            content
                .foregroundStyle(WNColor.fillContentPrimary)
                .buttonStyle(.glassProminent)
                .tint(WNColor.fillPrimary)
        } else {
            content.wnPrimaryButtonStyle()
        }
    }
}

private struct SignOutConfirmLabel: View {
    /// Names the erase when the sheet wipes this Mac's data, so the red button says all it does.
    let title: String
    let isBusy: Bool

    var body: some View {
        HStack(spacing: 8) {
            if isBusy {
                ProgressView().controlSize(.small)
            }
            Text(title)
        }
        .frame(maxWidth: .infinity)
    }
}

/// The profile being signed out, centred under the header like the onboarding card's hero.
private struct SignOutAccountIdentity: View {
    let account: AccountItem

    var body: some View {
        VStack(spacing: 12) {
            ProfileImageAvatarView(
                seed: account.accountIdHex,
                // The display name, as the Profile page passes it, so the monogram is the same two
                // letters wherever this account is shown.
                initials: account.displayName,
                sanitizedPictureURL: account.sanitizedPictureURL,
                size: 72,
                isSelected: false
            )

            VStack(spacing: 4) {
                Text(account.displayName)
                    .font(.title3.weight(.semibold))
                    .lineLimit(1)
                CopyableKeyLabel(accountIdHex: account.accountIdHex, showsCopyButton: false)
            }
        }
        .frame(maxWidth: .infinity)
    }
}

private struct SignOutWipeConfirmationField: View {
    let challenge: String
    @Binding var confirmationInput: String
    let isDisabled: Bool

    var body: some View {
        // The phrase to type is named in the sentence above the field; the field's own prompt
        // stays neutral, so an empty field never looks as though the name is already typed.
        VStack(alignment: .leading, spacing: 8) {
            SettingsFooterText(
                String(
                    format: L10n.string(
                        "Type “%@” to confirm permanent removal of this account and its local data."),
                    challenge)
            )

            TextField(
                L10n.string("Erase data from this Mac"),
                text: $confirmationInput,
                prompt: Text(L10n.string("Profile name"))
            )
            .labelsHidden()
            .textFieldStyle(.roundedBorder)
            .autocorrectionDisabled()
            .disabled(isDisabled)
        }
    }
}

#Preview("Sign out sheet") {
    SignOutSheet(account: AccountItem.samples[0])
        .environment(WorkspaceState.preview())
        .environment(SessionState())
}

#Preview("Sign out buttons") {
    VStack(spacing: 12) {
        SignOutConfirmButton(wipesLocalData: false, isBusy: false, busyLabel: nil, action: {})
        SignOutConfirmButton(wipesLocalData: true, isBusy: false, busyLabel: nil, action: {})
        SignOutConfirmButton(wipesLocalData: true, isBusy: true, busyLabel: "Signing out…", action: {})
    }
    .wnButtonShape(.capsule)
    .controlSize(.extraLarge)
    .frame(width: 340)
    .padding()
}

#Preview("Sign out header and identity") {
    VStack(spacing: 20) {
        SignOutSheetHeader(isBusy: false, onClose: {})
        SignOutAccountIdentity(account: AccountItem.samples[0])
    }
    .environment(WorkspaceState.preview())
    .frame(width: 340)
    .padding(20)
}
