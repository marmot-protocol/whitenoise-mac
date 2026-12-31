//
//  OnboardingSignUpView.swift
//  whitenoise-mac
//
//  The third onboarding pane: who you are, before there is anyone to be.
//

import SwiftUI

/// The sign-up pane: a face, a name, a line about yourself, and one button that makes all three
/// real.
///
/// This is `wn-ios-prototype`'s `SignUpView` and `whitenoise`'s `SignupScreen`, which are the same
/// screen twice: an avatar you can tap to change, a name field, an about field, and a single CTA
/// pinned below them. It replaces a landing-pane button that created an identity outright, in the
/// time it took to press it, and dropped you into an empty chat list under a hex id — a profile
/// nobody found until they went looking for Settings → Profile.
///
/// What the port changes, and why:
///
/// * **No pre-filled name.** Both phone clients seed the field — the prototype with `Marmota`,
///   Flutter with a random `adjective animal` from `UniqueNamesGenerator`. That generator's word
///   lists are English-only, so in the nine languages this app ships it would put an English
///   pseudonym into a field the user is about to publish under. An empty field with
///   `Enter your name` in it asks the same question without answering it in the wrong language.
/// * **The photo picker is the app's own.** `ProfileImageSourceMenu` offers a file or a web
///   search — the prototype's Photos/Files/Web menu without the phone's camera roll. The web
///   search is `ProfileImagePickerSheet`, the same `WebImageSearchSheet` Settings → Profile and
///   the group pickers open, pointed at the draft instead of at an account; see
///   `WorkspaceState.ProfileImagePickerDestination`.
/// * **The title is in the card's header.** Both phone clients label this screen in their nav
///   bar — `wn-ios-prototype` with a `navigationTitle`, Flutter with its
///   `WnSlateNavigationHeader`. The onboarding card's header row is that bar here (M-108):
///   `Create Your Profile` stands beside Back, as `Sign In` does on its pane.
/// * **Privacy and any failure follow About.** The public fields and the photo warning stay
///   visible before submission. A failed attempt keeps the draft and explains how to continue.
///
/// The one thing kept exactly is the bar for submitting — a non-blank name, which is Flutter's
/// `hasName` on `signup_create_profile_button`. Nothing else is required, and nothing is created
/// until the button is pressed; see `WorkspaceState.completeSignUp()`.
struct OnboardingSignUpView: View {
    @Environment(WorkspaceState.self) private var workspace
    /// About is a multi-line field, so Return is held back from Create Profile while it has focus.
    @FocusState private var isAboutFocused: Bool
    /// Back on a draft that holds something asks before throwing it away: the alert on screen.
    @State private var pendingExit: OnboardingSignUpExitAlert?
    @State private var photoError: String?
    @State private var draftCrop: AvatarCropViewModel?

    private var isCreating: Bool {
        workspace.authenticationActivity == .signUp
    }

    private var isBusy: Bool {
        workspace.isAuthenticating || workspace.isUploadingProfileImage
    }

    /// Offline, the form can still be filled in, but the profile waits for the connection.
    private var canCreate: Bool {
        workspace.signUpDraft.isSubmittable && draftCrop == nil && !isBusy && !workspace.isOffline
    }

    /// Once a failed attempt has created the identity (a photo upload failed after it), the same
    /// action finishes that profile rather than creating another, and says so.
    private var createTitleKey: String {
        if workspace.signUpCreatedAccountRef != nil {
            return isCreating ? "Finishing…" : "Finish Setup"
        }
        return isCreating ? "Creating…" : "Create Profile"
    }

