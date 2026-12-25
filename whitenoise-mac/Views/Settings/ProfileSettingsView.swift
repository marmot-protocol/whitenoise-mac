//
//  ProfileSettingsView.swift
//  whitenoise-mac
//
//  The Profile page: native grouped form preserving identity, editable fields, inline
//  validation, the privacy explanation under them, and Save/Cancel actions (S04, G01, C10).
//

import SwiftUI

struct ProfileSettingsView: View {
    @Environment(WorkspaceState.self) private var workspace
    @Environment(SettingsWindowCoordinator.self) private var settings: SettingsWindowCoordinator?
    @State private var privacyDisclosure = ProfilePrivacyDisclosure()

    /// Why the profile could not be read. There is nothing to edit then, so it stands in for the form.
    private var readError: String? {
        guard workspace.publishedProfile == nil, !workspace.isLoadingSettings else { return nil }
        return settings?.lastError
    }

    var body: some View {
        @Bindable var workspace = workspace

        SettingsScaffold(title: L10n.string("Profile"), inlineError: readError) {
            if let account = workspace.activeAccount {
                // A header-only section, so the avatar and its photo menu sit on the window
                // background rather than in a card of their own, and scroll with the form.
                Section {
                    EmptyView()
                } header: {
                    ProfileIdentityHeaderView(
                        account: account,
                        displayName: profilePreviewName(fallback: account)
                    )
                }
            }

            if let readError {
                SettingsSection {
                    SettingsRetryRow(message: readError) {
                        workspace.setSettingsError(nil)
                        Task { await workspace.loadSettingsData() }
                    }
                }
            } else {
                Section {
                    // The label beside an unlabeled field: a grouped form right-aligns a labeled
                    // `TextField`'s text whatever its alignment says, and these read as text boxes.
                    LabeledContent(L10n.string("Name")) {
                        TextField(
                            L10n.string("Name"),
                            text: $workspace.profileDraft.displayName,
                            prompt: Text(L10n.string("Enter your name"))
                        )
                        .labelsHidden()
                        .wnRoundedField()
                        .multilineTextAlignment(.leading)
                        .disabled(!workspace.isProfileFormEnabled)
                        .accessibilityIdentifier("settings.profile.name")
                    }
                    .settingsSearchTarget(.profileName)

                    ProfileNostrAddressField()
                        .settingsSearchTarget(.nostrAddress)

                    ProfileAboutField(text: $workspace.profileDraft.about, isEnabled: workspace.isProfileFormEnabled)
                        .settingsSearchTarget(.profileAbout)
                }

                // What publishing means, in a card of its own under the fields it is about, then Save
                // and Cancel, shown once there is an edit to keep or discard, or while the published
                // profile is still loading. They stay last on the page, under the note, as before.
                SettingsSection(
                    showsFooterActions: workspace.hasUnsavedProfileEdits || workspace.isLoadingSettings
                ) {
                    ProfilePrivacyNoteContent(disclosure: $privacyDisclosure, showsContainer: false)
                } footerActions: {
                    ProfileEditingActions()
                }
            }
        }
        .sheet(isPresented: $workspace.isProfileImagePickerPresented) {
            ProfileImagePickerSheet(searchClient: workspace.groupImageSearchClient)
                .environment(\.locale, workspace.preferredLocale)
        }
    }

    private func profilePreviewName(fallback account: AccountItem) -> String {
        firstNonBlank([
            workspace.profileDraft.displayName,
            account.displayName,
        ]) ?? account.displayName
    }
}

/// About, a paragraph rather than a value: its label above and the text below it, leading-aligned
/// across the row, so a wrapped biography reads as prose being edited instead of a value pushed to
/// the row's trailing edge. Same draft and Save as the fields above it.
struct ProfileAboutField: View {
    @Binding var text: String
    let isEnabled: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(L10n.string("About"))
                .accessibilityHidden(true)

            TextField(
                L10n.string("About"),
                text: $text,
                prompt: Text(L10n.string("Introduce yourself")),
                axis: .vertical
            )
            .labelsHidden()
            .multilineTextAlignment(.leading)
            // A text box: three lines at rest, growing to six, then scrolling. No resize handle.
            .lineLimit(3...6)
            // Apple's rounded field, growing with its lines (C15).
            .wnRoundedField()
            .frame(maxWidth: .infinity, alignment: .leading)
            .disabled(!isEnabled)
            .accessibilityIdentifier("settings.profile.about")
        }
    }
}

/// The address field and its verification seal / inline validation feedback.
struct ProfileNostrAddressField: View {
    @Environment(WorkspaceState.self) private var workspace

