//
//  DeleteProfileSettingsView.swift
//  whitenoise-mac
//
//  Settings → Delete Profile, ported from `whitenoise-ios`'s deletion form (`SignOutForm` with
//  `intent: .deleteProfile`): what deletion takes with it and what it cannot reach, then a small
//  Delete Profile… button trailing under the card. The typed confirmation lives in the small card
//  that button opens, drawn like Sign Out's (M-135), so the page itself never holds the armed
//  control. The profile being deleted is named by the selected sidebar card and by the card's
//  prompt, which asks for its name, so the page repeats no identity card above the consequences.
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

    @State private var isConfirming = false

    var body: some View {
        SettingsScaffold(title: L10n.string("Delete Profile")) {
            SettingsSection {
                ForEach(DeleteProfileConsequence.list(handsOffToLinkedDevices: handsOffToLinkedDevices)) {
                    consequence in
                    DeleteProfileConsequenceRow(consequence: consequence)
                }
            } footerActions: {
                // A regular-size action trailing under the card, as the page had it before the
                // large button (M-135); the ellipsis says a confirmation follows.
                Button(role: .destructive) {
                    isConfirming = true
                } label: {
                    Text(L10n.string("Delete Profile…"))
                }
                .wnDestructiveButtonStyle()
                .disabled(isAccountMutationInProgress)
            }
        }
        .onAppear { model.beginVisit() }
        .sheet(
            isPresented: $isConfirming, onDismiss: { model.confirmation = "" },
            content: {
                DeleteProfileConfirmationCard(
                    model: model,
                    account: account,
                    isAccountMutationInProgress: isAccountMutationInProgress,
                    onClose: { isConfirming = false }
                )
                .opensWithoutFieldFocus()
            })
    }
}

/// One thing deletion does, as iOS words it. Catalog keys, localized at the row.
nonisolated struct DeleteProfileConsequence: Identifiable, Equatable, Sendable {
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

/// The small card Delete Profile… opens, drawn like Sign Out's (M-135): the clear ✕ and the
/// card's name, one line on what is lost, the phrase to type and its field, then the one red
/// button, off until the typed name matches. The phrase is typed exactly — see
/// `ProfileDeletionConfirmation`. Return in the field never deletes; only the button does.
struct DeleteProfileConfirmationCard: View {
    @Bindable var model: DeleteProfileViewModel
    let account: AccountItem
    let isAccountMutationInProgress: Bool
    let onClose: () -> Void

    /// Derived from `account` rather than passed in, so the phrase and its wording always belong to
    /// the account being deleted.
    private var confirmationChallenge: AccountWipeConfirmation.Challenge {
        AccountWipeConfirmation.Challenge(for: account, fallback: L10n.string("WIPE"))
    }

    private var challenge: String { confirmationChallenge.phrase }

    private var canDelete: Bool {
        model.canDelete(challenge: challenge, isAccountMutationInProgress: isAccountMutationInProgress)
    }

    var body: some View {
        VStack(spacing: 20) {
            ClearGlassCardHeader(
                title: L10n.string("Delete Profile"),
                isCloseDisabled: model.isDeleting,
                onClose: onClose
            )

            VStack(alignment: .leading, spacing: 16) {
                // What cannot be undone, in the gray warning box (M-146).
                ConfirmationWarningNote(
                    text: L10n.string(
                        "Removes this account and all of its local data from this Mac. This can’t be undone.")
                )

                VStack(alignment: .leading, spacing: 12) {
                    VStack(alignment: .leading, spacing: 8) {
                        // The phrase stays in view above the field rather than in its placeholder,
                        // which vanishes with the first keystroke. It starts over the field's
                        // text, not at its edge (M-146).
                        Text(DeleteProfileConfirmationHint.prompt(challenge: challenge))
                            .font(.body.weight(.medium))
                            .padding(.horizontal, WNPillFieldMetrics.horizontalPadding)
                            .accessibilityHidden(true)

                        TextField(
                            DeleteProfileConfirmationHint.prompt(challenge: challenge),
                            text: $model.confirmation,
                            prompt: Text(L10n.string(confirmationChallenge.fieldPlaceholderKey))
                        )
                        .labelsHidden()
                        // The drawn pill at the red button's height, so the field and the button
                        // under it are one size (M-145, M-146).
                        .wnPillField(.drawn)
                        .controlSize(.large)
                        .autocorrectionDisabled()
                        .disabled(model.isDeleting)

                        if model.showsExtraWhitespaceHint(challenge: challenge) {
                            PillFieldNote(text: L10n.string(confirmationChallenge.whitespaceHintKey))
                        }
                    }

                    if model.error != nil {
                        SettingsErrorView(error: model.error)
                    }

                    // Keep the destructive role and use the destructive button style for its red fill.
                    Button(role: .destructive, action: submit) {
                        HStack(spacing: 8) {
                            if model.isDeleting {
                                ProgressView().controlSize(.small)
                            }
                            Text(L10n.string(model.isDeleting ? "Deleting…" : "Delete Profile"))
                        }
                        .frame(maxWidth: .infinity)
                    }
                    .wnDestructiveButtonStyle()
                    .wnButtonShape(.capsule)
                    .controlSize(.extraLarge)
                    .disabled(!model.isDeleting && !canDelete)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(20)
        .frame(width: 380)
        .interactiveDismissDisabled(model.isDeleting)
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

#Preview("Confirmation card") {
    DeleteProfileConfirmationCard(
        model: DeleteProfileViewModel.preview(),
        account: AccountItem.samples[0],
        isAccountMutationInProgress: false,
        onClose: {}
    )
    .environment(WorkspaceState.preview())
}

#Preview("Confirmation card, unnamed profile") {
    // Nobody named it: the display name is the key-shaped placeholder, so the phrase is the word "WIPE",
    // translated.
    let hex = AccountItem.samples[0].accountIdHex
    DeleteProfileConfirmationCard(
        model: DeleteProfileViewModel.preview(),
        account: AccountItem(
            id: hex,
            accountRef: hex,
            displayName: AccountDisplayName.shortKey(accountIdHex: hex, npub: nil),
            accountIdHex: hex,
            npub: nil
        ),
        isAccountMutationInProgress: false,
        onClose: {}
    )
    .environment(WorkspaceState.preview())
}