    var body: some View {
        @Bindable var workspace = workspace

        OnboardingScaffold(
            exit: .back(requestBack),
            // Back would pull the pane away from a profile that is being created or uploaded.
            isExitEnabled: !isBusy,
            title: L10n.string(workspace.signUpCreatedAccountRef != nil ? "Finish Setup" : "Create Your Profile"),
            maximumHeroToContentSpacing: OnboardingLayout.signUpHeroToContentSpacing
        ) {
            OnboardingSignUpAvatar(photoError: $photoError, draftCrop: $draftCrop)
        } content: {
            VStack(alignment: .leading, spacing: OnboardingLayout.titleToFieldsSpacing) {
                VStack(alignment: .leading, spacing: OnboardingLayout.fieldSpacing) {
                    WNInput(
                        label: L10n.string("Name"),
                        // The name is the one thing the pane needs before Create Profile.
                        labelNote: L10n.string("Required"),
                        prompt: L10n.string("Enter your name"),
                        text: $workspace.signUpDraft.displayName,
                        isEnabled: !isBusy,
                        // The pane is opened to fill the form, so typing starts without a click.
                        focusOnAppear: true
                    )
                    // An ink caret rather than the system accent (M-22), as in the key field.
                    .tint(WNColor.textPrimary)
                    .accessibilityIdentifier("onboarding.sign-up.name")

                    WNInput(
                        label: L10n.string("About"),
                        prompt: L10n.string("Introduce yourself"),
                        text: $workspace.signUpDraft.about,
                        lineLimit: OnboardingLayout.aboutFieldLineLimit,
                        isEnabled: !isBusy
                    )
                    .tint(WNColor.textPrimary)
                    .focused($isAboutFocused)
                    .accessibilityIdentifier("onboarding.sign-up.about")
                }

                VStack(alignment: .leading, spacing: OnboardingLayout.actionSpacing) {
                    ProfilePrivacyNote()
                    if !isBusy, let failure = workspace.lastError {
                        OnboardingSignUpFailure(
                            message: failure, hasCreatedIdentity: workspace.signUpCreatedAccountRef != nil)
                    }
                }
            }
        } actions: {
            OnboardingActionButton(
                title: L10n.string(createTitleKey),
                tier: .primary,
                isLoading: isCreating
            ) {
                guard canCreate else { return }
                Task { await workspace.completeSignUp() }
            }
            // Enabled while creating, so it keeps its ink with the spinner on it; it takes no
            // clicks then (see `OnboardingActionButton`).
            .disabled(!canCreate && !isCreating)
            // Return creates the profile, except while About has focus: there it belongs to the
            // field.
            .keyboardShortcut(canCreate && !isAboutFocused ? .defaultAction : nil)
            .accessibilityIdentifier("onboarding.sign-up.create")
        }
        .modifier(OnboardingPhotoCrop(pending: $draftCrop, error: $photoError))
        // Escape leaves an untouched draft at once and asks first about a filled one, as Back does.
        .onExitCommand {
            if draftCrop != nil {
                draftCrop = nil
                return
            }
            if Self.canDismissWithEscape(workspace) {
                cancel()
            } else {
                requestBack()
            }
        }
        .sheet(isPresented: $workspace.isProfileImagePickerPresented) {
            ProfileImagePickerSheet(searchClient: workspace.groupImageSearchClient)
                // Sheets are hosted outside this view's hierarchy and inherit nothing from it, so
                // the app-language locale has to be handed over again or the picker comes up in
                // the system language while the pane behind it is not.
                .environment(\.locale, workspace.preferredLocale)
        }
        // Back is deliberate where Escape is not, so it may leave a filled draft, but only after
        // saying what goes with it. Neither button answers Return, which must not discard; a
        // SwiftUI alert would make one of them the default.
        //
        // Once a failed attempt has already created the identity, leaving goes on into the app
        // with that profile rather than throwing it away (`WorkspaceState.cancelSignUp()`), so the
        // alert says that instead of promising nothing is kept.
        .noDefaultConfirmation(item: $pendingExit) { alert in
            NoDefaultConfirmationContent(
                title: L10n.string(alert.titleKey),
                message: L10n.string(alert.messageKey),
                choices: [NoDefaultConfirmationChoice(title: L10n.string(alert.confirmKey), action: cancel)],
                cancelTitle: L10n.string(alert.cancelKey)
            )
        }
    }

