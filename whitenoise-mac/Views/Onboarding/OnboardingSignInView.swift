//
//  OnboardingSignInView.swift
//  whitenoise-mac
//
//  Sign in with a private key or review a remote signer's permissions.
//

import SwiftUI

/// The same masked field accepts a private key or a bunker link. A link changes the labels
/// in place and Continue opens permission review (M-227).
struct OnboardingSignInView: View {
    @Environment(WorkspaceState.self) private var workspace
    @Environment(SessionState.self) private var session

    var addProfile: AddProfileSheetModel?

    private var draft: LoginIdentityDraft {
        LoginIdentityDraft(workspace.loginIdentity)
    }

    private var bunkerDraft: BunkerLinkDraft {
        BunkerLinkDraft(workspace.loginIdentity)
    }

    /// Offline, the key can still be pasted, but nothing is sent until the connection is back.
    private var canSubmit: Bool {
        !workspace.isOffline && (draft.isSubmittable || bunkerDraft.isSubmittable)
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
    private func message(isBunkerLink: Bool) -> String? {
        if isBunkerLink {
            return bunkerDraft.isSubmittable
                ? nil
                : L10n.string("That bunker link isn’t valid. Copy it again from your signer.")
        }
        if draft == .invalid {
            return L10n.string("That private key isn’t valid. Check it and try again.")
        }
        return draft.showsLastAttemptError ? workspace.lastError : nil
    }

    var body: some View {
        @Bindable var workspace = workspace
        let isBunkerLink = BunkerLinkDraft.looksLikeBunkerLink(workspace.loginIdentity)
        let hint = isBunkerLink ? "You’ll review permissions before connecting." : "It starts with nsec."
        let submitTitle = isBunkerLink ? "Continue" : "Sign In"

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
                Text(L10n.string(isBunkerLink ? "Bunker Link" : "Private Key"))
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(WNColor.textPrimary)
                    .padding(.leading, OnboardingKeyField.textInset)

                OnboardingKeyField(
                    text: $workspace.loginIdentity,
                    isEnabled: !workspace.isAuthenticating,
                    // The pane is opened to paste a key, so typing starts without a click.
                    focusOnAppear: true,
                    placeholderKey: isBunkerLink ? "bunker://…" : "nsec1…",
                    showLabelKey: isBunkerLink ? "Show bunker link" : "Show private key",
                    hideLabelKey: isBunkerLink ? "Hide bunker link" : "Hide private key",
                    onSubmit: submit
                )

                OnboardingMessageLine(
                    message: message(isBunkerLink: isBunkerLink),
                    hint: L10n.string(hint),
                    minimumHeight: OnboardingMessageLine.singleLineReservedHeight
                )
                .padding(.leading, OnboardingKeyField.textInset)
            }
        } actions: {
            let signerTitle = L10n.string("Use a Remote Signer")
            if !isBunkerLink {
                OnboardingActionButton(title: signerTitle, tier: .secondary) {
                    // A second click on Continue can land here as Sign In fades out and reset the pasted link.
                    guard workspace.authenticationMode == .login else { return }
                    workspace.showRemoteSigner()
                }
                .disabled(workspace.isAuthenticating || workspace.isOffline)
                .accessibilityIdentifier("onboarding.use-remote-signer")
            }

            OnboardingActionButton(
                title: L10n.string(isLoggingIn ? "Signing In…" : submitTitle),
                tier: .primary,
                isLoading: isLoggingIn,
                action: submit
            )
            .keyboardShortcut(.defaultAction)
            // Enabled while signing in, so it keeps its ink with the spinner on it; it takes no
            // clicks then (see `OnboardingActionButton`).
            .disabled(!isLoggingIn && (!canSubmit || workspace.isAuthenticating))
            .accessibilityIdentifier("onboarding.submit-key")

            if isBunkerLink {
                // Keep Paste and Clear under the pointer without offering a route that discards the link.
                OnboardingActionButton(title: signerTitle, tier: .secondary, action: {})
                    .disabled(true)
                    .hidden()
                    .accessibilityHidden(true)
            }
        }
        .onExitCommand {
            guard !workspace.isAuthenticating else { return }
            workspace.cancelLogin()
        }
    }

    private func submit() {
        guard canSubmit, !workspace.isAuthenticating else { return }
        if let validBunkerURI = bunkerDraft.validURI {
            workspace.showRemoteSigner(pastedLink: validBunkerURI)
            return
        }
        let presentationID = addProfile?.presentationID
        Task {
            if let addProfile {
                guard let presentationID else { return }
                await session.signInForAddProfile(addProfile, in: workspace, presentationID: presentationID)
            } else {
                await session.signInFromWindow(in: workspace)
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
