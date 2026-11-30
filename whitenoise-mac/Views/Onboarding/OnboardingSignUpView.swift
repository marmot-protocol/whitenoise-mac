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
/// * **The photo picker is the app's own.** `ProfileImagePickerSheet` — a file import plus an
///   Openverse search — rather than the prototype's Photos/Files/Web menu, which is a phone's
///   three sources. It is the same sheet Settings → Profile opens, pointed at the draft instead
///   of at an account; see `WorkspaceState.ProfileImagePickerDestination`.
/// * **The title is a heading in the pane.** Both phone clients label this screen in their nav
///   bar — `wn-ios-prototype` with a `navigationTitle`, Flutter with its
///   `WnSlateNavigationHeader`. A window has no such bar, so `Create Your Profile` stands over the
///   avatar in the setup profile step's heading style, and the two screens that edit the same
///   form read as one.
/// * **The privacy note is `whitenoise-ios`'s, above the form.** An eye, its two lines and a
///   `Learn more`, in a card that opens in place and closes from a chevron — see `ProfilePrivacyNote`.
///
/// The one thing kept exactly is the bar for submitting — a non-blank name, which is Flutter's
/// `hasName` on `signup_create_profile_button`. Nothing else is required, and nothing is created
/// until the button is pressed; see `WorkspaceState.completeSignUp()`.
struct OnboardingSignUpView: View {
    @Environment(WorkspaceState.self) private var workspace
    @Environment(\.onboardingPresentation) private var presentation
    /// About is a multi-line field, so Return is held back from Create Profile while it has focus.
    @FocusState private var isAboutFocused: Bool
    /// Back on a draft that holds something asks before throwing it away: the alert on screen.
    @State private var pendingExit: OnboardingSignUpExitAlert?

    /// Whether the pane scrolls once it outgrows the window — always, in the app. Tests measuring
    /// the pane's natural height turn it off: an `ImageRenderer` sizes a scroll view by rules that
    /// are not the column's, so the height of the column itself is what they need.
    private let scrollsWhenShort: Bool

    init(scrollsWhenShort: Bool = true) {
        self.scrollsWhenShort = scrollsWhenShort
    }

    private var isCreating: Bool {
        workspace.authenticationActivity == .signUp
    }

    private var isBusy: Bool {
        workspace.isAuthenticating || workspace.isUploadingProfileImage
    }