    private var discardAlert: OnboardingSignUpExitAlert {
        OnboardingSignUpExitAlert(hasCreatedIdentity: workspace.signUpCreatedAccountRef != nil)
    }

    /// Whether pressing Escape on the sign-up pane may dismiss it back to the landing pane without
    /// asking.
    ///
    /// Only an untouched draft before any identity has been minted: once the user has typed a
    /// name/about, picked a photo, or has a pending retry after identity creation, Escape goes
    /// through the same confirmation as Back.
    static func canDismissWithEscape(_ workspace: WorkspaceState) -> Bool {
        !workspace.isAuthenticating && !workspace.isUploadingProfileImage
            && workspace.signUpCreatedAccountRef == nil
            && workspace.signUpDraft == SignUpDraft()
    }

    /// Back from the card's header or ⌘[: straight out of an empty draft, through
    /// the confirmation out of one that holds a name, an About or a photo, or once a failed
    /// attempt has already created the profile (leaving then goes on into the app with it).
    private func requestBack() {
        if draftCrop != nil {
            draftCrop = nil
            return
        }
        guard !isBusy else { return }
        if workspace.signUpCreatedAccountRef == nil, workspace.signUpDraft == SignUpDraft() {
            cancel()
        } else {
            pendingExit = discardAlert
        }
    }

    /// Where "back" goes depends on whether a failed attempt already minted the identity — see
    /// `WorkspaceState.cancelSignUp()`, which owns that decision.
    private func cancel() {
        Task { await workspace.cancelSignUp() }
    }
}

/// The words of the alert Back raises on a filled sign-up draft.
///
/// Before Create Profile has created anything, leaving discards the draft. After an attempt
/// created the identity and failed later (a photo upload, say), leaving keeps that profile and
/// goes on into the app; only what has not been published yet is lost.
struct OnboardingSignUpExitAlert: Equatable {
    let titleKey: String
    let messageKey: String
    let cancelKey: String
    let confirmKey: String

    init(hasCreatedIdentity: Bool) {
        if hasCreatedIdentity {
            titleKey = "Leave Profile Setup?"
            messageKey = "Your profile has been created. Leaving discards any unpublished edits."
            cancelKey = "Keep Editing"
            confirmKey = "Leave Setup"
        } else {
            titleKey = "Discard This Profile?"
            messageKey = "Your name, photo, and About won’t be saved."
            cancelKey = "Cancel"
            confirmKey = "Discard"
        }
    }
}

/// A file picker failure can also reach this pane. Only a recorded identity confirms creation.
private struct OnboardingSignUpFailure: View {
    let message: String
    let hasCreatedIdentity: Bool

    var body: some View {
        AccountSetupCallout(
            titleKey: hasCreatedIdentity ? "Profile Created, Setup Incomplete" : "Profile Creation Incomplete",
            symbol: "exclamationmark.circle",
            isError: true
        ) {
            Text(message)
                .foregroundStyle(Color(nsColor: .labelColor))
        }
    }
}

#Preview("Profile setup failures") {
    VStack(spacing: OnboardingLayout.actionSpacing) {
        OnboardingSignUpFailure(
            message: L10n.string("Couldn’t reach your relays. Check your connection and try again."),
            hasCreatedIdentity: false)
        OnboardingSignUpFailure(
            message: L10n.string("Couldn’t publish to your relays. Check your connection and try again."),
            hasCreatedIdentity: true)
    }
    .frame(width: OnboardingLayout.contentWidth)
    .padding()
}

#Preview("Required name") {
    WNInput(label: "Name", labelNote: "Required", prompt: "Enter your name", text: .constant(""))
        .environment(\.wnInputLabelsAlignToText, true)
        .frame(width: OnboardingLayout.contentWidth)
        .padding()
}

#Preview {
    OnboardingCard {
        OnboardingSignUpView()
    }
    .environment(WorkspaceState.preview())
}
