//
//  DeleteProfileSettingsView.swift
//  whitenoise-mac
//
//  Settings → Delete Profile, ported from `whitenoise-ios`'s deletion form (`SignOutForm` with
//  `intent: .deleteProfile`): who is being deleted, what deletion takes with it and what it
//  cannot reach, then the typed confirmation and the one button that acts.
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
                DeleteProfileIdentityRow(account: account)
            }

            SettingsSection {
                ForEach(DeleteProfileConsequence.list(handsOffToLinkedDevices: handsOffToLinkedDevices)) {
                    consequence in
                    DeleteProfileConsequenceRow(consequence: consequence)
                }
            }

            SettingsSection {
                DeleteProfileConfirmationForm(
                    model: model,
                    account: account,
                    challenge: challenge,
                    isAccountMutationInProgress: isAccountMutationInProgress
                )
            }
        }
        .onAppear { model.beginVisit() }
    }
}

/// The profile the page deletes, named on the page that deletes it — with several identities on
/// this Mac, "Delete Profile" alone does not say which one goes.
private struct DeleteProfileIdentityRow: View {
    let account: AccountItem

    var body: some View {
        HStack(spacing: 12) {
            ProfileImageAvatarView(
                seed: account.accountIdHex,
                initials: account.initials,
                sanitizedPictureURL: account.sanitizedPictureURL,
                size: 48,
                isSelected: false
            )

            VStack(alignment: .leading, spacing: 4) {
                Text(account.displayName)
                    .font(.headline)
                    .lineLimit(1)
                CopyableKeyLabel(accountIdHex: account.accountIdHex)
            }
        }
        .padding(.vertical, 4)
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
                        "You can sign in again with a saved secret key and keep the same Nostr identity. Linking this device to one of your other devices brings back the chats that device is in."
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
            title: "Secret key",
            detail: "Your secret key will be removed from this device. You’ll need a saved copy to sign in again."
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
                "You can sign in again with a saved secret key and keep the same Nostr identity. Your deleted chats and media won’t be restored, and you’ll need new invitations to rejoin groups."
        ),
    ]
}

private struct DeleteProfileConsequenceRow: View {
    let consequence: DeleteProfileConsequence

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(L10n.string(consequence.title))
                .font(.headline)
                .accessibilityAddTraits(.isHeader)
            Text(L10n.string(consequence.detail))
                .font(.subheadline)
                .foregroundStyle(WNColor.backgroundContentSecondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.vertical, 2)
    }
}

/// The gate and the button. The phrase is typed exactly — see `ProfileDeletionConfirmation`.
struct DeleteProfileConfirmationForm: View {
    @Bindable var model: DeleteProfileViewModel
    let account: AccountItem
    let challenge: String
    let isAccountMutationInProgress: Bool

    /// What the empty field shows. Fixed, so it can never be the phrase the reader has to type.
    static var fieldPrompt: String { L10n.string("Profile name") }

    private var canDelete: Bool {
        model.canDelete(challenge: challenge, isAccountMutationInProgress: isAccountMutationInProgress)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            // The prompt is the field's name, never the phrase itself: a placeholder holding the
            // profile name reads as the name already typed, beside a button that stays off because
            // nothing is. iOS's `SignOutForm` asks the same way.
            WNInput(
                label: L10n.string("Profile name"),
                prompt: Self.fieldPrompt,
                text: $model.confirmation,
                isEnabled: !model.isDeleting,
                disablesAutocorrection: true
            )
            // `WNInput` cuts its field to the button shape; the scaffold's capsule is for buttons.
            .wnButtonShape(.rounded)
            .onSubmit(submit)

            Text(DeleteProfileConfirmationHint.text(challenge: challenge))
                .font(.subheadline)
                .fixedSize(horizontal: false, vertical: true)

            if model.showsExtraWhitespaceHint(challenge: challenge) {
                Text(L10n.string("Remove extra spaces before or after the profile name."))
                    .font(.subheadline)
                    .foregroundStyle(WNColor.backgroundContentSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            SettingsErrorView(error: model.error)

            Button(role: .destructive, action: submit) {
                HStack(spacing: 8) {
                    if model.isDeleting {
                        ProgressView().controlSize(.small)
                    }
                    Text(L10n.string(model.isDeleting ? "Deleting…" : "Delete Profile"))
                }
            }
            // The page's one red control (M-5): a regular Settings capsule, trailing like the
            // other pages' actions (M-4, M-33), not a full-width slab.
            .wnDestructiveButtonStyle()
            // Stays red with its spinner while the deletion runs, as iOS's loading button does,
            // rather than greying out as though the gate had closed. `submit` still ignores taps:
            // the gate is shut while busy.
            .disabled(!model.isDeleting && !canDelete)
            .frame(maxWidth: .infinity, alignment: .trailing)
        }
        .padding(.vertical, 4)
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

/// "Type <name> to confirm.", with the name drawn in the primary ink so it reads as the thing to
/// type even where the same name also appears in the surrounding sentence.
enum DeleteProfileConfirmationHint {
    static func text(challenge: String) -> AttributedString {
        let placeholder = "\u{FFFC}"
        var hint = AttributedString(String(format: L10n.string("Type %@ to confirm."), placeholder))
        hint.foregroundColor = WNColor.backgroundContentSecondary
        if let range = hint.range(of: placeholder) {
            var name = AttributedString(challenge)
            name.foregroundColor = WNColor.backgroundContentPrimary
            hint.replaceSubrange(range, with: name)
        }
        return hint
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