    var body: some View {
        @Bindable var workspace = workspace

        VStack(alignment: .leading, spacing: 6) {
            LabeledContent(L10n.string("Nostr address")) {
                HStack(spacing: 8) {
                    // "Optional" rather than an example address: an example in the value slot reads
                    // as a saved address. The expected format is named by the validation line.
                    // Unlabeled inside the row, so its text stays leading (see the Name field).
                    TextField(
                        L10n.string("Nostr address"),
                        text: $workspace.profileDraft.nip05,
                        prompt: Text(L10n.string("Optional"))
                    )
                    .labelsHidden()
                    .wnRoundedField()
                    .multilineTextAlignment(.leading)
                    .autocorrectionDisabled()
                    .disabled(!workspace.isProfileFormEnabled)
                    .accessibilityValue(Text(accessibilityValue))
                    .accessibilityIdentifier("settings.profile.nostr-address")

                    if isSavedAddressUnverified {
                        Text(L10n.string("Not verified"))
                            .foregroundStyle(WNColor.backgroundContentSecondary)
                            .fixedSize()
                            .accessibilityHidden(true)
                    } else {
                        VerifiedNostrAddressSeal(verification: workspace.profileNostrAddressSeal)
                    }
                }
            }

            if let validationMessage {
                Text(validationMessage)
                    .font(.caption)
                    .foregroundStyle(WNColor.intentionErrorContent)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    /// The published address failed its check. A draft that differs from it is also
    /// `.unverified` (nothing has checked it yet), so the status is shown only while the field
    /// still holds the saved address.
    private var isSavedAddressUnverified: Bool {
        guard workspace.profileNostrAddressSeal == .unverified,
            let published = workspace.publishedProfile
        else { return false }
        let draft = workspace.profileDraft.nip05.trimmingCharacters(in: .whitespacesAndNewlines)
        let stored = published.nip05.trimmingCharacters(in: .whitespacesAndNewlines)
        return draft.caseInsensitiveCompare(stored) == .orderedSame
    }

    private var validationMessage: String? {
        guard !workspace.isProfileNostrAddressDraftValid else { return nil }
        return L10n.string("Enter an address like name@example.com.")
    }

    private var accessibilityValue: String {
        let address = workspace.profileDraft.nip05.trimmingCharacters(in: .whitespacesAndNewlines)
        switch workspace.profileNostrAddressSeal {
        case .none:
            return address
        case .checking:
            return "\(address), \(L10n.string("Checking"))"
        case .verified:
            return "\(address), \(L10n.string("Verified"))"
        case .unverified:
            guard isSavedAddressUnverified else { return address }
            return "\(address), \(L10n.string("Not verified"))"
        }
    }
}

/// The seal on a verified address: `checkmark.seal.fill` when verified, spinner while checking,
/// and nothing otherwise so unverified state never relies on colour alone.
struct VerifiedNostrAddressSeal: View {
    let verification: NostrAddressVerification

    var body: some View {
        VerifiedNostrAddressSealContent(verification: verification)
            .accessibilityHidden(true)
    }
}

private struct VerifiedNostrAddressSealContent: View {
    let verification: NostrAddressVerification

    var body: some View {
        switch verification {
        case .verified:
            Image(systemName: "checkmark.seal.fill")
                .font(.body)
                .foregroundStyle(WNColor.backgroundContentSecondary)
                .frame(width: 20, height: 20)
        case .checking:
            ProgressView()
                .controlSize(.small)
                .frame(width: 20, height: 20)
        case .none, .unverified:
            EmptyView()
        }
    }
}

struct ProfileEditingActions: View {
    @Environment(WorkspaceState.self) private var workspace

    private var isBusy: Bool {
        workspace.isSavingProfile || workspace.isUploadingProfileImage
    }

    var body: some View {
        HStack {
            if workspace.isLoadingSettings {
                ProgressView()
                    .controlSize(.small)
            }

            if workspace.hasUnsavedProfileEdits {
                Button(L10n.string("Cancel")) {
                    workspace.discardProfileEdits()
                }
                .wnSecondaryButtonStyle()
                .disabled(isBusy)
                .accessibilityIdentifier("settings.profile.cancel")

                Button {
                    Task { await workspace.saveProfile() }
                } label: {
                    HStack(spacing: 6) {
                        if workspace.isSavingProfile {
                            ProgressView()
                                .controlSize(.small)
                        }
                        Text(
                            workspace.isSavingProfile
                                ? L10n.string("Saving…") : L10n.string("Save")
                        )
                    }
                }
                .wnPrimaryButtonStyle()
                .disabled(isBusy || !workspace.canSaveProfileEdits)
                .accessibilityIdentifier("settings.profile.save")
            }
        }
    }
}

/// The top of the profile form: avatar and the native photo source control, drawn as a section
/// header so no card surrounds it.
struct ProfileIdentityHeaderView: View {
    @Environment(WorkspaceState.self) private var workspace
    let account: AccountItem
    let displayName: String

    private let avatarSize: CGFloat = 88

    private var hasPhoto: Bool {
        workspace.profileDraft.sanitizedPictureURL != nil
    }

    var body: some View {
        VStack(spacing: 12) {
            ProfileImageAvatarView(
                seed: account.accountIdHex,
                initials: displayName,
                sanitizedPictureURL: workspace.profileDraft.sanitizedPictureURL,
                size: avatarSize,
                isSelected: false
            )

            ProfileImageSourceMenu(
                destination: .activeAccount,
                isEnabled: workspace.isProfileFormEnabled && !workspace.isUploadingProfileImage
            ) {
                Text(L10n.string(hasPhoto ? "Change Photo" : "Add Photo"))
            }
            // A Settings text button (M-4): the regular neutral capsule, visible at rest. The crop
            // sheet it presents sets its own footer capsules.
            .wnSecondaryButtonStyle()
            .wnSettingsRowButton()
            .accessibilityIdentifier("settings.profile.photo")

            if workspace.isUploadingProfileImage {
                ProgressView()
                    .controlSize(.small)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 6)
        // A form header sets its own case, weight and colour; the menu and its label keep the
        // regular control voice.
        .textCase(nil)
        .font(.body)
        .fontWeight(.regular)
        .foregroundStyle(.primary)
    }
}

#Preview("About field") {
    @Previewable @State var about = "Building private messaging for everyone."
    Form {
        ProfileAboutField(text: $about, isEnabled: true)
    }
    .formStyle(.grouped)
    .frame(width: 520)
}

#Preview("Profile settings") {
    ProfileSettingsView()
        .environment(WorkspaceState.preview())
        .frame(width: 560, height: 640)
}
