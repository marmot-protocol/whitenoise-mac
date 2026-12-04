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
/// * **No title.** Both phone clients label this screen — `wn-ios-prototype` with a
///   `navigationTitle`, Flutter with its `WnSlateNavigationHeader` — because on a phone it is a
///   pushed screen and the nav bar is already there to carry the way back. In a window there is no
///   bar, and the pane answers its own question without one: an avatar over a Name field over a
///   `Create profile` button is not ambiguous about what it is. A heading above it would only be
///   the pane reading itself out.
/// * **The privacy note is `whitenoise-ios`'s, above the form.** An eye, its two lines and a
///   `Learn more`, in a card that opens in place and closes from a chevron — see `ProfilePrivacyNote`.
///
/// The one thing kept exactly is the bar for submitting — a non-blank name, which is Flutter's
/// `hasName` on `signup_create_profile_button`. Nothing else is required, and nothing is created
/// until the button is pressed; see `WorkspaceState.completeSignUp()`.
struct OnboardingSignUpView: View {
    @Environment(WorkspaceState.self) private var workspace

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

    var body: some View {
        @Bindable var workspace = workspace

        OnboardingScaffold(
            exit: .back(cancel),
            minimumEdgeSpacing: OnboardingLayout.signUpEdgePadding,
            maximumHeroToContentSpacing: OnboardingLayout.signUpHeroToContentSpacing,
            // The privacy card opens in place, and opened it outgrows the shortest window; the
            // pane then scrolls, with the card (at the top of the form) left in view.
            scrollsWhenShort: scrollsWhenShort
        ) {
            OnboardingSignUpAvatar()
        } content: {
            VStack(alignment: .leading, spacing: OnboardingLayout.titleToFieldsSpacing) {
                // Where the old public-profile notice stood: above the form it is about.
                ProfilePrivacyNote()

                // The error slot is inside the field block, at the same gap a field's own label
                // sits at, rather than a third peer of the notice and the fields at
                // `titleToFieldsSpacing`. Two reasons, and they point the same way: what lands
                // there is an annotation on the form — `Couldn't publish profile` — which belongs
                // against the fields it is about, and the height the slot reserves for it is
                // height the pane is spending whether or not there is anything to say.
                VStack(alignment: .leading, spacing: OnboardingLayout.fieldLabelSpacing) {
                    VStack(alignment: .leading, spacing: OnboardingLayout.fieldSpacing) {
                        WNInput(
                            label: L10n.string("Name"),
                            prompt: L10n.string("Enter your name"),
                            text: $workspace.signUpDraft.displayName,
                            isEnabled: !isBusy
                        )
                        .accessibilityIdentifier("onboarding.sign-up.name")

                        WNInput(
                            label: L10n.string("About"),
                            prompt: L10n.string("Introduce yourself"),
                            text: $workspace.signUpDraft.about,
                            lineLimit: OnboardingLayout.aboutFieldLineLimit,
                            isEnabled: !isBusy
                        )
                        .accessibilityIdentifier("onboarding.sign-up.about")
                    }

                    // One reserved line, not two, as on the sign-in pane: two lines of nothing
                    // under About read as a gap before Create profile rather than as room for an
                    // error. A message that wraps grows the line by one.
                    OnboardingMessageLine(
                        message: workspace.lastError,
                        minimumHeight: OnboardingMessageLine.singleLineReservedHeight
                    )
                }
            }
        } actions: {
            OnboardingActionButton(
                title: L10n.string(isCreating ? "Creating..." : "Create profile"),
                tier: .primary,
                isLoading: isCreating
            ) {
                Task { await workspace.completeSignUp() }
            }
            .disabled(!workspace.signUpDraft.isSubmittable || isBusy)
            .accessibilityIdentifier("onboarding.sign-up.create")
        }
        .controlSize(.large)
        .wnButtonShape(.capsule)
        .onExitCommand {
            guard Self.canDismissWithEscape(workspace) else { return }
            cancel()
        }
        .sheet(isPresented: $workspace.isProfileImagePickerPresented) {
            ProfileImagePickerSheet(searchClient: workspace.groupImageSearchClient)
                // Sheets are hosted outside this view's hierarchy and inherit nothing from it, so
                // the app-language locale has to be handed over again or the picker comes up in
                // the system language while the pane behind it is not.
                .environment(\.locale, workspace.preferredLocale)
        }
    }

    /// Whether pressing Escape on the sign-up pane may dismiss it back to the landing pane.
    ///
    /// Escape only dismisses an untouched draft before any identity has been minted: once the user
    /// has typed a name/about, picked a photo, or has a pending retry after identity creation,
    /// discarding or advancing requires the explicit Back button.
    static func canDismissWithEscape(_ workspace: WorkspaceState) -> Bool {
        !workspace.isAuthenticating && !workspace.isUploadingProfileImage
            && workspace.signUpCreatedAccountRef == nil
            && workspace.signUpDraft == SignUpDraft()
    }

    /// Where "back" goes depends on whether a failed attempt already minted the identity — see
    /// `WorkspaceState.cancelSignUp()`, which owns that decision.
    private func cancel() {
        Task { await workspace.cancelSignUp() }
    }
}

#Preview {
    OnboardingSignUpView()
        .environment(WorkspaceState.preview())
        .frame(width: 940, height: 620)
}