    private var canCreate: Bool {
        workspace.signUpDraft.isSubmittable && !isBusy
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
            minimumEdgeSpacing: OnboardingLayout.signUpEdgePadding,
            maximumHeroToContentSpacing: OnboardingLayout.signUpHeroToContentSpacing,
            // The privacy card opens in place, and opened it outgrows the shortest window; the
            // pane then scrolls, with the card (at the top of the form) left in view.
            scrollsWhenShort: scrollsWhenShort
        ) {
            VStack(spacing: OnboardingLayout.signUpHeadingToAvatarSpacing) {
                // The sheet already titles itself "Add Profile"; a second heading would compete.
                if presentation == .window {
                    OnboardingSignUpHeading(isFinishing: workspace.signUpCreatedAccountRef != nil)
                }
                OnboardingSignUpAvatar()
            }
        } content: {
            VStack(alignment: .leading, spacing: OnboardingLayout.titleToFieldsSpacing) {
                // Where the old public-profile notice stood: above the form it is about.
                ProfilePrivacyNote()

                VStack(alignment: .leading, spacing: OnboardingLayout.fieldSpacing) {
                    WNInput(
                        label: L10n.string("Name"),
                        prompt: L10n.string("Enter your name"),
                        text: $workspace.signUpDraft.displayName,
                        isEnabled: !isBusy,
                        // The pane is opened to fill the form, so typing starts without a click.
                        focusOnAppear: true
                    )
                    // An ink caret rather than the system accent (M-22), as in the key field.
                    .tint(WNColor.textPrimary)
                    .accessibilityIdentifier("onboarding.sign-up.name")
                    // Says why Create Profile is still disabled: the name is the one thing the
                    // pane needs. On the label's line, at its trailing end, so it takes no height
                    // of its own: Name and About keep the form's usual gap, and nothing moves
                    // when it goes.
                    .overlay(alignment: .topTrailing) {
                        OnboardingRequiredFieldHint(isShown: !workspace.signUpDraft.isSubmittable)
                    }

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

                // The sheet's actions are a footer row, which has no room for a line of text, so
                // there the failure closes the form, directly over the footer.
                if presentation == .sheet, let failure = workspace.lastError {
                    OnboardingSignUpFailureLine(message: failure)
                }
            }
        } actions: {
            // A failed attempt is about the button that made it, not about the field above it, so
            // the line sits on the button. Only while there is something to say: an empty
            // reserved line was a gap above a button that almost never fails.
            if presentation == .window, let failure = workspace.lastError {
                OnboardingSignUpFailureLine(message: failure)
            }

            OnboardingActionButton(
                title: L10n.string(createTitleKey),
                tier: .primary,
                isLoading: isCreating
            ) {
                guard canCreate else { return }
                Task { await workspace.completeSignUp() }
            }
            .disabled(!canCreate)
            // Return creates the profile, except while About has focus: there it belongs to the
            // field.
            .keyboardShortcut(canCreate && !isAboutFocused ? .defaultAction : nil)
            .accessibilityIdentifier("onboarding.sign-up.create")
        }
        // Escape leaves an untouched draft at once and asks first about a filled one, as Back does.
        .onExitCommand {
            if Self.canDismissWithEscape(workspace) {
                cancel()
            } else {
                requestBack()
            }
        }
        .sheet(isPresented: $workspace.isProfileImagePickerPresented) {
            ProfileImagePickerSheet()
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

    /// Back from the toolbar, ⌘[ or the sheet's footer: straight out of an empty draft, through
    /// the confirmation out of one that holds a name, an About or a photo, or once a failed
    /// attempt has already created the profile (leaving then goes on into the app with it).
    private func requestBack() {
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

/// The pane's heading, over the avatar: the setup profile step's heading style.
struct OnboardingSignUpHeading: View {
    /// Once a failed attempt has created the profile, the pane finishes it rather than creating
    /// one, so the heading says what the button under it says.
    var isFinishing = false

    var body: some View {
        Text(L10n.string(isFinishing ? "Finish Setup" : "Create Your Profile"))
            .font(OnboardingLayout.signUpHeadingFont)
            .foregroundStyle(Color(nsColor: .labelColor))
            .multilineTextAlignment(.center)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity)
            .accessibilityAddTraits(.isHeader)
    }
}

/// What the core said when the last Create Profile failed. Drawn only while there is a failure,
/// as on the welcome pane; the pane is almost never in error, so a reserved empty line cost more
/// than the one-time shift when it appears.
private struct OnboardingSignUpFailureLine: View {
    let message: String

    var body: some View {
        OnboardingMessageLine(message: message, minimumHeight: 0)
    }
}

/// The hint beside the label of a field the pane cannot go on without. It keeps its place while
/// hidden, so nothing shifts as the user types. The label's text style, so the two share a
/// baseline when laid over the label's line.
struct OnboardingRequiredFieldHint: View {
    let isShown: Bool

    var body: some View {
        Text(L10n.string("Required"))
            .font(.subheadline)
            .foregroundStyle(Color(nsColor: .secondaryLabelColor))
            .opacity(isShown ? 1 : 0)
            .accessibilityHidden(!isShown)
    }
}

#Preview("Failure line") {
    OnboardingSignUpFailureLine(message: L10n.string("Couldn’t finish this step. Try again."))
        .frame(width: OnboardingLayout.contentWidth)
        .padding()
}

#Preview("Heading") {
    OnboardingSignUpHeading()
        .frame(width: OnboardingLayout.contentWidth)
        .padding()
}

#Preview("Heading, finishing") {
    OnboardingSignUpHeading(isFinishing: true)
        .frame(width: OnboardingLayout.contentWidth)
        .padding()
}

#Preview("Required hint") {
    WNInput(label: "Name", prompt: "Enter your name", text: .constant(""))
        .overlay(alignment: .topTrailing) {
            OnboardingRequiredFieldHint(isShown: true)
        }
        .frame(width: OnboardingLayout.contentWidth)
        .padding()
}

#Preview {
    OnboardingSignUpView()
        .environment(WorkspaceState.preview())
        .frame(width: 940, height: 620)
}
