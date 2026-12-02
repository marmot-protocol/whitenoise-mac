//
//  DeleteProfileSettingsView.swift
//  whitenoise-mac
//
//  Settings → Delete Profile, ported from `whitenoise-ios`'s deletion form (`SignOutForm` with
//  `intent: .deleteProfile`): what deletion takes with it and what it cannot reach, then the
//  typed confirmation and the one button that acts. The profile being deleted is named by the
//  selected sidebar card and by the confirmation prompt, which asks for its name, so the page
//  repeats no identity card above the consequences and the button fits at the opening size.
//
//  A page rather than a sheet because that is what iOS does — the row pushes a destination — and
//  because the explanation is the point of the page: six labelled consequences do not fit in the
//  sign-out sheet, whose wipe toggle stays the quick way to leave and erase at once.
//

import SwiftUI

struct DeleteProfileSettingsView: View {
    let model: DeleteProfileViewModel
    let account: AccountItem
    let isAccountMutationInProgress: Bool
    /// The profile has other linked devices, so deleting it here hands this device's removal to
    /// them and they keep its chats.
    var handsOffToLinkedDevices = false

    private var challenge: String {
        AccountWipeConfirmation.challenge(
            displayName: account.displayName,
            accountRef: account.accountRef,
            fallback: L10n.string("WIPE")
        )
    }

    var body: some View {
        SettingsScaffold(title: L10n.string("Delete Profile")) {
            SettingsSection {
                ForEach(DeleteProfileConsequence.list(handsOffToLinkedDevices: handsOffToLinkedDevices)) {
                    consequence in
                    DeleteProfileConsequenceRow(consequence: consequence)
                }
            }

            DeleteProfileConfirmationForm(
                model: model,
                account: account,
                challenge: challenge,
                isAccountMutationInProgress: isAccountMutationInProgress
            )
        }
        .onAppear { model.beginVisit() }
    }
}

/// One thing deletion does, as iOS words it. Catalog keys, localized at the row.
struct DeleteProfileConsequence: Identifiable, Equatable {
    let title: String
    let detail: String

    var id: String { title }

    /// What deleting does. With linked devices the profile's groups aren't left: the other devices
    /// keep the chats and remove this one, as the Sign Out sheet's wipe says.
    static func list(handsOffToLinkedDevices: Bool) -> [DeleteProfileConsequence] {
        guard handsOffToLinkedDevices else { return all }
        return all.map { consequence in
            switch consequence.title {
            case "Groups":
                DeleteProfileConsequence(
                    title: "Groups",
                    detail: LinkedDeviceHandOff.note
                )
            case "If you sign in again":
                DeleteProfileConsequence(
                    title: "If you sign in again",
                    detail:
                        "You can sign in again with a saved private key and keep the same Nostr identity. Linking this Mac to one of your other devices brings back the chats that device is in."
                )
            default: consequence
            }
        }
    }

    static let all: [DeleteProfileConsequence] = [
        DeleteProfileConsequence(
            title: "Chats and media",
            detail: "Your local chats, media, and drafts will be deleted. Signing in again won’t restore them."
        ),
        DeleteProfileConsequence(
            title: "Private key",
            detail: "Your private key will be removed from this Mac. You’ll need a saved copy to sign in again."
        ),
        DeleteProfileConsequence(
            title: "Groups",
            detail: "You’ll leave your groups and need new invitations to rejoin."
        ),
        DeleteProfileConsequence(
            title: "Profile settings",
            detail: "This profile’s local settings will be removed. Your other profiles are unaffected."
        ),
        DeleteProfileConsequence(
            title: "Copies elsewhere",
            detail: "Messages and profile information held by other people or independent relays may remain."
        ),
        DeleteProfileConsequence(
            title: "If you sign in again",
            detail:
                "You can sign in again with a saved private key and keep the same Nostr identity. Your deleted chats and media won’t be restored, and you’ll need new invitations to rejoin groups."
        ),
    ]
}

private struct DeleteProfileConsequenceRow: View {
    let consequence: DeleteProfileConsequence

    var body: some View {
        // No padding of its own: the form's row insets space the six evenly.
        VStack(alignment: .leading, spacing: 2) {
            // Lighter than the section headers, so the six read as items of one group.
            Text(L10n.string(consequence.title))
                .font(.body.weight(.medium))
                .accessibilityAddTraits(.isHeader)
            Text(L10n.string(consequence.detail))
                .font(.subheadline)
                .foregroundStyle(WNColor.backgroundContentSecondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// The gate and the button: the phrase to type above a bordered field, and the one red
/// action trailing in the section footer (M-33). The phrase is typed exactly — see
/// `ProfileDeletionConfirmation`.
struct DeleteProfileConfirmationForm: View {
    @Bindable var model: DeleteProfileViewModel
    let account: AccountItem
    let challenge: String
    let isAccountMutationInProgress: Bool

    private var canDelete: Bool {
        model.canDelete(challenge: challenge, isAccountMutationInProgress: isAccountMutationInProgress)
    }

    var body: some View {
        SettingsSection(
            footer: model.showsExtraWhitespaceHint(challenge: challenge)
                ? L10n.string("Remove extra spaces before or after the profile name.") : nil
        ) {
            // The phrase to type stays in view above the field rather than in its placeholder,
            // which vanishes with the first keystroke. A sentence naming the profile, never the
            // bare name, which would read as already typed.
            VStack(alignment: .leading, spacing: 6) {
                Text(DeleteProfileConfirmationHint.prompt(challenge: challenge))
                    .accessibilityHidden(true)

                TextField(
                    DeleteProfileConfirmationHint.prompt(challenge: challenge),
                    text: $model.confirmation,
                    prompt: Text(L10n.string("Profile name"))
                )
                .labelsHidden()
                // Apple's rounded field at full width, so the edit area shows before the first keystroke;
                // a plain field in the card reads as a blank row.
                .textFieldStyle(.roundedBorder)
                .frame(maxWidth: .infinity)
                .autocorrectionDisabled()
                .disabled(model.isDeleting)
                // No submit action: Return in the field never deletes. Only the button does.
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            if model.error != nil {
                SettingsErrorView(error: model.error)
            }
        } footerActions: {
            Button(role: .destructive, action: submit) {
                HStack(spacing: 8) {
                    if model.isDeleting {
                        ProgressView().controlSize(.small)
                    }
                    Text(L10n.string(model.isDeleting ? "Deleting…" : "Delete Profile"))
                }
            }
            // The page's one red control (M-5): a regular Settings capsule, trailing like the
            // other pages' actions (M-4, M-33).
            .wnDestructiveButtonStyle()
            // Stays red with its spinner while the deletion runs, as iOS's loading button does,
            // rather than greying out as though the gate had closed. `submit` still ignores taps:
            // the gate is shut while busy.
            .disabled(!model.isDeleting && !canDelete)
        }
    }

    private func submit() {
        guard canDelete else { return }
        Task {
            await model.delete(
                account: account,
                challenge: challenge,
                isAccountMutationInProgress: isAccountMutationInProgress
            )
        }
    }
}

/// The label over the field: "Type “<name>” to confirm".
enum DeleteProfileConfirmationHint {
    static func prompt(challenge: String) -> String {
        String(format: L10n.string("Type “%@” to confirm"), challenge)
    }
}

#Preview {
    DeleteProfileSettingsView(
        model: .preview(),
        account: AccountItem.samples[0],
        isAccountMutationInProgress: false
    )
    .environment(WorkspaceState.preview())
    .frame(width: 640, height: 820)
}
