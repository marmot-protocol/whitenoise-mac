//
//  OnboardingSignInView.swift
//  whitenoise-mac
//
//  The second onboarding pane: paste a key, get in.
//

import SwiftUI

/// The sign-in pane.
///
/// `wn-ios-prototype` pushes this onto a `NavigationStack` — a titled screen with a `Private Key`
/// section, the key field, a line of hint-or-error under it, and the CTA pinned to the bottom
/// edge. Everything but the push survives the port: this is the same column in the same order,
/// inside `OnboardingScaffold`, under a small mark and a `Sign In` heading, with Back in the
/// window toolbar where the nav bar's would have been.
///
/// Like the prototype, the field takes a private key only — `LoginIdentityDraft` decides that,
/// and an `npub1…` is refused there rather than handed to the core. The QR scanner the prototype
/// offers beside the field is left out — it exists because a phone cannot be pasted into
/// from a desktop, and here ⌘V and the field's own paste accessory cover it.
struct OnboardingSignInView: View {
    @Environment(WorkspaceState.self) private var workspace
    @Environment(SessionState.self) private var session

    var addProfile: AddProfileSheetModel?

    private var draft: LoginIdentityDraft {
        LoginIdentityDraft(workspace.loginIdentity)
    }

    private var isLoggingIn: Bool {
        workspace.authenticationActivity == .login
    }

    /// The field's own complaint first, the core's second — and the core's only while the field
    /// still holds nothing.
    ///
    /// `lastError` is cleared when the next attempt starts, not when the field changes, so on its
    /// own it outlives the key it is about: `login()` scrubs the field on failure (issue #32), and
    /// the replacement key pasted into the empty field it leaves behind would inherit the previous
    /// key's error. `LoginIdentityDraft.showsLastAttemptError` is what decides that the complaint
    /// is no longer about what is in the field.
    private var message: String? {
        if draft == .invalid {
            return L10n.string("That private key isn’t valid. Check it and try again.")
        }
        return draft.showsLastAttemptError ? workspace.lastError : nil
    }

    var body: some View {
        @Bindable var workspace = workspace

        OnboardingScaffold(
            exit: .back { workspace.cancelLogin() },
            // Back would pull the pane away from an attempt that is still running.
            isExitEnabled: !workspace.isAuthenticating,
            // The pane's name in the card's header row, so the hero can stay Welcome's (M-108).
            title: L10n.string("Sign In"),
            maximumHeroToContentSpacing: OnboardingLayout.titledHeroToContentSpacing
        ) {
            OnboardingMarkHero(
                title: L10n.string("White Noise"),
                subtitle: L10n.string("End-to-end encrypted group messaging.")
            )
        } content: {
            // Laid out as `WNInput` lays out a field: a flush label, the box, and the hint-or-error
            // line under it, so the key field and the sign-up fields are one family.
            VStack(alignment: .leading, spacing: WNInputMetrics.labelSpacing) {
                // The label and the line under the field start where the field's text does.
                Text(L10n.string("Private Key"))
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(WNColor.textPrimary)
                    .padding(.leading, OnboardingKeyField.textInset)

                OnboardingKeyField(
                    text: $workspace.loginIdentity,
                    isEnabled: !workspace.isAuthenticating,
                    // The pane is opened to paste a key, so typing starts without a click.
                    focusOnAppear: true,
                    onSubmit: submit
                )

                OnboardingMessageLine(
                    message: message,
                    hint: L10n.string("It starts with nsec."),
                    minimumHeight: OnboardingMessageLine.singleLineReservedHeight
                )
                .padding(.leading, OnboardingKeyField.textInset)
            }
        } actions: {
            OnboardingActionButton(
                title: L10n.string(isLoggingIn ? "Signing In…" : "Sign In"),
                tier: .primary,
                isLoading: isLoggingIn,
                action: submit
            )
            .keyboardShortcut(.defaultAction)
            // Enabled while signing in, so it keeps its ink with the spinner on it; it takes no
            // clicks then (see `OnboardingActionButton`).
            .disabled(!isLoggingIn && (!draft.isSubmittable || workspace.isAuthenticating))
            .accessibilityIdentifier("onboarding.submit-key")
        }
        .onExitCommand {
            guard !workspace.isAuthenticating else { return }
            workspace.cancelLogin()
        }
    }

    private func submit() {
        guard draft.isSubmittable, !workspace.isAuthenticating else { return }
        let presentationID = addProfile?.presentationID
        Task {
            if let addProfile, let presentationID {
                await session.signInForAddProfile(addProfile, in: workspace, presentationID: presentationID)
            } else if let unlinked = await workspace.login() {
                session.deviceUnlinks.present(unlinked)
            }
        }
    }
}

#Preview {
    OnboardingCard {
        OnboardingSignInView()
    }
    .environment(WorkspaceState.preview())
    .environment(SessionState())
    .padding(40)
}
